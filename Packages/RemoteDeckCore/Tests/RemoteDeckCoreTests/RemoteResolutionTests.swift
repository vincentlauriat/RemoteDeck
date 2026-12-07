import Foundation
import Testing
@testable import RemoteDeckCore

/// The real `displayplacer list` of minim6 (2026-12-07): LG 49" at 5120×1440, 32:9, asleep.
func minim6List() throws -> String {
    let url = try #require(Bundle.module.url(forResource: "displayplacer-minim6", withExtension: "txt",
                                             subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// The same list as it reads once the display woke: `Enabled: true`.
func minim6AwakeList() throws -> String {
    try minim6List().replacingOccurrences(of: "Enabled: false", with: "Enabled: true")
}

struct DisplayPlacerListParserTests {
    @Test func parsesTheMinim6Fixture() throws {
        let screens = DisplayPlacerList.parse(try minim6List())
        #expect(screens.count == 1)
        let main = try #require(DisplayPlacerList.mainScreen(try minim6List()))
        #expect(main.persistentID == "B72ACBFC-539A-4DE8-882B-F78E90E27160")
        #expect(main.isMain)
        #expect(main.isEnabled == false)
        #expect(main.current == DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8, scaling: false))
        #expect(main.modes.count == 92)
        #expect(main.modes.first == DisplayMode(width: 800, height: 600, hz: 60, colorDepth: 8, scaling: false))
        #expect(main.modes[1] == DisplayMode(width: 800, height: 600, hz: 60, colorDepth: 8, scaling: true))
        #expect(main.modes.last == DisplayMode(width: 3840, height: 1080, hz: 60, colorDepth: 8, scaling: false))
    }

    @Test func awakeListIsEnabled() throws {
        #expect(DisplayPlacerList.mainScreen(try minim6AwakeList())?.isEnabled == true)
    }

    @Test func headerGivesTheCurrentModeWithoutAMarker() throws {
        let text = try minim6List().replacingOccurrences(of: " <-- current mode", with: "")
        let main = try #require(DisplayPlacerList.mainScreen(text))
        #expect(main.current == DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8, scaling: false))
    }

    @Test func twoDisplaysOnlyOneMain() {
        let text = """
        Persistent screen id: 11111111-2222-3333-4444-555555555555
        Contextual screen id: 1
        Type: MacBook built in screen
        Resolution: 1512x982
        Hertz: 120
        Color Depth: 8
        Scaling: on
        Origin: (0,0) - main display
        Rotation: 0
        Enabled: true
        Resolutions for rotation 0:
          mode 0: res:1512x982 hz:120 color_depth:8 scaling:on <-- current mode
          mode 1: res:1024x665 hz:120 color_depth:8 scaling:on
        Resolutions for rotation 90:
          mode 0: res:982x1512 hz:120 color_depth:8 scaling:on

        Persistent screen id: AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        Contextual screen id: 2
        Type: 27 inch external screen
        Resolution: 2560x1440
        Hertz: 60
        Color Depth: 8
        Scaling: off
        Origin: (1512,0)
        Rotation: 0
        Enabled: true
        Resolutions for rotation 0:
          mode 0: res:2560x1440 hz:60 color_depth:8 <-- current mode

        Execute the command below to set your screens to the current arrangement.

        displayplacer "id:11111111-2222-3333-4444-555555555555 res:1512x982 hz:120 color_depth:8 enabled:true scaling:on origin:(0,0) degree:0" "id:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE res:2560x1440 hz:60 color_depth:8 enabled:true scaling:off origin:(1512,0) degree:0"
        """
        let screens = DisplayPlacerList.parse(text)
        #expect(screens.count == 2)
        #expect(screens.map(\.isMain) == [true, false])
        let main = DisplayPlacerList.mainScreen(text)
        #expect(main?.persistentID == "11111111-2222-3333-4444-555555555555")
        #expect(main?.current == DisplayMode(width: 1512, height: 982, hz: 120, colorDepth: 8, scaling: true))
        // Only rotation 0's modes.
        #expect(main?.modes.count == 2)
        #expect(screens[1].current?.width == 2560)
        // Looked up by id, main display or not.
        #expect(DisplayPlacerList.screen(text, persistentID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")?.current?.width == 2560)
        #expect(DisplayPlacerList.screen(text, persistentID: "11111111-2222-3333-4444-555555555555")?.isMain == true)
        #expect(DisplayPlacerList.screen(text, persistentID: "B72ACBFC-539A-4DE8-882B-F78E90E27160") == nil)
    }

    @Test func garbageAndTransientStatesGiveNoMainScreen() {
        #expect(DisplayPlacerList.parse("").isEmpty)
        #expect(DisplayPlacerList.mainScreen("Unable to find screen B72ACBFC-539A-4DE8-882B-F78E90E27160") == nil)
        #expect(DisplayPlacerList.mainScreen("zsh: command not found: displayplacer\n") == nil)
        let noOrigin = "Persistent screen id: B72ACBFC-539A-4DE8-882B-F78E90E27160\nResolution: banana\n  mode 0: res:x hz:60\n"
        #expect(DisplayPlacerList.mainScreen(noOrigin) == nil)
        let screen = DisplayPlacerList.parse(noOrigin).first
        #expect(screen?.current == nil)
        #expect(screen?.modes.isEmpty == true)
    }

    @Test func invalidScreenIDIsDropped() {
        let text = "Persistent screen id: b72acbfc-539a-4de8-882b-f78e90e27160'; rm -rf ~\nOrigin: (0,0) - main display\n"
        let main = DisplayPlacerList.mainScreen(text)
        #expect(main != nil)
        #expect(main?.persistentID == nil)
    }
}

struct RemoteResolutionTests {
    private func choose(_ viewport: ClientViewport) throws -> DisplayMode? {
        let main = try #require(DisplayPlacerList.mainScreen(try minim6List()))
        return RemoteResolution.choose(modes: main.modes, current: try #require(main.current), viewport: viewport)
    }

    /// The design's worked examples on minim6.
    @Test func macBookViewportGets1280x800() throws {
        #expect(try choose(ClientViewport(width: 1512, height: 945, backingScale: 2))
                == DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8, scaling: false))
    }

    @Test func sixteenHundredViewportGets1600x900() throws {
        #expect(try choose(ClientViewport(width: 1600, height: 1000, backingScale: 2))
                == DisplayMode(width: 1600, height: 900, hz: 60, colorDepth: 8, scaling: false))
    }

    @Test func aWideViewportKeepsTheCurrentMode() throws {
        #expect(try choose(ClientViewport(width: 6000, height: 2000)) == nil)
    }

    @Test func sameSizeTiePrefersScalingOnRetinaAndOffOtherwise() {
        let current = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8)
        let off = DisplayMode(width: 1920, height: 1080, hz: 60, colorDepth: 8, scaling: false)
        let on = DisplayMode(width: 1920, height: 1080, hz: 60, colorDepth: 8, scaling: true)
        let modes = [off, on, current]
        #expect(RemoteResolution.choose(modes: modes, current: current,
                                        viewport: ClientViewport(width: 2000, height: 1200, backingScale: 2)) == on)
        #expect(RemoteResolution.choose(modes: modes, current: current,
                                        viewport: ClientViewport(width: 2000, height: 1200, backingScale: 1)) == off)
    }

    @Test func sameAreaTiePrefersTheClosestAspectRatio() {
        let current = DisplayMode(width: 5000, height: 5000, hz: 60)
        let wide = DisplayMode(width: 1600, height: 900, hz: 60)    // 1.44 M, 16:9
        let square = DisplayMode(width: 1200, height: 1200, hz: 60) // 1.44 M, 1:1
        let modes = [wide, square, current]
        #expect(RemoteResolution.choose(modes: modes, current: current,
                                        viewport: ClientViewport(width: 1600, height: 1600)) == square)
        #expect(RemoteResolution.choose(modes: modes, current: current,
                                        viewport: ClientViewport(width: 1700, height: 1000)) == wide)
    }

    @Test func refreshRateFollowsTheCurrentModeThenSixty() {
        let current = DisplayMode(width: 3000, height: 2000, hz: 30)
        let at60 = DisplayMode(width: 1280, height: 800, hz: 60)
        let at30 = DisplayMode(width: 1024, height: 768, hz: 30)
        #expect(RemoteResolution.choose(modes: [at60, at30, current], current: current,
                                        viewport: ClientViewport(width: 1500, height: 900)) == at30)
        // No mode at the current rate: 60 Hz.
        let at144 = DisplayMode(width: 3000, height: 2000, hz: 144)
        #expect(RemoteResolution.choose(modes: [at60, at30], current: at144,
                                        viewport: ClientViewport(width: 1500, height: 900)) == at60)
    }

    @Test func nothingFitsPicksTheSmallestDownscale() {
        let current = DisplayMode(width: 5120, height: 1440, hz: 60)
        let a = DisplayMode(width: 1600, height: 1200, hz: 60)   // max(1600/800, 1200/500) = 2.4
        let b = DisplayMode(width: 1280, height: 800, hz: 60)    // max(1.6, 1.6) = 1.6
        #expect(RemoteResolution.choose(modes: [a, b, current], current: current,
                                        viewport: ClientViewport(width: 800, height: 500)) == b)
    }

    @Test func currentModeAsThePickChangesNothing() {
        let current = DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8)
        let smaller = DisplayMode(width: 1024, height: 768, hz: 60, colorDepth: 8)
        #expect(RemoteResolution.choose(modes: [smaller, current], current: current,
                                        viewport: ClientViewport(width: 1512, height: 945)) == nil)
        #expect(RemoteResolution.best(modes: [smaller, current], current: current,
                                      viewport: ClientViewport(width: 1512, height: 945)) == current)
    }

    @Test func noModesOrEmptyViewportChangesNothing() {
        let current = DisplayMode(width: 1280, height: 800, hz: 60)
        #expect(RemoteResolution.choose(modes: [], current: current, viewport: ClientViewport(width: 100, height: 100)) == nil)
        #expect(RemoteResolution.choose(modes: [current], current: current, viewport: ClientViewport(width: 0, height: 0)) == nil)
    }

    @Test func modeCodableRoundTrip() throws {
        let mode = DisplayMode(width: 5120, height: 1440, hz: 60, colorDepth: 8, scaling: false)
        let data = try JSONEncoder().encode(mode)
        #expect(try JSONDecoder().decode(DisplayMode.self, from: data) == mode)
        #expect(mode.sizeText == "5120×1440")
    }
}

struct DisplayPlacerScriptTests {
    private let id = "B72ACBFC-539A-4DE8-882B-F78E90E27160"

    @Test func applyQuotesTheWholeArgument() throws {
        let mode = DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8, scaling: false)
        let script = try #require(DisplayPlacerScript.apply(screenID: id, mode: mode))
        #expect(script.contains(#""$dp" 'id:B72ACBFC-539A-4DE8-882B-F78E90E27160 res:1280x800 hz:60 color_depth:8 scaling:off'"#))
        #expect(script.hasSuffix("exit $s"))
        // Woken first, as the probe.
        #expect(script.contains("caffeinate -u -t 30"))
    }

    @Test func applyWithoutDepthOrRate() throws {
        let mode = DisplayMode(width: 1920, height: 1080, scaling: true)
        let script = try #require(DisplayPlacerScript.apply(screenID: id, mode: mode))
        #expect(script.contains("'id:\(id) res:1920x1080 scaling:on'"))
    }

    @Test func invalidScreenIDsBuildNoCommand() {
        let mode = DisplayMode(width: 1280, height: 800)
        for bad in ["", "b72acbfc-539a-4de8-882b-f78e90e27160", "B72ACBFC-539A-4DE8-882B-F78E90E2716'",
                    "B72ACBFC-539A-4DE8-882B-F78E90E27160 ", "$(reboot)", String(repeating: "A", count: 37)] {
            #expect(DisplayPlacerScript.apply(screenID: bad, mode: mode) == nil, "\(bad)")
        }
    }

    @Test func probeFindsWakesAndLists() {
        let probe = DisplayPlacerScript.probe
        #expect(probe.hasPrefix("dp=; for c in /opt/homebrew/bin/displayplacer /usr/local/bin/displayplacer;"))
        #expect(probe.contains("command -v displayplacer) || exit 127"))
        // Detached from the channel, or sshd would keep it open 30 s.
        #expect(probe.contains("caffeinate -u -t 30 </dev/null >/dev/null 2>&1 &"))
        #expect(probe.contains(#"-ge 20 ]"#))
        #expect(probe.contains("sleep 0.5"))
        #expect(probe.hasSuffix(#"printf '%s\n' "$out""#))
        #expect(!probe.contains("displayplacer \""))   // changes nothing
    }

    /// The command line reaches `/bin/sh` byte for byte whatever the login shell: run here through
    /// zsh, bash and tcsh (a non-POSIX shell), with `/bin/sh -c` swapped for `printf %s`, it prints
    /// the script unchanged. Quotes, `$`, `;` and `$( )` in the script are never seen by the login shell.
    @Test func posixCommandDeliversTheScriptUnchangedToEveryLoginShell() throws {
        let mode = DisplayMode(width: 1280, height: 800, hz: 60, colorDepth: 8)
        let scripts = [DisplayPlacerScript.probe, try #require(DisplayPlacerScript.apply(screenID: id, mode: mode)),
                       #"printf '%s\n' "a'b" 'c"d' '$HOME' "x;y" '$(echo pwned)' 'a\nb'"#]
        for script in scripts {
            let command = try #require(DisplayPlacerScript.posixCommand(script))
            #expect(command.hasPrefix("/bin/sh -c '"))
            #expect(command.hasSuffix("'"))
            let echoed = command.replacingOccurrences(of: "/bin/sh -c ", with: "printf %s ")
            for shell in ["/bin/zsh", "/bin/bash", "/bin/csh"] {
                #expect(try run(shell, ["-c", echoed]) == script, "\(shell)")
            }
        }
    }

    /// And `/bin/sh` runs it: the quoting test script prints its arguments literally.
    @Test func posixCommandRunsTheScript() throws {
        let script = #"printf '%s\n' "a'b" '$(echo pwned)'"#
        for shell in ["/bin/zsh", "/bin/csh"] {
            #expect(try run(shell, ["-c", try #require(DisplayPlacerScript.posixCommand(script))]) == "a'b\n$(echo pwned)\n")
        }
    }

    /// tcsh expands `!` even between single quotes, and no csh carries a newline in one: refused.
    @Test func posixCommandRefusesWhatACShellWouldMangle() {
        #expect(DisplayPlacerScript.posixCommand("echo a!b") == nil)
        #expect(DisplayPlacerScript.posixCommand("echo a\necho b") == nil)
        // fish reads `\\` and `\'` between single quotes as escapes.
        for script in [#"echo '\\'"#, #"echo \'a'"#, #"echo a\"#] {
            #expect(DisplayPlacerScript.posixCommand(script) == nil, "\(script)")
        }
        // A lone `\n` (printf's) is literal in every shell.
        #expect(DisplayPlacerScript.posixCommand(#"printf '%s\n' x"#) != nil)
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/nonexistent"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The wake loop's awk test, run here on the fixtures: true only once the main display is enabled.
    @Test func wakeTestMatchesOnlyAnEnabledMainDisplay() throws {
        func awake(_ list: String) throws -> Bool {
            let program = "/^Persistent screen id:/{m=0} /^Origin:.*main display/{m=1} m && /^Enabled: true/{f=1} END{exit 1-f}"
            #expect(DisplayPlacerScript.wake.contains("awk '\(program)'"))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
            process.arguments = [program]
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            input.fileHandleForWriting.write(Data(list.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        #expect(try awake(try minim6AwakeList()))
        #expect(try !awake(try minim6List()))
        #expect(try !awake("Unable to find screen B72ACBFC-539A-4DE8-882B-F78E90E27160\n"))
    }
}
