//! Database-backed import and export. The archive format lives in memolanes_core.
use crate::main_db;
use anyhow::{Context, Result};
use auto_context::auto_context;
pub use memolanes_core::archive::*;
use std::{
    collections::HashSet,
    io::{Read, Seek, Write},
};

#[derive(Default, Clone, Debug, PartialEq)]
pub struct MldxImportResult {
    pub imported_count: u32,
    pub skipped_count: u32,
    pub overwritten_count: u32,
    pub ignored_by_filter_count: u32,
}

#[auto_context]
pub fn import<R: Read + Seek>(
    reader: &mut MldxReader<R>,
    txn: &mut main_db::Txn,
    selected_journey_ids: Option<&HashSet<String>>,
) -> Result<MldxImportResult> {
    let mut result = MldxImportResult::default();
    reader.visit_journeys(|header, payload| {
        if selected_journey_ids.is_some_and(|ids| !ids.contains(&header.id)) {
            result.ignored_by_filter_count += 1;
            return Ok(());
        }

        let existing = txn.get_journey_header(&header.id)?;
        if existing
            .as_ref()
            .is_some_and(|old| old.revision == header.revision)
        {
            result.skipped_count += 1;
            return Ok(());
        }

        let (data, raw) = payload.read()?;
        if existing.is_some() {
            txn.delete_journey(&header.id)?;
            result.overwritten_count += 1;
        }
        txn.insert_journey_with_raw_data(header, data, raw)?;
        result.imported_count += 1;
        Ok(())
    })?;
    Ok(result)
}

#[auto_context]
pub fn export_all_journeys_as_mldx<T: Write + Seek>(
    txn: &main_db::Txn,
    writer: &mut T,
    include_raw_data: bool,
) -> Result<()> {
    let journey_headers = txn.query_journeys(None, None, None)?;
    write_mldx(
        journey_headers,
        |journey_id| txn.get_journey_data(journey_id),
        |journey_id| txn.get_journey_raw_data(journey_id),
        writer,
        include_raw_data,
        None,
    )
}
