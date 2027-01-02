import ActivityKit
import SwiftUI
import WidgetKit

// Widget-side payload matching TraceletSDK (Apache-2.0), without linking the SDK.
struct TraceletActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let status: String
        let startedAt: Date?
        let showTimer: Bool
    }

    let title: String
}

private let lockScreenBackground = Color(red: 36 / 255, green: 40 / 255, blue: 41 / 255)

private extension TraceletActivityAttributes.ContentState {
    // Tracelet starts with "recording". The app appends rounded meters on fresh fixes.
    var isRecording: Bool { status == "recording" || status.hasPrefix("recording:") }
    var statusTitle: LocalizedStringKey { isRecording ? "status_recording" : "status_unknown" }
    var accessibilityTitle: LocalizedStringKey { isRecording ? statusTitle : "accessibility_unknown" }
    var symbol: String { isRecording ? "record.circle" : "questionmark.circle" }
    var locationSymbol: String { isRecording ? "location.viewfinder" : symbol }
    var color: Color { isRecording ? Color(red: 0.71, green: 0.93, blue: 0.32) : .secondary }

    var statusIcon: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityLabel(Text(accessibilityTitle))
    }

    var statusBadge: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text(statusTitle)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(color.opacity(0.13), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityTitle))
    }

    var statusLabel: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(statusTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityTitle))
    }

    @ViewBuilder
    func detail(isStale: Bool) -> some View {
        if isRecording {
            Group {
                if !isStale, let meters = Int(status.dropFirst("recording:".count)) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(verbatim: String(meters))
                        Text(verbatim: "m").font(.subheadline)
                    }
                } else {
                    Text(verbatim: "—")
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        } else {
            Text("open_app")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.67))
        }
    }
}

private struct RecordingActivityPanel: View {
    let state: TraceletActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state.locationSymbol)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(state.color)
                .frame(width: 44, height: 44)
                .background(state.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("app_name")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                state.statusLabel
                    .font(.headline)
            }
            .layoutPriority(1)
            VStack(alignment: .trailing, spacing: 3) {
                if state.isRecording {
                    Text("location_accuracy")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
                state.detail(isStale: isStale)
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
        .padding(15)
        .padding(.trailing, 4)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .foregroundStyle(.white)
    }
}

@main
struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TraceletActivityAttributes.self) { context in
            RecordingActivityPanel(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(lockScreenBackground)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                            .foregroundStyle(state.color)
                            .accessibilityHidden(true)
                        Text("app_name")
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.system(size: 13, weight: .medium))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.isRecording {
                        Text("location_accuracy")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        state.statusLabel
                            .font(.title3.weight(.semibold))
                            .layoutPriority(1)
                        state.detail(isStale: context.isStale)
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .frame(minHeight: 43)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .foregroundStyle(.white)
                }
            } compactLeading: {
                state.statusIcon
            } compactTrailing: {
                state.statusBadge
            } minimal: {
                state.statusIcon
            }
            .contentMargins(.horizontal, 34, for: .expanded)
            .keylineTint(state.color)
        }
    }
}

#Preview("Lock screen", as: .content, using: TraceletActivityAttributes(title: "MemoLanes")) {
    RecordingLiveActivity()
} contentStates: {
    TraceletActivityAttributes.ContentState(status: "recording:5", startedAt: .now, showTimer: false)
    TraceletActivityAttributes.ContentState(status: "recording", startedAt: .now, showTimer: false)
    TraceletActivityAttributes.ContentState(status: "Tracking stopped", startedAt: nil, showTimer: false)
}

#Preview("Expanded island", as: .dynamicIsland(.expanded), using: TraceletActivityAttributes(title: "MemoLanes")) {
    RecordingLiveActivity()
} contentStates: {
    TraceletActivityAttributes.ContentState(status: "recording:5", startedAt: .now, showTimer: false)
    TraceletActivityAttributes.ContentState(status: "recording", startedAt: .now, showTimer: false)
    TraceletActivityAttributes.ContentState(status: "Tracking stopped", startedAt: nil, showTimer: false)
}
