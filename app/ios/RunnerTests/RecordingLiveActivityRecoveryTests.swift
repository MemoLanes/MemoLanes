import ActivityKit
import TraceletSDK
import XCTest
@testable import Runner

@available(iOS 17.0, *)
final class RecordingLiveActivityRecoveryTests: XCTestCase {
    @MainActor
    func testForegroundRemovesAnOldCardWhenRecordingWasNotRestored() async throws {
        let startedAt = Date()
        let activity = try Activity.request(
            attributes: TraceletActivityAttributes(title: "Test recording"),
            content: ActivityContent(
                state: TraceletActivityAttributes.ContentState(
                    status: "recording", startedAt: startedAt
                ),
                staleDate: nil
            )
        )

        await RecordingLiveActivityRecovery.endObsoleteActivities([activity], keeping: startedAt)
        XCTAssertEqual(activity.activityState, .active)

        await RecordingLiveActivityRecovery.endObsoleteActivities([activity], keeping: nil)
        XCTAssertFalse(Activity<TraceletActivityAttributes>.activities.contains { $0.id == activity.id })
    }

    @MainActor
    func testForegroundRetriesAnActivityThatWasNeverCreated() {
        XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: nil), .retry)
    }

    @MainActor
    func testForegroundReplacesAnEndedActivity() {
        XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: .ended), .replace)
    }

    @MainActor
    func testForegroundLeavesActiveAndDismissedActivitiesAlone() {
        for state in [ActivityState.active, .stale, .dismissed] {
            XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: state), .keep)
        }
    }
}
