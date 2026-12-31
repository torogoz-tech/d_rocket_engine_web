/// 🚀 d_rocket_engine_web — web engine for
/// d_rocket 3.0.
///
/// The runtime that powers the
/// `WebDb` / `DbContext` / `DbSet` / LINQ
/// `Queryable` / versioned-migrations stack
/// of [d_rocket](https://pub.dev/packages/d_rocket),
/// for the **browser** — backed by IndexedDB
/// (the browser's native database).
///
/// ## What this package is
///
/// `d_rocket` is engine-agnostic. Each database
/// backend (SQLite, Postgres, IndexedDB, ...)
/// ships as its own `d_rocket_engine_*` package.
/// This package is the **web (browser)**
/// implementation. Unlike the SQLite / Postgres
/// engines (which use FFI to a native binding),
/// this engine uses **IndexedDB** — the database
/// the browser already provides.
///
/// ## Why IndexedDB and not SQLite-in-WASM
///
/// Other web engines in the d_rocket ecosystem
/// could ship SQLite compiled to WASM, but that
/// approach:
///
/// * Requires a Rust toolchain (1.94+) to compile
///   the binding at `dart pub get` time.
/// * Adds 10-20 MB to the page bundle.
/// * Adds a 1-2 s cold-start (WASM compilation).
/// * Provides no offline-first benefit over what
///   IndexedDB already gives us.
///
/// IndexedDB is built into every modern browser,
/// indexed, transactional, persistent across
/// sessions, and quota-aware. We use
/// [`package:idb_shim`](https://pub.dev/packages/idb_shim)
/// — the canonical pure-Dart wrapper.
///
/// ## Usage
///
/// ```yaml
/// # pubspec.yaml
/// dependencies:
///   d_rocket: ^3.0.0
///   d_rocket_engine_web: ^3.0.0
/// ```
///
/// ```dart
/// import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
///
/// void main() async {
///   // Required: register the web engine once
///   // at app startup.
///   dRocketWeb(
///     config: WebEngineConfig(
///       databaseName: 'my_app',
///       version: 1,
///     ),
///   );
///   initializeD();
///   final db = await WebDb.open();
/// }
/// ```
library;

import 'package:d_rocket/d_rocket.dart';

import 'src/web_engine.dart';

// Re-export d_rocket core so consumers can
// import everything they need from
// `d_rocket_engine_web`. The engine package is
// the canonical entry point for the Db-based
// stack on the browser.
export 'package:d_rocket/d_rocket.dart';

export 'src/indexeddb/indexeddb_dialect.dart';
export 'src/linq/web_sql_adapter.dart';
export 'src/migrations/web_migration.dart';
export 'src/sql/query_provider.dart';
export 'src/sync/indexeddb_sync_state_store.dart';
export 'src/testing/deferred_provider.dart';
export 'src/testing/migration_tracker.dart';
export 'src/web_db.dart';
export 'src/web_engine.dart';

/// Top-level registration helper. Call once at
/// app startup before any `WebDb.open` call.
/// Idempotent — calling it twice replaces the
/// previously registered engine with a fresh
/// `WebEngine` (the `EngineRegistry` only
/// holds one slot).
///
/// The optional [config] is passed to the
/// `WebEngine`. If null, the engine uses
/// `WebEngineConfig(databaseName: 'd_rocket')`
/// and version 1.
void dRocketWeb({WebEngineConfig? config}) {
  EngineRegistry.register(WebEngine(config));
}
