import ActivityKit
import AppIntents
import Foundation
import SwiftUI

nonisolated struct HexDictationActivityAttributes: ActivityAttributes {
    nonisolated enum Stage: String, Codable, Hashable, Sendable {
        case recording
        case transcribing
        case copied
        case failed
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var stage: Stage
        var startedAt: Date
        var subtitle: String
    }

    var sessionID: String
}

nonisolated enum HexSystemCommand: String, Codable, Sendable {
    case toggleDictation
    case stopDictation
    case cancelDictation
    case warmSession
}

/// User-facing failure returned by Action Button, Siri, Shortcuts, and Control Center intents.
nonisolated enum HexIntentError: LocalizedError, Equatable, Sendable {
    case unavailable
    case modelNotReady(reason: String?)
    case startFailed(reason: String)
    case transcriptionFailed(reason: String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            String(localized: "Couldn't dictate: Hex isn't ready right now. Nothing new was copied; open Hex and try again.")
        case .modelNotReady(let reason):
            Self.format(reason: reason ?? String(localized: "Speech recognition isn't ready yet."))
        case .startFailed(let reason):
            Self.format(reason: reason)
        case .transcriptionFailed(let reason):
            Self.format(reason: reason)
        }
    }

    private static func format(reason: String) -> String {
        var core = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" Try again.", " Try again"] where core.hasSuffix(suffix) {
            core.removeLast(suffix.count)
            core = core.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if core.isEmpty {
            core = String(localized: "Dictation couldn't finish.")
        }
        let punctuated = core.hasSuffix(".") || core.hasSuffix("!") || core.hasSuffix("?") ? core : "\(core)."
        return String(localized: "Couldn't dictate: \(punctuated) Nothing new was copied; open Hex or try again.")
    }
}

/// Bridges Live Activity and Control Center intents back into the main app's controller.
actor HexSystemCommandBus {
    static let shared = HexSystemCommandBus()

    private var handler: (@MainActor @Sendable (HexSystemCommand) async -> Result<String, HexIntentError>)?

    func register(_ handler: @escaping @MainActor @Sendable (HexSystemCommand) async -> Result<String, HexIntentError>) {
        self.handler = handler
    }

    @discardableResult
    func dispatch(_ command: HexSystemCommand) async -> Result<String, HexIntentError> {
        guard let handler else { return .failure(.unavailable) }
        return await handler(command)
    }
}

nonisolated struct StopHexDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish dictation"
    static let description = IntentDescription("Stops recording, transcribes on device and copies the text.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        _ = try await HexSystemCommandBus.shared.dispatch(.stopDictation).get()
        return .result()
    }
}

nonisolated struct CancelHexDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancel dictation"
    static let description = IntentDescription("Discards the recording.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        _ = await HexSystemCommandBus.shared.dispatch(.cancelDictation)
        return .result()
    }
}

struct HexDictationLockScreenBanner: View {
    static let backgroundTint = Color(red: 0x11 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0)

    let state: HexDictationActivityAttributes.ContentState
    let isStale: Bool

    private var activeStage: HexDictationActivityAttributes.Stage {
        if state.stage == .failed { return .failed }
        return isStale ? .copied : state.stage
    }

    var body: some View {
        HStack(spacing: 12) {
            if activeStage == .failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HexTheme.danger)
                    .frame(width: 28, height: 28)
                    .background(HexTheme.dangerSurface, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't dictate")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HexTheme.textBase)
                    Text(state.subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HexTheme.textMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if activeStage == .copied {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HexTheme.success)
                    .frame(width: 28, height: 28)
                    .background(HexTheme.layer02, in: Circle())
                Text("Copied")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HexTheme.textBase)
            } else {
                HexDotMatrixBadge(
                    columns: activeStage == .recording ? 25 : 19,
                    rows: 7,
                    pitch: 2.5,
                    cooling: activeStage == .transcribing
                )

                if activeStage == .recording {
                    Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HexTheme.textMuted)
                }
            }

            Spacer(minLength: 8)

            if activeStage == .recording {
                HStack(spacing: 6) {
                    Button(intent: CancelHexDictationIntent()) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HexTheme.textMuted)
                            .frame(width: 34, height: 34)
                            .background(HexTheme.layer02, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel")

                    Button(intent: StopHexDictationIntent()) {
                        Text("Done")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(HexTheme.textContrast)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(HexTheme.bgContrast, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Finish dictation")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct HexDictationDynamicIslandCompactLeading: View {
    let state: HexDictationActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let isCooling = !isStale && state.stage == .transcribing
        HexDotMatrixBadge(columns: 9, rows: 5, pitch: 2.2, cooling: isCooling)
            .padding(.leading, 2)
    }
}

struct HexDictationDynamicIslandCompactTrailing: View {
    let state: HexDictationActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let isFailed = state.stage == .failed
        let isRecording = !isStale && state.stage == .recording
        let isCooling = !isStale && state.stage == .transcribing
        if isFailed {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HexTheme.danger)
                .padding(.trailing, 4)
        } else if isRecording {
            Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HexTheme.warmPearl)
                .frame(maxWidth: 44, alignment: .trailing)
                .padding(.trailing, 3)
        } else {
            Image(systemName: isCooling ? "ellipsis" : "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isCooling ? HexTheme.agentBlue : HexTheme.textBase)
                .padding(.trailing, 4)
        }
    }
}

struct HexDictationDynamicIslandMinimal: View {
    let state: HexDictationActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let isFailed = state.stage == .failed
        let isCooling = !isStale && state.stage == .transcribing
        if isFailed {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HexTheme.danger)
        } else {
            HexDotMatrixBadge(columns: 7, rows: 5, pitch: 2.1, cooling: isCooling)
        }
    }
}
