import Foundation
import CoreLocation

struct Runway: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Takeoff threshold (where you begin the takeoff roll).
    var thresholdLat: Double
    var thresholdLon: Double
    var elevationFt: Double
    /// TRUE heading of the departure direction (GPS course, not magnetic).
    var headingTrue: Double
    var lengthFt: Double

    var threshold: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: thresholdLat, longitude: thresholdLon)
    }

    struct Geometry {
        /// Distance from the aircraft to the departure end of the runway (the turnback target).
        var distanceToTargetFt: Double
        /// Runway remaining ahead of the aircraft, if it is still over the runway.
        var remainingAheadFt: Double?
    }

    /// If the heading is not yet known, the target is the threshold itself (conservative).
    func geometry(position p: CLLocationCoordinate2D, headingKnown: Bool) -> Geometry {
        let pos = Geo.enu(from: threshold, to: p)
        guard headingKnown else {
            return Geometry(distanceToTargetFt: hypot(pos.east, pos.north), remainingAheadFt: nil)
        }
        let h = headingTrue * .pi / 180
        let ux = sin(h), uy = cos(h)
        let along = pos.east * ux + pos.north * uy
        let endE = lengthFt * ux, endN = lengthFt * uy
        let dist = hypot(pos.east - endE, pos.north - endN)
        let remaining: Double? = (along >= -500 && along < lengthFt) ? lengthFt - max(0, along) : nil
        return Geometry(distanceToTargetFt: dist, remainingAheadFt: remaining)
    }
}

enum Geo {
    static let earthRadiusFt = 20_902_231.0

    /// Flat-earth east/north offset in feet (fine for the few miles we care about).
    static func enu(from o: CLLocationCoordinate2D, to p: CLLocationCoordinate2D) -> (east: Double, north: Double) {
        let dLat = (p.latitude - o.latitude) * .pi / 180
        let dLon = (p.longitude - o.longitude) * .pi / 180
        return (dLon * earthRadiusFt * cos(o.latitude * .pi / 180), dLat * earthRadiusFt)
    }

    static func coordinate(from o: CLLocationCoordinate2D, east: Double, north: Double) -> CLLocationCoordinate2D {
        let lat = o.latitude + (north / earthRadiusFt) * 180 / .pi
        let lon = o.longitude + (east / (earthRadiusFt * cos(o.latitude * .pi / 180))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    static func circularMeanDeg(_ angles: [Double]) -> Double {
        let s = angles.reduce(0) { $0 + sin($1 * .pi / 180) }
        let c = angles.reduce(0) { $0 + cos($1 * .pi / 180) }
        let m = atan2(s, c) * 180 / .pi
        return m < 0 ? m + 360 : m
    }
}
