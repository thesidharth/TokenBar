# TokenBar

A lightweight, **100% local & read-only** macOS menu bar app that shows **usage limits (`%`) and refill countdown timers** for **ChatGPT (Codex)**, **Claude (Claude Code)**, and **Antigravity** right in your top menu bar.

Built natively with SwiftUI (`MenuBarExtra`) — no Electron, no background daemons, no API keys, no network calls.

## Features

- **Menu Bar Strip**: Full-color brand logos with live `%` and refill countdowns (`Limit & Time`, `Limit % Only`, or `Soonest Refill`).
- **Clean Limits Popover**: Shows 5-hour and 7-day limit bars with live ticking refill timers. Toggle between **Used %** and **Left %** in one click.
- **Show / Hide AI Providers**: Hide any provider individually from both the top menu bar and the popover.
- **Auto-Calibration & Manual Sync**: Enter the exact Used `%` shown in Claude or Antigravity to calibrate your local estimate in one click (`Sync 5h` / `Sync 7d`), or override refill timers (`+1h`, `+3h`, `+5h`, `Auto`).
- **Privacy First**: Strictly read-only parsing of local `.jsonl` session logs. Never reads `auth.json`, cookies, credentials, or makes outbound requests.
- **Lightweight**: ~1.1 MB app bundle, streaming 1 MB chunk parser with incremental byte-offset tailing, cached menu bar image rendering (~0.1% idle CPU), and zero growing files on disk.

## How Data Is Read

| Provider | Local Log Path (Read-Only) | Limit Source |
| --- | --- | --- |
| **ChatGPT (Codex)** | `~/.codex/sessions` (and `archived_sessions`) | **Live** — exact `used_percent` & `resets_at` from `rate_limits` |
| **Claude (Claude Code)** | `~/.claude/projects` | **Estimated** — deduplicated local active tokens vs calibrated 5h/7d threshold |
| **Antigravity** | `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` | **Estimated** — deduplicated local active tokens vs calibrated 5h/7d threshold |

> **Note:** Browser/mobile-only chats (`chatgpt.com`, `claude.ai`) are not stored in local session logs, so only local desktop/CLI activity on this Mac is counted.

## Requirements

- macOS 14.0+ (Sonoma or newer)
- Swift Command Line Tools (`xcode-select --install`) — full Xcode IDE is not required

## Build & Run

```bash
git clone https://github.com/thesidharth/TokenBar.git
cd TokenBar
bash build.sh
open TokenBar.app
```

To install permanently, drag `TokenBar.app` into `/Applications` and optionally enable **Launch at login** inside **Settings**.

### Gatekeeper Note (Pre-built Binaries)

If you distribute `TokenBar.app` without an Apple Developer ID certificate (ad-hoc signed), macOS Gatekeeper may block the first launch. Recipients can either build from source using `bash build.sh` or run:

```bash
xattr -cr TokenBar.app
```

## Custom Logos & Trademark Notice

Logo images live in `Resources/`:
- `chatgpt_logo.png`
- `claude_logo.png`
- `antigravity_logo.png`

TokenBar is an independent, unofficial utility and is **not affiliated with, endorsed by, or sponsored by OpenAI, Anthropic, or Google**. All product names, trademarks, and brand logos belong to their respective owners.

## License

MIT — see [LICENSE](LICENSE).
