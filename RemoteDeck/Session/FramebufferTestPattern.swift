/// The Debug test pattern (colour bars, a grey ramp, a 64-pixel grid) shown by `-FramebufferDebug`
/// and the `-LibraryDemo` fake screen sessions; shared with the iOS app (T10.2).
enum FramebufferTestPattern {
    /// Color bars over a gradient, with a 1-pixel grid every 64 pixels (shows 1:1 vs scaled sampling).
    static func pixels(width: Int, height: Int) -> [UInt32] {
        let bars: [UInt32] = [0xFFC0_C0C0, 0xFFC0_C000, 0xFF00_C0C0, 0xFF00_C000, 0xFFC0_00C0, 0xFFC0_0000, 0xFF00_00C0]
        var pixels = [UInt32](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let pixel: UInt32
                if x % 64 == 0 || y % 64 == 0 {
                    pixel = 0xFFFF_FFFF
                } else if y < height / 2 {
                    pixel = bars[x * bars.count / width]
                } else {
                    let level = UInt32(x * 255 / width)
                    pixel = 0xFF00_0000 | level << 16 | level << 8 | UInt32(y * 255 / height)
                }
                pixels[y * width + x] = pixel
            }
        }
        return pixels
    }
}
