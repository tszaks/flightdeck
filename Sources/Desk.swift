import AppKit

// A separate model per conversation keeps a late answer from replacing another task.
final class Desk {
    let local = LocalState()
    var models = [Model]()
    var active: Model
    var display: (Model) -> Void = { _ in }
    var indicator: (String, String) -> Void = { _, _ in }
    var front: NSRunningApplication?
    init(_ model: Model) {
        active = model
        models = [model]
        connect(model)
        local.changed = { [weak self] in self?.update() }
    }
    func connect(_ model: Model) {
        model.desk = self
        model.local = local
        model.activity = { [weak self] in self?.update() }
    }
    // Preserve completed turns locally when the current model starts another one.
    // Snapshots never carry a live session, approval, or file attachment.
    private var archived = [Model]()
    func archive(_ source: Model) {
        guard !source.running, source.control == nil, source.status == "Finn", !source.answer.isEmpty else { return }
        let copy = Model(index:[],backend:source.backend,files:source.files is MetadataFiles ? MetadataFiles() : source.files,defaults:source.defaults)
        copy.settingsStore = source.settingsStore
        copy.index = source.index
        copy.apply(source.preferences,warning:"")
        copy.question = source.question
        copy.answer = source.answer
        copy.card = source.card
        copy.checked = source.checked
        copy.links = source.links
        copy.status = "Saved result"
        connect(copy)
        models.append(copy)
        archived.append(copy)
        if archived.count > 20 {
            let expired = archived.removeFirst()
            models.removeAll { $0 === expired && $0 !== active && $0.status == "Saved result" }
        }
    }
    func newTask() {
        if let blank = models.first(where: { $0.question.isEmpty && !$0.running && $0.draftText.isEmpty && $0.pausedDraft.isEmpty && $0.attachment == nil && $0.target == nil }) {
            select(blank)
            return
        }
        select(blankTask())
    }
    private func blankTask() -> Model {
        let model = Model(
            index: [], backend: active.backend,
            files: active.files is MetadataFiles ? MetadataFiles() : active.files, defaults: active.defaults)
        model.index = active.index
        model.settingsStore = active.settingsStore
        model.apply(active.preferences, warning: active.warning)
        connect(model)
        models.insert(model, at: 0)
        return model
    }
    func preserveDraft(_ text:String,from source:Model) {
        let draft = blankTask()
        draft.pausedDraft = text
        if active === source { select(draft) }

    }
    func select(_ model: Model) {
        if active !== model {
            model.picks.merge(active.picks, uniquingKeysWith: max)
            active.pausedDraft = active.control == nil ? active.draftText : ""
            active.hide(switching:true)
            active.resize = {}
            active.dismiss = {}
            active = model
            display(model)
        }
        model.closeTool()
        model.reopen()
        if !model.pausedDraft.isEmpty {
            model.search(model.pausedDraft)
            model.pausedDraft = ""
        }
        update()
    }
    func update() {
        let waiting = models.filter { $0.control != nil }.count
        let running = models.filter(\.running).count
        let ready = models.filter(\.unread).count
        let symbol: String
        if waiting > 0 {
            symbol = "exclamationmark.bubble"
        } else if running > 0 {
            symbol = "ellipsis.circle"
        } else if ready > 0 {
            symbol = "checkmark.circle"
        } else if let end = local.until {
            symbol = end <= Date() ? "alarm.fill" : "timer"
        } else {
            symbol = "magnifyingglass"
        }
        indicator(symbol, "\(running) running · \(waiting) waiting · \(ready) ready")
        if active.tool?.key == "clipboard" { active.showClips() }
        if active.tool?.key == "tasks" { active.showTasks() }
    }
    func clearFinished() {
        archived.removeAll()
        models.removeAll { $0 !== active && !$0.running && $0.control == nil && $0.pausedDraft.isEmpty && $0.attachment == nil && $0.target == nil }
        update()
    }
}

struct Attachment {
    let label: String
    let content: String
    var temporary: URL?
    func remove() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }
}

extension Model {
    func showTasks() {
        guard let desk else { return }
        var items = [ToolItem(title: "New search", detail: "⌘N", symbol: "plus") { $0.desk?.newTask() }]
        for model in desk.models where !model.question.isEmpty || !model.pausedDraft.isEmpty || model.attachment != nil || model.target != nil {
            let title = model.question.isEmpty ? "Draft · "+String((model.attachment?.label ?? model.target?.lastPathComponent ?? model.pausedDraft).prefix(60)) : model.question
            items.append(
                ToolItem(
                    title: title, detail: model.status,
                    symbol: model.running
                        ? "ellipsis.circle" : model.control != nil ? "exclamationmark.bubble" : "checkmark.circle"
                ) { [weak model] owner in
                    if let model { owner.desk?.select(model) }
                })
        }
        if desk.models.count > 1 {
            items.append(
                ToolItem(title: "Clear other finished tasks", symbol: "trash") { $0.desk?.clearFinished() })
        }
        tool?.items = items
        if toolIndex >= items.count { toolIndex = 0 }
    }

    func attach(_ value: Attachment?) {
        attachment?.remove()
        attachment = value
        tool = nil
        search(savedDraft)
        savedDraft = ""
        resize()
    }

    func attachSelection() {
        guard !running,control == nil,target == nil else { return }
        contextMenu()
        tool?.items.first?.perform(self)
    }

    func contextMenu() {
        guard control == nil, !running, target == nil else { return }
        savedDraft = query
        openTool("attach")
    }

    func showAttachments() {
        let front = desk?.front
        let name = front?.localizedName ?? "front app"
        tool?.message = "Only the item you choose will be included with your next question."
        tool?.items = [
            ToolItem(title: "Selected text", detail: name, symbol: "text.cursor") { model in
                guard let front, AXIsProcessTrusted() else {
                    model.tool?.message = "Allow Accessibility in Privacy & Security to share a selection."
                    return
                }
                let app = AXUIElementCreateApplication(front.processIdentifier)
                guard let raw = Accessibility.value(app, kAXFocusedUIElementAttribute),
                    CFGetTypeID(raw) == AXUIElementGetTypeID()
                else {
                    model.tool?.message = "No focused text found."
                    return
                }
                let element = raw as! AXUIElement
                guard Accessibility.value(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                    let text = Accessibility.value(element, kAXSelectedTextAttribute) as? String, !text.isEmpty,
                    text.utf8.count <= 32000
                else {
                    model.tool?.message = "Select up to 32 KB of non-private text in the other app."
                    return
                }
                model.attach(
                    Attachment(
                        label: "\(name) · \(text.count) characters · " + String(text.prefix(60)), content: text))
            },
            ToolItem(title: "Active window title", detail: name, symbol: "macwindow") { model in
                guard let front, AXIsProcessTrusted(),
                    let raw = Accessibility.value(
                        AXUIElementCreateApplication(front.processIdentifier), kAXFocusedWindowAttribute),
                    CFGetTypeID(raw) == AXUIElementGetTypeID(),
                    let title = Accessibility.value(raw as! AXUIElement, kAXTitleAttribute) as? String
                else {
                    model.tool?.message = "Window unavailable. Check Accessibility access."
                    return
                }
                model.attach(Attachment(label: name + " · " + title, content: name + " · " + title))
            },
            ToolItem(title: "App name", detail: name, symbol: "app") { model in
                if front != nil { model.attach(Attachment(label: name, content: name)) }
            },
            ToolItem(title: "File or folder from clipboard", symbol: "doc") { model in
                guard
                    let url = NSPasteboard.general.readObjects(
                        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL
                else {
                    model.tool?.message = "Copy a file or folder in Finder first."
                    return
                }
                model.attach(Attachment(label: url.path, content: url.path))
            },
            ToolItem(title: "Screenshot from clipboard", symbol: "photo") { model in
                guard let image = NSImage(pasteboard: .general), let data = image.tiffRepresentation,
                    let bitmap = NSBitmapImageRep(data: data),
                    let png = bitmap.representation(using: .png, properties: [:])
                else {
                    model.tool?.message = "Copy a screenshot with Control–Shift–Command–4 first."
                    return
                }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
                guard
                    FileManager.default.createFile(
                        atPath: file.path, contents: png, attributes: [.posixPermissions: 0o600])
                else {
                    model.tool?.message = "Can’t prepare the image."
                    return
                }
                model.attach(
                    Attachment(
                        label: "Screenshot · \(bitmap.pixelsWide) × \(bitmap.pixelsHigh)",
                        content: "Read this attached image at " + file.path, temporary: file))
            },
        ]
    }

    func saveShortcut(_ raw: String) {
        guard let store = settingsStore, store.warning.isEmpty else {
            warning = "Settings unavailable."
            resize()
            return
        }
        var key = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasPrefix("my ") { key = String(key.dropFirst(3)) }
        key = key.split(whereSeparator: { $0.isWhitespace }).joined(separator: "-")
        guard store.value.shortcuts[key] == nil else {
            warning = "That shortcut already exists."
            resize()
            return
        }
        let item: Shortcut
        if let lastTool {
            item = Shortcut(kind: .tool, value: lastTool)
        } else if !question.isEmpty && canSave && control == nil && !running
            && LocalState.eligible(question, types: [])
        {
            item = Shortcut(kind: .finn, value: question)
        } else {
            warning = "Run a tool or ask a standalone question first."
            resize()
            return
        }
        var prefs = store.value
        prefs.shortcuts[key] = item
        store.save(prefs)
        warning = store.value.shortcuts[key] == item ? "Saved · " + key : "Use a short word for the shortcut."
        tool = nil
        search("")
    }
}
