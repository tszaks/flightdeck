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
