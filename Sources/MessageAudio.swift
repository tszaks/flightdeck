import AVFoundation
import SwiftUI

struct AudioOverview {
    let duration: TimeInterval
    let peaks: [CGFloat]

    // Sample bounded windows instead of decoding a whole recording for each
    // visible bubble. Only the selected clip ever creates a player.
    static func read(_ asset:TrayAsset) -> Self? {
        guard asset.current, let file = try? AVAudioFile(forReading:asset.url),
              file.length > 0, file.processingFormat.sampleRate > 0,
              file.processingFormat.channelCount <= 8,
              let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:2048) else { return nil }
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration.isFinite, duration > 0, duration < 86400 else { return nil }
        var peaks = [CGFloat]()
        for i in 0..<40 {
            guard !Task.isCancelled else { return nil }
            let start = file.length * Int64(i) / 40
            let size = min(2048,max(1,file.length / 40))
            file.framePosition = start
            do { try file.read(into:buffer,frameCount:AVAudioFrameCount(size)) } catch { return nil }
            guard let channels = buffer.floatChannelData else { return nil }
            var peak: Float = 0
            for c in 0..<Int(file.processingFormat.channelCount) {
                for frame in 0..<Int(buffer.frameLength) {
                    peak = max(peak,abs(channels[c][frame]))
                }
            }
            peaks.append(CGFloat(min(1,peak)))
        }
        guard asset.current else { return nil }
        let scale = max(0.01,peaks.max() ?? 0)
        return Self(duration:duration,peaks:peaks.map { sqrt($0/scale) })
    }

    static func time(_ seconds:TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 86400 else { return "–:––" }
        let whole = Int(seconds.rounded(.up))
        return String(format:"%d:%02d",whole/60,whole%60)
    }
}

// Limit file decoding to one visible recording at a time. Scrolling past
// a row cancels queued work before it opens another local file.
private actor OverviewReader {
    static let shared = OverviewReader()
    func read(_ asset:TrayAsset) -> AudioOverview? {
        guard !Task.isCancelled else { return nil }
        return AudioOverview.read(asset)
    }
}

protocol ClipPlayer: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    var isPlaying: Bool { get }
    func play() -> Bool
    func pause()
    func stop()
}

extension AVAudioPlayer: ClipPlayer {}

final class MessageAudio: ObservableObject {
    struct Clip: Equatable {
        let turn: UUID? // nil identifies a recording still in the composer
        let asset: TrayAsset
    }

    @Published private(set) var clip: Clip?
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var progress: Double = 0
    private var player: ClipPlayer?
    private var timer: Timer?
    private var request: UUID?

    var prepare: (TrayAsset,@escaping (ClipPlayer?) -> Void) -> Void = { asset,done in
        DispatchQueue.global(qos:.userInitiated).async {
            let player = asset.current ? try? AVAudioPlayer(contentsOf:asset.url) : nil
            let ready = player?.prepareToPlay() == true
            DispatchQueue.main.async { done(ready ? player : nil) }
        }
    }

    func toggle(_ selected:Clip, start:Double, valid:@escaping () -> Bool, failed:@escaping () -> Void) {
        guard valid(), selected.asset.current else { stop(); failed(); return }
        if clip == selected {
            if loading { stop(); return }
            if playing {
                player?.pause()
                playing = false
                timer?.invalidate()
                timer = nil
            } else { resume(failed) }
            return
        }
        stop()
        let token = UUID()
        request = token
        clip = selected
        loading = true
        prepare(selected.asset) { [weak self] ready in
            guard let self, self.request == token else { return }
            self.request = nil
            self.loading = false
            guard valid(), selected.asset.current, let ready, ready.duration.isFinite, ready.duration > 0 else {
                self.stop()
                failed()
                return
            }
            self.player = ready
            self.seek(start)
            self.resume(failed)
        }
    }

    func seek(_ fraction:Double) {
        guard fraction.isFinite, let player else { return }
        progress = min(1,max(0,fraction))
        player.currentTime = player.duration * progress
    }

    private func resume(_ failed:() -> Void) {
        guard let player else { return }
        if progress >= 1 { seek(0) }
        guard player.play() else { stop(); failed(); return }
        playing = true
        let tick = Timer(timeInterval:0.1,repeats:true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.update()
        }
        timer = tick
        RunLoop.main.add(tick,forMode:.common)
    }

    func update() {
        guard let player, playing else { return }
        guard player.isPlaying else { stop(); return }
        progress = min(1,max(0,player.currentTime / player.duration))
    }

    func retainOnlyVisible(_ turns:[ConversationTurn]) {
        guard let clip, clip.turn != nil else { return }
        guard let item = turns.first(where:{ $0.id == clip.turn }), item.native?.retracted != true,
              item.native?.parts?.contains(where:{ $0.asset == clip.asset }) == true else {
            stop()
            return
        }
    }

    func stopDraft() {
        if let clip, clip.turn == nil { stop() }
    }

    func stop() {
        request = nil
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        clip = nil
        playing = false
        loading = false
        progress = 0
    }
}

struct AudioBubble: View {
    @ObservedObject var playback: MessageAudio
    let clip: MessageAudio.Clip
    let outgoing: Bool
    let valid: () -> Bool
    let failed: () -> Void
    let drag: (() -> NSItemProvider)?
    @State private var overview: AudioOverview?
    @State private var pending: Double = 0
    @State private var scrub: Double?

    private var active: Bool { playback.clip == clip }
    private var fraction: Double { scrub ?? (active ? playback.progress : pending) }
    private var remaining: String {
        guard let duration = overview?.duration else { return "–:––" }
        return AudioOverview.time(duration * (1-fraction))
    }
    private func seek(_ value:Double) {
        let value = min(1,max(0,value))
        if active { playback.seek(value) }
        else { pending = value }
    }

    var body: some View {
        HStack(spacing:10) {
            Button {
                playback.toggle(clip,start:pending,valid:valid,failed:failed)
                pending = 0
            } label: {
                if active && playback.loading {
                    ProgressView().controlSize(.small).frame(width:26,height:26)
                } else {
                    Image(systemName:active && playback.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size:25)).frame(width:26,height:26)
                }
            }.buttonStyle(.plain)
                .accessibilityLabel(active && playback.loading ? "Cancel loading" :
                    active && playback.playing ? "Pause audio" : "Play audio")
            GeometryReader { geometry in
                let width = max(1,geometry.size.width)
                Canvas { context,size in
                    let peaks = overview?.peaks ?? Array(repeating:0,count:40)
                    let stride = size.width / CGFloat(peaks.count)
                    for (index,peak) in peaks.enumerated() {
                        let height = max(3,peak * 22)
                        let rect = CGRect(x:stride * (CGFloat(index)+0.5)-1.2,y:(size.height-height)/2,width:2.4,height:height)
                        let played = Double(index) < fraction * Double(peaks.count)
                        let color: Color = outgoing ? .white : (played ? .blue : .primary)
                        context.fill(Path(roundedRect:rect,cornerRadius:1.2),
                                     with:.color(color.opacity(played ? 1 : 0.43)))
                    }
                }.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0)
                        .onChanged { scrub = min(1,max(0,$0.location.x / width)) }
                        .onEnded { seek($0.location.x / width); scrub = nil })
            }.frame(width:156,height:30)
                .accessibilityElement(children:.ignore).accessibilityLabel("Audio position")
                .accessibilityValue(remaining + " remaining")
                .accessibilityAdjustableAction { direction in
                    guard let duration = overview?.duration else { return }
                    seek(fraction + (direction == .increment ? 5 : -5)/duration)
                }
            let time = Text(remaining).font(.callout.monospacedDigit()).lineLimit(1)
                .frame(minWidth:38,alignment:.trailing)
            if let drag { time.onDrag(drag) } else { time }
        }
        .foregroundStyle(outgoing ? Color.white : Color.primary)
        .padding(.horizontal,12).frame(height:44)
        .background(outgoing ? Color(red:0.02,green:0.42,blue:0.87) : Color.primary.opacity(0.1),in:Capsule())
        .task(id:clip.asset) {
            let asset = clip.asset
            let result = await OverviewReader.shared.read(asset)
            if !Task.isCancelled { overview = result }
        }
        .onDisappear { if active && !valid() { playback.stop() } }
    }
}

struct RecordingControls: View {
    @ObservedObject var voice: VoiceDraft
    var body: some View {
        HStack(spacing:10) {
            if voice.phase == .requesting || voice.phase == .finishing {
                DelayedSpinner()
            } else {
                let paused = voice.phase == .paused
                Canvas { context,size in
                    for (i,level) in voice.levels.reversed().enumerated() {
                        let h = max(3,level * size.height)
                        let bar = CGRect(x:size.width-CGFloat(i+1)*4,y:(size.height-h)/2,width:2.5,height:h)
                        context.fill(Path(roundedRect:bar,cornerRadius:1.25),with:.color(paused ? .secondary : .red))
                    }
                }.frame(width:128,height:22).accessibilityHidden(true)
                Text(AudioOverview.time(voice.elapsed.rounded(.down)))
                    .font(.callout.monospacedDigit()).foregroundStyle(paused ? Color.secondary : .red)
                    .accessibilityLabel(paused ? "Recording paused" : "Recording")
                    .accessibilityValue(AudioOverview.time(voice.elapsed.rounded(.down)))
                Button { voice.togglePause() } label: {
                    Image(systemName:paused ? "mic.circle.fill" : "pause.circle").font(.system(size:22))
                }.help(paused ? "Resume recording (Space)" : "Pause recording (Space)")
                    .accessibilityLabel(paused ? "Resume recording" : "Pause recording")
                Button { voice.finish() } label: {
                    Image(systemName:"stop.circle.fill").font(.system(size:23)).foregroundStyle(.red)
                }.help("Stop and review (Return)").accessibilityLabel("Stop and review")
            }
            Button { voice.cancel() } label: {
                Image(systemName:"trash").frame(width:24,height:28)
            }.help("Discard recording (Esc)").accessibilityLabel("Discard recording")
        }.buttonStyle(.plain).fixedSize()
    }
}
