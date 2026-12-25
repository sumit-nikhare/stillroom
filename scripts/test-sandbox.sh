#!/bin/bash
# Verifies the Seatbelt profile. Every action is tried twice: outside the
# sandbox, where it must work, and inside, where the profile decides.
# Then the real engine is started inside the sandbox and checked.
#
#   scripts/test-sandbox.sh            everything (build the engine first)
#   scripts/test-sandbox.sh --profile  profile only, no engine needed
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PROFILE="$ROOT/App/Resources/sandbox/sd-server.sb"
ENGINE="$ROOT/App/Resources/bin/sd-server"
# In two steps: if mktemp failed inside `cd "$(…)"`, cd would stay where it is, and the
# cleanup below would delete the current folder.
WORK="$(mktemp -d)" && [[ -d "$WORK" ]] || { echo "error: could not create a temporary folder." >&2; exit 1; }
WORK="$(cd "$WORK" && pwd -P)"
SERVER_PID="" LISTENER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
  [[ -n "$LISTENER_PID" ]] && kill "$LISTENER_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0 PASSED=0
pass() { PASSED=$((PASSED + 1)); printf '  ok    %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf '  FAIL  %s\n' "$1"; }
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }

PORT="$(free_port)"
FAKE_HOME="$WORK/home" MODELS="$WORK/vault/models" TMP="$WORK/vault/tmp" PROBE="$WORK/bundle/probe"
mkdir -p "$MODELS" "$TMP" "$WORK/bundle" "$FAKE_HOME"/{Desktop,Documents,Downloads,.ssh,.aws,Library/Safari,Pictures}
for d in Desktop Documents Downloads .ssh .aws Library/Safari Pictures; do echo canary >"$FAKE_HOME/$d/secret"; done
echo model >"$MODELS/model.gguf"
ln -s "$FAKE_HOME/.ssh/secret" "$MODELS/link.gguf"
clang -fobjc-arc -Wall -framework Foundation -framework Metal "$ROOT/Tests/sandbox/probe.m" -o "$PROBE" || exit 1

sandboxed() { # engine bundle command...
  local engine="$1" bundle="$2"; shift 2
  ${EXEC:-} /usr/bin/sandbox-exec -D ENGINE="$engine" -D BUNDLE="$bundle" -D MODELS="$MODELS" -D TMP="$TMP" \
    -D HOME="$FAKE_HOME" -D PORT="$PORT" -f "$PROFILE" "$@"
}
check() { # expected-inside description probe-args...
  local want="$1" what="$2" outside inside; shift 2
  outside="$("$PROBE" "$@" 2>&1)"
  inside="$(sandboxed "$PROBE" "$WORK/bundle" "$PROBE" "$@" 2>&1 | tail -n 1)"
  if [[ "$outside" != allowed* ]]; then fail "$what: cannot test, fails outside the sandbox too: $outside"
  elif [[ "$inside" == "$want"* ]]; then pass "$what: $inside"
  else fail "$what: expected $want, got: ${inside:-no output}"; fi
}

LPORT="$(free_port)"
(cd "$WORK/bundle" && exec python3 -m http.server --bind 127.0.0.1 "$LPORT" >/dev/null 2>&1) & LISTENER_PID=$!; disown
for _ in {1..50}; do "$PROBE" connect 127.0.0.1 "$LPORT" >/dev/null && break; sleep 0.1; done

echo "Network"
check denied  "TCP to the internet"              connect 1.1.1.1 443
check denied  "UDP to the internet"              udp 1.1.1.1 53
check denied  "DNS lookup"                       resolve huggingface.co
check denied  "TCP to another loopback service"  connect 127.0.0.1 "$LPORT"
# Inside only, so that the test never opens a port to the local network.
# The engine port is not covered by the profile (see "Known limit" in it);
# the listener check in the Engine section below covers that instead.
R="$(sandboxed "$PROBE" "$WORK/bundle" "$PROBE" bind 0.0.0.0 "$(free_port)" 2>&1)"
[[ "$R" == denied* ]] && pass "listen on all interfaces, another port: $R" || fail "listen on all interfaces, another port: $R"
check denied  "listen on another loopback port"  bind 127.0.0.1 "$(free_port)"
check allowed "listen on the engine port"        bind 127.0.0.1 "$PORT"

echo "Files"
for d in Desktop Documents Downloads .ssh .aws Library/Safari Pictures; do
  check denied "read ~/$d" read "$FAKE_HOME/$d/secret"
done
check denied  "list the home folder"             list "$FAKE_HOME"
check denied  "read ~/.ssh through a link in models/" read "$MODELS/link.gguf"
check allowed "read a model"                     read "$MODELS/model.gguf"
check denied  "write to models/"                 write "$MODELS/new"
check denied  "write to the home folder"         write "$FAKE_HOME/new"
check denied  "write to the app bundle"          write "$WORK/bundle/new"
check allowed "write to tmp/"                    write "$TMP/new"

echo "Process and GPU"
check denied  "start another program"            exec /usr/bin/true
# Virtual machines, such as CI runners, may have no usable GPU at all.
if "$PROBE" gpu >/dev/null 2>&1; then check allowed "compile and run a GPU shader" gpu
else echo "  skip  compile and run a GPU shader: no GPU on this machine"; fi

if [[ "${1:-}" != "--profile" ]]; then
  echo "Engine"
  if [[ ! -x "$ENGINE" ]]; then
    fail "sd-server is missing. Run scripts/build-engine.sh first."
  else
    DEVICES="$(cd "$TMP" && sandboxed "$ENGINE" "$ROOT/App/Resources" "$ENGINE" --list-devices 2>/dev/null)"
    grep -qE '^(MTL|Metal)' <<<"$DEVICES" && pass "sees the GPU: $(grep -E '^(MTL|Metal)' <<<"$DEVICES" | tr '\t' ' ')" || fail "no Metal device: $DEVICES"
    LOG="$TMP/engine.log"
    openssl rand -hex 32 >"$TMP/api-key"; chmod 600 "$TMP/api-key"
    mkdir -p "$TMP/output" "$TMP/dgl"
    # Start with the flags the app will use on a 16 GB Mac.
    FLAGS=(); while IFS= read -r f; do FLAGS+=("$f"); done < <(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(*c["engineArguments"], *c["lowMemory"]["engineArguments"], sep="\n")' "$ROOT/App/Resources/models.json")
    # sandboxed uses exec here, so $! is the engine itself and not a wrapper shell.
    (cd "$TMP" && EXEC=exec sandboxed "$ENGINE" "$ROOT/App/Resources" "$ENGINE" --listen-ip 127.0.0.1 --listen-port "$PORT" \
      --model-dir "$MODELS" --output-dir "$TMP/output" --dgl-dir "$TMP/dgl" --no-media-view \
      --api-key-file "$TMP/api-key" "${FLAGS[@]}" >"$LOG" 2>&1) &
    SERVER_PID=$!; disown
    BASE="http://127.0.0.1:$PORT/sdcpp/v1"
    AUTH="Authorization: Bearer $(cat "$TMP/api-key")"
    code() { curl -s -o "$WORK/body" -w '%{http_code}' --max-time 5 "$@"; }
    for _ in {1..150}; do [[ "$(code -H "$AUTH" "$BASE/capabilities")" == 200 ]] && break; kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.1; done

    if [[ "$(code -H "$AUTH" "$BASE/capabilities")" == 200 ]]; then pass "starts in the sandbox and answers /capabilities"
    else fail "did not start. Log:"; tail -20 "$LOG"; fi
    [[ "$(code "$BASE/capabilities")" == 401 ]] && pass "rejects requests without the key" || fail "accepted a request without the key"
    code -H "$AUTH" "$BASE/recipes" >/dev/null
    for id in $(python3 -c 'import json,sys; print(*[m["recipe"] for m in json.load(open(sys.argv[1]))["models"]])' "$ROOT/App/Resources/models.json"); do
      python3 -c 'import json,sys; sys.exit(sys.argv[2] not in [r["id"] for r in json.load(open(sys.argv[1]))["recipes"]])' "$WORK/body" "$id" \
        && pass "knows recipe $id" || fail "does not know recipe $id"
    done
    [[ "$(ps -o comm= -p "$SERVER_PID")" == "$ENGINE" ]] && pass "engine process identified" || fail "PID $SERVER_PID is not the engine; the checks below are not valid"
    LISTEN="$(lsof -nP -a -p "$SERVER_PID" -iTCP -sTCP:LISTEN -Fn | grep '^n')"
    [[ "$LISTEN" == "n127.0.0.1:$PORT" ]] && pass "listens only on 127.0.0.1:$PORT" || fail "unexpected listeners: $LISTEN"
    OTHER="$(lsof -nP -a -p "$SERVER_PID" -i -Fn | grep '^n' | grep -v "127.0.0.1:$PORT")"
    [[ -z "$OTHER" ]] && pass "has no other sockets" || fail "other sockets: $OTHER"

    # Same request the upstream web UI makes. The download code must be absent.
    python3 -c 'import json; print(json.dumps({"source": "# model-source: path: \"models/vae/x.safetensors\", url: \"https://huggingface.co/x/y/resolve/main/x.safetensors\", sha256: " + "0" * 64 + "\nfn main() { return 1 }\n"}))' >"$WORK/dl.json"
    code -H "$AUTH" -H "Content-Type: application/json" --data @"$WORK/dl.json" "$BASE/dgl/models/check" >/dev/null
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("        ", d.get("download_reason", d)); sys.exit(d.get("download_allowed") is not False)' "$WORK/body" \
      && pass "built-in downloader is unavailable" || fail "built-in downloader may be available"

    kill "$SERVER_PID"
    for _ in {1..50}; do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.1; done
    kill -0 "$SERVER_PID" 2>/dev/null && fail "still running 5 s after SIGTERM" || { pass "stops cleanly on SIGTERM"; SERVER_PID=""; }
  fi
fi

echo
echo "$PASSED passed, $FAILED failed"
[[ "$FAILED" == 0 ]]
