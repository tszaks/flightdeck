import SwiftUI

// Keep a real, pre-laid-out field in the key view loop before the panel is shown.
final class QueryField: NSTextField, NSTextFieldDelegate {
    weak var model: Model?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let panel = window as? LauncherPanel {
            panel.queryField = self
            panel.initialFirstResponder = self
        }
    }
    func controlTextDidChange(_ notification: Notification) {
        if let model, model.query != stringValue {
            model.editField(stringValue)
        }
    }
    func sync(_ source: Model) {
        let changed = model !== source
        model = source
        if let editor = currentEditor() as? NSTextView {
            guard changed || !editor.hasMarkedText() else { return }
            if changed || editor.string != source.query {
                editor.string = source.query
                editor.setSelectedRange(NSRange(location: source.query.utf16.count, length: 0))
                editor.undoManager?.removeAllActions()
            }
        }
        if stringValue != source.query && currentEditor() == nil { stringValue = source.query }
    }
}

struct SearchInput: NSViewRepresentable {
    @ObservedObject var model: Model
    let placeholder: String
    func makeNSView(context: Context) -> QueryField {
        let field = QueryField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = field
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: QueryField, context: Context) {
        let size: CGFloat = model.awaitingAnswer ? 13 : CGFloat(model.preferences.textSize) + (model.inConversation || model.composingFirstMessage || model.tool?.exchange != nil ? 0 : 11)
        if field.font?.pointSize != size { field.font = NSFont.systemFont(ofSize:size) }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
        field.sync(model)
    }
}
