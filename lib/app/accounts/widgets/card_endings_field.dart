import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

typedef CardEndingsDraft = ({String primary, List<String> aliases});

class CardEndingsField extends StatefulWidget {
  const CardEndingsField({
    required this.initial,
    required this.onChanged,
    super.key,
  });

  final CardEndingsDraft initial;
  final ValueChanged<CardEndingsDraft> onChanged;

  @override
  State<CardEndingsField> createState() => _CardEndingsFieldState();
}

class _CardEndingsFieldState extends State<CardEndingsField> {
  static final _nonDigit = RegExp(r'[^0-9]');
  static final _inputFormatter = TextInputFormatter.withFunction((
    previous,
    next,
  ) {
    if (next.text.length > 4 || _nonDigit.hasMatch(next.text)) return previous;

    return next;
  });

  late String _primary = widget.initial.primary;
  late final _aliases = {
    for (final ending in widget.initial.aliases) Object(): ending,
  };

  void _reportChange() {
    widget.onChanged((primary: _primary, aliases: _aliases.values.toList()));
  }

  String? _validate(String? value, Object? alias) {
    if (value == null || value.isEmpty) return null;

    final strings = Translations.of(context).ferux_accounts;
    if (value.length != 4 || _nonDigit.hasMatch(value)) {
      return strings.invalid_last_four;
    }

    if (alias == null) return null;
    final earlierAliases = _aliases.entries.takeWhile(
      (entry) => entry.key != alias,
    );
    if (value == _primary ||
        earlierAliases.any((entry) => entry.value == value)) {
      return strings.duplicate_card_ending;
    }

    return null;
  }

  Widget _buildField({Object? alias}) {
    final strings = Translations.of(context).ferux_accounts;

    return TextFormField(
      key: alias == null ? null : ObjectKey(alias),
      initialValue: alias == null ? _primary : _aliases[alias],
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.next,
      inputFormatters: [_inputFormatter],
      autofillHints: null,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: alias == null
            ? strings.primary_card_ending
            : strings.additional_card_ending,
        hintText: Account.cardEndingPlaceholder,
        helperText: alias == null ? strings.last_four_optional : null,
        errorMaxLines: 2,
        suffixIcon: alias == null
            ? null
            : IconButton(
                tooltip: strings.remove_card_ending,
                icon: const Icon(Icons.close),
                onPressed: () {
                  setState(() => _aliases.remove(alias));
                  _reportChange();
                },
              ),
      ),
      validator: (value) => _validate(value, alias),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      onChanged: (value) {
        if (alias == null) {
          _primary = value;
        } else {
          _aliases[alias] = value;
        }
        _reportChange();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Translations.of(context).ferux_accounts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        _buildField(),
        for (final alias in _aliases.keys) _buildField(alias: alias),
        TextButton.icon(
          icon: const Icon(Icons.add),
          label: Text(strings.add_card_ending),
          onPressed: () {
            setState(() => _aliases[Object()] = '');
            _reportChange();
          },
        ),
      ],
    );
  }
}
