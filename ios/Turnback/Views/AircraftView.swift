import SwiftUI

struct AircraftView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: FlightMonitor

    var body: some View {
        NavigationStack {
            Form {
                Section("Aircraft") {
                    TextField("Type", text: $settings.profile.name)
                    TextField("Tail number", text: $settings.profile.tailNumber)
                }
                Section {
                    NumberField(label: "Best glide", value: $settings.profile.bestGlideKIAS, unit: "KIAS")
                    NumberField(label: "Glide ratio", value: $settings.profile.glideRatio, unit: ": 1", decimals: 1)
                    NumberField(label: "Climb speed (Vy)", value: $settings.profile.climbKIAS, unit: "KIAS")
                    NumberField(label: "Climb rate", value: $settings.profile.climbRateFPM, unit: "fpm")
                    NumberField(label: "Takeoff ground roll", value: $settings.profile.takeoffGroundRollFt, unit: "ft")
                } header: { Text("Performance (from your POH)") }

                Section {
                    NumberField(label: "Altitude lost in turn", value: $settings.profile.turnbackLossFt, unit: "ft")
                    NumberField(label: "Bank angle", value: $settings.profile.turnbackBankDeg, unit: "°")
                    Toggle("I measured this in flight", isOn: $settings.profile.turnLossVerified)
                    NavigationLink("Measure turn loss in flight") { MeasureTurnView() }
                } header: { Text("Turnback maneuver") } footer: {
                    Text("Measure from the moment the power is cut (include a few seconds of reaction delay) until the wings are level and pointing back at the runway.")
                }

                Section {
                    NumberField(label: "Extra altitude buffer", value: $settings.profile.safetyMarginFt, unit: "ft")
                    NumberField(label: "Glide buffer", value: $settings.profile.safetyMarginPercent, unit: "%")
                    NumberField(label: "Personal minimum", value: $settings.profile.personalMinimumAGL, unit: "ft")
                    NumberField(label: "Runway needed to land ahead", value: $settings.profile.landingRunwayNeededFt, unit: "ft")
                } header: { Text("Safety margins") }

                Section("Callouts") {
                    Toggle("Voice callouts", isOn: $settings.calloutsEnabled)
                }

                Section {
                    ForEach([0.0, 10.0, 20.0], id: \.self) { hw in
                        HStack {
                            Text(hw == 0 ? "Calm" : "\(Int(hw)) kt headwind")
                            Spacer()
                            Text(planned(hw)).monospacedDigit()
                        }
                    }
                } header: {
                    Text("Planned turnback altitude (ft AGL)")
                } footer: {
                    Text("For the selected runway (\(Int(monitor.planningRunwayLengthFt)) ft) at density altitude \(fmt(monitor.planningDensityAltitudeFt)) ft. NONE means the climb is too shallow compared with the glide back: plan to land ahead. A range means the window closes again higher up.")
                }

                Section {
                    Button("Reset to RV-14A defaults", role: .destructive) { settings.profile = AircraftProfile() }
                } footer: {
                    Text(BuildInfo.label)
                }
            }
            .navigationTitle(settings.profile.tailNumber.isEmpty ? settings.profile.name : settings.profile.tailNumber)
            .keyboardDoneButton()
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func planned(_ hw: Double) -> String {
        guard let w = TurnbackCalculator.plannedTurnback(profile: settings.profile, headwindKt: hw,
                                                         fieldElevationFt: monitor.planningDensityAltitudeFt,
                                                         runwayLengthFt: monitor.planningRunwayLengthFt) else { return "NONE" }
        return w.ceilingFt.map { "\(fmt(up10(w.floorFt)))–\(fmt(down10($0)))" } ?? fmt(up10(w.floorFt))
    }
}

struct MeasureTurnView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: FlightMonitor

    var body: some View {
        List {
            Section("How to measure (with an instructor, at least 3,000 ft AGL)") {
                Text("1. Set up the departure climb: takeoff flaps, Vy, full power.")
                Text("2. Tap START as you pull the power to idle.")
                Text("3. Wait 3–4 seconds (your realistic reaction time), push to best glide, then turn at your chosen bank toward the 'runway'.")
                Text("4. Tap STOP when the wings are level on the reciprocal heading.")
                Text("5. Do it several times, turning both ways. Use the worst result.")
            }
            Section {
                VStack(spacing: 8) {
                    Text(monitor.measuring ? "MEASURING" : "Altitude lost")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                    Text("\(Int(monitor.measuredLossFt)) ft")
                        .font(.system(size: 56, weight: .black, design: .rounded)).monospacedDigit()
                    Button {
                        if monitor.measuring {
                            let loss = monitor.stopMeasurement()
                            if loss > 0 { settings.profile.turnLossTrials.append(loss.rounded()) }
                        } else {
                            monitor.startMeasurement()
                        }
                    } label: {
                        Text(monitor.measuring ? "STOP" : "START").font(.title.bold())
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(monitor.measuring ? .red : .green)
                }
                .frame(maxWidth: .infinity)
            }
            if !settings.profile.turnLossTrials.isEmpty {
                Section("Trials") {
                    ForEach(Array(settings.profile.turnLossTrials.enumerated()), id: \.offset) { item in
                        Text("Trial \(item.offset + 1): \(Int(item.element)) ft")
                    }
                    .onDelete { settings.profile.turnLossTrials.remove(atOffsets: $0) }
                    if let worst = settings.profile.turnLossTrials.max() {
                        Button("Use worst trial (\(Int(worst)) ft)") {
                            settings.profile.turnbackLossFt = worst
                            settings.profile.turnLossVerified = true
                        }
                    }
                }
            }
        }
        .navigationTitle("Measure turn loss")
    }
}
