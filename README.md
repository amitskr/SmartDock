# SmartDock

A lightweight macOS menu bar app that ensures Dock autohide activates only when needed — keeping the Dock visible on an empty desktop, and optionally only hiding when a window overlaps the Dock area.

## Features

- **Smart Dock Autohide**: Automatically enables Dock autohide when a normal window is open on your current Space, and disables it when your desktop is clear.
- **Only When Window Overlaps Dock** (`⌘O` toggle): When enabled, the Dock stays visible even with windows open, and only autohides when a visible window overlaps or sits flush against the Dock area (supports bottom, left, and right Dock positions).
- **Expand Maximized Windows Over Dock** (`⌘F` toggle): Automatically expands full-height/maximized windows that stopped at the old Dock boundary so no blank Dock strip remains when autohide activates (uses macOS Accessibility permission).
- **Zero-Flicker Switching**: Uses macOS's native `CoreDockSetAutoHideEnabled` API instead of `killall Dock`, so the Dock slides smoothly without restarting.
- **Menu Bar Controls**:
  - Live status indicator (`Dock Clear — Dock Visible`, `Dock Overlapped — Dock Autohide On`, etc.)
  - **Enable Smart Autohide** (`⌘E`)
  - **Only When Window Overlaps Dock** (`⌘O`)
  - **Expand Maximized Windows Over Dock** (`⌘F`)
  - **Launch at Login** (`SMAppService.mainApp`)
  - **Quit SmartDock** (`⌘Q`)

## Requirements

- macOS 13.0 (Ventura) or later

## Installation

### Download Release
1. Download `SmartDock.zip` from the [Releases](../../releases) page.
2. Unzip and drag `SmartDock.app` into `/Applications`.
3. Open `SmartDock.app` (if macOS Gatekeeper warns on first launch for an ad-hoc signed app, right-click `SmartDock.app` → **Open**).

### Build from Source

Requires Xcode / Swift toolchain (Swift 6+):

```zsh
git clone https://github.com/amitskr/SmartDock.git
cd SmartDock
./build_app.sh
open dist/SmartDock.app
```

## Project Structure

- `Package.swift` — Swift Package Manager manifest
- `Sources/SmartDock/AppDelegate.swift` — Menu bar UI (`NSStatusItem`), toggles, and Launch at Login
- `Sources/SmartDock/DockAutohideController.swift` — Window & Dock-overlap detection and `CoreDock` control
- `Resources/AppIcon.icns` — Application icon
- `build_app.sh` — Release build, `Info.plist` generation, `.app` bundling, and ad-hoc signing

## License

MIT
