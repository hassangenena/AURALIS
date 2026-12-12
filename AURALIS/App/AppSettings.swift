import Foundation
import OSLog

/// Everything the user can set in Settings (5.1), stored as one JSON value
/// in UserDefaults. Audio analysis on/off keeps its own key
/// (`AppState.audioEnabledKey`) because launch arguments set it in
/// development.
struct AppSettings: Codable, Equatable, Sendable {
    var quality: QualityPreset = .medium
    var visual = VisualSettings.standard
    /// Displays the environment is turned off on (5.2), by `DisplayInfo.id`.
    /// Stored as exclusions so a newly connected display shows it by default.
    var disabledDisplays: Set<String> = []
    /// When to save power (5.3).
    var performanceMode: PerformanceMode = .automatic

    static let standard = AppSettings()
    nonisolated static let defaultsKey = "settings.v1"

    init() {}

    // Tolerant decoding: a missing key (older build) keeps its default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quality = try container.decodeIfPresent(QualityPreset.self, forKey: .quality) ?? .medium
        visual = try container.decodeIfPresent(VisualSettings.self, forKey: .visual) ?? .standard
        disabledDisplays = try container.decodeIfPresent(Set<String>.self, forKey: .disabledDisplays) ?? []
        performanceMode = try container.decodeIfPresent(PerformanceMode.self, forKey: .performanceMode) ?? .automatic
    }

    /// Loads the stored settings. Unreadable data is logged and replaced
    /// by the defaults (never silently).
    static func load(from defaults: UserDefaults = .standard, logger: Logger? = nil) -> AppSettings {
        guard let data = defaults.data(forKey: defaultsKey) else { return .standard }
        do {
            var settings = try JSONDecoder().decode(AppSettings.self, from: data)
            settings.visual = settings.visual.clamped()
            return settings
        } catch {
            logger?.error("Stored settings unreadable, using defaults: \(String(describing: error), privacy: .public)")
            return .standard
        }
    }

    func save(to defaults: UserDefaults = .standard, logger: Logger? = nil) {
        do {
            defaults.set(try JSONEncoder().encode(self), forKey: Self.defaultsKey)
        } catch {
            logger?.error("Settings could not be saved: \(String(describing: error), privacy: .public)")
        }
    }
}
