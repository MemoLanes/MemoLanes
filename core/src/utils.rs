use std::{f64::consts::PI, io::Read};

use chrono::NaiveDate;

pub use crate::journey_bitmap::get_bounds_from_journey_bitmap;

// https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames
// TODO: remove these two duplicated functions once we have the new rendering system.
pub fn lng_lat_to_tile_x_y(lng: f64, lat: f64, zoom: i32) -> (i32, i32) {
    let n = f64::powi(2.0, zoom);
    let lat_rad = (lat / 180.0) * PI;
    let x = ((lng + 180.0) / 360.0) * n;
    let y = (1.0 - ((lat_rad.tan() + 1.0 / lat_rad.cos()).ln() / PI)) / 2.0 * n;
    (x.floor() as i32, y.floor() as i32)
}

pub fn tile_y_to_lat(y: i32, zoom: i32) -> f64 {
    let n = f64::powi(2.0, zoom);
    (f64::atan(f64::sinh(PI * (1.0 - (2.0 * y as f64) / n))) * 180.0) / PI
}

pub fn tile_x_y_to_lng_lat(x: i32, y: i32, zoom: i32) -> (f64, f64) {
    let n = f64::powi(2.0, zoom);
    let lng = (x as f64 / n) * 360.0 - 180.0;
    (lng, tile_y_to_lat(y, zoom))
}

#[derive(Debug, Copy, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct MapBounds {
    pub west: f64,
    pub south: f64,
    pub east: f64,
    pub north: f64,
}

// We could just use num days from ce instead of epoch, but ce is quite far
// away and we use varint for serialization, so epoch can make it a bit more
// efficient.
pub fn date_to_days_since_epoch(date: NaiveDate) -> i32 {
    date.to_epoch_days()
}

pub fn date_of_days_since_epoch(days: i32) -> NaiveDate {
    NaiveDate::from_epoch_days(days).expect("invalid number of days")
}

pub fn validate_magic_header<T: Read>(
    reader: &mut T,
    expected_header: &[u8; 2],
) -> anyhow::Result<()> {
    let mut magic_header: [u8; 2] = [0; 2];
    reader.read_exact(&mut magic_header)?;
    if &magic_header != expected_header {
        bail!(
            "Invalid magic header, expect: {:?}, got: {:?}",
            expected_header,
            magic_header
        );
    };
    Ok(())
}

#[cfg(test)]
mod tests {
    use chrono::{FixedOffset, NaiveDate, TimeZone, Utc};

    use crate::utils::{date_of_days_since_epoch, date_to_days_since_epoch};

    #[test]
    fn days_since_epoch() {
        let check = |y, m, d, expected_days| {
            let date = NaiveDate::from_ymd_opt(y, m, d).unwrap();
            let days = date_to_days_since_epoch(date);
            assert_eq!(days, expected_days);
            assert_eq!(date, date_of_days_since_epoch(days));
        };
        check(1970, 1, 1, 0);
        check(2024, 2, 29, 19782);
        check(1938, 8, 23, -11454);
    }

    #[test]
    fn naive_date_is_local_date() {
        let utc = Utc.with_ymd_and_hms(2024, 3, 31, 23, 0, 0).unwrap();
        assert_eq!(utc.to_rfc3339(), "2024-03-31T23:00:00+00:00");
        let plus8 = utc.with_timezone(&FixedOffset::east_opt(8 * 3600).unwrap());
        assert_eq!(plus8.to_rfc3339(), "2024-04-01T07:00:00+08:00");
        assert_eq!(utc.date_naive().to_string(), "2024-03-31");
        assert_eq!(plus8.date_naive().to_string(), "2024-04-01");
    }
}
