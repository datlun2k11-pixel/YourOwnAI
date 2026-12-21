# PROGRESS.md

Status log per milestone. CI = GitHub Actions (macos-26, device build only —
testing happens on real devices via unsigned IPA artifacts).

## Done
- **M0** — repo scaffold, xcodegen project, iSH submodule pinned, CI green
  with iSH embedded (interpreter build, no JIT → sideload-safe).
- **M1** — Rust core (UniFFI, SSE streaming, SQLite), Settings, streaming
  chat with stop/error surfaces, Keychain-backed API keys.
- **M2** — conversations: drawer sidebar with date grouping, search,
  rename/pin/delete + undo (6s toast), multi-select delete, markdown export;
  GFM markdown rendering with copyable code blocks (MarkdownUI).
- **M3** — personas (5 built-ins + CRUD + quick switcher) and custom
  instructions composed into the system prompt.
- **M4** — memory engine: facts CRUD, conversation summarization
  ("Save summary to memory"), injection into the system prompt (newest 20),
  on/off toggle.
- **M5** — `run_shell` agent loop: OpenAI-style tool calling, streaming
  tool_call delta assembly, collapsible tool cards with live output,
  ask-before-run approval, 6-round loop guard, stop kills running commands.
- **M6** — Terminal screen (manual commands + live AI command log + boot
  state), sandbox diagnostics screen with real guest probes.
- **M7** — polish pass 1: animations (message transitions, sidebar, toasts),
  haptics everywhere, accessibility labels, Dynamic Type growth in rows.
- **Release prep** — tag v0.1.0 pushed; GitHub Release + changelog are
  created manually by the maintainer. Unsigned IPA ships as a CI artifact on
  every green run (Actions → latest run → YourOwnAI-unsigned-ipa).
- **Crash fix** — iSH web terminal assets (term.html/js/css) bundled at the
  bundle root; a console tty created during boot previously crashed
  `Terminal.webView` with "(null) is not a file URL".
- **UI polish pass 2** — Settings redesigned (DeepSeek-style): reusable
  `SettingsSection`/`SettingsRow` components, full-height sheet with stacked
  chat behind (iOS 16.4+, standard sheet on 16.0–16.3), custom header with
  close button, Providers/Model parameters/Instructions/Memory/Persona/
  Sandbox/Appearance/Data/About screens, provider edit form with searchable
  model picker + connection test with latency, export (MD/JSON), delete-all
  with double confirm, accent color, font-size cap with live preview,
  haptics intensity + reduce motion. See docs/UI.md.

- **Sidebar motion (pass 2.1)** — conversation rows fly in from the left on
  sidebar open with easeOutBack overshoot (~10%), 35ms stagger capped at the
  first 10 rows, opacity settles in the first 40%; chrome (search + headers)
  leads by one step; hit testing disabled until settle; soft haptic when the
  first row lands; "Sidebar animation" toggle in Settings → Haptics &
  animations; Reduce Motion → plain 0.2s fade. Curve unit-tested in
  SidebarMotionTests.

## Known rough edges (pass 2)
- The stacked-chat effect needs iOS 16.4+ (`presentationBackground(.clear)`);
  on iOS 16.0–16.3 the sheet is standard opaque.
- Sheet present/dismiss uses the system animation; the spec's custom spring
  applies to the in-app transitions (chat scale, sidebar, toasts) — not to
  the UIKit sheet itself.
- "Import chats" is not implemented yet (planned with the export/import
  milestone); the Data section currently offers Export + Delete all.
- Language row intentionally deferred until the localization milestone.
- MCP servers row shows "Coming soon" (info row) until M5.5.
- **Unverified on device** — no local simulator available; UI pass 2 needs a
  real-device check (Dynamic Type, VoiceOver, light/dark).

## CI tips
- `Settings` sheet is presented from ChatView; pushed screens use standard
  back chevron. Root has no Done/Back text buttons.
- After `project.yml` edits: `xcodegen generate` BEFORE committing.
## Tool-call history fix (bugfix)
- **Root cause** — since M5 the tool-result write path stored the call id in
  `tool_calls_json` and left `tool_call_id` NULL (positional argument shift in
  `Db::append_message`; pass 4c's `reasoning` parameter widened the gap).
  `api_messages` then emitted `{"role":"tool"}` without `tool_call_id`, which
  strict providers (NVIDIA NIM) reject with HTTP 400 "missing field
  tool_call_id" — and the broken rows were resent on every retry, bricking the
  conversation.
- **Fixes** — `append_message` now takes explicit `tool_calls_json` /
  `tool_call_id` / `reasoning` params and writes all columns; self-healing
  migration moves the id into the right column for legacy rows (backs the DB
  file up next to it first, idempotent on every open); streaming tool_call
  accumulation extracted into `ToolCallAssembler` (merge by index, id/name
  from first delta, arguments concatenated, generated `call_<uuid>` for
  id-less calls); `sanitize_history` runs before every request: drops orphan
  tool messages, inserts synthetic "Tool call was interrupted" results for
  unanswered calls, replaces empty tool content with "(no output)", keeps
  assistant tool_calls immediately followed by their results, and logs a
  warning listing the repairs; debug builds dump a redacted outgoing request
  (no keys, 80-char content preview) to stderr.
- **Verified live on NVIDIA NIM** — a hand-built request with the legacy
  broken tool row reproduces the exact reported failure (HTTP 400 "missing
  field tool_call_id"); the same turn through the app pipeline returns 200,
  and a real streaming turn assembles the tool call (id/name/arguments)
  correctly. Checked with `cargo run --example nim_live_check` (key comes
  from the environment, never logged).
- **Verified** — cargo test/clippy/fmt green: 29 lib tests (assembler parallel
  delta merge, unique generated ids, 6 sanitizer cases, redacted dump), 17
  storage tests (DB round-trip with tool_call_id order, old-schema DB opens +
  legacy rows repaired + backup file created), mock OpenAI-compatible server
  e2e (2 parallel tool calls -> results -> final answer, second request
  asserted valid). Failed requests never append to history: assistant turns
  are persisted only after a successful stream, tool results are complete
  rows, and the sanitizer repairs anything interrupted in between.
- **Remaining risks** — error banner Retry / "Copy details" button is a UI
  task (not done here); sanitizer trusts ids stored by the fixed writer from
  now on; the debug request dump only exists in debug builds.
## UI polish pass 4d (images)
- User messages can carry image attachments: PhotosPicker (up to 6) with
  staged thumbnails (spinner while encoding, tap ✕ to remove), downscale to
  2048px JPEG 0.85 data URLs off-main, persisted in a new nullable
  `messages.attachments_json` column and re-sent to the API as OpenAI content
  parts (`image_url`); thumbnails render in the user bubble; send is gated
  while encoding; a "This model can't read images — Switch model" warning
  appears when the pinned model lacks the vision cap.
- **4d continued (files)** — the attach button is now a menu: Photo Library
  (PHPicker sheet, up to 6), Camera (device only), Files (image / PDF /
  video via fileImporter), Paste Image. PDFs are read with PDFKit: text
  layer (≤12k chars) ships as a `document` attachment rendered as an
  `Attached file <name>` text part; scanned PDFs render up to 4 page images
  when the model has vision (info notice otherwise); videos are sampled
  into 8 keyframes staged as images. Unsupported types surface an info
  notice instead of failing silently.
## Device-test fixes
- **Tool output lost / sandbox "hang"** — ISHShellExecutor snapshotted
  stdout the moment the guest process exited, while pipe readers poll every
  10ms; fast commands (`free -h`, `which`, …) wrote and exited inside that
  window, so the result could be empty, and a reader that woke after the
  completion flag skipped reading the pipe entirely. Completion now waits
  for both readers to drain (with a 300ms post-completion grace and a 2s
  safety net) and snapshots output after they finish. Stop also works now:
  `runCommand` reports the real guest pid through a new `onStart` callback
  (it previously returned 0, so the stop button killed nothing).
- **Reasoning lag** — every ~30ms stream flush re-evaluated the whole
  MessageBubble, re-parsing the unchanged markdown and re-laying-out the
  full monospaced reasoning text. The bubble is split into
  value-equal subviews (SwiftUI skips unchanged inputs) and the reasoning
  trace lays out a bounded 1200-char tail while streaming; the full trace
  is only built when expanded, inside a height-capped scroll view.
- **Vision 503s** — NVIDIA's image safety scanner rejects test photos
  server-side; not app-side. Vision stays unverified on device until NIM
  behaves.

## Device-test fixes, round 2 (2026-12-21)

Reported after nightly testing: sandbox still hangs on tool commands; chat
sometimes repeats the assistant text; no thinking indicator after tool
execution; chat doesn't autoscroll after tool output; keyboard stays up after
sending.

- ChatViewModel: delta/reasoning now target the streaming row by lookup, not
  "last row" — toolcall cards appended mid-stream used to steal the stream
  tail and leave a stale placeholder, which finishStream then duplicated as a
  second assistant bubble (the repeated-text bug). finishStream replaces the
  streaming row wherever it sits and is idempotent by message id.
- ChatView: autoscroll funnels rows AND tool-card changes through a delayed
  bottom-anchor jump (LazyVStack needs a tick to lay out new rows); tool
  output growth now keeps the view pinned. ToolCardState made Equatable.
- send() resigns the keyboard.
- Sandbox hang (root-cause hunting): the fork's freeze_watch.h documents a
  real field case of the iSH guest wedging with a spawn that never returns,
  so the executor now (a) checks task_start's return and destroys the task on
  failure instead of leaving a process that never exits, (b) spawns on its
  own queue with a 10s fail-fast — a wedged kernel reports "guest kernel not
  responding" instead of hanging the tool for the full timeout, (c) logs a
  stage ring buffer (spawn-start/ok/failed/stuck, exit, finalize, kill,
  sync-timeout) visible in Sandbox diagnostics ("Executor events") and in the
  device console as [yoa-exec]. If a hang recurs, the last event names the
  stuck stage.
- Commits: ish fork 11f0e57+c709e9a (submodule pin), app 3b1a497+a11fc08+3ce2dfb.

## Boot-gate fix + PTY live output + live-output UX (2026-12-21)

- ROOT CAUSE of the recurring "sandbox hang": YOASandbox used a one-shot
  dispatch_semaphore as a boot gate — the single signal only ever woke the
  FIRST late boot caller; every later tool run blocked forever (card spinner,
  silent turn death). Replaced with a pending-completions list broadcast.
- Live command output: guest stdout now goes through a PTY (raw mode) so
  libc line-buffers and cards stream output while the command runs; stderr
  stays on a pipe (keeps the [stderr] tag). task_start failures destroy the
  task; spawns fail fast after 10s with "guest kernel not responding".
- Observability: executor stage ring buffer + ChatViewModel VMLog ring,
  both surfaced in Sandbox diagnostics; 120s turn watchdog fails stalled
  turns with a visible error.
- Live-output UX: tool cards auto-expand while running (new setting
  "Expand tool output while running", default on); approval alert gained an
  "Always Allow" button that disables ask-before-run for the session pref.
- CI: iOS builds stay on macos-26 arm64 (Homebrew dropped Intel support
  2026-09; -intel tooling installs are unsupported).
