import AppKit
import CoreLocation

struct Command: Equatable {
    let key: String
    let title: String
    let symbol: String
    var detail = "Open"
    static let names = [
        ("calendar", "Today’s calendar", "calendar"), ("weather", "Weather", "cloud.sun"),
        ("timer", "Timer", "timer"), ("downloads", "Downloads", "arrow.down.circle"),
        ("screenshots", "Screenshots", "photo.on.rectangle"), ("recent", "Recent files", "clock"),
        ("tray", "Tray captures", "square.stack"),
        ("clipboard", "Clipboard history", "clipboard"), ("windows", "Switch windows", "macwindow.on.rectangle"),
        ("tabs", "Browser tabs", "rectangle.stack"), ("wifi", "Wi-Fi networks", "wifi"),
        ("airpods", "AirPods & Bluetooth", "airpodspro"), ("music", "Music controls", "music.note"),
        ("spotify", "Spotify controls", "music.note"), ("apple music", "Apple Music controls", "music.note"),
        ("find","Search everywhere","magnifyingglass"), ("memory","My vocabulary","bookmark"),
        ("permissions", "Permissions", "hand.raised"),
        ("tasks", "Finn activity", "tray"), ("attach", "Attach context", "rectangle.stack"),
        ("volume", "Sound volume", "speaker.wave.2"), ("tools", "All tools", "square.grid.2x2"),
    ]
    static func find(_ raw: String) -> Command? {
        let q = raw.lowercased()
        guard !q.isEmpty else { return nil }
        if q == "lock screen" { return Command(key:q,title:"Lock Screen",symbol:"lock",detail:"Lock") }
        if q == "apple music" { return Command(key:q,title:"Apple Music controls",symbol:"music.note") }
        if let seconds = duration(q) {
            return Command(key: q, title: "Start " + clock(seconds) + " timer", symbol: "timer", detail: "Start")
        }
        if let (amount, from, to) = conversion(q), currencies.contains(from.uppercased()),
            currencies.contains(to.uppercased())
        {
            return Command(
                key: q, title: "Convert \(amount.formatted()) \(from.uppercased()) to \(to.uppercased())",
                symbol: "banknote", detail: "Frankfurter ↗")
        }
        let parts = q.split(separator: " ", maxSplits: 1)
        guard let word = parts.first else { return nil }
        let name = word == "wi-fi" ? "wifi" : String(word)
        guard let item = names.first(where: { $0.0 == name }), parts.count == 1 || name == "weather" else {
            return nil
        }
        if name == "weather" && !city(q).isEmpty {
            return Command(key: q, title: "Weather in " + city(q), symbol: item.2, detail: "Open-Meteo ↗")
        }
        return Command(key: name, title: item.1, symbol: item.2)
    }
    static func city(_ q: String) -> String {
        let text = String(q.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        return text.capitalized
    }
    static func duration(_ q: String) -> Int? {
        guard q.hasPrefix("timer ") else { return nil }
        let text = q.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let digits = text.prefix(while: { $0.isNumber })
        let unit = text.dropFirst(digits.count).trimmingCharacters(in:.whitespaces)
        let scales = ["s":1,"sec":1,"second":1,"seconds":1,"m":60,"min":60,"minute":60,"minutes":60,
                      "h":3600,"hr":3600,"hour":3600,"hours":3600]
        guard let scale = scales[unit], let n = Int(digits), n > 0, n <= 86400 / scale
        else { return nil }
        return n * scale
    }
    static func clock(_ n: Int) -> String { String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) }
    static let currencies = Set(Locale.Currency.isoCurrencies.map(\.identifier))
    static func conversion(_ q: String) -> (Double, String, String)? {
        let parts = q.lowercased().replacingOccurrences(of: #"(?<=\d)(?=[a-z])"#,with:" ",options:.regularExpression)
            .split(separator: " ").map(String.init)
        guard parts.count == 4, ["to", "in"].contains(parts[2]), let value = Double(parts[0]), value.isFinite else {
            return nil
        }
        return (value, parts[1], parts[3])
    }
    static let units: [[String: Dimension]] = [
        [
            "km": UnitLength.kilometers, "mi": UnitLength.miles, "miles": UnitLength.miles, "ft": UnitLength.feet,
            "in": UnitLength.inches, "cm": UnitLength.centimeters, "mm": UnitLength.millimeters,
            "m": UnitLength.meters, "yd": UnitLength.yards,
        ],
        [
            "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "kg": UnitMass.kilograms, "g": UnitMass.grams,
            "oz": UnitMass.ounces,
        ],
        ["f": UnitTemperature.fahrenheit, "c": UnitTemperature.celsius, "k": UnitTemperature.kelvin],
        [
            "gal": UnitVolume.gallons, "ml": UnitVolume.milliliters, "l": UnitVolume.liters,
            "cups": UnitVolume.cups, "tsp": UnitVolume.teaspoons, "tbsp": UnitVolume.tablespoons,
        ],
        ["s": UnitDuration.seconds, "min": UnitDuration.minutes, "h": UnitDuration.hours],
    ]
    static func convert(_ q: String) -> String? {
        guard let (amount, from, to) = conversion(q) else { return nil }
        for group in units {
            if let a = group[from], let b = group[to] {
                let value = b.converter.value(fromBaseUnitValue: a.converter.baseUnitValue(fromValue: amount))
                guard value.isFinite else { return nil }
                return value.formatted(.number.precision(.fractionLength(0...6))) + " " + b.symbol
            }
        }
        return nil
    }
}

struct ToolItem: Identifiable {
    let id = UUID()
    let title: String
    var detail = ""
    var symbol = "chevron.right"
    var url: URL?
    var asset: TrayAsset?
    var batch: Int?
    var perform: (Model) -> Void = { _ in }
}
struct Tool {
    let key: String
    var title: String
    var message = ""
    var items = [ToolItem]()
    var card: Card?
    var id = UUID()
}

final class LocalState {
    var trayReader: () -> Data? = { nil }
    let habits = Habits()
    let suggestions = FileSuggestions()
    var spot: Spot?
    var location: CLLocationManager?
    var until: Date?
    var alarm: Timer?
    var clips = [String]()
    var monitor: Timer?
    var change = 0
    var changed: () -> Void = {}
    func countdown(_ seconds: Int?) {
        alarm?.invalidate()
        until = seconds.map { Date().addingTimeInterval(Double($0)) }
        if let seconds {
            alarm = Timer.scheduledTimer(withTimeInterval: Double(seconds), repeats: false) { [weak self] _ in
                NSSound.beep()
                self?.changed()
            }
        }
        changed()
    }
    static func eligible(_ text: String, types: [String]) -> Bool {
        let excluded = ["concealed", "transient", "autogenerated", "password", "keepass", "keychain"]
        guard !types.contains(where: { type in excluded.contains { type.lowercased().contains($0) } }),
            (1...4096).contains(text.count)
        else { return false }
        return !sensitive(text)
    }
    static func sensitive(_ text: String, allowDates: Bool = false) -> Bool {
        let input = allowDates && text.hasSuffix("?") ? text.replacingOccurrences(
            of: #"(?i)\b(in|during|since|before|after|from) (19|20)\d{2}(?=\?)"#,
            with: "", options: .regularExpression) : text
        return input.range(
            of:
                #"(?i)(password|passphrase|api[_ -]?key|bearer |private key|secret|token|\b\d{4,8}\b|(?<!\d)(?:\d[ .-]?){9,19}(?!\d)|\b(?:security (?:answer|question)|date of birth|birthday|ssn|pin|passcode|otp|cvv|cvc)\b|\b(?:code|card)\b[^\n]{0,24}\d|[A-Za-z0-9_+/=-]{24,})"#,
            options: .regularExpression) != nil
    }
    func record(_ text: String, types: [String]) {
        guard Self.eligible(text, types: types) else { return }
        clips.removeAll { $0 == text }
        clips.insert(text, at: 0)
        clips = Array(clips.prefix(30))
        changed()
    }
    func history(
        _ enabled: Bool, count: @escaping () -> Int = { NSPasteboard.general.changeCount },
        read: @escaping () -> (String, [String])? = LocalState.readClip
    ) {
        guard enabled != (monitor != nil) else { return }
        if let monitor {
            monitor.invalidate()
            self.monitor = nil
            clips.removeAll()
            return
        }
        change = count()
        monitor = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            guard let self, count() != self.change else { return }
            self.change = count()
            guard let (text, types) = read(), self.change == count() else { return }
            self.record(text, types: types)
        }
    }
    static func readClip() -> (String, [String])? { readClip(from: .general) }
    static func readClip(from board: NSPasteboard) -> (String, [String])? {
        let types = board.types?.map(\.rawValue) ?? []
        guard eligible("test", types: types), let text = board.string(forType: .string) else { return nil }
        return (text, types)
    }
    deinit {
        monitor?.invalidate()
        alarm?.invalidate()
    }
}
