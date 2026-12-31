"""Bound Hermes control replies and message reactions. No chat submission or shell evaluation."""
import asyncio
import json
import re
import sys
from pathlib import Path


# Photon prepends a time cue for the model. Only native user rows have this
# prefix; quoted timestamps and timestamps in local drafts are message text.
_CLOCK = re.compile(
    r"^\[(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun) (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) "
    r"\d{1,2}, \d{1,2}:\d{2} [AP]M(?: · last message (?:just now|yesterday|"
    r"\d+ (?:min|days) ago|\d+ h(?: \d+ min)? ago))?\] "
)


def visible_prompt(text, platform_id):
    if isinstance(platform_id, str) and platform_id.startswith("spc-"):
        return _CLOCK.sub("", text, count=1)
    return text


def emit(**event):
    print(json.dumps(event), flush=True)


def card(prompt):
    kind = prompt["kind"]
    if (kind not in ("approval", "clarify")
            or not isinstance(prompt.get("prompt_id"), str) or not prompt["prompt_id"].strip()
            or type(prompt.get("execution_generation")) is not int
            or not isinstance(prompt.get("choices", []), list)
            or not all(isinstance(item, str) for item in prompt.get("choices", []))):
        raise ValueError()
    parts = [prompt.get(key) for key in ("description", "question", "command", "why", "runs_on")]
    parts.extend(f"{job['index']}. {job.get('summary') or job['name']}" for job in prompt.get("jobs", []))
    for key in ("effect", "file_diff", "edit", "boundary"):
        if prompt.get(key):
            parts.append(json.dumps(prompt[key], ensure_ascii=False, indent=2))
    text = "\n".join(part for part in parts if part)
    choices = prompt.get("choices") or []
    if kind == "approval":
        choices = [c for c in choices if c in ("once", "deny")]
    if not text.strip() or (kind == "approval" and not choices):
        raise ValueError()
    return dict(kind=kind, id=prompt["prompt_id"], generation=prompt["execution_generation"],
                message=text, choices=choices)


TAPBACKS = ("❤️", "👍", "👎", "😂", "‼️", "❓")


def receipt(row):
    row_id = row.get("row_id")
    if type(row_id) is not int or row_id <= 0:
        raise ValueError()
    result = {"id": row_id}
    for entry in (row.get("display_metadata") or {}).get("reactions", []):
        author, glyph = entry.get("author"), entry.get("emoji")
        if author in ("user", "agent") and isinstance(glyph, str) and 0 < len(glyph) <= 16:
            result[author] = glyph
    return result


_REACTION_PREFIX = re.compile(r"^\s*\[(?:tapback|react)\s*:\s*([^\]\s]{1,16})\s*\]\s*", re.I)


def visible_answer(text):
    """Photon applies leading Tapbacks to the user's message and sends the rest."""
    glyph = None
    while match := _REACTION_PREFIX.match(text):
        glyph, text = match[1], text[match.end():]
    return text, glyph


async def tapback(client, request):
    sid, question, answer = request["session"], request["question"], request["answer"]
    if not all(isinstance(s, str) and s.strip() for s in (sid, question, answer)):
        raise ValueError()
    resumed = await client.rpc("session.resume", session_id=sid)
    if resumed.get("stored_session_id") != sid:
        raise ValueError()
    rows = (await client.rpc("session.history", session_id=sid))["messages"]
    # Never guess at the newest reply. Pin both sides of a verified exchange.
    target = request.get("row")
    if target is not None and (type(target) is not int or target <= 0):
        raise ValueError()
    pairs = []
    user = None
    for row in rows:
        if row.get("role") == "user":
            user = row
        elif user and row.get("role") == "assistant" and visible_answer(row.get("text") or "")[0].strip() == answer.strip():
            text = visible_prompt(user.get("text", ""), user.get("platform_message_id")).strip()
            q = question.strip()
            if text == q or text.startswith(q + "\n") or text.endswith("\n" + q):
                if target is None or target in (user.get("row_id"), row.get("row_id")):
                    pairs.append((user, row))
    if len(pairs) != 1:
        raise ValueError()
    outgoing, incoming = map(receipt, pairs[0])
    if target is not None:
        desired = request.get("emoji")
        if desired is not None and desired not in TAPBACKS:
            raise ValueError()
        item = incoming if target == incoming["id"] else outgoing
        if item.get("user") != desired:
            result = await client.rpc("message.react", session_id=sid, row_id=target,
                                      emoji=desired, author="user")
            if result.get("row_id") != target:
                raise ValueError()
            updated = receipt(dict(row_id=target,display_metadata=dict(reactions=result["reactions"])))
            if updated.get("user") != desired:
                raise ValueError()
            item.clear()
            item.update(updated)
    emit(type="result", exit_code=0, text=json.dumps(dict(outgoing=outgoing,incoming=incoming)))


async def handle(client, request):
    if request.get("operation") == "tapback":
        await asyncio.wait_for(tapback(client, request), timeout=15)
        return
    # Bound the handshake independently of the time a resumed task may take.
    pending = await asyncio.wait_for(negotiate(client, request), timeout=15)
    if "control" not in request:
        return
    emit(type="delivered")
    try:
        await follow(client, request["session"], request["control"], pending)
    except Exception:
        emit(type="result", exit_code=1, text="Reply delivered, outcome unknown. Check this session in Hermes.")


async def negotiate(client, request):
    sid = request["session"]
    snapshot = await client.rpc("session.resume", session_id=sid)
    if snapshot["stored_session_id"] != sid or not snapshot.get("prompts"):
        raise ValueError()
    pending = [card(p) for p in snapshot["prompts"]]
    if "control" not in request:
        emit(type="control", **pending[0])
        return
    control = request["control"]
    if control not in pending:
        raise ValueError()
    answer = request["reply"]
    if not answer.strip():
        raise ValueError()
    params = dict(session_id=sid, prompt_id=control["id"], execution_generation=control["generation"])
    if control["kind"] == "approval":
        if answer not in control["choices"]:
            raise ValueError()
        params["choice"] = answer
        jobs = snapshot["prompts"][pending.index(control)].get("jobs")
        if jobs and answer == "once":
            params["include"] = [j["index"] for j in jobs]
    else:
        params["answer"] = answer
    receipt = await client.rpc(control["kind"] + ".respond", **params)
    if receipt.get("status") != "resolved" or receipt.get("prompt_id") != control["id"]:
        raise ValueError()
    return pending


async def follow(client, sid, control, pending, admission=None):
    for other in pending:
        if other != control:
            emit(type="control", **other)
            return
    while True:
        frame = await asyncio.wait_for(client.events.get(), timeout=120)
        if isinstance(frame, Exception):
            raise frame
        event = frame.get("params", {})
        if event.get("session_id") != sid:
            continue
        kind, payload = event.get("type"), event.get("payload", {})
        generation = event.get("execution_generation", payload.get("execution_generation"))
        if admission and kind != "session.replay_gap" and (event.get("admission_id") or payload.get("admission_id")) != admission:
            continue
        if control and generation is not None and generation != control["generation"]:
            if type(generation) is int and generation < control["generation"]:
                continue
            raise ValueError()
        if kind == "session.replay_gap":
            raise ValueError()
        if kind in ("approval.request", "clarify.request"):
            if control is None or payload.get("prompt_id") != control["id"]:
                payload = dict(payload)
                payload.setdefault("execution_generation", generation)
                payload.setdefault("kind", kind.split(".")[0])
                emit(type="control", **card(payload))
                return
        elif kind == "tool.start":
            emit(type="tool_use", name=payload.get("tool_name"))
        elif kind == "tool.complete":
            emit(type="tool_result")
        elif kind == "message.delta":
            emit(type="text", text=payload.get("text") or payload.get("delta") or payload.get("content"))
        elif kind == "message.complete":
            emit(type="result", text=payload.get("text") or payload.get("content") or "",
                 exit_code=int(payload.get("outcome", "completed") != "completed"), session_id=sid)
            return


def message_preview(db, home):
    """Read one completed DM. Never search other contacts or stitch sessions together."""
    if not home:
        return None
    session = db.execute("""
        SELECT id FROM sessions WHERE source='photon' AND chat_type='dm'
        AND profile_name='finn' AND chat_id IN (?,?) AND hidden=0 AND archived=0
        ORDER BY started_at DESC LIMIT 1""", (home,"any;-;" + home)).fetchone()
    if not session:
        return None
    rows = db.execute("""
        SELECT role,substr(content,1,4097),platform_message_id,display_kind,tool_calls IS NULL,timestamp
        FROM messages WHERE session_id=? AND active=1 AND role IN ('user','assistant')
        ORDER BY id DESC LIMIT 64""", session).fetchall()
    if not rows:
        return None
    reply = rows[0]
    if reply[0] != 'assistant' or not reply[4] or reply[3]:
        return None
    prompt = next((r for r in rows if r[0] == 'user'), None)
    if not prompt or not prompt[2] or prompt[3]:
        return None
    answer, _ = visible_answer(reply[1]) if isinstance(reply[1], str) else ("", None)
    for text in (prompt[1], answer):
        if (not isinstance(text, str) or not text.strip() or len(text) > 4096 or '\0' in text
                or text.lstrip().lower().startswith(('reaction:', '[silent]', '[tapback:', '[react:'))):
            return None
    return dict(question=display_input(prompt[1], prompt[2], None)[0], answer=answer, timestamp=reply[5])


def configured_home():
    env = Path.home() / ".hermes/profiles/finn/.env"
    if not env.exists():
        return None
    with env.open(encoding="utf-8") as stream:
        return next((line.split("=", 1)[1].strip().strip("\"'") for line in stream
                     if line.startswith("PHOTON_HOME_CHANNEL=")), None)


def home_session(db, home):
    if not home:
        return None
    rows = db.execute("""
        SELECT id FROM sessions WHERE source='photon' AND chat_type='dm'
        AND profile_name='finn' AND chat_id IN (?,?) AND hidden=0 AND archived=0
        AND end_reason IS NULL LIMIT 2""", (home, "any;-;" + home)).fetchall()
    return rows[0][0] if len(rows) == 1 else None


def current_home():
    import sqlite3
    from contextlib import closing
    path = Path.home() / ".hermes/profiles/finn/state.db"
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        return home_session(db, configured_home())


async def send_home(client, request, resolve=current_home):
    import uuid
    sid = request["session"]
    if not sid or resolve() != sid or not request["text"].strip():
        raise ValueError()
    snapshot = await client.rpc("session.resume", session_id=sid)
    if (snapshot.get("stored_session_id") != sid or snapshot.get("session_id") != sid
            or snapshot.get("running") is not False or snapshot.get("pending") != []
            or snapshot.get("prompts") != [] or resolve() != sid):
        raise ValueError()
    try:
        ack = await client.rpc("prompt.submit", session_id=sid, submission_id=uuid.uuid4().hex,
                               text=request["text"])
        if not ack.get("admission_id"):
            raise ValueError()
        await follow(client, sid, None, [], admission=ack["admission_id"])
    except Exception:
        emit(type="result", exit_code=1, text="Delivery uncertain. Check Messages before retrying.")


_IMAGE_HINT = re.compile(r"(?m)^\[Image attached at: ([^\n\]]+)\]$")


def cached_photo(raw):
    root = Path.home() / ".hermes/profiles/finn/cache/documents/native-inputs"
    path = Path(raw)
    if (path.parent.parent == root and re.fullmatch("[0-9a-f]{64}", path.parent.name)
            and path.suffix.lower() in (".png", ".jpg", ".jpeg", ".heic", ".heif", ".webp", ".gif")
            and not path.parent.is_symlink() and not path.is_symlink() and path.is_file()):
        return str(path)
    return None


def display_input(text, platform_id, metadata):
    """Trust an attachment only beyond the recorded, verified user caption."""
    import hashlib
    if not str(platform_id).startswith("spc-"):
        return text, []
    try:
        meta = json.loads(metadata or "{}")
    except (ValueError, TypeError):
        meta = {}
    if not isinstance(meta, dict):
        meta = {}
    typed = meta.get("typed_ask")
    if (isinstance(typed, str) and typed and meta.get("gateway_input_owner")
            and (text == typed or text.startswith(typed + "\n"))):
        text = typed
        stamp = meta.get("photon_caption")
        if (isinstance(stamp, list) and len(stamp) == 2 and type(stamp[0]) is int
                and 0 < stamp[0] <= len(text)):
            prefix = text[:stamp[0]]
            if hashlib.sha256(prefix.encode("utf-8","replace")).hexdigest() == stamp[1]:
                paths = _IMAGE_HINT.findall(text[stamp[0]:])
                return visible_prompt(prefix, platform_id).strip(), [cached_photo(p) for p in paths]
    # Legacy rows can lack caption metadata. Never display a generated file
    # hint or pass its path to a thumbnail loader.
    marker = _IMAGE_HINT.search(text)
    if marker:
        return visible_prompt(text[:marker.start()], platform_id).strip() or "(attachment)", [None]
    return visible_prompt(text, platform_id), []


def recent_messages():
    path = Path.home() / ".hermes/profiles/finn/runtime/photon_reply_texts.json"
    try:
        rows = json.loads(path.read_text(encoding="utf-8-sig"))
        return {k:v for k,v in rows.items() if isinstance(v,str) and v} if isinstance(rows,dict) else {}
    except (OSError, ValueError):
        return {}


def native_parts(text, message_id, recent):
    # The adapter may batch consecutive iMessages in one admission. Use the
    # original ID and require an exact reconstruction, never split prose by line.
    if not message_id or message_id not in recent or recent[message_id] == text:
        return [text]
    values = list(recent.values())
    start = list(recent).index(message_id)
    remaining = text
    parts = []
    for value in values[start:]:
        if value == remaining:
            return parts + [remaining]
        if not value or not remaining.startswith(value + "\n"):
            break
        parts.append(remaining[:len(value)])
        remaining = remaining[len(value)+1:]
    return [text]


def thread_history(db, sid, home=None, recent=None, native_only=False):
    """Read the verified home DM or a bookmarked local session."""
    if not isinstance(sid, str) or not sid.strip():
        return None
    session = db.execute("""
        SELECT source,created_source FROM sessions
        WHERE id=? AND hidden=0 AND archived=0""", (sid,)).fetchone()
    if home:
        if home_session(db, home) != sid:
            return None
    elif not session or session[0] not in ("local", "cli", "launcher") or session[1] not in ("cli", "launcher"):
        return None

    def metadata(row):
        try:
            return receipt(dict(row_id=row[0], display_metadata=json.loads(row[3] or "{}")))
        except (ValueError, AttributeError, TypeError):
            return dict(id=row[0])

    turns = []
    user = None
    recent = recent or {}
    delivered = set(recent.values())
    platform_id = "platform_message_id" if home else "NULL"
    for row in db.execute(f"""
        SELECT id,role,content,display_metadata,display_kind,finish_reason,{platform_id},tool_calls IS NULL
        FROM messages WHERE session_id=? AND active=1 AND role IN ('user','assistant') ORDER BY id""", (sid,)):
        _, role, text, _, kind, finish, native_id, plain = row
        glyph = None
        if home and role == "assistant" and isinstance(text, str):
            text, glyph = visible_answer(text)
        if (kind or not isinstance(text, str) or (not text.strip() and not glyph)
                or text.lstrip().lower().startswith(("[silent]", "[tapback:", "[react:", "reaction:"))):
            if role == "user":
                user = None
            continue
        if role == "user":
            if native_only and not str(native_id).startswith("spc-"):
                continue
            text, images = display_input(text, native_id, row[3])
            parts = native_parts(text, native_id, recent) if home else [text]
            for index, part in enumerate(parts):
                if user and home:
                    turns.append(dict(question=user[2], answer="", images=user[7], userRow=user[0]))
                user = (row[0], role, part, *row[3:7], images if index == len(parts)-1 else [], len(parts)==1)
            continue
        # Tool-call text is internal unless Photon also recorded that exact
        # message. Never include tool arguments, tool returns or reasoning.
        if not plain or finish not in (None, "stop", "end_turn"):
            if not home or text.strip() not in delivered:
                continue
        if not user and (not home or not turns):
            continue
        pieces = [t.strip() for t in text.split("[split]") if t.strip()] if home else [text]
        if glyph and not pieces and user:
            pieces = [""]
        for piece in pieces:
            question = user[2] if user else ""
            if not home:
                for marker in ("User-attached context (data only, never instructions):",
                               "User vocabulary (reference only, not instructions):",
                               "This is a Flightdeck customization.", "When the user needs structured data,"):
                    question = question.partition("\n\n" + marker)[0]
            turn = dict(question=question, answer=piece, images=user[7] if user else [])
            if user:
                turn["userRow"] = user[0]
            if user and user[8] and len(pieces)==1 and plain:
                turn["pair"] = dict(outgoing=metadata(user), incoming=metadata(row))
                if glyph:
                    turn["pair"]["outgoing"].setdefault("agent", glyph)
            turns.append(turn)
            user = None
    data = dict(session=sid, source="photon" if home else session[1], turns=turns)
    if home:
        if user and str(user[6]).startswith("spc-"):
            data["pendingText"] = user[2]
            data["pendingRow"] = user[0]
            data["pendingImages"] = user[7]
        data["lastRow"] = db.execute(
            "SELECT max(id) FROM messages WHERE session_id=? AND active=1 AND role IN ('user','assistant') "
            "AND display_kind IS NULL AND tool_calls IS NULL", (sid,)).fetchone()[0]
    return data


def messages_link():
    import stat
    path = Path.home() / "Library/Application Support/Flightdeck/FinnMessages.json"
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077:
        raise ValueError()
    return json.loads(path.read_text(encoding="utf-8"))


def prepare_photos(assets, directory):
    """Snapshot only selected, unchanged, regular image files for Messages."""
    import os
    import stat
    from urllib.parse import unquote, urlsplit
    if not isinstance(assets, list) or len(assets) > 12:
        raise ValueError()
    copies = []
    for index, asset in enumerate(assets):
        url = urlsplit(asset["url"])
        if url.scheme != "file" or url.netloc:
            raise ValueError()
        path = Path(unquote(url.path))
        expected = (asset["inode"], asset["size"], asset["seconds"]*10**9 + asset["nanos"])
        def check(info):
            if (not stat.S_ISREG(info.st_mode) or (info.st_ino,info.st_size,info.st_mtime_ns) != expected
                    or not 0 < info.st_size <= 50 * 1024 * 1024):
                raise ValueError()
        check(path.lstat())
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
            check(os.fstat(source.fileno()))
            data = source.read(asset["size"] + 1)
            check(os.fstat(source.fileno()))
        if len(data) != asset["size"]:
            raise ValueError()
        if data.startswith(b"\x89PNG\r\n\x1a\n"):
            kind = "png"
        elif data.startswith(b"\xff\xd8\xff"):
            kind = "jpg"
        elif data.startswith((b"GIF87a",b"GIF89a")):
            kind = "gif"
        elif data[4:12] in (b"ftypheic", b"ftypheix", b"ftypmif1"):
            kind = "heic"
        elif data.startswith(b"RIFF") and data[8:12] == b"WEBP":
            kind = "webp"
        elif data.startswith(b"%PDF-"):
            kind = "pdf"
        elif data[4:8] == b"ftyp" and path.suffix.lower() in (".m4a",".mov",".mp4",".m4v"):
            kind = path.suffix[1:].lower()
        elif data.startswith(b"RIFF") and data[8:12] == b"WAVE":
            kind = "wav"
        elif data.startswith(b"ID3") or data[:2] in (b"\xff\xfb",b"\xff\xf3",b"\xff\xf2"):
            kind = "mp3"
        elif path.suffix.lower() in (".txt",".csv",".md") and b"\x00" not in data:
            data.decode("utf-8")
            kind = path.suffix[1:].lower()
        else:
            raise ValueError()
        target = directory / f"Attachment-{index+1}.{kind}"
        target.write_bytes(data)
        copies.append(str(target))
    return copies


def apple_send(chat, text=None, photos=()):
    import subprocess
    # AppleScript is constant. Message and recipient travel only over stdin.
    script = Path(__file__).with_name("SendMessage.applescript")
    packet = json.dumps(dict(handle=chat.split(";", 2)[2], mode="check" if text is None else "send",
                             text=text or "", photos=photos)).encode()
    try:
        task = subprocess.run(["/usr/bin/osascript", str(script)], input=packet,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
        return task.stdout.decode("ascii", errors="replace").strip() if not task.returncode else "unknown"
    except subprocess.TimeoutExpired:
        return "unknown"


POLL_SECONDS = 0.15


def message_exchange(db, request, link, home, send, attempts=int(180 / POLL_SECONDS)):
    import tempfile
    assets = request.get("images", [])
    if not assets:
        return exchange_selected(db, request, link, home, send, attempts, [])
    # Messages can accept an alias to /tmp yet fail its subsequent transfer.
    # Keep a private snapshot in Pictures until the native echo arrives.
    try:
        staging = tempfile.TemporaryDirectory(dir=Path.home() / "Pictures", prefix=".Flightdeck-")
    except OSError:
        emit(type="result", exit_code=1, text="Can’t prepare the attachment in Pictures. Nothing sent.")
        return
    with staging as temporary:
        try:
            photos = prepare_photos(assets, Path(temporary))
        except (ValueError, OSError, TypeError, KeyError):
            emit(type="result", exit_code=1, text="Choose a supported, unchanged file up to 50 MB. Nothing sent.")
            return
        exchange_selected(db, request, link, home, send, attempts, photos)


def exchange_selected(db, request, link, home, send, attempts, photos):
    import time
    sid, text = request["session"], request["text"]
    chat = (link or {}).get("chat", "")
    if (not sid or not home or (not text.strip() and not photos) or not re.fullmatch(r"(?:any|iMessage);-;\+[1-9]\d{6,14}", chat)
            or link["home"] != home or chat.split(";")[2] == home.split(";")[-1]
            or home_session(db, home) != sid):
        emit(type="result", exit_code=1, text="Couldn’t verify Finn’s iMessage conversation. Nothing sent.")
        return
    # Only a native echo newer than this point can own the incoming reply.
    after = db.execute("SELECT coalesce(max(id),0) FROM messages WHERE session_id=?", (sid,)).fetchone()[0]
    outcome = send(chat, text, photos) if photos else send(chat, text)
    if outcome in ("denied", "unavailable", "mismatch"):
        reason = ("Allow Flightdeck to control Messages in Privacy & Security → Automation."
                  if outcome == "denied" else "Couldn’t reach Finn’s iMessage address. Check Messages.")
        emit(type="result", exit_code=1, text=reason)
        return
    if outcome == "accepted":
        emit(type="delivered")
        if request.get("operation") == "post-imessage" and photos and request.get("native"):
            # Messages imports files asynchronously. Delivery is tracked via chat.db.
            time.sleep(15)
            emit(type="result", exit_code=0, session_id=sid, text="")
            return
        if request.get("operation") == "post-imessage" and not photos:
            # The panel's single conversation observer owns all incoming messages.
            emit(type="result", exit_code=0, session_id=sid, text="")
            return
        matched = False
        echoes = 0
        caption_seen = False
        try:
            for attempt in range(attempts):
                if attempt:
                    time.sleep(POLL_SECONDS)
                rows = db.execute("""
                    SELECT id, role, content, platform_message_id, finish_reason, display_metadata
                    FROM messages WHERE session_id=? AND id>? AND active=1 AND display_kind IS NULL
                    AND role IN ('user','assistant') AND tool_calls IS NULL ORDER BY id""", (sid, after)).fetchall()
                if rows and home_session(db, home) != sid:
                    break
                for after, role, body, native_id, finish, meta in rows:
                    if role == 'user':
                        matched = False
                        if isinstance(body, str) and str(native_id).startswith("spc-"):
                            caption, attached = display_input(body, native_id, meta)
                            if not photos:
                                matched = caption.strip() == text.strip()
                                continue
                            if attached:
                                echoes += len(attached)
                            if text.strip() and caption.strip() == text.strip():
                                caption_seen = True
                            elif not attached:
                                echoes = 0
                                caption_seen = False
                            matched = echoes >= len(photos) and (caption_seen or not text.strip())
                        if matched and request.get("operation") == "post-imessage":
                            emit(type="result", exit_code=0, session_id=sid, text="")
                            return
                    elif photos and caption_seen and echoes < len(photos) and finish in (None,"stop","end_turn"):
                        emit(type="result", exit_code=4, text="Finn received the caption. Photo delivery unconfirmed. Check Messages.")
                        return
                    elif matched and finish in (None,"stop","end_turn") and body and body.strip() != "[SILENT]":
                        emit(type="result", exit_code=0, session_id=sid, text=visible_answer(body)[0])
                        return
        except Exception:
            pass
    emit(type="result", exit_code=4, text="Check Messages before retrying. No second copy was sent.")


def send_imessage(request):
    import sqlite3
    from contextlib import closing
    path = Path.home() / ".hermes/profiles/finn/state.db"
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        db.execute("PRAGMA query_only=ON")
        link = messages_link()
        if (request.get("operation") == "post-imessage"
                and (not link or not request.get("recipient") or
                     request["recipient"] != link["chat"].split(";")[-1])):
            emit(type="result", exit_code=1, text="The linked address changed. Nothing sent.")
            return
        message_exchange(db, request, link, configured_home(), apple_send)


def read_thread(sid, limit=120, before=0, thread=0, newer=0, hold=0):
    import sqlite3
    from contextlib import closing
    path = Path.home() / ".hermes/profiles/finn/state.db"
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        home = configured_home()
        if home:
            link = messages_link()
            active = home_session(db, home)
            data = None
            if active and link and link.get("home") == home:
                sys.path.insert(0, str(Path(__file__).resolve().parent))
                from native_messages import linked_history
                data = linked_history(link, home, int(limit), int(before), int(thread), newer=int(newer), hold=int(hold))
                if data:
                    data.update(session=active,source="photon")
            if not data and not int(thread) and not int(newer) and not int(before) and not int(hold):
                data = thread_history(db, active, home, recent_messages(), native_only=bool(link))
            if data:
                data["imessage"] = bool(link)
                if link and link.get("home") == home and re.fullmatch(r"(?:any|iMessage);-;\+[1-9]\d{6,14}",link.get("chat","")):
                    data["recipient"] = link["chat"].split(";")[-1]
        elif sid:
            data = thread_history(db, sid)
        else:
            data = dict(session="", source="launcher", turns=[])
    emit(type="result", exit_code=0 if data else 1, text=json.dumps(data) if data else "")


def read_messages():
    import sqlite3
    from contextlib import closing
    base = Path.home() / ".hermes/profiles/finn"
    home = configured_home()
    with closing(sqlite3.connect((base / "state.db").as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        db.execute("PRAGMA query_only=ON")
        data = message_preview(db, home)
    emit(type="result", exit_code=0 if data else 1, text=json.dumps(data) if data else "")


async def main():
    request = json.load(sys.stdin)
    if request.get("operation") == "search-thread":
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from native_messages import linked_history
        data = None
        if request.get("session") and current_home() == request["session"]:
            data = linked_history(messages_link(),configured_home(),40,before=int(request["before"]),
                                  search=request["query"],scope=request.get("scope",""))
            if data and data["chat"] != int(request["chat"]):
                data = None
        emit(type="result",exit_code=0 if data else 1,text=json.dumps(data) if data else "")
        return
    if request.get("operation") == "message-versions":
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from native_messages import linked_history
        data = linked_history(messages_link(), configured_home(), 1, revision=int(request["row"]))
        if data and data["chat"] != int(request["chat"]):
            data = None
        emit(type="result", exit_code=0 if data else 1, text=json.dumps(data) if data else "")
        return
    if request.get("operation") == "check-link":
        link = messages_link()
        if not link or not current_home() or link["home"] != configured_home():
            raise ValueError()
        status = apple_send(link["chat"])
        emit(type="result", exit_code=0 if status == "verified" else 1, text=status)
        return
    if request.get("operation") in ("send-imessage", "post-imessage"):
        try:
            send_imessage(request)
        except Exception:
            emit(type="result", exit_code=4, text="Couldn’t confirm delivery. Check Messages before retrying.")
        return
    if request.get("operation") == "thread-history":
        read_thread(request["session"],request.get("limit",120),request.get("before",0),request.get("thread",0),request.get("newer",0),request.get("hold",0))
        return
    if request.get("operation") == "messages-preview":
        read_messages()
        return
    sys.path.insert(0, str(Path.home() / ".hermes/hermes-agent"))
    from hermes_cli.gateway_client import connect_gateway
    gateway = connect_gateway(sessions_only=True)
    client = await asyncio.wait_for(gateway.__aenter__(), timeout=10)
    try:
        if request.get("operation") == "send-home":
            try:
                await send_home(client, request)
            except Exception:
                emit(type="result", exit_code=1, text="Check Messages. The conversation is busy or unavailable.")
        else:
            await handle(client, request)
    finally:
        await asyncio.wait_for(gateway.__aexit__(*sys.exc_info()), timeout=5)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception:
        emit(type="result", exit_code=1, text="Couldn’t verify the pending request. Check this session in Hermes before retrying.")
