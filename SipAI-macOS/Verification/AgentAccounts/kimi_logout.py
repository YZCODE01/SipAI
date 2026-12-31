"""Kimi Code's own server logout, with an API key beside a membership login.

    python3 -I kimi_logout.py <kimi> <membership|key>

The second argument names the account whose model is kimi's default. The login
is planted (a fake token, `expires_at` 0: kimi's "never refresh") in a
throwaway KIMI_CODE_HOME; every proxy is a dead port, so nothing leaves the
Mac. Prints one JSON line: whether kimi's server handed out its bearer, its
answer to the logout, and the config and credentials it left."""
import json, os, pty, re, select, shutil, socket, sys, tempfile, time, urllib.error, urllib.request

kimi, holder = sys.argv[1], sys.argv[2]
default = "kimi-code/k3" if holder == "membership" else "moonshotai/kimi-k3"
home = tempfile.mkdtemp(prefix="sipai-kimi-logout-")
os.makedirs(os.path.join(home, "credentials"))
with open(os.path.join(home, "config.toml"), "w") as f:
    f.write(f'''default_model = "{default}"

[providers."managed:kimi-code"]
type = "kimi"
base_url = "https://api.kimi.com/coding/v1"
api_key = ""

[providers."managed:kimi-code".oauth]
storage = "file"
key = "oauth/kimi-code"
oauth_host = "https://auth.kimi.com"

[providers.moonshotai]
base_url = "https://api.moonshot.ai/v1"
type = "openai"
api_key = "harness-key"

[models."kimi-code/k3"]
provider = "managed:kimi-code"
model = "k3"

[models."moonshotai/kimi-k3"]
provider = "moonshotai"
model = "kimi-k3"
''')
with open(os.path.join(home, "credentials", "kimi-code.json"), "w") as f:
    f.write('{"access_token":"harness-token","refresh_token":"","expires_at":0,'
            '"scope":"","token_type":"Bearer","expires_in":0}')

s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
env = {k: v for k, v in os.environ.items() if not k.startswith(("DYLD_", "KIMI_"))}
env.update(KIMI_CODE_HOME=home, KIMI_DISABLE_TELEMETRY="1", KIMI_CODE_NO_AUTO_UPDATE="1",
           KIMI_CLI_NO_AUTO_UPDATE="1", KIMI_CODE_OAUTH_HOST="https://auth.kimi.com")
for name in ("HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"):
    env[name] = env[name.lower()] = "http://127.0.0.1:9"
env.pop("NO_PROXY", None); env.pop("no_proxy", None)

# kimi prints its bearer on a terminal only (a pipe holds the line back).
pid, fd = pty.fork()
if pid == 0:
    os.execve(kimi, [kimi, "web", "--no-open", "--port", str(port)], env)
seen, token, deadline = b"", None, time.time() + 30
while token is None and time.time() < deadline:
    if select.select([fd], [], [], 0.5)[0]:
        try:
            seen += os.read(fd, 4096)
        except OSError:
            break
    m = re.search(rb"127\.0\.0\.1:%d[^\s]*#token=([A-Za-z0-9._~-]+)" % port, seen)
    if m:
        token = m.group(1).decode()

def call(path):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", method="POST", data=b"{}",
                                     headers={"Authorization": f"Bearer {token}",
                                              "Content-Type": "application/json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=30) as answer:
            return json.loads(answer.read().decode())
    except (urllib.error.URLError, ValueError, OSError) as error:
        return {"error": repr(error)}

logout = call("/api/v1/oauth/logout") if token else None
if token:
    call("/api/v1/shutdown")
time.sleep(1.5)
try:
    os.kill(pid, 9)
except ProcessLookupError:
    pass
with open(os.path.join(home, "config.toml")) as f:
    config = f.read()
credentials = os.listdir(os.path.join(home, "credentials"))
shutil.rmtree(home, ignore_errors=True)
print(json.dumps({"token": token is not None, "logout": logout, "config": config,
                  "credentials": credentials}))
