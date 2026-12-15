pub use memolanes_core::gps::*;

use flutter_rust_bridge::frb;

#[frb(mirror(Point), non_opaque)]
pub struct _Point {
    pub latitude: f64,
    pub longitude: f64,
}

#[frb(mirror(RawGPSPoint), non_opaque)]
pub struct _RawGPSPoint {
    pub point: Point,
    pub timestamp_ms: Option<i64>,
    pub accuracy: Option<f32>,
    pub altitude: Option<f32>,
    pub speed: Option<f32>,
}

#[frb(mirror(ExtendedRawGPSPoint), non_opaque)]
pub struct _ExtendedRawGPSPoint {
    pub raw_gps_point: RawGPSPoint,
    pub received_timestamp_ms: i64,
}
