use std::fs;

use chrono::Utc;
use memolanes_app::{
    api::api,
    gps::{ExtendedRawGPSPoint, Point, RawGPSPoint},
    main_db::{FinalizeJourneyResult, MainDb},
};
use rusqlite::Connection;
use tempdir::TempDir;

const BASE: i64 = 1_700_000_000_000;

fn point(seconds: i64, longitude: f64) -> ExtendedRawGPSPoint {
    ExtendedRawGPSPoint {
        raw_gps_point: RawGPSPoint {
            point: Point {
                latitude: 0.0,
                longitude,
            },
            timestamp_ms: Some(BASE + seconds * 1000),
            accuracy: Some(1.0),
            altitude: None,
            speed: None,
        },
        received_timestamp_ms: Utc::now().timestamp_millis(),
    }
}

#[test]
fn recording_uses_capture_time_for_replay_and_journey_boundaries() {
    let dir = TempDir::new("api-recording").unwrap();
    let sub = |name: &str| {
        let path = dir.path().join(name);
        fs::create_dir(&path).unwrap();
        path.into_os_string().into_string().unwrap()
    };
    let support = sub("support");
    api::init(sub("temp"), sub("doc"), support.clone(), sub("cache")).unwrap();
    api::toggle_raw_data_mode(true);
    let connection = Connection::open(dir.path().join("support/main.db")).unwrap();
    let counts = || -> (i64, i64) {
        connection
            .query_row(
                "SELECT (SELECT COUNT(*) FROM ongoing_journey),
                        (SELECT COUNT(*) FROM ongoing_journey_raw_data)",
                (),
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap()
    };
    let record = |fix| api::on_location_update(fix, false).unwrap();
    record(point(1, 0.0));
    record(point(20, 0.00002));
    assert_eq!(counts(), (2, 2));
    record(point(20, 0.1));
    record(point(10, 0.2));
    assert_eq!(counts(), (2, 4));

    record(point(30, 0.00003));
    assert_eq!(counts(), (3, 5));
    let track = MainDb::open(&support)
        .unwrap()
        .with_txn(|txn| txn.get_ongoing_journey(None))
        .unwrap()
        .unwrap();
    assert_eq!(track.track_segments.len(), 1);
    let longitudes: Vec<_> = track.track_segments[0]
        .track_points
        .iter()
        .map(|p| p.longitude)
        .collect();
    assert_eq!(longitudes, [0.0, 0.00002, 0.00003]);

    let mut inaccurate = point(40, 0.00004);
    inaccurate.raw_gps_point.accuracy = Some(100.0);
    record(inaccurate);
    assert_eq!(counts(), (3, 6));
    record(point(35, 0.00004));
    assert_eq!(counts(), (4, 7));

    assert_eq!(
        api::finalize_ongoing_journey(false).unwrap(),
        FinalizeJourneyResult::Saved
    );
    assert!(!api::has_ongoing_journey().unwrap());
    assert_eq!(counts(), (0, 0));
    assert_eq!(api::list_all_journeys().unwrap().len(), 1);
    record(point(50, 0.00005));

    // Short gaps use capture time, even though the cache is drained much later.
    assert_eq!(
        api::on_location_update(point(60, 0.00006), false)
            .unwrap()
            .previous_journey_finalization,
        FinalizeJourneyResult::Noop
    );

    let next_day = point(86_400, 0.0001);
    let mut inaccurate = next_day.clone();
    inaccurate.raw_gps_point.accuracy = Some(100.0);
    let result = api::on_location_update(inaccurate, false).unwrap();
    assert_eq!(
        result.previous_journey_finalization,
        FinalizeJourneyResult::Saved
    );
    assert!(!api::has_ongoing_journey().unwrap());
    assert_eq!(counts(), (0, 1));

    let result = api::on_location_update(next_day.clone(), false).unwrap();
    assert_eq!(
        result.previous_journey_finalization,
        FinalizeJourneyResult::Noop
    );
    assert_eq!(api::list_all_journeys().unwrap().len(), 2);
    assert_eq!(counts(), (1, 2));
    record(next_day);
    assert_eq!(counts(), (1, 3));

    // Fail the raw insert after the track insert, after the previous journey has been archived.
    connection
        .execute_batch(
            "CREATE TRIGGER fail_recording_point BEFORE INSERT ON ongoing_journey_raw_data
         BEGIN SELECT RAISE(ABORT, 'injected point failure'); END;",
        )
        .unwrap();
    assert!(api::on_location_update(point(172_800, 0.0002), false).is_err());
    assert_eq!(api::list_all_journeys().unwrap().len(), 3);
    assert!(!api::has_ongoing_journey().unwrap());
    assert_eq!(counts(), (0, 0));

    connection
        .execute("DROP TRIGGER fail_recording_point", ())
        .unwrap();
    record(point(172_820, 0.0003));
    assert!(api::has_ongoing_journey().unwrap());
    assert_eq!(counts(), (1, 1));
}
