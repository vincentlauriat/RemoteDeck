import CoreGraphics

/// Pinch zoom and panning of the remote screen on iOS (Design › Screen session on iOS). Pure: the view keeps
/// the zoom and the scroll offset and asks here where they go.
enum FramebufferZoom {
    /// 1 = the scaling mode's own size; up to eight times that.
    static let range: ClosedRange<CGFloat> = 1...8

    /// The scroll offset that keeps the remote point under `anchor` (view points) under it once the zoom
    /// goes from `geometry.zoom` to `zoom` (clamped to `range`), itself clamped to what can be shown.
    static func offset(zoomingTo zoom: CGFloat, around anchor: CGPoint, from geometry: FramebufferGeometry) -> CGPoint {
        let target = min(max(zoom, range.lowerBound), range.upperBound)
        let remote = geometry.remotePoint(forViewPoint: anchor)
        let zoomed = rezoomed(geometry, zoom: target, scrollOffset: .zero)
        let wanted = CGPoint(x: remote.x * zoomed.scale - anchor.x, y: remote.y * zoomed.scale - anchor.y)
        return clamped(wanted, in: zoomed)
    }

    /// `offset` limited to the part of the framebuffer past the view: 0 on an axis where it fits.
    static func clamped(_ offset: CGPoint, in geometry: FramebufferGeometry) -> CGPoint {
        let excess = CGSize(width: max(0, geometry.contentRect.width - geometry.viewSize.width),
                            height: max(0, geometry.contentRect.height - geometry.viewSize.height))
        return CGPoint(x: min(max(offset.x, 0), excess.width), y: min(max(offset.y, 0), excess.height))
    }

    /// The offset after a pan of `delta` view points (the content follows the fingers).
    static func offset(panning delta: CGVector, from offset: CGPoint, in geometry: FramebufferGeometry) -> CGPoint {
        clamped(CGPoint(x: offset.x - delta.dx, y: offset.y - delta.dy), in: geometry)
    }

    /// The offset that brings `point` (view points) back inside the view with `margin` around it: the
    /// trackpad cursor pulls the zoomed screen along when it reaches an edge. Unchanged when it is inside.
    static func offset(revealing point: CGPoint, margin: CGFloat, from offset: CGPoint,
                       in geometry: FramebufferGeometry) -> CGPoint {
        var moved = offset
        let view = geometry.viewSize
        if point.x < margin { moved.x -= margin - point.x }
        if point.x > view.width - margin { moved.x += point.x - (view.width - margin) }
        if point.y < margin { moved.y -= margin - point.y }
        if point.y > view.height - margin { moved.y += point.y - (view.height - margin) }
        return clamped(moved, in: geometry)
    }

    static func rezoomed(_ geometry: FramebufferGeometry, zoom: CGFloat, scrollOffset: CGPoint) -> FramebufferGeometry {
        FramebufferGeometry(remoteWidth: geometry.remoteWidth, remoteHeight: geometry.remoteHeight,
                            viewSize: geometry.viewSize, backingScale: geometry.backingScale, mode: geometry.mode,
                            scrollOffset: scrollOffset, zoom: zoom)
    }
}
