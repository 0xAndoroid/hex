import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct HexDictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HexDictationActivityAttributes.self) { context in
            HexDictationLockScreenBanner(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(HexDictationLockScreenBanner.backgroundTint)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let isFailed = context.state.stage == .failed
            let isRecording = !context.isStale && context.state.stage == .recording
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HexDictationLockScreenBanner(state: context.state, isStale: context.isStale)
                }
            } compactLeading: {
                HexDictationDynamicIslandCompactLeading(state: context.state, isStale: context.isStale)
            } compactTrailing: {
                HexDictationDynamicIslandCompactTrailing(state: context.state, isStale: context.isStale)
            } minimal: {
                HexDictationDynamicIslandMinimal(state: context.state, isStale: context.isStale)
            }
            .keylineTint(isFailed ? HexTheme.danger : (isRecording ? HexTheme.warmPearl : HexTheme.agentBlue))
        }
    }
}
