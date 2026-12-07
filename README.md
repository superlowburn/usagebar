# UsageBar

**See how much Claude, Codex, Gemini, MiniMax, and DeepSeek quota you have left — and whether a model is acting nerfed today — right from your Mac menu bar.**

No accounts to create. No subscriptions. Everything runs locally on your Mac.

![UsageBar popover showing quota left for Claude, Codex, Gemini, MiniMax and DeepSeek](docs/usagebar.png)

*Sample data shown — never real usage.*

---

## Quick Start (pick your lane)

### Option A: Just want the app? (Easiest — no Terminal needed)
1. Download **`UsageBar.app.zip`** from [**GitHub Releases**](https://github.com/superlowburn/usagebar/releases/latest).
2. Double-click the zip to unzip it, then drag **`UsageBar.app`** into your **Applications** folder.
3. Open **UsageBar**.
   - *First-launch tip:* Because the app is ad-hoc signed (not Apple-notarized), macOS may warn you the first time. **Right-click `UsageBar.app` → Open → Open** (or go to **System Settings → Privacy & Security → Open Anyway**). You only do this once.
4. Look at the top-right **menu bar** — UsageBar lives there (no Dock icon). Click the icon to open it, or press `Esc` to close.

### Option B: Build from source (1 command, devs & half-devs)
Requires **macOS 14+** and Apple's Command Line Tools (`xcode-select --install` if you don't have them yet):

```sh
git clone https://github.com/superlowburn/usagebar.git
cd usagebar
./build.sh --install
```

That builds `UsageBar.app`, copies it to `~/Applications`, and launches it.

---

## What It Shows

- **Remaining quota & reset countdowns:** Shows each provider's live 5-hour and/or 7-day usage window, percentage left, and exact countdown until reset. Switch the menu bar to text mode in **Settings** to see your tightest window at a glance (turns orange under 20% left, red under 5%).
- **Live model health dots (`IsItLobotomized`):** A small **green / yellow (`mixed`) / red (`nerfed?`)** dot sits right next to **Claude**, **Codex**, **Gemini**, and **DeepSeek**, pulled from [isitlobotomized.automadic.ai](https://isitlobotomized.automadic.ai). Hover for the live summary (official status + Reddit spike + crowd votes), or click to see the receipts.
- **Today's tokens & estimated cost:** Reads your local Claude Code and Codex logs on this Mac. Click any card to expand input/output/cache tokens and per-model cost estimates (Today, 7d, 30d, All time).
- **DeepSeek prepaid balance:** Shows remaining balance, 7-day burn rate, and rough days left.

---

## Connecting Providers (30 seconds)

| Provider | How to connect |
|---|---|
| **Claude** | **Automatic.** Uses your existing Claude Code login in macOS Keychain. |
| **Codex** | **Automatic.** Reads `~/.codex/auth.json` (falls back to local rollout snapshot if offline). |
| **Gemini** *(optional)* | Open **Settings → Gemini** and click **Connect from Chrome** (or paste a `batchexecute` cURL as fallback). Enterprise Code Assist CLI users (`~/.gemini/oauth_creds.json`) connect automatically. |
| **DeepSeek** *(optional)* | Open **Settings → API keys** and paste your API key. |
| **MiniMax** *(optional)* | Open **Settings → API keys** and paste your **M Plan** API key (pay-as-you-go keys don't expose quota). |

*Tip:* Unused providers simply show **Add key in Settings** instead of cluttering your bar with zeros. Turn on **Launch UsageBar at login** in Settings to keep it running automatically.

---

## Updates & Auto-Update

UsageBar checks GitHub Releases for newer versions automatically (on launch + every 6 hours):

- **Manual check:** Click the gear icon → **Check for Updates…** (changes to **Install Update vX.Y…** when a release is ready).
- **Auto-install (opt-in):** Open **Settings → Updates** and toggle **Auto-install updates when available**. UsageBar downloads the release zip, swaps `~/Applications/UsageBar.app` atomically (with rollback on error), and relaunches.

---

## Privacy & Security

- **100% local logs & keys:** Your API keys and cookies stay in your macOS login Keychain — never written to files, plists, logs, or screenshots. Your local Claude/Codex token logs never leave your Mac.
- **Zero telemetry, zero accounts:** UsageBar has no backend account and uploads nothing about your usage.
- **Network calls (read-only):** Only talks to the AI providers you actually enable (`api.anthropic.com`, `chatgpt.com`, `gemini.google.com`, `accounts.google.com`, `cloudcode-pa.googleapis.com`, `www.minimax.io`, `api.deepseek.com`), plus read-only public JSON from `isitlobotomized.automadic.ai/api/pulse` (model status dots) and `api.github.com/repos/superlowburn/usagebar/releases/latest` (update checks).

---

## For Developers

```sh
swift test                # run unit tests (requires full Xcode for XCTest)
swift run UsageBarProbe   # print live quotas & local log totals in Terminal
swift run                 # run unbundled from Terminal
./build.sh                # build dist/UsageBar.app
./build.sh --zip          # also package dist/UsageBar.app.zip for GitHub Releases
./build.sh --install      # build, install to ~/Applications, and launch
```

- **Handy flags:** `--show` (open popover on launch), `--settings` (open Settings), `--connect-gemini-chrome`, `--render-screenshot docs/usagebar.png`.
- **Fixture env vars:** `USAGEBAR_CLAUDE_DIR` and `USAGEBAR_CODEX_DIR` point the log scanner at test directories.
- **Editable pricing:** Costs are estimates (`local tokens × ~/Library/Application Support/UsageBar/pricing.json`). Edit `pricing.json` anytime from the gear menu.

### Known Limitations
- Claude, Codex, Gemini, and MiniMax quota endpoints are undocumented internal routes and may rate-limit (`429` triggers a 15-minute backoff and shows the last reading marked `stale`).
- Token and cost totals reflect **local CLI logs on this Mac only** (web/mobile chats aren't included).
- **Connect from Chrome** for Gemini temporarily needs Full Disk Access for `UsageBar.app` (you can turn FDA right back off after importing once).

---

## License

MIT — see [LICENSE](LICENSE).
