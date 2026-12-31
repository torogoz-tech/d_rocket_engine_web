// 2.0.0 — WebQueryProvider (IndexedDB).
//
// Implements [AsyncQueryProvider] on top of
// IndexedDB via `package:idb_shim`.
//
// The contract from d_rocket core:
//
//   - `executeAsync(sql, [binds])` — runs a
//     write statement (CREATE TABLE → create
//     object store, INSERT → put, UPDATE →
//     put, DELETE → delete).
//   - `selectAsync(sql, [binds])` — returns
//     a list of rows (each row is a Map).
//   - `lastInsertRowIdAsync()` — the
//     auto-increment key of the last put.
//   - `beginTransactionAsync()` /
//     `commitAsync()` / `rollbackAsync()`
//     — IndexedDB transactions (auto-commit
//     on the JS side; we model the
//     "explicit transaction" pattern).
//   - `disposeAsync()` — closes the DB.
//
// The `sql` parameter is a tiny "dialect"
// specific to the web engine (not SQL — the
// web engine speaks "object store + key
// path" syntax). See [WebDialect].

library;

import 'package:d_rocket/d_rocket.dart';
import 'package:idb_shim/idb.dart' as idb;
import 'package:idb_shim/idb_browser.dart' as idb_browser;

import '../indexeddb/indexeddb_dialect.dart';
import '../linq/web_sql_adapter.dart';
import '../migrations/web_migration.dart';
import '../web_engine.dart';

/// A database exception. Wraps any error
/// raised by the IndexedDB binding (or the
/// dialect parser).
class WebDatabaseException extends DatabaseException {
  /// Creates a [WebDatabaseException].
  WebDatabaseException(super.message, {super.cause});
}

/// The IndexedDB-backed [AsyncQueryProvider]
/// implementation.
///
/// The provider is **stateless across
/// requests** — it holds a single IndexedDB
/// database handle. The `lastInsertRowId`
/// state is per-transaction.
class WebQueryProvider implements AsyncQueryProvider {
  WebQueryProvider._(this._db, this._dialect, this._config);

  final idb.Database _db;
  final WebDialect _dialect;
  final WebEngineConfig _config;
  bool _isOpen = true;
  idb.Transaction? _tx;
  int? _lastInsertRowId;

  /// The raw IDB database handle.
  /// Exposed for the [WebSqlAdapter]
  /// (push-down) and advanced
  /// integrations. Prefer the public
  /// `executeAsync` / `selectAsync` API.
  idb.Database get dbHandle => _db;

  /// Whether the connection is still open.
  @override
  bool get isOpen => _isOpen;

  /// Opens the database against the
  /// IndexedDB factory. In production
  /// (browser), the factory is the global
  /// `indexedDB` object (via
  /// `idbFactoryWeb`). In tests, the caller
  /// can substitute a different factory
  /// (e.g. `idbFactoryMemory`).
  static Future<WebQueryProvider> open(WebEngineConfig config) async {
    final idb.IdbFactory factory = _defaultFactory();
    final List<WebMigration> migrations = _sortMigrations(config.migrations);
    final idb.Database db = await factory.open(
      config.databaseName,
      version: config.version,
      onUpgradeNeeded: (idb.VersionChangeEvent event) {
        final idb.Database upgraded = event.database;
        // 1) Ensure the v1 object stores
        // exist. Migrations may add more
        // stores, but the v1 set must be
        // present.
        for (final WebObjectStoreSchema schema in config.objectStores) {
          _createObjectStore(upgraded, schema);
        }
        // 2) Run the migrations whose
        // version is in
        // `(oldVersion, newVersion]`.
        final int oldVersion = event.oldVersion;
        final int newVersion = event.newVersion;
        for (final WebMigration m in migrations) {
          if (m.version > oldVersion && m.version <= newVersion) {
            m.up(WebMigrationExecutor(upgraded, event.transaction));
          }
        }
      },
    );
    return WebQueryProvider._(db, const WebDialect(), config);
  }

  /// Sorts migrations ascending by version.
  /// Stable sort (migrations with the same
  /// version keep their declaration order;
  /// the dev should not declare two
  /// migrations with the same version).
  static List<WebMigration> _sortMigrations(List<WebMigration> ms) {
    final List<WebMigration> sorted = List<WebMigration>.of(ms);
    sorted.sort(
        (WebMigration a, WebMigration b) => a.version.compareTo(b.version));
    return sorted;
  }

  /// The factory override (used by tests).
  static idb.IdbFactory Function()? factoryOverride;

  static idb.IdbFactory _defaultFactory() {
    if (factoryOverride != null) return factoryOverride!();
    return idb_browser.idbFactoryBrowser;
  }

  static void _createObjectStore(
    idb.Database db,
    WebObjectStoreSchema schema,
  ) {
    if (db.objectStoreNames.contains(schema.name)) return;
    final idb.ObjectStore store = db.createObjectStore(
      schema.name,
      keyPath: schema.keyPath,
      autoIncrement: schema.autoIncrement,
    );
    for (final WebIndexSchema idx in schema.indexes) {
      store.createIndex(idx.name, idx.keyPath, unique: idx.unique);
    }
  }

  @override
  Future<void> executeAsync(String sql, [List<Object?>? binds]) async {
    if (!_isOpen) {
      throw WebDatabaseException('database is closed');
    }
    try {
      final WebDialectStatement stmt = _dialect.parse(sql, binds);
      await _executeStatement(stmt);
    } on Object catch (e) {
      throw WebDatabaseException('execute failed: $sql', cause: e);
    }
  }

  @override
  Future<int?> executeAndReturnAffectedAsync(String sql,
      [List<Object?>? binds]) async {
    await executeAsync(sql, binds);
    return null;
  }

  Future<void> _executeStatement(WebDialectStatement stmt) async {
    switch (stmt.kind) {
      case WebDialectKind.put:
        final idb.ObjectStore store = _objectStore(stmt.storeName!);
        final Object? key = await store.put(stmt.values, stmt.key);
        if (key is int) _lastInsertRowId = key;
        return;
      case WebDialectKind.delete:
        final idb.ObjectStore store = _objectStore(stmt.storeName!);
        await store.delete(stmt.key!);
        return;
      case WebDialectKind.createObjectStore:
        _createObjectStore(_db, stmt.store!);
        return;
      case WebDialectKind.dropObjectStore:
        if (_db.objectStoreNames.contains(stmt.storeName!)) {
          _db.deleteObjectStore(stmt.storeName!);
        }
        return;
      case WebDialectKind.get:
      case WebDialectKind.getAll:
      case WebDialectKind.count:
        throw WebDatabaseException(
          'execute against a read statement: $stmt',
        );
    }
  }

  @override
  Future<List<Object?>> selectAsync(String sql, [List<Object?>? binds]) async {
    if (!_isOpen) {
      throw WebDatabaseException('database is closed');
    }
    // The d_rocket core LINQ system
    // emits SQL (via `Queryable._buildSelect`).
    // We route that SQL through the
    // [WebSqlAdapter] which translates the
    // subset we care about into the
    // web dialect (GETALL / COUNT) and
    // applies WHERE / ORDER BY / LIMIT in
    // Dart. See `lib/src/linq/web_sql_adapter.dart`.
    if (_looksLikeDartRocketLinqSql(sql)) {
      try {
        return await _linqAdapter.selectAsync(sql, binds ?? <Object?>[]);
      } on Object catch (e) {
        throw WebDatabaseException('LINQ select failed: $sql', cause: e);
      }
    }
    try {
      final WebDialectStatement stmt = _dialect.parse(sql, binds);
      return await _executeQuery(stmt);
    } on Object catch (e) {
      throw WebDatabaseException('select failed: $sql', cause: e);
    }
  }

  /// Detects whether [sql] is a SQL
  /// fragment produced by d_rocket's LINQ
  /// system (vs. a raw web-dialect
  /// statement). The discriminator is
  /// "starts with SELECT" or "starts with
  /// CREATE / DROP / DELETE / etc." — but
  /// the web dialect has no SELECT /
  /// CREATE / DROP, so a leading
  /// `SELECT` is unambiguous.
  bool _looksLikeDartRocketLinqSql(String sql) {
    final String t = sql.trimLeft().toUpperCase();
    return t.startsWith('SELECT') || t.startsWith('WITH');
  }

  late final WebSqlAdapter _linqAdapter = WebSqlAdapter(this)..config = _config;

  Future<List<Object?>> _executeQuery(WebDialectStatement stmt) async {
    switch (stmt.kind) {
      case WebDialectKind.get:
        final idb.ObjectStore store = _objectStore(stmt.storeName!);
        final Object? row = await store.getObject(stmt.key!);
        return row == null
            ? <Object?>[]
            : <Object?>[row as Map<String, Object?>];
      case WebDialectKind.getAll:
        final idb.ObjectStore store = _objectStore(stmt.storeName!);
        return <Object?>[...await store.getAll()];
      case WebDialectKind.count:
        final idb.ObjectStore store = _objectStore(stmt.storeName!);
        final int? count = await store.count();
        return <Object?>[
          <String, Object?>{'count': count}
        ];
      case WebDialectKind.put:
      case WebDialectKind.delete:
      case WebDialectKind.createObjectStore:
      case WebDialectKind.dropObjectStore:
        throw WebDatabaseException(
          'select against a write statement: $stmt',
        );
    }
  }

  idb.ObjectStore _objectStore(String name) {
    final idb.Transaction? tx = _tx;
    if (tx != null) {
      return tx.objectStore(name);
    }
    final idb.Transaction t = _db.transaction(name, 'readwrite');
    return t.objectStore(name);
  }

  @override
  Future<int> lastInsertRowIdAsync() async {
    final int? id = _lastInsertRowId;
    if (id == null) {
      throw WebDatabaseException('no last_insert_rowid available');
    }
    return id;
  }

  @override
  Future<void> beginTransactionAsync() async {
    if (_tx != null) {
      throw WebDatabaseException(
        'nested transactions are not supported in the MVP',
      );
    }
    // No-op: the IndexedDB transaction is
    // started lazily on the first object store
    // access in `_objectStore`. We track
    // `_tx` as a marker that we're "in a
    // transaction" so `commit` / `rollback`
    // can resolve the JS-side promise.
    _tx = _db.transaction(
      List<String>.from(_db.objectStoreNames),
      'readwrite',
    );
  }

  @override
  Future<void> commitAsync() async {
    final idb.Transaction? tx = _tx;
    _tx = null;
    await tx?.completed;
  }

  @override
  Future<void> rollbackAsync() async {
    final idb.Transaction? tx = _tx;
    _tx = null;
    // IndexedDB doesn't have explicit
    // rollback — aborting the transaction
    // discards all writes. The `tx.abort()`
    // call on the idb_shim side does this.
    //
    // We do NOT await `tx.completed` after
    // `abort()`: the in-memory shim
    // completes the future with an
    // `Aborted` error, and the real
    // browser IndexedDB API also resolves
    // the transaction abnormally. We just
    // call `abort()` (which is synchronous
    // and synchronous-effect) and return.
    if (tx != null) {
      try {
        tx.abort();
      } on Object {
        // Best-effort.
      }
    }
  }

  @override
  Future<void> disposeAsync() async {
    if (!_isOpen) return;
    _isOpen = false;
    try {
      _db.close();
    } on Object {
      // Best-effort.
    }
  }
}
