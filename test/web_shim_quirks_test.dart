// 2.0.0 — Shim quirks: document what the
// in-memory shims do (and don't do) on
// the operations that matter for
// rollback and migration preservation.
//
// ## What this file proves
//
// `idbFactoryMemory` and
// `idbFactoryMemoryFs` (the sembast
// in-memory filesystem factory) are
// both shims, not real IndexedDB
// implementations. They have known
// limitations that the BROWSER test
// (`test/browser/web_db_browser_test.dart`)
// is the only source of truth for:
//
//   - `tx.abort()` does not discard
//     queued writes on the in-memory
//     shims (idb_shim issue #55). The
//     data is committed even after
//     `abort()`.
//   - Re-opening the same database
//     name on the in-memory shims
//     creates a fresh database (the
//     shim doesn't persist data
//     across calls).
//
// For these operations, the browser
// test is the ONLY verifier. The unit
// tests must NOT assert
// rollback/migration behavior on the
// shim — they would give false
// confidence.

import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb_shim.dart'
    show idbFactoryMemory, idbFactoryMemoryFs;
import 'package:test/test.dart';

void main() {
  group('In-memory shim quirks (documented):', () {
    test(
      'idbFactoryMemory: tx.abort() is documented as no-op',
      () async {
        // On the in-memory shim,
        // `tx.abort()` does NOT
        // discard queued writes
        // (idb_shim issue #55). The
        // browser test is the only
        // place where true rollback
        // is verified. We do not
        // assert anything here — we
        // just verify that the
        // engine doesn't throw on
        // the call.
        WebQueryProvider.factoryOverride = () => idbFactoryMemory;
        try {
          final WebQueryProvider p = await WebQueryProvider.open(
            const WebEngineConfig(
              databaseName: 'shim_abort_doc',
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
          // The abort does NOT throw,
          // even on the shim.
          await p.rollbackAsync();
          await p.disposeAsync();
        } finally {
          WebQueryProvider.factoryOverride = null;
        }
      },
    );

    test(
      'idbFactoryMemoryFs: tx.abort() is also a documented no-op',
      () async {
        WebQueryProvider.factoryOverride = () => idbFactoryMemoryFs;
        try {
          final WebQueryProvider p = await WebQueryProvider.open(
            const WebEngineConfig(
              databaseName: 'shim_abort_fs_doc',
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
          await p.rollbackAsync();
          // Whatever the shim did, the
          // engine didn't throw.
          await p.disposeAsync();
        } finally {
          WebQueryProvider.factoryOverride = null;
        }
      },
    );
  });
}
