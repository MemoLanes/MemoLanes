import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/src/rust/api/achievement.dart' as achievement;
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/frb_generated.dart';

Future<Uint8List> _load(String path) async =>
    Uint8List.sublistView(await rootBundle.load(path));

Matcher _throwsAssetError(String assetName) => throwsA(
  isA<AnyhowException>().having(
    (error) => error.toString(),
    'message',
    contains(assetName),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Rust's process-wide storage holds the SQLite handles until test host
    // exit. Windows cannot unlink those files in tearDown, so give them the
    // same lifetime as the other generated Flutter test artifacts.
    final root =
        await (Platform.isWindows ? Directory('build') : Directory.systemTemp)
            .createTemp('region_geometry_bridge');
    if (!Platform.isWindows) addTearDown(() => root.delete(recursive: true));
    Future<String> createDir(String name) async =>
        (await Directory('${root.path}/$name').create()).path;

    final libraryName = switch (Platform.operatingSystem) {
      'macos' => 'libmemolanes_core.dylib',
      'linux' => 'libmemolanes_core.so',
      'windows' => 'memolanes_core.dll',
      final os => throw UnsupportedError('Unsupported Flutter test host: $os'),
    };
    // Flutter test places the build hook's library outside Cargo's target directory.
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(
        'build/native_assets/${Platform.operatingSystem}/$libraryName',
      ),
    );
    addTearDown(RustLib.dispose);
    await api.init(
      tempDir: await createDir('temp'),
      docDir: await createDir('doc'),
      supportDir: await createDir('support'),
      systemCacheDir: await createDir('cache'),
    );
  });

  test('a failed geo asset read is reported without a bridge panic', () async {
    const missingAsset = 'assets/geo/missing_geo_data_chn.bin';
    await expectLater(
      achievement.activateGeoData(
        worldview: achievement.Worldview.chn,
        loadAsset: () => _load(missingAsset),
      ),
      _throwsAssetError(missingAsset),
    );
  });

  test('the active geo asset also serves region geometry', () async {
    await achievement.activateGeoData(
      worldview: achievement.Worldview.iso,
      loadAsset: () => _load('assets/geo/geo_data_iso.bin'),
    );
    final indonesia = achievement.GeoEntityId(field0: 1);
    final geometry = await achievement.regionGeometry(entityId: indonesia);
    expect(geometry?.entityId, indonesia);
    expect(geometry?.worldview, achievement.Worldview.iso);
    // A tap in Jakarta must resolve to the same country as its outline.
    final path = await achievement.regionPathAt(lng: 106.83, lat: -6.18);
    expect(path, contains(indonesia));
  });
}
