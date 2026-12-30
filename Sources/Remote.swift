import Foundation

enum Forecast {
    struct Place: Decodable {
        let name: String
        let admin1: String?
        let country_code: String?
        let latitude: Double
        let longitude: Double
    }
    struct Places: Decodable { let results: [Place]? }
    struct Hourly: Decodable {
        let temperature_2m: [Double]
        let precipitation_probability: [Int?]
        let time: [String]
    }
    struct Response: Decodable { let hourly: Hourly }
    static func card(_ hours: Hourly) throws -> Card {
        guard !hours.time.isEmpty, hours.temperature_2m.allSatisfy({ $0.isFinite && abs($0) < 1000 }), hours.time.count == hours.temperature_2m.count,
            hours.time.count == hours.precipitation_probability.count
        else { throw URLError(.cannotParseResponse) }
        let rows = hours.time.indices.map { i in
            [
                String(hours.time[i].suffix(5)), String(Int(hours.temperature_2m[i].rounded())),
                hours.precipitation_probability[i].map { "\($0)%" } ?? "—",
            ]
        }
        return Card(kind: .chart, title: "Hourly", columns: ["Local time", "°F", "Rain"], rows: rows)
    }
}

extension Model {
    @MainActor private static func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func remote(_ key: String) {
        let token = tool?.id
        tool?.message = "Loading…"
        remoteTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if key.hasPrefix("weather") {
                    var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
                    components.queryItems = [
                        URLQueryItem(name: "name", value: Command.city(key)),
                        URLQueryItem(name: "count", value: "8"),
                    ]
                    guard let url = components.url else { throw URLError(.badURL) }
                    let places: Forecast.Places = try await Self.fetch(url)
                    guard self.tool?.id == token, !Task.isCancelled else { return }
                    guard let place = places.results?.first else {
                        self.tool?.message = "City not found. Enter another city and press Return."
                        return
                    }
                    guard
                        let forecast = URL(
                            string:
                                "https://api.open-meteo.com/v1/forecast?latitude=\(place.latitude)&longitude=\(place.longitude)&hourly=temperature_2m,precipitation_probability&forecast_hours=8&timezone=auto&temperature_unit=fahrenheit"
                        )
                    else { throw URLError(.badURL) }
                    let response: Forecast.Response = try await Self.fetch(forecast)
                    guard self.tool?.id == token else { return }
                    self.tool?.card = try Forecast.card(response.hourly)
                    self.tool?.title = [place.name, place.admin1, place.country_code].compactMap { $0 }.joined(
                        separator: ", ")
                    self.tool?.message = "Hourly forecast · Open-Meteo"
                } else if let (amount, from, to) = Command.conversion(key) {
                    struct Rates: Decodable {
                        let date: String
                        let rates: [String: Double]
                    }
                    guard
                        let url = URL(
                            string:
                                "https://api.frankfurter.dev/v1/latest?base=\(from.uppercased())&symbols=\(to.uppercased())"
                        )
                    else { throw URLError(.badURL) }
                    let rates: Rates = try await Self.fetch(url)
                    guard self.tool?.id == token, let rate = rates.rates[to.uppercased()], (amount * rate).isFinite
                    else { throw URLError(.badServerResponse) }
                    let result = (amount * rate).formatted(.currency(code: to.uppercased()))
                    self.tool?.message = "Reference rate · Frankfurter · " + rates.date
                    self.tool?.items = [
                        ToolItem(title: result, detail: "Copy", symbol: "banknote") { $0.copy(result) }
                    ]
                }
            } catch {
                guard !Task.isCancelled, self.tool?.id == token else { return }
                let code = (error as? URLError)?.code
                switch code {
                case .notConnectedToInternet, .networkConnectionLost:
                    self.tool?.message = "You’re offline. Local search still works."
                case .timedOut: self.tool?.message = "The service took too long to respond."
                default: self.tool?.message = "The service couldn’t return this result."
                }
                self.tool?.items = [ToolItem(title:"Try again", detail:"⌘R", symbol:"arrow.clockwise") {
                    $0.openTool(key)
                }]
            }
        }
    }
}
