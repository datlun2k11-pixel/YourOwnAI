# AGENTS.md — notes for coding agents working on YourOwnAI

## Golden rules
- **Never build the iOS app locally** — this machine has no Xcode (only
  CommandLineTools) and is slow. CI on GitHub Actions is the build/verify loop.
  `cargo fmt` / `cargo check` / `cargo test` / `cargo clippy` for the Rust
  workspace ARE fine locally (they are fast).
- `xcodegen` is available at `/tmp/kilo/tools/xcodegen/bin/xcodegen` (2.45.3).
  Run `xcodegen generate` after every `project.yml` change, before committing.
- Shell working directory resets between calls — always `cd` or use absolute
  paths (`/Users/dat/YourOwnAI`).
- Verify CI with: `gh run watch <id>` then grep build logs for
  `** BUILD SUCCEEDED **`.

## Architecture (short)
- Rust core `rust/crates/yoa-core` (UniFFI proc-macro, no UDL): SSE streaming
  client, SQLite storage, memory, tool-call parsing. Bindings are generated
  from the compiled library by `scripts/build-rust.sh` into `ios/Generated/`
  (gitignored; regenerated before `xcodegen generate`).
- Swift app `ios/App/Sources`: SwiftUI, deployment target iOS 16.0.
  - `DesignSystem.swift`: DS tokens + `SettingsSection` / `SettingsRow`
    components — use them for ALL settings-style screens.
  - `AppearanceStore` + `Motion` + `Haptics`: theme/haptics/reduce-motion are
    centralized; new screens must not hardcode colors (use `DS.cardSurface`,
    `DS.pageBackground`) or raw animations (use `Motion.spring(...)`).
- iSH ARM64 sandbox embedded via `project.yml` source list; web terminal
  assets (`ish/app/terminal/term.*`) are bundled at the app bundle ROOT
  (missing them crashes `Terminal.webView` with "not a file URL").
- libarchive is prebuilt by `scripts/build-libarchive.sh` — NEVER build it
  from an xcodebuild script phase (nested xcodebuild crashes the build
  service).
- CI runners are `macos-26` (Xcode 26); meson needs `lld` from brew llvm,
  appended (not prepended) to PATH in `scripts/ish-meson.sh`.

## CI gotchas
- Concurrency cancels in-progress runs on new pushes — batch work into one
  push when possible.
- First-compile Swift errors appear only in CI; expect 1–2 fix cycles for
  large changes (UniFFI camelCases: `tool_calls_json` → `toolCallsJson`,
  `+ (int)runCommand:(NSString *)command ...` imports without the first
  argument label).
- ObjC NSString constants ending in `Notification` import as
  `NSNotification.Name` directly — don't wrap them again.

## Style
- No comments unless explaining non-obvious intent; match file-local style.
- Swift: no iOS 17+ APIs; gate 16.4+ APIs with availability checks.
- Commits: small, imperative subject (`ui: ...`, `fix: ...`, `m4: ...`).
