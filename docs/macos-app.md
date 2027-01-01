# macOS app

Interactive workflow on Mac: Safe Paste, drag-and-drop file preparation, project audits, watched folders, local AI detection, and hook management UI.

<p align="center">
  <img src="../apps/macos/assets/prepare_file.gif" alt="Drop a file or folder into Prepare for AI" width="100%">
</p>

## Install

```bash
brew install --cask offsend/tap/offsend
```

Or download the latest `.dmg` from [Releases](https://github.com/Offsend/Offsend/releases).

The app also ships a bundled `offsend` helper (`Offsend.app/Contents/Helpers/offsend`). Put it on `PATH` from **Settings → Hooks → CLI** — it will not overwrite an existing Homebrew `offsend`.

**Build from source** — macOS 13+, Xcode 16, Tuist. Sources live under `apps/macos/` (the repo root is CLI-first: Rust `crates/`):

```bash
brew install tuist
./scripts/app/bootstrap.sh          # → apps/macos (tuist install && generate)
./scripts/ffi/build.sh          # stages universal liboffsend_ffi.a (arm64 + x86_64) for OffsendRustBridge
cargo build -p offsend-cli --release   # bundled Helpers/offsend (also built on app embed)
open apps/macos/Offsend.xcworkspace
```

### Rust vs Swift ownership

| Layer | Implementation | Notes |
| --- | --- | --- |
| Detection (deterministic), custom dictionaries, inline ignore | Rust `offsend-detect` via FFI | Swift `DetectionEngine` only for **local AI** detection |
| Policy audit / fix / check-report | Rust `offsend-policy` via FFI | Loads `.offsend.yml` + app overrides; Swift keeps `auditDelta` for watch optimization |
| Seal / placeholder mask / risk score | Rust via FFI (`offsend-seal` + detect helpers) | Swift engines remain as fallback |
| Document extract / PDF redaction / Word-RTF | **Swift** `DocumentCore` | Apple frameworks (PDFKit, etc.) |
| Local AI models | **Swift** `AIModelRuntime` | On-device inference |
| App orchestration (hooks UI, sandbox launch, watchers) | **Swift** `OffsendRuntime` + App | Not part of the portable core library |
| Scan API HTTP / jobs / HTML | **Swift** server | Core scan uses Rust `offsend_check_report` |

The app embeds the Rust `offsend` CLI into `Contents/Helpers/offsend`.

macOS may ask for Accessibility (to paste into the front app) and folder access (to audit and monitor directories).

## What you can do

**Prepare a project** — audit ignore files and sensitive paths, one-click fixes, optional watched folders. Paths and ignore rules only — not file contents. Works with `.cursorignore`, `.copilotignore`, `.claudeignore`, `.aiexclude`, and similar.

<p align="center">
  <img src="../apps/macos/assets/prepare_projects.gif" alt="Prepare a project: audit ignore files and sensitive paths" width="100%">
</p>

**Prepare files** — drop a file, review findings, mask or redact, then copy or save. Plain text plus `.pdf`, `.rtf`, `.doc`, `.docx`.

<p align="center">
  <img src="../apps/macos/assets/prepare_file.gif" alt="Prepare files: drop a file, review findings, mask for AI" width="100%">
</p>

**Safe Paste** checks clipboard text before inserting it. Change shortcuts in **Settings → Hotkeys**.

| Action | Default shortcut | Behavior |
| --- | --- | --- |
| Paste | `⌘V` | Uses the app’s normal Paste command. |
| Safe Paste with Review | `⌘⇧V` | Opens a preview when a warning or masking is recommended. |
| Direct Mask & Paste | Unassigned | Masks every detected value without a confirmation dialog. Assign a shortcut to enable it. |
| Restore placeholders | `⌘⇧R` | Restores originals using local mappings. |

In the preview, press `Return` for the primary action or `Esc` to cancel. Use `Tab` and `Shift-Tab` to move between controls and `Space` to activate a control. When **Paste Original** is available, `⌥Return` inserts the unmasked text. Automatic clipboard warnings leave keyboard focus in your app.

Both workflows show a warning for critical secrets. The primary action then copies the reviewed text without pasting. Without Accessibility permission, Offsend can still copy masked text. If a scan finds nothing, **Settings → General** controls what happens next.

Direct Mask & Paste stops if protection is off or the scan is incomplete. If masking fails, Offsend cancels the operation. Saved mappings are encrypted on disk with a key stored in Keychain.

<p align="center">
  <img src="../apps/macos/assets/safe_paste.gif" alt="Safe Paste: scan clipboard, mask secrets, paste" width="100%">
</p>

**Git hooks** — **Settings → Hooks** to install and manage git checks (`hooks.git`: `pre-commit`, optional `post-merge`). From the terminal: [`offsend sync`](cli.md#offsend-sync) (ignore files + hooks) or [`offsend hook install`](cli.md#hook-install) for git / a specific editor.

**Detection & local AI** — toggle built-in detectors and custom dictionaries in **Settings → Detection** (also via [`.offsend.yml`](configuration.md)). Optional NER/PII models in **Settings → AI** stay on your Mac.

## App vs CLI

| | **CLI (macOS / Linux)** | **macOS app** |
| --- | --- | --- |
| Best for | Terminal, hooks, CI | Daily interactive work |
| Safe Paste | No | Yes |
| File preparation | Path-based scans | Drag-and-drop UI, review, copy/save |
| Documents | Plain text (+ PDF/RTF/Word on macOS CLI) | Plain text, PDF, RTF, Word |
| Project checks | `show`, `protect`, `check --policy` | UI checks, watched folders |
| Git hooks | `offsend hook …` | Settings → Hooks |
| AI editor hooks | `setup` (user-level Cursor/Claude) or `sync` / `hook install` ([docs](cli.md#ai-editor-hooks)) | — |
| AI models | Not used by the CLI | Download / import / manage |
| Automation | Scriptable text / JSON | Background watcher + notifications |

## Free vs Pro

The core protection workflow is free. Pro adds unlimited watched folders and longer restore windows.

| | **Free** | **Pro** |
| --- | --- | --- |
| Safe Paste & built-in detectors | Unlimited | Unlimited |
| Directory audit & one-click fixes | Full | Full |
| CLI for terminal, hooks & CI | Yes | Yes |
| Hook management UI | Yes | Yes |
| Custom dictionaries (incl. regex) | Yes | Yes |
| Watched folders | 1 | Unlimited |
| Mapping TTL | 1 hour | Up to 24 hours |

## Related

- [README](../README.md) — product overview and quick start
- [CLI reference](cli.md)
- [FAQ](faq.md)
