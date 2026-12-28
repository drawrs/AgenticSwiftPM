"""Offline Chat Completions fixture. Only handles requests on loopback."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Mock(BaseHTTPRequestHandler):
    timed_out = set()
    dropped = set()

    def stream(self, model):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(delta, finish=None):
            packet = {"choices": [{"delta": delta, "finish_reason": finish}]}
            self.wfile.write(("data: " + json.dumps(packet) + "\n\n").encode())
            self.wfile.flush()

        emit({"role": "assistant", "reasoning_content": "check"})
        if model == "text-stream":
            emit({"content": "Visible"})
            emit({"content": " reply"}, "stop")
            return
        for i, chunk in enumerate(['{"path":', '"View.swift",', '"text":"demo"}']):
            time.sleep(0.4)
            call = {"index": 0, "function": {"arguments": chunk}}
            if i == 0:
                call["id"] = "call_1"
                call["function"]["name"] = "create_file"
            emit({"tool_calls": [call]})
        if model == "truncated":
            return
        emit({}, "tool_calls")
        self.wfile.write(b"data: [DONE]\n\n")

    def plan(self, data):
        """OpenAI's Responses API as a ChatGPT plan sees it."""
        model = data["model"]
        assert data["store"] is False and data["stream"] is True
        assert "tools" not in data and "messages" not in data
        if model == "plan-renew" and self.headers["Authorization"] != "Bearer access-1":
            return self.fail(401, {"detail": "expired"})
        if model == "plan-blocked":
            return self.fail(403, {"error": {"code": "subscription_sharing_user_not_eligible"}})
        if model == "plan-batch" and len(data["input"]) > 11 and model not in self.dropped:
            self.dropped.add(model)
            return self.fail(429, {})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(kind, **fields):
            packet = json.dumps({"type": kind, **fields})
            self.wfile.write(("event: %s\ndata: %s\n\n" % (kind, packet)).encode())
            self.wfile.flush()

        def finish(*items):
            for item in items:
                emit("response.output_item.done", item=item)
            emit("response.completed", response={"output": list(items)})

        def say(text):
            for part in (text[:4], text[4:]):
                emit("response.output_text.delta", delta=part)
                time.sleep(0.08)
            finish({"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]})

        thought = {"type": "reasoning", "id": "rs_1", "encrypted_content": "sealed", "summary": []}

        def call(name, **args):
            finish(thought, {"type": "function_call", "call_id": name, "name": name, "arguments": json.dumps(args)})

        items = data["input"]
        last = items[-1]
        if model == "plan-batch":
            return self.batch(items, finish, say)
        if model == "interactive-plan":
            assert '"type":"questions"' in data["instructions"]
            return say(json.dumps({"type": "plan", "markdown": "1. Test the view."}))
        if model == "plan-limit":
            emit("response.output_text.delta", delta="Some")
            return emit("response.failed", response={"error": {"code": "subscription_sharing_usage_limit_exceeded"}})
        if model == "plan-cut":
            item = {"type": "function_call", "call_id": "x", "name": "create_file", "arguments": "{}"}
            return emit("response.output_item.done", item=item)
        if model == "plan-picture":
            parts = last["content"]
            assert parts[0]["type"] == "input_text" and parts[1]["type"] == "input_image"
            assert parts[1]["image_url"].startswith("data:image/jpeg;base64,/9j/")
            return say("saw it")
        tools = items[0]
        assert tools["type"] == "additional_tools" and tools["role"] == "developer"
        assert all(t["type"] == "function" and t["name"] and t["parameters"] for t in tools["tools"])
        if last.get("type") != "function_call_output":
            if tools["tools"][0]["name"] == "lookup":
                return call("lookup")
            assert model != "plan" or "Swift Playgrounds" in data["instructions"]
            return call("read_file", path="ContentView.swift")
        # Reasoning must come back unchanged, just before the call it led to.
        assert items[-3] == thought and items[-2]["call_id"] == last["call_id"]
        if last["call_id"] == "lookup":
            return say("The code is " + last["output"])
        if last["call_id"] == "read_file":
            return call("replace_text", path="ContentView.swift", old=last["output"], new="plan edit")
        assert last["output"].startswith("Saved")
        say("Plan done")

    def batch(self, items, finish, say):
        """Two replies with two calls each. Both use the same call IDs, and every item must come back as sent."""
        def turn(number, name, *calls):
            return [
                {"type": "reasoning", "id": "rs_%d" % number, "encrypted_content": "sealed/%d+=" % number,
                 "summary": [], "status": None},
                {"type": "message", "id": "msg_%d" % number, "role": "assistant", "phase": "commentary",
                 "content": [{"type": "output_text", "text": "Step %d \u2713" % number, "annotations": []}]},
            ] + [
                {"type": "function_call", "id": "fc_%d%d" % (number, i), "call_id": "call_%d" % i, "name": name,
                 "arguments": json.dumps(args, indent=1)} for i, args in enumerate(calls)
            ]

        def outputs(*texts):
            return [{"type": "function_call_output", "call_id": "call_%d" % i, "output": text}
                    for i, text in enumerate(texts)]

        path = "ContentView.swift"
        first = turn(1, "read_file", {"path": path}, {"path": "Package.swift"})
        # The second edit only works after the first one.
        second = turn(2, "replace_text", {"path": path, "old": "start", "new": "middle"},
                      {"path": path, "old": "middle", "new": "end"})
        assert items[0]["type"] == "additional_tools" and items[1]["role"] == "user"
        sent = items[2:]
        if not sent:
            return finish(*first)
        first_done = first + outputs("start", "manifest")
        if len(sent) == len(first_done):
            assert sent == first_done, sent
            return finish(*second)
        assert sent == first_done + second + outputs("Saved " + path, "Saved " + path), sent
        say("Batch done")

    def fail(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/v1/responses":
            return self.plan(data)
        assert self.path == "/v1/chat/completions"
        assert "forbidden" not in json.dumps(data)
        if data.get("stream"):
            return self.stream(data["model"])
        if data["model"] == "idle":
            time.sleep(1.5)
            return
        if data["model"] == "unavailable":
            self.send_error(504)
            return
        if data["model"] == "quota":
            self.send_error(429)
            return
        if data["model"] == "blind":
            self.send_error(400)
            return
        if data["model"] == "drop-once":
            session = self.headers["x-opencode-session"]
            if session not in self.dropped:
                self.dropped.add(session)
                time.sleep(0.5)
                return  # Closes the connection without answering.
        last = data["messages"][-1]
        msg = {"role": "assistant", "content": None}

        def tool(name, **args):
            msg["tool_calls"] = [{
                "id": name, "type": "function",
                "function": {"name": name, "arguments": json.dumps(args)}
            }]

        if data["model"] == "skill-check":
            assert "NeverShare" not in json.dumps(data)
            assert any(t["function"]["name"] == "read_skill" for t in data["tools"])
            if last["role"] == "user":
                assert "PinBody" in last["content"] and "AutoBody" not in last["content"]
                if "VoiceOver" in last["content"]:
                    assert "Candidate 2 Accessibility" in last["content"]
                    # Apple On-Device used the display name, then the project file reader.
                    tool("read_skill", number="2", path="Accessibility", offset="0")
                else:
                    assert "Candidate" not in last["content"]
                    msg["content"] = "Only the pin"
            elif "AutoBody" in last["content"]:
                tool("read_file", path="references/example.md")
            else:
                assert last["content"] == "Detailed guidance"
                msg["content"] = "Used reference"
        elif data["model"] in ("bad-plan", "bad-batch"):
            correcting = "invalid tool calls" in data["messages"][0]["content"]
            if data["model"] == "bad-batch":
                tool("create_file", path="Unexpected.swift", text="bad")
                msg["tool_calls"].append({"id": "broken", "function": {"name": "read_file", "arguments": "{"}})
            elif last["role"] == "user":
                tool("read_file", path="Package.swift")
                msg["tool_calls"][0]["function"]["arguments"] = {"path": "Package.swift"}
            elif correcting:
                assert last["content"] == "manifest" and len(data["messages"]) == 4
                msg["content"] = json.dumps({"type": "plan", "markdown": "Restyle the view."})
            else:
                tool("search", query=["view"])
        elif data["model"] == "web-overview":
            assert "WWDC26 highlights" in last["content"] and "Foundation Models" in last["content"]
            msg["content"] = "Apple discussed updates to Siri and Xcode."
        elif data["model"] == "web-test":
            names = [t["function"]["name"] for t in data["tools"]]
            assert "web_search" in names
            if last["role"] == "user":
                assert "Hello & welcome" in last["content"]
                if "create_file" in names:
                    tool("create_file", path="Example.swift", text="import SwiftUI")
                else:
                    msg["content"] = "A SwiftUI example"
            else:
                msg["content"] = "Created the example"
        elif data["model"] == "selected-plan":
            messages = data["messages"]
            assert last["role"] == "user"
            assert last["content"] == "Implement this plan:\nMake it blue."
            assert sum(m["content"].count("Make it blue.") for m in messages) == 1
            msg["content"] = "Blue selected"
        elif data["model"] == "paired":
            messages = data["messages"]
            assert "Batch independent reads" in messages[0]["content"]
            assert "batch independent edits to different files" in messages[0]["content"]
            files = ("One.swift", "Two.swift")
            if last["role"] == "user":
                operation = "read_file"
            else:
                results = messages[-2:]
                assert [r["tool_call_id"] for r in results] == [f"{len(messages)-3}-{i}" for i in range(2)]
                if last["content"].startswith("Saved"):
                    assert [r["content"] for r in results] == ["Saved " + path for path in files]
                    msg["content"] = "Both saved"
                    operation = None
                else:
                    assert [r["content"] for r in results] == ["one", "two"]
                    operation = "replace_text"
            if operation:
                calls = []
                for i, path in enumerate(files):
                    args = {"path": path}
                    if operation == "replace_text":
                        old = results[i]["content"]
                        args.update(old=old, new=old.upper())
                    tool(operation, **args)
                    calls.append(msg["tool_calls"][0])
                    calls[-1]["id"] = f"{len(messages)}-{i}"
                msg["tool_calls"] = calls
        elif data["model"] == "questions":
            assert all(t["function"]["name"] in ("read_file", "search", "list_files") for t in data["tools"])
            assert '"type":"questions"' in data["messages"][0]["content"]
            if last["content"] == "Start planning":
                msg["content"] = json.dumps({"type": "questions", "questions": [
                    {"id": "db", "prompt": "Storage?", "recommended": "a",
                     "options": [{"id": "a", "label": "Cloud"}, {"id": "b", "label": "Local"}]},
                    {"id": "ui", "prompt": "Color?", "options": [{"id": "a", "label": "Red"}]}
                ]})
            elif last["content"] == "Change direction":
                msg["content"] = "A plain reply"
            else:
                assert last["content"] == "Storage?\nLocal\n\nColor?\nBlue"
                assert "private draft" not in json.dumps(data)
                msg["content"] = json.dumps({"type": "plan", "markdown": "Build locally."})
        elif data["model"] == "diagnose":
            assert all(t["function"]["name"] in ("read_file", "search", "list_files") for t in data["tools"])
            assert all(m["content"] is None or isinstance(m["content"], str) for m in data["messages"])
            if last["role"] == "user":
                assert last["content"] == "Cannot find score"
                tool("read_file", path="ContentView.swift")
            else:
                msg["content"] = "Swift cannot find score.\n**Proposed fix:** Declare score."
        elif data["model"] == "readonly":
            assert all(t["function"]["name"] in ("read_file", "search", "list_files", "review_changes", "web_search") for t in data["tools"])
            tool("create_file", path="Bad.swift", text="bad")
        elif data["model"] == "picture":
            content = last["content"]
            if isinstance(content, list):
                urls = [p["image_url"]["url"] for p in content if p["type"] == "image_url"]
                assert all(u.startswith("data:image/jpeg;base64,/9j/") for u in urls)
                msg["content"] = "saw %d: %s" % (len(urls), content[0]["text"])
            else:
                assert all(isinstance(m["content"], str) for m in data["messages"])
                marked = any("(a picture was attached)" in m["content"] for m in data["messages"])
                msg["content"] = "text only, marked %s" % marked
        elif data["model"] == "earlier":
            msg["content"] = "|".join(m["content"] for m in data["messages"][1:-1])
        elif data["model"] in ("echo", "drop-once"):
            msg["content"] = last["content"]
        elif data["model"] == "overwrite" and last["role"] == "user":
            tool("create_file", path="ContentView.swift", text="rewrite")
        elif last["role"] == "tool" and last["tool_call_id"] == "create_file":
            assert "already exists" in last["content"]
            tool("read_file", path="ContentView.swift")
        elif last["role"] == "user":
            tool("lookup" if data["tools"][0]["function"]["name"] == "lookup" else "list_files")
        elif last["tool_call_id"] == "lookup":
            msg["content"] = last["content"]
        elif last["tool_call_id"] == "list_files":
            assert "Secrets.swift" not in last["content"]
            tool("read_file", path="ContentView.swift")
        elif last["tool_call_id"] == "read_file":
            if data["model"] == "pause-before-write":
                session = self.headers["x-opencode-session"]
                if session not in self.timed_out:
                    self.timed_out.add(session)
                    self.send_error(429)
                    return
            tool("replace_text", path="ContentView.swift", old=last["content"], new="mock edit")
        elif last["tool_call_id"] == "replace_text":
            assert last["content"].startswith("Saved")
            if data["model"] == "resume":
                session = self.headers["x-opencode-session"]
                if session not in self.timed_out:
                    self.timed_out.add(session)
                    self.send_error(504)
                    return
            msg["content"] = "Done"
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps({"choices": [{"message": msg}]}).encode())


server = HTTPServer(("127.0.0.1", 0), Mock)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
