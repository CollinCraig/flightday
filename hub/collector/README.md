# usage-collector

Summarises AI usage on one machine for the Flight Day Builder desk "AI usage", "AI agents" and "machines" tiles.

- Reads Claude Code session logs (`~/.claude/projects/**/*.jsonl`) and Codex CLI logs (`~/.codex/sessions/**/*.jsonl`).
- Output matches `web/usage.schema.json`.
- Python 3.8+, standard library only.

## Privacy

Only token counts, request counts, cost estimates, limit percentages, model names, timestamps, working-directory names and thread **titles** are read. Message bodies are never parsed into the output. Lines that are not usage/title/metadata records are skipped without being decoded.

## Use

```sh
./usage-collector                              # this host's report on stdout
./usage-collector -o report.json               # write to a file (atomic)
./usage-collector --publish                    # write ~/.local/share/flightday/usage/<host>.json ($FLIGHTDAY_USAGE_DIR)
./usage-collector --merge DIR -o usage.json    # merge DIR/*.json host reports into one document
./usage-collector --push DEVICE_IP:5555        # adb-push the report to a wall device (repeatable; --package app.flightday)
```

The wall reads the report from the URL in settings (`usage.url`), or — with no URL — from the file pushed to `/sdcard/Android/data/<package>/files/usage.json` (`--package`, default `app.flightday`). A report older than 15 minutes is shown as stale.

To keep the wall current, run it on a timer on each machine (cron / launchd / systemd), e.g. every 2 minutes with `--push` or `--publish`. Nothing is scheduled by default, and it has not been installed on any other machine.

## What the numbers mean

- **Tokens**: today (local midnight) and the rolling last 7 days, per model, split into input / output / cache read / cache write.
- **Cost**: an API list-price *estimate* from the `PRICES` table in the script (override with `--prices prices.json`). Subscriptions are not billed this way; the wall shows it with `≈`.
- **Claude limits**: Claude Code logs do not contain limit percentages. The 5-hour figure is a ccusage-style estimate: billable tokens in the current 5-hour block against `--claude-5h-budget` (calibrate it to your plan). It is flagged `estimated` and the wall shows `est.`. A weekly figure is only reported if you pass `--claude-weekly-budget`.
- **Codex limits**: taken from the `rate_limits` the CLI logs (real percentages and reset times).
- **Threads**: one per session; "running" means a log line in the last `--running-window` seconds (default 180). Titles come from the session's custom title, else the working-directory name.
- **Machine**: load, memory, free disk and uptime of the host, for the machines tile.

Cursor / Antigravity (Gemini) usage is not collected yet — there is no local log format to read. The wall shows nothing for it rather than inventing numbers.
