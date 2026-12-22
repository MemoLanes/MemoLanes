import 'dart:async';

import 'package:memolanes/theme/app_colors.dart';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/journey/list/journey_list_calendar.dart';
import 'package:memolanes/body/journey/list/journey_list_controller.dart';
import 'package:memolanes/body/journey/list/journey_list_empty_state.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/component/tiles/label_tile.dart';
import 'package:memolanes/common/component/tiles/label_tile_content.dart';
import 'package:memolanes/common/journey_kind_visuals.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/simple_date_utils.dart';
import 'package:memolanes/constants/index.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:memolanes/src/rust/utils.dart' show MapBounds;

typedef JourneyDayMap = (api.MapRendererProxy, MapBounds?);

/// Calendar and journey list for the floating map picker.
class JourneyBody extends StatefulWidget {
  const JourneyBody({
    super.key,
    required this.onJourneySelected,
    this.onDayMap,
    this.refreshRevision = 0,
    this.createController,
    this.selectedDayKey,
    this.firstRecordKey,
    this.showNotes = false,
  });

  /// Handles the selected journey; the parent owns navigation.
  final Future<void> Function(JourneyHeader journey)? onJourneySelected;

  final ValueChanged<JourneyDayMap?>? onDayMap;

  /// Supplies the controller that this body initializes and owns.
  final JourneyListController Function()? createController;
  final Key? selectedDayKey;
  final Key? firstRecordKey;
  final bool showNotes;

  /// Change this value to refresh data using the existing list controller.
  /// The current calendar month, selected date, and journey-kind filters stay
  /// in place when returning from a detail overlay, unless the selected date
  /// falls before the earliest remaining journey.
  final int refreshRevision;

  @override
  State<JourneyBody> createState() => _JourneyBodyState();
}

class _JourneyBodyState extends State<JourneyBody> {
  late final JourneyListController _controller;
  final ScrollController _scrollController = ScrollController();
  // Keep the selected calendar mode/month when its viewport changes shape.
  final _calendarKey = GlobalKey();
  List<JourneyHeader>? _previewRows;

  @override
  void initState() {
    super.initState();
    _controller = (widget.createController?.call() ?? JourneyListController())
      ..addListener(_onControllerChanged);
    _controller.initialize();
  }

  @override
  void didUpdateWidget(covariant JourneyBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision == widget.refreshRevision) return;
    unawaited(
      GlobalLoadingManager.instance.runWithLoading(() => _controller.refresh()),
    );
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onControllerChanged)
      ..dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
    unawaited(_previewDay());
  }

  Future<void> _previewDay() async {
    if (widget.onDayMap == null ||
        _controller.isInitialLoading ||
        _controller.isJourneyListLoading) {
      _previewRows = null;
      return;
    }
    // The list publishes a new set of rows after each date or filter change.
    final rows = _controller.journeyHeaders;
    if (identical(rows, _previewRows)) return;
    _previewRows = rows;
    final date = _controller.selectedDate.toFrbNaiveDate();
    JourneyDayMap? map;
    try {
      final renderer = await api.getMapRendererProxyForJourneyDateRange(
        fromDateInclusive: date,
        toDateInclusive: date,
        journeyKinds: _controller.selectedJourneyKinds,
      );
      map = (renderer, await renderer.getMapBounds());
    } catch (error, stack) {
      log.error('Loading journey map for $date failed: $error', stack);
    }
    if (mounted && identical(rows, _previewRows)) widget.onDayMap?.call(map);
  }

  Widget _buildJourneySliver() {
    if (_controller.firstDate == null) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, 12, 14, 24),
          child: JourneyListEmptyState(type: JourneyListEmptyType.all),
        ),
      );
    }
    if (!_controller.hasFilteredJourneys ||
        !_controller.hasJourneyOnSelectedDate) {
      return SliverToBoxAdapter(
        child: JourneyListEmptyState(
          type: _controller.hasFilteredJourneys
              ? JourneyListEmptyType.day
              : JourneyListEmptyType.filtered,
          topAligned: true,
          onShowAll:
              !_controller.hasFilteredJourneys ||
                  _controller.selectedJourneyKinds.length == 1
              ? _showAllJourneyKinds
              : null,
          compact: true,
        ),
      );
    }

    final timeFormat = DateFormat('HH:mm:ss');
    return SliverPadding(
      padding: const EdgeInsets.only(right: 12, bottom: 20),
      sliver: SliverList.builder(
        itemCount: _controller.journeyHeaders.length,
        itemBuilder: (context, index) =>
            _buildJourneyRow(context, index, timeFormat),
      ),
    );
  }

  Widget _buildJourneyScrollView({Widget? header}) {
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(
          context.appColors.deepGreen.withValues(alpha: 0.72),
        ),
        trackColor: WidgetStatePropertyAll(
          context.appColors.softGreen.withValues(alpha: 0.88),
        ),
        trackBorderColor: WidgetStatePropertyAll(context.appColors.lineColor),
      ),
      child: Scrollbar(
        controller: _scrollController,
        thumbVisibility: true,
        trackVisibility: true,
        interactive: true,
        thickness: 6,
        radius: const Radius.circular(99),
        scrollbarOrientation: ScrollbarOrientation.right,
        child: CustomScrollView(
          controller: _scrollController,
          slivers: [
            if (header != null) SliverToBoxAdapter(child: header),
            _buildJourneySliver(),
          ],
        ),
      ),
    );
  }

  Widget _buildJourneyRow(
    BuildContext context,
    int index,
    DateFormat timeFormat,
  ) {
    final header = _controller.journeyHeaders[index];
    final onJourneySelected = widget.onJourneySelected;
    return LabelTile(
      key: index == 0 ? widget.firstRecordKey : null,
      label: header.start != null
          ? timeFormat.format(header.start!.toLocal())
          : header.journeyDate.toSimpleDate().toString(),
      desc: widget.showNotes ? header.note ?? '' : '',
      descMaxLines: widget.showNotes ? 2 : 1,
      prefix: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.appColors.softGreen,
            borderRadius: BorderRadius.circular(11),
          ),
          child: JourneyKindIcon(
            kind: header.journeyKind,
            color: context.appColors.deepGreen,
            size: 18,
          ),
        ),
      ),
      trailing: LabelTileContent(showArrow: true),
      onTap: onJourneySelected == null
          ? null
          : () async {
              AppHaptics.selection();
              await onJourneySelected(header);
            },
    );
  }

  Widget _calendar(SimpleDate firstDate) => _CalendarSurface(
    child: JourneyListCalendar(
      key: _calendarKey,
      selectedDayKey: widget.selectedDayKey,
      controller: _controller,
      firstDate: firstDate,
      fitLabels: true,
    ),
  );

  Widget _stackedHeader(SimpleDate firstDate) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _calendar(firstDate),
      const SizedBox(height: 10),
      Text(
        context.tr('journey.records_title'),
        style: AppTypography.itemTitle.copyWith(
          color: context.appColors.inkColor,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 6),
    ],
  );

  void _showAllJourneyKinds() {
    unawaited(
      GlobalLoadingManager.instance.runWithLoading(
        _controller.showAllJourneyKinds,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_controller.isInitialLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    final firstDate = _controller.firstDate;
    if (firstDate == null) return _buildJourneyScrollView();

    return LayoutBuilder(
      builder: (context, constraints) {
        const widePadding = EdgeInsets.all(16);
        // Use the card's clear width, including on portrait inner screens.
        if (constraints.maxWidth - widePadding.horizontal >= 560) {
          return Padding(
            padding: widePadding,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 11,
                  child: SingleChildScrollView(
                    primary: false,
                    child: _calendar(firstDate),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(flex: 9, child: _buildJourneyScrollView()),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          // The calendar can leave the viewport instead of squeezing the list.
          child: _buildJourneyScrollView(header: _stackedHeader(firstDate)),
        );
      },
    );
  }
}

class _CalendarSurface extends StatelessWidget {
  const _CalendarSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: context.appColors.surfaceColor,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: context.appColors.lineColor),
      ),
      child: child,
    );
  }
}
