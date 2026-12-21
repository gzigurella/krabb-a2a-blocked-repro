#!/usr/bin/env bash
# Reproduces: a Krabb task that stops for its owner (status "blocked") reads as TASK_STATE_WORKING
# over A2A forever, with no reason, so an A2A caller can't tell it will never finish.
#
# Linux x86_64 or aarch64, with curl and python3. Everything lives in a temporary folder; no paid model:
# a scripted OpenAI-compatible model on loopback asks for a tool that doesn't exist.
set -euo pipefail

VERSION=${KRABB_VERSION:-0.1.2}
MODEL_PORT=${MODEL_PORT:-28800}
A2A_PORT=${A2A_PORT:-28788}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/krabb-a2a-blocked.XXXXXX")
export KRABB_HOME=$WORK/home KRABB_KEYRING=0
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; }
trap cleanup EXIT
say() { printf '\n== %s\n' "$*"; }

say "krabb $VERSION into $WORK"
arch=$(uname -m)
archive=krabb-core-v$VERSION-$arch-unknown-linux-gnu.tar.gz
base=https://github.com/krabblab/krabb/releases/download/v$VERSION
curl -fsSL "$base/$archive" -o "$WORK/$archive"
curl -fsSL "$base/SHA256SUMS" -o "$WORK/SHA256SUMS"
(cd "$WORK" && grep " $archive\$" SHA256SUMS | sha256sum -c --quiet -)
mkdir -p "$WORK/x" "$WORK/bin"
tar -xzf "$WORK/$archive" -C "$WORK/x"
cp "$(find "$WORK/x" -type f -name krabb -print -quit)" "$(find "$WORK/x" -type f -name krabb-daemon -print -quit)" "$WORK/bin/"
export PATH=$WORK/bin:$PATH
krabb --version

say "a home with one agent, 'repro', on the scripted model, and one A2A client, 'partner'"
mkdir -m 700 "$KRABB_HOME"
krabb doctor --fix >/dev/null
krabb plugin install "local@$VERSION" --yes >/dev/null
krabb plugin install "a2a@$VERSION" --yes >/dev/null
KRABB_LOCAL_URL=http://127.0.0.1:$MODEL_PORT/v1 krabb plugin setup local --from-env >/dev/null
cat >>"$KRABB_HOME/config.toml" <<EOF

[agents.repro]
provider = "local"
model = "scripted"

[clients.partner]
agents = ["repro"]
tools = true
approval = "auto"
EOF
TOKEN=$(krabb client token partner --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')

say "the scripted model, the daemon and krabb a2a serve"
python3 -I "$HERE/fake_model.py" "$MODEL_PORT" 2>"$WORK/model.log" & PIDS+=($!)
krabb-daemon >"$WORK/daemon.log" 2>&1 & PIDS+=($!)
krabb a2a serve --listen "127.0.0.1:$A2A_PORT" >"$WORK/a2a.log" 2>&1 & PIDS+=($!)
URL=http://127.0.0.1:$A2A_PORT/agents/repro
for _ in $(seq 1 30); do curl -fs "$URL/.well-known/agent-card.json" >/dev/null && break; sleep 1; done
rpc() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$1" "$URL"; }

say "SendMessage"
mid=$(python3 -c 'import uuid; print(uuid.uuid4())')
# Until the daemon is up, the A2A server answers "Krabb is not running"; the same messageId is safe to resend.
for _ in $(seq 1 30); do
  sent=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"SendMessage\",\"params\":{\"message\":{\"messageId\":\"$mid\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"Look something up.\"}]},\"configuration\":{\"returnImmediately\":true}}}")
  case "$sent" in *"not running"*) sleep 2 ;; *) break ;; esac
done
echo "$sent"
task=$(echo "$sent" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["task"]["id"])')

say "GetTask every 5 s for 60 s"
for i in $(seq 5 5 60); do
  sleep 5
  echo "${i}s: $(rpc "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"GetTask\",\"params\":{\"id\":\"$task\"}}")"
done

say "Krabb's own view of the same task"
krabb session list 2>&1 | head -20
python3 - "$KRABB_HOME" "$task" <<'EOF'
import json, sys, pathlib
index = json.loads((pathlib.Path(sys.argv[1]) / "data/sessions/index.json").read_text())
def find(o):
    if isinstance(o, dict):
        if o.get("id") == sys.argv[2]:
            return o
        o = list(o.values())
    if isinstance(o, list):
        for x in o:
            r = find(x)
            if r:
                return r
t = find(index) or {}
print("status:", t.get("status"))
EOF
echo
echo "Expected: GetTask says the task stopped (input-required or failed, with the reason)."
echo "Actual:   TASK_STATE_WORKING for as long as you ask, while Krabb has it 'blocked'."
echo "Logs: $WORK"
