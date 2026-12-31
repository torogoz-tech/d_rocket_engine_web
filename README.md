# d_rocket_engine_web

<p align="center">
  <img src="assets/banner.png" alt="d_rocket_engine_web banner" width="100%">
</p>

Web engine for the [d_rocket 3.0](https://pub.dev/packages/d_rocket)
framework. Provides a `DbContext` backed by the browser's
**IndexedDB** via the pure-Dart
[`idb_shim`](https://pub.dev/packages/idb_shim) wrapper.

No Rust, no WASM, no native binding — works in any browser that
supports IndexedDB (every browser since IE 10 / iOS 8 / Chrome 24).

## Install

```yaml
dependencies:
  d_rocket: ^3.0.0
  d_rocket_engine_web: ^3.0.0
```

## Quick start

```dart
import 'package:d_rocket/d_rocket.dart';
import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';

void main() async {
  // Register the web engine once at app boot.
  dRocketWeb(
    config: const WebEngineConfig(databaseName: 'my-app-db'),
  );
  // Open an IndexedDB-backed database.
  final db = await WebDb.open();
  // ...
}
```

> **Note:** `WebDb` is the web engine's concrete Db
> implementation, exposed by `d_rocket_engine_web`. It is
> API-compatible with `Db` for the engine-agnostic subset
> (`WebDb.open`, `WebDb.set<T>()`, etc.).

### Durable browser sync state

Use `IndexedDbSyncStateStore` when sync must survive browser restarts. It
persists the client id and watermark transactionally and can clear itself on
logout:

```dart
final syncState = await IndexedDbSyncStateStore.open(
  databaseName: 'my-app',
);
syncState.registerIdentityLogout(identity);
```

## Engines

`d_rocket` is **engine-agnostic**. The runtime core (`d_rocket`)
ships no driver code; you pick one engine per platform:

| Engine | Backend | Platform |
|---|---|---|
| `d_rocket_engine_sqlite` | `package:sqlite3` | iOS, Android, macOS, Linux, Windows |
| `d_rocket_engine_postgres` | `package:postgres` | Server, native |
| `d_rocket_engine_web` | IndexedDB (via `idb_shim`) | Web (browser, Flutter web) |

## Limitations

- The package is a thin wrapper around `idb_shim`. All
  `idb_shim` limitations apply (no `LIKE` / regex on the DB
  side; no full-text search; transactions are per-tab).
- Browser-tab isolation: each tab has its own database
  connection. Cross-tab live queries are NOT supported
  (use `BroadcastChannel` or a websocket layer for that).
- The `LIKE` operator is implemented in Dart (not in
  IndexedDB), so `where_(o => o.name.like_('%al%'))` is
  slower than a `where_(o => o.name == 'alice')`.

## Tests

The VM suite contains 62 tests across 8 files. Five cursor cases are
conditional skips because the in-memory shim does not honor `openCursor`
exactly like the browser does; the real browser path is verified by
`flutter test --platform chrome`, which currently runs 73 tests.

Queries that require an IndexedDB cursor for ordering or limits are evaluated
through d_rocket's in-memory fallback. This is intentional: browser
transactions may become inactive between cursor operations, while the
fallback preserves the same query semantics without exposing an intermittent
`InvalidStateError`.

```bash
# VM-side (in-memory shim):
dart test

# Browser-side:
flutter test --platform chrome
```

## License

MIT — see [LICENSE](https://github.com/torogoz-tech/d_rocket_engine_web/blob/main/LICENSE). Copyright (c) 2026 Torogoz Tech.

## Author

**Abner Velasco** — *Arquitecto de Soluciones*

[![LinkedIn](https://img.shields.io/badge/LinkedIn-Abner%20Velasco-0A66C2?style=for-the-badge&logo=linkedin&logoColor=white)](https://www.linkedin.com/in/abnervelasco/)
