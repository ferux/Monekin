import 'package:monekin/core/database/app_db.dart';

const snapshotCashAnchorPrefix = 'snapshotCashAnchor:';

Future<void> deleteOrphanedFeruxData(AppDB db) async {
  await db.customUpdate(
    '''
    DELETE FROM ferux_transaction_links
    WHERE NOT EXISTS (SELECT 1 FROM transactions WHERE id = child_id)
       OR NOT EXISTS (SELECT 1 FROM transactions WHERE id = parent_id)
  ''',
    updates: {db.transactions},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_snapshot_prices
    WHERE NOT EXISTS (
      SELECT 1 FROM holdingSnapshots
      WHERE snapshotID = snapshot_id AND securityID = security_id
    )
  ''',
    updates: {db.accountSnapshots},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_card_aliases
    WHERE NOT EXISTS (
      SELECT 1
      FROM ferux_accounts
      JOIN accounts ON accounts.id = ferux_accounts.account_id
      WHERE ferux_accounts.account_id = ferux_card_aliases.account_id
        AND ferux_accounts.is_card = 1
        AND accounts.type = 'money'
    )
    ''',
    updates: {db.accounts},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_accounts
    WHERE NOT EXISTS (
      SELECT 1 FROM accounts WHERE accounts.id = ferux_accounts.account_id
    )
  ''',
    updates: {db.accounts},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_transactions
    WHERE NOT EXISTS (
      SELECT 1 FROM transactions
      WHERE transactions.id = ferux_transactions.transaction_id
    )
  ''',
    updates: {db.transactions},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_vacations
    WHERE NOT EXISTS (
      SELECT 1 FROM tags WHERE tags.id = ferux_vacations.tag_id
    )
    ''',
    updates: {db.tags},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_settings
    WHERE key GLOB '$snapshotCashAnchorPrefix*'
      AND NOT EXISTS (
        SELECT 1 FROM accountSnapshots s
        WHERE s.accountID = ferux_settings.value
          AND ferux_settings.key = '$snapshotCashAnchorPrefix' || s.id
      )
  ''',
    updates: {db.accountSnapshots},
  );

  await db.customUpdate(
    '''
    DELETE FROM ferux_settings
    WHERE key IN ('vacationTagId', 'rememberedVacationTagId')
      AND NOT EXISTS (
        SELECT 1 FROM tags WHERE tags.id = ferux_settings.value
      )
  ''',
    updates: {db.tags},
  );
}

Future<void> clearFeruxData(AppDB db) async {
  await db.customUpdate(
    'DELETE FROM ferux_transaction_links',
    updates: {db.transactions},
  );
  await db.customUpdate(
    'DELETE FROM ferux_snapshot_prices',
    updates: {db.accountSnapshots},
  );
  await db.customUpdate(
    'DELETE FROM ferux_card_aliases',
    updates: {db.accounts},
  );
  await db.customUpdate('DELETE FROM ferux_accounts', updates: {db.accounts});
  await db.customUpdate(
    'DELETE FROM ferux_transactions',
    updates: {db.transactions},
  );
  await db.customUpdate('DELETE FROM ferux_vacations', updates: {db.tags});
  await db.customUpdate(
    'DELETE FROM ferux_settings',
    updates: {db.tags, db.accountSnapshots},
  );
}
