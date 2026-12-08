import Testing
import UIKit
import GhosttyEngine
@testable import RemoteDeckMobile

/// Selection, copy and paste in the iOS terminal view, the download staging of the document panels and
/// the in-app browser's URL rule (T10.4b). No real picker, browser or pasteboard is used.
@MainActor
struct TerminalUIEditTests {
    /// A laid-out view on a surface showing `text` on its first row. The view holds the surface weakly:
    /// the test keeps it.
    private func makeView(_ text: String) throws -> (GhosttyTerminalSurface, TerminalView) {
        let surface = GhosttyTerminalSurface()
        surface.apply(TerminalAppearance(isDark: true, fontSize: 13, optionAsMeta: false))
        let view = try #require(surface.view as? TerminalView)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 240)
        view.layoutIfNeeded()
        surface.feed(Data(text.utf8))
        return (surface, view)
    }

    /// The centre of cell (`column`, `row`) in view points.
    private func point(_ surface: GhosttyTerminalSurface, column: Int, row: Int) -> CGPoint {
        let grid = surface.grid
        return CGPoint(x: TerminalGrid.padding + (CGFloat(column) + 0.5) * grid.cellWidth,
                       y: TerminalGrid.padding + (CGFloat(row) + 0.5) * grid.cellHeight)
    }

    @Test func longPressSelectsTheWordAndCopyWritesIt() throws {
        let (surface, view) = try makeView("hello world")
        var copied: [String] = []
        view.writePasteboard = { copied.append($0) }
        #expect(!view.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))

        view.beginSelection(at: point(surface, column: 7, row: 0))
        #expect(surface.selectionText == "world")
        #expect(view.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))

        view.copySelection()
        #expect(copied == ["world"])
        #expect(!view.hasSelectedText)   // the selection goes once copied
    }

    @Test func draggingAfterTheLongPressExtendsTheSelection() throws {
        let (surface, view) = try makeView("hello world")
        view.beginSelection(at: point(surface, column: 0, row: 0))
        view.extendSelection(to: point(surface, column: 10, row: 0))
        #expect(surface.selectionText == "hello world")
    }

    @Test func copyWithoutSelectionWritesNothing() throws {
        let (_, view) = try makeView("hello")
        var copied: [String] = []
        view.writePasteboard = { copied.append($0) }
        view.copySelection()
        #expect(copied.isEmpty)
    }

    /// The accessory row's `UIPasteControl` hands item providers over: their text reaches the shell as a
    /// paste (bracketed when the program asked for it), the pasteboard is never read.
    @Test func pasteControlItemsReachTheShell() async throws {
        let (surface, view) = try makeView("")
        var sent = Data()
        surface.onInput = { sent.append($0) }
        var pasteboardReads = 0
        view.readPasteboard = { pasteboardReads += 1; return "never" }
        #expect(view.pasteConfiguration?.acceptableTypeIdentifiers.contains("public.plain-text") == true)

        view.paste(itemProviders: [NSItemProvider(object: "ls -la" as NSString)])
        for _ in 0..<100 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(String(decoding: sent, as: UTF8.self) == "ls -la")
        #expect(pasteboardReads == 0)
    }

    /// The paste key is a `UIPasteControl`, not a button that reads the pasteboard.
    @Test func accessoryPasteKeyIsAPasteControl() throws {
        let (_, view) = try makeView("")
        let bar = try #require(view.inputAccessoryView)
        func controls(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(controls) }
        let pasteControls = controls(bar).compactMap { $0 as? UIPasteControl }
        #expect(pasteControls.count == 1)
        #expect(pasteControls.first?.target === view)
    }

    // MARK: Download staging

    @Test func downloadDestinationIsAFreshStagingFolderAndStaleOnesGo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("panels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let panels = DocumentFileTransferPanels(temporaryRoot: root)

        let first = try #require(await panels.chooseDownloadDestination(suggestedName: "app.conf"))
        #expect(first.lastPathComponent == "app.conf")
        #expect(first.deletingLastPathComponent().lastPathComponent.hasPrefix("RemoteDeck-export-"))
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path, isDirectory: &isFolder))
        #expect(isFolder.boolValue)

        // The export picker of the first never answered: the next download removes its folder.
        try Data("x".utf8).write(to: first)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("keep"), withIntermediateDirectories: true)
        let second = try #require(await panels.chooseDownloadDestination(suggestedName: "été.txt"))
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("keep").path))
    }

    /// A remote name that is not one path component never becomes a staging path, and only a staging
    /// folder directly in the temporary root is ever removed.
    @Test func unsafeNamesAndForeignFoldersAreRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("panels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let panels = DocumentFileTransferPanels(temporaryRoot: root)
        for name in ["", ".", "..", "a/b", "a:b"] {
            #expect(await panels.chooseDownloadDestination(suggestedName: name) == nil, "\(name)")
        }
        #expect(DocumentFileTransferPanels.isSafeFileName("config été.toml"))
        let staged = try #require(await panels.chooseDownloadDestination(suggestedName: "x.txt"))
        #expect(panels.isStagingFolder(staged.deletingLastPathComponent()))
        #expect(!panels.isStagingFolder(root))
        #expect(!panels.isStagingFolder(root.appendingPathComponent("keep")))
        #expect(!panels.isStagingFolder(staged.deletingLastPathComponent().appendingPathComponent("RemoteDeck-export-x")))
    }

    /// Our Copy replaces the system one, also inside the inline edit menu.
    @Test func systemCopyIsRemovedFromSuggestedActions() {
        let copy = UICommand(title: "Copy", action: #selector(UIResponderStandardEditActions.copy(_:)))
        let paste = UICommand(title: "Paste", action: #selector(UIResponderStandardEditActions.paste(_:)))
        let inline = UIMenu(options: .displayInline, children: [copy, paste])
        let result = TerminalView.removingCopy([inline, copy])
        #expect(result.count == 1)
        let children = (result.first as? UIMenu)?.children ?? []
        #expect(children.compactMap { ($0 as? UICommand)?.action } == [#selector(UIResponderStandardEditActions.paste(_:))])
    }

    // MARK: In-app browser

    @Test func onlyWebURLsOpenInTheInAppBrowser() throws {
        #expect(InAppBrowserOpener.opensInApp(try #require(URL(string: "http://localhost:8080"))))
        #expect(InAppBrowserOpener.opensInApp(try #require(URL(string: "HTTPS://example.com"))))
        #expect(!InAppBrowserOpener.opensInApp(try #require(URL(string: "ssh://pi@raspberrypi.local"))))
        #expect(!InAppBrowserOpener.opensInApp(try #require(URL(string: "mailto:a@b.c"))))
    }
}
