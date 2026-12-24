# Poki CLI

Persistent macOS daemon and local CLI for deterministic cross-application desktop workflows.

## Architecture

- **Daemon (`src/daemon.ts`)**: Listens on a local Unix domain socket (`~/.cache/poki-cli/daemon.sock` by default), pre-warms the macOS helper connection, Vision OCR framework (`VNRecognizeTextRequest`), and AppleScript runtime during startup, serializes desktop mutations, and exposes only high-level task tools (`transfer_latest_quote`).
- **Streamable HTTP MCP Server (`src/mcp-http-server.ts`, `src/auth-store.ts`, `src/bonjour.ts`, `src/audit-log.ts`)**: Exposes a LAN-only standard Streamable HTTP MCP endpoint (`POST /mcp`) using the official MCP TypeScript SDK (`@modelcontextprotocol/server`, `@modelcontextprotocol/node`). Forwards only high-level daemon task tools (`transfer_latest_quote`), requires a paired `Authorization: Bearer <token>` on every `/mcp` request, stores only salted SHA-256 secret hashes in `0600` files inside a `0700` directory, supports one-time pairing codes (`POST /pair/exchange`) and immediate revocation without restarting, and advertises `_poki-cli._tcp` via macOS native Bonjour (`dns-sd -R`, independent from `_poki._tcp`).
- **UI Observation & Guard (`vendor/pi-computer-use/src/`, `src/state-guard.ts`)**: Adapts the MIT-licensed TypeScript runtime from `injaneity/pi-computer-use` (`main@67e9e2f`) to run directly against the installed `~/Applications/pi-computer-use.app` (`bridge.sock`, protocol v6/v7) without rebuilding or re-signing the helper bundle. Rejects stale `stateId` mutations on both resource epoch mismatch and live semantic content drift with zero clicks dispatched.
- **Demo Email Viewer (`demo-mail-viewer/`)**: Isolated native macOS AppKit `.eml` viewer (`com.poki.demo-mail-viewer`) launched in background (`open -g`) so demo workflows never open a real Mail inbox.
- **Apple Numbers Adapter (`src/numbers.ts`, `src/demo-writer.ts`, `input-source/`)**:
  - `background` mode (default): Single combined AppleScript call writes and reads back `A2:D2` on the exact target document window without stealing focus or touching any other open document.
  - `demo` mode (`--mode demo`): Visual OCR grounding, v6 `cursorOverlay` agent cursor animation (`moveMouse`), temporary ASCII keyboard input-source guard (`input-source/main.swift`, restored in `finally`), real foreground clicks and typing (`click` + `typeText` + `Tab` + `Return`), followed by AppleScript cell-by-cell readback verification.

## Setup

Always install dependencies with `--ignore-scripts` so no postinstall script touches `~/Applications/pi-computer-use.app`:

```bash
npm install --ignore-scripts
```

## Usage

```bash
# Start, inspect, and stop the persistent daemon
node src/cli.ts daemon start
node src/cli.ts daemon status
node src/cli.ts tools
node src/cli.ts daemon stop

# Run a single quote transfer (background default or foreground demo mode)
node src/cli.ts run transfer-quote --mode background
node src/cli.ts run transfer-quote --mode demo

# Run the 10-trial end-to-end verification command (restarts daemon to check warmup)
node src/cli.ts test --runs 10 --mode background --restart-daemon
node src/cli.ts test --runs 10 --mode demo --restart-daemon

# Start the LAN Streamable HTTP MCP server with Bonjour (_poki-cli._tcp)
node src/cli.ts serve --host 0.0.0.0 --port 47210

# Create a one-time pairing code with a scannable terminal QR code (`poki://pair-mac?...`), list paired devices, or revoke a token immediately
node src/cli.ts pair create --label "iPhone"
node src/cli.ts pair list
node src/cli.ts pair revoke <tokenId>

# Run the 10-trial LAN Streamable HTTP MCP client verification
node src/cli.ts test-mcp --runs 10 --mode background --restart-daemon
```

## Shared files

A paired client can search Desktop and Downloads using the authenticated MCP endpoint.
Pass `--allow-dir /path/to/folder` to `serve` for each additional directory. They receive
the identifiers `custom-1`, `custom-2`, and so on in argument order. macOS must grant
the process access to the selected folders.

- `list_mac_files` accepts optional `query` (case-insensitive filename substring), `directory`
  (`desktop`, `downloads`, or a custom identifier), and `limit` (1–100, default 50).
  The JSON text result contains `ok` and `files`, newest first, including nested files.
  Each entry has `fileId`, `name`, `size` in bytes, `mimeType`, `category` (image, document,
  or other), and `modifiedAt` as a UTC ISO timestamp.
- `fetch_mac_file` accepts a `fileId` from the list. It returns `ok`, the same metadata,
  `sha256` (lowercase hexadecimal), and `contentBase64`. The default limit is 25 MiB.
  Set `--max-file-bytes` to an integer from 1 to 134217728 to change it.
- Hidden entries, symbolic links and oversized files are excluded. File errors set MCP
  `isError` and return JSON text with `ok: false`, `errorMessage` and `errorCode`
  (`access_denied`, `file_not_found`, `file_too_large`, `file_changed`, or `read_failed`).
  Requests without a valid Bearer token receive HTTP 401.

On iPhone, Poki verifies the requested file ID, byte count, and SHA-256 before saving.
The phone accepts files up to 25 MiB even when the Mac allows larger transfers. PNG,
JPEG, HEIC, HEIF, WebP, and GIF images go to Photos after you grant add-only access.
Documents stay in Poki's private storage. For a sharing request, Poki opens the iPhone
share sheet with the verified file. Choose the requested app or **Save to Files**.
Received documents are eligible for removal after 24 hours, on the next voice session,
document fetch, or share. Each fetch gets its own share ID, including files with the same name.
Voice receives the attachment location without the file contents. Sending still uses
the normal approval in the requested chat.

### Try it on iPhone

1. Put a recognizable test photo and a text file with a unique sentence on the Mac desktop.
   Start the server and create a pairing QR code using the commands above. Scan it on
   the iPhone and open a new direct voice session in Poki.
2. Ask Poki to send the named desktop photo to a test recipient in Messages.
   Allow Photos additions when prompted. Check the photo and recipient before approving
   the send, then verify the attachment in the recipient's conversation.
3. Repeat with the text file. The iOS share sheet should show that filename. Choose
   Messages and verify the recipient before sending, or choose **Save to Files** and
   open the saved copy to check the sentence. Canceling the sheet should leave it unsent.
4. Stop the Mac service and ask for a new file. Poki should report the connection
   problem without opening a previous attachment.

## Tests

```bash
npm test
```

Runs strict TypeScript typechecking (`tsc --noEmit`), unit tests, live macOS daemon regression tests (stale `stateId` rejection and mid-run target window closure), HTTP Bearer authentication and one-time pairing regression tests, and live Bonjour (`dns-sd`) discovery verification.
