# VNC Launcher

A small macOS menu-bar app that adds saved connections and Keychain-stored passwords to TigerVNC's `vncviewer`.

- Connections are plain TigerVNC config files in `~/.config/tigervnc/bookmarks/`.
- Passwords are stored in the macOS Keychain (service "VNC Launcher") and passed to the viewer through `VNC_PASSWORD` / `VNC_USERNAME`.
- Optional SSH gateway per connection (`vncviewer -via`).
- Hold ⌥ in the menu to edit a connection; ⌘1–⌘9 open the first nine.

## Build

```bash
VNCLauncher/build.sh            # builds VNCLauncher/build/VNC Launcher.app
VNCLauncher/build.sh --install  # also copies it to ~/Applications and starts it
```

Requires the Xcode command-line tools and `vncviewer` (`brew install tiger-vnc`). Set `VNC_LAUNCHER_VIEWER` to use a different viewer binary.
