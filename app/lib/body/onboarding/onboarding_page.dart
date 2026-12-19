import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/journey/journey_body.dart';
import 'package:memolanes/body/journey/list/journey_list_controller.dart';
import 'package:memolanes/body/map/overlay/journey_overlay.dart';
import 'package:memolanes/body/map/overlay/normal_map_overlay.dart';
import 'package:memolanes/body/onboarding/onboarding_controller.dart';
import 'package:memolanes/body/onboarding/onboarding_overlay.dart';
import 'package:memolanes/body/time_machine/time_range_picker.dart';
import 'package:memolanes/common/component/app_dialog_transition.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/base_map_webview.dart';
import 'package:memolanes/common/component/bottom_nav_bar.dart';
import 'package:memolanes/common/component/map_controls/map_overlay_actions.dart';
import 'package:memolanes/common/component/map_controls/screenshot_button.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/component/recording_buttons.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/simple_date_utils.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/journey_header.dart';

const onboarding = Onboarding();

class Onboarding {
  const Onboarding({
    this._page = const OnboardingPage(),
    this._readInt = MMKVUtil.getInt,
    this._writeInt = MMKVUtil.putInt,
  });

  static const _version = 1;
  final OnboardingPage _page;
  final int Function(String) _readInt;
  final void Function(String, int) _writeInt;

  bool isCurrentVersionPending() =>
      _readInt(MMKVKey.onboardingCompletedVersion) < _version;

  Future<void> showGettingStarted(
    BuildContext context, {
    Listenable? interruptOn,
  }) async {
    final completed = await _page.show(context, interruptOn: interruptOn);
    if (completed && isCurrentVersionPending()) {
      _writeInt(MMKVKey.onboardingCompletedVersion, _version);
    }
  }
}

/// The tour owns its sample data and controls even when using the home map.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    Widget this.map = const _PreviewMap(),
    this.sampleDate,
  });

  const OnboardingPage.overHomeMap({super.key, this.sampleDate}) : map = null;

  final Widget? map;
  final SimpleDate? sampleDate;

  Future<bool> show(BuildContext context, {Listenable? interruptOn}) async {
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = PageRouteBuilder<bool>(
      fullscreenDialog: true,
      opaque: map != null,
      transitionDuration: AppDialogTransition.enterDuration(context),
      reverseTransitionDuration: AppDialogTransition.exitDuration(context),
      pageBuilder: (_, _, _) => this,
      transitionsBuilder: (_, animation, _, child) => FadeTransition(
        opacity: AppDialogTransition.opacityFor(animation),
        child: IgnorePointer(ignoring: animation.isAnimating, child: child),
      ),
    );
    final result = navigator.push(route);
    void interrupt() {
      if (route.isActive) navigator.removeRoute(route, false);
    }

    interruptOn?.addListener(interrupt);
    try {
      return await result == true;
    } finally {
      interruptOn?.removeListener(interrupt);
    }
  }

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  late final _guide = OnboardingController(finish: _finish);
  late final _sampleDate = widget.sampleDate ?? SimpleDate.today();

  void _finish() {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  void dispose() {
    _guide.dispose();
    super.dispose();
  }

  late final _journeyPreview = NotificationListener<ScrollMetricsNotification>(
    onNotification: (_) {
      if (_guide.step.isJourneyStep) _guide.refreshTarget();
      return false;
    },
    child: JourneyPickerOverlay(
      child: JourneyBody(
        onJourneySelected: null,
        showNotes: true,
        createController: _sampleJourneys,
        selectedDayKey: _guide.keyFor(OnboardingStep.journeys),
        firstRecordKey: _guide.keyFor(OnboardingStep.journeyRecord),
      ),
    ),
  );

  JourneyListController _sampleJourneys() {
    final start = DateTime(
      _sampleDate.year,
      _sampleDate.month,
      _sampleDate.day,
      9,
    );
    final sample = JourneyHeader(
      id: 'onboarding-example',
      revision: 'preview',
      journeyDate: _sampleDate.toFrbNaiveDate(),
      createdAt: start,
      start: start,
      journeyType: JourneyType.vector,
      journeyKind: JourneyKind.defaultKind,
      note: context.tr('onboarding.journey_record.example'),
      hasRawData: false,
    );
    return JourneyListController(
      earliestJourneyDateLoader: () async => _sampleDate,
      journeyDatesLoader: (_) async => [_sampleDate],
      journeyHeadersLoader: (_, _) async => [sample],
    );
  }

  Widget? _buildControls(OnboardingStep step) => switch (step) {
    OnboardingStep.recording || OnboardingStep.mapControls => NormalMapOverlay(
      // Lay out the replacement recording button before measuring it.
      key: ValueKey(step),
      trackingMode: TrackingMode.off,
      onTrackingPressed: () {},
      recordingControls: step == OnboardingStep.recording
          ? StartJourneyButton(key: _guide.keyFor(step))
          : null,
      mapControlsKey: _guide.keyFor(OnboardingStep.mapControls),
    ),
    OnboardingStep.mapScreenshot => MapOverlayActions(
      actions: [
        MapScreenshotButton(
          key: _guide.keyFor(step),
          onPressed: () {},
          busy: false,
        ),
      ],
    ),
    OnboardingStep.timeRange => MapOverlayPanel.controls(
      child: TimeRangePicker(
        key: _guide.keyFor(step),
        earliestDate: SimpleDate(_sampleDate.year),
        selectedJourneyKinds: const {
          JourneyKind.defaultKind,
          JourneyKind.flight,
        },
        onRangeChanged: (_, _) {},
      ),
    ),
    _ => null,
  };

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _guide.back();
    },
    child: ListenableBuilder(
      listenable: _guide,
      builder: (context, _) {
        final step = _guide.step;
        return AppNavigationShell(
          backgroundColor: Colors.transparent,
          navigationVisible: step != OnboardingStep.mapScreenshot,
          navigationBuilder: (_, {required axis}) => ExcludeFocus(
            child: BottomNavBar(
              selectedIndex: step.tab,
              onIndexChanged: (_) {},
              hasUpdateNotification: () => false,
              axis: axis,
            ),
          ),
          bodyBuilder: ({required topSafeArea, required bottomSafeArea}) =>
              ExcludeFocus(
                child: Stack(
                  key: _guide.previewKey,
                  fit: StackFit.expand,
                  children: [
                    ?widget.map,
                    ?_buildControls(step),
                    // Allow the sample to load and lay out before the date step.
                    if (step.index >= OnboardingStep.mapScreenshot.index)
                      Offstage(
                        offstage: !step.isJourneyStep,
                        child: _journeyPreview,
                      ),
                  ],
                ),
              ),
          foregroundOverlay: OnboardingOverlay(controller: _guide),
        );
      },
    ),
  );
}

class _PreviewMap extends StatefulWidget {
  const _PreviewMap();

  @override
  State<_PreviewMap> createState() => _PreviewMapState();
}

class _PreviewMapState extends State<_PreviewMap> {
  late final _renderer = api.getEmptyMapRendererProxy();

  @override
  Widget build(BuildContext context) =>
      BaseMapWebview(mapRendererProxy: _renderer);
}
