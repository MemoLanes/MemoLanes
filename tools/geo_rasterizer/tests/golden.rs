use std::fs;
use std::path::Path;
use std::process::Command;

use geo_data_format::GeoData;

fn run_fixture(out: &Path, extra: &[&str]) -> String {
    let result = Command::new(env!("CARGO_BIN_EXE_geo_rasterizer"))
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .args([
            "--worldview",
            "iso",
            "--countries",
            "tests/fixtures/synthetic.geojson",
            "--admin1",
            "tests/fixtures/synthetic_admin1.geojson",
            "--registry",
            "tests/fixtures/synthetic_registry",
            "--admin2-dir",
            "tests/fixtures/synthetic_admin2",
            "--output",
        ])
        .arg(out)
        .args(extra)
        .output()
        .expect("run rasterizer");
    let log = String::from_utf8(result.stderr).unwrap();
    assert!(result.status.success(), "{log}");
    log
}

#[test]
fn validation_cache_requires_a_matching_stamp_and_can_be_bypassed() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("synthetic.bin");
    let stamp = out.with_added_extension("validated");
    run_fixture(&out, &[]);
    let expected = fs::read_to_string(&stamp).unwrap();
    assert!(run_fixture(&out, &[]).contains("validation cache hit"));

    // Retain the asset digest but invalidate the validator version.
    let (_, digest) = expected.split_once(' ').unwrap();
    fs::write(&stamp, format!("v0 {digest}")).unwrap();
    assert!(run_fixture(&out, &[]).contains("geo asset up to date"));
    assert_eq!(fs::read_to_string(&stamp).unwrap(), expected);

    fs::remove_file(&stamp).unwrap();
    assert!(run_fixture(&out, &[]).contains("geo asset up to date"));
    assert_eq!(fs::read_to_string(&stamp).unwrap(), expected);
    assert!(run_fixture(&out, &["--force-validate"]).contains("geo asset up to date"));
    assert!(run_fixture(&out, &[]).contains("validation cache hit"));
}

/// A shipped asset must declare its own worldview id; the runtime
/// (`Storage::set_geo_data`) rejects a bin whose declared id differs from the
/// worldview it is loaded as, so a build tagging the wrong id would be caught.
#[test]
fn emitted_asset_declares_its_worldview_id() {
    let out_dir = tempfile::tempdir().unwrap();
    let out = out_dir.path().join("worldview.bin");
    run_fixture(&out, &[]);

    let data = GeoData::open(&out).unwrap();
    assert_eq!(data.worldview_id, "iso");
}

#[test]
fn golden_output_is_byte_identical() {
    let out_dir = tempfile::tempdir().unwrap();
    let out = out_dir.path().join("synthetic.bin");
    // synthetic_registry/ assigns continents id 0-2 and countries id 3-5,
    // deliberately mirroring the pre-registry positional allocation so this
    // golden binary stays byte-stable across the Task 3 → Task 5 transition.
    // Do not renumber those ids or the golden must be regenerated.
    run_fixture(&out, &[]);

    let actual = fs::read(&out).unwrap();
    let expected = fs::read("tests/fixtures/synthetic.bin").unwrap();
    if actual != expected {
        let diff_at = actual
            .iter()
            .zip(expected.iter())
            .position(|(a, b)| a != b)
            .unwrap_or(actual.len().min(expected.len()));
        panic!(
            "golden mismatch at byte {diff_at} (actual len {}, expected len {}). \
             To accept the new output: `just regenerate-golden`.",
            actual.len(),
            expected.len()
        );
    }
}
