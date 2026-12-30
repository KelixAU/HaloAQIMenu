import Foundation

// Tiny check runner (no XCTest needed): swiftc Sources/Logic.swift Tests/main.swift -o /tmp/logiccheck && /tmp/logiccheck
var failures = 0
func check(_ ok: Bool, _ name: String) { if ok { print("ok   \(name)") } else { print("FAIL \(name)"); failures += 1 } }

func json(_ s: String) -> Data { Data(s.utf8) }

// Shape taken from IQAir's own API docs (https://api-docs.iqair.com/) and its nearest_city example.
let good = json("""
{"status":"success","data":{"city":"Example City","state":"Example City","country":"United States",
"location":{"type":"Point","coordinates":[20.00,10.00]},
"current":{"weather":{"ts":"2026-06-13T14:00:00.000Z","tp":34},
"pollution":{"ts":"2026-06-13T14:00:00.000Z","aqius":112,"mainus":"p2","aqicn":60,"maincn":"p2"}}}}
""")
do {
    let r = try IQAirParser.parse(good)
    check(r.aqi == 112, "aqi parsed")
    check(r.mainPollutant == "PM2.5", "main pollutant mapped p2 -> PM2.5")
    check(r.band == .sensitive, "112 is sensitive band")
    check(r.placeText == "Example City, USA", "place text, with the state dropped when it is the city again")
    check(r.observedAt == Date(timeIntervalSince1970: 1781359200), "timestamp parsed (fractional seconds)")
} catch { check(false, "good response parses: \(error)") }

let noMain = json(#"{"status":"success","data":{"city":"X","state":"","country":"Y","current":{"pollution":{"ts":"2026-06-13T14:00:00Z","aqius":"41"}}}}"#)
do {
    let r = try IQAirParser.parse(noMain)
    check(r.mainPollutant == nil, "no main pollutant stays nil")
    check(r.aqi == 41, "string aqi accepted")
    check(r.placeText == "X, Y", "empty state skipped")
    check(r.observedAt != nil, "timestamp without fraction")
} catch { check(false, "noMain parses: \(error)") }

func expectError(_ body: String, _ e: IQAirError, _ name: String) {
    do { _ = try IQAirParser.parse(json(body)); check(false, name) } catch let err as IQAirError { check(err == e, name) } catch { check(false, name) }
}
expectError(#"{"status":"fail","data":{"message":"call_limit_reached"}}"#, .limit, "limit error")
expectError(#"{"status":"fail","data":{"message":"incorrect_api_key"}}"#, .badKey, "bad key error")
expectError(#"{"status":"fail","data":{"message":"api_key_expired"}}"#, .badKey, "expired key error")
expectError(#"{"status":"fail","data":{"message":"no_nearest_station"}}"#, .noStation, "no station error")
expectError(#"{"status":"fail","data":{"message":"ip_location_failed"}}"#, .ipLocation, "ip location error")
expectError("not json", .other("IQAir sent a response that is not JSON."), "non JSON")
expectError(#"{"status":"success","data":{"city":"X","current":{"pollution":{}}}}"#, .other("IQAir response had no current US AQI."), "missing aqi")

check(Band(aqi: 50) == .good && Band(aqi: 51) == .moderate && Band(aqi: 100) == .moderate && Band(aqi: 101) == .sensitive, "band edges low")
check(Band(aqi: 150) == .sensitive && Band(aqi: 151) == .unhealthy && Band(aqi: 200) == .unhealthy && Band(aqi: 201) == .veryUnhealthy, "band edges mid")
check(Band(aqi: 300) == .veryUnhealthy && Band(aqi: 301) == .hazardous, "band edges high")

let now = Date(timeIntervalSince1970: 1_800_000_000)
check(Freshness.of(now.addingTimeInterval(-119 * 60), now: now) == .fresh, "119 min fresh")
check(Freshness.of(now.addingTimeInterval(-121 * 60), now: now) == .aging, "121 min aging")
check(Freshness.of(now.addingTimeInterval(-239 * 60), now: now) == .aging, "239 min aging")
check(Freshness.of(now.addingTimeInterval(-241 * 60), now: now) == .stale, "241 min stale")
check(Freshness.of(nil, now: now) == .unknown, "no timestamp unknown")
check(Format.age(now.addingTimeInterval(-25 * 60), now: now) == "25 min ago", "age minutes")
check(Format.age(now.addingTimeInterval(-3 * 3600 - 10), now: now) == "3 h ago", "age hours")
check(Format.age(nil, now: now) == "time unknown", "age unknown")

let fresh = IQAirReading(aqi: 175, mainPollutant: "PM2.5", observedAt: now.addingTimeInterval(-600), city: "A", state: "", country: "B")
let old = IQAirReading(aqi: 175, mainPollutant: "PM2.5", observedAt: now.addingTimeInterval(-5 * 3600), city: "A", state: "", country: "B")
check(Format.title(fresh, style: .ringAQI, now: now) == "AQI 175", "ring + AQI title")
check(Format.title(fresh, style: .plainAQI, now: now) == "AQI 175", "plain AQI title, no glyph")
check(Format.title(fresh, style: .ringNumber, now: now) == "175", "ring + number drops the letters")
check(Format.title(fresh, style: .numberOnly, now: now) == "175", "number only title")
check(Format.title(old, style: .numberOnly, now: now) == "175 old", "number only stale")
check(Format.title(old, style: .ringAQI, now: now) == "AQI 175 old", "a stale reading says old")
check(Format.title(nil, style: .plainAQI, now: now) == "AQI –", "no reading, AQI and a dash")
check(Format.title(nil, style: .numberOnly, now: now) == "–", "no reading, number only")
check(Format.bar(fresh, style: .ringAQI, now: now).glyph == .ring, "ring + AQI draws the ring")
check(Format.bar(fresh, style: .ringNumber, now: now).glyph == .ring, "ring + number draws the ring")
check(Format.bar(fresh, style: .gauge, now: now).glyph == .gauge, "open gauge draws the gauge")
check(Format.bar(fresh, style: .dot, now: now).glyph == .dot, "dot + number draws the dot")
check(Format.bar(fresh, style: .plainAQI, now: now).glyph == nil, "plain AQI draws no glyph")
check(Format.bar(fresh, style: .numberOnly, now: now).glyph == nil, "number only draws no glyph")
check(Format.bar(fresh, style: .numberOnly, now: now).tint == .unhealthy, "number only carries the band in the number")
check(Format.bar(old, style: .numberOnly, now: now).tint == nil, "a stale number is never tinted")
check(Format.bar(fresh, style: .ringAQI, now: now).tint == nil, "ring + AQI tints the ring, not the words")
check(Format.title(fresh, style: .worstPollutant, now: now) == "PM2.5 175", "worst pollutant names the pollutant and keeps the number")
check(Format.title(fresh, style: .numberTrend, now: now) == "175", "number + trend leaves room for the arrow")
check(DisplayStyle.standard == .ringAQI, "default style is the ring and the AQI")
check(DisplayStyle(rawValue: "bogus") == nil, "bad saved style rejected")
check(DisplayStyle(rawValue: "lettersPlain") == nil, "the old plain style name no longer resolves")
check(DisplayStyle.allCases.count == 8, "eight display styles")
check(DisplayStyle.allCases.first == .ringAQI, "the picker starts with the default")
check(DisplayStyle.allCases.map { $0.label }.allSatisfy { !$0.isEmpty }, "every style has a name")
check(Set(DisplayStyle.allCases.map { $0.rawValue }).count == 8, "every style has its own saved value")
check(Band.good.rgb.0 != Band.hazardous.rgb.0, "band colours differ")

// Typed place
let abuDhabi = Place(name: "Example City, United States", lat: 10.0, lon: 20.0)
check(Place.from(abuDhabi.asDictionary) == abuDhabi, "place round-trips through UserDefaults dictionary")
check(Place.from(["name": "X", "lat": 123.0, "lon": 1.0]) == nil, "out-of-range latitude rejected")
check(Place.from(nil) == nil, "no saved place")
check(Place.displayName(["Example City", "Example City", nil, " United States "]) == "Example City, United States", "display name drops repeats")
let cityGap = Place.distanceKm(10.0, 20.0, 10.0, 21.15)
check(cityGap > 120 && cityGap < 135, "Example City to Example Town is about 126 km (got \(cityGap))")
check(Place.distanceKm(10, 10, 10, 10) < 0.001, "zero distance")
let near = IQAirReading(aqi: 50, mainPollutant: nil, observedAt: nil, city: "A", state: "", country: "B", lat: 10.00, lon: 20.00)
check((abuDhabi.distanceKm(to: near) ?? 99) < 2, "distance to reading coordinates")
check(abuDhabi.distanceKm(to: fresh) == nil, "no coordinates, no distance")
check(Format.distanceNote(km: 2).contains("within 5 km"), "note near")
check(Format.distanceNote(km: 12.4).contains("12 km"), "note mid")
check(Format.distanceNote(km: 80).contains("not your exact area"), "note far")
check(Format.distanceNote(km: nil).contains("unknown"), "note unknown")
do {
    let r = try IQAirParser.parse(good)
    check(r.lat == 10.00 && r.lon == 20.00, "coordinates parsed as [lon, lat]")
} catch { check(false, "coords parse: \(error)") }

let url = IQAirRequest.nearestCityURL(key: "K", lat: 10.0, lon: 20.0)?.absoluteString
check(url == "https://api.airvisual.com/v2/nearest_city?lat=10.0000&lon=20.0000&key=K", "url with coordinates")
check(IQAirRequest.nearestCityURL(key: "K", lat: nil, lon: nil)?.absoluteString == "https://api.airvisual.com/v2/nearest_city?key=K", "url by IP")

check(LocationMode.resolve(stored: nil, legacyUseLocation: nil, hasPlace: false) == .device, "new install uses Mac location")
check(LocationMode.resolve(stored: "manual", legacyUseLocation: nil, hasPlace: true) == .manual, "manual with place")
check(LocationMode.resolve(stored: "manual", legacyUseLocation: nil, hasPlace: false) == .device, "manual without place does not go to IP")
check(LocationMode.resolve(stored: "device", legacyUseLocation: false, hasPlace: true) == .device, "stored mode wins over legacy switch")
check(LocationMode.resolve(stored: nil, legacyUseLocation: false, hasPlace: true) == .manual, "legacy off + place = manual")
check(LocationMode.resolve(stored: nil, legacyUseLocation: false, hasPlace: false) == .device, "legacy off, no place = device")
check(LocationMode.resolve(stored: "junk", legacyUseLocation: nil, hasPlace: false) == .device, "bad stored mode")

// Pollutants and usage
let rich = json("""
{"status":"success","data":{"city":"X","state":"S","country":"C","location":{"type":"Point","coordinates":[20.00,10.00]},
"current":{"pollution":{"ts":"2026-06-13T14:00:00.000Z","aqius":112,"mainus":"p2","aqicn":60,"maincn":"p2",
"p2":{"conc":40.2,"aqius":112,"aqicn":60},"p1":{"conc":90,"aqius":70,"aqicn":45},"o3":{"conc":30,"aqius":28},"co":{"conc":0.4}}}}}
""")
do {
    let r = try IQAirParser.parse(rich)
    check(r.others.map { $0.code } == ["p1", "o3", "co"], "other pollutants exclude main, sorted by AQI desc, got \(r.others.map { $0.code })")
    check(r.others.first?.concText == "90.0 µg/m³", "PM10 conc shown in ug/m3")
    check(r.others.first(where: { $0.code == "o3" })?.concText == nil, "ozone conc not shown (unit not guaranteed)")
    check(Format.others(r.others)[1] == "  Ozone: AQI 28", "ozone line shows index only")
    check(Format.others(r.others).count == 2, "pollutant with nothing displayable (CO conc only, unit unknown) is left out")
} catch { check(false, "rich parse \(error)") }
do {
    let r = try IQAirParser.parse(good)
    check(r.others.isEmpty, "community-style payload has no other pollutants")
} catch { check(false, "good parse again") }

// WAQI. Payloads follow WAQI's documented feed shape (https://aqicn.org/json-api/doc/) and a third-party schema; not live responses.
let waqiGood = json("""
{"status":"ok","data":{"aqi":112,"idx":1234,"attributions":[{"url":"https://www.example.gov/","name":"Example Environment Agency"},{"url":"https://waqi.info/","name":"World Air Quality Index Project"}],
"city":{"geo":[10.00,20.00],"name":"Example Station, Example City","url":"https://aqicn.org/city/example"},
"dominentpol":"pm25","iaqi":{"pm25":{"v":112},"pm10":{"v":70},"o3":{"v":28.4},"t":{"v":31}},
"time":{"s":"2026-06-13 18:00:00","tz":"+04:00","v":1781359200,"iso":"2026-06-13T18:00:00+04:00"}}}
""")
do {
    let r = try WAQIParser.parse(waqiGood)
    check(r.provider == .waqi, "waqi provider tag")
    check(r.aqi == 112 && r.band == .sensitive, "waqi aqi + band")
    check(r.mainPollutant == "PM2.5", "waqi dominentpol pm25 -> PM2.5")
    check(r.observedAt == Date(timeIntervalSince1970: 1781359200), "waqi iso time with +04:00 offset")
    check(r.others.map { $0.code } == ["pm10", "o3"], "waqi others exclude main and non-pollutants (t), got \(r.others.map { $0.code })")
    check(Format.others(r.others) == ["  PM10: AQI 70", "  Ozone: AQI 28"], "waqi lines are sub-indexes only")
    check(r.lat == 10.00 && r.lon == 20.00, "waqi geo is [lat, lon]")
    check(r.attributions == ["Example Environment Agency", "World Air Quality Index Project"], "waqi attributions kept")
    check(r.sourceURL == "https://aqicn.org/city/example", "waqi station url")
    check(r.placeText == "Example Station, Example City", "waqi place text")
} catch { check(false, "waqi good parse \(error)") }
let waqiNoIso = json(#"{"status":"ok","data":{"aqi":"41","city":{"name":"X","geo":[1,2],"url":"u"},"time":{"s":"2026-06-13 18:00:00","tz":"+04:00"}}}"#)
do {
    let r = try WAQIParser.parse(waqiNoIso)
    check(r.aqi == 41, "waqi string aqi")
    check(r.observedAt == Date(timeIntervalSince1970: 1781359200), "waqi falls back to s + tz")
    check(r.mainPollutant == nil, "waqi no dominentpol stays nil")
} catch { check(false, "waqi fallback parse \(error)") }
func expectWAQI(_ body: String, _ e: ProviderError, _ name: String) {
    do { _ = try WAQIParser.parse(json(body)); check(false, name) } catch let err as ProviderError { check(err == e, name) } catch { check(false, name) }
}
expectWAQI(#"{"status":"error","data":"Invalid key"}"#, .badKey, "waqi invalid key")
expectWAQI(#"{"status":"error","data":"Over quota"}"#, .limit, "waqi over quota")
expectWAQI(#"{"status":"error","data":"Unknown station"}"#, .noStation, "waqi unknown station")
expectWAQI(#"{"status":"ok","data":{"aqi":"-","city":{"name":"X"}}}"#, .other("WAQI has no current AQI for this station."), "waqi dash aqi")
check(WAQIRequest.feedURL(token: "T", lat: 10.0, lon: 20.0)?.absoluteString == "https://api.waqi.info/feed/geo:10.0000;20.0000/?token=T", "waqi geo url")
check(WAQIRequest.feedURL(token: "T", lat: nil, lon: nil)?.absoluteString == "https://api.waqi.info/feed/here/?token=T", "waqi ip url")
check(WAQIParser.offsetSeconds("+04:00") == 14400 && WAQIParser.offsetSeconds("-0530") == -19800 && WAQIParser.offsetSeconds("x") == nil, "tz offsets")
check(ProviderError.noKey.message(.waqi) == "Add your WAQI token in Settings to start.", "waqi no key text")
check(ProviderError.noKey.message(.iqair).contains("IQAir API key"), "iqair no key text")
check(Provider.resolve(stored: nil) == .iqair && Provider.resolve(stored: "waqi") == .waqi && Provider.resolve(stored: "x") == .iqair, "provider resolve")
check(Format.distanceNote(km: 40, provider: .waqi).contains("WAQI's nearest station is about 40 km"), "waqi far note")
check(Format.distanceNote(km: 2, provider: .waqi).contains("within 5 km"), "waqi near note")
let tz4 = TimeZone(secondsFromGMT: 4 * 3600)!
let t0 = Date(timeIntervalSince1970: 1781359200)
check(Format.measured(t0, now: t0.addingTimeInterval(25 * 60), timeZone: tz4) == "Measured 18:00 (25 min ago)", "measured text same day")
check(Format.measured(nil).contains("not given"), "measured unknown")
// Keys: both providers in one stored object
let kb = KeyBundle.decode(KeyBundle.encode(["iqair": "A", "waqi": "B"]))
check(kb == ["iqair": "A", "waqi": "B"], "key bundle round trip")
check(KeyBundle.decode(nil).isEmpty && KeyBundle.decode(Data("junk".utf8)).isEmpty, "key bundle bad data is empty")
check(KeyBundle.decode(KeyBundle.encode(["iqair": "", "waqi": "B"])) == ["waqi": "B"], "empty key dropped")

// MARK: - 1.3: verdicts, trend log, band-split segments

check(Band.sensitive.verdict == "Limit exposure for sensitive groups.", "sensitive verdict is his wording")
check(Band.allCases.count == 6 && !Band.good.verdict.isEmpty, "every band has a verdict")
check(Band.good.verdict != Band.unhealthy.verdict, "verdicts differ per band")

let t1 = Date(timeIntervalSince1970: 1_800_000_000)
let waqiKey = TrendKey.make(provider: .waqi, place: "Example Street", lat: 10.0, lon: 20.0)
let iqairKey = TrendKey.make(provider: .iqair, place: "Example City", lat: 10.0, lon: 20.0)
check(waqiKey != iqairKey, "the two providers never share a series")
check(waqiKey == TrendKey.make(provider: .waqi, place: "Something else", lat: 10.0, lon: 20.0), "same provider and place, same series even if the name changes")
check(waqiKey != TrendKey.make(provider: .waqi, place: "Example Street", lat: 10.0, lon: 21.15), "a different place is a different series")
check(TrendKey.make(provider: .waqi, place: "  Example Town ", lat: nil, lon: nil) == "waqi|example town", "no coordinates falls back to the place name")

var log = TrendLog()
log.add(80, at: t1, key: waqiKey, now: t1)
log.add(84, at: t1.addingTimeInterval(60), key: waqiKey, now: t1)          // the same reading, restated
check(log.samples(waqiKey, in: .day, now: t1).count == 1, "the same measurement time is one reading, not two")
check(log.samples(waqiKey, in: .day, now: t1).first?.aqi == 84, "a restated reading takes the newer value")
check(log.samples(waqiKey, in: .day, now: t1).first?.t == t1, "a restated reading keeps its measurement time")
log.add(96, at: t1.addingTimeInterval(1800), key: waqiKey, now: t1.addingTimeInterval(1800))
check(log.samples(waqiKey, in: .day, now: t1.addingTimeInterval(1800)).count == 2, "next check 30 min later is logged")
check(log.samples(waqiKey, in: .week, now: t1.addingTimeInterval(1800)).count == 2, "both samples inside a week")

log.add(150, at: t1, key: iqairKey, now: t1)
check(log.samples(iqairKey, in: .day, now: t1).count == 1, "the other provider logs separately")
check(log.samples(waqiKey, in: .day, now: t1).count == 2, "logging IQAir leaves the WAQI series alone")
check(log.samples(iqairKey, in: .day, now: t1).first?.aqi == 150, "IQAir series holds only its own reading")
check(log.keys.count == 2, "two series on file")

log.add(120, at: t1.addingTimeInterval(8 * 24 * 3600), key: waqiKey, now: t1.addingTimeInterval(8 * 24 * 3600))
check(log.samples(waqiKey, in: .week, now: t1.addingTimeInterval(8 * 24 * 3600)).count == 1, "samples older than 7 days are dropped, oldest first")
check(log.startedAt(waqiKey) == t1.addingTimeInterval(8 * 24 * 3600), "startedAt is the oldest kept sample")
check(log.series[iqairKey] == nil, "a series with nothing left in the window is removed")

var backfill = TrendLog()
backfill.add(90, at: t1.addingTimeInterval(3600), key: waqiKey, now: t1)
backfill.add(70, at: t1, key: waqiKey, now: t1)
check(backfill.samples(waqiKey, in: .day, now: t1).map { $0.aqi } == [70, 90], "samples are kept in time order")

let encoded = TrendCoding.encode(backfill)
let decoded = TrendCoding.decode(encoded)
check(decoded.log.samples(waqiKey, in: .day, now: t1).count == 2, "log round-trips through JSON")
check(decoded.log.samples(waqiKey, in: .day, now: t1).map { $0.aqi } == [70, 90], "values survive JSON")
check(decoded.log.samples(waqiKey, in: .day, now: t1).first?.t == t1, "sample time survives JSON")
check(decoded.legacy.isEmpty, "a v2 file leaves nothing to migrate")

let flatFile = Data("{\"v\":1,\"samples\":[[\(Int(t1.timeIntervalSince1970)),89]]}".utf8)
let migrated = TrendCoding.decode(flatFile)
check(migrated.log.isEmpty, "the old flat file is not read as a source series")
check(migrated.legacy.count == 1 && migrated.legacy[0].aqi == 89, "the old flat file's samples are handed back for migration")
check(TrendCoding.decode(nil).log.isEmpty && TrendCoding.decode(nil).legacy.isEmpty, "no file, nothing")
check(TrendCoding.decode(Data("junk".utf8)).log.isEmpty, "bad JSON, nothing")

let recent = Int(Date().timeIntervalSince1970) - 3600
let mixed = Data("{\"v\":2,\"series\":{\"waqi|10.00,20.00\":[[0,50],[\(recent),\"112\"]],\"iqair|10.00,20.00\":[[\(recent),80]]}}".utf8)
let loadedMixed = TrendCoding.decode(mixed)
check(loadedMixed.log.keys.count == 2, "both series load")
check(loadedMixed.log.samples("waqi|10.00,20.00", in: .day, now: Date()).count == 1, "bad rows dropped, string aqi kept")
check(loadedMixed.log.samples("iqair|10.00,20.00", in: .day, now: Date()).first?.aqi == 80, "IQAir row landed in the IQAir series")

// Collection gaps vs a provider that simply updates hourly.
let hourlyKey = "waqi|10.00,20.00"
var gapLog = TrendLog()
gapLog.add(80, at: t1, key: hourlyKey, now: t1)
gapLog.add(80, at: t1, key: hourlyKey, now: t1.addingTimeInterval(1800))   // the 30-minute check, same station reading
gapLog.add(84, at: t1.addingTimeInterval(3600), key: hourlyKey, now: t1.addingTimeInterval(3600))
check(gapLog.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).count == 2, "hourly provider logs both readings")
check(gapLog.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).last?.afterGap == false, "hourly provider checked every 30 min is not a gap")

var halfHour = TrendLog()
halfHour.add(80, at: t1, key: hourlyKey, now: t1)
halfHour.noteFetch(hourlyKey, at: t1.addingTimeInterval(1800))
halfHour.add(84, at: t1.addingTimeInterval(3600), key: hourlyKey, now: t1.addingTimeInterval(3600))
check(halfHour.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).last?.afterGap == false, "a check with no new reading still keeps the record continuous")

var slept = TrendLog()
slept.add(90, at: t1, key: hourlyKey, now: t1)
slept.add(120, at: t1.addingTimeInterval(6 * 3600), key: hourlyKey, now: t1.addingTimeInterval(6 * 3600))
check(slept.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(6 * 3600)).last?.afterGap == true, "six hours with nothing collected is a gap")
check(slept.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(6 * 3600)).first?.afterGap == false, "the first reading of a run is not a gap")

let sleptRound = TrendCoding.decode(TrendCoding.encode(slept))
check(sleptRound.log.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(6 * 3600)).last?.afterGap == true, "the gap flag survives JSON")
check(sleptRound.log.lastFetch[hourlyKey] != nil, "the last check time survives JSON")
check(sleptRound.log.lastFetch[hourlyKey] == t1.addingTimeInterval(6 * 3600), "the last check time is the latest one")

// A gap is measured between the readings, never between the checks that fetched them. An hourly provider checked
// every 30 minutes logs an hour apart however long the app has been asking, so asking says nothing about the line.
var noted = TrendLog()
noted.add(80, at: t1, key: hourlyKey, now: t1)
noted.noteFetch(hourlyKey, at: t1.addingTimeInterval(1800))
noted.noteFetch(hourlyKey, at: t1.addingTimeInterval(5400))
noted.add(84, at: t1.addingTimeInterval(3600), key: hourlyKey, now: t1.addingTimeInterval(5400))
check(noted.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(5400)).last?.afterGap == false,
      "a reading an hour after the last one is not a gap, however long since the app last asked")

// The case he hit: the Mac never slept, but the app read another spot in between, so this one was not asked about
// for an hour. Its readings are still consecutive hours, so nothing is missing and nothing is dotted.
let spotA = "waqi|10.00,20.00"
let spotB = "waqi|10.10,20.10"
var spotSwitch = TrendLog()
spotSwitch.add(89, at: t1, key: spotA, now: t1)
spotSwitch.add(97, at: t1.addingTimeInterval(1800), key: spotB, now: t1.addingTimeInterval(1800))
spotSwitch.add(74, at: t1.addingTimeInterval(3600), key: spotA, now: t1.addingTimeInterval(3600))
check(spotSwitch.samples(spotA, in: .day, now: t1.addingTimeInterval(3600)).count == 2, "the spot that was away keeps its own readings")
check(spotSwitch.samples(spotB, in: .day, now: t1.addingTimeInterval(3600)).count == 1, "the other spot keeps its own reading")
check(spotSwitch.samples(spotA, in: .day, now: t1.addingTimeInterval(3600)).last?.afterGap == false,
      "a spot read again an hour later, after another spot was read in between, is not a gap")

// A station that really skipped an hour: two hours between readings, so the hour between them is missing.
var missedHour = TrendLog()
missedHour.add(97, at: t1, key: spotA, now: t1)
missedHour.add(142, at: t1.addingTimeInterval(7200), key: spotA, now: t1.addingTimeInterval(7200))
check(missedHour.samples(spotA, in: .day, now: t1.addingTimeInterval(7200)).last?.afterGap == true,
      "two hours between readings means the hour between them is missing")
check(missedHour.samples(spotA, in: .day, now: t1.addingTimeInterval(7200)).first?.afterGap == false,
      "the first reading of a series is never a gap")

// A flag written by an older build is not trusted for drawing, and must not stop the reading loading either.
let oldFlagFile = Data("{\"v\":3,\"series\":{\"waqi|10.00,20.00\":[[\(Int(t1.timeIntervalSince1970)),89,0],[\(Int(t1.addingTimeInterval(3600).timeIntervalSince1970)),74,1]]}}".utf8)
check(TrendCoding.decode(oldFlagFile).log.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).count == 2, "rows with an old gap flag still load")

let twoElement = Data("{\"v\":2,\"series\":{\"waqi|10.00,20.00\":[[\(Int(t1.timeIntervalSince1970)),80],[\(Int(t1.addingTimeInterval(3600).timeIntervalSince1970)),84]]}}".utf8)
let oldRows = TrendCoding.decode(twoElement)
check(oldRows.log.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).count == 2, "old two-value rows still load")
check(oldRows.log.samples(hourlyKey, in: .day, now: t1.addingTimeInterval(3600)).last?.afterGap == false, "old rows are not marked as gaps")

let oneBand = BandSplit.pieces(60, 90)
check(oneBand.count == 1 && oneBand[0].band == .moderate, "same band, one piece")
check(oneBand[0].from == 0 && oneBand[0].to == 1, "one piece covers the whole segment")

let across = BandSplit.pieces(40, 120)
check(across.count == 3, "40 to 120 crosses two edges, got \(across.count)")
check(across[0].band == .good && across[1].band == .moderate && across[2].band == .sensitive, "pieces carry the right bands")
check(abs(across[0].to - 0.1375) < 0.001, "first cut sits where 51 falls (got \(across[0].to))")
check(abs(across[1].to - 0.7625) < 0.001, "second cut sits where 101 falls (got \(across[1].to))")
check(abs(across[2].to - 1.0) < 0.0001, "last piece ends at the end of the segment")

let down = BandSplit.pieces(160, 30)
check(down.count == 4, "160 down to 30 crosses three edges, got \(down.count)")
check(down.map { $0.band } == [.unhealthy, .sensitive, .moderate, .good], "falling line bands in order")
check(abs(down[0].to - (160.0 - 151.0) / 130.0) < 0.001, "falling line cuts at 151 first (got \(down[0].to))")
check(abs(down[3].to - 1.0) < 0.0001, "falling line ends at the end of the segment")

let flat = BandSplit.pieces(112, 112)
check(flat.count == 1 && flat[0].band == .sensitive, "flat segment stays one band")

check(!Format.clock(t1).isEmpty, "clock text is not empty")
check(!Format.dayMonth(t1).isEmpty, "day text is not empty")

let mixedPollutants = [
    PollutantDetail(code: "p1", name: "PM10", aqi: 70, conc: 90),
    PollutantDetail(code: "o3", name: "Ozone", aqi: 28, conc: nil),
]
check(Format.othersCompact(mixedPollutants) == "PM10 70 (90.0 µg/m³) · Ozone 28", "compact pollutant row keeps index and concentration")
check(Format.othersCompact([]) == "", "no pollutants, empty row")
check(Format.measuredValue(t0, now: t0.addingTimeInterval(25 * 60), timeZone: tz4) == "18:00 (25 min ago)", "measured value for the row")
check(Format.measuredValue(nil).contains("not given"), "measured value with no time")

// Build 10: WAQI's agency names cut back to the basic English name, and the Location row's short labels.
check(Agency.plain("AED \u{2013} Environment Agency \u{2013} Example City (\u{0647}\u{064A}\u{0626}\u{0629} \u{0627}\u{0644}\u{0628}\u{064A}\u{0626}\u{0629} - \u{0623}\u{0628}\u{0648} \u{0638}\u{0628}\u{064A})") == "Environment Agency \u{2013} Example City", "network code and the Arabic repeat dropped")
check(Agency.plain("Shanghai Environment Monitoring Center(\u{4E0A}\u{6D77}\u{5E02}\u{73AF}\u{5883}\u{76D1}\u{6D4B}\u{4E2D}\u{5FC3})") == "Shanghai Environment Monitoring Center", "bracketed repeat dropped even with no space before it")
check(Agency.plain("China National Urban air quality real-time publishing platform (\u{5168}\u{56FD}\u{57CE}\u{5E02}\u{7A7A}\u{6C14}\u{8D28}\u{91CF}\u{5B9E}\u{65F6}\u{53D1}\u{5E03}\u{5E73}\u{53F0})") == "China National Urban air quality real-time publishing platform", "a long name keeps its English words")
check(Agency.plain("U.S. Consulate Shanghai Air Quality Monitor") == "U.S. Consulate Shanghai Air Quality Monitor", "an already plain name is unchanged")
check(Agency.plain("UK-AIR, air quality information resource - Defra, UK (uk-air.defra.gov.uk)") == "UK-AIR, air quality information resource - Defra, UK", "a hyphenated first word survives, the web address in brackets goes")
check(Agency.plain("\u{5317}\u{4EAC}\u{5E02}\u{73AF}\u{5883}\u{4FDD}\u{62A4}\u{76D1}\u{6D4B}\u{4E2D}\u{5FC3}") == "\u{5317}\u{4EAC}\u{5E02}\u{73AF}\u{5883}\u{4FDD}\u{62A4}\u{76D1}\u{6D4B}\u{4E2D}\u{5FC3}", "no English anywhere: left exactly as sent")
check(Agency.plain("(Beijing Municipal Environmental Monitoring Center)") == "Beijing Municipal Environmental Monitoring Center", "English inside the brackets is used")
check(Agency.plain("") == "", "empty name stays empty")
check(Agency.plainList(["AED \u{2013} Environment Agency \u{2013} Example City (x)", "World Air Quality Index Project"]) == ["Environment Agency \u{2013} Example City"], "the project itself is left to the Credit row")
check(Agency.plainList(["World Air Quality Index Project"]).isEmpty, "only the project named: no Station row at all")
check(Agency.plainList(["Environment Agency \u{2013} Example City", "Environment Agency \u{2013} Example City"]) == ["Environment Agency \u{2013} Example City"], "the same agency twice is shown once")

check(LocationKind.device.label(place: nil) == "Automatic", "the Mac's own location reads Automatic")
check(LocationKind.typedPlace.label(place: "Example Town, United States") == "Manual \u{00B7} Example Town, United States", "a typed place reads Manual and the place")
check(LocationKind.internetAddress.label(place: nil) == "Approximate", "an internet guess reads Approximate")
check(LocationKind.deviceFailedUsedPlace.label(place: "Example Town") == "Automatic unavailable \u{00B7} Example Town", "the Mac's location failing and the typed place standing in says so")
check(LocationKind.typedPlace.label(place: nil) == "Manual", "manual with no name still reads Manual")

// Build 11: long country names cut to the short form so the header keeps the whole place on one line.
check(Format.shortCountry("United States") == "USA", "United States reads USA")
check(Format.shortCountry("United Arab Emirates") == "UAE", "United Arab Emirates reads UAE, not USA")
check(Format.shortCountry(" united arab emirates ") == "UAE", "the country match ignores case and spaces")
check(Format.shortCountry("United Kingdom") == "UK", "United Kingdom reads UK")
check(Format.shortCountry("United Kingdom of Great Britain and Northern Ireland") == "UK", "the long UK name reads UK")
check(Format.shortCountry("Russian Federation") == "Russia", "Russian Federation reads Russia")
check(Format.shortCountry("Republic of Korea") == "South Korea", "Republic of Korea reads South Korea")
check(Format.shortCountry("Korea (Republic of)") == "South Korea", "Korea (Republic of) reads South Korea")
check(Format.shortCountry("Democratic People's Republic of Korea") == "North Korea", "the DPRK reads North Korea")
check(Format.shortCountry("Czech Republic") == "Czechia", "Czech Republic reads Czechia")
check(Format.shortCountry("Hong Kong SAR") == "Hong Kong", "Hong Kong SAR reads Hong Kong")
check(Format.shortCountry("Macao SAR") == "Macao", "Macao SAR reads Macao")

// The title line: a state that only repeats the city is dropped, and a real state is kept.
let uaeReading = Reading(aqi: 70, mainPollutant: "PM10", observedAt: nil,
                         city: "Dubai", state: "Dubai", country: "United Arab Emirates")
check(uaeReading.placeText == "Dubai, UAE", "a repeated state is dropped and the UAE is not the USA")
let repeatState = Reading(aqi: 40, mainPollutant: "PM2.5", observedAt: nil,
                          city: "New York", state: "New York", country: "United States")
check(repeatState.placeText == "New York, USA", "a state that repeats the city is dropped for any country")
let englandReading = Reading(aqi: 30, mainPollutant: "PM2.5", observedAt: nil,
                      city: "Bristol", state: "England", country: "United Kingdom")
check(englandReading.placeText == "Bristol, England, UK", "a state that differs is kept")
let franceReading = Reading(aqi: 20, mainPollutant: "PM2.5", observedAt: nil,
                    city: "Paris", state: "", country: "France")
check(franceReading.placeText == "Paris, France", "an empty state is skipped")
check(Format.shortCountry("United States of America") == "USA", "United States of America reads USA")
check(Format.shortCountry("France") == "France", "a short country name is left alone")
check(Format.shortCountry("") == "", "no country stays empty")

// Build 12: the chart's hover text names the reading's date, time and AQI.
let hover = Format.hoverText(t0, aqi: 89, timeZone: tz4)
check(hover.contains(Format.dayMonth(t0, timeZone: tz4)), "hover text carries the date")
check(hover.contains(Format.clock(t0, timeZone: tz4)), "hover text carries the time")
check(hover.hasSuffix("AQI 89"), "hover text ends with the reading")
check(hover.contains(" \u{00B7} "), "hover text separates the reading from the date and time")

// The over-the-threshold banner: a crossing fires, a launch into bad air fires once, a repeat does not.
check(AlertDecision.shouldFire(previousAbove: false, nowAbove: true, alertsOn: true), "crossing from below raises the banner")
check(AlertDecision.shouldFire(previousAbove: nil, nowAbove: true, alertsOn: true), "a launch into bad air raises it once")
check(!AlertDecision.shouldFire(previousAbove: true, nowAbove: true, alertsOn: true), "still above does not raise it again")
check(!AlertDecision.shouldFire(previousAbove: true, nowAbove: false, alertsOn: true), "coming back down does not raise it")
check(!AlertDecision.shouldFire(previousAbove: false, nowAbove: true, alertsOn: false), "switched off means no banner")

// Two configurable alerts: over a number, and (optionally) under another.
check(AlertCopy.menuTitle(over: 100, under: nil) == "Notify me when AQI goes above 100", "menu row states the upper number")
check(AlertCopy.menuTitle(over: 100, under: 50) == "Notify me when AQI goes above 100 or below 50", "menu row states both numbers when the lower alert is on")
check(AlertCopy.body(aqi: 142) == "AQI near you is now 142", "the banner states the reading plainly, with no claim about how live it is")
check(!AlertCopy.body(aqi: 142).lowercased().contains("real-time"), "no real-time claim in the banner")
check(Band.sensitive.label == "Unhealthy for sensitive groups", "the headline is the band name")

// Trend arrows: the newest reading against the oldest one at least an hour back, with a 5 AQI dead band.
let trendBase = Date(timeIntervalSince1970: 1_800_000_000)
func trendLog(_ pairs: [(Int, Int)]) -> TrendLog {
    var log = TrendLog()
    for (offset, aqi) in pairs {
        log.append(TrendSample(t: trendBase.addingTimeInterval(TimeInterval(offset)), aqi: aqi), key: "k")
    }
    return log
}
check(trendLog([(-3 * 3600, 50), (-2 * 3600, 70), (0, 90)]).arrow("k") == .rising, "a rise of 40 over three hours reads as rising")
check(trendLog([(-3 * 3600, 120), (0, 60)]).arrow("k") == .falling, "a fall of 60 reads as falling")
check(trendLog([(-3 * 3600, 100), (0, 103)]).arrow("k") == .steady, "a move of 3 is steady")
check(trendLog([(0, 90)]).arrow("k") == nil, "one reading is not enough for an arrow")
check(trendLog([(-30 * 60, 50), (0, 90)]).arrow("k") == nil, "readings half an hour apart are too close to call a trend")
check(trendLog([(-10 * 3600, 50), (0, 90)]).arrow("k") == nil, "a reading older than the window is not used")
// A source whose readings arrive an hour or two late (WAQI does) still gets an arrow: the window runs back
// from the newest sample, not from the clock.
check(trendLog([(-4 * 3600, 40), (-2 * 3600, 60), (-2 * 3600 + 60, 65)]).arrow("k") == .rising,
      "a source that reports late still gets an arrow")
check(trendLog([(-2 * 3600, 80), (-2 * 3600 + 1800, 82)]).arrow("k") == nil,
      "late readings less than an hour apart still are not enough")
check(TrendArrow.rising.glyph == "\u{2197}", "rising is a north-east arrow")
check(TrendArrow.falling.glyph == "\u{2198}", "falling is a south-east arrow")
check(TrendArrow.steady.glyph == "\u{2192}", "steady is a flat arrow")

// The distance to the station, shown beside the band.
check(Format.distanceShort(0.42) == "0.4 km", "a short distance keeps one decimal")
check(Format.distanceShort(12.6) == "13 km", "a long distance is rounded to whole km")
check(Format.distanceShort(nil) == nil, "no distance means no label")
check(Format.distanceShort(-1) == nil, "a nonsense distance is not shown")
check(AlertDecision.shouldFire(previousAbove: nil, nowAbove: true, alertsOn: true), "the same rule drives the lower alert")
check(!AlertDecision.shouldFire(previousAbove: true, nowAbove: true, alertsOn: true), "the lower alert stays quiet while it stays under")

// Pollutant symbols: the providers send a mix of codes and names, the tiles show one form.
check(Pollutant.symbol("p2") == "PM2.5", "p2 is PM2.5")
check(Pollutant.symbol("PM2.5") == "PM2.5", "PM2.5 stays PM2.5")
check(Pollutant.symbol("p1") == "PM10", "p1 is PM10")
check(Pollutant.symbol("Ozone") == "O3", "Ozone is written O3")
check(Pollutant.symbol("o3") == "O3", "o3 is O3")
check(Pollutant.symbol("n2") == "NO2", "n2 is NO2")
check(Pollutant.symbol("s2") == "SO2", "s2 is SO2")
check(Pollutant.symbol("co") == "CO", "co is CO")
check(Pollutant.symbol("NH3") == "NH3", "an unknown pollutant keeps the name the provider sent")

// The in-app updater: how a release tag compares with the running version, and what the release JSON gives.
check(AppVersion.normalise("v1.3.1") == "1.3.1", "a v prefix is dropped")
check(AppVersion.normalise("1.3.1") == "1.3.1", "a bare version is kept")
check(AppVersion.normalise("v1.3.1-beta") == "1.3.1", "anything after the numbers is ignored")
check(AppVersion.isNewer("1.3.2", than: "1.3.1"), "a patch bump is newer")
check(AppVersion.isNewer("1.4", than: "1.3.9"), "a minor bump beats a patch")
check(!AppVersion.isNewer("1.3.1", than: "1.3.1"), "the same version is not newer")
check(!AppVersion.isNewer("1.3", than: "1.3.1"), "a shorter version is not newer than its own patch")
check(AppVersion.isNewer("v1.3.1", than: "1.3"), "a v prefix does not stop the comparison")

let releaseJSON = Data("{\"tag_name\":\"v1.3.2\",\"html_url\":\"https://github.com/o/r/releases/tag/v1.3.2\",\"body\":\"Fixes.\",\"assets\":[{\"name\":\"notes.txt\",\"browser_download_url\":\"https://example.com/n.txt\"},{\"name\":\"HaloAQIMenu-1.3.2.dmg\",\"browser_download_url\":\"https://example.com/a.dmg\"}]}".utf8)
let parsedRelease = UpdateRelease.parse(releaseJSON)
check(parsedRelease?.version == "1.3.2", "the release version comes from the tag")
check(parsedRelease?.dmgURL == "https://example.com/a.dmg", "the DMG asset is the one picked, not the first asset")
check(parsedRelease?.pageURL.hasSuffix("/v1.3.2") == true, "the release page is kept for reading what changed")
check(UpdateRelease.parse(Data("{\"message\":\"API rate limit exceeded\"}".utf8)) == nil, "an error body is not a release")
check(UpdateRelease.parse(Data("{\"tag_name\":\"v1.3.2\",\"html_url\":\"u\",\"assets\":[]}".utf8))?.dmgURL == nil, "a release with no DMG still parses, with no download")

// The update dialog shows the changes only: bullets, each joined back onto one line, and nothing else.
let releaseNotes = """
Halo AQI 1.3.6.

- The download is one app for both Apple silicon and Intel. Before this it was Apple
  silicon only, though the README promised both.
- Open at login works after an update. macOS refused it with "Operation not permitted".
- The update dialog lists the changes properly: no cut-off sentence, no broken lines.

What the app is and what it does is in the README.
"""
let changeLines = UpdateRelease.changes(in: releaseNotes)
check(changeLines.count == 3, "three changes, and the heading and closing paragraph are dropped")
check(changeLines.first?.hasPrefix("The download is one app") == true, "a change starts at the bullet's words")
check(changeLines.first?.contains("Before this it was Apple silicon only") == true,
      "a hard-wrapped line is joined back onto its change")
check(!changeLines.joined().contains("\n"), "no line break survives inside a change")
check(UpdateRelease.changes(in: "Just a paragraph.").isEmpty, "prose with no bullets gives no changes")
check(UpdateRelease.changes(in: "* one\n* two").count == 2, "star bullets count as changes too")
check(UpdateRelease.changes(in: "- **Bold** start").first == "Bold start", "bold markers are dropped")
check(UpdateRelease.changes(in: "- one\n\ntwo").count == 1, "a blank line ends a change rather than joining it")

let longBody = String(repeating: "- a change that goes on and on. ", count: 40)
let longJSON = Data("{\"tag_name\":\"v9.9.9\",\"html_url\":\"u\",\"assets\":[],\"body\":\"\(longBody)\"}".utf8)
check((UpdateRelease.parse(longJSON)?.notes.count ?? 0) > 600, "a long release body is not cut at 600 characters")

// A failed request is said in a line that fits the card, not in the system's own long sentence.
let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: nil)
check(Format.networkText(offline, provider: .iqair) == "Can't reach IQAir. This Mac is offline.",
      "an offline request names the provider and the reason")
let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
check(Format.networkText(timedOut, provider: .waqi) == "WAQI didn't answer in time.", "a timeout says so")
let odd = NSError(domain: "com.example", code: 42, userInfo: nil)
check(Format.networkText(odd, provider: .waqi).hasPrefix("Network problem: "), "anything else keeps the generic wording")

// Weather: one Open-Meteo request, the block it answers with, and the words and symbols for its codes.
let weatherURL = WeatherRequest.url(lat: 51.4539, lon: -2.5877, fahrenheit: false)
check(weatherURL?.host == "api.open-meteo.com", "weather goes to open-meteo")
check(weatherURL?.absoluteString.contains("latitude=51.4539") == true, "the latitude is in the request")
check(weatherURL?.absoluteString.contains("apparent_temperature") == true, "apparent temperature is asked for")
check(weatherURL?.absoluteString.contains("weather_code") == true, "the condition code is asked for")
check(weatherURL?.absoluteString.contains("api_key") == false, "no key: the free tier needs none")
check(weatherURL?.absoluteString.contains("temperature_unit") == false, "celsius by default")
check(WeatherRequest.url(lat: 40.7, lon: -74, fahrenheit: true)?.absoluteString.contains("temperature_unit=fahrenheit") == true,
      "fahrenheit is asked for when the Mac is set to it")
check(WeatherRequest.url(lat: 200, lon: 0, fahrenheit: false) == nil, "an impossible latitude makes no request")

// The shape below is a real answer from the API, cut to the fields the app reads.
let weatherJSON = Data("""
{"latitude":51.44617,"longitude":-2.5865326,"utc_offset_seconds":0,"timezone":"Europe/London",
"current_units":{"temperature_2m":"\u{00B0}C","relative_humidity_2m":"%","apparent_temperature":"\u{00B0}C"},
"current":{"time":"2026-12-30T03:15","interval":900,"temperature_2m":9.9,"relative_humidity_2m":89,
"apparent_temperature":7.2,"weather_code":51,"is_day":0}}
""".utf8)
let weather = WeatherParser.parse(weatherJSON, fahrenheit: false)
check(weather?.feelsLike == 7.2, "apparent temperature parsed")
check(weather?.actual == 9.9, "actual temperature parsed")
check(weather?.humidity == 89, "humidity parsed")
check(weather?.isDay == false, "is_day 0 is night")
check(weather?.condition == "Light drizzle", "code 51 is light drizzle")
check(weather?.symbolName == "cloud.drizzle", "code 51 has a drizzle symbol")
check(weather?.observedAt != nil, "the model's own timestamp parsed")
check(WeatherParser.parse(Data("{\"error\":true,\"reason\":\"bad\"}".utf8), fahrenheit: false) == nil,
      "an error body is not weather")
let wholeNumbers = Data("{\"current\":{\"temperature_2m\":24,\"relative_humidity_2m\":68,\"apparent_temperature\":26,\"weather_code\":2,\"is_day\":1}}".utf8)
check(WeatherParser.parse(wholeNumbers, fahrenheit: false)?.feelsLike == 26, "whole numbers parse as numbers")
check(WeatherParser.parse(wholeNumbers, fahrenheit: false)?.symbolName == "cloud.sun", "a clear day code gives a day symbol")
check(WeatherCondition.symbol(code: 0, isDay: true) == "sun.max", "clear sky by day is the sun")
check(WeatherCondition.symbol(code: 0, isDay: false) == "moon.stars", "clear sky at night is the moon")
check(WeatherCondition.symbol(code: 95, isDay: true) == "cloud.bolt.rain", "a thunderstorm has a storm symbol")
check(WeatherCondition.symbol(code: 1234, isDay: true) == nil, "an unknown code has no symbol")
check(WeatherCondition.words(1234) == "Unknown conditions", "an unknown code still says something")
check(WeatherCondition.words(2) == "Partly cloudy", "code 2 is partly cloudy")
check(WeatherCondition.words(65) == "Heavy rain", "code 65 is heavy rain")

// Which temperature leads. One switch feeds the card and the bar, so both states are pinned here rather than by eye.
if let w = weather {
    let feels = Lead.shown(w, feelsLikeLeads: true)
    check(feels.figure == 7.2, "feels-like leading: the figure is the apparent temperature")
    check(feels.caption == "feels like", "feels-like leading: the card's caption names it")
    check(feels.stacked == 9.9, "feels-like leading: the actual goes to the stack")
    check(feels.stackedWord == "actual", "feels-like leading: the stack says actual")
    let actual = Lead.shown(w, feelsLikeLeads: false)
    check(actual.figure == 9.9, "actual leading: the figure is the actual temperature")
    check(actual.caption == "actual", "actual leading: the card's caption names it")
    check(actual.stacked == 7.2, "actual leading: the feels-like goes to the stack")
    check(actual.stackedWord == "feels like", "actual leading: the stack says feels like")
    check(feels.figure != actual.figure, "the two states really do show different numbers")
}

// The bar's ink. Colour is the default, so an install that has never seen the setting keeps today's bar.
check(BarInk.standard == .colour, "the bar's ink defaults to colour")
check(BarInk(rawValue: "grey") == .grey, "greyscale round-trips through its stored value")
check(BarInk(rawValue: "nonsense") == nil, "an unknown stored value is not a choice")
check(BarInk.allCases.map { $0.label } == ["Colour", "Greyscale"], "the radio pair names both states")

// The bar's order. Weather first is what he settled on, so a fresh install and an install that has never seen the
// setting both start there.
check(BarOrder.standard == .weatherFirst, "the bar's order defaults to weather first")
check(BarOrder(rawValue: "aqiFirst") == .aqiFirst, "the order round-trips through its stored value")
check(BarOrder(rawValue: "sideways") == nil, "an unknown stored order is not a choice")
check(BarOrder.allCases.count == 2, "there are two orders to pick from")
check(Format.temperature(26.4, fahrenheit: false) == "26\u{00B0}", "a temperature is whole degrees and a sign")
check(Format.temperature(26.6, fahrenheit: false) == "27\u{00B0}", "a temperature rounds")
check(Format.temperature(.nan, fahrenheit: true) == "–", "a nonsense temperature is a dash")

// Sunrise and sunset: the same call carries them, and each takes the condition's place for a quarter of an hour
// either side of the event.
let sunJSON = Data("""
{"utc_offset_seconds":14400,"timezone":"Asia/Dubai",
"current":{"time":"2026-12-30T07:15","interval":900,"temperature_2m":24.0,"relative_humidity_2m":60,
"apparent_temperature":26.0,"weather_code":0,"is_day":1},
"daily":{"time":["2026-12-30"],"sunrise":["2026-12-30T07:05"],"sunset":["2026-12-30T17:40"]}}
""".utf8)
let sun = WeatherParser.parse(sunJSON, fahrenheit: false)
check(sun?.sunrise != nil, "sunrise parsed from the daily block")
check(sun?.sunset != nil, "sunset parsed from the daily block")
if let w = sun, let sr = w.sunrise, let ss = w.sunset {
    check(w.symbolName(at: sr.addingTimeInterval(-16 * 60)) == "sun.max", "16 minutes before sunrise: still the sun")
    check(w.symbolName(at: sr.addingTimeInterval(-14 * 60)) == "sunrise", "14 minutes before sunrise: the sunrise symbol")
    check(w.symbolName(at: sr) == "sunrise", "at sunrise: the sunrise symbol")
    check(w.symbolName(at: sr.addingTimeInterval(16 * 60)) == "sun.max", "16 minutes after sunrise: back to the sun")
    check(w.symbolName(at: ss.addingTimeInterval(-14 * 60)) == "sunset", "14 minutes before sunset: the sunset symbol")
    check(w.symbolName(at: ss) == "sunset", "at sunset: the sunset symbol")
    check(w.symbolName(at: ss.addingTimeInterval(14 * 60)) == "sunset", "14 minutes after sunset: still the sunset symbol")
    check(w.symbolName(at: ss.addingTimeInterval(16 * 60)) != "sunset", "16 minutes after sunset: not the sunset symbol")
}
check(WeatherRequest.url(lat: 24.45, lon: 54.37, fahrenheit: false)?.absoluteString.contains("daily=sunrise,sunset") == true,
      "the request asks for sunrise and sunset")
check(weather?.sunrise == nil, "an answer with no daily block leaves the event times empty")

// The chance of rain takes the pair's second line over from the humidity when there is a real chance of it.
let rainJSON = Data("""
{"utc_offset_seconds":14400,"timezone":"Asia/Dubai",
"current":{"time":"2026-12-30T07:15","interval":900,"temperature_2m":24.0,"relative_humidity_2m":60,
"apparent_temperature":26.0,"weather_code":61,"is_day":1},
"hourly":{"time":["2026-12-30T07:00","2026-12-30T08:00"],"precipitation_probability":[35,80]},
"daily":{"time":["2026-12-30"],"sunrise":["2026-12-30T07:05"],"sunset":["2026-12-30T17:40"]}}
""".utf8)
let wet = WeatherParser.parse(rainJSON, fahrenheit: false)
check(wet?.rainChance == 35, "this hour's chance of rain parsed")
check(wet?.rainLine == true, "35 per cent is a real chance of rain")
check(wet?.pairLineShort(rainInstead: true) == "35% rain", "with the switch on, the bar shows the chance of rain")
check(wet?.pairLineLong(rainInstead: true) == "35% chance of rain", "the card says what the number means")
check(wet?.pairLineShort(rainInstead: false) == "60%", "with the switch off, the bar keeps the humidity")
check(wet?.pairLineLong(rainInstead: false) == "60% humidity", "with the switch off, the card keeps the humidity")
check(weather?.rainChance == nil, "an answer with no hourly series carries no chance of rain")
check(weather?.pairLineShort(rainInstead: true) == "89%", "with no rain chance the bar shows the humidity")
check(weather?.pairLineLong(rainInstead: true) == "89% humidity", "with no rain chance the card says humidity")
var dry = weather
dry?.rainChance = Weather.rainThreshold - 1
check(dry?.rainLine == false, "just under the threshold the humidity stays")
dry?.rainChance = Weather.rainThreshold
check(dry?.rainLine == true, "at the threshold the rain takes over")
check(dry?.pairLineShort(rainInstead: false) == "89%", "the switch off keeps the humidity at any chance")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
