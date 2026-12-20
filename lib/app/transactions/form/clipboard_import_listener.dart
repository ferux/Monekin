import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/routes/content_modal_observer.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';

/// Checks once on first display or a return from background, after unlocking.
/// Android checks the user's opt-in before accessing even clipboard metadata.
class ClipboardImportListener {
  ClipboardImportListener(this.onPurchase) {
    _lifecycle = AppLifecycleListener(onResume: _schedule, onPause: _pause);
    _locked.addListener(_schedule);
    _schedule();
  }

  final Future<void> Function(ParsedPurchase) onPurchase;
  final _locked = AppLockService.instance.isLocked;
  late final AppLifecycleListener _lifecycle;
  bool _pending = true;
  bool _busy = false;
  bool _disposed = false;

  void _pause() => _pending = true;

  bool get _ready =>
      !_disposed &&
      !_locked.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      !PrivateModeService.instance.isPrivate &&
      contentModalRoutesCount.value == 0 &&
      rootNavigatorKey.currentState?.canPop() != true;

  void _schedule() {
    if (_disposed || !_pending || _locked.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_check()));
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _check() async {
    if (!_pending || _busy || !_ready) return;
    _pending = false;
    _busy = true;
    try {
      final result = await TextImport.checkClipboard();
      if (result != null && _ready) await onPurchase(result);
    } on Exception {
      // Clipboard access may be unavailable. Never log the clip or block startup.
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _disposed = true;
    _locked.removeListener(_schedule);
    _lifecycle.dispose();
  }
}
