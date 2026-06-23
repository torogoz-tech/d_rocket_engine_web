// 2.0.0 — Compat layer tests.
//
// Exercises the [DeferredWebQueryProvider]
// and [MigrationTracker] from
// `lib/src/testing/`. These compensate
// for the two shim quirks:
//
//   1. `tx.abort()` doesn't discard
//      writes on the in-memory shim
//      (idb_shim issue #55).
//   2. The in-memory shim doesn't
//      re-apply migrations on re-open.
//
// In production (real browser), neither
// quirk is present — the wrapper is
// for unit-test use only.

import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb.dart' as idb;
import 'package:idb_shim/idb_shim.dart' show idbFactoryMemory;
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    WebQueryProvider.factoryOverride = () => idbFactoryMemory;
  });

  group('DeferredWebQueryProvider (tx.abort compensation):', () {
    test('abort discards buffered writes', () async {
      final DeferredWebQueryProvider p = await DeferredWebQueryProvider.open(
        const WebEngineConfig(
          databaseName: 'compat_abort',
          version: 1,
          objectStores: <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
            ),
          ],
        ),
      );
      await p.beginTransactionAsync();
      await p.executeAsync('PUT user {id: 1, name: "Ada"}');
      await p.executeAsync('PUT user {id: 2, name: "Grace"}');
      // Roll back. The buffer is
      // discarded; the inner provider
      // never saw the writes.
      await p.rollbackAsync();
      // Read the inner state (no
      // transaction is open now, so
      // reads bypass the buffer).
      final List<Object?> rows =
          await p.selectAsync('SELECT * FROM "user"');
      expect(rows, isEmpty);
      await p.disposeAsync();
    });

    test('commit applies buffered writes', () async {
      final DeferredWebQueryProvider p = await DeferredWebQueryProvider.open(
        const WebEngineConfig(
          databaseName: 'compat_commit',
          version: 1,
          objectStores: <WebObjectStoreSchema>[
            WebObjectStoreSchema(
              name: 'user',
              keyPath: 'id',
              autoIncrement: true,
            ),
          ],
        ),
      );
      await p.beginTransactionAsync();
      await p.executeAsync('PUT user {id: 1, name: "Ada"}');
      await p.executeAsync('PUT user {id: 2, name: "Grace"}');
      await p.commitAsync();
      final List<Object?> rows =
          await p.selectAsync('SELECT * FROM "user"');
      expect(rows.length, 2);
      await p.disposeAsync();
    });

    test(
      'partial abort: writes before abort discarded, after still pending',
      () async {
        final DeferredWebQueryProvider p = await DeferredWebQueryProvider.open(
          const WebEngineConfig(
            databaseName: 'compat_partial',
            version: 1,
            objectStores: <WebObjectStoreSchema>[
              WebObjectStoreSchema(
                name: 'user',
                keyPath: 'id',
                autoIncrement: true,
              ),
            ],
          ),
        );
        // Pre-existing row.
        await p.executeAsync('PUT user {id: 1, name: "Ada"}');
        // Tx1: write Grace, then abort.
        await p.beginTransactionAsync();
        await p.executeAsync('PUT user {id: 2, name: "Grace"}');
        await p.rollbackAsync();
        // Tx2: write Hedy, then commit.
        await p.beginTransactionAsync();
        await p.executeAsync('PUT user {id: 3, name: "Hedy"}');
        await p.commitAsync();
        // Only Ada + Hedy should be
        // present; Grace was rolled
        // back.
        final List<Object?> rows =
            await p.selectAsync('SELECT * FROM "user"');
        expect(rows.length, 2);
        final Set<String> names = rows
            .map((Object? r) => (r as Map<String, Object?>)['name'] as String)
            .toSet();
        expect(names, <String>{'Ada', 'Hedy'});
        await p.disposeAsync();
      },
    );
  });

  group('MigrationTracker (migration replay compensation):', () {
    test('replayMissing invokes up() for missing migrations', () async {
      // The tracker is a pure-Dart
      // helper; we exercise it without
      // actually opening a shim (which
      // wouldn't fire onupgradeneeded
      // anyway).
      final MigrationTracker tracker = MigrationTracker();
      tracker.markApplied('db1', <int>[1]);
      expect(tracker.lastVersion('db1'), 1);
      // Calling replayMissing with
      // migrations at v2 and v3 should
      // call up() on both.
      final List<int> appliedVersions = <int>[];
      final _NoopExecutor exec = await _NoopExecutor.build();

      tracker.replayMissing(
        'db1',
        3,
        <WebMigration>[
          _RecordingStubMigration(2, appliedVersions),
          _RecordingStubMigration(3, appliedVersions),
          _RecordingStubMigration(1, appliedVersions),
        ],
        () => exec,
      );
      // The tracker re-runs the
      // missing migrations.
      expect(appliedVersions, <int>[2, 3]);
      // And the highest applied
      // version is now 3.
      expect(tracker.lastVersion('db1'), 3);
    });
  });
}

/// A WebMigration that records its
/// version in [record] when `up()` is
/// called. Used by the
/// `MigrationTracker` test.
class _RecordingStubMigration extends WebMigration {
  _RecordingStubMigration(this._v, this._record);
  final int _v;
  final List<int> _record;

  @override
  int get version => _v;

  @override
  void up(WebMigrationExecutor exec) {
    _record.add(_v);
  }
}

/// A no-op [WebMigrationExecutor] for
/// tests that don't need to operate
/// on the store (the stub migrations
/// just record their version). It uses
/// a real in-memory IDB handle so the
/// executor construction succeeds.
class _NoopExecutor extends WebMigrationExecutor {
  _NoopExecutor._(idb.Database db, idb.Transaction tx) : super(db, tx);

  static Future<_NoopExecutor> build() async {
    final idb.Database db = await idbFactoryMemory.open(
      'tracker_test',
      version: 1,
      onUpgradeNeeded: (idb.VersionChangeEvent event) {
        event.database.createObjectStore('meta', keyPath: 'k');
      },
    );
    final idb.Transaction tx = db.transaction('meta', 'readonly');
    return _NoopExecutor._(db, tx);
  }
}
