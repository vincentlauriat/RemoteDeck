import Testing
import UIKit
import GhosttyEngine
@testable import RemoteDeckMobile

/// The iOS key translation (T10.4): which hardware keys reach the encoder, which go back to the system,
/// and the accessory row.
struct TerminalUIKeyTests {
    private func sent(_ action: TerminalUIKeyAction) -> VTKeyEvent? {
        if case .send(let event) = action { return event }
        return nil
    }

    @Test func plainTextKeysStayWithTheSystem() {
        // "a", "é" and "{" come back through insertText (layout, dead keys, input methods).
        for input in [TerminalUIKeyInput(hidUsage: 0x04, characters: "a", charactersIgnoringModifiers: "a"),
                      TerminalUIKeyInput(hidUsage: 0x1F, characters: "é", charactersIgnoringModifiers: "é"),
                      TerminalUIKeyInput(hidUsage: 0x22, modifiers: .alternate, characters: "{",
                                         charactersIgnoringModifiers: "(")] {
            guard case .system = TerminalUIKeyTranslator.action(for: input) else {
                Issue.record("\(input.characters) should stay with the system")
                continue
            }
        }
    }

    @Test func namedKeysGoToTheEncoder() throws {
        let up = try #require(sent(TerminalUIKeyTranslator.action(for: TerminalUIKeyInput(hidUsage: 0x52))))
        #expect(up.key == .arrowUp)
        #expect(up.text.isEmpty)
        #expect(up.action == .press)
        let escape = try #require(sent(TerminalUIKeyTranslator.action(for: TerminalUIKeyInput(hidUsage: 0x29))))
        #expect(escape.key == .escape)
        let shiftTab = try #require(sent(TerminalUIKeyTranslator.action(
            for: TerminalUIKeyInput(hidUsage: 0x2B, modifiers: .shift))))
        #expect(shiftTab.key == .tab)
        #expect(shiftTab.mods == .shift)
        let release = try #require(sent(TerminalUIKeyTranslator.action(
            for: TerminalUIKeyInput(hidUsage: 0x52, isRelease: true))))
        #expect(release.action == .release)
    }

    @Test func controlChordsFollowTheLayout() throws {
        // AZERTY: the physical Q types "a", so ⌃ on it is ⌃A.
        let input = TerminalUIKeyInput(hidUsage: 0x14, modifiers: .control, characters: "\u{1}",
                                       charactersIgnoringModifiers: "a")
        let event = try #require(sent(TerminalUIKeyTranslator.action(for: input)))
        #expect(event.key == .a)
        #expect(event.mods == .control)
        #expect(event.text.isEmpty)
    }

    @Test func optionIsMetaOnlyWhenAsked() throws {
        let composing = TerminalUIKeyInput(hidUsage: 0x05, modifiers: .alternate, characters: "ß",
                                           charactersIgnoringModifiers: "b")
        guard case .system = TerminalUIKeyTranslator.action(for: composing) else {
            Issue.record("⌥B composes when ⌥ is not Meta")
            return
        }
        var meta = composing
        meta.optionAsMeta = true
        let event = try #require(sent(TerminalUIKeyTranslator.action(for: meta)))
        #expect(event.key == .b)
        #expect(event.mods == .alt)
        #expect(event.text == "b")
    }

    @Test func commandChordsAreTheAppsExceptFontSize() {
        let plus = TerminalUIKeyInput(hidUsage: 0x2E, modifiers: .command, characters: "+", charactersIgnoringModifiers: "+")
        guard case .fontSizeStep(1) = TerminalUIKeyTranslator.action(for: plus) else {
            Issue.record("⌘+ grows the font")
            return
        }
        let minus = TerminalUIKeyInput(hidUsage: 0x2D, modifiers: .command, characters: "-", charactersIgnoringModifiers: "-")
        guard case .fontSizeStep(-1) = TerminalUIKeyTranslator.action(for: minus) else {
            Issue.record("⌘− shrinks the font")
            return
        }
        // ⌘V: the system routes it to paste(_:); ⌘↑ is the system's too.
        for input in [TerminalUIKeyInput(hidUsage: 0x19, modifiers: .command, characters: "v", charactersIgnoringModifiers: "v"),
                      TerminalUIKeyInput(hidUsage: 0x52, modifiers: .command)] {
            guard case .system = TerminalUIKeyTranslator.action(for: input) else {
                Issue.record("⌘ chords stay with the system")
                continue
            }
        }
    }

    @Test func returnTabAndBackspaceRepeatThroughTheSystem() {
        for usage in [0x28, 0x2A, 0x2B] {
            guard case .system = TerminalUIKeyTranslator.action(for: TerminalUIKeyInput(hidUsage: usage)) else {
                Issue.record("usage \(usage) with no modifier goes back to insertText / deleteBackward")
                continue
            }
        }
        // With a modifier they are the encoder's (⇧Tab, ⌃Return).
        guard case .send = TerminalUIKeyTranslator.action(for: TerminalUIKeyInput(hidUsage: 0x28, modifiers: .control)) else {
            Issue.record("⌃Return goes to the encoder")
            return
        }
    }

    @Test func metaWithShiftOnlyForLetters() throws {
        let letter = TerminalUIKeyInput(hidUsage: 0x05, modifiers: [.alternate, .shift], characters: "ı",
                                        charactersIgnoringModifiers: "b", optionAsMeta: true)
        let event = try #require(sent(TerminalUIKeyTranslator.action(for: letter)))
        #expect(event.text == "B")
        let digit = TerminalUIKeyInput(hidUsage: 0x1E, modifiers: [.alternate, .shift], characters: "⁄",
                                       charactersIgnoringModifiers: "1", optionAsMeta: true)
        guard case .system = TerminalUIKeyTranslator.action(for: digit) else {
            Issue.record("⌥⇧1 must not send Esc 1")
            return
        }
    }

    @Test func highFunctionKeysAreNamed() throws {
        let f13 = try #require(sent(TerminalUIKeyTranslator.action(for: TerminalUIKeyInput(hidUsage: 0x68))))
        #expect(f13.key == VTKey.fromHIDUsage(0x68))
        #expect(f13.key != .unidentified)
    }

    @Test func stickyControlChord() throws {
        let c = try #require(TerminalUIKeyTranslator.controlChord(for: "c"))
        #expect(c.key == .c)
        #expect(c.mods == .control)
        let upper = try #require(TerminalUIKeyTranslator.controlChord(for: "L"))
        #expect(upper.key == .l)
        #expect(TerminalUIKeyTranslator.controlChord(for: "é") == nil)
        #expect(TerminalUIKeyTranslator.controlChord(for: "🙂") == nil)
    }

    @Test func modifierFlagsMap() {
        let flags: UIKeyModifierFlags = [.shift, .control, .alternate, .command, .alphaShift]
        #expect(TerminalView.modifiers(flags) == [.shift, .control, .alternate, .command, .alphaShift])
        #expect(TerminalUIKeyTranslator.vtMods([.control, .alternate]) == [.control, .alt])
    }
}

/// The accessory row above the software keyboard (T10.4).
@MainActor
struct AccessoryKeysTests {
    /// A surface whose output is collected: the bytes the shell would receive. The caller keeps the
    /// surface alive: the view holds it weakly, as in the app.
    private func surface() -> (GhosttyTerminalSurface, TerminalView, () -> [UInt8]) {
        let surface = GhosttyTerminalSurface()
        var output: [UInt8] = []
        surface.onInput = { output += $0 }
        let view = surface.view as! TerminalView
        return (surface, view, { defer { output = [] }; return output })
    }

    @Test func everyKeyHasALabel() {
        for key in TerminalAccessoryKey.allCases {
            #expect(key.title != nil || key.symbol != nil, "\(key) shows nothing")
            #expect(!key.accessibilityKey.isEmpty)
        }
    }

    @Test func keysSendTheirBytes() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        view.accessoryTapped(.escape)
        #expect(take() == [0x1B])
        view.accessoryTapped(.tab)
        #expect(take() == [0x09])
        view.accessoryTapped(.up)
        #expect(take() == Array("\u{1B}[A".utf8))
        view.accessoryTapped(.pipe)
        #expect(take() == Array("|".utf8))
    }

    @Test func controlIsStickyForOneCharacter() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        view.accessoryTapped(.control)
        #expect(view.controlArmed)
        view.insertText("c")
        #expect(take() == [0x03])
        #expect(!view.controlArmed)
        view.insertText("c")
        #expect(take() == Array("c".utf8))
    }

    @Test func controlChordsOfShiftedSymbols() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        for (character, byte) in [("_", UInt8(0x1F)), ("@", 0x00), ("^", 0x1E)] {
            view.accessoryTapped(.control)
            view.insertText(character)
            #expect(take() == [byte], "ctrl \(character)")
        }
    }

    @Test func controlAppliesToAnAccessoryArrow() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        view.accessoryTapped(.control)
        view.accessoryTapped(.left)
        #expect(take() == Array("\u{1B}[1;5D".utf8))
    }

    @Test func controlTappedTwiceDisarms() {
        let (engine, view, _) = surface(); defer { withExtendedLifetime(engine) {} }
        view.accessoryTapped(.control)
        view.accessoryTapped(.control)
        #expect(!view.controlArmed)
    }

    @Test func softKeyboardReturnAndDelete() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        view.insertText("ls\n")
        #expect(take() == Array("ls\r".utf8))
        view.deleteBackward()
        #expect(take() == [0x7F])
    }

    @Test func pasteReadsOnlyWhenAsked() {
        let (engine, view, take) = surface(); defer { withExtendedLifetime(engine) {} }
        var reads = 0
        view.readPasteboard = { reads += 1; return "echo hi" }
        #expect(reads == 0)
        // The accessory paste key is a `UIPasteControl` (`paste(itemProviders:)`): never a read here.
        view.accessoryTapped(.paste)
        #expect(reads == 0)
        #expect(take().isEmpty)
        // ⌘V and the edit menu's Paste (system actions, no prompt) read once.
        view.paste(nil)
        #expect(reads == 1)
        #expect(take() == Array("echo hi".utf8))
    }
}
