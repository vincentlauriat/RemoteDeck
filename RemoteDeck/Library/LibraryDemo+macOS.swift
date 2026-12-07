#if DEBUG
extension LibraryDemo {
    /// Marks the once-per-run prompt as already shown, so a demo session never asks for access.
    @MainActor
    static func suppressAccessibilityPrompt() {
        var policy = AccessibilityPromptPolicy()
        _ = policy.shouldPrompt(captureStarted: true, trusted: false)
        SystemShortcutTap.promptPolicy = policy
    }
}
#endif
