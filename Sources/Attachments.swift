import SwiftUI
import UniformTypeIdentifiers

// Keep the original identity through retries. A path can be reused by another file.
struct FileTarget {
    let url: URL
    private let original: Identity?

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.isFileURL, stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }

    init(_ url: URL) {
        self.url = url
        original = Identity(url)
    }

    var current: Bool { original != nil && Identity(url) == original }
}

extension Model {
    static let photoExtensions: Set<String> = ["png","jpg","jpeg","gif","heif","heic","webp"]
    static let messageExtensions = photoExtensions.union(["mp4","m4v","mov","m4a","mp3","wav","pdf","txt","md","csv"])
    var outgoingImages: [TrayAsset] {
        guard viaMessages, let attachment else { return [] }
        if let photo = attachment.stagedImage { return [photo] }
        return attachment.chosenPhotos.isEmpty ? attachment.captures : attachment.chosenPhotos
    }
    var canAttach: Bool { voice == nil && !running && control == nil && tool == nil && !actions && preview == nil }

    func attachmentError(_ message: String) {
        warning = message
        resize()
    }

    func attachFiles(_ urls: [URL]) {
        guard canAttach else { return }
        if viaMessages {
            guard !urls.isEmpty, urls.count <= 12,
                  urls.allSatisfy({ Self.messageExtensions.contains($0.pathExtension.lowercased()) }) else {
                attachmentError("Choose up to 12 images, videos, audio files, PDFs or text files.")
                return
            }
            let assets = urls.compactMap(TrayAsset.snapshot)
            guard assets.count == urls.count else { attachmentError("This photo isn’t available."); return }
            let images = urls.allSatisfy { Self.photoExtensions.contains($0.pathExtension.lowercased()) }
            let label = images ? (assets.count == 1 ? "Photo" : "\(assets.count) photos")
                               : (assets.count == 1 ? urls[0].lastPathComponent : "\(assets.count) files")
            attach(Attachment(label: label,
                              content:"", symbol:"photo", chosenPhotos:assets))
            return
        }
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
        shelf = nil
        warning = settingsWarning
        search(query)
        NotificationCenter.default.post(name: .focusSearch, object: nil)
    }

    // Consume a protected keyboard paste before AppKit can put it in the query.
    func handlePaste(_ board: NSPasteboard) -> Bool {
        if LocalState.privateTypes(board.types?.map(\.rawValue) ?? []) {
            attachmentError("This clipboard item is marked private and wasn’t pasted.")
            return true
        }
        return canAttach && pasteAttachment(board)
    }

    @discardableResult
    func pasteAttachment(_ board: NSPasteboard) -> Bool {
        guard canAttach, !LocalState.privateTypes(board.types?.map(\.rawValue) ?? []) else { return false }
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
        guard (1...(viaMessages ? 12 : 1)).contains(providers.count) else {
            attachmentError(viaMessages ? "Drop up to 12 files." : "Drop one file or folder at a time.")
            return false
        }
        let revision = generation
        let group = DispatchGroup()
        var selection = [URL?](repeating:nil,count:providers.count)
        for (index,provider) in providers.enumerated() {
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { data,_ in
                DispatchQueue.main.async {
                    if let data { selection[index] = URL(dataRepresentation:data,relativeTo:nil) }
                    group.leave()
                }
            }
        }
        group.notify(queue:.main) { [weak self] in
            guard let self, self.generation == revision, self.canAttach else { return }
            let urls = selection.compactMap { $0 }
            guard urls.count == providers.count && urls.allSatisfy(\.isFileURL) else {
                self.attachmentError("Couldn’t read every dropped file.")
                return
            }
            self.attachFiles(urls)
        }
        return true
    }
}

struct AttachmentChip: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 8) {
            let captures = model.viaMessages ? model.outgoingImages : model.attachment?.captures ?? []
            if !captures.isEmpty {
                HStack(spacing:-7) {
                    ForEach(Array(captures.prefix(3)),id:\.self) { asset in
                        Group {
                            if Model.photoExtensions.contains(asset.url.pathExtension.lowercased()) {
                                Thumbnail(url:asset.url)
                            } else { Image(systemName:"doc.fill") }
                        }.frame(width:30,height:22)
                            .clipShape(RoundedRectangle(cornerRadius:5))
                            .overlay { RoundedRectangle(cornerRadius:5).strokeBorder(.background,lineWidth:1) }
                    }
                }
            } else if let url = model.target ?? model.attachment?.temporary {
                if model.attachment?.temporary != nil {
                    Thumbnail(url: url).frame(width: 28, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(nsImage: PanelIcons.shared.image(for:url)).resizable().frame(
                        width: 18, height: 18)
                }
            } else {
                Image(systemName: model.attachment?.symbol ?? "rectangle.stack").foregroundStyle(.secondary)
            }
            if model.viaMessages, let file = captures.first {
                Button("Preview") { model.preview = file.url; model.resize() }
                    .buttonStyle(.link).font(.caption)
            }
            Text(verbatim: model.target?.lastPathComponent ?? model.attachment?.label ?? "")
                .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Button {
                if model.shelf != nil { model.closeShelf() }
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
    func chooseFile() {
        guard model.canAttach, !pickingFile else { return }
        let revision = model.generation
        filePicker.start(multiple:model.viaMessages) { [weak self, weak owner = model] result in
            guard let self, let owner, self.model === owner, self.isVisible, owner.generation == revision else { return }
            switch result {
            case .chosen(let url): owner.attachFiles([url])
            case .files(let urls): owner.attachFiles(urls)
            case .unavailable: owner.attachmentError("The file picker didn’t open. Drop a file here or press ⌘O to retry.")
            case .cancelled: break
            }
            self.makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusSearch, object: nil)
        }
    }

}

extension Model {
    func pasteFromShelf() {
        if !pasteAttachment(.general) { attachmentError("Copy a file or image first, or choose one from Finder.") }
    }
}

import AVFoundation

// Record only after a click, with a two-minute hard stop. Sending is a
// separate action and uses the same file identity checks as other attachments.
final class VoiceDraft: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?
    private var voiceURL: URL?
    weak var owner: Model?

    func start(_ owner:Model) {
        self.owner = owner
        AVCaptureDevice.requestAccess(for:.audio) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, let owner = self.owner, owner.voice === self, !owner.hidden else { return }
                guard granted else {
                    owner.voice = nil
                    owner.attachmentError("Allow microphone access in Privacy & Security to record audio.")
                    return
                }
                do {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".m4a")
                    guard FileManager.default.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600])
                    else { throw CocoaError(.fileWriteUnknown) }
                    self.voiceURL = url
                    let recorder = try AVAudioRecorder(url:url,settings:[
                        AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:44100,
                        AVNumberOfChannelsKey:1, AVEncoderAudioQualityKey:AVAudioQuality.high.rawValue])
                    recorder.delegate = self
                    self.recorder = recorder
                    guard recorder.record(forDuration:120) else { throw CocoaError(.fileWriteUnknown) }
                    owner.recordingSince = Date()
                } catch {
                    self.cancel()
                    owner.attachmentError("Couldn’t start recording.")
                }
            }
        }
    }
    func finish() {
        guard let recorder else { cancel(); return }
        recorder.stop()
    }
    func cancel() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if let voiceURL { try? FileManager.default.removeItem(at:voiceURL) }
        voiceURL = nil
        if owner?.voice === self {
            owner?.recordingSince = nil
            owner?.voice = nil
        }
    }
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        guard let owner, owner.voice === self, flag, !owner.hidden, let asset = TrayAsset.snapshot(recorder.url) else {
            cancel()
            return
        }
        voiceURL = nil
        owner.recordingSince = nil
        owner.voice = nil
        owner.attach(Attachment(label:"Voice message",content:"",stagedImage:asset,symbol:"waveform"))
    }
}

extension Model {
    func beginVoice() {
        guard viaMessages, canAttach, !hasAttachment, !hidden else { return }
        closeShelf()
        let draft = VoiceDraft()
        voice = draft
        draft.start(self)
    }
}
