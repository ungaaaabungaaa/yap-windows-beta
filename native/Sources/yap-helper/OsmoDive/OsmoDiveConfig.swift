import Foundation
import DiveCore

struct OsmoDiveConfig: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var provider: String = ModelChoice.Kind.api.rawValue // "api", "local", "claude", "chatgpt"
    var baseURL: String = "http://127.0.0.1:8317/v1"
    var model: String = ""
    var strongModel: String = ""
    var askBeforeRisky: Bool = true
    var lookAtPictures: Bool = false
    var hotkeyEnabled: Bool = true

    var modelChoice: ModelChoice {
        get {
            ModelChoice(
                ModelChoice.Kind(rawValue: provider) ?? .api,
                address: baseURL,
                model: model,
                strong: strongModel
            )
        }
        set {
            provider = newValue.kind.rawValue
            baseURL = newValue.address
            model = newValue.model
            strongModel = newValue.strong
        }
    }
}

struct OsmoDiveError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// A step that could not be completed on this turn. The multi-round planner can recover from it.
struct OsmoMiss: LocalizedError {
    let text: String
    var errorDescription: String? { text }
    init(_ text: String) { self.text = text }
}

func osmoSleepMS(_ milliseconds: Int) async throws {
    try await Task.sleep(nanoseconds: UInt64(max(0, milliseconds)) * 1_000_000)
}

extension String {
    var osmoTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var osmoSearchKey: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .components(separatedBy: .punctuationCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

extension Duration {
    var osmoMS: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}

extension HUDState {
    init() {
        self.init(status: "")
    }
}
