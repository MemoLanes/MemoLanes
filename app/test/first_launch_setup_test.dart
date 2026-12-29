import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/first_launch_setup.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/region_preference.dart';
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

  Future<void> pumpHost(WidgetTester tester, Locale locale) async {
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

  Future<({Future<Object?> result, BuildContext hostContext})> openSetupDialog(
    WidgetTester tester, {
    required Locale locale,
    bool initialPrivacyAccepted = false,
  }) async {
    await pumpHost(tester, locale);
    final hostContext = tester.element(find.byType(Scaffold));
    final result = showAppDialog<Object>(
      hostContext,
      barrierDismissible: false,
      builder: (_) => FirstLaunchSetupSheet(
        initialPrivacyAccepted: initialPrivacyAccepted,
        initialWorldview: Worldview.iso,
      ),
    );
    await tester.pumpAndSettle();
    return (result: result, hostContext: hostContext);
  }

  final mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('omits exit action and blocks dismissal until accepted', (
    tester,
  ) async {
    var completed = false;
    Object? resolved;
    final opened = await openSetupDialog(
      tester,
      locale: const Locale('zh', 'CN'),
    );
    opened.result.then((value) {
      completed = true;
      resolved = value;
    });

    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(find.text('退出'), findsNothing);
    expect(find.byType(AppButton), findsOneWidget);

    AppButton continueButton() =>
        tester.widget<AppButton>(find.widgetWithText(AppButton, '继续'));
    expect(continueButton().onPressed, isNull);

    // Tapping disabled continue does nothing.
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(completed, isFalse);

    // Tapping outside barrier does nothing.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(completed, isFalse);

    // System back button / route pop request does nothing.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(completed, isFalse);

    // maybePop returns true because PopScope consumes the pop request, while
    // keeping the setup dialog open.
    final popped = await Navigator.of(
      opened.hostContext,
      rootNavigator: true,
    ).maybePop();
    await tester.pumpAndSettle();
    expect(popped, isTrue);
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(completed, isFalse);

    // Checking agreement enables Continue, but back still cannot dismiss.
    await tester.tap(find.text('阅读并同意隐私协议'));
    await tester.pumpAndSettle();
    expect(continueButton().onPressed, isNotNull);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
    expect(completed, isFalse);

    // Tapping Continue completes and closes the dialog.
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsNothing);
    expect(completed, isTrue);
    expect(resolved, isNotNull);
  }, variant: mobile);

  testWidgets('omits Exit button and keeps Continue disabled in English', (
    tester,
  ) async {
    await openSetupDialog(tester, locale: const Locale('en', 'US'));
    expect(find.text('Exit'), findsNothing);
    final continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Continue'),
    );
    expect(continueButton.onPressed, isNull);
    expect(continueButton.expand, isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
  });

  testWidgets('region picker back button returns to setup sheet', (
    tester,
  ) async {
    await openSetupDialog(tester, locale: const Locale('zh', 'CN'));
    await tester.tap(find.text('国际'));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
  });
}
