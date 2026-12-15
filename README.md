# UsageBar

**Know how much AI usage you have left — and whether your AI is acting dumb today — right from your Mac menu bar.**

UsageBar opens against the right edge of your Mac, below the menu bar. Choose **Quick task**, **Everyday**, or **Deep reasoning** to see a suggestion and an alternative. UsageBar never switches models or spends credits to make a recommendation.

![UsageBar showing a task recommendation and remaining provider capacity](docs/usagebar.png)

*Sample data shown — never real usage.*

---

## What It Actually Does

**Now** ranks current, usable plans ahead of prepaid credit. Low quota and mixed performance reports count against a plan; poor reports, expired readings, and breaks exclude it. **Why this pick?** shows the reasons. **Getting stupid?** takes that provider out of suggestions for one hour. Expand its row to resume early.

In **Settings → Picks**, set a first choice, model and reasoning effort for each task. Automatic model hints match names from your last 30 days of local logs, not a verified catalog. Codex defaults to low, medium or high effort by task. In **General → Display → Custom pins**, pick providers, order them and choose what each displays. Manual refresh is in the gear menu.

1. **Shows how much usage you have left before you hit a wall.**
   Click a row for all limits and reset times. At 20% remaining or less, UsageBar compares live readings 10–60 minutes apart. It only predicts exhaustion before reset and within twice the observed interval. Outdated readings are labeled and excluded from forecasts.
2. **Tells you if an AI is acting "nerfed" for everyone else right now.**
   [Is It Lobotomized?](https://isitlobotomized.automadic.ai) verdicts appear beside provider names. Expand a row for the report. Codex shares a signal with ChatGPT; these are not individual model benchmarks. Missing reports do not count against a provider.
3. **Tracks your local usage and estimated spend.**
   Open **Insights** when local logs are available. Select a period and expand Claude or Codex for tokens and estimated costs by model.
4. **Watches your DeepSeek balance.**
   Shows how much prepaid credit you have left and roughly how many days it will last at your current pace.

---

## Install (1 minute, no Terminal needed)

Requires **macOS 14 (Sonoma) or newer**.

1. Download **`UsageBar.app.zip`** from [**GitHub Releases**](https://github.com/superlowburn/usagebar/releases/latest).
2. Double-click the zip file, then drag **`UsageBar.app`** into your **Applications** folder.
3. Open **UsageBar**.
   - **If macOS says it can't verify the developer:** Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to UsageBar, then confirm **Open**. *(On macOS 14 Sonoma, you can also right-click `UsageBar.app` → **Open**. You only need to do this once — the app isn't paid-notarized through Apple yet.)*
4. Look at the **top-right of your screen** (the menu bar). Click the icon to open UsageBar; click again or press `Esc` to close.

> **Tip:** Open the gear menu → **Settings** to turn on **Launch UsageBar at login** and **Auto-install updates** so you never have to manually re-download it.

---

## Connect Your AI Tools

- **Claude:** Works automatically if you're signed into Claude Code on your Mac.
- **ChatGPT / Codex:** Works automatically if you're signed into Codex on your Mac.
- **Gemini** *(optional)*: In **Settings → Providers → Gemini**, use **Manual setup** without Full Disk Access, or **Connect from Chrome** for a one-time import. UsageBar renews the saved session in the background and checks it after wake. If renewal fails, it retries after 30 seconds and 2 minutes without reading Chrome. A revoked Google session still requires a new sign-in.
- **DeepSeek / MiniMax** *(optional)*: Open **Settings → API keys** and paste your key.

Anything you don't use just stays out of your way.

UsageBar checks quota resets even with the menu closed. After a temporary network or server failure it retries the affected provider after 30 seconds, then 2 minutes, before returning to normal polling. Rate limits pause that provider for 15 minutes. Last known readings stay marked as stale until a fresh result arrives.

---

## Privacy

- **Everything stays on your Mac.** UsageBar has no account, no cloud backend, and no tracking.
- **Your keys stay in Apple's Keychain.** API keys and imported Gemini Google session cookies (`__Secure-1PSID`, `__Secure-1PSIDTS`, `SAPISID`, etc., stored under `UsageBar-gemini`) live in your login Keychain and are never sent anywhere except the AI provider you connected.
- **Minimal credential updates:** UsageBar checks your enabled AI providers for remaining limits, plus two public read-only feeds: [isitlobotomized.automadic.ai](https://isitlobotomized.automadic.ai) (the colored status dots) and GitHub Releases (to check for app updates). When an existing CLI OAuth token expires (Claude Code, Codex, or Gemini CLI), UsageBar refreshes it and updates those existing CLI credentials in place.

---

<details>
<summary><strong>For developers: build from source, CLI, tests, and technical notes</strong></summary>

### Build from source (1 command)
Requires macOS 14+ and Xcode Command Line Tools (`xcode-select --install`):

```sh
git clone https://github.com/superlowburn/usagebar.git
cd usagebar
./build.sh --install
```

### Commands & flags
```sh
swift test                # unit tests (requires full Xcode for XCTest)
swift run UsageBarProbe   # print live quotas & local log totals in Terminal
swift run                 # run unbundled
./build.sh                # build dist/UsageBar.app
./build.sh --zip          # also package dist/UsageBar.app.zip for GitHub Releases
./build.sh --install      # build, copy to ~/Applications, and launch
```

- **Launch flags:** `--show`, `--settings`, `--connect-gemini-chrome`, `--render-screenshot docs/usagebar.png`.
- **Fixture env vars:** `USAGEBAR_CLAUDE_DIR` and `USAGEBAR_CODEX_DIR` point the log reader at test trees.
- **Pricing:** Cost estimates multiply local Claude Code (`~/.claude/projects/`) and Codex (`~/.codex/sessions/`) token logs by `~/Library/Application Support/UsageBar/pricing.json` (editable from the gear menu).

### Notes & limitations
- Claude, Codex, Gemini, and MiniMax quota routes use the same internal endpoints their CLIs/web apps use and may rate-limit (`429` backs off 15 minutes and marks the reading `stale`).
- Token and cost totals reflect **local CLI logs on this Mac only** (not web/mobile chats).
- **Connect from Chrome** for Gemini temporarily needs Full Disk Access for `UsageBar.app` (can be turned right back off after one import), and stores the imported Google session cookies (`__Secure-1PSID`, `__Secure-1PSIDTS`, `SAPISID`, etc.) in Keychain under `UsageBar-gemini`. If macOS blocks Chrome access again after updating an ad-hoc build, remove UsageBar (`−`) from **Full Disk Access**, re-add (`+`) the running `UsageBar.app`, and relaunch it (toggling off/on preserves the old signature). Enterprise Gemini Code Assist CLI users (`~/.gemini/oauth_creds.json`) connect automatically. When CLI OAuth tokens expire, UsageBar refreshes and updates the existing CLI credentials in place (`0600` for file-backed CLI credentials).
- MiniMax requires an **M Plan** API key (pay-as-you-go keys do not return quota).

</details>

---

## License

MIT — see [LICENSE](LICENSE).
