import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/app_dialog_transition.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

/// Shared floating glass panel for map browsing views such as Achievements and Journeys.
class CollapsibleMapPanel extends StatefulWidget {
  const CollapsibleMapPanel({
    super.key,
    this.split,
    this.collapsed = false,
    this.onToggleCollapsed,
    this.onBack,
    required this.icon,
    this.title,
    this.isLoading = false,
    required this.child,
  }) : assert(onBack != null || title != null);

  final MapPanelSplit? split;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;
  final VoidCallback? onBack;
  final IconData icon;
  final String? title;
  final bool isLoading;

  final Widget child;

  @override
  State<CollapsibleMapPanel> createState() => _CollapsibleMapPanelState();
}

class _CollapsibleMapPanelState extends State<CollapsibleMapPanel> {
  final _scrollPositions = PageStorageBucket();
  double _drag = 0;

  Widget _iconBadge(AppColors colors, IconData icon, {double size = 17}) =>
      Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.softGreen,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: size, color: colors.deepGreen),
      );

  Widget _header() {
    final colors = context.appColors;
    final collapsible = widget.onToggleCollapsed != null;
    final onBack = widget.onBack;
    final hasActionButton = collapsible || onBack != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          onBack != null ? 11 : 16,
          hasActionButton ? 4 : 9,
          collapsible ? 6 : 16,
          hasActionButton ? 4 : 9,
        ),
        child: Row(
          children: [
            if (onBack != null) ...[
              IconButton(
                onPressed: onBack,
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                icon: _iconBadge(colors, Icons.arrow_back_ios_new, size: 15),
              ),
              const SizedBox(width: 5),
            ] else ...[
              _iconBadge(colors, widget.icon),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: widget.title == null
                  ? const SizedBox.shrink()
                  : Text(
                      widget.title!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.surfaceTitle.copyWith(
                        color: colors.deepGreen,
                      ),
                    ),
            ),
            if (collapsible)
              IconButton(
                key: const ValueKey('map-panel-toggle'),
                tooltip: context.tr('common.collapse_card'),
                onPressed: widget.onToggleCollapsed,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                color: colors.deepGreen,
              ),
          ],
        ),
      ),
    );
  }

  Widget _toggleGesture(Widget child, {bool handleTap = true}) {
    final onToggle = widget.onToggleCollapsed;
    if (onToggle == null) return child;
    final direction = widget.collapsed ? -1 : 1;
    return GestureDetector(
      key: const ValueKey('map-panel-header'),
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: handleTap ? onToggle : null,
      onVerticalDragStart: (_) => _drag = 0,
      onVerticalDragUpdate: (details) => _drag += details.delta.dy,
      onVerticalDragEnd: (details) {
        if (_drag * direction > 40 ||
            (details.primaryVelocity ?? 0) * direction > 500) {
          onToggle();
        }
      },
      child: child,
    );
  }

  Widget _expandButton() {
    final color = context.appColors.deepGreen;
    return _toggleGesture(
      handleTap: false,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: MapPanelSurface(
          child: Semantics(
            button: true,
            child: InkWell(
              key: const ValueKey('map-panel-toggle'),
              onTap: widget.onToggleCollapsed,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    children: [
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 18,
                        color: color,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        context.tr('common.expand_all'),
                        style: AppTypography.itemTitle.copyWith(color: color),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent() {
    return PageStorage(
      bucket: _scrollPositions,
      child: Stack(
        children: [
          Column(
            children: [
              _toggleGesture(_header()),
              Expanded(child: widget.child),
            ],
          ),
          if (widget.isLoading)
            Positioned.fill(
              child: ColoredBox(
                color: context.appColors.surfaceColor.withValues(alpha: 0.42),
                child: Center(
                  child: CircularProgressIndicator(
                    color: context.appColors.deepGreen,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _panelTransition(
    double progress,
    Size compact,
    Size expanded,
    Widget content,
  ) {
    // Widen first, then reveal the content as the card rises.
    const widen = Interval(0, .65, curve: Curves.easeOutCubic);
    final width =
        compact.width +
        (expanded.width - compact.width) * widen.transform(progress);
    final height =
        compact.height +
        (expanded.height - compact.height) *
            Curves.easeInOutCubic.transform(progress);
    final surfaceOpacity = const Interval(0, .25).transform(progress);
    // Keep the list at its final size so rows never reflow during the animation.
    final body = OverflowBox(
      alignment: Alignment.topCenter,
      minWidth: expanded.width,
      maxWidth: expanded.width,
      minHeight: expanded.height,
      maxHeight: expanded.height,
      child: IgnorePointer(
        ignoring: progress < 1,
        child: ExcludeFocus(
          excluding: progress < 1,
          child: Opacity(
            opacity: const Interval(.32, .88).transform(progress),
            child: content,
          ),
        ),
      ),
    );
    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          Positioned.fill(
            child: Offstage(
              offstage: progress == 0,
              child: Opacity(
                opacity: surfaceOpacity,
                child: MapPanelSurface(child: body),
              ),
            ),
          ),
          if (surfaceOpacity < 1)
            SizedBox.fromSize(
              size: compact,
              child: IgnorePointer(
                ignoring: !widget.collapsed,
                child: Opacity(
                  opacity: 1 - surfaceOpacity,
                  child: _expandButton(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppLayoutScope.of(context);
    final expandedBounds = layout.pickerBoundsFor(widget.split);
    final expanded = expandedBounds.size;
    final compact = layout.collapsedPickerBounds(expandedBounds).size;
    final content = _buildContent();
    final panel = widget.onToggleCollapsed != null
        ? TweenAnimationBuilder<double>(
            tween: Tween(end: widget.collapsed ? 0.0 : 1.0),
            duration: widget.collapsed
                ? AppDialogTransition.exitDuration(context)
                : AppDialogTransition.enterDuration(context),
            builder: (_, progress, child) =>
                _panelTransition(progress, compact, expanded, child!),
            child: content,
          )
        : SizedBox.fromSize(
            size: expanded,
            child: MapPanelSurface(child: content),
          );
    return MapOverlayPanel.picker(
      split: widget.split,
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: PointerInterceptor(child: panel),
      ),
    );
  }
}
