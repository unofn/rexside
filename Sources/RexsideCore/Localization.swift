import Foundation
import Observation
import Synchronization

public enum AppLanguage: String, Codable, Sendable, CaseIterable {
    case system
    case english = "en"
    case chinese = "zh-Hans"
}

public enum UILanguage: String, Sendable, CaseIterable {
    case en
    case zhHans = "zh-Hans"
}

/// Observable so views that call `L` re-render when the language changes; readable from any thread.
public final class Localization: Observable, Sendable {
    public static let shared = Localization()

    /// Tests run in parallel, so they set the language per task instead of process-wide.
    @TaskLocal public static var override: UILanguage?

    private let registrar = ObservationRegistrar()
    private let storage = Mutex(UILanguage.en)

    public init() {}

    public var language: UILanguage {
        get {
            registrar.access(self, keyPath: \.language)
            return storage.withLock { $0 }
        }
        set {
            guard newValue != storage.withLock({ $0 }) else { return }
            registrar.withMutation(of: self, keyPath: \.language) { storage.withLock { $0 = newValue } }
        }
    }

    public static func resolve(_ setting: AppLanguage, preferred: [String] = Locale.preferredLanguages) -> UILanguage {
        switch setting {
        case .english: .en
        case .chinese: .zhHans
        case .system: (preferred.first ?? "en").lowercased().hasPrefix("zh") ? .zhHans : .en
        }
    }

    public static var current: UILanguage { override ?? shared.language }
}

/// Not for strings that are matched, persisted or sent to Rex, nor for log lines.
@inline(__always)
public func L(_ en: String, zh: String) -> String {
    Localization.current == .zhHans ? zh : en
}
