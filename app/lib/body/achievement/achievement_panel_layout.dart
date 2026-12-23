import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:memolanes/common/app_layout.dart';

extension AchievementPanelLayout on AppLayout {
  ({MapPanelSplit? split, Rect expanded, Rect collapsed}) get achievementPanel {
    final split = mapPanelSplit;
    final expanded = split?.panel ?? _bottomPanelBounds;
    final collapsed = Alignment.bottomCenter.inscribe(
      Size(math.min(116, expanded.width), math.min(44, expanded.height)),
      expanded,
    );
    return (split: split, expanded: expanded, collapsed: collapsed);
  }

  Rect get _bottomPanelBounds {
    final frame = pickerBounds;
    // The journey picker can fill a short landscape window. Leave some map
    // visible while browsing, and keep the header reachable on small screens.
    final available = frame.bottom - safeBounds.top;
    final height = math.max(160.0, available * .70);
    return Rect.fromLTRB(
      frame.left,
      math.max(frame.top, frame.bottom - height),
      frame.right,
      frame.bottom,
    );
  }

  EdgeInsets achievementFitPadding(bool collapsed) {
    final bounds = achievementPanel;
    final split = bounds.split;
    if (!collapsed && split != null) return split.mapPadding;
    final panel = collapsed ? bounds.collapsed : bounds.expanded;
    // A short landscape viewport can otherwise pick the space under the
    // card, where the navigation bar is drawn, as the largest clear area.
    return mapFitPaddingForOverlay(
      navigationAxis == Axis.horizontal && !navigationBounds.isEmpty
          ? panel.expandToInclude(navigationBounds)
          : panel,
    );
  }
}
