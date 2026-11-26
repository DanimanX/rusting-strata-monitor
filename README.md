# rustingstrata monitor

A small, dependency-light terminal dashboard for a running
`rustingstrata serve` instance (a Rust inference engine for Qwen3.5/3.6-family
GGUF models).

![strata-monitor live panel](docs/demo.gif)

*The GIF above is a real capture: 24 seconds of the panel polling a live server
while it was serving inference requests. Nothing in it is simulated.*

## What it shows

| Field | Source | Meaning |
|---|---|---|
| `state` | `GET /health` | `ok` · `loading` · `degraded` · `unreachable` |
| `uptime` | `strata_uptime_seconds` | Time since the server started |
| speed + sparkline | `serve.log` → `decode: N tok/s` | Decode throughput, last N samples |
| `VRAM` + bar | `strata_vram_used_bytes` / `..._total_bytes` | Device memory in use |
| `experts` | `strata_expert_hits_total` / `strata_expert_misses_total` | Share of routed experts computed on the CPU |
| `requests` | `strata_requests_total`, `..._prompt_tokens_total`, `..._cached_prompt_tokens_total`, `..._completion_tokens_total` | Request and token counters |

Everything comes from the two endpoints the server already exposes plus its
log file. No agent, no exporter, no sidecar.

## Quick start

```bash
# Live panel, refreshes every 2 s. Ctrl-C to quit.
./bin/strata-monitor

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
strata-monitor --no-color      # no ANSI escapes
strata-monitor --lang en       # English labels (default: es)
```

Environment variables: `STRATA_URL`, `STRATA_INTERVAL`, `STRATA_LOG`,
`STRATA_SPARK` (sparkline points, default 40) and `STRATA_LANG` (`es` | `en`).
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
against a running server. No X server needed: text is rendered to PNG with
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
- The panel reports what the server exposes. There is no GPU temperature or
  host CPU usage here; use `radeontop` or `nvidia-smi` alongside it.
- `--json` values are `null` when the corresponding metric is unavailable.

## License

MIT — see [LICENSE](LICENSE).
