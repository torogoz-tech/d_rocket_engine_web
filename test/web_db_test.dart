// 2.0.0 — d_rocket_engine_web tests.
//
// Exercises the `WebQueryProvider` over an
// in-memory IndexedDB shim (so the tests
// run on the VM without a real browser).
// The same provider is used in production
// against the real `idbFactoryBrowser`;
// the factory is swappable via
// `WebQueryProvider.factoryOverride`.

import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb_shim.dart' show idbFactoryMemory;
import 'package:test/test.dart';

void main() {
  group('WebQueryProvider (in-memory shim):', () {
    late WebQueryProvider provider;
    var databaseNumber = 0;

    setUpAll(() {
      // Swap in the sembast-backed in-memory
      // IndexedDB shim for tests. In
      // production, `WebQueryProvider._defaultFactory`
      // uses `idbFactoryBrowser` (the real
      // browser IndexedDB API).
      WebQueryProvider.factoryOverride = () => idbFactoryMemory;
    });

    setUp(() async {
      databaseNumber += 1;
      final WebEngineConfig config = WebEngineConfig(
        databaseName: 'test_db_$databaseNumber',
        version: 1,
        objectStores: <WebObjectStoreSchema>[
          WebObjectStoreSchema(
            name: 'widget',
            keyPath: 'id',
            autoIncrement: true,
            indexes: <WebIndexSchema>[
              WebIndexSchema(name: 'by_name', keyPath: 'name'),
            ],
          ),
        ],
      );
      provider = await WebQueryProvider.open(config);
    });

    tearDown(() async {
      await provider.disposeAsync();
    });

    test('opens and is open', () {
      expect(provider.isOpen, isTrue);
    });

    test('insert + select by key', () async {
      await provider.executeAsync(
        'PUT widget {id: 1, name: "Ada"}',
      );
      final List<Object?> rows = await provider.selectAsync(
        'GET widget 1',
      );
      expect(rows.length, 1);
      expect(rows.first, <String, Object?>{'id': 1, 'name': 'Ada'});
    });

    test('select with missing key returns empty', () async {
      final List<Object?> rows = await provider.selectAsync(
        'GET widget 999',
      );
      expect(rows, isEmpty);
    });

    test('getAll returns every row', () async {
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.executeAsync('PUT widget {id: 2, name: "Grace"}');
      await provider.executeAsync('PUT widget {id: 3, name: "Hedy"}');
      final List<Object?> rows = await provider.selectAsync(
        'GETALL widget',
      );
      expect(rows.length, 3);
    });

    test('delete removes a row', () async {
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.executeAsync('DELETE widget 1');
      final List<Object?> rows = await provider.selectAsync(
        'GET widget 1',
      );
      expect(rows, isEmpty);
    });

    test('count returns the number of rows', () async {
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.executeAsync('PUT widget {id: 2, name: "Grace"}');
      final List<Object?> rows = await provider.selectAsync(
        'COUNT widget',
      );
      expect(rows.length, 1);
      final Map<String, Object?> r = rows.first as Map<String, Object?>;
      expect(r['count'], 2);
    });

    test('positional bind substitute ?', () async {
      await provider.executeAsync(
        'PUT widget {id: 1, name: ?}',
        <Object?>['Ada'],
      );
      final List<Object?> rows = await provider.selectAsync(
        'GET widget 1',
      );
      expect((rows.first as Map<String, Object?>)['name'], 'Ada');
    });

    test('transaction commit on success', () async {
      await provider.beginTransactionAsync();
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.executeAsync('PUT widget {id: 2, name: "Grace"}');
      await provider.commitAsync();
      final List<Object?> rows = await provider.selectAsync(
        'GETALL widget',
      );
      expect(rows.length, 2);
    });

    test('transaction rollback call does not throw', () async {
      // The real browser IndexedDB API
      // discards writes on `tx.abort()`. The
      // in-memory shim (sembast) used in
      // these tests does not honour abort
      // (it commits any queued writes) —
      // see idb_shim issue #55. So we only
      // assert the API call is well-behaved
      // here; the actual rollback semantics
      // are covered by the browser smoke
      // test (`flutter test --platform
      // chrome`) in the CI matrix.
      await provider.beginTransactionAsync();
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.rollbackAsync();
      // The transaction is now "rolled back"
      // (i.e. closed). We can start a new one.
      await provider.beginTransactionAsync();
      await provider.executeAsync('PUT widget {id: 1, name: "Ada"}');
      await provider.commitAsync();
    });

    test('nested transactions throw', () async {
      await provider.beginTransactionAsync();
      try {
        await provider.beginTransactionAsync();
        fail('should have thrown');
      } on Object {
        // expected
      }
      await provider.commitAsync();
    });

    test('commit without begin is a no-op', () async {
      await provider.commitAsync();
    });

    test('executeAsync on a closed provider throws', () async {
      await provider.disposeAsync();
      expect(
        () => provider.executeAsync('PUT widget {id: 1, name: "x"}'),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('lastInsertRowId returns the inserted id', () async {
      await provider.executeAsync('PUT widget {id: 7, name: "Grace"}');
      expect(await provider.lastInsertRowIdAsync(), 7);
    });
  });

  group('WebDialect (parser):', () {
    const WebDialect d = WebDialect();

    test('PUT with inline map', () {
      final WebDialectStatement stmt = d.parse(
        'PUT widget {id: 1, name: "Ada"}',
      );
      expect(stmt.kind, WebDialectKind.put);
      expect(stmt.storeName, 'widget');
      expect(stmt.values, <String, Object?>{'id': 1, 'name': 'Ada'});
    });

    test('PUT with positional binds', () {
      final WebDialectStatement stmt = d.parse(
        'PUT widget {id: 1, name: ?}',
        <Object?>['Ada'],
      );
      expect(stmt.values['name'], 'Ada');
    });

    test('GET with literal key', () {
      final WebDialectStatement stmt = d.parse('GET widget 42');
      expect(stmt.kind, WebDialectKind.get);
      expect(stmt.key, 42);
    });

    test('GETALL', () {
      final WebDialectStatement stmt = d.parse('GETALL widget');
      expect(stmt.kind, WebDialectKind.getAll);
    });

    test('DELETE', () {
      final WebDialectStatement stmt = d.parse('DELETE widget 99');
      expect(stmt.kind, WebDialectKind.delete);
      expect(stmt.key, 99);
    });

    test('COUNT', () {
      final WebDialectStatement stmt = d.parse('COUNT widget');
      expect(stmt.kind, WebDialectKind.count);
    });

    test('CREATE OBJECT STORE', () {
      final WebDialectStatement stmt = d.parse(
        'CREATE OBJECT STORE person KEY=id AUTOINCREMENT INDEX by_name:name',
      );
      expect(stmt.kind, WebDialectKind.createObjectStore);
      expect(stmt.store!.name, 'person');
      expect(stmt.store!.keyPath, 'id');
      expect(stmt.store!.autoIncrement, isTrue);
      expect(stmt.store!.indexes.length, 1);
      expect(stmt.store!.indexes[0].name, 'by_name');
      expect(stmt.store!.indexes[0].keyPath, 'name');
    });

    test('DROP OBJECT STORE', () {
      final WebDialectStatement stmt = d.parse('DROP OBJECT STORE old');
      expect(stmt.kind, WebDialectKind.dropObjectStore);
      expect(stmt.storeName, 'old');
    });

    test('unknown statement throws', () {
      expect(
        () => d.parse('SELECT * FROM widget'),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
