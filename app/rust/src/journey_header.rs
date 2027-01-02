pub use memolanes_core::journey_header::*;

use crate::transport_details::TransportDetails;
use chrono::{DateTime, NaiveDate, Utc};
use flutter_rust_bridge::frb;

#[frb(mirror(JourneyType), non_opaque)]
pub enum _JourneyType {
    Vector = 0,
    Bitmap = 1,
}

#[frb(mirror(JourneyKind), non_opaque)]
pub enum _JourneyKind {
    DefaultKind = 0,
    Flight = 1,
}

#[frb(mirror(JourneyInfo), non_opaque)]
pub struct _JourneyInfo {
    pub journey_date: NaiveDate,
    pub start_time: Option<DateTime<Utc>>,
    pub end_time: Option<DateTime<Utc>>,
    pub journey_kind: JourneyKind,
    pub note: Option<String>,
}

#[frb(mirror(JourneyHeader), non_opaque)]
pub struct _JourneyHeader {
    pub id: String,
    pub revision: String,
    pub journey_date: NaiveDate,
    pub created_at: DateTime<Utc>,
    pub updated_at: Option<DateTime<Utc>>,
    pub start: Option<DateTime<Utc>>,
    pub end: Option<DateTime<Utc>>,
    pub journey_type: JourneyType,
    pub journey_kind: JourneyKind,
    pub note: Option<String>,
    pub postprocessor_algo: Option<String>,
    pub has_raw_data: bool,
    pub transport_details: Option<TransportDetails>,
}
