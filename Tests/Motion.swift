import AppKit

extension Tests {
    static func motionTests() throws {
        var lookups = 0
        let icons = PanelIcons { _ in
            lookups += 1
            return NSImage(size: NSSize(width: 28, height: 28))
        }
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "README.md")
        for _ in 0..<100 { _ = icons.image(for: file) }
        check(lookups == 1, "icon cached across redraws")
        var report = [String]()
        var count = 0
        for hz in [60, 90, 120, 144] {
            let step = 1.0 / Double(hz)
            var motion = PanelMotion(68)
            var longest = 0
            var largest = 0.0
            for end in [389.0, 125, 460, 68, 112, 300, 68] {
                motion.aim(at: end)
                var frames = 0
                while !motion.settled && frames < hz {
                    let before = motion.height
                    motion.advance(seconds: step)
                    let change = abs(before - motion.height)
                    largest = max(largest, change)
                    check(change > 0 && change < 0.25 * 392, "no hold or full-height snap")
                    check(
                        (before - end) * (motion.height - end) >= 0 && abs(motion.height - end) < abs(before - end),
                        "monotone approach")
                    frames += 1
                    count += 1
                }
                check(
                    motion.settled && motion.height == end && Double(frames) * step < 0.3,
                    "settles exactly within 300ms")
                longest = max(frames, longest)
            }
            report.append(
                "\(hz) Hz simulation · longest settle \(Int(Double(longest)*step*1000)) ms · largest step \(Int(largest)) pt"
            )
            let targets: [CGFloat] = [389, 257, 169, 125, 68, 389, 81, 340, 460, 68]
            for i in 0..<1500 {
                let before = motion.height
                if i % 3 == 0 { motion.aim(at: targets[(i / 3) % targets.count]) }
                check(before == motion.height, "retarget preserves position")
                motion.advance(seconds: i % 41 == 0 ? 0.1 : step)
                check(
                    motion.height.isFinite && (68...460).contains(motion.height), "no excursions during reversals")
                count += 1
            }
            motion.aim(at: 68)
            for _ in 0..<hz { motion.advance(seconds: step) }
            check(motion.settled && motion.height == 68, "no stale destination")
        }

        let model = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        let panel = LauncherPanel(model)
        guard let surface = panel.contentView as? PanelSurface, let field = panel.queryField else {
            check(false, "surface attached")
            return
        }
        panel.setContentSize(NSSize(width: 744, height: 524))
        var positions = [CGFloat]()
        for target: CGFloat in [460, 68, 257, 389] {
            for h in stride(from: CGFloat(68), through: 460, by: 4) {
                surface.present(height: h, destination: target)
                let point = field.convert(field.bounds, to: surface)
                positions.append(point.midY)
                check(surface.glass.frame.maxY == 492 && surface.glass.frame.height == h, "anchored glass")
                check(surface.viewport.child.frame.height == target, "no intermediate content resize")
                check(surface.shade.shadowPath?.boundingBoxOfPath == surface.glass.frame, "shadow follows glass")
                count += 1
            }
        }
        model.question = "Thread"
        model.answer = "Reply"
        model.status = "Finn"
        panel.contentView?.layoutSubtreeIfNeeded()
        for height in stride(from: CGFloat(68), through: 420, by: 8) {
            surface.present(height: height, destination: 420)
            let viewport = surface.viewport
            check(abs(viewport.child.frame.maxY - viewport.bounds.maxY) <= 0.5, "keep composer on the glass during expansion")
        }
        let travel = positions.max()! - positions.min()!
        check(travel <= 0.5 && !panel.isVisible, "field drift \(travel) points")
        report.append(
            "Offscreen search field drift: \(travel) pt. \(count) sampled steps including retargets. No live display timing measured."
        )
        print(report.joined(separator: "\n"))
        try report.joined(separator: "\n").write(toFile: "dist/proof/motion.txt", atomically: true, encoding: .utf8)
    }
}
