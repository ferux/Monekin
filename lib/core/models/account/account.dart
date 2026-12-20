import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/extensions/color.extensions.dart';
import 'package:monekin/core/models/supported-icon/icon_displayer.dart';
import 'package:monekin/core/models/supported-icon/supported_icon.dart';
import 'package:monekin/core/presentation/theme.dart';
import 'package:monekin/core/services/supported_icon/supported_icon_service.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

/// An enum representing the type of an account.
enum AccountType {
  // * Do not modify the names of the elements of this enum. These are used in the DB //
  // * Renaming a value requires a DB migration (see assets/sql/migrations).           //

  /// A cash/money account. Holds cash only. The default type.
  money,

  /// An investment account (broker, crypto exchange, portfolio) that holds cash
  /// plus financial holdings (securities).
  investment;

  IconData get icon => switch (this) {
    AccountType.money => Icons.wallet,
    AccountType.investment => Icons.trending_up_rounded,
  };

  String title(BuildContext context) {
    final t = Translations.of(context);

    return switch (this) {
      AccountType.money => t.account.types.money,
      AccountType.investment => t.account.types.investment,
    };
  }

  String description(BuildContext context) {
    final t = Translations.of(context);

    return switch (this) {
      AccountType.money => t.account.types.money_descr,
      AccountType.investment => t.account.types.investment_descr,
    };
  }
}

enum AccountFormType {
  money(AccountType.money),
  card(AccountType.money),
  investment(AccountType.investment);

  const AccountFormType(this.accountType);

  final AccountType accountType;

  IconData get icon => this == card ? Icons.credit_card : accountType.icon;

  String title(BuildContext context) => this == card
      ? Translations.of(context).ferux_accounts.card
      : accountType.title(context);

  String description(BuildContext context) => this == card
      ? Translations.of(context).ferux_accounts.card_description
      : accountType.description(context);
}

/// How an investment account keeps track of its holdings. Only meaningful for
/// [AccountType.investment] accounts.
enum AccountTrackingMode {
  // * Do not modify the names of the elements of this enum. These are used in the DB //
  // * Renaming a value requires a DB migration (see assets/sql/migrations).           //

  /// Positions are derived from buy/sell trades (type 'N' transactions), using a
  /// weighted-average cost basis.
  transactions,

  /// Positions are entered directly as manual snapshots (quantity + avg cost) at
  /// given dates. No buy/sell trades are recorded.
  holdings;

  IconData get icon => switch (this) {
    AccountTrackingMode.transactions => Icons.receipt_long_rounded,
    AccountTrackingMode.holdings => Icons.pie_chart_rounded,
  };

  String title(BuildContext context) {
    final t = Translations.of(context);

    return switch (this) {
      AccountTrackingMode.transactions => t.account.tracking_modes.transactions,
      AccountTrackingMode.holdings => t.account.tracking_modes.holdings,
    };
  }

  String description(BuildContext context) {
    final t = Translations.of(context);

    return switch (this) {
      AccountTrackingMode.transactions =>
        t.account.tracking_modes.transactions_descr,
      AccountTrackingMode.holdings => t.account.tracking_modes.holdings_descr,
    };
  }
}

String buildGroupedAccountName(String shortName, String? groupName) {
  return groupName == null || groupName.isEmpty
      ? shortName
      : '$groupName.$shortName';
}

extension AccountNames on AccountInDB {
  String get shortName {
    final group = groupName;
    if (group == null || group.isEmpty) return name;

    final prefix = '$group.';
    return name.startsWith(prefix) && name.length > prefix.length
        ? name.substring(prefix.length)
        : name;
  }

  String get fullName => buildGroupedAccountName(shortName, groupName);

  bool conflictsWithName(AccountInDB candidate) {
    if (id == candidate.id) return false;

    final sameGroup = (groupName ?? '') == (candidate.groupName ?? '');
    return name.toLowerCase() == candidate.name.toLowerCase() ||
        (sameGroup &&
            shortName.toLowerCase() == candidate.shortName.toLowerCase());
  }
}

class AccountNameConflict implements Exception {
  const AccountNameConflict();
}

class Account extends AccountInDB {
  static const cardEndingPlaceholder = '••••';

  Account({
    required super.id,
    required super.name,
    required super.iniValue,
    required super.date,
    required super.type,
    required super.displayOrder,
    required super.iconId,
    required this.currency,
    this.isCard = false,
    this.cardLastFour,
    this.cardAliases = const [],
    this.includeInAvailable = true,
    super.isSaving = false,
    super.trackingMode = AccountTrackingMode.transactions,
    super.closingDate,
    super.description,
    super.groupName,
    super.iban,
    super.swift,
    super.color,
  }) : super(currencyId: currency.code);

  /// Currency of all the transactions of this account. When you change this currency all transactions in this account
  /// will have the new currency but their amount/value will remain the same.
  CurrencyInDB currency;

  final bool isCard;
  final String? cardLastFour;
  final List<String> cardAliases;
  final bool includeInAvailable;

  bool matchesCardEnding(String ending) =>
      formType == AccountFormType.card &&
      (cardLastFour == ending || cardAliases.contains(ending));

  AccountFormType get formType => switch (type) {
    AccountType.investment => AccountFormType.investment,
    AccountType.money => isCard ? AccountFormType.card : AccountFormType.money,
  };

  String label({bool showGroup = true}) => [
    if (showGroup && groupName?.isNotEmpty == true) groupName!,
    shortName,
    if (formType == AccountFormType.card) cardLastFour ?? cardEndingPlaceholder,
  ].join(' · ');

  bool matchesSearch(String query) {
    final search = query.trim().toLowerCase();
    return label().toLowerCase().contains(search) ||
        cardAliases.any((alias) => alias.contains(search)) ||
        fullName.toLowerCase().contains(search);
  }

  SupportedIcon get icon => SupportedIconService.instance.getIconByID(iconId);

  bool get isClosed => closingDate != null;

  Color getComputedColor(BuildContext context) {
    return color != null
        ? ColorHex.get(color!)
        : Theme.of(context).brightness == Brightness.dark
        ? Theme.of(context).colorScheme.primaryContainer
        : Theme.of(context).colorScheme.primary;
  }

  IconDisplayer displayIcon(
    BuildContext context, {
    double size = 24,
    double? padding,
    double outlineWidth = 4,
    bool isOutline = false,
    void Function()? onTap,
  }) {
    final isDark = isAppInDarkBrightness(context);
    final accountColor = getComputedColor(context);
    final palette = Theme.of(context).colorScheme;

    return IconDisplayer(
      supportedIcon: icon,
      mainColor: includeInAvailable
          ? accountColor.lighten(isDark ? IconDisplayer.darkLightenFactor : 0)
          : palette.onSurfaceVariant,
      secondaryColor: includeInAvailable
          ? accountColor.lighten(isDark ? 0 : IconDisplayer.darkLightenFactor)
          : palette.surfaceContainerHigh,
      displayMode: IconDisplayMode.polygon,
      size: size,
      borderRadius: 20,
      outlineWidth: outlineWidth,
      isOutline: isOutline,
      padding: padding,
      onTap: onTap,
    );
  }

  static Account fromDB(
    AccountInDB account,
    CurrencyInDB currency, {
    bool isCard = false,
    String? cardLastFour,
    List<String> cardAliases = const [],
    bool includeInAvailable = true,
  }) => Account(
    id: account.id,
    currency: currency,
    iniValue: account.iniValue,
    date: account.date,
    displayOrder: account.displayOrder,
    description: account.description,
    groupName: account.groupName,
    iban: account.iban,
    swift: account.swift,
    name: account.name,
    iconId: account.iconId,
    closingDate: account.closingDate,
    type: account.type,
    isSaving: account.isSaving,
    trackingMode: account.trackingMode,
    color: account.color,
    isCard: isCard,
    cardLastFour: cardLastFour,
    cardAliases: cardAliases,
    includeInAvailable: includeInAvailable,
  );
}
