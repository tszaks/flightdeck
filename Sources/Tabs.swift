import AppKit

// AppleScript runs on the main thread of a short-lived helper, never on the
// launcher's input thread. No titles or queries are put into process arguments.
struct TabRecord: Codable {
    let name: String
    let bundle: String
    let title: String
    let window: Int32
    let tab: Int32

    static let aside = "at.studio.AsideBrowser"
    static let browsers = [
        ("Aside", aside), ("Safari", "com.apple.Safari"), ("Google Chrome", "com.google.Chrome"),
        ("Brave Browser", "com.brave.Browser"), ("Microsoft Edge", "com.microsoft.edgemac"),
    ]
    var asideWindow: String?
    var asideTab: String?

    static let asideList = """
        tell application id "at.studio.AsideBrowser"
            set output to {}
            repeat with w in windows
                if (mode of w as text) is not "incognito" then
                    set wid to id of w as text
                    set namesList to name of every tab of w
                    set idsList to id of every tab of w
                    repeat with n from 1 to count of namesList
                        set end of output to {item n of namesList, wid, item n of idsList}
                    end repeat
                end if
            end repeat
            return output
        end tell
        """

    static func asideRecord(_ row:NSAppleEventDescriptor) -> TabRecord? {
        guard let title = row.atIndex(1)?.stringValue, let wid = row.atIndex(2)?.stringValue,
              let tid = row.atIndex(3)?.stringValue, !wid.isEmpty, !tid.isEmpty else { return nil }
        return TabRecord(name:"Aside",bundle:aside,title:title,window:0,tab:0,asideWindow:wid,asideTab:tid)
    }

    var asideSwitch: String? {
        guard bundle == Self.aside, let wid = asideWindow, let tid = asideTab,
              [wid,tid].allSatisfy({ $0.range(of:#"\A[A-Za-z0-9_.:/+-]{1,256}\z"#,options:.regularExpression) != nil }) else { return nil }
        return """
            tell application id "at.studio.AsideBrowser"
                repeat with w in windows
                    if (id of w as text) is "\(wid)" and (mode of w as text) is not "incognito" then
                        set idsList to id of every tab of w
                        repeat with n from 1 to count of idsList
                            if (item n of idsList as text) is "\(tid)" then
                                set active tab index of w to n
                                set index of w to 1
                                activate
                                return true
                            end if
                        end repeat
                    end if
                end repeat
                return false
            end tell
            """
    }

    static func sources(includeOthers: Bool) -> [(String,String)] {
        browsers.filter { includeOthers || $0.1 == aside }
    }

    static func collect() -> [TabRecord] {
        var items = [TabRecord]()
        for (name, bundle) in sources(includeOthers:CommandLine.arguments.contains("--include-other-browsers"))
        where !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            let safari = name == "Safari"
            let list = bundle == aside ? asideList : """
                tell application id "\(bundle)"
                    set output to {}
                    repeat with w in windows
                        set wid to id of w
                        set titles to \(safari ? "name" : "title") of every tab of w
                        repeat with n from 1 to count of titles
                            set end of output to {item n of titles, wid, n}
                        end repeat
                    end repeat
                    return output
                end tell
                """
            guard let data = AppleEvents.run(list), data.numberOfItems > 0 else { continue }
            for i in 1...data.numberOfItems {
                if bundle == aside {
                    if let row = data.atIndex(i), let record = asideRecord(row) { items.append(record) }
                    continue
                }
                guard let entry = data.atIndex(i), let title = entry.atIndex(1)?.stringValue,
                    let window = entry.atIndex(2)?.int32Value, let tab = entry.atIndex(3)?.int32Value
                else { continue }
                items.append(TabRecord(name: name, bundle: bundle, title: title, window: window, tab: tab))
            }
        }
        return items
    }

    func item() -> ToolItem {
        let safari = name == "Safari"
        return ToolItem(title: title, detail: name, symbol: "rectangle.stack") { model in
            if bundle == Self.aside {
                guard let script = asideSwitch,
                      !NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty,
                      AppleEvents.run(script)?.booleanValue == true else {
                    model.tool?.message = "Aside tab unavailable. Refresh with ⌘R."
                    return
                }
                model.dismiss()
                return
            }
            let readTitle =
                "tell application id \"\(bundle)\" to get \(safari ? "name" : "title") of tab \(tab) of window id \(window)"
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
                AppleEvents.run(readTitle)?.stringValue == title
            else {
                model.tool?.message = "Tab changed. Refresh with ⌘R."
                return
            }
            let select =
                safari
                ? "set current tab of w to tab \(tab) of w" : "set active tab index of w to \(tab)"
            let script = """
                tell application id "\(bundle)"
                    set w to window id \(window)
                    \(select)
                    set index of w to 1
                    activate
                end tell
                """
            if AppleEvents.run(script) != nil {
                model.dismiss()
            } else {
                model.tool?.message = "Tab unavailable. Refresh with ⌘R."
            }
        }
    }

    static func helper() {
        guard let parent = NSRunningApplication(processIdentifier: getppid()),
            let executable = Bundle.main.executableURL,
            parent.executableURL?.standardizedFileURL == executable.standardizedFileURL,
            let bytes = try? JSONEncoder().encode(collect())
        else { return }
        try? FileHandle.standardOutput.write(contentsOf: bytes)
    }

    static func read(includeOthers:Bool, _ completion: @escaping ([ToolItem]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--snapshot-tabs"] + (includeOthers ? ["--include-other-browsers"] : [])
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: deadline)
                defer { deadline.cancel() }
                let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let records = try JSONDecoder().decode([TabRecord].self, from: bytes)
                DispatchQueue.main.async { completion(records.map { $0.item() }) }
            } catch {
                DispatchQueue.main.async { completion([]) }
            }
        }
    }
}
