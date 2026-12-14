# 🔁 Codex Switcher

**Hit your OpenAI Codex usage limit mid-flow? Stop doing the `logout → browser login → lose your mind` dance.**  
One click (or `⌥Click`) in your macOS menu bar swaps accounts, keeps **100% of your chat history & context**, and lets you keep shipping. 🚀

<p align="center">
  <img src="assets/demo.gif" alt="Codex Switcher Demo" width="820" />
</p>

---

## 😤 Why This Exists

Running `codex logout` nukes your tokens on OpenAI's servers, forcing you to re-authenticate every single time you bounce between accounts.

**Codex Switcher** plays smarter:
- 🧠 **Zero Context Loss:** Leaves `~/.codex/sessions/`, memories, and thread history completely untouched.
- 🔁 **Token Sync-Back:** Saves your active `~/.codex/auth.json` back to its profile before switching (and every 60s), so rotated OAuth refresh tokens don't go stale.
- ⚡ **Instant Toggle:** Click the menu bar icon, hit `⌘1`–`⌘9`, or **`⌥Click`** the icon to cycle through all your accounts.
- 🧩 **Unlimited Accounts:** Add 2, 3, or 10 accounts (*Work*, *Personal*, *Burner #3*…) — rename, reorder, and customize how they appear in your menu bar.
- 🔄 **Auto-Restart:** Gracefully restarts ChatGPT / Codex Desktop on switch so it picks up the new quota immediately.

---

## ⚡ 10-Second Install (macOS)

```bash
git clone https://github.com/kanishkcs/codex-switcher.git
cd codex-switcher
./install.sh
```

> **No Xcode needed** — just macOS Command Line Tools (`swiftc`). Zero Electron, zero SwiftBar, zero background bloat.

<details>
<summary><b>📦 Prefer a prebuilt .app?</b> Download from Releases</summary>

1. Grab `Codex-Switcher-macOS-universal.zip` from [**Releases**](https://github.com/kanishkcs/codex-switcher/releases).
2. Unzip and drag `Codex Switcher.app` into `/Applications`.
3. First launch (unsigned app): **Right-click → Open** (or run `xattr -dr com.apple.quarantine "/Applications/Codex Switcher.app"`).

</details>

---

## 🎮 Setup (Literally 2 Clicks)

1. **Account 1 is automatic:** Already logged in? Opening Codex Switcher auto-captures your current `~/.codex/auth.json` as **Account 1**.
2. **Add more accounts:** Click the menu bar icon → **`+ Add Account…`** → give it a name → sign in via browser.  
   *(Tip: If your browser auto-logs into Account 1, open the login tab in a Private/Incognito window or switch OpenAI accounts — the app catches accidental duplicates for you.)*

<p align="center">
  <img src="assets/preview.png" alt="Codex Switcher Menu Bar UI" width="760" />
</p>

---

## 🛠️ Customizable Everything

Open **Manage Accounts** or **Settings** right from the menu bar:
- **Rename** any account (`Work`, `Personal`, `Team`, `Alt #3`)
- **Reorder** your `⌥Click` cycle order (`Move Up` / `Move Down`)
- **Menu Bar Display:** Show your custom account name (`Work`) or compact index (`Acc 1`)
- **Launch at Login** & **Auto-Restart ChatGPT / Codex App** toggles
- **Re-login / Overwrite / Remove** any profile anytime (profiles live safely in `~/.codex/switcher/profiles/` with `0600` permissions)

---

## 🧹 Uninstall

```bash
./uninstall.sh
```
Removes the app and LaunchAgent. Leaves your `~/.codex/auth.json` and chat sessions untouched.

---

<p align="center">
  Built for devs who refuse to wait 4 hours for a rate limit to reset. ☕<br/>
  MIT License
</p>
