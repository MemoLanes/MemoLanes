pub mod test_utils;
use chrono::NaiveDate;
use memolanes_app::{
    api::api,
    journey_bitmap::JourneyBitmap,
    journey_header::JourneyKind::{DefaultKind, Flight},
    main_db::MainDb,
};
use tempdir::TempDir;

#[test]
fn day_map_fits_all_matching_journeys_and_excludes_other_days() -> anyhow::Result<()> {
    let dir = TempDir::new("journey_day_map")?;
    let folder = dir.path().to_str().unwrap();
    let date = NaiveDate::from_ymd_opt(2025, 1, 1).unwrap();
    let mut db = MainDb::open(folder)?;
    for (day, kind, lng) in [
        (date, DefaultKind, 110.0),
        (date, Flight, 120.0),
        (date.succ_opt().unwrap(), DefaultKind, 130.0),
    ] {
        let mut bitmap = JourneyBitmap::new();
        bitmap.edit().add_line(lng, 30.0, lng + 0.001, 30.001);
        db.with_txn(|txn| Ok(test_utils::insert_bitmap_journey(txn, day, kind, bitmap)))?;
    }
    drop(db);
    api::init(folder.into(), folder.into(), folder.into(), folder.into()).unwrap();
    let day = |kinds| api::get_map_renderer_proxy_for_journey_date_range(Some((date, date)), kinds);
    let all = day([DefaultKind, Flight].into())?.get_map_bounds().unwrap();
    assert!(all.west <= 110.0 && all.east >= 120.0 && all.east < 121.0);
    let filtered = day([DefaultKind].into())?.get_map_bounds().unwrap();
    assert!(filtered.east < 111.0);
    Ok(())
}
