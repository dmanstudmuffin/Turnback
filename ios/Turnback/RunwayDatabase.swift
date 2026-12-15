import Foundation
import CoreLocation

/// Bundled runway database (OurAirports, public domain), built into runways.json.
/// About half the world's runways have surveyed end coordinates ("exact"); the rest
/// have only length and identifier, and the start point is captured from the takeoff roll.
struct DBAirport: Decodable {
    let i: String          // ident (ICAO/GPS code)
    let n: String          // name
    let la: Double
    let lo: Double
    let e: Double          // elevation ft
    let r: [DBRunway]

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: la, longitude: lo) }
}

struct DBRunway: Decodable {
    let a: String          // low-end ident, e.g. "09"
    let b: String          // high-end ident, e.g. "27"
    let l: Double          // length ft
    let s: String?         // surface
    let p: [Double]?       // [aLat, aLon, bLat, bLon]
    let h: Double?         // true heading from the "a" end
    let ea: Double?
    let eb: Double?
}

/// One takeoff direction of a runway.
struct RunwayDirection: Identifiable, Equatable {
    var id: String { "\(airportID)-\(ident)" }
    let airportID: String
    let airportName: String
    let ident: String
    /// True heading if known (from surveyed ends or the database), else nil.
    let headingTrue: Double?
    /// Rough magnetic heading from the runway number (e.g. "27" -> 270).
    let identHeading: Double?
    let lengthFt: Double
    /// Start of the takeoff direction and the far end, when surveyed.
    let threshold: CLLocationCoordinate2D?
    let end: CLLocationCoordinate2D?
    let elevationFt: Double
    let surface: String

    var exact: Bool { threshold != nil && end != nil }
    var name: String { "\(airportID) \(ident)" }

    static func == (l: RunwayDirection, r: RunwayDirection) -> Bool { l.id == r.id }

    /// Build the app's Runway. For a non-surveyed runway, `rollStart` is used as the threshold.
    func makeRunway(rollStart: CLLocationCoordinate2D?, fallbackHeading: Double?) -> Runway? {
        if let t = threshold, let e = end {
            let v = Geo.enu(from: t, to: e)
            let hdg = atan2(v.east, v.north) * 180 / .pi
            return Runway(name: name, thresholdLat: t.latitude, thresholdLon: t.longitude, elevationFt: elevationFt,
                          headingTrue: hdg < 0 ? hdg + 360 : hdg, lengthFt: hypot(v.east, v.north))
        }
        guard let start = rollStart, let hdg = headingTrue ?? fallbackHeading else { return nil }
        return Runway(name: name, thresholdLat: start.latitude, thresholdLon: start.longitude,
                      elevationFt: elevationFt, headingTrue: hdg, lengthFt: lengthFt)
    }
}

final class RunwayDatabase: @unchecked Sendable {
    static let shared = RunwayDatabase()
    private(set) var airports: [DBAirport] = []
    private(set) var loaded = false

    func load() async {
        guard !loaded, let url = Bundle.main.url(forResource: "runways", withExtension: "json") else { return }
        let decoded: [DBAirport] = await Task.detached(priority: .utility) {
            (try? JSONDecoder().decode([DBAirport].self, from: Data(contentsOf: url))) ?? []
        }.value
        airports = decoded
        loaded = true
    }

    /// Nearest airport within `maxNM` of a position.
    func nearestAirport(to c: CLLocationCoordinate2D, maxNM: Double = 3) -> (airport: DBAirport, distanceNM: Double)? {
        let dLat = maxNM / 60
        var best: (DBAirport, Double)?
        for ap in airports where abs(ap.la - c.latitude) < dLat {
            let o = Geo.enu(from: c, to: ap.coordinate)
            let nm = hypot(o.east, o.north) / 6076.12
            if nm <= maxNM, nm < (best?.1 ?? .infinity) { best = (ap, nm) }
        }
        return best.map { (airport: $0.0, distanceNM: $0.1) }
    }

    static func directions(of ap: DBAirport) -> [RunwayDirection] {
        ap.r.flatMap { r -> [RunwayDirection] in
            let pa = r.p.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }
            let pb = r.p.map { CLLocationCoordinate2D(latitude: $0[2], longitude: $0[3]) }
            let hA = r.h, hB = r.h.map { ($0 + 180).truncatingRemainder(dividingBy: 360) }
            return [
                RunwayDirection(airportID: ap.i, airportName: ap.n, ident: r.a, headingTrue: hA, identHeading: identHeading(r.a),
                                lengthFt: r.l, threshold: pa, end: pb, elevationFt: r.ea ?? ap.e, surface: r.s ?? ""),
                RunwayDirection(airportID: ap.i, airportName: ap.n, ident: r.b, headingTrue: hB, identHeading: identHeading(r.b),
                                lengthFt: r.l, threshold: pb, end: pa, elevationFt: r.eb ?? ap.e, surface: r.s ?? ""),
            ]
        }
    }

    static func identHeading(_ ident: String) -> Double? {
        let digits = ident.prefix { $0.isNumber }
        if let n = Int(digits), (1...36).contains(n) { return Double(n * 10).truncatingRemainder(dividingBy: 360) }
        let compass: [String: Double] = ["N": 0, "NE": 45, "E": 90, "SE": 135, "S": 180, "SW": 225, "W": 270, "NW": 315]
        return compass[ident.uppercased()]
    }

    /// Best heading guess for a direction (true if known; the runway number is magnetic, so allow more slop).
    static func heading(of d: RunwayDirection) -> (value: Double, tolerance: Double)? {
        if let t = d.headingTrue { return (t, 25) }
        if let m = d.identHeading { return (m, 35) }
        return nil
    }

    /// The runway direction you are rolling on: position on a surveyed runway, or course matching the runway heading.
    static func match(position c: CLLocationCoordinate2D, courseTrue: Double, in ap: DBAirport) -> RunwayDirection? {
        let dirs = directions(of: ap)
        // 1. Surveyed runways: must be on the runway and aligned.
        var best: (RunwayDirection, Double)?
        for d in dirs {
            guard let t = d.threshold, let e = d.end else { continue }
            let v = Geo.enu(from: t, to: e), p = Geo.enu(from: t, to: c)
            let len = hypot(v.east, v.north); guard len > 100 else { continue }
            let ux = v.east / len, uy = v.north / len
            let along = p.east * ux + p.north * uy
            let cross = abs(p.east * uy - p.north * ux)
            let hdg = atan2(ux, uy) * 180 / .pi
            guard cross < 200, along > -300, along < len + 100, angleDiff(hdg, courseTrue) < 25 else { continue }
            if cross < (best?.1 ?? .infinity) { best = (d, cross) }
        }
        if let b = best { return b.0 }
        // 2. Not surveyed: match heading only. Parallel runways tie: choose the shorter (conservative).
        let candidates = dirs.filter { d in
            !d.exact && (heading(of: d).map { angleDiff($0.value, courseTrue) < $0.tolerance } ?? false)
        }
        return candidates.min { a, b in
            let da = angleDiff(heading(of: a)!.value, courseTrue), db = angleDiff(heading(of: b)!.value, courseTrue)
            return abs(da - db) < 5 ? a.lengthFt < b.lengthFt : da < db
        }
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs((a - b).truncatingRemainder(dividingBy: 360))
        return d > 180 ? 360 - d : d
    }
}
