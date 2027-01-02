use memolanes_app::{
    api::api,
    gps::{ExtendedRawGPSPoint, Point, RawGPSPoint},
    main_db::{FinalizeJourneyResult, MainDb},
};
use tempdir::TempDir;

const BASE: i64 = 1_700_000_000_000;

fn point(seconds: i64, longitude: f64) -> ExtendedRawGPSPoint {
    let timestamp = BASE + seconds * 1000;
    ExtendedRawGPSPoint {
        raw_gps_point: RawGPSPoint {
            point: Point {
                latitude: 0.0,
                longitude,
            },
            timestamp_ms: Some(timestamp),
            accuracy: Some(1.0),
            altitude: None,
            speed: None,
        },
        received_timestamp_ms: timestamp,
    }
}

#[test]
fn only_valid_fixes_contribute_to_the_track_and_raw_recording() {
    let dir = TempDir::new("recording-input").unwrap();
    let folder = dir.path().to_str().unwrap();
    api::init(folder.into(), folder.into(), folder.into(), folder.into()).unwrap();
    api::toggle_raw_data_mode(true);
    let mut db = MainDb::open(folder).unwrap();
    let first = point(1, 0.0);
    api::on_location_update(first.clone(), true).unwrap();

    let mut invalid = Vec::new();
    for timestamp in [None, Some(i64::MAX), Some(i64::MIN)] {
        let mut fix = point(20, 0.0);
        fix.raw_gps_point.timestamp_ms = timestamp;
        invalid.push(fix);
    }
    for (latitude, longitude) in [
        (f64::NAN, 0.0),
        (91.0, 0.0),
        (0.0, f64::INFINITY),
        (0.0, 181.0),
    ] {
        let mut fix = point(20, longitude);
        fix.raw_gps_point.point.latitude = latitude;
        invalid.push(fix);
    }
    for accuracy in [f32::NAN, f32::INFINITY, -1.0] {
        let mut fix = point(20, 0.0);
        fix.raw_gps_point.accuracy = Some(accuracy);
        invalid.push(fix);
    }
    let mut future = point(86_400, 0.0);
    future.received_timestamp_ms = BASE + 2_000;
    invalid.push(future);
    for fix in invalid {
        assert_eq!(
            api::on_location_update(fix, true)
                .unwrap()
                .previous_journey_finalization,
            FinalizeJourneyResult::Noop
        );
    }

    // A delayed fix keeps its capture time and follows the last valid point.
    let mut delayed = point(10, 0.00002);
    delayed.received_timestamp_ms += 2 * 86_400_000;
    api::on_location_update(delayed.clone(), true).unwrap();
    let stationary = point(30, 0.00002);
    api::on_location_update(stationary.clone(), true).unwrap();
    api::toggle_raw_data_mode(false);
    api::on_location_update(point(50, 0.00002), true).unwrap();

    let raw = db
        .with_txn(|txn| txn.get_ongoing_journey_raw_data())
        .unwrap();
    assert_eq!(raw.points, [first, delayed, stationary]);
    let track = db
        .with_txn(|txn| txn.get_ongoing_journey(None))
        .unwrap()
        .unwrap();
    assert_eq!(track.track_segments.len(), 1);
    let points = &track.track_segments[0].track_points;
    assert_eq!(points.len(), 2);
    assert_eq!(points[0].longitude, 0.0);
    assert_eq!(points[1].longitude, 0.00002);
}
