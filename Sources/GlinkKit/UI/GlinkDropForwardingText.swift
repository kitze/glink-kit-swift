#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GlinkAttachmentDrop {
    @Binding var isTargeted: Bool
    let attach: ([GlinkMediaInput]) -> Void

    static let types = GlinkUIHelpers.allowedDropContentTypes.map { NSPasteboard.PasteboardType($0.identifier) }

    private static func mediaType(_ type: NSPasteboard.PasteboardType) -> UTType? {
        guard type != .fileURL, let value = UTType(type.rawValue),
              types.contains(type) || value.conforms(to: .image) || value.conforms(to: .audiovisualContent)
        else { return nil }
        return value
    }

    private static func fileURL(_ item: NSPasteboardItem) -> URL? {
        guard let string = item.string(forType: .fileURL) ?? item.string(forType: .URL),
              let url = URL(string: string), url.isFileURL else { return nil }
        return url
    }

    static func accepts(_ board: NSPasteboard) -> Bool {
        let types = board.types ?? []
        if types.contains(where: { $0 == .fileURL || mediaType($0) != nil }) { return true }
        return types.contains(.URL) && board.pasteboardItems?.contains { fileURL($0) != nil } == true
    }

    // Snapshot one representation per item while AppKit still owns the pasteboard.
    static func inputs(_ board: NSPasteboard) -> [GlinkMediaInput] {
        (board.pasteboardItems ?? []).compactMap { item in
            if let url = fileURL(item) { return .file(url) }
            let types = item.types
            let preferred = types.contains(.png) ? [.png] + types.filter { $0 != .png } : types
            for type in preferred {
                if let media = mediaType(type), let data = item.data(forType: type) {
                    return .bytes(data, media)
                }
            }
            return nil
        }
    }
}

final class GlinkDropForwardingTextView: NSTextView {
    var drop: GlinkAttachmentDrop? {
        didSet {
            if oldValue == nil { registerForDraggedTypes(acceptableDragTypes) }
        }
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + GlinkAttachmentDrop.types
    }

    // Fields without an attachment handler (such as verification codes) accept only text.
    private func allowsDrag(_ sender: NSDraggingInfo) -> Bool {
        guard isEditable else {
            if drop?.isTargeted == true { drop?.isTargeted = false }
            return false
        }
        return drop != nil || !GlinkAttachmentDrop.accepts(sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard allowsDrag(sender) else { return [] }
        guard GlinkAttachmentDrop.accepts(sender.draggingPasteboard) else { return super.draggingEntered(sender) }
        drop?.isTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard allowsDrag(sender) else { return [] }
        guard GlinkAttachmentDrop.accepts(sender.draggingPasteboard) else { return super.draggingUpdated(sender) }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, !GlinkAttachmentDrop.accepts(sender.draggingPasteboard) {
            super.draggingExited(sender)
        } else {
            drop?.isTargeted = false
        }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard allowsDrag(sender) else { return false }
        return GlinkAttachmentDrop.accepts(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard allowsDrag(sender) else { return false }
        let board = sender.draggingPasteboard
        guard GlinkAttachmentDrop.accepts(board) else { return super.performDragOperation(sender) }
        drop?.isTargeted = false
        drop?.attach(GlinkAttachmentDrop.inputs(board))
        return true
    }
}

struct GlinkDropForwardingTextEditor: NSViewRepresentable {
    @Binding var text: String
    let drop: GlinkAttachmentDrop
    var lineLimit: Int? = nil

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = GlinkDropForwardingTextView(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.allowsUndo = true
        view.font = .preferredFont(forTextStyle: .body)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        // The reply editor gets its width from SwiftUI before its scroll view has a frame.
        view.textContainer?.widthTracksTextView = lineLimit == nil
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? GlinkDropForwardingTextView else { return }
        context.coordinator.text = $text
        view.drop = drop
        view.isEditable = context.environment.isEnabled
        if view.string != text { view.string = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let lineLimit, let width = proposal.width, width.isFinite,
              let view = nsView.documentView as? NSTextView, let font = view.font,
              let manager = view.layoutManager, let container = view.textContainer else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let line = manager.defaultLineHeight(for: font)
        let height = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: min(max(height, line), line * CGFloat(lineLimit)))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { text.wrappedValue = view.string }
        }
    }
}

private final class GlinkTextFieldCell: NSTextFieldCell {
    let editor = GlinkDropForwardingTextView()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.textContainer?.maximumNumberOfLines = 1
        return editor
    }
}

struct GlinkDropForwardingTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let drop: GlinkAttachmentDrop?
    let onSubmit: () -> Void
    var autoFocus = false
    var allowsAutocorrection = true
    var contentType: NSTextContentType?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.cell = GlinkTextFieldCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        // AppKit forces drawsBackground off for roundedBezel. Round the filled field instead.
        field.bezelStyle = .squareBezel
        field.wantsLayer = true
        field.layer?.cornerRadius = 6
        field.layer?.masksToBounds = true
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.contentType = contentType
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if let cell = field.cell as? GlinkTextFieldCell {
            cell.editor.drop = drop
            cell.editor.isAutomaticSpellingCorrectionEnabled = allowsAutocorrection
        }
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != text { field.stringValue = text }
        if autoFocus && !context.coordinator.didRequestFocus {
            context.coordinator.didRequestFocus = true
            // Wait for SwiftUI to install the field in its window.
            DispatchQueue.main.async { [weak field] in
                guard let field, field.isEnabled else { return }
                field.window?.makeFirstResponder(field)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: (() -> Void)?
        var didRequestFocus = false
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { text.wrappedValue = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard let window = control.window else { return false }
            switch command {
            case #selector(NSResponder.insertTab(_:)):
                window.selectKeyView(following: control)
            case #selector(NSResponder.insertBacktab(_:)):
                window.selectKeyView(preceding: control)
            case #selector(NSResponder.insertNewline(_:)):
                onSubmit?()
            default:
                return false
            }
            return true
        }
    }
}
#endif
