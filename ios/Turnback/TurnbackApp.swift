import SwiftUI

@main
struct TurnbackApp: App {
    @StateObject private var settings: SettingsStore
    @StateObject private var monitor: FlightMonitor

    init() {
        let s = SettingsStore()
        _settings = StateObject(wrappedValue: s)
        _monitor = StateObject(wrappedValue: FlightMonitor(settings: s))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(monitor)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true   // keep screen on in flight
                    monitor.start()
                }
        }
    }
}

struct ContentView: View {
    @AppStorage("acceptedDisclaimer") private var accepted = false

    var body: some View {
        TabView {
            FlyView().tabItem { Label("Fly", systemImage: "airplane.departure") }
            AircraftView().tabItem { Label("Aircraft", systemImage: "gauge.with.needle") }
            RunwaysView().tabItem { Label("Runways", systemImage: "road.lanes") }
            EFISView().tabItem { Label("EFIS", systemImage: "wifi") }
        }
        .fullScreenCover(isPresented: .constant(!accepted)) { DisclaimerView(accepted: $accepted) }
    }
}

struct DisclaimerView: View {
    @Binding var accepted: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Before you use this").font(.largeTitle.bold())
            Text("""
            This app only gives advice. It does not replace your judgement, your POH, or training with an instructor.

            • GPS and barometric altitude can be wrong. Glide performance changes with weight, density altitude, prop setting, and how well you fly.
            • The turnback numbers are only as good as the turn-loss value YOU measure in YOUR airplane, at a safe altitude.
            • If you are not sure, land ahead. Fly the airplane first.
            """)
            Spacer()
            Button { accepted = true } label: {
                Text("I understand").frame(maxWidth: .infinity).padding().font(.headline)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }
}

/// Numeric row used by the forms.
struct NumberField: View {
    let label: String
    @Binding var value: Double
    var unit: String = ""
    var decimals: Int = 0
    /// Edited as text so the box can be empty while typing; the value only changes when the text is a number.
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, text: $text)
                .keyboardType(.numbersAndPunctuation)   // allows minus sign (west longitude, tailwind)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 130)
                .focused($focused)
                .onAppear { text = formatted(value) }
                .onChange(of: text) {
                    if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v.isFinite { value = v }
                }
                .onChange(of: focused) { if !focused { text = formatted(value) } }   // empty box -> previous value
                .onChange(of: value) { if !focused { text = formatted(value) } }
            if !unit.isEmpty {
                Text(unit).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            }
        }
    }

    private func formatted(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...decimals)).grouping(.never))
    }
}

extension View {
    func keyboardDoneButton() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }
}
