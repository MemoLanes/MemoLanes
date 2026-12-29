import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/first_launch_setup.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/region_preference.dart';

import 'support/localized_test_app.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    AppHaptics.debugHapticsEnabledOverride = false;
    await initializeTestLocalization();
  });

  tearDownAll(() => AppHaptics.debugHapticsEnabledOverride = null);

  testWidgets(
    'omits exit action and blocks dismissal until accepted',
    (tester) async {
      await pumpLocalizedApp(
        tester,
        const Scaffold(),
        locale: const Locale('zh', 'CN'),
      );

      Object? result;
      showAppDialog<Object>(
        tester.element(find.byType(Scaffold)),
        barrierDismissible: false,
        builder: (_) => const FirstLaunchSetupSheet(
          initialPrivacyAccepted: false,
          initialWorldview: Worldview.iso,
        ),
      ).then((value) => result = value);
      await tester.pumpAndSettle();

      expect(find.text('退出'), findsNothing);
      expect(find.byType(AppButton), findsOneWidget);

      AppButton continueButton() =>
          tester.widget<AppButton>(find.widgetWithText(AppButton, '继续'));
      expect(continueButton().onPressed, isNull);

      await tester.tapAt(const Offset(10, 10));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);
      expect(result, isNull);

      await tester.tap(find.text('阅读并同意隐私协议'));
      await tester.pumpAndSettle();
      expect(continueButton().onPressed, isNotNull);

      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(find.byType(FirstLaunchSetupSheet), findsNothing);
      expect(result, isNotNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
