# Changelog

All notable changes to `d_rocket_engine_web` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

Future changes will be listed here.

## [2.7.0] — 2026-12-09

### Compatibility

* Aligned the IndexedDB engine package with d_rocket 2.7.0.
* Kept browser-only execution and the existing deterministic shim tests
  explicit in the compatibility matrix.

## [2.1.0] — Unreleased

### Compatibility

* Aligned the package with the d_rocket 2.1.0 lockstep release.
* Preserved IndexedDB migrations, async query execution and browser support.
* Kept browser-only pushdown checks skip-gated when the real Chrome runtime
  is not available; the in-memory shim remains the deterministic test path.

## [2.0.0] — 2026-06-22

Initial release. The web engine for d_rocket 2.0.

* **New engine.** `WebDb` is the IndexedDB-backed
  database facade. Works in any browser that
  supports IndexedDB (every modern browser).
* **Pure Dart, no Rust.** Backed by `package:idb_shim`
  (the canonical Dart wrapper for IndexedDB). No
  flutter_rust_bridge, no WASM binary, no native
  binding.
* **`AsyncQueryProvider` implementation.** The
  `WebQueryProvider` translates the engine-agnostic
  query contract into IndexedDB operations
  (object store CRUD + index lookups).
* **Versioned migrations.** The web engine uses
  IndexedDB's `onupgradeneeded` event for schema
  migrations (no DDL — IndexedDB is schema-flexible
  within a version, schema-strict across versions).
* **Tested.** Includes a contract test (in-memory
  mock IDB) and a browser smoke test (runs under
  `flutter test --platform chrome`).
