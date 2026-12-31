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

extension Attachment {
    var messageFiles: [TrayAsset] {
        if let stagedImage { return [stagedImage] }
        return chosenPhotos.isEmpty ? captures : chosenPhotos
    }
}

extension Model {
    static let photoExtensions: Set<String> = ["png","jpg","jpeg","gif","heif","heic","webp"]
    static let messageExtensions = photoExtensions.union(["mp4","m4v","mov","m4a","mp3","wav","pdf","txt","md","csv"])
    var outgoingImages: [TrayAsset] {
        guard viaMessages, let attachment else { return [] }
        return attachment.messageFiles
    }
    var draftRecording: TrayAsset? {
        guard viaMessages, let batch = attachment else { return nil }
        return batch.messageFiles.first { batch.ownedFiles.contains($0) && $0.url.pathExtension == "m4a" }
    }

    var attachmentHeight: CGFloat {
        guard hasAttachment, replies == nil else { return 0 }
        if draftRecording != nil { return outgoingImages.count > 1 ? 94 : 52 }
        return 42
    }

    var canAttach: Bool { voice == nil && !running && control == nil && tool == nil && !actions && preview == nil }

    func attachmentError(_ message: String) {
        warning = message
        resize()
    }

    func appendMessageFiles(_ incoming:Attachment) {
        var files = outgoingImages
        for file in incoming.messageFiles where !files.contains(file) {
            guard !files.contains(where:{ $0.url == file.url }), file.current else {
                incoming.remove()
                attachmentError("A file changed. Remove it and choose it again.")
                return
            }
            files.append(file)
        }
        guard files.count <= 12 else {
            incoming.remove()
            attachmentError("Attach up to 12 files at once.")
            return
        }
        var captures = attachment?.captures ?? []
        for item in incoming.captures where !captures.contains(item) { captures.append(item) }
        let references = (attachment?.trayReferences ?? []).union(incoming.trayReferences)
        let owned = (attachment?.temporaryFiles ?? []).union(incoming.temporaryFiles)
        updateMessageFiles(files,captures:captures,references:references,owned:owned)
    }

    func removeMessageFile(_ file:TrayAsset) {
        guard viaMessages, let batch = attachment, batch.messageFiles.contains(file) else { return }
        if draftRecording == file { messageAudio.stopDraft() }
        let owned = batch.temporaryFiles
        if owned.contains(file), file.current { try? FileManager.default.removeItem(at:file.url) }
        if preview == file.url { preview = nil }
        updateMessageFiles(batch.messageFiles.filter { $0 != file },
            captures:batch.captures.filter { $0 != file },references:batch.trayReferences.subtracting([file]),
            owned:owned.subtracting([file]))
    }

    private func updateMessageFiles(_ files:[TrayAsset],captures:[TrayAsset],
                                    references:Set<TrayAsset>,owned:Set<TrayAsset>) {
        let label = files.count == 1 ? files[0].url.lastPathComponent : "\(files.count) files"
        attachment = files.isEmpty ? nil : Attachment(label:label,content:"",trayReferences:references,
            captures:captures,chosenPhotos:files,ownedFiles:owned)
        target = nil
        replying = true
        warning = settingsWarning
        refreshAttachment()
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
            guard assets.count == urls.count else { attachmentError("This file isn’t available."); return }
            guard assets.allSatisfy({ $0.size <= 50 * 1024 * 1024 }) else {
                attachmentError("Choose files up to 50 MB each.")
                return
            }
            attach(Attachment(label:"Files",content:"",chosenPhotos:assets))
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

    struct MessageDrop {
        let id = UUID()
        let session: String?
        let recipient: String?
        var files: [URL]?
    }

    private func resolveDrop(_ id:UUID, files:[URL]) {
        guard let index = pendingDrops.firstIndex(where:{ $0.id == id }), pendingDrops[index].files == nil else { return }
        pendingDrops[index].files = files
        while let first = pendingDrops.first, let urls = first.files {
            pendingDrops.removeFirst()
            guard canAttach, viaMessages, !hidden, first.session == session,
                  first.recipient == linkedAddress, replies == nil, edit == nil else { continue }
            if urls.isEmpty { attachmentError("Couldn’t read every dropped file.") }
            else { attachFiles(urls) }
        }
    }

    func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        guard canAttach else { return false }
        guard (1...(viaMessages ? 12 : 1)).contains(providers.count) else {
            attachmentError(viaMessages ? "Drop up to 12 files." : "Drop one file or folder at a time.")
            return false
        }
        let revision = generation
        let drop = viaMessages ? MessageDrop(session:session,recipient:linkedAddress) : nil
        if let drop {
            pendingDrops.append(drop)
            DispatchQueue.main.asyncAfter(deadline:.now()+15) { [weak self] in
                self?.resolveDrop(drop.id,files:[])
            }
        }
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
            guard let self else { return }
            let urls = selection.compactMap { $0 }
            let valid = urls.count == providers.count && urls.allSatisfy(\.isFileURL)
            if let drop {
                self.resolveDrop(drop.id,files:valid ? urls : [])
                return
            }
            guard self.generation == revision, self.canAttach, !self.viaMessages else { return }
            guard valid else {
                self.attachmentError("Couldn’t read every dropped file.")
                return
            }
            self.attachFiles(urls)
        }
        return true
    }
}

struct MessageFiles: View {
    @ObservedObject var model: Model

    private func name(_ file:TrayAsset) -> String {
        guard model.attachment?.ownedFiles.contains(file) == true else { return file.url.lastPathComponent }
        return Self.photo(file) ? "Pasted image" : "Voice message"
    }

    private func preview(_ file:TrayAsset) {
        guard file.current, model.outgoingImages.contains(file) else {
            model.attachmentError("This file changed. Remove it and choose it again.")
            return
        }
        if model.shelf != nil { model.closeShelf() }
        model.preview = file.url
        model.resize()
    }

    static func photo(_ file:TrayAsset) -> Bool {
        Model.photoExtensions.contains(file.url.pathExtension.lowercased())
    }

    static func visibleCount(_ files:[TrayAsset],width:CGFloat) -> Int {
        var used: CGFloat = 0
        for (i,file) in files.reversed().enumerated() {
            used += (i == 0 ? 0 : 7) + (photo(file) ? 79 : 156)
            if used + (i+1 < files.count ? 80 : 0) > width { return i }
        }
        return files.count
    }

    private func chip(_ file:TrayAsset) -> some View {
        let label = name(file)
        return HStack(spacing:4) {
            Button { preview(file) } label: {
                if Self.photo(file) {
                    Thumbnail(url:file.url).frame(width:48,height:30)
                        .clipShape(RoundedRectangle(cornerRadius:7,style:.continuous))
                } else {
                    Label(label,systemImage:file.url.pathExtension == "m4a" ? "waveform" : "doc")
                        .font(.callout).lineLimit(1).truncationMode(.middle)
                        .padding(.leading,7).frame(width:125,alignment:.leading)
                }
            }.buttonStyle(.plain).help(label).accessibilityLabel("Preview " + label)
            Button { model.removeMessageFile(file) } label: {
                Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                    .frame(width:21,height:28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Remove " + label).help("Remove " + label)
        }.padding(.leading,2).padding(.trailing,4).frame(height:34)
            .background(.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:9,style:.continuous))
    }

    var body: some View {
        let recording = model.draftRecording
        let files = model.outgoingImages.filter { $0 != recording }
        VStack(spacing:0) {
            if let recording {
                HStack(spacing:10) {
                    AudioBubble(playback:model.messageAudio,clip:.init(turn:nil,asset:recording),outgoing:false,
                        valid:{ !model.hidden && model.voice == nil && model.draftRecording == recording },
                        failed:{ model.attachmentError("Couldn’t play the recording. Remove it and record again.") },
                        drag:nil)
                        .id(recording)
                    Button { model.removeMessageFile(recording) } label: {
                        Image(systemName:"trash").frame(width:28,height:30)
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Discard recording").accessibilityLabel("Discard recording")
                }.padding(.horizontal,16).frame(maxWidth:.infinity,alignment:.leading).frame(height:52)
            }
            if !files.isEmpty { fileRow(files) }
        }.layoutPriority(3)
    }

    private func fileRow(_ files:[TrayAsset]) -> some View {
        GeometryReader { geometry in
            let count = Self.visibleCount(files,width:geometry.size.width)
            let overflow = files.count-count
            HStack(spacing:7) {
                if overflow > 0 {
                    Menu("+\(overflow)") {
                        ForEach(Array(files.prefix(overflow).enumerated()),id:\.element) { index,file in
                            Menu("\(index+1). " + name(file)) {
                                Button("Preview") { preview(file) }
                                Button("Remove") { model.removeMessageFile(file) }
                            }
                        }
                    }.fixedSize().accessibilityLabel("\(overflow) more attachments")
                }
                ForEach(Array(files.suffix(count)),id:\.self) { file in chip(file) }
            }.frame(height:42)
        }.padding(.horizontal,16).frame(height:42).layoutPriority(3)
    }
}

struct AttachmentChip: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 8) {
            let captures = model.attachment?.captures ?? []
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
protocol VoiceRecorder: AnyObject {
    var currentTime:TimeInterval { get }
    func record(forDuration duration:TimeInterval) -> Bool
    func pause()
    func stop()
    func updateMeters()
    func averagePower(forChannel channelNumber:Int) -> Float
}
extension AVAudioRecorder: VoiceRecorder {}

final class VoiceDraft: NSObject, AVAudioRecorderDelegate, ObservableObject {
    enum Phase { case requesting, recording, paused, finishing }
    @Published private(set) var phase: Phase = .requesting
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels = [CGFloat]()
    private var recorder: VoiceRecorder?
    private var meter: Timer?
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
                    recorder.isMeteringEnabled = true
                    self.begin(recorder)
                } catch {
                    self.cancel()
                    owner.attachmentError("Couldn’t start recording.")
                }
            }
        }
    }
    func begin(_ device:VoiceRecorder) {
        recorder = device
        resume()
    }

    private func resume() {
        guard let recorder, elapsed < 120, recorder.record(forDuration:120-elapsed) else {
            cancel()
            owner?.attachmentError("Couldn’t start recording.")
            return
        }
        phase = .recording
        let timer = Timer(timeInterval:0.08,repeats:true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.sample()
        }
        meter = timer
        RunLoop.main.add(timer,forMode:.common)
    }

    func sample() {
        guard phase == .recording, let recorder else { return }
        elapsed = min(120,max(elapsed,recorder.currentTime))
        if elapsed >= 120 { finish(); return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel:0)
        levels = Array(levels.suffix(31)) + [CGFloat(min(1,max(0,(power+50)/50)))]
    }

    func togglePause() {
        if phase == .paused { resume(); return }
        guard phase == .recording, let recorder else { return }
        sample()
        guard phase == .recording else { return }
        recorder.pause()
        meter?.invalidate()
        phase = .paused
    }

    func finish() {
        guard phase == .recording || phase == .paused else { return }
        phase = .finishing
        meter?.invalidate()
        recorder?.stop()
    }

    func cancel() {
        meter?.invalidate()
        (recorder as? AVAudioRecorder)?.delegate = nil
        recorder?.stop()
        recorder = nil
        if let voiceURL { try? FileManager.default.removeItem(at:voiceURL) }
        voiceURL = nil
        if owner?.voice === self {
            owner?.voice = nil
        }
    }
    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        guard owner?.voice === self else { return }
        cancel()
        owner?.attachmentError("Couldn’t save the recording. Please record again.")
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        meter?.invalidate()
        guard let owner, owner.voice === self, !owner.hidden else { cancel(); return }
        guard flag, let file = voiceURL, recorder.url.resolvingSymlinksInPath() == file.resolvingSymlinksInPath(),
              let asset = TrayAsset.snapshot(file) else {
            cancel()
            owner.attachmentError("Couldn’t save the recording. Please record again.")
            return
        }
        voiceURL = nil
        self.recorder = nil
        owner.voice = nil
        owner.attach(Attachment(label:"Voice message",content:"",stagedImage:asset,symbol:"waveform"))
    }
}

extension Model {
    func beginVoice() {
        guard viaMessages, canAttach, !hasAttachment, pendingDrops.isEmpty, !hidden else { return }
        messageAudio.stop()
        closeShelf()
        let draft = VoiceDraft()
        voice = draft
        draft.start(self)
    }
}

// A menu can outlive its message. Recheck the visible row and the selected
// attachment before handing a file to another app.
extension Model {
    func messageAsset(_ turn:ConversationTurn, part:NativeMessage.Part) -> TrayAsset? {
        guard !hidden, viaMessages, nativeChat != nil,
              let row = turn.native, row.id > 0, row.retracted != true,
              let asset = part.asset, asset.url.isFileURL, (asset.url.host ?? "").isEmpty,
              let location = turn.attachmentURL(part), location.isFileURL,
              location.path.utf8.elementsEqual(asset.url.path.utf8) else { return nil }
        let visible = replies?.items ?? (transcript + [currentExchange])
        guard let current = visible.first(where:{ $0.id == turn.id && $0.native?.id == row.id }),
              current.native?.retracted != true,
              current.mediaParts.contains(where:{ candidate in
                  candidate.photo == part.photo && candidate.file == part.file && candidate.asset == asset &&
                      current.attachmentURL(candidate) == location
              }), asset.current else { return nil }
        return asset
    }

    func copyMessageAsset(_ turn:ConversationTurn, part:NativeMessage.Part,
                          to board:NSPasteboard = .general, completion:@escaping (Bool)->Void) {
        guard let asset = messageAsset(turn,part:part) else {
            attachmentError("This attachment changed or is no longer available.")
            completion(false)
            return
        }
        let count = board.changeCount
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let item: NSPasteboardItem?
            if part.photo != nil {
                item = try? TrayBridge.prepare([asset]).first
            } else {
                let file = NSPasteboardItem()
                item = file.setString(asset.url.absoluteString,forType:.fileURL) ? file : nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.messageAsset(turn,part:part) == asset, board.changeCount == count else {
                    completion(false)
                    return
                }
                guard let item else {
                    self.attachmentError("Couldn’t copy this attachment.")
                    completion(false)
                    return
                }
                board.clearContents()
                let success = board.writeObjects([item])
                if !success { self.attachmentError("Couldn’t copy this attachment.") }
                completion(success)
            }
        }
    }

    func dragMessageAsset(_ turn:ConversationTurn, part:NativeMessage.Part) -> NSItemProvider {
        let provider = NSItemProvider()
        guard let asset = messageAsset(turn,part:part) else { return provider }
        let type = UTType(filenameExtension:asset.url.pathExtension) ?? .data
        provider.suggestedName = asset.url.lastPathComponent
        // No open-in-place access. The destination receives a copy.
        provider.registerFileRepresentation(forTypeIdentifier:type.identifier,fileOptions:[],visibility:.all) { complete in
            if asset.current { complete(asset.url,false,nil) }
            else { complete(nil,false,CocoaError(.fileReadNoSuchFile)) }
            return nil
        }
        return provider
    }
}
