# YourOwnAI — Architecture

> Bring-your-own-key AI chat for iOS. Everything on-device: Rust core, SwiftUI UI,
> and an embedded ARM64 Linux sandbox (iSH) the model can drive through tools.
> No backend. No telemetry. No accounts.

## 1. System overview

```
┌─────────────────────────────────────────────────────────────────────────┐
│                            YourOwnAI.app (iOS 16+)                      │
│                                                                         │
│  ┌────────────────────────── SwiftUI layer ──────────────────────────┐  │
│  │  ChatView  Sidebar  Settings  MemoryView  TerminalView  ToolCards │  │
│  │  Markdown (MarkdownUI, GFM)   Haptics   Animations   VoiceOver    │  │
│  └───────────────▲──────────────────────────────────────▲───────────┘  │
│                  │ generated bindings (UniFFI)          │ ObjC bridge  │
│  ┌───────────────┴────────────┐   ┌─────────────────────┴───────────┐  │
│  │  Rust core (YoaCore.xcframework, static)                        │  │
│  │  ┌──────────┐ ┌────────────┐ ┌───────────────┐ ┌─────────────┐  │  │
│  │  │ SSE API  │ │ Agent loop │ │ Memory engine │ │  Storage    │  │  │
│  │  │ client   │ │ + tools    │ │ (summarizer)  │ │  (SQLite)   │  │  │
│  │  └──────────┘ └─────┬──────┘ └───────────────┘ └─────────────┘  │  │
│  └─────────────────────┼───────────────────────────────────────────┘  │
│                        │ tool dispatch (callback interface)           │
│  ┌─────────────────────▼───────────────────────────────────────────┐  │
│  │  iSH ARM64 sandbox (git submodule: OpenMinis/ish-arm64)          │  │
│  │  meson-built libish.a + libish_emu.a + libfakefs.a (threaded-code│  │
│  │  interpreter — NOT a JIT, no executable memory, sideload-safe)   │  │
│  │  ISHShellExecutor  ·  Alpine 3.21 aarch64 rootfs (bundled)       │  │
│  └─────────────────────────────────────────────────────────────────┘  │
│  Keychain (API keys)   ·   Application Support (SQLite, files)        │
└─────────────────────────────────────────────────────────────────────────┘
```

## 2. Modules

### 2.1 Rust core (`rust/crates/yoa-core`, exposed via UniFFI)

| Module | Responsibility |
|---|---|
| `config` | Provider profiles (id, base URL, model, params). Secrets never pass through here — Swift keeps them in Keychain and injects at call time. |
| `client` | OpenAI-compatible `/v1/chat/completions` streaming client (reqwest + tokio + rustls). Parses SSE frames incrementally; tolerant of proxies that differ in whitespace/chunking. |
| `models` | GET `/models` with graceful degradation (many proxies lack it). |
| `agent` | Tool-call loop: send request → if `tool_calls` present, dispatch to the registered tool set → append `tool` results → repeat (bounded iterations, per-call timeout, output truncation). |
| `tools` | Registry: `ToolSpec` (JSON schema for the request) + `ToolHandler` (async callback). First handler: `run_shell(command, timeout)`. Adding a tool = one trait impl + registration. |
| `memory` | "What I know about the user" document. Background summarization call every N completed turns (configurable, default 10). Entries are rows in SQLite; injected into the system prompt next chats. View/edit/delete/export in UI. |
| `storage` | SQLite (rusqlite, bundled). Conversations, messages (with per-message tool-call records and version branches), memory entries, settings (non-secret). WAL mode, immediate save on every mutation. |
| `uniffi` | Callback interfaces: `StreamCallbacks { on_delta, on_tool_event, on_done, on_error }`. Blocking entry points are spawned on an internal tokio runtime; Swift drives them async. |

**Streaming contract.** `chat_conversation_stream(profile, conversation_id, callbacks)`:
1. Load conversation + injected system prompt (instructions + memory + tool notice).
2. POST with `stream=true`.
3. Emit `on_delta` per content chunk; `on_tool_event` per tool call start/result; `on_done(full_message)`.
4. Persist assistant message (and tool records) before `on_done` returns.

**Why Rust here:** the streaming parser, agent loop and storage are the correctness-critical parts, `cargo test` runs them on any machine without Xcode, and the same crate could later power a CLI. UI-specific concerns (haptics, animations, Keychain) stay in Swift.

### 2.2 Swift layer (`ios/App`)

- `YOAApp` — `@main`, `NavigationStack`, spring animations, matched-geometry drawer.
- `ChatView` — bubbles (user right / AI full-width), streaming text, stop/regenerate/edit/branch, collapsible tool-call cards, jump-to-bottom.
- `MarkdownView` — MarkdownUI with GFM (tables, task lists, strikethrough), syntax-highlighted code blocks with language label + copy button (morph + haptic), streaming-safe (throttled re-render, unclosed fences render as plain code).
- `Sidebar` — drawer with search, date grouping (Today/Yesterday/Previous 7 days/Older), pin/rename/delete/archive/duplicate/export, swipe actions + context menu + Edit mode, Undo toast.
- `SettingsView` — iOS-Settings-style groups with search: provider profiles, model params, instructions/personas, memory, sandbox, appearance, haptics, chat behavior, data (export/import/wipe), about.
- `TerminalView` — SwiftUI wrapper around iSH's `TerminalView` (UIKit) for manual use + a live log view that mirrors every AI-issued command and its output in real time.
- `KeychainStore` — API keys only, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Never logged, never in SQLite, never in backups of the document store.
- `Haptics` — thin wrapper over UIImpactFeedbackGenerator / UINotificationFeedbackGenerator / UISelectionFeedbackGenerator, respects system + in-app haptics settings.

### 2.3 iSH ARM64 sandbox (submodule `ish/`, pinned commit)

Pinned at `8a61cd5` (release/ios-1.16). License: GPLv3 with the iSH iOS App Store exception (see `ish/LICENSE.IOS` — compatible with this project's GPLv3).

**Why this fork is sideload-safe:** its engine is *Asbestos*, a threaded-code
interpreter — for each guest basic block it builds an array of pointers to
pre-compiled native gadget functions that tail-call each other. **No machine
code is generated at runtime** (`ISH_JIT_EMIT=NO`), so no `dynamic-codesigning`
entitlement and no JIT slot is needed. Verified in `ish/app/GuestARM64.xcconfig`.

**Runtime bootstrap** (mirrors `ish/app/AppDelegate.m -[AppDelegate boot]`, driven by `ios/YOAKit/YOASandbox.m`):
1. First launch: `Roots.instance` imports the bundled `root.tar.gz` (Alpine 3.21 aarch64 minirootfs, downloaded at build time by `scripts/download-rootfs.sh`) into `Documents/roots/<name>/data` via libarchive + iSH's fakefs importer.
2. `mount_root(&fakefs, ...)`, `fs_register(&iosfs)`, `become_first_process()`, device nodes, procfs/devpts mounts, DNS config from the host resolver, stdio console.
3. Init task: `/bin/login -f root` (iSH default boot command) keeps the kernel alive; our commands run as children.
4. `ISHShellExecutor` spawns guest processes (`become_new_init_child` + `do_execve` + pipes, line callbacks + completion with exit code/stdout/stderr/duration).
   - `executeCommandSync(command, timeout)` → used by `run_shell` tool.
   - `killProcess(pid, SIGKILL)` → stop button.
   - `ProcessExitedNotification` → live terminal log updates.

**Build integration** (see `project.yml`): a pre-build script phase runs
`ish/app/xcode-meson.sh` + ninja (`NINJA_TARGETS = libish.a libish_emu.a
libfakefs.a`) with `GUEST_ARCH=arm64`, `ISH_LOGGER=nslog`, output into
`$(BUILT_PRODUCTS_DIR)/meson`; the app target links those `.a` files plus
`libarchive.a` (built from `ish/deps/libarchive.xcodeproj`) and the iSH app-glue
ObjC/C sources compiled directly into the target (everything except `main.m`,
`hook.c`, `AccessibilityFixes.m` — iSH's app UI entry points — and the
FileProvider extension).

**Kill-switch / safety:** the guest kernel is bounded by iSH's memory governor
(copied from AppDelegate: 80% of `os_proc_available_memory`); every AI command
runs with a timeout and SIGKILL on expiry; "ask before running" is default ON.

## 3. Data flow

```
user input → Swift ChatView
  → YoaCore.stream_chat(profile w/ key from Keychain, conversation, callbacks)
      → system prompt = persona + global instructions + per-chat override
                        + memory document + sandbox tool notice
      → POST /chat/completions (SSE)
      → on tool_calls: agent loop → ToolRegistry → YoaToolShell (ObjC bridge)
          → ISHShellExecutor → guest /bin/sh -c "…" → stdout/stderr/exit
          → tool result appended → loop (max N steps)
  → on_delta → SwiftUI (throttled) → persisted in SQLite on completion
```

## 4. Rust/Swift boundary

- **Rust owns:** HTTP, SSE, agent loop, tools registry, SQLite, memory engine, all pure logic (unit-tested with `cargo test`).
- **Swift owns:** UI, animations, haptics, Keychain, files the sandbox needs, iSH bootstrap/bridge, export/share.
- **Boundary types:** plain UniFFI records (`Profile`, `ConversationSummary`, `ChatMessage`, `ToolCallRecord`, `MemoryEntry`); streaming via `StreamCallbacks` callback interface; errors as UniFFI enum `YoaError`.
- The Rust static library is built for `aarch64-apple-ios` and `aarch64-apple-ios-sim` by `scripts/build-rust.sh`, which also regenerates the UniFFI Swift bindings and assembles `YoaCore.xcframework` into `ios/Generated/` (gitignored, rebuilt before every build).

## 5. Persistence layout

```
Application Support/
  yoa.sqlite            conversations, messages, tool records, memory, settings
Documents/
  roots/<name>/data/    iSH fakefs (Alpine rootfs + user files)
  exports/              user-initiated chat exports (JSON/Markdown)
Keychain                API keys per provider profile (never anywhere else)
```

## 6. CI (GitHub Actions, `macos-26`)

- **checks**: `cargo fmt --check`, `cargo clippy`, `cargo test` (Rust, no Xcode needed).
- **ios-build**: brew (xcodegen, meson, ninja, llvm+lld) + rustup target aarch64-apple-ios → `scripts/build-rust.sh` → `scripts/build-libarchive.sh iphoneos` (prebuilt outside xcodebuild — a nested xcodebuild inside a script phase crashes the build service) → `xcodegen generate` → unsigned iphoneos build → packaged as an unsigned IPA **artifact on every push** (test on-device via Sideloadly).
- **release** (tags `v*`): unsigned archive → `Payload/YourOwnAI.app` → `YourOwnAI.ipa` → attached to a GitHub Release. Entitlements: none (maximum re-sign compatibility for Sideloadly/AltStore/SideStore/TrollStore/ESign).

## 7. Risks & mitigations

| Risk | Mitigation |
|---|---|
| iSH engine requires JIT entitlements | It doesn't — threaded-code interpreter, `ISH_JIT_EMIT=NO`. Documented above; if Apple ever changes behavior, fallback is shipping the sandbox as an optional download (README note). |
| First-launch rootfs extraction blocks UI | Runs on a background queue with a progress screen; the chat UI works before the sandbox is ready (tools disabled until booted). |
| Emulator instability on device | iSH-arm64 ships in production (OpenMinis) with a 223/223 compatibility suite; per-command timeouts + kill button + memory governor bound the blast radius. |
| Memory summarization costs tokens | Off by default? No — on by default every 10 turns but fully toggleable, editable, clearable; prompt includes a strict "keep it compact" instruction. |
| UniFFI churn across versions | `uniffi` pinned; bindings regenerated by script, committed artifacts gitignored. |
| CI-only builds (maintainer's Mac has no Xcode) | All iOS compile verification happens in CI on every push; Rust tests run anywhere. |
| Markdown streaming performance | Render plain text while streaming, re-render markdown at completion + throttled interim updates; no full-history re-render per token. |

## 8. Deliberate limitations

- LaTeX/mermaid in markdown: planned post-v0.1 (MarkdownUI supports extensions; kept out to minimize first-release surface).
- iSH guest is 64-bit Alpine; x86 emulation from upstream iSH is compiled in but unused.
- No iPad multitasking/keyboard-split polish in v0.1 (iPhone-first, runs on iPad).
