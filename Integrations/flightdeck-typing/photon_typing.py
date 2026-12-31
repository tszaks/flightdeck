"""Optional local Hermes integration. No message bodies, addresses or secrets in the signal."""
import json
import os
import re
import sqlite3
import stat
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path


def publish(home, link, chat, active, at):
    """Only the single active, explicitly linked home DM can produce a signal."""
    try:
        info = link.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            return
        binding = json.loads(link.read_text())
        owner = binding["home"]
        if not re.fullmatch(r"\+[1-9]\d{6,14}",owner):
            return
        if chat is not None and chat not in (owner,"any;-;"+owner,"iMessage;-;"+owner):
            return
        if not re.fullmatch(r"(?:any|iMessage);-;\+[1-9]\d{6,14}",binding["chat"]):
            return
        with (home / ".env").open() as stream:
            configured = next((line.partition("=")[2].strip().strip("\"'") for line in stream
                               if line.startswith("PHOTON_HOME_CHANNEL=")), None)
        if owner != configured or binding["chat"].endswith(";"+owner):
            return
        with closing(sqlite3.connect((home / "state.db").as_uri()+"?mode=ro",uri=True,timeout=0.1)) as db:
            rows = db.execute("""
                SELECT rowid FROM sessions WHERE source='photon' AND profile_name='finn'
                AND chat_type='dm' AND chat_id IN (?,?) AND hidden=0 AND archived=0 AND end_reason IS NULL
                LIMIT 2""",(owner,"any;-;"+owner)).fetchall()
        if len(rows) != 1:
            return
        target = home / "runtime/flightdeck-typing.json"
        with tempfile.NamedTemporaryFile(dir=target.parent,mode="w",delete=False) as stream:
            temp = Path(stream.name)
            try:
                json.dump(dict(row=rows[0][0],active=active,at=at),stream)
                stream.flush()
                os.replace(temp,target)
            finally:
                temp.unlink(missing_ok=True)
    except (OSError,ValueError,KeyError,TypeError,sqlite3.Error):
        return


_worker = ThreadPoolExecutor(max_workers=1,thread_name_prefix="flightdeck-typing")


def accepted_typing(state):
    """For a transport that exposes a successful outbound typing event."""
    if state not in ("start", "stop"):
        return
    home = Path(__file__).resolve().parents[2]
    if home != (Path.home() / ".hermes/profiles/finn").resolve():
        return
    link = Path.home() / "Library/Application Support/Flightdeck/FinnMessages.json"
    try:
        _worker.submit(publish, home, link, None, state == "start", time.time())
    except RuntimeError:
        pass  # A shutting-down observer must never affect the transport.
