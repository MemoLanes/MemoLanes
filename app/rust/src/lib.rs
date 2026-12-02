#![allow(clippy::new_without_default)]

#[macro_use]
extern crate log;
#[macro_use]
extern crate anyhow;
#[macro_use]
extern crate lazy_static;

#[rustfmt::skip]
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
#[rustfmt::skip]
pub mod build_info;
pub mod geo_provenance;

pub mod achievement;
pub mod api;
pub mod archive;
pub mod cache_db;
mod display_geometry;
pub mod export_data;
pub mod flight_track_processor;
pub mod geo;
pub mod gps;
pub mod gps_processor;
pub mod gpx_file_utils;
pub mod import_data;
pub mod journey_bitmap;
pub mod journey_data;
pub mod journey_date_picker;
pub mod journey_header;
pub mod journey_snapshot;
pub mod journey_vector;
pub mod legacy_raw_data;
mod logs;
pub mod main_db;
mod protos;
pub mod raw_data;
mod recording;
pub mod renderer;
mod spherical_geometry;
pub mod storage;
pub mod transport_details;
pub mod utils;
