// 2.0.0 — WebMigration DSL.
//
// IndexedDB has no DDL (no CREATE TABLE /
// ALTER TABLE). The migration primitive
// is `onupgradeneeded`, which fires when
// the dev bumps the database version
// integer. Between `oldVersion` and
// `newVersion`, the dev can:
//
//   - create object stores
//   - delete object stores
//   - create indexes
//   - delete indexes
//
// The web engine exposes a small DSL
// ([WebMigration] + [WebMigrationExecutor])
// that mirrors the SQL migration DSL in
// `d_rocket_engine_sqlite`. The shape:
//
// ```dart
// class _002AddEmailIndex extends WebMigration {
//   @override
//   int get version => 2;
//
//   @override
//   void up(WebMigrationExecutor exec) {
//     exec.addIndex('user', WebIndexSchema(
//       name: 'by_email',
//       keyPath: 'email',
//       unique: true,
//     ));
//   }
// }
// ```
//
// Migrations are passed in
// [WebEngineConfig.migrations]. The engine
// sorts them by [WebMigration.version] and
// runs `m.up(exec)` for every i in
// `[oldVersion, newVersion)`. The
// [WebMigrationExecutor] methods are thin
// wrappers over the IDB API on the
// `idb.Database` handle exposed by
// `onupgradeneeded`.
//
// Migrations are forward-only in 2.0:
// there is no `down()` method. The dev
// who needs to roll back a release can
// bump the version DOWN in a new release
// and apply the inverse operations.

library;

import 'package:idb_shim/idb.dart' as idb;

import '../web_engine.dart';

/// A migration step. Subclass and override
/// [version] (the target version this
/// migration migrates TO) and [up] (the
/// migration logic).
///
/// The engine sorts migrations by
/// [version] ascending and runs every
/// migration whose version is in
/// `(oldVersion, newVersion]`. Migrations
/// with versions below `oldVersion` are
/// skipped; migrations with versions above
/// `newVersion` are NOT applied.
abstract class WebMigration {
  /// Creates a [WebMigration].
  const WebMigration();

  /// The schema version this migration
  /// migrates TO. The engine will apply
  /// this migration iff
  /// `oldVersion < version <= newVersion`.
  int get version;

  /// Apply the migration. Use the
  /// [WebMigrationExecutor] to add / remove
  /// object stores and indexes.
  void up(WebMigrationExecutor exec);
}

/// The operations available inside
/// [WebMigration.up]. Wraps the raw
/// `idb.Database` and `idb.Transaction`
/// handles that IndexedDB exposes during
/// `onupgradeneeded`.
///
/// The methods on this class are THIN
/// wrappers over the idb_shim API. They
/// are not safe to call outside of the
/// `onupgradeneeded` callback (calling
/// them at any other time throws).
class WebMigrationExecutor {
  WebMigrationExecutor(this._db, this._tx);

  final idb.Database _db;
  final idb.Transaction _tx;

  /// Creates an object store. Mirrors
  /// `idb.Database.createObjectStore` but
  /// takes a [WebObjectStoreSchema] for
  /// consistency with the v1
  /// [WebEngineConfig.objectStores] path.
  void addObjectStore(WebObjectStoreSchema schema) {
    if (_db.objectStoreNames.contains(schema.name)) {
      return;
    }
    final idb.ObjectStore store = _db.createObjectStore(
      schema.name,
      keyPath: schema.keyPath,
      autoIncrement: schema.autoIncrement,
    );
    for (final WebIndexSchema idx in schema.indexes) {
      store.createIndex(idx.name, idx.keyPath, unique: idx.unique);
    }
  }

  /// Removes an object store. No-op if
  /// the store does not exist (idempotent
  /// migrations).
  void removeObjectStore(String name) {
    if (_db.objectStoreNames.contains(name)) {
      _db.deleteObjectStore(name);
    }
  }

  /// Creates an index on an existing
  /// object store. No-op if the index
  /// already exists. Throws if the
  /// object store does not exist.
  void addIndex(String storeName, WebIndexSchema index) {
    final idb.ObjectStore store = _getStore(storeName);
    if (store.indexNames.contains(index.name)) {
      return;
    }
    store.createIndex(index.name, index.keyPath, unique: index.unique);
  }

  /// Removes an index. No-op if the
  /// index does not exist (idempotent).
  void removeIndex(String storeName, String indexName) {
    final idb.ObjectStore store = _getStore(storeName);
    if (store.indexNames.contains(indexName)) {
      store.deleteIndex(indexName);
    }
  }

  idb.ObjectStore _getStore(String name) {
    if (!_db.objectStoreNames.contains(name)) {
      throw StateError('object store "$name" does not exist; '
          'create it with addObjectStore first');
    }
    // Inside an upgrade, `objectStore` is
    // accessible from the versionchange
    // transaction. idb_shim exposes the
    // transaction on the VersionChangeEvent
    // (event.transaction); the engine passes
    // it to the executor.
    return _tx.objectStore(name);
  }
}
