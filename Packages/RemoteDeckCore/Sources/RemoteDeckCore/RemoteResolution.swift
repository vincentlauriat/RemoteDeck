import Foundation

// Adapting a remote Mac's display mode to the client (design: docs/superpowers/specs/
// 2026-12-07-remote-resolution-design.md). Pure: parsing `displayplacer list`, choosing a mode and
// building the remote commands. The app runs the commands over SSH; the iOS app reuses all of it with
// its own viewport.

/// One display mode as `displayplacer` names it: `res:<w>x<h> hz:<hz> color_depth:<d> scaling:<on|off>`.
/// For `scaling:on` (HiDPI) the size is the "looks like" size.
public struct DisplayMode: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var hz: Int?
    public var colorDepth: Int?
    public var scaling: Bool

    public init(width: Int, height: Int, hz: Int? = nil, colorDepth: Int? = nil, scaling: Bool = false) {
        self.width = width
        self.height = height
        self.hz = hz
        self.colorDepth = colorDepth
        self.scaling = scaling
    }

    /// `1280×800`, for the toolbar badge (no unit, no localization needed).
    public var sizeText: String { "\(width)×\(height)" }

    /// The same mode for `displayplacer` purposes: size, scaling and refresh rate. The colour depth is
    /// not compared: a list without it (or another depth) still shows the mode that was asked.
    public func matches(_ other: DisplayMode) -> Bool {
        width == other.width && height == other.height && scaling == other.scaling
            && (hz == nil || other.hz == nil || hz == other.hz)
    }

    /// The mode's fields as `displayplacer` takes them, in its own order. Every value is a number.
    public var displayPlacerFields: String {
        var fields = ["res:\(width)x\(height)"]
        if let hz { fields.append("hz:\(hz)") }
        if let colorDepth { fields.append("color_depth:\(colorDepth)") }
        fields.append("scaling:\(scaling ? "on" : "off")")
        return fields.joined(separator: " ")
    }
}

/// One screen of `displayplacer list`.
public struct DisplayPlacerScreen: Equatable, Sendable {
    /// `Persistent screen id`, a UUID in upper case; nil when the list did not give one.
    public var persistentID: String?
    /// `Origin: (0,0) - main display`.
    public var isMain: Bool
    /// `Enabled:`; false while the display sleeps, nil when the line is missing.
    public var isEnabled: Bool?
    /// The mode marked `<-- current mode`, else the one the header fields describe.
    public var current: DisplayMode?
    /// Every mode of rotation 0, in list order (duplicates kept).
    public var modes: [DisplayMode]

    public init(persistentID: String? = nil, isMain: Bool = false, isEnabled: Bool? = nil,
                current: DisplayMode? = nil, modes: [DisplayMode] = []) {
        self.persistentID = persistentID
        self.isMain = isMain
        self.isEnabled = isEnabled
        self.current = current
        self.modes = modes
    }
}

/// Reads `displayplacer list` (displayplacer 1.4). Lines it does not know are skipped, so garbage or
/// a transient "Unable to find screen" gives no screen rather than a wrong one.
public enum DisplayPlacerList {
    /// Every screen of the list, in order.
    public static func parse(_ text: String) -> [DisplayPlacerScreen] {
        var screens: [DisplayPlacerScreen] = []
        var screen: DisplayPlacerScreen?
        // The header's own description of the current mode, used when no mode line is marked.
        var header = HeaderMode()
        var inModes = false

        func flush() {
            guard var finished = screen else { return }
            if finished.current == nil { finished.current = header.mode }
            screens.append(finished)
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let id = value(of: "Persistent screen id:", in: line) {
                flush()
                screen = DisplayPlacerScreen(persistentID: isValidScreenID(id) ? id : nil)
                header = HeaderMode()
                inModes = false
                continue
            }
            guard screen != nil else { continue }
            if line.hasPrefix("Resolutions for rotation") {
                inModes = line.hasPrefix("Resolutions for rotation 0")
                continue
            }
            if line.hasPrefix("mode "), inModes {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let body = line[line.index(after: colon)...]
                guard let mode = parseMode(String(body)) else { continue }
                screen?.modes.append(mode)
                if body.contains("<-- current mode") { screen?.current = mode }
                continue
            }
            if let text = value(of: "Resolution:", in: line) {
                let size = parseSize(text)
                header.width = size?.width
                header.height = size?.height
            } else if let text = value(of: "Hertz:", in: line) {
                header.hz = Int(text)
            } else if let text = value(of: "Color Depth:", in: line) {
                header.colorDepth = Int(text)
            } else if let text = value(of: "Scaling:", in: line) {
                header.scaling = text == "on"
            } else if let text = value(of: "Origin:", in: line) {
                screen?.isMain = text.contains("main display")
            } else if let text = value(of: "Enabled:", in: line) {
                screen?.isEnabled = text == "true"
            } else if line.hasPrefix("Execute the command") || line.hasPrefix("displayplacer ") {
                inModes = false
            }
        }
        flush()
        return screens
    }

    /// The main display (`Origin: (0,0) - main display`), if the list has exactly one.
    public static func mainScreen(_ text: String) -> DisplayPlacerScreen? {
        let mains = parse(text).filter(\.isMain)
        return mains.count == 1 ? mains[0] : nil
    }

    /// The display `persistentID` in the list: the one an adaptation changed, main display or not.
    public static func screen(_ text: String, persistentID: String) -> DisplayPlacerScreen? {
        parse(text).first { $0.persistentID == persistentID }
    }

    /// A persistent screen id as `displayplacer` prints it: 36 characters of `0-9`, `A-F` and `-`.
    /// The only text from the server that is ever put back into a command.
    public static func isValidScreenID(_ id: String) -> Bool {
        id.utf8.count == 36 && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || $0 == 0x2D }
    }

    /// `res:800x600 hz:60 color_depth:8 scaling:on <-- current mode`.
    static func parseMode(_ text: String) -> DisplayMode? {
        var size: (width: Int, height: Int)?
        var hz: Int?
        var depth: Int?
        var scaling = false
        for token in text.split(separator: " ") {
            if token.hasPrefix("res:") {
                size = parseSize(String(token.dropFirst(4)))
            } else if token.hasPrefix("hz:") {
                hz = Int(token.dropFirst(3))
            } else if token.hasPrefix("color_depth:") {
                depth = Int(token.dropFirst(12))
            } else if token == "scaling:on" {
                scaling = true
            }
        }
        guard let size else { return nil }
        return DisplayMode(width: size.width, height: size.height, hz: hz, colorDepth: depth, scaling: scaling)
    }

    /// `5120x1440`, both sides positive and below 100 000.
    static func parseSize(_ text: String) -> (width: Int, height: Int)? {
        let parts = text.split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
              (1..<100_000).contains(width), (1..<100_000).contains(height) else { return nil }
        return (width, height)
    }

    private static func value(of label: String, in line: String) -> String? {
        guard line.hasPrefix(label) else { return nil }
        return line.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
    }

    private struct HeaderMode {
        var width: Int?
        var height: Int?
        var hz: Int?
        var colorDepth: Int?
        var scaling = false

        var mode: DisplayMode? {
            guard let width, let height else { return nil }
            return DisplayMode(width: width, height: height, hz: hz, colorDepth: colorDepth, scaling: scaling)
        }
    }
}

/// The client's viewport, in points, and its backing scale (2 on a Retina screen).
public struct ClientViewport: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var backingScale: Double

    public init(width: Double, height: Double, backingScale: Double = 1) {
        self.width = width
        self.height = height
        self.backingScale = backingScale
    }

    /// The session window's toolbar, taken off the screen's visible height (design › Viewport).
    public static let sessionToolbarHeight: Double = 52
}

/// Which mode of the remote display best fits the client (design › Mode choice).
public enum RemoteResolution {
    /// The mode to switch to, or nil to change nothing (no candidate, or the pick is the current mode).
    public static func choose(modes: [DisplayMode], current: DisplayMode, viewport: ClientViewport) -> DisplayMode? {
        guard let pick = best(modes: modes, current: current, viewport: viewport) else { return nil }
        return pick.matches(current) && pick.colorDepth == current.colorDepth ? nil : pick
    }

    /// The best mode, the current one included.
    public static func best(modes: [DisplayMode], current: DisplayMode, viewport: ClientViewport) -> DisplayMode? {
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let candidates = candidates(modes: modes, current: current)
        guard !candidates.isEmpty else { return nil }
        let fitting = candidates.filter { Double($0.width) <= viewport.width && Double($0.height) <= viewport.height }
        if !fitting.isEmpty {
            return fitting.min { lhs, rhs in
                let (a, b) = (lhs.width * lhs.height, rhs.width * rhs.height)
                if a != b { return a > b }
                return breaksTie(lhs, rhs, viewport: viewport)
            }
        }
        return candidates.min { lhs, rhs in
            let (a, b) = (downscale(lhs, viewport), downscale(rhs, viewport))
            if a != b { return a < b }
            return breaksTie(lhs, rhs, viewport: viewport)
        }
    }

    /// The modes at the current refresh rate if any (else 60 Hz, else all), at the current colour
    /// depth when the list gives one.
    static func candidates(modes: [DisplayMode], current: DisplayMode) -> [DisplayMode] {
        var pool = modes
        if let depth = current.colorDepth {
            let same = pool.filter { $0.colorDepth == nil || $0.colorDepth == depth }
            if !same.isEmpty { pool = same }
        }
        for hz in [current.hz, 60].compactMap({ $0 }) {
            let same = pool.filter { $0.hz == hz }
            if !same.isEmpty { return same }
        }
        return pool
    }

    /// `max(w/W, h/H)`: how much the mode must shrink to fit.
    static func downscale(_ mode: DisplayMode, _ viewport: ClientViewport) -> Double {
        max(Double(mode.width) / viewport.width, Double(mode.height) / viewport.height)
    }

    /// Ties: closest aspect ratio, then the preferred scaling for the client, then the higher rate.
    static func breaksTie(_ lhs: DisplayMode, _ rhs: DisplayMode, viewport: ClientViewport) -> Bool {
        let target = log(viewport.width / viewport.height)
        let (a, b) = (abs(log(Double(lhs.width) / Double(lhs.height)) - target),
                      abs(log(Double(rhs.width) / Double(rhs.height)) - target))
        if abs(a - b) > 1e-9 { return a < b }
        let wantsScaling = viewport.backingScale >= 2
        if lhs.scaling != rhs.scaling { return lhs.scaling == wantsScaling }
        return (lhs.hz ?? 0) > (rhs.hz ?? 0)
    }
}

/// The shell commands run on the remote Mac (design › Remote commands), one SSH `exec` each, POSIX
/// `sh`. Nothing from the server goes into them but parsed numbers and a checked screen id.
public enum DisplayPlacerScript {
    /// The exit status of a command that did not find `displayplacer`.
    public static let notInstalledStatus: Int32 = 127
    /// The longest wait for the display to wake, in tenths of a second (10 s, design › probe).
    public static let wakeAttempts = 20

    /// `dp` = the first `displayplacer` found (Homebrew on Apple silicon, then Intel, then the PATH).
    static let locate = #"dp=; for c in /opt/homebrew/bin/displayplacer /usr/local/bin/displayplacer; do if [ -x "$c" ]; then dp=$c; break; fi; done; if [ -z "$dp" ]; then dp=$(command -v displayplacer) || exit 127; fi"#

    /// Wakes the display (and keeps it awake 30 s, detached so the channel can close), then lists
    /// every 0.5 s until the main display is enabled, at most 10 s; `out` holds the last list.
    static let wake = #"caffeinate -u -t 30 </dev/null >/dev/null 2>&1 & i=0; while :; do out=$("$dp" list 2>&1); if printf '%s\n' "$out" | awk '/^Persistent screen id:/{m=0} /^Origin:.*main display/{m=1} m && /^Enabled: true/{f=1} END{exit 1-f}'; then break; fi; i=$((i+1)); if [ "$i" -ge \#(wakeAttempts) ]; then break; fi; sleep 0.5; done"#

    /// `script` as one command line for the remote login shell, whatever it is (zsh, bash, fish,
    /// tcsh…): `/bin/sh -c '<script>'`, every `'` of the script written `'\''`. The login shell only
    /// sees single-quoted text, which none of them expands, except tcsh's `!` history and newlines,
    /// and fish's `\\` and `\'` between single quotes: a script with `!`, a newline, `\\`, a `\`
    /// before a `'` or at the end is refused (nil). The scripts here have none of them (tested).
    public static func posixCommand(_ script: String) -> String? {
        guard !script.contains("!"), !script.contains(where: \.isNewline), !script.contains(#"\\"#),
              !script.contains(#"\'"#), !script.hasSuffix(#"\"#) else { return nil }
        return "/bin/sh -c '" + script.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Finds `displayplacer`, wakes the display, prints its list. Changes nothing.
    public static var probe: String {
        "\(locate); \(wake); printf '%s\\n' \"$out\""
    }

    /// Wakes the display, sets `mode` on screen `screenID`, then prints the list again (after 1 s, the
    /// display settling). Exit status: `displayplacer`'s. Nil for an invalid screen id.
    public static func apply(screenID: String, mode: DisplayMode) -> String? {
        guard DisplayPlacerList.isValidScreenID(screenID) else { return nil }
        let argument = "id:\(screenID) \(mode.displayPlacerFields)"
        return "\(locate); \(wake); \"$dp\" '\(argument)'; s=$?; sleep 1; \"$dp\" list 2>&1; exit $s"
    }
}
