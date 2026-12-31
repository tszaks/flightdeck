import AppKit

// NSOpenPanel initialization can synchronously wait for the system's remote
// view service. Keep that wait out of the process handling the global shortcut.
final class FilePicker {
    enum Result: Equatable { case chosen(URL), files([URL]), cancelled, unavailable }
    private var active: Process?
    var busy: Bool { active != nil }

    static func helper() {
        guard let parent = NSRunningApplication(processIdentifier: getppid()),
              let executable = Bundle.main.executableURL,
              parent.executableURL?.standardizedFileURL == executable.standardizedFileURL else { exit(1) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        let multiple = CommandLine.arguments.contains("--multiple")
        picker.canChooseDirectories = !multiple
        picker.allowsMultipleSelection = multiple
        picker.prompt = "Attach"
        picker.level = .modalPanel
        guard getppid() == parent.processIdentifier else { exit(1) }
        let output = FileHandle.standardOutput
        output.write(Data([1]))
        app.activate()
        if picker.runModal() == .OK, let url = picker.url {
            if multiple, let encoded = try? JSONEncoder().encode(picker.urls) { output.write(encoded) }
            else { output.write(Data(url.absoluteString.utf8)) }
        }
    }

    func cancel() {
        let process = active
        active = nil
        if let process, process.isRunning { process.terminate() }
    }

    func start(executable: URL? = Bundle.main.executableURL, timeout: TimeInterval = 6,
               multiple: Bool = false, completion: @escaping (Result) -> Void) {
        guard active == nil else { return }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = executable
        child.arguments = multiple ? ["--pick-file","--multiple"] : ["--pick-file"]
        child.standardOutput = pipe
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { completion(.unavailable); return }
        active = child
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.active === child else { return }
            self.cancel()
            completion(.unavailable)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+timeout,execute:deadline)
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let reader = pipe.fileHandleForReading
            let ready = reader.readData(ofLength:1) == Data([1])
            // Once initialized, the user can take as long as they want.
            if ready { deadline.cancel() }
            let data = reader.readDataToEndOfFile()
            child.waitUntilExit()
            DispatchQueue.main.async {
                deadline.cancel()
                guard let self, self.active === child else { return }
                self.active = nil
                guard ready, child.terminationStatus == 0 else { completion(.unavailable); return }
                if data.isEmpty { completion(.cancelled); return }
                if multiple {
                    guard let urls = try? JSONDecoder().decode([URL].self,from:data),
                          (1...12).contains(urls.count), urls.allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty })
                    else { completion(.unavailable); return }
                    completion(.files(urls))
                    return
                }
                guard let raw = String(data:data,encoding:.utf8), let url = URL(string:raw), url.isFileURL,
                      (url.host ?? "").isEmpty else { completion(.unavailable); return }
                completion(.chosen(url))
            }
        }
    }
}
