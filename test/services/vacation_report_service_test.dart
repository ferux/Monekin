import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_report_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/models/vacation/vacation.dart';

void main() {
  late AppDB db;
  late VacationService vacations;
  late VacationReportService reports;
  late TransactionService transactions;
  late Vacation trip;

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    vacations = VacationService.forTesting(db);
    transactions = TransactionService.forTesting(db);
    reports = VacationReportService.forTesting(transactions);
    await db.customStatement('PRAGMA foreign_keys = ON');

    for (final code in ['RUB', 'EUR']) {
      await db
          .into(db.currencies)
          .insert(Currency(code: code, name: code, symbol: code));
      await db
          .into(db.accounts)
          .insert(
            AccountInDB(
              id: code,
              name: code,
              iniValue: 0,
              date: DateTime(2020),
              type: AccountType.money,
              displayOrder: 0,
              iconId: 'wallet',
              currencyId: code,
              isSaving: false,
              trackingMode: AccountTrackingMode.transactions,
            ),
          );
    }
    await db
        .into(db.categories)
        .insert(
          const CategoryInDB(
            id: 'travel',
            name: 'Travel',
            iconId: 'wallet',
            color: '#4385be',
            type: CategoryType.E,
            displayOrder: 0,
          ),
        );
    trip = await vacations.createVacation(
      name: 'Trip',
      startDate: DateTime(2025, 6, 1),
      endDate: DateTime(2025, 6, 10),
    );
  });

  TransactionInDB expense(
    String id,
    double charge, {
    String account = 'RUB',
    DateTime? date,
    TransactionType type = TransactionType.expense,
    TransactionStatus? status,
    bool repeats = false,
  }) => TransactionInDB(
    id: id,
    title: id,
    date: date ?? DateTime(2025, 6, 2),
    accountID: account,
    value: -charge,
    type: type,
    status: status,
    categoryID: type.isTransfer ? null : 'travel',
    receivingAccountID: type.isTransfer ? 'EUR' : null,
    intervalPeriod: repeats ? Periodicity.month : null,
    intervalEach: repeats ? 1 : null,
    isHidden: false,
  );

  test(
    'an earlier ticket can join and leave a trip without a second debit',
    () async {
      final flight = expense('flight', 8500, date: DateTime(2025, 3));
      await transactions.insertTransaction(flight);
      await transactions.insertTransaction(expense('not linked', 600));

      final options = await reports
          .watchUnlinkedExpenses(trip.id, search: 'flight')
          .first;
      expect(options.map((t) => t.id), ['flight']);

      final totals = StreamIterator(
        reports
            .watchTripExpenses(trip.id)
            .map(VacationReportService.totalSpend)
            .distinct(),
      );
      addTearDown(totals.cancel);
      expect(await totals.moveNext(), isTrue);
      expect(totals.current, 0);

      await vacations.addExpenses(trip.id, ['flight', 'flight']);
      expect(await totals.moveNext(), isTrue);
      expect(totals.current, 8500);
      expect(
        (await reports.watchUnlinkedExpenses(trip.id).first).single.id,
        'not linked',
      );

      await vacations.removeExpense(trip.id, 'flight');
      expect(await totals.moveNext(), isTrue);
      expect(totals.current, 0);
      expect(
        (await transactions.getTransactionById('flight').first)?.value,
        -8500,
      );
    },
  );

  test(
    'sum uses charges once, with refunds and account currency conversion',
    () async {
      await db
          .into(db.userSettings)
          .insert(
            const UserSetting(
              settingKey: SettingKey.preferredCurrency,
              settingValue: 'RUB',
            ),
          );
      final missing = reports.watchMissingRateCodes(['RUB', 'EUR', 'EUR']);
      expect(await missing.first, ['EUR']);

      await db
          .into(db.exchangeRates)
          .insert(
            ExchangeRateInDB(
              id: 'rate',
              currencyCode: 'EUR',
              date: DateTime(2025),
              exchangeRate: 100,
            ),
          );
      await transactions.saveTransactionWithDetails(
        expense('cafe', 2035),
        isEdit: false,
        tagIds: [trip.id],
        purchaseReceipt: PurchaseReceipt(
          amount: 20,
          currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
          estimatedCharge: false,
        ),
      );
      for (final tx in [
        expense('museum', 10, account: 'EUR'),
        expense('refund', -35),
        expense('cancelled', 150, status: TransactionStatus.voided),
        expense('pending', 650, status: TransactionStatus.pending),
        expense('rent', 600, repeats: true),
        expense('income', -500, type: TransactionType.income),
        expense('transfer', 100, type: TransactionType.transfer),
      ]) {
        await transactions.saveTransactionWithDetails(
          tx,
          isEdit: false,
          tagIds: [trip.id],
        );
      }

      final expenses = await reports.watchTripExpenses(trip.id).first;
      expect(await missing.first, isEmpty);
      expect(
        expenses.map((tx) => tx.id),
        unorderedEquals(['cafe', 'museum', 'refund']),
      );
      expect(VacationReportService.totalSpend(expenses), 3000);
    },
  );
}
