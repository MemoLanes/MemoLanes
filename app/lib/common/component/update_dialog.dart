import 'package:easy_localization/easy_localization.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/common_dialog.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> showStartupWarning(BuildContext context) async {
  final loading = GlobalLoadingManager.instance;
  if (loading.isNavigationBlocked ||
      loading.isLoading ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
      ModalRoute.isCurrentOf(context) != true ||
      context.read<GpsManager>().recordingStatus != GpsRecordingStatus.none) {
    return;
  }

  final updates = context.read<UpdateNotifier>();
  final update = updates.update;
  if (update != null && updates.warningDue(update)) {
    await showUpdateDialog(context, update);
  }
}

/// Only the explicit start action can return true.
Future<bool> showUpdateDialog(
  BuildContext context,
  AppUpdate update, {
  bool beforeRecording = false,
}) async {
  final result = showAppDialog<bool>(
    context,
    builder: (context) =>
        _UpdateDialog(update: update, beforeRecording: beforeRecording),
  );
  context.read<UpdateNotifier>().markViewed(update);
  return await result ?? false;
}

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog({required this.update, required this.beforeRecording});

  final AppUpdate update;
  final bool beforeRecording;

  @override
  Widget build(BuildContext context) {
    void dismiss() => popCurrentRoute(context);

    final locale = context.locale;
    final message = update.message[locale.toLanguageTag()];
    final changelog = Uri.https(
      'app.memolanes.com',
      '/${locale.languageCode}/changelog/',
    );

    Future<void> download() async {
      try {
        final uri = Uri.parse(update.url);
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          dismiss();
          return;
        }
        log.warning('Could not open update link on ${uri.host}');
      } catch (error, stack) {
        log.error('Failed to open update link: $error', stack);
      }
      if (context.mounted) {
        await Fluttertoast.showToast(msg: context.tr('common.operation_failed'));
      }
    }

    final dialog = CommonDialog(
      title: context.tr('update.available_title'),
      markdown: true,
      content: [
        if (update.version case final version?) '**$version**',
        ?message,
        '[${context.tr('update.view_changelog')}]($changelog)',
      ].join('\n\n'),
      buttons: [
        if (!beforeRecording)
          DialogButton(
            text: context.tr('update.not_now'),
            variant: AppButtonVariant.secondary,
            onPressed: dismiss,
          ),
        DialogButton(
          text: context.tr('update.now'),
          variant: beforeRecording
              ? AppButtonVariant.secondary
              : AppButtonVariant.primary,
          onPressed: download,
        ),
        if (beforeRecording)
          DialogButton(
            text: context.tr('home.start_new_journey'),
            onPressed: () => popCurrentRoute(context, true),
          ),
      ],
    );

    final bodySize = MediaQuery.textScalerOf(context).scale(14);
    // Fixed controls can crowd out the message on short screens or at large text sizes.
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxHeight < 16 * bodySize
          ? SingleChildScrollView(primary: false, child: dialog)
          : dialog,
    );
  }
}
