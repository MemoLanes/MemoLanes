use std::collections::HashMap;

use anyhow::Result;

use flutter_rust_bridge::{frb, DartFnFuture};
use geo_data_format::Worldview as GeoWorldview;

pub use crate::achievement::layer::AchievementLayer;
use crate::achievement::region;
pub use crate::achievement::region::{
    LevelSummary, RegionDetail, RegionEntity, RegionKind, RegionLevelView,
};
pub use geo_data_format::GeoEntityId;

#[derive(Debug, Clone)]
pub struct RegionGeometry {
    pub entity_id: GeoEntityId,
    pub worldview: Worldview,
    pub bounds: crate::utils::MapBounds,
    pub feature_geojson: String,
}

pub fn region_geometry(entity_id: GeoEntityId) -> Result<Option<RegionGeometry>> {
    crate::api::api::get().storage.region_geometry(entity_id)
}

/// Resolve a map tap with the same worldview and grid used for visited area.
/// The client intersects this path with the unlocked siblings on its current card.
pub fn region_path_at(lng: f64, lat: f64) -> Result<Vec<GeoEntityId>> {
    use crate::journey_bitmap::{BlockKey, TileKey};
    use bitmap_geometry::{
        plane_for_latitude, project_mercator, project_polar_laea, BitmapPlane, BITMAP_WIDTH,
        TILE_WIDTH,
    };
    anyhow::ensure!(
        lng.is_finite() && (-90.0..=90.0).contains(&lat),
        "invalid map coordinate"
    );
    let lng = (lng + 180.0).rem_euclid(360.0) - 180.0;
    let plane = plane_for_latitude(lat);
    let (x, y) = match plane {
        BitmapPlane::Mercator => project_mercator(lng, lat),
        _ => project_polar_laea(lng, lat, plane),
    };
    let block_axis = |pixel: f64| {
        ((pixel.floor() as i64) / BITMAP_WIDTH).clamp(0, plane.grid_width() * TILE_WIDTH - 1)
    };
    let (x, y) = (block_axis(x), block_axis(y));
    let tile = TileKey::new(plane, (x / TILE_WIDTH) as u16, (y / TILE_WIDTH) as u16);
    let block = BlockKey::from_x_y((x % TILE_WIDTH) as u8, (y % TILE_WIDTH) as u8);
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| {
            let geo = store.geo()?;
            let Some(id) = geo.entity_of_block(tile, block)? else {
                return Ok(Vec::new());
            };
            Ok(std::iter::once(id).chain(geo.ancestors(id)).collect())
        })
}

// `GeoEntityId` (external `geo_data_format`) keys `RegionLevelView.entries` /
// `RegionDetail.children`. Mirror its field so Dart gets a value class with
// `==`/`hashCode` (usable as a `Map` key, buildable from an int), not an opaque box.
#[frb(mirror(GeoEntityId))]
pub struct _GeoEntityId(pub u32);

// TODO: Keep this as a Dart-facing wrapper instead of `#[frb(mirror(GeoWorldview))]`.
// FRB mirror types can expose methods already implemented on the original type
// via `#[frb(external)]`, but cannot add bridge-local methods to the mirror.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Worldview {
    Iso,
    Chn,
    Usa,
}

impl Worldview {
    #[frb(sync, getter)]
    pub fn asset_path(&self) -> String {
        format!("assets/geo/geo_data_{}.bin", self.inner().spec().id)
    }

    #[frb(sync)]
    pub fn from_id(id: &str) -> Option<Self> {
        GeoWorldview::from_id(id).ok().map(Self::from)
    }

    #[frb(sync, getter)]
    pub fn id(&self) -> String {
        self.inner().spec().id.to_owned()
    }

    #[frb(sync)]
    pub fn default_value() -> Self {
        Self::from(GeoWorldview::ALL[0])
    }

    fn inner(self) -> GeoWorldview {
        match self {
            Self::Iso => GeoWorldview::Iso,
            Self::Chn => GeoWorldview::Chn,
            Self::Usa => GeoWorldview::Usa,
        }
    }
}

impl From<GeoWorldview> for Worldview {
    fn from(worldview: GeoWorldview) -> Self {
        match worldview {
            GeoWorldview::Iso => Self::Iso,
            GeoWorldview::Chn => Self::Chn,
            GeoWorldview::Usa => Self::Usa,
        }
    }
}

impl From<Worldview> for GeoWorldview {
    fn from(worldview: Worldview) -> Self {
        worldview.inner()
    }
}

pub async fn activate_geo_data(
    worldview: Worldview,
    load_asset: impl Fn() -> DartFnFuture<Result<Vec<u8>>>,
) -> Result<()> {
    let expected = crate::geo_provenance::bundled_provenance_hash(worldview.into())
        .ok_or_else(|| anyhow::anyhow!("this build has no bundled geo data"))?;
    let storage = &crate::api::api::get().storage;
    if storage.open_installed_geo_data(worldview.into(), expected)? {
        return Ok(());
    }
    let replacement = load_asset()
        .await
        .and_then(|bytes| storage.init_or_change_geo_data(worldview.into(), expected, &bytes));
    match replacement {
        Err(error) if storage.has_coverage_during_display_repair(worldview.into(), expected) => {
            warn!("could not repair {worldview:?} display; continuing with installed coverage: {error:#}");
            Ok(())
        }
        result => result,
    }
}

/// Explored area for a single layer.
pub fn get_explored_area(layer: AchievementLayer) -> Result<u64> {
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| store.explored_area_m2(layer))
}

/// Explored area for every layer, read under one snapshot so they can't skew.
pub fn get_explored_area_by_layer() -> Result<HashMap<AchievementLayer, u64>> {
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| {
            AchievementLayer::ALL_LAYERS
                .into_iter()
                .map(|layer| Ok((layer, store.explored_area_m2(layer)?)))
                .collect()
        })
}

// Regions (layered): Flutter Rust Bridge entry points over `achievement::region`.

pub fn region_levels() -> Result<HashMap<RegionKind, LevelSummary>> {
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| Ok(region::region_levels(store.geo()?)))
}

pub fn region_level_view(layer: AchievementLayer, level: RegionKind) -> Result<RegionLevelView> {
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| {
            let ids = region::level_scope(store.geo()?, level)?;
            let areas = store.region_areas(layer, &ids)?;
            region::level_view(store.geo()?, level, &ids, &areas)
        })
}

pub fn region_detail(
    entity_id: GeoEntityId,
    layer: AchievementLayer,
) -> Result<Option<RegionDetail>> {
    crate::api::api::get()
        .storage
        .with_achievement_read(|store| {
            let ids = region::detail_scope(store.geo()?, entity_id);
            let areas = store.region_areas(layer, &ids)?;
            region::detail_view(store.geo()?, entity_id, &areas)
        })
}
