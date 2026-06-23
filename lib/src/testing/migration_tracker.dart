// 2.0.0 — MigrationTracker (test-only).
//
// A tiny in-Dart store of "which
// migrations have been applied to a
// given (databaseName, version)
// tuple". The sembast in-memory shim
// does NOT reliably re-apply migrations
// on re-open, AND it does NOT persist
// data across `factory.open` calls in
// the test environment. This tracker is
// a shim-level workaround that lets
// the unit tests verify the migration
// engine's logic end-to-end (bump
// version, re-open, see the schema
// updated) without depending on the
// shim's `onupgradeneeded` callback.
//
// ## How it works
//
// On the first `open`, the test calls
// `tracker.markApplied(dbName, version,
// migrationIds)`. On subsequent opens
// at a higher version, the test calls
// `tracker.replayMissing(dbName,
// currentVersion, migrations)` — this
// invokes `m.up(exec)` for every
// migration whose version is in
// `(tracker.lastVersion, newVersion]`.
//
// In production (real browser), this
// tracker is NOT used — the browser's
// `onupgradeneeded` is the source of
// truth.

library;

import 'package:idb_shim/idb.dart' as idb;

import '../migrations/web_migration.dart';

class MigrationTracker {
  /// Map: (databaseName) → set of
  /// versions that have been applied.
  final Map<String, Set<int>> _applied = <String, Set<int>>{};

  /// Records that [versions] have been
  /// applied to [databaseName].
  void markApplied(String databaseName, Iterable<int> versions) {
    final Set<int> set = _applied.putIfAbsent(
      databaseName,
      () => <int>{},
    );
    set.addAll(versions);
  }

  /// Returns the highest applied
  /// version for [databaseName], or
  /// 0 if none.
  int lastVersion(String databaseName) {
    final Set<int>? set = _applied[databaseName];
    if (set == null || set.isEmpty) return 0;
    return set.reduce((int a, int b) => a > b ? a : b);
  }

  /// Re-applies the migrations whose
  /// version is in
  /// `(lastVersion, newVersion]`. The
  /// caller is responsible for opening
  /// the underlying [idb.Database] and
  /// providing an [execBuilder] that
  /// builds a [WebMigrationExecutor]
  /// from the (db, tx) pair. The tracker
  /// itself does NOT touch the database
  /// — it just orchestrates the `up()`
  /// calls. Idempotent: already-applied
  /// versions are skipped.
  void replayMissing(
    String databaseName,
    int newVersion,
    List<WebMigration> migrations,
    WebMigrationExecutor Function() execBuilder,
  ) {
    final int from = lastVersion(databaseName);
    for (final WebMigration m in migrations) {
      if (m.version > from && m.version <= newVersion) {
        m.up(execBuilder());
        markApplied(databaseName, <int>[m.version]);
      }
    }
  }
}
