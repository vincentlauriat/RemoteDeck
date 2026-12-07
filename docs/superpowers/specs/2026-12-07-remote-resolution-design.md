# Adapt the remote Mac's resolution to the client — design

Date: 2026-12-07. Status: design, being implemented (Step 11). Asked by Vincent: working on minim6 (Mac
mini M6) from a "normal" Mac or the iPhone Duo is close to impossible, its screen is too large. He chose
"l'option d'adaptation": RemoteDeck switches the remote Mac's display mode for the session and puts it
back afterwards. Every other choice below is marked **(my call)**.

## The problem, measured

minim6 drives an LG HDR DQHD 49" at **5120×1440, 32:9**, no HiDPI (`displayplacer list`, 2026-12-07,
fixture `Packages/RemoteDeckCore/Tests/RemoteDeckCoreTests/Fixtures/displayplacer-minim6.txt`). In "Fit to
window" on a 1512×945-point MacBook window the desktop becomes a 1512×425 strip: text about 30 % of its
size. "Actual size" means scrolling a desktop three times wider than the window. The aspect ratio is the
problem as much as the pixel count, so the mode is chosen for the client's **shape**, not only its size.

Apple's Screen Sharing server cannot be asked to resize over RFB (no SetDesktopSize), so the change is
made on the remote Mac itself, over SSH, with `displayplacer` (already installed on minim6).

## Spike (2026-12-07, on minim6, macOS 27.3, displayplacer 1.4.0)

| Check | Result |
|---|---|
| Non-interactive SSH `PATH` | Homebrew is **not** in it: call `/opt/homebrew/bin/displayplacer` (or `/usr/local/bin/…`) by path |
| SSH session domain | `launchctl managername` = `Background`; display changes still work from it |
| Display asleep (`displaysleep 10`) | `displayplacer list` shows `Enabled: false`; any change fails with "Error altering enabled/disabled config" |
| Wake with `caffeinate -u -t 1`, change after 3 s | The display is still coming back: the list shows a transient state ("Unable to find screen <id>"), the change is skipped |
| `caffeinate -u -t 45 &`, wait until `Enabled: true`, then change | `res:1920x1080 hz:60 scaling:on` applied (exit 0), restore `res:5120x1440 hz:60 color_depth:8 scaling:off` applied (exit 0) |
| `displayplacer list`'s "set the current arrangement" line | Contains `enabled:false` while the display sleeps: **never** replay it, restore from the parsed mode fields |

Not checked (not needed by this design): whether Apple's server sends a DesktopSize when the mode changes
during an RFB session. The switch happens **before** the RFB connection opens and the restore **after**
it closes **(my call)**, which works either way. RFBKit already handles DesktopSize if it comes.

## Goals

1. A per-machine option, Mac (ARD) machines only: **Adapt the remote resolution**, with the SSH machine of
   the Library used to reach it (its host, user, password or key, trusted host keys).
2. On a user-started connection: over SSH, wake the remote display, read its modes, pick the mode that
   best fits the client's viewport, apply it, then open the RFB session as today.
3. On window close: restore the original mode over SSH. On ⌘Q: the same, with termination delayed at
   most 5 s. If RemoteDeck dies first: the next connect of that machine keeps the original it already
   holds, and the app retries pending restores at launch.
4. The adaptation never blocks the screen session: any failure connects anyway at the current
   resolution and says why in the session window.
5. The choice of mode and the parsing are pure code in RemoteDeckCore, so the iOS app (Step 10) reuses
   them with its own viewport.

## Non-goals (v1)

- A virtual display (`CGVirtualDisplay`, BetterDisplay): needs a helper installed and running on the
  remote Mac, and Apple's server's choice of display is not documented **(my call)**.
- Installing `displayplacer`: RemoteDeck reports "displayplacer not found" with the Homebrew command.
- Re-adapting when the client window is resized during the session (the toolbar's "Adapt again" can come
  later once DesktopSize on Apple's server is checked).
- Remote Macs with several displays: only the **main** display (`Origin: (0,0) - main display`) changes.
- Remote Macs at the login window with no user session: `displayplacer` fails, the session connects
  unchanged.
- Asking for new SSH credentials on the Mac machine: the option points to an SSH machine of the Library
  **(my call)**; a missing or untrusted host key fails with "open the SSH machine once to trust its key".

## Mode choice (pure, `RemoteResolution`, RemoteDeckCore)

Input: the parsed modes of the main display, its current mode, and the client viewport in points
(`width`, `height`) with its backing scale.

1. Candidates: modes of the main display with the current refresh rate if it exists among them (else
   60 Hz, else any), colour depth ignored when absent. A mode's **logical size** is its `res:` (for
   `scaling:on` that is the "looks like" size; the RFB framebuffer is then twice as large).
2. Keep the modes whose logical size fits in the viewport (`w ≤ W`, `h ≤ H`).
3. Among them pick the largest logical area; ties: closest aspect ratio to the viewport, then
   `scaling:on` if the client's backing scale is ≥ 2 (sharper) else `scaling:off` (half the bytes),
   then the higher refresh rate.
4. If none fits, pick the mode with the smallest downscale factor `max(w/W, h/H)`, same ties.
5. If the pick is the current mode, nothing is changed (and nothing will be restored).

On minim6: a 1512×945 MacBook viewport → 1280×800 (16:10, `scaling:off`); a 1600×1000 one → 1600×900;
the iPhone Duo unfolded (Step 10) gets the same treatment from its scene size.

**Viewport (my call):** the visible frame of the screen the session window is on, minus the session
toolbar (52 pt): the size the window has when zoomed, which is how a remote desktop is used.

## Remote commands (`DisplayPlacerScript`, RemoteDeckCore, pure string building)

One SSH `exec` per step, POSIX `sh`, every value quoted, nothing interpolated from the server's output
except the parsed, validated numbers and the persistent id (`[0-9A-F-]{36}` checked):

- `probe`: find `displayplacer` in `/opt/homebrew/bin`, `/usr/local/bin`, then `command -v`; exit 127 if
  absent. Run `caffeinate -u -t 30 &` (wakes the display and keeps it awake during the switch), then
  list every 0.5 s until the main display shows `Enabled: true`, at most 10 s; print the last list.
- `apply`: `displayplacer "id:<id> res:<w>x<h> hz:<hz> [color_depth:<d>] scaling:<on|off>"`, then list
  again; success = the main display's current mode is the one asked.
- `restore`: the same `apply` with the original mode, preceded by the same wake.

## Where it runs (app)

- `RemoteDisplayAdjusting` (protocol): `adapt(machine:viewport:) async -> AdaptOutcome` and
  `restore(machineID:) async -> RestoreOutcome`. `SSHRemoteDisplayAdjuster` in the app (SSHKit `exec`,
  credentials from `SSHCredentialResolver.resolveOffMain` with no interaction, host key checked against
  `TrustedHostKeys` without a sheet: unknown → failure), `FakeRemoteDisplayAdjuster` in tests and every
  `-LibraryDemo` mode (a new `-LibraryDemo resolution` shows the notice and the toolbar badge).
- `RemoteResolutionLedger` (UserDefaults, per Mac, never synced): `remoteResolutionOriginal.<Machine.id>`
  = the original mode (JSON) + the display id. **Written before the apply**, kept if already present (an
  automatic reconnect or a crash never takes the lowered mode as the original), deleted only after a
  restore that succeeded or found the display already in the original mode.
- `SessionModel.startAttempt`: when the machine adapts and the attempt is **not** automatic, and this
  window has not adapted yet, the task awaits `adapt` (budget 20 s, the "Connecting" overlay says
  "Adapting the resolution…") before `connection.connect`. Automatic reconnects skip it (the mode is
  already set). A failure sets `resolutionNotice` (a non-blocking line under the toolbar) and connects.
- `SessionModel.completeClose`: after `tearDown`, if this window adapted, `restore` (detached from the
  window, so closing is instant; the ledger keeps the job if it fails).
- `SessionManager`: on launch (not under XCTest or demo modes), `restore` every machine left in the ledger
  with no open session, non-interactive, once. On ⌘Q (`applicationShouldTerminate`): if a restore is due,
  `.terminateLater`, run the restores in parallel, reply after they end or after 5 s.
- Toolbar: a badge "1280×800" (help: "Remote resolution adapted, restored when this window closes"),
  menu item "Restore Resolution Now" (restores, keeps the session; the framebuffer follows if the
  server sends DesktopSize, else the next reconnect does).

## Machine Editor and data

- Schema **V4** (additive, CloudKit-safe, `SyncSchemaTests` updated): `Machine.adaptsRemoteResolution:
  Bool = false`, `Machine.resolutionSSHMachineID: UUID? = nil`. V3 frozen.
- Machine Editor, Mac (ARD) kind only, section "Remote resolution": toggle "Adapt to this window", picker
  of SSH machines (the one whose host matches is preselected), help line "Needs displayplacer on the
  remote Mac (brew install displayplacer)". Validation: toggle on → an SSH machine is required
  (`MachineValidator.Issue.resolutionSSHMachineMissing`). "Test" adds a probe of the SSH machine (lists
  the modes, changes nothing): "displayplacer found, display 5120×1440".
- Deleting the SSH machine leaves the id dangling: the session reports "SSH machine not found" and
  connects.

## SSHKit: `exec`

`SSHConnection.execute(_ command: String, timeout: Duration) async throws(SSHError) -> SSHExecResult`
(`stdout: Data`, `stderr: Data`, `exitStatus: Int32?`), one session channel with an `exec` request, no
pty, output capped at 1 MiB per stream. Tests on `TestSSHServer` (its `ExecRequest` handler returns a
scripted output and exit status).

## Errors shown (non-blocking notice)

| Cause | Notice |
|---|---|
| SSH machine missing / deleted | "Resolution not adapted: the SSH machine is missing" |
| SSH connect / auth / timeout | "Resolution not adapted: SSH to <name> failed (<reason>)" |
| Host key unknown or changed | "Resolution not adapted: open <name> once to trust its host key" |
| Exit 127 | "Resolution not adapted: displayplacer is not installed on <host> (brew install displayplacer)" |
| Display stays asleep / no user session | "Resolution not adapted: the remote display did not wake" |
| Apply did not take | "Resolution not adapted: the remote Mac refused <mode>" |
| Restore failed at close | A notification-free log line; retried at next launch or next connect |

## Tests

- RemoteDeckCore: `DisplayPlacerListParserTests` (the minim6 fixture, an asleep list, a two-display list,
  garbage), `RemoteResolutionTests` (the table above, ties, nothing fits, current = pick),
  `DisplayPlacerScriptTests` (quoting, id validation), schema V4 migration + `SyncSchemaTests`.
- SSHKit: `SSHExecTests` (stdout/stderr/exit status, cap, timeout).
- App (hosted): `RemoteResolutionSessionTests` with `FakeRemoteDisplayAdjuster` (adapt before connect,
  skipped on automatic reconnect, failure connects with the notice, restore after close, ledger kept on
  failure, original never overwritten), `MachineEditorResolutionTests`, `RemoteResolutionLedgerTests`.
- Live (Vincent, T11.4): minim6 from the MacBook and, later, from the iPhone Duo.

## Review changes (2026-12-07, after the code review)

- Ledger entry = original mode, screen id, SSH machine id, SSH host and port, and a failure count. Jobs are serialized per remote Mac (SSH host lowercased + port); the "already recorded" check is per physical display (`host:port/screenID`): a second Library entry for the same Mac reuses the first entry's original, and on close the **last** session holding the display restores. "Restore Resolution Now", the launch retry and ⌘Q restore unconditionally.
- Adapt and restore are verified on the display they changed (`persistentID`), not on the main display.
- A restore is abandoned (entry dropped, `RestoreOutcome.abandoned`) when the display is gone, when its original mode is no longer offered, or after 5 failed attempts.
- The 20 s budget starts when the job starts (not while it waits behind the same Mac's previous job); cancellation (sleep, close) is not a timeout; a late result still updates the open session (badge, notice).
- Every script runs as `/bin/sh -c '<script>'` (single quotes escaped), so a non-POSIX login shell works; scripts never contain `!` (tcsh history expansion) or a newline. Command timeout 25 s.
- `SessionRecord.connectMillis` excludes the adaptation time.

### Re-review changes (2026-12-07)

- The physical display is matched on its persistent screen id alone (a UUID), so two Library entries reaching the same Mac by different host names share one original. Jobs stay serialized per SSH endpoint. This supersedes `host:port/screenID` above.
- Each session window holds the display with its own token (`ResolutionHold`), taken when its adaptation succeeds. At close, its release is queued in `beginClose`, before a window reopened at once can queue its adapt. The release gives back only that window's token. If another window of the same machine, or another entry for the same display, still holds the display, the release does not restore it. The restore no longer waits for the RFB teardown.
- A display that is missing from the list is `.failed(.displayMissing)` and kept, because it may come back still lowered. An original no longer offered abandons the entry only if the screen lists modes.
- Only lasting failures count toward dropping an entry: SSH machine missing, `displayplacer` not installed, host key not trusted, credentials unavailable or authentication failed, refused, display missing. Unreachable, timeouts, closed connections and a display that did not wake never count. An entry is dropped once it has 5 counted failures **and** the first one is at least 7 days old.
- Scripts also never contain `\\`, `\'` or a trailing `\` (fish reads escapes between single quotes).
