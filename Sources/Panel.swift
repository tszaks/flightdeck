import SwiftUI
import Quartz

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

struct LauncherView: View {
    @ObservedObject var model: Model
    @FocusState private var focused: Bool

    var placeholder: String {
        if model.findMode { return "Search everywhere" }
        if model.tool?.key == "weather" { return "City" }
        if model.tool != nil { return "Filter" }
        if model.attachment != nil { return "Ask Finn" }
        if model.target != nil { return "Ask Finn about this file" }
        if model.replying { return "Reply to Finn" }
        return model.showingAnswer ? "Ask a follow-up" : "Search"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass").font(.system(size: 27, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(placeholder,
                          text: Binding(get: { model.query }, set: { model.search($0) }))
                    .textFieldStyle(.plain).font(.system(size: CGFloat(model.preferences.textSize)+11)).focused($focused)
                    .disableAutocorrection(true)
                    .onAppear { focused = true }
                    .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in focused = true }
                if model.desk != nil && model.tool == nil && !model.running && model.control == nil && model.target == nil {
                    Button { model.contextMenu() } label: { Image(systemName:"paperclip").font(.system(size:17)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Attach context (⌘J)")
                }
                if model.running {
                    Button("Stop") { model.stop() }.controlSize(.large)
                } else if let hit = model.selected, hit.url?.isFileURL == true {
                    Button("Actions  ⌘K") { model.toggleActions() }.buttonStyle(.plain).foregroundStyle(.secondary)
                } else if let hit = model.rows.first, hit.kind == .app {
                    icon(hit).frame(width: 38, height: 38)
                }
            }.padding(.horizontal, 22).frame(height: 68)
            Divider().padding(.horizontal, 16)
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
            if let attachment = model.attachment {
                HStack {
                    Image(systemName:"paperclip")
                    Text(verbatim:attachment.label).lineLimit(1)
                    Spacer()
                    Button { model.back() } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }.foregroundStyle(.secondary).padding(.horizontal,22).frame(height:36)
            }
            if !model.warning.isEmpty {
                Text(model.warning).font(.callout).foregroundStyle(.secondary).frame(height:29)
            }
            if let url = model.preview {
                Preview(url:url).padding(12)
            } else if model.actions {
                VStack(spacing: 0) {
                    Text(model.selected?.name ?? "").lineLimit(1).foregroundStyle(.secondary).frame(height:28)
                    ForEach(Array(LocalAction.allCases.enumerated()), id: \.offset) { i, action in
                        Button { model.perform(action) } label: {
                            HStack {
                                Text(action.rawValue)
                                Spacer()
                                Text(["↩","⌘↩","⌥⌘C","⌘Y",""][i]).opacity(0.7)
                            }.padding(.horizontal,14).frame(height:42).contentShape(Rectangle())
                        }.buttonStyle(.plain).font(.system(size:CGFloat(model.preferences.textSize)))
                            .foregroundStyle(i == model.actionIndex ? model.preferences.selectionText : Color.primary)
                            .background(i == model.actionIndex ? model.preferences.color : .clear, in:RoundedRectangle(cornerRadius:11))
                    }
                }.padding(.horizontal,10)
            } else if let tool = model.tool {
                ToolView(model:model,tool:tool)
            } else if model.attachment != nil {
                Button("Ask Finn with attachment  ↩") { model.ask() }.buttonStyle(.plain).padding()
            } else if let url = model.target {
                Label(url.path,systemImage:"doc").lineLimit(1).truncationMode(.middle).padding()
            } else if model.showingAnswer {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Image(nsImage:Brand.mark).foregroundStyle(.secondary)
                        Text(model.status).fontWeight(.medium)
                        if model.running { ProgressView().controlSize(.small) }
                        Spacer()
                        Text(verbatim:model.question).lineLimit(1).foregroundStyle(.secondary)
                        if model.suggestSave && !model.replying {
                            Button("Save shortcut") { model.search("save this as "); focused = true }
                        }
                        if !model.running && !model.replying && model.status == "Finn" {
                            Button("Reply  ⌘R") {
                                model.replying = true
                                focused = true
                            }
                        }
                        if !model.running && !model.answer.isEmpty {
                            Button("Copy") { model.copy(model.answer + (model.card.map { "\n"+$0.plain } ?? "")) }
                        }
                    }
                    if let control = model.control, !control.choices.isEmpty {
                        Text(verbatim:control.choices.joined(separator:"   /   ")).foregroundStyle(.secondary)
                    }
                    if !model.answer.isEmpty {
                        ReadingPane {
                            VStack(alignment:.leading,spacing:6) {
                                Text(verbatim: model.answer).font(.system(size: CGFloat(model.preferences.textSize))).lineSpacing(4)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                if let card = model.card {
                                    CardView(card:card,checked:$model.checked) { text in
                                        model.replying = true
                                        model.search(text)
                                        focused = true
                                    }.id(card.title)
                                }
                            }
                        }
                    }
                    if !model.links.isEmpty {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(spacing: 1) {
                                    ForEach(Array(model.links.enumerated()), id: \.offset) { i, hit in
                                        Button { model.choose(hit) } label: {
                                            HStack {
                                                Image(systemName:hit.kind == .link ? "link" : "doc")
                                                Text(verbatim:hit.name).lineLimit(1).truncationMode(.middle)
                                                Spacer()
                                                if model.linkIndex == i { Image(systemName:"return") }
                                            }.padding(.horizontal,10).frame(height:37).contentShape(Rectangle())
                                        }.buttonStyle(.plain).id(i)
                                            .foregroundStyle(model.linkIndex == i ? model.preferences.selectionText : Color.primary)
                                            .background(model.linkIndex == i ? model.preferences.color : .clear, in:RoundedRectangle(cornerRadius:10))
                                    }
                                }
                            }.frame(height:CGFloat(min(4,model.links.count))*38)
                             .onChange(of:model.linkIndex) { _, index in proxy.scrollTo(index) }
                        }
                    }
                }.padding(.horizontal, 22).padding(.vertical, 14)
                Spacer(minLength: 0)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { i, hit in
                        let selected = model.selection == i && (!model.query.isEmpty || hit != .ask) && !(hit == .ask && model.requiresExplicitAsk)
                        Button { model.choose(hit) } label: {
                            HStack(spacing: 12) {
                                icon(hit).frame(width: 28, height: 28)
                                Text(hit.name).font(.system(size: CGFloat(model.preferences.textSize))).lineLimit(1)
                                if hit.kind == .file {
                                    Text(hit.url?.deletingLastPathComponent().lastPathComponent ?? "").lineLimit(1).opacity(0.65)
                                }
                                Spacer()
                                Text(detail(hit)).opacity(0.72)
                                if selected { Image(systemName: "return") }
                            }.padding(.horizontal, 13).frame(height: model.rowHeight)
                                .foregroundStyle(selected ? model.preferences.selectionText : Color.primary)
                                .background(selected ? model.preferences.color : .clear, in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 9).padding(.top, 4)
                Spacer(minLength: 0)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func detail(_ hit: Hit) -> String {
        switch hit.kind {
        case .tool: return hit.command?.detail ?? "Open"
        case .shortcut: return "Shortcut"
        case .app: return "Application"
        case .file, .link: return ""
        case .setting: return "System Settings"
        case .math: return "Copy result"
        case .ask: return model.requiresExplicitAsk ? (model.waitingForFiles ? "Searching files…   Tab to send ⇥" : "Tab to send ⇥") : "Tab ⇥"
        }
    }

    @ViewBuilder func icon(_ hit: Hit) -> some View {
        if hit.kind == .ask { Image(nsImage:Brand.mark).resizable().scaledToFit().frame(width:22) } else if let command = hit.command {
            Image(systemName:command.symbol).font(.system(size:20))
        } else if let url = hit.url, url.isFileURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: hit.kind == .shortcut ? "arrow.turn.down.right" : hit.kind == .ask ? "bubble.left" : hit.kind == .math ? "equal.circle" : "gearshape.fill")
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

    init(frame: NSRect, content: NSView) {
        super.init(frame:frame)
        wantsLayer = true
        shade.shadowColor = NSColor.black.cgColor
        shade.shadowOpacity = 0.32
        shade.shadowRadius = 9
        shade.shadowOffset = CGSize(width:0,height:-5)
        layer?.addSublayer(shade)
        glass.cornerRadius = radius
        glass.contentView = content
        addSubview(glass)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = bounds.insetBy(dx: Self.padding, dy: Self.padding)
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
    }

    func bind(_ next: Model) {
        if model !== next {
            model = next
            host.rootView = LauncherView(model:next)
            NotificationCenter.default.post(name:.focusSearch,object:nil)
        }
        model.resize = { [weak self] in self?.resizePanel() }
        model.dismiss = { [weak self] in self?.hidePanel() }
    }

    private func layoutFrame(in area: NSRect) -> NSRect {
        let prefs = model.preferences
        let width = min(CGFloat(prefs.width),area.width-20)
        let fraction: CGFloat = prefs.position == "upper" ? 0.28 : prefs.position == "center" ? 0.46 : 0.65
        let margin = min(area.height*fraction, max(0,area.height-model.height-10))
        return NSRect(x:area.midX-width/2, y:area.maxY-margin-model.height, width:width, height:model.height)
            .insetBy(dx:-PanelSurface.padding,dy:-PanelSurface.padding)
    }

    func resizePanel() {
        let prefs = model.preferences
        appearance = prefs.appearance == "system" ? nil : NSAppearance(named:prefs.appearance == "dark" ? .darkAqua : .aqua)
        guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = layoutFrame(in:area)
        guard frame != target else { return }
        if isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                animator().setFrame(target, display: true)
            }
        } else { setFrame(target, display: false) }
    }

    private var monitor: Any?
    func showPanel() {
        model.desk?.front = NSWorkspace.shared.frontmostApplication
        model.reopen()
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            setFrame(layoutFrame(in:screen.visibleFrame), display:true)
        }
        makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .focusSearch, object: nil)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in
            self?.hidePanel()
        }
    }

    override func resignKey() {
        super.resignKey()
        if isVisible { hidePanel() }
    }

    func hidePanel() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard isVisible else { return }
        orderOut(nil)
        model.hide()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, model.card?.kind == .form, model.showingAnswer, let editor = firstResponder as? NSTextView, let field = editor.delegate as? NSTextField, field.placeholderString == "Value", Int(event.keyCode) != kVK_Escape {
            super.sendEvent(event)
            return
        }
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch Int(event.keyCode) {
            case kVK_Space where model.tool?.key == "tray" && model.query.isEmpty: model.markTray(model.toolIndex,range:event.modifierFlags.contains(.shift))
            case kVK_Escape: model.back()
            case kVK_Tab: model.ask()
            case kVK_UpArrow: model.move(-1)
            case kVK_DownArrow: model.move(1)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                model.enter(reveal: event.modifierFlags.contains(.command))
            default: super.sendEvent(event)
            }
        } else { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c" where model.tool?.key == "tray" && !event.modifierFlags.contains(.option): model.copyTray(); return true
            case "f" where !model.running && model.control == nil: model.beginFind(model.query); return true
            case "j" where event.modifierFlags.contains(.shift): model.attachSelection(); return true
            case "n": model.desk?.newTask(); return true
            case "s" where !model.running && model.control == nil:
                model.search("save this as ")
                NotificationCenter.default.post(name:.focusSearch,object:nil)
                return true
            case "v" where event.modifierFlags.contains(.shift): model.openTool("clipboard"); return true
            case "j": model.contextMenu(); return true
            case "b": model.openTool("tasks"); return true
            case "r" where model.findMode: model.beginFind(model.query); return true
            case "r" where model.tool != nil: model.openTool(model.tool!.key); return true
            case "k": model.toggleActions(); return true
            case "y": model.perform(.preview); return true
            case "c" where event.modifierFlags.contains(.option): model.perform(.copy); return true
            case "r" where model.showingAnswer && !model.running:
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
