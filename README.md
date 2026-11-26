# rustingstrata monitor

A small, dependency-light terminal dashboard for a running
`rustingstrata serve` instance (a Rust inference engine for Qwen3.5/3.6-family
GGUF models). One process, two views: the live panel and the server log, switched
with `1` and `2`.

![strata-monitor live panel](docs/demo.gif)

*The GIF above is a real capture: the panel polling a live server while it was
serving inference requests (`qwen3.6-35b-a3b`, Vulkan). Nothing in it is
simulated.*

## What it shows

| Field | Source | Meaning |
|---|---|---|
| `state` | `GET /health` | `ok` · `loading` · `degraded` · `unreachable` |
| `model` | `serve.log` → `loaded X` / `model=X`, else the process' `--model` | Alias of the model being served, plus its GGUF file name when they differ. Shown in the header (both views) and as its own row |
| `uptime` | `strata_uptime_seconds` | Time since the server started |
| `RAM` + bar | `/proc/meminfo` | Host memory in use / total (`MemTotal - MemAvailable`) |
| `temps` | `/sys/class/hwmon`, `/sys/class/thermal` | CPU package, GPU edge/junction/mem and the hottest DIMM |
| `rustingstrata` | `/proc/PID/status` | Server RSS, split into own pages and mmap (model) |
| speed + sparkline | `serve.log` → `decode: N tok/s` | Decode throughput, last N samples |
| `VRAM` + bar | `strata_vram_used_bytes` / `..._total_bytes` | Device memory in use |
| `experts` | `strata_expert_hits_total` / `strata_expert_misses_total` | Share of routed experts computed on the CPU |
| `requests` | `strata_requests_total`, `..._prompt_tokens_total`, `..._cached_prompt_tokens_total`, `..._completion_tokens_total` | Request and token counters |

Everything comes from the two endpoints the server already exposes plus its
log file. No agent, no exporter, no sidecar.

## Quick start

```bash
# The app: one process, two views. 1 = panel, 2 = log, q to quit.
./bin/strata-monitor

# Start in a given view (same app, no key press needed).
./bin/strata-monitor --view panel
./bin/strata-monitor --view log

# One snapshot, suitable for cron, waybar, tmux status or alerting.
./bin/strata-monitor --once

# One snapshot as JSON, ready for jq.
./bin/strata-monitor --json | jq .
./bin/strata-monitor --json | jq -r '.decode_tok_s'
```

Install it on your `PATH`:

```bash
install -m 755 bin/strata-monitor ~/.local/bin/strata-monitor
```

## Options

```
strata-monitor                 # live panel (default 2 s refresh)
strata-monitor --once          # one text snapshot, exit 0/1
strata-monitor --json          # one JSON snapshot, exit 0/1
strata-monitor --interval 5    # refresh interval, seconds
strata-monitor --url URL       # server base URL (default http://127.0.0.1:8080)
strata-monitor --log PATH      # server log (default ~/.local/state/rustingstrata/serve.log)
strata-monitor --filter REGEX  # log filter, repeatable (grep -E, OR'ed)
strata-monitor --filter-err    # start from the errors preset
strata-monitor --proc NAME     # process to measure (default rustingstrata)
strata-monitor --no-color      # no ANSI escapes
strata-monitor --lang en       # English labels (default: es)
```

Environment variables: `STRATA_URL`, `STRATA_INTERVAL`, `STRATA_LOG`,
`STRATA_SPARK` (sparkline points, default 40), `STRATA_TAIL_LINES` (history
shown when entering the log view, default 20), `STRATA_PROC` and `STRATA_LANG`
(`es` | `en`).
`NO_COLOR` is honoured.

Labels default to Spanish; pass `--lang en` or set `STRATA_LANG=en` for English
(the demo GIF is recorded with `--lang en`).

## Exit codes and states

| State | Condition | Exit |
|---|---|---|
| `ok` | `/health` reports `ok`/`idle`/`ready`, or `strata_up 1` | 0 |
| `loading` | Server answers but `strata_up` is `0` | 1 |
| `degraded` | Server answers, model is up, but `/health` reports a problem | 1 |
| `unreachable` | No HTTP answer from `/health` | 1 |

`busy=1` is **not** a failure: with `slots=1` and one generation in flight it is
the normal operating state.

## Keys

The app runs in one process: switching views does not re-exec or start a second
monitor, and the throughput history survives the switch. It borrows the shape
of the `strata` monitor (numbered view tabs, a freeze key, `?` for help) without
its Python/Textual stack:

```
1 / 2      panel / log          s      freeze the display (data keeps flowing)
Tab        log -> panel         r      refresh now
?          help (with Sigma)    q      quit
Ctrl-C     redraw, not quit
```

In the log view `1-9` set the history instead of switching (use `Tab` to come
back); the title shows `[panel]` or `[log]` so it is always clear where you are.

## Log view

The log view tails the server log in real time. Lines are coloured by
severity (errors red, warnings yellow, hits bold, decode/prefill green) and the
filters combine with OR, like `grep -E 'a|b'`. Keys:

```
e  errors + warnings          E  only hard errors (error/fail/panic/OOM)
r  requests & completions     d  decode/prefill progress
l  load-time lines            f  your own regex (replaces the previous one)
p  back to the errors preset  0  no filter (everything)
1-9  history: 10..90 lines    Tab back to the panel
```

`Ctrl-C` redraws instead of quitting; `q` (or `Ctrl-\`) exits. Rotation is
handled: the view follows the file name, so a logrotate rename does not stop it.
The same switch works from the command line: `--view log --filter-err`.

## Integration examples

Poll every 10 s and warn when the server goes away:

```bash
while :; do
  strata-monitor --once >/dev/null || notify-send "strata: $(strata-monitor --json | jq -r .state)"
  sleep 10
done
```

Feed a status bar (waybar custom module):

```json
{ "custom/strata": { "exec": "strata-monitor --json | jq -r '\"\\\\(.decode_tok_s // \\"-\\") tok/s \\\\(.state)\"'",
                     "interval": 5, "return-type": "text" } }
```

## Recording the demo GIF

`docs/record.sh` regenerates `docs/demo.gif` by capturing the panel for real
against a running server (`--panel --lang en`; the caption names the model read
from `strata-monitor --json`). No X server needed: text is rendered to PNG with
ffmpeg's `drawtext` and assembled into a GIF.

```bash
./docs/record.sh            # 20 s -> docs/demo.gif
./docs/record.sh 40 docs/demo.gif
```

Requires `ffmpeg` (with libfreetype) and ImageMagick, plus a monospaced font
containing block glyphs (`Iosevka` or `DejaVu Sans Mono`). Point `FONT=` at one
if the default path does not exist.

## Notes and limits

- Throughput is read from the server's log, so it reflects only lines written
  since the process started. Rotating the log mid-run leaves a gap.
- Temperatures are read straight from `/sys` (no `lm-sensors` needed) and are
  coloured green/yellow/red at ten degrees below and at the kernel's own
  critical point: CPU from `coretemp`/`k10temp` (package, not per core), GPU
  from `amdgpu` (`edge`, `junction`, `mem` — the hotspot is the one that warns
  in RDNA), RAM from the DDR5 DIMM sensors (`spd5118`), reporting the hottest
  module. Cards that expose nothing under `/sys` get one `nvidia-smi` query if
  that tool exists; that path has not been exercised on NVIDIA hardware.
- `--json` values are `null` when the corresponding metric is unavailable
  (including every temperature on a machine with no readable sensors);
  `temps_source` says where they came from.
- The model is read from the log (`loaded …` on start, or `model=…` on every
  request) and falls back to the server process' `--model` argument, so the
  header keeps naming it even if the log is rotated or unreadable. `--json`
  exposes both `model` (alias) and `model_file` (GGUF basename).
- `RAM` is host memory: `used` means `MemTotal - MemAvailable`. The server's RSS
  is shown split into own pages (`RssAnon`) and mmap (`RssFile`, mostly the
  weights) — the latter also shows up as page cache, not as "used" memory.
- The process row is matched by `pgrep -x rustingstrata`, falling back to
  `pgrep -f 'rustingstrata serve'`; use `--proc` if yours is named differently.
- The key-driven app needs a terminal; piped, `--tail` prints the log and exits,
  and `--panel` degrades to a plain refreshing loop.
- Its only external helper while it runs is one `tail -F` on the log (log view
  only). Nothing is installed and there is no Python or Node dependency.

## License

MIT — see [LICENSE](LICENSE).
