import AppKit

struct LauncherGesture {
    enum Action { case toggle, message }
    private var first: TimeInterval?
    private var down = false

    mutating func event(pressed: Bool, at time: TimeInterval) -> Action? {
        guard pressed else { down = false; return nil }
        guard !down else { return nil }
        down = true
        if let first, (0...0.45).contains(time - first) {
            self.first = nil
            return .message
        }
        first = time
        return .toggle
    }
}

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
    private var refreshingApps = false
    func watchApplications(roots: [String] = Search.applicationRoots, interval: TimeInterval = 30) -> Timer {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard !self.refreshingApps else { return }
            self.refreshingApps = true
            DispatchQueue.global(qos: .utility).async {
                let hits = Search.applications(roots: roots) + Search.settings
                let index = hits.map(Search.Entry.init)
                DispatchQueue.main.async {
                    self.refreshingApps = false
                    guard timer.isValid, self.active.index.map(\.hit) != hits else { return }
                    for model in self.models {
                        model.index = index
                        if model.finnFallback { model.search(model.query) }
                    }
                }
            }
        }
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
        copy.transcript = source.transcript
        copy.question = source.question
        copy.answer = source.answer
        copy.answerOffset = source.answerOffset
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
    private weak var lastConversation: Model?

    func reopenSearch() {
        lastConversation = active
        newTask()
    }

    private(set) weak var thread: Model?

    private let bookmark = "FinnThreadSession"
    func rememberThread(_ model: Model) {
        guard thread === model, !model.sharedHome, let session = model.session else { return }
        model.defaults?.set(session, forKey: bookmark)
    }

    // Only an explicit double press pins a conversation. Search drafts and
    // pending decisions never become outgoing messages.
    func messageFinn() {
        let saved = active.defaults?.string(forKey: bookmark)
        let useProfile = local.messagesReader != nil
        let destination: Model
        if let thread, models.contains(where: { $0 === thread }) {
            destination = thread
        } else if useProfile || saved != nil {
            destination = blankTask()
        } else if active.inConversation && (active.running || active.session != nil) {
            destination = active
        } else if let lastConversation, lastConversation.canFollowUp,
                  models.contains(where: { $0 === lastConversation }) {
            destination = lastConversation
        } else {
            destination = blankTask()
        }
        thread = destination
        if active !== destination || active.tool != nil || destination.hidden { select(destination) }
        if destination.query.isEmpty && !destination.running && destination.control == nil {
            destination.replying = true
            destination.search("")
        }
        if destination.viaMessages, destination.nativeChat != nil, let session = destination.session {
            destination.restoreThread(session,before:destination.pageBoundary,refresh:true)
        } else if useProfile, destination.session == nil, let position = destination.savedReadingPosition {
            destination.restoreThread("",before:position.boundary,position:position)
        } else if destination.sharedHome || destination.session == nil && (useProfile || saved != nil) {
            destination.restoreThread(saved ?? "")
        } else {
            rememberThread(destination)
        }
        destination.resize()
    }

    func newTask() {
        if let blank = models.first(where: { $0 !== thread && $0.question.isEmpty && !$0.running && $0.draftText.isEmpty && $0.pausedDraft.isEmpty && $0.attachment == nil && $0.target == nil }) {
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
        model.apply(active.preferences, warning: active.settingsWarning)
        connect(model)
        models.insert(model, at: 0)
        return model
    }
    func preserveDraft(_ text:String, intent:DraftIntent, from source:Model) {
        let draft = blankTask()
        draft.pausedDraft = text
        draft.pausedIntent = intent
        if active === source { select(draft) }

    }
    func select(_ model: Model) {
        if active !== model {
            model.picks.merge(active.picks, uniquingKeysWith: max)
            if !active.hidden {
                active.pausedDraft = active.control == nil ? active.draftText : ""
                active.hide(switching:true)
            }
            active.resize = {}
            active.dismiss = {}
            active = model
            display(model)
        }
        model.parentTool = nil
        if model.tool != nil { model.closeTool() }
        model.reopen(fromLauncher: false)
        if !model.pausedDraft.isEmpty {
            model.restoreDraft(model.pausedDraft)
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
        let previousThread = thread
        if previousThread == nil { active.defaults?.removeObject(forKey:Model.positionKey) }
        archived.removeAll()
        models.removeAll { $0 !== active && !$0.running && $0.outbox.isEmpty && $0.control == nil && $0.pausedDraft.isEmpty && $0.attachment == nil && $0.target == nil }
        if let previousThread, !models.contains(where: { $0 === previousThread }) {
            active.defaults?.removeObject(forKey: bookmark)
            active.defaults?.removeObject(forKey:Model.positionKey)
            thread = nil
        }
        update()
    }
}

struct Attachment {
    let label: String
    let content: String
    var stagedImage: TrayAsset?
    var temporary: URL? { stagedImage?.url }
    var trayReferences = Set<TrayAsset>()
    var symbol = "text.quote"
    var captures: [TrayAsset] = []
    var chosenPhotos: [TrayAsset] = []
    var ownedFiles = Set<TrayAsset>()
    var temporaryFiles: Set<TrayAsset> {
        guard let stagedImage else { return ownedFiles }
        return ownedFiles.union([stagedImage])
    }
    func remove() {
        for file in temporaryFiles where file.current {
            try? FileManager.default.removeItem(at:file.url)
        }
    }
}

extension Model {
    func previewMessages() {
        guard let desk, let read = local.messagesReader else { return }
        if tool?.key == "tasks" { desk.newTask() }
        else if tool?.key != "messages" || tool?.exchange != nil { return }
        let owner = desk.active
        owner.warning = owner.settingsWarning
        let preview = Tool(key:"messages",title:"Continue from Messages",message:"Checking Finn’s local history…")
        owner.tool = preview
        owner.toolIndex = 0
        owner.resize()
        read { [weak owner] value in
            guard let owner, owner.tool?.id == preview.id else { return }
            guard let value else {
                owner.tool?.message = "No complete exchange available. Check Finn’s home chat and press ⌘R to retry."
                return
            }
            owner.tool?.exchange = value
            owner.tool?.message = ""
            owner.resize()
        }
    }

    func showTasks() {
        guard let desk else { return }
        var items = [ToolItem(title: "New search", detail: "⌘N", symbol: "plus") { $0.desk?.newTask() }]
        for model in desk.models where model.sharedHome || !model.question.isEmpty || !model.pausedDraft.isEmpty || model.attachment != nil || model.target != nil {
            let title = model.sharedHome ? "Finn" : model.question.isEmpty ? "Draft · "+String((model.attachment?.label ?? model.target?.lastPathComponent ?? model.pausedDraft).prefix(60)) : model.question
            items.append(
                ToolItem(
                    title: title, detail: model.status,
                    symbol: model.running
                        ? "ellipsis.circle" : model.control != nil ? "exclamationmark.bubble" : "checkmark.circle"
                ) { [weak model] owner in
                    if let model {
                        if owner.desk?.thread === model { owner.desk?.messageFinn() }
                        else { owner.desk?.select(model) }
                    }
                })
        }
        if local.messagesReader != nil {
            items.append(ToolItem(title:"Message Finn", detail:"Open shared conversation",symbol:"bubble.left") {
                $0.desk?.messageFinn()
            })
            items.append(ToolItem(title:"Preview Messages", detail:"Copy last exchange into a separate request",symbol:"message") {
                $0.previewMessages()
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
        if viaMessages, let value, !value.messageFiles.isEmpty {
            appendMessageFiles(value)
            return
        }
        attachment?.remove()
        attachment = value
        target = nil
        let draft = savedDraft
        savedDraft = ""
        tool = nil
        if query.isEmpty && !draft.isEmpty { query = draft }
        refreshAttachment()
    }

    func attachSelection() {
        guard canAttach else { return }
        guard let front = desk?.front, AXIsProcessTrusted() else {
            attachmentError("Allow Accessibility in Privacy & Security to share a selection.")
            return
        }
        let revision = generation
        let pid = front.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = SelectionSource.read(pid)
            DispatchQueue.main.async {
                guard let self, self.canAttach, self.generation == revision, !front.isTerminated else { return }
                guard let text else {
                    self.shelf?.offersSelection = false
                    self.attachmentError("Select up to 32 KB of text in the other app, or paste it here.")
                    return
                }
                self.attach(Attachment(label: String(text.prefix(60)), content: text))
            }
        }
    }

    func contextMenu() {
        guard canAttach else { return }
        toggleShelf()
    }

    func attachImage(_ board:NSPasteboard) {
                guard let image = NSImage(pasteboard: board), let data = image.tiffRepresentation,
                    let bitmap = NSBitmapImageRep(data: data),
                    let png = bitmap.representation(using: .png, properties: [:])
                else {
                    attachmentError("Copy a screenshot with Control–Shift–Command–4 first.")
                    return
                }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
                guard
                    FileManager.default.createFile(
                        atPath: file.path, contents: png, attributes: [.posixPermissions: 0o600])
                else {
                    attachmentError("Can’t prepare the image.")
                    return
                }
                guard let snapshot = TrayAsset.snapshot(file) else {
                    attachmentError("Can’t verify the pasted image. Please try again.")
                    return
                }
                attach(
                    Attachment(
                        label: "Screenshot · \(bitmap.pixelsWide) × \(bitmap.pixelsHigh)",
                        content: "Read this attached image at " + file.path, stagedImage: snapshot))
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
        tool = nil
        search("")
        warning = store.value.shortcuts[key] == item ? "Saved · " + key : "Use a short word for the shortcut."
        resize()
    }
}

enum SelectionSource {
    private static func focused(_ pid:pid_t) -> AXUIElement? {
        guard pid != getpid(), AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let raw = Accessibility.value(app,kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let field = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(field,0.15)
        guard Accessibility.value(field,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
        return field
    }

    // Opening Tray checks availability without fetching the selected content.
    static func available(_ pid:pid_t) -> Bool {
        guard let field = focused(pid),
              let raw = Accessibility.value(field,kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        return AXValueGetValue(raw as! AXValue,.cfRange,&range) && (1...32000).contains(range.length)
    }

    static func read(_ pid:pid_t) -> String? {
        guard let field = focused(pid),
              let text = Accessibility.value(field,kAXSelectedTextAttribute) as? String,
              text.utf8.count <= 32000, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
