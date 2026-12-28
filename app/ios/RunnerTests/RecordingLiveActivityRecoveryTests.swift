import ActivityKit
import TraceletSDK
import XCTest
@testable import Runner

@available(iOS 17.0, *)
final class RecordingLiveActivityRecoveryTests: XCTestCase {
    @MainActor
    func testAccuracyOnlyUpdatesTheMatchingRecordingWhileFresh() async throws {
        let start = Date(timeIntervalSinceNow: -60)
        let activity = try Activity.request(
            attributes: TraceletActivityAttributes(title: "Test recording"),
            content: ActivityContent(
                state: .init(status: "recording", startedAt: start), staleDate: nil
            )
        )
        let expiry = Date(timeIntervalSinceNow: 12)
        await RecordingAccuracy(startedAt: start, expiresAt: expiry, meters: 5).apply(to: activity)
        // ActivityKit may publish the new content just after update() returns.
        let deadline = ContinuousClock.now + .seconds(2)
        while activity.content.staleDate == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let content = activity.content
        XCTAssertEqual(content.state.status, "recording:5")
        XCTAssertEqual(content.state.startedAt, start)
        XCTAssertEqual(content.staleDate, expiry)
        await RecordingAccuracy(startedAt: .now, expiresAt: expiry, meters: 15).apply(to: activity)
        await RecordingAccuracy(startedAt: start, expiresAt: .distantPast, meters: 30).apply(to: activity)
        XCTAssertEqual(activity.content.state.status, "recording:5")
        await activity.end(nil, dismissalPolicy: .immediate)
    }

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

    @MainActor
    func testReauthorizationReplacesDismissedCardWithoutDuplicatingAnActiveOne() {
        XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: .dismissed, reauthorized: true), .replace)
        XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: .active, reauthorized: true), .keep)
        XCTAssertEqual(RecordingLiveActivityRecovery.foregroundAction(for: nil, reauthorized: true), .retry)
    }
}
