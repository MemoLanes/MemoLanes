use std::io::Cursor;

use chrono::{DateTime, NaiveDate};
use memolanes_core::{
    archive::{write_mldx, MldxReader},
    journey_data::JourneyData,
    journey_header::{JourneyHeader, JourneyKind, JourneyType},
    journey_vector::JourneyVector,
    raw_data::SerializedJourneyRawData,
};

fn archive_with_bad_first_record(bad_attachment: bool) -> MldxReader<Cursor<Vec<u8>>> {
    let header = JourneyHeader {
        id: "a".into(),
        revision: "1".into(),
        journey_date: NaiveDate::default(),
        created_at: DateTime::UNIX_EPOCH,
        updated_at: None,
        start: None,
        end: None,
        journey_type: JourneyType::Vector,
        journey_kind: JourneyKind::DefaultKind,
        note: None,
        postprocessor_algo: None,
        has_raw_data: false,
        transport_details: None,
    };
    let mut first = header.clone();
    let second = JourneyHeader {
        id: "b".into(),
        ..header
    };
    if bad_attachment {
        first.has_raw_data = true;
    } else {
        // The header claims a bitmap but the payload contains a vector.
        first.journey_type = JourneyType::Bitmap;
    }
    let mut output = Cursor::new(Vec::new());
    write_mldx(
        vec![first, second],
        |_| {
            Ok(JourneyData::Vector(JourneyVector {
                track_segments: vec![],
            }))
        },
        |id| {
            Ok((bad_attachment && id == "a")
                .then(|| SerializedJourneyRawData::from_bytes(vec![0, 0])))
        },
        &mut output,
        true,
        None,
    )
    .unwrap();
    MldxReader::open(output).unwrap()
}

#[test]
fn a_failed_read_stops_traversal_even_if_the_visitor_ignores_it() {
    for bad_attachment in [false, true] {
        let mut reader = archive_with_bad_first_record(bad_attachment);
        let mut visited = Vec::new();
        let result = reader.visit_journeys(|header, payload| {
            visited.push(header.id);
            assert!(payload.read().is_err());
            Ok(())
        });
        assert!(result.is_err());
        assert_eq!(visited, ["a"]);
    }
}

#[test]
fn skipping_a_bad_record_preserves_the_next_record() {
    let mut reader = archive_with_bad_first_record(true);
    let mut visited = Vec::new();
    reader
        .visit_journeys(|header, payload| {
            if header.id == "a" {
                return Ok(());
            }
            let (data, raw) = payload.read()?;
            assert!(!header.has_raw_data);
            assert!(raw.is_none());
            assert!(matches!(data, JourneyData::Vector(_)));
            visited.push(header.id);
            Ok(())
        })
        .unwrap();
    assert_eq!(visited, ["b"]);
}
