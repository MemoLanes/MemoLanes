import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:memolanes/common/app_layout.dart';

const achievementHeaderHeight = 56.0;

extension AchievementPanelLayout on AppLayout {
  Rect achievementPanelBounds(bool collapsed) {
    final frame = pickerBounds;
    // The journey picker can fill a short landscape window. Leave some map
    // visible while browsing, and keep the header reachable on small screens.
    final available = frame.bottom - safeBounds.top;
    final height = collapsed
        ? achievementHeaderHeight
        : math.max(160.0, available * .70);
    return Rect.fromLTRB(
      frame.left,
      math.max(frame.top, frame.bottom - height),
      frame.right,
      frame.bottom,
    );
  }

  EdgeInsets achievementFitPadding(bool collapsed) {
    final panel = achievementPanelBounds(collapsed);
    // A short landscape viewport can otherwise pick the space under the
    // card, where the navigation bar is drawn, as the largest clear area.
    return mapFitPaddingForOverlay(
      navigationAxis == Axis.horizontal && !navigationBounds.isEmpty
          ? panel.expandToInclude(navigationBounds)
          : panel,
    );
  }
}
