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
printf '[10:00:00] decode: 77.5 tok/s, 1000 tok\n[10:00:00] loaded smoke-model\n' > "$STRATA_LOG"

echo "servidor falso en $URL"

# --- sintaxis ---
check "bash -n limpio" "bash -n '$BIN'"

# --- salud y estado ---
OUT=$("$BIN" --once --url "$URL" --no-color --proc _smoke_no_such 2>&1); RC=$?
GOOD=$OUT        # se reutiliza abajo; OUT se reasigna con el servidor caído
check "--once sale con 0 cuando el servidor está sano" "[ $RC -eq 0 ]"
check "--once detecta estado ok" "printf '%s' \"\$OUT\" | grep -q 'estado: *ok'"
check "--once lee uptime" "printf '%s' \"\$OUT\" | grep -q '1h 00m 00s'"
check "--once lee VRAM" "printf '%s' \"\$OUT\" | grep -q '8.0 / 16.0 GiB'"
check "--once detecta 10% de expertos en CPU" "printf '%s' \"\$OUT\" | grep -q '10.0% en CPU'"
check "--once lee decode del log" "printf '%s' \"\$OUT\" | grep -q '77.5 tok/s'"

# --- JSON ---
J=$("$BIN" --json --url "$URL" --proc _smoke_no_such)
J_GOOD=$J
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

# --- RAM, proceso y modelo ---
check "--once muestra RAM del sistema" "case \"\$GOOD\" in *RAM:*) true ;; *) false ;; esac"
check "--json trae ram_total_bytes > 0" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if (json.load(sys.stdin)[\"ram_total_bytes\"] or 0) > 0 else 1)'"
check "--json trae ram_used_bytes y available" "printf '%s' \"\$J\" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d[\"ram_used_bytes\"] is not None and d[\"ram_available_bytes\"] is not None else 1)'"
check "--once lee el modelo del log" "case \"\$GOOD\" in *smoke-model*) true ;; *) false ;; esac"
check "--json trae model=smoke-model" "printf '%s' \"\$J\" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)[\"model\"]==\"smoke-model\" else 1)'"
check "--json trae la clave model_file" "printf '%s' \"\$J\" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if \"model_file\" in d else 1)'"
check "--json trae las claves de temperatura" \
  "printf '%s' \"\$J_GOOD\" | python3 -c 'import json,sys; d=json.load(sys.stdin); need={\"cpu_temp_c\",\"gpu_edge_c\",\"gpu_junction_c\",\"gpu_mem_c\",\"ram_temp_c\",\"temps_source\"}; sys.exit(0 if need <= set(d) else 1)'"
check "--once muestra la línea de temperaturas" "case \"\$GOOD\" in *temps:*) true ;; *) false ;; esac"
check "--json null si el proceso no existe" "printf '%s' \"\$J_GOOD\" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d[\"proc_rss_bytes\"] is None and d[\"proc_pids\"]==\"\" else 1)'"
EN=$("$BIN" --once --url "$URL" --lang en --no-color 2>&1)
check "--lang en llama model al modelo" "printf '%s' \"\$EN\" | grep -q 'model: *smoke-model'"

# --- vista de log (--tail, sin terminal) ---
printf '[10:00:01] request: POST /v1/chat/completions model=smoke-model prompt=5 tok\n\
[10:00:02] error: connection reset by peer\n\
[10:00:03] decode: 12.5 tok/s, 40 tok\n\
[10:00:04] panicked at core.rs:12\n\
[10:00:05] loaded smoke-model\n' >> "$STRATA_LOG"
T=$("$BIN" --tail --no-color 2>&1)
check "--tail muestra la cabecera" "printf '%s' \"\$T\" | grep -q 'strata-monitor · tail'"
check "--tail sin filtros muestra todo" "printf '%s' \"\$T\" | grep -q 'decode: 12.5 tok/s'"
TE=$("$BIN" --tail --filter 'decode:' --no-color 2>&1)
check "--tail --filter acota a decode" "printf '%s' \"\$TE\" | grep -q 'decode: 12.5 tok/s'"
check "--tail --filter no deja pasar el resto" "! printf '%s' \"\$TE\" | grep -q 'panicked'"
TE=$("$BIN" --tail --filter-err --no-color 2>&1)
check "--tail --filter-err trae la línea de error" "printf '%s' \"\$TE\" | grep -q 'connection reset'"
check "--tail --filter-err no trae decode" "! printf '%s' \"\$TE\" | grep -q 'decode: 12.5'"
STRATA_TAIL_LINES=1 "$BIN" --tail --filter 'decode:' --no-color >/dev/null 2>&1
check "--tail con log ilegible lo dice" \
  "printf '%s' \"\$('$BIN' --tail --log /no/such.log --no-color 2>&1)\" | grep -q 'no puedo leer el log'"
check "--panel sin terminal no hace tail infinito" "timeout 3 '$BIN' --panel --url '$URL' --no-color </dev/null >/dev/null 2>&1; [ \$? -eq 124 ]"

# --- TUI: ayuda con la Sigma y modo no interactivo ---
check "--help documenta --view" "'$BIN' --help | grep -q -- '--view'"
check "el arte de Sigma existe en el script" "grep -q 'Sigma de Mega Man X' '$BIN'"
NB=$(timeout 5 "$BIN" --no-color </dev/null 2>&1 || true)
check "sin terminal y sin banderas: cola filtrada del log y sale" \
  "case \"\$NB\" in *'strata-monitor'*' tail '*) true ;; *) false ;; esac"
check "--panel sin terminal sigue en bucle" "timeout 2 '$BIN' --panel --url '$URL' --no-color </dev/null >/dev/null 2>&1; [ \$? -eq 124 ]"

# --- TUI interactivo en una pty (teclas, congelar, vistas, Sigma, salida) ---
if python3 -c 'import pty' 2>/dev/null; then
  # -u: sin él, el heredoc del script traga la entrada estándar y algunas
  # pruebas se quedan esperando una tecla que nunca llega.
  TUI=$(python3 -u "$ROOT/tests/tui_pty.py" "$BIN" /tmp/_smoke_tui.log 2>/dev/null </dev/null)
  for c in "arranca en el panel" "el modelo en uso sale en la cabecera" "s congela" "ayuda con la Sigma" "abre el log" "aparece sola" "Tab vuelve al panel" "Ctrl-C no mata" "q sale con 0" "se despide"; do
    check "TUI: $c" "printf '%s' \"\$TUI\" | grep -q '^ok .*$c'"
  done
fi

# --- opciones inválidas ---
"$BIN" --nope >/dev/null 2>&1; RC=$?
check "opción desconocida sale con 2" "[ $RC -eq 2 ]"

echo
printf 'resultado: %d ok, %d fallos\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
