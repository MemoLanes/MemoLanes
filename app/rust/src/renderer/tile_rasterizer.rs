use journey_kernel::bitmap2d::{pack_or_pairs_u64, BitMap2D};

use crate::journey_bitmap::{BitmapPlane, Block, BlockKey, JourneyBitmap, TileKey};
use crate::journey_bitmap::{BITMAP_WIDTH, BITMAP_WIDTH_OFFSET, TILE_WIDTH_OFFSET};

/// Maps a selected part of a source tile or block into the output bitmap.
#[derive(Clone, Copy)]
struct RasterRegion {
    /// Top-left output pixel, before clipping.
    origin: (i64, i64),
    /// Source subdivision selected from a 2^zoom_factor × 2^zoom_factor grid.
    sub_index: (i64, i64),
    zoom_factor: i16,
    /// Output side-length exponent; zero or negative means at most one pixel.
    size_power: i16,
}

/// Integer scaling shared by tile, block and pixel coordinate calculations.
#[inline]
fn scale_by_power_of_two(value: i64, exponent: i16) -> i64 {
    if exponent >= 0 {
        value << exponent
    } else {
        value >> -exponent
    }
}

pub(super) fn render_plane_tile_bitmap(
    journey_bitmap: &mut JourneyBitmap,
    plane: BitmapPlane,
    view_x: i64,
    view_y: i64,
    zoom: i16,
    buffer_size_power: i16,
) -> Result<BitMap2D, String> {
    let mut bitmap = BitMap2D::new(buffer_size_power as u8);
    let zoom_diff = zoom - plane.source_tile_zoom();
    let tile_x = scale_by_power_of_two(view_x, -zoom_diff);
    let tile_y = scale_by_power_of_two(view_y, -zoom_diff);

    // Below source zoom, one view contains multiple source tiles. Above it,
    // one view selects a subdivision of a single source tile.
    let tile_span = 1 << (-zoom_diff).max(0);
    let zoom_factor = zoom_diff.max(0);
    let sub_tile_mask = (1 << zoom_factor) - 1;
    let sub_index = (view_x & sub_tile_mask, view_y & sub_tile_mask);
    let tile_width_power = zoom_diff + buffer_size_power;
    let size_power = tile_width_power.min(buffer_size_power);

    for i in 0..tile_span {
        for j in 0..tile_span {
            let tile_key = TileKey::new(plane, (tile_x + i) as u16, (tile_y + j) as u16);
            add_tile_bits(
                &mut bitmap,
                journey_bitmap,
                &tile_key,
                RasterRegion {
                    origin: (
                        scale_by_power_of_two(i, tile_width_power),
                        scale_by_power_of_two(j, tile_width_power),
                    ),
                    sub_index,
                    zoom_factor,
                    size_power,
                },
            )?;
        }
    }
    Ok(bitmap)
}

fn add_tile_bits(
    bitmap: &mut BitMap2D,
    journey_bitmap: &mut JourneyBitmap,
    tile_key: &TileKey,
    region: RasterRegion,
) -> Result<(), String> {
    let RasterRegion {
        origin: (start_x, start_y),
        sub_index: (sub_tile_x, sub_tile_y),
        zoom_factor,
        size_power,
    } = region;
    let side = bitmap.side() as i64;
    debug_assert!(zoom_factor >= 0);
    debug_assert!(sub_tile_x < 1 << zoom_factor && sub_tile_y < 1 << zoom_factor);

    if size_power <= 0 {
        if (0..side).contains(&start_x)
            && (0..side).contains(&start_y)
            && journey_bitmap.contains_tile(tile_key)
        {
            bitmap.set(start_x as usize, start_y as usize, true);
        }
        return Ok(());
    }

    let block_num_power = TILE_WIDTH_OFFSET - zoom_factor;
    let block_start_x = scale_by_power_of_two(sub_tile_x, block_num_power);
    let block_start_y = scale_by_power_of_two(sub_tile_y, block_num_power);
    let block_span = 1_i64 << block_num_power.max(0);
    let block_zoom_factor = (-block_num_power).max(0);
    let sub_block_mask = (1 << block_zoom_factor) - 1;
    let sub_index = (sub_tile_x & sub_block_mask, sub_tile_y & sub_block_mask);
    let block_width_power = size_power - block_num_power;
    let block_size_power = block_width_power.min(i16::from(bitmap.width_exp()));

    if block_size_power <= 0 {
        let Some(tile_summary) = journey_bitmap
            .try_get_tile_summary(tile_key)
            .map_err(|error| format!("failed to read tile summary: {error}"))?
        else {
            return Ok(());
        };
        let block_end_x = block_start_x + block_span;
        let block_end_y = block_start_y + block_span;

        // Coarse rendering needs only the occupied block keys.
        for block_key in tile_summary.iter_blocks() {
            let block_x = i64::from(block_key.x());
            let block_y = i64::from(block_key.y());
            if block_x < block_start_x
                || block_x >= block_end_x
                || block_y < block_start_y
                || block_y >= block_end_y
            {
                continue;
            }
            let x = start_x + scale_by_power_of_two(block_x - block_start_x, block_width_power);
            let y = start_y + scale_by_power_of_two(block_y - block_start_y, block_width_power);
            if x >= 0 && x < side && y >= 0 && y < side {
                bitmap.set(x as usize, y as usize, true);
            }
        }
        return Ok(());
    }

    let Some(tile) = journey_bitmap
        .try_get_tile(tile_key)
        .map_err(|error| format!("failed to read tile: {error}"))?
    else {
        return Ok(());
    };
    let mut add_block = |key: BlockKey, block: &Block| {
        let i = i64::from(key.x()) - block_start_x;
        let j = i64::from(key.y()) - block_start_y;
        add_block_bits(
            bitmap,
            block,
            RasterRegion {
                origin: (
                    start_x + scale_by_power_of_two(i, block_width_power),
                    start_y + scale_by_power_of_two(j, block_width_power),
                ),
                sub_index,
                zoom_factor: block_zoom_factor,
                size_power: block_size_power,
            },
        );
    };
    if zoom_factor == 0 {
        for (key, block) in tile.iter() {
            add_block(key, block);
        }
    } else {
        // Visible blocks form a contiguous key range in each column.
        for x in block_start_x..block_start_x + block_span {
            let first = BlockKey::from_x_y(x as u8, block_start_y as u8);
            let last = BlockKey::from_x_y(x as u8, (block_start_y + block_span - 1) as u8);
            for (key, block) in tile.range(first..=last) {
                add_block(key, block);
            }
        }
    }
    Ok(())
}

fn add_block_bits(bitmap: &mut BitMap2D, block: &Block, region: RasterRegion) {
    let RasterRegion {
        origin: (start_x, start_y),
        sub_index: (sub_block_x, sub_block_y),
        zoom_factor,
        size_power,
    } = region;
    debug_assert!(size_power > 0, "subpixel blocks are handled by the caller");

    if zoom_factor == 0 && size_power <= BITMAP_WIDTH_OFFSET {
        let (x, y) = (start_x as usize, start_y as usize);
        match size_power {
            1 => add_coarse_block::<2>(bitmap, block, x, y),
            2 => add_coarse_block::<4>(bitmap, block, x, y),
            3 => add_coarse_block::<8>(bitmap, block, x, y),
            4 => add_block_16(bitmap, block, x, y),
            5 => add_block_32(bitmap, block, x, y),
            6 => add_block_64(bitmap, block, x, y),
            _ => unreachable!("size_power must be in 1..=6"),
        }
        return;
    }

    let dot_num_power = BITMAP_WIDTH_OFFSET - zoom_factor;
    let dot_start_x = scale_by_power_of_two(sub_block_x, dot_num_power);
    let dot_start_y = scale_by_power_of_two(sub_block_y, dot_num_power);
    let dot_width_power = size_power - dot_num_power;
    let dot_width = 1 << dot_width_power.max(0);
    let dot_span = 1 << dot_num_power.max(0);
    let span_mask = if dot_span >= 64 {
        u64::MAX
    } else {
        (1u64 << dot_span) - 1
    };
    let (rows, _) = block.raw_data().as_chunks::<8>();

    for j in 0..dot_span {
        let dot_y = dot_start_y + j;
        let row_be = u64::from_be_bytes(rows[dot_y as usize]);
        if row_be == 0 {
            continue;
        }
        let mut visible = (row_be.reverse_bits() >> dot_start_x) & span_mask;
        let py = start_y + scale_by_power_of_two(j, dot_width_power);
        while visible != 0 {
            let i = visible.trailing_zeros() as i64;
            visible &= visible - 1;
            debug_assert!(dot_start_x + i < BITMAP_WIDTH && dot_y < BITMAP_WIDTH);
            set_rect_bits(
                bitmap,
                start_x + scale_by_power_of_two(i, dot_width_power),
                py,
                dot_width,
                dot_width,
            );
        }
    }
}

#[inline]
fn fold_4_bits_to_u16(v: u64) -> u16 {
    let mut x = v | (v >> 1);
    x = (x | (x >> 2)) & 0x1111_1111_1111_1111;
    x = (x | (x >> 3)) & 0x0303_0303_0303_0303;
    x = (x | (x >> 6)) & 0x000F_000F_000F_000F;
    x = (x | (x >> 12)) & 0x0000_00FF_0000_00FF;
    (x | (x >> 24)) as u16
}

fn add_block_16(bitmap: &mut BitMap2D, block: &Block, start_x: usize, start_y: usize) {
    let (rows, _) = block.raw_data().as_chunks::<8>();
    for (y, band) in rows.as_chunks::<4>().0.iter().enumerate() {
        let cols = u64::from_be_bytes(band[0])
            | u64::from_be_bytes(band[1])
            | u64::from_be_bytes(band[2])
            | u64::from_be_bytes(band[3]);
        if cols != 0 {
            bitmap.or_row_u16(
                start_x,
                start_y + y,
                fold_4_bits_to_u16(cols.reverse_bits()),
            );
        }
    }
}

fn add_block_32(bitmap: &mut BitMap2D, block: &Block, start_x: usize, start_y: usize) {
    let (rows, _) = block.raw_data().as_chunks::<8>();
    for (y, band) in rows.as_chunks::<2>().0.iter().enumerate() {
        let cols = u64::from_be_bytes(band[0]) | u64::from_be_bytes(band[1]);
        if cols != 0 {
            bitmap.or_row_u32(
                start_x,
                start_y + y,
                pack_or_pairs_u64(cols.reverse_bits()),
            );
        }
    }
}

fn add_block_64(bitmap: &mut BitMap2D, block: &Block, start_x: usize, start_y: usize) {
    let (rows, _) = block.raw_data().as_chunks::<8>();
    for (y, row) in rows.iter().enumerate() {
        let bits_be = u64::from_be_bytes(*row);
        if bits_be != 0 {
            bitmap.or_row_u64(start_x, start_y + y, bits_be.reverse_bits());
        }
    }
}

fn add_coarse_block<const SIDE: usize>(
    bitmap: &mut BitMap2D,
    block: &Block,
    start_x: usize,
    start_y: usize,
) {
    let stride = BITMAP_WIDTH as usize / SIDE;
    let left_mask = u64::MAX << (BITMAP_WIDTH as usize - stride);
    let (rows, _) = block.raw_data().as_chunks::<8>();
    for (y, band) in rows.chunks_exact(stride).enumerate() {
        // OR a band of rows, then test each group of columns, MSB first.
        let columns = band
            .iter()
            .fold(0, |bits, row| bits | u64::from_be_bytes(*row));
        if columns == 0 {
            continue;
        }
        for x in 0..SIDE {
            if columns & (left_mask >> (x * stride)) != 0 {
                bitmap.set(start_x + x, start_y + y, true);
            }
        }
    }
}

fn set_rect_bits(bitmap: &mut BitMap2D, x: i64, y: i64, w: i64, h: i64) {
    let side = bitmap.side() as i64;
    let x_end = (x + w).min(side);
    let y_end = (y + h).min(side);
    for py in y.max(0)..y_end {
        for px in x.max(0)..x_end {
            bitmap.set(px as usize, py as usize, true);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::journey_bitmap::{Tile, BITMAP_SIZE};

    #[test]
    fn child_tile_matches_full_tile_crop_at_column_boundaries() {
        let mut tile = Tile::new();
        // The child at (7, 3) covers blocks [112, 128) × [48, 64).
        for x in [111, 112, 119, 127] {
            for y in [47, 48, 54, 63, 64] {
                tile.set(
                    &BlockKey::from_x_y(x, y),
                    Block::new_with_data([0xff; BITMAP_SIZE]),
                );
            }
        }
        let mut source = JourneyBitmap::new();
        source.edit().insert_tile(&TileKey::mercator(0, 0), tile);
        let plane = BitmapPlane::Mercator;
        let zoom = plane.source_tile_zoom();
        let full = render_plane_tile_bitmap(&mut source, plane, 0, 0, zoom, 9).unwrap();
        let child = render_plane_tile_bitmap(&mut source, plane, 7, 3, zoom + 3, 6).unwrap();
        let side = child.side();
        for y in 0..side {
            for x in 0..side {
                assert_eq!(child.get(x, y), full.get(7 * side + x, 3 * side + y));
            }
        }
    }

    #[test]
    fn coarse_tiles_match_mipmaps_across_projections() {
        let mut tile = Tile::new();
        // Give every source pixel its own block so another hit cannot mask
        // an off-by-one error at a row, byte or output cell boundary.
        for y in 0..64 {
            for x in 0..64 {
                let mut block = Block::new();
                block.set_point(x, y, true);
                tile.set(&BlockKey::from_x_y(x * 2, y * 2 + 1), block);
            }
        }
        tile.set(&BlockKey::from_x_y(0, 0), Block::new());
        tile.set(
            &BlockKey::from_x_y(127, 127),
            Block::new_with_data([0xff; BITMAP_SIZE]),
        );
        let mut mixed = Block::new();
        for y in 0..64 {
            for x in 0..=y / 2 {
                mixed.set_point(x, y, true);
            }
        }
        tile.set(&BlockKey::from_x_y(127, 0), mixed);
        let bytes = tile.serialize();

        for level in 1..=3 {
            // This source tile occupies the upper right quarter of the output.
            let power = TILE_WIDTH_OFFSET + level + 1;
            let mut expected = BitMap2D::new(power as u8);
            for (key, block) in tile.iter() {
                let left = expected.side() / 2 + (usize::from(key.x()) << level);
                let top = usize::from(key.y()) << level;
                for y in 0..1 << level {
                    for x in 0..1 << level {
                        if block.get_at_level(x, y, level as usize) {
                            expected.set(left + x, top + y, true);
                        }
                    }
                }
            }

            for plane in BitmapPlane::ALL {
                let key = TileKey::new(plane, 3, 2);
                let mut source =
                    JourneyBitmap::of_tile_bytes_without_validation(vec![(key, bytes.clone())])
                        .unwrap();
                let actual = render_plane_tile_bitmap(
                    &mut source,
                    plane,
                    1,
                    1,
                    plane.source_tile_zoom() - 1,
                    power,
                )
                .unwrap();
                assert!(
                    actual.as_bitvec() == expected.as_bitvec(),
                    "{level} {plane:?}"
                );
            }
        }
    }

    #[test]
    fn high_zoom_block_fast_paths_match_reference_across_projections() {
        let mut tile = Tile::new();
        // Exercise corners, edges, diagonal, empty, and full blocks inside the
        // view_x/view_y subtile selected below.
        let mut diag = Block::new();
        for i in 0..64 {
            diag.set_point(i, i, true);
            diag.set_point(63 - i, (i * 3) % 64, true);
        }
        let mut edges = Block::new();
        for i in 0..64 {
            edges.set_point(i, 0, true);
            edges.set_point(0, i, true);
            edges.set_point(i, 63, true);
            edges.set_point(63, i, true);
        }
        let mut corners = Block::new();
        for &(x, y) in &[(0, 0), (1, 0), (62, 63), (63, 63), (31, 32), (32, 31)] {
            corners.set_point(x, y, true);
        }
        tile.set(&BlockKey::from_x_y(0, 0), diag.clone());
        tile.set(&BlockKey::from_x_y(1, 0), edges.clone());
        tile.set(&BlockKey::from_x_y(0, 1), corners.clone());
        tile.set(
            &BlockKey::from_x_y(1, 1),
            Block::new_with_data([0xff; BITMAP_SIZE]),
        );
        tile.set(&BlockKey::from_x_y(2, 0), Block::new());
        tile.set(&BlockKey::from_x_y(15, 15), diag);
        tile.set(&BlockKey::from_x_y(63, 31), edges);
        tile.set(&BlockKey::from_x_y(64, 32), corners);
        let bytes = tile.serialize();

        // size_power 4 (16x16), 5 (32x32), 6 (64x64), and 7 (128x128, dot_width=2)
        // at buffer_size_power = 10, plus sub-block zoom (block_zoom_factor = 1) at power = 8.
        let cases = [
            (1i16, 10i16, 0i64, 0i64),
            (2, 10, 0, 0),
            (3, 10, 0, 0),
            (4, 10, 0, 0),
            (8, 8, 1, 0),
        ];

        for (zoom_offset, power, view_x, view_y) in cases {
            let side = 1i64 << power;
            let mut expected = BitMap2D::new(power as u8);
            let block_num_power = TILE_WIDTH_OFFSET - zoom_offset;
            let block_start_x = scale_by_power_of_two(view_x, block_num_power);
            let block_start_y = scale_by_power_of_two(view_y, block_num_power);
            let block_span = 1i64 << block_num_power.max(0);
            let block_zoom_factor = (-block_num_power).max(0);
            let sub_mask = (1i64 << block_zoom_factor) - 1;
            let (sub_bx, sub_by) = (view_x & sub_mask, view_y & sub_mask);
            let block_width_power = power - block_num_power;
            let block_size_power = block_width_power.min(power);

            for (key, block) in tile.iter() {
                let bx = i64::from(key.x());
                let by = i64::from(key.y());
                if bx < block_start_x
                    || bx >= block_start_x + block_span
                    || by < block_start_y
                    || by >= block_start_y + block_span
                {
                    continue;
                }
                let ox = scale_by_power_of_two(bx - block_start_x, block_width_power);
                let oy = scale_by_power_of_two(by - block_start_y, block_width_power);
                if block_zoom_factor == 0 && block_size_power < BITMAP_WIDTH_OFFSET {
                    for i in 0..(1i64 << block_size_power) {
                        for j in 0..(1i64 << block_size_power) {
                            if block.get_at_level(i as usize, j as usize, block_size_power as usize)
                            {
                                expected.set((ox + i) as usize, (oy + j) as usize, true);
                            }
                        }
                    }
                } else {
                    let dot_num_power = BITMAP_WIDTH_OFFSET - block_zoom_factor;
                    let dot_start_x = scale_by_power_of_two(sub_bx, dot_num_power);
                    let dot_start_y = scale_by_power_of_two(sub_by, dot_num_power);
                    let dot_width_power = block_size_power - dot_num_power;
                    let dot_width = 1i64 << dot_width_power.max(0);
                    let dot_span = 1i64 << dot_num_power.max(0);
                    for i in 0..dot_span {
                        for j in 0..dot_span {
                            if block.is_visited((dot_start_x + i) as u8, (dot_start_y + j) as u8) {
                                let px = ox + scale_by_power_of_two(i, dot_width_power);
                                let py = oy + scale_by_power_of_two(j, dot_width_power);
                                for dy in 0..dot_width {
                                    for dx in 0..dot_width {
                                        if px + dx < side && py + dy < side {
                                            expected.set(
                                                (px + dx) as usize,
                                                (py + dy) as usize,
                                                true,
                                            );
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            for plane in BitmapPlane::ALL {
                let key = TileKey::new(plane, 0, 0);
                let mut source =
                    JourneyBitmap::of_tile_bytes_without_validation(vec![(key, bytes.clone())])
                        .unwrap();
                let actual = render_plane_tile_bitmap(
                    &mut source,
                    plane,
                    view_x,
                    view_y,
                    plane.source_tile_zoom() + zoom_offset,
                    power,
                )
                .unwrap();
                assert!(
                    actual.as_bitvec() == expected.as_bitvec(),
                    "zoom_offset={zoom_offset} power={power} view=({view_x},{view_y}) {plane:?}"
                );
            }
        }
    }
}
