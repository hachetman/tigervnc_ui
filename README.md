# VNC Launcher

A small macOS menu-bar app that adds saved connections and Keychain-stored passwords to TigerVNC's `vncviewer`.

- Connections are plain TigerVNC config files in `~/.config/tigervnc/bookmarks/`.
- Passwords are stored in the macOS Keychain (service "VNC Launcher") and passed to the viewer through `VNC_PASSWORD` / `VNC_USERNAME`.
- Optional SSH gateway per connection (`vncviewer -via`).
- **One Dock icon for all sessions** ("Combine Sessions in Dock", on by default): viewers run from a hidden copy of `vncviewer` (in `~/Library/Application Support/VNC Launcher/`, refreshed when the original changes), so they get no Dock icon of their own. VNC Launcher's Dock icon shows a badge with the number of open sessions; right-click it to switch to or start a session, click it to open the sessions overview. Viewer windows then don't appear in ⌘-Tab.
- Hold ⌥ in the menu to edit a connection; ⌘1–⌘9 open the first nine.

## Build

```bash
VNCLauncher/build.sh            # builds VNCLauncher/build/VNC Launcher.app
VNCLauncher/build.sh --install  # also copies it to ~/Applications and starts it
```

Requires the Xcode command-line tools and `vncviewer` (`brew install tiger-vnc`). The viewer is picked automatically (Homebrew first, then a TigerVNC app in Applications); choose another under **Viewer** in the menu-bar or Dock menu. `VNC_LAUNCHER_VIEWER` overrides both.
