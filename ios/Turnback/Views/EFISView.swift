import SwiftUI

/// EFIS Wi-Fi link settings and a live readout of exactly what the EFIS is sending.
struct EFISView: View {
    @EnvironmentObject var monitor: FlightMonitor
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack { Text("App version"); Spacer(); Text(BuildInfo.label).foregroundStyle(.secondary) }
                }
                Section {
                    Toggle("Use EFIS data over Wi-Fi", isOn: $settings.efisEnabled)
                    Toggle("Send ForeFlight discovery", isOn: $settings.efisDiscovery)
                    HStack {
                        Text("EFIS adapter IP (optional)")
                        Spacer()
                        TextField("auto", text: $settings.efisTargetIP)
                            .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(width: 140)
                    }
                } header: { Text("Connection") } footer: {
                    Text("""
                    1. Turn on the EFIS Wi-Fi output for ForeFlight (GDL90) in the EFIS setup menu.
                    2. On the iPhone, join the EFIS Wi-Fi network in Settings › Wi-Fi.
                    3. The first time, iOS asks to find devices on the local network: tap Allow.
                    The app listens on UDP port 4000. Close ForeFlight while testing if no data arrives, as only one app may get the data on some setups.
                    """)
                }

                Section {
                    row("This iPhone's IP", phoneIP, color: .primary)
                    row("Listening on", "UDP 4000 (EFIS) and 49002 (FlightEvents/sim)")
                } header: { Text("Flight simulator (FlightEvents, X-Plane)") } footer: {
                    Text("""
                    In FlightEvents, turn on its ForeFlight data broadcast and enter the IP above (not a broadcast address): iOS may block broadcast data for this app. Phone and PC must be on the same Wi-Fi. Set "Height source" below to confirm the sim altitude is being used, and arm with Simulate off: the sim's position, track and speed drive everything, including runway auto-detect.
                    """)
                }

                Section("Status") {
                    row("Link", monitor.efisActive ? "Receiving" : (settings.efisEnabled ? "No data" : "Off"),
                        color: monitor.efisActive ? .green : .orange)
                    row("Device", monitor.efis.deviceName ?? "--")
                    row("From", monitor.efis.sourceIP ?? "--")
                    row("Packets", "\(monitor.efis.packets)  (bad CRC \(monitor.efis.badCRC))")
                    row("Position source", monitor.positionSource)
                    row("Height source", monitor.altitudeSource?.rawValue ?? "--")
                }

                Section("Decoded data (what this EFIS sends)") {
                    row("Position", pos)
                    row("Pressure altitude", ft(monitor.efis.pressureAltFt))
                    row("GPS altitude", ft(monitor.efis.geoAltFt))
                    row("Groundspeed", kt(monitor.efis.groundspeedKt))
                    row("Track (true)", deg(monitor.efis.trackTrue))
                    row("Vertical speed", monitor.efis.verticalSpeedFPM.map { "\(Int($0)) fpm" } ?? "--")
                    row("Indicated airspeed", kt(monitor.efis.iasKt))
                    row("True airspeed", kt(monitor.efis.tasKt))
                    row("Heading", deg(monitor.efis.headingDeg) + (monitor.efis.headingDeg != nil ? (monitor.efis.headingIsMagnetic ? " mag" : " true") : ""))
                    row("Pitch / roll", "\(deg(monitor.efis.pitchDeg)) / \(deg(monitor.efis.rollDeg))")
                }

                if !monitor.efis.lastRaw.isEmpty {
                    Section("Raw simulator lines (latest)") {
                        ForEach(monitor.efis.lastRaw.sorted { $0.key < $1.key }, id: \.key) { item in
                            Text(item.value).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                if !monitor.efis.messageCounts.isEmpty {
                    Section("Messages received") {
                        ForEach(monitor.efis.messageCounts.sorted { $0.key < $1.key }, id: \.key) { item in row(item.key, "\(item.value)") }
                    }
                }
            }
            .navigationTitle("EFIS")
            .keyboardDoneButton()
            .onChange(of: settings.efisEnabled) { monitor.configureEFIS() }
            .onChange(of: settings.efisDiscovery) { monitor.configureEFIS() }
            .onChange(of: settings.efisTargetIP) { monitor.configureEFIS() }
        }
    }

    private var phoneIP: String {
        EFISLink.wifiAddress().map { EFISLink.ipString($0.0) } ?? "Not on Wi-Fi"
    }

    private var pos: String {
        guard let la = monitor.efis.latitude, let lo = monitor.efis.longitude else { return "--" }
        return String(format: "%.5f, %.5f", la, lo)
    }
    private func ft(_ v: Double?) -> String { v.map { "\(Int($0)) ft" } ?? "--" }
    private func kt(_ v: Double?) -> String { v.map { "\(Int($0)) kt" } ?? "--" }
    private func deg(_ v: Double?) -> String { v.map { String(format: "%.0f°", $0) } ?? "--" }

    private func row(_ l: String, _ v: String, color: Color = .secondary) -> some View {
        HStack { Text(l); Spacer(); Text(v).foregroundStyle(color).monospacedDigit() }
    }
}
