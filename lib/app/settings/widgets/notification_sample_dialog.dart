import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/presentation/helpers/import_amount.dart';
import 'package:monekin/core/services/notifications/notification_diagnostics.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

extension PaymentKindLabel on PaymentKind {
  String label(BuildContext context) {
    final strings = Translations.of(context).ferux_diagnostics;
    return switch (this) {
      PaymentKind.purchase => strings.purchase,
      PaymentKind.textPurchase => Translations.of(context).ferux_text.purchase,
      PaymentKind.debit => strings.debit,
      PaymentKind.savingsOut => strings.savings_out,
      PaymentKind.cardIn => strings.card_in,
    };
  }
}

class NotificationSampleDialog extends StatefulWidget {
  const NotificationSampleDialog({required this.sample, super.key});

  final NotificationSample sample;

  @override
  State<NotificationSampleDialog> createState() =>
      _NotificationSampleDialogState();
}

class _NotificationSampleDialogState extends State<NotificationSampleDialog> {
  late final AppLifecycleListener _lifecycle;
  NotificationOriginal? _original;
  bool _unavailable = false;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _hideOriginal);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _hideOriginal() => setState(() => _original = null);

  Future<void> _reveal() async {
    try {
      final original = await NotificationDiagnostics.original(widget.sample.id);
      if (!mounted ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }

      setState(() {
        _original = original;
        _unavailable = original == null;
      });
    } on Exception {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  Future<void> _copy() async {
    try {
      await NotificationDiagnostics.copy(widget.sample.id);
      if (mounted) setState(() => _copied = true);
    } on Exception {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final strings = t.ferux_diagnostics;
    final sample = widget.sample;
    final theme = Theme.of(context);
    final fields = _original?.fields ?? sample.fields;

    return AlertDialog(
      scrollable: true,
      title: Text(_original == null ? strings.masked : strings.original),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(sample.package, style: theme.textTheme.titleSmall),
          if (sample.kind case final kind?) ...[
            const SizedBox(height: 8),
            Text(kind.label(context), style: theme.textTheme.titleMedium),
            if (_original?.amountMinor case final minor?)
              Text(
                formatImportAmount(
                  Localizations.localeOf(context),
                  minor,
                  _original!.currency,
                ),
                style: theme.textTheme.headlineSmall,
              ),
            if (_original?.merchant case final merchant?) Text(merchant),
            if (_original?.cardLastFour case final ending?)
              Text(strings.card_ending(digits: ending)),
            if (_original?.savingsName case final name?)
              Text(strings.savings_name(name: name)),
            if (_original == null && sample.hasOriginal)
              Text(strings.reveal_amount, style: theme.textTheme.bodySmall),
          ],
          for (final field in fields.entries) ...[
            const SizedBox(height: 12),
            Text(
              field.key,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            Text(field.value),
          ],
          const SizedBox(height: 16),
          Text(
            _unavailable
                ? strings.unavailable
                : _original == null
                ? strings.review
                : strings.local_only,
            style: theme.textTheme.bodySmall,
          ),
          if (sample.hasOriginal)
            TextButton.icon(
              onPressed: _original == null ? _reveal : _hideOriginal,
              icon: Icon(
                _original == null
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              label: Text(_original == null ? strings.reveal : strings.hide),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.ui_actions.close),
        ),
        if (_original == null)
          FilledButton.icon(
            onPressed: _copy,
            icon: Icon(_copied ? Icons.check : Icons.copy_rounded),
            label: Text(_copied ? strings.copied : strings.copy),
          ),
      ],
    );
  }
}
