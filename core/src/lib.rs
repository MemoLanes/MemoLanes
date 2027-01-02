//! Shared journey models, track processing, bitmap geometry and MLDX files.
#![allow(clippy::new_without_default)]

#[macro_use]
extern crate log;
#[macro_use]
extern crate anyhow;

pub mod protos {
    include!(concat!(env!("OUT_DIR"), "/protos/mod.rs"));
}

pub mod archive;
pub mod flight_track_processor;
pub mod gps;
pub mod gps_processor;
pub mod journey_bitmap;
pub mod journey_data;
pub mod journey_date_picker;
pub mod journey_header;
pub mod journey_vector;
pub mod raw_data;
pub mod spherical_geometry;
pub mod transport_details;
pub mod utils;
