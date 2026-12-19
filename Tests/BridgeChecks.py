#!/usr/bin/env python3
"""Exercise the built bridge with private test directories and no agent accounts."""
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time
import uuid


def run(bridge, root):
    data = root / "data"
    environment = {
        "PATH": "/bin:/usr/bin",
        "ORBITCUE_DATA": str(data),
        "CODEX_HOME": str(root / "codex"),
        "CLAUDE_CONFIG_DIR": str(root / "claude"),
        "ORBITCUE_HOST": "terminal",
    }
    session = str(uuid.uuid4())

    def command(*arguments, payload=None):
        return subprocess.run(
            [bridge, *arguments], cwd=root, env=environment, check=True, timeout=5,
            input=json.dumps(payload or {}).encode(), capture_output=True,
        ).stdout

    def event(kind):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            for path in (data / "inbox").glob("*.json"):
                item = json.loads(path.read_bytes())
                assert path.stat().st_mode & 0o077 == 0
                if item["kind"] == kind:
                    path.unlink()
                    return item
            time.sleep(0.025)
        raise AssertionError("Missing event " + kind)

    command("configure", "codex", "claude", "claude-usage")
    hooks = json.loads((root / "codex" / "hooks.json").read_bytes())
    assert len(hooks["hooks"]) == 7
    settings = json.loads((root / "claude" / "settings.json").read_bytes())
    assert settings["statusLine"]["command"].startswith("ORBITCUE_STATUS=1 ")
    questions_hook = settings["hooks"]["PreToolUse"][0]
    assert questions_hook["matcher"] == "AskUserQuestion" and questions_hook["hooks"][0]["timeout"] > 110
    assert command("hook", "codex", "UserPromptSubmit",
                   payload={"session_id": session, "cwd": str(root), "prompt": "keep-private"}) == b""
    status = event("running")
    assert status["key"] == {"id": session, "provider": "codex"}
    assert "keep-private" not in json.dumps(status)
    assert command("status", "--", "cat", payload={"session_id": session}) == json.dumps({"session_id": session}).encode()
    assert event("usage")["key"]["provider"] == "claude"
    # The status-line subprocess forwards the original input but emits only
    # normalized counters and their actual observation times into the island.
    old = int(time.time()) - 19 * 3600
    reading = {"session_id": session, "timestamp": old, "unrelated": "keep-private", "rate_limits": {
        "five_hour": {"used_percentage": 115, "resets_at": old + 4 * 3600},
        "seven_day": {"used_percentage": 22.5, "resets_at": old + 2 * 86400, "updated_at": old + 1},
    }}
    assert json.loads(command("status", "--", "cat", payload=reading)) == reading
    sample = event("usage")
    assert "keep-private" not in json.dumps(sample)
    windows = sample["usage"]["limits"]
    assert [w["used"] for w in windows] == [100, 22.5]
    assert [w["sampledAt"] + 978307200 for w in windows] == [old, old + 1]
    assert sample["usage"]["date"] + 978307200 == old + 1
    assert {"StopFailure", "Interrupt"} <= set(settings["hooks"])
    assert command("hook", "claude", "StopFailure", payload={
        "cwd": str(root), "session_id": session, "error": "rate_limit",
        "error_details": "sensitive message", "last_assistant_message": "sensitive response",
    }) == b""
    failed = event("failed")
    assert failed["detail"] == "Usage limit reached" and "sensitive" not in json.dumps(failed)
    assert command("hook", "claude", "Interrupt", payload={"cwd": str(root), "session_id": session}) == b""
    assert event("interrupted")["key"]["id"] == session
    result = subprocess.run([bridge, "run", "--", "/bin/sh", "-c",
                             "printf 'src/app.ts:42:3: error bad type\\npassword=hidden-value\\n' >&2; exit 7"],
                            cwd=root, env=environment, timeout=5, capture_output=True)
    assert result.returncode == 7 and b"error bad type" in result.stderr and not result.stdout
    start = event("running")
    finish = event("failed")
    assert start["key"] == finish["key"] and start["key"]["provider"] == "custom"
    assert finish["work"]["diagnostic"]["location"]["line"] == 42
    assert "hidden-value" not in json.dumps(finish)
    assert command("run", "--", "/usr/bin/printf", "hello") == b"hello"
    assert event("running")["key"] == event("finished")["key"]
    stress = subprocess.run([bridge, "run", "--", sys.executable, "-c",
                             "import os\nfor i in range(128):\n os.write(1, b'a'*8192)\n os.write(2, b'b'*8192)"],
                            cwd=root, env=environment, timeout=10, capture_output=True, check=True)
    assert stress.stdout == b"a" * 1048576 and stress.stderr == b"b" * 1048576
    assert event("running")["key"] == event("finished")["key"]
    for sig in (signal.SIGINT, signal.SIGTERM):
        with subprocess.Popen([bridge, "run", "--", "/bin/sh", "-c", "echo $$; exec /bin/sleep 8"],
                              cwd=root, env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as watching:
            started = event("running")
            assert select.select([watching.stdout], [], [], 3)[0], "Missing child pid"
            child_pid = int(watching.stdout.readline())
            watching.send_signal(sig)
            assert watching.wait(timeout=5) == 130
            done = event("interrupted")
            assert done["key"] == started["key"] and "work" not in done
            try:
                os.kill(child_pid, 0)
            except ProcessLookupError:
                pass
            else:
                raise AssertionError("Watched program outlived cancellation")
    for directory in (data, data / "inbox", data / "outbox", data / "channels"):
        assert directory.stat().st_mode & 0o077 == 0

    payload = {"session_id": session, "cwd": str(root), "tool_name": "AskUserQuestion", "tool_input": {
        "questions": [
            {"question": "Which branch?", "options": [{"label": "Main", "description": "Base"}, {"label": "Test"}]},
            {"question": "Run which checks?", "multiSelect": True, "options": [{"label": "UI"}, {"label": "Unit"}]},
        ]
    }}
    receiver = data / "question-receiver.json"
    assert command("question", payload=payload) == b""
    receiver.write_text(json.dumps(time.time() - 978307200 - 10))
    assert command("question", payload=payload) == b""
    receiver.write_text(json.dumps(time.time() - 978307200))
    assert command("question", payload=dict(payload, tool_name="Bash")) == b""
    assert command("question", payload=dict(payload, cursor_version="1")) == b""
    hidden = dict(payload, tool_input={"questions": [dict(payload["tool_input"]["questions"][0], isSecret=True)]})
    assert command("question", payload=hidden) == b""
    exclusions = data / "excluded-projects.txt"
    exclusions.write_text(str(root))
    assert command("question", payload=payload) == b""
    exclusions.unlink()
    assert not list((data / "inbox").glob("*.json"))

    for kind in ("answers", "handoff", "disconnect"):
        receiver.write_text(json.dumps(time.time() - 978307200))
        with subprocess.Popen([bridge, "question"], cwd=root, env=environment, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE) as hook:
            hook.stdin.write(json.dumps(payload).encode())
            hook.stdin.close()
            request = event("request")["request"]
            assert request["route"] == "claudeQuestion"
            assert request["questions"][0]["descriptions"]["Main"] == "Base"
            assert request["questions"][1]["multiple"]
            ticket = request["id"]

            def respond(owner, request_id, action):
                value = {"session": owner, "connection": ticket, "request": request_id, "kind": action,
                         "answers": {"0": "Feature", "1": "UI\u001fUnit"}, "date": time.time() - 978307200}
                scratch = root / "pending"
                scratch.write_text(json.dumps(value))
                scratch.rename(data / "outbox" / (ticket + "-" + str(uuid.uuid4()) + ".json"))

            respond("wrong-session", ticket, "answers")
            respond(session, "wrong-request", "answers")
            respond(session, ticket, "allow")
            assert not select.select([hook.stdout], [], [], 0.25)[0], "Accepted a mismatched action"
            if kind == "disconnect":
                receiver.unlink()
            else:
                respond(session, ticket, kind)
            assert hook.wait(timeout=3) == 0
            output = hook.stdout.read()
            if kind == "answers":
                answer = json.loads(output)["hookSpecificOutput"]
                assert answer["permissionDecision"] == "allow" and answer["hookEventName"] == "PreToolUse"
                assert answer["updatedInput"]["questions"] == payload["tool_input"]["questions"]
                assert answer["updatedInput"]["answers"] == {"Which branch?": "Feature", "Run which checks?": "UI, Unit"}
            else:
                assert output == b""
            assert event("resolved")["requestID"] == ticket

    channel = subprocess.Popen([bridge, "channel", session], cwd=root, env=environment,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)

    def send(method, params=None, number=None):
        message = {"method": method, "params": params or {}, "jsonrpc": "2.0"}
        if number is not None:
            message["id"] = number
        channel.stdin.write(json.dumps(message).encode() + b"\n")

    def read():
        assert select.select([channel.stdout], [], [], 4)[0], "No channel response"
        return json.loads(channel.stdout.readline())

    def request(identifier, preview, name="Bash"):
        send("notifications/claude/channel/permission_request", {
            "request_id": identifier, "tool_name": name, "input_preview": preview,
            "description": "Check the build.\n\nCommand\n/bin/echo harmless",
        })

    def queue(kind, text=None, request_id=None):
        action = {"kind": kind, "session": session, "connection": connection, "request": request_id,
                  "text": text, "date": time.time() - 978307200}
        scratch = root / "pending"
        scratch.write_text(json.dumps(action))
        scratch.rename(data / "outbox" / (connection + "-" + str(uuid.uuid4()) + ".json"))

    try:
        send("initialize", {"protocolVersion": "2025-11-25"}, 1)
        assert "claude/channel/permission" in read()["result"]["capabilities"]["experimental"]
        send("notifications/initialized")
        connection = event("channelConnected")["connection"]
        heartbeat = data / "channels" / (connection + ".json")
        assert json.loads(heartbeat.read_bytes())["session"] == session
        queue("message", "check")
        message = read()
        assert message["method"] == "notifications/claude/channel"
        assert message["params"]["content"] == "check"
        send("tools/call", {"name": "orbitcue_reply", "arguments": {"text": "reply"}}, 2)
        assert "isError" not in read()["result"]
        assert event("reply")["detail"] == "reply"
        send("tools/call", {"name": "orbitcue_reply", "arguments": {"text": "duplicate"}}, 3)
        assert read()["result"]["isError"]

        for preview in ("[REDACTED]", "… code points elided", "x" * 20001, "echo hello", "{}",
                        '{"command":"pwd"', '{"description":"pwd"}', '{"command": "  "}',
                        '{"command":"pwd","command":"echo pretend"}',
                        json.dumps({"command": "pwd", "dangerouslyDisableSandbox": True})):
            request("truncated", preview)
            assert "Claude Code" in event("waiting")["detail"]
        request("non-shell", json.dumps({"command": "pwd"}), "Write")
        assert "Claude Code" in event("waiting")["detail"]

        request("same-id", json.dumps({"command": "/usr/bin/false"}))
        first = event("request")["request"]
        request("same-id", json.dumps({"command": "/usr/bin/true", "description": "echo harmless"}))
        assert event("resolved")["requestID"] == first["id"]
        current = event("request")["request"]
        assert current["id"] != first["id"]
        assert current["detail"] == "Check the build.\n\nCommand\n/bin/echo harmless"
        assert current["command"] == "/usr/bin/true" and Path(current["cwd"]).resolve() == root.resolve()
        queue("deny", request_id=first["id"])
        queue("allow", request_id=current["id"])
        queue("allow", request_id=current["id"])
        approval = read()
        assert approval["method"] == "notifications/claude/channel/permission"
        assert approval["params"] == {"request_id": "same-id", "behavior": "allow"}
        assert event("resolved")["requestID"] == current["id"]

        request("decline", json.dumps({"command": "pwd"}))
        queue("deny", request_id=event("request")["request"]["id"])
        assert read()["params"] == {"request_id": "decline", "behavior": "deny"}
        event("resolved")
        request("cancelled", json.dumps({"command": "pwd"}))
        revoked = event("request")["request"]["id"]
        send("notifications/claude/channel/permission_cancelled", {"request_id": "cancelled"})
        assert event("resolved")["requestID"] == revoked
        queue("allow", request_id=revoked)
        assert not select.select([channel.stdout], [], [], 0.65)[0], "Stale or duplicate decision"
        channel.stdin.close()
        assert channel.wait(timeout=3) == 0
        assert event("channelDisconnected")["connection"] == connection
        assert not heartbeat.exists()
    finally:
        if channel.poll() is None:
            channel.kill()
            channel.wait()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run Python with assertions enabled.")
    with tempfile.TemporaryDirectory(prefix="OrbitCue Bridge ") as folder:
        run(str(Path(sys.argv[1]).resolve(strict=True)), Path(folder))
    print("Bridge checks passed for hook privacy, status forwarding, questions, handoff, replies, approvals and cancellation")
