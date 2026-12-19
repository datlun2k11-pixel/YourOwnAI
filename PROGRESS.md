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
