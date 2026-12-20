import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/settings/pages/text_import_filters.page.dart';
import 'package:monekin/app/settings/widgets/notification_sample_dialog.dart';
import 'package:monekin/app/settings/widgets/notification_source_picker.dart';
import 'package:monekin/app/settings/widgets/settings_list_utils.dart';
import 'package:monekin/app/transactions/form/text_import_prompt.dart';
import 'package:monekin/core/extensions/padding.extension.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/confirm_dialog.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/core/services/notifications/notification_diagnostics.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class NotificationDiagnosticsPage extends StatefulWidget {
  const NotificationDiagnosticsPage({super.key});

  @override
  State<NotificationDiagnosticsPage> createState() =>
      _NotificationDiagnosticsPageState();
}

class _NotificationDiagnosticsPageState
    extends State<NotificationDiagnosticsPage> {
  late final AppLifecycleListener _lifecycle;
  DiagnosticsSnapshot? _data;
  bool _failed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    NotificationDiagnostics.onChanged(_refresh);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    NotificationDiagnostics.onChanged(null);
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final data = await NotificationDiagnostics.snapshot();
      if (!mounted) return;
      setState(() {
        _data = data;
        _failed = false;
      });
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
    } on Exception {
      if (mounted) {
        MonekinSnackbar.error(SnackbarParams(t.ferux_diagnostics.error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        await _refresh();
      }
    }
  }

  Future<void> _pickSources() async {
    final apps = await NotificationDiagnostics.apps();
    if (!mounted) return;

    final packages = await showDialog<List<String>>(
      context: context,
      builder: (_) =>
          NotificationSourcePicker(apps: apps, selected: _data!.selected),
    );
    if (packages != null && mounted) {
      await NotificationDiagnostics.setSelected(packages);
    }
  }

  Future<void> _copyAll() async {
    final strings = Translations.of(context).ferux_diagnostics;
    try {
      final count = await NotificationDiagnostics.copyAll();
      if (!mounted) return;

      if (count == 0) {
        MonekinSnackbar.info(SnackbarParams(strings.no_samples));
        return;
      }
      MonekinSnackbar.success(SnackbarParams(strings.copied_all(n: count)));
    } on PlatformException catch (error) {
      if (error.code != 'clipboard_too_large') rethrow;
      if (mounted) MonekinSnackbar.warning(SnackbarParams(strings.too_large));
    }
  }

  Future<void> _clear() async {
    final confirmed = await confirmDialog(
      context,
      dialogTitle: t.ferux_diagnostics.clear_title,
      contentParagraphs: [Text(t.ferux_diagnostics.clear_description)],
      showCancelButton: true,
      confirmationText: t.ui_actions.delete,
    );
    if (confirmed == true && mounted) {
      await _perform(NotificationDiagnostics.clear);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = Translations.of(context).ferux_diagnostics;
    final data = _data;

    return PageFramework(
      title: strings.title,
      appBarActions: [
        if (data != null && data.samples.isNotEmpty)
          IconButton(
            tooltip: strings.clear_title,
            onPressed: _saving ? null : _clear,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
      ],
      body: _failed
          ? Center(
              child: TextButton.icon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
                label: Text(t.ui_actions.retry),
              ),
            )
          : data == null
          ? const Center(child: CircularProgressIndicator())
          : _body(context, data),
    );
  }

  Widget _body(BuildContext context, DiagnosticsSnapshot data) {
    final strings = Translations.of(context).ferux_diagnostics;
    final text = Translations.of(context).ferux_text;
    final ready = data.access && data.selected.isNotEmpty;

    return ListTileTheme(
      data: getSettingListTileStyle(context),
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 16).withSafeBottom(context),
          children: [
            createListSeparator(context, text.section),
            SwitchListTile(
              secondary: const Icon(Icons.content_paste_search_rounded),
              title: Text(text.clipboard),
              subtitle: Text(text.clipboard_details),
              value: data.clipboardEnabled,
              onChanged: _saving
                  ? null
                  : (value) =>
                        _perform(() => TextImport.setClipboardEnabled(value)),
            ),
            ListTile(
              leading: const Icon(Icons.content_paste_rounded),
              title: Text(text.paste),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => pastePurchase(context),
            ),
            ListTile(
              leading: const Icon(Icons.rule_rounded),
              title: Text(text.filters_title),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => RouteUtils.pushRoute(const TextImportFiltersPage()),
            ),
            const Divider(),
            createListSeparator(context, text.notifications),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Text(strings.intro),
            ),
            ListTile(
              leading: const Icon(Icons.apps_rounded),
              title: Text(strings.apps),
              subtitle: Text(
                data.selected.isEmpty
                    ? strings.choose
                    : data.selected.join(', '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _saving ? null : () => _perform(_pickSources),
            ),
            ListTile(
              leading: Icon(
                data.access ? Icons.verified_user_outlined : Icons.lock_outline,
              ),
              title: Text(strings.access),
              subtitle: Text(data.access ? strings.granted : strings.grant),
              trailing: const Icon(Icons.open_in_new),
              onTap: _saving
                  ? null
                  : () => _perform(NotificationDiagnostics.openSettings),
            ),
            SwitchListTile(
              key: const ValueKey('notification-capture'),
              secondary: const Icon(Icons.inbox_outlined),
              title: Text(strings.capture),
              subtitle: Text(strings.retention),
              value: data.enabled && ready,
              onChanged: ready && !_saving
                  ? (value) => _perform(
                      () => NotificationDiagnostics.setEnabled(value),
                    )
                  : null,
            ),
            const Divider(),
            createListSeparator(context, strings.received),
            if (data.samples.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  data.enabled && ready ? strings.waiting : strings.setup,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : () => _perform(_copyAll),
                  icon: const Icon(Icons.copy_all_rounded),
                  label: Text(strings.copy_all),
                ),
              ),
            ..._samples(context, data.samples),
          ],
        ),
      ),
    );
  }

  Iterable<Widget> _samples(
    BuildContext context,
    List<NotificationSample> samples,
  ) sync* {
    final strings = Translations.of(context).ferux_diagnostics;
    final byId = {for (final sample in samples) sample.id: sample};
    final pairs = <String, NotificationSample>{};
    for (final sample in samples) {
      final other = byId[sample.pairedWith];
      if (sample.hasOriginal && other != null && other.hasOriginal) {
        pairs[sample.id] = other;
      }
    }
    final grouped = pairs.values.map((sample) => sample.id).toSet();

    for (final sample in samples) {
      if (grouped.contains(sample.id)) continue;

      final other = pairs[sample.id];
      if (other == null) {
        yield _sampleTile(context, sample);
        continue;
      }

      yield ExpansionTile(
        key: ValueKey(sample.id),
        leading: const Icon(Icons.swap_horiz_rounded),
        title: Text(strings.internal_transfer),
        subtitle: Text(strings.paired),
        children: [_sampleTile(context, sample), _sampleTile(context, other)],
      );
    }
  }

  Widget _sampleTile(BuildContext context, NotificationSample sample) {
    return ListTile(
      title: Text(sample.kind?.label(context) ?? sample.package),
      subtitle: Text(
        sample.fields['android.bigText'] ??
            sample.fields['android.text'] ??
            sample.fields.values.first,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(TimeOfDay.fromDateTime(sample.time).format(context)),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => NotificationSampleDialog(sample: sample),
      ),
    );
  }
}
