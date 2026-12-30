import AppKit

enum Brand {
    // The two strokes of the app icon simplified for the monochrome menu bar.
    static let mark: NSImage = {
        let icon = NSImage(size: NSSize(width: 19, height: 18), flipped: true) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 4, y: 6))
            path.curve(
                to: NSPoint(x: 9, y: 2.2), controlPoint1: NSPoint(x: 5.2, y: 3),
                controlPoint2: NSPoint(x: 6.5, y: 2.2))
            path.line(to: NSPoint(x: 18.5, y: 2))
            path.curve(
                to: NSPoint(x: 13, y: 6), controlPoint1: NSPoint(x: 17, y: 5.4),
                controlPoint2: NSPoint(x: 15.6, y: 6))
            path.close()
            path.move(to: NSPoint(x: 1, y: 16))
            path.line(to: NSPoint(x: 3.5, y: 10.2))
            path.curve(
                to: NSPoint(x: 7.6, y: 7.5), controlPoint1: NSPoint(x: 4.3, y: 8.2),
                controlPoint2: NSPoint(x: 5.6, y: 7.5))
            path.line(to: NSPoint(x: 14.6, y: 7.5))
            path.line(to: NSPoint(x: 13.5, y: 9.5))
            path.curve(
                to: NSPoint(x: 11, y: 10.6), controlPoint1: NSPoint(x: 13, y: 10.5),
                controlPoint2: NSPoint(x: 12, y: 10.6))
            path.line(to: NSPoint(x: 7.6, y: 10.6))
            path.line(to: NSPoint(x: 5.6, y: 14.7))
            path.curve(
                to: NSPoint(x: 3.5, y: 16), controlPoint1: NSPoint(x: 5.1, y: 15.7),
                controlPoint2: NSPoint(x: 4.5, y: 16))
            path.close()
            NSColor.black.setFill()
            path.fill()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = product
        return icon
    }()
}
