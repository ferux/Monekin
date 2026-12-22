import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/services/notifications/notification_diagnostics.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class NotificationSourcePicker extends StatefulWidget {
  const NotificationSourcePicker({
    required this.apps,
    required this.selected,
    super.key,
  });

  final List<NotificationSource> apps;
  final List<String> selected;

  @override
  State<NotificationSourcePicker> createState() =>
      _NotificationSourcePickerState();
}

class _NotificationSourcePickerState extends State<NotificationSourcePicker> {
  late final _selected = widget.selected.toSet();
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final matches = widget.apps
        .where(
          (app) =>
              app.label.toLowerCase().contains(_query) ||
              app.package.toLowerCase().contains(_query),
        )
        .toList();

    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Text(t.ferux_diagnostics.apps),
          leading: const CloseButton(),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, _selected.toList()),
              child: Text(t.ui_actions.save),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: t.ui_actions.search,
                  ),
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                ),
              ),
              Expanded(
                child: matches.isEmpty
                    ? Center(child: Text(t.ferux_diagnostics.no_apps))
                    : ListView.builder(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: matches.length,
                        itemBuilder: (_, index) {
                          final app = matches[index];
                          return CheckboxListTile(
                            title: Text(app.label),
                            subtitle: Text(app.package),
                            value: _selected.contains(app.package),
                            onChanged: (value) => setState(() {
                              if (value == true) {
                                _selected.add(app.package);
                              } else {
                                _selected.remove(app.package);
                              }
                            }),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
