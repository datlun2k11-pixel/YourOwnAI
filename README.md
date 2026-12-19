# YourOwnAI

**Bring-your-own-key AI chat for iOS — with an on-device Linux sandbox the model can actually use.**

YourOwnAI connects to any OpenAI-compatible API (`/v1/chat/completions`, streaming).
You bring the key and the base URL; the app does everything else locally.
No backend. No telemetry. No accounts.

- **Chat** — streaming responses, GFM markdown, syntax-highlighted code blocks with copy,
  stop / regenerate / edit & resend, message branching, multiple conversations.
- **Custom instructions** — global instructions plus per-chat overrides and personas.
- **AI memory** — a local "what I know about you" document, summarized in the background,
  viewable, editable, deletable, and injectable into future chats.
- **Sandbox** — an embedded [iSH ARM64](https://github.com/OpenMinis/ish-arm64) Linux
  environment (Alpine, aarch64) exposed to the model as a `run_shell` tool, with an
  agent loop, timeouts, output truncation, and an "ask before running" safety toggle.
- **Terminal** — full user-facing terminal plus a live view of every command the AI runs.
- **Local everything** — SQLite storage, Keychain for keys, GPLv3.

> Status: early development. First release target: **v0.1.0** (see milestones in
> [ARCHITECTURE.md](ARCHITECTURE.md)).

## Screenshots

<!-- placeholders — replaced at first release -->

| Chat | Sandbox terminal | Settings |
|---|---|---|
| _not yet_ | _not yet_ | _not yet_ |

## Install

Builds ship as **unsigned IPAs** on the
[Releases page](https://github.com/datlun2k11-pixel/YourOwnAI/releases) —
you sign them yourself with a free Apple ID.

| Method | Notes |
|---|---|
| [Sideloadly](https://sideloadly.io) | Plug in your iPhone, drag the IPA in, enter your Apple ID. Free certs last **7 days**. |
| [AltStore / SideStore](https://altstore.io) | Install AltServer on your computer, then open the IPA with AltStore. Refresh every 7 days (SideStore refreshes on-device). |
| [TrollStore](https://github.com/opa334/TrollStore) | On supported iOS versions: permanent install, no expiry. |
| ESign / ESignature apps | Import the IPA, sign with your certificate, install. |

Notes:
- The app uses **no JIT entitlements** (the sandbox is a threaded-code interpreter,
  not a JIT), so free-Apple-ID re-signing works without special tools.
- With a free Apple ID, apps expire after 7 days and must be re-signed/reinstalled.
- Minimum iOS version: **16.0**. iPhone-focused, arm64.

## Build from source

Prereqs: macOS with Xcode 15+, [Homebrew](https://brew.sh), Rust (1.80+).

```bash
git clone --recurse-submodules https://github.com/datlun2k11-pixel/YourOwnAI.git
cd YourOwnAI

brew install xcodegen meson ninja llvm lld
rustup target add aarch64-apple-ios aarch64-apple-ios-sim

./scripts/build-rust.sh          # builds YoaCore + UniFFI Swift bindings
./scripts/build-libarchive.sh all # prebuilds libarchive (required before xcodegen)
xcodegen generate           # creates YourOwnAI.xcodeproj
open YourOwnAI.xcodeproj    # Cmd+R in Xcode
```

CI builds the app on every push (GitHub Actions, macOS runners) and attaches an
unsigned IPA to GitHub Releases for `v*` tags.

## Adding your API key

1. Open **Settings → Provider**.
2. Enter your **Base URL** (e.g. `https://api.openai.com/v1`, or any
   OpenAI-compatible endpoint) and your **API key** — stored in the iOS Keychain,
   never in plaintext, never logged.
3. Pick a model (fetched from `/models` when available) and tap **Test connection**.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). All Rust logic is unit-tested with
`cargo test`; UI tests run in CI on iOS simulators.

## License

GPLv3 — see [LICENSE](LICENSE). The embedded iSH ARM64 sandbox is GPLv3 with the
iSH iOS App Store exception ([ish/LICENSE.IOS](ish/LICENSE.IOS)); it is used as an
unmodified upstream-compatible library via a git submodule at a pinned commit.
