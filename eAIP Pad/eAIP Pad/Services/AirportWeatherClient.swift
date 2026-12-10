import Foundation

/// 沿用 SyncSeeker 的天气报文模型。接口没有报文时可能返回 null、空数组或空对象。
nonisolated struct AirportWeatherReport: Decodable, Equatable, Sendable {
    let metar: MetarObservation?
    let taf: TafBulletin?
    var hasReport: Bool { metar != nil || taf != nil }

    private enum CodingKeys: String, CodingKey { case metar, taf }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.metar) || container.contains(.taf) else {
            throw AirportWeatherError.invalidResponse
        }
        metar = try Self.firstReport(MetarObservation.self, container, .metar)
        taf = try Self.firstReport(TafBulletin.self, container, .taf)
    }

    private static func firstReport<T: Decodable & WeatherEmptiness>(
        _ type: T.Type,
        _ container: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys
    ) throws -> T? {
        guard container.contains(key) else { return nil }
        if try container.decodeNil(forKey: key) { return nil }
        if let reports = try? container.decode([T].self, forKey: key) {
            return reports.first { !$0.isEmpty }
        }
        _ = try container.decode(EmptyWeatherObject.self, forKey: key)
        return nil
    }
}

nonisolated protocol WeatherEmptiness { var isEmpty: Bool { get } }

nonisolated struct WeatherCloud: Decodable, Equatable, Sendable {
    var cover: String?
    var base: Double?
    var type: String?
    var isEmpty: Bool { (cover ?? "").isEmpty && base == nil && (type ?? "").isEmpty }
    var text: String {
        let name = AirportWeatherText.cover(cover)
        let height = base.map { "\(AirportWeatherText.number($0.rounded())) ft" }
        return [name, height, type?.nilIfEmpty].compactMap { $0 }.joined(separator: " ")
    }
}

nonisolated struct MetarObservation: Decodable, Equatable, Sendable, WeatherEmptiness {
    var raw: String?
    var observed: Date?
    var reportType: String?
    var temperature: Double?
    var dewpoint: Double?
    var windDirection: Int?
    var windVariable = false
    var windSpeed: Double?
    var windGust: Double?
    var visibility: String?
    var altimeter: Double?
    var cover: String?
    var flightCategory: String?
    var weather: String?
    var clouds: [WeatherCloud] = []
    var isEmpty: Bool {
        raw == nil && observed == nil && temperature == nil && dewpoint == nil
            && windDirection == nil && !windVariable && windSpeed == nil && windGust == nil
            && visibility == nil && altimeter == nil && cover == nil && flightCategory == nil
            && weather == nil && clouds.isEmpty
    }
    private enum CodingKeys: String, CodingKey {
        case rawOb, reportTime, obsTime, metarType, temp, dewp, wdir, wspd, wgst, visib, altim, cover, fltCat, wxString, clouds
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        raw = container.lossyString(.rawOb)
        observed = container.lossyUnix(.obsTime) ?? container.lossyDate(.reportTime)
        reportType = container.lossyString(.metarType)
        temperature = container.lossyDouble(.temp)
        dewpoint = container.lossyDouble(.dewp)
        let wind = container.lossyWind(.wdir)
        windDirection = wind.degrees
        windVariable = wind.variable
        windSpeed = container.lossyDouble(.wspd)
        windGust = container.lossyDouble(.wgst)
        visibility = container.lossyString(.visib)
        altimeter = container.lossyDouble(.altim)
        cover = container.lossyString(.cover)
        flightCategory = container.lossyString(.fltCat)
        weather = container.lossyString(.wxString)
        clouds = (container.lossyArray(.clouds) as [WeatherCloud]).filter { !$0.isEmpty }
    }
}

nonisolated struct TafBulletin: Decodable, Equatable, Sendable, WeatherEmptiness {
    var raw: String?
    var issued: Date?
    var validFrom: Date?
    var validTo: Date?
    var remarks: String?
    var forecasts: [TafPeriod] = []
    var isEmpty: Bool { raw == nil && issued == nil && validFrom == nil && validTo == nil && forecasts.isEmpty }
    private enum CodingKeys: String, CodingKey {
        case rawTAF, issueTime, validTimeFrom, validTimeTo, remarks, fcsts
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        raw = container.lossyString(.rawTAF)
        issued = container.lossyDate(.issueTime)
        validFrom = container.lossyUnix(.validTimeFrom)
        validTo = container.lossyUnix(.validTimeTo)
        remarks = container.lossyString(.remarks)
        forecasts = container.lossyArray(.fcsts)
    }
}

nonisolated struct TafPeriod: Decodable, Equatable, Sendable {
    var from: Date?
    var to: Date?
    var becomes: Date?
    var change: String?
    var probability: Int?
    var windDirection: Int?
    var windVariable = false
    var windSpeed: Double?
    var windGust: Double?
    var visibility: String?
    var weather: String?
    var clouds: [WeatherCloud] = []
    var temperatures: [TafTemperature] = []
    private enum CodingKeys: String, CodingKey {
        case timeFrom, timeTo, timeBec, fcstChange, probability, wdir, wspd, wgst, visib, wxString, clouds, temp
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        from = container.lossyUnix(.timeFrom)
        to = container.lossyUnix(.timeTo)
        becomes = container.lossyUnix(.timeBec)
        change = container.lossyString(.fcstChange)
        probability = container.lossyInt(.probability)
        let wind = container.lossyWind(.wdir)
        windDirection = wind.degrees
        windVariable = wind.variable
        windSpeed = container.lossyDouble(.wspd)
        windGust = container.lossyDouble(.wgst)
        visibility = container.lossyString(.visib)
        weather = container.lossyString(.wxString)
        clouds = (container.lossyArray(.clouds) as [WeatherCloud]).filter { !$0.isEmpty }
        temperatures = container.lossyArray(.temp)
    }
}

nonisolated struct TafTemperature: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case maximum = "MAX"
        case minimum = "MIN"
    }

    let kind: Kind?
    let celsius: Double?

    private enum CodingKeys: String, CodingKey {
        case maxOrMin, surfaceTemp
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.lossyString(.maxOrMin).flatMap(Kind.init(rawValue:))
        celsius = container.lossyDouble(.surfaceTemp)
    }
}

nonisolated enum AirportWeatherText {
    static func wind(direction: Int?, variable: Bool, speed: Double?, gust: Double?) -> String {
        guard speed != nil || direction != nil || variable else { return "风未知" }
        if speed == 0, gust == nil { return "静风" }
        let speedText = speed.map { number($0.rounded()) } ?? "—"
        let gustText = gust.map { "G\(number($0.rounded()))" } ?? ""
        let heading = variable ? "不定" : direction.map { "\($0)°" } ?? "—"
        return "\(heading) \(speedText)\(gustText) kt"
    }
    static func visibility(_ value: String?, includesLabel: Bool = true) -> String {
        guard let value = value?.nilIfEmpty else { return includesLabel ? "能见未知" : "—" }
        let distance: String
        if value.hasSuffix("+"), let number = Double(value.dropLast()) {
            distance = "≥\(AirportWeatherText.number(number)) SM"
        } else {
            distance = "\(value) SM"
        }
        return includesLabel ? "能见 \(distance)" : distance
    }
    static func temperature(_ value: Double?) -> String { value.map { "\(number($0)) °C" } ?? "—" }
    static func altimeter(_ value: Double?) -> String { value.map { "\(number($0)) hPa" } ?? "—" }
    static func cover(_ value: String?) -> String {
        switch value?.uppercased() {
        case "FEW": "少云"
        case "SCT": "疏云"
        case "BKN": "多云"
        case "OVC": "阴天"
        case "CAVOK": "CAVOK"
        case "NSC", "NCD": "无重要云"
        case "CLR", "SKC": "碧空"
        case "VV": "垂直能见"
        case nil, "": "云未知"
        default: value ?? "云未知"
        }
    }
    static func sky(_ clouds: [WeatherCloud], cover: String?) -> String {
        let rows = clouds.compactMap { $0.text.nilIfEmpty }
        if !rows.isEmpty { return rows.joined(separator: " · ") }
        return AirportWeatherText.cover(cover)
    }
    static func weather(_ value: String?) -> String? {
        guard let value = value?.nilIfEmpty else { return nil }
        let words = value.split(separator: " ").map { token -> String in
            let key = String(token).uppercased()
            return gloss[key] ?? key
        }
        return words.joined(separator: " ")
    }
    static func stamp(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(.dateTime.day().hour().minute().locale(Locale(identifier: "zh_CN")))
    }
    static func age(_ date: Date?, now: Date = .now) -> String {
        guard let date,
              let minutes = Int(exactly: (max(0, now.timeIntervalSince(date)) / 60).rounded(.down)) else {
            return "时间未知"
        }
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes)分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)小时前" }
        return "\(hours / 24)天前"
    }
    static func span(_ from: Date?, _ to: Date?) -> String {
        switch (from, to) {
        case let (from?, to?): "\(stamp(from)) – \(stamp(to))"
        case let (from?, nil): "自 \(stamp(from))"
        case let (nil, to?): "至 \(stamp(to))"
        default: "时段未知"
        }
    }
    static func number(_ value: Double) -> String {
        String(format: abs(value - value.rounded()) < 0.05 ? "%.0f" : "%.1f", value)
    }
    private static let gloss = [
        "-RA": "小雨", "RA": "雨", "+RA": "大雨", "SHRA": "阵雨", "-SHRA": "小阵雨", "+SHRA": "强阵雨",
        "TSRA": "雷雨", "+TSRA": "强雷雨", "-TSRA": "弱雷雨", "TS": "雷暴", "BR": "轻雾", "FG": "雾",
        "MIFG": "浅雾", "BCFG": "碎雾", "HZ": "霾", "FU": "烟", "SN": "雪", "-SN": "小雪", "+SN": "大雪",
        "NSW": "无重要天气", "CAVOK": "CAVOK", "DZ": "毛毛雨", "-DZ": "小毛毛雨"
    ]
}

private extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension KeyedDecodingContainer {
    nonisolated func lossyString(_ key: Key) -> String? {
        if let value = (try? decodeIfPresent(String.self, forKey: key))?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return AirportWeatherText.number(value) }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        return nil
    }
    nonisolated func lossyDouble(_ key: Key) -> Double? {
        let value = (try? decodeIfPresent(Double.self, forKey: key))
            ?? (try? decodeIfPresent(String.self, forKey: key)).flatMap { Double($0) }
        guard let value, value.isFinite else { return nil }
        return value
    }
    nonisolated func lossyInt(_ key: Key) -> Int? { lossyDouble(key).flatMap { Int(exactly: $0.rounded()) } }
    nonisolated func lossyUnix(_ key: Key) -> Date? { lossyDouble(key).map { Date(timeIntervalSince1970: $0) } }
    nonisolated func lossyDate(_ key: Key) -> Date? {
        guard let value = lossyString(key) else { return nil }
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: value) { return date }
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser.date(from: value)
    }
    nonisolated func lossyWind(_ key: Key) -> (degrees: Int?, variable: Bool) {
        let value = try? decodeIfPresent(String.self, forKey: key)
        return (lossyInt(key), value?.uppercased() == "VRB")
    }
    nonisolated func lossyArray<T: Decodable>(_ key: Key) -> [T] { (try? decodeIfPresent([T].self, forKey: key)) ?? [] }
}

nonisolated enum AirportWeatherError: LocalizedError {
    case invalidAirport
    case invalidResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidAirport: return "机场 ICAO 代码无效"
        case .invalidResponse: return "天气服务返回的数据无法解析"
        case .httpStatus(let status): return "天气服务暂不可用（HTTP \(status)）"
        }
    }
}

nonisolated struct AirportWeatherClient: Sendable {
    struct Response: Sendable {
        let data: Data
        let status: Int
    }

    typealias Transport = @Sendable (URL) async throws -> Response
    private let transport: Transport

    init(transport: Transport? = nil) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.timeoutIntervalForRequest = 15
            let session = URLSession(configuration: configuration)
            self.transport = { url in
                let (data, response) = try await session.data(from: url)
                guard let response = response as? HTTPURLResponse, response.url?.scheme == "https" else {
                    throw AirportWeatherError.invalidResponse
                }
                return Response(data: data, status: response.statusCode)
            }
        }
    }

    func fetch(icao: String) async throws -> AirportWeatherReport {
        let code = icao.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.utf8.count == 4, code.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw AirportWeatherError.invalidAirport
        }
        var components = URLComponents(string: "https://api.skylineflyleague.cn/efb/public-api/weather.php")!
        components.queryItems = [URLQueryItem(name: "icao", value: code)]
        guard let url = components.url else { throw AirportWeatherError.invalidAirport }
        try Task.checkCancellation()
        let response = try await transport(url)
        try Task.checkCancellation()
        guard response.status == 200 else { throw AirportWeatherError.httpStatus(response.status) }
        do {
            return try JSONDecoder().decode(AirportWeatherReport.self, from: response.data)
        } catch {
            throw AirportWeatherError.invalidResponse
        }
    }
}

private nonisolated struct EmptyWeatherObject: Decodable {
    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard container.allKeys.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected an empty object"))
        }
    }
}
