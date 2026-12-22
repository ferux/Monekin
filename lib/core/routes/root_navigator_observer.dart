import 'package:material_ui/material_ui.dart';

/// Root dialogs and side drawers cover the content navigator.
final rootOverlayVisible = ValueNotifier<bool>(false);

class MainLayoutNavObserver extends NavigatorObserver {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    rootOverlayVisible.value = !topRoute.isFirst;
  }
}
