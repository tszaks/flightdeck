"""Read-only view of one previously linked, one-participant iMessage conversation."""
import re
import sqlite3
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


def media(db, row_id):
    root = (Path.home()/"Library/Messages/Attachments").resolve()
    for filename, kind in db.execute("""
        SELECT a.filename,a.mime_type FROM message_attachment_join j
        JOIN attachment a ON a.rowid=j.attachment_id WHERE j.message_id=? AND a.hide_attachment=0
    """, (row_id,)):
        path = Path(filename).expanduser().resolve() if filename else None
        available = path and path.is_relative_to(root) and path.is_file()
        yield dict(path=str(path) if available else None, mime=kind or "application/octet-stream",
                   name=path.name if path else "Attachment")


def history(db, guid, limit=120, before=0):
    match = PHONE.fullmatch(guid)
    if not match:
        return None
    handles = db.execute("""SELECT c.rowid,h.id FROM chat c JOIN chat_handle_join j ON j.chat_id=c.rowid
        JOIN handle h ON h.rowid=j.handle_id WHERE c.guid=? LIMIT 2""",(guid,)).fetchall()
    if len(handles)!=1 or handles[0][1] != match[1]:
        return None
    chat = handles[0][0]
    limit = max(1,min(limit,2000))
    args = [chat]
    boundary = ""
    if before:
        point = db.execute("SELECT message_date FROM chat_message_join WHERE chat_id=? AND message_id=?",
                           (chat,before)).fetchone()
        if not point:
            return None
        boundary = "AND (j.message_date,j.message_id) < (?,?)"
        args.extend((point[0],before))
    rows = db.execute(f"""
        SELECT m.rowid,m.guid,m.text,substr(m.attributedBody,1,263168),m.is_from_me,m.date,m.date_read,
            m.is_delivered,m.error,m.associated_message_type,m.associated_message_guid,m.associated_message_emoji,
            m.thread_originator_guid,m.date_edited,m.date_retracted,m.cache_has_attachments,m.is_sent
        FROM chat_message_join j JOIN message m ON m.rowid=j.message_id
        WHERE j.chat_id=? AND m.is_system_message=0 AND m.item_type=0
        {boundary}
        ORDER BY j.message_date DESC,j.message_id DESC LIMIT ?
        """,(*args,limit+1)).fetchall()
    reactions, by_id, turns = {}, {}, []
    for row in reversed(rows[:limit]):
        rid,key,text,blob,mine,date,read,delivered,error,kind,target,emoji,parent,edited,retracted,files,sent = row
        if kind and 2000 <= kind < 4000:
            target = (target or "").split("/")[-1]
            code = kind % 1000
            glyph = TAPBACKS[code] if code < len(TAPBACKS) else emoji
            reactions[(target,mine)] = glyph if kind<3000 and glyph else ""
            continue
        body = (text or plain_body(blob)).replace("\ufffc","").strip("\n")
        items = list(media(db,rid)) if files and not retracted else []
        if retracted:
            body = "Message unsent"
        if not body and not items:
            continue
        photos = [f["path"] for f in items if f["mime"].startswith("image/")]
        others = [f for f in items if not f["mime"].startswith("image/")]
        delivery = None
        if mine and not retracted:
            delivery = "Not delivered" if error else "Read" if read else "Delivered" if delivered else "Sent" if sent else "Sending…"
        stamp = lambda value: value/1e9+978307200 if value else None
        quoted = by_id.get(parent) if parent and parent != key else None
        native = dict(id=rid, outgoing=bool(mine), date=stamp(date), read=stamp(read) if mine else None,
                      delivery=delivery, edited=bool(edited and not retracted), files=others,
                      reply=quoted[1] if quoted else ("Earlier message" if parent and parent!=key else None),
                      replyRow=quoted[0] if quoted else None, badges="")
        by_id[key] = (rid, (body or "Attachment")[:120])
        turns.append((key,dict(question=body if mine else "",answer="" if mine else body,images=photos,
                               native=native,userRow=rid if mine else None)))
    for key,turn in turns:
        turn["native"]["badges"] = "".join(reactions.get((key,i),"") for i in (0,1))
    return dict(turns=[t for _,t in turns],lastRow=max((row[0] for row in rows),default=0),
                nativeChat=chat,recipient=match[1],more=len(rows)>limit,
                cursor=rows[limit-1][0] if len(rows)>limit else None)


def linked_history(link, home, limit, before=0):
    if not link or link.get("home") != home:
        return None
    path = Path.home()/"Library/Messages/chat.db"
    try:
        with closing(sqlite3.connect(path.as_uri()+"?mode=ro",uri=True,timeout=0.25)) as db:
            db.execute("PRAGMA query_only=ON")
            db.execute("BEGIN")
            return history(db,link["chat"],limit,before)
    except (OSError,sqlite3.Error,ValueError):
        return None
