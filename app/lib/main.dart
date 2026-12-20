import 'dart:async';

import 'package:memolanes/theme/app_theme.dart';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:memolanes/app_bootstrap.dart';
import 'package:memolanes/body/achievement/achievement_body.dart'
    deferred as achievement;
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/map/map_body.dart';
import 'package:memolanes/body/map/journey_flow_controller.dart';
import 'package:memolanes/body/map/screenshot/system_screenshot_listener.dart';
import 'package:memolanes/body/onboarding/onboarding_page.dart';
import 'package:memolanes/body/settings/settings_body.dart'
    deferred as settings;
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_theme_controller.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/bottom_nav_bar.dart';
import 'package:memolanes/common/component/database_version_too_new_gate.dart';
import 'package:memolanes/common/component/map_controls/map_copyright_button.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/duo_device.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:provider/provider.dart';

void main() async {
  runZonedGuarded(
    () async {
      final startupStatus = await AppBootstrap.initAppRuntime();
      if (startupStatus == AppStartupStatus.databaseVersionTooNew) {
        runApp(
          _appRoot(
            ChangeNotifierProvider(
              create: (_) => AppThemeController(),
              child: const MyApp(home: DatabaseVersionTooNewGate()),
            ),
          ),
        );
        return;
      }

      final gpsManager = GpsManager();
      final updateNotifier = UpdateNotifier();
      final achievementStatsStore = AchievementStatsStore();

      runApp(
        _appRoot(
          MultiProvider(
            providers: [
              // Do NOT use `create: (_) => gpsManager` here
              ChangeNotifierProvider.value(value: gpsManager),
              ChangeNotifierProvider.value(value: updateNotifier),
              ChangeNotifierProvider.value(value: achievementStatsStore),
              ChangeNotifierProvider(create: (_) => MainMapLayers()),
              ChangeNotifierProvider(create: (_) => AppThemeController()),
            ],
            child: const MyApp(),
          ),
        ),
      );

      AppBootstrap.startAppServices(
        gpsManager: gpsManager,
        updateNotifier: updateNotifier,
      );
    },
    (error, stackTrace) {
      log.error('Uncaught exception in Flutter: $error', stackTrace);
    },
  );
}

Widget _appRoot(Widget child) {
  return EasyLocalization(
    supportedLocales: const [Locale('en', 'US'), Locale('zh', 'CN')],
    path: AppTranslationLoader.uiPath,
    assetLoader: const AppTranslationLoader(),
    fallbackLocale: const Locale('en', 'US'),
    startLocale: preferredAppLocale,
    saveLocale: false,
    child: child,
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key, this.home});

  final Widget? home;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    super.didChangeLocales(locales);
    unawaited(context.setLocale(preferredAppLocale));
  }

  @override
  Widget build(BuildContext context) {
    final appThemeController = context.watch<AppThemeController>();

    return MaterialApp(
      title: "MemoLanes",
      onGenerateTitle: (context) => context.tr('common.memolanes'),
      supportedLocales: context.supportedLocales,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        ...context.localizationDelegates,
      ],
      locale: context.locale,
      navigatorKey: navigatorKey,
      builder: (context, child) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: Theme.of(context).appBarTheme.systemOverlayStyle!,
          // Bridge the theme for dependencies such as flutter_markdown_plus
          // that still use the SDK Material library.
          // ignore: deprecated_member_use
          child: MaterialUiCompatibilityBridge(
            child: DuoDeviceProvider(
              child: GlobalLoadingOverlay(
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
        );
      },
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: appThemeController.themeMode,
      home: widget.home ?? const MyHomePage(title: 'MemoLanes [OSS]'),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key, required this.title});

  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  int _selectedIndex = 0;
  RecordOverlay _recordOverlay = RecordOverlay.normal;
  bool _hasMapAttribution = false;
  final _journeys = JourneyFlowController();
  AchievementRegionExplorerController? _regions;
  DateTime? _lastExitPopAt;
  late final StreamSubscription<void> _screenshotSubscription;

  Future<void>? _achievementLib;
  Future<void>? _settingsLib;

  /// All four map tabs retain the same WebView and camera.
  final GlobalKey<MapBodyState> _mapBodyKey = GlobalKey<MapBodyState>();

  @override
  void initState() {
    super.initState();
    _journeys.addListener(_onOverlayChanged);
    _screenshotSubscription = listenForSystemScreenshots(() {
      if (_selectedIndex <= 3) {
        unawaited(_mapBodyKey.currentState?.takeScreenshot());
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await AppBootstrap.completeUiStartup(
        context,
        showOnboarding: _showStartupTour,
      );
    });
  }

  Future<void> _showStartupTour(Listenable shares) async {
    if (!mounted) return;
    if (_selectedIndex != 0) {
      return onboarding.showGettingStarted(context, interruptOn: shares);
    }

    const tour = Onboarding(page: OnboardingPage.overHomeMap());
    final previous = _recordOverlay;
    setState(() => _recordOverlay = RecordOverlay.hidden);
    try {
      await tour.showGettingStarted(context, interruptOn: shares);
    } finally {
      if (mounted) setState(() => _recordOverlay = previous);
    }
  }

  void _onOverlayChanged() => setState(() {});

  void _onMapAttributionChanged(bool available) {
    if (!mounted || _selectedIndex > 3 || _hasMapAttribution == available) {
      return;
    }
    setState(() => _hasMapAttribution = available);
  }

  void _selectTab(int index) {
    if (index == _selectedIndex ||
        GlobalLoadingManager.instance.isNavigationBlocked) {
      return;
    }
    if (_selectedIndex == 2 && !_journeys.leave()) return;
    _regions?.dispose();
    _regions = index == 3
        ? (AchievementRegionExplorerController(
            loadRoot: context.read<AchievementStatsStore>().loadCountryRows,
          )..addListener(_onOverlayChanged))
        : null;
    setState(() {
      _selectedIndex = index;
      _recordOverlay = RecordOverlay.normal;
      if (index > 3) _hasMapAttribution = false;
    });
  }

  void _toggleRecordMapOnly() {
    if (_selectedIndex != 0) return;
    setState(() {
      _recordOverlay = _recordOverlay == RecordOverlay.normal
          ? RecordOverlay.screenshot
          : RecordOverlay.normal;
      _lastExitPopAt = null;
    });
  }

  @override
  void dispose() {
    unawaited(_screenshotSubscription.cancel());
    _regions?.dispose();
    _journeys.removeListener(_onOverlayChanged);
    _journeys.dispose();
    super.dispose();
  }

  Widget _buildDeferredBody(Future<void> loadFuture, Widget Function() body) {
    return FutureBuilder<void>(
      future: loadFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError) {
          return body();
        }

        if (snapshot.hasError) {
          log.error(
            'Deferred load failed ${snapshot.error}',
            snapshot.stackTrace,
          );
        }

        return const Center(child: CircularProgressIndicator());
      },
    );
  }

  Future<void> _handleOnPop() async {
    final loading = GlobalLoadingManager.instance;
    if (loading.isLoading || loading.isNavigationBlocked) return;
    if (_recordOverlay == RecordOverlay.screenshot) {
      _toggleRecordMapOnly();
      return;
    }
    if (_journeys.requestBack() != JourneyBackResult.unhandled) return;
    if (_regions?.requestBack() == true) return;

    if (_selectedIndex != 0) {
      _selectTab(0);
      return;
    }

    final now = DateTime.now();
    final lastPop = _lastExitPopAt;
    if (lastPop == null ||
        now.difference(lastPop) > const Duration(seconds: 2)) {
      _lastExitPopAt = now;
      Fluttertoast.showToast(msg: tr("home.double_back_exit"));
      return;
    }
    SystemNavigator.pop();
  }

  /// Keep the map mounted while the deferred Achievements UI loads.
  Widget _buildPageContent({
    required double topSafeArea,
    required double bottomSafeArea,
  }) {
    Widget child;
    if (_selectedIndex <= 3) {
      child = AnnotatedRegion<SystemUiOverlayStyle>(
        value: AppTheme.mapSystemOverlayStyle(Theme.of(context)),
        child: MapBody(
          key: _mapBodyKey,
          journeys: _journeys,
          achievement: _regions == null
              ? null
              : (
                  controller: _regions!,
                  overlay: _buildDeferredBody(
                    _achievementLib ??= achievement.loadLibrary(),
                    () => achievement.AchievementBody(
                      controller: _regions!,
                      attribution: _hasMapAttribution
                          ? _mapCopyrightButton()
                          : null,
                    ),
                  ),
                ),
          onMapAttributionChanged: _onMapAttributionChanged,
          recordOverlay: _recordOverlay,
          onRecordMapTap: _toggleRecordMapOnly,
          mode: switch (_selectedIndex) {
            0 => MapMode.normal,
            1 => MapMode.timeMachine,
            2 => MapMode.journeys,
            _ => MapMode.achievements,
          },
        ),
      );
    } else {
      child = _buildDeferredBody(
        _settingsLib ??= settings.loadLibrary(),
        () => settings.SettingsBody(
          topSafeArea: topSafeArea,
          bottomSafeArea: bottomSafeArea,
        ),
      );
    }

    // Do not retain an outgoing MapBody for a page-transition animation.
    // Re-entering a map tab before that animation ends would temporarily put
    // the same GlobalKey in two subtrees and can crash in debug builds.
    return child;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        await _handleOnPop();
      },
      child: AppNavigationShell(
        bodyBuilder: _buildPageContent,
        navigationVisible:
            _journeys.appChromeVisible &&
            _recordOverlay == RecordOverlay.normal,
        animateNavigationVisibility: _selectedIndex == 0,
        contentMode: _selectedIndex > 3
            ? AppNavigationContentMode.inset
            : AppNavigationContentMode.fullBleed,
        navigationBuilder: (context, {required axis}) => BottomNavBar(
          axis: axis,
          selectedIndex: _selectedIndex,
          onIndexChanged: _selectTab,
          hasUpdateNotification: context
              .watch<UpdateNotifier>()
              .hasUpdateNotification,
        ),
        bottomTrailingOverlay: _selectedIndex <= 2 && _hasMapAttribution
            ? _mapCopyrightButton()
            : null,
      ),
    );
  }

  Widget _mapCopyrightButton() => MapCopyrightButton(
    readAttribution: () async =>
        await _mapBodyKey.currentState?.getMapAttribution(),
  );
}
