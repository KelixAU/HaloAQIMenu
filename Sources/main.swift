import AppKit
import CoreLocation
import Security
import ServiceManagement
import UserNotifications

// Halo AQI: shows the US AQI from IQAir (AirVisual API) or WAQI (World Air Quality Index Project) in the menu bar.
// You choose the provider, the location (this Mac or a typed place) and the menu bar style in Settings.
// Parsing and formatting live in Logic.swift, which has unit checks in Tests/main.swift.

// MARK: Keychain. Both provider keys live in ONE generic-password item (a small JSON object), so macOS asks about one item.
// A key never leaves this Mac except in the request to that provider's own host (api.airvisual.com or api.waqi.info).

enum KeyStore {
    private static let service = "HaloAQIMenu.Keys"
    private static let account = "providers"
    private static var cache: [String: String]?

    private static func base() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func load() -> [String: String] {
        if let c = cache { return c }
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        let keys = status == errSecSuccess ? KeyBundle.decode(out as? Data) : [:]
        cache = keys
        return keys
    }

    private static func store(_ keys: [String: String]) {
        cache = keys
        let data = KeyBundle.encode(keys)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base() as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var q = base()
            q[kSecValueData as String] = data
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func get(_ p: Provider) -> String? { load()[p.rawValue] }

    static func set(_ p: Provider, _ key: String) {
        var keys = load()
        keys[p.rawValue] = key
        store(keys)
    }

    static func delete(_ p: Provider) {
        var keys = load()
        keys.removeValue(forKey: p.rawValue)
        store(keys)
    }
}

// MARK: One-shot location (area level). Returns nil when location is denied or unavailable.

final class Locator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var completion: ((CLLocationCoordinate2D?) -> Void)?
    private var waitingForAuth = false
    private var token = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func request(_ done: @escaping (CLLocationCoordinate2D?) -> Void) {
        finish(nil)
        completion = done
        token += 1
        let mine = token
        switch manager.authorizationStatus {
        case .denied, .restricted:
            finish(nil)
        case .notDetermined:
            waitingForAuth = true
            NSApp.activate(ignoringOtherApps: true)
            manager.requestWhenInUseAuthorization()
        default:
            manager.requestLocation()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if let self = self, self.token == mine { self.finish(nil) }
        }
    }

    private func finish(_ c: CLLocationCoordinate2D?) {
        waitingForAuth = false
        let cb = completion
        completion = nil
        cb?(c)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waitingForAuth else { return }
        switch manager.authorizationStatus {
        case .notDetermined: break
        case .denied, .restricted: finish(nil)
        default:
            waitingForAuth = false
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(locations.last?.coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}

// MARK: Typed place. Apple's geocoder (CLGeocoder) turns the typed text into candidates. The providers have no free-text search here,
// so the chosen candidate's coordinates go to the chosen provider's nearest city or station lookup. The place name shown is Apple's, never guessed.

final class PlaceFinder {
    private let geocoder = CLGeocoder()

    func find(_ text: String, done: @escaping ([Place]?) -> Void) {
        geocoder.cancelGeocode()
        geocoder.geocodeAddressString(text) { marks, error in
            DispatchQueue.main.async {
                guard error == nil, let marks = marks else { done(nil); return }
                var out: [Place] = []
                for m in marks {
                    guard let c = m.location?.coordinate else { continue }
                    let name = Place.displayName([m.locality ?? m.name, m.administrativeArea, m.country])
                    let p = Place(name: name, lat: c.latitude, lon: c.longitude)
                    if !name.isEmpty, !out.contains(where: { $0.name == name }) { out.append(p) }
                }
                done(Array(out.prefix(5)))
            }
        }
    }
}

// MARK: - Band colours for the ring and the chart (1.3). Standard US AQI hues, nudged so they read on a light menu and a dark one.

extension Band {
    func color(dark: Bool) -> NSColor {
        let c: (Double, Double, Double)
        switch self {
        case .good:          c = dark ? (0.20, 0.85, 0.35) : (0.04, 0.55, 0.24)
        case .moderate:      c = dark ? (1.00, 0.84, 0.10) : (0.66, 0.48, 0.00)
        case .sensitive:     c = dark ? (1.00, 0.62, 0.04) : (0.85, 0.42, 0.00)
        case .unhealthy:     c = dark ? (1.00, 0.30, 0.26) : (0.78, 0.13, 0.11)
        case .veryUnhealthy: c = dark ? (0.78, 0.42, 0.98) : (0.50, 0.22, 0.62)
        case .hazardous:     c = dark ? (0.85, 0.38, 0.50) : (0.45, 0.08, 0.15)
        }
        return NSColor(srgbRed: CGFloat(c.0), green: CGFloat(c.1), blue: CGFloat(c.2), alpha: 1)
    }

    static func isDark(_ appearance: NSAppearance?) -> Bool {
        guard let appearance = appearance else { return false }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

// MARK: - The ring: the AQI number inside an open ring in the band colour, gap at the bottom like the app icon.

final class RingView: NSView {
    var aqi: Int = 0 { didSet { needsDisplay = true } }
    var band: Band = .good { didSet { needsDisplay = true } }

    // Gauge scale: the ring is full at 300 US AQI (hazardous starts at 301, where the full ring turns maroon).
    private static let scale = 300.0
    private static let startAngle = 233.0     // bottom-left edge of the gap
    private static let sweep = 286.0          // clockwise over the top to the bottom-right edge

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        guard side > 12 else { return }
        let width: CGFloat = 6.0
        let radius = (side - width) / 2
        let centre = NSPoint(x: bounds.midX, y: bounds.midY)
        let dark = Band.isDark(effectiveAppearance)

        func arc(from a0: Double, to a1: Double) -> NSBezierPath {
            let path = NSBezierPath()
            let steps = max(2, Int(abs(a1 - a0) / 2.0))
            var i = 0
            while i <= steps {
                let deg = (a0 + (a1 - a0) * Double(i) / Double(steps)) * Double.pi / 180
                let p = NSPoint(x: centre.x + radius * CGFloat(cos(deg)), y: centre.y + radius * CGFloat(sin(deg)))
                if i == 0 { path.move(to: p) } else { path.line(to: p) }
                i += 1
            }
            path.lineWidth = width
            path.lineCapStyle = .round
            return path
        }

        let start = RingView.startAngle
        let end = start - RingView.sweep

        // A soft glow inside the ring, the way the app icon has one, so the ring reads as lit rather than drawn.
        // It is the band colour, hugging the ring's inner edge: clear in the middle, where the number sits, and
        // rising to its full strength at the ring. It stays inside the ring, so nothing is clipped by the view and
        // nothing crosses the track. The alpha is lower on a light menu, where the same glow reads as a stain.
        let glowEdge = band.color(dark: dark).withAlphaComponent(dark ? 0.34 : 0.17)
        let glowClear = band.color(dark: dark).withAlphaComponent(0.0)
        let inner = radius - width / 2
        if inner > 6,
           let glow = NSGradient(colorsAndLocations: (glowClear, 0.0), (glowClear, 0.40), (glowEdge, 1.0)) {
            let box = NSRect(x: centre.x - inner, y: centre.y - inner, width: inner * 2, height: inner * 2)
            glow.draw(in: NSBezierPath(ovalIn: box), relativeCenterPosition: .zero)
        }

        // The unfilled track, so a low reading still looks like a gauge.
        NSColor.labelColor.withAlphaComponent(dark ? 0.17 : 0.12).setStroke()
        arc(from: start, to: end).stroke()

        // The filled part: to scale, in one solid colour: the band the reading is in right now.
        let value = max(0.0, min(RingView.scale, Double(aqi)))
        if value > 0 {
            band.color(dark: dark).setStroke()
            arc(from: start, to: start - RingView.sweep * (value / RingView.scale)).stroke()
        }

        // The reading sits on the ring's centre and the scale hangs under it toward the gap, so the number looks
        // centred rather than the pair. A reading never needs explaining: it is an AQI, not a concentration.
        let text = "\(aqi)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let capAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = text.size(withAttributes: attrs)
        let cap = "AQI" as NSString
        let capSize = cap.size(withAttributes: capAttrs)
        let gap: CGFloat = 3.5          // breathing room between the reading and its scale
        let numberBottom = centre.y - size.height / 2
        let capBottom = numberBottom - gap - capSize.height
        text.draw(at: NSPoint(x: (centre.x - size.width / 2).rounded(), y: numberBottom.rounded()),
                  withAttributes: attrs)
        cap.draw(at: NSPoint(x: (centre.x - capSize.width / 2).rounded(), y: capBottom.rounded()),
                 withAttributes: capAttrs)
    }
}

// MARK: - The chart. Only what the log holds: no line is drawn between times the Mac was asleep.

final class SparkView: NSView {
    var samples: [TrendSample] = [] { didSet { hoverIndex = nil; needsDisplay = true } }
    var range: TrendRange = .day { didSet { needsDisplay = true } }
    var now: Date = Date() { didSet { needsDisplay = true } }
    var threshold: Int = 100 { didSet { needsDisplay = true } }
    var emptyNote: String = "No history yet."

    private var hoverIndex: Int?
    private var tracking: NSTrackingArea?

    /// One mouse monitor for the whole app, pointed at the chart that is on screen now. A monitor per
    /// view would pile up every time the menu is rebuilt.
    private static weak var active: SparkView?
    private static var sharedMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { return }
        w.acceptsMouseMovedEvents = true
        SparkView.active = self
        // An open menu does not reliably pass mouse-moved events to a custom view, so a local monitor
        // is used as well as the tracking area. Either one arriving is enough to move the hover.
        if SparkView.sharedMonitor == nil {
            SparkView.sharedMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
                SparkView.active?.hover(with: event)
                return event
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) { hover(with: event) }
    override func mouseDragged(with event: NSEvent) { hover(with: event) }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil { hoverIndex = nil; needsDisplay = true }
    }

    /// Points exist only where this Mac logged a reading, so the nearest one to the mouse is shown.
    private func hover(with event: NSEvent) {
        guard let w = window, event.window === w else { return }
        setHover(at: convert(event.locationInWindow, from: nil))
    }

    private func setHover(at p: NSPoint) {
        guard samples.count >= 2, bounds.width > 30, bounds.contains(p) else {
            if hoverIndex != nil { hoverIndex = nil; needsDisplay = true }
            return
        }
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (i, s) in samples.enumerated() {
            let d = abs(xFor(s.t, width: bounds.width) - p.x)
            if d < bestDistance { bestDistance = d; best = i }
        }
        // Stay on the reading already shown unless another one is clearly nearer. Without this the guide
        // hops between two neighbours when the mouse sits between them, which is what looked jittery.
        if let current = hoverIndex, current < samples.count {
            let currentDistance = abs(xFor(samples[current].t, width: bounds.width) - p.x)
            if bestDistance > currentDistance - 6 { best = current }
        }
        if best != hoverIndex { hoverIndex = best; needsDisplay = true }
    }

    /// Where a reading sits across the chart, shared by the line and the hover marker.
    private func xFor(_ t: Date, width w: CGFloat) -> CGFloat {
        let span = max(1, range.seconds)
        let t0 = now.addingTimeInterval(-span)
        let f = min(1, max(0, t.timeIntervalSince(t0) / span))
        return CGFloat(f) * w
    }

    /// The reading under the mouse, in a band of its own above the plot. It sits at one fixed place, right
    /// aligned, so only the text changes as the mouse moves: jumping from one side of the guide line to the
    /// other is what made it feel unsettled. No halo, because nothing is drawn behind it in that band.
    private func drawHoverLabel(_ text: String, plotHeight: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let s = text as NSString
        let width = ceil(s.size(withAttributes: attrs).width)
        let originX = max(0, bounds.width - width).rounded()
        s.draw(at: NSPoint(x: originX, y: (plotHeight + 6).rounded()), withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = Band.isDark(effectiveAppearance)
        let w = bounds.width, h = bounds.height
        guard w > 30, h > 24 else { return }
        let labelBand: CGFloat = 24                 // kept clear above the plot for the hover text
        let plotH = max(12, h - labelBand)

        if samples.count < 2 {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            // Wrapped inside the chart's own width, so a longer note can never spill past the margins.
            let s = emptyNote as NSString
            let box = s.boundingRect(with: NSSize(width: w, height: h),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
            let noteHeight = min(h, ceil(box.height) + 1)
            s.draw(with: NSRect(x: 0, y: (h - noteHeight) / 2, width: w, height: noteHeight),
                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
            return
        }

        var lo = 0
        var hi = 0
        var first = true
        for s in samples {
            if first { lo = s.aqi; hi = s.aqi; first = false }
            lo = min(lo, s.aqi)
            hi = max(hi, s.aqi)
        }
        lo = max(0, min(lo, threshold) - 15)
        hi = max(hi, threshold) + 15
        if hi - lo < 40 { hi = lo + 40 }

        let pad: CGFloat = 6

        func px(_ t: Date) -> CGFloat { xFor(t, width: w) }
        func py(_ v: Int) -> CGFloat {
            let f = min(1, max(0, Double(v - lo) / Double(hi - lo)))
            return pad + CGFloat(f) * (plotH - pad * 2)
        }

        // Where a join is dotted: at least one reading is missing between the two points. Both providers report
        // hourly, so a join spanning more than an hour and a half skipped a reading, whether the Mac was asleep or
        // the station missed the hour. The readings either side are joined with dots rather than filled in, so
        // nothing is drawn that was not measured.
        var dottedBefore = [Bool](repeating: false, count: samples.count)
        var k = 1
        while k < samples.count {
            dottedBefore[k] = samples[k].t.timeIntervalSince(samples[k - 1].t) > TrendLog.gapLimit
            k += 1
        }

        // Runs of readings with no gap in them. Between runs nothing was collected, so nothing is filled or invented.
        var runs: [[TrendSample]] = []
        var run: [TrendSample] = []
        var j = 0
        while j < samples.count {
            if j > 0 && dottedBefore[j] {
                runs.append(run)
                run = []
            }
            run.append(samples[j])
            j += 1
        }
        if !run.isEmpty { runs.append(run) }

        for r in runs where r.count > 1 {
            let fill = NSBezierPath()
            fill.move(to: NSPoint(x: px(r[0].t), y: pad))
            for s in r { fill.line(to: NSPoint(x: px(s.t), y: py(s.aqi))) }
            fill.line(to: NSPoint(x: px(r[r.count - 1].t), y: pad))
            fill.close()
            NSColor.labelColor.withAlphaComponent(0.045).setFill()
            fill.fill()
        }

        let rule = NSBezierPath()
        rule.move(to: NSPoint(x: 0, y: py(threshold)))
        rule.line(to: NSPoint(x: w, y: py(threshold)))
        rule.lineWidth = 1
        rule.setLineDash([1.5, 4], count: 2, phase: 0)
        NSColor.secondaryLabelColor.withAlphaComponent(0.3).setStroke()
        rule.stroke()

        // 100 is where the air stops being moderate. The line is the same on every chart, so a number has something
        // to sit against without having to read the axis.
        if 100 >= lo && 100 <= hi {
            let hundred = NSBezierPath()
            hundred.move(to: NSPoint(x: 0, y: py(100)))
            hundred.line(to: NSPoint(x: w, y: py(100)))
            hundred.lineWidth = 1
            NSColor.secondaryLabelColor.withAlphaComponent(0.16).setStroke()
            hundred.stroke()
            ("100" as NSString).draw(at: NSPoint(x: 1, y: py(100) + 1), withAttributes: [
                .font: NSFont.systemFont(ofSize: 9),
                .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.55),
            ])
        }

        var i = 0
        while i + 1 < samples.count {
            let a = samples[i], b = samples[i + 1]
            let x1 = px(a.t), y1 = py(a.aqi), x2 = px(b.t), y2 = py(b.aqi)
            if dottedBefore[i + 1] {
                // A grey dotted join, not a solid reading line: there is no reading either side to draw between.
                let gap = NSBezierPath()
                gap.move(to: NSPoint(x: x1, y: y1))
                gap.line(to: NSPoint(x: x2, y: y2))
                gap.lineWidth = 1.8
                gap.lineCapStyle = .round
                gap.setLineDash([0.1, 3.6], count: 2, phase: 0)
                NSColor.secondaryLabelColor.withAlphaComponent(0.7).setStroke()
                gap.stroke()
            } else {
                for piece in BandSplit.pieces(a.aqi, b.aqi) {
                    let seg = NSBezierPath()
                    seg.move(to: NSPoint(x: x1 + (x2 - x1) * CGFloat(piece.from), y: y1 + (y2 - y1) * CGFloat(piece.from)))
                    seg.line(to: NSPoint(x: x1 + (x2 - x1) * CGFloat(piece.to), y: y1 + (y2 - y1) * CGFloat(piece.to)))
                    seg.lineWidth = 1.6
                    seg.lineCapStyle = .round
                    piece.band.color(dark: dark).setStroke()
                    seg.stroke()
                }
            }
            i += 1
        }

        // A reading with nothing either side of it gets a dot of its own. A dashed line to nowhere reads as a fault,
        // and with a Mac that was off, two readings hours apart are exactly what the log holds.
        for (i, sample) in samples.enumerated() {
            let alone = (i == 0 || dottedBefore[i]) && (i == samples.count - 1 || dottedBefore[i + 1])
            guard alone else { continue }
            let mark = NSBezierPath(ovalIn: NSRect(x: px(sample.t) - 2, y: py(sample.aqi) - 2, width: 4, height: 4))
            Band(aqi: sample.aqi).color(dark: dark).setFill()
            mark.fill()
        }

        let last = samples[samples.count - 1]
        let dot = NSBezierPath(ovalIn: NSRect(x: px(last.t) - 2.6, y: py(last.aqi) - 2.6, width: 5.2, height: 5.2))
        Band(aqi: last.aqi).color(dark: dark).setFill()
        dot.fill()

        // The reading under the mouse: a guide line, a ring on the point, and the date, time and AQI.
        if let i = hoverIndex, i < samples.count {
            let s = samples[i]
            let x = px(s.t), y = py(s.aqi)
            let guide = NSBezierPath()
            guide.move(to: NSPoint(x: x.rounded(), y: 0))
            guide.line(to: NSPoint(x: x.rounded(), y: plotH))
            guide.lineWidth = 1
            NSColor.secondaryLabelColor.withAlphaComponent(0.35).setStroke()
            guide.stroke()
            let marker = NSBezierPath(ovalIn: NSRect(x: x.rounded() - 4, y: y.rounded() - 4, width: 8, height: 8))
            marker.lineWidth = 1.6
            Band(aqi: s.aqi).color(dark: dark).setStroke()
            marker.stroke()
            drawHoverLabel(Format.hoverText(s.t, aqi: s.aqi), plotHeight: plotH)
        }
    }
}

// MARK: - The top of the menu: ring, place, band, and the chart with its 24h / 7d selector.

/// A menu row built from controls. AppKit paints the selection behind a plain menu item, but not behind a row
/// made of views, so these rows paint it themselves: without it a click on Refresh now looked swallowed. The
/// row reports the hover so its words can turn white, the way a selected menu row's do.
class MenuRowView: NSView {
    var onHover: ((Bool) -> Void)?
    private(set) var hovered = false

    /// Driven by the menu's own tracking: a tracking area inside a menu's item view never fired, which is why
    /// the rows' own highlight never appeared. The menu still knows which row the pointer is over.
    func setHovered(_ over: Bool) {
        guard hovered != over else { return }
        hovered = over
        needsDisplay = true
        onHover?(over)
    }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
}

/// A small checkbox drawn to fit the menu's state column. An NSButton with no title centres its box inside
/// its frame, which put it on top of the row's text, so this draws the box and the tick itself.
final class CheckView: NSButton {
    var isOn = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
        if isOn {
            NSColor.controlAccentColor.setFill()
            path.fill()
            // The tick is written from the bottom of the box up and converted through the view's own
            // orientation: a button draws its contents flipped, so the same numbers drew a caret pointing up.
            let flipped = isFlipped
            func tickPoint(_ fx: CGFloat, _ fromBottom: CGFloat) -> NSPoint {
                NSPoint(x: box.minX + box.width * fx,
                        y: flipped ? box.maxY - box.height * fromBottom
                                   : box.minY + box.height * fromBottom)
            }
            let tick = NSBezierPath()
            tick.lineWidth = 1.7
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            tick.move(to: tickPoint(0.24, 0.52))
            tick.line(to: tickPoint(0.42, 0.26))
            tick.line(to: tickPoint(0.76, 0.74))
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            // A brighter edge and a faint fill, so the box reads as a control at the end of the row rather
            // than a hairline that disappears over a bright window.
            NSColor.quaternaryLabelColor.setFill()
            path.fill()
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1.6
            path.stroke()
        }
    }

}

/// The trend arrow in its tinted circle, beside the reading. Same treatment as the band pill: a wash of the
/// band colour with the glyph in that colour, so it reads on a yellow band as well as a red one.
final class TrendBadge: NSView {
    private let glyph = NSTextField(labelWithString: "")
    var arrow: TrendArrow? {
        didSet {
            glyph.stringValue = arrow?.glyph ?? ""
            isHidden = arrow == nil
            toolTip = arrow.map { "Air is \($0.words) over the last few hours" }
        }
    }
    var colour: NSColor = .systemYellow {
        didSet {
            layer?.backgroundColor = colour.withAlphaComponent(0.22).cgColor
            glyph.textColor = colour
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        glyph.alignment = .center
        glyph.font = NSFont.systemFont(ofSize: 12, weight: .bold)
        glyph.frame = NSRect(x: 0, y: (frame.height - 15) / 2, width: frame.width, height: 15)
        addSubview(glyph)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        glyph.frame = NSRect(x: 0, y: (bounds.height - 15) / 2, width: bounds.width, height: 15)
    }
}

final class HeaderView: NSView {
    static let viewWidth: CGFloat = 380
    static let viewHeight: CGFloat = 202

    private let ring = RingView(frame: .zero)
    private let place = NSTextField(labelWithString: "")
    private let badge = TrendBadge(frame: .zero)
    private let distance = NSTextField(labelWithString: "")
    private let pillFrost = NSVisualEffectView(frame: .zero)
    private let pill = PillView(frame: .zero)
    private let trendTitle = NSTextField(labelWithString: "")
    private let rangeControl = NSSegmentedControl(labels: ["24h", "7d"], trackingMode: .selectOne, target: nil, action: nil)
    private let chart = SparkView(frame: .zero)
    private let axisStart = NSTextField(labelWithString: "")
    private let axisEnd = NSTextField(labelWithString: "")
    private var band: Band = .good
    private var log = TrendLog()
    private var key = ""
    private var onRange: ((TrendRange) -> Void)?

    override var isFlipped: Bool { true }

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: HeaderView.viewHeight))
        wantsLayer = true

        place.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        place.textColor = .labelColor
        place.lineBreakMode = .byTruncatingTail
        pillFrost.material = .menu
        pillFrost.blendingMode = .withinWindow
        pillFrost.state = .active
        pillFrost.wantsLayer = true
        pillFrost.layer?.cornerRadius = 7
        pillFrost.layer?.masksToBounds = true
        trendTitle.stringValue = "Last 24 hours"
        trendTitle.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        trendTitle.textColor = .secondaryLabelColor
        rangeControl.segmentStyle = .rounded
        rangeControl.controlSize = .small
        rangeControl.target = self
        rangeControl.action = #selector(rangeChanged)
        rangeControl.selectedSegment = 0
        axisStart.font = NSFont.systemFont(ofSize: 10.5)
        axisStart.textColor = .secondaryLabelColor
        axisStart.lineBreakMode = .byTruncatingTail
        axisEnd.font = NSFont.systemFont(ofSize: 10.5)
        axisEnd.textColor = .secondaryLabelColor
        axisEnd.alignment = .right

        distance.font = NSFont.systemFont(ofSize: 11)
        distance.textColor = .secondaryLabelColor
        distance.lineBreakMode = .byTruncatingTail
        distance.isHidden = true

        addSubview(ring)
        addSubview(badge)
        addSubview(distance)
        addSubview(place)
        addSubview(pill)
        addSubview(pillFrost, positioned: .below, relativeTo: pill)
        addSubview(trendTitle)
        addSubview(rangeControl)
        addSubview(chart)
        addSubview(axisStart)
        addSubview(axisEnd)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        ring.frame = NSRect(x: AppDelegate.leftInset, y: 10, width: 64, height: 64)
        let textX: CGFloat = AppDelegate.leftInset + 76
        let textW = max(120, AppDelegate.rightEdge - textX)
        // Two lines now: the station and the band. They are centred against the ring, so the block sits on the
        // ring's middle instead of hanging from the top of the card.
        let lineHeight: CGFloat = 17
        let lineGap: CGFloat = 2
        let blockTop = ring.frame.midY - (lineHeight * 2 + lineGap) / 2
        place.frame = NSRect(x: textX, y: blockTop, width: textW, height: lineHeight)
        // A long band name ("Unhealthy for sensitive groups") needs the whole line: the AQI number is
        // already in the ring, so it steps aside rather than being squeezed.
        let pillNatural = ceil(pill.intrinsicContentSize.width)
        let pillWidth = min(pillNatural, textW)
        // A text field draws its text about 2 pt inside its frame; the pill draws its capsule from the frame
        // edge, so it shifts by that much to sit on the same left edge as the station name.
        let textInset: CGFloat = 2
        let pillY = blockTop + lineHeight + lineGap
        pill.frame = NSRect(x: textX + textInset, y: pillY, width: max(30, pillWidth), height: lineHeight)
        pillFrost.frame = pill.frame
        // The arrow sits on the ring's shoulder, the way the app he pointed at puts it beside the number.
        badge.frame = NSRect(x: AppDelegate.leftInset + 50, y: 2, width: 22, height: 22)
        badge.needsLayout = true
        let pillEdge = textX + textInset + max(30, pillWidth) + 8
        distance.frame = NSRect(x: pillEdge, y: pillY + 1, width: max(0, textW - (pillEdge - textX)), height: 15)
        trendTitle.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: 87, width: 150, height: 14)
        rangeControl.frame = NSRect(x: AppDelegate.rightEdge - 84, y: 84, width: 84, height: 20)
        chart.frame = NSRect(x: AppDelegate.leftInset, y: 106,
                             width: max(60, AppDelegate.rightEdge - AppDelegate.leftInset), height: 68)
        axisStart.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: 178, width: 210, height: 13)
        axisEnd.frame = NSRect(x: AppDelegate.rightEdge - 90, y: 178, width: 90, height: 13)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBandColour()
        needsDisplay = true
    }

    /// The band as a small tinted pill, with the plain AQI number beside it in a quiet colour, so the
    /// header carries one accent instead of two competing bold lines.
    private func applyBandColour() {
        let pillDark = Band.isDark(effectiveAppearance)
        let colour = band.color(dark: pillDark)
        pill.text = band.label
        pill.colour = colour
        pillFrost.isHidden = true
        badge.colour = colour
        needsLayout = true
    }

    func configure(reading r: Reading, fallbackPlace: String, distanceKm: Double?, log: TrendLog, key: String,
                   range: TrendRange, threshold: Int, now: Date, onRange: @escaping (TrendRange) -> Void) {
        self.onRange = onRange
        band = r.band
        ring.aqi = r.aqi
        ring.band = r.band
        // One line: the station, then how far it is, in a quieter weight. The distance used to be a field of its
        // own beside the band, which split one fact across two places.
        let name = r.placeText.isEmpty ? fallbackPlace : r.placeText
        let km = Format.distanceShort(distanceKm)
        // The distance always survives: the name gives way first, by shrinking and then by losing characters, so a
        // long station name can never push "· 0.5 km" off the end of the line.
        let fieldWidth = AppDelegate.rightEdge - (AppDelegate.leftInset + 76)
        let roomForName = max(60, fieldWidth - HeaderView.room(for: km))
        let nameFont = HeaderView.fitPlace(name, room: roomForName)
        let shown = HeaderView.fitName(name, font: nameFont, room: roomForName)
        // The field is one line tall, so the paragraph style has to keep the name on one line: an attributed
        // string brings its own paragraph style, and without this the name would wrap instead of truncating.
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let line = NSMutableAttributedString(string: shown, attributes: [
            .font: nameFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        if let km = km {
            line.append(NSAttributedString(string: "  · " + km, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        place.attributedStringValue = line
        applyBandColour()
        badge.arrow = log.arrow(key)
        distance.stringValue = ""
        distance.isHidden = true
        update(log: log, key: key, range: range, threshold: threshold, now: now)
        needsLayout = true
    }

    /// The chart only ever shows the series for this one source: one provider, at one place or station.
    func update(log: TrendLog, key: String, range: TrendRange, threshold: Int, now: Date) {
        self.log = log
        self.key = key
        rangeControl.selectedSegment = range == .week ? 1 : 0
        trendTitle.stringValue = range == .week ? "Last 7 days" : "Last 24 hours"
        let samples = log.samples(key, in: range, now: now)
        chart.samples = samples
        chart.range = range
        chart.now = now
        chart.threshold = threshold
        // With one reading there is a point but no line yet, so the note has to say that rather than
        // claim nothing was logged while the axis says when logging started.
        if samples.isEmpty {
            chart.emptyNote = range == .week
                ? "Nothing logged yet. The week fills in as this Mac checks."
                : "Nothing logged yet. The day fills in as this Mac checks."
        } else {
            chart.emptyNote = "First reading logged. The line starts after the next check."
        }
        // The ends of the line say the span themselves: the clock time the log starts at on the left, "now" on the
        // right, and "24h ago" (or "7d ago") once the log covers the whole window. No sentence needed.
        if let first = log.startedAt(key), now.timeIntervalSince(first) < range.seconds * 0.85 {
            axisStart.stringValue = Format.clock(first)
        } else {
            axisStart.stringValue = range.axisStart
        }
        axisEnd.stringValue = "now"
    }

    /// The place name stays on one line. The country is already short, and if the whole name is still
    /// wider than the header the font steps down a little rather than cutting the name off.
    private static func fitPlace(_ text: String, room: CGFloat) -> NSFont {
        var size: CGFloat = 13.5
        while size > 10.5 {
            let f = NSFont.systemFont(ofSize: size, weight: .semibold)
            if (text as NSString).size(withAttributes: [.font: f]).width <= room { return f }
            size -= 0.5
        }
        return NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    }

    /// How much of the line the distance needs, so the name is fitted to what is left rather than to the whole width.
    /// The name cut to the room it has, ending in an ellipsis, so whatever follows it on the line is never the thing
    /// that gets cut. The font has already shrunk as far as it will go by the time this is called.
    private static func fitName(_ text: String, font: NSFont, room: CGFloat) -> String {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        guard (text as NSString).size(withAttributes: attrs).width > room else { return text }
        var cut = text
        while !cut.isEmpty {
            cut.removeLast()
            let candidate = cut.trimmingCharacters(in: .whitespacesAndNewlines) + "\u{2026}"
            if (candidate as NSString).size(withAttributes: attrs).width <= room { return candidate }
        }
        return "\u{2026}"
    }

    private static func room(for distance: String?) -> CGFloat {
        guard let distance = distance else { return 0 }
        return ceil((("  · " + distance) as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11)]).width) + 2
    }

    @objc private func rangeChanged() {
        let r: TrendRange = rangeControl.selectedSegment == 1 ? .week : .day
        onRange?(r)
    }
}

// MARK: - The band pill. Drawn rather than made from a label, because a label puts its text at the top of
// its frame and the pill then looked high in its capsule.

final class PillView: NSView {
    var text: String = "" { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var colour: NSColor = .systemYellow { didSet { needsDisplay = true } }
    /// The band as plain coloured words, left aligned, so it shares the left edge of the place name and the
    /// advice line. The capsule this used to draw made the word look indented against both of them.
    private var attrs: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: colour]
    }

    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: attrs)
        return NSSize(width: ceil(size.width), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4, bounds.height > 4 else { return }
        let s = text as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: 0, y: ((bounds.height - size.height) / 2).rounded()),
               withAttributes: attrs)
    }
}

// MARK: - One offer, by notification, when the rain line is switched off.

/// The app draws its own banner for the air rather than asking for notification permission, and that is still true.
/// This is the one exception: an offer to switch the pair over to the chance of rain has to reach him while the menu
/// is shut, and there is no other way to do that. Permission is asked for only when the first offer is due, so a Mac
/// that keeps the rain line on is never asked at all.
final class RainNotices: NSObject, UNUserNotificationCenterDelegate {
    private var offeredFor: String?

    func prepare() {
        let centre = UNUserNotificationCenter.current()
        centre.delegate = self
        centre.setNotificationCategories([
            UNNotificationCategory(identifier: "rain", actions: [
                UNNotificationAction(identifier: "showRain", title: "Show the chance of rain", options: [.foreground]),
            ], intentIdentifiers: [], options: []),
        ])
    }

    func offer(rainChance: Int, hourKey: String) {
        guard offeredFor != hourKey else { return }
        offeredFor = hourKey
        let centre = UNUserNotificationCenter.current()
        centre.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rain is likely this hour"
            content.body = "A \(rainChance)% chance of rain this hour. Show it instead of the humidity?"
            content.categoryIdentifier = "rain"
            content.sound = .default
            centre.add(UNNotificationRequest(identifier: "rain-offer", content: content, trigger: nil))
        }
    }

    /// Both the button and a click on the notification itself land here: either way he asked to see the rain line.
    func userNotificationCenter(_ centre: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                               withCompletionHandler completion: @escaping () -> Void) {
        DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.showRainInSettings() }
        completion()
    }

    /// Shown even while the app is in front, which it usually is in the menu bar.
    func userNotificationCenter(_ centre: UNUserNotificationCenter, willPresent notification: UNNotification,
                               withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .sound])
    }
}

// MARK: - The over-the-threshold banner. Its own small panel, top right, so it works without notification permission.

final class AlertBanner {
    private static var current: AlertBanner?
    private var panel: NSPanel?

    static func show(reading r: Reading, threshold: Int, kind: AlertKind, arrow: TrendArrow?,
                     onClick: @escaping () -> Void) {
        current?.dismiss()
        let banner = AlertBanner()
        current = banner
        banner.present(reading: r, kind: kind, arrow: arrow, onClick: onClick)
    }

    /// Two lines, the way the alert he liked reads: the level with its trend arrow, then the plain reading.
    /// No claim about how live it is, because a station reading can be an hour old.
    private func present(reading r: Reading, kind: AlertKind, arrow: TrendArrow?, onClick: @escaping () -> Void) {
        let size = NSSize(width: 380, height: 64)
        let radius: CGFloat = 16
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        let card = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        card.material = .popover
        card.blendingMode = .behindWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = radius
        card.layer?.masksToBounds = true
        // The material is drawn into the window's own surface, so a layer corner radius alone leaves the square
        // corners of the blur showing behind the rounded card. maskImage clips the material itself.
        card.maskImage = AlertBanner.roundedMask(size: size, radius: radius)

        let pad: CGFloat = 16
        let iconSide: CGFloat = 40
        let icon = NSImageView(frame: NSRect(x: pad, y: (size.height - iconSide) / 2,
                                            width: iconSide, height: iconSide))
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown

        let textX = pad + iconSide + 13
        let textWidth = size.width - textX - pad - 22
        let colour = r.band.color(dark: Band.isDark(NSApp.effectiveAppearance))

        // One size, one weight for the level; the arrow carries the direction in the band colour.
        let head = NSMutableAttributedString()
        if let arrow = arrow {
            head.append(NSAttributedString(string: arrow.glyph + "  ", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: colour]))
        }
        head.append(NSAttributedString(string: r.band.label, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor]))
        let headline = NSTextField(labelWithAttributedString: head)
        headline.lineBreakMode = .byTruncatingTail
        headline.frame = NSRect(x: textX, y: 33, width: textWidth, height: 16)

        let detail = NSTextField(labelWithString: AlertCopy.body(aqi: r.aqi))
        detail.font = NSFont.systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.frame = NSRect(x: textX, y: 15, width: textWidth, height: 15)

        card.addSubview(icon)
        card.addSubview(headline)
        card.addSubview(detail)

        let hit = NSButton(frame: NSRect(origin: .zero, size: size))
        hit.isBordered = false
        hit.title = ""
        hit.bezelStyle = .inline
        hit.focusRingType = .none
        hit.target = self
        hit.action = #selector(clicked)
        card.addSubview(hit)

        // The dismiss button sits above the card-wide click target, so it takes its own clicks. macOS
        // dismisses a notification with a bare glyph, so this is a plain cross in the tertiary colour.
        let close = NSButton(frame: NSRect(x: size.width - pad - 18, y: (size.height - 18) / 2,
                                           width: 18, height: 18))
        close.isBordered = false
        close.bezelStyle = .inline
        close.focusRingType = .none
        close.title = ""
        if let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss") {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            close.image = image.withSymbolConfiguration(config)
        } else {
            close.title = "\u{2715}"
            close.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        }
        close.contentTintColor = .tertiaryLabelColor
        close.target = self
        close.action = #selector(closeClicked)
        card.addSubview(close)

        self.onClick = onClick
        panel.contentView = card

        // Appear on the screen he is looking at, not whichever screen macOS calls main.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let screen = screen {
            let v = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: v.maxX - size.width - 14, y: v.maxY - size.height - 14))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.dismiss() }
    }

    /// A rounded-rect alpha mask for the card's material.
    private static func roundedMask(size: NSSize, radius: CGFloat) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: radius, yRadius: radius).fill()
        image.unlockFocus()
        return image
    }

    private var onClick: (() -> Void)?

    @objc private func clicked() {
        let action = onClick
        dismiss()
        action?()
    }

    /// Dismiss only: it does not open the menu, which is the point of a separate button.
    @objc private func closeClicked() {
        dismiss()
    }

    func dismiss() {
        guard let panel = panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            if AlertBanner.current === self { AlertBanner.current = nil }
        })
    }
}

// MARK: One background source's last check, so the menu can say what happened without pretending it is the one on screen.

struct SourceStatus {
    var lastAttempt: Date?
    var lastAnswerAt: Date?
    var lastAnswerOK = false
    var lastError: ProviderError?
    var inFlight = false
}

// MARK: The change list in the update alert

/// macOS cuts an alert's own text off once it is tall enough, which is where "What the app is and w" came from, and
/// an alert has nowhere to scroll. So the changes go in a scroll view of their own: a bullet, and the words beside
/// it wrapped to the width and hanging under themselves instead of running back to the margin.
enum UpdateNotes {
    static let width: CGFloat = 384
    static let height: CGFloat = 172

    static func scroll(_ changes: [String]) -> NSScrollView {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 0
        style.headIndent = 14
        style.tabStops = [NSTextTab(textAlignment: .left, location: 14)]
        style.paragraphSpacing = 7
        style.lineBreakMode = .byWordWrapping

        let text = NSMutableAttributedString()
        for (i, change) in changes.enumerated() {
            if i > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(NSAttributedString(string: "\u{2022}\t" + change, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ]))
        }

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.textStorage?.setAttributedString(text)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        return scroll
    }
}

// MARK: App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let locator = Locator()
    private let finder = PlaceFinder()
    private var settings: SettingsWindow?
    private var locationKind: LocationKind = .device
    private var placeUsed: Place?
    private var cachedReadings: [Provider: Reading] = [:]   // what each provider last gave, so a switch back costs no call
    private var cachedAt: [Provider: Date] = [:]
    private var pendingSwitch: Provider?                    // a switch waiting on that provider's first answer
    private weak var sourceControl: NSSegmentedControl?
    private var lastAnswerAt: Date?     // when the provider last answered a request (any answer)
    private var lastAnswerOK = false
    private let defaults = UserDefaults.standard
    fileprivate let rainNotices = RainNotices()

    private var reading: Reading?
    private var lastError: ProviderError?
    private var lastAttempt: Date?
    private var inFlight = false
    private var requestStartedAt: Date?     // so a request that never comes back cannot block every later check
    private var weather: Weather?           // Open-Meteo's current conditions, when the option is on
    private var weatherError: String?
    private var weatherInFlight = false
    private var weatherAttempt: Date?
    private var weatherStartedAt: Date?
    private weak var refreshRowButton: NSButton?
    private weak var errorField: NSTextField?
    private var menuOpen = false
    private weak var hoveredRow: MenuRowView?
    private var keyMonitor: Any?
    private var availableUpdate: UpdateRelease?
    private(set) var updateCheckInFlight = false
    private var lastUpdateCheck: Date?
    private var timer: Timer?
    private var updateTimer: Timer?
    private var generation = 0          // bumps when the provider changes, so a late answer from the old one is ignored
    private var trend = TrendLog()      // this Mac's own log of readings: the only source for the chart
    private var lastTrendSave = Date.distantPast
    private weak var headerView: HeaderView?
    private var wasAboveThreshold: Bool?
    private var wasBelowLow: Bool?
    private var lastAlertAt: Date?
    private var legacySamples: [TrendSample] = []     // samples from the old flat log, filed under the first source read
    private var lastCoords: (lat: Double, lon: Double)?
    private var otherStatus: [Provider: SourceStatus] = [:]   // the source that is not on screen, checked in the background

    func applicationDidFinishLaunching(_ notification: Notification) {
        rainNotices.prepare()
        installEditMenu()
        defaults.removeObject(forKey: "usage")   // remove the call counter saved by an old build
        if let url = AppDelegate.logFile, let data = try? Data(contentsOf: url) {
            let loaded = TrendCoding.decode(data)
            trend = loaded.log
            legacySamples = loaded.legacy
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
        refresh(force: true)
        refreshOthers(force: false)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        // One quiet check shortly after launch, then once a day.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkForUpdates() }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            self?.checkForUpdates()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        // A backstop for the two window keys, for the times when no menu is doing the matching: ⌘W closes the
        // window that has the focus and ⌘Q quits, whether or not a menu is open.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            if key == "w" { self.closeWindowOrMenu(); return nil }
            if key == "q" { NSApp.terminate(nil); return nil }
            return event
        }
        if KeyStore.get(provider) == nil { openSettings() }
        // A few seconds after the first air check, so the reading has already worked out where this Mac is.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.refreshWeather(force: false) }
        repairLoginItemIfMoved()
        renameBundleIfNeeded()
    }

    /// macOS owns the login item registration, and it is tied to where the app lives. An update that renames or
    /// moves the app would quietly drop it, so if he had it on and the app has moved since, ask for it again once.
    func repairLoginItemIfMoved() {
        guard #available(macOS 13.0, *) else { return }
        let here = Bundle.main.bundlePath
        let st = SMAppService.mainApp.status
        if st == .enabled || st == .requiresApproval {
            // Note what macOS has agreed to, so a rename or a move can be put back later.
            UserDefaults.standard.set(true, forKey: "loginWanted")
            UserDefaults.standard.set(here, forKey: "loginPath")
            UserDefaults.standard.removeObject(forKey: "loginRepairFailed")
            return
        }
        let wanted = UserDefaults.standard.bool(forKey: "loginWanted")
        let recorded = UserDefaults.standard.string(forKey: "loginPath") ?? ""
        let lost = (st == .notRegistered || st == .notFound)
        guard wanted, !recorded.isEmpty, recorded != here, lost else { return }
        // Nowhere macOS will accept a login item from. The General pane explains that; asking here would only fail.
        guard loginBlocker() == nil else { return }
        try? setLoginItem(true)
        let after = SMAppService.mainApp.status
        if after == .enabled || after == .requiresApproval {
            UserDefaults.standard.set(here, forKey: "loginPath")
            UserDefaults.standard.removeObject(forKey: "loginRepairFailed")
        } else {
            // Left for the General pane to explain, rather than failing here in silence.
            UserDefaults.standard.set(true, forKey: "loginRepairFailed")
        }
    }

    /// macOS keys a login item to the app's code identity as well as its bundle id, and an ad-hoc signature's
    /// identity is a hash of that exact build. So an update that replaces the app, or a version that renamed it,
    /// leaves a record behind that the new copy does not match, and the next ask is refused with "Operation not
    /// permitted". Withdrawing whatever macOS still holds and asking once more is usually enough to clear it.
    func setLoginItem(_ on: Bool) throws {
        guard #available(macOS 13.0, *) else { return }
        if !on {
            try SMAppService.mainApp.unregister()
            return
        }
        do {
            try SMAppService.mainApp.register()
        } catch {
            try? SMAppService.mainApp.unregister()
            try SMAppService.mainApp.register()
        }
    }

    /// The two places macOS will not start an app at login from, and its own error names neither: a temporary copy
    /// it made because the app was opened from the download, and a disk image. Both are worth a sentence first.
    func loginBlocker() -> String? {
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") {
            return "macOS is running Halo AQI from a temporary copy, because it was opened from the download. "
                + "Drag Halo AQI to Applications, open it from there, and tick this box again."
        }
        let url = URL(fileURLWithPath: path)
        if (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            return "Halo AQI is running from a disk image. Drag it to Applications, open it from there, and tick this box again."
        }
        return nil
    }

    /// The error macOS gives here is "Operation not permitted", which names nothing and suggests nothing. A refused
    /// login item is nearly always a record left by an older copy, so say that, and where to clear it.
    func loginErrorText(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EPERM) {
            return "macOS refused, because an entry for an older copy of Halo AQI is still there. "
                + "Open System Settings > General > Login Items, remove Halo AQI there, then tick this box again."
        }
        return "Couldn't change it: \(ns.localizedDescription)"
    }

    /// Until 1.3.4 the app was HaloAQIMenu.app. An update installs into the folder the old app was running from, so
    /// a copy updated in place keeps the old name on disk even though it now calls itself Halo AQI. One quiet move
    /// fixes the name in Finder, then it reopens. It is tried once; if the move cannot be made the app simply stays
    /// where it is and nothing else changes.
    private func renameBundleIfNeeded() {
        let target = Bundle.main.bundlePath
        guard (target as NSString).lastPathComponent == "HaloAQIMenu.app" else { return }
        guard !UserDefaults.standard.bool(forKey: "bundleRenameTried") else { return }
        let folder = (target as NSString).deletingLastPathComponent
        let wanted = (folder as NSString).appendingPathComponent("Halo AQI.app")
        guard !FileManager.default.fileExists(atPath: wanted),
              FileManager.default.isWritableFile(atPath: folder) else { return }
        let script = updateCacheDir().appendingPathComponent("rename.sh")
        let text = """
        #!/bin/sh
        sleep 2
        if mv "\(target)" "\(wanted)"; then
          xattr -dr com.apple.quarantine "\(wanted)" 2>/dev/null
          open "\(wanted)"
        else
          open "\(target)"
        fi
        """
        guard (try? text.write(to: script, atomically: true, encoding: .utf8)) != nil else { return }
        UserDefaults.standard.set(true, forKey: "bundleRenameTried")
        _ = runTool("/bin/chmod", ["755", script.path])
        _ = runTool("/bin/sh", [script.path], wait: false)
        NSApp.terminate(nil)
    }

    // An accessory app has no main menu, so Cmd+V would not paste into the key field. This adds a minimal Edit menu.
    /// The app's main menu. It is never seen: a menu bar agent has no menu bar of its own. It exists because
    /// ⌘Q, ⌘W and ⌘, are menu items, not window behaviour, so without them nothing happened when the Settings
    /// window was focused and he pressed ⌘W to close it or ⌘Q to quit.
    private func installEditMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Halo AQI",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Halo AQI", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Halo AQI", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let file = NSMenu(title: "File")
        // Sent up the responder chain, so it closes whichever window is key: the Settings window.
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        file.addItem(settingsItem)
        fileItem.submenu = file

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        NSApp.mainMenu = main
    }

    @objc private func didWake() {
        // The Mac may have slept through a request, and the reading is older than the clock says. Ask now.
        inFlight = false
        requestStartedAt = nil
        lastAttempt = nil
        refresh(force: true)
        refreshOthers(force: true)
        refreshWeather(force: true)
    }

    private func tick() {
        if !menuOpen { rebuildMenu() }
        // While the last attempt failed, try every minute instead of every half hour. That is how the app finds its
        // own way back when the connection returns or the Mac comes out of sleep, without him clicking anything.
        refresh(force: lastError != nil)
        refreshOthers(force: false)  // the other provider, if it has a key, on the same cycle
        refreshWeather(force: lastError != nil)
    }

    // MARK: settings the Settings window reads and writes

    var provider: Provider {
        get { Provider.resolve(stored: defaults.string(forKey: "provider")) }
        set { defaults.set(newValue.rawValue, forKey: "provider") }
    }

    var mode: LocationMode {
        get {
            LocationMode.resolve(stored: defaults.string(forKey: "locationMode"),
                                 legacyUseLocation: defaults.object(forKey: "useLocation") as? Bool,
                                 hasPlace: savedPlace != nil)
        }
        set { defaults.set(newValue.rawValue, forKey: "locationMode") }
    }

    var style: DisplayStyle {
        get { DisplayStyle(rawValue: defaults.string(forKey: "displayStyle") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "displayStyle"); rebuildMenu() }
    }

    /// Whether the card and the menu bar show the weather as well as the air. On by default: it is the reason the
    /// option exists, and the switch is one click away in Settings for anyone who would rather not.
    var showWeather: Bool {
        get { (defaults.object(forKey: "showWeather") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "showWeather"); rebuildMenu(); setBarTitle(Date()) }
    }

    /// Which temperature leads: the feels-like, which is what the card has always shown, or the actual. One
    /// switch for both surfaces, so the card and the bar can never disagree about which number is the big one.
    var showFeelsLikeAsMain: Bool {
        get { (defaults.object(forKey: "showFeelsLikeAsMain") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "showFeelsLikeAsMain"); rebuildMenu(); setBarTitle(Date()) }
    }

    /// Whether the chance of rain takes the pair's second line over from the humidity. On by default: it is the
    /// number he asked for. Off, the humidity stays and the app offers the rain line once when the hour looks wet.
    var rainInstead: Bool {
        get { (defaults.object(forKey: "rainInstead") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "rainInstead"); rebuildMenu(); setBarTitle(Date()) }
    }

    /// Which side of the item the weather sits on. A status item cannot be rearranged by dragging, so this is the
    /// choice that stands in for it.
    var barOrder: BarOrder {
        get { BarOrder(rawValue: defaults.string(forKey: "barOrder") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "barOrder"); setBarTitle(Date()) }
    }

    /// The menu bar's ink. The card is never affected: it always keeps the band's colour.
    var barInk: BarInk {
        get { BarInk(rawValue: defaults.string(forKey: "barInk") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "barInk"); setBarTitle(Date()) }
    }

    var savedPlace: Place? {
        get { Place.from(defaults.dictionary(forKey: "savedPlace")) }
        set {
            if let p = newValue { defaults.set(p.asDictionary, forKey: "savedPlace") }
            else { defaults.removeObject(forKey: "savedPlace") }
        }
    }

    // MARK: 1.3 settings: chart range and the over-the-threshold alert

    var trendRange: TrendRange {
        get { TrendRange(rawValue: defaults.string(forKey: "trendRange") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "trendRange") }
    }

    var alertThreshold: Int {
        get { min(300, max(10, (defaults.object(forKey: "alertThreshold") as? Int) ?? 100)) }
        set { defaults.set(min(300, max(10, newValue)), forKey: "alertThreshold") }
    }

    var alertsOn: Bool {
        get { (defaults.object(forKey: "alertsOn") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "alertsOn") }
    }

    /// The second, lower alert: a banner when the air gets clean again. Off unless he turns it on,
    /// so nobody is surprised by a banner on a good day.
    var alertLowOn: Bool {
        get { (defaults.object(forKey: "alertLowOn") as? Bool) ?? false }
        set { defaults.set(newValue, forKey: "alertLowOn") }
    }

    var alertLow: Int {
        get { min(300, max(0, (defaults.object(forKey: "alertLow") as? Int) ?? 50)) }
        set { defaults.set(min(300, max(0, newValue)), forKey: "alertLow") }
    }

    func hasKey(_ p: Provider) -> Bool { KeyStore.get(p) != nil }

    func saveKey(_ p: Provider, _ value: String) {
        let k = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        KeyStore.set(p, k)
        if p == provider { restart() }
    }

    func removeKey(_ p: Provider) {
        KeyStore.delete(p)
        if p == provider {
            reading = nil
            lastError = .noKey
            rebuildMenu()
        }
    }

    /// Switching source, from the menu's AQI source row or from Settings. The menu is never emptied on the
    /// way: a reading that provider already gave is shown at once, and if it has none yet the current
    /// content stays put and the switch happens when the answer arrives. That keeps the menu its own size
    /// while it is open, which is what went wrong in build 13.
    func chooseProvider(_ p: Provider) {
        guard p != provider, hasKey(p) else { return }
        if cachedReadings[p] != nil {
            applyCached(p)
        } else {
            pendingSwitch = p
            probeForSwitch(p)
        }
    }

    /// Puts a cached reading on screen and lets the normal 30-minute cycle bring it up to date if it is old.
    private func applyCached(_ p: Provider) {
        guard let r = cachedReadings[p] else { return }
        provider = p
        wasAboveThreshold = nil      // the new source starts its own alert state
        generation += 1          // a late answer for the provider just left is now ignored
        reading = r
        lastError = nil
        inFlight = false
        lastAttempt = cachedAt[p]
        rebuildMenu()
        refresh(force: false)    // fetches only if that reading is older than the cycle
    }

    /// One request for a provider that is not on screen, when the switch is tapped and nothing is cached for
    /// it. It touches nothing displayed, so the menu keeps its content until there is something to swap in.
    private func probeForSwitch(_ p: Provider) {
        guard let key = KeyStore.get(p) else { pendingSwitch = nil; return }
        var spot: (lat: Double, lon: Double)?
        if let c = lastCoords {
            spot = c
        } else if let place = savedPlace {
            spot = (lat: place.lat, lon: place.lon)
        }
        let url: URL? = p == .iqair ? IQAirRequest.nearestCityURL(key: key, lat: spot?.lat, lon: spot?.lon)
                                    : WAQIRequest.feedURL(token: key, lat: spot?.lat, lon: spot?.lon)
        guard let url = url else { pendingSwitch = nil; return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let data = data, let r = try? (p == .iqair ? IQAirParser.parse(data) : WAQIParser.parse(data)) {
                    self.cachedReadings[p] = r
                    self.cachedAt[p] = Date()
                    self.trend.add(r.aqi, at: r.observedAt ?? Date(), key: AppDelegate.key(for: r))
                    self.saveTrend()
                    if self.pendingSwitch == p {
                        self.pendingSwitch = nil
                        self.applyCached(p)
                    }
                } else {
                    // Nothing to switch to: say so where the menu already reports a failed background
                    // check, and leave the source where it was rather than emptying the menu.
                    if self.pendingSwitch == p { self.pendingSwitch = nil }
                    var st = self.otherStatus[p] ?? SourceStatus()
                    st.inFlight = false
                    st.lastAnswerAt = Date()
                    st.lastAnswerOK = false
                    st.lastError = error.map { ProviderError.other("Network problem: \($0.localizedDescription)") }
                        ?? ProviderError.other("No usable answer from \(p.name).")
                    self.otherStatus[p] = st
                    self.rebuildMenu()
                }
            }
        }.resume()
    }

    func useSavedPlace() {
        restart(keepReading: true)
    }

    func useDeviceLocation() {
        mode = .device
        restart(keepReading: true)
    }

    /// Starts over with the current settings. A provider change drops the old reading so it is never shown under the wrong name.
    private func restart(keepReading: Bool = false) {
        generation += 1
        if !keepReading { reading = nil; placeUsed = nil }
        cachedReadings.removeAll()   // a place, a key or a mode changed: nothing cached belongs to it any more
        cachedAt.removeAll()
        lastError = nil
        lastAttempt = nil
        inFlight = false
        refresh(force: true)
        rebuildMenu()
    }

    // MARK: fetching

    private func refresh(force: Bool) {
        let p = provider
        guard let key = KeyStore.get(p) else {
            lastError = .noKey
            rebuildMenu()
            return
        }
        if inFlight {
            // A request that never came back, because the Mac slept in the middle of it, would otherwise block
            // every later check for good: the row would sit on "Refreshing..." until the app was restarted.
            if let started = requestStartedAt, Date().timeIntervalSince(started) > 60 {
                inFlight = false
            } else {
                return
            }
        }
        let now = Date()
        if let last = lastAttempt, now.timeIntervalSince(last) < (force ? 20 : 30 * 60) { return }
        lastAttempt = now
        inFlight = true
        requestStartedAt = now
        let gen = generation
        if mode == .device {
            locator.request { [weak self] coord in
                guard let self = self, self.generation == gen else { return }
                if let c = coord {
                    self.fetch(p, key: key, lat: c.latitude, lon: c.longitude, place: nil, kind: .device)
                } else if let place = self.savedPlace {
                    self.fetch(p, key: key, lat: place.lat, lon: place.lon, place: place, kind: .deviceFailedUsedPlace)
                } else {
                    self.fetch(p, key: key, lat: nil, lon: nil, place: nil, kind: .internetAddress)
                }
            }
        } else if let place = savedPlace {
            fetch(p, key: key, lat: place.lat, lon: place.lon, place: place, kind: .typedPlace)
        } else {
            // Not reachable through Settings (manual is only saved with a place). Never fall back to IP here.
            inFlight = false
            lastError = .other("Choose a city or area in Settings, or switch to this Mac's location.")
            rebuildMenu()
        }
    }

    private func fetch(_ p: Provider, key: String, lat: Double?, lon: Double?, place: Place?, kind: LocationKind) {
        locationKind = kind
        placeUsed = place
        if let lat = lat, let lon = lon { lastCoords = (lat: lat, lon: lon) }
        let gen = generation
        let url: URL? = p == .iqair ? IQAirRequest.nearestCityURL(key: key, lat: lat, lon: lon)
                                    : WAQIRequest.feedURL(token: key, lat: lat, lon: lon)
        guard let url = url else {
            inFlight = false
            lastError = .other("Could not build the \(p.name) request.")
            rebuildMenu()
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self, self.generation == gen else { return }
                self.inFlight = false
                self.lastAnswerAt = Date()
                self.lastAnswerOK = false
                if let error = error {
                    self.lastError = .other(Format.networkText(error, provider: p))
                } else if let data = data {
                    do {
                        self.reading = try (p == .iqair ? IQAirParser.parse(data) : WAQIParser.parse(data))
                        self.lastAnswerOK = true
                        self.lastError = nil
                        if let r = self.reading {
                            self.cachedReadings[p] = r
                            self.cachedAt[p] = Date()
                            self.record(r)
                            self.checkAlert(r)
                        }
                    } catch let e as ProviderError {
                        self.lastError = e
                    } catch {
                        self.lastError = .other(error.localizedDescription)
                    }
                }
                self.refreshMenu()
                self.finishRefreshFeedback(ok: self.lastAnswerOK)
            }
        }.resume()
    }

    // MARK: weather, from Open-Meteo (no key, CC BY 4.0, so the card carries a link to them)

    /// One request on the same 30-minute cycle as the air check, at whichever point the reading already uses.
    /// Weather failing never touches the reading: it sets its own line and the card carries on.
    private func refreshWeather(force: Bool) {
        guard showWeather else { return }
        if weatherInFlight {
            if let started = weatherStartedAt, Date().timeIntervalSince(started) > 60 {
                weatherInFlight = false
            } else {
                return
            }
        }
        let now = Date()
        if let last = weatherAttempt, now.timeIntervalSince(last) < (force ? 20 : 30 * 60) { return }
        weatherAttempt = now
        weatherWithCoordinates { [weak self] lat, lon in
            guard let self = self else { return }
            // Fahrenheit where the Mac is set to US units. measurementSystem is macOS 13, which is the app's floor.
            let fahrenheit = Locale.current.measurementSystem == .us
            guard let url = WeatherRequest.url(lat: lat, lon: lon, fahrenheit: fahrenheit) else { return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            self.weatherInFlight = true
            self.weatherStartedAt = Date()
            URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.weatherInFlight = false
                    if let error = error {
                        self.weatherError = Format.networkText(error, name: "Open-Meteo")
                    } else if let data = data, let w = WeatherParser.parse(data, fahrenheit: fahrenheit) {
                        self.weather = w
                        self.weatherError = nil
                        // With the rain line switched off, a wet hour is worth one offer: the notification is
                        // the only way to say it while the menu is shut.
                        if !self.rainInstead, let chance = w.rainChance, chance >= Weather.rainThreshold {
                            let hour = w.observedAt.map { String(Int($0.timeIntervalSince1970 / 3600)) } ?? "now"
                            self.rainNotices.offer(rainChance: chance, hourKey: hour)
                        }
                    } else {
                        self.weatherError = "Open-Meteo's answer didn't make sense."
                    }
                    self.refreshMenu()
                }
            }.resume()
        }
    }

    /// The same point the air reading uses: the Mac's own location, or the typed place.
    private func weatherWithCoordinates(_ done: @escaping (Double, Double) -> Void) {
        if let c = lastCoords { done(c.lat, c.lon); return }
        if let place = savedPlace { done(place.lat, place.lon); return }
        locator.request { coord in
            if let c = coord { done(c.latitude, c.longitude) }
        }
    }

    // MARK: menu (readings only; every setting lives in the Settings window)

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        rebuildMenu()
        refresh(force: false)
        refreshOthers(force: false)
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        hoveredRow?.setHovered(false)
        hoveredRow = nil
    }

    /// The menu tracks the pointer itself, and a view inside a menu item never sees the mouse, so the rows'
    /// highlight is driven from here instead.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        let row = item?.view as? MenuRowView
        if row !== hoveredRow {
            hoveredRow?.setHovered(false)
            hoveredRow = row
        }
        row?.setHovered(true)
    }

    /// Width the menu text is allowed to take before it wraps. One long provider or place string must not stretch the menu.
    private static let infoWidth: CGFloat = 344

    // MARK: rows. One left margin for everything, labels in a fixed column, values on one line.

    fileprivate static let leftInset: CGFloat = 16
    private static let contentWidth: CGFloat = 344
    private static let labelWidth: CGFloat = 96
    private static let columnGap: CGFloat = 10
    /// Where every drawn right edge ends. The menu's own shortcut column ends here too, so a drawn control,
    /// the chart and a native ⌘R all finish on one edge instead of three slightly different ones.
    fileprivate static let rightEdge: CGFloat = leftInset + contentWidth + 4
    /// A text field draws its text about 2 pt inside its frame, while a drawn shape starts at the frame
    /// edge, so text frames shift left by this much and their words land where a native title's do.
    fileprivate static let textInset: CGFloat = 2

    /// The menu bar's own typeface at the size the app draws it. The AQI words and the weather degrees share it, so
    /// the two can never drift apart, and the icon beside the degrees is sized from the same number.
    fileprivate static let barFont = NSFont.menuBarFont(ofSize: 13)

    /// A label/value row. With an empty label it is a full-width line (a sentence, a note, a footer line).
    private func row(_ label: String, _ value: String, quiet: Bool = false) -> NSMenuItem {
        let labelFont = NSFont.systemFont(ofSize: 11)
        let valueFont = NSFont.systemFont(ofSize: 13)
        let valueX = label.isEmpty ? AppDelegate.leftInset : AppDelegate.leftInset + AppDelegate.labelWidth + AppDelegate.columnGap
        let valueWidth = AppDelegate.rightEdge - valueX
        let attrs: [NSAttributedString.Key: Any] = [.font: valueFont]
        // The label's cell has a couple of points of inset each side, so a string that measures as fitting
        // can still wrap in the label and lose its last line. Measure a little narrower than the frame.
        let box = (value as NSString).boundingRect(with: NSSize(width: valueWidth - 4, height: 2000),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        let valueHeight = max(15, ceil(box.height) + 1)
        let height = valueHeight + 8
        let view = NSView(frame: NSRect(x: 0, y: 0, width: AppDelegate.leftInset + AppDelegate.contentWidth + 12, height: height))

        if !label.isEmpty {
            let l = NSTextField(labelWithString: label)
            l.font = labelFont
            l.textColor = NSColor.secondaryLabelColor
            l.lineBreakMode = .byTruncatingTail
            l.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: height - 3 - 15,
                             width: AppDelegate.labelWidth, height: 15)
            view.addSubview(l)
        }

        let v = NSTextField(wrappingLabelWithString: value)
        v.font = valueFont
        v.textColor = quiet ? NSColor.labelColor.withAlphaComponent(0.62) : .labelColor
        v.frame = NSRect(x: valueX - AppDelegate.textInset, y: height - 3 - valueHeight,
                         width: valueWidth, height: valueHeight)
        view.addSubview(v)

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = false
        return item
    }

    /// One action row. `symbol` is an SF Symbol name: the icon sits in the menu's image column, which is
    /// what Apple asks for in menus and what makes the actions scannable. It is skipped if the symbol is
    /// missing, so a name that changes between macOS versions costs nothing.
    private func action(_ menu: NSMenu, _ title: String, _ sel: Selector, key: String = "",
                        symbol: String? = nil, target: AnyObject? = nil) {
        // The shortcut is not printed in the row any more: it is carried by the hidden twin below and named
        // in the row's tooltip, so the row is words only.
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = target ?? self
        if let symbol, let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            let image = base.withSymbolConfiguration(config) ?? base
            image.isTemplate = true
            if image.size.width < 1 || image.size.height < 1 { image.size = NSSize(width: 14, height: 14) }
            item.image = image
        }
        if !key.isEmpty { item.toolTip = "\(title)   \(shortcutLabel(key))" }
        menu.addItem(item)
    }

    /// A row that runs its action and leaves the menu open. A plain menu item closes the menu on mouse-up,
    /// which is what shut the menu when he pressed Refresh now: the refresh then redrew a menu he could no
    /// longer see. This row is a control inside the item's view, the same shape as the alert row, so the menu
    /// stays until he clicks outside it and the refresh redraws it in place.
    private func actionInPlace(_ menu: NSMenu, _ title: String, _ sel: Selector, key: String = "") {
        let height: CGFloat = 24
        let view = MenuRowView(frame: NSRect(x: 0, y: 0,
                                            width: AppDelegate.leftInset + AppDelegate.contentWidth + 12,
                                            height: height))
        let button = NSButton(frame: NSRect(x: AppDelegate.leftInset, y: 2,
                                           width: AppDelegate.rightEdge - AppDelegate.leftInset, height: 20))
        button.isBordered = false
        button.bezelStyle = .inline
        button.focusRingType = .none
        button.alignment = .left
        button.cell?.lineBreakMode = .byTruncatingTail
        func paint(_ over: Bool) {
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.menuFont(ofSize: 0),
                             .foregroundColor: over ? NSColor.selectedMenuItemTextColor : NSColor.labelColor])
        }
        paint(false)
        view.onHover = paint
        button.target = self
        button.action = sel
        if sel == #selector(refreshNow) { refreshRowButton = button }
        if !key.isEmpty { button.toolTip = "\(title)   \(shortcutLabel(key))" }
        view.addSubview(button)

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = true      // enabled so the control inside it receives the click
        item.target = nil
        item.action = nil
        menu.addItem(item)

        // The shortcut itself is a hidden item added once at the end of the menu.
    }

    /// "⌘R" for "r" and "⌘," for ",", the way the menu used to print them.
    private func shortcutLabel(_ key: String) -> String {
        key == "," ? "⌘," : "⌘" + key.uppercased()
    }

    func rebuildMenu() {
        guard let menu = statusItem?.menu else { return }
        menu.removeAllItems()
        let now = Date()
        let p = provider
        setBarTitle(now)

        headerView = nil
        if let r = reading, r.provider == p {
            let head = HeaderView(width: HeaderView.viewWidth)
            head.configure(reading: r, fallbackPlace: "Nearest \(p.name) \(p.unitWord)",
                           distanceKm: stationDistance(to: r),
                           log: trend, key: AppDelegate.key(for: r),
                           range: trendRange, threshold: alertThreshold, now: now,
                           onRange: { [weak self] range in self?.setTrendRange(range) })
            head.frame = NSRect(x: 0, y: 0, width: HeaderView.viewWidth, height: HeaderView.viewHeight)
            head.layoutSubtreeIfNeeded()
            let item = NSMenuItem()
            item.view = head
            item.isEnabled = false
            menu.addItem(item)
            headerView = head
        }

        if let r = reading, r.provider == p {
            menu.addItem(timeLineRow(p, r, now))
            if r.freshness(now: now) == .stale {
                menu.addItem(row("", "This reading is old. \(p.name) hasn't updated, or the Mac is offline."))
            }
        }
        if let e = lastError { menu.addItem(errorRowItem("⚠︎ " + e.message(p))) }
        if let r = reading, r.provider == p {
            if let item = pollutantItem(r) { menu.addItem(item) }
        } else if lastError == nil {
            menu.addItem(row("", inFlight ? "Loading…" : "No reading yet", quiet: true))
        }
        if showWeather {
            if let w = weather { menu.addItem(weatherItem(w)) }
            if let e = weatherError { menu.addItem(row("", "⚠︎ " + e, quiet: true)) }
        }
        menu.addItem(sourceRow())
        let missingKeys = Provider.allCases.filter { !hasKey($0) }
        if !missingKeys.isEmpty {
            let names = missingKeys.map { $0.name }.joined(separator: " or ")
            let text = missingKeys.count == 1
                ? "No key saved for \(names), so that side of the switch is greyed. Add one in Settings."
                : "No key saved yet. Add one for \(names) in Settings."
            menu.addItem(row("", text, quiet: true))
        }
        if let r = reading, r.provider == p {
            // The header already names the city or station, so the row says only how the point was picked.
            menu.addItem(row("Location", locationKind.label(place: placeUsed?.name)))
            // The header already shows the distance, so this row only appears when the source is far enough
            // that the reading isn't really about his area.
            if let place = placeUsed, let km = place.distanceKm(to: r), km >= 25 {
                menu.addItem(row("Distance", Format.distanceNote(km: km, provider: p)))
            }
            if p == .waqi {
                let agencies = Agency.plainList(r.attributions)
                if !agencies.isEmpty { menu.addItem(row("Station", agencies.joined(separator: "; "))) }
            }
        }

        menu.addItem(.separator())
        if let update = availableUpdate {
            actionInPlace(menu, "Update to \(update.version)…", #selector(downloadUpdate))
        }
        actionInPlace(menu, refreshFeedback ?? "Refresh now", #selector(refreshNow))
        menu.addItem(alertRowItem())
        action(menu, "Settings…", #selector(openSettings), key: ",", symbol: "gearshape")
        menu.addItem(.separator())
        if lastAnswerAt != nil {
            menu.addItem(row("", lastAnswerOK ? "Checks every 30 min" : "Checks every 30 min · the last one failed",
                             quiet: true))
        }
        if let line = backgroundLine(now) { menu.addItem(row("", line, quiet: true)) }
        action(menu, "Quit", #selector(NSApplication.terminate(_:)), key: "q", symbol: "power", target: NSApp)

        // The rows print no shortcuts, so each one needs an item of its own in the menu to answer its key.
        hiddenShortcut(menu, "Refresh now", #selector(refreshNow), "r", target: self)
        hiddenShortcut(menu, "Settings…", #selector(openSettings), ",", target: self)
        hiddenShortcut(menu, "Close", #selector(closeWindowOrMenu), "w", target: self)
        hiddenShortcut(menu, "Quit Halo AQI", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
    }

    private static func isWAQIPage(_ s: String) -> Bool {
        guard let u = URL(string: s), u.scheme == "https", let h = u.host else { return false }
        return h == "aqicn.org" || h.hasSuffix(".aqicn.org")
    }

    /// Open the site behind the reading. WAQI sends the station page, so that opens exactly; IQAir's API
    /// sends no page for a city, so that one opens iqair.com rather than an address this app would guess.
    @objc private func openSourceSite() {
        statusItem?.menu?.cancelTracking()
        var target: URL?
        if let s = reading?.sourceURL, Self.isWAQIPage(s) { target = URL(string: s) }
        if target == nil {
            target = URL(string: (reading?.provider ?? provider) == .waqi ? "https://waqi.info/" : "https://www.iqair.com/")
        }
        if let u = target { NSWorkspace.shared.open(u) }
    }

    /// ⌘W closes the Settings window, or the open menu if that is what has the pointer. Those keys are menu
    /// items, so without one in the menu itself nothing happened while the dropdown was open.
    @objc private func closeWindowOrMenu() {
        if menuOpen {
            statusItem?.menu?.cancelTracking()
            return
        }
        NSApp.keyWindow?.performClose(nil)
    }

    /// A shortcut with no row of its own: hidden, but still allowed to answer its key equivalent. This is what
    /// makes ⌘R, ⌘,, ⌘W and ⌘Q fire while the menu is open, where the row prints nothing.
    private func hiddenShortcut(_ menu: NSMenu, _ title: String, _ sel: Selector, _ key: String, target: AnyObject) {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        item.target = target
        item.allowsKeyEquivalentWhenHidden = true
        item.isHidden = true
        menu.addItem(item)
    }

    @objc private func refreshNow() {
        guard !inFlight else { return }
        refreshFeedback = "Refreshing…"
        refreshMenu()
        refresh(force: true)
        refreshWeather(force: true)
        // A refresh that returns early (it refuses a second check within 20 seconds) still has to clear the row.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self = self, self.refreshFeedback == "Refreshing…" else { return }
            self.refreshFeedback = nil
            self.rebuildMenu()
        }
    }

    /// Ends the Refresh now row's own answer once the request lands, then puts the row's name back.
    private func finishRefreshFeedback(ok: Bool) {
        guard refreshFeedback == "Refreshing…" else { return }
        refreshFeedback = ok ? "Updated" : "Couldn't refresh"
        refreshMenu()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.refreshFeedback != "Refreshing…" else { return }
            self.refreshFeedback = nil
            self.refreshMenu()
        }
    }

    /// Rows change in two places: a fetch landing, and the refresh row answering. While the menu is open the rows
    /// are updated where they stand, because emptying and refilling a menu mid-track leaves the old row views behind
    /// in the menu's window. That is what drew a clipped copy of the error line at the bottom of the card.
    private func refreshMenu() {
        if menuOpen {
            updateMenuInPlace()
        } else {
            rebuildMenu()
        }
    }

    private func updateMenuInPlace() {
        if let head = headerView, let r = reading, r.provider == provider {
            head.update(log: trend, key: AppDelegate.key(for: r), range: trendRange,
                        threshold: alertThreshold, now: Date())
        }
        if let button = refreshRowButton {
            button.attributedTitle = NSAttributedString(
                string: refreshFeedback ?? "Refresh now",
                attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
        }
        if let field = errorField {
            field.stringValue = lastError.map { "⚠︎ " + $0.message(provider) } ?? ""
        }
    }

    // MARK: - updates, straight from GitHub releases

    /// What the Refresh now row says instead of its own name. The row keeps the menu open, so it has to answer
    /// the click itself: "Refreshing…" while the request is out, then "Updated" once the answer is in.
    private var refreshFeedback: String?

    /// Where published versions live. Every release carries a DMG, so an update is one download.
    static let repoSlug = "KelixAU/HaloAQIMenu"
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// The line Settings shows under the version.
    var updateSummary: String {
        if let u = availableUpdate { return "\(u.version) is available." }
        if updateCheckInFlight { return "Checking for updates…" }
        if let t = lastUpdateCheck { return "Up to date, checked \(Format.age(t, now: Date()))." }
        return "Not checked yet."
    }

    @objc func checkForUpdatesNow() { checkForUpdates(manual: true) }

    /// Asks GitHub for the latest release. Silent unless `manual`, where it reports back either way.
    func checkForUpdates(manual: Bool = false) {
        guard !updateCheckInFlight else { return }
        updateCheckInFlight = true
        if manual { rebuildMenu(); settings?.refresh() }
        var req = URLRequest(url: AppDelegate.latestReleaseURL)
        req.timeoutInterval = 20
        // GitHub refuses a request with no user agent.
        req.setValue("HaloAQIMenu/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateCheckInFlight = false
                self.lastUpdateCheck = Date()
                if let data = data, let release = UpdateRelease.parse(data),
                   AppVersion.isNewer(release.version, than: self.currentVersion) {
                    self.availableUpdate = release
                } else {
                    self.availableUpdate = nil
                }
                self.rebuildMenu()
                self.settings?.refresh()
                if manual { self.reportUpdateCheck(error: error) }
            }
        }.resume()
    }

    private func reportUpdateCheck(error: Error?) {
        let alert = NSAlert()
        if let u = availableUpdate {
            alert.messageText = "Halo AQI \(u.version) is available"
            // The changes, not the whole release page: the body is hard-wrapped for the page and carries a heading
            // and a paragraph about the app, none of which belongs in a dialog. An alert's own text is cut off once
            // it is tall enough, so the list lives in a scroll view where a long release can be read to the end.
            let changes = u.changes
            alert.informativeText = changes.isEmpty
                ? (u.notes.isEmpty ? "You are on \(currentVersion)." : u.notes)
                : "You are on \(currentVersion)."
            if !changes.isEmpty { alert.accessoryView = UpdateNotes.scroll(changes) }
            alert.addButton(withTitle: "Download and install")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { downloadUpdate() }
            return
        }
        alert.messageText = error == nil ? "You're up to date" : "Couldn't check for updates"
        alert.informativeText = error == nil
            ? "Halo AQI \(currentVersion) is the latest version."
            : (error?.localizedDescription ?? "GitHub did not answer with a release.")
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Downloads the release's DMG, stages the app inside it, then hands the swap to a small script that runs
    /// after this process quits, so a running app is never replaced underneath itself.
    @objc private func downloadUpdate() {
        guard let release = availableUpdate else { return }
        // Only ever download from GitHub itself.
        guard let dmgString = release.dmgURL, let dmgURL = URL(string: dmgString),
              dmgURL.scheme == "https", let host = dmgURL.host,
              host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix("githubusercontent.com")
        else { openReleasePage(release); return }

        let dir = updateCacheDir()
        let task = URLSession.shared.downloadTask(with: dmgURL) { [weak self] tmp, _, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard let tmp = tmp, error == nil else {
                    self.updateFailed(error, release: release)
                    return
                }
                let dest = dir.appendingPathComponent("HaloAQIMenu-\(release.version).dmg")
                try? FileManager.default.removeItem(at: dest)
                do { try FileManager.default.moveItem(at: tmp, to: dest) } catch {
                    self.updateFailed(error, release: release)
                    return
                }
                self.install(dmg: dest, release: release)
            }
        }
        task.resume()
    }

    private func updateCacheDir() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("HaloAQIMenu/updates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func openReleasePage(_ release: UpdateRelease) {
        if let url = URL(string: release.pageURL) { NSWorkspace.shared.open(url) }
    }

    private func updateFailed(_ error: Error?, release: UpdateRelease) {
        let alert = NSAlert()
        alert.messageText = "Couldn't download the update"
        alert.informativeText = (error?.localizedDescription ?? "The download did not finish.")
            + " You can download it from the release page instead."
        alert.addButton(withTitle: "Open the release page")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { openReleasePage(release) }
    }

    private func install(dmg: URL, release: UpdateRelease) {
        let mount = FileManager.default.temporaryDirectory
            .appendingPathComponent("HaloAQIMenu-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        guard runTool("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-quiet", "-mountpoint", mount.path]) else {
            openReleasePage(release)
            return
        }
        let items = (try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? []
        let staged = updateCacheDir().appendingPathComponent("HaloAQIMenu.app")
        var copied = false
        if let app = items.first(where: { $0.pathExtension == "app" }) {
            try? FileManager.default.removeItem(at: staged)
            copied = (try? FileManager.default.copyItem(at: app, to: staged)) != nil
        }
        _ = runTool("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"])
        guard copied else { openReleasePage(release); return }

        // The app is called "Halo AQI" now, so the new copy goes in under that name, and a copy still sitting in the
        // same folder under the old name is removed once the new one is in place. The copy is staged beside the
        // target first, so a failed copy leaves the app he has exactly where it was.
        let target = Bundle.main.bundlePath
        let folder = (target as NSString).deletingLastPathComponent
        let wanted = (folder as NSString).appendingPathComponent("Halo AQI.app")
        let former = (folder as NSString).appendingPathComponent("HaloAQIMenu.app")
        let script = updateCacheDir().appendingPathComponent("install.sh")
        let text = """
        #!/bin/sh
        sleep 2
        staging="\(wanted).new"
        rm -rf "$staging"
        if cp -R "\(staged.path)" "$staging"; then
          rm -rf "\(wanted)"
          mv "$staging" "\(wanted)"
          xattr -dr com.apple.quarantine "\(wanted)" 2>/dev/null
          if [ "\(former)" != "\(wanted)" ]; then rm -rf "\(former)"; fi
          open "\(wanted)"
        else
          rm -rf "$staging"
          open "\(dmg.path)"
        fi
        """
        guard (try? text.write(to: script, atomically: true, encoding: .utf8)) != nil else {
            openReleasePage(release)
            return
        }
        _ = runTool("/bin/chmod", ["755", script.path])
        _ = runTool("/bin/sh", [script.path], wait: false)
        NSApp.terminate(nil)
    }

    @discardableResult
    private func runTool(_ path: String, _ args: [String], wait: Bool = true) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do { try p.run() } catch { return false }
        guard wait else { return true }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: the trend log. It lives outside the app bundle, so rebuilding or moving the app keeps it.

    private static var logFile: URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("HaloAQIMenu", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir.appendingPathComponent("history.json")
    }

    private func saveTrend(force: Bool = false) {
        guard let url = AppDelegate.logFile else { return }
        if !force, Date().timeIntervalSince(lastTrendSave) < 300 { return }
        lastTrendSave = Date()
        try? TrendCoding.encode(trend).write(to: url, options: .atomic)
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveTrend(force: true)
    }

    /// Files a reading under its own source. Samples from the old flat log go to the first source read, once.
    private func record(_ r: Reading) {
        let key = AppDelegate.key(for: r)
        if !legacySamples.isEmpty {
            for s in legacySamples { trend.append(s, key: key) }
            legacySamples = []
            saveTrend(force: true)
        }
        trend.add(r.aqi, at: r.observedAt ?? Date(), key: key)
        saveTrend()
    }

    /// Checks the provider that is not on screen, so its own 7-day log keeps filling. It never touches the reading,
    /// the menu bar or the alerts: those follow the selected source only.
    private func refreshOthers(force: Bool) {
        let selected = provider
        for p in Provider.allCases where p != selected {
            guard let key = KeyStore.get(p) else { continue }
            var st = otherStatus[p] ?? SourceStatus()
            if st.inFlight { continue }
            let now = Date()
            if let last = st.lastAttempt, now.timeIntervalSince(last) < (force ? 20 : 30 * 60) { continue }
            var spot: (lat: Double, lon: Double)?
            if let c = lastCoords {
                spot = c
            } else if let place = savedPlace {
                spot = (lat: place.lat, lon: place.lon)
            }
            guard let at = spot else { continue }   // no location yet: nothing to ask about, and no IP call for a hidden source
            st.inFlight = true
            st.lastAttempt = now
            otherStatus[p] = st
            let url: URL? = p == .iqair ? IQAirRequest.nearestCityURL(key: key, lat: at.lat, lon: at.lon)
                                        : WAQIRequest.feedURL(token: key, lat: at.lat, lon: at.lon)
            guard let url = url else {
                st.inFlight = false
                otherStatus[p] = st
                continue
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    var done = self.otherStatus[p] ?? SourceStatus()
                    done.inFlight = false
                    done.lastAnswerAt = Date()
                    done.lastAnswerOK = false
                    if let error = error {
                        done.lastError = .other("Network problem: \(error.localizedDescription)")
                    } else if let data = data {
                        do {
                            let r = try (p == .iqair ? IQAirParser.parse(data) : WAQIParser.parse(data))
                            done.lastAnswerOK = true
                            done.lastError = nil
                            self.cachedReadings[p] = r
                            self.cachedAt[p] = Date()
                            self.trend.add(r.aqi, at: r.observedAt ?? Date(), key: AppDelegate.key(for: r))
                            self.saveTrend()
                        } catch let e as ProviderError {
                            done.lastError = e
                        } catch {
                            done.lastError = .other(error.localizedDescription)
                        }
                    }
                    self.otherStatus[p] = done
                    if !self.menuOpen { self.rebuildMenu() }
                }
            }.resume()
        }
    }

    /// One honest line about the source that is not on screen.
    /// Only speaks up when the other provider's check failed. A quiet line saying it is fine adds nothing.
    private func backgroundLine(_ now: Date) -> String? {
        guard let other = Provider.allCases.first(where: { $0 != provider && KeyStore.get($0) != nil }) else { return nil }
        guard let st = otherStatus[other] else { return nil }
        if st.lastAnswerOK { return nil }
        guard let e = st.lastError else { return nil }
        let when = st.lastAnswerAt.map { Format.age($0, now: now) } ?? "on the last check"
        return "Background: \(other.name) failed \(when). \(e.message(other))"
    }

    /// One banner per change: when the reading goes over the upper number, and (if he switched it on)
    /// when it falls under the lower one. Quiet while it stays on the same side.
    private func checkAlert(_ r: Reading) {
        let above = r.aqi > alertThreshold
        let wasAbove = wasAboveThreshold
        wasAboveThreshold = above

        let below = alertLowOn && r.aqi < alertLow
        let wasBelow = wasBelowLow
        wasBelowLow = below

        // A fresh launch or a fresh source has no previous state, and a first reading on the wrong side of a
        // threshold now raises the banner. Before, only a crossing did, so launching into bad air stayed silent.
        var kind: AlertKind?
        if AlertDecision.shouldFire(previousAbove: wasAbove, nowAbove: above, alertsOn: alertsOn) {
            kind = .over
        } else if AlertDecision.shouldFire(previousAbove: wasBelow, nowAbove: below, alertsOn: alertsOn) {
            kind = .under
        }
        guard let kind = kind else { return }
        if let last = lastAlertAt, Date().timeIntervalSince(last) < 15 * 60 { return }
        lastAlertAt = Date()
        let limit = kind == .over ? alertThreshold : alertLow
        AlertBanner.show(reading: r, threshold: limit, kind: kind,
                         arrow: trend.arrow(AppDelegate.key(for: r))) { [weak self] in
            self?.statusItem.button?.performClick(nil)
        }
    }

    func setTrendRange(_ r: TrendRange) {
        trendRange = r
        refreshHeader()
    }

    func refreshHeader() {
        guard let v = headerView, let r = reading, r.provider == provider else { return }
        v.update(log: trend, key: AppDelegate.key(for: r), range: trendRange, threshold: alertThreshold, now: Date())
    }

    /// Straight-line distance from the point this Mac asked about to the station or city that answered, so
    /// the header can say how close the reading's source is. Nil when either end is unknown, and the header
    /// then shows no distance at all rather than a made-up one.
    private func stationDistance(to r: Reading) -> Double? {
        guard let a = r.lat, let o = r.lon, let start = lastCoords else { return nil }
        return Place.distanceKm(start.lat, start.lon, a, o)
    }

    private static func key(for r: Reading) -> String {
        TrendKey.make(provider: r.provider, place: r.placeText, lat: r.lat, lon: r.lon)
    }

    /// The weather block: the condition's words and Open-Meteo's credit on the top line, then the condition's glyph
    /// beside the figure at the figure's own size, with the other temperature over the humidity next to them. The
    /// figure is drawn in the same 20 pt semibold monospaced digits as the ring's number, so the two match exactly.
    /// One accent stays the rule, so none of this takes the band colour.
    private func weatherItem(_ w: Weather) -> NSMenuItem {
        let height: CGFloat = 56
        let view = NSView(frame: NSRect(x: 0, y: 0,
                                       width: AppDelegate.leftInset + AppDelegate.contentWidth + 12,
                                       height: height))
        let lead = Lead.shown(w, feelsLikeLeads: showFeelsLikeAsMain)

        let words = NSTextField(labelWithString: w.condition)
        words.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        words.textColor = .secondaryLabelColor
        words.lineBreakMode = .byTruncatingTail
        words.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: 36, width: 200, height: 16)
        view.addSubview(words)

        // The licence asks for a link next to any place the data is shown, so the credit is here, on this line.
        let creditFont = NSFont.systemFont(ofSize: 9.5)
        let credit = "Open-Meteo  ↗"
        let creditWidth = ceil((credit as NSString).size(withAttributes: [.font: creditFont]).width) + 2
        let link = NSButton(frame: NSRect(x: AppDelegate.rightEdge - creditWidth, y: 36,
                                          width: creditWidth, height: 16))
        link.isBordered = false
        link.bezelStyle = .inline
        link.focusRingType = .none
        link.alignment = .right
        link.attributedTitle = NSAttributedString(string: credit, attributes: [
            .font: creditFont, .foregroundColor: NSColor.tertiaryLabelColor])
        link.target = self
        link.action = #selector(openWeatherSite)
        link.toolTip = "Weather data by Open-Meteo.com"
        view.addSubview(link)

        // The glyph sits immediately left of the figure, sized to the height of the digits beside it. A symbol's ink
        // sits smaller than its point size, so it is asked for larger than the figure and tinted a step heavier:
        // at the figure's own nominal size the cloud read as a smaller thing next to a 20 pt number.
        if let name = w.symbolName(at: Date()),
           let symbol = NSImage(systemSymbolName: name, accessibilityDescription: w.condition)?
                            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)) {
            let icon = NSImageView(frame: NSRect(x: AppDelegate.leftInset, y: 11, width: 22, height: 22))
            icon.image = symbol
            icon.imageScaling = .scaleProportionallyDown   // never stretched, whatever the frame ends up as
            icon.contentTintColor = .secondaryLabelColor
            view.addSubview(icon)
        }

        let figure = NSTextField(labelWithString: Format.temperature(lead.figure, fahrenheit: w.fahrenheit))
        figure.font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        figure.textColor = .labelColor
        figure.frame = NSRect(x: AppDelegate.leftInset + 28 - AppDelegate.textInset, y: 10, width: 90, height: 24)
        view.addSubview(figure)

        let feel = NSTextField(labelWithString: lead.caption)
        feel.font = NSFont.systemFont(ofSize: 9.5)
        feel.textColor = .tertiaryLabelColor
        feel.frame = NSRect(x: AppDelegate.leftInset + 27, y: 0, width: 90, height: 12)
        view.addSubview(feel)

        let other = NSTextField(labelWithString: Format.temperature(lead.stacked, fahrenheit: w.fahrenheit)
                                + " " + lead.stackedWord)
        other.font = NSFont.systemFont(ofSize: 11)
        other.textColor = .secondaryLabelColor
        other.frame = NSRect(x: AppDelegate.leftInset + 88 - AppDelegate.textInset, y: 24, width: 160, height: 15)
        view.addSubview(other)

        let humid = NSTextField(labelWithString: w.pairLineLong(rainInstead: rainInstead))
        humid.font = NSFont.systemFont(ofSize: 11)
        humid.textColor = .secondaryLabelColor
        humid.frame = NSRect(x: AppDelegate.leftInset + 88 - AppDelegate.textInset, y: 8, width: 160, height: 15)
        view.addSubview(humid)

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = true      // enabled so the credit link inside it receives the click
        item.target = nil
        item.action = nil
        return item
    }


    @objc private func openWeatherSite() {
        statusItem?.menu?.cancelTracking()
        if let url = URL(string: "https://open-meteo.com/") { NSWorkspace.shared.open(url) }
    }

    /// One quiet line under the chart: when the reading was measured, when the app last checked, and the source
    /// credited once as the link that opens its site. This is what replaced the old "Measured" row and "Source" row,
    /// which between them said the same two things twice.
    private func timeLineRow(_ p: Provider, _ r: Reading, _ now: Date) -> NSMenuItem {
        let height: CGFloat = 20
        let view = MenuRowView(frame: NSRect(x: 0, y: 0,
                                            width: AppDelegate.leftInset + AppDelegate.contentWidth + 12, height: height))
        var parts: [String] = []
        if let t = r.observedAt { parts.append(Format.clock(t)) }
        if let t = lastAnswerAt { parts.append("updated \(Format.age(t, now: now))") }
        let left = NSTextField(labelWithString: parts.joined(separator: " · "))
        left.font = NSFont.systemFont(ofSize: 11)
        left.textColor = .secondaryLabelColor
        left.lineBreakMode = .byTruncatingTail
        left.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: 2, width: 236, height: 15)
        view.addSubview(left)

        let font = NSFont.systemFont(ofSize: 11)
        let title = p.name + "  ↗"
        let w = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2
        let link = NSButton(frame: NSRect(x: AppDelegate.rightEdge - w, y: 0, width: w, height: height))
        link.isBordered = false
        link.bezelStyle = .inline
        link.focusRingType = .none
        link.alignment = .right
        link.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor])
        link.target = self
        link.action = #selector(openSourceSite)
        link.toolTip = "Open \(p.longName)"
        view.addSubview(link)

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = true      // enabled so the link inside it receives the click
        item.target = nil
        item.action = nil
        return item
    }

    /// The one line that can change while the menu is open, so it is kept and rewritten rather than rebuilt.
    private func errorRowItem(_ text: String) -> NSMenuItem {
        let item = row("", text)
        errorField = item.view?.subviews.compactMap { $0 as? NSTextField }.last
        return item
    }


    /// The alert row: a real checkbox, so it is visibly on or off rather than a tick that disappears when
    /// it is off, and a label that opens Settings on the AQI Alert tab for the numbers.
    private func alertRowItem() -> NSMenuItem {
        let height: CGFloat = 24
        let view = MenuRowView(frame: NSRect(x: 0, y: 0, width: AppDelegate.leftInset + AppDelegate.contentWidth + 12, height: height))

        // The box sits at the right end of the row, where a switch would be, so the words start on the same
        // left edge as every other row in the menu. No chevron: the box is the control at the end of the line,
        // and the row has its own highlight now, so a second marker only crowded it.
        let box = CheckView(frame: NSRect(x: AppDelegate.rightEdge - 14,
                                          y: 5, width: 14, height: 14))
        box.isBordered = false
        box.title = ""
        box.focusRingType = .none
        box.isOn = alertsOn
        box.target = self
        box.action = #selector(toggleAlerts)
        box.toolTip = alertsOn ? "Alerts are on" : "Alerts are off"
        view.addSubview(box)

        let label = NSButton(frame: NSRect(x: AppDelegate.leftInset, y: 2,
                                           width: AppDelegate.rightEdge - AppDelegate.leftInset - 22, height: 20))
        label.isBordered = false
        label.bezelStyle = .inline
        label.focusRingType = .none
        label.alignment = .left
        label.cell?.lineBreakMode = .byTruncatingTail
        label.target = self
        label.action = #selector(openAlertSettings)
        label.toolTip = "Set the numbers in Settings"
        func paint(_ over: Bool) {
            label.attributedTitle = NSAttributedString(
                string: AlertCopy.menuTitle(over: alertThreshold, under: alertLowOn ? alertLow : nil),
                attributes: [.font: NSFont.menuFont(ofSize: 0),
                             .foregroundColor: over ? NSColor.selectedMenuItemTextColor : NSColor.labelColor])
        }
        paint(false)
        view.onHover = paint
        view.addSubview(label)

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = true      // enabled so the controls inside it receive the click
        item.target = nil
        item.action = nil
        return item
    }

    /// The AQI source row: a two-segment switch, the same shape as the chart's 24h / 7d switch, so the
    /// provider can be changed from the menu instead of Settings. A provider with no key is greyed out.
    private func sourceRow() -> NSMenuItem {
        let height: CGFloat = 26
        let view = NSView(frame: NSRect(x: 0, y: 0, width: AppDelegate.leftInset + AppDelegate.contentWidth + 12, height: height))

        let label = NSTextField(labelWithString: "AQI source")
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: 5,
                             width: AppDelegate.labelWidth, height: 15)
        view.addSubview(label)

        let control = NSSegmentedControl(labels: [Provider.waqi.name, Provider.iqair.name],
                                         trackingMode: .selectOne, target: self, action: #selector(sourcePicked))
        control.segmentStyle = .rounded
        control.controlSize = .small
        control.selectedSegment = provider == .waqi ? 0 : 1
        control.setEnabled(hasKey(.waqi), forSegment: 0)
        control.setEnabled(hasKey(.iqair), forSegment: 1)
        control.frame = NSRect(x: AppDelegate.leftInset + AppDelegate.labelWidth + AppDelegate.columnGap,
                               y: 3, width: 124, height: 20)
        view.addSubview(control)
        sourceControl = control

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = true      // enabled so the switch inside it receives the click
        item.target = nil
        item.action = nil
        return item
    }

    @objc private func sourcePicked() {
        guard let control = sourceControl, control.selectedSegment >= 0 else { return }
        let p: Provider = control.selectedSegment == 0 ? .waqi : .iqair
        guard hasKey(p) else {
            control.selectedSegment = provider == .waqi ? 0 : 1
            return
        }
        chooseProvider(p)
    }

    /// The pollutants as tiles, one per pollutant, each in its own band colour with the main pollutant
    /// outlined. Nothing is invented: a tile appears only for a pollutant the provider actually sent, so
    /// IQAir's free plan shows one tile and a provider with nothing to show gets no block at all.
    /// The pollutants as quiet figures: a small grey name over a plain number, and only the main one in the band
    /// colour. Six fit across, so a six-pollutant reading stays on one line; a seventh takes a second line.
    private func pollutantItem(_ r: Reading) -> NSMenuItem? {
        var entries: [(code: String, aqi: Int, main: Bool)] = []
        if let main = r.mainPollutant { entries.append((main, r.aqi, true)) }
        for o in r.others {
            if let aqi = o.aqi, !entries.contains(where: { $0.code == o.name }) {
                entries.append((o.name, aqi, false))
            }
        }
        guard !entries.isEmpty else { return nil }

        let perRow = min(6, entries.count)
        let rows = (entries.count + perRow - 1) / perRow
        let avail = AppDelegate.rightEdge - AppDelegate.leftInset
        let step = avail / CGFloat(perRow)
        let capH: CGFloat = 14, lineH: CGFloat = 34
        let height = capH + 6 + CGFloat(rows) * lineH + 10
        let view = NSView(frame: NSRect(x: 0, y: 0,
                                       width: AppDelegate.leftInset + AppDelegate.contentWidth + 12,
                                       height: height))

        let cap = NSTextField(labelWithString: "POLLUTANTS")
        cap.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        cap.textColor = .tertiaryLabelColor
        cap.frame = NSRect(x: AppDelegate.leftInset - AppDelegate.textInset, y: height - 3 - capH,
                           width: 200, height: capH)
        view.addSubview(cap)

        let dark = Band.isDark(view.effectiveAppearance)
        for (i, e) in entries.enumerated() {
            let row = i / perRow, col = i % perRow
            let x = AppDelegate.leftInset + (CGFloat(col) * step).rounded()
            let y = height - 4 - capH - 6 - CGFloat(row + 1) * lineH

            let name = NSTextField(labelWithString: Pollutant.symbol(e.code))
            name.font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
            name.textColor = .tertiaryLabelColor
            name.frame = NSRect(x: x - AppDelegate.textInset, y: y + 18, width: step - 4, height: 12)
            view.addSubview(name)

            let value = NSTextField(labelWithString: "\(e.aqi)")
            value.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
            value.textColor = e.main ? Band(aqi: e.aqi).color(dark: dark) : .labelColor
            value.frame = NSRect(x: x - AppDelegate.textInset, y: y, width: step - 4, height: 18)
            view.addSubview(value)
        }

        let item = NSMenuItem()
        item.view = view
        item.isEnabled = false
        return item
    }

    /// A solid tinted fill for a tile or the band pill: the band colour mixed into a near-black or
    /// near-white base, so the shape holds its colour over a bright window instead of letting it bleed
    /// through the menu's glass.
    fileprivate static func tintFill(_ band: Band, dark: Bool, strength: CGFloat) -> NSColor {
        let (r, g, b) = band.rgb
        let base: CGFloat = dark ? 0.12 : 0.97
        func mix(_ v: Int) -> CGFloat {
            let c = CGFloat(v) / 255
            return min(1, max(0, base + (c - base) * strength))
        }
        return NSColor(srgbRed: mix(r), green: mix(g), blue: mix(b), alpha: 1)
    }

    @objc private func toggleAlerts() {
        alertsOn = !alertsOn
        rebuildMenu()
    }

    /// From the rain offer: switch the line on and show him where it lives, so the notification leads somewhere.
    @objc func showRainInSettings() {
        rainInstead = true
        if settings == nil { settings = SettingsWindow(owner: self) }
        settings?.show(tab: "General")
    }

    @objc func openSettings() {
        if settings == nil { settings = SettingsWindow(owner: self) }
        settings?.show()
    }

    /// From the alert row: close the menu, then open Settings on the tab that holds the numbers.
    @objc private func openAlertSettings() {
        statusItem?.menu?.cancelTracking()
        if settings == nil { settings = SettingsWindow(owner: self) }
        settings?.show(tab: "AQI Alert")
    }

    private func setBarTitle(_ now: Date) {
        guard let button = statusItem?.button else { return }
        let shown: Reading? = (reading?.provider == provider) ? reading : nil
        let b = Format.bar(shown, style: style, now: now)
        var words = b.text
        // The arrow comes from this Mac's own log, which the words alone cannot know.
        if style == .numberTrend, let r = shown, let arrow = trend.arrow(AppDelegate.key(for: r)) {
            words += " " + arrow.glyph
        }
        let font = AppDelegate.barFont
        let colour = b.tint.map { AppDelegate.bandColour($0) } ?? NSColor.labelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
        // The ring, the words and the weather are one run of text now, each hung off the same baseline, so the two
        // marks and the three numbers all sit on one line. As a button image the ring could only ever be centred in
        // the button, which is not where the digits sit.
        // The two groups are built apart and then put in the order he picked. Each piece hangs off the same baseline,
        // so either order slides them along the line without moving them off it.
        let weatherPart = NSMutableAttributedString()
        if showWeather, let w = weather, let block = weatherBarImage(w) {
            let attachment = NSTextAttachment()
            attachment.image = block.image
            // The 0.7 is measured, not derived: hung exactly on the computed baseline the weather digits came out a
            // pixel above the AQI words, so the whole image sits that much lower and the two now share a line.
            attachment.bounds = NSRect(x: 0, y: -(block.baseline + 0.7),
                                       width: block.image.size.width, height: block.image.size.height)
            weatherPart.append(NSAttributedString(attachment: attachment))
        }
        let aqiPart = NSMutableAttributedString()
        if let glyph = b.glyph {
            let mark = barGlyph(glyph, reading: shown)
            let attachment = NSTextAttachment()
            attachment.image = mark.image
            attachment.bounds = NSRect(x: 0, y: mark.baselineOffset,
                                       width: mark.image.size.width, height: mark.image.size.height)
            aqiPart.append(NSAttributedString(attachment: attachment))
            aqiPart.append(NSAttributedString(string: " ", attributes: attrs))
        }
        aqiPart.append(NSAttributedString(string: words, attributes: attrs))

        let title = NSMutableAttributedString()
        let gapBetween = NSAttributedString(string: "  ", attributes: attrs)
        if weatherPart.length == 0 {
            title.append(aqiPart)
        } else if barOrder == .weatherFirst {
            title.append(weatherPart)
            title.append(gapBetween)
            title.append(aqiPart)
        } else {
            title.append(aqiPart)
            title.append(gapBetween)
            title.append(weatherPart)
        }
        button.attributedTitle = title
        button.image = nil
        sizeBarItem(button)
    }

    /// One band colour, in the shape both the menu bar text and the drawn glyph need.
    static func bandColour(_ band: Band) -> NSColor {
        let (r, g, bl) = band.rgb
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(bl) / 255, alpha: 1)
    }

    /// The weather as the menu bar shows it, and the height inside that image where the number's baseline sits. The
    /// caller hangs the whole image off that baseline, so the degrees and the AQI words share one line instead of each
    /// being centred in its own box, and the pair is placed against the digits rather than against the image.
    private func weatherBarImage(_ w: Weather) -> (image: NSImage, baseline: CGFloat)? {
        let lead = Lead.shown(w, feelsLikeLeads: showFeelsLikeAsMain)
        let degrees = Format.temperature(lead.figure, fahrenheit: w.fahrenheit)
        let other = Format.temperature(lead.stacked, fahrenheit: w.fahrenheit)
        let humidity = w.pairLineShort(rainInstead: rainInstead)
        let big = AppDelegate.barFont
        // Proportional digits in the pair, not tabular. Tabular figures put every digit in the same advance, which
        // leaves a "1" inset on both sides: "18" then starts a pixel right of "64" underneath it. Proportional
        // figures give a narrow digit a narrow advance, so the two lines start on the same edge.
        let small = NSFont.systemFont(ofSize: 8, weight: .regular)
        let symbolName = w.symbolName(at: Date())
        // Asked for large enough that its ink stands as tall as the ring beside it, and a step heavier so the two
        // read as one size. The box only bounds it: the symbol keeps its own proportions inside.
        let symbol = symbolName.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        }

        let degreesWidth = ceil((degrees as NSString).size(withAttributes: [.font: big]).width)
        let smallWidth = ceil(max((other as NSString).size(withAttributes: [.font: small]).width,
                                  (humidity as NSString).size(withAttributes: [.font: small]).width))
        let glyph: CGFloat = symbol == nil ? 0 : 19
        // The number starts a little clear of the icon's box rather than hard against it: he wanted two pixels more
        // air between the two, and this is that, in points.
        let iconGap: CGFloat = symbol == nil ? 0 : 1.4
        let gap: CGFloat = 3          // the pair hugs the number: it reads as one figure, not as two columns
        let width = glyph + iconGap + degreesWidth + gap + smallWidth
        // 19: the status item's button is about 22 pt tall and clips anything that fills it, which is what cut the
        // pair top and bottom when it was 22. At 13 pt of text the pair needs less room than it did at 14.
        let height: CGFloat = 19
        guard width > 4 else { return nil }

        // One baseline for everything in this image, and the two things hung off it: the glyph on the middle of the
        // digits, the pair straddling that same middle.
        let bigSize = (degrees as NSString).size(withAttributes: [.font: big])
        let baseline = (height - bigSize.height) / 2 + abs(big.descender)
        let digitsCentre = baseline + big.capHeight / 2
        // His rule: the marks and the numbers all share one middle. The cloud's box sits a third of a point above the
        // digits' middle, which is the last pixel his screenshots showed, measured once the box stopped being clipped
        // by the top of this image: at 19 pt tall the image only holds a box this size near the middle, and two of my
        // earlier corrections pushed the symbol's top out of the picture.
        let cloudCentre = digitsCentre + 0.38
        let pairCentre = digitsCentre + 0.35
        let pairTop = pairCentre + 4.5 - small.capHeight / 2
        let pairBottom = pairCentre - 4.5 - small.capHeight / 2
        let pairDrop = abs(small.descender)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let symbol = symbol {
                // A symbol is not always square, and drawing it into a square box stretches it: the cloud came out
                // squashed. Fit it inside the box instead, keeping its own proportions, and centre what fits.
                // Wider than it is tall, because a cloud is: a square box capped its height and it could never grow
                // to the ring's size however large it was asked for.
                let boxW: CGFloat = 19
                let boxH: CGFloat = 17
                let box = NSRect(x: 0, y: cloudCentre - boxH / 2, width: boxW, height: boxH)
                let natural = symbol.size
                let scale = min(box.width / max(natural.width, 1), box.height / max(natural.height, 1))
                var fitted = NSRect(x: box.midX - natural.width * scale / 2,
                                    y: box.midY - natural.height * scale / 2,
                                    width: natural.width * scale,
                                    height: natural.height * scale)
                // Every condition's symbol goes through this one box, so they all land the same way: sun, moon, cloud,
                // fog, drizzle, rain, snow and the storm alike. The clamp is the belt to that braces: whatever a
                // symbol's natural size, its box is kept inside the picture, because a clipped symbol reads as a
                // smaller one and that is what made the cloud chase its own tail for three builds.
                fitted.origin.x = min(max(fitted.origin.x, 0), max(0, width - fitted.width))
                fitted.origin.y = min(max(fitted.origin.y, 0), max(0, height - fitted.height))
                // The symbol arrives as a template, so it is drawn first and the label colour is laid over it:
                // nothing else is drawn in that rect, so the fill tints the glyph and leaves the rest clear.
                symbol.draw(in: fitted)
                NSColor.labelColor.set()
                fitted.fill(using: .sourceAtop)
            }
            (degrees as NSString).draw(at: NSPoint(x: glyph + iconGap, y: baseline - abs(big.descender)),
                                       withAttributes: [.font: big, .foregroundColor: NSColor.labelColor])
            let smallAttrs: [NSAttributedString.Key: Any] = [
                .font: small, .foregroundColor: NSColor.labelColor.withAlphaComponent(0.8),
            ]
            let x = glyph + iconGap + degreesWidth + gap
            (other as NSString).draw(at: NSPoint(x: x, y: pairTop - pairDrop), withAttributes: smallAttrs)
            (humidity as NSString).draw(at: NSPoint(x: x, y: pairBottom - pairDrop), withAttributes: smallAttrs)
            return true
        }
        image.isTemplate = false
        return (image, baseline)
    }


    /// The bar's ink, per the radio pair in Settings. Greyscale draws the glyph in the label colour at 85 per cent,
    /// which is a dark grey on a light bar and a light one on a dark bar, so the reading is the strong grey and the
    /// ring it has not filled is the weaker one. The card is never affected: it keeps the band's colour and its glow.
    private func barGlyphColour(_ band: Band?) -> NSColor {
        guard let band = band else { return NSColor.secondaryLabelColor }
        switch barInk {
        case .colour: return AppDelegate.bandColour(band)
        case .grey: return NSColor.labelColor.withAlphaComponent(0.85)
        }
    }

    /// The menu bar's mark, drawn rather than typed so it carries the band colour: the app's own ring, an open
    /// gauge, or a dot. The ring is drawn whole, because the number beside it is the reading; the ring is the state.
    private func barGlyph(_ glyph: BarGlyph, reading: Reading?) -> (image: NSImage, baselineOffset: CGFloat) {
        // Sized to the bar's words and to the weather's condition glyph, so the two marks either side of the
        // words are one size rather than one small and one large.
        let side: CGFloat = 17
        let band = reading?.band
        let colour = barGlyphColour(band)
        // The ring is a gauge in both inks, the same way the card's is: the reading fills its share of the ring and
        // the rest of the ring completes it. In colour that is the band's colour over a faint track; in greyscale it
        // is the darker grey over a lighter one, because a single grey cannot say how much of the ring is filled.
        let scale = 300.0
        let value = max(0.0, min(scale, Double(reading?.aqi ?? 0)))
        let filled = CGFloat(value / scale)
        // Read out here, not inside the drawing closure: a closure that touches a property needs `self` spelled out.
        let ink = barInk
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let centre = NSPoint(x: side / 2, y: side / 2)
            switch glyph {
            case .dot:
                let r: CGFloat = 3.9
                colour.setFill()
                NSBezierPath(ovalIn: NSRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2)).fill()
            case .ring, .gauge:
                let start: CGFloat = glyph == .gauge ? 200 : 233
                let sweep: CGFloat = glyph == .gauge ? 280 : 286
                let radius: CGFloat = 6.1
                let track = NSBezierPath()
                track.appendArc(withCenter: centre, radius: radius, startAngle: start,
                                endAngle: start - sweep, clockwise: true)
                track.lineWidth = 2.4
                // Grey needs both halves to be visible: the ring that is left is a lighter grey, not a faint one.
                NSColor.labelColor.withAlphaComponent(ink == .grey ? 0.30 : 0.22).setStroke()
                track.stroke()
                let drawn = sweep * filled
                guard drawn > 0.5 else { return true }
                let arc = NSBezierPath()
                arc.appendArc(withCenter: centre, radius: radius, startAngle: start,
                              endAngle: start - drawn, clockwise: true)
                arc.lineWidth = glyph == .gauge ? 2.8 : 2.4
                arc.lineCapStyle = .round
                colour.setStroke()
                arc.stroke()
            }
            return true
        }
        image.isTemplate = false
        // Hung off the baseline so the mark's middle lands on the middle of the digits beside it, which is where the
        // eye reads the middle of a number: half the cap height up from the baseline, less half the image. The ring
        // has a gap at the bottom, so its ink's bounding box sits slightly above its true centre; that is why it needs
        // no extra lift, and why measuring it from a screenshot needs that correction allowed for.
        let offset = AppDelegate.barFont.capHeight / 2 - side / 2
        return (image, offset)
    }

    /// macOS draws its own margin around a status item's text and offers no public setting for it,
    /// so the item is given a length of its own: the measured title plus a 1 pt margin each side,
    /// which is as tight as the title can go without being clipped. What is left around it is the
    /// gap macOS puts between menu bar items, which an app cannot change. If the title can't be
    /// measured the item goes back to the system's variable length rather than clipping the number.
    private func sizeBarItem(_ button: NSStatusBarButton) {
        let textWidth = button.attributedTitle.size().width
        guard textWidth > 1 else { statusItem.length = NSStatusItem.variableLength; return }
        let glyphWidth = button.image == nil ? 0 : (button.image?.size.width ?? 0) + 3
        statusItem.length = ceil(textWidth + glyphWidth) + AppDelegate.barSideMargin * 2
    }

    private static let barSideMargin: CGFloat = 1

    // MARK: typed place. Only a valid pick switches to manual mode. Cancel, no match or no pick changes nothing.

    func findPlace(_ text: String, done: @escaping (String) -> Void) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { done("Type a city or area first."); return }
        finder.find(t) { [weak self] places in
            guard let self = self else { return }
            guard let places = places, !places.isEmpty else {
                done("Couldn't find that place. Check the spelling or add the country. Nothing was changed.")
                return
            }
            let picked: Place? = places.count == 1 ? places[0] : self.choose(places)
            if let chosen = picked {
                self.savedPlace = chosen
                self.mode = .manual
                self.restart(keepReading: true)
                done("Using: \(chosen.name)")
            } else {
                done("No place picked. Nothing was changed.")
            }
        }
    }

    private func choose(_ places: [Place]) -> Place? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Which one?"
        alert.informativeText = "More than one place matched. Pick the one you mean."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        for p in places { popup.addItem(withTitle: p.name) }
        alert.accessoryView = popup
        alert.addButton(withTitle: "Use this place")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let i = popup.indexOfSelectedItem
        return places.indices.contains(i) ? places[i] : nil
    }
}

// MARK: Settings window. Everything that used to crowd the menu lives here.

// MARK: - Settings: four tabs, one layout

/// A tab's page, laid out by hand from a fixed left inset, top down, in a flipped view so a row's y is measured
/// from the top. A tab view places its pages itself, and while the pages were laid out with Auto Layout each
/// one landed at a different point on screen: the Provider page, the widest and tallest, started further left
/// and higher than the other three. Frames recomputed in `layout()` cannot drift, whatever the tab view does.
final class SettingsPane: NSView {
    private struct Row {
        let view: NSView
        var height: CGFloat
        let width: CGFloat
        let gapAfter: CGFloat
        var hidden = false
    }
    private var rows: [Row] = []
    let inset: CGFloat = 16
    let contentWidth: CGFloat

    init(contentWidth: CGFloat) {
        self.contentWidth = contentWidth
        super.init(frame: NSRect(x: 0, y: 0, width: contentWidth + 32, height: 240))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    @discardableResult
    func add<T: NSView>(_ view: T, height: CGFloat, width: CGFloat? = nil, gapAfter: CGFloat = 8) -> T {
        rows.append(Row(view: view, height: height, width: width ?? contentWidth, gapAfter: gapAfter))
        addSubview(view)
        needsLayout = true
        return view
    }

    /// A quiet line under a control, wrapped at the page's width and sized to the lines it needs.
    @discardableResult
    func addNote(_ text: String, tip: String? = nil) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: text)
        f.font = NSFont.systemFont(ofSize: 11)
        f.textColor = .secondaryLabelColor
        f.toolTip = tip
        return add(f, height: SettingsPane.noteHeight(text, width: contentWidth))
    }

    /// Change a note's words and its row's height, so a longer line can never fall outside the tab box.
    func setNote(_ field: NSTextField, _ text: String) {
        field.stringValue = text
        guard let i = rows.firstIndex(where: { $0.view === field }) else { return }
        let h = SettingsPane.noteHeight(text, width: contentWidth)
        if rows[i].height != h { rows[i].height = h; needsLayout = true }
    }

    /// A row that comes and goes, such as the place field when the Mac's own location is in use.
    func setHidden(_ view: NSView, _ hidden: Bool) {
        guard let i = rows.firstIndex(where: { $0.view === view }) else { return }
        rows[i].hidden = hidden
        view.isHidden = hidden
        needsLayout = true
    }

    var contentHeight: CGFloat {
        var y = inset
        var lastGap: CGFloat = 0
        for r in rows where !r.hidden {
            y += r.height
            lastGap = r.gapAfter
            y += lastGap
        }
        return max(inset * 2, y - lastGap + inset)
    }

    override func layout() {
        super.layout()
        var y = inset
        for r in rows {
            if r.hidden { continue }
            r.view.frame = NSRect(x: inset, y: y, width: r.width, height: r.height)
            y += r.height + r.gapAfter
        }
    }

    /// The height a note needs, measured the way the label actually draws it. A plain boundingRect measures the
    /// string edge to edge, but the cell draws it a point or two inside its frame, so a note that just fitted went
    /// one line short and lost its ending. The width is narrowed for that inset, the cell's own measurement is taken
    /// as well, and the taller of the two wins, with room for the last line. Notes can only get taller, never cut.
    static func noteHeight(_ text: String, width: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11)
        let box = (text as NSString).boundingRect(with: NSSize(width: max(40, width - 4), height: 4000),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: [.font: font])
        let cell = NSTextFieldCell(textCell: text)
        cell.isEditable = false
        cell.isBezeled = false
        cell.isBordered = false
        cell.drawsBackground = false
        cell.wraps = true
        cell.usesSingleLineMode = false
        cell.lineBreakMode = .byWordWrapping
        cell.font = font
        let drawn = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 4000)).height
        // Clamped so a cell that ever refused to wrap could not make the page thousands of points tall.
        return min(240, max(14, ceil(max(box.height, drawn)) + 2))
    }
}

/// A field with its buttons beside it, at exactly the page's width: the field takes what the buttons leave, so
/// the row ends on the same right margin as the notes. A stack view stretched the field past the page instead.
final class SettingsFieldRow: NSView {
    private let field: NSView
    private let buttons: [NSButton]
    private let gap: CGFloat = 8

    init(field: NSView, buttons: [NSButton]) {
        self.field = field
        self.buttons = buttons
        super.init(frame: .zero)
        addSubview(field)
        for b in buttons { addSubview(b) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        var x = bounds.width
        for b in buttons.reversed() {
            b.sizeToFit()
            let w = ceil(b.frame.width) + 12
            x -= w
            b.frame = NSRect(x: x, y: 0, width: w, height: bounds.height)
            x -= gap
        }
        field.frame = NSRect(x: 0, y: 0, width: max(120, x), height: bounds.height)
    }
}

/// A switch row: its title on the left, its number and stepper on the right, the same on every row whatever the
/// title's length, so the two number fields line up with each other.
final class SettingsControlRow: NSView {
    private let leading: NSButton
    private let field: NSTextField
    private let stepper: NSStepper
    private let gap: CGFloat = 8
    private let fieldWidth: CGFloat = 54
    private let controlHeight: CGFloat = 22

    init(leading: NSButton, field: NSTextField, stepper: NSStepper) {
        self.leading = leading
        self.field = field
        self.stepper = stepper
        super.init(frame: .zero)
        addSubview(leading)
        addSubview(field)
        addSubview(stepper)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let h = bounds.height
        stepper.frame = NSRect(x: bounds.width - 19, y: (h - controlHeight) / 2, width: 19, height: controlHeight)
        field.frame = NSRect(x: bounds.width - 19 - gap - fieldWidth, y: (h - controlHeight) / 2,
                             width: fieldWidth, height: controlHeight)
        leading.sizeToFit()
        let room = bounds.width - 19 - gap - fieldWidth - gap
        leading.frame = NSRect(x: 0, y: (h - leading.frame.height) / 2,
                               width: min(ceil(leading.frame.width), max(0, room)), height: leading.frame.height)
    }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    private unowned let owner: AppDelegate
    private var window: NSWindow?
    private var tabView: NSTabView!
    private var panes: [(item: NSTabViewItem, page: SettingsPane)] = []
    private var providerRadios: [Provider: NSButton] = [:]
    private var keyFields: [Provider: NSSecureTextField] = [:]
    private var keyStatus: [Provider: NSTextField] = [:]
    private var deviceRadio: NSButton!
    private var manualRadio: NSButton!
    private var placeRow: SettingsFieldRow!
    private var placeField: NSTextField!
    private var placeStatus: NSTextField!
    private var stylePopup: NSPopUpButton!
    private var orderPopup: NSPopUpButton!
    private var barInkRadios: [BarInk: NSButton] = [:]
    private var manualChosen = false
    private var weatherCheck: NSButton!
    private var leadCheck: NSButton!
    private var rainCheck: NSButton!
    private var loginCheck: NSButton!
    private var loginStatus: NSTextField!
    private var trendPopup: NSPopUpButton!
    private var alertCheck: NSButton!
    private var thresholdField: NSTextField!
    private var alertStepper: NSStepper!
    private var updateCheck: NSButton!
    private var updateStatus: NSTextField!
    private var lowCheck: NSButton!
    private var lowField: NSTextField!
    private var lowStepper: NSStepper!

    private let width: CGFloat = 440

    init(owner: AppDelegate) {
        self.owner = owner
        super.init()
    }

    func show() {
        open(tab: nil)
    }

    /// Open on a named tab, so a menu row can land straight on the numbers it talks about.
    func show(tab: String) {
        open(tab: tab)
    }

    private func open(tab: String?) {
        if window == nil { build() }
        manualChosen = owner.mode == .manual
        sync()
        // A status line is often longer than the empty note it was built with, so the page is measured again after
        // the words are in, and the window follows it. Nothing can end up below the bottom of the box.
        resize()
        if let tab = tab, let i = panes.firstIndex(where: { $0.item.label == tab }) {
            tabView.selectTabViewItem(at: i)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: building

    private func header(_ text: String) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        return f
    }

    private func smallLabel(_ text: String) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = NSFont.systemFont(ofSize: 11)
        f.textColor = .secondaryLabelColor
        return f
    }

    /// One tab. Each page is a column at a fixed left inset, so a setting is a click away instead of a scroll away.
    private func pane(_ title: String) -> SettingsPane {
        let page = SettingsPane(contentWidth: width)
        page.autoresizingMask = []
        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = page
        tabView.addTabViewItem(item)
        panes.append((item: item, page: page))
        return page
    }

    private func build() {
        tabView = NSTabView(frame: NSRect(x: 0, y: 0, width: width + 32, height: 320))
        tabView.tabViewType = .topTabsBezelBorder

        // MARK: General
        let general = pane("General")
        general.add(header("Menu bar"), height: 17, width: 300, gapAfter: 6)
        stylePopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: width, height: 26))
        for st in DisplayStyle.allCases { stylePopup.addItem(withTitle: st.label) }
        stylePopup.target = self
        stylePopup.action = #selector(stylePicked)
        general.add(stylePopup, height: 26)

        // The bar's ink is a two-way choice, not a tick box, so both states are named and it reads as one
        // decision about the bar rather than as a feature bolted on. It governs the drawn glyph only.
        for ink in BarInk.allCases {
            let r = NSButton(radioButtonWithTitle: ink.label, target: self, action: #selector(barInkPicked(_:)))
            r.identifier = NSUserInterfaceItemIdentifier(ink.rawValue)
            barInkRadios[ink] = r
        }
        let inkRow = NSStackView(views: BarInk.allCases.compactMap { barInkRadios[$0] })
        inkRow.orientation = .horizontal
        inkRow.spacing = 18
        inkRow.alignment = .centerY
        general.add(inkRow, height: 20, gapAfter: 6)

        // A status item cannot be rearranged by dragging its pieces, so this is the choice that stands in for it.
        orderPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: width, height: 26))
        for order in BarOrder.allCases { orderPopup.addItem(withTitle: order.label) }
        orderPopup.target = self
        orderPopup.action = #selector(orderPicked)
        general.add(orderPopup, height: 26, gapAfter: 6)
        general.addNote("Which side the weather sits on. The ring and the AQI number stay together either way.",
                        tip: "A menu bar item cannot be rearranged by dragging its pieces around, so this is the order to pick from.")

        general.addNote("Follows this Mac's Light or Dark appearance. A reading 4 hours old is never coloured.",
                        tip: "The menu, the ring and the chart all follow the system appearance.")

        general.add(header("Trend"), height: 17, width: 300, gapAfter: 6)
        trendPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: width, height: 26))
        for r in TrendRange.allCases { trendPopup.addItem(withTitle: r.label) }
        trendPopup.target = self
        trendPopup.action = #selector(trendPicked)
        general.add(trendPopup, height: 26)
        general.addNote("The app logs its own history: one reading per check, kept 7 days, per provider and place.",
                        tip: "Neither provider sends history. Each provider, and each place or station, keeps a separate log, so the chart only ever shows the source on screen and never mixes WAQI with IQAir. Both are checked in the background when they have a key, about 96 calls a day at most across the two, well inside IQAir's 500 a day. Nothing is collected while the Mac sleeps, a new install starts empty, and the 7-day view fills in over a week.")

        general.add(header("Weather"), height: 17, width: 300, gapAfter: 6)
        weatherCheck = NSButton(checkboxWithTitle: "Show current weather from Open-Meteo",
                                target: self, action: #selector(weatherToggled(_:)))
        general.add(weatherCheck, height: 18, width: 390, gapAfter: 6)
        general.addNote("Model data for this area, not a station reading: the feels-like, the actual temperature and the humidity. One request each time the air is checked, no key needed.",
                        tip: "Weather data by Open-Meteo.com, under CC BY 4.0. The card carries the link their licence asks for.")
        leadCheck = NSButton(checkboxWithTitle: "Show feels-like as the main temperature",
                             target: self, action: #selector(leadToggled(_:)))
        general.add(leadCheck, height: 18, width: 390, gapAfter: 6)
        general.addNote("Unticked, the actual temperature is the figure and the feels-like moves into the small pair beside it. The same choice applies to the menu bar.",
                        tip: "The card's caption under the figure always names the one on show.")
        rainCheck = NSButton(checkboxWithTitle: "Show the chance of rain instead of the humidity",
                             target: self, action: #selector(rainToggled(_:)))
        general.add(rainCheck, height: 18, width: 390, gapAfter: 6)
        general.addNote("On, the small line reads the chance of rain whenever it is 20 per cent or more. Off, the humidity stays and the app offers the rain line once when an hour looks wet.",
                        tip: "The chance comes from Open-Meteo with the rest of the weather: one request, no key. The offer arrives as a notification, so macOS will ask permission for it the first time.")

        general.add(header("Startup"), height: 17, width: 300, gapAfter: 6)
        loginCheck = NSButton(checkboxWithTitle: "Open Halo AQI when I log in", target: self, action: #selector(loginToggled(_:)))
        general.add(loginCheck, height: 18, width: 390, gapAfter: 6)
        loginStatus = general.addNote("")

        general.add(header("Credit and terms"), height: 17, width: 300, gapAfter: 6)
        general.addNote("IQAir data comes from IQAir (iqair.com). WAQI data comes from the World Air Quality Index Project (waqi.info) and the agencies named under each reading; WAQI requires that credit, and does not allow selling the data, using it in paid apps, or redistributing it as archived data. Weather data comes from Open-Meteo (open-meteo.com) under CC BY 4.0. All AQI figures are on the US scale, in this Mac's time zone.",
                        tip: "The app keeps one small private log of its own readings on this Mac for the chart, and sends it nowhere.")

        // The version lives here rather than in the menu, which keeps the menu for readings and actions.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        general.addNote("Halo AQI version \(version) (build \(build))")
        updateCheck = NSButton(title: "Check for updates now", target: self, action: #selector(checkUpdatesNow))
        general.add(updateCheck, height: 24, width: 220, gapAfter: 6)
        updateStatus = general.addNote("")

        // MARK: Provider
        let provider = pane("Provider")
        provider.add(header("Data provider"), height: 17, width: 300, gapAfter: 6)
        for p in Provider.allCases {
            let r = NSButton(radioButtonWithTitle: p.longName, target: self, action: #selector(providerPicked(_:)))
            r.identifier = NSUserInterfaceItemIdentifier(p.rawValue)
            providerRadios[p] = r
            provider.add(r, height: 18, width: 390, gapAfter: 2)
        }
        provider.addNote("Only the selected provider is called. The menu names the station it used.",
                         tip: "A provider only reports its own nearest city or station for your point. Nothing is guessed, and the two sources are never mixed in one reading.")
        provider.add(header("Keys (this Mac's Keychain)"), height: 17, width: 300, gapAfter: 6)
        for p in Provider.allCases {
            provider.add(smallLabel(p == .iqair ? "IQAir API key" : "WAQI token"), height: 15, width: 220, gapAfter: 4)
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 22))
            field.placeholderString = "Paste here"
            keyFields[p] = field
            let save = NSButton(title: "Save", target: self, action: #selector(saveKey(_:)))
            save.identifier = NSUserInterfaceItemIdentifier(p.rawValue)
            let remove = NSButton(title: "Remove", target: self, action: #selector(removeKey(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(p.rawValue)
            provider.add(SettingsFieldRow(field: field, buttons: [save, remove]), height: 22, gapAfter: 6)
            let st = smallLabel("")
            keyStatus[p] = st
            provider.add(st, height: 14, gapAfter: 10)
        }
        provider.addNote("Each person uses their own key. Never send a key in chat or email.",
                         tip: "IQAir: create a key at dashboard.iqair.com (the free Community plan is for personal use). WAQI: request a free token at aqicn.org/data-platform/token. Don't put a key in a file you share.")

        // MARK: Location
        let location = pane("Location")
        location.add(header("Where to read"), height: 17, width: 300, gapAfter: 6)
        deviceRadio = NSButton(radioButtonWithTitle: "Use this Mac's location", target: self, action: #selector(locationPicked(_:)))
        manualRadio = NSButton(radioButtonWithTitle: "Type a city or area", target: self, action: #selector(locationPicked(_:)))
        location.add(deviceRadio, height: 18, width: 390, gapAfter: 2)
        location.add(manualRadio, height: 18, width: 390, gapAfter: 6)
        placeField = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 22))
        placeField.placeholderString = "City or area, country"
        placeField.target = self
        placeField.action = #selector(findPlace)
        let find = NSButton(title: "Find", target: self, action: #selector(findPlace))
        placeRow = SettingsFieldRow(field: placeField, buttons: [find])
        location.add(placeRow, height: 22, gapAfter: 6)
        placeStatus = location.addNote("")
        location.addNote("A station is the provider's nearest, so the menu names it rather than claiming your street.",
                         tip: "With this Mac's location, the app asks macOS for a fix and the provider answers with its nearest city or station. Typing a place searches for one instead.")

        // MARK: AQI Alert
        let alerts = pane("AQI Alert")
        alertCheck = NSButton(checkboxWithTitle: "Tell me when the AQI goes over", target: self, action: #selector(alertsToggled(_:)))
        thresholdField = NSTextField(frame: NSRect(x: 0, y: 0, width: 54, height: 22))
        thresholdField.alignment = .center
        thresholdField.target = self
        thresholdField.action = #selector(thresholdEdited(_:))
        alertStepper = NSStepper(frame: NSRect(x: 0, y: 0, width: 19, height: 22))
        alertStepper.minValue = 10
        alertStepper.maxValue = 300
        alertStepper.increment = 10
        alertStepper.target = self
        alertStepper.action = #selector(thresholdStepped(_:))
        alerts.add(SettingsControlRow(leading: alertCheck, field: thresholdField, stepper: alertStepper), height: 24)

        lowCheck = NSButton(checkboxWithTitle: "and when it falls under", target: self, action: #selector(lowAlertsToggled(_:)))
        lowField = NSTextField(frame: NSRect(x: 0, y: 0, width: 54, height: 22))
        lowField.alignment = .center
        lowField.target = self
        lowField.action = #selector(lowThresholdEdited(_:))
        lowStepper = NSStepper(frame: NSRect(x: 0, y: 0, width: 19, height: 22))
        lowStepper.minValue = 0
        lowStepper.maxValue = 300
        lowStepper.increment = 10
        lowStepper.target = self
        lowStepper.action = #selector(lowThresholdStepped(_:))
        alerts.add(SettingsControlRow(leading: lowCheck, field: lowField, stepper: lowStepper), height: 24, gapAfter: 10)
        alerts.addNote("A banner when the air goes over the first number, and, if ticked, when it falls under the second.",
                       tip: "It appears top right on the screen you are using, stays about 12 seconds, closes with its cross, and opens the menu when clicked. It stays quiet while the reading stays on the same side, and never repeats within 15 minutes. The menu row switches both alerts off and on.")

        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width + 32, height: 320),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Halo AQI Settings"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = tabView
        window = win
        tabView.selectTabViewItem(at: 0)
        resize()
    }

    /// Every page is the same size, and the window is exactly that size plus the tab view's own border, so no
    /// page can be placed at a different point from its neighbours. The pages are plain views with explicit
    /// frames, so their rows start at the same top-left corner whatever the tab view does with them.
    private func resize() {
        guard let win = window, let tabView = tabView else { return }
        let pageWidth = width + 32
        var pageHeight: CGFloat = 200
        for pane in panes { pageHeight = max(pageHeight, pane.page.contentHeight) }
        for pane in panes {
            pane.page.frame = NSRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
            pane.page.needsLayout = true
            pane.page.layoutSubtreeIfNeeded()
        }

        // Measure the border instead of assuming a number for it, so this holds on any macOS version.
        let probe = NSSize(width: pageWidth + 240, height: pageHeight + 480)
        tabView.frame = NSRect(origin: .zero, size: probe)
        let bezelWidth = max(0, probe.width - tabView.contentRect.width)
        let bezelHeight = max(0, probe.height - tabView.contentRect.height)

        let size = NSSize(width: pageWidth + bezelWidth, height: pageHeight + bezelHeight)
        if win.contentView?.frame.size != size {
            win.setContentSize(size)
            tabView.frame = NSRect(origin: .zero, size: size)
        }
    }

    // MARK: showing current state

    private func sync() {
        let current = owner.provider
        for p in Provider.allCases {
            providerRadios[p]?.state = p == current ? .on : .off
            keyStatus[p]?.stringValue = owner.hasKey(p) ? "A key is saved." : "No key saved yet."
        }
        deviceRadio.state = manualChosen ? .off : .on
        manualRadio.state = manualChosen ? .on : .off
        if let page = panes.first(where: { $0.item.label == "Location" })?.page {
            page.setHidden(placeRow, !manualChosen)
            page.setHidden(placeStatus, !manualChosen)
            if manualChosen {
                if let p = owner.savedPlace, owner.mode == .manual {
                    if placeField.stringValue.isEmpty { placeField.stringValue = p.name }
                    page.setNote(placeStatus, "Using: \(p.name)")
                } else {
                    page.setNote(placeStatus, "This Mac's location is still used until you press Find and pick a place.")
                }
            }
        }
        if let i = DisplayStyle.allCases.firstIndex(of: owner.style) { stylePopup.selectItem(at: i) }
        weatherCheck.state = owner.showWeather ? .on : .off
        leadCheck.state = owner.showFeelsLikeAsMain ? .on : .off
        leadCheck.isEnabled = owner.showWeather
        rainCheck.state = owner.rainInstead ? .on : .off
        rainCheck.isEnabled = owner.showWeather
        for ink in BarInk.allCases { barInkRadios[ink]?.state = owner.barInk == ink ? .on : .off }
        if let i = BarOrder.allCases.firstIndex(of: owner.barOrder) { orderPopup.selectItem(at: i) }
        if let i = TrendRange.allCases.firstIndex(of: owner.trendRange) { trendPopup.selectItem(at: i) }
        alertCheck.state = owner.alertsOn ? .on : .off
        thresholdField.stringValue = "\(owner.alertThreshold)"
        thresholdField.isEnabled = owner.alertsOn
        alertStepper.integerValue = owner.alertThreshold
        alertStepper.isEnabled = owner.alertsOn
        lowCheck.state = owner.alertLowOn ? .on : .off
        lowField.stringValue = "\(owner.alertLow)"
        lowField.isEnabled = owner.alertsOn && owner.alertLowOn
        lowStepper.integerValue = owner.alertLow
        lowStepper.isEnabled = owner.alertsOn && owner.alertLowOn
        if let page = panes.first(where: { $0.item.label == "General" })?.page {
            page.setNote(updateStatus, owner.updateSummary)
        }
        updateCheck.isEnabled = !owner.updateCheckInFlight
        syncLogin()
        resize()
    }

    // MARK: actions

    @objc private func providerPicked(_ sender: NSButton) {
        if let raw = sender.identifier?.rawValue, let p = Provider(rawValue: raw) { owner.chooseProvider(p) }
        sync()
    }

    @objc private func saveKey(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let p = Provider(rawValue: raw), let f = keyFields[p] else { return }
        owner.saveKey(p, f.stringValue)
        f.stringValue = ""
        sync()
    }

    @objc private func removeKey(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let p = Provider(rawValue: raw) else { return }
        owner.removeKey(p)
        sync()
    }

    @objc private func locationPicked(_ sender: NSButton) {
        manualChosen = sender === manualRadio
        if manualChosen {
            // A place saved earlier can be used right away. Otherwise Mac location stays in use until Find succeeds.
            if owner.savedPlace != nil { owner.mode = .manual; owner.useSavedPlace() }
        } else {
            owner.useDeviceLocation()
        }
        sync()
    }

    @objc private func findPlace() {
        setPlaceStatus("Searching…")
        owner.findPlace(placeField.stringValue) { [weak self] message in
            guard let self = self else { return }
            self.setPlaceStatus(message)
        }
    }

    private func setPlaceStatus(_ text: String) {
        guard let page = panes.first(where: { $0.item.label == "Location" })?.page else { return }
        page.setNote(placeStatus, text)
        resize()
    }

    @objc private func trendPicked() {
        let i = trendPopup.indexOfSelectedItem
        guard TrendRange.allCases.indices.contains(i) else { return }
        owner.trendRange = TrendRange.allCases[i]
        owner.refreshHeader()
    }

    @objc private func alertsToggled(_ sender: NSButton) {
        owner.alertsOn = sender.state == .on
        sync()
    }

    @objc private func thresholdStepped(_ sender: NSStepper) {
        owner.alertThreshold = sender.integerValue
        sync()
    }

    @objc private func thresholdEdited(_ sender: NSTextField) {
        owner.alertThreshold = sender.integerValue
        sync()
    }

    @objc private func checkUpdatesNow() {
        owner.checkForUpdatesNow()
        sync()
    }

    /// The app asks for this when an update check comes back, so the pane reflects it.
    func refresh() { sync() }

    @objc private func lowAlertsToggled(_ sender: NSButton) {
        owner.alertLowOn = sender.state == .on
        sync()
    }

    @objc private func lowThresholdStepped(_ sender: NSStepper) {
        owner.alertLow = sender.integerValue
        sync()
    }

    @objc private func lowThresholdEdited(_ sender: NSTextField) {
        owner.alertLow = sender.integerValue
        sync()
    }

    // MARK: open at login (macOS 13 or newer)

    /// Whether he wants the app to open at login, and where it lived when macOS last agreed. macOS owns the
    /// registration itself; these are only here to put it back after the app is renamed or moved, which is what an
    /// update from an older, differently named build does.
    private var loginWanted: Bool {
        get { UserDefaults.standard.bool(forKey: "loginWanted") }
        set { UserDefaults.standard.set(newValue, forKey: "loginWanted") }
    }

    private var loginPath: String {
        get { UserDefaults.standard.string(forKey: "loginPath") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "loginPath") }
    }

    private func syncLogin() {
        if #available(macOS 13.0, *) {
            var st = SMAppService.mainApp.status
            let here = Bundle.main.bundlePath
            if st == .enabled || st == .requiresApproval {
                loginWanted = true
                loginPath = here
                UserDefaults.standard.removeObject(forKey: "loginRepairFailed")
            } else if loginWanted && loginPath != here && (st == .notRegistered || st == .notFound) {
                // He had it on and the app has moved or been renamed since. Ask macOS for it again, once.
                try? owner.setLoginItem(true)
                st = SMAppService.mainApp.status
                if st == .enabled || st == .requiresApproval {
                    loginPath = here
                    UserDefaults.standard.removeObject(forKey: "loginRepairFailed")
                } else {
                    UserDefaults.standard.set(true, forKey: "loginRepairFailed")
                }
            }
            loginCheck.isEnabled = true
            loginCheck.state = (st == .enabled || st == .requiresApproval) ? .on : .off
            switch st {
            case .requiresApproval:
                setLoginStatus("macOS needs your OK: System Settings > General > Login Items, then allow Halo AQI.")
            case .notFound:
                setLoginStatus("macOS has a record for an older copy of Halo AQI. Open System Settings > General > "
                    + "Login Items, remove Halo AQI there, then tick this box again.")
            default:
                if loginWanted, let why = owner.loginBlocker() {
                    setLoginStatus(why)
                } else if loginWanted && UserDefaults.standard.bool(forKey: "loginRepairFailed") {
                    setLoginStatus("macOS dropped the login item when the app was updated. Open System Settings > "
                        + "General > Login Items, remove Halo AQI there, then tick this box again.")
                } else {
                    setLoginStatus("Starts in the menu bar each time you log in to this Mac.")
                }
            }
        } else {
            loginCheck.isEnabled = false
            loginCheck.state = .off
            setLoginStatus("Needs macOS 13 or newer. On older macOS, add the app in System Settings > Users & Groups > Login Items.")
        }
    }

    private func setLoginStatus(_ text: String) {
        guard let page = panes.first(where: { $0.item.label == "General" })?.page else { return }
        page.setNote(loginStatus, text)
    }

    @objc private func weatherToggled(_ sender: NSButton) {
        owner.showWeather = sender.state == .on
        sync()
    }

    @objc private func leadToggled(_ sender: NSButton) {
        owner.showFeelsLikeAsMain = sender.state == .on
        sync()
    }

    @objc private func rainToggled(_ sender: NSButton) {
        owner.rainInstead = sender.state == .on
        sync()
    }

    @objc private func orderPicked() {
        let i = orderPopup.indexOfSelectedItem
        if BarOrder.allCases.indices.contains(i) { owner.barOrder = BarOrder.allCases[i] }
        sync()
    }

    @objc private func barInkPicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let ink = BarInk(rawValue: raw) else { return }
        owner.barInk = ink
        sync()
    }

    @objc private func loginToggled(_ sender: NSButton) {
        if #available(macOS 13.0, *) {
            let want = sender.state == .on
            // Asked from a temporary copy or a disk image, macOS refuses with "Operation not permitted" and no
            // reason at all. Say the reason first instead, and leave the box as macOS has it.
            if want, let why = owner.loginBlocker() {
                syncLogin()
                setLoginStatus(why)
                resize()
                return
            }
            var failure: Error?
            if want {
                loginWanted = true
                loginPath = Bundle.main.bundlePath
                do { try owner.setLoginItem(true) } catch { failure = error }
            } else {
                loginWanted = false
                do { try owner.setLoginItem(false) } catch { failure = error }
            }
            syncLogin()
            // What macOS now says decides it, not whether a call threw: withdrawing an item that was never there
            // also throws, and that is not something to put in front of him.
            let st = SMAppService.mainApp.status
            let nowOn = (st == .enabled || st == .requiresApproval)
            if let failure = failure, nowOn != want {
                setLoginStatus(owner.loginErrorText(failure))
            } else {
                UserDefaults.standard.removeObject(forKey: "loginRepairFailed")
            }
            resize()
            return
        }
        syncLogin()
        resize()
    }

    @objc private func stylePicked() {
        let i = stylePopup.indexOfSelectedItem
        if DisplayStyle.allCases.indices.contains(i) { owner.style = DisplayStyle.allCases[i] }
    }

    func windowWillClose(_ notification: Notification) {}
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
