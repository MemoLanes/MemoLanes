import ActivityKit
import Flutter
import TraceletSDK
import UIKit

@available(iOS 17.0, *)
@MainActor
final class RecordingLiveActivityRecovery: NSObject {
    static let shared = RecordingLiveActivityRecovery()
    private var lastActivity: Activity<TraceletActivityAttributes>?
    private var wasDisabled = false

    // A fix can arrive while Tracelet is still requesting the card.
    private var latestAccuracy: RecordingAccuracy?

    func observeForeground() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(restoreIfNeeded),
            name: UIScene.didActivateNotification,
            object: nil
        )
        // Settings can turn access off and back on during a single background trip.
        Task {
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
                if !enabled {
                    wasDisabled = true
                } else if wasDisabled && UIApplication.shared.applicationState == .active {
                    restoreIfNeeded()
                }
            }
        }
        Task {
            for await activity in Activity<TraceletActivityAttributes>.activityUpdates {
                guard let startedAt = TraceletSdk.shared.configManager?.getLiveActivityConfig()?.startedAt,
                      activity.content.state.startedAt == startedAt else { continue }
                lastActivity = activity
                await latestAccuracy?.apply(to: activity)
            }
        }
    }

    fileprivate func updateAccuracy(_ accuracy: RecordingAccuracy) async {
        latestAccuracy = accuracy
        for activity in Activity<TraceletActivityAttributes>.activities {
            await accuracy.apply(to: activity)
        }
    }

    @objc fileprivate func restoreIfNeeded() {
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let reauthorized = wasDisabled && enabled
        wasDisabled = !enabled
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
        guard enabled else { return }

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
        switch Self.foregroundAction(for: lastActivity?.activityState, reauthorized: reauthorized) {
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

    static func foregroundAction(for state: ActivityState?, reauthorized: Bool = false) -> ForegroundAction {
        switch state {
        case nil: return .retry
        case .ended: return .replace
        // Respect a swipe dismissal unless the user explicitly re-enabled access.
        case .dismissed where reauthorized: return .replace
        default: return .keep
        }
    }
}

@available(iOS 17.0, *)
struct RecordingAccuracy {
    let startedAt: Date
    let expiresAt: Date
    let meters: Int

    func apply(to activity: Activity<TraceletActivityAttributes>) async {
        var state = activity.content.state
        guard state.startedAt == startedAt, expiresAt > Date(),
              activity.activityState == .active || activity.activityState == .stale else { return }
        // Tracelet owns the payload type. Its dynamic status carries the accuracy.
        state.status = "recording:\(meters)"
        await activity.update(ActivityContent(state: state, staleDate: expiresAt))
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
        case "areActivitiesEnabled":
            if #available(iOS 17.0, *) {
                result(ActivityAuthorizationInfo().areActivitiesEnabled)
            } else {
                result(nil)
            }
        case "restoreIfNeeded":
            if #available(iOS 17.0, *), UIApplication.shared.applicationState == .active {
                RecordingLiveActivityRecovery.shared.restoreIfNeeded()
            }
            result(nil)
        case "updateAccuracy":
            guard #available(iOS 17.0, *) else { result(nil); return }
            guard let args = call.arguments as? [String: NSNumber],
                  let start = args["startedAtMs"], let expiry = args["expiresAtMs"],
                  let meters = args["meters"] else {
                result(FlutterError(code: "INVALID_ACCURACY", message: "Invalid recording accuracy", details: nil))
                return
            }
            let accuracy = RecordingAccuracy(
                startedAt: Date(timeIntervalSince1970: start.doubleValue / 1000),
                expiresAt: Date(timeIntervalSince1970: expiry.doubleValue / 1000),
                meters: meters.intValue
            )
            Task {
                await RecordingLiveActivityRecovery.shared.updateAccuracy(accuracy)
                result(nil)
            }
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
