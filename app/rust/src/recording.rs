use anyhow::Result;
use chrono::DateTime;

use crate::gps::{ExtendedRawGPSPoint, Point};
use crate::gps_processor::{GpsPreprocessor, ProcessResult};
use crate::journey_date_picker::BoundaryTracker;
use crate::main_db::FinalizeJourneyResult;
use crate::storage::Storage;

// Allow small clock differences without rejecting fixes delivered from the cache.
const MAX_FUTURE_OFFSET_MS: i64 = 30_000;

pub(crate) struct RecordedLocation {
    pub process_result: ProcessResult,
    pub previous_point: Option<Point>,
    pub previous_journey_finalized: FinalizeJourneyResult,
}

impl RecordedLocation {
    fn ignored(previous_journey_finalized: FinalizeJourneyResult) -> Self {
        Self {
            process_result: ProcessResult::Ignore,
            previous_point: None,
            previous_journey_finalized,
        }
    }
}

fn capture_timestamp_ms(data: &ExtendedRawGPSPoint) -> Option<i64> {
    let timestamp_ms = data.raw_gps_point.timestamp_ms?;
    DateTime::from_timestamp_millis(timestamp_ms)?;
    (timestamp_ms.saturating_sub(data.received_timestamp_ms) <= MAX_FUTURE_OFFSET_MS)
        .then_some(timestamp_ms)
}

pub(crate) struct RecordingState {
    preprocessor: GpsPreprocessor,
    pub(crate) boundary: BoundaryTracker,
}

impl RecordingState {
    pub(crate) fn new(range_ms: Option<(i64, i64)>) -> Self {
        Self {
            preprocessor: GpsPreprocessor::from_last_timestamp(range_ms.map(|(_, end)| end)),
            boundary: BoundaryTracker::from_range(range_ms),
        }
    }

    pub(crate) fn finalize(
        &mut self,
        storage: &Storage,
        drop_covered_small_journey: bool,
    ) -> Result<FinalizeJourneyResult> {
        let status = storage.finalize_ongoing_journey(drop_covered_small_journey)?;
        // A covered journey is not saved, but its ongoing rows were consumed. It
        // must still start the next recording with fresh preprocessor and boundary state.
        if status.ongoing_cleared() {
            *self = Self::new(None);
        }
        Ok(status)
    }

    pub(crate) fn try_finalize_at(
        &mut self,
        storage: &Storage,
        timestamp_ms: i64,
        drop_covered_small_journey: bool,
    ) -> Result<FinalizeJourneyResult> {
        if self.boundary.should_end_at(timestamp_ms) {
            self.finalize(storage, drop_covered_small_journey)
        } else {
            Ok(FinalizeJourneyResult::Noop)
        }
    }

    /// Archiving succeeds independently of writing the point. A failed point write
    /// can leave the in-memory GPS preprocessor advanced.
    pub(crate) fn record_location(
        &mut self,
        storage: &Storage,
        data: &ExtendedRawGPSPoint,
        drop_covered_small_journey: bool,
    ) -> Result<RecordedLocation> {
        let Some(timestamp_ms) = capture_timestamp_ms(data) else {
            return Ok(RecordedLocation::ignored(FinalizeJourneyResult::Noop));
        };
        let previous_journey_finalized =
            self.try_finalize_at(storage, timestamp_ms, drop_covered_small_journey)?;
        let location = &data.raw_gps_point;
        if !(-90.0..=90.0).contains(&location.point.latitude)
            || !(-180.0..=180.0).contains(&location.point.longitude)
            || location.accuracy.is_some_and(|a| !a.is_finite() || a < 0.0)
        {
            return Ok(RecordedLocation::ignored(previous_journey_finalized));
        }
        let previous_point = self.preprocessor.last_kept_point();
        let process_result = self.preprocessor.preprocess(location);
        storage.record_gps_data(data, process_result)?;
        if process_result != ProcessResult::Ignore {
            self.boundary.observe(timestamp_ms);
        }
        Ok(RecordedLocation {
            process_result,
            previous_point,
            previous_journey_finalized,
        })
    }
}
