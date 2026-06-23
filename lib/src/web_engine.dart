// 2.0.0 — Web (IndexedDB) engine config + DbEngine impl.
//
// The web engine uses the browser's IndexedDB.
// IndexedDB doesn't have SQL or a native
// library — the "config" is just a database
// name, a version (for schema migrations),
// and the optional list of object stores
// (the IndexedDB equivalent of "tables") to
// create at version 1.

library;

import 'package:d_rocket/d_rocket.dart';

import 'migrations/web_migration.dart';
import 'sql/query_provider.dart';

/// A description of a single IndexedDB
/// object store. Equivalent to a "CREATE TABLE"
/// in SQL.
class WebObjectStoreSchema {
  /// Creates a [WebObjectStoreSchema].
  const WebObjectStoreSchema({
    required this.name,
    this.keyPath,
    this.autoIncrement = false,
    this.indexes = const <WebIndexSchema>[],
  });

  /// The object store name (used as the
  /// table name in d_rocket's DbContext).
  final String name;

  /// The key path (e.g. `id`). If null,
  /// IndexedDB uses out-of-line keys (the
  /// caller provides the key explicitly
  /// on each `put`).
  final String? keyPath;

  /// Whether to auto-increment the key.
  /// Only meaningful when [keyPath] is set
  /// and points to a numeric column.
  final bool autoIncrement;

  /// The indexes to create on this store.
  final List<WebIndexSchema> indexes;
}

/// A description of a single index on an
/// object store. Equivalent to `CREATE INDEX`
/// in SQL.
class WebIndexSchema {
  /// Creates a [WebIndexSchema].
  const WebIndexSchema({
    required this.name,
    required this.keyPath,
    this.unique = false,
  });

  /// The index name.
  final String name;

  /// The key path (the column to index).
  final String keyPath;

  /// Whether the index enforces uniqueness.
  final bool unique;
}

/// The configuration for the web engine.
///
/// IndexedDB has a single `version` integer
/// per database; the engine uses this to drive
/// `onupgradeneeded` events. Bump the version
/// when you add an object store or change a
/// schema (the engine will run the
/// migration script between the old and new
/// versions).
class WebEngineConfig {
  /// Creates a [WebEngineConfig].
  const WebEngineConfig({
    this.databaseName = 'd_rocket',
    this.version = 1,
    this.objectStores = const <WebObjectStoreSchema>[],
    this.migrations = const <WebMigration>[],
  });

  /// The IndexedDB database name. Browsers
  /// scope IndexedDB databases by origin, so
  /// different apps on the same domain see
  /// different databases.
  final String databaseName;

  /// The IndexedDB schema version. Bump
  /// when you change [objectStores] or add
  /// a [WebMigration] with the matching
  /// version. IndexedDB requires
  /// monotonically increasing versions.
  final int version;

  /// The object stores to create at version
  /// 1 (or to ensure exist at later
  /// versions). If empty, the engine will
  /// auto-discover stores from the
  /// [EntityMeta]s registered with the
  /// [DbContext].
  final List<WebObjectStoreSchema> objectStores;

  /// The migrations to apply when the
  /// version is bumped. The engine sorts
  /// them by [WebMigration.version] and
  /// runs every migration whose version is
  /// in `(oldVersion, version]`.
  ///
  /// The v1 [objectStores] are applied
  /// BEFORE the migrations; the migrations
  /// are applied for the delta
  /// `(oldVersion, version]`.
  final List<WebMigration> migrations;
}

/// The web engine. Owns the IndexedDB
/// database handle and produces
/// [AsyncQueryProvider]s.
class WebEngine implements DbEngine {
  /// Creates a [WebEngine] with the given
  /// [config]. If [config] is null, a
  /// default `WebEngineConfig(databaseName:
  /// 'd_rocket', version: 1)` is used.
  WebEngine([this.config]);

  /// The engine config. May be null at
  /// construction time and filled in later.
  WebEngineConfig? config;

  @override
  String get name => 'web';

  @override
  bool get isAvailable => true;

  @override
  Future<AsyncQueryProvider> open({
    String? path,
    String? password,
    Object? encryptionConfig,
  }) async {
    final WebEngineConfig cfg = config ??
        const WebEngineConfig();
    return WebQueryProvider.open(cfg);
  }
}
