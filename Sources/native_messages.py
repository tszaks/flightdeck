"""Read-only view of one previously linked, one-participant iMessage conversation."""
import re
import sqlite3
import stat
from contextlib import closing
from pathlib import Path

TAPBACKS = ("❤️","👍","👎","😂","‼️","❓")
PHONE = re.compile(r"(?:any|iMessage);-;(\+[1-9]\d{6,14})")


def plain_body(blob):
    # Extract only the first length-prefixed string. Never deserialize objects.
    if not isinstance(blob,bytes):
        return ""
    marker = blob.find(b"\x01+")
    if marker < 0 or marker > 1024 or marker+2 >= len(blob):
        return ""
    pos = marker+2
    size = blob[pos]
    pos += 1
    if size in (0x81,0x82):
        width = 2 if size == 0x81 else 4
        size = int.from_bytes(blob[pos:pos+width],"little")
        pos += width
    if size > 256*1024 or pos+size > len(blob):
        return ""
    try:
        return blob[pos:pos+size].decode("utf-8")
    except UnicodeError:
        return ""


class Typedstream:
    """Read the framing of an archived string into plain tuples.

    Class names stay inert bytes. Anything unfamiliar raises, and the caller
    falls back to unformatted text.
    """
    def __init__(self, blob):
        self.blob, self.pos = blob, 0
        self.strings, self.objects = [], []

    def take(self, count):
        if count < 0 or self.pos+count > len(self.blob):
            raise ValueError("truncated")
        self.pos += count
        return self.blob[self.pos-count:self.pos]

    def number(self, signed=True):
        head = self.take(1)
        if head[0] in (0x81,0x82):
            return int.from_bytes(self.take(2 if head[0] == 0x81 else 4),"little",signed=signed)
        if 0x80 <= head[0] < 0x92:
            raise ValueError("unexpected tag")
        return int.from_bytes(head,"little",signed=signed)

    def reference(self, table):
        index = self.number()+110
        if not 0 <= index < len(table):
            raise ValueError("bad reference")
        return table[index]

    def tag(self, value):
        if self.pos < len(self.blob) and self.blob[self.pos] == value:
            self.pos += 1
            return True
        return False

    def shared(self):
        if self.tag(0x85):
            return b""
        if self.tag(0x84):
            self.strings.append(self.take(self.number(signed=False)))
            return self.strings[-1]
        return self.reference(self.strings)

    def skip_class(self):
        # A chain of new classes ends at nil or an earlier class.
        while not self.tag(0x85):
            if not self.tag(0x84):
                self.reference(self.objects)
                return
            self.shared()
            self.number()
            self.objects.append(None)

    def value(self, kind, depth):
        if kind == "@":
            if self.tag(0x85):
                return None
            if not self.tag(0x84):
                return self.reference(self.objects)
            slot = len(self.objects)
            self.objects.append(None)
            self.skip_class()
            fields = []
            while not self.tag(0x86):
                fields.extend(self.group(depth+1))
            self.objects[slot] = fields
            return fields
        if kind == "+":
            return self.take(self.number(signed=False))
        if kind == "*":
            if self.tag(0x85):
                return None
            if not self.tag(0x84):
                return self.reference(self.objects)
            self.objects.append(self.shared())
            return self.objects[-1]
        if kind in "cCB":
            return self.take(1)[0]
        if kind in "fd" and self.tag(0x83):
            return self.take(4 if kind == "f" else 8)
        if kind in "sSiIlLqQfd":
            return self.number(signed=kind not in "SILQ")
        raise ValueError("unsupported type")

    def group(self, depth=0):
        if depth > 12 or len(self.objects) > 20000:
            raise ValueError("too deep")
        kinds = self.shared().decode("ascii")
        array = re.fullmatch(r"\[(\d{1,6})[cC]\]",kinds)
        if array:
            return [("[",self.take(int(array[1])))]
        return [(kind,self.value(kind,depth)) for kind in kinds]


STYLES = {b"__kIMTextBoldAttributeName":1, b"__kIMTextItalicAttributeName":2,
          b"__kIMTextUnderlineAttributeName":4, b"__kIMTextStrikethroughAttributeName":8,
          b"__kIMMentionConfirmedMention":1, b"__kIMCalendarEventAttributeName":16}


def text_styles(blob, raw):
    """UTF-16 ranges and a style mask, or nothing if the archive isn't fully understood."""
    if not isinstance(blob,bytes) or not any(name in blob for name in (b"__kIMText",b"__kIMMention",b"__kIMCalendar")):
        return []
    try:
        stream = Typedstream(blob)
        if stream.number() != 4 or stream.take(stream.number(signed=False)) != b"streamtyped":
            return []
        stream.number()
        fields = stream.group()[0][1]
        if fields[0][1][0][1].decode("utf-8") != raw:
            return []
        masks, styles, start, index = [], [], 0, 1
        while index < len(fields):
            (kind,number), (_,length) = fields[index:index+2]
            index += 2
            if kind != "i" or length <= 0 or not 1 <= number <= len(masks)+1:
                return []
            if number == len(masks)+1:
                # A count, then alternating string keys and values.
                entries = [value for _,value in fields[index][1]][1:]
                index += 1
                mask = 0
                for key,value in zip(entries[::2],entries[1::2]):
                    if key[0][1] in STYLES and value and value[-1][1]:
                        mask |= STYLES[key[0][1]]
                masks.append(mask)
            if masks[number-1]:
                styles.append([start,length,masks[number-1]])
            start += length
        return styles if start == utf16(raw) else []
    except (ValueError,IndexError,TypeError,AttributeError,KeyError,RecursionError):
        return []


def utf16(text):
    return len(text.encode("utf-16-le","surrogatepass"))//2


def segments(raw, styles):
    """Text runs in order, with None for each attachment. Style offsets are local to a run."""
    result, position = [], 0
    for run in re.findall(r"\ufffc|[^\ufffc]+",raw):
        if run == "\ufffc":
            result.append(None)
        elif run.strip():
            text = run.strip("\n")
            first = position+len(run)-len(run.lstrip("\n"))
            last = first+utf16(text)
            local = [[max(a,first)-first,min(a+n,last)-max(a,first),mask]
                     for a,n,mask in styles if a < last and a+n > first]
            result.append(dict(text=text,styles=local))
        position += utf16(run)
    return result


def interleaved(runs, count, reactions):
    """An explicit order, only when text comes before an attachment."""
    media = [index for index,run in enumerate(runs) if run is None]
    if len(media) != count or not any(run for run in runs[:media[-1] if media else 0]):
        return None
    order, part = [], 0
    for index,run in enumerate(runs):
        if run is None:
            order.append(dict(part=part))
            part += 1
        else:
            order.append(dict(run,badges="".join(
                glyph for target,glyph,_ in reactions if target.startswith(f"p:{index}/"))))
    return order


def local_asset(filename, size, root):
    """The verified path inside Messages' own folder, and its identity once it has downloaded."""
    if not filename:
        return None, None
    path = (Path.home()/filename[2:] if filename.startswith("~/") else Path(filename)).resolve()
    if not path.is_relative_to(root) or path == root:
        return None, None
    if path.is_file():
        info = path.lstat()
        if stat.S_ISREG(info.st_mode) and info.st_size >= max(1,size or 0):
            seconds, nanos = divmod(info.st_mtime_ns,10**9)
            return path, dict(url=path.as_uri(),inode=info.st_ino,size=info.st_size,seconds=seconds,nanos=nanos)
    return path, None


def transcription(info):
    import plistlib
    if not isinstance(info,bytes) or len(info) > 1048576 or b"audio-transcription" not in info:
        return None
    try:
        text = plistlib.loads(info).get("audio-transcription")
    except (ValueError,TypeError,AttributeError,OverflowError,RecursionError,plistlib.InvalidFileException):
        return None
    return text.strip()[:16384] or None if isinstance(text,str) else None


def rich_link(payload, previews):
    """Labels and image positions Messages already saved. Never a destination or a fetch."""
    import plistlib
    try:
        archive = plistlib.loads(payload,fmt=plistlib.FMT_BINARY)
        objects = archive["$objects"]

        def follow(value):
            return objects[value.data] if isinstance(value,plistlib.UID) else value

        def label(value, limit):
            value = follow(value)
            return " ".join(value.split())[:limit] if isinstance(value,str) and value != "$null" else ""

        def picture(value):
            value = follow(value)
            index = value.get("richLinkImageAttachmentSubstituteIndex") if isinstance(value,dict) else None
            return previews[index] if type(index) is int and 0 <= index < len(previews) else None

        root = follow(archive["$top"]["root"])
        details = follow(root["richLinkMetadata"])
        title = label(details.get("title"),300)
        if root.get("richLinkIsPlaceholder") or not title:
            return None
        return dict(title=title,summary=label(details.get("summary"),300),site=label(details.get("siteName"),80),
                    image=picture(details.get("image")),icon=picture(details.get("icon")))
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,OverflowError,RecursionError,
            plistlib.InvalidFileException):
        return None


EFFECTS = {"expressivesend.impact":"Slam","expressivesend.loud":"Loud","expressivesend.gentle":"Gentle",
           "expressivesend.invisibleink":"Invisible Ink","CKEchoEffect":"Echo","CKSpotlightEffect":"Spotlight",
           "CKHappyBirthdayEffect":"Balloons","CKConfettiEffect":"Confetti","CKHeartEffect":"Love",
           "CKLasersEffect":"Lasers","CKFireworksEffect":"Fireworks","CKShootingStarEffect":"Shooting Star",
           "CKSparklesEffect":"Celebration"}


def presentation(db, columns, ids):
    """Optional details that vary by macOS release, keyed by the rows on this page."""
    names = ("service","expressive_send_style_id","was_delivered_quietly","did_notify_recipient",
             "balloon_bundle_id")
    if not ids:
        return {}
    marks = ",".join("?" for _ in ids)
    chosen = ",".join(name if name in columns else "NULL" for name in names)
    payload = "CASE WHEN length(payload_data)<=1048576 THEN payload_data END" if "payload_data" in columns else "NULL"
    root = (Path.home()/"Library/Messages/Attachments").resolve()
    result = {}
    for rid,service,effect,quiet,notified,balloon,data in db.execute(
            f"SELECT rowid,{chosen},{payload} FROM message WHERE rowid IN ({marks})",tuple(ids)).fetchall():
        detail = {}
        if service in ("SMS","RCS"):
            detail["service"] = service
        name = next((label for key,label in EFFECTS.items() if (effect or "").endswith(key)),None)
        if name:
            detail["effect"] = name
        detail["quiet"] = bool(quiet and not notified)
        if balloon == "com.apple.messages.URLBalloonProvider" and data:
            previews = []
            for filename, in db.execute("""SELECT a.filename FROM message_attachment_join j
                    JOIN attachment a ON a.rowid=j.attachment_id
                    WHERE j.message_id=? AND a.hide_attachment=1 ORDER BY a.rowid LIMIT 64""",(rid,)):
                try:
                    previews.append(local_asset(filename,0,root)[1])
                except (OSError,ValueError,RuntimeError):
                    previews.append(None)
            link = rich_link(data,previews)
            if link:
                detail["link"] = link
        result[rid] = detail
    return result


def stickers(db, chat, keys, columns):
    """Stickers placed on, or sent as a Tapback to, a message on this page."""
    import plistlib
    if not keys or "sticker_user_info" not in columns:
        return {}
    root = (Path.home()/"Library/Messages/Attachments").resolve()
    marks = ",".join("?" for _ in keys)
    placed, reactions = [], {}
    for target,mine,kind,filename,size,info in db.execute(f"""
        SELECT m.associated_message_guid,m.is_from_me,m.associated_message_type,a.filename,a.total_bytes,a.sticker_user_info
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        LEFT JOIN message_attachment_join x ON x.message_id=m.rowid
        LEFT JOIN attachment a ON a.rowid=x.attachment_id
        WHERE j.chat_id=? AND m.associated_message_type IN (1000,2007,3007) AND coalesce(m.date_retracted,0)=0
          AND substr(m.associated_message_guid,instr(m.associated_message_guid,'/')+1) IN ({marks})
        ORDER BY j.message_date,j.message_id LIMIT 400""",(chat,*keys)):
        if kind != 1000:
            reactions.pop((target,mine),None)
        if kind == 3007:
            continue
        try:
            asset = local_asset(filename,size,root)[1]
        except (OSError,ValueError,RuntimeError):
            asset = None
        if not asset:
            continue
        if kind == 1000:
            place = dict(x=1.0,y=1.0,scale=0.45,rotation=0.0)
            try:
                saved = plistlib.loads(info) if isinstance(info,bytes) and len(info) < 65536 else {}
                values = [float(saved[name]) for name in ("sxs","sys","ssa","sro")]
                if all(abs(value) < 1000 for value in values):
                    place = dict(x=min(1.5,max(-0.5,values[0])),y=min(1.5,max(-0.5,values[1])),
                                 scale=min(1.5,max(0.15,values[2])),rotation=values[3])
            except (KeyError,ValueError,TypeError,OverflowError,RecursionError,plistlib.InvalidFileException):
                pass
            placed.append((target,dict(place,asset=asset)))
        else:
            reactions[(target,mine)] = dict(x=1.0,y=0.0,scale=0.2,rotation=0.0,asset=asset)
    result = {}
    for target,sticker in placed+[(target,sticker) for (target,_),sticker in reactions.items()]:
        result.setdefault(target.split("/")[-1],[]).append((target,sticker))
    return result


def sticker_parts(items, runs, count):
    """Point each sticker at an attachment, or at the text when it has no part."""
    result = []
    for target,sticker in items:
        found = re.fullmatch(r"p:(\d{1,6})/[^/]+",target)
        index = int(found[1]) if found else 0
        part = None
        if index < len(runs) and runs[index] is None:
            part = sum(run is None for run in runs[:index])
        elif not runs and count == 1:
            part = 0
        result.append(dict(sticker,part=part) if part is None or part < count else dict(sticker,part=None))
    return result


def media(db, row_id, watches, staged, columns):
    root = (Path.home()/"Library/Messages/Attachments").resolve()
    # Record even an empty join. Messages can commit the attachment after its bubble.
    watch = dict(message=row_id, records=[], pending={})
    watches.append(watch)
    transfer = "a.transfer_name" if "transfer_name" in columns else "NULL"
    details = "a.user_info" if "user_info" in columns else "NULL"
    for aid, filename, kind, state, size, name, info in db.execute(f"""
        SELECT a.rowid,a.filename,a.mime_type,a.transfer_state,a.total_bytes,{transfer},{details} FROM message_attachment_join j
        JOIN attachment a ON a.rowid=j.attachment_id WHERE j.message_id=? AND a.hide_attachment=0
        ORDER BY a.rowid
    """, (row_id,)):
        watch["records"].extend([aid, state or 0, size or 0, len(filename or ""), len(kind or "")])
        # Only expose the ordinal and type used by prepare_photos, never a source path.
        if staged is not None:
            match = re.fullmatch(r"Attachment-([1-9]|1[0-2])\.([a-z0-9]+)", name or Path(filename or "").name)
            if match:
                staged.append(dict(number=int(match[1]),kind=match[2],size=size))
        path = asset = None
        try:
            path, asset = local_asset(filename,size,root)
            if path and not asset:
                watch["pending"][str(path)] = max(1,size or 0)
        except (OSError, ValueError, RuntimeError):
            path = asset = None
        yield dict(path=str(path) if asset else None, mime=kind or "application/octet-stream",attachmentID=aid,
                   name=path.name if path else "Attachment",asset=asset,transcript=transcription(info))


def message_text(text, blob, retracted):
    return "Message unsent" if retracted else (text or plain_body(blob)).replace("\ufffc","").strip("\n")


def resolve_thread(db, chat, anchor):
    """Follow a row ID only within the selected DM, including the parent lookup."""
    row = db.execute("""
        SELECT coalesce(nullif(m.thread_originator_guid,''),m.guid)
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.rowid=? AND m.item_type=0 AND m.is_system_message=0
          AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
        """,(chat,anchor)).fetchone()
    if not row or not row[0]:
        return None
    parent = db.execute("""
        SELECT m.rowid FROM message m JOIN chat_message_join j ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.guid=? AND m.item_type=0 AND m.is_system_message=0
          AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
        """,(chat,row[0])).fetchall()
    return row[0] if len(parent)==1 else None


def related(db, chat, rows):
    """A page boundary is not a boundary for message relationships."""
    keys = {r[1] for r in rows if not 1000 <= (r[9] or 0) < 4000}
    parents = {r[12] for r in rows if r[12]} - keys
    quotes, counts, reactions, revisions = {}, {}, {}, {}
    if parents:
        marks = ",".join("?" for _ in parents)
        for rid,key,text,blob,retracted,edited in db.execute(f"""
            SELECT m.rowid,m.guid,m.text,substr(m.attributedBody,1,263168),m.date_retracted,m.date_edited
            FROM message m JOIN chat_message_join j ON m.rowid=j.message_id
            WHERE j.chat_id=? AND m.guid IN ({marks}) AND m.item_type=0 AND m.is_system_message=0
              AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
            """,(chat,*parents)):
            retracted = retracted or (edited and summary(db,chat,rid).get("rp"))
            quotes[key] = (rid,(message_text(text,blob,retracted) or "Attachment")[:120])
    if keys:
        marks = ",".join("?" for _ in keys)
        counts = dict(db.execute(f"""
            SELECT m.thread_originator_guid,count(*) FROM message m
            JOIN chat_message_join j ON m.rowid=j.message_id
            WHERE j.chat_id=? AND m.thread_originator_guid IN ({marks}) AND m.guid<>m.thread_originator_guid
              AND m.item_type=0 AND m.is_system_message=0
              AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
            GROUP BY m.thread_originator_guid""",(chat,*keys)))
        # A Tapback may have been added or removed much later than its target.
        # Use the part identifier as well as sender when applying removals.
        for row_id,target,mine,kind,emoji in db.execute(f"""
            SELECT m.rowid,m.associated_message_guid,m.is_from_me,m.associated_message_type,m.associated_message_emoji
            FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
            WHERE j.chat_id=? AND m.associated_message_type BETWEEN 2000 AND 3999
              AND substr(m.associated_message_guid,instr(m.associated_message_guid,'/')+1) IN ({marks})
            ORDER BY j.message_date,j.message_id""",(chat,*keys)):
            code = kind % 1000
            glyph = TAPBACKS[code] if code < len(TAPBACKS) else emoji
            if mine:
                key = target.split("/")[-1]
                revisions[key] = max(row_id, revisions.get(key, 0))
            ident = (target,mine)
            if kind < 3000 and glyph:
                reactions[ident] = glyph
            elif not glyph or reactions.get(ident) == glyph:
                reactions.pop(ident,None)
    badges = {}
    for (target,mine),glyph in reactions.items():
        key = target.split("/")[-1]
        badges.setdefault(key, []).append((target, glyph, bool(mine)))
    return quotes,counts,badges,revisions


def message_parts(raw, items, reactions):
    """Preserve attachment order even though photos and documents use separate preview arrays."""
    parts = []
    indices = {"photo": 0, "file": 0}
    for item in items:
        kind = "photo" if item["mime"].startswith("image/") else "file"
        part = {kind: indices[kind], "badges": ""}
        if item.get("asset"):
            part["asset"] = item["asset"]
            part["attachmentID"] = item["attachmentID"]
        parts.append(part)
        indices[kind] += 1
    if not items:
        owned = [glyph for _, glyph, mine in reactions if mine]
        return parts, "".join(glyph for _, glyph, _ in reactions), "", owned[0] if len(owned) == 1 else None

    # A text run is one part, each object replacement marker is another.
    # A bare attachment has no text run and sometimes no marker.
    layout = []
    for run in re.findall(r"\ufffc|[^\ufffc]+", raw):
        if run == "\ufffc":
            layout.append("media")
        elif run.strip():
            layout.append("text")
    if layout.count("media") != len(parts):
        layout = []
    caption = group = ""
    owned = []
    for target, glyph, mine in reactions:
        part = re.fullmatch(r"p:(\d{1,6})/[^/]+", target)
        index = int(part[1]) if part else -1
        if len(parts) == 1 and not raw.strip() and index in (-1, 0):
            media = parts[0]
        elif not 0 <= index < len(layout):
            group += glyph
            continue
        elif layout[index] == "text":
            caption += glyph
            if mine:
                owned.append(glyph)
            continue
        else:
            media = parts[layout[:index].count("media")]
        media["badges"] += glyph
        if mine:
            media["myTapback"] = glyph if "myTapback" not in media else None
    return parts, caption, group, owned[0] if len(owned) == 1 else None


def verified_chat(db, guid):
    match = PHONE.fullmatch(guid)
    if not match:
        return None
    handles = db.execute("""SELECT c.rowid,h.id FROM chat c JOIN chat_handle_join j ON j.chat_id=c.rowid
        JOIN handle h ON h.rowid=j.handle_id WHERE c.guid=? LIMIT 2""",(guid,)).fetchall()
    if len(handles)!=1 or handles[0][1] != match[1]:
        return None
    return handles[0][0]


def summary(db, chat, row_id):
    # Only interpret the metadata of one verified row, never unarchive objects.
    import plistlib
    try:
        result = db.execute("""
            SELECT m.message_summary_info FROM message m
            JOIN chat_message_join j ON m.rowid=j.message_id
            WHERE j.chat_id=? AND m.rowid=? AND length(m.message_summary_info)<=1048576
            """, (chat, row_id)).fetchone()
        if not result or not isinstance(result[0], bytes) or not result[0].startswith(b"bplist00"):
            return {}
        info = plistlib.loads(result[0],fmt=plistlib.FMT_BINARY)
        return info if isinstance(info,dict) else {}
    except (sqlite3.OperationalError,ValueError,TypeError,OverflowError,RecursionError,plistlib.InvalidFileException):
        return {}


def revisions(db, guid, row_id):
    """Fetch older versions only on the user's explicit request."""
    import math
    chat = verified_chat(db, guid)
    if not chat or type(row_id) is not int or row_id <= 0:
        return None
    row = db.execute("""
        SELECT m.text,substr(m.attributedBody,1,263168),m.date,m.date_edited,m.is_from_me
        FROM message m JOIN chat_message_join j ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.rowid=? AND m.date_edited>0 AND coalesce(m.date_retracted,0)=0
          AND m.item_type=0 AND m.is_system_message=0
          AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
        """,(chat,row_id)).fetchone()
    if not row:
        return None
    info = summary(db,chat,row_id)
    edits = info.get("ec")
    if info.get("rp") or not isinstance(edits,dict) or len(edits)!=1:
        return None
    entries = next(iter(edits.values()))
    if not isinstance(entries,list) or not 2 <= len(entries) <= 6:
        return None
    versions = []
    for item in entries:
        if not isinstance(item,dict):
            return None
        text = plain_body(item.get("t")).replace("\ufffc","").strip("\n")
        when = item.get("d")
        if not text or type(when) not in (int,float) or not math.isfinite(when) or when < 0:
            return None
        date = when+978307200
        if versions and date < versions[-1]["date"]:
            return None
        versions.append(dict(body=text,date=date))
    if (versions[-1]["body"] != message_text(row[0],row[1],False) or
            not row[2] or abs(entries[0]["d"]-row[2]/1e9) >= 1 or
            abs(entries[-1]["d"]-row[3]/1e9) >= 1):
        return None
    return dict(id=row_id, chat=chat, outgoing=bool(row[4]), versions=versions)


def forward_window(db, chat, start, limit):
    """Resolve the adjacent window in the same transaction as its transcript."""
    point = db.execute("SELECT message_date FROM chat_message_join WHERE chat_id=? AND message_id=?",
                       (chat, start)).fetchone()
    if not point:
        return None
    # Sort by the chat timestamp as well as row ID, just like backward paging.
    # Only read keys here. A final partial page overlaps the live page.
    rows = db.execute("""
        SELECT j.message_id,coalesce(m.associated_message_type,0)
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        WHERE j.chat_id=? AND (j.message_date,j.message_id) >= (?,?)
          AND m.is_system_message=0 AND m.item_type=0
        ORDER BY j.message_date,j.message_id
        """,(chat,point[0],start))
    ids = set()
    for rid, kind in rows:
        if not ids and 1000 <= kind < 4000:
            continue
        if len(ids) == limit:
            return rid, ids
        ids.add(rid)
    return 0, ids


def history(db, guid, limit=120, before=0, thread=0, newer=0, hold=0):
    chat = verified_chat(db, guid)
    if not chat:
        return None
    limit = max(1,min(limit,2000))
    # A refresh while reading the live page can race a whole batch of texts.
    # Freeze at the first arrival, retaining the prior window and its edits.
    if hold:
        if before or thread or newer or hold < 0:
            return None
        first = db.execute("""
            SELECT m.rowid FROM message m JOIN chat_message_join j ON j.message_id=m.rowid
            WHERE j.chat_id=? AND j.message_id>? AND m.is_system_message=0 AND m.item_type=0
              AND m.is_from_me=0 AND coalesce(m.date_retracted,0)=0
              AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999
            ORDER BY j.message_date,j.message_id LIMIT 1""",(chat,hold)).fetchone()
        if first:
            before = first[0]
    forward_ids = set()
    if newer:
        if before or thread:
            return None
        forward = forward_window(db,chat,newer,limit)
        if forward is None:
            return None
        before, forward_ids = forward
    args = [chat]
    boundary = ""
    if thread:
        root = resolve_thread(db,chat,thread)
        if not root or before:
            return None
        boundary = "AND (m.guid=? OR m.thread_originator_guid=?)"
        args.extend([root,root])
        limit = 2000
    if before:
        point = db.execute("SELECT message_date FROM chat_message_join WHERE chat_id=? AND message_id=?",
                           (chat,before)).fetchone()
        if not point:
            return None
        boundary = "AND (j.message_date,j.message_id) < (?,?)"
        args.extend((point[0],before))
    columns = {column[1] for column in db.execute("PRAGMA table_info(message)")}
    scheduling = ("(m.schedule_type>0 AND m.schedule_state>0)"
                  if {"schedule_type", "schedule_state"} <= columns else "0")
    # A link preview is saved after its bubble. Its size is enough to notice.
    preview = "length(m.payload_data)" if "payload_data" in columns else "0"
    page_sql = f"""
        SELECT m.rowid,m.guid,m.text,substr(m.attributedBody,1,263168),m.is_from_me,m.date,m.date_read,
            m.is_delivered,m.error,m.associated_message_type,m.associated_message_guid,m.associated_message_emoji,
            m.thread_originator_guid,m.date_edited,m.date_retracted,m.cache_has_attachments,m.is_sent,{scheduling},{preview}
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.is_system_message=0 AND m.item_type=0
        {boundary} {{filter}}
        ORDER BY j.message_date DESC,j.message_id DESC LIMIT ?
        """
    raw = db.execute(page_sql.format(filter=""),(*args,limit+1)).fetchall()
    rows = raw
    # A burst of Tapbacks can fill a raw window without a single bubble.
    # Keep the raw snapshot for the live watcher, but page over actual messages.
    if not thread and raw and all(1000 <= (row[9] or 0) < 4000 for row in raw[:limit]):
        rows = db.execute(page_sql.format(filter="AND coalesce(m.associated_message_type,0) NOT BETWEEN 1000 AND 3999"),
                          (*args,limit+1)).fetchall()
    if thread and len(rows)>limit:
        return None
    by_id, counts, badges, reaction_revisions = related(db,chat,rows[:limit])
    # Capture the same read transaction as the visible history. Include quoted
    # parents outside this page so an unsent original cannot linger in a quote.
    history_watch = None
    ids = {value[0] for value in by_id.values()}
    if before or thread or rows is not raw:
        ids.update(row[0] for row in rows[:limit])
    if ids:
        through = db.execute("SELECT max(message_id) FROM chat_message_join WHERE chat_id=?",
                             (chat,)).fetchone()[0]
        marks = ",".join("?" for _ in ids)
        metadata = db.execute(f"""
            SELECT rowid,date_edited,date_retracted,date_read,is_delivered,error,is_sent,cache_has_attachments
            FROM message WHERE rowid IN ({marks}) ORDER BY rowid
            """, tuple(ids))
        history_watch = dict(through=through,rows=[int(v or 0) for row in metadata for v in row])
    turns, watches = [], []
    attachment_columns = {column[1] for column in db.execute("PRAGMA table_info(attachment)")}
    details = presentation(db,columns,[row[0] for row in rows[:limit]])
    placed = stickers(db,chat,{row[1] for row in rows[:limit] if not 1000 <= (row[9] or 0) < 4000},attachment_columns)
    for row in reversed(rows[:limit]):
        rid,key,text,blob,mine,date,read,delivered,error,kind,target,emoji,parent,edited,retracted,files,sent,scheduled,_ = row
        if kind and 1000 <= kind < 4000:
            continue
        retracted = retracted or (edited and summary(db,chat,rid).get("rp"))
        body = message_text(text,blob,retracted)
        staged = [] if mine and files and not retracted else None
        items = list(media(db,rid,watches,staged,attachment_columns)) if files and not retracted else []
        if not body and not items:
            continue
        photos = [f["path"] for f in items if f["mime"].startswith("image/")]
        others = [f for f in items if not f["mime"].startswith("image/")]
        raw_text = text or plain_body(blob)
        reactions = [] if retracted else badges.get(key, ())
        parts, caption_badges, group_badges, mine_badge = message_parts(raw_text if items else "", items, reactions)
        for item in others:
            item.pop("asset",None)
        detail = details.get(rid, {})
        delivery = None
        if mine and not retracted:
            delivery = ("Not delivered" if error else "Read" if read else
                        ("Delivered Quietly" if detail.get("quiet") else "Delivered") if delivered
                        else "Sent" if sent else "Scheduled" if scheduled and date else "Sending…")
        stamp = lambda value: value/1e9+978307200 if value else None
        quoted = by_id.get(parent) if parent and parent != key else None
        native = dict(id=rid, revision=int(edited or 0), outgoing=bool(mine), date=stamp(date), read=stamp(read) if mine else None,
                      delivery=delivery, edited=bool(edited and not retracted), retracted=bool(retracted), files=others,
                      reply=quoted[1] if quoted else ("Original unavailable" if parent and parent!=key else None),
                      replyRow=quoted[0] if quoted else None, badges=caption_badges,parts=parts,
                      groupBadges=group_badges,replies=counts.get(key,0),myTapback=mine_badge,
                      reactionRevision=reaction_revisions.get(key,0))
        if staged:
            native["staged"] = staged
        if not retracted:
            runs = segments(raw_text,text_styles(blob,raw_text))
            prose = [run for run in runs if run]
            layout = interleaved(runs,len(items),reactions)
            if layout:
                native["layout"] = layout
            elif len(prose) == 1 and prose[0]["text"] == body and prose[0]["styles"]:
                native["styles"] = prose[0]["styles"]
            if key in placed:
                native["stickers"] = sticker_parts(placed[key],runs,len(items))
            native.update({name:detail[name] for name in ("service","effect","link") if name in detail})
        by_id[key] = (rid, (body or "Attachment")[:120])
        turns.append(dict(question=body if mine else "",answer="" if mine else body,images=photos,
                               native=native,userRow=rid if mine else None))
    # Match Hermes.nativeChange in the same read transaction as the bubbles.
    # Include non-rendered Tapbacks. Never pass message content to the watcher.
    snapshot = None
    if not before and not thread:
        snapshot = [int(row[i] or 0) for row in raw[:limit]
                    for i in (0,6,7,8,13,14,16,5,17,15,9,18)]
    resume = next((turn["native"]["id"] for turn in turns if turn["native"]["id"] in forward_ids), None)
    return dict(turns=turns,thread=thread,pageBoundary=before,resumeRow=resume,historyWatch=history_watch,
                mediaWatch=watches,nativeSnapshot=snapshot,lastRow=max((row[0] for row in raw),default=0),
                nativeChat=chat,recipient=guid.split(";")[-1],more=len(rows)>limit,
                cursor=rows[limit-1][0] if len(rows)>limit else None)


def shared_items(db, chat, scope):
    """One label and local file per message, for browsing what was shared."""
    columns = {column[1] for column in db.execute("PRAGMA table_info(message)")}
    root = (Path.home()/"Library/Messages/Attachments").resolve()
    items = {}
    if scope == "links":
        if not {"balloon_bundle_id","payload_data"} <= columns:
            return items
        ids = [row[0] for row in db.execute("""SELECT m.rowid FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
            WHERE j.chat_id=? AND m.balloon_bundle_id='com.apple.messages.URLBalloonProvider'""",(chat,))]
        for start in range(0,len(ids),500):
            for rid,detail in presentation(db,columns,ids[start:start+500]).items():
                link = detail.get("link")
                items[rid] = (link["title"] if link else None,(link["image"] or link["icon"]) if link else None)
        return items
    visual = "(a.mime_type LIKE 'image/%' OR a.mime_type LIKE 'video/%')"
    for rid,filename,size in db.execute(f"""
        SELECT j.message_id,a.filename,a.total_bytes FROM chat_message_join j
        JOIN message_attachment_join x ON x.message_id=j.message_id JOIN attachment a ON a.rowid=x.attachment_id
        WHERE j.chat_id=? AND a.hide_attachment=0 AND {visual if scope == "photos" else "NOT coalesce("+visual+",0)"}
        ORDER BY a.rowid""",(chat,)):
        if rid in items:
            continue
        try:
            path, asset = local_asset(filename,size,root)
        except (OSError,ValueError,RuntimeError):
            path = asset = None
        items[rid] = (path.name if path else "Attachment",asset)
    return items


def search_history(db, guid, query, before=0, scope=""):
    """Scan only this DM, returning bounded excerpts and a stable page anchor."""
    from collections import deque
    chat = verified_chat(db, guid)
    term = query.strip().casefold()
    if not chat or not (term or scope) or len(term) > 512 or scope not in ("","photos","links","files"):
        return None
    shared = shared_items(db,chat,scope) if scope else None
    args = [chat]
    boundary = ""
    if before:
        point = db.execute("SELECT message_date FROM chat_message_join WHERE chat_id=? AND message_id=?",
                           (chat,before)).fetchone()
        if not point:
            return None
        boundary = "AND (j.message_date,j.message_id) < (?,?)"
        args.extend([point[0],before])
    hits = []
    recent = deque(maxlen=10)
    for rid,text,blob,mine,date,edited,kind,retracted in db.execute(f"""
        SELECT m.rowid,m.text,substr(m.attributedBody,1,263168),m.is_from_me,m.date,
               m.date_edited,m.associated_message_type,m.date_retracted
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.item_type=0 AND m.is_system_message=0
          {boundary}
        ORDER BY j.message_date DESC,j.message_id DESC""",args):
        anchor = recent[0] if len(recent) == recent.maxlen else before
        recent.append(rid)
        if retracted or 1000 <= (kind or 0) < 4000:
            continue
        body = message_text(text,blob,False)
        if shared is not None:
            if rid not in shared or (edited and summary(db,chat,rid).get("rp")):
                continue
            title, asset = shared[rid]
            title = title or body[:200] or "Link"
            if term not in title.casefold() and term not in body.casefold():
                continue
            if len(hits) == 40:
                return dict(chat=chat,hits=hits,more=True)
            hits.append(dict(id=rid,before=anchor,outgoing=bool(mine),excerpt=body[:100],revision=int(edited or 0),
                             date=date/1e9+978307200 if date else None,title=title,asset=asset))
            continue
        index = body.casefold().find(term)
        if index < 0 or (edited and summary(db,chat,rid).get("rp")):
            continue
        if len(hits) == 40:
            return dict(chat=chat,hits=hits,more=True)
        # Case folding can expand a character, so map back to the original string.
        offset = 0
        for i, c in enumerate(body):
            offset += len(c.casefold())
            if offset > index:
                break
        start = max(0,i-36)
        excerpt = body[start:i+max(100,len(term))]
        hits.append(dict(id=rid,before=anchor,outgoing=bool(mine),excerpt=excerpt,revision=int(edited or 0),
                         date=date/1e9+978307200 if date else None))
    return dict(chat=chat,hits=hits,more=False)


def linked_history(link, home, limit, before=0, thread=0, revision=None, search=None, newer=0, hold=0, scope=""):
    if not link or link.get("home") != home:
        return None
    path = Path.home()/"Library/Messages/chat.db"
    try:
        with closing(sqlite3.connect(path.as_uri()+"?mode=ro",uri=True,timeout=0.25)) as db:
            db.execute("PRAGMA query_only=ON")
            db.execute("BEGIN")
            if search is not None:
                return search_history(db,link["chat"],search,before,scope)
            if revision is not None:
                return revisions(db,link["chat"],revision)
            return history(db,link["chat"],limit,before,thread,newer,hold)
    except (OSError,sqlite3.Error,ValueError):
        return None
