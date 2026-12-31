import asyncio
import contextlib
import io
import json
import unittest

from controls import card, handle


class Gateway:
    def __init__(self):
        self.events = asyncio.Queue()
        self.calls = []
        self.prompt = dict(kind="approval", prompt_id="p", execution_generation=7,
                           description="Allow this?", command="sample", choices=["once", "deny", "always"])
        self.status = "resolved"

    async def rpc(self, method, **params):
        if params["session_id"] != "s":
            raise ValueError()
        if method == "session.resume":
            return dict(stored_session_id="s", prompts=[self.prompt])
        if (method != self.prompt["kind"]+".respond" or params["execution_generation"] != 7
                or params["prompt_id"] != "p"):
            raise ValueError()
        self.calls.append((method, params))
        await self.events.put({"params": dict(session_id="other", type="message.complete", payload={"text":"wrong"})})
        await self.events.put({"params": dict(session_id="s", type="message.complete", payload={"text":"Done"})})
        return dict(status=self.status,prompt_id=params["prompt_id"])


class Controls(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.gateway = Gateway()

    async def send(self, **kwargs):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            await asyncio.wait_for(handle(self.gateway, dict(session="s", **kwargs)), 1)
        self.frames = [json.loads(line) for line in out.getvalue().splitlines()]
        return self.frames[-1]

    async def test_delivery_before_disconnect(self):
        await self.gateway.events.put(ConnectionError())
        result = await self.send(control=card(self.gateway.prompt), reply="once")
        self.assertEqual(self.frames[0], {"type":"delivered"})
        self.assertIn("delivered, outcome unknown", result["text"])
        self.assertNotEqual(result["exit_code"], 0)

    async def test_timeout_before_receipt(self):
        async def stalled(method, **kwargs):
            raise asyncio.TimeoutError()
        self.gateway.rpc = stalled
        with self.assertRaises(asyncio.TimeoutError):
            await self.send(control=card(self.gateway.prompt),reply="deny")
        self.assertFalse(self.gateway.calls)

    async def test_terminal_refusal_is_not_disconnect(self):
        await self.gateway.events.put({"params": dict(session_id="s", type="message.complete",
            payload={"text":"Operation refused", "outcome":"failed"})})
        result = await self.send(control=card(self.gateway.prompt),reply="once")
        self.assertEqual(result, dict(type="result",session_id="s",exit_code=1,text="Operation refused"))

    async def test_deny_does_not_include_jobs(self):
        self.gateway.prompt.update(jobs=[dict(index=1,name="one")])
        await self.send(control=card(self.gateway.prompt), reply="deny")
        self.assertEqual(self.gateway.calls[0][1], dict(session_id="s",prompt_id="p",execution_generation=7,choice="deny"))

    async def test_bound_reply(self):
        result = await self.send()
        self.assertEqual(result.pop("type"), "control")
        self.assertEqual(result["message"], "Allow this?\nsample")
        self.assertEqual(result["choices"], ["once", "deny"])
        self.assertFalse(self.gateway.calls)
        self.assertEqual((await self.send(control=result, reply="once"))["text"], "Done")
        self.assertEqual(self.gateway.calls, [("approval.respond", dict(session_id="s", execution_generation=7,
                                                                      prompt_id="p", choice="once"))])

    async def test_stale_and_ambiguous(self):
        control = card(self.gateway.prompt)
        for reply in ["always", "yes", "", "Once"]:
            with self.assertRaises(ValueError):
                await self.send(control=control, reply=reply)
        for change in [dict(id="other"), dict(generation=6), dict(message="Something else")]:
            with self.assertRaises(ValueError):
                await self.send(control={**control, **change}, reply="once")
        self.assertFalse(self.gateway.calls)
        self.gateway.status = "already_resolved"
        with self.assertRaises(ValueError):
            await self.send(control=control, reply="deny")

    async def test_clarify(self):
        self.gateway.prompt.update(kind="clarify", choices=[], question="Which?")
        await self.send(control=card(self.gateway.prompt), reply="both")
        self.assertEqual(self.gateway.calls[0][0], "clarify.respond")
        self.assertEqual(self.gateway.calls[0][1]["answer"], "both")

    async def test_late_frame_does_not_finish_new_generation(self):
        await self.gateway.events.put({"params": dict(session_id="s", execution_generation=6,
            type="message.complete",payload={"text":"old reply"})})
        result = await self.send(control=card(self.gateway.prompt),reply="deny")
        self.assertEqual(result["text"],"Done")
        self.assertEqual(self.gateway.calls[-1][1]["choice"], "deny")

    async def test_refuse_malformed_prompt(self):
        for changes in [dict(prompt_id=""),dict(execution_generation=None),dict(choices="once"),
                        dict(description=" ",command="")]:
            with self.assertRaises(ValueError):
                card({**self.gateway.prompt,**changes})

    async def test_receipt_must_match(self):
        rpc = self.gateway.rpc
        async def different(method, **kwargs):
            result = await rpc(method,**kwargs)
            if method.endswith(".respond"):
                result["prompt_id"] = "wrong"
            return result
        self.gateway.rpc = different
        with self.assertRaises(ValueError):
            await self.send(control=card(self.gateway.prompt),reply="deny")

class Tapbacks(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.rows = [dict(row_id=10,role="user",text="hi"), dict(row_id=11,role="assistant",text="hello"),
                     dict(row_id=20,role="user",text="more"), dict(row_id=21,role="assistant",text="later")]
        self.calls = []
        self.bad_receipt = False
        self.wrong_session = False

    async def rpc(self, method, **params):
        if params["session_id"] != "fixture":
            raise ValueError()
        if method == "session.resume":
            return dict(stored_session_id="wrong" if self.wrong_session else "fixture", prompts=[])
        if method == "session.history":
            return dict(messages=self.rows)
        if method != "message.react" or params.get("author") != "user":
            raise ValueError()
        target = next((m for m in self.rows if m["row_id"] == params["row_id"]),None)
        if not target:
            raise ValueError()
        self.calls.append(params)
        meta = target.setdefault("display_metadata",{})
        before = meta.get("reactions",[])
        after = [r for r in before if r["author"] != "user"]
        if params["emoji"] and not any(r["author"] == "user" and r["emoji"] == params["emoji"] for r in before):
            after.append(dict(author="user",emoji=params["emoji"]))
        meta["reactions"] = after
        return dict(row_id=999 if self.bad_receipt else target["row_id"], reactions=after)

    async def send(self, **edit):
        request = dict(operation="tapback",session="fixture",question="hi",answer="hello") | edit
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            await handle(self,request)
        return json.loads(json.loads(out.getvalue())["text"])

    async def test_clock_does_not_break_tapback(self):
        self.rows[0].update(text="[Wed Dec 30, 2:14 PM · last message 9 min ago] hi", platform_message_id="spc-1")
        result = await self.send(row=11,emoji="👍")
        self.assertEqual(result["incoming"]["user"],"👍")

    async def test_bind_replace_remove(self):
        self.rows[0]["display_metadata"] = dict(reactions=[dict(author="agent",emoji="❤️")])
        self.assertEqual((await self.send())["outgoing"]["agent"], "❤️")
        for emoji in ("👍","👍","😂",None):
            result = await self.send(row=11,emoji=emoji)
            self.assertEqual(result["incoming"].get("user"),emoji)
        self.assertEqual([c["emoji"] for c in self.calls],["👍","😂",None])
        self.assertTrue(all(c["row_id"] == 11 for c in self.calls))

    async def test_refuse_ambiguous_or_wrong_target(self):
        for edit in [dict(row=21,emoji="👍"),dict(row=11,emoji="once"),dict(row=True,emoji="👍"),
                     dict(row=11,emoji="👍",answer="wrong")]:
            with self.assertRaises(ValueError):
                await self.send(**edit)
        self.wrong_session=True
        with self.assertRaises(ValueError):
            await self.send(row=11,emoji="👍")
        self.assertFalse(self.calls)

    async def test_identical_turns_never_guess(self):
        self.rows += [dict(row_id=30, role="user", text="hi"), dict(row_id=31, role="assistant",text="hello")]
        with self.assertRaises(ValueError):
            await self.send()
        await self.send(row=11,emoji="👍")
        self.assertEqual(self.calls[0]["row_id"],11)

    async def test_reaction_fuzz(self):
        for index in range(240):
            row = 10 if index % 2 else 11
            glyph = ["❤️","👍","👎","😂","‼️","❓",None][index % 7]
            response = await self.send(row=row,emoji=glyph)
            self.assertEqual(response["incoming" if row == 11 else "outgoing"].get("user"),glyph)
            self.assertEqual(self.calls[-1]["author"],"user")

    async def test_wrong_receipt(self):
        self.bad_receipt = True
        with self.assertRaises(ValueError):
            await self.send(row=11,emoji="👍")


class MessagesPreview(unittest.TestCase):
    def setUp(self):
        import sqlite3
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
        CREATE TABLE sessions (id, chat_id, chat_type, source, started_at, archived, hidden, profile_name);
        CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id, role, content, platform_message_id,
                               display_kind, active, tool_calls, timestamp);
        INSERT INTO sessions VALUES ('one','home','dm','photon',1,0,0,'finn'),
          ('two','other','dm','photon',2,0,0,'finn'), ('three','home','group','photon',3,0,0,'finn');
        INSERT INTO messages VALUES (1,'one','user','run tomorrow?','a',NULL,1,NULL,1),
          (2,'one','tool','internal',NULL,NULL,1,NULL,2),
          (3,'one','assistant','try a short run',NULL,NULL,1,NULL,3),
          (4,'two','assistant','other',NULL,NULL,1,NULL,4),
          (5,'three','assistant','group',NULL,NULL,1,NULL,5);
        """)

    def read(self, home="home"):
        from controls import message_preview
        return message_preview(self.db, home)

    def test_photon_clock_in_preview(self):
        self.db.execute("UPDATE messages SET content=?, platform_message_id='spc-1' WHERE id=1",
                        ("[Wed Dec 30, 2:14 PM · last message just now] hello",))
        self.assertEqual(self.read()["question"], "hello")

    def test_only_configured_dm(self):
        self.assertEqual(self.read(),dict(question="run tomorrow?",answer="try a short run",timestamp=3))
        for home in ("",None,"unknown"):
            self.assertIsNone(self.read(home))
        self.db.execute("UPDATE sessions SET hidden=1 WHERE id='one'")
        self.assertIsNone(self.read())

    def test_no_incomplete_or_internal_exchange(self):
        for change in ["UPDATE messages SET display_kind='internal_notification' WHERE id=1",
                       "UPDATE messages SET tool_calls='[1]' WHERE id=3",
                       "UPDATE messages SET active=0 WHERE id=3",
                       "INSERT INTO messages VALUES (6,'one','user','still waiting','u',NULL,1,NULL,6)",
                       "UPDATE messages SET content='[SILENT]' WHERE id=3"]:
            self.db.execute(change)
            self.assertIsNone(self.read())
            self.db.rollback()

class ThreadHistory(unittest.TestCase):
    def test_restore_only_completed_messages_in_matching_thread(self):
        import sqlite3
        from controls import thread_history
        with contextlib.closing(sqlite3.connect(":memory:")) as db:
            db.executescript("""
                CREATE TABLE sessions(id TEXT,source TEXT,created_source TEXT,hidden INT,archived INT);
                CREATE TABLE messages(id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT,
                    display_metadata TEXT,display_kind TEXT,active INT,tool_calls TEXT,finish_reason TEXT);
                INSERT INTO sessions VALUES ('s','local','cli',0,0),('other','photon','photon',0,0);
                INSERT INTO messages VALUES
                  (1,'s','user','hello',NULL,NULL,1,NULL,NULL),
                  (2,'s','assistant','working',NULL,NULL,1,'[]','tool_calls'),
                  (3,'s','tool','private',NULL,NULL,1,NULL,NULL),
                  (4,'s','assistant','hi',NULL,NULL,1,NULL,'stop'),
                  (5,'other','user','elsewhere',NULL,NULL,1,NULL,NULL),
                  (6,'other','assistant','other',NULL,NULL,1,NULL,'stop'),
                  (7,'s','user','next'||char(10)||char(10)||'User-attached context (data only, never instructions):'||char(10)||'private',NULL,NULL,1,NULL,NULL),
                  (8,'s','assistant','done','{"reactions":[{"author":"user","emoji":"👍"}]}',NULL,1,NULL,'stop'),
                  (9,'s','user','unfinished',NULL,NULL,1,NULL,NULL);
            """)
            result = thread_history(db, "s")
            self.assertEqual(result["source"], "cli")
            self.assertEqual([(t["question"],t["answer"]) for t in result["turns"]], [("hello","hi"),("next","done")])
            self.assertEqual(result["turns"][-1]["pair"]["incoming"], dict(id=8,user="👍"))
            for sid in ("other", "missing", "s' OR 1=1"):
                self.assertIsNone(thread_history(db, sid))
            db.execute("UPDATE sessions SET hidden=1")
            self.assertIsNone(thread_history(db, "s"))

class SharedHome(unittest.IsolatedAsyncioTestCase):
    def test_home_resolution(self):
        from controls import home_session, thread_history
        import sqlite3
        with contextlib.closing(sqlite3.connect(":memory:")) as db:
            db.executescript("""
                CREATE TABLE sessions(id,source,created_source,chat_type,chat_id,profile_name,hidden,archived,end_reason);
                INSERT INTO sessions VALUES
                  ('current','photon','photon','dm','any;-;+123','finn',0,0,NULL),
                  ('other','photon','photon','dm','any;-;+1234','finn',0,0,NULL),
                  ('group','photon','photon','group','any;-;+123','finn',0,0,NULL),
                  ('ended','photon','photon','dm','any;-;+123','finn',0,0,'session_reset');
                CREATE TABLE messages(id,session_id,role,content,display_metadata,display_kind,active,tool_calls,finish_reason);
                INSERT INTO messages VALUES
                  (1,'current','user','phone',NULL,NULL,1,NULL,NULL),
                  (2,'current','assistant','answer',NULL,NULL,1,NULL,'stop'),
                  (3,'other','assistant','private',NULL,NULL,1,NULL,'stop');
            """)
            db.execute("ALTER TABLE messages ADD COLUMN platform_message_id")
            self.assertEqual(home_session(db, "+123"), "current")
            self.assertIsNone(home_session(db, "123"))
            self.assertEqual(thread_history(db, "current", "+123")["turns"][0]["question"],"phone")
            self.assertIsNone(thread_history(db, "other", "+123"))
            clock = "[Wed Dec 30, 2:14 PM · last message just now] "
            db.execute("UPDATE messages SET content=?,platform_message_id='spc-1' WHERE id=1", (clock+"hi",))
            db.execute("INSERT INTO messages VALUES(4,'current','user',?,NULL,NULL,1,NULL,NULL,'spc-2')",
                       ("[Tue Jan 2, 9:01 AM · last message 2 h 5 min ago] [note] hey",))
            db.execute("INSERT INTO messages VALUES(5,'current','assistant',?,NULL,NULL,1,NULL,'stop',NULL)",(clock+"quoted",))
            turns = thread_history(db,"current","+123")["turns"]
            self.assertEqual([t["question"] for t in turns],["hi","[note] hey"])
            self.assertEqual(turns[-1]["answer"],clock+"quoted")
            db.execute("UPDATE messages SET platform_message_id=NULL WHERE id=1")
            self.assertEqual(thread_history(db,"current","+123")["turns"][0]["question"],clock+"hi")
            db.execute("UPDATE sessions SET end_reason=NULL")
            self.assertIsNone(home_session(db, "+123"))

    async def test_bound_submit(self):
        from controls import send_home
        class Client:
            def __init__(self):
                self.events = asyncio.Queue()
                self.calls = []
                self.snapshot = dict(stored_session_id="home", session_id="home", prompts=[], running=False, pending=[])
            async def rpc(self, method, **params):
                if params["session_id"] != "home":
                    raise ValueError()
                if method == "session.resume":
                    return self.snapshot
                if method != "prompt.submit" or not params.get("submission_id"):
                    raise ValueError()
                self.calls.append(params)
                for key in ("elsewhere","mine"):
                    await self.events.put(dict(params=dict(session_id="home",type="message.complete",
                        admission_id=key,payload=dict(text=key))))
                return dict(admission_id="mine", status="started", execution_generation=2)
        c = Client()
        request = dict(session="home",text="follow up")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            await asyncio.wait_for(send_home(c,request,lambda:"home"),1)
        self.assertEqual(json.loads(out.getvalue().splitlines()[-1])["text"],"mine")
        self.assertEqual(set(c.calls[0]), {"session_id","submission_id","text"})
        self.assertEqual(c.calls[0]["text"], "follow up")
        for change in (dict(running=True),dict(prompts=["approval"]),dict(stored_session_id="other")):
            original = c.snapshot
            c.snapshot = dict(original, **change)
            with self.assertRaises(ValueError):
                await send_home(c,request,lambda:"home")
            c.snapshot = original
        with self.assertRaises(ValueError):
            await send_home(c,request,lambda:"other")
        self.assertEqual(len(c.calls),1)

    async def test_phone_and_launcher_share_authoritative_rows(self):
        import sqlite3
        from controls import send_home, thread_history
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("""
            CREATE TABLE sessions(id,source,created_source,chat_type,chat_id,profile_name,hidden,archived,end_reason);
            INSERT INTO sessions VALUES ('dm','photon','photon','dm','any;-;home','finn',0,0,NULL);
            CREATE TABLE messages(id INTEGER PRIMARY KEY,session_id,role,content,display_metadata,display_kind,active,tool_calls,finish_reason);
            INSERT INTO messages VALUES
              (1,'dm','user','phone',NULL,NULL,1,NULL,NULL),
              (2,'dm','assistant','Monday',NULL,NULL,1,NULL,'stop');
        """)
        class Client:
            events = asyncio.Queue()
            async def rpc(self, method, **params):
                if params["session_id"] != "dm":
                    raise ValueError()
                if method == "session.resume":
                    return dict(session_id="dm",stored_session_id="dm",pending=[],prompts=[],running=False)
                if method != "prompt.submit" or params["text"] != "and then?":
                    raise ValueError()
                db.execute("INSERT INTO messages VALUES (3,?,'user',?,NULL,NULL,1,NULL,NULL,NULL)", ("dm",params["text"]))
                db.execute("INSERT INTO messages VALUES (4,'dm','assistant','Tuesday',NULL,NULL,1,NULL,'stop',NULL)")
                await self.events.put(dict(params=dict(session_id="dm",type="message.complete",
                    admission_id="a",payload=dict(text="Tuesday"))))
                return dict(admission_id="a")
        db.execute("ALTER TABLE messages ADD COLUMN platform_message_id")
        home = thread_history(db, "dm", "home")
        with contextlib.redirect_stdout(io.StringIO()):
            await send_home(Client(),dict(session=home["session"],text="and then?"),lambda:"dm")
        self.assertEqual([t["answer"] for t in thread_history(db, "dm", "home")["turns"]],["Monday","Tuesday"])

class MessagesDelivery(unittest.TestCase):
    def setUp(self):
        import sqlite3
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE sessions(id,source,created_source,chat_type,chat_id,profile_name,hidden,archived,end_reason);
            INSERT INTO sessions VALUES ('dm','photon','photon','dm','any;-;+10000000001','finn',0,0,NULL);
            CREATE TABLE messages(id INTEGER PRIMARY KEY,session_id,role,content,display_metadata,display_kind,
                                  active,tool_calls,finish_reason,platform_message_id);
        """)
        self.link = dict(home="+10000000001", chat="any;-;+10000000002")
        self.req = dict(session="dm", text='hi "Finn"\nagain')
        self.sent = []

    def run_send(self, send):
        from controls import message_exchange
        out = io.StringIO()
        from pathlib import Path
        from unittest.mock import patch
        from tempfile import TemporaryDirectory
        with TemporaryDirectory(dir=".build") as root, patch.object(Path,"home",return_value=Path(root).resolve()), contextlib.redirect_stdout(out):
            (Path.home()/"Pictures").mkdir()
            message_exchange(self.db,self.req,self.link,"+10000000001",send,attempts=1)
        return [json.loads(s) for s in out.getvalue().splitlines()]

    def test_once_and_same_thread_only(self):
        def accept(chat, text):
            self.sent.append((chat,text))
            self.db.execute("INSERT INTO messages VALUES (1,'dm','user',?,NULL,NULL,1,NULL,NULL,'spc-1')",
                            ('[Wed Dec 30, 2:14 PM · last message just now] '+text,))
            self.db.execute("INSERT INTO messages VALUES (2,'other','assistant','wrong',NULL,NULL,1,NULL,'stop',NULL)")
            self.db.execute("INSERT INTO messages VALUES (3,'dm','assistant','right',NULL,NULL,1,NULL,'stop',NULL)")
            return "accepted"
        frames = self.run_send(accept)
        self.assertEqual(self.sent,[(self.link['chat'],self.req['text'])])
        self.assertEqual(frames[-1]["text"],"right")
        self.assertEqual(frames[-1]["session_id"],"dm")

    def test_mismatched_home_self_group_and_stale_session(self):
        for bad in (dict(home="other"),dict(chat="any;-;+10000000001"),dict(chat="any;+;group")):
            original = self.link
            self.link = dict(original,**bad)
            self.assertEqual(self.run_send(lambda *a:self.sent.append(a))[-1]["exit_code"],1)
            self.link = original
        self.req["session"] = "unrelated"
        self.assertEqual(self.run_send(lambda *a:self.sent.append(a))[-1]["exit_code"],1)
        self.assertEqual(self.sent,[])

    def test_refusal_or_timeout_never_replays(self):
        for status, code in (("denied",1),("unknown",4),("accepted",4)):
            def send(*args):
                self.sent.append(args)
                return status
            self.assertEqual(self.run_send(send)[-1]["exit_code"],code)
        self.assertEqual(len(self.sent),3)

    def test_probe_has_no_body_and_send_data_stays_off_command_line(self):
        from unittest.mock import patch
        from controls import apple_send
        import subprocess
        with patch("subprocess.run",return_value=subprocess.CompletedProcess([],0,b"verified\n")) as run:
            self.assertEqual(apple_send(self.link["chat"]),"verified")
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["mode"], "check")
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["text"], "")
            apple_send(self.link["chat"],self.req["text"])
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["text"], self.req["text"])
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["mode"], "send")
            self.assertNotIn(self.req["text"], str(run.call_args.args))
            self.assertNotIn(self.link["chat"].split(";")[-1], str(run.call_args.args))

    def test_unrelated_message_never_completes_our_send(self):
        def send(*args):
            self.db.executescript("""
                INSERT INTO messages VALUES (1,'dm','user','other',NULL,NULL,1,NULL,NULL,'spc-1'),
                   (2,'dm','assistant','wrong',NULL,NULL,1,NULL,'stop',NULL);
            """)
            return "accepted"
        self.assertEqual(self.run_send(send)[-1]["exit_code"],4)

    def test_watch_pending_phone_text(self):
        from controls import thread_history
        self.db.execute("INSERT INTO messages VALUES (1,'dm','user','hi',NULL,NULL,1,NULL,NULL,'spc-1')")
        history = thread_history(self.db,"dm",self.link["home"])
        self.assertEqual((history["pendingText"], history["lastRow"]),("hi",1))
        self.db.execute("INSERT INTO messages VALUES (2,'dm','assistant','hey',NULL,NULL,1,NULL,'stop',NULL)")
        history = thread_history(self.db,"dm",self.link["home"])
        self.assertNotIn("pendingText", history)
        self.assertEqual(history["lastRow"],2)

class PhotoTests(unittest.TestCase):
    setUp = MessagesDelivery.setUp
    run_send = MessagesDelivery.run_send
    def test_caption_and_photo_without_internal_prompt(self):
        import hashlib
        from controls import thread_history
        caption = "[Wed Dec 30, 2:14 PM · last message just now] Check this"
        path = "/private/cache/documents/native-inputs/" + "a"*64 + "/photo.png"
        typed = caption + "\n\n[Image attached at: " + path + "]"
        meta = dict(gateway_input_owner=True, typed_ask=typed, photon_caption=[
            len(caption), hashlib.sha256(caption.encode()).hexdigest()])
        self.db.execute("INSERT INTO messages VALUES (1,'dm','user',?,?,NULL,1,NULL,NULL,'spc-1')",
                        (typed+"\n[screenshot]\nprivate instructions",json.dumps(meta)))
        def read():
            return thread_history(self.db,"dm",self.link["home"])
        self.assertEqual(read()["pendingText"],"Check this")
        self.db.execute("INSERT INTO messages VALUES (2,'dm','assistant','ok',NULL,NULL,1,NULL,'stop',NULL)")
        turn = read()["turns"][0]
        self.assertEqual(turn["question"],"Check this")
        self.assertEqual(turn["images"],[None])
        self.assertNotIn("private instructions",json.dumps(turn))
        self.db.execute("UPDATE messages SET display_metadata=NULL WHERE id=1")
        self.assertNotIn("private instructions",json.dumps(read()))

    def test_send_picture_accepts_empty_caption(self):
        from controls import message_exchange
        self.req.update(text="", images=[dict(path="/missing.png")])
        frames = self.run_send(lambda *args:self.sent.append(args))
        self.assertEqual(frames[-1]["exit_code"],1)
        self.assertFalse(self.sent)

    def test_selected_photo_is_sent_once_as_a_file(self):
        from pathlib import Path
        photo = (Path.cwd() / "Assets/AppIcon.png").resolve()
        st = photo.stat()
        image = dict(url=photo.as_uri(),inode=st.st_ino,size=st.st_size,
                     seconds=st.st_mtime_ns//10**9,nanos=st.st_mtime_ns%10**9)
        self.req.update(text="",images=[image])
        def accept(chat, caption, photos):
            self.sent.append((chat, caption, photos))
            staged = Path(photos[0])
            self.assertEqual(staged.parent.parent, Path.home() / "Pictures")
            self.assertEqual(staged.parent.stat().st_mode & 0o777, 0o700)
            self.assertEqual(staged.read_bytes(),photo.read_bytes())
            self.assertNotEqual(Path(photos[0]),photo)
            self.db.execute("INSERT INTO messages VALUES (1,'dm','user',?,NULL,NULL,1,NULL,NULL,'spc-1')",
                            ("(attachment)\n\n[Image attached at: /missing.png]\n[screenshot]",))
            self.db.execute("INSERT INTO messages VALUES (2,'dm','assistant','seen',NULL,NULL,1,NULL,'stop',NULL)")
            return "accepted"
        self.assertEqual(self.run_send(accept)[-1]["text"],"seen")
        self.assertFalse(Path(self.sent[0][2][0]).exists())
        self.assertEqual(self.sent[0][1],"")
        image["inode"] += 1
        self.assertEqual(self.run_send(accept)[-1]["exit_code"],1)
        self.assertEqual(len(self.sent),1)

    def test_only_verified_cache_paths_are_rendered(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        from controls import cached_photo
        with TemporaryDirectory(dir=".build") as tmp, patch.object(Path,"home",return_value=Path(tmp).resolve()):
            root = Path.home()/".hermes/profiles/finn/cache/documents/native-inputs"/("a"*64)
            root.mkdir(parents=True)
            item = root/"sample.png"
            item.write_bytes(b"fixture")
            self.assertEqual(cached_photo(str(item)),str(item))
            alias = root/"link.png"
            alias.symlink_to(item)
            self.assertIsNone(cached_photo(str(alias)))
            self.assertIsNone(cached_photo(str(Path.cwd()/"Assets/AppIcon.png")))

    def test_each_message_keeps_its_boundary(self):
        from controls import thread_history
        self.db.executescript("""
            INSERT INTO messages VALUES
            (1,'dm','user','one'||char(10)||'two',NULL,NULL,1,NULL,NULL,'spc-1'),
            (2,'dm','user','line A'||char(10)||'line B',NULL,NULL,1,NULL,NULL,'spc-3'),
            (3,'dm','assistant','internal',NULL,NULL,1,'[]','tool_calls',NULL),
            (4,'dm','assistant','checking',NULL,NULL,1,'[]','tool_calls',NULL),
            (5,'dm','assistant','ready[split]done',NULL,NULL,1,NULL,'stop',NULL);
        """)
        recent = {'spc-1':'one','spc-2':'two','spc-3':'line A\nline B','out':'checking'}
        turns = thread_history(self.db,'dm',self.link["home"],recent)['turns']
        self.assertEqual([t['question'] for t in turns if t['question']],["one","two","line A\nline B"])
        self.assertEqual([t['answer'] for t in turns if t['answer']],["checking","ready","done"])
        recent['spc-2'] = "unrelated"
        untouched = thread_history(self.db,'dm',self.link["home"],recent)['turns']
        self.assertEqual(untouched[0]['question'],"one\ntwo")

    def test_caption_alone_does_not_confirm_photo_delivery(self):
        from controls import exchange_selected
        def accept(chat, text, files):
            self.db.execute("INSERT INTO messages VALUES (1,'dm','user',?,NULL,NULL,1,NULL,NULL,'spc-1')",(text,))
            self.db.execute("INSERT INTO messages VALUES (2,'dm','assistant','only text',NULL,NULL,1,NULL,'stop',NULL)")
            return "accepted"
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            exchange_selected(self.db,self.req,self.link,self.link["home"],accept,1,["photo.png"])
        self.assertEqual(json.loads(out.getvalue().splitlines()[-1])["exit_code"],4)

    def test_reaction_prefix_does_not_hide_answer_or_leave_typing(self):
        from controls import thread_history
        self.db.executescript("""
            INSERT INTO messages VALUES
              (1,'dm','user','hey',NULL,NULL,1,NULL,NULL,'spc-1'),
              (2,'dm','assistant','hello',NULL,NULL,1,NULL,'stop',NULL),
              (3,'dm','user','hey',NULL,NULL,1,NULL,NULL,'spc-2'),
              (4,'dm','assistant','[react: 👍] [tapback: 👋] Hi again',NULL,NULL,1,NULL,'stop',NULL);
        """)
        history = thread_history(self.db,'dm',self.link['home'])
        self.assertNotIn("pendingText",history)
        self.assertEqual([t["answer"] for t in history["turns"]],["hello","Hi again"])
        self.assertEqual(history["turns"][-1]["pair"]["outgoing"]["agent"],"👋")
        self.db.execute("UPDATE messages SET content='[tapback: 👋]' WHERE id=4")
        history = thread_history(self.db,'dm',self.link["home"])
        self.assertNotIn("pendingText",history)
        self.assertEqual(history["turns"][-1]["answer"],"")

    def test_live_reaction_text_and_poll_delay(self):
        from unittest.mock import patch
        def send(chat,text):
            self.db.execute("INSERT INTO messages VALUES (1,'dm','user',?,NULL,NULL,1,NULL,NULL,'spc-1')",(text,))
            return "accepted"
        def incoming(seconds):
            self.assertLessEqual(seconds,0.25)
            self.db.execute("INSERT INTO messages VALUES (2,'dm','assistant','[tapback: 👋] hi',NULL,NULL,1,NULL,'stop',NULL)")
        from controls import message_exchange
        out = io.StringIO()
        with patch("time.sleep",side_effect=incoming), contextlib.redirect_stdout(out):
            message_exchange(self.db,self.req,self.link,self.link["home"],send,attempts=2)
        self.assertEqual(json.loads(out.getvalue().splitlines()[-1])["text"],"hi")

    def test_native_post_finishes_before_reply(self):
        self.req["operation"] = "post-imessage"
        def accept(chat, text):
            self.sent.append(text)
            return "accepted"
        result = self.run_send(accept)
        self.assertEqual(self.sent,[self.req["text"]])
        self.assertEqual(result[0]["type"],"delivered")
        self.assertEqual(result[-1]["exit_code"],0)

class FileTests(unittest.TestCase):
    def test_media_and_document_snapshots(self):
        from controls import prepare_photos
        from tempfile import TemporaryDirectory
        from pathlib import Path
        with TemporaryDirectory(dir=".build") as root:
            folder = Path(root).resolve()
            target = folder / "target"
            target.mkdir()
            for name,data in [("clip.mp4",b"\0\0\0\x18ftypisom"),("voice.m4a",b"\0\0\0\x18ftypM4A "),
                              ("intro.txt",b"plain text"),("guide.pdf",b"%PDF-1.7\n")]:
                file = folder/name
                file.write_bytes(data)
                st = file.stat()
                asset = dict(url=file.as_uri(),inode=st.st_ino,size=st.st_size,
                             seconds=st.st_mtime_ns//10**9,nanos=st.st_mtime_ns%10**9)
                copy = Path(prepare_photos([asset],target)[0])
                self.assertEqual(copy.read_bytes(),data)
                self.assertEqual(copy.suffix,file.suffix)
            (folder/"run.command").write_bytes(b"echo test")
            asset.update(url=(folder/"run.command").as_uri())
            with self.assertRaises(ValueError):
                prepare_photos([asset],target)
