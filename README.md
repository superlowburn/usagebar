# UsageBar

A small macOS menu bar app that shows how much Claude, Codex and Gemini quota is left and when it resets. Claude and Codex use their existing CLI sign-ins. Gemini uses an optional browser session you connect in Settings. MiniMax M Plan quota and DeepSeek prepaid balance appear if you add their keys in Settings. Today's token counts and estimated cost come from local CLI logs.

![UsageBar popover showing quota left for Claude, Codex, Gemini, MiniMax and DeepSeek](docs/usagebar.png)

*The screenshot above is rendered by the app with sample data, not anyone's real usage.*

## What it shows

- **Quota left, per provider.** Each provider card lists the usage windows that provider actually returns — a 5-hour window, a weekly window, or both — as a bar, the percentage left, the reset countdown and the reset time. Claude and Codex carry their plan name (`max`, `pro`); the menu bar shows only a small icon, with everything else in the popover.
- **The tightest window, at a glance.** If you switch the menu bar to a text mode in Settings, it shows the window with the least headroom per provider, tagged `5h` or `7d`, and turns orange under 20% left and red under 5%.
- **Today's usage, second.** Under each provider card: today's tokens and an estimated cost from the local Claude Code and Codex logs. Expand a card for input / output / cache-read / cache-write token counts and a per-model breakdown, with Today, 7 days, 30 days and all-time totals.
- **DeepSeek** shows prepaid balance rather than a percentage, plus a 7-day burn rate and a rough days-left estimate from local daily snapshots.

Click the icon to open the popover, click it again or press Escape to close it.

## Requirements and install

- macOS 14 or later, Apple silicon or Intel.
- Download `UsageBar.app` from [GitHub Releases](https://github.com/superlowburn/usagebar/releases), or build from source with Xcode Command Line Tools (`xcode-select --install` — no Xcode project needed):

```sh
git clone https://github.com/superlowburn/usagebar.git
cd usagebar
./build.sh
```

`build.sh` runs `swift build -c release`, assembles `dist/UsageBar.app` with its `Info.plist` and resources, and ad-hoc signs it. Then:

```sh
cp -R dist/UsageBar.app /Applications/
open /Applications/UsageBar.app
```

The build is **ad-hoc signed and not notarized**, so the first launch may be blocked by Gatekeeper: right-click the app → **Open**, then confirm. macOS remembers that choice. `./build.sh --install` does the copy and launch for you.

UsageBar has no Dock icon and no main window; look for the icon in the menu bar. "Launch at login" is available in Settings.

## Setup

- **Claude** — no configuration. UsageBar reads the OAuth token Claude Code stores in the login Keychain (`Claude Code-credentials`) and calls `https://api.anthropic.com/api/oauth/usage`. If the token has expired it refreshes it and writes the new token back into the same Keychain item.
- **Codex** — no configuration. It reads `~/.codex/auth.json` and calls `https://chatgpt.com/backend-api/wham/usage`. If that call fails, the last rate-limit snapshot recorded in a rollout file is shown, labelled as a local snapshot.
- **Gemini** (optional) — supports two sources (either or both):
  - **Gemini Code Assist CLI (OAuth, enterprise only):** if you have an enterprise Gemini Code Assist license signed in at `~/.gemini/oauth_creds.json`, UsageBar automatically reads it and fetches daily Pro / Flash quota windows from `cloudcode-pa.googleapis.com` (Google retired individual accounts on `@google/gemini-cli` in favor of Antigravity).
  - **Gemini website & app (browser session):** in UsageBar Settings → Gemini, click **Connect from Chrome** to import your signed-in Chrome session (Chrome's profile folder requires temporary Full Disk Access plus approving the `Chrome Safe Storage` Keychain prompt), or paste a copied `batchexecute` cURL request as a manual fallback. UsageBar keeps only `__Secure-1PSID` and `__Secure-1PSIDTS` in the login Keychain under `UsageBar-gemini` and automatically rotates `__Secure-1PSIDTS` via `accounts.google.com/RotateCookies` when it expires.
- **MiniMax** (optional) — open Settings → API keys and paste an **M Plan** API key. UsageBar stores it in the login Keychain under `UsageBar-minimax` and calls `https://www.minimax.io/v1/token_plan/remains`. Pay-as-you-go keys do not return quota and show "M Plan key required".
- **DeepSeek** (optional) — paste an API key in the same panel, stored as `UsageBar-deepseek`, and UsageBar reads `https://api.deepseek.com/user/balance`.

Providers without a key show **Add key in Settings** rather than a zero.

## Privacy

- **What it reads:** Claude Code transcripts under `~/.claude/projects/`, Codex rollouts under `~/.codex/sessions/`, the Claude OAuth item in your login Keychain, `~/.codex/auth.json`, optional Gemini CLI OAuth credentials at `~/.gemini/oauth_creds.json`, and the Gemini browser session, MiniMax, and DeepSeek credentials you connect yourself. Chrome's `Cookies` database and `Chrome Safe Storage` Keychain item are only accessed if you explicitly click **Connect from Chrome**, and only `__Secure-1PSID` and `__Secure-1PSIDTS` are retained.
- **What it writes:** a rollup cache, a price list, a lightweight non-secret diagnostics log, and one DeepSeek balance snapshot per day in `~/Library/Application Support/UsageBar/`. It **never writes to `~/.claude`, Codex session logs, or Chrome's profile**. The only writes outside its own folder are a refreshed OAuth token back to the Keychain item or `auth.json` / `oauth_creds.json` that already held it, or a rotated `__Secure-1PSIDTS` cookie back to `UsageBar-gemini` in Keychain.
- **Keys** stay in the login Keychain. They are never written to a file, a plist, a default, a log or a screenshot.
- **Network:** only requests to the provider whose data is being shown — `api.anthropic.com`, `chatgpt.com`, `gemini.google.com`, `accounts.google.com`, `cloudcode-pa.googleapis.com`, `www.minimax.io`, `api.deepseek.com`. Local token and cost figures never leave the machine.
- **No telemetry, no analytics, no accounts of its own.** Nothing is uploaded anywhere.

## Known limitations

- **Undocumented endpoints.** The Claude, Codex, Gemini and MiniMax quota routes are what the vendor CLIs and web apps use internally. They can change or disappear without notice, and some are rate limited. UsageBar shows an error if a request fails. A 429 triggers a 15-minute backoff and keeps the last reading, marked as stale.
- **Costs are estimates.** Token counts are exact; money is local counts × the editable `pricing.json` in `~/Library/Application Support/UsageBar/`. The shipped prices are placeholders for the model families seen in the logs — check them against your bill. It never claims an amount was billed.
- **Only the windows the provider returns are drawn.** A plan with no 5-hour window gets no 5-hour bar; a null window is not invented.
- **Untested paths.** The OAuth token-refresh flows for Claude and Codex are implemented but were not exercised when this was written, because the tokens were valid at the time. The MiniMax parser follows the documented field names (`current_interval_usage_count`, `current_weekly_usage_count`, and their totals are *remaining*, not consumed) but has not been checked against a live M Plan response.
- **Local logs only.** UsageBar knows about Claude Code and Codex CLI activity on this Mac. Usage from other surfaces (web, desktop apps) does not appear in the token or cost lines.

## Development

```sh
swift test              # parser, scanner, pricing, quota and balance tests
swift run UsageBarProbe # print quota and local totals from this machine
swift run               # run without a bundle (no launch-at-login)
```

`USAGEBAR_CLAUDE_DIR` and `USAGEBAR_CODEX_DIR` point the log reader at fixture trees. Handy launch arguments: `--show` opens the popover on launch, `--settings` opens Settings, `--render-screenshot path.png` renders the README image from sample data.

## Licence

MIT — see [LICENSE](LICENSE). Copyright © 2026 Steve Mallett.
