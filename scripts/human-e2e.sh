#!/usr/bin/env bash
# Human-like black-box E2E: build the shipped jar, run it against a local
# stub implementing the Ollama HTTP API, and assert user-visible outcomes
# (health, models, chat, agent tool, RAG ingest+query, voice status).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p e2e-artifacts
# Local stub only: never route 127.0.0.1 through a corporate/egress proxy.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY
PORT="${E2E_PORT:-18080}"; STUB="${E2E_STUB_PORT:-11435}"
BASE="http://127.0.0.1:$PORT"
MVN="${MVN:-mvn}"
command -v java >/dev/null || { echo "java not on PATH" | tee e2e-artifacts/FAIL.txt; exit 1; }
"$MVN" -B -q -DskipTests package ${MAVEN_ARGS:-}
python3 - "$STUB" > e2e-artifacts/ollama-stub.log 2>&1 <<'PY' &
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, obj):
        b = json.dumps(obj).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        if self.path == "/api/tags":
            self.reply({"models": [{"name": "llama3.2"}]})
        else:
            b = b"Ollama is running"
            self.send_response(200); self.send_header("Content-Length", str(len(b)))
            self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path == "/api/embed":
            self.reply({"embeddings": [[1.0, 0.0, 0.0]]})
        else:
            self.reply({"message": {"role": "assistant",
                        "content": "Stubbed answer."}, "done": True})
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
STUB_PID=$!
JAR=$(ls target/*.jar | grep -v original | head -1)
OLLAMA_BASE_URL="http://127.0.0.1:$STUB" java -Djava.net.preferIPv4Stack=true -jar "$JAR" --server.port="$PORT" \
  > e2e-artifacts/app.log 2>&1 &
PID=$!
trap 'kill $PID $STUB_PID 2>/dev/null || true' EXIT
python3 - "$BASE" <<'PY'
import json, sys, time, urllib.request
base = sys.argv[1]
def req(path, data=None):
    r = urllib.request.Request(base + path,
        data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=20) as resp:
        return resp.status, resp.read().decode()
deadline = time.time() + 90
while True:
    try:
        if req("/api/health")[0] == 200: break
    except Exception:
        if time.time() > deadline: raise SystemExit("gateway did not start")
        time.sleep(2)
checks = []
def check(name, cond, detail=""):
    checks.append((name, bool(cond)))
    print(("PASS " if cond else "FAIL ") + name, detail)
_, body = req("/api/health"); h = json.loads(body)
check("health gateway+ollama up", h == {"gateway": "up", "ollama": "up"}, body)
_, body = req("/api/models")
check("models listed", "llama3.2" in body, body[:120])
_, body = req("/api/chat", {"messages": [{"role": "user", "content": "Say hi"}]})
check("chat answer", json.loads(body)["content"] == "Stubbed answer.", body[:160])
_, body = req("/api/agent", {"message": "calculate 6 * 7"})
a = json.loads(body)
check("agent local tool 42", a["intent"] == "TOOL" and "42" in a["reply"], body[:160])
_, body = req("/api/rag/ingest", {"source": "notes.md",
    "text": "The gateway caches identical chat requests for ten minutes."})
check("rag ingest", json.loads(body)["chunksIngested"] >= 1, body[:160])
_, body = req("/api/rag/query", {"question": "How long are answers cached?", "topK": 2})
q = json.loads(body)
check("rag query cites source", q["answer"] == "Stubbed answer."
      and q["sources"][0]["source"] == "notes.md", body[:200])
_, body = req("/api/voice/status"); v = json.loads(body)
check("voice degrades gracefully", v["stt"] is False and v["tts"] is False, body)
open("e2e-artifacts/result.json", "w").write(json.dumps(
    {"checks": [{"name": n, "pass": p} for n, p in checks]}, indent=2))
if not all(p for _, p in checks): raise SystemExit("human E2E FAILED")
print("Human E2E PASSED", len(checks), "checks")
PY
