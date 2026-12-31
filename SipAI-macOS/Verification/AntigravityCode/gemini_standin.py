#!/usr/bin/env python3
"""A stand-in for the Gemini API on 127.0.0.1, for the Antigravity CLI.

agy sends a turn's model requests to the address in GOOGLE_GEMINI_BASE_URL
when its settings say `"modelProvider": "gemini"` and GEMINI_API_KEY is set
— any string: nothing here checks it, and nothing leaves the Mac.

    gemini_standin.py <records folder> --script <file>

Binds a free port and prints `PORT=<n>`. Answers:
  GET  …/models, …/models/<id>                a small model list
  POST …/models/<id>:streamGenerateContent    one answer, as server-sent events
  POST …/models/<id>:generateContent          the same answer as one object

A request that declares tools is the agent's own (a step of the turn); each
takes the next step of the script, a JSON list of:
  {"text": "…"}                         an answer
  {"tool_call": {"name": …, "args": …}}  a call of one of agy's tools
  {"error_status": 400}                  a refusal with that HTTP status
      "error_reason": "UNAVAILABLE"      (beside it) Google's status word for it
      "error_message": "…"               (beside it) the refusal's words; {MODEL}
                                         says the model the request named
  "hold": seconds                        (beside any of them) wait first
A call's arguments may say {TASK_ID}: the id of the background task an
earlier step of the conversation started, as agy named it in that step's
result ("… with task id: <conversation>/task-N").
A request that declares none is agy's request for a title, answered with one.
Every request is recorded as one line of <records>/requests.jsonl: its path,
the model, whether it is a step, the thinking level asked for, the step
taken, every text it carries, and what its last message carries.
"""
import json
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODELS = ["gemini-3.8-flash", "gemini-4-carbon", "gemini-3.1-pro"]


def model_entry(mid):
    return {"name": f"models/{mid}", "baseModelId": mid, "version": "standin", "displayName": mid,
            "inputTokenLimit": 1048576, "outputTokenLimit": 65536,
            "supportedGenerationMethods": ["generateContent", "countTokens"], "thinking": True}


class State:
    def __init__(self, records, script):
        self.records = records
        self.script = script
        self.lock = threading.Lock()
        self.step = 0

    def next_step(self):
        with self.lock:
            index = self.step
            self.step += 1
        return index, (self.script[index] if index < len(self.script) else {"text": "STANDIN-OK"})

    def record(self, entry):
        with self.lock:
            with open(os.path.join(self.records, "requests.jsonl"), "a") as f:
                f.write(json.dumps(entry) + "\n")


def declares_tools(body):
    return any(t.get("functionDeclarations") for t in body.get("tools") or [] if isinstance(t, dict))


def last_parts(body):
    contents = body.get("contents") or []
    if not contents:
        return []
    kinds = []
    for part in contents[-1].get("parts") or []:
        if not isinstance(part, dict):
            continue
        if "functionResponse" in part:
            kinds.append("functionResponse:" + str(part["functionResponse"].get("name")))
        elif "functionCall" in part:
            kinds.append("functionCall")
        elif "text" in part:
            kinds.append("text:" + part["text"][:200])
    return kinds


def all_texts(body):
    """Every text the request carries, in order, each cut short: what the
    conversation holds as the model is handed it."""
    return [part["text"][:200] for content in body.get("contents") or [] for part in content.get("parts") or []
            if isinstance(part, dict) and isinstance(part.get("text"), str)]


def function_responses(body):
    """What the last content hands the model back for each call, cut short."""
    contents = body.get("contents") or []
    if not contents:
        return []
    return [json.dumps(part["functionResponse"].get("response"))[:400]
            for part in contents[-1].get("parts") or []
            if isinstance(part, dict) and "functionResponse" in part]


def inline_images(body):
    """How many images the request carries, in any of its contents."""
    return sum(1 for content in body.get("contents") or [] for part in content.get("parts") or []
               if isinstance(part, dict) and "inlineData" in part)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def read_body(self):
        if "chunked" in (self.headers.get("Transfer-Encoding") or "").lower():
            raw = b""
            while True:
                size = int(self.rfile.readline().strip().split(b";")[0] or b"0", 16)
                if size == 0:
                    self.rfile.readline()
                    return raw
                raw += self.rfile.read(size)
                self.rfile.readline()
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def send_json(self, status, obj):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=UTF-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        if path.endswith("/models"):
            return self.send_json(200, {"models": [model_entry(m) for m in MODELS]})
        if "/models/" in path:
            return self.send_json(200, model_entry(path.rsplit("/models/", 1)[1]))
        self.send_json(404, {"error": {"code": 404, "message": "stand-in: no such route"}})

    def do_POST(self):
        st = self.server.state
        path = self.path.split("?", 1)[0]
        raw = self.read_body()
        try:
            body = json.loads(raw) if raw else {}
        except ValueError:
            body = {}
        if "/models/" not in path or ":" not in path.rsplit("/", 1)[-1]:
            return self.send_json(404, {"error": {"code": 404, "message": "stand-in: no such route"}})
        model, method = path.rsplit("/models/", 1)[1].split(":", 1)
        if method == "countTokens":
            return self.send_json(200, {"totalTokens": 42})
        main = declares_tools(body)
        thinking = ((body.get("generationConfig") or {}).get("thinkingConfig") or {}).get("thinkingLevel")
        index, step = st.next_step() if main else (None, {"text": "Stand-in title"})
        st.record({"path": path, "model": model, "main": main, "thinkingLevel": thinking,
                   "step": index, "texts": all_texts(body), "last_parts": last_parts(body), "responses": function_responses(body),
                   "inline_images": inline_images(body), "at": time.time()})
        if step.get("hold"):
            time.sleep(float(step["hold"]))
        if step.get("error_status"):
            code = int(step["error_status"])
            words = str(step.get("error_message", f"stand-in refusal {code}")).replace("{MODEL}", model)
            return self.send_json(code, {"error": {"code": code, "message": words,
                                                   "status": step.get("error_reason", "INVALID_ARGUMENT")}})
        if step.get("tool_call"):
            call = step["tool_call"]
            if "{TASK_ID}" in json.dumps(call):
                named = re.findall(r"task id: ([A-Za-z0-9_-]+/task-[0-9]+)", json.dumps(body))
                call = json.loads(json.dumps(call).replace("{TASK_ID}", named[-1] if named else ""))
            parts = [{"functionCall": {"name": call["name"], "args": call.get("args", {})}}]
        else:
            parts = [{"text": step.get("text", "STANDIN-OK")}]
        answer = {"candidates": [{"content": {"role": "model", "parts": parts}, "index": 0, "finishReason": "STOP"}],
                  "modelVersion": model,
                  "usageMetadata": {"promptTokenCount": 10, "candidatesTokenCount": 2, "totalTokenCount": 12}}
        if method == "generateContent":
            return self.send_json(200, answer)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            payload = ("data: " + json.dumps(answer) + "\r\n\r\n").encode()
            self.wfile.write(b"%x\r\n%s\r\n" % (len(payload), payload))
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass


class Server(ThreadingHTTPServer):
    daemon_threads = True


def end_with_parent(parent=os.getppid()):
    """End with the harness that started this stand-in: one stopped by a signal
    stops nothing it started, and this would go on listening."""
    while parent != 1 and os.getppid() == parent:
        time.sleep(1)
    os._exit(0)


def main():
    records = sys.argv[1]
    script = []
    if "--script" in sys.argv:
        with open(sys.argv[sys.argv.index("--script") + 1]) as f:
            script = json.load(f)
    os.makedirs(records, exist_ok=True)
    threading.Thread(target=end_with_parent, daemon=True).start()
    srv = Server(("127.0.0.1", 0), Handler)
    srv.state = State(records, script)
    print(f"PORT={srv.server_address[1]}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
