import SwiftUI
import Quartz
import UniformTypeIdentifiers

struct Preview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {}
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
import Carbon.HIToolbox

struct DelayedSpinner: View {
    @State private var visible = false
    var body: some View {
        ProgressView().controlSize(.small).opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for:.milliseconds(180))
                if !Task.isCancelled { visible = true }
            }
    }
}

// Keep a neutral base under the accent so very light or dark custom colors
// still identify the selected row. The Return glyph is a second, noncolor cue.
private struct SelectionSurface: ViewModifier {
    let selected: Bool
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        content.foregroundStyle(.primary)
            .background {
                if selected {
                    shape.fill(.primary.opacity(scheme == .dark ? 0.13 : 0.085))
                        .overlay { shape.fill(tint.opacity(scheme == .dark ? 0.15 : 0.12)) }
                        .overlay {
                            if contrast == .increased || differentiate {
                                shape.strokeBorder(.primary.opacity(0.7), lineWidth: 1.5)
                            }
                        }
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    func launcherSelection(_ selected: Bool, tint: Color) -> some View {
        modifier(SelectionSurface(selected: selected, tint: tint))
    }
}

private struct FirstLaunchHints: View {
    let shortcut: String
    let finnAvailable: Bool

    var body: some View {
        HStack(spacing: 20) {
            HStack(spacing: 7) {
                Image(nsImage: Brand.mark).accessibilityHidden(true)
                Text(product).fontWeight(.medium)
                Text(shortcut)
            }
            Spacer(minLength: 4)
            Text("Tray  ⌘J")
            if finnAvailable {
                Text("Send to Finn  ⇥").accessibilityLabel("Tab sends to Finn")
            } else {
                Text("Type “tools” to explore")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 24)
        .frame(height: 42)
    }
}

struct LauncherView: View {
    @ObservedObject var model: Model
    private func focusInput() { NotificationCenter.default.post(name:.focusSearch,object:nil) }

    @State private var dragActive = false
    var placeholder: String {
        if model.inConversation && model.running { return "" }
        if model.tool?.key == "messages" { return "Follow up in Flightdeck" }
        if model.findMode { return "Search everywhere" }
        if model.tool?.key == "weather" { return "City" }
        if let tool = model.tool {
            if tool.key.hasPrefix("weather ") { return "Another city" }
            return "Filter " + tool.title.lowercased()
        }
        if model.hasAttachment { return model.viaMessages ? "Add a caption" : "What would you like to know?" }
        if model.inConversation || model.replying { return model.viaMessages ? "iMessage Finn" : "Message Finn" }
        if model.showsFirstLaunchHints { return "Search your Mac" }
        return model.canFollowUp ? "Message Finn" : "Search"
    }

    var body: some View {
        if let search = model.messageFind {
            ConversationFinder(model:model,state:search)
                .task(id:model.visibleMessages) { await model.watchVisibleMessages() }
        } else if let draft = model.edit {
            SentMessageEditor(model:model,draft:draft)
                .task(id:model.watchedSession) { await model.watchReplies() }
        } else {
            panelBody
        }
    }

    private var panelBody: some View {
        let composing = model.composingFirstMessage
        let chat = model.inConversation || model.tool?.exchange != nil || composing
        let waiting = model.awaitingAnswer && !model.composingDuringReply
        let busy = chat && model.running && !model.composingDuringReply
        return VStack(spacing: 0) {
            if let tool = model.tool, let exchange = tool.exchange {
                MessagesPreview(exchange:exchange,id:tool.id,model:model)
            } else if model.inConversation { Conversation(model: model).id(model.historyViewport) }
            else if composing { Spacer(minLength: 0) }
            if model.replies == nil {
            if model.inConversation && model.hasNewMessages {
                Button { model.showNewMessages() } label: {
                    Label("New messages",systemImage:"arrow.down")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal,12).padding(.vertical,5)
                        .background(.primary.opacity(0.07),in:Capsule())
                }.buttonStyle(.plain).padding(.bottom,6).fixedSize()
            }
            if model.viaMessages && model.hasAttachment { MessageFiles(model:model) }
            HStack(spacing: chat ? 8 : 18) {
                if waiting {
                    FinnAvatar(image:model.local.chatAvatar)
                    TypingBubble(active: !model.hidden).help(model.status)
                        .padding(.leading, 3)
                    Spacer(minLength: 12)
                }
                if !chat {
                    Image(systemName: "magnifyingglass").font(.system(size: 25))
                        .frame(width: 28).accessibilityHidden(true).foregroundStyle(.secondary)
                } else if composing {
                    FinnAvatar(image: model.local.chatAvatar, size: 28).padding(.leading, 4)
                } else if model.canAttach {
                    ShelfButton(model:model, compact:true)
                }
                SearchInput(model:model,placeholder:placeholder)
                    .frame(maxWidth: busy ? 1 : .infinity)
                    .frame(height:model.messageEditor ? 23 + model.editorGrowth : nil)
                    .opacity(busy ? 0 : 1)
                    .accessibilityHidden(busy)
                if !model.pendingDrops.isEmpty {
                    DelayedSpinner().accessibilityLabel("Adding files")
                } else if let voice = model.voice {
                    RecordingControls(voice:voice)
                } else if model.tool?.exchange != nil {
                    Button { model.ask() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size:23))
                            .foregroundStyle(Color.white, Color.blue).symbolRenderingMode(.palette)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    .help("Send the preview and your question to Finn (Tab)")
                    .accessibilityLabel("Send the preview and your question to Finn")
                } else if model.showsSendHint && !model.composingDuringReply {
                    Button { model.ask() } label: {
                        HStack(spacing:5) {
                            if chat && !model.requiresExplicitAsk {
                                Image(systemName: "arrow.up.circle.fill").font(.system(size: 23))
                                    .foregroundStyle(Color.white, Color.blue)
                                    .symbolRenderingMode(.palette)
                            } else {
                                if model.waitingForFiles { DelayedSpinner() }
                                if let photo = model.local.chatAvatar { FinnAvatar(image:photo,size:23) }
                                else { Text("Finn") }
                                Image(systemName:model.requiresExplicitAsk ? "arrow.right.to.line" : "return")
                            }
                        }.font(.system(size:13,weight:.medium)).foregroundStyle(.secondary).fixedSize()
                    }.buttonStyle(.plain).accessibilityLabel("Ask Finn").help(model.requiresExplicitAsk ? "Tab to ask Finn" : "Return to ask Finn")
                }
                if let hit = model.selected, hit.url?.isFileURL == true {
                    Button("Actions  ⌘K") { model.toggleActions() }.buttonStyle(.plain).foregroundStyle(.secondary).fixedSize()
                }
                if model.canAttach && composing { ShelfButton(model:model, compact:true) }
                if model.canAttach && !chat {
                    ShelfButton(model:model)
                }
            }
            .padding(.leading,chat && !waiting ? (model.canAttach ? 6 : 14) : 22)
            .padding(.trailing,chat ? 14 : 22)
            .frame(height: busy ? (waiting ? 34 : 0) : (chat ? 44 + model.editorGrowth : 68))
            .background {
                if chat && !composing && !busy { RoundedRectangle(cornerRadius: 16,style:.continuous).fill(.primary.opacity(0.065)) }
            }
            .padding(.horizontal,chat && !waiting ? 12 : 0).padding(.bottom,chat ? 12 : 0)
            .fixedSize(horizontal:false,vertical:true).layoutPriority(3)
            }
            if !chat && (!model.fieldOnly || model.showsFirstLaunchHints) && !model.hasAttachment {
                Divider().padding(.horizontal, 20)
            }
            if model.showsFirstLaunchHints {
                FirstLaunchHints(shortcut: model.preferences.hotkeyLabel,
                                 finnAvailable: model.backend.canLaunch)
            }
            if !model.definitions.isEmpty {
                HStack {
                    ForEach(model.definitions,id:\.term) { note in
                        Button { model.omit(note) } label: {
                            Label(note.term+" · "+note.meaning,systemImage:"xmark.circle").lineLimit(1)
                        }.help("Remove from this question")
                    }
                    Spacer()
                }.padding(.horizontal,18).frame(height:34)
            }
            if model.hasAttachment && !model.viaMessages { AttachmentChip(model:model) }
            if !model.notice.isEmpty {
                Text(model.notice).font(.callout).lineLimit(2).foregroundStyle(.secondary).padding(.horizontal,16).frame(height:32)
            }
            if let shelf = model.shelf {
                TrayShelfView(model:model,shelf:shelf)
            } else if let url = model.preview {
                Preview(url:url).padding(12)
            } else if model.actions {
                VStack(spacing: 0) {
                    Text(model.selected?.name ?? "").lineLimit(1).foregroundStyle(.secondary).frame(height:28)
                    ForEach(Array(LocalAction.allCases.enumerated()), id: \.offset) { i, action in
                        Button { model.perform(action) } label: {
                            HStack {
                                if action == .ask, let photo = model.local.chatAvatar { FinnAvatar(image:photo,size:23) }
                                Text(action.rawValue)
                                Spacer()
                                Text(["↩","⌘↩","⌥⌘C","⌘Y",""][i]).opacity(0.7)
                            }.padding(.horizontal,14).frame(height:42).contentShape(Rectangle())
                        }.buttonStyle(.plain).font(.system(size:CGFloat(model.preferences.textSize)))
                            .launcherSelection(i == model.actionIndex, tint: model.preferences.selectionTint)
                    }
                }.padding(.horizontal,10)
            } else if let tool = model.tool, tool.exchange == nil {
                ToolView(model:model,tool:tool)
            } else if model.hasAttachment {
                EmptyView()
            } else if !model.rows.isEmpty {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(model.rows.enumerated()), id: \.offset) { i, hit in
                                let selected = !model.selectionLost && model.selection == i
                                Button { model.choose(hit) } label: {
                                    HStack(spacing: 18) {
                                        icon(hit).frame(width: 28, height: 28)
                                        VStack(alignment:.leading,spacing:2) {
                                            Text(verbatim:hit.kind == .link ? (hit.url?.host ?? hit.name) : hit.name).font(.system(size:CGFloat(model.preferences.textSize))).lineLimit(1).truncationMode(.middle)
                                            if hit.kind == .file, let url = hit.url {
                                                Text(verbatim:url.deletingLastPathComponent().path).font(.caption).lineLimit(1).truncationMode(.head).opacity(0.78)
                                            }
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                        if !detail(hit).isEmpty { Text(detail(hit)).font(.callout).lineLimit(1).foregroundStyle(.secondary) }
                                        Image(systemName: "return").opacity(selected ? 1 : 0).accessibilityHidden(true)
                                    }.padding(.horizontal, 13).frame(height: model.rowHeight)
                                        .launcherSelection(selected, tint: model.preferences.selectionTint)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(i)
                                    .accessibilityValue(hit.kind == .app ? "Application" : detail(hit))
                                    .help(hit.url?.isFileURL == true ? hit.url!.path : hit.name)
                            }
                        }.padding(.horizontal,9)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .padding(.top,4).padding(.bottom,8)
                    .onChange(of:model.selection) { _,index in
                        if model.rows.indices.contains(index) { reader.scrollTo(index) }
                    }
                    .onChange(of:model.query) { _,_ in reader.scrollTo(0,anchor:.top) }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id:model.visibleMessages) { await model.watchVisibleMessages() }
            .task(id: model.observedPage) { await model.watchPage() }
            .task(id: model.arrivalWatch) { await model.watchPast() }
            .task(id: model.watchedSession) { await model.watchReplies() }
            .task(id: model.activitySession) { await model.watchActivity() }
            .overlay { if dragActive && model.canAttach { RoundedRectangle(cornerRadius:25).strokeBorder(model.preferences.color,lineWidth:2).allowsHitTesting(false) } }
            .onDrop(of:[UTType.fileURL],isTargeted:$dragActive,perform:model.dropFiles)
    }

    func detail(_ hit: Hit) -> String {
        switch hit.kind {
        case .tool: return hit.command?.detail ?? "Open"
        case .shortcut: return "Shortcut"
        case .app: return model.rows.allSatisfy { $0.kind == .app } ? "" : "App"
        case .link: return "Open in browser"
        case .file: return hit.url?.hasDirectoryPath == true ? "Folder" : ""
        case .setting: return "System Settings"
        case .math: return "Copy result"
        }
    }

    @ViewBuilder func icon(_ hit: Hit) -> some View {
        if (hit.shortcut?.kind == .finn || hit.command?.key == "tasks"), let photo = model.local.chatAvatar {
            FinnAvatar(image:photo,size:26)
        } else if let command = hit.command {
            Image(systemName:command.symbol).font(.system(size:20))
        } else if hit.kind == .link {
            Image(systemName:"globe").font(.system(size:20))
        } else if let url = hit.url, url.isFileURL {
            Image(nsImage: PanelIcons.shared.image(for:url)).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: hit.kind == .shortcut ? "arrow.turn.down.right" : hit.kind == .math ? "equal.circle" : "gearshape.fill")
                .font(.system(size: 20, weight: .medium))
        }
    }
}

extension Notification.Name { static let focusSearch = Notification.Name("focusSearch") }

// Keep the glass away from the window boundary. WindowServer's frame shadow
// can add its own rim, so give only the rounded surface a shadow.
final class PanelSurface: NSView {
    static let padding: CGFloat = 32
    private let radius: CGFloat = 26
    let glass = NSGlassEffectView()
    let shade = CALayer()
    let viewport: PanelViewport
    private var presentedHeight: CGFloat?

    func present(height: CGFloat?, destination: CGFloat?) {
        if viewport.destination != destination { viewport.destination = destination }
        presentedHeight = height
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    init(frame: NSRect, content: NSView) {
        viewport = PanelViewport(content)
        super.init(frame:frame)
        wantsLayer = true
        shade.shadowColor = NSColor.black.cgColor
        shade.shadowOpacity = 0.32
        shade.shadowRadius = 9
        shade.shadowOffset = CGSize(width:0,height:-5)
        layer?.addSublayer(shade)
        glass.cornerRadius = radius
        glass.contentView = viewport
        addSubview(glass)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var rect = bounds.insetBy(dx: Self.padding, dy: Self.padding)
        if let presentedHeight {
            let h = min(rect.height,presentedHeight)
            rect.origin.y = rect.maxY - h
            rect.size.height = h
        }
        glass.frame = rect
        shade.frame = bounds
        shade.shadowPath = CGPath(roundedRect:rect,cornerWidth:radius,cornerHeight:radius,transform:nil)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if !glass.frame.contains(convert(event.locationInWindow,from:nil)) {
            (window as? LauncherPanel)?.hidePanel()
        } else {
            super.mouseDown(with:event)
        }
    }
}

final class LauncherPanel: NSPanel {
    private(set) var model: Model
    private var host:NSHostingView<LauncherView>!
    weak var queryField:QueryField?
    @objc private func focusInput() {
        guard let field = queryField else { return }
        field.sync(model)
        if field.currentEditor() == nil {
            makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location:model.query.utf16.count,length:0))
        }
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(_ model: Model) {
        self.model = model
        let padding = PanelSurface.padding
        let rect = NSRect(x:0,y:0,width:CGFloat(model.preferences.width),height:model.height)
        super.init(contentRect: rect.insetBy(dx:-padding,dy:-padding),
                   styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        host = NSHostingView(rootView: LauncherView(model: model))
        host.sizingOptions = []
        contentView = PanelSurface(frame:NSRect(origin:.zero,size:frame.size),content:host)
        bind(model)
        contentView?.layoutSubtreeIfNeeded()
        NotificationCenter.default.addObserver(self,selector:#selector(screensChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(focusInput),name:.focusSearch,object:nil)
    }

    func bind(_ next: Model) {
        filePicker.cancel()
        if model !== next {
            model = next
            host.rootView = LauncherView(model:next)
            NotificationCenter.default.post(name:.focusSearch,object:nil)
        }
        model.pickFile = { [weak self] in self?.chooseFile() }
        model.resize = { [weak self] in self?.resizePanel() }
        model.dismiss = { [weak self] in self?.hidePanel() }
    }

    func layoutFrame(in area: NSRect) -> NSRect {
        let prefs = model.preferences
        let width = min(CGFloat(prefs.width),area.width-20)
        let fraction: CGFloat = prefs.position == "upper" ? 0.28 : prefs.position == "center" ? 0.46 : 0.65
        // Choose the top edge from the display, never from the current row count.
        let reserve: CGFloat = prefs.position == "lower" ? 340 : prefs.position == "center" ? 400 : 460
        let margin = min((area.height*fraction).rounded(),max(0,area.height-reserve-12))
        let top = (area.maxY-margin).rounded(.down)
        let requested = model.height.rounded(.up)
        let available = max(68,top-area.minY-10)
        var height = min(requested,available)
        if requested > available, !model.rows.isEmpty, model.tool == nil, !model.showingAnswer,
           !model.actions, model.preview == nil, model.shelf == nil, !model.hasAttachment {
            let excess = ceil((requested-available)/model.rowHeight)
            height = max(68,requested-excess*model.rowHeight)
        }
        return NSRect(x:(area.midX-width/2).rounded(),y:top-height,width:width,height:height)
            .insetBy(dx:-PanelSurface.padding,dy:-PanelSurface.padding)
    }

    private var motion: PanelMotion?
    private var displayClock: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var requestedFrame: NSRect?
    private var openingScreen: NSScreen?
    private var surface: PanelSurface { contentView as! PanelSurface }

    private func stopMotion() {
        displayClock?.invalidate()
        displayClock = nil
        motion = nil
        lastTick = 0
    }

    @objc private func screensChanged() {
        guard isVisible else { return }
        openingScreen = screen ?? NSScreen.main
        requestedFrame = nil
        resizePanel()
    }

    func resizePanel() {
        let prefs = model.preferences
        let theme: NSAppearance.Name? = prefs.appearance == "system" ? nil : prefs.appearance == "dark" ? .darkAqua : .aqua
        if appearance?.name != theme { appearance = theme.flatMap(NSAppearance.init(named:)) }
        guard let area = (openingScreen ?? screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = layoutFrame(in:area)
        guard requestedFrame != target || !isVisible else { return }
        requestedFrame = target
        guard isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              frame.maxY == target.maxY, frame.width == target.width, frame.minX == target.minX else {
            finishResize(target)
            return
        }
        let padding = PanelSurface.padding * 2
        var next = motion ?? PanelMotion(frame.height - padding)
        next.aim(at:target.height - padding)
        if next.settled { finishResize(target); return }
        motion = next
        // Resize the backing window at most once in each direction. Its
        // transparent space contains the entire transition and the shadow.
        if target.height > frame.height {
            surface.present(height:next.height,destination:next.target)
            setFrame(target,display:false)
        }
        surface.present(height:next.height,destination:next.target)
        if displayClock == nil {
            let clock = displayLink(target:self,selector:#selector(tick(_:)))
            lastTick = CACurrentMediaTime()
            displayClock = clock
            clock.add(to:.main,forMode:.common)
        }
    }

    @objc private func tick(_ clock: CADisplayLink) {
        guard clock === displayClock, let target = requestedFrame, var current = motion else { return }
        let now = clock.targetTimestamp
        current.advance(seconds:min(now-lastTick, max(clock.duration,now-clock.timestamp)))
        lastTick = max(now,lastTick)
        motion = current
        if current.settled || !isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finishResize(target)
        } else {
            let scale = backingScaleFactor
            surface.present(height:(current.height*scale).rounded()/scale,destination:current.target)
        }
    }

    private func finishResize(_ target:NSRect) {
        stopMotion()
        if frame != target { setFrame(target,display:false) }
        surface.present(height:nil,destination:nil)
    }

    let filePicker = FilePicker()
    var pickingFile: Bool { filePicker.busy }
    private var monitor: Any?
    func messageFinn() {
        guard !pickingFile else { return }
        if !isVisible { showPanel() }
        model.desk?.messageFinn()
        focusInput()
    }

    func showPanel() {
        guard !isVisible else { return }
        model.desk?.front = NSWorkspace.shared.frontmostApplication
        openingScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        model.reopen()
        resizePanel()
        focusInput()
        makeKeyAndOrderFront(nil)
        focusInput()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in
            if self?.pickingFile == false { self?.hidePanel() }
        }
    }

    override func resignKey() {
        super.resignKey()
        if isVisible && !pickingFile { hidePanel() }
    }

    func hidePanel() {
        filePicker.cancel()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard isVisible else { return }
        stopMotion()
        requestedFrame = nil
        openingScreen = nil
        orderOut(nil)
        model.hide()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, model.voice != nil {
            if Int(event.keyCode) == kVK_Escape { model.voice?.cancel() }
            else if !event.isARepeat && Int(event.keyCode) == kVK_Return { model.voice?.finish() }
            else if !event.isARepeat && Int(event.keyCode) == kVK_Space { model.voice?.togglePause() }
            return
        }
        if event.type == .keyDown && model.messageFind != nil {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true { super.sendEvent(event); return }
            switch Int(event.keyCode) {
            case kVK_Escape: model.closeMessageFind()
            case kVK_UpArrow: model.moveMessageFind(-1)
            case kVK_DownArrow: model.moveMessageFind(1)
            case kVK_Return,kVK_ANSI_KeypadEnter: if !event.isARepeat { model.jumpToMatch() }
            default: super.sendEvent(event)
            }
            return
        }
        if event.type == .keyDown && model.edit != nil {
            if Int(event.keyCode) == kVK_Escape { model.cancelEdit() }
            else { super.sendEvent(event) }
            return
        }
        if event.type == .keyDown && model.replies != nil {
            if event.isARepeat && [kVK_Return,kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) { return }
            if Int(event.keyCode) == kVK_Escape { model.back() }
            else if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "m" { model.openMessages() }
            else { super.sendEvent(event) }
            return
        }
        if event.type == .keyDown && pickingFile {
            filePicker.cancel()
            if Int(event.keyCode) == kVK_Escape { return }
        }
        if event.type == .keyDown, firstResponder === self, !pickingFile { focusInput() }
        if event.type == .keyDown && event.modifierFlags.intersection([.command,.shift,.option,.control]) == .command,
           Int(event.keyCode) == kVK_ANSI_V, model.handlePaste(.general) { return }
        if event.type == .keyDown && event.isARepeat &&
            [kVK_Return,kVK_ANSI_KeypadEnter,kVK_Tab,kVK_Escape].contains(Int(event.keyCode)) { return }
        if event.type == .keyDown, model.card?.kind == .form, model.showingAnswer, let editor = firstResponder as? NSTextView, let field = editor.delegate as? NSTextField, field.placeholderString == "Value", Int(event.keyCode) != kVK_Escape {
            super.sendEvent(event)
            return
        }
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch Int(event.keyCode) {
            case kVK_LeftArrow where model.shelf != nil: model.shelf?.move(-1)
            case kVK_RightArrow where model.shelf != nil: model.shelf?.move(1)
            case kVK_Space where model.shelf != nil:
                if let i = model.shelf?.cursor { model.toggleCapture(i) }
            case kVK_Space where model.tool?.key == "tray" && model.query.isEmpty: model.markTray(model.toolIndex,range:event.modifierFlags.contains(.shift))
            case kVK_Escape: model.back()
            case kVK_Tab where !event.modifierFlags.contains(.shift): model.ask()
            case kVK_UpArrow where model.messageEditor, kVK_DownArrow where model.messageEditor:
                super.sendEvent(event)
            case kVK_UpArrow: model.move(-1)
            case kVK_DownArrow: model.move(1)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if model.messageEditor && !event.modifierFlags.intersection([.option,.shift]).isEmpty,
                   let editor = queryField?.currentEditor() as? NSTextView {
                    editor.insertText("\n", replacementRange:editor.selectedRange())
                    return
                }
                model.enter(reveal: event.modifierFlags.contains(.command))
                if model.viaMessages { queryField?.sync(model) }
            default: super.sendEvent(event)
            }
        } else { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            if model.messageFind != nil && event.charactersIgnoringModifiers == "f" { return true }
            if model.replies != nil || model.edit != nil || model.messageFind != nil {
                if event.charactersIgnoringModifiers == "m" { model.openMessages(); return true }
                if let command = ["v":"paste:", "c":"copy:", "x":"cut:", "a":"selectAll:", "z":"undo:"][event.charactersIgnoringModifiers ?? ""] {
                    if command == "paste:" && LocalState.privateTypes(NSPasteboard.general.types?.map(\.rawValue) ?? []) { return true }
                    return NSApp.sendAction(Selector(command), to:nil, from:self)
                }
                return super.performKeyEquivalent(with:event)
            }
            if event.isARepeat && ["n","j","o","b","k","f","r","s"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "") { return true }
            if model.tool?.key == "messages" {
                let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if key == "n" { model.back(); return true }
                if ["s","f","b","j","o"].contains(key) || (key == "v" && event.modifierFlags.contains(.shift)) { return true }
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c" where model.shelf != nil && !model.shelf!.selection.isEmpty: model.copyTray(); return true
            case "c" where model.tool?.key == "tray" && !event.modifierFlags.contains(.option): model.copyTray(); return true
            case _ where Int(event.keyCode) == kVK_DownArrow && model.pageBoundary != 0 && model.inConversation:
                model.newerMessages(latest:true)
                return true
            case "f" where model.viaMessages && model.nativeChat != nil && model.tool == nil:
                model.openMessageFind()
                return true
            case "f" where !model.running && model.control == nil: model.beginFind(model.query); return true
            case "j" where event.modifierFlags.contains(.shift): model.attachSelection(); return true
            case "n": model.desk?.newTask(); return true
            case "s" where model.shelf != nil || model.hasAttachment || !model.draftText.isEmpty || !model.query.isEmpty: return true
            case "s" where !model.running && model.control == nil:
                model.search("save this as ")
                NotificationCenter.default.post(name:.focusSearch,object:nil)
                return true
            case "v" where event.modifierFlags.contains(.shift): model.openTool("clipboard"); return true
            case "j": model.contextMenu(); return true
            case "o" where model.canAttach: chooseFile(); return true
            case "v" where !event.modifierFlags.contains(.shift):
                if model.handlePaste(.general) { return true }
            case "m" where model.canOpenMessages: model.openMessages(); return true
            case "b": model.openTool("tasks"); return true
            case "r" where model.tool?.key == "messages": model.previewMessages(); return true
            case "r" where model.shelf != nil: model.reloadShelf(); return true
            case "r" where model.findMode: model.beginFind(model.query); return true
            case "r" where model.tool != nil: model.openTool(model.tool!.key); return true
            case "k": model.toggleActions(); return true
            case "y": model.perform(.preview); return true
            case "c" where event.modifierFlags.contains(.option): model.perform(.copy); return true
            case "r" where !model.inConversation && !model.hasAttachment && !model.actions && model.preview == nil:
                model.desk?.messageFinn()
                focusInput()
                return true
            case "r" where model.canFollowUp:
                model.replying = true
                NotificationCenter.default.post(name:.focusSearch,object:nil)
                return true
            default: break
            }
            if Int(event.keyCode) == kVK_Return {
                model.enter(reveal:true)
                return true
            }
            if let action = ["v":"paste:", "c":"copy:", "x":"cut:", "a":"selectAll:", "z":"undo:"][event.charactersIgnoringModifiers ?? ""] {
                return NSApp.sendAction(Selector(action), to: nil, from: self)
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct SentMessageEditor: View {
    @ObservedObject var model: Model
    let draft: Model.EditDraft
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Button("Cancel") { model.cancelEdit() }.disabled(model.performingNativeAction)
                Spacer()
                Text("Edit Message").fontWeight(.medium)
                Spacer()
                if draft.uncertain {
                    Button("Messages") { model.openMessages() }
                } else {
                    Button(model.performingNativeAction || draft.checking ? "Checking…" : "Send Edit") {
                        model.submitEdit()
                    }.foregroundStyle(model.canSubmitEdit ? Color.blue : Color.secondary)
                        .disabled(!model.canSubmitEdit)
                }
            }.buttonStyle(.plain)
            Text(verbatim:draft.original)
                .font(.system(size:CGFloat(model.preferences.textSize))).foregroundStyle(.secondary)
                .lineLimit(3).frame(maxWidth:.infinity,alignment:.leading)
            TextField("Edit message",text:$model.editText,axis:.vertical)
                .textFieldStyle(.plain).font(.system(size:CGFloat(model.preferences.textSize)))
                .lineLimit(1...6).focused($focused)
                .disabled(model.performingNativeAction || draft.checking || draft.uncertain)
                .padding(12)
                .background(.primary.opacity(0.075),in:RoundedRectangle(cornerRadius:15))
            if !model.notice.isEmpty {
                Text(model.notice).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(20)
        .onAppear { focused = true }
    }
}

private struct ConversationFinder: View {
    @ObservedObject var model: Model
    let state: Model.MessageFind
    @FocusState private var focused: Bool

    private func excerpt(_ hit:MessageMatches.Match) -> Text {
        let line = (hit.title ?? hit.excerpt).replacingOccurrences(of:"\n",with:" ")
        let query = state.text.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"\n",with:" ")
        var text = AttributedString(line)
        if let range = text.range(of:query,options:.caseInsensitive) {
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(text)
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in conversation",text:Binding(get:{ model.messageFind?.text ?? "" },
                    set:{ model.findInMessages($0) }))
                    .textFieldStyle(.plain).font(.system(size:19)).focused($focused)
                if state.busy { DelayedSpinner() }
                Button("Done") { model.closeMessageFind() }.buttonStyle(.plain).foregroundStyle(.blue)
            }.padding(.horizontal,20).frame(height:57)
            Picker("Show",selection:Binding(get:{ state.scope },set:{ model.findInMessages(state.text,scope:$0) })) {
                ForEach(MessageMatches.Scope.allCases,id:\.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal,20).frame(height:26).padding(.bottom,12)
            Divider().padding(.horizontal,16)
            if let error = state.failure {
                Text(error).foregroundStyle(.secondary).frame(maxHeight:.infinity)
            } else if state.results.isEmpty {
                Text(state.busy ? "Searching…" : state.scope != .text ? "No " + state.scope.rawValue + " found" :
                        state.text.isEmpty ? "Search messages with Finn on this Mac" : "No matching messages")
                    .foregroundStyle(.secondary).frame(maxHeight:.infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(Array(state.results.enumerated()),id:\.element.id) { index,hit in
                                Button { model.jumpToMatch(index) } label: {
                                    HStack(spacing:10) {
                                    if hit.title != nil {
                                        Group {
                                            if let asset = hit.asset, state.scope != .files { Thumbnail(url:asset.url) }
                                            else { Image(systemName:state.scope == .links ? "safari" : state.scope == .photos ? "photo" : "doc").foregroundStyle(.secondary) }
                                        }.frame(width:38,height:38).clipShape(RoundedRectangle(cornerRadius:7)).accessibilityHidden(true)
                                    }
                                    VStack(alignment:.leading,spacing:3) {
                                        HStack {
                                            Text(hit.outgoing ? "You" : "Finn").fontWeight(.medium)
                                            Spacer()
                                            if let date = hit.date {
                                                Text(Date(timeIntervalSince1970:date).formatted(date:.abbreviated,time:.shortened))
                                            }
                                        }.font(.caption).foregroundStyle(.secondary)
                                        excerpt(hit)
                                            .lineLimit(1).truncationMode(.tail)
                                    }
                                    }.padding(.horizontal,12).frame(height:54)
                                        .background(.primary.opacity(index == state.selected ? 0.09 : 0),
                                                    in:RoundedRectangle(cornerRadius:11))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(index)
                                    .accessibilityAddTraits(index == state.selected ? .isSelected : [])
                            }
                        }
                    }.padding(.horizontal,10).padding(.top,4)
                        .onChange(of:state.selected) { _,i in reader.scrollTo(i) }
                }
                if state.more {
                    Button("Earlier matches") { model.findInMessages(state.text,more:true) }
                        .buttonStyle(.plain).frame(height:30).disabled(state.busy)
                }
            }
        }.padding(.bottom,10).onAppear { focused = true }
    }
}
