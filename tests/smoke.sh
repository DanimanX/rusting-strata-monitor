#!/usr/bin/env bash
# smoke.sh — autotest del panel contra un servidor falso local.
# No necesita rustingstrata: levanta un `nc`/python que sirve /health y /metrics
# con la misma forma que el servidor real, y comprueba estados y códigos de salida.
#
# Uso: ./tests/smoke.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/bin/strata-monitor"
fail=0
pass=0

ok()   { pass=$((pass + 1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)

HEALTH='{"slots":1,"status":"ok","waiting":2}'
METRICS='# HELP strata_up 1 when a model is loaded.
strata_up 1
strata_slots 1
strata_busy 1
strata_waiting 2
strata_uptime_seconds 3600
strata_requests_total 42
strata_prompt_tokens_total 1000
strata_cached_prompt_tokens_total 400
strata_completion_tokens_total 2000
strata_vram_used_bytes 8589934592
strata_vram_total_bytes 17179869184
strata_ram_cap_bytes 68719476736
strata_expert_hits_total 900
strata_expert_misses_total 100'

cat > /tmp/_fake_strata.py <<PY
import http.server, socketserver
HEALTH = r'''$HEALTH'''
METRICS = r'''$METRICS'''
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = HEALTH if self.path == "/health" else METRICS
        if self.path not in ("/health", "/metrics"):
            self.send_response(404); self.end_headers(); return
        b = body.encode()
        self.send_response(200); self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(b))); self.end_headers()
        self.wfile.write(b)
    def log_message(self, *a): pass
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(("127.0.0.1", $PORT), H) as s:
    s.serve_forever()
PY

python3 /tmp/_fake_strata.py & FAKE=$!
trap 'kill $FAKE 2>/dev/null; rm -f /tmp/_fake_strata.py /tmp/_smoke.log' EXIT
for _ in $(seq 1 50); do curl -s -m 1 "http://127.0.0.1:$PORT/health" >/dev/null && break; sleep 0.1; done

URL="http://127.0.0.1:$PORT"
export STRATA_LOG=/tmp/_smoke.log
printf '[10:00:00] decode: 77.5 tok/s, 1000 tok\n' > "$STRATA_LOG"

echo "servidor falso en $URL"

# --- sintaxis ---
check "bash -n limpio" "bash -n '$BIN'"

# --- salud y estado ---
OUT=$("$BIN" --once --url "$URL" --no-color 2>&1); RC=$?
check "--once sale con 0 cuando el servidor está sano" "[ $RC -eq 0 ]"
check "--once detecta estado ok" "printf '%s' \"\$OUT\" | grep -q 'estado: *ok'"
check "--once lee uptime" "printf '%s' \"\$OUT\" | grep -q '1h 00m 00s'"
check "--once lee VRAM" "printf '%s' \"\$OUT\" | grep -q '8.0 / 16.0 GiB'"
check "--once detecta 10% de expertos en CPU" "printf '%s' \"\$OUT\" | grep -q '10.0% en CPU'"
check "--once lee decode del log" "printf '%s' \"\$OUT\" | grep -q '77.5 tok/s'"

# --- JSON ---
J=$("$BIN" --json --url "$URL")
check "--json es JSON válido" "printf '%s' \"\$J\" | python3 -m json.tool >/dev/null 2>&1"
check "--json trae requests_total=42" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"requests_total\"]==42 else 1)'"
check "--json trae state=ok" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"state\"]==\"ok\" else 1)'"
check "--json trae cpu_expert_pct=10.0" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"cpu_expert_pct\"]==10.0 else 1)'"

# --- etiquetas en inglés ---
EN=$("$BIN" --once --url "$URL" --lang en --no-color 2>&1)
check "--lang en usa etiquetas inglesas" "printf '%s' \"\$EN\" | grep -q 'requests:'"
check "por defecto las etiquetas son españolas" "printf '%s' \"\$OUT\" | grep -q 'peticiones:'"

# --- servidor caído ---
DEAD="http://127.0.0.1:1"
OUT=$("$BIN" --once --url "$DEAD" --no-color 2>&1); RC=$?
check "--once sale con 1 si no hay servidor" "[ $RC -eq 1 ]"
check "--once informa unreachable" "printf '%s' \"\$OUT\" | grep -q unreachable"
J=$("$BIN" --json --url "$DEAD" 2>/dev/null); RC=$?
check "--json sale con 1 si no hay servidor" "[ $RC -eq 1 ]"
check "--json marca http_ok=false" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"http_ok\"] is False else 1)'"
check "--json usa null en métricas ausentes" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"vram_used_bytes\"] is None else 1)'"

# --- opciones inválidas ---
"$BIN" --nope >/dev/null 2>&1; RC=$?
check "opción desconocida sale con 2" "[ $RC -eq 2 ]"

echo
printf 'resultado: %d ok, %d fallos\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
