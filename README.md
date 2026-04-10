# GTasks

A lightweight native macOS menu bar client for Google Tasks.

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)
![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon-green)
![License](https://img.shields.io/badge/license-MIT-lightgrey)

## Features

- Native macOS app — runs natively on Apple Silicon (~276 KB)
- Menu bar integration — click to open, click outside to dismiss
- Dark mode — automatic CSS inversion when system switches to dark mode
- Resizable window — drag edges to resize, size persists across launches
- Zoom — Cmd+/Cmd- for fine-grained zoom (5% steps), persists across launches
- Overdue badge — red badge count on the menu bar icon for overdue tasks
- Mac notifications — notifies when tasks become overdue
- Launch at Login — toggle from right-click context menu
- Persistent Google auth — sign in once, stays signed in

## Installation

### Download

Download the latest DMG from [Releases](../../releases/latest), open it, and drag GTasks to Applications.

> **Note:** Since the app is not notarized, macOS may block it on first launch. Right-click the app > Open > click "Open" to bypass Gatekeeper.

### Build from source

Requires Xcode 16+.

```bash
git clone https://github.com/nacisimsek/GTasks.git
cd GTasks
open GTasks.xcodeproj
# Press Cmd+R to build and run
```

## Usage

| Action | How |
|--------|-----|
| Open task list | Click the menu bar icon |
| Close task list | Click outside the panel or click the icon again |
| Right-click menu | Right-click the menu bar icon |
| Zoom in | Cmd+= |
| Zoom out | Cmd+- |
| Reset zoom | Cmd+0 |
| Reload | Cmd+R |

## How it works

GTasks wraps [Google Tasks embedded view](https://tasks.google.com/embed/) in a native macOS panel using SwiftUI and WKWebView. It injects CSS for dark mode support and layout adjustments, and periodically scans the page for overdue tasks to show badge counts and notifications.

## License

MIT
