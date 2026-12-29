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
    'blocks system back and requires consent to continue',
    (tester) async {
      await pumpLocalizedApp(
        tester,
        const Scaffold(),
        locale: const Locale('zh', 'CN'),
      );

      final result = showAppDialog<Object>(
        tester.element(find.byType(Scaffold)),
        barrierDismissible: false,
        builder: (_) => const FirstLaunchSetupSheet(
          initialPrivacyAccepted: false,
          initialWorldview: Worldview.iso,
        ),
      );
      await tester.pumpAndSettle();

      final button = find.byType(AppButton);
      expect(button, findsOneWidget);
      expect(tester.widget<AppButton>(button).onPressed, isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FirstLaunchSetupSheet), findsOneWidget);

      await tester.tap(find.text('阅读并同意隐私协议'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(find.byType(FirstLaunchSetupSheet), findsNothing);
      expect(await result, isNotNull);
    },
  );
}
