import SwiftUI

extension View {
    /// The fixed size of a Mac sheet or window (DesignBrief › Sizes). On iOS a sheet takes the size the
    /// system gives it (a page sheet on iPhone, a form sheet on iPad), so the frame is not applied.
    @ViewBuilder
    func sheetFrame(width: CGFloat? = nil, height: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        self
        #endif
    }

    /// A text field's label in a form (T10.9). The Mac's `Form` shows it beside the field; an iOS form
    /// only uses it as the placeholder, so it vanished once the field was filled. On iOS the field sits in
    /// a `LabeledContent` row instead: the label stays on the left, the value on the right.
    @ViewBuilder
    func formRowLabel(_ title: String) -> some View {
        #if os(macOS)
        self
        #else
        LabeledContent(title) { multilineTextAlignment(.trailing) }
        #endif
    }
}
