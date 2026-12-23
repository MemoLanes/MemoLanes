import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart'
    show RegionEntityDisplay;
import 'package:memolanes/body/journey/compact_journey_info_card.dart'
    show formatJourneyInfoTime;
import 'package:memolanes/common/journey_kind_visuals.dart';
import 'package:memolanes/src/rust/achievement/region.dart' show RegionEntity;
import 'package:memolanes/src/rust/journey_header.dart';

enum ScreenshotLogoPosition { topRight, bottomRight, hidden }

/// Snapshot the visible map's caption and its preview option together.
class ScreenshotInfo {
  const ScreenshotInfo._({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.title,
    this.overline,
    this.details = const [],
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final String title;
  final String? overline;
  final List<Widget> details;

  factory ScreenshotInfo.region(
    BuildContext context,
    RegionEntity region,
    String worldviewId,
  ) {
    final visited = region.formattedVisitedArea(context).text;
    final total = region.formattedTotalArea(context).text;
    return ScreenshotInfo._(
      icon: Icons.public_rounded,
      label: context.tr('screenshot.region_info_option'),
      tooltip: context.tr('screenshot.include_region_info'),
      title: region.displayName(worldviewId),
      details: [
        Text(
          '${context.tr('achievement.region_list.sort_area')}  $visited / $total',
        ),
        Text(
          '${context.tr('achievement.region_list.sort_coverage')}  ${region.coverageText}',
        ),
      ],
    );
  }

  factory ScreenshotInfo.timeRange(BuildContext context, DateTimeRange range) {
    final format = DateFormat('yyyy.MM.dd');
    final start = format.format(range.start);
    return ScreenshotInfo._(
      icon: Icons.date_range_rounded,
      label: context.tr('screenshot.time_info_option'),
      tooltip: context.tr('screenshot.include_time_info'),
      overline: context.tr('screenshot.selected_time'),
      title: range.start == range.end
          ? start
          : '$start — ${format.format(range.end)}',
    );
  }

  factory ScreenshotInfo.journey(BuildContext context, JourneyHeader journey) {
    final note = journey.note?.trim();
    return ScreenshotInfo._(
      icon: Icons.route_rounded,
      label: context.tr('screenshot.journey_info_option'),
      tooltip: context.tr('screenshot.include_journey_info'),
      overline: journeyKindLabel(context, journey.journeyKind),
      title: DateFormat('yyyy.MM.dd').format(journey.journeyDate),
      details: [
        if (journey.start != null || journey.end != null)
          Text(
            '${formatJourneyInfoTime(journey.start)} — ${formatJourneyInfoTime(journey.end)}',
          ),
        if (note != null && note.isNotEmpty)
          Text(note, maxLines: 2, overflow: TextOverflow.ellipsis),
      ],
    );
  }
}

/// One composition for both the scaled preview and the full-resolution export.
class ScreenshotComposition extends StatelessWidget {
  const ScreenshotComposition({
    super.key,
    required this.map,
    required this.logicalSize,
    required this.logoPosition,
    this.info,
    this.logo,
  });

  final ui.Image map;
  final Size logicalSize;
  final ScreenshotInfo? info;
  final ScreenshotLogoPosition logoPosition;
  final PictureInfo? logo;

  static const _imageEdgeInset = 20.0;
  static const _logoMaxHeight = 32.0;
  static const _captionLogoGap = 12.0;

  @override
  Widget build(BuildContext context) {
    final picture = logo;
    final logoAspectRatio = picture?.size.aspectRatio ?? 1;
    final logoWidth = math.min(
      math.min(96.0, _logoMaxHeight * logoAspectRatio),
      math.max(0.0, logicalSize.width - _imageEdgeInset * 2),
    );
    return SizedBox.fromSize(
      size: logicalSize,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The WebView uses black behind the transparent globe canvas.
            ColoredBox(
              color: Colors.black,
              child: RawImage(image: map, fit: BoxFit.fill),
            ),
            if (info case final caption?)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  constraints: BoxConstraints(
                    maxHeight: logicalSize.height * 0.55,
                  ),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xb31a2925)],
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(
                    _imageEdgeInset,
                    32,
                    _imageEdgeInset,
                    // Keep the caption stable when the watermark moves.
                    _imageEdgeInset + _logoMaxHeight + _captionLogoGap,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.bottomLeft,
                    child: SizedBox(
                      width: math.max(
                        0,
                        logicalSize.width - _imageEdgeInset * 2,
                      ),
                      child: _ScreenshotCaption(caption),
                    ),
                  ),
                ),
              ),
            if (picture != null &&
                logoPosition != ScreenshotLogoPosition.hidden)
              Positioned(
                right: _imageEdgeInset,
                top: logoPosition == ScreenshotLogoPosition.topRight
                    ? _imageEdgeInset
                    : null,
                bottom: logoPosition == ScreenshotLogoPosition.bottomRight
                    ? _imageEdgeInset
                    : null,
                child: CustomPaint(
                  size: Size(logoWidth, logoWidth / logoAspectRatio),
                  painter: _ScreenshotLogoPainter(picture),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ScreenshotCaption extends StatelessWidget {
  const _ScreenshotCaption(this.info);

  final ScreenshotInfo info;

  @override
  Widget build(BuildContext context) {
    return DefaultTextStyle(
      style: const TextStyle(
        fontSize: 15,
        height: 1.5,
        color: Colors.white,
        shadows: [Shadow(color: Color(0x80000000), blurRadius: 6)],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (info.overline case final overline?) ...[
            Text(
              overline,
              style: const TextStyle(
                fontSize: 14,
                color: Color(0xffc9e8cd),
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 4),
          ],
          Text(
            info.title,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
          ),
          for (final detail in info.details) ...[
            const SizedBox(height: 6),
            detail,
          ],
        ],
      ),
    );
  }
}

class _ScreenshotLogoPainter extends CustomPainter {
  const _ScreenshotLogoPainter(this.logo);

  final PictureInfo logo;

  @override
  void paint(Canvas canvas, Size size) {
    // Retain vector paths until the composition is captured at export resolution.
    canvas.save();
    canvas.scale(size.width / logo.size.width);
    canvas.drawPicture(logo.picture);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScreenshotLogoPainter oldDelegate) =>
      logo != oldDelegate.logo;
}
