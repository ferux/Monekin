import 'dart:async';

import 'package:flutter/foundation.dart';

Future<void> waitForChange(Listenable source, bool Function() ready) async {
  if (ready()) return;

  final loaded = Completer<void>();
  void listener() {
    if (!loaded.isCompleted && ready()) loaded.complete();
  }

  source.addListener(listener);
  try {
    await loaded.future.timeout(const Duration(seconds: 5));
  } finally {
    source.removeListener(listener);
  }
}
