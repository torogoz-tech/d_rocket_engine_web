// 2.0.0 — WebSqlAdapter tests.
//
// The [WebSqlAdapter] translates the
// subset of SQL that d_rocket's LINQ
// system emits into the web dialect
// (GETALL / COUNT) + in-memory
// post-processing. These tests verify
// the adapter's parsing and execution
// end-to-end against the in-memory
// shim.

import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb_shim.dart' show idbFactoryMemory;
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    WebQueryProvider.factoryOverride = () => idbFactoryMemory;
  });

  group('WebSqlAdapter (LINQ → web dialect):', () {
    late WebQueryProvider provider;

    setUp(() async {
      // Each test uses a unique db name
      // so they don't see each other's
      // state.
      final String dbName =
          'test_linq_${DateTime.now().microsecondsSinceEpoch}';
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
      // Seed.
      await provider.executeAsync('PUT user {id: 1, name: "Ada", age: 30}');
      await provider.executeAsync('PUT user {id: 2, name: "Grace", age: 25}');
      await provider.executeAsync('PUT user {id: 3, name: "Hedy", age: 30}');
      await provider.executeAsync('PUT user {id: 4, name: "Marie", age: 40}');
    });

    tearDown(() async {
      await provider.disposeAsync();
    });

    test('simple SELECT * FROM emits GETALL', () async {
      final List<Object?> rows =
          await provider.selectAsync('SELECT * FROM "user"');
      expect(rows.length, 4);
    });

    test('SELECT COUNT(*) emits COUNT', () async {
      final List<Object?> rows =
          await provider.selectAsync('SELECT COUNT(*) FROM "user"');
      expect(rows.length, 1);
      final Map<String, Object?> r = rows.first as Map<String, Object?>;
      expect(r['count'], 4);
    });

    test('SELECT * FROM ... WHERE col = ? filters in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE name = ?',
        <Object?>['Ada'],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });

    test('WHERE age >= ? filters in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE age >= ?',
        <Object?>[30],
      );
      expect(rows.length, 3);
    });

    test('WHERE age < ? filters in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE age < ?',
        <Object?>[30],
      );
      expect(rows.length, 1);
      expect((rows.first as Map<String, Object?>)['name'], 'Grace');
    });

    test('ORDER BY name ASC sorts in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY name ASC',
      );
      expect(
        rows.map((Object? r) => (r as Map<String, Object?>)['name']).toList(),
        <Object?>['Ada', 'Grace', 'Hedy', 'Marie'],
      );
    });

    test('ORDER BY age DESC sorts in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY age DESC',
      );
      expect(
        rows.map((Object? r) => (r as Map<String, Object?>)['age']).toList(),
        <Object?>[40, 30, 30, 25],
      );
    });

    test('LIMIT + OFFSET slices in memory', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" ORDER BY id ASC LIMIT 2 OFFSET 1',
      );
      expect(rows.length, 2);
      expect((rows[0] as Map<String, Object?>)['name'], 'Grace');
      expect((rows[1] as Map<String, Object?>)['name'], 'Hedy');
    });

    test('WHERE + ORDER BY + LIMIT all together', () async {
      final List<Object?> rows = await provider.selectAsync(
        'SELECT * FROM "user" WHERE age >= ? ORDER BY name ASC LIMIT 2',
        <Object?>[30],
      );
      expect(rows.length, 2);
      expect(
        rows.map((Object? r) => (r as Map<String, Object?>)['name']).toList(),
        <Object?>['Ada', 'Hedy'],
      );
    });

    test('DISTINCT removes duplicates', () async {
      // Insert a duplicate age.
      await provider.executeAsync(
        'PUT user {id: 5, name: "Other Ada", age: 30}',
      );
      final List<Object?> rows = await provider.selectAsync(
        'SELECT DISTINCT * FROM "user"',
      );
      // 5 distinct rows by JSON key.
      expect(rows.length, 5);
    });
  });

  group('ParsedQuery parser:', () {
    test('COUNT(*) parser', () {
      final ParsedQuery q =
          ParsedQuery.parse('SELECT COUNT(*) FROM "user"');
      expect(q.isCountStar, isTrue);
      expect(q.table, 'user');
    });

    test('simple SELECT *', () {
      final ParsedQuery q =
          ParsedQuery.parse('SELECT * FROM "user"');
      expect(q.isSimpleSelect, isTrue);
      expect(q.table, 'user');
      expect(q.distinct, isFalse);
    });

    test('SELECT DISTINCT *', () {
      final ParsedQuery q =
          ParsedQuery.parse('SELECT DISTINCT * FROM "user"');
      expect(q.isSimpleSelect, isTrue);
      expect(q.distinct, isTrue);
    });

    test('WHERE + ORDER BY + LIMIT', () {
      final ParsedQuery q = ParsedQuery.parse(
        'SELECT * FROM "user" WHERE age = ? ORDER BY name DESC LIMIT 5',
      );
      expect(q.isSimpleSelect, isFalse);
      expect(q.table, 'user');
      expect(q.where, isNotNull);
      expect(q.orderBy.length, 1);
      expect(q.orderBy[0].column, 'name');
      expect(q.orderBy[0].descending, isTrue);
      expect(q.limit, 5);
    });

    test('OFFSET parses', () {
      final ParsedQuery q = ParsedQuery.parse(
        'SELECT * FROM "user" ORDER BY id ASC LIMIT 10 OFFSET 5',
      );
      expect(q.offset, 5);
      expect(q.limit, 10);
    });

    test('multiple AND predicates', () {
      final ParsedQuery q = ParsedQuery.parse(
        'SELECT * FROM "user" WHERE age >= ? AND name != ?',
      );
      expect(q.where!.bindCount, 2);
      expect(q.where!.singlePredicate, isNull); // AND of 2
    });
  });
}
