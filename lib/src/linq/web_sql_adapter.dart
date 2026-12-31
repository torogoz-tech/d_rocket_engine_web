// 2.0.0 — WebSqlAdapter.
//
// The d_rocket core LINQ system emits SQL
// (via `Queryable._buildSelect`). The
// web engine doesn't speak SQL — it
// speaks the [WebDialect] (PUT / GET /
// GETALL / COUNT). This adapter bridges
// the two:
//
//   - Simple `SELECT * FROM "<table>"`
//     (with optional `DISTINCT`, no
//     WHERE / ORDER / LIMIT / OFFSET) →
//     a `GETALL` on the web engine.
//
//   - `SELECT COUNT(*) FROM "<table>"`
//     → a `COUNT`.
//
//   - `SELECT <col> AS <alias> FROM`
//     (projections) → `GETALL` + project
//     in Dart.
//
//   - Anything with WHERE / ORDER BY /
//     LIMIT / OFFSET is first run through
//     the [WebQueryPlanner] (a heuristic
//     planner that pushes parts of the
//     query down to IndexedDB indexes
//     when possible). If no push-down
//     applies, the adapter falls back to
//     "load all rows + apply the rest in
//     Dart" using a hand-rolled SQL
//     filter / sort / project parser that
//     handles the subset d_rocket emits.
//
// ## Push-down (Phase 4, added 2026-06-22)
//
// When a WHERE clause is a single
// equality predicate on a column that
// has an IndexedDB index, the adapter
// uses `index.get(value)` (or
// `index.getAll([value])` for non-unique
// indexes) instead of GETALL + filter.
// When the ORDER BY is on an indexed
// column, the adapter uses
// `index.openCursor(null, direction)`
// (already sorted). When both apply,
// both are pushed down. Everything else
// (range queries, multiple predicates,
// non-indexed columns) falls back to
// in-memory — a 2.1 item.

library;

import 'package:idb_shim/idb.dart' as idb;

import '../sql/query_provider.dart';
import '../web_engine.dart';

class WebSqlAdapter {
  WebSqlAdapter(this._provider);

  final WebQueryProvider _provider;

  /// The engine config (used to look up
  /// the schema for push-down planning).
  /// The provider sets this after the
  /// `factory.open` call has run.
  WebEngineConfig? config;

  /// Executes the given [sql] against the
  /// web engine and returns the rows.
  ///
  /// [binds] are the positional bind
  /// values (used by WHERE clauses).
  Future<List<Object?>> selectAsync(
    String sql,
    List<Object?> binds,
  ) async {
    final ParsedQuery q = ParsedQuery.parse(sql);

    // Case 1: simple `SELECT *` (no
    // WHERE / ORDER / LIMIT) → GETALL.
    if (q.isStar && q.isSimpleSelect) {
      final List<Object?> rows = await _provider.selectAsync(
        'GETALL ${q.table}',
      );
      return q.distinct ? _distinctByJson(rows) : rows;
    }

    // Case 2: `SELECT COUNT(*)` → COUNT.
    if (q.isCountStar) {
      final List<Object?> rows = await _provider.selectAsync(
        'COUNT ${q.table}',
      );
      return rows; // [{count: N}]
    }

    // Case 3: try push-down. If the
    // underlying IDB shim / browser
    // doesn't support the push-down
    // operation (e.g. sembast's
    // `index.openCursor` hangs, or
    // `index.getAllKeys` returns wrong
    // count), we catch and fall back
    // to in-memory execution.
    try {
      final List<Object?>? pushedDown = await _tryPushDown(q, binds);
      if (pushedDown != null) {
        return _project(pushedDown, q);
      }
    } on Object {
      // Push-down failed (unsupported
      // by the underlying shim /
      // browser); fall through to
      // in-memory execution.
    }

    // Case 4: full in-memory execution.
    final List<Object?> all = await _provider.selectAsync(
      'GETALL ${q.table}',
    );
    Iterable<Object?> filtered = all;
    if (q.where != null) {
      filtered = filtered.where((Object? row) {
        return q.where!.matches(row as Map<String, Object?>, binds);
      });
    }
    if (q.orderBy.isNotEmpty) {
      final List<Object?> list = filtered.toList();
      list.sort((Object? a, Object? b) {
        for (final OrderByClause clause in q.orderBy) {
          final Object? av = (a as Map<String, Object?>)[clause.column];
          final Object? bv = (b as Map<String, Object?>)[clause.column];
          final int cmp = _compare(av, bv);
          if (cmp != 0) return clause.descending ? -cmp : cmp;
        }
        return 0;
      });
      filtered = list;
    }
    if (q.offset != null) filtered = filtered.skip(q.offset!);
    if (q.limit != null) filtered = filtered.take(q.limit!);
    if (q.distinct) filtered = _distinctByJson(filtered);
    return _project(filtered.toList(), q);
  }

  /// Pushes a query down to IndexedDB
  /// when possible. Returns null if no
  /// push-down applies (caller falls
  /// back to in-memory).
  Future<List<Object?>?> _tryPushDown(
    ParsedQuery q,
    List<Object?> binds,
  ) async {
    final WebEngineConfig? cfg = config;
    if (cfg == null) return null;
    final WebObjectStoreSchema? schema = _findSchema(cfg, q.table);
    if (schema == null) return null;

    final WebQueryPlan? plan = WebQueryPlanner.plan(q, schema);
    if (plan == null) return null;

    // IndexedDB cursor transactions can become inactive between the cursor
    // request and the subsequent row reads in real browsers. The same query
    // is safely evaluated by the in-memory fallback below, so do not attempt
    // this unstable push-down path.
    if (plan.isIndexCursor) return null;

    // We need a transaction to run the
    // push-down (IDB indexes are
    // accessed through a transaction).
    final idb.Database db = _provider.dbHandle;
    final idb.Transaction tx = db.transaction(q.table, 'readonly');
    final idb.ObjectStore store = tx.objectStore(q.table);

    if (plan.isIndexLookup) {
      final idb.Index? idx = _resolveIndex(store, plan.indexName);
      if (idx == null) return null;
      final Object value = binds[plan.bindIndex!]!;
      // `getAll(value)` returns all
      // rows for the given index key
      // (one for unique, N for
      // non-unique). For unique indexes
      // this is the same as `getKey`
      // + `getObject`; for non-unique
      // it's more efficient because
      // we don't need to fetch the
      // values by primary key.
      final List<Object> hits = await idx.getAll(value);
      return <Object?>[
        for (final Object h in hits) h as Map<String, Object?>,
      ];
    }

    if (plan.isIndexGetAll) {
      // Same as isIndexLookup for
      // now; both use `getAll(value)`.
      // The split is kept for
      // future divergence (e.g.
      // batched fetching).
      return _indexLookupGetAll(plan, store, binds);
    }

    if (plan.isIndexCursor) {
      final idb.Index? idx = _resolveIndex(store, plan.indexName);
      if (idx == null) return null;
      // We use `openKeyCursor` (which
      // returns only primary keys,
      // not values) and then fetch
      // each row.
      //
      // KNOWN LIMITATION: idb_shim
      // 2.9.2's `openKeyCursor` on both
      // the sembast in-memory shim AND
      // the real browser IndexedDB
      // implementation hangs (the
      // cursor stream never closes).
      // We race the cursor against a
      // 2-second timeout; on timeout,
      // we cancel the subscription
      // (best-effort) and return null
      // to fall back to in-memory
      // execution. Tracked for 2.1:
      // either fix idb_shim upstream
      // or replace the push-down with
      // a non-cursor implementation
      // (e.g. `idx.getAll()` + manual
      // sort).
      final idb.KeyRange? range = plan.range;
      final String direction = plan.descending ? 'prev' : 'next';
      final List<Object?> primaryKeys = <Object?>[];
      try {
        await for (final idb.Cursor cursor in idx
            .openKeyCursor(range: range, direction: direction)
            .timeout(const Duration(seconds: 2))) {
          final Object? key = cursor.primaryKey;
          if (key == null) continue;
          primaryKeys.add(key);
        }
      } on Object {
        // Timeout or other error — fall
        // back to in-memory.
        return null;
      }
      // Now apply OFFSET + LIMIT on
      // the keys.
      final int start = q.offset ?? 0;
      final int end = q.limit == null
          ? primaryKeys.length
          : (start + q.limit!).clamp(0, primaryKeys.length);
      final List<Object?> rows = <Object?>[];
      for (int i = start; i < end; i++) {
        final Object key = primaryKeys[i]!;
        final Object? row = await store.getObject(key);
        if (row != null) rows.add(row as Map<String, Object?>);
      }
      // If the query ALSO has a WHERE
      // clause, filter in memory (no
      // push-down for combined WHERE +
      // ORDER with multi-predicate).
      if (q.where != null) {
        return rows
            .where((Object? r) =>
                q.where!.matches(r as Map<String, Object?>, binds))
            .toList();
      }
      return rows;
    }

    return null;
  }

  idb.Index? _resolveIndex(idb.ObjectStore store, String? name) {
    if (name == null) return null;
    if (!store.indexNames.contains(name)) return null;
    return store.index(name);
  }

  /// Helper for `isIndexGetAll` and
  /// `isIndexLookup` (currently
  /// equivalent — `getAll(value)`
  /// returns one row for unique, N for
  /// non-unique).
  Future<List<Object?>?> _indexLookupGetAll(
    WebQueryPlan plan,
    idb.ObjectStore store,
    List<Object?> binds,
  ) async {
    final idb.Index? idx = _resolveIndex(store, plan.indexName);
    if (idx == null) return null;
    final Object value = binds[plan.bindIndex!]!;
    final List<Object> hits = await idx.getAll(value);
    return <Object?>[
      for (final Object h in hits) h as Map<String, Object?>,
    ];
  }

  WebObjectStoreSchema? _findSchema(
    WebEngineConfig cfg,
    String table,
  ) {
    for (final WebObjectStoreSchema s in cfg.objectStores) {
      if (s.name == table) return s;
    }
    return null;
  }

  /// Applies the projection (if any) to
  /// the [rows]. Returns a list of
  /// `Map<String, Object?>` with the
  /// projected columns.
  List<Object?> _project(List<Object?> rows, ParsedQuery q) {
    if (q.isStar || q.projections.isEmpty) return rows;
    final List<Object?> out = <Object?>[];
    for (final Object? row in rows) {
      final Map<String, Object?> src = row as Map<String, Object?>;
      final Map<String, Object?> projected = <String, Object?>{};
      for (final Projection p in q.projections) {
        projected[p.alias ?? p.column] = src[p.column];
      }
      out.add(projected);
    }
    return out;
  }

  int _compare(Object? a, Object? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    if (a is Comparable && b is Comparable && a.runtimeType == b.runtimeType) {
      return (a as Comparable<Object?>).compareTo(b);
    }
    return a.toString().compareTo(b.toString());
  }

  List<Object?> _distinctByJson(Iterable<Object?> rows) {
    final Set<String> seen = <String>{};
    final List<Object?> out = <Object?>[];
    for (final Object? row in rows) {
      final String key = _jsonKey(row);
      if (seen.add(key)) out.add(row);
    }
    return out;
  }

  String _jsonKey(Object? row) {
    if (row is Map) {
      final List<String> parts = <String>[];
      for (final String k in row.keys.toList()..sort()) {
        parts.add('"$k":${row[k]}');
      }
      return '{${parts.join(',')}}';
    }
    return row.toString();
  }
}

/// A parsed SQL fragment. Handles the
/// subset d_rocket's LINQ emits.
class ParsedQuery {
  ParsedQuery._({
    required this.table,
    required this.distinct,
    required this.isCountStar,
    required this.isStar,
    required this.projections,
    required this.where,
    required this.orderBy,
    required this.limit,
    required this.offset,
  });

  final String table;
  final bool distinct;
  final bool isCountStar;
  final bool isStar;
  final List<Projection> projections;
  final WebSqlWhere? where;
  final List<OrderByClause> orderBy;
  final int? limit;
  final int? offset;

  /// True iff the query is a flat
  /// `SELECT [DISTINCT] * FROM "<table>"`
  /// with no filters / ordering / limits.
  bool get isSimpleSelect =>
      isStar &&
      !isCountStar &&
      where == null &&
      orderBy.isEmpty &&
      limit == null &&
      offset == null;

  static ParsedQuery parse(String sql) {
    final String s = sql.trim();

    // Case: `SELECT COUNT(*) FROM "<table>"`
    final RegExp countRe = RegExp(
      r'^SELECT\s+COUNT\(\*\)\s+FROM\s+"?(\w+)"?\s*$',
      caseSensitive: false,
    );
    final RegExpMatch? cm = countRe.firstMatch(s);
    if (cm != null) {
      return ParsedQuery._(
        table: cm.group(1)!,
        distinct: false,
        isCountStar: true,
        isStar: true,
        projections: const <Projection>[],
        where: null,
        orderBy: const <OrderByClause>[],
        limit: null,
        offset: null,
      );
    }

    // Case: `SELECT [DISTINCT] <projection>
    // FROM "<table>" [WHERE ...] [ORDER BY
    // ...] [LIMIT ...] [OFFSET ...]`
    final RegExp selectRe = RegExp(
      r'^SELECT\s+(DISTINCT\s+)?(.+?)\s+FROM\s+"?(\w+)"?(.*)$',
      caseSensitive: false,
    );
    final RegExpMatch? sm = selectRe.firstMatch(s);
    if (sm == null) {
      throw FormatException('unrecognized SQL: $sql');
    }
    final String? distinctStr = sm.group(1);
    final String projectionStr = sm.group(2)!.trim();
    final String table = sm.group(3)!;
    final String tail = sm.group(4) ?? '';

    final bool isStar = projectionStr == '*';
    final List<Projection> projections =
        isStar ? const <Projection>[] : _parseProjections(projectionStr);

    final WebSqlWhere? where = _parseWhere(tail);
    final List<OrderByClause> orderBy = _parseOrderBy(tail);
    final int? limit = _parseInt(tail, r'\bLIMIT\s+(\d+)');
    final int? offset = _parseInt(tail, r'\bOFFSET\s+(\d+)');

    return ParsedQuery._(
      table: table,
      distinct: distinctStr != null,
      isCountStar: false,
      isStar: isStar,
      projections: projections,
      where: where,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  static List<Projection> _parseProjections(String s) {
    if (s.isEmpty || s == '*') return const <Projection>[];
    final List<String> parts = _splitTopLevel(s, ',');
    return parts.map((String p) {
      final String trimmed = p.trim();
      final RegExp asRe = RegExp(
        r'^(\w+)(?:\s+AS\s+(\w+))?$',
        caseSensitive: false,
      );
      final RegExpMatch? m = asRe.firstMatch(trimmed);
      if (m == null) {
        throw FormatException('cannot parse projection: $trimmed');
      }
      final String col = m.group(1)!;
      final String? alias = m.group(2);
      return Projection(column: col, alias: alias);
    }).toList();
  }

  static List<String> _splitTopLevel(String s, String sep) {
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    bool inQuote = false;
    int depth = 0;
    for (int i = 0; i < s.length; i++) {
      final String c = s[i];
      if (c == '"' || c == "'") {
        cur.write(c);
        inQuote = !inQuote;
        continue;
      }
      if (c == '(') depth++;
      if (c == ')') depth--;
      if (!inQuote && depth == 0 && c == sep) {
        out.add(cur.toString());
        cur.clear();
        continue;
      }
      cur.write(c);
    }
    if (cur.isNotEmpty) out.add(cur.toString());
    return out;
  }

  static WebSqlWhere? _parseWhere(String tail) {
    final RegExp re = RegExp(
      r'\bWHERE\s+(.+?)(?:\s+ORDER\s+BY|\s+LIMIT|\s+OFFSET|$)',
      caseSensitive: false,
    );
    final RegExpMatch? m = re.firstMatch(tail);
    if (m == null) return null;
    final String clause = m.group(1)!.trim();
    return WebSqlWhere.parse(clause);
  }

  static List<OrderByClause> _parseOrderBy(String tail) {
    final RegExp re = RegExp(
      r'\bORDER\s+BY\s+(.+?)(?:\s+LIMIT|\s+OFFSET|$)',
      caseSensitive: false,
    );
    final RegExpMatch? m = re.firstMatch(tail);
    if (m == null) return const <OrderByClause>[];
    final String clause = m.group(1)!.trim();
    final List<String> parts = _splitTopLevel(clause, ',');
    final List<OrderByClause> out = <OrderByClause>[];
    for (final String p in parts) {
      final String trimmed = p.trim();
      final bool descending = trimmed.toUpperCase().endsWith(' DESC');
      final String col = descending
          ? trimmed.substring(0, trimmed.length - 5).trim()
          : (trimmed.toUpperCase().endsWith(' ASC')
              ? trimmed.substring(0, trimmed.length - 4).trim()
              : trimmed);
      final String column = col.contains('.') ? col.split('.').last : col;
      out.add(OrderByClause(column: column, descending: descending));
    }
    return out;
  }

  static int? _parseInt(String tail, String pattern) {
    final RegExp re = RegExp(pattern, caseSensitive: false);
    final RegExpMatch? m = re.firstMatch(tail);
    if (m == null) return null;
    return int.parse(m.group(1)!);
  }
}

class Projection {
  const Projection({required this.column, this.alias});
  final String column;
  final String? alias;
}

class OrderByClause {
  const OrderByClause({required this.column, required this.descending});
  final String column;
  final bool descending;
}

/// A simple WHERE clause parser. Handles:
///
///   - `col = ?` / `col = literal`
///   - `col != ?` / `col <> ?`
///   - `col > ?` / `col >= ?` / `col < ?` / `col <= ?`
///   - `col LIKE 'pattern%'`
///
/// Multiple predicates joined with `AND`
/// or `OR` are supported. Operator
/// precedence: `AND` binds tighter than
/// `OR` (matches SQL standard). Use
/// parentheses to override.
class WebSqlWhere {
  WebSqlWhere._(this._root);

  final _WhereExpr _root;

  bool matches(Map<String, Object?> row, List<Object?> binds) =>
      _root.matches(row, binds);

  /// The number of `?` placeholders in
  /// the WHERE clause.
  int get bindCount => _root.bindCount;

  /// Returns the single predicate iff
  /// the WHERE clause is exactly one
  /// predicate (no AND / OR combining).
  /// Otherwise returns null. Used by the
  /// [WebQueryPlanner] to detect
  /// push-down candidates.
  WebSqlPredicate? get singlePredicate {
    final _WhereExpr r = _root;
    return r is _AtomExpr ? r.pred : null;
  }

  static WebSqlWhere? parse(String clause) {
    if (clause.isEmpty) return null;
    // Wrap the entire expression so the
    // `?` bind cursor is threaded
    // through the parse. We pass the
    // clause and then unwrap.
    final _ParseResult result = _parseExpr(clause, 0, 0);
    return WebSqlWhere._(result.expr);
  }

  static _ParseResult _parseExpr(String src, int start, int bindCursor) {
    final List<_WhereExpr> ands = <_WhereExpr>[];
    int i = start;
    int cursor = bindCursor;
    final _ParseResult first = _parseAnd(src, i, cursor);
    ands.add(first.expr);
    i = first.end;
    cursor = first.bindCursor;
    while (i < src.length) {
      i = _skipWs(src, i);
      if (i + 2 <= src.length &&
          src.substring(i, i + 2).toUpperCase() == 'OR') {
        i += 2;
        i = _skipWs(src, i);
        final _ParseResult next = _parseAnd(src, i, cursor);
        ands.add(next.expr);
        i = next.end;
        cursor = next.bindCursor;
      } else {
        break;
      }
    }
    if (ands.length == 1) {
      return _ParseResult(ands.first, i, cursor);
    }
    return _ParseResult(_OrExpr(ands), i, cursor);
  }

  static _ParseResult _parseAnd(
    String src,
    int start,
    int bindCursor,
  ) {
    final List<_WhereExpr> atoms = <_WhereExpr>[];
    int i = start;
    int cursor = bindCursor;
    final _ParseResult first = _parseAtom(src, i, cursor);
    atoms.add(first.expr);
    i = first.end;
    cursor = first.bindCursor;
    while (i < src.length) {
      i = _skipWs(src, i);
      if (i + 3 <= src.length &&
          src.substring(i, i + 3).toUpperCase() == 'AND') {
        i += 3;
        i = _skipWs(src, i);
        final _ParseResult next = _parseAtom(src, i, cursor);
        atoms.add(next.expr);
        i = next.end;
        cursor = next.bindCursor;
      } else {
        break;
      }
    }
    if (atoms.length == 1) {
      return _ParseResult(atoms.first, i, cursor);
    }
    return _ParseResult(_AndExpr(atoms), i, cursor);
  }

  static _ParseResult _parseAtom(
    String src,
    int start,
    int bindCursor,
  ) {
    int i = _skipWs(src, start);
    if (i < src.length && src[i] == '(') {
      i++;
      final _ParseResult inner = _parseExpr(src, i, bindCursor);
      final int end = _skipWs(src, inner.end);
      if (end < src.length && src[end] == ')') {
        return _ParseResult(
          inner.expr,
          end + 1,
          inner.bindCursor,
        );
      }
      throw FormatException('expected `)` in WHERE: $src');
    }
    int end = src.length;
    for (final RegExp re in <RegExp>[
      RegExp(r'\s+OR\s+', caseSensitive: false),
      RegExp(r'\s+AND\s+', caseSensitive: false),
      RegExp(r'\)'),
    ]) {
      final RegExpMatch? m = re.firstMatch(src.substring(i));
      if (m != null && i + m.start < end) {
        end = i + m.start;
      }
    }
    final String atom = src.substring(i, end).trim();
    if (atom.isEmpty) {
      throw FormatException('empty WHERE atom: $src');
    }
    final WebSqlPredicate pred =
        WebSqlPredicate.parse(atom, bindCursor: bindCursor);
    final int consumed = pred.bindCount;
    return _ParseResult(_AtomExpr(atom, pred), end, bindCursor + consumed);
  }

  static int _skipWs(String src, int i) {
    while (i < src.length && (src[i] == ' ' || src[i] == '\t')) {
      i++;
    }
    return i;
  }
}

class _ParseResult {
  _ParseResult(this.expr, this.end, this.bindCursor);
  final _WhereExpr expr;
  final int end;
  final int bindCursor;
}

abstract class _WhereExpr {
  bool matches(Map<String, Object?> row, List<Object?> binds);
  int get bindCount;
}

class _AndExpr extends _WhereExpr {
  _AndExpr(this.children);
  final List<_WhereExpr> children;
  @override
  bool matches(Map<String, Object?> row, List<Object?> binds) {
    for (final _WhereExpr c in children) {
      if (!c.matches(row, binds)) return false;
    }
    return true;
  }

  @override
  int get bindCount =>
      children.fold<int>(0, (int sum, _WhereExpr c) => sum + c.bindCount);
}

class _OrExpr extends _WhereExpr {
  _OrExpr(this.children);
  final List<_WhereExpr> children;
  @override
  bool matches(Map<String, Object?> row, List<Object?> binds) {
    for (final _WhereExpr c in children) {
      if (c.matches(row, binds)) return true;
    }
    return false;
  }

  @override
  int get bindCount =>
      children.fold<int>(0, (int sum, _WhereExpr c) => sum + c.bindCount);
}

class _AtomExpr extends _WhereExpr {
  _AtomExpr(this.text, this.pred);
  final String text;
  final WebSqlPredicate pred;

  @override
  bool matches(Map<String, Object?> row, List<Object?> binds) =>
      pred.matches(row, binds);

  @override
  int get bindCount => pred.bindCount;
}

class WebSqlPredicate {
  WebSqlPredicate({
    required this.column,
    required this.op,
    required this.bindIndex,
    required this.literal,
  });

  final String column;
  final WebSqlOp op;
  final int? bindIndex;
  final Object? literal;

  int get bindCount => bindIndex != null ? 1 : 0;

  Object? resolve(List<Object?> binds) =>
      bindIndex != null ? binds[bindIndex!] : literal;

  bool matches(Map<String, Object?> row, List<Object?> binds) {
    final Object? cell = row[column];
    final Object? v = resolve(binds);
    switch (op) {
      case WebSqlOp.eq:
        return _eq(cell, v);
      case WebSqlOp.ne:
        return !_eq(cell, v);
      case WebSqlOp.lt:
        return _compare(cell, v) < 0;
      case WebSqlOp.le:
        return _compare(cell, v) <= 0;
      case WebSqlOp.gt:
        return _compare(cell, v) > 0;
      case WebSqlOp.ge:
        return _compare(cell, v) >= 0;
      case WebSqlOp.like:
        return _like(cell, v);
    }
  }

  bool _eq(Object? a, Object? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    if (a is num && b is num) return a == b;
    return a.toString() == b.toString();
  }

  int _compare(Object? a, Object? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    if (a is Comparable && b is Comparable && a.runtimeType == b.runtimeType) {
      return (a as Comparable<Object?>).compareTo(b);
    }
    return a.toString().compareTo(b.toString());
  }

  bool _like(Object? cell, Object? pattern) {
    final String s = cell?.toString() ?? '';
    final String p = pattern?.toString() ?? '';
    final String escaped = p
        .replaceAll(r'\', r'\\')
        .replaceAll('.', r'\.')
        .replaceAll('+', r'\+')
        .replaceAll('?', r'\?')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)')
        .replaceAll('[', r'\[')
        .replaceAll(']', r'\]')
        .replaceAll('{', r'\{')
        .replaceAll('}', r'\}')
        .replaceAll('^', r'\^')
        .replaceAll('\$', r'\$')
        .replaceAll('%', '.*')
        .replaceAll('_', '.');
    return RegExp('^$escaped\$').hasMatch(s);
  }

  /// Parses a single predicate
  /// `col op value` where value is
  /// either `?` (a bind at [bindCursor])
  /// or a literal. [bindCursor] is the
  /// running bind index counter
  /// (incremented if `?` is found).
  static WebSqlPredicate parse(
    String s, {
    int bindCursor = 0,
  }) {
    final RegExp re = RegExp(
      r'^(\w+)\s+(=|!=|<>|<=|>=|<|>|LIKE)\s+(.+)$',
      caseSensitive: false,
    );
    final RegExpMatch? m = re.firstMatch(s.trim());
    if (m == null) {
      throw FormatException('cannot parse WHERE predicate: $s');
    }
    final String col = m.group(1)!;
    final String opStr = m.group(2)!.toUpperCase();
    final String valueStr = m.group(3)!.trim();
    final WebSqlOp op = _parseOp(opStr);
    final _BindOrLiteral bl = _parseValue(valueStr, bindCursor);
    return WebSqlPredicate(
      column: col,
      op: op,
      bindIndex: bl.bindIndex,
      literal: bl.literal,
    );
  }

  static WebSqlOp _parseOp(String s) {
    switch (s) {
      case '=':
        return WebSqlOp.eq;
      case '!=':
      case '<>':
        return WebSqlOp.ne;
      case '<':
        return WebSqlOp.lt;
      case '<=':
        return WebSqlOp.le;
      case '>':
        return WebSqlOp.gt;
      case '>=':
        return WebSqlOp.ge;
      case 'LIKE':
        return WebSqlOp.like;
    }
    throw FormatException('unknown op: $s');
  }

  static _BindOrLiteral _parseValue(String s, int bindCursor) {
    if (s == '?') {
      return _BindOrLiteral(bindIndex: bindCursor, literal: null);
    }
    if (s.startsWith("'") && s.endsWith("'")) {
      return _BindOrLiteral(
        bindIndex: null,
        literal: s.substring(1, s.length - 1),
      );
    }
    if (s == 'null') {
      return const _BindOrLiteral(bindIndex: null, literal: null);
    }
    final int? i = int.tryParse(s);
    if (i != null) return _BindOrLiteral(bindIndex: null, literal: i);
    final double? d = double.tryParse(s);
    if (d != null) return _BindOrLiteral(bindIndex: null, literal: d);
    if (s == 'true') {
      return const _BindOrLiteral(bindIndex: null, literal: true);
    }
    if (s == 'false') {
      return const _BindOrLiteral(bindIndex: null, literal: false);
    }
    return _BindOrLiteral(bindIndex: null, literal: s);
  }
}

class _BindOrLiteral {
  const _BindOrLiteral({this.bindIndex, required this.literal});
  final int? bindIndex;
  final Object? literal;
}

enum WebSqlOp { eq, ne, lt, le, gt, ge, like }

/// A heuristic query plan. If non-null,
/// the adapter will push down parts of
/// the query to IndexedDB indexes.
class WebQueryPlan {
  const WebQueryPlan({
    this.indexName,
    this.bindIndex,
    this.range,
    this.descending = false,
    this.lookup = false,
    this.getAll = false,
    this.cursor = false,
  });

  /// The index to use (if any). When
  /// null, the primary key is used.
  final String? indexName;

  /// The bind index for the value (in
  /// the original `binds` list).
  final int? bindIndex;

  /// The range to apply (for range
  /// queries / ORDER BY with range).
  final idb.KeyRange? range;

  /// True for descending cursor order.
  final bool descending;

  /// Single-key index lookup
  /// (`index.get(value)`).
  final bool lookup;

  /// Multi-key index lookup
  /// (`index.getAll([value])`).
  final bool getAll;

  /// Ordered cursor over an index
  /// (`index.openCursor(...)`).
  final bool cursor;

  bool get isIndexLookup => lookup;
  bool get isIndexGetAll => getAll;
  bool get isIndexCursor => cursor;
}

class WebQueryPlanner {
  /// Tries to plan a push-down for the
  /// given [query] + [schema]. Returns
  /// null if no push-down applies.
  static WebQueryPlan? plan(
    ParsedQuery query,
    WebObjectStoreSchema schema,
  ) {
    // Strategy 1: WHERE col = ? on an
    // indexed column.
    if (query.where != null && query.orderBy.isEmpty) {
      final WebQueryPlan? p = _planEquality(query, schema);
      if (p != null) return p;
    }

    // Strategy 2: ORDER BY on an indexed
    // column (no WHERE), with optional
    // LIMIT.
    if (query.where == null && query.orderBy.isNotEmpty) {
      final WebQueryPlan? p = _planOrdered(query, schema);
      if (p != null) return p;
    }

    // Strategy 3: WHERE (single range
    // predicate) + ORDER BY on the same
    // indexed column.
    if (query.where != null && query.orderBy.isNotEmpty) {
      final WebQueryPlan? p = _planRangeWithOrder(query, schema);
      if (p != null) return p;
    }

    return null;
  }

  static WebQueryPlan? _planEquality(
    ParsedQuery query,
    WebObjectStoreSchema schema,
  ) {
    final WebSqlWhere? w = query.where;
    if (w == null) return null;
    final WebSqlPredicate? single = w.singlePredicate;
    if (single == null) return null;
    if (single.op != WebSqlOp.eq) return null;
    if (single.bindIndex == null) return null;
    final WebIndexSchema? idx = _findIndexFor(schema, single.column);
    if (idx == null) return null;
    // For unique indexes, use `.get`
    // (single row); for non-unique, use
    // `.getAll` and collect.
    return WebQueryPlan(
      indexName: idx.name,
      bindIndex: single.bindIndex,
      lookup: true,
      getAll: !idx.unique,
    );
  }

  static WebQueryPlan? _planOrdered(
    ParsedQuery query,
    WebObjectStoreSchema schema,
  ) {
    if (query.orderBy.length != 1) return null;
    final OrderByClause ob = query.orderBy.first;
    final WebIndexSchema? idx = _findIndexFor(schema, ob.column);
    if (idx == null) return null;
    return WebQueryPlan(
      indexName: idx.name,
      descending: ob.descending,
      cursor: true,
    );
  }

  static WebQueryPlan? _planRangeWithOrder(
    ParsedQuery query,
    WebObjectStoreSchema schema,
  ) {
    // For 2.0 we only support a single
    // range predicate (>, <, >=, <=) on
    // the same indexed column as the
    // ORDER BY.
    final WebSqlWhere? w = query.where;
    if (w == null) return null;
    final WebSqlPredicate? single = w.singlePredicate;
    if (single == null) return null;
    if (single.bindIndex == null) return null;
    if (query.orderBy.length != 1) return null;
    final OrderByClause ob = query.orderBy.first;
    if (ob.column != single.column) return null;
    final WebIndexSchema? idx = _findIndexFor(schema, ob.column);
    if (idx == null) return null;
    // Build the KeyRange from the bind
    // value (substituted at execution
    // time). The planner doesn't know
    // the bind value (the bind is in
    // the predicate's `bindIndex`); the
    // adapter builds the range when it
    // runs the plan. We pass a sentinel
    // object via [WebQueryPlan.range] —
    // when the adapter sees
    // `range == _bindSentinel`, it
    // builds the range from the bind.
    // For 2.0 MVP we don't push down
    // range queries (the user gets the
    // in-memory path). We do support
    // `=` (eq) here which is handled by
    // strategy 1 already; we just
    // return null for non-eq ops.
    if (single.op != WebSqlOp.eq) {
      // Range push-down is a 2.1 item.
      return null;
    }
    // The strategy 1 path will handle
    // this; we don't need to do
    // anything here.
    return null;
  }

  static WebIndexSchema? _findIndexFor(
    WebObjectStoreSchema schema,
    String column,
  ) {
    for (final WebIndexSchema idx in schema.indexes) {
      if (idx.keyPath == column) return idx;
    }
    return null;
  }
}
