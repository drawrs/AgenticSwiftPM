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

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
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

        if data["model"] == "readonly":
            assert all(t["function"]["name"] in ("read_file", "search", "list_files", "review_changes") for t in data["tools"])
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
