import Foundation

// Pure logic (Foundation only): bands, parsing IQAir and WAQI responses, age and freshness. No networking, no AppKit.

enum Band: Int, CaseIterable {
    case good, moderate, sensitive, unhealthy, veryUnhealthy, hazardous

    init(aqi: Int) {
        switch aqi {
        case ..<51: self = .good
        case 51..<101: self = .moderate
        case 101..<151: self = .sensitive
        case 151..<201: self = .unhealthy
        case 201..<301: self = .veryUnhealthy
        default: self = .hazardous
        }
    }

    var label: String {
        switch self {
        case .good: return "Good"
        case .moderate: return "Moderate"
        case .sensitive: return "Unhealthy for sensitive groups"
        case .unhealthy: return "Unhealthy"
        case .veryUnhealthy: return "Very unhealthy"
        case .hazardous: return "Hazardous"
        }
    }

    /// Apple system colours (r, g, b 0-255), readable on light and dark menu bars. Used to tint the "AQI" lettering.
    var rgb: (Int, Int, Int) {
        switch self {
        case .good: return (52, 199, 89)
        case .moderate: return (255, 204, 0)
        case .sensitive: return (255, 149, 0)
        case .unhealthy: return (255, 59, 48)
        case .veryUnhealthy: return (175, 82, 222)
        case .hazardous: return (162, 132, 94)
        }
    }

    /// Colour dot shown in the menu bar next to the number. The band name is always written out in the menu.
    var dot: String {
        switch self {
        case .good: return "🟢"
        case .moderate: return "🟡"
        case .sensitive: return "🟠"
        case .unhealthy: return "🔴"
        case .veryUnhealthy: return "🟣"
        case .hazardous: return "🟤"
        }
    }
}

enum Freshness {
    case fresh, aging, stale, unknown

    /// Both providers publish roughly hourly readings. This app's own cut-offs: fresh under 2 h, aging under 4 h, stale from 4 h.
    static func of(_ observedAt: Date?, now: Date = Date()) -> Freshness {
        guard let t = observedAt else { return .unknown }
        let minutes = now.timeIntervalSince(t) / 60
        if minutes < 120 { return .fresh }
        if minutes < 240 { return .aging }
        return .stale
    }
}

/// One pollutant's detail as IQAir returned it. IQAir's Community plan may return none of these.
struct PollutantDetail: Equatable {
    let code: String            // p1, p2, o3, n2, s2, co
    let name: String
    let aqi: Int?               // US AQI sub-index for this pollutant ("aqius"), if sent
    let conc: Double?           // concentration, if sent. Unit only known for PM (always ug/m3).
    var concText: String? {
        guard let c = conc, code == "p1" || code == "p2" else { return nil }
        return String(format: "%.1f µg/m³", c)
    }
}

enum Provider: String, CaseIterable {
    case iqair, waqi

    static let standard = Provider.iqair
    var name: String { self == .iqair ? "IQAir" : "WAQI" }
    var longName: String { self == .iqair ? "IQAir (AirVisual API)" : "World Air Quality Index Project (WAQI)" }
    var keyWord: String { self == .iqair ? "API key" : "token" }
    var host: String { self == .iqair ? "api.airvisual.com" : "api.waqi.info" }
    /// What the provider returns for a point: IQAir its nearest city, WAQI its nearest monitoring station.
    var unitWord: String { self == .iqair ? "city" : "station" }

    static func resolve(stored: String?) -> Provider { Provider(rawValue: stored ?? "") ?? .standard }
}

struct Reading: Equatable {
    var provider: Provider = .iqair
    let aqi: Int                    // US AQI ("aqius")
    let mainPollutant: String?      // as reported by IQAir ("mainus"), nil if absent or unknown code
    let observedAt: Date?           // current.pollution.ts
    let city: String
    let state: String
    let country: String
    var others: [PollutantDetail] = []   // pollutants other than the main one, only those IQAir actually returned
    var lat: Double? = nil          // coordinates the provider returned for its city or station
    var lon: Double? = nil
    var attributions: [String] = [] // WAQI: agencies named in the response (attribution is required by WAQI's terms)
    var sourceURL: String? = nil    // WAQI: station page on aqicn.org, only if the response had one

    init(aqi: Int, mainPollutant: String?, observedAt: Date?, city: String, state: String, country: String,
         others: [PollutantDetail] = [], lat: Double? = nil, lon: Double? = nil,
         provider: Provider = .iqair, attributions: [String] = [], sourceURL: String? = nil) {
        self.aqi = aqi; self.mainPollutant = mainPollutant; self.observedAt = observedAt
        self.city = city; self.state = state; self.country = country; self.others = others
        self.lat = lat; self.lon = lon
        self.provider = provider; self.attributions = attributions; self.sourceURL = sourceURL
    }

    var band: Band { Band(aqi: aqi) }
    var placeText: String {
        // "New York, New York, USA" said the same thing twice, so a state that is only the city again is
        // dropped. Anything else the provider sent is kept as it sent it.
        let cityName = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let stateName = state.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [cityName]
        if !stateName.isEmpty, stateName.caseInsensitiveCompare(cityName) != .orderedSame {
            parts.append(stateName)
        }
        parts.append(Format.shortCountry(country))
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    func freshness(now: Date = Date()) -> Freshness { Freshness.of(observedAt, now: now) }
}

typealias IQAirReading = Reading

enum ProviderError: Error, Equatable {
    case noKey
    case badKey          // IQAir incorrect_api_key / api_key_expired, WAQI "Invalid key"
    case limit           // IQAir call_limit_reached / too_many_requests, WAQI "Over quota"
    case noStation       // IQAir no_nearest_station, WAQI "Unknown station"
    case ipLocation      // IQAir ip_location_failed
    case other(String)

    func message(_ p: Provider) -> String {
        switch self {
        case .noKey: return "Add your \(p.name) \(p.keyWord) in Settings to start."
        case .badKey: return "\(p.name) rejected the \(p.keyWord) (wrong or expired). Set a new one in Settings."
        case .limit: return "\(p.name) call limit reached. It will retry later."
        case .noStation: return "\(p.name) has no \(p.unitWord) near this location."
        case .ipLocation: return "\(p.name) couldn't work out your location from your IP address. Allow location access or choose a place in Settings."
        case .other(let m): return m
        }
    }
}

typealias IQAirError = ProviderError

enum IQAirParser {
    static let pollutantNames: [String: String] = [
        "p2": "PM2.5", "p1": "PM10", "o3": "Ozone", "n2": "NO2", "s2": "SO2", "co": "CO",
    ]

    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func parseDate(_ s: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    /// Parses the body of a /v2/nearest_city (or /v2/city) response.
    static func parse(_ data: Data) throws -> Reading {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProviderError.other("IQAir sent a response that is not JSON.")
        }
        let status = root["status"] as? String ?? ""
        if status != "success" {
            let msg = ((root["data"] as? [String: Any])?["message"] as? String) ?? status
            switch msg {
            case "incorrect_api_key", "api_key_expired": throw ProviderError.badKey
            case "call_limit_reached", "too_many_requests": throw ProviderError.limit
            case "no_nearest_station": throw ProviderError.noStation
            case "ip_location_failed": throw ProviderError.ipLocation
            default: throw ProviderError.other("IQAir error: \(msg.isEmpty ? "unknown" : msg)")
            }
        }
        guard let d = root["data"] as? [String: Any],
              let current = d["current"] as? [String: Any],
              let pol = current["pollution"] as? [String: Any],
              let aqi = number(pol["aqius"]) else {
            throw ProviderError.other("IQAir response had no current US AQI.")
        }
        var main: String?
        if let code = pol["mainus"] as? String { main = pollutantNames[code] }
        var observed: Date?
        if let ts = pol["ts"] as? String { observed = parseDate(ts) }
        let mainCode = pol["mainus"] as? String
        var others: [PollutantDetail] = []
        for (code, name) in pollutantNames where code != mainCode {
            guard let o = pol[code] as? [String: Any] else { continue }
            let a = number(o["aqius"]).map { Int($0.rounded()) }
            let c = number(o["conc"])
            if a == nil && c == nil { continue }
            others.append(PollutantDetail(code: code, name: name, aqi: a, conc: c))
        }
        others.sort { ($0.aqi ?? -1, $1.name) > ($1.aqi ?? -1, $0.name) }
        var lat: Double?, lon: Double?
        if let loc = d["location"] as? [String: Any], let c = loc["coordinates"] as? [Any], c.count >= 2 {
            lon = number(c[0]); lat = number(c[1])
        }
        return Reading(aqi: Int(aqi.rounded()), mainPollutant: main, observedAt: observed,
                            city: d["city"] as? String ?? "", state: d["state"] as? String ?? "",
                            country: d["country"] as? String ?? "", others: others, lat: lat, lon: lon)
    }
}

enum IQAirRequest {
    /// https://api.airvisual.com/v2/nearest_city. With lat/lon it uses them, without them IQAir locates the caller by IP address.
    static func nearestCityURL(key: String, lat: Double?, lon: Double?) -> URL? {
        var c = URLComponents(string: "https://api.airvisual.com/v2/nearest_city")
        var items: [URLQueryItem] = []
        if let lat = lat, let lon = lon {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.4f", lat)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.4f", lon)))
        }
        items.append(URLQueryItem(name: "key", value: key))
        c?.queryItems = items
        return c?.url
    }
}

enum WAQIParser {
    static let pollutantNames: [String: String] = [
        "pm25": "PM2.5", "pm10": "PM10", "o3": "Ozone", "no2": "NO2", "so2": "SO2", "co": "CO",
    ]

    /// Station time: prefers time.iso, then time.v (Unix seconds), then time.s (station local text) with time.tz ("+04:00").
    static func observed(_ t: [String: Any]?) -> Date? {
        guard let t = t else { return nil }
        if let iso = t["iso"] as? String, let d = IQAirParser.parseDate(iso) { return d }
        if let v = IQAirParser.number(t["v"]) { return Date(timeIntervalSince1970: v) }
        if let s = t["s"] as? String, let tz = t["tz"] as? String, let secs = offsetSeconds(tz) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: secs)
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return f.date(from: s)
        }
        return nil
    }

    /// "+04:00" or "-0530" to seconds east of UTC.
    static func offsetSeconds(_ tz: String) -> Int? {
        let digits = tz.filter { $0.isNumber }
        guard let sign = tz.first, sign == "+" || sign == "-", digits.count == 4,
              let h = Int(digits.prefix(2)), let m = Int(digits.suffix(2)) else { return nil }
        let secs = h * 3600 + m * 60
        return sign == "-" ? -secs : secs
    }

    /// Parses the body of a /feed/geo:lat;lon/ or /feed/here/ response.
    static func parse(_ data: Data) throws -> Reading {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProviderError.other("WAQI sent a response that is not JSON.")
        }
        let status = root["status"] as? String ?? ""
        if status != "ok" {
            let msg = (root["data"] as? String) ?? ((root["data"] as? [String: Any])?["message"] as? String) ?? status
            let low = msg.lowercased()
            if low.contains("invalid key") || low.contains("invalid token") { throw ProviderError.badKey }
            if low.contains("over quota") || low.contains("quota") { throw ProviderError.limit }
            if low.contains("unknown station") || low.contains("unknown city") { throw ProviderError.noStation }
            throw ProviderError.other("WAQI error: \(msg.isEmpty ? "unknown" : msg)")
        }
        guard let d = root["data"] as? [String: Any] else {
            throw ProviderError.other("WAQI response had no data.")
        }
        // WAQI sends "-" as the AQI when a station has no current value.
        guard let aqi = IQAirParser.number(d["aqi"]) else {
            throw ProviderError.other("WAQI has no current AQI for this station.")
        }
        var main: String?
        let mainCode = d["dominentpol"] as? String
        if let c = mainCode { main = pollutantNames[c] }
        var others: [PollutantDetail] = []
        if let iaqi = d["iaqi"] as? [String: Any] {
            for (code, name) in pollutantNames where code != mainCode {
                guard let o = iaqi[code] as? [String: Any], let v = IQAirParser.number(o["v"]) else { continue }
                others.append(PollutantDetail(code: code, name: name, aqi: Int(v.rounded()), conc: nil))
            }
        }
        others.sort { ($0.aqi ?? -1, $1.name) > ($1.aqi ?? -1, $0.name) }
        var lat: Double?, lon: Double?, name = "", url: String?
        if let c = d["city"] as? [String: Any] {
            name = c["name"] as? String ?? ""
            if let g = c["geo"] as? [Any], g.count >= 2 { lat = IQAirParser.number(g[0]); lon = IQAirParser.number(g[1]) }
            url = c["url"] as? String
        }
        var attrib: [String] = []
        if let list = d["attributions"] as? [[String: Any]] {
            for a in list { if let n = a["name"] as? String, !n.isEmpty, !attrib.contains(n) { attrib.append(n) } }
        }
        return Reading(aqi: Int(aqi.rounded()), mainPollutant: main, observedAt: observed(d["time"] as? [String: Any]),
                       city: name, state: "", country: "", others: others, lat: lat, lon: lon,
                       provider: .waqi, attributions: attrib, sourceURL: url)
    }
}

enum WAQIRequest {
    /// https://api.waqi.info/feed/geo:LAT;LON/?token=... . Without coordinates /feed/here/ uses the caller's IP address.
    static func feedURL(token: String, lat: Double?, lon: Double?) -> URL? {
        let path: String
        if let lat = lat, let lon = lon {
            path = "geo:" + String(format: "%.4f", lat) + ";" + String(format: "%.4f", lon)
        } else {
            path = "here"
        }
        var c = URLComponents()
        c.scheme = "https"
        c.host = "api.waqi.info"
        c.percentEncodedPath = "/feed/" + path + "/"
        c.queryItems = [URLQueryItem(name: "token", value: token)]
        return c.url
    }
}

/// Keys for each provider live together in one Keychain item (one JSON object), so macOS asks about one item, not two.
enum KeyBundle {
    static func decode(_ data: Data?) -> [String: String] {
        guard let data = data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return [:] }
        return o.filter { !$0.value.isEmpty }
    }
    static func encode(_ keys: [String: String]) -> Data {
        (try? JSONSerialization.data(withJSONObject: keys)) ?? Data("{}".utf8)
    }
}

enum Format {
    static func age(_ t: Date?, now: Date = Date()) -> String {
        guard let t = t else { return "time unknown" }
        let m = Int(max(0, now.timeIntervalSince(t)) / 60)
        if m < 2 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        if h < 24 { return "\(h) h ago" }
        return "\(h / 24) d ago"
    }

    /// What the menu bar shows: the words, the band colour to draw them in, and the glyph drawn before them.
    /// A reading 4 h or older is never tinted and gets "old", so a stale number is never shown as current.
    static func bar(_ r: Reading?, style: DisplayStyle, now: Date = Date()) -> BarTitle {
        let glyph = style.glyph
        guard let r = r else {
            let words = style == .ringNumber || style == .gauge || style == .numberOnly || style == .numberTrend ? "" : "AQI "
            return BarTitle(text: words + "–", tint: nil, glyph: glyph)
        }
        let stale = r.freshness(now: now) == .stale
        let number = stale ? "\(r.aqi) old" : "\(r.aqi)"
        let band: Band? = stale ? nil : r.band
        switch style {
        case .ringAQI, .plainAQI:
            return BarTitle(text: "AQI " + number, tint: nil, glyph: glyph)
        case .ringNumber, .gauge, .dot:
            return BarTitle(text: number, tint: nil, glyph: glyph)
        case .numberOnly:
            // No glyph and no words, so the number itself has to carry the band.
            return BarTitle(text: number, tint: band, glyph: nil)
        case .numberTrend:
            // The arrow is added by the app, from this Mac's own log: the number alone cannot know the direction.
            return BarTitle(text: number, tint: nil, glyph: nil)
        case .worstPollutant:
            let code = r.mainPollutant.map { Pollutant.symbol($0) } ?? ""
            return BarTitle(text: (code.isEmpty ? "AQI" : code) + " " + number, tint: nil, glyph: nil)
        }
    }

    static func title(_ r: Reading?, style: DisplayStyle, now: Date = Date()) -> String {
        bar(r, style: style, now: now).text
    }

    /// Note shown under a typed place: how far IQAir's nearest city is from the place that was typed.
    /// Short distance for the header: "0.4 km", "12 km", or nil when the distance isn't known.
    static func distanceShort(_ km: Double?) -> String? {
        guard let km = km, km.isFinite, km >= 0 else { return nil }
        return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
    }

    static func distanceNote(km: Double?, provider: Provider = .iqair) -> String {
        let who = provider == .iqair ? "IQAir's city" : "The WAQI station"
        guard let km = km else { return "Distance to \(provider.name)'s \(provider.unitWord) unknown." }
        if km < 5 { return "\(who) is within 5 km of it." }
        if km < 25 { return "\(who) is about \(Int(km.rounded())) km from it." }
        return provider == .iqair
            ? "IQAir's nearest city is about \(Int(km.rounded())) km away, so this is not your exact area."
            : "WAQI's nearest station is about \(Int(km.rounded())) km away, so this is not your exact area."
    }

    /// A temperature as the card and the menu bar show it: whole degrees and the degree sign, no unit letter,
    /// because the number sits beside a figure the reader already knows the scale of.
    static func temperature(_ value: Double, fahrenheit: Bool) -> String {
        guard value.isFinite else { return "–" }
        return "\(Int(value.rounded()))\u{00B0}"
    }

    /// macOS's own sentence for a failed request ("The Internet connection appears to be offline") is long and says
    /// nothing about what the app was doing. These are the same failures in a line that fits the card.
    static func networkText(_ error: Error, provider: Provider) -> String {
        networkText(error, name: provider.name)
    }

    /// The same wording for a service that is not one of the two air-quality providers.
    static func networkText(_ error: Error, name: String) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "Can't reach \(name). This Mac is offline."
            case NSURLErrorTimedOut:
                return "\(name) didn't answer in time."
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
                return "Can't reach \(name)."
            default:
                break
            }
        }
        return "Network problem: \(ns.localizedDescription)"
    }

    /// "Measured 08:00 (25 min ago)" in the Mac's own time zone. The provider's timestamp, not the time of the app's request.
    static func measured(_ t: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard let t = t else { return "Measured: time not given by the provider" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = Calendar.current.isDate(t, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return "Measured \(f.string(from: t)) (\(age(t, now: now)))"
    }
}

/// What the menu bar shows. The order here is the order of the picker in Settings.
enum DisplayStyle: String, CaseIterable {
    case ringAQI, plainAQI, ringNumber, gauge, dot, numberOnly, numberTrend, worstPollutant
    static let standard = DisplayStyle.ringAQI
    var label: String {
        switch self {
        case .ringAQI: return "Ring + AQI"
        case .plainAQI: return "Plain AQI + number"
        case .ringNumber: return "Ring + number"
        case .gauge: return "Open gauge + number"
        case .dot: return "Dot + number"
        case .numberOnly: return "Number only"
        case .numberTrend: return "Number + trend"
        case .worstPollutant: return "Worst pollutant"
        }
    }
    /// The mark drawn before the words. The ring is the app's own halo; the gauge opens wider; the dot is solid.
    var glyph: BarGlyph? {
        switch self {
        case .ringAQI, .ringNumber: return .ring
        case .gauge: return .gauge
        case .dot: return .dot
        case .plainAQI, .numberOnly, .numberTrend, .worstPollutant: return nil
        }
    }
}

/// A mark the menu bar draws before its words. Drawn rather than typed, so it carries the band colour at any size.
enum BarGlyph: Equatable { case ring, gauge, dot }

/// Which side of the menu bar item the weather sits on. A status item cannot be rearranged by dragging its pieces
/// around, so this is the choice that stands in for it: two named orders, and the same pieces and alignment in both.
enum BarOrder: String, CaseIterable {
    case weatherFirst, aqiFirst
    static let standard = BarOrder.weatherFirst
    var label: String {
        switch self {
        case .weatherFirst: return "Weather, then AQI"
        case .aqiFirst: return "AQI, then weather"
        }
    }
}

/// The bar's ink. A radio pair in Settings rather than a tick box, so both states are named and neither is the
/// absence of the other. It governs the drawn glyph only: the card always keeps the band's own colour.
enum BarInk: String, CaseIterable {
    case colour, grey
    static let standard = BarInk.colour
    var label: String {
        switch self {
        case .colour: return "Colour"
        case .grey: return "Greyscale"
        }
    }
}

/// The menu bar's title in parts: the words, the colour to draw them in, and the glyph that goes before them.
struct BarTitle: Equatable {
    var text: String
    var tint: Band?
    var glyph: BarGlyph?
}

/// A place the user typed, as resolved by Apple's geocoder (name shown to the user) with its coordinates.
struct Place: Equatable {
    let name: String
    let lat: Double
    let lon: Double

    var asDictionary: [String: Any] { ["name": name, "lat": lat, "lon": lon] }
    static func from(_ d: [String: Any]?) -> Place? {
        guard let d = d, let n = d["name"] as? String, let a = d["lat"] as? Double, let o = d["lon"] as? Double,
              !n.isEmpty, abs(a) <= 90, abs(o) <= 180 else { return nil }
        return Place(name: n, lat: a, lon: o)
    }

    /// Great-circle distance in km.
    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0, rad = Double.pi / 180
        let dLat = (lat2 - lat1) * rad, dLon = (lon2 - lon1) * rad
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * rad) * cos(lat2 * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    func distanceKm(to r: Reading) -> Double? {
        guard let a = r.lat, let o = r.lon else { return nil }
        return Place.distanceKm(lat, lon, a, o)
    }

    /// Display name from geocoder fields: drops empty and repeated parts ("Example City, Example City, USA" -> "Example City, USA").
    static func displayName(_ parts: [String?]) -> String {
        var out: [String] = []
        for p in parts {
            guard let p = p?.trimmingCharacters(in: .whitespaces), !p.isEmpty else { continue }
            if !out.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) { out.append(p) }
        }
        return out.joined(separator: ", ")
    }
}

/// Where the reading comes from. Exactly one is chosen. Manual is only saved after a valid place was picked.
enum LocationMode: String {
    case device, manual

    /// Reads the saved mode. Older builds stored only a "use Mac location" switch: off plus a saved place means manual.
    /// A stored manual mode with no usable saved place falls back to device, never silently to IP.
    static func resolve(stored: String?, legacyUseLocation: Bool?, hasPlace: Bool) -> LocationMode {
        if let raw = stored, let m = LocationMode(rawValue: raw) {
            return (m == .manual && !hasPlace) ? .device : m
        }
        if legacyUseLocation == false && hasPlace { return .manual }
        return .device
    }
}

/// How the app picked the coordinates behind the reading on screen. The menu says it in a word or
/// two: the header above it already names the city or station the provider reported, so a long
/// sentence here would only repeat the header.
enum LocationKind: String {
    case device                // this Mac's own location
    case typedPlace            // the city or area chosen in Settings
    case deviceFailedUsedPlace // this Mac's location failed, so the chosen place was used instead
    case internetAddress       // this Mac's location failed and there was no chosen place: an internet guess

    /// The Location row's text. `place` is the city or area actually used, when there is one.
    func label(place: String?) -> String {
        let city = (place ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .device:
            return "Automatic"
        case .typedPlace:
            return city.isEmpty ? "Manual" : "Manual \u{00B7} \(city)"
        case .deviceFailedUsedPlace:
            return city.isEmpty ? "Automatic unavailable" : "Automatic unavailable \u{00B7} \(city)"
        case .internetAddress:
            return "Approximate"
        }
    }
}

/// How a pollutant is written. The providers send a mix of codes and names ("p2", "Ozone"), and the
/// air quality world writes them as symbols, so one place decides: PM2.5, PM10, O3, NO2, SO2, CO.
enum Pollutant {
    static func symbol(_ name: String) -> String {
        switch name.lowercased() {
        case "pm2.5", "pm25", "p2": return "PM2.5"
        case "pm10", "p1": return "PM10"
        case "ozone", "o3": return "O3"
        case "no2", "n2": return "NO2"
        case "so2", "s2": return "SO2"
        case "co": return "CO"
        default: return name
        }
    }
}

/// Which way the reading moved through a threshold. Two alerts can fire: one when the air gets bad,
/// one when it gets clean again.
enum AlertKind {
    case over
    case under
}

/// The app's own version, and how it compares with a release tag on GitHub.
enum AppVersion {
    /// "1.3.1" from "v1.3.1", "V1.3.1" or "1.3.1": leading v dropped, anything after the numbers ignored.
    static func normalise(_ tag: String) -> String {
        var t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        var out = ""
        for ch in t {
            if ch.isNumber || ch == "." { out.append(ch) } else { break }
        }
        return out
    }

    /// True when `candidate` is a later version than `current`. Missing parts count as zero, so 1.4 beats
    /// 1.3.9 and 1.3.1 beats 1.3.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = normalise(candidate).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalise(current).split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

// MARK: - Weather. Open-Meteo's current conditions: model output for the area, not a station reading.

/// The current weather at the app's own coordinates, reduced to what the card and the menu bar show.
struct Weather: Equatable {
    let feelsLike: Double          // apparent_temperature
    let actual: Double             // temperature_2m
    let humidity: Int              // relative_humidity_2m
    let code: Int                  // weather_code, a WMO code
    let isDay: Bool
    let observedAt: Date?          // the model's own timestamp
    let fahrenheit: Bool           // which unit the numbers are in
    var sunrise: Date? = nil       // today's, in this Mac's clock, from the same answer
    var sunset: Date? = nil
    var rainChance: Int? = nil     // this hour's, as a percentage

    /// The condition in words, for the card. WMO codes, as Open-Meteo documents them.
    var condition: String { WeatherCondition.words(code) }

    /// The SF Symbol that stands for the condition, day or night. Nil when the code is one we do not know.
    var symbolName: String? { WeatherCondition.symbol(code: code, isDay: isDay) }

    /// The chance of rain worth showing instead of the humidity. Below this a shower is unlikely enough that the
    /// humidity is the more useful number to have in front of you.
    static let rainThreshold = 20

    /// The pair's second line, long form for the card and short form for the bar. Rain takes it over only when he has
    /// left the switch on and there is a real chance of it, because that is the thing worth knowing before going out.
    var rainLine: Bool { (rainChance ?? 0) >= Weather.rainThreshold }

    func pairLineLong(rainInstead: Bool) -> String {
        if rainInstead, rainLine, let chance = rainChance { return "\(chance)% chance of rain" }
        return "\(humidity)% humidity"
    }

    func pairLineShort(rainInstead: Bool) -> String {
        if rainInstead, rainLine, let chance = rainChance { return "\(chance)% rain" }
        return "\(humidity)%"
    }

    /// How far either side of sunrise or sunset its own symbol stands in for the condition. He asked for the quarter
    /// of an hour before; the same again after means the moment itself is not a blink that a half-hourly check misses.
    static let eventWindow: TimeInterval = 15 * 60

    /// The symbol for now: the condition's own, except around sunrise and sunset, when the event's symbol takes over.
    /// A condition code can say "clear sky" all day long; only the clock knows the sun is going down.
    func symbolName(at now: Date) -> String? {
        if let sunrise = sunrise, abs(now.timeIntervalSince(sunrise)) <= Weather.eventWindow { return "sunrise" }
        if let sunset = sunset, abs(now.timeIntervalSince(sunset)) <= Weather.eventWindow { return "sunset" }
        return symbolName
    }
}

/// Which of the two temperatures leads. The card and the bar both ask this, so one setting decides both and the
/// two surfaces can never disagree. Pure, so both states are pinned by the tests rather than by the eye.
enum Lead {
    struct Shown: Equatable {
        let figure: Double       // the big number, on the card and in the bar
        let caption: String      // the quiet word under the card's figure
        let stacked: Double      // the other temperature, on the stack's top line
        let stackedWord: String  // what that other temperature is
    }

    static func shown(_ w: Weather, feelsLikeLeads: Bool) -> Shown {
        feelsLikeLeads
            ? Shown(figure: w.feelsLike, caption: "feels like", stacked: w.actual, stackedWord: "actual")
            : Shown(figure: w.actual, caption: "actual", stacked: w.feelsLike, stackedWord: "feels like")
    }
}

enum WeatherCondition {
    static func words(_ code: Int) -> String {
        switch code {
        case 0: return "Clear sky"
        case 1: return "Mainly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45: return "Fog"
        case 48: return "Freezing fog"
        case 51: return "Light drizzle"
        case 53: return "Drizzle"
        case 55: return "Heavy drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61: return "Light rain"
        case 63: return "Rain"
        case 65: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71: return "Light snow"
        case 73: return "Snow"
        case 75: return "Heavy snow"
        case 77: return "Snow grains"
        case 80: return "Light showers"
        case 81: return "Showers"
        case 82: return "Heavy showers"
        case 85: return "Snow showers"
        case 86: return "Heavy snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm with hail"
        default: return "Unknown conditions"
        }
    }

    /// Every symbol named here exists on macOS 11, which is the app's floor. A missing one costs the glyph and
    /// nothing else: the caller leaves it out rather than drawing something wrong.
    static func symbol(code: Int, isDay: Bool) -> String? {
        switch code {
        case 0: return isDay ? "sun.max" : "moon.stars"
        case 1: return isDay ? "sun.min" : "moon"
        case 2: return isDay ? "cloud.sun" : "cloud.moon"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51, 53, 55, 56, 57: return "cloud.drizzle"
        case 61, 63, 65, 66, 67, 80, 81, 82: return "cloud.rain"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow"
        case 95, 96, 99: return "cloud.bolt.rain"
        default: return nil
        }
    }
}

enum WeatherParser {
    /// Reads Open-Meteo's JSON. Nil when the answer is not a current-conditions block at all, which is what an
    /// error body looks like.
    static func parse(_ data: Data, fahrenheit: Bool) -> Weather? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = root["current"] as? [String: Any],
              let feels = number(current["apparent_temperature"]),
              let actual = number(current["temperature_2m"]),
              let humidity = number(current["relative_humidity_2m"])
        else { return nil }
        let code = Int(number(current["weather_code"]) ?? 0)
        let day = (number(current["is_day"]) ?? 1) != 0
        var observed: Date?
        if let t = current["time"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone.current
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            observed = f.date(from: t)
        }
        var sunrise: Date?
        var sunset: Date?
        if let daily = root["daily"] as? [String: Any] {
            // The daily times are the location's own wall clock, so they are read in the offset the answer carries
            // rather than in this Mac's zone: the two are not always the same.
            let offset = Int(number(root["utc_offset_seconds"]) ?? 0)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: offset) ?? TimeZone.current
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            if let first = (daily["sunrise"] as? [Any])?.first as? String { sunrise = f.date(from: first) }
            if let first = (daily["sunset"] as? [Any])?.first as? String { sunset = f.date(from: first) }
        }
        // This hour's chance of rain, out of the hourly series the same answer carries.
        var rainChance: Int?
        if let hourly = root["hourly"] as? [String: Any],
           let times = hourly["time"] as? [String],
           let chances = hourly["precipitation_probability"] as? [Any],
           let nowText = current["time"] as? String {
            let hour = String(nowText.prefix(13))          // yyyy-MM-ddTHH, which the hourly times start with
            if let i = times.firstIndex(where: { $0.hasPrefix(hour) }), i < chances.count,
               let v = number(chances[i]) {
                // This hour's value, as he settled on: the hourly series is a forecast for the hour it names, so this
                // is already the chance for the hour he is in.
                rainChance = Int(v.rounded())
            }
        }
        return Weather(feelsLike: feels, actual: actual, humidity: Int(humidity.rounded()),
                       code: code, isDay: day, observedAt: observed, fahrenheit: fahrenheit,
                       sunrise: sunrise, sunset: sunset, rainChance: rainChance)
    }

    /// JSON numbers arrive as Int or Double depending on whether they happen to be whole.
    private static func number(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }
}

enum WeatherRequest {
    /// One request for the current conditions at a point. No key: Open-Meteo's free tier needs none, and the
    /// data is CC BY 4.0, which is why the card carries a link to open-meteo.com beside the numbers.
    static func url(lat: Double, lon: Double, fahrenheit: Bool) -> URL? {
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        var text = "https://api.open-meteo.com/v1/forecast?latitude="
        text += String(format: "%.4f", lat)
        text += "&longitude=" + String(format: "%.4f", lon)
        text += "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,is_day"
        // Sunrise and sunset come free with the same call, and they are what lets the bar show the day turning. The
        // hourly chance of rain is the same story: one request, one hour picked out of it.
        text += "&daily=sunrise,sunset&hourly=precipitation_probability&forecast_days=1"
        text += "&timezone=auto"
        if fahrenheit { text += "&temperature_unit=fahrenheit" }
        return URL(string: text)
    }
}

/// A GitHub "latest release", reduced to what the app needs to offer an update.
struct UpdateRelease: Equatable {
    let version: String        // "1.3.2", taken from the tag
    let pageURL: String        // the release page, for reading what changed
    let dmgURL: String?        // the DMG asset, if the release carries one
    let notes: String

    /// Reads GitHub's JSON. Nil when the response is not a release at all, which is what a rate-limited
    /// or error body looks like.
    static func parse(_ data: Data) -> UpdateRelease? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = root["tag_name"] as? String,
              let page = root["html_url"] as? String
        else { return nil }
        let version = AppVersion.normalise(tag)
        guard !version.isEmpty else { return nil }

        var dmg: String?
        if let assets = root["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let url = asset["browser_download_url"] as? String else { continue }
                if name.lowercased().hasSuffix(".dmg") { dmg = url; break }
            }
        }
        let body = (root["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return UpdateRelease(version: version, pageURL: page, dmgURL: dmg,
                             notes: String(body.prefix(4000)))
    }

    /// The changes out of a release body, for the update alert. A release body is hard-wrapped for the release page
    /// and carries a heading and a paragraph about the app; a dialog wants the changes alone, each on one line, so a
    /// wrapped line is joined back onto the change above it and everything that is not a change is dropped.
    var changes: [String] { UpdateRelease.changes(in: notes) }

    static func changes(in body: String) -> [String] {
        var out: [String] = []
        var open: String?
        func close() {
            if let line = open, !line.isEmpty { out.append(line) }
            open = nil
        }
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { close(); continue }
            // A heading or a quote is not a change, and it ends the change above it.
            if line.hasPrefix("#") || line.hasPrefix(">") { close(); continue }
            let bullet = line == "-" || line == "*" || line.hasPrefix("- ") || line.hasPrefix("* ")
                || line.hasPrefix("\u{2022} ")
            if bullet {
                close()
                let cut = line.count > 1 ? 2 : 1
                open = String(line.dropFirst(cut)).trimmingCharacters(in: .whitespaces)
                continue
            }
            // Anything else belongs to the change above it: that is where the hard wrap was.
            if var text = open {
                text += " " + line
                open = text
            }
        }
        close()
        // The release page carries bold markers; a dialog shows the words without them.
        return out.map { $0.replacingOccurrences(of: "**", with: "") }
    }
}

/// The wording in the alert banner and its menu row. Kept out of the drawing code so the words can be tested.
enum AlertCopy {
    /// "AQI near you is now 142" - plain, and with no claim about how live it is, because a station reading
    /// can be an hour old.
    static func body(aqi: Int) -> String { "AQI near you is now \(aqi)" }

    /// The menu row: "Notify me when AQI goes above 100", or with the lower alert on,
    /// "Notify me when AQI goes above 100 or below 50". The numbers are the ones he picked.
    /// `under` is nil while the lower alert is off.
    static func menuTitle(over: Int, under: Int?) -> String {
        guard let under = under else { return "Notify me when AQI goes above \(over)" }
        return "Notify me when AQI goes above \(over) or below \(under)"
    }
}

/// When the over-the-threshold banner should appear. Kept as plain logic so the rule is testable:
/// it fires when the reading is over the threshold and this app has not already seen it there.
enum AlertDecision {
    /// - previousAbove: what the last reading this app saw was, or nil when there has not been one yet
    ///   (a fresh launch, or a fresh source). A launch straight into bad air still deserves one banner.
    static func shouldFire(previousAbove: Bool?, nowAbove: Bool, alertsOn: Bool) -> Bool {
        guard alertsOn, nowAbove else { return false }
        return previousAbove != true
    }
}

/// WAQI names the agencies behind a station in its own words: often a network code in front
/// ("AED \u2013 Environment Agency \u2013 Example City") and the same name repeated in another script in
/// brackets. The menu shows the basic English name so the row reads instead of wrapping three
/// times. Nothing is invented: a name that is already plain comes back unchanged, and a name with
/// no English in it at all is left exactly as WAQI sent it.
enum Agency {
    /// The project itself, which the Credit row already carries.
    static func isProject(_ name: String) -> Bool {
        name.lowercased().contains("world air quality index")
    }

    /// The basic English name from one attribution string.
    static func plain(_ raw: String) -> String {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return "" }
        var text = outsideBrackets(original)
        if latinCount(text) < 3 {
            let inside = insideBrackets(original)
            text = latinCount(inside) >= 3 ? inside : original
        }
        text = stripLeadingCode(text)
        text = tidy(text)
        return text.isEmpty ? original : text
    }

    /// The agencies to show for a station: WAQI's order, without the project itself, without repeats.
    static func plainList(_ raw: [String]) -> [String] {
        var out: [String] = []
        for name in raw where !isProject(name) {
            let p = plain(name)
            if !p.isEmpty && !out.contains(p) { out.append(p) }
        }
        return out
    }

    private static let openers: [Character] = ["(", "[", "{", "\u{FF08}", "\u{3010}", "\u{300C}", "\u{3008}"]
    private static let closers: [Character] = [")", "]", "}", "\u{FF09}", "\u{3011}", "\u{300D}", "\u{3009}"]

    private static func latinCount(_ s: String) -> Int {
        s.unicodeScalars.filter { $0.isASCII && CharacterSet.letters.contains($0) }.count
    }

    private static func outsideBrackets(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if openers.contains(ch) { depth += 1; continue }
            if closers.contains(ch) { depth = max(0, depth - 1); continue }
            if depth == 0 { out.append(ch) }
        }
        return out
    }

    private static func insideBrackets(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if openers.contains(ch) {
                depth += 1
                if depth == 1 { out.append(" ") }
                continue
            }
            if closers.contains(ch) {
                depth = max(0, depth - 1)
                if depth == 0 { out.append(" ") }
                continue
            }
            if depth > 0 { out.append(ch) }
        }
        return out
    }

    /// "AED \u2013 Environment Agency \u2013 Example City" -> "Environment Agency \u2013 Example City". Only a
    /// short all-capitals code followed by a dash with spaces on both sides, so a name like
    /// "UK-AIR, air quality information resource" keeps its own first word.
    private static func stripLeadingCode(_ s: String) -> String {
        let chars = Array(s)
        var i = 0
        while i < chars.count, chars[i].isASCII, chars[i].isUppercase || chars[i].isNumber { i += 1 }
        guard i >= 2, i <= 6 else { return s }
        var j = i
        while j < chars.count, chars[j] == " " { j += 1 }
        guard j > i, j < chars.count, chars[j] == "-" || chars[j] == "\u{2013}" || chars[j] == "\u{2014}" else { return s }
        var k = j + 1
        while k < chars.count, chars[k] == " " { k += 1 }
        guard k > j + 1, k < chars.count else { return s }
        return String(chars[k...])
    }

    private static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ",;:-\u{2013}\u{2014} ".contains(last) { t.removeLast() }
        return t
    }
}

extension Format {
    static func others(_ list: [PollutantDetail]) -> [String] {
        list.compactMap { p in
            var parts: [String] = []
            if let a = p.aqi { parts.append("AQI \(a)") }
            if let c = p.concText { parts.append(c) }
            return parts.isEmpty ? nil : "  \(p.name): " + parts.joined(separator: ", ")
        }
    }
}

// MARK: - 1.3: verdicts, the app's own trend log, and band-coloured chart segments

extension Band {
    /// One plain line under the band name, in the menu. Short on purpose: it should read at a glance.
    var verdict: String {
        switch self {
        case .good: return "Good air. Get outside."
        case .moderate: return "Fine for most people."
        case .sensitive: return "Limit exposure for sensitive groups."
        case .unhealthy: return "Everyone should cut back on time outside."
        case .veryUnhealthy: return "Stay inside where you can."
        case .hazardous: return "Avoid being outside."
        }
    }
}

/// One reading the app logged itself: the provider's measurement time and the US AQI it sent.
/// `afterGap` means at least one hourly reading is missing between this one and the one before it.
struct TrendSample: Equatable {
    let t: Date
    let aqi: Int
    var afterGap: Bool = false
}

/// Which source a logged reading came from: the provider, plus the place or station it reported.
/// Two providers, or two different places, never share a line.
enum TrendKey {
    static func make(provider: Provider, place: String, lat: Double?, lon: Double?) -> String {
        let spot: String
        if let lat = lat, let lon = lon {
            spot = String(format: "%.2f,%.2f", lat, lon)
        } else {
            spot = place.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return provider.rawValue + "|" + spot
    }

    static func provider(of key: String) -> String {
        String(key.split(separator: "|").first ?? "")
    }
}

/// Which way the air has moved lately, for the arrow beside the reading.
enum TrendArrow: String {
    case rising, falling, steady

    var glyph: String {
        switch self {
        case .rising: return "\u{2197}"     // north-east
        case .falling: return "\u{2198}"    // south-east
        case .steady: return "\u{2192}"     // east
        }
    }

    var words: String {
        switch self {
        case .rising: return "rising"
        case .falling: return "falling"
        case .steady: return "steady"
        }
    }
}

/// The app's own log of readings, kept per source. Neither provider gives history, so the chart is built only from
/// what this Mac saw, and only for the source on screen. One sample per check (about every 30 minutes), 7 days.
struct TrendLog: Equatable {
    private(set) var series: [String: [TrendSample]] = [:]
    /// When each source was last checked, whatever the provider returned. Kept in the file and shown as the last
    /// check time; the chart does not read it, because how often the app asked says nothing about the readings.
    private(set) var lastFetch: [String: Date] = [:]

    static let maxAge: TimeInterval = 7 * 24 * 3600
    static let minGap: TimeInterval = 120          // the same measurement time twice is one reading, not two
    static let maxCount = 2000                     // per source
    static let maxSeries = 24                      // keep the most recent sources if a lot of places pile up
    /// Both providers report once an hour, so two logged readings further apart than this skipped at least one.
    /// It is measured between the readings themselves, never between the checks that fetched them: the app can ask
    /// every 30 minutes and still log an hour apart, and a spot it stopped asking about for an hour has no hole in
    /// the readings it does hold.
    static let gapLimit: TimeInterval = 90 * 60

    mutating func add(_ aqi: Int, at t: Date, key: String, now: Date = Date()) {
        lastFetch[key] = now
        if let last = series[key]?.last, abs(last.t.timeIntervalSince(t)) < TrendLog.minGap {
            // The provider restated the hour it already reported: its hourly figure firms up as the hour goes on.
            // The newest value for that measurement time wins, so the chart's last point matches the menu bar.
            if t >= last.t, last.aqi != aqi, var list = series[key] {
                list[list.count - 1] = TrendSample(t: last.t, aqi: aqi, afterGap: last.afterGap)
                series[key] = list
            }
            return
        }
        let previous = series[key]?.last
        let afterGap = previous.map { t.timeIntervalSince($0.t) > TrendLog.gapLimit } ?? false
        append(TrendSample(t: t, aqi: aqi, afterGap: afterGap), key: key)
        prune(now: now)
    }

    /// Records a check that produced no new reading, so an hourly provider isn't mistaken for a missed cycle.
    mutating func noteFetch(_ key: String, at now: Date = Date()) {
        lastFetch[key] = now
    }

    mutating func append(_ s: TrendSample, key: String) {
        guard s.aqi >= 0, s.aqi <= 1000, !key.isEmpty else { return }
        var list = series[key] ?? []
        list.append(s)
        if list.count > 1 { list.sort { $0.t < $1.t } }
        if list.count > TrendLog.maxCount { list.removeFirst(list.count - TrendLog.maxCount) }
        series[key] = list
    }

    mutating func prune(now: Date = Date()) {
        let cut = now.addingTimeInterval(-TrendLog.maxAge)
        for (k, list) in series {
            let kept = list.filter { $0.t >= cut }
            if kept.isEmpty { series.removeValue(forKey: k) } else { series[k] = kept }
        }
        if series.count > TrendLog.maxSeries {
            let newestFirst = series.map { (key: $0.key, last: $0.value.last?.t ?? Date.distantPast) }
                .sorted { $0.last > $1.last }
            for extra in newestFirst.dropFirst(TrendLog.maxSeries) { series.removeValue(forKey: extra.key) }
        }
        for (key, at) in lastFetch where at < cut { lastFetch.removeValue(forKey: key) }
    }

    func samples(_ key: String, in range: TrendRange, now: Date = Date()) -> [TrendSample] {
        let cut = now.addingTimeInterval(-range.seconds)
        return (series[key] ?? []).filter { $0.t >= cut }
    }

    /// When this source was first logged, which is what the chart's left-hand label reports.
    func startedAt(_ key: String) -> Date? { series[key]?.first?.t }

    /// Which way the air has moved: the newest reading against the oldest one at least an hour back, so a
    /// single noisy check cannot flip the arrow, and a move of 5 AQI or less reads as steady. Nil when there
    /// is not enough history yet, so no arrow is drawn rather than an invented one.
    func arrow(_ key: String, window: TimeInterval = 3 * 3600,
               minimumGap: TimeInterval = 3600, deadband: Int = 5) -> TrendArrow? {
        // The window is measured back from the newest sample, not from the clock. Samples carry the
        // provider's own measurement time, and WAQI's runs an hour or two behind, so a window anchored to
        // "now" could hold a single sample and the arrow would never appear for that source.
        guard let newest = (series[key] ?? []).last else { return nil }
        let cut = newest.t.addingTimeInterval(-window)
        let recent = (series[key] ?? []).filter { $0.t >= cut }
        guard let oldest = recent.first(where: { newest.t.timeIntervalSince($0.t) >= minimumGap })
        else { return nil }
        let delta = newest.aqi - oldest.aqi
        if delta > deadband { return .rising }
        if delta < -deadband { return .falling }
        return .steady
    }

    var isEmpty: Bool { series.isEmpty }
    var keys: [String] { Array(series.keys).sorted() }
}

enum TrendRange: String, CaseIterable {
    case day, week
    static let standard = TrendRange.day

    var seconds: TimeInterval { self == .day ? 24 * 3600 : 7 * 24 * 3600 }
    var label: String { self == .day ? "Last 24 hours" : "Last 7 days" }
    var shortLabel: String { self == .day ? "24h" : "7d" }
    var axisStart: String { self == .day ? "24h ago" : "7d ago" }
}

/// On-disk shape of the log: {"v":2,"series":{"waqi|10.00,20.00":[[unix seconds, aqi], ...], ...}}.
/// A 1.3 build 5 file was flat ({"v":1,"samples":[...]}) with no source recorded; those samples are handed back
/// separately so the app can file them under the source it is actually reading.
enum TrendCoding {
    static func encode(_ log: TrendLog) -> Data {
        var out: [String: [[Double]]] = [:]
        for (key, list) in log.series {
            out[key] = list.map { [$0.t.timeIntervalSince1970, Double($0.aqi), $0.afterGap ? 1 : 0] }
        }
        var last: [String: Double] = [:]
        for (key, at) in log.lastFetch { last[key] = at.timeIntervalSince1970 }
        let root: [String: Any] = ["v": 3, "series": out, "last": last]
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data("{}".utf8)
    }

    static func decode(_ data: Data?) -> (log: TrendLog, legacy: [TrendSample]) {
        var log = TrendLog()
        var legacy: [TrendSample] = []
        guard let data = data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (log, legacy)
        }
        if let last = root["last"] as? [String: Any] {
            for (key, value) in last {
                if let secs = IQAirParser.number(value), secs > 0 {
                    log.noteFetch(key, at: Date(timeIntervalSince1970: secs))
                }
            }
        }
        if let series = root["series"] as? [String: Any] {
            for (key, value) in series {
                guard let rows = value as? [[Any]] else { continue }
                for r in rows {
                    guard r.count >= 2,
                          let secs = IQAirParser.number(r[0]),
                          let aqi = IQAirParser.number(r[1]),
                          secs > 0 else { continue }
                    let gap = r.count >= 3 ? (IQAirParser.number(r[2]) ?? 0) > 0 : false
                    log.append(TrendSample(t: Date(timeIntervalSince1970: secs), aqi: Int(aqi.rounded()), afterGap: gap), key: key)
                }
            }
        } else if let rows = root["samples"] as? [[Any]] {
            for r in rows {
                guard r.count >= 2,
                      let secs = IQAirParser.number(r[0]),
                      let aqi = IQAirParser.number(r[1]),
                      secs > 0 else { continue }
                legacy.append(TrendSample(t: Date(timeIntervalSince1970: secs), aqi: Int(aqi.rounded())))
            }
        }
        log.prune()
        return (log, legacy)
    }
}

/// Splits a straight line from one AQI value to the next into pieces that each sit inside one band, so the chart
/// line can be drawn in the standard US AQI colours and change colour where it crosses a band.
enum BandSplit {
    /// The AQI value at which each next band starts.
    static let edges: [Int] = [51, 101, 151, 201, 301]

    /// Pieces as (from, to, band), with from and to measured 0...1 along the segment.
    static func pieces(_ v1: Int, _ v2: Int) -> [(from: Double, to: Double, band: Band)] {
        guard v1 != v2 else { return [(0, 1, Band(aqi: v1))] }
        let a = Double(v1), b = Double(v2)
        let lo = min(a, b), hi = max(a, b)
        var cuts: [Double] = [0, 1]
        for e in edges where Double(e) > lo && Double(e) < hi {
            let f = (Double(e) - a) / (b - a)
            if f > 0 && f < 1 { cuts.append(f) }
        }
        cuts.sort()
        var out: [(from: Double, to: Double, band: Band)] = []
        var i = 0
        while i + 1 < cuts.count {
            let p = cuts[i], q = cuts[i + 1]
            if q > p {
                let mid = a + (b - a) * (p + q) / 2
                out.append((p, q, Band(aqi: Int(mid.rounded()))))
            }
            i += 1
        }
        return out.isEmpty ? [(0, 1, Band(aqi: v1))] : out
    }
}

extension Format {
    /// Short clock time for the peak label, in the Mac's own 12/24-hour choice.
    static func clock(_ t: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        f.timeZone = timeZone
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: t)
    }

    /// "29 Dec" for the day the log started.
    static func dayMonth(_ t: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        f.timeZone = timeZone
        f.dateFormat = "d MMM"
        return f.string(from: t)
    }

    /// What the chart shows under the mouse: the reading's date, time and AQI. Both the date and the
    /// time, because the 7-day chart spans days and the 24-hour one crosses midnight.
    static func hoverText(_ t: Date, aqi: Int, timeZone: TimeZone = .current) -> String {
        "\(dayMonth(t, timeZone: timeZone)) \(clock(t, timeZone: timeZone)) \u{00B7} AQI \(aqi)"
    }
}

extension Format {
    /// Long official country names cut to the short form people use, so the place name stays on one
    /// line in the header. Only names that are genuinely long are listed; anything else is left as
    /// the provider sent it.
    static func shortCountry(_ name: String) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let short: [String: String] = [
            "united arab emirates": "UAE",
            "united states": "USA",
            "united states of america": "USA",
            "united kingdom": "UK",
            "united kingdom of great britain and northern ireland": "UK",
            "russian federation": "Russia",
            "republic of korea": "South Korea",
            "korea (republic of)": "South Korea",
            "democratic people's republic of korea": "North Korea",
            "czech republic": "Czechia",
            "hong kong sar": "Hong Kong",
            "macao sar": "Macao",
        ]
        return short[key] ?? name
    }

    /// One compact line of the other pollutants, for the menu row: "PM10 75 · NO2 48 · CO 0",
    /// with concentrations in brackets where the provider sent them. Nothing is shown that wasn't sent.
    static func othersCompact(_ list: [PollutantDetail]) -> String {
        let parts: [String] = list.map { p in
            var piece = p.name
            if let a = p.aqi { piece += " \(a)" }
            if let c = p.concText { piece += " (\(c))" }
            return piece
        }
        return parts.joined(separator: " · ")
    }

    /// The measurement time alone, for the "Measured" row: "18:00 (25 min ago)".
    static func measuredValue(_ t: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard let t = t else { return "time not given by the provider" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = Calendar.current.isDate(t, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return "\(f.string(from: t)) (\(age(t, now: now)))"
    }
}
