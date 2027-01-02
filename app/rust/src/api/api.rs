use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};

use anyhow::{Context, Result};
use auto_context::auto_context;
use chrono::{NaiveDate, Utc};
use flutter_rust_bridge::frb;

use crate::cache_db::LayerKind;
pub use crate::export_data::RawDataExportType;
use crate::frb_generated::StreamSink;
pub use crate::gps::ExtendedRawGPSPoint;
use crate::gps_processor::ProcessResult;
use crate::journey_bitmap::{BitmapPlane, JourneyBitmap};
use crate::journey_data::JourneyData;
use crate::journey_header::{JourneyHeader, JourneyInfo, JourneyKind};
use crate::legacy_raw_data::LegacyRawDataFile;
use crate::logs;
use crate::recording::RecordingState;
use crate::renderer::internal_server::{prepare_request, WebviewResponse};
use crate::renderer::MapRenderer;
use crate::storage::Storage;
use crate::{archive, build_info, export_data, main_db};

use crate::utils::{db::DbError, get_bounds_from_journey_bitmap, MapBounds};

use log::{error, info, warn};

// TODO: we have way too many locking here and now it is hard to track.
//  e.g. we could mess up with the order and cause a deadlock
#[frb(ignore)]
pub(super) struct MainState {
    pub storage: Storage,
    recording: Mutex<RecordingState>,
    main_map_state: Arc<Mutex<MainMapState>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InitError {
    DatabaseVersionTooNew,
}

static MAIN_STATE: OnceLock<Result<MainState, InitError>> = OnceLock::new();

#[frb(ignore)]
pub fn get() -> &'static MainState {
    MAIN_STATE
        .get()
        .expect("main state is not initialized")
        .as_ref()
        .expect("main state initialization failed")
}

#[frb(sync)]
pub fn short_commit_hash() -> String {
    build_info::SHORT_COMMIT_HASH.to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AppUpdateLevel {
    Normal,
    Warning,
    RecordingReminder,
}

// Generate the shared Dart model even without a native update service.
#[frb(unignore)]
pub struct AppUpdate {
    pub url: String,
    pub level: AppUpdateLevel,
    pub message: HashMap<String, String>,
    pub banner: HashMap<String, String>,
}

pub fn init(
    temp_dir: String,
    doc_dir: String,
    support_dir: String,
    system_cache_dir: String,
) -> Result<(), InitError> {
    if MAIN_STATE.get().is_some() {
        warn!("`init` is called multiple times");
    }

    let state = MAIN_STATE.get_or_init(|| {
        let (real_cache_dir, logs) = prepare_real_cache_dir(&support_dir, &system_cache_dir)
            .expect("Failed to initialize cache dir");

        // init logging
        logs::init(&real_cache_dir).expect("Failed to initialize logging");

        if let Some(logs) = logs {
            for (level, message) in logs {
                write_log(message, level);
            }
        }

        let storage = match Storage::init(temp_dir, doc_dir, support_dir, real_cache_dir) {
            Ok(storage) => storage,
            Err(error)
                if matches!(
                    error.downcast_ref::<DbError>(),
                    Some(DbError::VersionTooNew)
                ) =>
            {
                return Err(InitError::DatabaseVersionTooNew);
            }
            Err(error) => panic!("failed to initialize storage: {error:?}"),
        };

        let mut storage = storage;
        info!("initialized");

        let default_layer_filter = LayerFilter {
            current_journey: true,
            default_kind: true,
            flight_kind: false,
        };

        // Defer loading the bitmap to init_main_map, since rebuilding an uncached bitmap can be slow.
        // TODO: represent an absent renderer explicitly, including the power-saving state.
        let main_map_state = Arc::new(Mutex::new(MainMapState {
            map_renderer: MapRenderer::new(JourneyBitmap::new()),
            updates: None,
            dropped_for_power_saving: false,
            layer_filter: default_layer_filter,
        }));
        let main_map_state_copy = main_map_state.clone();
        // TODO: redesign the callback to better handle locks and avoid deadlocks
        storage.set_finalized_journey_changed_callback(Box::new(move |storage| {
            let mut main_map_state = main_map_state_copy.lock().unwrap();
            if let Err(e) = main_map_state.reload(storage) {
                error!("Failed to get latest bitmap for main map renderer: {e:?}");
            }
        }));
        info!("main map renderer initialized");

        let range_ms = storage
            .with_db_txn(|txn| txn.get_ongoing_journey_timestamp_range())
            .expect("Failed to restore ongoing journey timestamps")
            .map(|(start, end)| (start.timestamp_millis(), end.timestamp_millis()));
        Ok(MainState {
            storage,
            recording: Mutex::new(RecordingState::new(range_ms)),
            main_map_state,
        })
    });

    match state {
        Ok(_) => Ok(()),
        Err(err) => Err(*err),
    }
}

// On iOS, we use `NSCachesDirectory` for storing cache file,
// it won't be cleared by the system and also won't be included in icloud backup,
// which is exactly what we want.
// On Android, we don't use `getCacheDir()` but create our own folder under `getFilesDir()`.
// The reason is that on Android,
// the cache folder may be cleared even when the app is running,
// which is troublesome for us. Also the app request the whole cache while running,
// it will create the whole thing if missing so clearing the cache randomly doesn't provide much value.
#[allow(clippy::type_complexity)]
fn prepare_real_cache_dir(
    support_dir: &str,
    system_cache_dir: &str,
) -> Result<(String, Option<Vec<(LogLevel, String)>>)> {
    if std::env::consts::OS == "android" {
        let final_path = Path::new(support_dir).join("cache");
        // Migrate cache data
        let logs = if !final_path.exists() {
            let mut logs = Vec::new();
            logs.push((
                LogLevel::Info,
                format!("Setting up real cache dir for Android at {final_path:?}"),
            ));
            // TODO: this can be deleted when most people have rolled past this.
            let old_dir = Path::new(system_cache_dir);
            if old_dir.exists() {
                logs.push((
                    LogLevel::Info,
                    format!("Old cache dir {old_dir:?} exists, move Data"),
                ));

                std::fs::create_dir_all(&final_path).map_err(|e| {
                    logs.push((
                        LogLevel::Error,
                        format!("Failed to create final cache dir {final_path:?}: {e:?}"),
                    ));
                    e
                })?;

                let old_db = old_dir.join("cache.db");
                let new_db = final_path.join("cache.db");

                if old_db.exists() {
                    logs.push((
                        LogLevel::Info,
                        format!("Found {old_db:?}, move to {new_db:?}"),
                    ));

                    match std::fs::rename(&old_db, &new_db) {
                        Ok(()) => logs.push((
                            LogLevel::Info,
                            format!("Successfully moved cache.db to {new_db:?}"),
                        )),
                        Err(e) => {
                            logs.push((LogLevel::Error, format!("Failed to move cache.db: {e:?}")))
                        }
                    }
                }

                let old_log = old_dir.join("logs");
                let new_log = final_path.join("logs");

                if old_log.exists() {
                    logs.push((
                        LogLevel::Info,
                        format!("Found log directory {old_log:?}, move to {new_log:?}"),
                    ));

                    match std::fs::rename(&old_log, &new_log) {
                        Ok(()) => logs.push((
                            LogLevel::Info,
                            format!("Successfully moved log directory to {new_log:?}"),
                        )),
                        Err(e) => logs.push((
                            LogLevel::Error,
                            format!("Failed to move log directory: {e:?}"),
                        )),
                    }
                }
            } else {
                logs.push((
                    LogLevel::Info,
                    format!("Old cache dir {old_dir:?} does not exist, no migration needed"),
                ));
                std::fs::create_dir_all(&final_path)?;
            }
            Some(logs)
        } else {
            None
        };
        Ok((final_path.to_string_lossy().into_owned(), logs))
    } else {
        Ok((system_cache_dir.to_string(), None))
    }
}

// TODO: this design is not ideal, we need this because the `init` above uses an empty one.
pub fn init_main_map() -> Result<()> {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    main_map_state.reload(&state.storage)
}

/// The home WebView is shared across tabs. Its single listener checks the
/// visible planes' versions after a change, including imports and filtering.
pub fn subscribe_to_main_map_updates(sink: StreamSink<MainMapUpdate>) -> Result<()> {
    let mut state = get().main_map_state.lock().unwrap();
    state.updates = Some(sink);
    state.notify(MainMapUpdate::DataChanged);
    Ok(())
}

pub fn subscribe_to_log_stream(sink: StreamSink<String>) -> Result<()> {
    let mut logger = logs::FLUTTER_LOGGER.lock().unwrap();
    let old_sink = logger.take();
    *logger = Some(sink);
    // NOTE: The following code is important for flutter hot restart. We need to
    // release the `logger` lock before freeing the `old_sink`, otherwise
    // there will be a deadlock.
    drop(logger);
    let _ = old_sink;
    Ok(())
}

#[frb(sync)]
pub fn write_log(message: String, level: LogLevel) {
    match level {
        LogLevel::Info => info!("[Flutter] {}", message),
        LogLevel::Warn => warn!("[Flutter] {}", message),
        LogLevel::Error => error!("[Flutter] {}", message),
    }
}

#[derive(Debug)]
pub enum LogLevel {
    Info = 0,
    Warn = 1,
    Error = 2,
}

#[frb(opaque)]
pub struct OpaqueJourneyData {
    data: Mutex<JourneyData>,
}

impl OpaqueJourneyData {
    pub(super) fn new(journey_data: JourneyData) -> Self {
        OpaqueJourneyData {
            data: Mutex::new(journey_data),
        }
    }

    pub(super) fn into_inner(self) -> JourneyData {
        self.data.into_inner().unwrap()
    }

    pub(super) fn borrow_inner(&self) -> std::sync::MutexGuard<'_, JourneyData> {
        self.data.lock().unwrap()
    }
}

#[frb(opaque)]
pub enum MapRendererProxy {
    StaticRenderer(Mutex<MapRenderer>),
    DynamicRenderer(Arc<Mutex<MapRenderer>>),
    MainMapRenderer,
}

impl MapRendererProxy {
    pub fn handle_request(
        &mut self,
        path: String,
        query_params: HashMap<String, String>,
    ) -> Result<WebviewResponse> {
        let prepared = match self {
            MapRendererProxy::StaticRenderer(mr) => {
                prepare_request(&path, &query_params, mr.get_mut().unwrap())
            }
            MapRendererProxy::DynamicRenderer(mr) => {
                prepare_request(&path, &query_params, &mut mr.lock().unwrap())
            }
            MapRendererProxy::MainMapRenderer => {
                let mut main_map_state = get().main_map_state.lock().unwrap();
                if main_map_state.dropped_for_power_saving {
                    return Ok(WebviewResponse {
                        status: 200,
                        content_type: "application/octet-stream".to_string(),
                        body: Vec::new(),
                        headers: HashMap::from([(
                            "X-Not-Modified".to_string(),
                            "true".to_string(),
                        )]),
                    });
                }
                prepare_request(&path, &query_params, &mut main_map_state.map_renderer)
            }
        };
        // Release the shared renderer before compressing the tile range, so
        // incoming GPS fixes and edits can proceed during compression.
        Ok(prepared.finish())
    }
}

#[frb(sync)]
pub fn get_map_renderer_proxy_for_main_map() -> MapRendererProxy {
    MapRendererProxy::MainMapRenderer
}

// TODO: is this interface necessary?
#[frb(sync)]
pub fn get_empty_map_renderer_proxy() -> MapRendererProxy {
    static_map(JourneyBitmap::new())
}

fn static_map(bitmap: JourneyBitmap) -> MapRendererProxy {
    MapRendererProxy::StaticRenderer(Mutex::new(MapRenderer::new(bitmap)))
}

fn selected_layer(default_kind: bool, flight_kind: bool) -> Option<LayerKind> {
    match (default_kind, flight_kind) {
        (true, true) => Some(LayerKind::All),
        (true, false) => Some(LayerKind::JourneyKind(JourneyKind::DefaultKind)),
        (false, true) => Some(LayerKind::JourneyKind(JourneyKind::Flight)),
        (false, false) => None,
    }
}

/// Finalized journeys in an inclusive date range, or all dates when omitted.
/// An empty set of journey kinds produces an empty map.
pub fn get_map_renderer_proxy_for_journey_date_range(
    range: Option<(NaiveDate, NaiveDate)>,
    journey_kinds: HashSet<JourneyKind>,
) -> Result<MapRendererProxy> {
    Ok(static_map(journey_bitmap_for_range(range, journey_kinds)?))
}

pub fn get_journey_day_map(
    date: NaiveDate,
    journey_kinds: HashSet<JourneyKind>,
) -> Result<(MapRendererProxy, Option<MapBounds>)> {
    let mut bitmap = journey_bitmap_for_range(Some((date, date)), journey_kinds)?;
    let bounds = get_bounds_from_journey_bitmap(&mut bitmap);
    Ok((static_map(bitmap), bounds))
}

fn journey_bitmap_for_range(
    range: Option<(NaiveDate, NaiveDate)>,
    journey_kinds: HashSet<JourneyKind>,
) -> Result<JourneyBitmap> {
    let Some(layer) = selected_layer(
        journey_kinds.contains(&JourneyKind::DefaultKind),
        journey_kinds.contains(&JourneyKind::Flight),
    ) else {
        return Ok(JourneyBitmap::new());
    };
    get().storage.get_range_bitmap(range, layer)
}

fn get_map_renderer_proxy_for_journey_data_internal(
    journey_data: JourneyData,
) -> Result<(MapRendererProxy, Option<MapBounds>)> {
    let mut journey_bitmap = JourneyBitmap::new();
    journey_data.merge_into(&mut journey_bitmap.edit());

    let bounds = get_bounds_from_journey_bitmap(&mut journey_bitmap);

    let map_renderer = MapRenderer::new(journey_bitmap);
    Ok((
        MapRendererProxy::DynamicRenderer(Arc::new(Mutex::new(map_renderer))),
        bounds,
    ))
}

/// Reads the header and track together, then builds the map after releasing the database lock.
pub fn get_journey_detail(
    journey_id: &str,
) -> Result<Option<(JourneyHeader, MapRendererProxy, Option<MapBounds>)>> {
    let journey = get().storage.with_db_txn(|txn| {
        let Some(header) = txn.get_journey_header(journey_id)? else {
            return Ok(None);
        };
        Ok(Some((header, txn.get_journey_data(journey_id)?)))
    })?;
    journey
        .map(|(header, data)| {
            let (renderer, bounds) = get_map_renderer_proxy_for_journey_data_internal(data)?;
            Ok((header, renderer, bounds))
        })
        .transpose()
}

pub fn get_map_renderer_proxy_for_journey_data(
    journey_data: &OpaqueJourneyData,
) -> Result<(MapRendererProxy, Option<MapBounds>)> {
    // TODO: the clone here is not ideal, we should redesign the interface,
    // maybe consider Arc.
    let journey_data = journey_data.borrow_inner().clone();
    get_map_renderer_proxy_for_journey_data_internal(journey_data)
}

pub struct LocationUpdateResult {
    pub previous_journey_finalized: bool,
}

pub fn on_location_update(
    data: ExtendedRawGPSPoint,
    drop_covered_small_journey: bool,
) -> Result<LocationUpdateResult> {
    let state = get();
    // The idle finalizer takes this same lock. Hold it through the point write.
    let mut recording = state.recording.lock().unwrap();
    // Persist before drawing so a concurrent map reload cannot overwrite this fix with an older snapshot.
    let recorded = recording.record_location(&state.storage, &data, drop_covered_small_journey)?;

    let mut main_map_state = state.main_map_state.lock().unwrap();

    let raw_gps_point = &data.raw_gps_point;
    let last_point = recorded.previous_point;
    let process_result = recorded.process_result;
    if !main_map_state.dropped_for_power_saving && main_map_state.layer_filter.current_journey {
        let line_to_add = match process_result {
            ProcessResult::Ignore => None,
            ProcessResult::NewSegment => Some((&raw_gps_point.point, &raw_gps_point.point)),
            ProcessResult::Append => {
                let start = last_point.as_ref().unwrap_or(&raw_gps_point.point);
                Some((start, &raw_gps_point.point))
            }
        };
        match line_to_add {
            None => (),
            Some((start, end)) => {
                let previous = main_map_state.map_renderer.get_current_version();
                main_map_state.map_renderer.update(|editor| {
                    editor.add_line(start.longitude, start.latitude, end.longitude, end.latitude);
                });
                if previous != main_map_state.map_renderer.get_current_version() {
                    main_map_state.notify(MainMapUpdate::DataChanged);
                }
            }
        };
    }
    Ok(LocationUpdateResult {
        previous_journey_finalized: recorded.previous_journey_finalized
            == main_db::FinalizeJourneyResult::Saved,
    })
}

pub fn list_all_legacy_raw_data() -> Result<Vec<LegacyRawDataFile>> {
    get().storage.list_all_legacy_raw_data()
}

pub fn get_raw_data_mode() -> bool {
    get().storage.get_raw_data_mode()
}

pub fn delete_legacy_raw_data_file(filename: String) -> Result<()> {
    get().storage.delete_legacy_raw_data_file(filename)
}

pub fn delete_journey(journey_id: &str) -> Result<()> {
    get()
        .storage
        .with_db_txn(|txn| txn.delete_journey(journey_id))
}

pub fn toggle_raw_data_mode(enable: bool) {
    get().storage.toggle_raw_data_mode(enable)
}

#[frb]
#[derive(Eq, Clone, Copy, Debug, PartialEq)]
pub struct LayerFilter {
    #[frb(non_final)]
    pub current_journey: bool,
    #[frb(non_final)]
    pub default_kind: bool,
    #[frb(non_final)]
    pub flight_kind: bool,
}

pub enum MainMapUpdate {
    DataChanged,
    LayersChanged,
}

#[frb(ignore)]
pub struct MainMapState {
    pub map_renderer: MapRenderer,
    updates: Option<StreamSink<MainMapUpdate>>,
    pub dropped_for_power_saving: bool,
    pub layer_filter: LayerFilter,
}

impl MainMapState {
    fn reload(&mut self, storage: &Storage) -> Result<()> {
        self.load_layers(storage, self.layer_filter)
    }

    #[auto_context]
    fn load_layers(&mut self, storage: &Storage, filter: LayerFilter) -> Result<()> {
        if self.dropped_for_power_saving {
            self.layer_filter = filter;
            return Ok(());
        }
        let kind = selected_layer(filter.default_kind, filter.flight_kind);
        let bitmap =
            storage.get_latest_bitmap_for_main_map_renderer(&kind, filter.current_journey)?;
        self.map_renderer.replace(bitmap);
        if self.layer_filter != filter {
            self.layer_filter = filter;
            self.notify(MainMapUpdate::LayersChanged);
        } else {
            self.notify(MainMapUpdate::DataChanged);
        }
        Ok(())
    }

    fn notify(&mut self, update: MainMapUpdate) {
        if let Some(sink) = &mut self.updates {
            if sink.add(update).is_err() {
                self.updates = None;
            }
        }
    }
}

#[frb(sync)]
pub fn get_current_main_map_layer_filter() -> LayerFilter {
    get().main_map_state.lock().unwrap().layer_filter
}

pub fn set_main_map_layer_filter(new_layer_filter: &LayerFilter) -> Result<()> {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    if *new_layer_filter != main_map_state.layer_filter {
        main_map_state.load_layers(&state.storage, *new_layer_filter)?;
    }
    Ok(())
}

pub fn finalize_ongoing_journey(
    drop_covered_small_journey: bool,
) -> Result<main_db::FinalizeJourneyResult> {
    let state = get();
    state
        .recording
        .lock()
        .unwrap()
        .finalize(&state.storage, drop_covered_small_journey)
}

pub fn try_auto_finalize_journey(
    drop_covered_small_journey: bool,
) -> Result<main_db::FinalizeJourneyResult> {
    let state = get();
    state.recording.lock().unwrap().try_finalize_at(
        &state.storage,
        Utc::now().timestamp_millis(),
        drop_covered_small_journey,
    )
}

pub fn has_ongoing_journey() -> Result<bool> {
    Ok(get().recording.lock().unwrap().boundary.has_timestamps())
}

/// Lists dates that contain journeys, optionally restricted to selected layers.
///
/// `None` includes every layer; an empty set returns no dates.
pub fn journey_dates(journey_kinds: Option<HashSet<JourneyKind>>) -> Result<Vec<NaiveDate>> {
    get()
        .storage
        .with_db_txn(|txn| txn.query_journey_dates(journey_kinds.as_ref()))
}

/// Lists journeys on a date, optionally restricted to selected layers.
///
/// `None` returns every journey on the date; an empty set returns none.
pub fn list_journeys_on_date(
    year: i32,
    month: u32,
    day: u32,
    journey_kinds: Option<HashSet<JourneyKind>>,
) -> Result<Vec<JourneyHeader>> {
    let date = NaiveDate::from_ymd_opt(year, month, day).unwrap();
    get()
        .storage
        .with_db_txn(|txn| txn.query_journeys(Some(date), Some(date), journey_kinds.as_ref()))
}

pub fn list_all_journeys() -> Result<Vec<JourneyHeader>> {
    get()
        .storage
        .with_db_txn(|txn| txn.query_journeys(None, None, None))
}

pub fn has_journeys() -> Result<bool> {
    get().storage.with_db_txn(|txn| txn.has_journeys())
}

pub fn get_journey_header(journey_id: String) -> Result<Option<JourneyHeader>> {
    get()
        .storage
        .with_db_txn(|txn| txn.get_journey_header(&journey_id))
}

/// Generates a section-v2 archive and optionally includes each journey's raw
/// GPS attachment.
pub fn generate_full_archive(
    target_filepath: String,
    include_raw_data: bool,
) -> Result<ExportResult> {
    info!("generating full archive");
    get().storage.with_db_txn(|txn| {
        if !txn.has_journeys()? {
            return Ok(ExportResult::DataIsEmpty);
        }
        export_data::write_export_file(&target_filepath, |file| {
            archive::export_all_journeys_as_mldx(txn, file, include_raw_data)
        })?;
        Ok(ExportResult::Succeed)
    })
}

pub fn export_all_journeys_as_fwss(target_filepath: String) -> Result<ExportResult> {
    info!("exporting all journeys as FWSS");
    let journey_bitmap = get()
        .storage
        .get_latest_bitmap_for_main_map_renderer(&Some(LayerKind::All), false)?;
    if !journey_bitmap.has_plane_data(BitmapPlane::Mercator) {
        return Ok(ExportResult::DataIsEmpty);
    }
    export_data::write_export_file(&target_filepath, |file| {
        export_data::fow::journey_bitmap_to_fwss_file(&journey_bitmap, file)
    })?;
    Ok(ExportResult::Succeed)
}

pub fn export_all_journeys_as_gpx(target_filepath: String) -> Result<ExportResult> {
    Ok(
        if export_data::export_all_vector_journeys(
            &get().storage,
            &target_filepath,
            export_data::VectorExportFormat::Gpx,
        )? {
            ExportResult::Succeed
        } else {
            ExportResult::DataIsEmpty
        },
    )
}

pub fn export_all_journeys_as_kml(target_filepath: String) -> Result<ExportResult> {
    Ok(
        if export_data::export_all_vector_journeys(
            &get().storage,
            &target_filepath,
            export_data::VectorExportFormat::Kml,
        )? {
            ExportResult::Succeed
        } else {
            ExportResult::DataIsEmpty
        },
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ExportType {
    GPX = 0,
    KML = 1,
    FWSS = 2,
    MLDX = 3,
}

pub enum ExportResult {
    Succeed,
    DataIsEmpty,
}

enum InternalDataForExport {
    Mldx(
        Box<JourneyHeader>,
        JourneyData,
        Option<crate::raw_data::SerializedJourneyRawData>,
    ),
    Fwss(JourneyData),
    Gpx(export_data::JourneyExport),
    Kml(export_data::JourneyExport),
}

/// Uses MLDX section v2 and controls whether the journey's raw GPS attachment
/// is included. For non-MLDX formats, `include_raw_data` has no effect.
pub fn export_journey(
    target_filepath: String,
    journey_id: String,
    export_type: ExportType,
    include_raw_data: bool,
) -> Result<ExportResult> {
    let data_for_export = get().storage.with_db_txn(|txn| {
        let journey_header = txn
            .get_journey_header(&journey_id)?
            .ok_or_else(|| anyhow!("Journey {journey_id} does not exist"))?;
        let journey_data = txn.get_journey_data(&journey_id)?;

        if export_type != ExportType::MLDX {
            // A bit weird, but we allow exporting empty journey as MLDX, unlike
            // other format, this still means something (metadata).
            //  we tried to avoid having empty journey in our database.
            if journey_data.is_empty() {
                return Ok(None);
            }
        }

        match export_type {
            ExportType::MLDX => Ok(Some(InternalDataForExport::Mldx(
                Box::new(journey_header),
                journey_data,
                if include_raw_data {
                    txn.get_journey_raw_data(&journey_id)?
                } else {
                    None
                },
            ))),
            ExportType::FWSS => Ok(Some(InternalDataForExport::Fwss(journey_data))),
            ExportType::GPX => match journey_data {
                JourneyData::Bitmap(_) => Err(anyhow!("cannot export bitmap data as gpx")),
                JourneyData::Vector(vector) => Ok(Some(InternalDataForExport::Gpx(
                    export_data::JourneyExport::from_header(journey_header, vector),
                ))),
            },
            ExportType::KML => match journey_data {
                JourneyData::Bitmap(_) => Err(anyhow!("cannot export bitmap data as kml")),
                JourneyData::Vector(vector) => Ok(Some(InternalDataForExport::Kml(
                    export_data::JourneyExport::from_header(journey_header, vector),
                ))),
            },
        }
    })?;

    // Generate files after releasing the database lock. Check FoW coverage
    // before opening the destination, including when converting vector data.
    let Some(data_for_export) = data_for_export else {
        return Ok(ExportResult::DataIsEmpty);
    };
    match data_for_export {
        InternalDataForExport::Mldx(header, data, raw_data) => {
            export_data::write_export_file(&target_filepath, |file| {
                archive::export_single_journey_as_mldx(
                    *header,
                    data,
                    raw_data,
                    file,
                    include_raw_data,
                    None,
                )
            })?;
        }
        InternalDataForExport::Fwss(data) => {
            let bitmap = match data {
                JourneyData::Bitmap(bitmap) => bitmap,
                JourneyData::Vector(vector) => {
                    let mut bitmap = JourneyBitmap::new();
                    bitmap.edit().merge_vector(&vector);
                    bitmap
                }
            };
            if !bitmap.has_plane_data(BitmapPlane::Mercator) {
                return Ok(ExportResult::DataIsEmpty);
            }
            export_data::write_export_file(&target_filepath, |file| {
                export_data::fow::journey_bitmap_to_fwss_file(&bitmap, file)
            })?;
        }
        InternalDataForExport::Gpx(journey) => {
            export_data::write_export_file(&target_filepath, |file| {
                export_data::gpx::journeys_to_gpx_file(&[journey], file)
            })?;
        }
        InternalDataForExport::Kml(journey) => {
            export_data::write_export_file(&target_filepath, |file| {
                export_data::kml::journeys_to_kml_file(&[journey], file)
            })?;
        }
    }
    Ok(ExportResult::Succeed)
}

pub fn journey_has_raw_data(journey_id: String) -> Result<bool> {
    get()
        .storage
        .with_db_txn(|txn| txn.has_journey_raw_data(&journey_id))
}

/// Whether a finalized journey has a raw-data attachment, even without GPS points.
pub fn has_journeys_raw_data() -> Result<bool> {
    get().storage.with_db_txn(|txn| txn.has_journeys_raw_data())
}

pub fn delete_journey_raw_data(journey_id: String) -> Result<bool> {
    get()
        .storage
        .with_db_txn(|txn| txn.delete_journey_raw_data(&journey_id))
}

pub fn export_journey_raw_data(
    target_filepath: String,
    journey_id: String,
    export_type: RawDataExportType,
) -> Result<ExportResult> {
    let Some(raw_data) = export_data::load_journey_raw_data(&get().storage, &journey_id)? else {
        return Ok(ExportResult::DataIsEmpty);
    };

    export_data::write_export_file(&target_filepath, |file| match export_type {
        RawDataExportType::CSV => {
            export_data::raw_csv::journey_raw_data_to_csv_file(&raw_data, file)
        }
        RawDataExportType::GPX => export_data::gpx::journey_raw_data_to_gpx_file(&raw_data, file),
        RawDataExportType::KML => export_data::kml::journey_raw_data_to_kml_file(&raw_data, file),
    })?;
    Ok(ExportResult::Succeed)
}

/// Exports finalized journeys' non-empty raw data v2 attachments as CSV/GPX/KML.
pub fn export_all_journeys_raw_data(
    target_filepath: String,
    export_type: RawDataExportType,
) -> Result<ExportResult> {
    Ok(
        if export_data::export_all_raw_journeys(&get().storage, &target_filepath, export_type)? {
            ExportResult::Succeed
        } else {
            ExportResult::DataIsEmpty
        },
    )
}

#[auto_context]
pub fn export_legacy_raw_data_gpx_file(csv_filepath: String) -> Result<String> {
    get().storage.export_legacy_raw_data_gpx_file(&csv_filepath)
}

pub fn delete_all_journeys() -> Result<()> {
    info!("Delete all journeys");
    get().storage.with_db_txn(|txn| txn.delete_all_journeys())
}

pub fn update_journey_metadata(id: &str, journey_info: JourneyInfo) -> Result<()> {
    get().storage.with_db_txn(|txn| {
        txn.update_journey_metadata(
            id,
            journey_info.journey_date,
            journey_info.start_time,
            journey_info.end_time,
            journey_info.note,
            journey_info.journey_kind,
        )
    })?;
    Ok(())
}

#[derive(Debug)]
pub struct DeviceInfo {
    pub is_physical_device: bool,
    pub manufacturer: Option<String>,
    pub model: Option<String>,
    pub system_version: Option<String>,
}

#[derive(Debug)]
pub struct AppInfo {
    pub package_name: String,
    pub version: String,
    pub build_number: String,
}

pub fn delayed_init(device_info: &DeviceInfo, app_info: &AppInfo) {
    info!(
        "[delayedInit] {:?}, {:?}, commit_hash = {}",
        device_info,
        app_info,
        short_commit_hash()
    );
}

pub fn earliest_journey_date() -> Result<Option<NaiveDate>> {
    get().storage.with_db_txn(|txn| txn.earliest_journey_date())
}

pub fn export_logs(target_file_path: String) -> Result<()> {
    logs::export(&get().storage.cache_dir, &target_file_path)?;
    Ok(())
}

pub fn ten_minutes_heartbeat() {
    info!("10 minutes heartbeat");
}

pub fn main_db_require_optimization() -> Result<bool> {
    get().storage.with_db_txn(|txn| txn.require_optimization())
}

pub fn optimize_main_db() -> Result<()> {
    get().storage.with_db_txn(|txn| txn.optimize())
}

pub fn area_of_main_map() -> Option<u64> {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    if main_map_state.dropped_for_power_saving {
        None
    } else {
        Some(main_map_state.map_renderer.get_current_area())
    }
}

pub fn rebuild_cache() -> Result<()> {
    let state = get();
    state.storage.clear_all_cache()?;
    let mut main_map_state = state.main_map_state.lock().unwrap();
    main_map_state.reload(&state.storage)
}

// This is used for showing additional prompt to the user when trying to import
// multiple FoW data. Bitmap does not necessarily mean FoW data, but this is
// good enough.
pub fn contains_bitmap_journey() -> Result<bool> {
    get().storage.with_db_txn(|txn| txn.has_bitmap_journey())
}

/// flutter_rust_bridge:ignore
pub mod for_testing {
    use std::sync::{Arc, Mutex};

    use super::MainMapState;

    pub fn get_main_map_state() -> Arc<Mutex<MainMapState>> {
        super::get().main_map_state.clone()
    }
}

#[frb(sync)]
pub fn get_mapbox_access_token() -> Option<String> {
    build_info::MAPBOX_ACCESS_TOKEN.map(|x| x.to_string())
}

pub fn free_resource_for_long_time_background() {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    // TODO: ideally we want to free the whole map renderer and make it optional.
    // The current approach of having a flag and replacing the bitmap with an
    // empty one is a bit error-prone.
    if !main_map_state.dropped_for_power_saving {
        main_map_state.dropped_for_power_saving = true;
        main_map_state.map_renderer.replace(JourneyBitmap::new());
        info!("Journey bitmap for the main map is dropped for power saving.");
    }
}

pub fn reload_resource_for_foreground() -> Result<()> {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    if main_map_state.dropped_for_power_saving {
        info!("loading back main map");
        main_map_state.dropped_for_power_saving = false;
        main_map_state.reload(&state.storage)?;
        info!("main map loaded");
    }
    Ok(())
}
pub fn main_map_bitmap_check_invariant_and_debug_log() {
    let state = get();
    let mut main_map_state = state.main_map_state.lock().unwrap();
    main_map_state
        .map_renderer
        .check_bitmap_invariant_and_debug_log();
}
