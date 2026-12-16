import Foundation
import CoreLocation
import CoreMotion

/// Fuses EFIS (Wi-Fi GDL90), phone GPS and phone barometer, detects the runway,
/// and decides LAND AHEAD vs TURNBACK POSSIBLE.
@MainActor
final class FlightMonitor: NSObject, ObservableObject {
    enum AltSource: String {
        case efis = "EFIS pressure alt", extGPS = "EFIS/sim GPS alt", baro = "Phone baro", gps = "Phone GPS alt"
    }

    // Live state
    @Published private(set) var location: CLLocation?
    @Published private(set) var positionSource = "Phone GPS"
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var baroAvailable = CMAltimeter.isRelativeAltitudeAvailable()
    @Published private(set) var armed = false
    @Published private(set) var airborne = false
    @Published private(set) var simulating = false
    @Published private(set) var activeRunway: Runway?
    @Published private(set) var headingKnown = false
    /// True when the far end of the runway is estimated (runway not surveyed in the database).
    @Published private(set) var runwayEndEstimated = false
    @Published private(set) var armedAutomatically = false
    @Published private(set) var aglFt: Double?
    @Published private(set) var altitudeSource: AltSource?
    @Published private(set) var climbFPM: Double?
    @Published private(set) var result: TurnbackResult?
    @Published private(set) var status: TurnbackStatus = .notArmed
    @Published private(set) var distanceToRunwayEndFt: Double?
    @Published private(set) var runwayRemainingAheadFt: Double?
    @Published private(set) var lastCapturedRunway: Runway?

    // Airport / runway detection
    @Published private(set) var nearbyAirport: DBAirport?
    @Published private(set) var nearbyRunways: [RunwayDirection] = []
    @Published private(set) var databaseLoaded = false

    // EFIS
    @Published private(set) var efis = EFISData()
    @Published private(set) var measuredHeadwindKt: Double?

    // Turn-loss measurement
    @Published private(set) var measuring = false
    @Published private(set) var measuredLossFt: Double = 0

    /// Headwind component on departure from weather (or set by hand). Negative = tailwind.
    @Published var headwindKt: Double = 0 { didSet { if headwindKt != oldValue { recompute() } } }

    // Weather
    @Published private(set) var weather: WeatherReport?
    @Published private(set) var weatherStatus: String?
    @Published private(set) var weatherLoading = false
    /// When on, the headwind component comes from the weather (and, in flight, the EFIS-measured wind).
    @Published var autoWind = true { didSet { applyAutoWind() } }
    private var weatherTimer: Timer?
    private var weatherRequested = false
    private var weatherStation: String?

    let settings: SettingsStore
    private let manager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let callouts = Callouts()
    private let efisLink = EFISLink()
    private var efisRunning = false
    private var lastProcessedOwnship: Date?
    private var phoneLocation: CLLocation?

    private var baroRawFt: Double?
    private var altOffsets: [AltSource: Double] = [:]
    private var aglHistory: [(Date, Double)] = []
    private var speedHistory: [(Date, Double)] = []
    private var headingSamples: [Double] = []
    private var isNewCapture = false
    private var measureStartAltFt: Double?
    private var rollStart: CLLocationCoordinate2D?
    private var lastStopped: Date?
    private var lastAirportCheck = Date.distantPast

    // Simulation
    private var simTimer: Timer?
    private var simDistFt = 0.0, simAltFt = 0.0, simGSKt = 0.0, simIASKt = 0.0

    init(settings: SettingsStore) {
        self.settings = settings
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .airborne
    }

    func start() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        weatherTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshWeather() }
        }
        Task {
            await RunwayDatabase.shared.load()
            databaseLoaded = RunwayDatabase.shared.loaded
            if let loc = location { updateNearbyAirport(loc, force: true) }
        }
        configureEFIS()
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                let ft = data.relativeAltitude.doubleValue * 3.28084
                MainActor.assumeIsolated { self?.baroUpdate(ft) }
            }
        }
    }

    // MARK: - EFIS

    func configureEFIS() {
        efisLink.sendDiscovery = settings.efisDiscovery
        efisLink.targetIP = settings.efisTargetIP
        if settings.efisEnabled && !efisRunning {
            efisLink.onUpdate = { [weak self] d in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.efisUpdate(d) } }
            }
            efisLink.start()
            efisRunning = true
        } else if !settings.efisEnabled && efisRunning {
            efisLink.stop()
            efisRunning = false
            efis = EFISData()
        }
    }

    var efisActive: Bool { settings.efisEnabled && efis.connected }

    private func efisUpdate(_ d: EFISData) {
        efis = d
        guard !simulating, d.ownshipFresh, d.lastOwnship != lastProcessedOwnship,
              let lat = d.latitude, let lon = d.longitude else { return }
        lastProcessedOwnship = d.lastOwnship
        let altM = (d.geoAltFt ?? phoneLocation.map { $0.altitude * 3.28084 } ?? 0) / 3.28084
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), altitude: altM,
                             horizontalAccuracy: 10, verticalAccuracy: d.geoAltFt != nil ? 15 : -1,
                             course: d.trackTrue ?? -1, speed: (d.groundspeedKt ?? -1.94384) / 1.94384,
                             timestamp: Date())
        positionSource = "EFIS/sim GPS"
        process(loc)
    }

    private var efisPositionActive: Bool {
        settings.efisEnabled && efis.ownshipFresh && efis.latitude != nil
    }

    // MARK: - Derived values

    var groundspeedKt: Double? {
        guard let s = location?.speed, s >= 0 else { return nil }
        return s * 1.94384
    }

    var iasKt: Double? { settings.efisEnabled && efis.ahrsFresh ? efis.iasKt : nil }

    /// Headwind actually used in flight: in Auto, the worse of weather and EFIS-measured wind.
    var effectiveHeadwindKt: Double {
        if autoWind, let m = measuredHeadwindKt { return min(headwindKt, m) }
        return headwindKt
    }

    /// Runway the planning numbers are for: armed runway, else a saved one here, else the
    /// wind-favoured runway of the airport you are at, else the selected saved runway.
    var planningRunway: Runway? {
        if let r = activeRunway { return r }
        if let here = location?.coordinate {
            let near = settings.runways.filter { r in
                let o = Geo.enu(from: r.threshold, to: here); return hypot(o.east, o.north) < 3 * 6076
            }
            if let sel = near.first(where: { $0.id == settings.selectedRunwayID }) ?? near.first { return sel }
        }
        if let d = likelyRunway {
            return d.makeRunway(rollStart: d.threshold ?? location?.coordinate,
                                fallbackHeading: d.identHeading)
        }
        return settings.selectedRunway
    }

    /// The wind-favoured runway at the nearby airport.
    var likelyRunway: RunwayDirection? {
        guard !nearbyRunways.isEmpty else { return nil }
        guard let w = weather, !w.isCalm else { return nearbyRunways.max { $0.lengthFt < $1.lengthFt } }
        return nearbyRunways.max { a, b in
            let ha = RunwayDatabase.heading(of: a)?.value ?? 0, hb = RunwayDatabase.heading(of: b)?.value ?? 0
            return w.headwindComponent(runwayHeadingTrue: ha) < w.headwindComponent(runwayHeadingTrue: hb)
        }
    }

    var planningElevationFt: Double {
        planningRunway?.elevationFt ?? (location.map { $0.altitude * 3.28084 } ?? 0)
    }

    func densityAltitude(atElevation elev: Double) -> Double {
        weather?.densityAltitudeFt(fieldElevationFt: elev) ?? elev
    }

    /// Current altitude MSL: runway elevation + height when armed, otherwise the best live source
    /// (EFIS pressure altitude, EFIS/sim GPS altitude, then phone GPS).
    var altitudeMSLFt: Double? {
        if armed, let a = aglFt { return a + fieldElevationFt }
        if settings.efisEnabled, efis.ownshipFresh {
            if let pa = efis.pressureAltFt { return pa }
            if let g = efis.geoAltFt { return g }
        }
        if let loc = location, loc.verticalAccuracy >= 0 { return loc.altitude * 3.28084 }
        return nil
    }

    /// Elevation used to turn heights above the runway into MSL altitudes.
    var fieldElevationFt: Double { activeRunway?.elevationFt ?? planningElevationFt }

    var planningDensityAltitudeFt: Double { densityAltitude(atElevation: planningElevationFt) }

    var windHeadingTrue: Double? {
        if let r = activeRunway { return headingKnown ? r.headingTrue : nil }
        return planningRunway?.headingTrue
    }

    var planningRunwayLengthFt: Double { planningRunway?.lengthFt ?? 0 }

    var plannedTurnback: TurnbackCalculator.PlannedWindow? {
        TurnbackCalculator.plannedTurnback(profile: settings.profile, headwindKt: headwindKt,
                                           fieldElevationFt: planningDensityAltitudeFt,
                                           runwayLengthFt: planningRunwayLengthFt)
    }

    // MARK: - Arming

    func arm(runway: Runway) {
        arm(runway, headingKnown: true, estimated: false, newCapture: false, auto: false)
    }

    /// Arm on a database runway (from the list of runways at this airport).
    func arm(direction d: RunwayDirection) {
        guard let rw = d.makeRunway(rollStart: location?.coordinate, fallbackHeading: d.identHeading) else { return }
        arm(rw, headingKnown: d.exact || d.headingTrue != nil, estimated: !d.exact, newCapture: !d.exact, auto: false)
    }

    /// Capture the runway from where you are lined up. Heading is learned from GPS during the takeoff roll.
    @discardableResult
    func armCapturingRunway(name: String, lengthFt: Double) -> Bool {
        guard let loc = location, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 50 else { return false }
        let rw = Runway(name: name.isEmpty ? "Captured" : name,
                        thresholdLat: loc.coordinate.latitude, thresholdLon: loc.coordinate.longitude,
                        elevationFt: loc.altitude * 3.28084, headingTrue: 0, lengthFt: lengthFt)
        arm(rw, headingKnown: false, estimated: false, newCapture: true, auto: false)
        return true
    }

    private func arm(_ rw: Runway, headingKnown known: Bool, estimated: Bool, newCapture: Bool, auto: Bool) {
        activeRunway = rw
        headingKnown = known
        runwayEndEstimated = estimated
        isNewCapture = newCapture
        if newCapture && known { lastCapturedRunway = rw }
        armedAutomatically = auto
        altOffsets = [:]
        for (src, v) in altitudeReadings() { altOffsets[src] = v }     // height zero = here
        aglHistory = []
        measuredHeadwindKt = nil
        headingSamples = []
        airborne = false
        armed = true
        status = .onGround
        callouts.enabled = settings.calloutsEnabled
        applyAutoWind()
        let prefix = auto ? "Runway \(spokenIdent(rw.name))." : "Armed."
        if let planned = plannedTurnback {
            let msl = ((planned.floorFt + rw.elevationFt) / 10).rounded(.up) * 10
            callouts.say("\(prefix) Turnback altitude \(Int(msl)) feet.")
        } else {
            callouts.say("\(prefix) No turnback on this departure.")
        }
        recompute()
    }

    private func spokenIdent(_ name: String) -> String {
        let ident = name.split(separator: " ").last.map(String.init) ?? name
        return ident.map { c -> String in
            switch c { case "L": return " left"; case "R": return " right"; case "C": return " center"; default: return "\(c) " }
        }.joined().trimmingCharacters(in: .whitespaces)
    }

    func disarm() {
        stopSimulation()
        armed = false
        airborne = false
        armedAutomatically = false
        activeRunway = nil
        result = nil
        aglFt = nil
        climbFPM = nil
        measuredHeadwindKt = nil
        distanceToRunwayEndFt = nil
        runwayRemainingAheadFt = nil
        status = .notArmed
    }

    // MARK: - Turn loss measurement (fly at a safe altitude!)

    func startMeasurement() {
        measureStartAltFt = altitudeReadings().first?.1
        measuredLossFt = 0
        measuring = true
        callouts.enabled = settings.calloutsEnabled
        callouts.say("Measuring")
    }

    func stopMeasurement() -> Double {
        measuring = false
        callouts.say("Lost \(Int(measuredLossFt)) feet")
        return measuredLossFt
    }

    private func updateMeasurement() {
        guard measuring, let start = measureStartAltFt, let now = altitudeReadings().first?.1 else { return }
        measuredLossFt = max(measuredLossFt, start - now)
    }

    // MARK: - Altitude

    /// Available raw altitudes, best first.
    private func altitudeReadings() -> [(AltSource, Double)] {
        var r: [(AltSource, Double)] = []
        if settings.efisEnabled, efis.ownshipFresh, let pa = efis.pressureAltFt { r.append((.efis, pa)) }
        if settings.efisEnabled, efis.ownshipFresh, let g = efis.geoAltFt { r.append((.extGPS, g)) }
        if let b = baroRawFt { r.append((.baro, b)) }
        if let loc = phoneLocation, loc.verticalAccuracy >= 0 { r.append((.gps, loc.altitude * 3.28084)) }
        return r
    }

    /// Height above the runway from the best source that has a zero reference. Sources that appear
    /// later (e.g. EFIS connects after arming) are calibrated against the current height.
    private func currentAGL() -> Double? {
        if simulating { return simAltFt }
        let readings = altitudeReadings()
        guard let best = readings.first(where: { altOffsets[$0.0] != nil }), let off = altOffsets[best.0] else {
            return nil
        }
        let src = best.0
        let agl = best.1 - off
        for (s, v) in readings where altOffsets[s] == nil { altOffsets[s] = v - agl }
        altitudeSource = src
        return agl
    }

    // MARK: - Sensor input

    private func baroUpdate(_ ft: Double) {
        baroRawFt = ft
        updateMeasurement()
        if armed && !simulating { recompute() }
    }

    fileprivate func ingestPhone(_ loc: CLLocation) {
        phoneLocation = loc
        guard !simulating, !efisPositionActive else { return }
        positionSource = "Phone GPS"
        process(loc)
    }

    private func process(_ loc: CLLocation) {
        location = loc
        updateMeasurement()
        if !weatherRequested { refreshWeather() }
        updateNearbyAirport(loc)

        let now = Date()
        let speedKt = loc.speed >= 0 ? loc.speed * 1.94384 : 0
        speedHistory.append((now, speedKt))
        speedHistory.removeAll { now.timeIntervalSince($0.0) > 6 }
        if speedKt < 5 { rollStart = loc.coordinate; lastStopped = now }

        if !armed { detectTakeoffRoll(loc, speedKt: speedKt) }
        guard armed, var rwy = activeRunway else { return }

        // Learn runway heading from GPS course during the takeoff roll.
        if !headingKnown, speedKt > 25, loc.course >= 0 {
            headingSamples.append(loc.course)
            if headingSamples.count >= 4 {
                rwy.headingTrue = Geo.circularMeanDeg(headingSamples)
                activeRunway = rwy
                headingKnown = true
                if isNewCapture { lastCapturedRunway = rwy }
                applyAutoWind()
            }
        }
        let agl = currentAGL()
        if !airborne, let a = agl, (speedKt > 40 && a > 50) || a > 150 { airborne = true }

        // Landed: disarm, ready to auto-arm on the next takeoff.
        if airborne, speedKt < 25, let a = agl, a < 100 { disarm(); return }

        // Measured wind along track: EFIS true airspeed minus groundspeed.
        if airborne, settings.efisEnabled, efis.ahrsFresh, let tas = efis.tasKt, tas > 30 {
            let sample = tas - speedKt
            measuredHeadwindKt = measuredHeadwindKt.map { $0 * 0.85 + sample * 0.15 } ?? sample
        }
        recompute()
    }

    // MARK: - Runway detection

    private func updateNearbyAirport(_ loc: CLLocation, force: Bool = false) {
        guard databaseLoaded, force || Date().timeIntervalSince(lastAirportCheck) > 10 else { return }
        lastAirportCheck = Date()
        let found = RunwayDatabase.shared.nearestAirport(to: loc.coordinate, maxNM: 3)?.airport
        if found?.i != nearbyAirport?.i {
            nearbyAirport = found
            nearbyRunways = found.map(RunwayDatabase.directions(of:)) ?? []
            if let id = found?.i, id != weatherStation { weatherStation = id; refreshWeather(force: true) }
            applyAutoWind()
        }
    }

    /// Auto-arm: accelerating through 30 kt on a runway, having been stopped or taxiing slowly within 2 minutes.
    private func detectTakeoffRoll(_ loc: CLLocation, speedKt: Double) {
        guard settings.autoArm, !simulating, speedKt > 30, speedKt < 100, loc.course >= 0,
              let ap = nearbyAirport, let stopped = lastStopped, Date().timeIntervalSince(stopped) < 120,
              let oldest = speedHistory.first, speedKt > oldest.1 + 5 else { return }
        // Must be near field elevation (GPS), so an approach or go-around never arms.
        if loc.verticalAccuracy >= 0, loc.altitude * 3.28084 - ap.e > 200 { return }
        guard let dir = RunwayDatabase.match(position: loc.coordinate, courseTrue: loc.course, in: ap),
              var rw = dir.makeRunway(rollStart: rollStart, fallbackHeading: loc.course) else { return }
        var estimated = !dir.exact
        // Prefer a saved (verified) runway that matches.
        if let saved = settings.runways.first(where: { s in
            let o = Geo.enu(from: s.threshold, to: rw.threshold)
            return hypot(o.east, o.north) < 1000 && RunwayDatabase.angleDiff(s.headingTrue, rw.headingTrue) < 20
        }) { rw = saved; estimated = false }
        let known = !estimated || dir.headingTrue != nil
        arm(rw, headingKnown: known, estimated: estimated, newCapture: estimated, auto: true)
        // Height zero is the runway: we are on it now.
    }

    // MARK: - Decision

    private func recompute() {
        guard armed, let rwy = activeRunway else { status = .notArmed; return }
        let agl = currentAGL()
        aglFt = agl
        if let a = agl {
            let now = Date()
            aglHistory.append((now, a))
            aglHistory.removeAll { now.timeIntervalSince($0.0) > 8 }
            if efisActive, efis.ownshipFresh, let vs = efis.verticalSpeedFPM { climbFPM = vs }
            else if let first = aglHistory.first, now.timeIntervalSince(first.0) > 3 {
                climbFPM = (a - first.1) / now.timeIntervalSince(first.0) * 60
            }
        }
        guard airborne, let agl, let loc = location else {
            status = .onGround
            result = nil
            return
        }
        let geo = rwy.geometry(position: loc.coordinate, headingKnown: headingKnown)
        distanceToRunwayEndFt = geo.distanceToTargetFt
        runwayRemainingAheadFt = geo.remainingAheadFt

        let p = settings.profile
        var res = TurnbackCalculator.evaluate(distanceToTargetFt: geo.distanceToTargetFt, headwindKt: effectiveHeadwindKt,
                                              fieldElevationFt: densityAltitude(atElevation: rwy.elevationFt),
                                              aglFt: agl, profile: p)
        // Round the required altitude UP to the next 10 ft in MSL, so the display and the
        // decision agree: it turns green exactly when the altitude reaches the number shown.
        if res.possible {
            res.requiredAGLFt = ((res.requiredAGLFt + rwy.elevationFt) / 10).rounded(.up) * 10 - rwy.elevationFt
        }
        result = res

        var newStatus = TurnbackCalculator.status(aglFt: agl, result: res, previous: status)
        if newStatus != .turnbackOK, let rem = geo.remainingAheadFt, rem >= p.landingRunwayNeededFt {
            newStatus = .runwayAhead
        }
        announceTransition(from: status, to: newStatus)
        status = newStatus
    }

    private func announceTransition(from old: TurnbackStatus, to new: TurnbackStatus) {
        guard old != new else { return }
        if new == .turnbackOK {
            callouts.say("Turnback possible")
            callouts.haptic(.success)
        } else if old == .turnbackOK {
            callouts.say("Land ahead")
            callouts.haptic(.warning)
        } else if old == .runwayAhead, new == .landAhead || new == .approaching {
            callouts.say("Runway behind. Land ahead.")
            callouts.haptic(.warning)
        }
    }

    // MARK: - Weather

    func refreshWeather(force: Bool = false) {
        guard !weatherLoading || force,
              let c = location?.coordinate ?? activeRunway?.threshold ?? settings.selectedRunway?.threshold else { return }
        weatherRequested = true
        weatherLoading = true
        let station = nearbyAirport?.i
        Task {
            do {
                weather = try await WeatherService.fetch(at: c, station: station)
                weatherStatus = nil
                applyAutoWind()
                recompute()
            } catch {
                weatherStatus = weather == nil ? "Weather unavailable (no data connection?)" : "Refresh failed, showing last report"
            }
            weatherLoading = false
        }
    }

    func applyAutoWind() {
        guard autoWind, let w = weather, let h = windHeadingTrue else { return }
        headwindKt = w.headwindComponent(runwayHeadingTrue: h).rounded()
    }

    func setManualHeadwind(_ kt: Double) {
        autoWind = false
        headwindKt = kt
    }

    // MARK: - Ground simulation (for practice / checking setup on the ground)

    func startSimulation() {
        disarm()
        let base: Runway
        if let pr = planningRunway {
            base = pr
        } else {
            let c = location?.coordinate ?? CLLocationCoordinate2D(latitude: 39.0, longitude: -95.0)
            base = Runway(name: "Simulated", thresholdLat: c.latitude, thresholdLon: c.longitude,
                          elevationFt: 1000, headingTrue: 0, lengthFt: 4000)
        }
        simDistFt = 0; simAltFt = 0; simGSKt = 0; simIASKt = 0
        simulating = true
        arm(runway: base)
        simTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.simStep(dt: 1.0) }   // runs at 2x real time
        }
    }

    func stopSimulation() {
        simTimer?.invalidate()
        simTimer = nil
        simulating = false
    }

    private func simStep(dt: Double) {
        guard let rwy = activeRunway else { return }
        let p = settings.profile
        let da = densityAltitude(atElevation: rwy.elevationFt)
        if simAltFt <= 0 && simIASKt < p.climbKIAS * 0.85 {
            simIASKt += 5 * dt                          // takeoff roll
        } else {
            simIASKt = p.climbKIAS
            simAltFt += TurnbackCalculator.climbRate(profile: p, densityAltitudeFt: da + simAltFt) / 60 * dt
        }
        let tasKt = TurnbackCalculator.tas(ias: simIASKt, altitudeFt: da + simAltFt)
        simGSKt = max(0, tasKt - headwindKt)
        simDistFt += simGSKt * TurnbackCalculator.ftPerSecPerKt * dt

        let h = rwy.headingTrue * .pi / 180
        let c = Geo.coordinate(from: rwy.threshold, east: simDistFt * sin(h), north: simDistFt * cos(h))
        let loc = CLLocation(coordinate: c, altitude: (rwy.elevationFt + simAltFt) / 3.28084,
                             horizontalAccuracy: 5, verticalAccuracy: 5, course: rwy.headingTrue,
                             speed: simGSKt / 1.94384, timestamp: Date())
        process(loc)
        if simAltFt >= 2500 { stopSimulation() }
    }
}

extension FlightMonitor: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated { self.ingestPhone(last) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        MainActor.assumeIsolated { self.authorization = s }
    }
}
