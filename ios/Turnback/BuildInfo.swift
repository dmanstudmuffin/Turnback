import Foundation

/// Bump `number` and `date` with every update, so the phone shows which build is installed.
enum BuildInfo {
    static let number = 10
    static let date = "16 Dec 2026"
    static var label: String { "Build \(number) • \(date)" }
}
