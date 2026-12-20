pub use memolanes_core::transport_details::*;

use flutter_rust_bridge::frb;

#[frb(mirror(TransportDetails), opaque)]
pub struct _TransportDetails {}
