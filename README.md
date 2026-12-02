# VNC Launcher

A small macOS menu-bar app that adds saved connections and Keychain-stored passwords to TigerVNC's `vncviewer`.

<p align="center">
  <img src="docs/screenshots/overview.png" width="592" alt="Sessions overview: open sessions with Show, Edit and Disconnect, and saved connections with Connect and Edit">
</p>

<p align="center">
  <img src="docs/screenshots/dock-menu.png" width="400" alt="Dock icon with a badge for two open sessions and its right-click menu">
  &nbsp;
  <img src="docs/screenshots/edit-connection.png" width="400" alt="Edit connection dialog with server, SSH gateway, Keychain password and extra TigerVNC settings">
</p>

<sub>Screenshots use made-up connections. The Dock menu image is a mock-up.</sub>

- Connections are plain TigerVNC config files in `~/.config/tigervnc/bookmarks/`.
- Passwords are stored in the macOS Keychain (service "VNC Launcher") and passed to the viewer through `VNC_PASSWORD` / `VNC_USERNAME`.
- Optional SSH gateway per connection (`vncviewer -via`).
- **One Dock icon for all sessions** ("Combine Sessions in Dock", on by default): viewers run from a hidden copy of `vncviewer` (in `~/Library/Application Support/VNC Launcher/`, refreshed when the original changes), so they get no Dock icon of their own. VNC Launcher's Dock icon shows a badge with the number of open sessions; right-click it to switch to or start a session, click it to open the sessions overview. Viewer windows then don't appear in ⌘-Tab.
- Hold ⌥ in the menu to edit a connection; ⌘1–⌘9 open the first nine.

## Install

1. Download the latest **VNC-Launcher-x.y.z.zip** from [Releases](../../releases), unzip it and move **VNC Launcher.app** to Applications.
2. Install TigerVNC's viewer if you don't have it: `brew install tiger-vnc` (or the TigerVNC app).
3. Open VNC Launcher. The first time, macOS will block it (see below).

Requires macOS 13 or later, on Apple silicon or Intel.

### Gatekeeper: "VNC Launcher can't be opened"

Release builds are signed ad hoc, not with an Apple Developer ID, and aren't notarized by Apple. macOS therefore blocks the app the first time you open it after downloading. To allow it, either:

- open **System Settings → Privacy & Security**, scroll down to the message about VNC Launcher and click **Open Anyway** (then confirm), or
- remove the download quarantine flag in Terminal:

  ```bash
  xattr -dr com.apple.quarantine "/Applications/VNC Launcher.app"
  ```

You only need to do this once per downloaded version. Building from source (below) avoids it entirely, since locally built apps aren't quarantined.

## Build

```bash
VNCLauncher/build.sh            # builds VNCLauncher/build/VNC Launcher.app
VNCLauncher/build.sh --install  # also copies it to ~/Applications and starts it
```

The result is a universal app (Apple silicon + Intel) for macOS 13+. Its version is taken from the latest git tag, or from `$VERSION`.

Requires the Xcode command-line tools and `vncviewer` (`brew install tiger-vnc`). The viewer is picked automatically (Homebrew first, then a TigerVNC app in Applications); choose another under **Viewer** in the menu-bar or Dock menu. `VNC_LAUNCHER_VIEWER` overrides both.

## Releasing

Releases are built on your own Mac and uploaded with the GitHub CLI (`brew install gh`, then `gh auth login`):

```bash
./release.sh 1.2.0 --dry-run   # build and zip only, to check
./release.sh 1.2.0             # tag v1.2.0, push the tag, create the GitHub release with the zip
```

The script refuses to run unless `main` is clean and in sync with GitHub and the tag is new. The release notes include the install and Gatekeeper steps above plus GitHub's generated list of changes.

## License

MIT, see [LICENSE](LICENSE). TigerVNC itself is licensed separately (GPL 2.0) and is not included; VNC Launcher runs the `vncviewer` you install.
