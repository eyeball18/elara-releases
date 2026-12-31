# Elara

Elara is a Windows app that keeps a vault of notes. AI apps such as Claude Code, Codex, Antigravity and Claude Desktop read and write those notes through Elara, so they remember what you told them. New connections to Cursor are no longer offered; one you already have keeps working until you disconnect it.

## Install

1. Download [Elara-Setup.exe](https://github.com/eyeball18/elara-releases/releases/latest/download/Elara-Setup.exe) and open it.
2. Elara is not code-signed yet, so Windows may show a blue "Windows protected your PC" box. Click More info, then Run anyway.
3. When the window says Elara is ready, press Open Elara. Later you find it in the Start menu (type Elara).

You do not need admin rights. The setup downloads Elara (about 160 MB), checks Elara's signature on it, and installs it. If anything does not match, it stops and installs nothing. If you download the zip yourself, its SHA-256 must be the one in `manifest.json` of the same release.

If the setup does not open on your PC, PowerShell does the same: press Start, type PowerShell, press Enter, paste this line and press Enter.

```
irm https://raw.githubusercontent.com/eyeball18/elara-releases/main/install.ps1 | iex
```

## Updates

Elara updates itself. When a new version is ready, a "Restart to update" button appears. Click it when you are ready.

Elara needs to go online at least once every 30 days. If it cannot, it locks until it has been online again. While it is locked, your AI apps cannot use the vault, and reading, export, backup and restore in Elara's own window stop too. Your notes stay on your PC either way, as text files that any editor opens.

## Connect an AI

In Elara, open Settings and then the AIs page. Pick the AI app and connect it. Restart that app afterwards. Your vault stays on your PC; what the AI reads in it goes to the company behind that AI, like anything you type to it.

If you tell your AI "don't save that", Elara keeps it out of the vault. It understands this in English and German. For private matters, make the chat private in Elara's settings. The AI app may still keep its own history of the chat.

## Backup and a new PC

To back up, open Settings, then Backup, choose a folder on a stick or another disk and press Make a backup now. After one good backup you can switch on Back up by itself while Elara runs.

To move to another PC, open Settings, then Vaults, press Save a copy and pick a stick.

On a new PC, install Elara, choose "Open a vault folder" and pick that copy. Notes, rules and tools come along. Connect your AI apps there again and switch your plugins back on. If you had limited who may use the vault, it stays closed until you let somebody in.

## Feedback

Elara never sends anything by itself in this test build. To get logs to the person who gave you Elara, open Settings, then Feedback, and click Save logs. It saves a zip to your Desktop. Send that zip to them. Logs hold event names, error words and timings, never your notes.

If your copy of Elara is set up with a feedback server, the same page shows a Send feedback form instead. You see what will be sent before you send it, and you can turn off "Share health data" there.

## Testing

Things worth trying:

1. Make a vault.
2. Import an Obsidian folder.
3. Connect Claude Code (Settings, then AIs), restart it, and ask it something about your notes.
4. Change a rule and see what Elara does differently.

To start over, uninstall Elara (below) and install it again. Uninstall removes Elara's connections and settings, and asks before it deletes any vault folder. A vault folder you kept can be brought back after the reinstall: choose "Open a vault folder" and pick it.

To send logs, open Settings, then Feedback, click Save logs, and send the zip from your Desktop. If something looks wrong, also tell us the version: open Settings, then About, and click Copy next to the version.

### Smart App Control

On some Windows 11 PCs, Smart App Control blocks unsigned apps without the "More info" option above. Elara then does not open, or Windows says it blocked the app. Do not turn Smart App Control off for Elara: it guards you against other programs too. Tell the person who gave you Elara instead, and send them the message Windows showed.

## Uninstall

Quit your AI apps (Claude, Codex, Cursor, Antigravity). Then open Windows Settings, Apps, Installed apps, and press Uninstall next to Elara; or in Elara open Settings, then About, and press Remove. It asks which way:

- Only the app: your vaults stay, with all notes and tools. Install Elara again and they are back.
- Everything: your vaults go to the Recycle Bin too. Elara names each one first and asks again.

If Elara does not open, close it and paste this into PowerShell instead:

```
irm https://raw.githubusercontent.com/eyeball18/elara-releases/main/uninstall.ps1 | iex
```

Both remove Elara, its Start menu shortcut and its entries in your AI apps' settings. The PowerShell line asks "Remove Elara? (y/N)" first, and asks again before it deletes any vault folder.

## Where things live

- The app: `%LOCALAPPDATA%\Elara`
- New vaults: `Documents\Elara`
