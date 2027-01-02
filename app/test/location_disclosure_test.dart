import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/permission_request_sheet.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/theme/app_theme.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const prefs = MethodChannel('plugins.flutter.io/shared_preferences');

  setUpAll(() async {
    AppHaptics.debugHapticsEnabledOverride = false;
    messenger.setMockMethodCallHandler(prefs, (_) async => <String, Object>{});
    await EasyLocalization.ensureInitialized();
  });
  tearDownAll(() {
    AppHaptics.debugHapticsEnabledOverride = null;
    messenger.setMockMethodCallHandler(prefs, null);
  });

  Future<void> pump(WidgetTester tester, Locale locale) async {
    const loader = AppTranslationLoader();
    await tester.runAsync(() async {
      await loader.load(AppTranslationLoader.uiPath, locale);
      await tester.pumpWidget(
        EasyLocalization(
          supportedLocales: [locale],
          startLocale: locale,
          saveLocale: false,
          path: AppTranslationLoader.uiPath,
          assetLoader: loader,
          child: Builder(
            builder: (context) => MaterialApp(
              theme: AppTheme.light,
              localizationsDelegates: [
                ...GlobalMaterialLocalizations.delegates,
                ...context.localizationDelegates,
              ],
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              home: const Scaffold(),
            ),
          ),
        ),
      );
    });
    await tester.pumpAndSettle();
  }

  Future<_Permissions> openSheet(WidgetTester tester, Locale locale) async {
    await pump(tester, locale);
    final permissions = _Permissions();
    showAppDialog<void>(
      tester.element(find.byType(Scaffold)),
      builder: (_) => PermissionRequestSheetContent(
        autoClose: true,
        permissions: permissions,
      ),
    );
    await tester.pumpAndSettle();
    return permissions;
  }

  final mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('Not now skips Always and continues with motion', (tester) async {
    final permissions = await openSheet(tester, const Locale('zh', 'CN'));
    expect(find.textContaining('轨迹仅保存在本机'), findsNothing);
    await tester.tap(find.text('全部开启'));
    await tester.pumpAndSettle();
    expect(permissions.requests, ['location']);
    expect(find.textContaining('后台录制可能受到系统限制'), findsOneWidget);
    await tester.tap(find.text('暂不开启'));
    await tester.pumpAndSettle();
    expect(permissions.requests, ['location', 'motion']);
  }, variant: mobile);

  testWidgets('Confirm before requesting Always', (tester) async {
    final permissions = await openSheet(tester, const Locale('en', 'US'));
    await tester.tap(find.byIcon(Icons.location_on));
    await tester.pumpAndSettle();
    expect(permissions.requests, ['location']);
    expect(find.textContaining('saved only on your device'), findsOneWidget);
    await tester.tap(
      find.text(
        defaultTargetPlatform == TargetPlatform.android
            ? 'Go to settings'
            : 'Continue',
      ),
    );
    await tester.pumpAndSettle();
    expect(permissions.requests, ['location', 'always']);
  }, variant: mobile);

  testWidgets('Skipping makes no request', (tester) async {
    final permissions = await openSheet(tester, const Locale('zh', 'CN'));
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(permissions.requests, isEmpty);
  }, variant: mobile);
}

class _Permissions implements PermissionService {
  final requests = <String>[];

  @override
  Future<PermissionSnapshot> readPermissionSnapshot() async =>
      const PermissionSnapshot(
        location: PermissionTileStatus(granted: false),
        motion: PermissionTileStatus(granted: false),
        notification: PermissionTileStatus(granted: true),
        battery: PermissionTileStatus(granted: true),
      );

  @override
  Future<List<PermissionEffect>> runLocationRequest({
    required Future<bool> Function(bool opensSettings) confirmBackground,
  }) async {
    requests.add('location');
    if (await confirmBackground(
      defaultTargetPlatform == TargetPlatform.android,
    )) {
      requests.add('always');
    }
    return [];
  }

  @override
  Future<List<PermissionEffect>> runMotionRequest() async {
    requests.add('motion');
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
