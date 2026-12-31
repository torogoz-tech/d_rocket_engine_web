// 2.0.0 — WebDb (IndexedDB) facade.
//
// The user-facing entry point for d_rocket's
// web engine. Extends `DbContext` and
// wires the web engine's [WebQueryProvider]
// so the user gets the same `set<T>` /
// `saveChanges` / `migrate` / `close` API
// as the SQLite engine.
//
// ## Example
//
// ```dart
// final db = await WebDb.open(
//   config: WebEngineConfig(databaseName: 'my_app'),
// );
// await db.set<Person>().addAsync(person);
// final people = await db.set<Person>()
//     .asQueryable()
//     .where((p) => p.age >= 18)
//     .toListAsync_();
// await db.close();
// ```

library;

import 'package:d_rocket/d_rocket.dart';

import 'sql/query_provider.dart';
import 'web_engine.dart';

/// (Web-First): the user-facing database
/// facade. Extends [DbContext] and wires a
/// [WebQueryProvider] (IndexedDB) as the
/// underlying storage.
class WebDb extends DbContext {
  WebDb._(this._provider);

  /// The underlying storage provider.
  final WebQueryProvider _provider;

  /// Whether the connection is still
  /// alive. `false` after [close] has been
  /// called.
  bool get isOpen => _provider.isOpen;

  /// Opens a connection to the IndexedDB
  /// database named in [config]. Registers
  /// the web engine if not already done.
  static Future<WebDb> open({WebEngineConfig? config}) async {
    // Register the engine if not done
    // already. The dev can also call
    // `dRocketWeb(config: ...)` at the start
    // of `main()` for explicit registration.
    try {
      EngineRegistry.findOrThrow;
    } on StateError {
      EngineRegistry.register(WebEngine(config));
    }
    final WebEngineConfig effectiveConfig = config ?? const WebEngineConfig();
    final WebQueryProvider provider =
        await WebQueryProvider.open(effectiveConfig);
    return WebDb._(provider);
  }

  /// Closes the connection.
  Future<void> close() => _provider.disposeAsync();

  /// Builder for [DbSet]s. The async
  /// provider is auto-attached here (not
  /// in the constructor — `attachAsyncProvider`
  /// is on `DbSet`, not `DbContext`) so the
  /// user never has to call it themselves.
  @override
  DbSet<T> createDbSet<T>(EntityMeta Function() m) {
    // The DbSet constructor requires sync
    // callbacks (for the back-compat path).
    // The async path is the default — we
    // attach the web provider via
    // `attachAsyncProvider` (below). The
    // sync callbacks throw because the user
    // is expected to use the `*Async` methods.
    return DbSet<T>(
      metaAccessor: m,
      tracker: changeTracker,
      execute: (String sql, List<Object?> binds) {
        throw UnsupportedError(
          'DbSet.execute() is sync-only. Use the `*Async` '
          'methods (e.g. `addAsync`, `selectAsync`) or '
          'await `db.saveChangesAsync()`.',
        );
      },
      select: (String sql, List<Object?> binds) {
        throw UnsupportedError(
          'DbSet.select() is sync-only. Use '
          '`db.set<T>().asQueryable().toListAsync_()`.',
        );
      },
      lastInsertRowId: () {
        throw UnsupportedError(
          'DbSet.lastInsertRowId() is sync-only. '
          'Use the `*Async` methods.',
        );
      },
    ).attachAsyncProvider(_provider).attach<WebQueryProvider>(_provider);
  }
}
