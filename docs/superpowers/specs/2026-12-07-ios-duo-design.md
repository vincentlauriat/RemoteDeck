# RemoteDeck for iPhone Duo, iPhone and iPad — design

Date: 2026-12-07. Status: design, not implemented. Asked by Vincent ("peux tu en faire une version pour
l'iPhone Duo ?"). His answers to the four framing questions: **(1)** SSH terminal *and* VNC/ARD screen
sessions in the first version; **(2)** both the iPhone (Duo first) and the iPad, one universal app;
**(3)** for his own use now (TestFlight), the App Store later; **(4)** in this repository, sharing the
packages. Every other choice below is marked **(my call)**.

## Intent

The iPhone Duo is Apple's first foldable iPhone (2026): a 5.4" outer screen, a 7.6" inner foldable
screen, iOS 27.1. Vincent wants RemoteDeck on it: open a terminal on a Raspberry Pi or a server, or the
screen of a Mac or a VNC desktop, from the phone, with the same library as on his Macs (iCloud Sync) and
the same credentials (iCloud Keychain). Folded, it is a quick-check phone; unfolded, a small tablet;
half-open on a table, a tiny laptop (remote screen on top, keyboard and trackpad below).

## Goals

1. One universal iOS/iPadOS app target in this repository, reusing the five packages (RFBKit, SSHKit,
   ClaudeKit, RemoteDeckCore, GhosttyVT) and the platform-free app-layer models.
2. The Machine Library on iOS: list, groups, favourites, search, Machine Editor (every kind), Discovery
   (Bonjour), the same SwiftData stores and CloudKit container, so a machine added on the Mac appears on
   the phone and the reverse.
3. SSH terminal sessions: libghostty-vt engine, soft keyboard with an accessory key row, hardware
   keyboard, selection and copy, Host Key Sheet, passphrase, SFTP upload/download through the Files
   picker, saved port forwards usable from an in-app browser.
4. Screen sessions (Mac ARD type 30, VNC type 2, Anthropic VM): Metal framebuffer, touch input (trackpad
   mode and direct-touch mode), pinch zoom and pan, keyboard with modifiers, explicit clipboard send and
   receive, the "Unencrypted connection over the Internet" sheet.
5. Foldable-aware layout: folded = compact; unfolded = split (library + session); half-open (tabletop) =
   session on the upper half, input surface (keys / trackpad) on the lower half. A fold or unfold never
   drops or reconnects a session.
6. iPad: split view, hardware keyboard and trackpad/mouse (pointer lock while a screen session has focus),
   several windows (one session per scene) **(my call)**.
7. Distribution through TestFlight (internal testing) now; App Store readiness tracked as a later step.

## Non-goals (v1 iOS)

- **The Claude / Apple assistants** (screen and terminal). The code is platform-free and will compile, but
  it is not wired into the iOS UI in v1 **(my call, from answer 1: "ssh et VNC/ARD")**. Planned as T10.13.
- **Status Notifications**: iOS gives an app no persistent background probe; status dots are refreshed
  only while the app is in the foreground **(my call)**.
- **Session History window**: the records are still written (local store) and read by the Mac's history
  only on that Mac (the history store is local per device). An iOS History list is a follow-up **(my call)**.
- **Menu Bar Extra, Sparkle, System Shortcut Tap, the AppKit tab bridge, Help/What's New windows** (Help
  may come later as a sheet).
- **Background sessions**: iOS suspends the app a few seconds after it leaves the foreground; sessions and
  forwards are closed cleanly and reconnected on return (see Lifecycle). No VoIP/audio background tricks.
- **Reading `~/.ssh`**: there is none on iOS. Keys come from iCloud Keychain (imported on the Mac) or are
  imported from the Files app.
- **Schema changes**: none. Any future need follows the CloudKit rules (additive, optional or defaulted).

## Anti-goals (a failure even if it "works")

- A session that reconnects (or worse, re-asks for a password) because the user folded or unfolded the
  phone.
- Reading the user's clipboard without a tap: iOS shows its "Allow Paste" banner on every programmatic
  read; RemoteDeck reads the pasteboard only on an explicit "Send clipboard" action.
- A stuck modifier or a stuck mouse button on the remote machine after the app goes to the background.
- Any change to the macOS app's behaviour, its tests or its release pipeline as a side effect of the port.

## What the codebase already gives (measured 2026-12-07)

- `RFBKit`, `SSHKit` (with the vendored Citadel / swift-nio-ssh and their pinned remote deps), `ClaudeKit`
  and `GhosttyVT` **build for the iOS Simulator unchanged** once `.iOS` is added to `platforms`
  (`xcodebuild build -destination 'generic/platform=iOS Simulator'`). The libghostty-vt 1.0.0 XCFramework
  ships `ios-arm64` and `ios-arm64-simulator` slices.
- `RemoteDeckCore` fails only on `KeychainStore.processHasKeychainAccessGroup`
  (`SecTaskCreateFromSelf`, `SecTaskCopyValueForEntitlement` are macOS-only). On iOS the app always has
  its keychain access group and always uses the data-protection keychain; the file-keychain fallback, the
  legacy queries and the launch migration (`LocalPasswordMigration`) are macOS-only.
- T10.2 (done): the seams are `PlatformLifecycle` (notification names per platform, so the macOS
  tests are unchanged), `PlatformView` and the `AppPanels` system factories; AppKit code moved into
  `*+macOS.swift` files that the iOS target excludes by pattern. The `TerminalRenderer` split and the
  UIKey translator move to T10.4, where the iOS terminal view needs them. The Simulator build is
  arm64 only (libghostty-vt has no x86_64 Simulator slice).
- T10.1 finding: the iOS build of libghostty-vt types the text of a ⌘ chord (the macOS build sends
  nothing); `VTTerminal.encodeKey` normalises it on iOS.
- App layer: `Library`, `Assistant`, `Discovery`, `Onboarding`, `Help`, `Localization` import no AppKit.
  The model files that do use it only for a few symbols: `SessionManager` (`NSApplication`
  `willTerminate`, `NSWorkspace` sleep/wake notifications), `TerminalSessionModel` (`NSWorkspace.open`
  in the `URLOpening` default), `TerminalSurface` (`NSView`, `NSScreen` scale), `TerminalTheme`
  (`NSColor`, `NSFont`), `LibrarySync` (`NSApplication.didBecomeActive`), `ReachabilityMonitor`,
  `SessionHistoryModel`, `FileTransferModel`, `SSHFolderAccess` (panels).
- UIKit 27.1 has a public hinge API: `UIHingeInteraction` delivers `UIHinge` (`status`: unknown / closed /
  partiallyOpen / fullyOpen, `angle`). Xcode 27.1 ships an "iPhone Duo" simulator device type.

## Architecture

### Targets **(my call)**

- `project.yml` gains an iOS application target **`RemoteDeckMobile`** (product name "RemoteDeck",
  universal iPhone + iPad, deployment target **iOS 26.0**; the hinge adapter is `@available(iOS 27.1, *)`)
  and a hosted test target **`RemoteDeckMobileTests`**.
- Source layout: the platform-free app-layer folders are compiled into both app targets through
  XcodeGen `sources` lists (no move of files, no new package): `Library`, `Discovery`, `Onboarding`,
  `Localization`, `Sync` (once decoupled), the `Session` and `SSH` models. iOS-only code lives in
  `RemoteDeckMobile/` (`App`, `Views`, `Session` UIKit views, `Terminal` UIKit view, `Input`, `Fold`).
  macOS-only code stays where it is, excluded from the iOS target by path.
- A later extraction into a `RemoteDeckAppCore` package stays possible but is not needed for v1; the
  `sources` lists are the cheaper first step (the hosted macOS tests keep running unchanged).

### Decoupling the shared models (T10.2)

- `AppLifecycleEvents` (protocol, injected into `SessionManager`, `LibrarySync`): `willTerminate`,
  `willSleep`, `didWake`, `didBecomeActive`. macOS: `NSApplication` / `NSWorkspace` notifications (today's
  behaviour); iOS: `scenePhase` (`.background` → `willSleep` path, `.active` → `didWake` path).
- `TerminalSurface.view` becomes a `PlatformView` typealias (`NSView` / `UIView`); the backing scale comes
  from the surface, not `NSScreen`.
- `TerminalTheme` / `TerminalFonts` keep `CGColor` and `CTFont` only (CoreText and CoreGraphics exist on
  both); `NSFontManager` family listing moves behind `#if os(macOS)` (iOS lists bundled + system fonts).
- `URLOpening`, the file panels (`FileTransferPanels`, `KeyFilePicking`, `HistoryExporting`) are already
  protocols: iOS gets `UIApplication.open` / `SFSafariViewController`, `UIDocumentPickerViewController`
  and a share sheet.
- `SSHFolderAccessing` gets an iOS implementation that is always "no folder" (keys come from the
  Keychain or a Files import).
- **Done criterion:** the macOS app and every macOS test suite build and pass **unchanged**; the shared
  sources compile in the iOS target.

### Screen session on iOS

- `FramebufferUIView`: `UIView` backed by `CAMetalLayer`, the same texture upload path as
  `FramebufferView` (the redraw state `FramebufferRedrawState` is shared), `CADisplayLink`, paused when the
  scene is not active.
- Input: `TouchInputController` → RFBKit `InputTranslator` / `InputSender` (pure, shared).
  - Trackpad mode (default): one finger moves a remote cursor relatively, tap = click, two-finger tap =
    right click, two-finger drag = scroll, tap-and-drag = drag, pinch = local zoom, three-finger drag = pan
    (as built: two fingers always scroll, zoomed or not, so a gesture never changes meaning with the zoom;
    in trackpad mode the pointer also pulls the zoomed screen along when it reaches an edge).
  - Direct mode (toggle): the touch point is the pointer.
  - Keyboard: a `UIKeyInput` first responder for the soft keyboard; an accessory row with sticky ⌃ ⌥ ⌘ ⇧,
    Esc, Tab, arrows, and a "keys" menu (Ctrl-Alt-Del equivalents, F-keys). Hardware keyboard through
    `pressesBegan/Ended` (key codes → keysyms with the per-kind modifier profile), never stuck keys: every
    held key and button is released on `willResignActive`.
  - iPad pointer: `UIPointerInteraction` with the system pointer hidden over the framebuffer, pointer lock
    (`prefersPointerLocked`) while the session has focus.
- Clipboard: no polling. A toolbar "Send clipboard" reads `UIPasteboard` on tap (system paste control
  where available); remote cut text is offered as "Copy remote clipboard" (written only on tap) **(my call)**.
- As built (T10.5a, 2026-12-08): `RemoteDeckMobile/Session/FramebufferUIView.swift` (the shared
  `FramebufferRenderer` and `FramebufferRedrawState`; `CADisplayLink` invalidated off-window, visible only
  outside the background; its own arrow at the remote pointer, since RFBKit asks for the cursor
  pseudo-encoding and the server no longer draws it), `TouchInputController.swift` (pure: touches with an
  injected time, hardware keys by HID usage, typed text, sticky row modifiers, all through one
  `InputTranslator`; `releaseAll` on `willResignActive` and on teardown), `FramebufferZoom.swift` (pure zoom
  around the pinch, pan and edge-follow on `FramebufferGeometry.zoom`, 1 by default, so the Mac is
  unchanged) and RFBKit `HIDKeyboard` (HID usage → the Mac key code `InputTranslator` takes). The software
  keyboard stays down until the toolbar's Keyboard button (an empty `inputView` keeps the hardware
  keyboard); the remote screen keeps its size under it. `MobileScreenSessionView` = the Mac's connecting
  overlay, banners and public-address sheet, a Display and Touch menu (touch mode, scaling, reset zoom);
  Connect on a Mac, VNC or computer use machine opens it full screen (`OpenScreen`). Left for T10.5b: the
  explicit clipboard send/receive, the iPad pointer (`UIPointerInteraction`, pointer lock), the keys menu
  (F-keys, Ctrl-Alt-Del) and the tabletop layout of the screen session.
- As built (T10.5b clipboard, 2026-12-08): `ClipboardBridge.Mode.explicit` (iOS, through
  `AppComposition(clipboardMode:)` → `SessionManager` → `SessionModel`): the bridge never reads or writes a
  pasteboard; `offer` sends what the user pasted, `remoteText` (`SessionModel.remoteClipboardText`) keeps the
  latest server text, sanitized. The toolbar's Paste is SwiftUI's `PasteButton` (read on the tap only, no
  prompt), shown while Shared Clipboard is on; the Clipboard menu has the Shared Clipboard toggle and "Copy
  Remote Clipboard" (`DeviceClipboardWriting`: `UIPasteboard.general`, a stderr line in a demo mode). Sharing
  rules are the Mac's (machine default, off on a public address unless chosen).
- As built (T10.5b keys and postures, 2026-12-08): a Keys menu (`ScreenKeyChord`: F1–F12, navigation keys;
  Ctrl-Alt-Del on a PC, Force Quit / Previous App / Spotlight on a Mac; `TouchInputController.chord`). On the
  Duo, the screen session follows the terminal's postures with one `FramebufferUIView`: tabletop = the remote
  screen above the hinge, below it a panel (Disconnect, Display, Keys, Paste, Clipboard, Keyboard) or the
  keyboard with `inlineAccessoryBar` drawn on the keys (`usesInlineAccessory`); tent = the screen alone, the
  software keyboard down, no bars.
- As built (T10.5b iPad pointer, 2026-12-08): `UIApplicationSupportsIndirectInputEvents`; over the screen the
  system pointer is hidden (`UIPointerInteraction` → `.hidden()`) and the remote arrow follows it, absolute,
  in either touch mode (`UIHoverGestureRecognizer` → `TouchInputController.pointerMoved`); clicks are
  `.indirectPointer` touches (secondary button = right click, never counted as fingers), scrolling is a
  scroll-only `UIPanGestureRecognizer` (`allowedScrollTypesMask`, no touch types) under the pointer; the
  terminal's pan also takes scroll events. **Deviation: no pointer lock.** `prefersPointerLocked` is read
  from the scene's root view controller (or its `childViewControllerForPointerLock`), which in a SwiftUI
  `App` is the hosting controller and cannot be overridden; a lock would also need relative motion from
  GameController's `GCMouse`. The absolute pointer covers a remote desktop's use; a lock would come with a
  UIKit scene delegate, if ever needed.

### Terminal on iOS

- As built (T10.4a): the engine adapter `GhosttyTerminalSurface` is shared, and the row drawing already
  lived in the shared `TerminalRowLayout`, so no separate `TerminalRenderer` was needed. Each platform has
  its own `TerminalView` class (`NSView` on the Mac, `UIView` on iOS, same name) with one small interface.
- Hardware keys: text keys go back to the system (`insertText`), and so do Return, Tab and Backspace with
  no modifier (system key repeat); ⌃ chords, ⌥-as-Meta and named keys go to the encoder through
  `TerminalUIKeyTranslator` (HID usages, `VTKey.fromHIDUsage`), repeat while held, and always send their
  release. The view is a `UIKeyInput` (no marked text): composing input methods are a known limit.
- Input: `UIKeyInput` + `UITextInputTraits` (no autocorrect, no smart quotes, ASCII-capable), the
  accessory row (Esc, Tab, Ctrl sticky, arrows, `|`, `~`, `/`, `-`), hardware keyboard through
  `TerminalKeyTranslator` (made platform-neutral: it takes key + modifiers, not an `NSEvent`).
- Selection: long press, drag handles, edit menu Copy; paste on the edit menu (an explicit tap).
  As built (T10.4b): long press selects the word, dragging on extends, a tap clears; the edit menu has
  Copy and, while the keyboard is up, the system Paste; the accessory paste key is a `UIPasteControl`.
- Forwards: started as on the Mac; "Open" uses an in-app `SFSafariViewController` so the app stays in the
  foreground (Safari would suspend RemoteDeck and kill the listener).
- SFTP: upload through `UIDocumentPickerViewController` (security-scoped URLs), download into the app's
  temporary folder, then the export picker. As built (T10.4b): uploads are picked as copies (removed at the
  next pick); a download goes to a `RemoteDeck-export-` staging folder, `FileTransferPanels.downloadFinished(at:)`
  (a no-op on the Mac) presents the export picker, and the folder goes once it answers (or at the next
  download). "Import Key…" opens the file in place, so no copy of a private key is written.
- Keys: `sshKey.<id>` items are already synchronizable (iCloud Keychain): a machine created on the Mac
  with an imported key works on the phone without action. "Import Key…" uses the Files picker. Trusted
  host keys are per device (`UserDefaultsTrustedHostKeys`): the Host Key Sheet appears once on the phone.

### Lifecycle and network

- `scenePhase` `.background`: the `suspendForSleep` path of `SessionManager` (stop assistant, release
  input, close records, close sockets), inside a `beginBackgroundTask` grace; `.active`: `resumeAfterWake`
  (automatic reconnect, one attempt, `SessionResilience` rules, non-interactive Keychain reads). The last
  frame stays under the "Reconnecting…" overlay.
  Built (T10.6): `ForegroundLifecycle` (shared, platform-free) relays the app-level `scenePhase` as
  `PlatformLifecycle.willSleep` / `didWake`; `.inactive` changes nothing; the `UIApplication` background
  task (`ApplicationBackgroundTasks`) ends once `SessionManager.suspensionsFinished()` returns. The iOS
  wake grace is 1 s (5 s on the Mac); a missing path still makes the sessions wait for it.
  The dots' wake grace is 2 s on iOS (15 s on the Mac). A launch straight into the background
  (a push) suspends nothing. Known limit: a session whose window was closed just before the background
  is not in `suspensionsFinished()`; its own close teardown is not covered by the background task.
- Local Network privacy: on iOS **every** connection to a LAN address (not only Bonjour) needs the
  permission; a first Connect may wait on the prompt. Denied → the "blocked" state with a Settings link.
  `NSLocalNetworkUsageDescription` and `NSBonjourServices` in the iOS Info.plist.
  Built (T10.6b, also on the Mac, where macOS 15 applies the same privacy): RFBKit `LocalNetworkPrivacy`
  (shared with `TCPProbe`); `RFBConnection` keeps waiting while the path says `localNetworkDenied` (the
  prompt may be up; an "Allow" lets it go on) until the 10 s deadline, then `RFBError.localNetworkDenied`.
  SSH (NIOPosix sockets, no path): an unreachable or timed-out open runs one 1 s `TCPProbe` of the same
  address (`TerminalSessionModel.checkLocalNetwork`). Banner with "Open Settings" (iOS: the app's page in
  Settings; Mac: Privacy & Security, whose Local Network pane has no documented URL anchor) and Retry; an
  automatic attempt keeps it. Not covered: the Machine Editor's SSH Test still says "Unreachable".
- Reachability: status dots only while foreground (`ReachabilityMonitor` started on `.active`, stopped on
  `.background`), no notifications. Built (T10.6): started once, at the first `.active` after onboarding
  (`AppComposition.startsReachabilityInForeground`), then paused and resumed by the same sleep / wake
  notifications.

### Foldable layout (Duo)

- As built for the terminal (2026-12-08, from Tether): `FoldPosture.posture(hinge:regularWidth:screen:)` → `.tabletop`
  or `.normal`; `TabletopGeometry` puts the key row 80 pt below the hinge (the keyboard frame iOS declares starts
  above the hinge but is transparent down to the keys, so an input accessory would sit in the fold).
  Tent (2026-12-08, from Tether): the outer display (compact) in landscape with the hinge `closed` between 20° and
  110° (held to 12°–125° once in it) → `.tent`: the session alone, to watch (keyboard down, navigation and status
  bars hidden); `SettledPosture` applies every change at once except entering the tent, which waits 500 ms so
  unfolding does not flash it. Measured on the Duo with the Debug `PostureProbe`: tent `closed` at 51.9°, 678×466.
- `FoldPosture` (pure, shared, tested): `posture(status:angle:size:)` → `.folded` (outer screen),
  `.flat` (unfolded), `.tabletop` (partially open, angle in a range, landscape hinge) and `.unknown`.
- `HingeObserver`: a thin `UIHingeInteraction` adapter (`@available(iOS 27.1, *)`), publishing the
  posture to SwiftUI; on other devices posture comes from the size class only.
- Layout: the library is a `NavigationSplitView` (a stack on a compact width, sidebar + detail on a regular
  width); a session opens full screen (`fullScreenCover`) at every width; tabletop → session above the hinge,
  input surface (accessory keys for a screen session, keys for a terminal) below.
  **Changed 2026-12-08 (T10.7, my call):** the session is not put in the split view's detail column when the
  Duo is unfolded. The remote screen or terminal needs the whole display, the cover stays presented across a
  fold or unfold (the same view is re-laid out, nothing reconnects), and tabletop and tent already hide every
  bar from a full-screen session. Several sessions side by side are the iPad's (T10.8: one session per scene).
- iPad (T10.8): Connect starts the session, then `openWindow(id: "session", value: machineID)`;
  `MobileSessionWindow` shows only a session already in `SessionManager` (a restored window finds none and
  closes); Disconnect, the window's close control or ⌘W end it. Each window gets the `ModelContainer` itself.
  Windows are iPad-only (`MobileSessionWindow.opensWindows`: `supportsMultipleWindows` and the `.pad`
  idiom): the iPhone Duo reports `supportsMultipleWindows` too (iOS 27, seen on the device, T10.9), and a
  session scene iOS restores there shows the library (`SessionSceneRoot`).
- Forms on iOS (T10.9): a text field sits in a `LabeledContent` row (`formRowLabel`), so its label stays
  once the field is filled; the local device is "this device" on iOS (`AppSettings` swaps the Mac's
  wording), the remote Mac keeps its name. Half-height sheets over a session are opaque (glass was
  unreadable over a black remote screen).
- Sessions live in `SessionManager`, never in a view: a fold/unfold only re-lays out the same
  `FramebufferUIView` / `TerminalUIView` (the terminal resizes its grid: one `resize` to the shell).

### Signing, identifiers, distribution

- Same App ID family as the Mac **(my call)**: `fr.vincentlauriat.remotedeck` (Release) and `….dev`
  (Debug), already UNIVERSAL with iCloud and push (App Store Connect API, 2026-12-07), the **same** iCloud
  container `iCloud.fr.vincentlauriat.remotedeck` and the same keychain group
  `$(AppIdentifierPrefix)fr.vincentlauriat.remotedeck`: the library and the synchronizable passwords and
  keys are shared with the Macs. Never let automatic signing create another App ID or container.
- Entitlements (iOS): iCloud (CloudKit, that container), keychain access group, `aps-environment`
  (CloudKit push), no `network.*` (not a sandbox entitlement on iOS).
- `PrivacyInfo.xcprivacy` (required-reason APIs: UserDefaults, file timestamps, system boot time if used),
  `ITSAppUsesNonExemptEncryption` declared (SSH and TLS are standard encryption; the answer and any export
  documentation are Vincent's to confirm in App Store Connect).
- `Scripts/release-ios.sh`: `xcodebuild archive` (Release, generic iOS), export with an App Store Connect
  method, upload (`xcrun altool --upload-app` or `-exportArchive` with `destination upload`), using the
  App Store Connect API key the Mac pipeline already uses. Internal TestFlight needs no review.
  Built (T10.10): `ITSAppUsesNonExemptEncryption` = NO (Vincent, 2026-12-12; to revisit for the App
  Store listing). The export signs manually with an IOS_APP_STORE profile that `Scripts/asc_profile.py`
  reuses through the API: the script cannot reach the Xcode account, the API key (Developer role) is
  refused cloud-managed certificates and profile creation (403), so the profile is made once on
  developer.apple.com. `release-ios.sh` refuses to upload unless the .ipa has the bundle id, version,
  build, the encryption key, production push and iCloud, no `get-task-allow` and an App Store profile.

## Testing

- Packages: `xcodebuild test -scheme <Pkg> -destination 'platform=iOS Simulator,name=iPhone Duo'` for
  RFBKit, SSHKit, ClaudeKit, RemoteDeckCore, GhosttyVT in addition to `swift test` on macOS.
- Shared models: the existing macOS hosted suites unchanged; the platform-free suites (Library, Session,
  Terminal, Discovery, Sync, Resilience, Localization) also compiled into `RemoteDeckMobileTests`.
- iOS-only: `FoldPostureTests` (pure), `TouchInputControllerTests` (gesture → RFB events, no stuck
  buttons), `AccessoryKeysTests`, `TerminalUIKeyTests`, lifecycle tests (`.background` → clean close,
  `.active` → one reconnect) with the fakes already used on macOS.
- Demo: `-LibraryDemo list | editor | session | ssh | discovery | public` on iOS (same fake connections,
  no network), screenshots with `xcrun simctl io booted screenshot`; rendering tests for the terminal and
  the framebuffer view.
- Live (Vincent, on the Duo): SSH to the Raspberry Pi, ARD to a Mac, VNC to the Anthropic container,
  fold/unfold/tabletop with a live session, Local Network prompt, background → foreground reconnect.

## Risks

- **Hinge in the simulator**: if the iPhone Duo simulator cannot drive the hinge, the tabletop posture is
  verified only on the device (T10.11); the pure mapping is unit-tested either way.
- **Shared-source sprawl**: `#if os(...)` must stay at the edges (adapters), never inside model logic;
  review checks it.
- **Keychain behaviour across platforms**: synchronizable items written by the Mac's data-protection
  keychain must read on iOS with the same service/account/group; verified live early (T10.3).
- **App Review (later)**: a remote-desktop app needs a reachable demo server for the reviewer and a clear
  privacy policy; tracked in T10.12.
