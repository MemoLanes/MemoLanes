import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_sharing_intent/flutter_sharing_intent_platform_interface.dart';
import 'package:flutter_sharing_intent/model/sharing_file.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/settings/import_data_page.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/common_dialog.dart';
import 'package:memolanes/common/component/app_modal_region.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:path/path.dart' as p;
import 'package:pointer_interceptor/pointer_interceptor.dart';

enum _ShareState { idle, confirming, importing }

/// Confirms the latest share after UI startup and imports one file at a time.
class ShareHandlerUtil {
  static const _mldxExtension = '.mldx';
  static const _importTypes = {
    '.kml': ImportType.vector,
    '.gpx': ImportType.vector,
    '.csv': ImportType.vector,
    '.fwss': ImportType.fow,
    '.zip': ImportType.fow,
  };

  ShareHandlerUtil({
    required this.navigatorKey,
    required this.uiReady,
    FlutterSharingIntentPlatform? handler,
  }) : _handler = handler ?? FlutterSharingIntentPlatform.instance;

  final GlobalKey<NavigatorState> navigatorKey;
  final Future<void> uiReady;
  final FlutterSharingIntentPlatform _handler;
  StreamSubscription<List<SharedFile>>? _subscription;
  Future<void>? _initialShareRead;
  final _pendingPaths = ValueNotifier<List<String>>([]);
  _ShareState _state = _ShareState.idle;
  OverlayEntry? _busyNotice;
  bool _receivedStreamShare = false;
  bool _disposed = false;

  void init() {
    if (_disposed || _subscription != null) return;
    // Subscribe before reading the initial share, so events arriving during
    // that asynchronous read are also retained.
    _subscription = _handler.getMediaStream().listen(
      _receive,
      onError: (Object error, StackTrace stack) => _receiveError(error, stack),
    );
    _initialShareRead = _readInitialShare();
  }

  /// Runs optional startup UI and lets it listen for shares queued while open.
  Future<void> runBeforeStartupShare(
    Future<void> Function(Listenable shareArrivals) action,
  ) async {
    await _initialShareRead;
    if (_disposed || _state != _ShareState.idle) return;
    await action(_pendingPaths);
  }

  Future<void> _readInitialShare() async {
    try {
      // The plugin consumes the initial share on read. A separate reset could
      // discard a newer share waiting for the stream listener.
      final files = await _handler.getInitialSharing();
      _receive(files, isInitial: true);
    } catch (e, s) {
      _receiveError(e, s, isInitial: true);
    }
  }

  void _receiveError(Object error, StackTrace stack, {bool isInitial = false}) {
    log.error('Error receiving shared files: $error', stack);
    if (error is PlatformException && error.code == 'UNREADABLE_SHARE') {
      // No readable paths. Show the error in the same pending dialog.
      _queueShare(const [], isInitial: isInitial);
    }
  }

  void _receive(List<SharedFile> files, {bool isInitial = false}) {
    final paths = <String>[];
    for (final file in files) {
      final path = file.value;
      if (!file.isFile || path == null || path.trim().isEmpty) continue;

      // Decode file URLs only. Plain paths may contain literal % escapes.
      paths.add(path.startsWith('file://') ? p.fromUri(path) : path);
    }
    if (paths.isNotEmpty) _queueShare(paths, isInitial: isInitial);
  }

  void _queueShare(List<String> paths, {required bool isInitial}) {
    if (_disposed || (isInitial && _receivedStreamShare)) return;
    if (!isInitial) _receivedStreamShare = true;

    if (_state == _ShareState.importing) {
      _showBusyNotice();
      return;
    }

    _pendingPaths.value = paths;
    if (_state != _ShareState.idle) return;
    _state = _ShareState.confirming;
    unawaited(_process());
  }

  void _showBusyNotice() {
    if (_disposed || _busyNotice != null) return;
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null || !overlay.mounted) return;

    // An overlay does not become a route, so import pages can still replace
    // or close their own routes while this notice is visible.
    final notice = OverlayEntry(
      builder: (context) => Stack(
        fit: StackFit.expand,
        children: [
          ModalBarrier(
            dismissible: false,
            color: context.appColors.shadowColor.withValues(
              alpha: lerpDouble(0.22, 0.58, context.appColors.darkProgress)!,
            ),
          ),
          AppModalRegion.dialog(
            child: PointerInterceptor(
              child: AppDialogSurface(
                child: CommonDialog(
                  title: context.tr('import.shared_file.busy_title'),
                  content: context.tr('import.shared_file.busy_message'),
                  buttons: [
                    DialogButton(
                      text: context.tr('common.ok'),
                      onPressed: _dismissBusyNotice,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(notice);
    _busyNotice = notice;
  }

  void _dismissBusyNotice() {
    final notice = _busyNotice;
    _busyNotice = null;
    notice?.remove();
    notice?.dispose();
  }

  Future<void> _process() async {
    try {
      await uiReady;
      if (_disposed) return;
      final context = navigatorKey.currentState?.context;
      if (context == null || !context.mounted) {
        throw StateError('Share import requires a mounted Navigator');
      }
      final path = await _confirmShare(context);
      if (path == null || _disposed || !context.mounted) return;
      await _handleSharedFile(context, path);
    } catch (e, s) {
      log.error('Failed to handle shared file: $e', s);
    } finally {
      _dismissBusyNotice();
      _state = _ShareState.idle;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _dismissBusyNotice();
    await _subscription?.cancel();
    _pendingPaths.dispose();
  }

  Future<String?> _confirmShare(BuildContext context) {
    return showAppDialog<String>(
      context,
      barrierDismissible: false,
      builder: (dialogContext) => ValueListenableBuilder<List<String>>(
        valueListenable: _pendingPaths,
        builder: (context, paths, _) {
          void close(String? path) {
            // Ignore taps if a newer share arrived before the next frame.
            if (_disposed || paths != _pendingPaths.value) return;
            if (ModalRoute.of(dialogContext)?.isCurrent != true) return;
            if (path != null) _state = _ShareState.importing;
            popCurrentRoute(dialogContext, path);
          }

          final canImport =
              paths.length == 1 &&
              (p.extension(paths.single).toLowerCase() == _mldxExtension ||
                  resolveImportType(paths.single) != null);
          return CommonDialog(
            title: context.tr(
              canImport ? 'import.shared_file.confirm_title' : 'common.info',
            ),
            content: switch (paths) {
              [] => context.tr('data.import_data.unreadable_file'),
              [final path] when canImport => context.tr(
                'import.shared_file.confirm_message',
                args: [p.basename(path)],
              ),
              [_] => context.tr('data.import_data.unsupported_format'),
              _ => context.tr('import.shared_file.multi_message'),
            },
            buttons: [
              if (canImport)
                DialogButton(
                  text: context.tr('common.cancel'),
                  variant: AppButtonVariant.secondary,
                  onPressed: () => close(null),
                ),
              DialogButton(
                text: context.tr('common.ok'),
                onPressed: () => close(canImport ? paths.single : null),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _handleSharedFile(BuildContext context, String path) async {
    if (p.extension(path).toLowerCase() == _mldxExtension) {
      await importMldx(context, path);
      return;
    }

    final importType = resolveImportType(path);
    if (importType == null) {
      await showCommonDialog(
        context,
        context.tr("import.unsupported_file_failed"),
      );
      return;
    }

    final flow = ImportFlow();
    await flow.waitFor(
      navigatorPush<void>(
        context,
        page: ImportDataPage(
          path: path,
          importType: importType,
          onImportContinued: flow.continueWith,
        ),
      ),
    );
  }

  static ImportType? resolveImportType(String path) {
    return _importTypes[p.extension(path).toLowerCase()];
  }
}
