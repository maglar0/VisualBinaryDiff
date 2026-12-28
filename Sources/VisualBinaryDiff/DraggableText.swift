import AppKit
import SwiftUI

/// A copyable text field whose whole value can be dragged out as plain text
/// (used for the full path and the SHA-256 hash).
final class DraggableTextField: NSTextField, NSDraggingSource {
    var dragValue: String = ""
    var onDoubleClick: (() -> Void)?

    @objc private func copyValue() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(dragValue, forType: .string)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "Copy", action: #selector(copyValue), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2, let onDoubleClick = onDoubleClick {
            onDoubleClick()
            return
        }
        // Track the drag ourselves instead of handing mouseDown to
        // NSTextField: a selectable text field starts its field editor and
        // would drag the displayed (truncated) basename rather than the full
        // path/hash value. Copying is available through the copy button and
        // the context menu.
        let start = event.locationInWindow
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                return
            }
            if next.type == .leftMouseDragged {
                let point = next.locationInWindow
                if hypot(point.x - start.x, point.y - start.y) >= 3.0 {
                    beginValueDrag(with: next)
                    return
                }
            }
        }
    }

    private func beginValueDrag(with event: NSEvent) {
        let item = NSPasteboardItem()
        item.setString(dragValue, forType: .string)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        draggingItem.setDraggingFrame(bounds, contents: dragImage())
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    private func dragImage() -> NSImage {
        let image = NSImage(size: NSSize(width: max(1, bounds.width), height: max(1, bounds.height)))
        image.lockFocus()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 12),
            .foregroundColor: textColor ?? NSColor.labelColor
        ]
        (stringValue as NSString).draw(in: bounds, withAttributes: attributes)
        image.unlockFocus()
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }
}

struct DraggableText: NSViewRepresentable {
    let display: String
    let dragValue: String
    var fontSize: CGFloat = 12
    var weight: NSFont.Weight = .regular
    var monospaced: Bool = false
    var alignment: NSTextAlignment = .left
    var onDoubleClick: (() -> Void)? = nil
    var toolTip: String? = nil
    var textColor: NSColor? = nil

    func makeNSView(context: Context) -> DraggableTextField {
        let field = DraggableTextField(frame: .zero)
        field.isEditable = false
        field.isSelectable = false
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingMiddle
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.cell?.truncatesLastVisibleLine = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ view: DraggableTextField, context: Context) {
        if view.stringValue != display {
            view.stringValue = display
        }
        view.dragValue = dragValue
        view.font = monospaced
            ? NSFont.monospacedSystemFont(ofSize: fontSize, weight: weight)
            : NSFont.systemFont(ofSize: fontSize, weight: weight)
        view.textColor = textColor ?? NSColor.labelColor
        view.alignment = alignment
        view.onDoubleClick = onDoubleClick
        view.toolTip = toolTip ?? dragValue
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DraggableTextField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let width = proposal.width ?? intrinsic.width
        return CGSize(width: width, height: intrinsic.height)
    }
}
