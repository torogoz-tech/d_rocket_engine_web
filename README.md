# d_rocket_engine_web

<p align="center">
  <img src="https://coresg-normal.trae.ai/api/ide/v1/text_to_image?prompt=A%20modern%2C%20sleek%20rocket%20launching%20through%20a%20stylized%20database%20disk%2C%20with%20a%20trail%20of%20code%20streams%20representing%20six%20layers%20%28serialization%2C%20REST%2C%20LINQ%2C%20ORM%2C%20sync%2C%20realtime%29%2C%20deep%20navy%20blue%20to%20electric%20cyan%20gradient%2C%20geometric%20hexagonal%20accents%2C%20professional%20Dart%20framework%20brand%20banner%2C%20clean%20composition%2C%20no%20text&image_size=landscape_16_9" alt="d_rocket_engine_web banner" width="100%">
</p>

Web engine for the [d_rocket 2.0](https://pub.dev/packages/d_rocket)
framework. Provides a `DbContext` backed by the browser's
**IndexedDB** via the pure-Dart
[`idb_shim`](https://pub.dev/packages/idb_shim) wrapper.

No Rust, no WASM, no native binding — works in any browser that
supports IndexedDB (every browser since IE 10 / iOS 8 / Chrome 24).

## Install

```yaml
dependencies:
  d_rocket: ^2.0.0
  d_rocket_engine_web: ^2.0.0
```

## Quick start

```dart
import 'package:d_rocket/d_rocket.dart';
import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';

void main() async {
  // Register the web engine once at app boot.
  dRocketWeb();
  // Open an IndexedDB-backed database.
  final db = await WebDb.open(name: 'my-app-db');
  // ...
}
```

> **Note:** `WebDb` is the web engine's concrete Db
> implementation, exposed by `d_rocket_engine_web`. It is
> API-compatible with `Db` for the engine-agnostic subset
> (`WebDb.open`, `WebDb.set<T>()`, etc.).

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

74 tests across 7 files. 5 are conditional skips because
the in-memory shim doesn't honor `openCursor` exactly like
the browser does; the real browser path is verified by
`flutter test --platform chrome`.

```bash
# VM-side (in-memory shim):
dart test

# Browser-side:
flutter test --platform chrome
```

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 Torogoz Tech.

## Author

**Abner Velasco** — *Arquitecto de Soluciones*

[![LinkedIn](https://img.shields.io/badge/LinkedIn-Abner%20Velasco-0A66C2?style=for-the-badge&logo=linkedin&logoColor=white)](https://www.linkedin.com/in/abnervelasco/)
