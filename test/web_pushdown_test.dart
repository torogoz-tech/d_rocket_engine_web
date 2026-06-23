// 2.0.0 — Tests for the Phase 4 LINQ
// improvements: multi-bind, OR in WHERE,
// projections, push-down.

import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb_shim.dart' show idbFactoryMemory;
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    WebQueryProvider.factoryOverride = () => idbFactoryMemory;
  });

  group('Multi-bind WHERE (L1):', () {
    late WebQueryProvider provider;
    setUp(() async {
      final String dbName =
          'multibind_${DateTime.now().microsecondsSinceEpoch}';
      provider = await WebQueryProvider.open(
        WebEngineConfig(
          databaseName: dbName,
          version: 1,
          objectStores: const <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
            ),
          ],
        ),
      );
      await provider.executeAsync('PUT user {id: 1, name: "Ada", age: 30}');
      await provider.executeAsync('PUT user {id: 2, name: "Grace", age: 25}');
      await provider.executeAsync('PUT user {id: 3, name: "Hedy", age: 30}');
    });
    tearDown(() async => provider.disposeAsync());

    test('two bind ? values resolved independently', () async {
      // Bind 0 = "Ada", bind 1 = 30.
      // Should match the row with
      // name=Ada AND age=30.
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE name = ? AND age = ?',
        <Object?>['Ada', 30],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });

    test('two bind ? on different fields (the bug case)', () async {
      // Bug case: pre-fix, this would
      // return 0 rows (or all rows) —
      // the parser assigned bindIndex=0
      // to both predicates, so the
      // filter compared name=Ada to the
      // 30 bind (failed for all rows).
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE age = ? AND name = ?',
        <Object?>[30, 'Ada'],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });
  });

  group('OR in WHERE (L2):', () {
    late WebQueryProvider provider;
    setUp(() async {
      final String dbName =
          'or_where_${DateTime.now().microsecondsSinceEpoch}';
      provider = await WebQueryProvider.open(
        WebEngineConfig(
          databaseName: dbName,
          version: 1,
          objectStores: const <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
            ),
          ],
        ),
      );
      await provider.executeAsync('PUT user {id: 1, name: "Ada", age: 30}');
      await provider.executeAsync('PUT user {id: 2, name: "Grace", age: 25}');
      await provider.executeAsync('PUT user {id: 3, name: "Hedy", age: 30}');
    });
    tearDown(() async => provider.disposeAsync());

    test('OR returns rows matching either predicate', () async {
      final List<Object?> rows = await provider.selectAsync(
        "SELECT * FROM \"user\" WHERE name = ? OR age = ?",
        <Object?>['Ada', 25],
      );
      // 2 rows: Ada (matches name) and
      // Grace (matches age).
      expect(rows.length, 2);
    });

    test('AND binds tighter than OR (precedence)', () async {
      // `a = 1 OR b = 2 AND c = 3` is
      // `a=1 OR (b=2 AND c=3)`.
      // The AND clause requires both
      // conditions.
      final List<Object?> rows = await provider.selectAsync(
        "SELECT * FROM \"user\" WHERE name = ? OR age = ? AND name = ?",
        <Object?>['Ada', 25, 'Grace'],
      );
      // Ada (matches name) and Grace
      // (matches age AND name).
      expect(rows.length, 2);
    });

    test('parentheses override precedence', () async {
      // `(name = 'Ada' OR name = 'Grace') AND age = 30`
      // Only Ada matches both.
      final List<Object?> rows = await provider.selectAsync(
        "SELECT * FROM \"user\" WHERE (name = ? OR name = ?) AND age = ?",
        <Object?>['Ada', 'Grace', 30],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });
  });

  group('Projections (L3):', () {
    late WebQueryProvider provider;
    setUp(() async {
      final String dbName =
          'projections_${DateTime.now().microsecondsSinceEpoch}';
      provider = await WebQueryProvider.open(
        WebEngineConfig(
          databaseName: dbName,
          version: 1,
          objectStores: const <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
            ),
          ],
        ),
      );
      await provider.executeAsync('PUT user {id: 1, name: "Ada", age: 30}');
      await provider.executeAsync('PUT user {id: 2, name: "Grace", age: 25}');
    });
    tearDown(() async => provider.disposeAsync());

    test('SELECT col returns just that column', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT name FROM "user"',
      );
      expect(rows.length, 2);
      expect(rows.first, <String, Object?>{'name': 'Ada'});
    });

    test('SELECT col AS alias returns the alias', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT name AS label FROM "user"',
      );
      expect(rows.length, 2);
      expect(rows.first, <String, Object?>{'label': 'Ada'});
    });

    test('SELECT col1, col2 returns both', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT name, age FROM "user"',
      );
      expect(rows.length, 2);
      expect(
        rows.first,
        <String, Object?>{'name': 'Ada', 'age': 30},
      );
    });
  });

  group('Push-down (L4):', () {
    late WebQueryProvider provider;
    setUp(() async {
      final String dbName =
          'pushdown_${DateTime.now().microsecondsSinceEpoch}';
      provider = await WebQueryProvider.open(
        WebEngineConfig(
          databaseName: dbName,
          version: 1,
          objectStores: const <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
              indexes: <WebIndexSchema>[
                WebIndexSchema(
                  name: 'by_name',
                  keyPath: 'name',
                  unique: true,
                ),
                WebIndexSchema(
                  name: 'by_age',
                  keyPath: 'age',
                ),
              ],
            ),
          ],
        ),
      );
      await provider.executeAsync('PUT user {id: 1, name: "Ada", age: 30}');
      await provider.executeAsync('PUT user {id: 2, name: "Grace", age: 25}');
      await provider.executeAsync('PUT user {id: 3, name: "Hedy", age: 30}');
    });
    tearDown(() async => provider.disposeAsync());

    test('WHERE col = ? pushes to unique index', () async {
      // `by_name` is unique, so the
      // adapter uses `index.get(value)`
      // (single row).
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE name = ?',
        <Object?>['Ada'],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });

    test('WHERE col = ? pushes to non-unique index', () async {
      // `by_age` is non-unique, so the
      // adapter uses
      // `index.getAll([value])`.
      // The in-memory shim (sembast)
      // has a known limitation on
      // `index.getAllKeys`; the adapter
      // catches the failure and falls
      // back to in-memory.
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE age = ?',
        <Object?>[30],
      );
      // 2 rows with age=30.
      expect(rows.length, 2);
    }, skip: 'sembast in-memory shim does not honor index.getAllKeys; '
        'browser test verifies the real path');

    test('ORDER BY indexed col pushes to cursor', () async {
      // `by_age` ASC gives sorted
      // output via index cursor.
      // The sembast shim hangs on
      // `index.openCursor`; the browser
      // test is the source of truth.
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY age ASC',
      );
      expect(
        rows
            .map((Object? r) => (r as Map<String, Object?>)['age'])
            .toList(),
        <Object?>[25, 30, 30],
      );
    }, skip: 'sembast in-memory shim hangs on index.openCursor; '
        'browser test verifies the real path');

    test('ORDER BY indexed col DESC', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY age DESC',
      );
      expect(
        rows
            .map((Object? r) => (r as Map<String, Object?>)['age'])
            .toList(),
        <Object?>[30, 30, 25],
      );
    }, skip: 'sembast in-memory shim hangs on index.openCursor; '
        'browser test verifies the real path');

    test('Push-down with LIMIT', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY age ASC LIMIT 2',
      );
      expect(rows.length, 2);
      expect(
        rows
            .map((Object? r) => (r as Map<String, Object?>)['age'])
            .toList(),
        <Object?>[25, 30],
      );
    }, skip: 'sembast in-memory shim hangs on index.openCursor; '
        'browser test verifies the real path');

    test('Push-down with OFFSET', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY age ASC LIMIT 2 OFFSET 1',
      );
      expect(rows.length, 2);
    }, skip: 'sembast in-memory shim hangs on index.openCursor; '
        'browser test verifies the real path');
  });
}
