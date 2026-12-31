import 'package:d_rocket_engine_web/d_rocket_engine_web.dart';
import 'package:idb_shim/idb_shim.dart' show idbFactoryMemory;
import 'package:test/test.dart';

void main() {
  test('persists sync identity and watermark in IndexedDB', () async {
    final IndexedDbSyncStateStore store = await IndexedDbSyncStateStore.open(
      databaseName: 'sync-state-test',
      factory: idbFactoryMemory,
    );

    expect(await store.getClientIdAsync(), isNull);
    expect(await store.getWatermarkAsync(), 0);

    await store.setClientIdAsync('client-1');
    await store.setWatermarkAsync(42);

    expect(await store.getClientIdAsync(), 'client-1');
    expect(await store.getWatermarkAsync(), 42);

    await store.close();
  });

  test('clear removes the persisted state', () async {
    final IndexedDbSyncStateStore store = await IndexedDbSyncStateStore.open(
      databaseName: 'sync-state-clear-test',
      factory: idbFactoryMemory,
    );

    await store.setClientIdAsync('client-1');
    await store.setWatermarkAsync(9);
    await store.clearAsync();

    expect(await store.getClientIdAsync(), isNull);
    expect(await store.getWatermarkAsync(), 0);

    await store.close();
  });

  test('state can be read after closing and reopening the connection',
      () async {
    final IndexedDbSyncStateStore first = await IndexedDbSyncStateStore.open(
      databaseName: 'sync-state-reopen-test',
      factory: idbFactoryMemory,
    );
    await first.setClientIdAsync('client-reopen');
    await first.setWatermarkAsync(7);
    await first.close();

    final IndexedDbSyncStateStore second = await IndexedDbSyncStateStore.open(
      databaseName: 'sync-state-reopen-test',
      factory: idbFactoryMemory,
    );
    expect(await second.getClientIdAsync(), 'client-reopen');
    expect(await second.getWatermarkAsync(), 7);
    await second.close();
  });

  test('identity logout clears persisted state', () async {
    final IndexedDbSyncStateStore store = await IndexedDbSyncStateStore.open(
      databaseName: 'sync-state-logout-test',
      factory: idbFactoryMemory,
    );
    await store.setClientIdAsync('sensitive-client');
    await store.setWatermarkAsync(100);
    final IdentitySessionManager identity = IdentitySessionManager(
      session: IdentitySession(
        accessToken: 'token',
        expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      ),
    );
    store.registerIdentityLogout(identity);

    await identity.logout();

    expect(await store.getClientIdAsync(), isNull);
    expect(await store.getWatermarkAsync(), 0);
    await identity.dispose();
    await store.close();
  });
}
