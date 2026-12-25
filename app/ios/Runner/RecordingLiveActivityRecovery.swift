import ActivityKit
import Flutter
import TraceletSDK
import UIKit

@available(iOS 17.0, *)
@MainActor
final class RecordingLiveActivityRecovery: NSObject {
    static let shared = RecordingLiveActivityRecovery()
    private var lastActivity: Activity<TraceletActivityAttributes>?

    func observeForeground() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(restoreIfNeeded),
            name: UIScene.didActivateNotification,
            object: nil
        )
        Task {
            for await activity in Activity<TraceletActivityAttributes>.activityUpdates {
                guard let startedAt = TraceletSdk.shared.configManager?.getLiveActivityConfig()?.startedAt,
                      activity.content.state.startedAt == startedAt else { continue }
                lastActivity = activity
            }
        }
    }

    @objc fileprivate func restoreIfNeeded() {
        let sdk = TraceletSdk.shared
        // A background relaunch can resume native tracking before Flutter calls ready().
        let recording = sdk.stateManager?.enabled == true &&
            (sdk.isReadyState || sdk.locationEngine?.isTracking == true)
        let config = recording
            ? sdk.configManager?.getLiveActivityConfig() : nil
        let activities = Activity<TraceletActivityAttributes>.activities
        // Capture the cards before Flutter can start a new session.
        Task { await Self.endObsoleteActivities(activities, keeping: config?.startedAt) }
        guard let config, let startedAt = config.startedAt else {
            lastActivity = nil
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let currentActivities = activities.filter {
            $0.content.state.startedAt == startedAt
        }
        if let active = currentActivities.first(where: {
            $0.activityState != .ended && $0.activityState != .dismissed
        }) {
            lastActivity = active
        } else if lastActivity?.content.state.startedAt != startedAt {
            lastActivity = currentActivities.first
        }
        switch Self.foregroundAction(for: lastActivity?.activityState) {
        case .keep:
            return
        case .retry:
            // Reuse Tracelet's in-flight start guard on the initial attempt.
            sdk.updateNotification()
        case .replace:
            replaceEndedActivity(config: config, startedAt: startedAt)
        }
    }

    static func endObsoleteActivities(
        _ activities: [Activity<TraceletActivityAttributes>], keeping startedAt: Date?
    ) async {
        for activity in activities where startedAt == nil || activity.content.state.startedAt != startedAt {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func replaceEndedActivity(config: ConfigManager.LiveActivityConfig, startedAt: Date) {
        // Tracelet can retain the ended reference. Its stop still clears all cards of this type.
        do {
            lastActivity = try Activity.request(
                attributes: TraceletActivityAttributes(title: config.title),
                content: ActivityContent(
                    state: TraceletActivityAttributes.ContentState(
                        status: config.body, startedAt: startedAt, showTimer: config.showTimer
                    ),
                    staleDate: nil
                ),
                pushType: nil
            )
        } catch {
            NSLog("[RecordingLiveActivity] Replacing ended activity failed: %@\n%@",
                  String(reflecting: error), Thread.callStackSymbols.joined(separator: "\n"))
        }
    }

    enum ForegroundAction {
        case keep, retry, replace
    }

    static func foregroundAction(for state: ActivityState?) -> ForegroundAction {
        switch state {
        case nil: return .retry
        case .ended: return .replace
        // ActivityKit uses dismissed for both user and system removals.
        default: return .keep
        }
    }
}

@MainActor
func registerRecordingLiveActivityChannel(with registry: FlutterPluginRegistry) {
    let pluginKey = "MemoLanesRecordingLiveActivity"
    guard !registry.hasPlugin(pluginKey) else { return }
    guard let registrar = registry.registrar(forPlugin: pluginKey) else {
        NSLog("[RecordingLiveActivity] Registration failed: no registrar for %@", pluginKey)
        return
    }
    let channel = FlutterMethodChannel(
        name: "com.memolanes/recording_live_activity",
        binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
        switch call.method {
        case "isSupported":
            if #available(iOS 17.0, *) { result(true) } else { result(false) }
        case "restoreIfNeeded":
            if #available(iOS 17.0, *), UIApplication.shared.applicationState == .active {
                RecordingLiveActivityRecovery.shared.restoreIfNeeded()
            }
            result(nil)
        case "clearConfiguration":
            guard let config = TraceletSdk.shared.configManager else {
                result(FlutterError(code: "NOT_READY", message: "Tracelet has no configuration", details: nil))
                return
            }
            // Omitted fields are merged into the existing config, so clear this map explicitly.
            _ = config.setConfig(["liveActivityConfig": [String: Any]()])
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
