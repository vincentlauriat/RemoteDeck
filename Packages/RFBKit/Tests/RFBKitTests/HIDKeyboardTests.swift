import Testing
@testable import RFBKit

/// HID usages (page 7) → Mac virtual key codes, for iOS hardware keyboards (T10.5).
struct HIDKeyboardTests {
    @Test(arguments: [
        (0x04, UInt16(0x00)), (0x16, 0x01), (0x1D, 0x06), (0x14, 0x0C),   // a, s, z, q
        (0x1E, 0x12), (0x27, 0x1D),                                       // 1, 0
        (0x28, 0x24), (0x29, 0x35), (0x2A, 0x33), (0x2B, 0x30), (0x2C, 0x31),   // Return Esc Backspace Tab Space
        (0x35, 0x32), (0x64, 0x0A),                                       // ` and the ISO section key
        (0x3A, 0x7A), (0x45, 0x6F), (0x6F, 0x5A),                         // F1, F12, F20
        (0x4C, 0x75), (0x4A, 0x73), (0x4D, 0x77), (0x4F, 0x7C), (0x50, 0x7B), (0x51, 0x7D), (0x52, 0x7E),
        (0x58, 0x4C), (0x5F, 0x59), (0x63, 0x41),                         // keypad Enter, 7, decimal
        (0x39, 0x39),                                                     // Caps Lock
    ])
    func mapsKeysToMacKeyCodes(usage: Int, keyCode: UInt16) {
        #expect(HIDKeyboard.macKeyCode(forUsage: usage) == keyCode)
    }

    @Test func mapsEveryLetterToADistinctKeyCode() {
        let codes = (0x04...0x1D).compactMap(HIDKeyboard.macKeyCode(forUsage:))
        #expect(codes.count == 26)
        #expect(Set(codes).count == 26)
    }

    @Test func usagesWithoutAMacKeyAreNil() {
        #expect(HIDKeyboard.macKeyCode(forUsage: 0x70) == nil)   // F21
        #expect(HIDKeyboard.macKeyCode(forUsage: 0x7F) == nil)   // Mute
    }

    @Test func unmappedKeyCodesAreNeverSpecialKeysOrModifiers() {
        for usage in [0x70, 0x73, 0x7F, 0xFF] {
            let code = HIDKeyboard.unmappedKeyCode(forUsage: usage)
            #expect(KeyCode.special[code] == nil)
            #expect(KeyCode.modifiers[code] == nil)
            #expect(code != KeyCode.capsLock)
        }
    }

    @Test func modifiersMapToTheirSideAndFlags() {
        #expect(HIDKeyboard.macKeyCode(forUsage: 0xE3) == 0x37)   // left Command
        #expect(HIDKeyboard.macKeyCode(forUsage: 0xE7) == 0x36)   // right Command
        #expect(HIDKeyboard.isModifier(usage: 0xE1))
        #expect(!HIDKeyboard.isModifier(usage: 0x04))
        #expect(HIDKeyboard.modifierFlags(held: [0xE3], capsLock: false) == [.command, .leftCommand])
        #expect(HIDKeyboard.modifierFlags(held: [0xE5, 0xE0], capsLock: true)
                    == [.shift, .rightShift, .control, .leftControl, .capsLock])
        #expect(HIDKeyboard.modifierFlags(held: [], capsLock: false).isEmpty)
    }

    /// End to end through the translator: left ⌘ held, then C, sends Command + c on the remote.
    @Test func commandCFromHIDUsagesReachesTheRemote() {
        var translator = InputTranslator(profile: .appleRemoteDesktop)
        let flags = HIDKeyboard.modifierFlags(held: [0xE3], capsLock: false)
        let command = translator.flagsChanged(KeyInput(keyCode: HIDKeyboard.macKeyCode(forUsage: 0xE3)!,
                                                       modifierFlags: flags))
        let c = translator.keyDown(KeyInput(keyCode: HIDKeyboard.macKeyCode(forUsage: 0x06)!, characters: "c",
                                            charactersIgnoringModifiers: "c", modifierFlags: flags))
        #expect(command == [.keyEvent(down: true, key: ModifierProfile.appleRemoteDesktop.command(right: false))])
        #expect(c == [.keyEvent(down: true, key: Keysym.forCharacter("c")!)])
    }
}
