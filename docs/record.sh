#!/usr/bin/env bash
# record.sh — graba el panel strata-monitor y produce docs/demo.gif
#
# El GIF se genera a partir de capturas REALES del panel contra un servidor
# rustingstrata en marcha: nada está inventado ni simulado.
#
# Requiere: bash, ffmpeg con drawtext (libfreetype), ImageMagick y una fuente
# monoespaciada con caracteres de bloque (Iosevka o DejaVu Sans Mono).
# No necesita servidor gráfico: el texto se renderiza a PNG y de ahí a GIF.
#
# Uso:
#   ./docs/record.sh                     # 20 s de captura -> docs/demo.gif
#   ./docs/record.sh 40 docs/demo.gif
#
# Variables:
#   FONT, SIZE (pt), FPS, STRATA_URL, STRATA_SPARK, KEEP_WORK (dir para depurar)
set -euo pipefail

DURATION="${1:-20}"
OUT="${2:-$(dirname "$0")/demo.gif}"
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FONT="${FONT:-/usr/share/fonts/TTF/Iosevka-Regular.ttc}"
SIZE="${SIZE:-20}"
FPS="${FPS:-2}"
URL="${STRATA_URL:-http://127.0.0.1:8080}"
SPARKPOINTS="${STRATA_SPARK:-48}"

# Modelo en uso, para el cartel superior del GIF (sale del propio log/JSON).
MODEL="$("$SCRIPT_DIR/bin/strata-monitor" --json --url "$URL" 2>/dev/null |
  sed -n 's/.*"model":"\([^"]*\)".*/\1/p')"
MODEL="${MODEL:-unknown}"

WORK="${KEEP_WORK:-$(mktemp -d)}"
mkdir -p "$WORK"
if [ -z "${KEEP_WORK:-}" ]; then trap 'rm -rf "$WORK"' EXIT; fi

have() { command -v "$1" >/dev/null 2>&1; }
have ffmpeg || { echo "record.sh: falta ffmpeg" >&2; exit 1; }
have magick || have convert || { echo "record.sh: falta ImageMagick" >&2; exit 1; }
[ -r "$FONT" ] || { echo "record.sh: no encuentro la fuente $FONT (usa FONT=...)" >&2; exit 1; }

# --- 0. ¿hay servidor? Mejor fallar aquí que grabar un GIF de "unreachable" ---
if ! "$SCRIPT_DIR/bin/strata-monitor" --once --url "$URL" --no-color >/dev/null 2>&1; then
  echo "record.sh: $URL no responde de forma sana; arranca rustingstrata serve primero" >&2
  exit 1
fi

# --- 1. capturas: el panel real, un refresco por segundo, sin tty ---
# El script atiende TERM (trap INT TERM) y sale limpio. --panel: sin el menú,
# el GIF enseña el panel y no la pregunta de qué ver.
STRATA_INTERVAL=1 STRATA_SPARK="$SPARKPOINTS" \
  "$SCRIPT_DIR/bin/strata-monitor" --view panel --url "$URL" --no-color --lang en > "$WORK/raw.log" 2>&1 &
PANEL=$!
sleep "$DURATION"
kill -TERM "$PANEL" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PANEL" 2>/dev/null || break; sleep 0.2; done
kill -KILL "$PANEL" 2>/dev/null || true
wait "$PANEL" 2>/dev/null || true

# --- 2. partir el flujo en frames: cada refresco empieza por el sello de fecha ---
sed -E 's/\x1b\[[0-9;?]*[a-zA-Z]//g' "$WORK/raw.log" | expand -t 8 > "$WORK/clean.txt"
awk -v dir="$WORK" '
  /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]  strata-monitor/ {
    n++; f = sprintf("%s/frame_%03d.txt", dir, n); have = 1
  }
  have { print > f }
' "$WORK/clean.txt"

# Descarta frames truncados por el TERM final: debe estar el panel completo.
# (Antes el panel eran bloques separados por líneas en blanco sin cabecera; ahora
# es una cabecera + tab-line + cuerpo, así que el criterio es el tab-line.)
for f in "$WORK"/frame_*.txt; do
  grep -q '\[1 panel\]' "$f" 2>/dev/null || rm -f "$f"
done

FRAMES=$(find "$WORK" -name 'frame_*.txt' | wc -l)
if [ "$FRAMES" -lt 2 ]; then
  echo "record.sh: solo $FRAMES frame(s); ¿el panel falló? mira $WORK/raw.log" >&2
  exit 1
fi

# --- 3. geometría: celdas monoespaciadas; Iosevka ≈ 0.61 em de ancho ---
COLS=$(cat "$WORK"/frame_*.txt | awk '{ if (length($0) > m) m = length($0) } END { print m + 4 }')
# Nº de filas = máximo de líneas de un frame (no el ancho en caracteres)
ROWS=$(awk 'FNR == 1 { if (n0 && n0 > mx) mx = n0; n0 = 0 } { n0++ } END { if (n0 > mx) mx = n0; print mx + 2 }' "$WORK"/frame_*.txt)
CW=$(awk -v s="$SIZE" 'BEGIN { printf "%d", s * 0.625 + 0.5 }')
LH=$(awk -v s="$SIZE" 'BEGIN { printf "%d", s * 1.45 + 0.5 }')
W=$(( COLS * CW + 48 ))
H=$(( ROWS * LH + 76 ))

# --- 4. frames -> PNG (drawtext con textfile: se evita el infierno de escapes) ---
IMG=()
for f in "$WORK"/frame_*.txt; do
  png="${f%.txt}.png"
  ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "color=c=0x1e1e2e:s=${W}x${H}:d=1" \
    -vf "drawtext=fontfile=${FONT}:text='rustingstrata monitor  ·  live panel against a running server  ·  model ${MODEL}':expansion=none:fontcolor=0x88c0d0:fontsize=16:x=24:y=14,drawtext=fontfile=${FONT}:textfile='${f}':expansion=none:fontcolor=0xd8dee9:fontsize=${SIZE}:line_spacing=4:x=24:y=48" \
    -frames:v 1 -update 1 "$png"
  IMG+=("$png")
done

# --- 5. PNG -> GIF animado (ImageMagick, una paleta compartida de 32 colores) ---
DELAY=$((100 / FPS))   # centésimas de segundo por frame
if have magick; then MK=magick; else MK=convert; fi
"$MK" -delay "$DELAY" -loop 0 "${IMG[@]}" -colors 32 "$OUT"

echo "frames:  $FRAMES  (${W}x${H}, ${FPS} fps, ${DELAY} cs/frame)"
echo "salida:  $OUT"
ls -la "$OUT"
