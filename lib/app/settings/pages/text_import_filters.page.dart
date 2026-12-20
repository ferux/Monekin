import 'dart:async';

import 'package:flutter/services.dart'
    show PlatformException, SmartDashesType, SmartQuotesType;
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/core/presentation/helpers/import_amount.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/confirm_dialog.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

const _maxRules = 20;

/// Keep the sample and its named groups in the same order in every language.
({String expression, String text}) filterExample(Translations t) {
  final strings = t.ferux_text;
  final template = strings.example_message(
    amount: '@amount@',
    currency: '@currency@',
    card: '@card@',
    merchant: '@merchant@',
  );
  final pattern = RegExp.escape(template)
      .replaceFirst('@amount@', r'(?<amount>\d+(?:[.,]\d{2})?)')
      .replaceFirst('@currency@', r'(?<currency>[A-Z]{3})')
      .replaceFirst('@card@', r'(?<card>\d{4})')
      .replaceFirst('@merchant@', r'(?<merchant>.+)');
  return (
    expression: '^$pattern\$',
    text: strings.example_message(
      amount: '12.34',
      currency: 'EUR',
      card: '0042',
      merchant: strings.example_merchant,
    ),
  );
}

class TextImportFiltersPage extends StatefulWidget {
  const TextImportFiltersPage({super.key});

  @override
  State<TextImportFiltersPage> createState() => _TextImportFiltersPageState();
}

class _TextImportFiltersPageState extends State<TextImportFiltersPage> {
  List<TextImportRule>? _rules;
  bool _loadFailed = false;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRules());
  }

  Future<void> _loadRules() async {
    setState(() => _loadFailed = false);
    try {
      final rules = await TextImport.rules();
      if (mounted) setState(() => _rules = rules);
    } on Exception {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  Future<void> _saveRules(List<TextImportRule> rules) async {
    await TextImport.setRules(rules);
    if (mounted) setState(() => _rules = rules);
  }

  Future<void> _toggleRule(int index, bool enabled) async {
    if (_updating) return;
    setState(() => _updating = true);

    final rules = [..._rules!];
    final rule = rules[index];
    rules[index] = (
      name: rule.name,
      expression: rule.expression,
      enabled: enabled,
    );
    try {
      await _saveRules(rules);
    } on Exception {
      if (mounted) {
        MonekinSnackbar.error(
          SnackbarParams(Translations.of(context).ferux_text.filter_error),
        );
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _editRule([int? index]) async {
    final rules = _rules!;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RuleEditor(
        rule: index == null ? null : rules[index],
        onSave: (rule) {
          final updated = [...rules];
          if (index == null && rule != null) {
            updated.add(rule);
          } else if (index != null && rule != null) {
            updated[index] = rule;
          } else if (index != null) {
            updated.removeAt(index);
          }
          return _saveRules(updated);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Translations.of(context).ferux_text;
    final rules = _rules;

    return PageFramework(
      title: strings.filters_title,
      appBarActions: [
        IconButton(
          tooltip: strings.add_filter,
          icon: const Icon(Icons.add),
          onPressed: rules != null && rules.length < _maxRules && !_updating
              ? _editRule
              : null,
        ),
      ],
      body: _buildBody(context, rules),
    );
  }

  Widget _buildBody(BuildContext context, List<TextImportRule>? rules) {
    final t = Translations.of(context);
    final strings = t.ferux_text;

    if (_loadFailed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(strings.filter_load_error),
            TextButton(onPressed: _loadRules, child: Text(t.ui_actions.retry)),
          ],
        ),
      );
    }
    if (rules == null) return const Center(child: CircularProgressIndicator());

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(strings.filters_intro),
        if (rules.isEmpty) ...[
          const SizedBox(height: 12),
          Text(strings.filters_empty),
        ],
        if (rules.length >= _maxRules) ...[
          const SizedBox(height: 12),
          Text(strings.filters_limit),
        ],
        const SizedBox(height: 12),
        for (final (index, rule) in rules.indexed)
          ListTile(
            title: Text(rule.name),
            subtitle: Text(
              rule.expression,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            onTap: _updating ? null : () => _editRule(index),
            trailing: Tooltip(
              message: '${rule.name} · ${strings.filter_enabled}',
              child: Switch(
                value: rule.enabled,
                onChanged: _updating
                    ? null
                    : (enabled) => _toggleRule(index, enabled),
              ),
            ),
          ),
      ],
    );
  }
}

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({required this.rule, required this.onSave});

  final TextImportRule? rule;
  final Future<void> Function(TextImportRule?) onSave;

  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  late final _name = TextEditingController(text: widget.rule?.name);
  late final _expression = TextEditingController(text: widget.rule?.expression);
  final _sample = TextEditingController();

  String? _nameError;
  String? _expressionError;
  String? _sampleError;
  String? _error;
  ParsedPurchase? _preview;
  bool _tested = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _expression.dispose();
    _sample.dispose();
    super.dispose();
  }

  void _resetPreview() {
    _preview = null;
    _tested = false;
    _error = null;
  }

  void _insertExample() {
    final example = filterExample(Translations.of(context));
    _expression.text = example.expression;
    if (_sample.text.isEmpty) _sample.text = example.text;
    setState(() {
      _expressionError = null;
      _sampleError = null;
      _resetPreview();
    });
  }

  bool _validate({required bool testing}) {
    final strings = Translations.of(context).ferux_text;
    final name = _name.text.trim();
    final length = _expression.text.length;
    setState(() {
      if (!testing) {
        _nameError = switch (name.length) {
          0 => strings.name_required,
          > 64 => strings.name_too_long,
          _ => null,
        };
      }
      _expressionError = switch (length) {
        0 => strings.expression_required,
        > 512 => strings.expression_too_long,
        _ => null,
      };
      if (testing) {
        _sampleError = switch (_sample.text.length) {
          0 => strings.test_text_required,
          > 2048 => strings.test_text_too_long,
          _ => null,
        };
      }
    });
    return _expressionError == null &&
        (testing ? _sampleError == null : _nameError == null);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    final strings = Translations.of(context).ferux_text;

    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _resetPreview();
    });
    try {
      await action();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        if (error.code == 'invalid_rule') {
          _expressionError = strings.invalid_expression;
        } else {
          _error = strings.filter_error;
        }
      });
    } on Exception {
      if (mounted) setState(() => _error = strings.filter_error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    if (!_validate(testing: true)) return;

    await _run(() async {
      final preview = await TextImport.test(_expression.text, _sample.text);
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _tested = true;
      });
    });
  }

  Future<void> _save() async {
    if (!_validate(testing: false)) return;

    final rule = (
      name: _name.text.trim(),
      expression: _expression.text,
      enabled: widget.rule?.enabled ?? true,
    );
    await _finish(rule);
  }

  Future<void> _delete() async {
    final t = Translations.of(context);
    final confirmed = await confirmDialog(
      context,
      dialogTitle: t.ferux_text.delete_filter,
      contentParagraphs: [
        Text(t.ferux_text.delete_filter_description(name: widget.rule!.name)),
      ],
      showCancelButton: true,
      confirmationText: t.ui_actions.delete,
    );
    if (confirmed == true && mounted) await _finish(null);
  }

  Future<void> _finish(TextImportRule? rule) => _run(() async {
    await widget.onSave(rule);
    if (mounted) Navigator.of(context).pop();
  });

  Widget _buildPreview(BuildContext context) {
    final t = Translations.of(context);
    final preview = _preview;
    if (preview == null) return Text(t.ferux_text.no_match);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          formatImportAmount(
            Localizations.localeOf(context),
            preview.amountMinor,
            preview.currency,
          ),
        ),
        if (preview.cardLastFour case final card?)
          Text(t.ferux_diagnostics.card_ending(digits: card)),
        if (preview.merchant case final merchant?) Text(merchant),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final strings = t.ferux_text;

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          widget.rule == null ? strings.add_filter : strings.edit_filter,
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              TextField(
                controller: _name,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: strings.filter_name,
                  errorText: _nameError,
                ),
                onChanged: (_) => setState(() => _nameError = null),
              ),
              TextField(
                controller: _expression,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: strings.expression,
                  errorText: _expressionError,
                  errorMaxLines: 3,
                ),
                style: const TextStyle(fontFamily: 'monospace'),
                textDirection: TextDirection.ltr,
                minLines: 2,
                maxLines: 4,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                onChanged: (_) => setState(() {
                  _expressionError = null;
                  _resetPreview();
                }),
              ),
              Text(
                strings.expression_help,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              TextButton(
                onPressed: _busy ? null : _insertExample,
                child: Text(strings.use_example),
              ),
              TextField(
                controller: _sample,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: strings.test_text,
                  errorText: _sampleError,
                ),
                minLines: 2,
                maxLines: 4,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                onChanged: (_) => setState(() {
                  _sampleError = null;
                  _resetPreview();
                }),
              ),
              OutlinedButton(
                onPressed: _busy ? null : _test,
                child: Text(strings.test_filter),
              ),
              if (_tested)
                Semantics(liveRegion: true, child: _buildPreview(context)),
              if (_error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          if (widget.rule != null)
            TextButton(
              onPressed: _busy ? null : _delete,
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              child: Text(t.ui_actions.delete),
            ),
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(t.ui_actions.cancel),
          ),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(t.ui_actions.save),
          ),
        ],
      ),
    );
  }
}
