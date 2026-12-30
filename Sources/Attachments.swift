import SwiftUI
import UniformTypeIdentifiers

extension Model {
    var canAttach: Bool { !running && control == nil && tool == nil && !actions && preview == nil }

    func attachmentError(_ message: String) {
        warning = message
        resize()
    }

    func attachFiles(_ urls: [URL]) {
        guard canAttach else { return }
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
            attachmentError("Choose one file or folder.")
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            attachmentError("That item is no longer available.")
            return
        }
        attachment?.remove()
        attachment = nil
        target = url
        refreshAttachment()
    }

    func refreshAttachment() {
        warning = settingsWarning
        search(query)
        NotificationCenter.default.post(name: .focusSearch, object: nil)
    }

    @discardableResult
    func pasteAttachment(_ board: NSPasteboard) -> Bool {
        guard canAttach else { return false }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL], !urls.isEmpty
        {
            attachFiles(urls)
            return true
        }
        // Preserve the field editor's standard paste for text and rich links.
        guard board.availableType(from: [.string]) == nil, board.availableType(from: [.png, .tiff]) != nil else {
            return false
        }
        attachImage(board)
        return true
    }

    func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        guard canAttach else { return false }
        guard providers.count == 1, let provider = providers.first else {
            attachmentError("Drop one file or folder at a time.")
            return false
        }
        let revision = generation
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == revision, self.canAttach else { return }
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    self.attachmentError("Couldn’t read the dropped file.")
                    return
                }
                self.attachFiles([url])
            }
        }
        return true
    }
}

struct AttachmentChip: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 8) {
            if let url = model.target ?? model.attachment?.temporary {
                if model.attachment?.temporary != nil {
                    Thumbnail(url: url).frame(width: 28, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
                        width: 18, height: 18)
                }
            } else {
                Image(systemName: model.attachment?.symbol ?? "paperclip").foregroundStyle(.secondary)
            }
            Text(verbatim: model.target?.lastPathComponent ?? model.attachment?.label ?? "")
                .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Button {
                model.back()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Remove attachment").help("Remove attachment (Esc)")
        }.padding(.horizontal, 10).frame(height: 30)
            .background(.primary.opacity(0.065), in: Capsule())
            .help(model.target?.path ?? model.attachment?.label ?? "")
            .padding(.horizontal, 18).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension LauncherPanel {
    func attachmentMenu() {
        guard model.canAttach, let view = contentView as? PanelSurface else { return }
        let menu = NSMenu()
        let actions = model.attachmentChoices()
        func entry(_ title: String, _ symbol: String, _ tag: Int) {
            let item = menu.addItem(withTitle: title, action: #selector(choseAttachment(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            item.tag = tag
        }
        entry("Choose File or Folder…", "folder", -1)
        entry("Paste File or Image", "doc.on.clipboard", -2)
        if let app = model.desk?.front {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: app.localizedName ?? "Current app"))
            for (i, choice) in actions.enumerated() { entry(choice.title, choice.symbol, i) }
        }
        let glass = view.glass
        presentingMenu = true
        menu.popUp(
            positioning: nil,
            at: NSPoint(
                x: max(8, glass.bounds.width - menu.size.width - 12),
                y: glass.isFlipped ? 54 : glass.bounds.height - 54), in: glass)
        presentingMenu = false
        if !pickingFile && isVisible {
            makeKey()
            NotificationCenter.default.post(name: .focusSearch, object: nil)
        }
    }

    func chooseFile() {
        guard model.canAttach, !pickingFile else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = "Attach"
        pickingFile = true
        picker.level = .floating
        picker.begin { [weak self] response in
            guard let self else { return }
            self.pickingFile = false
            guard self.isVisible else { return }
            if response == .OK { self.model.attachFiles(picker.urls) }
            self.makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusSearch, object: nil)
        }
    }

    @objc func choseAttachment(_ sender: NSMenuItem) {
        switch sender.tag {
        case -1:
            chooseFile()
        case -2:
            if !model.pasteAttachment(.general) {
                model.attachmentError("Copy a file or image first, or choose one from Finder.")
            }
        default:
            let options = model.attachmentChoices()
            if options.indices.contains(sender.tag) { options[sender.tag].perform(model) }
        }
    }
}
