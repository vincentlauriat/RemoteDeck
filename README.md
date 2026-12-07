<div align="center">

# RemoteDeck

**A native macOS client for every remote screen you use.**

Macs over Apple Remote Desktop / Screen Sharing, VNC desktops, Anthropic computer use environments and SSH terminals, from one window, with saved credentials, tabs, and an optional assistant (Claude, or Apple's on-device model) that acts on the remote screen or in the terminal one confirmed action at a time.

[![Platform](https://img.shields.io/badge/platform-macOS%2015%2B-blue.svg)](https://www.apple.com/macos)
[![Release](https://img.shields.io/github/v/release/vincentlauriat/RemoteDeck?color=brightgreen)](https://github.com/vincentlauriat/RemoteDeck/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-6-orange.svg)](https://swift.org)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

</div>

---

![The desktop of Anthropic's computer use reference container, a real frame decoded by RemoteDeck's RFBKit (rfb-probe)](docs/assets/computer-use.png)

*A real frame from Anthropic's computer use reference container, decoded by RFBKit. Below: a Screen Session on a remote Mac (the remote desktop is an illustration drawn for this page; the window around it is a real capture), then an SSH terminal tab with the Terminal Assistant proposing a command (demo mode: a scripted shell and a scripted assistant).*

![A Screen Session window titled Mac mini showing a remote Mac desktop with a file browser window, a CPU load window and a dock; the desktop is an illustration](docs/assets/mac-session.png)

![An SSH terminal tab on a demo Raspberry Pi showing df -h, with the Terminal Assistant panel explaining the full disk and proposing du -sh /var/log/* behind Confirm and Skip](docs/assets/terminal-assistant.png)

## Why

Reaching a remote Mac usually means juggling Apple Remote Desktop (heavy, built for fleet management) and the built-in Screen Sharing app (no machine library, no tabs), Anthropic computer use desktops need yet another VNC client or a browser page, and Linux servers live in a separate terminal app. RemoteDeck is one fast, keyboard-friendly app for all of them: a Machine Library with credentials in the Keychain, screen and terminal sessions in tabs, Bonjour discovery on the LAN, and nothing of ARD's fleet management.

It is a native SwiftUI + AppKit app with its own RFB/VNC protocol library (Apple Diffie-Hellman authentication, Raw, CopyRect, ZRLE and Tight decoding) and a Metal-backed framebuffer, sandboxed and notarized.

## Features

| | |
| --- | --- |
| 🗂️ **Machine Library** | Every remote machine in one sidebar: groups, favorites, search, passwords in the Keychain |
| 🖥️ **Screen Session** | View and control a remote Mac (ARD, Apple Diffie-Hellman auth) or a VNC desktop; Raw, CopyRect, ZRLE and Tight decoding, Metal rendering |
| 📡 **Bonjour Discovery** | Find Macs with Screen Sharing or Remote Management on the LAN without typing an address |
| 🤖 **Anthropic VM Connect** | Open a Claude computer use environment (VNC endpoint) like any other machine |
| 💻 **SSH machines** | A terminal tab on a Linux server, Raspberry Pi or cloud VM: password or key (from `~/.ssh`, granted once, or imported into the Keychain), host keys checked against `known_hosts` and trusted once per Mac, a native terminal (libghostty-vt parsing, CoreText drawing) whose font, theme and every colour are set in Settings › Terminal, saved local port forwards started with the session, file upload (drop or `⌘U`) and download over SFTP, import from `~/.ssh/config` |
| 🗃️ **Session Tabs** | Several sessions as tabs of one window, `⌘1`…`⌘9` |
| ⌨️ **Keyboard capture** | Key combos go to the remote; `⌃⌥⌘R` releases them; ⌘Tab, ⌘Space and other system shortcuts too, with Accessibility access |
| 📋 **Shared Clipboard** | Text both ways, Extended Clipboard (UTF-8) when the server supports it; off for a session over the Internet until you turn it on |
| ☁️ **iCloud Sync** | The same Machine Library on all your Macs; passwords through iCloud Keychain |
| ✨ **Claude Assistant** | Ask Claude about the remote screen or give it a task, with your own API key; every action waits for your Confirm |
| 🍏 **Apple on-device assistant** | The same panel on Apple's on-device model (Settings › Assistant; macOS 27 for screens, macOS 26 for terminal tabs): no key, nothing leaves the Mac; it clicks only on text visible on the screen, each action confirmed |
| 🐚 **Terminal Assistant** | The assistant in an SSH terminal tab (`⌘K`): Claude or Apple on device reads the terminal as text, explains it and proposes one command at a time, typed only after your Confirm; it waits for you on a password prompt; Copy on each command, and "Ask Assistant About Selection" quotes selected terminal text into the prompt (never sent on its own) |
| 🔔 **Status Notifications** | A notification when a watched machine goes offline or comes back |
| 📊 **Session History** | Local log of sessions with a 30-day summary and CSV export: the clock button in the Library toolbar, Window › Session History (`⌘Y`) or the Menu Bar Extra, which also offers quick connect |
| 📐 **Remote resolution** | For a Mac with a huge or ultra-wide screen: over an SSH machine of the Library, RemoteDeck switches the remote display (with `displayplacer`) to the mode that best fits your window before the session opens, and puts it back when the window closes, on Quit or at the next launch |
| 🔁 **Session resilience** | One automatic reconnect after a drop, a clean stop before sleep and a reconnect after wake |
| 🔒 **Safe by default** | App Sandbox, Hardened Runtime, a warning before any unencrypted connection over the Internet, Apple authentication required for Macs with a user name |
| 📖 **In-app Help & What's New** | Help (`⌘?`) and *What's New…* read this README and the release notes live from GitHub and render them natively (no web view) |
| 🚀 **Updates** | Sparkle 2, EdDSA-signed, from this repository's GitHub Releases |

![The Machine Library window on the demo sample library: Macs, a NAS, an SSH machine (Raspberry) and a computer use environment](docs/assets/library.png)

## Install

Download the latest `RemoteDeck-<version>.dmg` from the [GitHub Releases page](https://github.com/vincentlauriat/RemoteDeck/releases/latest), open it and drag **RemoteDeck** to **Applications**.

Requires **macOS 15 Sequoia or later**. The DMG is signed with an Apple Developer ID, built with the Hardened Runtime and sandboxed, then notarized and stapled by Apple: it opens with a double-click, without a Gatekeeper warning, even offline. After that, **RemoteDeck › Check for Updates…** (Sparkle) installs new versions; it also checks once a day.

First launch:

- **Local Network.** macOS asks whether RemoteDeck may find devices on your local network. Allow it to use Bonjour Discovery and to reach machines on your LAN (System Settings › Privacy & Security › Local Network, if you said no).
- **Accessibility (optional).** To send system shortcuts such as ⌘Tab or ⌘Space to the remote Mac instead of your own, grant Accessibility to RemoteDeck (System Settings › Privacy & Security › Accessibility). Without it, sessions work and those shortcuts stay local.
- **Notifications (optional).** Asked only when you click "Allow notifications", for watched machines going offline or coming back.
- **iCloud.** Machine Library sync uses your iCloud account; turn it on in onboarding or in Settings › iCloud.

RFB is not encrypted beyond the Apple authentication exchange: use RemoteDeck on your LAN or through a VPN. A connection that reaches a public Internet address stops first and asks. SSH sessions are encrypted end to end; RemoteDeck asks once for read-only access to `~/.ssh` (to use your keys and `known_hosts`, never written) and never changes `known_hosts`.

## Quick start (build from source)

**Requirements:** macOS 15 or later, Xcode (stable release) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
git clone https://github.com/vincentlauriat/RemoteDeck.git
cd RemoteDeck
xcodegen generate
xcodebuild -project RemoteDeck.xcodeproj -scheme RemoteDeck -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
open "build/DerivedData/Build/Products/Debug/RemoteDeck Dev.app" --args -LibraryDemo session
```

`-LibraryDemo session` runs the Debug app on an in-memory sample library with fake sessions: no network, no Keychain. An unsigned build has no iCloud Sync (the keychain falls back to local items); the signed build uses Xcode automatic signing on the maintainer's team.

## Architecture

```
┌────────────────────────────────────────────────────────────┐
│                RemoteDeck.app (SwiftUI + AppKit)           │
│  Library Window · Session Window (tabs) · Discovery Panel  │
│  Claude Assistant Panel · Session History · Settings · Help│
│  FramebufferView (CAMetalLayer) · SessionInputController   │
│  Terminal tab (TerminalView, CoreText) · File Transfer     │
└───────┬───────────────────┬───────────────────┬────────────┘
        │                   │                   │
┌───────▼────────┐  ┌───────▼─────────┐  ┌──────▼───────────┐
│ RFBKit         │  │ RemoteDeckCore  │  │ ClaudeKit        │
│ RFB/VNC over   │  │ SwiftData models│  │ Messages API     │
│ NWConnection,  │  │ (CloudKit sync),│  │ client (raw HTTP,│
│ ARD/VNC auth,  │  │ Keychain store, │  │ ephemeral        │
│ decoders,      │  │ validation,     │  │ session), compu- │
│ input, clip-   │  │ Session History │  │ ter use toolset  │
│ board          │  │                 │  │                  │
└────────────────┘  └─────────────────┘  └──────────────────┘
┌────────────────────────────────┐  ┌────────────────────────┐
│ SSHKit                         │  │ GhosttyVT              │
│ connect, host keys, known_hosts│  │ libghostty-vt 1.0.0    │
│ shell, port forwards, SFTP     │  │ (VT parsing, no UI)    │
│ over vendored swift-nio-ssh +  │  │                        │
│ Citadel (Packages/Vendor)      │  │                        │
└────────────────────────────────┘  └────────────────────────┘
```

| Layer | Choice | Reason |
| --- | --- | --- |
| Language | Swift 6 (strict concurrency) | Native macOS; data races are build errors |
| UI | SwiftUI windows and sheets, AppKit `NSView` + `CAMetalLayer` for the framebuffer | Native look, Metal rendering and full input capture |
| Protocol | `RFBKit`, a local package over `Network.framework` | Own, UI-free implementation: Apple Diffie-Hellman auth, Tight/ZRLE, parsers fuzzed against hostile servers |
| Data | SwiftData, Machine Library mirrored to CloudKit (private database) | iCloud Sync without a server |
| Secrets | Keychain only (machine passwords synchronizable, API key local) | Never in SwiftData, logs or CloudKit |
| Claude | `ClaudeKit`, raw HTTP to the Messages API | No Anthropic Swift SDK exists |
| SSH | `SSHKit` over swift-nio-ssh 0.3.5 and Citadel 0.12.0, vendored with their patches listed in `Packages/Vendor/PATCHES.md` | Host-key prompt without a login timer, SFTP, re-key fixes; no C dependency |
| Terminal | libghostty-vt 1.0.0 (`GhosttyVT`), drawn with CoreText, JetBrains Mono bundled | A proven VT parser (Ghostty's), native rendering |
| Updates | [Sparkle](https://sparkle-project.org) 2.10.0 | EdDSA-signed updates from GitHub Releases |
| Project file | [XcodeGen](https://github.com/yonaskolb/XcodeGen) | YAML source of truth, no `.pbxproj` merge pain |

The specs live next to the code: [PRD](PRD.md), [TRD](TRD.md), [AppFlow](AppFlow.md), [DesignBrief](DesignBrief.md), [BackendSchema](BackendSchema.md) and [ImplementationPlan](ImplementationPlan.md).

## Project layout

```
RemoteDeck/
├── project.yml                 # XcodeGen spec (source of truth)
├── appcast.xml                 # Sparkle feed (one item per release, written by release.sh)
├── RemoteDeck/                 # app target
│   ├── RemoteDeckApp.swift     # @main: scenes, menus, dependency wiring
│   ├── Library/ Views/         # Library Window, Machine Editor, Settings, Help windows…
│   ├── Session/                # Session Window, tabs, framebuffer, input, clipboard
│   ├── SSH/                    # terminal sessions, ~/.ssh access, host keys, forwards, file transfer
│   ├── Discovery/ Reachability/ History/ Sync/ Onboarding/ Assistant/ Updates/
│   ├── Help/                   # Help & What's New: GitHub fetch, Markdown block splitter
│   ├── Localization/           # fr + en strings
│   └── Assets.xcassets/        # AppIcon (generated by Scripts/make-icon.swift)
├── Packages/
│   ├── RFBKit/                 # RFB/VNC protocol, no UI (+ the rfb-probe tool)
│   ├── RemoteDeckCore/         # SwiftData models, Keychain store, validation
│   ├── ClaudeKit/              # Claude Assistant protocol side
│   ├── SSHKit/                 # SSH: connect, host keys, shell, forwards, SFTP, no UI
│   ├── GhosttyVT/              # libghostty-vt wrapper (terminal engine), no UI
│   └── Vendor/                 # swift-nio-ssh and Citadel with local patches (PATCHES.md)
├── RemoteDeckTests/            # hosted app tests (fakes only: no network, Keychain or pasteboard)
├── Scripts/
│   ├── release.sh              # archive → Developer ID export → DMG → notarize → staple → appcast
│   ├── dmg-settings.py         # dmgbuild layout (hash-pinned venv)
│   ├── make-icon.swift         # draws the AppIcon set
│   ├── make-dmg-background.swift # draws the DMG background
│   └── prepublic-check.sh      # gitleaks + history checks before going public
├── docs/                       # GitHub Pages landing page (index.html, assets/)
└── release/                    # DMGs + release notes (local, git-ignored)
```

## Development

```bash
xcodegen generate                                   # after editing project.yml or adding files
xcodebuild -project RemoteDeck.xcodeproj -scheme RemoteDeck -derivedDataPath build/DerivedData -allowProvisioningUpdates build
xcodebuild -project RemoteDeck.xcodeproj -scheme RemoteDeck -derivedDataPath build/DerivedData-unsigned CODE_SIGNING_ALLOWED=NO test   # hosted app tests
cd Packages/RFBKit && swift test                    # protocol (fastest loop)
cd Packages/RemoteDeckCore && swift test            # models, Keychain, validation
cd Packages/ClaudeKit && swift test                 # Claude Assistant (fake HTTP only)
cd Packages/SSHKit && swift test                    # SSH against an in-process server (loopback only)
cd Packages/GhosttyVT && swift test                 # terminal engine, headless
./Scripts/make-icon.swift all                       # redraw the AppIcon set
./Scripts/release.sh --dry-run 0.1.0                # every release step up to notarization
```

The Debug app also has demo modes for screenshots and manual checks, `-LibraryDemo list | session | ssh | history | help | whats-new | …` (see [CLAUDE.md](CLAUDE.md)). CI on GitHub Actions is manual only (`workflow_dispatch`): pull requests merge on the six suites passing locally.

Releases (maintainer): bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, write `release/release-notes-<version>.md`, then `CLOUDKIT_SCHEMA_DEPLOYED=1 ./Scripts/release.sh <version>`; it prints the `gh release create` command and the pages to update.

## Roadmap

- [x] **Framing** — PRD, TRD, AppFlow, DesignBrief, BackendSchema, ImplementationPlan
- [x] **Step 1 — project setup** (live test hosts pending)
- [x] **Step 2 — data and authentication** — SwiftData models, Keychain, ARD and VNC auth
- [x] **Step 3 — main path (P0)** — Machine Library, Screen Session, Bonjour Discovery, Anthropic VM Connect
- [x] **Step 4 — secondary features (P1)** — clipboard, tabs, iCloud Sync, Claude Assistant, notifications, history (live two-Mac sync check pending)
- [ ] **Step 5 — quality** — resilience, security review and parser fuzzing done; accessibility pass (T5.2) and 4K performance (T5.4) pending
- [ ] **Step 6 — go-live** — v1.0.0 released (signed, notarized DMG, Sparkle updates), CloudKit Production schema deployed, landing page live; clean-Mac test run pending
- [x] **Step 7 — SSH machines** — terminal tabs, port forwards and SFTP file transfer, released in v1.1.0 (CloudKit Production schema deployed)
- [x] **Step 8 — Apple on-device assistant** — released in v1.1.0; Private Cloud Compute waits for Apple's entitlement
- [ ] **Step 9 — Terminal Assistant** — released in v1.1.0 (with copy and paste); a live check against the real Claude and Apple models pending
- [ ] **Step 11 — Remote resolution** — adapt the remote Mac's display mode to the client window over SSH (`displayplacer`); built and tested on fakes, live check on a 5120×1440 Mac pending
- [ ] **Screen-session File Transfer** (P2)

## Contributing

This is a personal project, but issues and pull requests are welcome. Read [CLAUDE.md](CLAUDE.md) and the spec documents first: feature, screen and entity names are shared verbatim across them. Every change keeps the six test suites green and never lets a test reach a real host, the Keychain, the pasteboard or the Anthropic API.

## License

MIT — see [LICENSE](LICENSE).
