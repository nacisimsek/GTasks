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
- Reminder notifications — get macOS notifications at the exact reminder time you set
- Launch at Login — toggle from right-click context menu
- Persistent Google auth — sign in once, stays signed in

### Notifications (works out of the box)

GTasks scans your visible task list for reminder times (e.g., "Today, 3:00 PM") and schedules native macOS notifications at those exact times. No setup required.

### Enhanced notifications (optional, with Google Tasks API)

For additional features like overdue detection across ALL task lists and badge counts covering every list, you can optionally sign in with the Google Tasks API. See [API Setup](#api-setup-optional) below.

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

## API Setup (Optional)

To enable enhanced notifications (overdue detection across all lists, badge counts for all lists), you can connect your own Google Tasks API credentials:

1. Go to [Google Cloud Console](https://console.cloud.google.com)
2. Create a new project (or use an existing one)
3. Navigate to **APIs & Services > Library**, search for **Google Tasks API**, and enable it
4. Go to **APIs & Services > Credentials > Create Credentials > OAuth Client ID**
5. Select **Desktop application** as the application type
6. Copy the **Client ID** and **Client Secret**
7. In GTasks, right-click the menu bar icon > **Sign In for Notifications**
8. Paste your Client ID and Client Secret in the dialog
9. Sign in with your Google account in the browser

Your credentials are stored securely in the macOS Keychain and never leave your machine.

> **Note:** Google will show an "unverified app" warning during sign-in. Click **Advanced > Go to app** to proceed. This is normal for personal OAuth credentials.

## How it works

GTasks wraps [Google Tasks embedded view](https://tasks.google.com/embed/) in a native macOS panel using SwiftUI and WKWebView.

- **Dark mode**: Injects CSS filter inversion when the system switches to dark mode
- **Badge count**: Scans the page for overdue indicators (red-colored dates), or uses the Google Tasks API if signed in
- **Reminder notifications**: Scans the DOM for exact reminder times and schedules macOS notifications at those times
- **API integration**: Optional Google Tasks API polling for accurate overdue/due-today counts across all task lists

## License

MIT
