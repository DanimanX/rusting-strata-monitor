#!/usr/bin/env python3
"""tui_pty.py — prueba de teclado del TUI de strata-monitor en una pty real.

Una terminal es lo único que no se puede simular con pipes: stty, las teclas de
un solo carácter y el Ctrl-C que repinta. Este script abre una pty, arranca el
monitor y pulsa: s (congelar), s (reanudar), ? (ayuda con la Sigma), Esc, 2
(vista de log), Tab, Ctrl-C y q. Imprime una línea por comprobación y sale con
1 si alguna falla.

Uso: ./tests/tui_pty.py [bin/strata-monitor] [fichero-de-log]
"""
import os
import pty
import re
import select
import subprocess
import sys
import time

BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "bin", "strata-monitor")
LOG = sys.argv[2] if len(sys.argv) > 2 else "/tmp/_tui_pty.log"
ESC = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")

if not os.path.exists(LOG):
    with open(LOG, "w") as fh:
        fh.write("[00:00:00] loaded smoke-model\n[00:00:01] error: seeded line\n")

master, slave = pty.openpty()
proc = subprocess.Popen([BIN, "--log", LOG], stdin=slave, stdout=slave, stderr=slave,
                        preexec_fn=os.setsid, env={**os.environ, "TERM": "xterm-256color"})
os.close(slave)
buf = b""


def pump(seconds):
    global buf
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([master], [], [], 0.05)
        if ready:
            try:
                buf += os.read(master, 65536)
            except OSError:
                break


def text():
    return ESC.sub("", buf.decode(errors="replace")).replace("\r", "")


def press(key, wait=1.6):
    global buf
    buf = b""
    os.write(master, key if isinstance(key, bytes) else key.encode())
    pump(wait)
    return text()


fails = 0


def check(name, ok):
    global fails
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        fails += 1
    return ok


pump(2.0)
first = text()
check("arranca en el panel, sin menú previo", "[1 panel]" in first and ("EN VIVO" in first or "LIVE" in first))
check("1/2 en la línea de pestañas", "[1 panel]" in first and "2 log" in first)
check("el modelo en uso sale en la cabecera", ("modelo:" in first or "model:" in first) and "smoke-model" in first)
check("s congela", "CONGELADO" in press("s") or "FROZEN" in text())
press("s")
check("? muestra la ayuda con la Sigma", "===========" in press("?"))
esc = press(b"\x1b", 2.5)
check("Esc cierra la ayuda", "===========" not in esc.split("[1 panel]")[-1])
check("2 abre el log sin salir del proceso", "strata-monitor · tail" in press("2", 2.0))
with open(LOG, "a") as fh:
    fh.write("[00:00:09] request 31337: Broken pipe (os error 32)\n")
pump(1.2)
check("una línea nueva aparece sola (tail en vivo)", "31337" in text())
check("p repinta con el preset de errores", "filtros: err" in press("p", 2.0))
check("Tab vuelve al panel", "[1 panel]" in press("\t", 2.0))
press(b"\x03", 1.2)
check("Ctrl-C no mata el proceso", proc.poll() is None)
press("q", 1.2)
try:
    rc = proc.wait(timeout=5)
except subprocess.TimeoutExpired:
    proc.kill()
    rc = -1
check("q sale con 0", rc == 0)
check("la Sigma se despide", "===========" in text())

print(f"\nresultado: {fails} fallos")
sys.exit(1 if fails else 0)
