import SwiftUI

struct FlyView: View {
    @EnvironmentObject var monitor: FlightMonitor
    @EnvironmentObject var settings: SettingsStore
    @State private var showArm = false

    var body: some View {
        VStack(spacing: 10) {
            if !settings.profile.turnLossVerified {
                Label("Turn loss not measured yet. Using the default \(Int(settings.profile.turnbackLossFt)) ft.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.bold()).foregroundStyle(.black)
                    .padding(8).frame(maxWidth: .infinity).background(.yellow, in: .rect(cornerRadius: 8))
            }
            if monitor.simulating {
                Text("SIMULATION").font(.footnote.bold()).padding(6)
                    .frame(maxWidth: .infinity).background(.purple, in: .rect(cornerRadius: 8))
            }

            StatusBanner()
            RunwayLine()

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    Tile(title: "ALTITUDE", value: fmt(monitor.altitudeMSLFt), unit: "ft MSL",
                         sub: monitor.aglFt.map { "\(fmt($0)) ft above runway" } ?? "not armed")
                    Tile(title: "NEED TO TURN", value: needText, unit: "ft MSL",
                         sub: monitor.result.flatMap { $0.possible ? "\(fmt(up10($0.requiredAGLFt))) ft AGL" : nil })
                    Tile(title: "TO RUNWAY END", value: monitor.distanceToRunwayEndFt.map { String(format: "%.2f", $0 / 6076.12) } ?? "--", unit: "nm")
                    Tile(title: "GROUNDSPEED", value: fmt(monitor.groundspeedKt), unit: "kt")
                    Tile(title: "IAS (EFIS)", value: fmt(monitor.iasKt), unit: "kt")
                    Tile(title: "CLIMB", value: fmt(monitor.climbFPM), unit: "fpm")
                    Tile(title: "PLANNED TURN ALT", value: plannedText, unit: "ft MSL",
                         sub: "field elev \(fmt(monitor.fieldElevationFt)) ft")
                    Tile(title: "RETURN GS", value: fmt(monitor.result?.returnGroundspeedKt), unit: "kt")
                }
                .padding(.bottom, 10)

                WeatherCard()
            }

            if monitor.armed {
                Button(role: .destructive) { monitor.disarm() } label: {
                    Text("DISARM").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                .buttonStyle(.bordered)
            } else {
                Button { showArm = true } label: {
                    Text("ARM FOR TAKEOFF").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
            }
            SensorStatusLine()
        }
        .padding()
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showArm) { ArmSheet() }
        .onChange(of: settings.selectedRunwayID) { monitor.applyAutoWind() }
    }

    private func msl(_ agl: Double?) -> Double? { agl.map { $0 + monitor.fieldElevationFt } }

    private var plannedText: String {
        guard let w = monitor.plannedTurnback else { return "NONE" }
        if let c = w.ceilingFt { return "\(fmt(up10(w.floorFt + monitor.fieldElevationFt)))–\(fmt(down10(c + monitor.fieldElevationFt)))" }
        return fmt(up10(w.floorFt + monitor.fieldElevationFt))
    }

    private var needText: String {
        guard let r = monitor.result else { return "--" }
        return r.possible ? fmt(msl(r.requiredAGLFt)) : "N/A"
    }
}

/// Round to 10 ft: up for altitudes you must reach, down for margins you have.
func up10(_ v: Double) -> Double { (v / 10).rounded(.up) * 10 }
func down10(_ v: Double) -> Double { (v / 10).rounded(.down) * 10 }

func fmt(_ v: Double?) -> String {
    guard let v, v.isFinite else { return "--" }
    return String(Int(v.rounded()))
}

struct StatusBanner: View {
    @EnvironmentObject var monitor: FlightMonitor

    var body: some View {
        let (title, sub, color) = content
        VStack(spacing: 4) {
            Text(title).font(.system(size: 44, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
            Text(sub).font(.title3.weight(.semibold)).minimumScaleFactor(0.6).lineLimit(2).multilineTextAlignment(.center)
        }
        .foregroundStyle(color == .yellow || color == .green ? .black : .white)
        .frame(maxWidth: .infinity, minHeight: 150)
        .background(color, in: .rect(cornerRadius: 16))
        .animation(.easeInOut(duration: 0.2), value: monitor.status)
    }

    private var content: (String, String, Color) {
        let agl = monitor.aglFt ?? 0
        let req = monitor.result?.requiredAGLFt ?? 0
        let elev = monitor.fieldElevationFt
        switch monitor.status {
        case .notArmed:
            return ("NOT ARMED", monitor.settings.autoArm ? "Arms automatically on the takeoff roll" : "Line up on the runway, then tap Arm",
                    Color(white: 0.25))
        case .onGround:
            let planned = monitor.plannedTurnback.map { "Turnback at \(fmt(up10($0.floorFt + elev))) ft MSL" } ?? "No turnback window: plan to land ahead"
            return ("ARMED", "\(monitor.activeRunway?.name ?? "")  •  \(planned)", .blue)
        case .runwayAhead:
            return ("LAND ON RUNWAY", "\(fmt(monitor.runwayRemainingAheadFt)) ft remaining", .blue)
        case .landAhead:
            return ("LAND AHEAD", monitor.result?.possible == false ? "Turnback not possible" : "Turnback at \(fmt(up10(req + elev))) ft MSL", .red)
        case .approaching:
            return ("LAND AHEAD", "Turnback in \(fmt(up10(max(0, req - agl)))) ft", .yellow)
        case .turnbackOK:
            return ("TURNBACK POSSIBLE", "+\(fmt(down10(max(0, agl - req)))) ft margin", .green)
        }
    }
}

struct Tile: View {
    let title: String, value: String, unit: String
    var sub: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.12), in: .rect(cornerRadius: 12))
    }
}

struct WeatherCard: View {
    @EnvironmentObject var monitor: FlightMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("WEATHER").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                if monitor.weatherLoading { ProgressView().controlSize(.small) }
                Button { monitor.refreshWeather() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(monitor.weatherLoading)
            }
            if let w = monitor.weather {
                Text(summary(w)).font(.headline).monospacedDigit()
                Text(source(w)).font(.caption).foregroundStyle(.secondary)
            }
            if let msg = monitor.weatherStatus {
                Text(msg).font(.caption).foregroundStyle(.orange)
            } else if monitor.weather == nil {
                Text("Getting weather for your location…").font(.subheadline).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(componentText).font(.headline)
                    Text(modeText).font(.caption).foregroundStyle(monitor.autoWind ? .green : .orange)
                }
                Spacer()
                if !monitor.autoWind && monitor.weather != nil {
                    Button("Auto") { monitor.autoWind = true }.buttonStyle(.bordered)
                }
                Stepper("", value: Binding(get: { monitor.headwindKt }, set: { monitor.setManualHeadwind($0) }),
                        in: -20...40, step: 1).labelsHidden()
            }
            if let m = monitor.measuredHeadwindKt {
                Text("Measured in flight (EFIS TAS − GS): \(Int(m.rounded())) kt \(m >= 0 ? "headwind" : "tailwind")\(monitor.autoWind ? ". Using the worse of the two." : ".")")
                    .font(.caption).foregroundStyle(.cyan)
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: .rect(cornerRadius: 12))
    }

    private var componentText: String {
        let hw = Int(monitor.headwindKt)
        if hw == 0 { return "No wind component" }
        return hw > 0 ? "\(hw) kt headwind on departure" : "\(-hw) kt TAILWIND on departure"
    }

    private var modeText: String {
        if !monitor.autoWind { return "Manual (tap Auto to use weather)" }
        if monitor.weather == nil { return "Auto: waiting for weather" }
        if monitor.windHeadingTrue == nil { return "Auto: select a runway, or heading is learned on the roll" }
        return "Auto from weather (worst of steady/gust)"
    }

    private func summary(_ w: WeatherReport) -> String {
        var parts = [w.windText]
        if let t = w.tempC { parts.append("\(Int(t.rounded()))°C") }
        if let a = w.altimeterInHg { parts.append(String(format: "%.2f\"", a)) }
        if let da = w.densityAltitudeFt(fieldElevationFt: monitor.planningElevationFt) { parts.append("DA \(fmt(da))") }
        return parts.joined(separator: "  •  ")
    }

    private func source(_ w: WeatherReport) -> String {
        let age = max(0, Int(Date().timeIntervalSince(w.observed) / 60))
        switch w.source {
        case .metar:
            return "\(w.stationID) \(w.stationName) • \(w.distanceNM.map { "\(Int($0.rounded())) nm" } ?? "") • \(age) min old"
        case .model:
            return "Model estimate: no METAR within \(Int(WeatherService.maxMetarDistanceNM)) nm"
        }
    }
}

struct SensorStatusLine: View {
    @EnvironmentObject var monitor: FlightMonitor
    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 12) {
                Label(gpsText, systemImage: "location.fill")
                Label(altText, systemImage: "barometer")
                if monitor.armed {
                    Label(monitor.headingKnown ? "Hdg \(Int(monitor.activeRunway?.headingTrue ?? 0))°T" : "Hdg: learning",
                          systemImage: "location.north.line")
                }
            }
            Label(efisText, systemImage: "wifi")
                .foregroundStyle(monitor.efisActive ? .green : .secondary)
            Text(BuildInfo.label).foregroundStyle(.tertiary)
        }
        .font(.caption2).foregroundStyle(.secondary)
    }

    private var gpsText: String {
        switch monitor.authorization {
        case .denied, .restricted: return "Location OFF"
        default:
            guard let a = monitor.location?.horizontalAccuracy, a >= 0 else { return "No GPS" }
            return monitor.positionSource == "EFIS/sim GPS" ? "EFIS/sim GPS" : "Phone GPS ±\(Int(a * 3.28084)) ft"
        }
    }

    private var altText: String { monitor.altitudeSource?.rawValue ?? (monitor.baroAvailable ? "Phone baro" : "GPS altitude") }

    private var efisText: String {
        guard monitor.settings.efisEnabled else { return "EFIS off" }
        guard monitor.efisActive else { return "EFIS: no data (join the EFIS Wi-Fi)" }
        var parts = ["EFIS" + (monitor.efis.deviceName.map { " \($0)" } ?? "")]
        if monitor.efis.ownshipFresh { parts.append("position") }
        if monitor.efis.pressureAltFt != nil && monitor.efis.ownshipFresh { parts.append("press alt") }
        if monitor.efis.ahrsFresh && monitor.efis.tasKt != nil { parts.append("airspeed") }
        return parts.joined(separator: " • ")
    }
}

/// Shows the airport you're at and the runway in use / detected.
struct RunwayLine: View {
    @EnvironmentObject var monitor: FlightMonitor
    var body: some View {
        HStack {
            Image(systemName: "road.lanes")
            Text(text).lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(monitor.runwayEndEstimated ? .orange : .secondary)
    }

    private var text: String {
        if let r = monitor.activeRunway {
            var t = "\(r.name) • \(Int(r.lengthFt)) ft"
            if monitor.armedAutomatically { t += " • auto-detected" }
            if monitor.runwayEndEstimated { t += " • END ESTIMATED from roll start" }
            return t
        }
        if let ap = monitor.nearbyAirport {
            let likely = monitor.likelyRunway.map { " • planning for rwy \($0.ident)" } ?? ""
            return "\(ap.i) \(ap.n)\(likely)"
        }
        return monitor.databaseLoaded ? "No airport within 3 nm" : "Loading runway database…"
    }
}

struct ArmSheet: View {
    @EnvironmentObject var monitor: FlightMonitor
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var captureName = ""
    @State private var captureLength: Double = 3000
    @State private var captureFailed = false

    var body: some View {
        NavigationStack {
            Form {
                if let ap = monitor.nearbyAirport, !monitor.nearbyRunways.isEmpty {
                    Section {
                        ForEach(monitor.nearbyRunways) { d in
                            Button {
                                monitor.arm(direction: d)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("Runway \(d.ident)").font(.headline)
                                        Text("\(Int(d.lengthFt)) ft • \(d.surface) • \(d.exact ? "surveyed" : "end estimated from your position")")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if d == monitor.likelyRunway { Text("wind").font(.caption.bold()).foregroundStyle(.green) }
                                }
                            }
                        }
                    } header: {
                        Text("\(ap.i) \(ap.n)")
                    } footer: {
                        Text("Arms on that runway. For runways without surveyed ends, arm while lined up at the start of the takeoff roll.")
                    }
                }
                if !settings.runways.isEmpty {
                    Section("Saved runways") {
                        ForEach(settings.runways) { r in
                            Button {
                                settings.selectedRunwayID = r.id
                                monitor.arm(runway: r)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(r.name).font(.headline)
                                    Text("\(Int(r.lengthFt)) ft  •  \(Int(r.headingTrue))°T  •  elev \(Int(r.elevationFt)) ft")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    TextField("Name (e.g. KXYZ 27)", text: $captureName)
                    NumberField(label: "Runway length", value: $captureLength, unit: "ft")
                    Button("Capture here and arm") {
                        if monitor.armCapturingRunway(name: captureName, lengthFt: captureLength) { dismiss() }
                        else { captureFailed = true }
                    }
                } header: {
                    Text("New runway")
                } footer: {
                    Text("Be lined up at the start of the takeoff roll. Your position and the baro zero are taken now; the runway heading is learned from GPS on the takeoff roll. You can save it afterwards in the Runways tab.")
                }
                Section {
                    Button("Simulate a departure") { monitor.startSimulation(); dismiss() }
                } footer: {
                    Text("Ground practice: flies a fake straight-out climb from the planning runway at 2x speed.")
                }
            }
            .navigationTitle("Arm for takeoff")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .keyboardDoneButton()
            .alert("No good GPS fix yet", isPresented: $captureFailed) {} message: {
                Text("Wait for GPS accuracy better than about 150 ft, then try again.")
            }
        }
    }
}
