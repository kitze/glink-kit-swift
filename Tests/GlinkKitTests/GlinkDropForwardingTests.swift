#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import GlinkKit

@MainActor
private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask = NSDragOperation.copy
    let draggingLocation = NSPoint(x: 8, y: 8)
    let draggedImageLocation = NSPoint.zero
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(_ view: NSView) { draggingDestinationWindow = view.window }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

@MainActor
private final class Receiver {
    var targeted = false
    var inputs: [GlinkMediaInput] = []
    var drop: GlinkAttachmentDrop {
        GlinkAttachmentDrop(isTargeted: Binding(get: { self.targeted }, set: { self.targeted = $0 })) {
            self.inputs += $0
        }
    }
}

final class GlinkDropForwardingTests: XCTestCase {
    @MainActor
    private func checkFileDrag(_ view: GlinkDropForwardingTextView, receiver: Receiver) throws {
        let url = URL(fileURLWithPath: "/Users/alice/secret-shot.png")
        let drag = Drag(view)
        defer { drag.draggingPasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString(url.path, forType: .string)
        item.setString(url.absoluteString, forType: .fileURL)
        XCTAssertTrue(drag.draggingPasteboard.writeObjects([item]))
        XCTAssertTrue(Set(GlinkAttachmentDrop.types).isSubset(of: view.registeredDraggedTypes))
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertTrue(receiver.targeted)
        view.draggingExited(drag)
        XCTAssertFalse(receiver.targeted)
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertEqual(view.draggingUpdated(drag), .copy)
        XCTAssertTrue(receiver.targeted)
        XCTAssertTrue(view.prepareForDragOperation(drag))
        XCTAssertTrue(view.performDragOperation(drag))
        XCTAssertFalse(receiver.targeted)
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(receiver.inputs.count, 1)
        guard case .file(let received) = receiver.inputs.first else { return XCTFail("Missing file") }
        XCTAssertEqual(received, url)
    }

    @MainActor
    func testDetailsFileDrag() throws {
        _ = NSApplication.shared
        let view = GlinkDropForwardingTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let receiver = Receiver()
        view.isRichText = false
        view.drop = receiver.drop
        try checkFileDrag(view, receiver: receiver)
    }

    @MainActor
    func testFocusedTitleFileDrag() async throws {
        _ = NSApplication.shared
        let receiver = Receiver()
        var submissions = 0
        let title = GlinkDropForwardingTextField(
            placeholder: "Short summary", text: .constant(""), drop: receiver.drop, onSubmit: { submissions += 1 },
            autoFocus: GlinkReportSheet.shouldAutoFocusTitle(needsDesktopAuth: false, submitted: false)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let email = GlinkDropForwardingTextField(
            placeholder: "Email", text: .constant(""), drop: receiver.drop, onSubmit: { submissions += 1 }
        )
        let host = NSHostingView(rootView: VStack {
            title
            email
        })
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let editor = try XCTUnwrap(window.firstResponder as? GlinkDropForwardingTextView)
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        XCTAssertTrue(editor.isFieldEditor)
        XCTAssertTrue(field.currentEditor() === editor)
        XCTAssertTrue(field.usesSingleLineMode)
        try checkFileDrag(editor, receiver: receiver)
        XCTAssertEqual(field.stringValue, "")

        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let next = try XCTUnwrap(window.firstResponder as? GlinkDropForwardingTextView)
        XCTAssertEqual((next.delegate as? NSTextField)?.placeholderString, "Email")
        next.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(next.string, "")
        next.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertTrue(window.firstResponder === editor)
    }

    @MainActor
    private func withFocusedField(
        _ field: GlinkDropForwardingTextField,
        check: (NSTextField, GlinkDropForwardingTextView) throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: field.frame(width: 200))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let editor = try XCTUnwrap(window.firstResponder as? GlinkDropForwardingTextView)
        try check(XCTUnwrap(editor.delegate as? NSTextField), editor)
    }

    @MainActor
    func testLongFieldScrollsAndKeepsBackground() async throws {
        let text = String(repeating: "abcdefghij", count: 15) + "@example.com"
        let field = GlinkDropForwardingTextField(
            placeholder: "Email", text: .constant(text), drop: Receiver().drop, onSubmit: {}, autoFocus: true
        )
        try await withFocusedField(field) { field, editor in
            let cell = try XCTUnwrap(field.cell)
            XCTAssertTrue(cell.isScrollable)
            XCTAssertFalse(cell.wraps)
            XCTAssertTrue(field.drawsBackground)
            XCTAssertEqual(field.backgroundColor, .textBackgroundColor)
            let end = NSRange(location: text.utf16.count, length: 0)
            editor.setSelectedRange(end)
            editor.scrollRangeToVisible(end)
            XCTAssertGreaterThan(editor.visibleRect.minX, 0)
            XCTAssertEqual(editor.string, text)
            XCTAssertEqual(field.stringValue, text)
        }
    }

    @MainActor
    func testVerificationCodeRejectsFileAndPath() async throws {
        let code = GlinkDropForwardingTextField(
            placeholder: "6-digit code", text: .constant("123"), drop: nil, onSubmit: {},
            autoFocus: true, allowsAutocorrection: false, contentType: .oneTimeCode
        )
        try await withFocusedField(code) { field, editor in
            XCTAssertEqual(field.contentType, .oneTimeCode)
            let drag = Drag(editor)
            defer { drag.draggingPasteboard.releaseGlobally() }
            let item = NSPasteboardItem()
            item.setString("/Users/alice/secret.png", forType: .string)
            item.setString("file:///Users/alice/secret.png", forType: .fileURL)
            XCTAssertTrue(drag.draggingPasteboard.writeObjects([item]))
            XCTAssertEqual(editor.draggingEntered(drag), [])
            XCTAssertEqual(editor.draggingUpdated(drag), [])
            XCTAssertFalse(editor.prepareForDragOperation(drag))
            XCTAssertFalse(editor.performDragOperation(drag))
            XCTAssertEqual(editor.string, "123")
        }
    }

    @MainActor
    func testDisabledEditorRejectsDropsAndClearsHighlight() {
        _ = NSApplication.shared
        let editor = GlinkDropForwardingTextView()
        let receiver = Receiver()
        editor.drop = receiver.drop
        let drag = Drag(editor)
        defer { drag.draggingPasteboard.releaseGlobally() }
        XCTAssertTrue(drag.draggingPasteboard.setData(Data([1]), forType: .png))
        XCTAssertEqual(editor.draggingEntered(drag), .copy)
        XCTAssertTrue(receiver.targeted)
        editor.isEditable = false
        XCTAssertEqual(editor.draggingUpdated(drag), [])
        XCTAssertFalse(receiver.targeted)
        XCTAssertEqual(editor.draggingEntered(drag), [])
        XCTAssertFalse(editor.prepareForDragOperation(drag))
        XCTAssertFalse(editor.performDragOperation(drag))
        XCTAssertFalse(receiver.targeted)
        XCTAssertTrue(receiver.inputs.isEmpty)
    }

    @MainActor
    func testPrefilledReplyWrapsAtProposedWidth() {
        _ = NSApplication.shared
        let reply = GlinkDropForwardingTextEditor(
            text: .constant("A prefilled reply that wraps across multiple lines."),
            drop: Receiver().drop, lineLimit: 4
        )
        let narrow = NSHostingView(rootView: reply.frame(width: 120)).fittingSize
        let wide = NSHostingView(rootView: reply.frame(width: 600)).fittingSize
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertLessThanOrEqual(narrow.height, wide.height * 4)
    }

    @MainActor
    func testTitleFocusWhenDesktopAuthClears() async throws {
        _ = NSApplication.shared
        let host = "\(UUID().uuidString.lowercased()).test.glink.local"
        let store = try GlinkStore(configuration: GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(), urlSession: makeMockURLSession()
        ))
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }
        MockHTTPStore.shared.register(hosts: [host]) { _ in
            if MockHTTPStore.shared.requests(forHost: host).count == 1 {
                return jsonResponse(#"{"error":"Authentication required"}"#, status: 401)
            }
            return jsonResponse(#"{"enabled":true,"emailVerified":true}"#)
        }
        await store.refreshStatus()
        XCTAssertTrue(store.needsDesktopAuth)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 460),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let sheet = NSHostingView(rootView: GlinkReportSheet(store: store))
        window.contentView = sheet
        sheet.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.firstResponder is GlinkDropForwardingTextView)
        await store.refreshStatus()
        XCTAssertFalse(store.needsDesktopAuth)
        sheet.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let editor = try XCTUnwrap(window.firstResponder as? GlinkDropForwardingTextView)
        XCTAssertEqual((editor.delegate as? NSTextField)?.placeholderString, "Short summary")
    }

    @MainActor
    func testTextOnlyDragUsesNativeEditing() {
        _ = NSApplication.shared
        let view = GlinkDropForwardingTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        let receiver = Receiver()
        view.drop = receiver.drop
        let drag = Drag(view)
        defer { drag.draggingPasteboard.releaseGlobally() }
        XCTAssertTrue(drag.draggingPasteboard.setString("normal text", forType: .string))
        XCTAssertFalse(GlinkAttachmentDrop.accepts(drag.draggingPasteboard))
        _ = view.draggingEntered(drag)
        _ = view.draggingUpdated(drag)
        XCTAssertFalse(receiver.targeted)
        XCTAssertTrue(view.prepareForDragOperation(drag))
        XCTAssertTrue(view.performDragOperation(drag))
        XCTAssertEqual(view.string, "normal text")
        XCTAssertTrue(receiver.inputs.isEmpty)
    }

    @MainActor
    func testPNGPreferredOverTIFFAndMovieForwarded() throws {
        _ = NSApplication.shared
        let view = GlinkDropForwardingTextView()
        let receiver = Receiver()
        view.drop = receiver.drop
        let drag = Drag(view)
        defer { drag.draggingPasteboard.releaseGlobally() }
        let image = NSPasteboardItem()
        image.setData(Data([1]), forType: .tiff)
        image.setData(Data([2]), forType: .png)
        let clip = NSPasteboardItem()
        clip.setData(Data([3]), forType: .init(UTType.quickTimeMovie.identifier))
        XCTAssertTrue(drag.draggingPasteboard.writeObjects([image, clip]))
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertTrue(view.performDragOperation(drag))
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(receiver.inputs.count, 2)
        guard case .bytes(let png, .png) = receiver.inputs.first,
              case .bytes(let mov, .quickTimeMovie) = receiver.inputs.last else { return XCTFail("Wrong types") }
        XCTAssertEqual(png, Data([2]))
        XCTAssertEqual(mov, Data([3]))
    }
}
#endif
