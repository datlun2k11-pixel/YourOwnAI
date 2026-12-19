# Contributing to YourOwnAI

Thanks for your interest! YourOwnAI is GPLv3 — contributions must be compatible.

## Dev setup

```bash
git clone --recurse-submodules https://github.com/datlun2k11-pixel/YourOwnAI.git
cd YourOwnAI
brew install xcodegen meson ninja
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./scripts/build-rust.sh && xcodegen generate
open YourOwnAI.xcodeproj
```

## Ground rules

- **Every push is verified by CI** (Rust fmt/clippy/test + full iOS build & tests on
  macOS runners). Keep `main` green: don't merge red.
- Milestone workflow: implement → tests → commit with a clear message.
- Rust logic lives in `rust/crates/yoa-core` and must be unit-tested with `cargo test`.
  UI logic lives in `ios/App` and is exercised by XCTest in CI.
- No secrets, no analytics, no telemetry. API keys belong in the Keychain, nowhere else.
- The `ish/` submodule is pinned; don't commit submodule changes casually.
- Keep the app iOS 16-compatible: `#available` guards for anything newer, with fallbacks.

## Commit style

Conventional, short subject, meaningful body when needed:

```
m1: streaming SSE client with incremental parser
m4: memory engine — background summarizer + entry CRUD
```

## Architecture changes

Significant changes belong in [ARCHITECTURE.md](ARCHITECTURE.md) — update it in the
same PR.
