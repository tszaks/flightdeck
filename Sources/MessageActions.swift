import AppKit
import ApplicationServices
import SQLite3

struct BubbleIdentity: Equatable {
    let body: String
    let outgoing: Bool
    let minute: String
    var attachment = false

    init(_ body:String, _ outgoing:Bool, _ minute:String) {
        self.body = body
        self.outgoing = outgoing
        self.minute = minute.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
    }

    init?(_ turn:ConversationTurn) {
        guard let message = turn.native, message.id > 0, message.retracted != true, message.delivery != "Scheduled", let stamp = message.date,
              message.files.isEmpty, turn.images.isEmpty else { return nil }
        let text = message.outgoing ? turn.question : turn.answer
        guard !text.isEmpty else { return nil }
        self.init(text, message.outgoing, Date(timeIntervalSince1970:stamp).formatted(date:.omitted,time:.shortened))
    }

    init?(attachment url:URL, turn:ConversationTurn) {
        guard let message = turn.native, message.id > 0, message.retracted != true,
              message.delivery != "Scheduled", let stamp = message.date,
              url.isFileURL, !url.pathExtension.isEmpty,
              turn.attachmentURLs.contains(url) else { return nil }
        self.init(url.lastPathComponent,message.outgoing,
                  Date(timeIntervalSince1970:stamp).formatted(date:.omitted,time:.shortened))
        attachment = true
    }

    static func match(_ target:Int, history:[Self], visible:[Self]) -> Int? {
        guard history.indices.contains(target) else { return nil }
        let wanted = history[target]
        guard !wanted.body.isEmpty, !wanted.minute.isEmpty,
              history.filter({ $0 == wanted }).count == 1,
              let index = visible.firstIndex(of:wanted), visible.lastIndex(of:wanted) == index else { return nil }
        for direction in [-1,1] {
            let a = target + direction, b = index + direction
            guard history.indices.contains(a), visible.indices.contains(b) else { continue }
            let neighbor = history[a]
            if neighbor == visible[b], !neighbor.attachment, neighbor.body.count >= 12,
               history.filter({$0 == neighbor}).count == 1, visible.filter({$0 == neighbor}).count == 1 {
                return index
            }
        }
        return nil
    }
}

extension ConversationTurn {
    func attachmentURL(_ part:NativeMessage.Part) -> URL? {
        if let i = part.photo, images.indices.contains(i) { return images[i] }
        if let i = part.file, let files = native?.files, files.indices.contains(i),
           let path = files[i].path { return URL(fileURLWithPath:path) }
        return nil
    }
    var attachmentURLs: [URL] { mediaParts.compactMap(attachmentURL) }
}

struct AttachmentTarget {
    let url: URL
    let standalone: Bool

    func describedFilename(_ description:String?,sender:String,time:String) -> String? {
        guard standalone, let description else { return nil }
        let name = url.lastPathComponent
        let head = sender + ", " + name + ", "
        guard description.hasPrefix(head) else { return nil }
        let detail = String(description.dropFirst(head.count))
        return [time,"1 image, " + time,"1 file, " + time,"1 attachment, " + time].contains(detail) ? name : nil
    }

    // A web preview can also expose an image and a Tapback command. A link
    // requires the exact local URL, never just a title that looks like a file.
    func matches(location:URL?, filename:String?, link:Bool) -> Bool {
        if let location {
            guard location.isFileURL, location.host?.isEmpty != false,
                  location.standardizedFileURL.path == url.standardizedFileURL.path else { return false }
            return filename == nil || filename == url.lastPathComponent || filename == url.path
        }
        return standalone && !link && (filename == url.lastPathComponent || filename == url.path)
    }
}

enum MessageAction: Equatable {
    var isReaction: Bool {
        switch self { case .tapback, .emoji, .tapbackDetails: return true; default: return false }
    }
    // Messages opens its own picker, recipient field or confirmation.
    var finishesInMessages: Bool { [.forward,.delete,.sticker].contains(self) }
    case tapback(String), tapbackDetails, reply, edit, undoSend, emoji, sendLater, forward, delete, sticker
    static let native = ["❤️":"Heart","👍":"Thumbs up","👎":"Thumbs down","😂":"Ha ha!","‼️":"Exclamation mark","❓":"Question mark"]
    func resolve(_ offered:[String]) -> String? {
        let names: [String]
        switch self {
        case .tapback(let glyph):
            guard let label = Self.native[glyph] else { return nil }
            names = [label]
        case .reply: names = ["Reply…","Reply...","Reply"]
        case .tapbackDetails: names = ["Tapback Details…","Tapback Details...","Tapback Details"]
        case .emoji: names = ["Add Emoji as Tapback"]
        case .sendLater: names = ["Send Later"]
        case .edit: names = ["Edit"]
        case .forward: names = ["Forward…","Forward..."]
        case .delete: names = ["Delete…","Delete..."]
        case .sticker: names = ["Attach Sticker…","Attach Sticker..."]
        case .undoSend: names = ["Undo Send"]
        }
        let matches = offered.filter(names.contains)
        return matches.count == 1 ? matches[0] : nil
    }

    func allowed(on item: NativeMessage, now: Date) -> Bool {
        guard item.id > 0, item.retracted != true, item.delivery != "Scheduled", let date = item.date else { return false }
        let age = now.timeIntervalSince1970 - date
        switch self {
        case .edit: return item.outgoing && (0..<900).contains(age)
        case .undoSend: return item.outgoing && (0..<120).contains(age)
        default: return true
        }
    }
}

// Act only on the native control itself. No synthesized keys, clicks by
// coordinate, clipboard writes or fallback actions on the newest message.
enum MessagesAccessibility {
    enum Outcome: Equatable { case invoked, replyPressed, staleReaction, permission, noTarget, unavailable, unknown, readOnly, occupied }
    struct Target {
        let app: NSRunningApplication
        let target: Int
        let history: [BubbleIdentity]
        let action: MessageAction
        let item: NativeMessage
        let recipient: String
        var draft: String? = nil
        var submitReply = false
        var attachment: AttachmentTarget? = nil
        var chat: Int? = nil
    }
    private static func string(_ element:AXUIElement,_ key:String) -> String? {
        Accessibility.value(element,key) as? String
    }
    private static func children(_ element:AXUIElement) -> [AXUIElement] {
        Accessibility.value(element,kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    private static func nodes(_ root:AXUIElement, depth:Int = 6) -> [AXUIElement] {
        var level = [root], all = [AXUIElement]()
        for _ in 0..<depth {
            if level.isEmpty || all.count + level.count > 160 { break }
            all += level
            level = level.flatMap { item in
                let id = string(item,kAXIdentifierAttribute)
                return id == "TranscriptCollectionView" || id == "ConversationList" ? [] : children(item)
            }
        }
        return all
    }
    private static func linkedWindow(_ request:Target) -> AXUIElement? {
        let app = AXUIElementCreateApplication(request.app.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.4)
        guard let windows = Accessibility.value(app,kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let candidates = windows.filter { window in
            guard let name = string(window,kAXTitleAttribute) else { return false }
            return (name == "Finn" || name == request.recipient) && string(window,kAXIdentifierAttribute) == "SceneWindow"
        }
        guard candidates.count == 1, let window = candidates.first,
              let title = string(window,kAXTitleAttribute) else { return nil }
        guard nodes(window).contains(where:{ string($0,kAXIdentifierAttribute) == "ConversationTitle" &&
            (string($0,kAXDescriptionAttribute) == title || string($0,kAXTitleAttribute) == title) }) else { return nil }
        return window
    }

    private static func locate(_ request: Target) -> AXUIElement? {
        guard let window = linkedWindow(request), let title = string(window,kAXTitleAttribute) else { return nil }
        let content = nodes(window,depth:10)
        let transcripts = content.filter { string($0,kAXIdentifierAttribute) == "TranscriptCollectionView" }
        guard transcripts.count == 1, let transcript = transcripts.first else { return nil }
        let (rows,controls) = visible(transcript,title:title,attachment:request.attachment)
        guard let index = BubbleIdentity.match(request.target,history:request.history,visible:rows) else { return nil }
        return controls[index]
    }
    private static func visible(_ transcript:AXUIElement,title:String,attachment:AttachmentTarget? = nil) -> (rows:[BubbleIdentity],controls:[AXUIElement]) {
        var rows = [BubbleIdentity](), controls = [AXUIElement]()
        for cell in children(transcript).prefix(100) {
            let subtree = nodes(cell,depth:5)
            let descriptions = subtree.compactMap { string($0,kAXDescriptionAttribute) }.filter {
                $0.hasPrefix("Your iMessage, ") || $0.hasPrefix(title + ", ")
            }
            // The cell and its nested group may describe the same bubble.
            // Require all descriptions to agree on the sender and minute.
            let senders = Set(descriptions.map { $0.hasPrefix("Your iMessage, ") })
            let times = Set(descriptions.compactMap { $0.components(separatedBy:", ").last })
            guard senders.count == 1, let mine = senders.first,
                  times.count == 1, let time = times.first else { continue }
            let texts = subtree.filter { string($0,kAXIdentifierAttribute) == "CKBalloonTextView" }
            if let attachment {
                let requiresURL = !texts.isEmpty || subtree.contains { string($0,kAXRoleAttribute) == "AXLink" }
                let matches = subtree.filter { node in
                    let role = string(node,kAXRoleAttribute)
                    guard role == kAXImageRole || string(node,kAXIdentifierAttribute) == "Sticker" else { return false }
                    let raw = Accessibility.value(node,kAXURLAttribute)
                    let url = (raw as? URL) ?? (raw as? String).flatMap { URL(string:$0) }
                    guard raw == nil || url != nil else { return false }
                    let name = string(node,"AXFilename") ?? attachment.describedFilename(
                        string(node,kAXDescriptionAttribute),sender:mine ? "Your iMessage" : title,time:time)
                    guard attachment.matches(location:url,filename:name,link:requiresURL) else { return false }
                    let actions = commands(node).offered
                    return actions.contains("Add Emoji as Tapback") || actions.contains("Heart")
                }
                if matches.count > 1 { return ([],[]) }
                if let match = matches.first {
                    var identity = BubbleIdentity(attachment.url.lastPathComponent,mine,time)
                    identity.attachment = true
                    rows.append(identity)
                    controls.append(match)
                    continue
                }
            }
            guard texts.count == 1, let control = texts.first,
                  let body = string(control,kAXValueAttribute), !body.isEmpty else { continue }
            rows.append(BubbleIdentity(body,mine,time))
            controls.append(control)
        }
        return (rows,controls)
    }
    private static func commands(_ target:AXUIElement) -> (names:[String],offered:[String]) {
        var actions:CFArray?
        guard AXUIElementCopyActionNames(target,&actions) == .success, let names = actions as? [String] else { return ([],[]) }
        let offered = names.map { name -> String in
            var value:CFString?
            if AXUIElementCopyActionDescription(target,name as CFString,&value) == .success,
               let description = value as String?, !description.isEmpty { return description }
            return name
        }
        return (names,offered)
    }

    static func available(_ request:Target) -> [MessageAction] {
        guard AXIsProcessTrusted(), request.app.bundleIdentifier == "com.apple.MobileSMS",
              !request.app.isTerminated, let control = locate(request) else { return [] }
        let choices = commands(control).offered
        return ([.reply,.edit,.emoji,.undoSend] + Model.tapbacks.map(MessageAction.tapback)).filter {
            $0.allowed(on:request.item,now:Date()) && $0.resolve(choices) != nil
        }
    }

    // Messages owns time selection and submission. The date popovers can
    // disagree with their editable segments, so never set individual digits.
    private static func scheduleField(_ request:Target, window:AXUIElement, expected:String) -> AXUIElement? {
        guard let current = linkedWindow(request), CFEqual(window,current),
              locate(request) != nil else { return nil }
        let content = nodes(current,depth:10)
        let entries = content.filter { string($0,kAXIdentifierAttribute) == "MessageEntryView" }
        guard entries.count == 1, let entry = entries.first else { return nil }
        let controls = nodes(entry)
        let fields = controls.filter { string($0,kAXIdentifierAttribute) == "messageBodyField" }
        guard fields.count == 1, let field = fields.first,
              ScheduleContext.matches(placeholder:string(field,kAXPlaceholderValueAttribute),
                  close:controls.contains(where:{ string($0,kAXIdentifierAttribute) == "xmark" }),
                  pickers:controls.filter({ string($0,kAXRoleAttribute) == "AXPopUpButton" }).count,
                  value:editorValue(field),expected:expected)
        else { return nil }
        return field
    }

    private static func openSchedule(_ request:Target) -> Outcome {
        guard let window = linkedWindow(request) else { return .noTarget }
        let content = nodes(window,depth:10)
        let entries = content.filter { string($0,kAXIdentifierAttribute) == "MessageEntryView" }
        guard entries.count == 1, let entry = entries.first else { return .noTarget }
        let fields = nodes(entry).filter { string($0,kAXIdentifierAttribute) == "messageBodyField" }
        guard fields.count == 1, let original = fields.first,
              string(original,kAXPlaceholderValueAttribute) == "iMessage",
              editorValue(original) == "",
              !content.contains(where:{ string($0,kAXDescriptionAttribute) == "Cancel edit" })
        else { return .occupied }
        let add = nodes(entry).filter {
            string($0,kAXRoleAttribute) == kAXButtonRole && string($0,kAXDescriptionAttribute) == "add"
        }
        guard add.count == 1,
              AXUIElementPerformAction(add[0], kAXPressAction as CFString) == .success else { return .unavailable }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval:0.04)
            guard let current = linkedWindow(request), CFEqual(current,window) else { return .noTarget }
            let items = nodes(window,depth:10).filter {
                string($0,kAXIdentifierAttribute) == "send_later" && string($0,kAXRoleAttribute) == kAXMenuItemRole
            }
            guard items.count == 1, let item = items.first else { continue }
            guard editorValue(original) == "", locate(request) != nil else { return .noTarget }
            guard AXUIElementPerformAction(item,kAXPressAction as CFString) == .success else { return .unknown }
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval:0.04)
                guard let field = scheduleField(request,window:window,expected:"") else { continue }
                return handoffDraft(request,field:field) { scheduleField(request,window:window,expected:$0) }
            }
            return .unknown
        }
        return .unavailable
    }

    private static func editorValue(_ field: AXUIElement) -> String? {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field,kAXValueAttribute as CFString,&raw)
        if status == .success { return (raw as? String) ?? (raw as? NSAttributedString)?.string }
        let count = (Accessibility.value(field,kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
        return status == .noValue && count == 0 ? "" : nil
    }

    // A successful accessibility action alone does not prove that Messages
    // entered the reply transcript. Never write to the ordinary composer.
    private static func replyField(_ request: Target, expected: String) -> AXUIElement? {
        guard request.history.indices.contains(request.target),
              let window = linkedWindow(request), let title = string(window,kAXTitleAttribute) else { return nil }
        let content = nodes(window,depth:10)
        let transcripts = content.filter { string($0,kAXIdentifierAttribute) == "TranscriptCollectionView" }
        let fields = content.filter { string($0,kAXIdentifierAttribute) == "messageBodyField" }
        guard transcripts.count == 1, let transcript = transcripts.first,
              fields.count == 1, let field = fields.first,
              let mode = string(transcript,kAXDescriptionAttribute),
              let placeholder = string(field,kAXPlaceholderValueAttribute),
              let value = editorValue(field),
              ReplyContext.matches(request.history[request.target], transcript:mode,
                  placeholder:placeholder,draft:value,bubbles:visible(transcript,title:title).rows,
                  expected:expected) else { return nil }
        return field
    }

    private static func handoffDraft(_ request: Target, field: AXUIElement,
                                     verify: (String) -> AXUIElement?) -> Outcome {
        guard let draft = request.draft, !draft.isEmpty else { return .invoked }
        var writable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field,kAXValueAttribute as CFString,&writable) == .success,
              writable.boolValue else { return .readOnly }
        guard let checked = verify(""), CFEqual(field,checked),
              editorValue(field) == "" else { return .noTarget }
        // Staging and submission are separate. Never synthesize a Return.
        guard AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,draft as CFString) == .success
        else { return .readOnly }
        guard let staged = verify(draft), CFEqual(staged,field) else { return .unknown }
        return .invoked
    }

    // Only the button inside the verified Reply composer can submit. If the
    // Mac has no such button, leave the staged text for review in Messages.
    private static func replyButton(_ request:Target, window:AXUIElement, field:AXUIElement) -> AXUIElement? {
        guard let draft = request.draft, !draft.isEmpty,
              let active = linkedWindow(request), CFEqual(active,window) else { return nil }
        let entries = nodes(active,depth:10).filter { string($0,kAXIdentifierAttribute) == "MessageEntryView" }
        guard entries.count == 1, let entry = entries.first else { return nil }
        let controls = nodes(entry)
        guard controls.contains(where:{ CFEqual($0,field) }) else { return nil }
        let buttons = controls.filter { string($0,kAXRoleAttribute) == kAXButtonRole }
        let labels = buttons.map { string($0,kAXDescriptionAttribute) ?? "" }
        guard let i = ReplyContext.sendIndex(labels),
              (Accessibility.value(buttons[i],kAXEnabledAttribute) as? Bool) == true,
              let checked = replyField(request,expected:draft), CFEqual(field,checked) else { return nil }
        return buttons[i]
    }

    private static func stageReply(_ request:Target, window:AXUIElement, field:AXUIElement) -> Outcome {
        let result = handoffDraft(request,field:field) { replyField(request,expected:$0) }
        guard result == .invoked, request.submitReply, let draft = request.draft else { return result }
        guard let send = replyButton(request,window:window,field:field) else {
            guard let verified = replyField(request,expected:draft), CFEqual(field,verified) else { return .unknown }
            return .invoked
        }
        guard let current = replyButton(request,window:window,field:field), CFEqual(send,current),
              editorValue(field)?.utf8.elementsEqual(draft.utf8) == true else { return .unknown }
        // A timeout can follow an accepted press. Only the new threaded row
        // confirms submission, regardless of the accessibility return code.
        _ = AXUIElementPerformAction(current,kAXPressAction as CFString)
        return .replyPressed
    }

    private struct Editor {
        let field: AXUIElement
        let send: AXUIElement
        let cancel: AXUIElement
    }

    private static func editControls(in window: AXUIElement) -> Editor? {
        let controls = nodes(window,depth:10)
        let groups = controls.filter { string($0,kAXIdentifierAttribute) == "Sticker" }
        guard groups.count == 1, let group = groups.first else { return nil }
        let fields = nodes(group).filter { string($0,kAXRoleAttribute) == kAXTextFieldRole }
        let buttons = controls.filter { string($0,kAXRoleAttribute) == kAXButtonRole }
        let cancel = buttons.filter { string($0,kAXDescriptionAttribute) == "Cancel edit" }
        let send = buttons.filter { string($0,kAXDescriptionAttribute) == "Send edit" }
        guard fields.count == 1, cancel.count == 1, send.count == 1 else { return nil }
        return Editor(field:fields[0],send:send[0],cancel:cancel[0])
    }

    // Messages uses a separate text field beside Cancel edit / Send edit.
    // Refuse both the regular chat composer and any pre-existing edit.
    private static func applyEdit(_ request:Target, window:AXUIElement, editor:Editor) -> Outcome {
        let original = request.history[request.target].body
        guard let replacement = request.draft, editorValue(editor.field)?.utf8.elementsEqual(original.utf8) == true,
              let active = linkedWindow(request), CFEqual(active,window),
              request.action.allowed(on:request.item,now:Date()) else { return .noTarget }
        var writable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(editor.field,kAXValueAttribute as CFString,&writable) == .success,
              writable.boolValue,
              AXUIElementSetAttributeValue(editor.field,kAXValueAttribute as CFString,replacement as CFString) == .success
        else { return .readOnly }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval:0.04)
            guard let current = linkedWindow(request), CFEqual(current,window),
                  let checked = editControls(in:current),
                  request.action.allowed(on:request.item,now:Date()),
                  let value = editorValue(checked.field) else { return .unknown }
            guard (Accessibility.value(checked.send,kAXEnabledAttribute) as? Bool) == true else { continue }
            guard NativeEditGate.canCommit(original:original,replacement:replacement,readback:value,
                                           cancel:CFEqual(checked.cancel,editor.cancel),
                                           send:CFEqual(checked.send,editor.send),
                                           unique:CFEqual(checked.field,editor.field)) else { return .unknown }
            // Only this action can commit. No ordinary Send, no Return, no retry.
            return AXUIElementPerformAction(checked.send,kAXPressAction as CFString) == .success ? .invoked : .unknown
        }
        return .unknown
    }

    private static func beginComposer(_ request:Target, control:AXUIElement) -> Outcome {
        let editing = request.action == .edit
        if editing {
            let original = request.history[request.target].body
            guard request.history.filter({ $0.outgoing && $0.body == original }).count == 1 else { return .noTarget }
        }
        guard let window = linkedWindow(request) else { return .noTarget }
        let content = nodes(window,depth:10)
        guard !content.contains(where: { string($0,kAXDescriptionAttribute) == "Cancel edit" }) else { return .occupied }
        let fields = content.filter { string($0,kAXIdentifierAttribute) == "messageBodyField" }
        guard fields.count == 1, let field = fields.first,
              string(field,kAXPlaceholderValueAttribute) == "iMessage",
              editorValue(field) == "" else { return .occupied }
        guard let target = locate(request), CFEqual(target,control) else { return .noTarget }
        if AXUIElementPerformAction(target,kAXShowMenuAction as CFString) == .success {
            for _ in 0..<12 {
                Thread.sleep(forTimeInterval:0.04)
                guard let current = linkedWindow(request), CFEqual(window,current) else { return .noTarget }
                let entries = nodes(window,depth:9).filter {
                    string($0,kAXRoleAttribute) == kAXMenuItemRole &&
                    string($0,kAXIdentifierAttribute) == (editing ? "edit" : "reply…") &&
                    string($0,kAXTitleAttribute) == (editing ? "Edit" : "Reply…")
                }
                if entries.count == 1, let item = entries.first {
                    guard let check = locate(request), CFEqual(check,target) else { return .noTarget }
                    guard AXUIElementPerformAction(item,kAXPressAction as CFString) == .success else { return .unknown }
                    break
                }
            }
        } else {
            let (names,labels) = commands(target)
            guard let name = request.action.resolve(labels), let index = labels.firstIndex(of:name),
                  !["AXPress","AXConfirm","AXDelete","AXCancel"].contains(names[index]),
                  AXUIElementPerformAction(target,names[index] as CFString) == .success else { return .unavailable }
        }
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval:0.06)
            if editing {
                if let editor = editControls(in:window) { return applyEdit(request,window:window,editor:editor) }
                continue
            }
            if let field = replyField(request,expected:"") {
                let result = stageReply(request,window:window,field:field)
                if result == .invoked { _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString) }
                return result
            }
        }
        return .noTarget
    }

    // Selecting an already active Tapback removes it. Refuse an old picker
    // if a change from another device could reverse the intended operation.
    static func reactionIsCurrent(in file: URL, chat:Int, row:Int, revision:Int64) -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return false }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = """
            SELECT (
                SELECT coalesce(max(r.rowid),0) FROM message r
                JOIN chat_message_join j ON j.message_id=r.rowid
                WHERE j.chat_id=?1 AND r.is_from_me=1 AND r.associated_message_type BETWEEN 2000 AND 3999
                AND substr(r.associated_message_guid,instr(r.associated_message_guid,'/')+1)=m.guid
            ) FROM message m JOIN chat_message_join c ON c.message_id=m.rowid
            WHERE c.chat_id=?1 AND m.rowid=?2 AND coalesce(m.date_retracted,0)=0
            """
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK,
              sqlite3_bind_int64(query,1,Int64(chat)) == SQLITE_OK,
              sqlite3_bind_int64(query,2,Int64(row)) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { return false }
        return sqlite3_column_int64(query,0) == revision
    }

    static func perform(_ request:Target) -> Outcome {
        guard AXIsProcessTrusted() else { return .permission }
        guard request.app.bundleIdentifier == "com.apple.MobileSMS", !request.app.isTerminated else { return .noTarget }
        guard let target = locate(request) else { return .noTarget }
        if request.action == .reply || (request.action == .edit && request.draft != nil) {
            return beginComposer(request,control:target)
        }
        if request.action == .sendLater { return openSchedule(request) }
        let (names,offered) = commands(target)
        guard let choice = request.action.resolve(offered), let i = offered.firstIndex(of:choice),
              !["AXPress","AXShowMenu","AXCancel","AXConfirm","AXDelete"].contains(names[i]) else { return .unavailable }
        guard let current = locate(request), CFEqual(target,current), request.action.allowed(on:request.item,now:Date())
        else { return .noTarget }
        let verified = commands(current)
        guard request.action.resolve(verified.offered) == choice,
              let j = verified.offered.firstIndex(of:choice), verified.names[j] == names[i] else { return .unavailable }
        if case .tapback = request.action {
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
            guard let chat = request.chat, let revision = request.item.reactionRevision,
                  reactionIsCurrent(in:file,chat:chat,row:request.item.id,revision:revision) else { return .staleReaction }
        }
        guard AXUIElementPerformAction(current,names[i] as CFString) == .success else { return .unknown }
        if request.action == .edit || request.action == .emoji || request.action == .tapbackDetails || request.action.finishesInMessages,
           let window = linkedWindow(request) {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        return .invoked
    }
}

extension Model {
    var canScheduleText: Bool {
        viaMessages && nativeChat != nil && !hidden && canAttach && !hasAttachment &&
            shelf?.marked.isEmpty != false && replies == nil && edit == nil && !performingNativeAction &&
            (query.isEmpty || replying)
    }

    func scheduleInMessages() {
        guard canScheduleText else { return }
        let turns = transcript + [currentExchange]
        guard let last = turns.last(where:{ BubbleIdentity($0) != nil }) else { attachmentError("Open Finn’s conversation in Messages first."); return }
        let draft = query
        if shelf != nil { closeShelf() }
        nativeAction(.sendLater,turn:last,draft:draft)
    }

    func nativeAction(_ action:MessageAction, turn:ConversationTurn, draft:String? = nil, submitReply:Bool = false,
                      attachmentURL:URL? = nil) {
        guard viaMessages, nativeChat != nil, let item = turn.native, let address = linkedAddress,
              !performingNativeAction else { return }
        if action.isReaction && sendingReaction.contains(turn.id) { return }
        guard action.allowed(on:item,now:Date()) else {
            attachmentError("This message is no longer eligible for that action.")
            return
        }
        let standalone = turn.mediaParts.count == 1 && turn.question.isEmpty && turn.answer.isEmpty
        let selected = attachmentURL ?? ((action.isReaction || action.finishesInMessages) && standalone ? turn.attachmentURLs.first : nil)
        let attachment = selected.map { AttachmentTarget(url:$0,standalone:standalone) }
        if let selected {
            guard action.isReaction || action.finishesInMessages, BubbleIdentity(attachment:selected,turn:turn) != nil else { return }
        }
        let timeline = transcript + [currentExchange]
        let identities = timeline.compactMap { entry -> (UUID,Int?,BubbleIdentity)? in
            if let selected, let url = entry.attachmentURLs.first(where:{ $0.lastPathComponent == selected.lastPathComponent }),
               let identity = BubbleIdentity(attachment:url,turn:entry) {
                return (entry.id,entry.native?.id,identity)
            }
            return BubbleIdentity(entry).map { (entry.id,entry.native?.id,$0) }
        }
        guard let index = identities.firstIndex(where:{ $0.0 == turn.id && $0.1 == item.id }),
              let app = messagesApplication()
        else { attachmentError("Open Finn’s conversation in Messages first."); return }
        if let selected {
            guard let current = timeline.first(where:{ $0.id == turn.id && $0.native?.id == item.id }),
                  current.mediaParts == turn.mediaParts,
                  current.attachmentURLs.filter({ $0 == selected }).count == 1,
                  identities[index].2 == BubbleIdentity(attachment:selected,turn:turn),
                  identities.filter({ $0.2 == identities[index].2 }).count == 1 else {
                attachmentError("Can’t verify this attachment. Check it in Messages.")
                return
            }
        }
        let receipt = action == .reply ? replyAttempt(for:turn,draft:draft) : nil
        if action == .reply, draft != nil {
            guard receipt != nil, identities[index].2 == BubbleIdentity(turn) else {
                attachmentError("The original message changed. Check the thread in Messages.")
                return
            }
        }
        let target = MessagesAccessibility.Target(app:app,target:index,history:identities.map { $0.2 },
            action:action,item:item,recipient:address,draft:draft,submitReply:submitReply && receipt != nil,
            attachment:attachment,chat:nativeChat)
        transferringSchedule = action == .sendLater
        performingNativeAction = true
        let nativeChatID = nativeChat
        let perform = performMessageAction
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = perform(target)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.transferringSchedule = false
                self.performingNativeAction = false
                if action == .sendLater {
                    guard self.canScheduleText, self.shelf == nil, self.nativeChat == nativeChatID,
                          self.linkedAddress == address, let draft, self.query.utf8.elementsEqual(draft.utf8)
                    else { return }
                    if result == .invoked { self.editField("") }
                }
                if let receipt {
                    guard self.nativeChat == nativeChatID, self.linkedAddress == address else { return }
                    if result == .replyPressed || result == .unknown {
                        self.checkReply(receipt,uncertain:result == .unknown)
                        return
                    }
                    if result == .invoked { self.acceptReplyDraft(receipt.text,for:item.id) }
                    guard self.replies?.anchor == item.id, !self.hidden else { return }
                }
                switch result {
                case .replyPressed: return
                case .invoked:
                    if action == .edit, let draft {
                        self.checkEdit(item,replacement:draft)
                        return
                    }
                    self.warning = self.settingsWarning
                    if case .tapback(let glyph) = action, self.nativeChat == nativeChatID {
                        self.checkTapback(turn,glyph:glyph,url:selected)
                    }
                    if action == .reply || action == .edit || action == .emoji || action == .tapbackDetails || action == .sendLater || action.finishesInMessages {
                        self.finishNativeAction(app)
                    }
                case .staleReaction: self.attachmentError("Couldn’t verify your current Tapback. Check Messages before trying again.")
                case .readOnly: self.attachmentError("Messages won’t accept the draft. Finish in Messages.")
                case .occupied: self.attachmentError("Finish the existing draft in Messages first.")
                case .permission: self.attachmentError("Allow Accessibility for Flightdeck in System Settings.")
                case .noTarget:
                    self.attachmentError(attachment == nil ? "Can’t verify that bubble. Open Finn in Messages and scroll to it."
                        : "Can’t verify this attachment. Press ⌘M to react in Messages.")
                case .unavailable: self.attachmentError("Messages doesn’t offer that action on this bubble.")
                case .unknown:
                    if action == .edit && draft != nil { self.editUnconfirmed() }
                    else { self.attachmentError("Check Messages before trying again.") }
                }
            }
        }
    }
}

enum ScheduleContext {
    static func matches(placeholder:String?, close:Bool, pickers:Int, value:String?, expected:String) -> Bool {
        guard placeholder == "Send Later", close, pickers == 2, let value else { return false }
        return value.utf8.elementsEqual(expected.utf8)
    }
}

enum ReplyContext {
    static func sendIndex(_ labels:[String]) -> Int? {
        let matches = labels.indices.filter { ["Send","Send reply","Send Reply"].contains(labels[$0]) }
        return matches.count == 1 ? matches[0] : nil
    }

    static func matches(_ target:BubbleIdentity,transcript:String,placeholder:String,
                        draft:String,bubbles:[BubbleIdentity],expected:String = "") -> Bool {
        transcript == "Reply transcript" && placeholder == "Reply" && draft.utf8.elementsEqual(expected.utf8) &&
            bubbles.filter { $0 == target }.count == 1
    }
}

enum NativeEditGate {
    static func canCommit(original:String,replacement:String,readback:String,
                          cancel:Bool,send:Bool,unique:Bool) -> Bool {
        cancel && send && unique && !original.isEmpty &&
            !replacement.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            !replacement.utf8.elementsEqual(original.utf8) && replacement.utf8.elementsEqual(readback.utf8)
    }
}
