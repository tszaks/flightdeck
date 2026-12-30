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
