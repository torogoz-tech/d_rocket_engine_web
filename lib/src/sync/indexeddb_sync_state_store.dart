import 'package:d_rocket/d_rocket.dart';
import 'package:idb_shim/idb.dart' as idb;
import 'package:idb_shim/idb_browser.dart' as idb_browser;

/// Persists synchronization identity state in browser IndexedDB.
///
/// This store is the web counterpart of d_rocket's VM file-backed store. It
/// keeps the sync client id and watermark in one record and can be registered
/// with [IdentitySessionManager] so logout clears the persisted state.
class IndexedDbSyncStateStore implements SyncStateStore {
  IndexedDbSyncStateStore._(this._db, this._storeName);

  static const String _defaultStoreName = 'd_rocket_sync_state';
  static const String _recordKey = 'state';

  final idb.Database _db;
  final String _storeName;
  bool _closed = false;

  /// Opens an IndexedDB-backed sync state store.
  ///
  /// [factory] is optional and is primarily useful for tests. Production web
  /// code uses the browser IndexedDB factory by default.
  static Future<IndexedDbSyncStateStore> open({
    String databaseName = 'd_rocket',
    String storeName = _defaultStoreName,
    idb.IdbFactory? factory,
  }) async {
    final idb.IdbFactory effectiveFactory =
        factory ?? idb_browser.idbFactoryBrowser;
    final idb.Database database = await effectiveFactory.open(
      databaseName,
      version: 1,
      onUpgradeNeeded: (idb.VersionChangeEvent event) {
        if (!event.database.objectStoreNames.contains(storeName)) {
          event.database.createObjectStore(storeName);
        }
      },
    );
    return IndexedDbSyncStateStore._(database, storeName);
  }

  idb.Transaction _transaction(String mode) {
    if (_closed) {
      throw StateError('IndexedDbSyncStateStore is closed.');
    }
    return _db.transaction(_storeName, mode);
  }

  Future<Map<String, Object?>> _read() async {
    final idb.Transaction transaction = _transaction('readonly');
    final Object? value =
        await transaction.objectStore(_storeName).getObject(_recordKey);
    await transaction.completed;
    if (value is Map) {
      return <String, Object?>{
        for (final MapEntry<Object?, Object?> entry in value.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    }
    return <String, Object?>{};
  }

  Future<void> _write(Map<String, Object?> value) async {
    final idb.Transaction transaction = _transaction('readwrite');
    await transaction.objectStore(_storeName).put(value, _recordKey);
    await transaction.completed;
  }

  @override
  Future<String?> getClientIdAsync() async =>
      (await _read())['clientId'] as String?;

  @override
  Future<void> setClientIdAsync(String clientId) async {
    final Map<String, Object?> value = await _read();
    value['clientId'] = clientId;
    await _write(value);
  }

  @override
  Future<int> getWatermarkAsync() async =>
      (await _read())['watermark'] as int? ?? 0;

  @override
  Future<void> setWatermarkAsync(int watermark) async {
    final Map<String, Object?> value = await _read();
    value['watermark'] = watermark;
    await _write(value);
  }

  @override
  Future<void> clearAsync() async {
    final idb.Transaction transaction = _transaction('readwrite');
    await transaction.objectStore(_storeName).delete(_recordKey);
    await transaction.completed;
  }

  @override
  IdentityLogoutRegistration registerIdentityLogout(
    IdentitySessionManager identity,
  ) =>
      identity.registerLogoutHandler(clearAsync);

  /// Closes this store's IndexedDB connection.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _db.close();
  }
}
