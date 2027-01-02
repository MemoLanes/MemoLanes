pub mod test_utils;
use crate::test_utils::{draw_line1, draw_line2, draw_line3};
use chrono::NaiveDate;
use memolanes_app::main_db::{FinalizeJourneyResult, NewJourney};
use memolanes_app::{
    cache_db::LayerKind,
    gps::{ExtendedRawGPSPoint, Point, RawGPSPoint},
    gps_processor::ProcessResult,
    journey_bitmap::{area, JourneyBitmap},
    journey_data::JourneyData,
    journey_header::JourneyKind,
    storage::{Storage, DROP_COVERED_JOURNEY_MAX_AREA_CM2},
};
use std::fs;
use tempdir::TempDir;

#[test]
fn storage_for_main_map_renderer() {
    setup_storage_for_test(|storage| {
        let record = |index: i64, latitude, longitude| {
            let timestamp_ms = 1_700_000_000_000 + index * 1_000;
            storage
                .record_gps_data(
                    &ExtendedRawGPSPoint {
                        raw_gps_point: RawGPSPoint {
                            point: Point {
                                latitude,
                                longitude,
                            },
                            timestamp_ms: Some(timestamp_ms),
                            accuracy: None,
                            altitude: None,
                            speed: None,
                        },
                        received_timestamp_ms: timestamp_ms,
                    },
                    ProcessResult::Append,
                )
                .unwrap();
        };
        let assert_map = |include_ongoing, expected: &JourneyBitmap| {
            assert_eq!(
                &storage
                    .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), include_ongoing)
                    .unwrap(),
                expected,
                "include_ongoing={include_ongoing}"
            );
        };
        let empty = JourneyBitmap::new();
        assert_map(false, &empty);
        assert_map(true, &empty);

        record(0, 31.230, 121.473);
        let mut first = JourneyBitmap::new();
        first.edit().add_line(121.473, 31.230, 121.473, 31.230);
        assert_map(true, &first);
        assert_map(false, &empty);

        record(1, 31.231, 121.474);
        first = JourneyBitmap::new();
        first.edit().add_line(121.473, 31.230, 121.474, 31.231);
        assert_map(true, &first);
        assert_map(false, &empty);

        assert_eq!(
            storage.finalize_ongoing_journey(true).unwrap(),
            FinalizeJourneyResult::Saved
        );
        assert_map(false, &first);
        assert_map(true, &first);

        // A new ongoing journey overlays the cached finalized coverage without
        // connecting its first point to the previous journey's last point.
        record(2, 31.250, 121.490);
        record(3, 31.251, 121.491);
        let mut second = JourneyBitmap::new();
        second.edit().add_line(121.490, 31.250, 121.491, 31.251);
        let mut combined = first.clone();
        combined.edit().merge(second.clone());
        assert_map(false, &first);
        assert_map(true, &combined);
        assert_eq!(
            storage
                .get_latest_bitmap_for_main_map_renderer(&None, true)
                .unwrap(),
            second
        );

        assert_eq!(
            storage.finalize_ongoing_journey(true).unwrap(),
            FinalizeJourneyResult::Saved
        );
        assert_map(false, &combined);
        assert_map(true, &combined);
        assert!(storage
            .get_latest_bitmap_for_main_map_renderer(&None, true)
            .unwrap()
            .is_empty());
        assert_eq!(
            storage.finalize_ongoing_journey(true).unwrap(),
            FinalizeJourneyResult::Noop
        );
        assert_map(true, &combined);
    });
}

fn setup_storage_for_test<F>(f: F)
where
    F: FnOnce(Storage),
{
    let temp_dir = TempDir::new("test_storage").unwrap();
    let sub_folder = |sub| {
        let path = temp_dir.path().join(sub);
        fs::create_dir(&path).unwrap();
        path.into_os_string().into_string().unwrap()
    };
    let storage = Storage::init(
        sub_folder("temp/"),
        sub_folder("doc/"),
        sub_folder("support/"),
        sub_folder("cache/"),
    )
    .unwrap();
    f(storage);
}

#[test]
fn raw_data_mode_controls_capture_and_finalization() {
    for retain_raw_data in [false, true] {
        setup_storage_for_test(|mut storage| {
            use std::sync::{
                atomic::{AtomicUsize, Ordering},
                Arc,
            };
            let notifications = Arc::new(AtomicUsize::new(0));
            let callback_notifications = notifications.clone();
            storage.set_finalized_journey_changed_callback(Box::new(move |storage| {
                // Re-entering Storage verifies callbacks run after releasing
                // the database lock and can observe the committed journey.
                assert_eq!(
                    storage
                        .with_db_txn(|txn| txn.query_journeys(None, None, None))
                        .unwrap()
                        .len(),
                    1
                );
                callback_notifications.fetch_add(1, Ordering::Relaxed);
            }));
            assert!(!storage.get_raw_data_mode());
            storage.toggle_raw_data_mode(true);
            let point = ExtendedRawGPSPoint {
                raw_gps_point: RawGPSPoint {
                    point: Point {
                        latitude: 31.2304,
                        longitude: 121.4737,
                    },
                    timestamp_ms: Some(1_700_000_000_000),
                    accuracy: None,
                    altitude: None,
                    speed: None,
                },
                received_timestamp_ms: 1_700_000_000_010,
            };
            storage
                .record_gps_data(&point, ProcessResult::Append)
                .unwrap();
            storage.toggle_raw_data_mode(retain_raw_data);
            assert_eq!(storage.get_raw_data_mode(), retain_raw_data);
            let mut next_point = point.clone();
            next_point.raw_gps_point.point.latitude += 0.001;
            next_point.raw_gps_point.timestamp_ms = Some(1_700_000_001_000);
            next_point.received_timestamp_ms += 1_000;
            storage
                .record_gps_data(&next_point, ProcessResult::Append)
                .unwrap();

            let expected_points = if retain_raw_data {
                vec![point, next_point]
            } else {
                vec![point]
            };
            storage
                .with_db_txn(|txn| {
                    let pending = txn.get_ongoing_journey_raw_data()?;
                    assert_eq!(pending.points, expected_points);
                    Ok(())
                })
                .unwrap();
            assert_eq!(
                storage.finalize_ongoing_journey(true).unwrap(),
                FinalizeJourneyResult::Saved
            );
            assert_eq!(notifications.load(Ordering::Relaxed), 1);
            assert_eq!(
                storage.finalize_ongoing_journey(true).unwrap(),
                FinalizeJourneyResult::Noop
            );
            assert_eq!(notifications.load(Ordering::Relaxed), 1);
            storage
                .with_db_txn(|txn| {
                    let headers = txn.query_journeys(None, None, None)?;
                    assert_eq!(headers.len(), 1);
                    let header = &headers[0];
                    assert_eq!(header.has_raw_data, retain_raw_data);
                    assert!(!txn.get_journey_data(&header.id)?.is_empty());
                    let raw_data = txn.get_journey_raw_data(&header.id)?;
                    assert_eq!(raw_data.is_some(), retain_raw_data);
                    if let Some(raw_data) = raw_data {
                        assert_eq!(raw_data.deserialize()?.points, expected_points);
                    }
                    assert!(txn.get_ongoing_journey_raw_data()?.is_empty());
                    assert!(txn.get_ongoing_journey(None)?.is_none());
                    Ok(())
                })
                .unwrap();
        });
    }
}

#[test]
fn raw_data_mode_persists_across_restarts() {
    let temp_dir = TempDir::new("raw_data_mode_persistence").unwrap();
    let init = || {
        let dir = |name| {
            let path = temp_dir.path().join(name);
            fs::create_dir_all(&path).unwrap();
            path.to_str().unwrap().to_owned()
        };
        Storage::init(dir("temp"), dir("doc"), dir("support"), dir("cache")).unwrap()
    };
    let storage = init();
    assert!(!storage.get_raw_data_mode());
    storage.toggle_raw_data_mode(true);
    drop(storage);

    let storage = init();
    assert!(storage.get_raw_data_mode());
    storage.toggle_raw_data_mode(false);
    drop(storage);

    assert!(!init().get_raw_data_mode());
}

fn bitmap_with_point(longitude: f64, latitude: f64) -> JourneyBitmap {
    let mut bitmap = JourneyBitmap::new();
    bitmap
        .edit()
        .add_line(longitude, latitude, longitude, latitude);
    bitmap
}

fn record_point(storage: &Storage, longitude: f64, latitude: f64, process_result: ProcessResult) {
    let timestamp_ms = 1_697_349_115_000;
    storage
        .record_gps_data(
            &ExtendedRawGPSPoint {
                received_timestamp_ms: timestamp_ms,
                raw_gps_point: RawGPSPoint {
                    point: Point {
                        latitude,
                        longitude,
                    },
                    timestamp_ms: Some(timestamp_ms),
                    accuracy: None,
                    altitude: None,
                    speed: None,
                },
            },
            process_result,
        )
        .unwrap();
}

fn insert_bitmap_history(storage: &Storage, kind: JourneyKind, bitmap: JourneyBitmap) {
    storage
        .with_db_txn(|txn| {
            test_utils::insert_bitmap_journey(
                txn,
                NaiveDate::from_ymd_opt(2023, 10, 15).unwrap(),
                kind,
                bitmap,
            );
            Ok(())
        })
        .unwrap();
}

#[test]
fn discarded_journey_clears_raw_points_and_notifies_after_commit() {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };
    let (longitude, latitude) = (121.4737, 31.2304);
    setup_storage_for_test(|mut storage| {
        let history = bitmap_with_point(longitude, latitude);
        assert!(area::journey_bitmap_area_cm2(&history, None) <= DROP_COVERED_JOURNEY_MAX_AREA_CM2);
        insert_bitmap_history(&storage, JourneyKind::DefaultKind, history.clone());
        storage.toggle_raw_data_mode(true);
        record_point(&storage, longitude, latitude, ProcessResult::Append);
        assert!(!storage
            .with_db_txn(|txn| txn.get_ongoing_journey_raw_data())
            .unwrap()
            .is_empty());
        let notifications = Arc::new(AtomicUsize::new(0));
        let callback_notifications = notifications.clone();
        storage.set_finalized_journey_changed_callback(Box::new(move |storage| {
            // Re-entering Storage verifies the callback runs after the
            // committed cleanup and outside the database lock.
            storage
                .with_db_txn(|txn| {
                    assert!(txn.get_ongoing_journey(None)?.is_none());
                    assert!(txn.get_ongoing_journey_raw_data()?.is_empty());
                    assert_eq!(txn.query_journeys(None, None, None)?.len(), 1);
                    Ok(())
                })
                .unwrap();
            callback_notifications.fetch_add(1, Ordering::Relaxed);
        }));
        assert_eq!(
            storage.finalize_ongoing_journey(true).unwrap(),
            FinalizeJourneyResult::Discarded
        );
        assert_eq!(notifications.load(Ordering::Relaxed), 1);
        assert_eq!(
            storage
                .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), true)
                .unwrap(),
            history
        );
        assert_eq!(
            storage.finalize_ongoing_journey(true).unwrap(),
            FinalizeJourneyResult::Noop
        );
        assert_eq!(notifications.load(Ordering::Relaxed), 1);

        // Ignored raw-only points are cleaned up as Noop without notifying.
        record_point(&storage, longitude, latitude, ProcessResult::Ignore);
        assert_eq!(
            storage.finalize_ongoing_journey(false).unwrap(),
            FinalizeJourneyResult::Noop
        );
        assert!(storage
            .with_db_txn(|txn| txn.get_ongoing_journey_raw_data())
            .unwrap()
            .is_empty());
        assert_eq!(notifications.load(Ordering::Relaxed), 1);
    });
}

#[test]
fn finalize_keeps_journeys_outside_the_duplicate_policy() {
    let small_history = bitmap_with_point(0.0, 85.0);
    let partial_candidate = bitmap_with_point(0.0002, 85.0);
    assert!(
        area::journey_bitmap_area_cm2(&small_history, None) <= DROP_COVERED_JOURNEY_MAX_AREA_CM2
    );
    assert!(
        area::journey_bitmap_area_cm2(&partial_candidate, None)
            <= DROP_COVERED_JOURNEY_MAX_AREA_CM2
    );
    assert!(!partial_candidate.is_subset_of(&small_history));
    let mut overlap = partial_candidate.clone();
    overlap.edit().intersection(&small_history);
    assert!(!overlap.is_empty());
    let mut large_history = JourneyBitmap::new();
    large_history.edit().add_line(0.0, 0.0, 0.01, 0.0);
    assert!(
        area::journey_bitmap_area_cm2(&large_history, None) > DROP_COVERED_JOURNEY_MAX_AREA_CM2
    );

    for (name, points, history, drop_enabled) in [
        ("new coverage", vec![(0.0002, 85.0)], None, true),
        (
            "partial coverage",
            vec![(0.0002, 85.0)],
            Some((JourneyKind::DefaultKind, small_history.clone())),
            true,
        ),
        (
            "feature disabled",
            vec![(0.0, 85.0)],
            Some((JourneyKind::DefaultKind, small_history.clone())),
            false,
        ),
        (
            "flight history only",
            vec![(0.0, 85.0)],
            Some((JourneyKind::Flight, small_history)),
            true,
        ),
        (
            "large covered trip",
            vec![(0.0, 0.0), (0.01, 0.0)],
            Some((JourneyKind::DefaultKind, large_history)),
            true,
        ),
    ] {
        setup_storage_for_test(|storage| {
            let expected_count = if let Some((kind, bitmap)) = history {
                insert_bitmap_history(&storage, kind, bitmap);
                2
            } else {
                1
            };
            for (longitude, latitude) in points {
                record_point(&storage, longitude, latitude, ProcessResult::Append);
            }
            assert_eq!(
                storage.finalize_ongoing_journey(drop_enabled).unwrap(),
                FinalizeJourneyResult::Saved,
                "{name}"
            );
            assert_eq!(
                storage
                    .with_db_txn(|txn| txn.query_journeys(None, None, None))
                    .unwrap()
                    .len(),
                expected_count,
                "{name}"
            );
        });
    }
}

fn assert_cache(storage: &Storage, default: &JourneyBitmap, flight: &JourneyBitmap) {
    assert_eq!(
        &storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true
            )
            .unwrap(),
        default
    );
    assert_eq!(
        &storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::Flight)),
                true
            )
            .unwrap(),
        flight
    );
    let mut all = default.clone();
    all.edit().merge(flight.clone());
    assert_eq!(
        storage
            .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), true)
            .unwrap(),
        all
    );
}

#[test]
fn increment_journey_and_verify_cache_same_kind() {
    setup_storage_for_test(|storage| {
        let empty_bitmap = JourneyBitmap::new();

        let mut journey_bitmap1 = JourneyBitmap::new();
        draw_line1(&mut journey_bitmap1);
        let mut journey_bitmap2 = JourneyBitmap::new();
        draw_line2(&mut journey_bitmap2);

        let mut total_bitmap = JourneyBitmap::new();
        total_bitmap.edit().merge(journey_bitmap1.clone());
        total_bitmap.edit().merge(journey_bitmap2.clone());

        assert_cache(&storage, &empty_bitmap, &empty_bitmap);

        let journey1_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2025, 1, 1).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(journey_bitmap1.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        assert_cache(&storage, &journey_bitmap1, &empty_bitmap);

        let journey2_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2025, 1, 1).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(journey_bitmap2.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        assert_cache(&storage, &total_bitmap, &empty_bitmap);

        storage
            .with_db_txn(|txn| txn.delete_journey(&journey1_id))
            .unwrap();
        assert_cache(&storage, &journey_bitmap2, &empty_bitmap);
        storage
            .with_db_txn(|txn| txn.delete_journey(&journey2_id))
            .unwrap();
        assert_cache(&storage, &empty_bitmap, &empty_bitmap);
    });
}

#[test]
fn increment_journey_and_verify_cache_different_kind() {
    setup_storage_for_test(|storage| {
        let empty_bitmap = JourneyBitmap::new();

        let mut journey_bitmap1 = JourneyBitmap::new();
        draw_line1(&mut journey_bitmap1);
        let mut journey_bitmap2 = JourneyBitmap::new();
        draw_line2(&mut journey_bitmap2);

        assert_cache(&storage, &empty_bitmap, &empty_bitmap);

        let journey1_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2025, 1, 1).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(journey_bitmap1.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        assert_cache(&storage, &journey_bitmap1, &empty_bitmap);

        let journey2_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2025, 1, 1).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::Flight,
                    note: None,
                    journey_data: JourneyData::Bitmap(journey_bitmap2.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        assert_cache(&storage, &journey_bitmap1, &journey_bitmap2);

        storage
            .with_db_txn(|txn| txn.delete_journey(&journey1_id))
            .unwrap();
        assert_cache(&storage, &empty_bitmap, &journey_bitmap2);
        storage
            .with_db_txn(|txn| txn.delete_journey(&journey2_id))
            .unwrap();
        assert_cache(&storage, &empty_bitmap, &empty_bitmap);
    });
}

#[test]
fn delete_journey_invalidates_monthly_cache() {
    setup_storage_for_test(|storage| {
        let mut bitmap_jan = JourneyBitmap::new();
        draw_line1(&mut bitmap_jan);
        let mut bitmap_feb = JourneyBitmap::new();
        draw_line2(&mut bitmap_feb);

        let jan_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 1, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_jan.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        let _feb_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 2, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_feb.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate caches by reading
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();

        // Delete Jan journey
        storage
            .with_db_txn(|txn| txn.delete_journey(&jan_id))
            .unwrap();

        // get_latest should now return only Feb data
        let result = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        assert_eq!(result, bitmap_feb);
    });
}

#[test]
fn update_metadata_cross_month_invalidates_both() {
    setup_storage_for_test(|storage| {
        let mut bitmap = JourneyBitmap::new();
        draw_line1(&mut bitmap);

        let id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 3, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate caches
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();

        // Move from Mar to May
        storage
            .with_db_txn(|txn| {
                txn.update_journey_metadata(
                    &id,
                    NaiveDate::from_ymd_opt(2024, 5, 15).unwrap(),
                    None,
                    None,
                    None,
                    JourneyKind::DefaultKind,
                )
            })
            .unwrap();

        // Verify bitmap shows in May
        let result = storage
            .get_range_bitmap(
                Some((
                    NaiveDate::from_ymd_opt(2024, 5, 1).unwrap(),
                    NaiveDate::from_ymd_opt(2024, 5, 31).unwrap(),
                )),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(result, bitmap);

        // Verify bitmap NOT in Mar
        let result_mar = storage
            .get_range_bitmap(
                Some((
                    NaiveDate::from_ymd_opt(2024, 3, 1).unwrap(),
                    NaiveDate::from_ymd_opt(2024, 3, 31).unwrap(),
                )),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(result_mar, JourneyBitmap::new());
    });
}

#[test]
fn update_metadata_change_kind_invalidates_both() {
    setup_storage_for_test(|storage| {
        let mut bitmap = JourneyBitmap::new();
        draw_line1(&mut bitmap);

        let id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 3, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate caches
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();

        // Change kind from DefaultKind to Flight
        storage
            .with_db_txn(|txn| {
                txn.update_journey_metadata(
                    &id,
                    NaiveDate::from_ymd_opt(2024, 3, 15).unwrap(),
                    None,
                    None,
                    None,
                    JourneyKind::Flight,
                )
            })
            .unwrap();

        // Default should be empty
        let default_result = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        assert_eq!(default_result, JourneyBitmap::new());

        // Flight should have the bitmap
        let flight_result = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::Flight)),
                true,
            )
            .unwrap();
        assert_eq!(flight_result, bitmap);
    });
}

#[test]
fn get_range_bitmap_works() {
    setup_storage_for_test(|storage| {
        let mut bitmap_jan = JourneyBitmap::new();
        draw_line1(&mut bitmap_jan);
        let mut bitmap_mar = JourneyBitmap::new();
        draw_line2(&mut bitmap_mar);
        let mut bitmap_flight = JourneyBitmap::new();
        draw_line3(&mut bitmap_flight);

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 1, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_jan.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 3, 15).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_mar.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: NaiveDate::from_ymd_opt(2024, 1, 20).unwrap(),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::Flight,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_flight.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Range Jan-Mar for DefaultKind
        let result = storage
            .get_range_bitmap(
                Some((
                    NaiveDate::from_ymd_opt(2024, 1, 1).unwrap(),
                    NaiveDate::from_ymd_opt(2024, 3, 31).unwrap(),
                )),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();

        let mut expected = bitmap_jan.clone();
        expected.edit().merge(bitmap_mar.clone());
        assert_eq!(result, expected);

        // Range Jan only for Flight
        let flight_result = storage
            .get_range_bitmap(
                Some((
                    NaiveDate::from_ymd_opt(2024, 1, 1).unwrap(),
                    NaiveDate::from_ymd_opt(2024, 1, 31).unwrap(),
                )),
                LayerKind::JourneyKind(JourneyKind::Flight),
            )
            .unwrap();
        assert_eq!(flight_result, bitmap_flight);

        // All kinds
        let all_result = storage
            .get_range_bitmap(
                Some((
                    NaiveDate::from_ymd_opt(2024, 1, 1).unwrap(),
                    NaiveDate::from_ymd_opt(2024, 1, 31).unwrap(),
                )),
                LayerKind::All,
            )
            .unwrap();
        let mut expected_all = bitmap_jan;
        expected_all.edit().merge(bitmap_flight);
        assert_eq!(all_result, expected_all);
    });
}

fn date(s: &str) -> NaiveDate {
    NaiveDate::parse_from_str(s, "%Y-%m-%d").unwrap()
}

#[test]
fn insert_cache_delete_requery_range() {
    setup_storage_for_test(|storage| {
        let mut bitmap_jan = JourneyBitmap::new();
        draw_line1(&mut bitmap_jan);
        let mut bitmap_mar = JourneyBitmap::new();
        draw_line2(&mut bitmap_mar);

        let jan_id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-01-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_jan.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_mar.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate cache via range query
        let _ = storage
            .get_range_bitmap(
                Some((date("2024-01-01"), date("2024-03-31"))),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();

        // Delete Jan
        storage
            .with_db_txn(|txn| txn.delete_journey(&jan_id))
            .unwrap();

        // Re-query Jan-Mar: should only have Mar
        let result = storage
            .get_range_bitmap(
                Some((date("2024-01-01"), date("2024-03-31"))),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(result, bitmap_mar);

        // Re-query just Jan: should be empty
        let jan_result = storage
            .get_range_bitmap(
                Some((date("2024-01-01"), date("2024-01-31"))),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(jan_result, JourneyBitmap::new());
    });
}

#[test]
fn update_journey_data_invalidates_and_requery_correct() {
    setup_storage_for_test(|storage| {
        let mut bitmap_line1 = JourneyBitmap::new();
        draw_line1(&mut bitmap_line1);

        let id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_line1.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate cache
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();

        // Update data to line2
        let mut bitmap_line2 = JourneyBitmap::new();
        draw_line2(&mut bitmap_line2);
        storage
            .with_db_txn(|txn| {
                txn.update_journey_data_with_latest_postprocessor(
                    &id,
                    JourneyData::Bitmap(bitmap_line2.clone()),
                )
            })
            .unwrap();

        // Re-query: should return line2, not stale line1
        let result = storage
            .get_range_bitmap(
                Some((date("2024-03-01"), date("2024-03-31"))),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(result, bitmap_line2);
    });
}

#[test]
fn multiple_inserts_in_sequence_final_state_correct() {
    setup_storage_for_test(|storage| {
        let mut bitmap1 = JourneyBitmap::new();
        draw_line1(&mut bitmap1);
        let mut bitmap2 = JourneyBitmap::new();
        draw_line2(&mut bitmap2);
        let mut bitmap3 = JourneyBitmap::new();
        draw_line3(&mut bitmap3);

        // Insert 3 journeys one-at-a-time (3 separate with_db_txn), same month+kind
        let _id1 = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-10"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap1.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // After first insert: verify
        let result1 = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        assert_eq!(result1, bitmap1);

        let id2 = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap2.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // After second insert: cumulative merge
        let result2 = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        let mut expected2 = bitmap1.clone();
        expected2.edit().merge(bitmap2.clone());
        assert_eq!(result2, expected2);

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-20"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap3.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // After third insert: cumulative merge of all 3
        let result3 = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        let mut expected3 = bitmap1.clone();
        expected3.edit().merge(bitmap2.clone());
        expected3.edit().merge(bitmap3.clone());
        assert_eq!(result3, expected3);

        // Delete middle one
        storage.with_db_txn(|txn| txn.delete_journey(&id2)).unwrap();

        // Final state = journey1 + journey3
        let final_result = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();
        let mut expected_final = bitmap1;
        expected_final.edit().merge(bitmap3);
        assert_eq!(final_result, expected_final);
    });
}

#[test]
fn delete_all_clears_cache_and_requery_empty() {
    setup_storage_for_test(|storage| {
        let mut bitmap_jan = JourneyBitmap::new();
        draw_line1(&mut bitmap_jan);
        let mut bitmap_mar = JourneyBitmap::new();
        draw_line2(&mut bitmap_mar);

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-01-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_jan),
                    raw_data: None,
                })
            })
            .unwrap();

        storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::Flight,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap_mar),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate caches
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), true)
            .unwrap();

        // Delete all
        storage
            .with_db_txn(|txn| txn.delete_all_journeys())
            .unwrap();

        // get_latest should return empty
        let result = storage
            .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), true)
            .unwrap();
        assert_eq!(result, JourneyBitmap::new());

        // get_range should return empty
        let range_result = storage
            .get_range_bitmap(
                Some((date("2024-01-01"), date("2024-12-31"))),
                LayerKind::All,
            )
            .unwrap();
        assert_eq!(range_result, JourneyBitmap::new());
    });
}

#[test]
fn update_metadata_same_month_cache_still_correct() {
    setup_storage_for_test(|storage| {
        let mut bitmap = JourneyBitmap::new();
        draw_line1(&mut bitmap);

        let id = storage
            .with_db_txn(|txn| {
                txn.create_and_insert_journey(NewJourney {
                    journey_date: date("2024-03-15"),
                    start: None,
                    end: None,
                    created_at: None,
                    journey_kind: JourneyKind::DefaultKind,
                    note: None,
                    journey_data: JourneyData::Bitmap(bitmap.clone()),
                    raw_data: None,
                })
            })
            .unwrap();

        // Populate cache
        let _ = storage
            .get_latest_bitmap_for_main_map_renderer(
                &Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
                true,
            )
            .unwrap();

        // Update date within same month (Mar 15 → Mar 20), same kind
        storage
            .with_db_txn(|txn| {
                txn.update_journey_metadata(
                    &id,
                    date("2024-03-20"),
                    None,
                    None,
                    None,
                    JourneyKind::DefaultKind,
                )
            })
            .unwrap();

        // get_range for Mar should still return the bitmap
        let result = storage
            .get_range_bitmap(
                Some((date("2024-03-01"), date("2024-03-31"))),
                LayerKind::JourneyKind(JourneyKind::DefaultKind),
            )
            .unwrap();
        assert_eq!(result, bitmap);
    });
}

#[test]
fn journey_snapshot_empty_across_layers() {
    setup_storage_for_test(|storage| {
        // Several reads compose into one snapshot; with no journeys yet,
        // every layer is an empty bitmap.
        storage
            .with_journey_snapshot(|snapshot| {
                for layer_kind in [
                    LayerKind::JourneyKind(JourneyKind::DefaultKind),
                    LayerKind::JourneyKind(JourneyKind::Flight),
                    LayerKind::All,
                ] {
                    let bitmap = snapshot.finalized_bitmap(&layer_kind, None)?;
                    assert_eq!(bitmap.all_tile_keys().count(), 0);
                }
                Ok(())
            })
            .unwrap();
    });
}

#[test]
fn renderer_bitmap_none_layer_is_empty() {
    setup_storage_for_test(|storage| {
        // A finalized journey exists...
        let mut journey_bitmap = JourneyBitmap::new();
        draw_line1(&mut journey_bitmap);
        storage
            .with_db_txn(|txn| {
                test_utils::insert_bitmap_journey(
                    txn,
                    NaiveDate::from_ymd_opt(2024, 3, 15).unwrap(),
                    JourneyKind::DefaultKind,
                    journey_bitmap,
                );
                Ok(())
            })
            .unwrap();

        // ...but a `None` layer selects no finalized base, and with no
        // ongoing journey the rendered bitmap is empty.
        let bitmap = storage
            .get_latest_bitmap_for_main_map_renderer(&None, false)
            .unwrap();
        assert_eq!(bitmap.all_tile_keys().count(), 0);
    });
}

#[test]
fn explored_area_per_layer_is_consistent() {
    setup_storage_for_test(|storage| {
        let mut default_bitmap = JourneyBitmap::new();
        draw_line1(&mut default_bitmap);
        storage
            .with_db_txn(|txn| {
                test_utils::insert_bitmap_journey(
                    txn,
                    NaiveDate::from_ymd_opt(2024, 1, 1).unwrap(),
                    JourneyKind::DefaultKind,
                    default_bitmap,
                );
                Ok(())
            })
            .unwrap();
        let mut flight_bitmap = JourneyBitmap::new();
        draw_line2(&mut flight_bitmap);
        storage
            .with_db_txn(|txn| {
                test_utils::insert_bitmap_journey(
                    txn,
                    NaiveDate::from_ymd_opt(2024, 1, 2).unwrap(),
                    JourneyKind::Flight,
                    flight_bitmap,
                );
                Ok(())
            })
            .unwrap();

        // Mirrors the per-layer area the achievement API exposes.
        let area = |layer_kind| {
            storage
                .with_journey_snapshot(|snapshot| {
                    let bitmap = snapshot.finalized_bitmap(&layer_kind, None)?;
                    Ok(
                        memolanes_app::journey_bitmap::area::journey_bitmap_area_m2_rounded(
                            &bitmap, None,
                        ),
                    )
                })
                .unwrap()
        };
        let default_area = area(LayerKind::JourneyKind(JourneyKind::DefaultKind));
        let flight_area = area(LayerKind::JourneyKind(JourneyKind::Flight));
        let all_area = area(LayerKind::All);

        assert!(default_area > 0);
        assert!(flight_area > 0);
        // `All` is the union of the per-kind bitmaps, so it covers at
        // least as much as either — the consistency the comparison row
        // relies on.
        assert!(all_area >= default_area);
        assert!(all_area >= flight_area);
    });
}
