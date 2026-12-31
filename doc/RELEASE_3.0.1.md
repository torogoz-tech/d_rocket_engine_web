# d_rocket_engine_web 3.0.1

This maintenance release hardens the runtime contract and adds regression
coverage for the coordinated 3.0.1 package family.

Aligned with the d_rocket 3.0.0 core contract. The browser engine provides
IndexedDB persistence, migrations and its documented deterministic fallback
for queries that cannot use browser push-down.

SQLite-specific SQL behavior is not claimed for the Web engine.

`IndexedDbSyncStateStore` is included for Layer 5 browser consumers. It stores
the sync client id and watermark in a transactionally completed IndexedDB
record, supports clear-on-logout registration and is covered by VM shim tests
and a real Chrome IndexedDB smoke test for write, clear and close/reopen
recovery. It is separate from the
`FileSyncStateStore` conditional export in the core package because browser
code cannot use `dart:io`.
