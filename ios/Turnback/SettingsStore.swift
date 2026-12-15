import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var profile: AircraftProfile { didSet { save() } }
    @Published var runways: [Runway] { didSet { save() } }
    @Published var selectedRunwayID: UUID? { didSet { save() } }
    @Published var calloutsEnabled: Bool { didSet { save() } }
    /// Detect the runway from GPS on the takeoff roll and arm automatically.
    @Published var autoArm: Bool { didSet { save() } }
    /// Use EFIS data received over Wi-Fi (GDL90, as sent to ForeFlight).
    @Published var efisEnabled: Bool { didSet { save() } }
    @Published var efisDiscovery: Bool { didSet { save() } }
    @Published var efisTargetIP: String { didSet { save() } }

    private let defaults = UserDefaults.standard

    init() {
        let d = UserDefaults.standard
        profile = (d.data(forKey: "profile")).flatMap { try? JSONDecoder().decode(AircraftProfile.self, from: $0) } ?? AircraftProfile()
        runways = (d.data(forKey: "runways")).flatMap { try? JSONDecoder().decode([Runway].self, from: $0) } ?? []
        selectedRunwayID = d.string(forKey: "selectedRunway").flatMap(UUID.init(uuidString:))
        calloutsEnabled = d.object(forKey: "callouts") as? Bool ?? true
        autoArm = d.object(forKey: "autoArm") as? Bool ?? true
        efisEnabled = d.object(forKey: "efisEnabled") as? Bool ?? true
        efisDiscovery = d.object(forKey: "efisDiscovery") as? Bool ?? true
        efisTargetIP = d.string(forKey: "efisTargetIP") ?? ""
    }

    var selectedRunway: Runway? { runways.first { $0.id == selectedRunwayID } }

    private func save() {
        defaults.set(try? JSONEncoder().encode(profile), forKey: "profile")
        defaults.set(try? JSONEncoder().encode(runways), forKey: "runways")
        defaults.set(selectedRunwayID?.uuidString, forKey: "selectedRunway")
        defaults.set(calloutsEnabled, forKey: "callouts")
        defaults.set(autoArm, forKey: "autoArm")
        defaults.set(efisEnabled, forKey: "efisEnabled")
        defaults.set(efisDiscovery, forKey: "efisDiscovery")
        defaults.set(efisTargetIP, forKey: "efisTargetIP")
    }
}
