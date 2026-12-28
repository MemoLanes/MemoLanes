import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sharing_intent/flutter_sharing_intent_platform_interface.dart';
import 'package:flutter_sharing_intent/model/sharing_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/onboarding/onboarding_page.dart';
import 'package:memolanes/common/component/common_dialog.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/common/share_handler_util.dart';
import 'package:memolanes/theme/app_theme.dart';
import 'package:provider/provider.dart';

import 'support/no_location_gps.dart';

const _homeKey = ValueKey('share-test-home');

List<SharedFile> _media(String name) => [
  SharedFile(value: '/shared/$name', type: SharedMediaType.FILE),
];

class _ShareHandler extends FlutterSharingIntentPlatform {
  final events = StreamController<List<SharedFile>>.broadcast(sync: true);
  final initialShare = Completer<List<SharedFile>>();

  @override
  Future<List<SharedFile>> getInitialSharing() => initialShare.future;

  @override
  Stream<List<SharedFile>> getMediaStream() => events.stream;
}

class _Translations extends AssetLoader {
  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async => {
    'common': {'ok': 'OK', 'cancel': 'Cancel', 'info': 'Info'},
    'data': {
      'import_data': {
        'unreadable_file': 'Cannot read the selected file.',
        'unsupported_format': 'Unsupported file format.',
      },
    },
    'import': {
      'shared_file': {
        'confirm_title': 'Import file',
        'confirm_message': 'Receive {}?',
        'multi_message': 'Select only one file.',
      },
    },
  };
}

Widget _app(GlobalKey<NavigatorState> key) => EasyLocalization(
  supportedLocales: const [Locale('en', 'US')],
  startLocale: const Locale('en', 'US'),
  path: 'unused',
  assetLoader: _Translations(),
  child: Builder(
    builder: (context) => MaterialApp(
      theme: AppTheme.light,
      navigatorKey: key,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        ...context.localizationDelegates,
      ],
      supportedLocales: context.supportedLocales,
      locale: context.locale,
      home: const Scaffold(key: _homeKey),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/shared_preferences'),
          (call) async => call.method == 'getAll' ? <String, Object>{} : null,
        );
    await EasyLocalization.ensureInitialized();
  });

  test('a share arriving during the initial check skips the tour', () async {
    final handler = _ShareHandler();
    final uiReady = Completer<void>();
    final service = ShareHandlerUtil(
      navigatorKey: GlobalKey<NavigatorState>(),
      uiReady: uiReady.future,
      handler: handler,
    )..init();
    addTearDown(() async {
      await service.dispose();
      uiReady.complete();
      await handler.events.close();
    });

    final startup = service.runBeforeStartupShare((_) async {
      fail('The tour must yield to the incoming share');
    });
    handler.events.add(_media('early.mldx'));
    handler.initialShare.complete([]);
    await startup;
  });

  testWidgets('retains a cold share and updates the pending confirmation', (
    tester,
  ) async {
    final handler = _ShareHandler();
    final uiReady = Completer<void>();
    final key = GlobalKey<NavigatorState>();
    final service = ShareHandlerUtil(
      navigatorKey: key,
      uiReady: uiReady.future,
      handler: handler,
    );
    service.init();
    final startup = service.runBeforeStartupShare((_) async {
      fail('Startup UI must yield to a cold share');
    });
    handler.initialShare.complete(_media('cold.mldx'));
    addTearDown(() async {
      await service.dispose();
      if (!uiReady.isCompleted) uiReady.complete();
      await handler.events.close();
    });

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(key.currentState, isNull);
    await startup;
    await tester.pumpWidget(_app(key));
    await tester.pumpAndSettle();
    expect(find.byType(CommonDialog), findsNothing);

    uiReady.complete();
    await tester.pumpAndSettle();
    expect(find.text('Receive cold.mldx?'), findsOneWidget);
    handler.events.add(_media('latest.fwss'));
    await tester.pumpAndSettle();
    expect(find.text('Receive latest.fwss?'), findsOneWidget);
    expect(find.text('Receive cold.mldx?'), findsNothing);
    expect(find.byType(CommonDialog), findsOneWidget);

    // Invoke the action directly to avoid unrelated native haptics setup.
    tester
        .widget<CommonDialog>(find.byType(CommonDialog))
        .buttons
        .first
        .onPressed();
    await tester.pumpAndSettle();
    expect(find.byType(CommonDialog), findsNothing);
  });

  Future<_ShareHandler> startSharing(WidgetTester tester) async {
    final handler = _ShareHandler();
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(_app(key));
    await tester.pumpAndSettle();
    final service = ShareHandlerUtil(
      navigatorKey: key,
      uiReady: Future.value(),
      handler: handler,
    )..init();
    addTearDown(() async {
      await service.dispose();
      await handler.events.close();
    });
    return handler;
  }

  testWidgets('keeps the latest file and rejects multiple attachments', (
    tester,
  ) async {
    final handler = await startSharing(tester);
    handler.events.add([
      SharedFile(value: 'caption', type: SharedMediaType.TEXT),
      SharedFile(
        value: Uri.file('/shared/西湖 徒步.gpx').toString(),
        type: SharedMediaType.FILE,
      ),
    ]);
    handler.initialShare.complete(_media('older.gpx'));
    await tester.pumpAndSettle();
    expect(find.text('Receive 西湖 徒步.gpx?'), findsOneWidget);
    expect(find.byType(CommonDialog), findsOneWidget);

    handler.events.add(_media('literal%20name.gpx'));
    await tester.pumpAndSettle();
    expect(find.text('Receive literal%20name.gpx?'), findsOneWidget);

    handler.events.add([..._media('first.gpx'), ..._media('second.gpx')]);
    await tester.pumpAndSettle();
    expect(find.text('Select only one file.'), findsOneWidget);
    tester
        .widget<CommonDialog>(find.byType(CommonDialog))
        .buttons
        .single
        .onPressed();
    await tester.pumpAndSettle();
    expect(find.byType(CommonDialog), findsNothing);
  });

  testWidgets('only offers to import supported filenames', (tester) async {
    final handler = await startSharing(tester);
    handler.initialShare.complete(_media('report.pdf'));
    await tester.pumpAndSettle();

    final dialog = find.byType(CommonDialog);
    expect(find.text('Unsupported file format.'), findsOneWidget);
    expect(tester.widget<CommonDialog>(dialog).buttons, hasLength(1));
    for (final ext in ['MLDX', 'gpx', 'kML', 'csv', 'fwss', 'ZIP']) {
      handler.events.add(_media('route.$ext'));
      await tester.pumpAndSettle();
      expect(find.text('Receive route.$ext?'), findsOneWidget);
      expect(tester.widget<CommonDialog>(dialog).buttons, hasLength(2));
    }

    handler.events.add(_media('route.gpx.txt'));
    await tester.pumpAndSettle();
    expect(find.text('Unsupported file format.'), findsOneWidget);
    tester.widget<CommonDialog>(dialog).buttons.single.onPressed();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('an unreadable share and a retry use the same dialog', (
    tester,
  ) async {
    final handler = await startSharing(tester);
    final error = PlatformException(code: 'UNREADABLE_SHARE');
    handler.initialShare.completeError(error);
    await tester.pumpAndSettle();
    expect(find.text('Cannot read the selected file.'), findsOneWidget);

    final dialog = find.byType(CommonDialog);
    final notice = tester.widget<CommonDialog>(dialog);
    handler.events.add(_media('retry.gpx'));
    notice.buttons.single.onPressed();
    await tester.pumpAndSettle();
    expect(find.text('Receive retry.gpx?'), findsOneWidget);
    expect(dialog, findsOneWidget);

    handler.events.addError(error);
    await tester.pumpAndSettle();
    expect(find.text('Cannot read the selected file.'), findsOneWidget);
    tester.widget<CommonDialog>(dialog).buttons.single.onPressed();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('a late share interrupts the automatic tour and opens import', (
    tester,
  ) async {
    final handler = _ShareHandler();
    final uiReady = Completer<void>();
    final key = GlobalKey<NavigatorState>();
    final service = ShareHandlerUtil(
      navigatorKey: key,
      uiReady: uiReady.future,
      handler: handler,
    )..init();
    addTearDown(() async {
      await service.dispose();
      if (!uiReady.isCompleted) uiReady.complete();
      await handler.events.close();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<GpsManager>(create: (_) => NoLocationGps()),
          ChangeNotifierProvider(create: (_) => MainMapLayers()),
        ],
        child: _app(key),
      ),
    );
    await tester.pumpAndSettle();
    final home = tester.element(find.byKey(_homeKey));
    final saved = <String, int>{};
    Onboarding openOnboarding({
      OnboardingPage page = const OnboardingPage.overHomeMap(),
    }) => Onboarding(
      page: page,
      readInt: (key) => saved[key] ?? 0,
      writeInt: (key, value) => saved[key] = value,
    );
    final tourPage = find.byType(OnboardingPage);
    final startup = service.runBeforeStartupShare(
      (shares) =>
          openOnboarding().showGettingStarted(home, interruptOn: shares),
    );
    unawaited(
      startup.then((_) {
        if (!uiReady.isCompleted) uiReady.complete();
      }),
    );
    handler.initialShare.complete([]);
    await tester.pumpAndSettle();
    expect(tourPage, findsOneWidget);
    expect(find.byKey(_homeKey), findsOneWidget);

    handler.events.add([
      SharedFile(value: 'text.gpx', type: SharedMediaType.TEXT),
      SharedFile(
        value: 'https://example.com/file.gpx',
        type: SharedMediaType.URL,
      ),
      SharedFile(value: null, type: SharedMediaType.FILE),
      SharedFile(value: '  ', type: SharedMediaType.FILE),
    ]);
    await tester.pump();
    expect(tourPage, findsOneWidget);

    handler.events.add(_media('late.mldx'));
    await tester.pumpAndSettle();
    expect(tourPage, findsNothing);
    expect(saved, isEmpty);
    expect(find.text('Receive late.mldx?'), findsOneWidget);

    tester
        .widget<CommonDialog>(find.byType(CommonDialog))
        .buttons
        .first
        .onPressed();
    await tester.pumpAndSettle();
    final nextLaunch = openOnboarding();
    expect(nextLaunch.isCurrentVersionPending(), isTrue);
    final retry = service.runBeforeStartupShare(
      (shares) => nextLaunch.showGettingStarted(home, interruptOn: shares),
    );
    await tester.pumpAndSettle();
    expect(tourPage, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await tester.pumpAndSettle();
    await retry;
    expect(openOnboarding().isCurrentVersionPending(), isFalse);

    final replay = openOnboarding(
      page: const OnboardingPage(map: SizedBox.expand()),
    ).showGettingStarted(home);
    await tester.pumpAndSettle();
    expect(find.byKey(_homeKey), findsNothing);
    handler.events.add(_media('latest.mldx'));
    await tester.pumpAndSettle();
    expect(tourPage, findsOneWidget);
    tester
        .widget<CommonDialog>(find.byType(CommonDialog))
        .buttons
        .first
        .onPressed();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await tester.pumpAndSettle();
    await replay;
    expect(tourPage, findsNothing);
  });
}
