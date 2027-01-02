import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum OnboardingStep {
  recording(0, 'recording'),
  mapControls(0, 'map_controls'),
  mapScreenshot(0, 'map_screenshot'),
  timeRange(1, 'time_range'),
  journeys(2, 'journeys'),
  journeyRecord(2, 'journey_record'),
  achievements(3, 'achievements'),
  settings(4, 'settings');

  const OnboardingStep(this.tab, this.translationKey);

  final int tab;
  final String translationKey;

  // Preload the sample two steps early so its targets are ready.
  bool get shouldMountJourneyPreview => index >= journeys.index - 2;

  bool get isJourneyStep => this == journeys || this == journeyRecord;
}

class OnboardingController extends ChangeNotifier {
  OnboardingController({required this.finish});

  final VoidCallback finish;
  int _index = 0;
  final previewKey = GlobalKey();
  final _targets = <OnboardingStep, GlobalKey>{};

  GlobalKey keyFor(OnboardingStep step) =>
      _targets.putIfAbsent(step, GlobalKey.new);

  BuildContext? get _target => _targets[step]?.currentContext;
  int get index => _index;
  OnboardingStep get step => OnboardingStep.values[_index];

  // The shell lays out the full-size preview before the foreground overlay.
  // Stay in preview coordinates so route transitions move both together.
  Rect? get targetBounds {
    final box = _target?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final preview = previewKey.currentContext!.findRenderObject()!;
    return _measureTargetBounds(
      box,
      preview,
      isJourneyStep: step.isJourneyStep,
    );
  }

  void next() {
    if (_index == OnboardingStep.values.length - 1) {
      finish();
    } else {
      _goTo(_index + 1);
    }
  }

  void previous() {
    if (_index > 0) _goTo(_index - 1);
  }

  void back() {
    if (_index == 0) {
      finish();
    } else {
      previous();
    }
  }

  void _goTo(int index) {
    _index = index;
    refreshTarget();
  }

  void refreshTarget() {
    final target = _target;
    if (step.isJourneyStep && target != null) {
      Scrollable.ensureVisible(target, alignment: 0.5);
    }
    notifyListeners();
  }
}

Rect? _measureTargetBounds(
  RenderBox box,
  RenderObject preview, {
  required bool isJourneyStep,
}) {
  Rect inPreview(RenderObject object) => MatrixUtils.transformRect(
    object.getTransformTo(preview),
    object.paintBounds,
  );

  var bounds = inPreview(box);
  for (
    var viewport = RenderAbstractViewport.maybeOf(box);
    viewport != null;
    viewport = RenderAbstractViewport.maybeOf(viewport.parent)
  ) {
    final clip = inPreview(viewport);
    if (isJourneyStep &&
        viewport is RenderViewport &&
        viewport.axisDirection == AxisDirection.down) {
      // After ensureVisible, the sliver's paint transform can be one frame
      // behind. Alignment zero gives the item's top in list coordinates.
      final contentTop = viewport.getOffsetToReveal(box, 0).offset;
      final top = clip.top + (contentTop - viewport.offset.pixels);
      bounds = Rect.fromLTWH(bounds.left, top, bounds.width, bounds.height);
    }
    bounds = bounds.intersect(clip);
  }
  return bounds.isEmpty || !bounds.isFinite ? null : bounds;
}
