use super::*;
use std::io::Cursor;

#[test]
fn shareable_archive_times_are_independent_of_the_export_clock() {
    let fixture = include_bytes!("../data/legacy_v1.mldx");
    let mut reader = MldxReader::open(Cursor::new(fixture)).unwrap();
    let id = reader.iter_journey_headers()[0].id.clone();
    let (header, data) = reader.load_single_journey(&id).unwrap().unwrap();

    // The archive timestamp can even predate the ZIP format's 1980 epoch.
    let created_at = DateTime::from_timestamp(1, 0).unwrap();
    let export = |time| {
        let mut buf = Cursor::new(Vec::new());
        export_single_journey_as_mldx(
            header.clone(),
            data.clone(),
            None,
            &mut buf,
            false,
            time,
        )
        .unwrap();
        buf.into_inner()
    };
    let bytes = export(Some(created_at));
    assert_eq!(bytes, export(Some(created_at)));
    let mut archive = MldxReader::open(Cursor::new(bytes)).unwrap();
    assert_eq!(
        archive.metadata.created_at_timestamp_sec,
        created_at.timestamp()
    );
    for i in 0..archive.zip.len() {
        assert_eq!(
            archive.zip.by_index(i).unwrap().last_modified(),
            Some(zip::DateTime::DEFAULT)
        );
    }

    let before = Utc::now().timestamp();
    let archive = MldxReader::open(Cursor::new(export(None))).unwrap();
    assert!(
        (before..=Utc::now().timestamp()).contains(&archive.metadata.created_at_timestamp_sec)
    );
}
