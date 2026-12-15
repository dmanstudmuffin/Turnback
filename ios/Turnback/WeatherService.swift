import Foundation
import CoreLocation

/// Rough surface weather for where you are: nearest METAR (aviationweather.gov),
/// falling back to a weather-model estimate (Open-Meteo) if there is no station nearby.
/// Neither needs an API key. Fetch it on the ground: you may have no data in the air.
struct WeatherReport: Equatable {
    enum Source: String { case metar = "METAR", model = "Model" }

    var source: Source
    var stationID: String
    var stationName: String
    var distanceNM: Double?
    var observed: Date
    /// TRUE direction the wind is FROM. nil = variable.
    var windDirTrue: Double?
    var windSpeedKt: Double
    var gustKt: Double?
    var tempC: Double?
    var altimeterInHg: Double?
    var raw: String?

    var isCalm: Bool { windSpeedKt < 1 && (gustKt ?? 0) < 1 }

    var windText: String {
        if isCalm { return "Calm" }
        let dir = windDirTrue.map { String(format: "%03.0f°", $0) } ?? "VRB"
        let gust = gustKt.map { "G\(Int($0.rounded()))" } ?? ""
        return "\(dir) \(Int(windSpeedKt.rounded()))\(gust) kt"
    }

    func densityAltitudeFt(fieldElevationFt: Double) -> Double? {
        guard let t = tempC, let a = altimeterInHg else { return nil }
        let pressureAlt = fieldElevationFt + (29.92 - a) * 1000
        let isaTemp = 15 - 2 * pressureAlt / 1000
        return pressureAlt + 120 * (t - isaTemp)
    }

    /// Headwind component on departure for a runway TRUE heading. Negative = tailwind.
    /// Conservative: the less favourable of steady and gust is used, and a variable wind counts as a tailwind.
    func headwindComponent(runwayHeadingTrue h: Double) -> Double {
        if isCalm { return 0 }
        guard let dir = windDirTrue else { return -max(windSpeedKt, gustKt ?? 0) }
        let c = cos((dir - h) * .pi / 180)
        return [windSpeedKt, gustKt ?? windSpeedKt].map { $0 * c }.min() ?? 0
    }
}

enum WeatherService {
    static let maxMetarDistanceNM = 30.0

    /// `station`: the airport you are at; its own METAR is used if it has one.
    static func fetch(at c: CLLocationCoordinate2D, station: String? = nil) async throws -> WeatherReport {
        if let station, let m = try? await metar(ids: station, near: c) { return m }
        if let metar = try? await nearestMetar(at: c), (metar.distanceNM ?? .infinity) <= maxMetarDistanceNM {
            return metar
        }
        return try await modelWeather(at: c)
    }

    // MARK: METAR

    private struct LenientDouble: Decodable {
        let value: Double?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Double.self) { value = v }
            else if let s = try? c.decode(String.self) { value = Double(s) }   // "VRB" -> nil
            else { value = nil }
        }
    }

    private struct MetarDTO: Decodable {
        let icaoId: String
        let obsTime: Double?
        let temp: Double?
        let wdir: LenientDouble?
        let wspd: LenientDouble?
        let wgst: LenientDouble?
        let altim: Double?        // hPa
        let rawOb: String?
        let lat: Double
        let lon: Double
        let name: String?
    }

    static func nearestMetar(at c: CLLocationCoordinate2D) async throws -> WeatherReport? {
        let dLat = 0.6
        let dLon = 0.6 / max(0.2, cos(c.latitude * .pi / 180))
        var comps = URLComponents(string: "https://aviationweather.gov/api/data/metar")!
        comps.queryItems = [
            URLQueryItem(name: "bbox", value: String(format: "%.3f,%.3f,%.3f,%.3f",
                                                     c.latitude - dLat, c.longitude - dLon, c.latitude + dLat, c.longitude + dLon)),
            URLQueryItem(name: "format", value: "json"),
        ]
        return try await decodeNearest(try await get(comps.url!), to: c)
    }

    static func metar(ids: String, near c: CLLocationCoordinate2D) async throws -> WeatherReport? {
        var comps = URLComponents(string: "https://aviationweather.gov/api/data/metar")!
        comps.queryItems = [URLQueryItem(name: "ids", value: ids), URLQueryItem(name: "format", value: "json")]
        return try await decodeNearest(try await get(comps.url!), to: c)
    }

    private static func decodeNearest(_ data: Data, to c: CLLocationCoordinate2D) throws -> WeatherReport? {
        if data.isEmpty { return nil }   // no stations: API returns an empty body
        let metars = try JSONDecoder().decode([MetarDTO].self, from: data)
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let fresh = metars.filter { m in
            guard let t = m.obsTime else { return false }
            return Date().timeIntervalSince1970 - t < 3 * 3600
        }
        guard let best = fresh.min(by: {
            here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) <
            here.distance(from: CLLocation(latitude: $1.lat, longitude: $1.lon))
        }) else { return nil }
        let dist = here.distance(from: CLLocation(latitude: best.lat, longitude: best.lon)) / 1852
        let speed = best.wspd?.value ?? 0
        var dir = best.wdir?.value
        if speed == 0 { dir = 0 }
        return WeatherReport(source: .metar, stationID: best.icaoId, stationName: best.name ?? best.icaoId,
                             distanceNM: dist, observed: Date(timeIntervalSince1970: best.obsTime ?? 0),
                             windDirTrue: dir, windSpeedKt: speed, gustKt: best.wgst?.value,
                             tempC: best.temp, altimeterInHg: best.altim.map { $0 * 0.0295300 }, raw: best.rawOb)
    }

    // MARK: Open-Meteo fallback

    private struct ModelDTO: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double?
            let wind_speed_10m: Double?
            let wind_direction_10m: Double?
            let wind_gusts_10m: Double?
            let pressure_msl: Double?
        }
        let current: Current
    }

    static func modelWeather(at c: CLLocationCoordinate2D) async throws -> WeatherReport {
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", c.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", c.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl"),
            URLQueryItem(name: "wind_speed_unit", value: "kn"),
        ]
        let dto = try JSONDecoder().decode(ModelDTO.self, from: try await get(comps.url!)).current
        return WeatherReport(source: .model, stationID: "MODEL", stationName: "Open-Meteo estimate", distanceNM: nil,
                             observed: Date(), windDirTrue: dto.wind_direction_10m, windSpeedKt: dto.wind_speed_10m ?? 0,
                             gustKt: dto.wind_gusts_10m, tempC: dto.temperature_2m,
                             altimeterInHg: dto.pressure_msl.map { $0 * 0.0295300 }, raw: nil)
    }

    private static func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("TurnbackApp/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
