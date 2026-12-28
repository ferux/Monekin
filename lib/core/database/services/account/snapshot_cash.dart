/// SQL fragments take column names or bound placeholders only. Drift stores
/// timestamps as ISO text with an offset, including on imported databases.
String snapshotMovementsSql({
  required String account,
  required String through,
  String? after,
}) =>
    '''
  SELECT COALESCE(SUM(CASE
    WHEN t.type <> 'T' THEN t.value
    WHEN t.accountID = $account THEN -t.value
    ELSE COALESCE(t.valueInDestiny, t.value)
  END), 0.0) AS delta
  FROM transactions t
  WHERE (t.accountID = $account OR (t.type = 'T' AND t.receivingAccountID = $account))
    AND t.intervalPeriod IS NULL
    AND (t.status IS NULL OR t.status NOT IN ('P', 'V'))
    AND julianday(t.date) <= julianday($through)
    ${after == null ? '' : 'AND julianday(t.date) > julianday($after)'}
''';

String latestSnapshotIdSql(
  String account,
  String through, {
  String condition = '',
}) =>
    '''
  SELECT s.id FROM accountSnapshots s
  WHERE s.accountID = $account AND julianday(s.date) <= julianday($through)
  $condition
  ORDER BY julianday(s.date) DESC, s.date DESC LIMIT 1
''';
