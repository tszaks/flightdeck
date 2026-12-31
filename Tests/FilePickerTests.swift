import AppKit

extension Tests {
    static func filePickerTests() throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/picker-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        func fixture(_ script:String) throws -> URL {
            let executable = root.appendingPathComponent(UUID().uuidString)
            try ("#!/bin/sh\n"+script+"\n").write(to:executable,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
            return executable
        }
        let picker = FilePicker()
        var results = [FilePicker.Result]()
        func pump(_ seconds:Double) {
            let deadline = Date().addingTimeInterval(seconds)
            while picker.busy && deadline > Date() {
                RunLoop.main.run(until:Date().addingTimeInterval(0.005))
            }
        }
        let stuck = try fixture("exec /bin/sleep 4")
        let ready = try fixture(#"printf '\001'; sleep 0.3"#)
        let choose = try fixture(#"printf '\001file:///tmp/example%20name.png'"#.replacingOccurrences(of:"%",with:"%%"))
        var responsive = false
        picker.start(executable:stuck,timeout:0.15) { results.append($0) }
        DispatchQueue.main.async { responsive = picker.busy }
        pump(1)
        check(responsive && !picker.busy && results == [.unavailable],"blocked system picker cannot block launcher")
        picker.start(executable:ready,timeout:0.15) { results.append($0) }
        pump(1)
        check(results.last == .cancelled,"ready picker allows unhurried choice")
        picker.start(executable:stuck) { results.append($0) }
        picker.cancel()
        picker.start(executable:choose) { results.append($0) }
        pump(1)
        check(results.count == 3 && results.last == .chosen(URL(string:"file:///tmp/example%20name.png")!),"cancel and retry without stale result")
        picker.start(executable:try fixture(#"printf '\001https://example.org'"#)) { results.append($0) }
        pump(1)
        check(results.last == .unavailable,"reject non-file response")
        picker.start(executable:try fixture(#"printf '\001["file:///tmp/a.pdf","file:///tmp/b.mp4"]'"#), multiple:true) { results.append($0) }
        pump(1)
        check(results.last == .files([URL(fileURLWithPath:"/tmp/a.pdf"),URL(fileURLWithPath:"/tmp/b.mp4")]),"picker preserves file order")
        picker.start(executable:try fixture(#"printf '\001["file:///tmp/a.pdf","https://example.com"]'"#), multiple:true) { results.append($0) }
        pump(1)
        check(results.last == .unavailable,"reject mixed file and network response")
        check(ThumbnailLoader.queue.maxConcurrentOperationCount == 2,"bounded thumbnail reads")
    }
}
