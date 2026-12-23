import 'dart:convert';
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
    // Windows cannot delete SQLite files held by Rust until the test host exits.
    final root =
        await (Platform.isWindows ? Directory('build') : Directory.systemTemp)
            .createTemp('region_geometry_bridge');
    if (!Platform.isWindows) addTearDown(() => root.delete(recursive: true));
    Future<String> createDir(String name) async =>
        (await Directory('${root.path}/$name').create()).path;

    final libraryName = switch (Platform.operatingSystem) {
      'macos' => 'libmemolanes_app.dylib',
      'linux' => 'libmemolanes_app.so',
      'windows' => 'memolanes_app.dll',
      final os => throw UnsupportedError('Unsupported Flutter test host: $os'),
    };
    final libraryDir =
        Platform.environment['CARGO_MEMOLANES_TEST_LIB_DIR'] ??
        'build/native_assets/${Platform.operatingSystem}';
    await RustLib.init(
      externalLibrary: ExternalLibrary.open('$libraryDir/$libraryName'),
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
    final feature = jsonDecode(utf8.decode(geometry!.featureGeojson));
    expect(feature['type'], 'Feature');
    expect(feature['id'], indonesia.field0);
    expect(feature['geometry']['type'], 'MultiPolygon');
  });
}
