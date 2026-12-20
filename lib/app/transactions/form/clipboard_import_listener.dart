import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/routes/content_modal_observer.dart';
import 'package:monekin/core/routes/root_navigator_observer.dart';
import 'package:monekin/core/services/notifications/text_import.dart';

/// Checks once on first display or a return from background, after unlocking.
/// Android checks the user's opt-in before accessing even clipboard metadata.
class ClipboardImportListener {
  ClipboardImportListener(this.onPurchase) {
    _lifecycle = AppLifecycleListener(onResume: _schedule, onPause: _pause);
    _locked.addListener(_schedule);
    contentModalRoutesCount.addListener(_schedule);
    rootOverlayVisible.addListener(_schedule);
    _schedule();
  }

  final Future<void> Function(ParsedPurchase) onPurchase;
  final _locked = AppLockService.instance.isLocked;
  late final AppLifecycleListener _lifecycle;
  bool _pending = true;
  bool _busy = false;
  bool _disposed = false;
  ParsedPurchase? _deferred;

  void _pause() {
    _pending = true;
    _deferred = null;
  }

  bool get _canRead =>
      !_disposed &&
      !_locked.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      !PrivateModeService.instance.isPrivate;

  bool get _blocked =>
      contentModalRoutesCount.value > 0 || rootOverlayVisible.value;

  void _schedule() {
    if (_disposed || !_pending || _locked.value || _blocked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_check()));
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _check() async {
    if (!_pending || _busy || _blocked || !_canRead) return;
    _pending = false;
    _busy = true;
    try {
      final result = _deferred ?? await TextImport.checkClipboard();
      _deferred = null;
      if (result == null || !_canRead || _pending) return;

      // The platform has already marked this clip as read. A dialog may
      // have appeared while awaiting its reply.
      if (_blocked) {
        _deferred = result;
        _pending = true;
        return;
      }
      await onPurchase(result);
    } on Exception {
      // Clipboard access may be unavailable. Never log the clip or block startup.
    } finally {
      _busy = false;
      if (_pending && _canRead) _schedule();
    }
  }

  void dispose() {
    _disposed = true;
    _deferred = null;
    contentModalRoutesCount.removeListener(_schedule);
    rootOverlayVisible.removeListener(_schedule);
    _locked.removeListener(_schedule);
    _lifecycle.dispose();
  }
}
