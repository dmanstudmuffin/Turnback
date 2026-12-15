import Foundation

/// The single aircraft this app is built for: Van's RV-14A (IO-390, constant-speed prop).
/// Defaults come from Van's published figures where they exist (V-speed sheet, spec table at 2,050 lb gross).
/// Van's publishes NO glide ratio: 9.5:1 is an estimate. MEASURE YOUR OWN AIRPLANE and edit these in the Aircraft tab.
struct AircraftProfile: Codable, Equatable {
    var name: String = "Van's RV-14A"
    var tailNumber: String = ""

    /// Best glide speed (KIAS). Van's V-speed sheet: 84 KIAS (prototype, metal prop).
    var bestGlideKIAS: Double = 84
    /// Engine-out glide ratio (ft forward per ft lost), prop windmilling / pulled to coarse. ESTIMATE: verify in flight.
    var glideRatio: Double = 9.5

    /// Climb-out speed on departure (KIAS). Van's Vy: 95 KIAS.
    var climbKIAS: Double = 95
    /// Climb rate at sea level, standard day, gross weight (ft/min). Van's: ~1,500 fpm at gross.
    /// Derated automatically for density altitude.
    var climbRateFPM: Double = 1500
    /// Takeoff ground roll (ft). Van's older gross-weight figure, kept conservative.
    var takeoffGroundRollFt: Double = 630

    /// Altitude lost flying the turnback maneuver, from engine failure (including your
    /// reaction delay) until wings level pointed back at the runway. MEASURE THIS at altitude.
    var turnbackLossFt: Double = 300
    /// Bank angle you use for the turnback maneuver (used for turn-radius geometry).
    var turnbackBankDeg: Double = 45
    /// Set true only after you have flown and measured the maneuver yourself.
    var turnLossVerified: Bool = false
    /// Past measured trials (ft lost).
    var turnLossTrials: [Double] = []

    /// Fixed altitude buffer added on top of everything (ft).
    var safetyMarginFt: Double = 100
    /// Extra buffer applied to the glide-back portion (%).
    var safetyMarginPercent: Double = 10
    /// Never call a turnback available below this height (ft AGL).
    var personalMinimumAGL: Double = 700
    /// Runway you need ahead of you to land straight ahead on the remaining runway (ft).
    var landingRunwayNeededFt: Double = 1500
}
