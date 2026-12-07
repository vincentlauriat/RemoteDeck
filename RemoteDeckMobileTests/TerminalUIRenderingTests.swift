import Testing
import UIKit
import GhosttyEngine
@testable import RemoteDeckMobile

/// The iOS terminal view draws the shared engine's row cache (T10.4). PNGs go to
/// `$TMPDIR/RemoteDeckMobileTerminalSnapshots/` to be looked at.
@MainActor
struct TerminalUIRenderingTests {
    private func render(_ view: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }

    /// Pixels (sampled) that differ from the background in a rectangle of the image.
    private func inkedPixels(_ image: UIImage, in rect: CGRect, background: CGColor) -> Int {
        guard let cgImage = image.cgImage, let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return 0 }
        let bytesPerRow = cgImage.bytesPerRow
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        let components = background.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let reference = components.prefix(3).map { Int(($0 * 255).rounded()) }
        var count = 0
        let scale = image.scale
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 2) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 2) {
                let offset = y * bytesPerRow + x * bytesPerPixel
                // BGRA or RGBA: compare the sorted colour bytes, with a small tolerance.
                let pixel = [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])].sorted()
                let distance = zip(pixel, reference.sorted()).map { abs($0 - $1) }.reduce(0, +)
                if distance > 24 { count += 1 }
            }
        }
        return count
    }

    private func save(_ image: UIImage, _ name: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteDeckMobileTerminalSnapshots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: folder.appendingPathComponent(name))
    }

    @Test func drawsTheShellOutput() throws {
        let surface = GhosttyTerminalSurface()
        surface.apply(TerminalAppearance(isDark: true, fontSize: 13, optionAsMeta: false))
        let view = try #require(surface.view as? TerminalView)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 240)
        view.layoutIfNeeded()
        #expect(surface.terminal.columns > 20)
        surface.feed(Data("\u{1B}[32mpi@raspberrypi\u{1B}[0m:~ $ ls -la\r\nREADME.md  été.txt\r\n".utf8))
        let image = render(view)
        save(image, "ios-terminal-dark.png")
        let grid = surface.grid
        let firstRow = grid.rowRect(0, width: view.bounds.width)
        let emptyRow = grid.rowRect(surface.terminal.rows - 1, width: view.bounds.width)
        let background = surface.theme.background.cgColor
        #expect(inkedPixels(image, in: firstRow, background: background) > 50)
        #expect(inkedPixels(image, in: emptyRow, background: background) == 0)
    }

    @Test func gridFollowsTheViewSize() throws {
        let surface = GhosttyTerminalSurface()
        var reported: [(Int, Int)] = []
        surface.onResize = { reported.append(($0, $1)) }
        let view = try #require(surface.view as? TerminalView)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.layoutIfNeeded()
        let narrow = surface.terminal.columns
        view.frame = CGRect(x: 0, y: 0, width: 780, height: 600)
        view.layoutIfNeeded()
        // The unfolded Duo: wider grid, one resize to the shell.
        #expect(surface.terminal.columns > narrow)
        #expect(reported.last?.0 == surface.terminal.columns)
    }
}
