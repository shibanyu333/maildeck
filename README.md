# MailDeck

A zero-dependency, cross-platform **Go** email client and CLI with **plain-text-by-default reading**, **anti-tracking HTML sandboxing**, **multi-account import/export**, and a **native macOS desktop wrapper (`MailDeck.app`)**.

Built with the Go standard library only—fast builds, single-binary distribution, and straightforward cross-compilation across **macOS, Linux, and Windows**.

---

## Key Features

- **Major Provider Presets**
  - Built-in presets for QQ Mail, QQ Exmail, 163, 126, Gmail, Outlook, iCloud, Aliyun Enterprise Mail, Feishu Mail, and custom IMAP/SMTP servers.
- **Native Go IMAP & SMTP**
  - `IMAP` over SSL/TLS (`993`): `LOGIN`, `LIST` (modified UTF-7 folder names), `SELECT`, `FETCH` (`BODY.PEEK[]`), `SEARCH` (ASCII & single-literal UTF-8), and `\Seen` flagging.
  - `SMTP` over **SSL/TLS (`465`)** and **STARTTLS (`587`)** using pure Go `net/smtp` and `crypto/tls`—no `curl` or external helpers required.
- **Privacy & Anti-Tracking (Enabled by Default)**
  - Opens emails in **plain-text mode by default** (configurable in Settings).
  - HTML view runs inside `<iframe sandbox="allow-popups allow-popups-to-escape-sandbox" referrerpolicy="no-referrer">` with strict `Content-Security-Policy` (`default-src 'none'`).
  - Automatically blocks remote images, 1x1 tracking pixels, CSS `url(...)` probes, `srcset`, `<script>`, `<iframe>`, `<form>`, `<svg>`, `on*` handlers, and `ping` attributes.
  - Rewrites outbound `<a href>` links to strip tracking parameters (`utm_*`, `fbclid`, `gclid`, `mc_eid`, `mkt_tok`, `igshid`, `spm`, etc.) and adds `rel="noopener noreferrer"`.
  - Per-message privacy banner lets you temporarily allow remote images for a single email.
- **Config Backup & Bulk Multi-Account Import**
  - Export JSON backups (optionally including passwords/auth codes and preferences) written with `0600` permissions.
  - Import full MailDeck JSON bundles, plain JSON account arrays, or delimited CSV/TXT lists (`email,auth_code`, `email,name,auth_code`, `email:auth_code`, `email----auth_code`). Duplicate emails are merged cleanly, and common domains auto-detect IMAP/SMTP settings.
- **Desktop New-Mail Notifications**
  - Configurable polling interval (`1` / `5` / `15` / `30` min or manual) with native OS notifications (`osascript` on macOS, `notify-send` on Linux, toast on Windows) showing sender & subject only, plus a test notification button.
- **Local Web UI + Headless CLI + macOS Desktop App**
  - Local HTTP server binds strictly to `127.0.0.1` with a random per-launch access token and `Host` header check.
  - Header-based token export (no session token leaked in download URLs).
  - Native macOS `WKWebView` wrapper (`MailDeck.app`) cleanly starts and terminates the bundled Go core.

---

## Project Layout

```text
cmd/maildeck/         Entrypoint
internal/cli/         Headless CLI subcommands
internal/imap/        TLS IMAP client (list, fetch, peek, search, mark read)
internal/mimeutil/    RFC 2047 header, MIME multipart, QP/Base64 decoding
internal/models/      Account, provider preset, message, and settings types
internal/privacy/     HTML sanitizer, pixel detector, tracking URL cleaner
internal/smtp/        Pure Go SMTP client (SSL/TLS 465 + STARTTLS 587)
internal/store/       Cross-platform 0600 local JSON storage
internal/transfer/    Config export and multi-account bulk import
internal/web/         Embedded 3-column Web UI and localhost API
scripts/              Build, cross-compile, and macOS .app packager scripts
ios/                  Native iOS SwiftUI app (XcodeGen + Keychain + anti-tracking)
```

---

## Build & Package

```bash
# Build for the current host OS/architecture
bash scripts/build_go.sh

# Cross-compile for macOS (arm64/amd64), Linux (amd64), and Windows (amd64)
bash scripts/build_go.sh --all

# Package the standalone macOS desktop app (MailDeck.app)
bash scripts/package_mac_app.sh
```

Run tests and static checks:

```bash
go vet ./...
go test -v ./...
```

---

## Usage

### Desktop / Local UI

```bash
# Launch embedded Web UI on 127.0.0.1 and open the default browser
maildeck

# Headless server mode (used internally by MailDeck.app)
maildeck serve --addr 127.0.0.1:0 --no-open
```

### CLI

```bash
maildeck accounts [--json]
maildeck list [--account <email>] [--folder <name>] [--limit <n>] [--json]
maildeck search <query> [--account <email>] [--folder <name>] [--limit <n>] [--json]
maildeck read <uid> [--account <email>] [--folder <name>] [--html] [--json]
maildeck send --to <email[,email]> [--cc <email[,email]>] --subject <text> (--body <text> | --body-file <path>) [--account <email>]
maildeck test [--account <email>]
maildeck export <output.json> [--no-passwords] [--no-settings]
maildeck import <input.json|csv|txt>
maildeck version
```

---

## Data Directories

Credentials are never stored inside the repository or app bundle. Local data directories are created with `0700` permissions and files with `0600` permissions:

- **macOS**: `~/Library/Application Support/MailDeck/`
- **Linux**: `~/.config/maildeck/`
- **Windows**: `%APPDATA%\MailDeck\`

---

## Security & Notes

- Opening messages via CLI or GUI defaults to plain text and uses IMAP `BODY.PEEK[]` without requesting remote assets.
- Exported backups containing authorization codes or passwords are plaintext JSON protected by `0600` filesystem permissions—delete them once migration is complete.
- Legacy non-UTF-8 charsets (e.g., GBK/GB18030/Big5) are not yet decoded in the zero-dependency Go build; adding `golang.org/x/text` is a straightforward future option if needed.
- The original SwiftUI macOS implementation is preserved in git history (`fa118a3`).
