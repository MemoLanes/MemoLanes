import 'dart:math' as math;

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/update_dialog.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate;
import 'package:memolanes/theme/app_colors.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:provider/provider.dart';

class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final update = context.select<UpdateNotifier, AppUpdate?>((n) => n.update);
    if (update == null || !update.hasBanner) return const SizedBox.shrink();

    final gold = update.beforeRecording;
    final dark = context.appColors.darkProgress;
    final background = gold
        ? Color.lerp(const Color(0xf7fff6d3), const Color(0xf7332a18), dark)
        : Color.lerp(const Color(0xf5f9fcf3), const Color(0xf517281f), dark);
    final accent = gold
        ? Color.lerp(const Color(0xff785116), const Color(0xffffe395), dark)!
        : Color.lerp(const Color(0xff357d47), const Color(0xffb8ea72), dark)!;
    final label =
        update.banner[context.locale.toLanguageTag()] ??
        context.tr('update.available_title');
    final style = AppTypography.body.copyWith(
      fontWeight: FontWeight.w600,
      fontSize: 14.5,
    );

    const padding = EdgeInsets.fromLTRB(8, 8, 14, 8);
    const iconSize = 30.0;
    const iconGap = 9.0;
    const dividerWidth = 19.0;
    const chevronGap = 4.0;
    const chevronSize = 17.0;
    final fontSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final textHeight = fontSize * style.height!;
    final bounds = AppLayoutScope.of(context).updateBannerBoundsFor(
      padding.vertical + math.max(iconSize, textHeight.ceilToDouble()),
    );
    // Leave at least six em for the title and action beside the fixed controls.
    const controlsWidth =
        iconSize + iconGap + dividerWidth + chevronGap + chevronSize;
    if (bounds.width < padding.horizontal + controlsWidth + 6 * fontSize) {
      return const SizedBox.shrink();
    }

    final banner = PointerInterceptor(
      child: Material(
        elevation: 5,
        shadowColor: const Color(0x5510251e),
        color: background,
        shape: const StadiumBorder(side: BorderSide(color: Color(0x36ffffff))),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => showUpdateDialog(context, update),
          child: Padding(
            padding: padding,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: gold
                        ? const Color(0xffffe58a)
                        : const Color(0xffdaf3b9),
                  ),
                  child: SizedBox.square(
                    dimension: iconSize,
                    child: Icon(
                      Icons.arrow_upward_rounded,
                      size: 20,
                      color: gold
                          ? const Color(0xff795315)
                          : const Color(0xff31793a),
                    ),
                  ),
                ),
                const SizedBox(width: iconGap),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.copyWith(
                      color: gold ? accent : context.appColors.inkColor,
                    ),
                  ),
                ),
                SizedBox(
                  height: 15,
                  child: VerticalDivider(
                    width: dividerWidth,
                    color: accent.withValues(alpha: .22),
                  ),
                ),
                Text(
                  context.tr('update.view'),
                  style: style.copyWith(color: accent),
                ),
                const SizedBox(width: chevronGap),
                Icon(
                  Icons.chevron_right_rounded,
                  size: chevronSize,
                  color: accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Positioned.fromRect(
      rect: bounds,
      child: Center(child: banner),
    );
  }
}
