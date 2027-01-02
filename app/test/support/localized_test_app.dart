import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/theme/app_theme.dart';

Future<void> initializeTestLocalization() async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/shared_preferences'),
        (call) async => call.method == 'getAll' ? <String, Object>{} : null,
      );
  await EasyLocalization.ensureInitialized();
}

/// Use the app's UI strings and region names, including worldview overrides.
Future<void> pumpLocalizedApp(
  WidgetTester tester,
  Widget home, {
  Locale locale = const Locale('en', 'US'),
}) async {
  const loader = AppTranslationLoader();
  await tester.runAsync(() async {
    await loader.load(AppTranslationLoader.uiPath, locale);
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: [locale],
        startLocale: locale,
        path: AppTranslationLoader.uiPath,
        assetLoader: loader,
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            theme: AppTheme.light,
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              ...context.localizationDelegates,
            ],
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: home,
          ),
        ),
      ),
    );
    await tester.pump();
  });
  await tester.pump();
}
