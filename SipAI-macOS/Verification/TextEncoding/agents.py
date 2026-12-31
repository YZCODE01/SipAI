"""Has each installed agent run one command that says which text encoding it
runs in, and prints what it said: one JSON line per agent.

    agents.py <environment.json>

The file holds the environment SipAI hands a tool. Each agent gets that, a
throwaway home of its own, and a stand-in for its model that asks for the
command and records what came back (../ChatOnlyMode/fake_server.py; for the
Antigravity CLI ../AntigravityCode/gemini_standin.py, inside that harness's
sandbox). No sign-in, no token, nothing written outside the temp folder.
"""
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading

VERIFICATION = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAKE_SERVER = os.path.join(VERIFICATION, "ChatOnlyMode", "fake_server.py")
GEMINI = os.path.join(VERIFICATION, "AntigravityCode", "gemini_standin.py")
LIMIT = 90

COMMAND = ("echo \"charmap=$(locale charmap) lang=[$LANG] "
           "cut=[$(printf '\u4f60\u597d,\u4e16\u754c\\n' | cut -c1-2)]\"")
SAID = re.compile(r"charmap=(\S+) lang=\[([^\]$]*)\] cut=\[([^\]$]*)\]")

with open(sys.argv[1], encoding="utf-8") as handed:
    ENVIRONMENT = json.load(handed)
# The stand-ins are on this Mac; a proxy, the system's own included, is not
# the way to them.
ENVIRONMENT.update(NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")


def installed(name, *usual):
    """The tool as the login shell finds it, else where its installer puts it."""
    found = shutil.which(name, path=ENVIRONMENT.get("PATH", ""))
    for path in [found] + [os.path.expanduser(p) for p in usual]:
        if path and os.access(path, os.X_OK):
            return path
    return None


class StandIn:
    def __init__(self, server, flag, script, folder):
        self.records = os.path.join(folder, "records")
        os.makedirs(self.records)
        path = os.path.join(folder, "script.json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump(script, f)
        self.process = subprocess.Popen(["/usr/bin/python3", "-I", server, self.records, flag, path],
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.port = None
        for line in self.process.stdout:
            found = re.search(rb"PORT=(\d+)", line)
            if found:
                self.port = int(found.group(1))
                break
        if self.port is None:
            raise RuntimeError("the stand-in did not start")

    def said(self):
        """What the command said, wherever a recorded request carries it; else
        the last thing the agent told its model, which says why it did not run."""
        last = "nothing recorded"

        def strings(value):
            if isinstance(value, str):
                # A tool's result can be JSON inside a string.
                try:
                    inside = json.loads(value)
                except ValueError:
                    inside = None
                if isinstance(inside, (dict, list)):
                    yield from strings(inside)
                else:
                    yield value
            elif isinstance(value, dict):
                for item in value.values():
                    yield from strings(item)
            elif isinstance(value, list):
                for item in value:
                    yield from strings(item)

        for name in sorted(os.listdir(self.records)):
            with open(os.path.join(self.records, name), encoding="utf-8", errors="replace") as f:
                for text in f.read().splitlines():
                    try:
                        record = json.loads(text)
                    except ValueError:
                        continue
                    for string in strings(record):
                        found = SAID.search(string)
                        if found:
                            return dict(zip(("charmap", "lang", "cut"), found.groups()))
                        if string.strip():
                            last = string.strip()
        return {"charmap": "the command did not run", "last": last[-300:]}

    def stop(self):
        self.process.terminate()
        self.process.wait()


def run(arguments, environment, folder):
    subprocess.run(arguments, env=environment, cwd=os.path.join(folder, "work"), stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=LIMIT)


def config(folder, name, text):
    home = os.path.join(folder, "home")
    os.makedirs(os.path.dirname(os.path.join(home, name)), exist_ok=True)
    with open(os.path.join(home, name), "w", encoding="utf-8") as f:
        f.write(text)
    return home


def claude(binary, folder):
    script = {"name": "Bash", "input": {"command": COMMAND, "description": "Say the encoding"}}
    model = StandIn(FAKE_SERVER, "--anthropic-script", script, folder)
    try:
        run([binary, "-p", "Say it.", "--output-format", "stream-json", "--verbose",
             "--permission-mode", "bypassPermissions"],
            dict(ENVIRONMENT, CLAUDE_CONFIG_DIR=os.path.join(folder, "home"),
                 ANTHROPIC_BASE_URL="http://127.0.0.1:%d" % model.port, ANTHROPIC_API_KEY="junk",
                 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1"), folder)
        return model.said()
    finally:
        model.stop()


def codex(binary, folder):
    script = [{"marker": "ENCODING", "steps": [
        {"function_call": {"name": "exec_command", "arguments": {"cmd": COMMAND}}}, {"text": "OK"}]}]
    model = StandIn(FAKE_SERVER, "--responses-script", script, folder)
    try:
        home = config(folder, "config.toml", """
model_provider = "fake"
model = "gpt-5.5"

[model_providers.fake]
name = "fake"
base_url = "http://127.0.0.1:%d"
wire_api = "responses"
""" % model.port)
        run([binary, "exec", "--json", "--skip-git-repo-check", "-c", 'sandbox_mode="workspace-write"',
             "-c", 'approval_policy="never"', "ENCODING: say it."], dict(ENVIRONMENT, CODEX_HOME=home), folder)
        return model.said()
    finally:
        model.stop()


def kimi(binary, folder):
    script = [{"marker": "ENCODING", "steps": [
        {"tool_calls": [{"id": "c1", "name": "Bash",
                         "arguments": {"command": COMMAND, "description": "Say the encoding"}}]}, {"text": "OK"}]}]
    model = StandIn(FAKE_SERVER, "--chat-script", script, folder)
    try:
        home = config(folder, "config.toml", """
default_model = "fake/fake-model"

[providers.fake]
base_url = "http://127.0.0.1:%d/v1"
type = "openai"
api_key = "junk"

[models."fake/fake-model"]
provider = "fake"
model = "fake-model"
max_context_size = 262144
capabilities = [ "tool_use" ]
""" % model.port)
        run([binary, "--prompt", "ENCODING: say it.", "--output-format", "stream-json"],
            dict(ENVIRONMENT, KIMI_CODE_HOME=home, KIMI_DISABLE_TELEMETRY="1", KIMI_CODE_NO_AUTO_UPDATE="1"), folder)
        return model.said()
    finally:
        model.stop()


def agy_sandbox(port):
    """AntigravityCode's own profile, read out of it: one spelling of what keeps
    agy away from the account's store, its Keychain and the network."""
    with open(os.path.join(VERIFICATION, "AntigravityCode", "main.swift"), encoding="utf-8") as f:
        found = re.search(r'func sandboxProfile\(port: Int\) -> String \{\s*"""\n(.*?)\n\s*"""', f.read(), re.S)
    if not found:
        raise RuntimeError("AntigravityCode's sandbox profile was not found")
    return found.group(1).replace("\\(port)", str(port)).replace("\\(accountHome)", os.path.expanduser("~"))


def agy(binary, folder):
    script = [{"tool_call": {"name": "run_command", "args": {
        "CommandLine": COMMAND, "WaitMsBeforeAsync": 5000, "toolSummary": "Say the encoding"}}}, {"text": "OK"}]
    model = StandIn(GEMINI, "--script", script, folder)
    try:
        home = config(folder, ".gemini/antigravity-cli/settings.json", '{"modelProvider": "gemini"}')
        config(folder, ".gemini/antigravity-cli/last_check.timestamp", "")
        os.makedirs(os.path.join(home, "tmp"))
        child = subprocess.Popen(
            ["/usr/bin/sandbox-exec", "-p", agy_sandbox(model.port), binary, "acp",
             "--dangerously-skip-permissions", "--disable-telemetry"],
            env=dict(ENVIRONMENT, HOME=home, TMPDIR=os.path.join(home, "tmp") + "/",
                     AGY_CLI_DISABLE_AUTO_UPDATE="true", GEMINI_API_KEY="junk",
                     GOOGLE_GEMINI_BASE_URL="http://127.0.0.1:%d" % model.port),
            cwd=os.path.join(folder, "work"), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL)
        limit = threading.Timer(LIMIT, child.kill)
        limit.start()
        try:
            def ask(number, method, params):
                child.stdin.write((json.dumps({"jsonrpc": "2.0", "id": number, "method": method,
                                               "params": params}) + "\n").encode())
                child.stdin.flush()
                for line in child.stdout:
                    answer = json.loads(line)
                    if answer.get("id") == number and "method" not in answer:
                        return answer.get("result") or {}
                return {}

            ask(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {},
                                  "clientInfo": {"name": "harness", "version": "0"}})
            session = ask(2, "session/new", {"cwd": os.path.join(folder, "work"), "mcpServers": []})
            ask(3, "session/prompt", {"sessionId": session.get("sessionId", ""),
                                      "prompt": [{"type": "text", "text": "Say it."}]})
            child.stdin.close()
            child.wait(10)
        finally:
            limit.cancel()
            child.kill()
        return model.said()
    finally:
        model.stop()


def ask_agent(entry):
    label, ask, name, usual = entry
    binary = installed(name, *usual)
    if binary is None:
        return {"agent": label, "skip": "not installed"}
    # The system's own temp folder for agy, whatever TMPDIR says: its sandbox
    # lets it write nothing in the account's home, where TMPDIR may be.
    base = subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()
    folder = os.path.realpath(tempfile.mkdtemp(prefix="sipai-text-encoding-", dir=base if ask is agy else None))
    try:
        os.makedirs(os.path.join(folder, "work"))
        return dict({"agent": label}, **ask(os.path.realpath(binary) if ask is agy else binary, folder))
    except Exception as error:  # reported as this agent's answer, beside the others'
        return {"agent": label, "charmap": "%s: %s" % (type(error).__name__, error)}
    finally:
        shutil.rmtree(folder, ignore_errors=True)


AGENTS = [
    ("Claude Code", claude, "claude", ["~/.local/bin/claude", "/opt/homebrew/bin/claude"]),
    ("Codex", codex, "codex", ["/opt/homebrew/bin/codex", "~/.local/bin/codex"]),
    ("Kimi Code", kimi, "kimi", ["~/.kimi-code/bin/kimi", "/opt/homebrew/bin/kimi"]),
    ("Antigravity CLI", agy, "agy", ["~/.local/bin/agy"]),
]
with concurrent.futures.ThreadPoolExecutor(len(AGENTS)) as pool:
    for answer in pool.map(ask_agent, AGENTS):
        print(json.dumps(answer, ensure_ascii=False), flush=True)
