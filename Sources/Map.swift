// The world map with a route on it, drawn in braille dots.

import Foundation

/// A grid of braille dots, two wide and four high per character cell.
struct Dots {
    let cols: Int, rows: Int
    var width: Int { cols * 2 }
    var height: Int { rows * 4 }
    private var masks: [UInt32], styles: [Style]
    private static let bits: [[UInt32]] = [[0x01, 0x02, 0x04, 0x40], [0x08, 0x10, 0x20, 0x80]]

    init(_ cols: Int, _ rows: Int) {
        self.cols = cols; self.rows = rows
        masks = Array(repeating: 0, count: cols * rows)
        styles = Array(repeating: .plain, count: cols * rows)
    }

    /// The last dot in a cell decides its style. Dots outside the grid are ignored.
    mutating func set(_ x: Int, _ y: Int, _ style: Style) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let cell = (y / 4) * cols + x / 2
        masks[cell] |= Self.bits[x % 2][y % 4]
        styles[cell] = style
    }

    mutating func line(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ style: Style) {
        // Skip lines that are entirely off one side; zoomed in, most of the world is.
        if Swift.max(a.x, b.x) < 0 || Swift.max(a.y, b.y) < 0 || Swift.min(a.x, b.x) >= Double(width) || Swift.min(a.y, b.y) >= Double(height) { return }
        let steps = Swift.min(4000, Swift.max(1, Int(Swift.max(abs(b.x - a.x), abs(b.y - a.y)).rounded(.up))))
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            set(Int((a.x + (b.x - a.x) * t).rounded(.down)), Int((a.y + (b.y - a.y) * t).rounded(.down)), style)
        }
    }

    func draw(on c: inout Canvas, _ x: Int, _ y: Int) {
        for r in 0..<rows {
            for k in 0..<cols where masks[r * cols + k] != 0 {
                c.put(x + k, y + r, String(UnicodeScalar(0x2800 + masks[r * cols + k])!), styles[r * cols + k])
            }
        }
    }
}

private let coastline: [[(lon: Double, lat: Double)]] = {
    var value = [UInt8: Int]()
    for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-".utf8.enumerated() { value[c] = i }
    return coastlineData.utf8.split(separator: UInt8(ascii: "/")).map { outline in
        let v = outline.compactMap { value[$0] }
        return stride(from: 0, to: v.count - 3, by: 4).map { (Double(v[$0] * 64 + v[$0 + 1]) / 10 - 180, Double(v[$0 + 2] * 64 + v[$0 + 3]) / 10 - 90) }
    }
}()

/// Points on the shortest line over the globe, so long legs curve the way they do on a flight map.
func greatCircle(_ a: Place, _ b: Place) -> [(lon: Double, lat: Double)] {
    let r = Double.pi / 180, angle = kilometres(a, b) / 6371
    guard angle > 0.0001, angle < 3.14 else { return [(a.lon, a.lat), (b.lon, b.lat)] }
    func vector(_ p: Place) -> (Double, Double, Double) { (cos(p.lat * r) * cos(p.lon * r), cos(p.lat * r) * sin(p.lon * r), sin(p.lat * r)) }
    let u = vector(a), v = vector(b), n = Swift.max(8, Int(angle / r))
    return (0...n).map { i in
        let t = Double(i) / Double(n), p = sin((1 - t) * angle) / sin(angle), q = sin(t * angle) / sin(angle)
        let (x, y, z) = (p * u.0 + q * v.0, p * u.1 + q * v.1, p * u.2 + q * v.2)
        return (atan2(y, x) / r, atan2(z, (x * x + y * y).squareRoot()) / r)
    }
}

/// Which part of the world is visible: everything, or an area around the route.
struct MapView {
    let width: Double, height: Double
    private var lon = 10.0, lat = 12.0, dotsPerDegree: Double, squeeze = 1.0

    init(width: Int, height: Int, around stops: [Place]) {
        self.width = Double(width); self.height = Double(height)
        dotsPerDegree = Swift.min(self.width / 360, self.height / 136)
        guard let first = stops.first, MapView.fits(stops) else { return }
        let lons = stops.map { first.lon + MapView.turn($0.lon - first.lon) }, lats = stops.map(\.lat)
        lon = (lons.min()! + lons.max()!) / 2
        lat = (lats.min()! + lats.max()!) / 2
        squeeze = Swift.max(0.3, cos(lat * .pi / 180))   // keeps shapes right away from the equator
        let wide = Swift.max(8, lons.max()! - lons.min()!) * 1.4 * squeeze, high = Swift.max(5, lats.max()! - lats.min()!) * 1.5
        dotsPerDegree = Swift.max(dotsPerDegree, Swift.min(self.width / wide, self.height / high))
    }

    /// False if the route goes too far around the globe for zooming in to help.
    static func fits(_ stops: [Place]) -> Bool {
        guard let first = stops.first else { return false }
        let lons = stops.map { turn($0.lon - first.lon) }
        return lons.max()! - lons.min()! < 150
    }

    private static func turn(_ d: Double) -> Double { d - 360 * ((d + 180) / 360).rounded(.down) }

    func position(_ longitude: Double, _ latitude: Double) -> (x: Double, y: Double) {
        (width / 2 + MapView.turn(longitude - lon) * squeeze * dotsPerDegree, height / 2 - (latitude - lat) * dotsPerDegree)
    }
}

/// `progress` runs from 0 to 1 while the packet travels the route.
func drawMap(_ c: inout Canvas, x: Int, y: Int, w: Int, h: Int, stops: [Place], zoom: Bool, progress: Double) {
    guard w > 4, h > 2 else { return }
    var dots = Dots(w, h)
    let view = MapView(width: dots.width, height: dots.height, around: zoom ? stops : [])
    for outline in coastline {
        let points = outline.map { view.position($0.lon, $0.lat) }
        guard var last = points.last else { continue }
        // Islands of a few dots only clutter the map.
        if points.allSatisfy({ abs($0.x - last.x) < 4 && abs($0.y - last.y) < 4 }) { continue }
        for next in points {
            if abs(next.x - last.x) < view.width / 2 { dots.line(last, next, .faint) }   // not across the map's edge
            last = next
        }
    }

    dots.draw(on: &c, x, y)

    // The route: bright where the packet has been, plain ahead of it. It replaces the coast below it.
    var route = Dots(w, h)
    let legs = zip(stops, stops.dropFirst()).map { (km: kilometres($0, $1), points: greatCircle($0, $1)) }
    let total = legs.reduce(0) { $0 + $1.km }, travelled = total * progress
    var done = 0.0, packet: (x: Double, y: Double)?
    for leg in legs {
        let steps = Double(leg.points.count - 1)
        for (i, (a, b)) in zip(leg.points, leg.points.dropFirst()).enumerated() {
            let from = view.position(a.lon, a.lat), to = view.position(b.lon, b.lat)
            let passed = done + leg.km * Double(i) / steps <= travelled
            if abs(to.x - from.x) < view.width / 2 { route.line(from, to, Style(fg: 36, bold: passed)) }
            if passed { packet = from }
        }
        done += leg.km
    }
    if progress >= 1, let end = stops.last { packet = view.position(end.lon, end.lat) }
    route.draw(on: &c, x, y)

    // Names next to the stops, where there is room: the two ends first, then the rest in order.
    var taken = Set<Int>(), named = Set<String>()
    func cell(_ p: Place) -> (x: Int, y: Int)? {
        let q = view.position(p.lon, p.lat)
        guard q.x >= 0, q.y >= 0, q.x < view.width, q.y < view.height else { return nil }
        return (Int(q.x) / 2, Int(q.y) / 4)
    }
    for s in stops { if let q = cell(s) { taken.insert(q.y * w + q.x) } }
    for i in (stops.count > 1 ? [stops.count - 1, 0] : [0]) + Array(stops.indices.dropFirst().dropLast()) where stops.indices.contains(i) {
        guard let q = cell(stops[i]) else { continue }
        c.put(x + q.x, y + q.y, "●", Style(fg: 35, bold: true))
        let name = (stops[i].approximate ? "~" : "") + stops[i].city, n = name.count
        if named.contains(name) { continue }
        for (left, row) in [(q.x + 2, q.y), (q.x - n - 1, q.y), (q.x - n / 2, q.y + 1), (q.x - n / 2, q.y - 1)] {
            guard left >= 0, left + n <= w, row >= 0, row < h, (left - 1...left + n).allSatisfy({ !taken.contains(row * w + $0) }) else { continue }
            c.put(x + left, y + row, name, .strong)
            named.insert(name)
            for k in left..<left + n { taken.insert(row * w + k) }
            break
        }
    }
    if let p = packet, stops.count > 1, p.x >= 0, p.y >= 0, p.x < view.width, p.y < view.height {
        c.put(x + Int(p.x) / 2, y + Int(p.y) / 4, "◆", Style(fg: 33, bold: true))
    }
}
