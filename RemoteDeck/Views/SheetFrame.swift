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
}
