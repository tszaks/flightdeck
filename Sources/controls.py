"""Bound Hermes control replies and message reactions. No chat submission or shell evaluation."""
import asyncio
import json
import sys
from pathlib import Path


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
        elif user and row.get("role") == "assistant" and row.get("text", "").strip() == answer.strip():
            text, q = user.get("text", "").strip(), question.strip()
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


async def follow(client, sid, control, pending):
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
        if generation is not None and generation != control["generation"]:
            if type(generation) is int and generation < control["generation"]:
                continue
            raise ValueError()
        if kind == "session.replay_gap":
            raise ValueError()
        if kind in ("approval.request", "clarify.request"):
            if payload.get("prompt_id") != control["id"]:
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


async def main():
    sys.path.insert(0, str(Path.home() / ".hermes/hermes-agent"))
    from hermes_cli.gateway_client import connect_gateway
    request = json.load(sys.stdin)
    gateway = connect_gateway(sessions_only=True)
    client = await asyncio.wait_for(gateway.__aenter__(), timeout=10)
    try:
        await handle(client, request)
    finally:
        await asyncio.wait_for(gateway.__aexit__(*sys.exc_info()), timeout=5)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception:
        emit(type="result", exit_code=1, text="Couldn’t verify the pending request. Check this session in Hermes before retrying.")
