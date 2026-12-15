import SwiftUI

struct RunwaysView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: FlightMonitor
    @State private var editing: Runway?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Auto-detect runway and arm on takeoff roll", isOn: $settings.autoArm)
                    if let ap = monitor.nearbyAirport {
                        Text("Here: \(ap.i) \(ap.n), \(monitor.nearbyRunways.count / 2) runway(s)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Uses a built-in database of about 35,000 runways (OurAirports). Arms when you accelerate through 30 kt on a runway, within 2 minutes of stopping. Runways with surveyed ends are exact; others use where your roll began as the start and the database length, so the far end is an estimate (shown in orange). Save a runway here to make it exact. A saved runway always wins over the database.")
                }
                if let cap = monitor.lastCapturedRunway, !settings.runways.contains(where: { $0.id == cap.id }) {
                    Section("Last captured") {
                        Button("Save \"\(cap.name)\" (\(Int(cap.headingTrue))°T)") { editing = cap }
                    }
                }
                Section {
                    ForEach(settings.runways) { r in
                        Button { editing = r } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(r.name).font(.headline)
                                    Text("\(Int(r.lengthFt)) ft  •  \(Int(r.headingTrue))°T  •  elev \(Int(r.elevationFt)) ft")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if settings.selectedRunwayID == r.id { Image(systemName: "checkmark") }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button("Select") { settings.selectedRunwayID = r.id }.tint(.blue)
                        }
                    }
                    .onDelete { settings.runways.remove(atOffsets: $0) }
                } header: { Text("Saved runways") } footer: {
                    Text("Easiest way to add a runway: line up, use \"Capture here and arm\" on the Fly tab, take off, then save it here. Or add one at your current position while sitting at the threshold. Heading is TRUE, not magnetic.")
                }
            }
            .navigationTitle("Runways")
            .toolbar {
                Button {
                    let c = monitor.location
                    editing = Runway(name: "", thresholdLat: c?.coordinate.latitude ?? 0, thresholdLon: c?.coordinate.longitude ?? 0,
                                     elevationFt: (c?.altitude ?? 0) * 3.28084, headingTrue: 0, lengthFt: 3000)
                } label: { Image(systemName: "plus") }
            }
            .sheet(item: $editing) { r in RunwayEditor(runway: r) }
        }
    }
}

struct RunwayEditor: View {
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State var runway: Runway

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (e.g. KXYZ 27)", text: $runway.name)
                NumberField(label: "Length", value: $runway.lengthFt, unit: "ft")
                NumberField(label: "Heading (true)", value: $runway.headingTrue, unit: "°T")
                NumberField(label: "Elevation", value: $runway.elevationFt, unit: "ft")
                Section("Takeoff threshold") {
                    NumberField(label: "Latitude", value: $runway.thresholdLat, decimals: 6)
                    NumberField(label: "Longitude", value: $runway.thresholdLon, decimals: 6)
                }
            }
            .navigationTitle(runway.name.isEmpty ? "Runway" : runway.name)
            .keyboardDoneButton()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let i = settings.runways.firstIndex(where: { $0.id == runway.id }) {
                            settings.runways[i] = runway
                        } else {
                            settings.runways.append(runway)
                        }
                        if settings.selectedRunwayID == nil { settings.selectedRunwayID = runway.id }
                        dismiss()
                    }
                }
            }
        }
    }
}
