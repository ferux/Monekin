import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/services/csv_import/csv_transaction_parser.dart';
import 'package:monekin/core/services/supported_icon/supported_icon_service.dart';
import 'package:monekin/core/utils/uuid.dart';

typedef CsvAccountReference = ({String name, String? groupName});

/// A mapping must work for every row using that account, in either direction.
class _AccountRequirements {
  _AccountRequirements(DateTime date) : firstDate = date, lastDate = date;

  DateTime firstDate;
  DateTime lastDate;
  final _currencies = <String?>{};

  void include(DateTime date, String? currency) {
    if (date.isBefore(firstDate)) firstDate = date;
    if (date.isAfter(lastDate)) lastDate = date;
    _currencies.add(currency?.toUpperCase());
  }

  bool accepts(AccountInDB candidate, {String? fallbackCurrency}) {
    if (candidate.date.isAfter(firstDate)) return false;
    final closing = candidate.closingDate;
    if (closing != null && closing.isBefore(lastDate)) return false;

    final code = candidate.currencyId.toUpperCase();
    for (final currency in _currencies) {
      final requiredCode = currency ?? fallbackCurrency?.toUpperCase();
      if (requiredCode != null && requiredCode != code) return false;
    }
    return true;
  }
}

class CsvMissingTransferCredit implements Exception {
  const CsvMissingTransferCredit();
}

class CsvAccountMappingRequired implements Exception {
  const CsvAccountMappingRequired();
}

/// What to use when a CSV row does not say it (or says something unknown)
class CsvImportDefaults {
  const CsvImportDefaults({
    required this.category,
    this.account,
    this.tags = const [],
  });

  /// Category for the incomes/expenses whose category is missing or unknown
  final Category category;

  /// When set, it replaces the accounts that don't exist yet instead of
  /// creating new ones with the name found in the file
  final Account? account;

  final List<Tag> tags;
}

/// What an import is going to do, without writing anything
class CsvImportPreview {
  const CsvImportPreview({
    required this.total,
    required this.sample,
    required this.newAccountNames,
    required this.discardedTransfers,
    required this.missingTransferCredits,
    required this.accountChoices,
    required this.transferAccounts,
    required this.requiresAccountMapping,
    required this.paymentChoices,
  });

  /// Number of transactions that will be inserted
  final int total;

  bool get canImport =>
      total > 0 && !requiresAccountMapping && missingTransferCredits == 0;

  /// The first transactions, ready to be displayed like the ones of the app
  final List<MoneyTransaction> sample;

  final List<String> newAccountNames;

  /// Transfers whose origin and destination end up in the same account
  final int discardedTransfers;
  final int missingTransferCredits;

  final Map<CsvAccountReference, List<AccountInDB>> accountChoices;
  final Set<CsvAccountReference> transferAccounts;
  final bool requiresAccountMapping;
  final Map<CsvAccountReference, List<AccountInDB>> paymentChoices;
}

class _ImportPlan {
  _ImportPlan({
    required this.transactions,
    required this.tagLinks,
    required this.newAccounts,
    required this.discardedTransfers,
    required this.missingTransferCredits,
    required this.accountsById,
    required this.categoriesById,
    required this.tagsById,
    required this.accountChoices,
    required this.transferAccounts,
    required this.requiresAccountMapping,
    required this.paymentChoices,
  });

  final List<TransactionInDB> transactions;

  /// IDs of the tags of each transaction (by the ID of the transaction)
  final Map<String, List<String>> tagLinks;

  final List<AccountInDB> newAccounts;
  final int discardedTransfers;
  final int missingTransferCredits;

  final Map<String, AccountInDB> accountsById;
  final Map<String, Category> categoriesById;
  final Map<String, Tag> tagsById;
  final Map<CsvAccountReference, List<AccountInDB>> accountChoices;
  final Set<CsvAccountReference> transferAccounts;
  final bool requiresAccountMapping;
  final Map<CsvAccountReference, List<AccountInDB>> paymentChoices;
}

/// Writes the transactions read from a CSV in the database
class CsvImportService {
  CsvImportService._(this.db)
    : _categories = CategoryService.instance,
      _tags = TagService.instance,
      _getPreferredCurrencyCode = _preferredCurrencyCode;

  static final CsvImportService instance = CsvImportService._(AppDB.instance);

  @visibleForTesting
  CsvImportService.forTesting(
    this.db, {
    required CategoryService categories,
    required TagService tags,
    required Future<String> Function() preferredCurrencyCode,
  }) : _categories = categories,
       _tags = tags,
       _getPreferredCurrencyCode = preferredCurrencyCode;

  final AppDB db;
  final CategoryService _categories;
  final TagService _tags;
  final Future<String> Function() _getPreferredCurrencyCode;

  static Future<String> _preferredCurrencyCode() async =>
      (await CurrencyService.instance.ensureAndGetPreferredCurrency().first)
          .code;

  static const _unknownAccountName = 'Account imported';

  CsvAccountReference _sourceAccount(ParsedCsvTransaction transaction) => (
    name: transaction.accountName ?? _unknownAccountName,
    groupName: transaction.accountGroupName,
  );

  CsvAccountReference _destinationAccount(ParsedCsvTransaction transaction) => (
    name: transaction.receivingAccountName!,
    groupName: transaction.receivingAccountGroupName,
  );

  CsvAccountReference _accountKey(CsvAccountReference reference) => (
    name: reference.name.toLowerCase(),
    groupName: reference.groupName ?? '',
  );

  /// Matches the [transactions] with the accounts, categories and tags of the
  /// database, deciding which accounts have to be created. It does not write
  /// anything. Everything is loaded once, so it scales to very large files.
  Future<_ImportPlan> _plan(
    List<ParsedCsvTransaction> transactions,
    CsvImportDefaults defaults,
    Map<CsvAccountReference, String> accountMappings,
    Map<CsvAccountReference, String> paymentMappings,
    String preferredCurrencyCode,
  ) async {
    final accounts = await db.select(db.accounts).get();
    final accountsById = {for (final account in accounts) account.id: account};
    final accountsByName = <String, List<AccountInDB>>{};
    final occupiedNames = <String, List<AccountInDB>>{};

    for (final account in accounts) {
      for (final name in {
        account.name,
        account.fullName,
        account.shortName,
      }.map((name) => name.toLowerCase()).toSet()) {
        accountsByName.putIfAbsent(name, () => []).add(account);
      }
      occupiedNames
          .putIfAbsent(account.name.toLowerCase(), () => [])
          .add(account);
    }

    // Keep creation dates consistent across case variants of the same name.
    final firstDates = <CsvAccountReference, DateTime>{};
    final currenciesByAccount = <CsvAccountReference, String>{};
    final currencyCodes = {
      for (final currency in await db.select(db.currencies).get())
        currency.code.toUpperCase(): currency.code,
    };

    final payments = <CsvAccountReference, _AccountRequirements>{};
    final transfers = <CsvAccountReference, _AccountRequirements>{};

    void recordAccount(
      CsvAccountReference reference,
      DateTime date,
      String? currency, {
      required bool transfer,
    }) {
      final requirements = transfer ? transfers : payments;
      requirements
          .putIfAbsent(reference, () => _AccountRequirements(date))
          .include(date, currency);

      final key = _accountKey(reference);
      final previous = firstDates[key];
      if (previous == null || date.isBefore(previous)) firstDates[key] = date;

      final code = currencyCodes[currency?.toUpperCase()];
      if (code != null) currenciesByAccount.putIfAbsent(key, () => code);
    }

    for (final tr in transactions) {
      recordAccount(
        _sourceAccount(tr),
        tr.date,
        tr.accountCurrency,
        transfer: tr.type.isTransfer,
      );
      if (tr.type.isTransfer) {
        recordAccount(
          _destinationAccount(tr),
          tr.date,
          tr.receivingAccountCurrency,
          transfer: true,
        );
      }
    }

    final newAccounts = <CsvAccountReference, AccountInDB>{};
    final resolved = <CsvAccountReference, AccountInDB?>{};
    final accountChoices = <CsvAccountReference, List<AccountInDB>>{};

    AccountInDB? requireChoice(
      CsvAccountReference reference,
      List<AccountInDB> candidates,
    ) {
      final requirements = transfers[reference];
      if (requirements != null) {
        final compatible = candidates.where(requirements.accepts).toList();
        candidates = compatible.isEmpty
            ? accounts.where(requirements.accepts).toList()
            : compatible;
      }
      accountChoices[reference] = candidates;
      final selected = accountMappings[reference];
      return candidates.where((account) => account.id == selected).firstOrNull;
    }

    AccountInDB? resolveAccount(CsvAccountReference reference) {
      final name = reference.name;
      final groupName = reference.groupName;
      final matches = accountsByName[name.toLowerCase()] ?? const [];
      final candidates = groupName == null
          ? matches
          : matches
                .where((account) => (account.groupName ?? '') == groupName)
                .toList();
      final hasExactFullName = candidates.any(
        (account) =>
            account.groupName?.isNotEmpty == true && account.fullName == name,
      );
      final exact = groupName != null || hasExactFullName
          ? candidates
                .where(
                  (account) => account.name == name || account.fullName == name,
                )
                .toList()
          : const <AccountInDB>[];

      final matching = exact.isEmpty ? candidates : exact;
      final requirements = transfers[reference];
      bool accepts(AccountInDB account) =>
          requirements?.accepts(account) ?? true;

      if (matching.isNotEmpty) {
        if (matching.length == 1 &&
            !accountMappings.containsKey(reference) &&
            accepts(matching.single)) {
          return matching.single;
        }
        return requireChoice(reference, matching);
      }

      if (defaults.account case final fallback?) {
        final current = accountsById[fallback.id] ?? fallback;
        if (!accepts(current) || accountMappings.containsKey(reference)) {
          return requireChoice(reference, const []);
        }
        return current;
      }

      final key = _accountKey(reference);
      final alreadyPlanned = newAccounts[key];
      if (alreadyPlanned != null) {
        if (!accepts(alreadyPlanned)) {
          return requireChoice(reference, const []);
        }
        return alreadyPlanned;
      }

      final storedName =
          groupName == null ||
              groupName.isEmpty ||
              name.startsWith('$groupName.')
          ? name
          : buildGroupedAccountName(name, groupName);
      final conflicts = occupiedNames[storedName.toLowerCase()] ?? const [];
      if (conflicts.isNotEmpty || accountMappings.containsKey(reference)) {
        return requireChoice(
          reference,
          conflicts
              .where((account) => accountsById.containsKey(account.id))
              .toList(),
        );
      }

      final created = AccountInDB(
        id: generateUUID(),
        name: storedName,
        groupName: groupName == '' ? null : groupName,
        iniValue: 0,
        displayOrder: 10,
        date: firstDates[key]!,
        type: AccountType.money,
        isSaving: false,
        trackingMode: AccountTrackingMode.transactions,
        iconId: SupportedIconService.instance.defaultSupportedIcon.id,
        currencyId: currenciesByAccount[key] ?? preferredCurrencyCode,
      );

      if (!accepts(created)) {
        return requireChoice(reference, const []);
      }

      newAccounts[key] = created;
      occupiedNames[created.name.toLowerCase()] = [created];

      return created;
    }

    // Subcategories take priority over parents with the same name
    final categories = await _categories.getCategories().first;
    final categoriesByName = <String, Category>{
      for (final cat in categories.where((c) => c.isMainCategory))
        cat.name.toLowerCase().trim(): cat,
      for (final cat in categories.where((c) => c.isChildCategory))
        cat.name.toLowerCase().trim(): cat,
    };

    final tags = await _tags.getTags().first;
    final tagsByName = {
      for (final tag in tags) tag.name.toLowerCase().trim(): tag,
    };

    var discardedTransfers = 0;
    var missingTransferCredits = 0;
    final paymentChoices = <CsvAccountReference, List<AccountInDB>>{};
    final paymentAccounts = <CsvAccountReference, AccountInDB?>{};

    AccountInDB? resolvePayments(
      CsvAccountReference reference,
      AccountInDB source,
    ) {
      final requirements = payments[reference]!;
      bool eligible(AccountInDB account) =>
          !account.isSaving &&
          account.closingDate == null &&
          requirements.accepts(account, fallbackCurrency: source.currencyId);

      if (eligible(source) && !paymentMappings.containsKey(reference)) {
        return source;
      }

      final candidates = accounts.where(eligible).toList();
      paymentChoices[reference] = candidates;
      final selected = paymentMappings[reference];
      return candidates.where((account) => account.id == selected).firstOrNull;
    }

    final toInsert = <TransactionInDB>[];
    final tagLinks = <String, List<String>>{};
    final usedCategories = <String, Category>{
      defaults.category.id: defaults.category,
    };

    for (final tr in transactions) {
      final source = _sourceAccount(tr);
      var account = resolved.putIfAbsent(source, () => resolveAccount(source));
      final isTransfer = tr.type.isTransfer;

      // Transfers must keep the original mapping even when payments need
      // another account with a different name.
      if (tr.type.isIncomeOrExpense && account != null) {
        final original = account;
        account = paymentAccounts.putIfAbsent(
          source,
          () => resolvePayments(source, original),
        );
      }

      AccountInDB? receivingAccount;
      double? credit;
      if (isTransfer) {
        final destination = _destinationAccount(tr);
        receivingAccount = resolved.putIfAbsent(
          destination,
          () => resolveAccount(destination),
        );
        if (receivingAccount == null || account == null) continue;

        // Possible if the default account replaces both ends of the transfer
        if (receivingAccount.id == account.id) {
          discardedTransfers++;
          continue;
        }

        credit = tr.valueInDestiny;
        final sameCurrency = receivingAccount.currencyId == account.currencyId;
        if (!sameCurrency && credit == null) {
          missingTransferCredits++;
          continue;
        }
        if (sameCurrency && credit == tr.amount) credit = null;
      }
      if (account == null) continue;

      final found = tr.categoryName == null
          ? null
          : categoriesByName[tr.categoryName!.toLowerCase().trim()];
      final category =
          found != null && found.type.matchWithTransactionType(tr.type)
          ? found
          : defaults.category;

      usedCategories[category.id] = category;

      final id = generateUUID();

      toInsert.add(
        TransactionInDB(
          id: id,
          date: tr.date,
          type: tr.type,
          accountID: account.id,
          value: tr.type == TransactionType.expense ? -tr.amount : tr.amount,
          valueInDestiny: credit,
          receivingAccountID: receivingAccount?.id,
          categoryID: isTransfer ? null : category.id,
          isHidden: false,
          notes: tr.notes,
          title: tr.title,
        ),
      );

      final tagIds = tr.tags
          .map((name) => tagsByName[name.toLowerCase()]?.id)
          .nonNulls
          .toList();

      tagLinks[id] = tagIds.isEmpty
          ? defaults.tags.map((e) => e.id).toList()
          : tagIds;
    }

    return _ImportPlan(
      transactions: toInsert,
      tagLinks: tagLinks,
      newAccounts: newAccounts.values.toList(),
      discardedTransfers: discardedTransfers,
      missingTransferCredits: missingTransferCredits,
      accountsById: {
        ...accountsById,
        for (final account in newAccounts.values) account.id: account,
        if (defaults.account case final fallback?)
          fallback.id: accountsById[fallback.id] ?? fallback,
      },
      categoriesById: usedCategories,
      tagsById: {for (final tag in tags) tag.id: tag},
      accountChoices: accountChoices,
      transferAccounts: transfers.keys.toSet(),
      requiresAccountMapping:
          resolved.values.contains(null) ||
          paymentAccounts.values.contains(null),
      paymentChoices: paymentChoices,
    );
  }

  /// What would happen if [transactions] were imported. Nothing is written.
  Future<CsvImportPreview> getPreview(
    List<ParsedCsvTransaction> transactions,
    CsvImportDefaults defaults, {
    int sampleSize = 5,
    Map<CsvAccountReference, String> accountMappings = const {},
    Map<CsvAccountReference, String> paymentMappings = const {},
  }) async {
    final plan = await _plan(
      transactions,
      defaults,
      accountMappings,
      paymentMappings,
      await _getPreferredCurrencyCode(),
    );

    final currencies = {
      for (final currency in await db.select(db.currencies).get())
        currency.code: currency,
    };

    MoneyTransaction toMoneyTransaction(TransactionInDB tr) {
      final account = plan.accountsById[tr.accountID]!;
      final receiving = plan.accountsById[tr.receivingAccountID];
      final category = plan.categoriesById[tr.categoryID];

      return MoneyTransaction(
        id: tr.id,
        date: tr.date,
        value: tr.value,
        valueInDestiny: tr.valueInDestiny,
        isHidden: false,
        type: tr.type,
        notes: tr.notes,
        title: tr.title,
        account: account,
        accountCurrency: currencies[account.currencyId]!,
        receivingAccount: receiving,
        receivingAccountCurrency: receiving == null
            ? null
            : currencies[receiving.currencyId],
        category: category,
        parentCategory: category?.parentCategory,
        currentValueInPreferredCurrency: tr.value,
        tags: [
          for (final id in plan.tagLinks[tr.id] ?? <String>[])
            ?plan.tagsById[id],
        ],
      );
    }

    return CsvImportPreview(
      total: plan.transactions.length,
      sample: plan.transactions
          .take(sampleSize)
          .map(toMoneyTransaction)
          .toList(),
      newAccountNames: plan.newAccounts.map((e) => e.name).toList(),
      discardedTransfers: plan.discardedTransfers,
      missingTransferCredits: plan.missingTransferCredits,
      accountChoices: plan.accountChoices,
      transferAccounts: plan.transferAccounts,
      requiresAccountMapping: plan.requiresAccountMapping,
      paymentChoices: plan.paymentChoices,
    );
  }

  /// Inserts all the [transactions], creating the accounts that don't exist.
  /// Everything is written in a single database transaction, so an error
  /// leaves no half-imported data. Returns the number of inserted
  /// transactions.
  Future<int> importTransactions(
    List<ParsedCsvTransaction> transactions,
    CsvImportDefaults defaults, {
    Map<CsvAccountReference, String> accountMappings = const {},
    Map<CsvAccountReference, String> paymentMappings = const {},
  }) async {
    final preferredCurrencyCode = await _getPreferredCurrencyCode();
    final count = await db.transaction(() async {
      final plan = await _plan(
        transactions,
        defaults,
        accountMappings,
        paymentMappings,
        preferredCurrencyCode,
      );
      if (plan.requiresAccountMapping) throw const CsvAccountMappingRequired();
      if (plan.missingTransferCredits > 0) {
        throw const CsvMissingTransferCredit();
      }

      await db.batch((batch) {
        batch.insertAll(db.accounts, plan.newAccounts);
        batch.insertAll(db.transactions, plan.transactions);
        batch.insertAll(db.transactionTags, [
          for (final entry in plan.tagLinks.entries)
            for (final tagId in entry.value)
              TransactionTag(transactionID: entry.key, tagID: tagId),
        ], mode: InsertMode.insertOrIgnore);
      });

      return plan.transactions.length;
    });

    // To update the getAccountsData() function results
    db.markTablesUpdated([db.accounts]);

    return count;
  }
}
