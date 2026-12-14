# Codex Switcher (macOS Menu Bar)

A tiny, zero-dependency native macOS menu bar app for switching between two OpenAI Codex accounts in **1 click** — without logging out, revoking OAuth tokens, or losing your chat history/context (`~/.codex/sessions/`).

## Why?

Running `codex logout` revokes your OAuth tokens on the server, forcing a full browser sign-in every time you hit a usage limit on one account.  
**Codex Switcher** snapshots each account's `auth.json` under `~/.codex/switcher/profiles/` (`0600` permissions) and swaps only `~/.codex/auth.json`, keeping your sessions, memories, and config untouched.

## Features

- **Menu Bar Indicator:** Shows `Acc 1` or `Acc 2` (with email & plan in the menu).
- **1-Click / `⌥Click` Toggle:** Click the menu bar icon → **Switch to Account 2**, or **Option-Click (`⌥` + Click)** the icon to toggle immediately.
- **Preserves Rotated Refresh Tokens:** Automatically saves the active `~/.codex/auth.json` back to its matching profile (by `login_owner_id` / `account_id` / email) before switching and every 60 seconds.
- **Zero-Disruption Browser Onboarding:** Adds Account 2 via `codex login` in an isolated temporary `CODEX_HOME`, so Account 1 isn't logged out while you sign in.
- **Auto-Restart Desktop App:** Optionally restarts the ChatGPT / Codex macOS app (`/Applications/ChatGPT.app`) cleanly so the new account takes effect immediately.
- **Launch at Login:** Built-in toggle in **Accounts & Settings**.
- **Zero External Dependencies:** Pure Swift + AppKit (`swiftc` only, no SwiftBar/Hammerspoon/Electron).

---

## Install (Pick One)

### Option A: Build & Install Locally (Recommended — No Gatekeeper Warning)

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install` if you don't already have `swiftc`).

```bash
git clone https://github.com/kanishkcs/codex-switcher.git
cd codex-switcher
./install.sh
```

This compiles `Codex Switcher.app`, installs it into `/Applications` (or `~/Applications`), and launches it.

### Option B: Download Prebuilt App (GitHub Releases)

1. Download `Codex-Switcher-macOS-universal.zip` from the **Releases** page.
2. Unzip and drag `Codex Switcher.app` into `/Applications`.
3. **First launch (unsigned app):** Right-click `Codex Switcher.app` → **Open** (or run `xattr -dr com.apple.quarantine "/Applications/Codex Switcher.app"`).

---

## First-Time Setup (2 Steps)

1. **Account 1 is captured automatically:** If you are already logged in to Codex / ChatGPT on your Mac, opening **Codex Switcher** automatically snapshots your current `~/.codex/auth.json` as **Account 1** and sets `cli_auth_credentials_store = "file"` in `~/.codex/config.toml`.
2. **Add Account 2:**
   - Click `Acc 1` in the menu bar → **Add Account 2 (Browser Login)…**.
   - Sign in with your second OpenAI account in the browser window that opens. *(Tip: If your browser automatically signs into Account 1, open the login link in a Private/Incognito window or choose "Use another account".)*
   - Once saved, click **Switch to Account 2** (or `⌥Click` the menu bar icon) anytime!

---

## Packaging & Releasing Yourself

To build a universal (`arm64` + `x86_64`) distributable `.app` and `.zip`:

```bash
./scripts/package.sh --universal
```

Outputs are written to `dist/Codex-Switcher-macOS-universal.zip`. Pushing a tag (`git tag v1.0.0 && git push --tags`) also triggers the included GitHub Actions workflow to attach a release zip automatically.

## Uninstall

```bash
./uninstall.sh
```

Your `~/.codex/auth.json` and session history are never deleted.

## Security Notes

- Profile snapshots are stored locally in `~/.codex/switcher/profiles/` with `0600` POSIX permissions (`0700` directory).
- Nothing is sent over the network by Codex Switcher itself; browser login is delegated directly to your installed `codex` CLI binary.

## License

MIT
