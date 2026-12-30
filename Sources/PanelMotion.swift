import AppKit

// Analytic critically damped motion. A new destination changes acceleration
// without restarting the clock or scheduling another window animation.
struct PanelMotion {
    private(set) var height: CGFloat
    private(set) var velocity: CGFloat = 0
    private(set) var target: CGFloat
    var settled: Bool { height == target && velocity == 0 }

    init(_ height: CGFloat) {
        self.height = height
        self.target = height
    }

    mutating func aim(at value: CGFloat) {
        guard value != target else { return }
        target = value
        if (target - height) * velocity <= 0 { velocity = 0 }
    }

    mutating func advance(seconds: Double) {
        guard seconds > 0, !settled else { return }
        let dt = min(seconds, 1.0 / 40)
        let rate = 39.0
        let decay = exp(-rate * dt)
        let delta = height - target
        let slope = velocity + rate * delta
        let next = (delta + slope * dt) * decay
        if abs(next) < 0.25 || next * delta <= 0 {
            height = target
            velocity = 0
        } else {
            height = target + next
            velocity = (velocity - rate * slope * dt) * decay
        }
    }
}

// A stable layout for SwiftUI. The viewport reveals it from the top while
// the glass moves, so rows and scroll positions don't reflow on every frame.
final class PanelViewport: NSView {
    override var isFlipped: Bool { true }
    let child: NSView
    var destination: CGFloat? { didSet { needsLayout = true } }

    init(_ content: NSView) {
        child = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let frame = NSRect(x: 0, y: 0, width: bounds.width, height: destination ?? bounds.height)
        if child.frame != frame { child.frame = frame }
    }
}

// Drawing a new highlight or moving the glass should not require a fresh
// Launch Services lookup for every visible row.
final class PanelIcons {
    static let shared = PanelIcons()
    private let cache = NSCache<NSURL, NSImage>()
    private let lookup: (URL) -> NSImage

    init(lookup: @escaping (URL) -> NSImage = { NSWorkspace.shared.icon(forFile: $0.path) }) {
        self.lookup = lookup
        cache.countLimit = 128
    }

    func image(for url: URL) -> NSImage {
        if let image = cache.object(forKey: url as NSURL) { return image }
        let image = lookup(url)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
