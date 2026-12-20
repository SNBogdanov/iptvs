// Tests for the persistence layer: AppDatabase schema/migrations and the
// LibraryRepository cache behaviour. These exercise the real SQLite engine via
// the FFI factory (desktop), without depending on path_provider.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/data/media_order.dart';
import 'package:iptvs/data/secret_locator_vault.dart';
import 'package:iptvs/data/source_identity_migration.dart';
import 'package:iptvs/data/watch_state.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';
import 'package:iptvs/sources/source_identity.dart';

import 'support/historical_database_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('iptvs_db_test');
  });

  tearDown(() {
    if (!tempDir.existsSync()) return;
    // Windows keeps SQLite's WAL/-shm handles open for a tick past the test's
    // last `close()`; deleting the directory on that tick races
    // FileSystemException (errno 145, "directory not empty"), which surfaces
    // as a *random* test failing — the tearDown's, not the one that leaked.
    // Retry briefly before accepting the failure.
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        tempDir.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 25));
      }
    }
    tempDir.deleteSync(recursive: true);
  });

  String dbPath() => '${tempDir.path}/iptv.db';

  group('AppDatabase migrations', () {
    test('upgrades a v1 database to the current schema, preserving data', () async {
      // Build the original (v1) schema by hand, seed a source + channel, then
      // reopen through AppDatabase so the full onUpgrade chain runs.
      sqfliteFfiInit();
      final raw = await databaseFactoryFfi.openDatabase(
        dbPath(),
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE sources (id TEXT PRIMARY KEY, name TEXT NOT NULL, '
              'synced_at INTEGER)',
            );
            await db.execute(
              'CREATE TABLE categories (source_id TEXT NOT NULL, id TEXT NOT NULL, '
              'title TEXT NOT NULL, PRIMARY KEY (source_id, id))',
            );
            await db.execute(
              'CREATE TABLE channels (source_id TEXT NOT NULL, id TEXT NOT NULL, '
              'name TEXT NOT NULL, number INTEGER, logo TEXT, category_id TEXT, '
              'extra TEXT, PRIMARY KEY (source_id, id))',
            );
          },
        ),
      );
      await raw.insert('sources', {
        'id': 'src1',
        'name': 'Legacy',
        'synced_at': DateTime.now().millisecondsSinceEpoch,
      });
      await raw.insert('channels', {
        'source_id': 'src1',
        'id': 'ch1',
        'name': 'Channel One',
        'number': 1,
      });
      await raw.close();

      final db = await AppDatabase.openAt(dbPath());

      // Old data survived the migration.
      final channels = await db.readChannels('src1');
      expect(channels, hasLength(1));
      expect(channels.first.name, 'Channel One');
      // The v9->v10 ALTER added archive_days with a 0 default for legacy rows.
      expect(channels.first.archiveDays, 0);
      expect(await db.lastSynced('src1'), isNotNull);

      // Tables added across later versions are now usable.
      expect(
        await db.mediaSyncState('src1', ContentKind.movie),
        isNull, // queryable (no rows yet), proving the table exists
      );
      await db.close();
    });

    test('opening twice is a no-op upgrade', () async {
      final first = await AppDatabase.openAt(dbPath());
      await first.close();
      final second = await AppDatabase.openAt(dbPath());
      expect(await second.readChannels('missing'), isEmpty);
      await second.close();
    });

    test('opens with a stale transaction rollback enabled', () async {
      // Android sqflite reuses the process-wide native connection when a
      // new FlutterEngine opens the database after the previous Activity was
      // destroyed. If the old isolate died mid-transaction, release builds
      // (where sqflite's default is false) would keep every statement of the
      // new isolate queued behind the stale BEGIN and never reach runApp.
      // Keep the explicit true pinning that release behavior.
      OpenDatabaseOptions? captured;
      final factory = _RecordingDatabaseFactory((path, options) {
        captured = options;
        return databaseFactoryFfi.openDatabase(path, options: options);
      });
      final db = await AppDatabase.openAt(dbPath(), factory: factory);
      expect(captured, isNotNull);
      // The getter only exists on sqflite_common's concrete options class.
      final rollback =
          (captured as dynamic).rollbackActiveTransactionOnOpen as bool;
      expect(rollback, isTrue);
      await db.close();
    });

    test('fresh create has a usable external_metadata table', () async {
      // Regression: onCreate must build external_metadata, not just the
      // v3->7 upgrade branch — a fresh install was landing at the current
      // schema with the table missing, crashing every metadata query.
      final db = await AppDatabase.openAt(dbPath());
      const item = MediaItem(id: 'm1', title: 'Alpha', kind: ContentKind.movie);
      final metadata = ExternalMetadata(
        provider: 'tmdb',
        providerKey: '123',
        title: 'Alpha (enriched)',
        rating: 8.1,
        refreshedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      );

      await db.cacheExternalMetadata('src1', item, metadata);
      final read = await db.readExternalMetadata('src1', item, 'tmdb');
      expect(read, isNotNull);
      expect(read!.title, 'Alpha (enriched)');
      expect(read.rating, 8.1);
      await db.close();
    });

    test('repairs a v7 database missing external_metadata', () async {
      // A DB created fresh at v7 (the buggy version) has every media table
      // except external_metadata. The v7->8 upgrade must add it.
      sqfliteFfiInit();
      final raw = await databaseFactoryFfi.openDatabase(
        dbPath(),
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) async {
            // Minimal v7-era shape: just enough that the v7->8 branch is the
            // only thing that can create external_metadata. `channels` has
            // existed since v1, so include it — the v9->v10 ALTER targets it.
            await db.execute(
              'CREATE TABLE sources (id TEXT PRIMARY KEY, name TEXT NOT NULL, '
              'synced_at INTEGER, epg_synced_at INTEGER)',
            );
            await db.execute(
              'CREATE TABLE channels (source_id TEXT NOT NULL, id TEXT NOT NULL, '
              'name TEXT NOT NULL, number INTEGER, logo TEXT, category_id TEXT, '
              'extra TEXT, PRIMARY KEY (source_id, id))',
            );
            // `programmes` has existed since onCreate/oldV<2, so a genuine v7
            // install always has it too — the v11->v12 index-add branch targets it.
            await db.execute(
              'CREATE TABLE programmes (source_id TEXT NOT NULL, '
              'channel_id TEXT NOT NULL, start INTEGER NOT NULL, '
              'stop INTEGER NOT NULL, title TEXT NOT NULL, description TEXT)',
            );
          },
        ),
      );
      // Prove the table is absent before the upgrade.
      final before = await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND "
        "name='external_metadata'",
      );
      expect(before, isEmpty);
      await raw.close();

      final db = await AppDatabase.openAt(dbPath());
      const item = MediaItem(id: 'm1', title: 'Alpha', kind: ContentKind.movie);
      final metadata = ExternalMetadata(
        provider: 'mdblist',
        providerKey: 'tt0001',
        rating: 6.4,
        refreshedAt: DateTime.fromMillisecondsSinceEpoch(2000),
      );

      await db.cacheExternalMetadata('src1', item, metadata);
      final read = await db.readExternalMetadata('src1', item, 'mdblist');
      expect(read, isNotNull);
      expect(read!.rating, 6.4);
      await db.close();
    });
  });

  group('AppDatabase media round-trip', () {
    test('writes and reads back a media library with paging state', () async {
      final db = await AppDatabase.openAt(dbPath());
      const kind = ContentKind.movie;
      final items = [
        const MediaItem(id: 'm1', title: 'Alpha', kind: kind, year: '2001'),
        const MediaItem(id: 'm2', title: 'Beta', kind: kind, rating: 7.5),
      ];

      await db.replaceMediaLibrary(
        'src1',
        kind,
        const [MediaCategory(id: 'c1', title: 'Action', kind: kind)],
        items,
        loadedPages: 1,
        totalPages: 3,
      );

      final read = await db.readMediaItems('src1', kind);
      expect(read.map((i) => i.title), ['Alpha', 'Beta']); // display order
      expect(read.firstWhere((i) => i.id == 'm2').rating, 7.5);

      final sync = await db.mediaSyncState('src1', kind);
      expect(sync, isNotNull);
      expect(sync!.loadedPages, 1);
      expect(sync.totalPages, 3);
      await db.close();
    });

    test(
      'a media replace larger than one write batch lands every row',
      () async {
        // Bulk writes flush in bounded batches (a single giant sqflite message
        // froze the TV box's UI thread and tripped the ANR watchdog). Crossing
        // the boundary must still commit the order, sync and page state.
        final db = await AppDatabase.openAt(dbPath());
        const kind = ContentKind.movie;
        final items = List.generate(
          1201,
          (i) => MediaItem(id: 'm$i', title: 'Title $i', kind: kind),
        );
        await db.replaceMediaLibrary(
          'src1',
          kind,
          const [MediaCategory(id: 'c1', title: 'Action', kind: kind)],
          items,
          loadedPages: 2,
          totalPages: 4,
        );

        final page = await db.readMediaItemsPage(
          'src1',
          kind,
          order: MediaOrder.providerOrder,
          offset: 0,
          limit: 2000,
        );
        expect(page.total, 1201);
        expect(page.items.first.id, 'm0');
        expect(page.items.last.id, 'm1200');
        final sync = await db.mediaSyncState('src1', kind);
        expect(sync?.loadedPages, 2);
        expect(sync?.totalPages, 4);
        await db.close();
      },
    );

    test(
      'a paged read serves windows in SQL order, undated last both ways',
      () async {
        // The VOD tab reads windows, not the catalogue: ordering therefore lives
        // in SQL (`sort_date`), and these are the three things a window must get
        // right — the order itself, the direction of the two ends, and the fact
        // that a second window continues where the first stopped.
        final db = await AppDatabase.openAt(dbPath());
        const kind = ContentKind.movie;
        await db.replaceMediaLibrary('src1', kind, const [], [
          const MediaItem(
            id: 'a',
            title: 'Alpha',
            kind: kind,
            year: '2024-05-01',
          ),
          const MediaItem(
            id: 'b',
            title: 'Beta',
            kind: kind,
            year: '2026-01-10',
          ),
          const MediaItem(id: 'c', title: 'Charlie', kind: kind),
          const MediaItem(id: 'd', title: 'Delta', kind: kind, year: '2025'),
        ]);

        Future<List<String>> window(MediaOrder order, {int offset = 0}) async {
          final page = await db.readMediaItemsPage(
            'src1',
            kind,
            order: order,
            offset: offset,
            limit: 2,
          );
          expect(page.total, 4);
          return [for (final item in page.items) item.id];
        }

        expect(await window(MediaOrder.releaseDateDesc), ['b', 'd']);
        expect(
          await window(MediaOrder.releaseDateDesc, offset: 2),
          ['a', 'c'],
          reason: 'the undated row is last, and the window continues the order',
        );
        expect(await window(MediaOrder.releaseDateAsc), ['a', 'd']);
        expect(await window(MediaOrder.releaseDateAsc, offset: 2), [
          'b',
          'c',
        ], reason: 'undated stays last in both directions');
        expect(await window(MediaOrder.titleAsc), ['a', 'b']);
        expect(await window(MediaOrder.titleDesc), ['d', 'c']);
        expect(await window(MediaOrder.providerOrder), ['a', 'b']);

        // A write fills the key, so a row ingested after v17 needs no backfill.
        final page = await db.readMediaItemsPage(
          'src1',
          kind,
          order: MediaOrder.releaseDateDesc,
          offset: 0,
          limit: 10,
        );
        expect(page.items.first.year, '2026-01-10');
        await db.close();
      },
    );

    test('backfill computes the sort key for rows written before v17', () async {
      final db = await AppDatabase.openAt(dbPath());
      const kind = ContentKind.movie;
      await db.replaceMediaLibrary('src1', kind, const [], [
        const MediaItem(
          id: 'a',
          title: 'Alpha',
          kind: kind,
          year: '2024-05-01',
        ),
        const MediaItem(id: 'b', title: 'Beta', kind: kind, year: '2026-01-10'),
      ]);
      // Simulate a pre-v17 row: the column exists but was never filled. A second
      // connection is the only seam — `AppDatabase` keeps its own private — and
      // it must not be a single-instance one, or closing it would close the
      // AppDatabase's connection too (sqflite caches by path).
      final raw = await databaseFactoryFfi.openDatabase(
        dbPath(),
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await raw.rawUpdate('UPDATE media_items SET sort_date = NULL');
      await raw.close();

      final updated = await db.backfillMediaSortDates(batch: 1);
      expect(updated, 2);

      final page = await db.readMediaItemsPage(
        'src1',
        kind,
        order: MediaOrder.releaseDateDesc,
        offset: 0,
        limit: 10,
      );
      expect([for (final item in page.items) item.id], ['b', 'a']);
      // Idempotent and terminating: a second pass finds nothing to do.
      expect(await db.backfillMediaSortDates(), 0);
      await db.close();
    });
  });

  // Cached models keep their playback locator SEALED (`extra['secretLocator']`)
  // and are only revealed at the Source boundary — see CLAUDE.md "Sealed
  // playback locators". These tests pin both halves: reads never decrypt, and
  // every write path that round-trips an already-sealed model preserves the
  // ciphertext instead of dropping the locator on the floor.
  group('AppDatabase sealed locators', () {
    const url = 'http://provider.invalid/live/acct/tok/1.ts';

    test('channels read back sealed and reveal on demand', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'Src', const [], const [
        Channel(id: 'ch1', name: 'One', extra: {'url': url, 'tvgId': 'one'}),
      ]);

      final sealed = (await db.readChannels('src1')).single;
      expect(sealed.extra, isNot(contains('url')));
      expect(sealed.extra['secretLocator'], isA<String>());
      expect(sealed.extra['tvgId'], 'one');

      expect((await db.revealChannel(sealed)).extra['url'], url);

      // Writing the SEALED model straight back must not lose the locator:
      // protectSecretLocators finds no plaintext locator field and has to fall
      // through to preserving the existing ciphertext. This design leans on
      // that branch on every refresh.
      await db.replaceLibrary('src1', 'Src', const [], [sealed]);
      final again = (await db.readChannels('src1')).single;
      expect(again.extra['secretLocator'], sealed.extra['secretLocator']);
      expect((await db.revealChannel(again)).extra['url'], url);
      await db.close();
    });

    test('media items survive every write path while sealed', () async {
      final db = await AppDatabase.openAt(dbPath());
      const kind = ContentKind.movie;
      const category = MediaCategory(id: 'c1', title: 'Action', kind: kind);

      await db.replaceMediaLibrary(
        'src1',
        kind,
        const [category],
        const [
          MediaItem(
            id: 'm1',
            title: 'Alpha',
            kind: kind,
            // `name` is the provider title that
            // resetEnrichedMediaDisplayFields restores from — it lives in the
            // same (sealed) extra blob as the locator.
            extra: {'cmd': url, 'stream_id': '7', 'name': 'Alpha'},
          ),
        ],
        loadedPages: 1,
        totalPages: 1,
      );

      var sealed = (await db.readMediaItems('src1', kind)).single;
      expect(sealed.extra, isNot(contains('cmd')));
      expect(sealed.extra['stream_id'], '7');
      final ciphertext = sealed.extra['secretLocator'] as String;
      expect((await db.revealMediaItem(sealed)).extra['cmd'], url);

      Future<MediaItem> reread() async => (await db.readMediaItems(
        'src1',
        kind,
      )).firstWhere((i) => i.id == 'm1');

      // replaceMediaLibrary with the sealed model.
      await db.replaceMediaLibrary(
        'src1',
        kind,
        const [category],
        [sealed],
        loadedPages: 1,
        totalPages: 1,
      );
      sealed = await reread();
      expect(sealed.extra['secretLocator'], ciphertext);

      // updateMediaDisplayFields (the metadata-merge write path).
      await db.updateMediaDisplayFields('src1', [
        sealed.copyWith(title: 'Alpha (enriched)'),
      ]);
      sealed = await reread();
      expect(sealed.title, 'Alpha (enriched)');
      expect(sealed.extra['secretLocator'], ciphertext);

      // appendMediaItems (pagination).
      await db.appendMediaItems(
        'src1',
        kind,
        const [
          MediaItem(
            id: 'm2',
            title: 'Beta',
            kind: kind,
            extra: {'cmd': 'http://provider.invalid/vod/2.mkv'},
          ),
        ],
        loadedPages: 2,
        totalPages: 2,
      );
      final appended = (await db.readMediaItems(
        'src1',
        kind,
      )).firstWhere((i) => i.id == 'm2');
      expect(appended.extra, isNot(contains('cmd')));
      expect(
        (await db.revealMediaItem(appended)).extra['cmd'],
        'http://provider.invalid/vod/2.mkv',
      );

      // resetEnrichedMediaDisplayFields rewrites titles straight off the
      // sealed row — it must not strip the locator.
      await db.resetEnrichedMediaDisplayFields(sourceId: 'src1');
      sealed = await reread();
      expect(sealed.title, 'Alpha');
      expect(sealed.extra['secretLocator'], ciphertext);
      expect((await db.revealMediaItem(sealed)).extra['cmd'], url);
      await db.close();
    });

    test('a bulk read decrypts nothing; one reveal decrypts once', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary(
        'src1',
        'Src',
        const [],
        List.generate(
          2000,
          (i) => Channel(
            id: 'ch$i',
            name: 'Channel $i',
            number: i,
            extra: {'url': '$url?i=$i'},
          ),
        ),
      );

      // Counting, never wall-clock: a regression that reintroduces read-time
      // decryption shows up here deterministically.
      final before = db.vault.decryptCount;
      final channels = await db.readChannels('src1');
      expect(channels, hasLength(2000));
      expect(db.vault.decryptCount, before);

      await db.revealChannel(channels.first);
      expect(db.vault.decryptCount, before + 1);
      await db.close();
    });
  });

  group('AppDatabase favorites', () {
    test('adds, reads, and removes favorites per source and kind', () async {
      final db = await AppDatabase.openAt(dbPath());

      expect(await db.readFavoriteIds('src1', ContentKind.live), isEmpty);
      expect(await db.isFavorite('src1', ContentKind.live, 'ch1'), isFalse);

      await db.setFavorite('src1', ContentKind.live, 'ch1', true);
      await db.setFavorite('src1', ContentKind.live, 'ch2', true);
      await db.setFavorite('src1', ContentKind.movie, 'm1', true);

      expect(await db.readFavoriteIds('src1', ContentKind.live), {
        'ch1',
        'ch2',
      });
      // Kinds are independent.
      expect(await db.readFavoriteIds('src1', ContentKind.movie), {'m1'});
      expect(await db.readFavoriteIds('src1', ContentKind.series), isEmpty);
      // Sources are independent.
      expect(await db.readFavoriteIds('src2', ContentKind.live), isEmpty);
      expect(await db.isFavorite('src1', ContentKind.live, 'ch1'), isTrue);

      // Toggling off removes it; re-adding is idempotent (no PK clash).
      await db.setFavorite('src1', ContentKind.live, 'ch1', false);
      await db.setFavorite('src1', ContentKind.live, 'ch2', true);
      expect(await db.readFavoriteIds('src1', ContentKind.live), {'ch2'});
      await db.close();
    });

    test('reads favorited channels across every source', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'One', const [], const [
        Channel(id: 'ch1', name: 'Alpha', number: 1),
        Channel(id: 'ch2', name: 'Beta', number: 2),
      ]);
      await db.replaceLibrary('src2', 'Two', const [], const [
        Channel(id: 'ch1', name: 'Gamma', number: 3),
      ]);

      // Favorited in two different sources, plus a non-live favorite and a
      // plain unfavorited channel that must not appear.
      await db.setFavorite('src1', ContentKind.live, 'ch1', true);
      await db.setFavorite('src2', ContentKind.live, 'ch1', true);
      await db.setFavorite('src1', ContentKind.movie, 'm1', true);

      final all = await db.readFavoriteChannelsAcrossSources();
      expect(all.map((e) => (e.sourceId, e.channel.id, e.channel.name)), [
        ('src1', 'ch1', 'Alpha'),
        ('src2', 'ch1', 'Gamma'),
      ]);

      // The same item id in two sources stays two distinct entries — the whole
      // point of the source chip on the row.
      expect(all.where((e) => e.channel.id == 'ch1').length, 2);
      await db.close();
    });

    test('favorites are scoped to the profile and the source', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'One', const [], const [
        Channel(id: 'ch1', name: 'Alpha'),
        Channel(id: 'ch2', name: 'Beta'),
      ]);

      expect(await db.bindFavoritesProfile('profile-a'), isTrue);
      await db.setFavorite('src1', ContentKind.live, 'ch1', true);
      expect(await db.readFavoriteIds('src1', ContentKind.live), {'ch1'});

      // Same source id and channel id, another profile: nothing. This is the
      // reported leak — a star pressed in one profile showing up in the other
      // through a source both profiles happen to hold.
      expect(await db.bindFavoritesProfile('profile-b'), isTrue);
      expect(await db.readFavoriteIds('src1', ContentKind.live), isEmpty);
      expect(await db.isFavorite('src1', ContentKind.live, 'ch1'), isFalse);
      expect(await db.readFavoriteChannelsAcrossSources(), isEmpty);
      expect(await db.readFavoritesOutbox(), isEmpty);

      // B's own star is B's, and does not join A's set.
      await db.setFavorite('src1', ContentKind.live, 'ch2', true);
      expect(await db.bindFavoritesProfile('profile-a'), isTrue);
      expect(await db.readFavoriteIds('src1', ContentKind.live), {'ch1'});
      // The pending push is A's toggle only.
      expect(
        (await db.readFavoritesOutbox()).map((e) => (e.itemId, e.add)),
        [('ch1', true)],
      );

      // Clearing the outbox names a profile too: a push for B cannot swallow
      // A's pending change.
      await db.clearFavoritesOutbox(
        await db.readFavoritesOutbox(),
        profileId: 'profile-b',
      );
      expect((await db.readFavoritesOutbox()).map((e) => e.itemId), ['ch1']);
      await db.close();
    });

    test('a cloud mirror names the profile it writes for', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.bindFavoritesProfile('local-profile');

      // The pull mirrors a *named* profile, which is not necessarily the bound
      // one (a device that hasn't bound the cloud profile yet).
      await db.setFavorites(
        'src1',
        ContentKind.live,
        ['ch1'],
        profileId: 'cloud-profile',
      );
      expect(await db.readFavoriteIds('src1', ContentKind.live), isEmpty);
      expect(
        await db.readFavoriteIds(
          'src1',
          ContentKind.live,
          profileId: 'cloud-profile',
        ),
        {'ch1'},
      );
      await db.close();
    });

    test('legacy favorites are adopted by the first profile that binds', () async {
      // A v12 database has favorites and no profile scoping. The upgrade leaves
      // them in the ownerless bucket so the first profile in use keeps them —
      // otherwise upgrading would look like every star was cleared.
      final path = dbPath();
      await createReleasedDatabaseFixture(path, 12);
      final db = await AppDatabase.openAt(path);

      expect(
        await db.readFavoriteIds('released-source', ContentKind.live),
        {'channel-1'},
      );
      expect(await db.bindFavoritesProfile('profile-a'), isTrue);
      expect(
        await db.readFavoriteIds('released-source', ContentKind.live),
        {'channel-1'},
      );
      expect(
        await db.readFavoriteIds(
          'released-source',
          ContentKind.live,
          profileId: kOwnerlessFavoritesProfile,
        ),
        isEmpty,
      );
      // The seeded pending change moved with it, so the first push still sends
      // the favorite the cloud never heard about.
      expect(
        (await db.readFavoritesOutbox()).map((e) => e.itemId),
        contains('channel-1'),
      );
      await db.close();
    });

    test('an ignored title counts as done without being watched', () async {
      // The error panel's Ignore (schema v19). It must be local: a failed open
      // is this device's route, so the cloud must not be told the film was
      // watched — but locally the title is done (filtered, stepped over).
      final db = await AppDatabase.openAt(dbPath());
      await db.markMediaIgnored('src1', ContentKind.movie, 'm1');

      expect(await db.readIgnoredIds('src1', ContentKind.movie), {'m1'});
      expect(await db.readWatchedIds('src1', ContentKind.movie), isEmpty);
      expect(await db.readFavoritesOutbox(), isEmpty);
      expect(await db.readWatchOutbox(), isEmpty);

      // A real session (ten seconds is the in-progress floor) clears it: the
      // title plays now, so it is ordinary again.
      await db.savePlaybackPosition(
        'src1',
        ContentKind.movie,
        'm1',
        position: const Duration(seconds: 30),
        duration: const Duration(minutes: 50),
      );
      expect(await db.readIgnoredIds('src1', ContentKind.movie), isEmpty);
      await db.close();
    });

    test('an ignored title survives a media refresh', () async {
      final db = await AppDatabase.openAt(dbPath());
      const item = MediaItem(id: 'm1', title: 'One', kind: ContentKind.movie);
      await db.replaceMediaLibrary(
        'src1',
        ContentKind.movie,
        const [],
        const [item],
      );
      await db.markMediaIgnored('src1', ContentKind.movie, 'm1');
      await db.replaceMediaLibrary(
        'src1',
        ContentKind.movie,
        const [],
        const [item],
      );
      expect(await db.readIgnoredIds('src1', ContentKind.movie), {'m1'});
      await db.close();
    });

    test(
      'cross-source read skips favorites whose channel is uncached',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.replaceLibrary('src1', 'One', const [], const [
          Channel(id: 'ch1', name: 'Alpha'),
        ]);
        await db.setFavorite('src1', ContentKind.live, 'ch1', true);
        // Favorited, but its catalog row is gone (favorites outlive a refresh).
        await db.setFavorite('src1', ContentKind.live, 'ghost', true);

        final all = await db.readFavoriteChannelsAcrossSources();
        expect(all.map((e) => e.channel.id), ['ch1']);
        await db.close();
      },
    );

    test('cross-source read keeps locators sealed', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'One', const [], const [
        Channel(
          id: 'ch1',
          name: 'Alpha',
          extra: {'url': 'http://example.test/live/u/p/1.ts'},
        ),
      ]);
      await db.setFavorite('src1', ContentKind.live, 'ch1', true);

      final before = db.vault.decryptCount;
      final all = await db.readFavoriteChannelsAcrossSources();
      // Same contract as readChannels: a bulk read decrypts nothing, and the
      // caller reveals the single channel it is about to play.
      expect(db.vault.decryptCount, before);
      expect(hasSealedLocator(all.single.channel.extra), isTrue);

      final revealed = await db.revealChannel(all.single.channel);
      expect(revealed.extra['url'], 'http://example.test/live/u/p/1.ts');
      await db.close();
    });

    test('upgrading seeds the outbox with existing favorites', () async {
      // The data-loss guard. Favorites now sync automatically and the pull
      // mirrors the profile, clearing cloud-managed sources before applying the
      // cloud set. A device upgrading with favorites it never pushed would have
      // an empty outbox — and every one of those would be deleted by a sync the
      // user never asked for. Seeding says the true thing: they are local
      // changes the cloud has not been told about.
      final path = dbPath();
      await createReleasedDatabaseFixture(path, 12);
      final db = await AppDatabase.openAt(path);

      final pending = await db.readFavoritesOutbox();
      expect(
        pending.map((e) => (e.sourceId, e.kind, e.itemId, e.add)),
        contains(('released-source', ContentKind.live, 'channel-1', true)),
      );
      // The favorite itself is untouched by the seeding.
      expect(
        await db.readFavoriteIds('released-source', ContentKind.live),
        contains('channel-1'),
      );
      await db.close();
    });

    test('a queued removal survives the upgrade branch re-running', () async {
      // There is no onDowngrade: an older build re-stamps the version down and
      // a newer one then re-runs every branch. The seed must not overwrite a
      // pending *removal* with an add — that would resurrect what the user
      // deleted.
      final path = dbPath();
      await createReleasedDatabaseFixture(path, 12);
      final first = await AppDatabase.openAt(path);
      await first.setFavorite(
        'released-source',
        ContentKind.live,
        'channel-1',
        false,
      );
      expect(
        (await first.readFavoritesOutbox())
            .where((e) => e.itemId == 'channel-1')
            .single
            .add,
        isFalse,
      );
      await first.close();

      // Re-stamp the version down, as an older build would, then reopen.
      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.setVersion(12);
      await raw.close();

      final second = await AppDatabase.openAt(path);
      expect(
        (await second.readFavoritesOutbox())
            .where((e) => e.itemId == 'channel-1')
            .single
            .add,
        isFalse,
        reason: 'a re-run must not turn a pending removal back into an add',
      );
      await second.close();
    });

    test('survives a library refresh (replaceLibrary)', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary(
        'src1',
        'Src',
        const [Category(id: 'c1', title: 'News')],
        const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
      );
      await db.setFavorite('src1', ContentKind.live, 'ch1', true);

      // A refresh wipes and rewrites channels/categories...
      await db.replaceLibrary(
        'src1',
        'Src',
        const [Category(id: 'c1', title: 'News')],
        const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
      );

      // ...but favorites are a separate table and persist.
      expect(await db.readFavoriteIds('src1', ContentKind.live), {'ch1'});
      await db.close();
    });

    test(
      'categories come back in the provider order, not alphabetical',
      () async {
        // The pane shows `Source.categories()` on a fresh load and the cached
        // read on every load after it. While the cached read sorted by title,
        // those two disagreed: the category order — and, since Favorites derive
        // their order from it, the favorites list — reshuffled between a forced
        // refresh and the next app start.
        final db = await AppDatabase.openAt(dbPath());
        // Deliberately anti-alphabetical, so a title sort is distinguishable.
        const provided = [
          Category(id: 'z', title: 'Zulu'),
          Category(id: 'a', title: 'Alpha'),
          Category(id: 'm', title: 'Mike'),
        ];
        await db.replaceLibrary('src1', 'Src', provided, const [
          Channel(id: 'ch1', name: 'One', categoryId: 'z'),
        ]);

        expect((await db.readCategories('src1')).map((c) => c.id), [
          'z',
          'a',
          'm',
        ]);

        // A refresh that reorders the provider's list is reflected, rather than
        // the first write's order sticking around in freed rowids.
        await db.replaceLibrary(
          'src1',
          'Src',
          const [
            Category(id: 'm', title: 'Mike'),
            Category(id: 'z', title: 'Zulu'),
            Category(id: 'a', title: 'Alpha'),
          ],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'z')],
        );
        expect((await db.readCategories('src1')).map((c) => c.id), [
          'm',
          'z',
          'a',
        ]);
        await db.close();
      },
    );

    test('a second source cannot disturb the first ones order', () async {
      // rowids are handed out across the whole table, so two sources interleave
      // in it — the per-source filter is what keeps each one's order its own.
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'One', const [
        Category(id: 'z', title: 'Zulu'),
        Category(id: 'a', title: 'Alpha'),
      ], const []);
      await db.replaceLibrary('src2', 'Two', const [
        Category(id: 'n', title: 'News'),
      ], const []);
      // Rewriting src1 gives it rowids above src2's; its own order still holds.
      await db.replaceLibrary('src1', 'One', const [
        Category(id: 'z', title: 'Zulu'),
        Category(id: 'a', title: 'Alpha'),
      ], const []);

      expect((await db.readCategories('src1')).map((c) => c.id), ['z', 'a']);
      expect((await db.readCategories('src2')).map((c) => c.id), ['n']);
      await db.close();
    });

    test('media categories keep the provider order too', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceMediaLibrary('src1', ContentKind.movie, const [
        MediaCategory(id: 'z', title: 'Zulu', kind: ContentKind.movie),
        MediaCategory(id: 'a', title: 'Alpha', kind: ContentKind.movie),
      ], const []);

      expect(
        (await db.readMediaCategories(
          'src1',
          ContentKind.movie,
        )).map((c) => c.id),
        ['z', 'a'],
      );
      await db.close();
    });

    test('fresh create exposes a usable favorites table', () async {
      // Regression guard mirroring the external_metadata fix: onCreate (not just
      // the v8->9 repair branch) must build favorites.
      final db = await AppDatabase.openAt(dbPath());
      await db.setFavorite('src1', ContentKind.series, 's1', true);
      expect(await db.readFavoriteIds('src1', ContentKind.series), {'s1'});
      await db.close();
    });
  });

  group('AppDatabase.replaceLibrary onlyIfAbsent', () {
    const cats = [Category(id: 'c1', title: 'News')];
    const seeded = [Channel(id: 'old', name: 'Old', categoryId: 'c1')];
    const fresh = [Channel(id: 'new', name: 'New', categoryId: 'c1')];

    test('writes and reports true when nothing is cached', () async {
      final db = await AppDatabase.openAt(dbPath());
      final wrote = await db.replaceLibrary(
        'src1',
        'Src',
        cats,
        fresh,
        onlyIfAbsent: true,
      );
      expect(wrote, isTrue);
      expect((await db.readChannels('src1')).map((c) => c.id), ['new']);
      expect(await db.lastSynced('src1'), isNotNull);
      await db.close();
    });

    test('leaves a populated cache untouched and reports false', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'Src', cats, seeded);
      final before = await db.lastSynced('src1');

      final wrote = await db.replaceLibrary(
        'src1',
        'Src renamed',
        const [Category(id: 'c2', title: 'Sport')],
        fresh,
        onlyIfAbsent: true,
      );

      expect(wrote, isFalse);
      expect((await db.readChannels('src1')).map((c) => c.id), ['old']);
      expect((await db.readCategories('src1')).map((c) => c.id), ['c1']);
      expect(await db.lastSynced('src1'), before);
      await db.close();
    });

    test(
      'a catalog under a different source id does not block the seed',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.replaceLibrary('other', 'Other', cats, seeded);

        expect(
          await db.replaceLibrary(
            'src1',
            'Src',
            cats,
            fresh,
            onlyIfAbsent: true,
          ),
          isTrue,
        );
        expect((await db.readChannels('src1')).map((c) => c.id), ['new']);
        expect((await db.readChannels('other')).map((c) => c.id), ['old']);
        await db.close();
      },
    );

    test('seeds when synced_at is set but no channel rows survive', () async {
      // The boundary that makes the guard the exact complement of
      // `_loadChannels`'s read gate. That gate needs *both* a `synced_at` and
      // at least one row, so a source with only the former reads as "no cache"
      // — and a guard testing just `synced_at` would refuse to seed it,
      // permanently, since the channel cache has no age check to heal it.
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary('src1', 'Src', cats, seeded);
      await db.replaceLibrary('src1', 'Src', cats, const []);
      expect(await db.lastSynced('src1'), isNotNull);
      expect(await db.readChannels('src1'), isEmpty);

      final wrote = await db.replaceLibrary(
        'src1',
        'Src',
        cats,
        fresh,
        onlyIfAbsent: true,
      );

      expect(wrote, isTrue);
      expect((await db.readChannels('src1')).map((c) => c.id), ['new']);
      await db.close();
    });

    test('the media mirror seeds per (kind, category, parent) key', () async {
      final db = await AppDatabase.openAt(dbPath());
      // The stored `category_id` comes from the item itself (`_mediaItemRow`),
      // not from the `categoryId` argument — and `readMediaItems`, which is
      // what `loadMedia`'s cache gate uses, filters on the stored column. So a
      // fixture whose items carry no category would read as "nothing cached"
      // for every key, which is the honest answer rather than a guard bug.
      const movie = MediaItem(
        id: 'm1',
        title: 'One',
        kind: ContentKind.movie,
        categoryId: 'a',
      );
      const other = MediaItem(
        id: 'm2',
        title: 'Two',
        kind: ContentKind.movie,
        categoryId: 'b',
      );
      const alsoInA = MediaItem(
        id: 'm3',
        title: 'Three',
        kind: ContentKind.movie,
        categoryId: 'a',
      );

      expect(
        await db.replaceMediaLibrary(
          'src1',
          ContentKind.movie,
          const [],
          const [movie],
          categoryId: 'a',
          onlyIfAbsent: true,
        ),
        isTrue,
      );
      // A different category is a different cache key, so it still seeds.
      expect(
        await db.replaceMediaLibrary(
          'src1',
          ContentKind.movie,
          const [],
          const [other],
          categoryId: 'b',
          onlyIfAbsent: true,
        ),
        isTrue,
      );
      // The first key is now populated and must not be overwritten.
      expect(
        await db.replaceMediaLibrary(
          'src1',
          ContentKind.movie,
          const [],
          const [alsoInA],
          categoryId: 'a',
          onlyIfAbsent: true,
        ),
        isFalse,
      );

      expect(
        (await db.readMediaItems(
          'src1',
          ContentKind.movie,
          categoryId: 'a',
        )).map((i) => i.id),
        ['m1'],
      );
      await db.close();
    });
  });

  group('AppDatabase channels', () {
    test('persists a channel catch-up window across replaceLibrary', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary(
        'src1',
        'Src',
        const [Category(id: 'c1', title: 'News')],
        const [
          Channel(
            id: 'arch',
            name: 'Archive',
            categoryId: 'c1',
            archiveDays: 5,
          ),
          Channel(id: 'plain', name: 'Plain', categoryId: 'c1'),
        ],
      );

      final channels = await db.readChannels('src1');
      final byId = {for (final c in channels) c.id: c};
      expect(byId['arch']!.archiveDays, 5);
      expect(byId['arch']!.hasArchive, isTrue);
      expect(byId['plain']!.archiveDays, 0);
      expect(byId['plain']!.hasArchive, isFalse);
      await db.close();
    });

    test('invalidateEpg forgets the sync time but keeps the programmes', () async {
      // Adding an EPG guide changes the *set* of guides, and `_ensureEpg` skips
      // the fetch entirely while the cached guide is younger than its max age —
      // so without this the new guide would be invisible for hours and read as
      // a broken feature.
      //
      // The programmes stay: clearing them would blank every channel's EPG for
      // however long the refetch takes, and for the whole retry interval if it
      // fails, where keeping them means the worst case is the guide the user
      // already had.
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceLibrary(
        'src1',
        'Src',
        const [Category(id: 'c1', title: 'News')],
        const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
      );
      await db.replaceEpg('src1', [
        Programme(
          channelId: 'ch1',
          start: DateTime.utc(2024, 1, 1, 10),
          stop: DateTime.utc(2024, 1, 1, 11),
          title: 'A',
        ),
      ]);
      expect(await db.lastEpgSynced('src1'), isNotNull);

      await db.invalidateEpg('src1');

      expect(await db.lastEpgSynced('src1'), isNull);
      final kept = await db.programmesForChannel(
        'src1',
        'ch1',
        from: DateTime.utc(2024, 1, 1, 9),
        to: DateTime.utc(2024, 1, 1, 12),
      );
      expect(kept, hasLength(1));
      expect(kept.single.title, 'A');
      await db.close();
    });

    test(
      'replaceLibrary does not reset epg_synced_at on a repeat channel refresh',
      () async {
        // Regression pin: replaceLibrary used to INSERT OR REPLACE the
        // sources row, wiping epg_synced_at on every channel refresh
        // regardless of whether EPG itself was touched.
        final db = await AppDatabase.openAt(dbPath());
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        await db.replaceEpg('src1', [
          Programme(
            channelId: 'ch1',
            start: DateTime.utc(2024, 1, 1, 10),
            stop: DateTime.utc(2024, 1, 1, 11),
            title: 'A',
          ),
        ]);
        final t0 = await db.lastEpgSynced('src1');
        expect(t0, isNotNull);

        // A second, unrelated channel-library refresh must not touch EPG
        // freshness.
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        expect(await db.lastEpgSynced('src1'), t0);
        await db.close();
      },
    );
  });

  group('AppDatabase series titles for episodes', () {
    // The "Continue watching" rail on the series tab is built from episode
    // rows, whose `title` is the *episode* name — so the rail read as a list of
    // unrelated titles with no indication of which series each belonged to.
    // The series is two hops up: episode -> season -> series, the shape every
    // provider builds.
    Future<void> seedSeries(AppDatabase db) async {
      await db.replaceMediaLibrary('src', ContentKind.series, const [], const [
        MediaItem(id: 'sr1', title: 'Caminandes', kind: ContentKind.series),
      ]);
      await db.replaceMediaLibrary('src', ContentKind.season, const [], const [
        MediaItem(
          id: 'sr1:s1',
          title: 'Season 1',
          kind: ContentKind.season,
          parentId: 'sr1',
          seasonNumber: 1,
        ),
      ], parentId: 'sr1');
      await db.replaceMediaLibrary('src', ContentKind.episode, const [], const [
        MediaItem(
          id: 'e1',
          title: 'Gran Dillama',
          kind: ContentKind.episode,
          parentId: 'sr1:s1',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
        MediaItem(
          id: 'e2',
          title: 'Llamigos',
          kind: ContentKind.episode,
          parentId: 'sr1:s1',
          seasonNumber: 1,
          episodeNumber: 2,
        ),
      ], parentId: 'sr1:s1');
    }

    test('resolves the series two hops up from the episode', () async {
      final db = await AppDatabase.openAt(dbPath());
      await seedSeries(db);
      expect(await db.readSeriesTitlesForEpisodes('src', ['e1', 'e2']), {
        'e1': 'Caminandes',
        'e2': 'Caminandes',
      });
      await db.close();
    });

    test('an episode whose ancestors are not cached is simply absent', () async {
      // Both joins are inner, so a half-cached tree yields no row rather than a
      // blank title — the caller falls back to the episode name.
      final db = await AppDatabase.openAt(dbPath());
      await seedSeries(db);
      await db.replaceMediaLibrary('src', ContentKind.episode, const [], const [
        MediaItem(
          id: 'orphan',
          title: 'Nowhere',
          kind: ContentKind.episode,
          parentId: 'season-never-cached',
        ),
      ], parentId: 'season-never-cached');
      final titles = await db.readSeriesTitlesForEpisodes('src', [
        'e1',
        'orphan',
      ]);
      expect(titles['e1'], 'Caminandes');
      expect(titles.containsKey('orphan'), isFalse);
      await db.close();
    });

    test(
      'never reaches across sources, and an empty list is a no-op',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        await seedSeries(db);
        expect(await db.readSeriesTitlesForEpisodes('other', ['e1']), isEmpty);
        expect(await db.readSeriesTitlesForEpisodes('src', const []), isEmpty);
        await db.close();
      },
    );
  });

  group('AppDatabase playback positions', () {
    test(
      'round-trips a resume position and lists recents newest-first',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 12),
          duration: const Duration(minutes: 90),
        );
        await db.savePlaybackPosition(
          'src',
          ContentKind.episode,
          'e1',
          position: const Duration(minutes: 3),
          duration: const Duration(minutes: 42),
        );

        final read = await db.readPlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
        );
        expect(read, isNotNull);
        expect(read!.position, const Duration(minutes: 12));
        expect(read.duration, const Duration(minutes: 90));
        expect(read.progress, closeTo(12 / 90, 0.001));

        final recents = await db.readRecentPositions('src');
        expect(recents.map((p) => p.itemId).toList(), ['e1', 'm1']);
        // Other sources see nothing.
        expect(await db.readRecentPositions('other'), isEmpty);
        await db.close();
      },
    );

    test('updateLearnedMediaDuration backfills the runtime only a play can '
        'know, and only forward', () async {
      final db = await AppDatabase.openAt(dbPath());
      const kind = ContentKind.movie;
      await db.replaceMediaLibrary(
        'src',
        kind,
        const [MediaCategory(id: 'vod', title: 'VOD', kind: kind)],
        const [
          MediaItem(id: 'm1', title: 'No runtime', kind: kind),
          MediaItem(
            id: 'm2',
            title: 'Claimed runtime',
            kind: kind,
            durationSeconds: 3600,
          ),
        ],
        loadedPages: 1,
        totalPages: 1,
      );
      // The actual play is ground truth: it fills the blank M3U row…
      await db.updateLearnedMediaDuration(
        'src',
        kind,
        'm1',
        const Duration(minutes: 105),
      );
      // …and corrects a provider-claimed runtime.
      await db.updateLearnedMediaDuration(
        'src',
        kind,
        'm2',
        const Duration(minutes: 92),
      );
      final items = await db.readMediaItems('src', kind);
      expect(items.map((i) => i.durationSeconds), [6300, 5520]);

      // A non-positive "duration" is never stored — a paused-at-zero read
      // must not blank 6300.
      await db.updateLearnedMediaDuration('src', kind, 'm1', Duration.zero);
      expect((await db.readMediaItems('src', kind))[0].durationSeconds, 6300);

      // Unknown ids / other kinds match nothing and no-op.
      await db.updateLearnedMediaDuration(
        'src',
        ContentKind.series,
        'm1',
        const Duration(minutes: 5),
      );
      await db.updateLearnedMediaDuration(
        'src',
        kind,
        'ghost',
        const Duration(minutes: 5),
      );
      expect((await db.readMediaItems('src', kind)).map((i) => i.id), [
        'm1',
        'm2',
      ]);
      await db.close();
    });

    test(
      'finishing a title clears its row; early positions are ignored',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 30),
          duration: const Duration(minutes: 90),
        );
        // Past the finished threshold -> row removed.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 88),
          duration: const Duration(minutes: 90),
        );
        expect(
          await db.readPlaybackPosition('src', ContentKind.movie, 'm1'),
          isNull,
        );
        // Under 10s in -> not worth a row.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm2',
          position: const Duration(seconds: 5),
          duration: const Duration(minutes: 90),
        );
        expect(
          await db.readPlaybackPosition('src', ContentKind.movie, 'm2'),
          isNull,
        );
        await db.close();
      },
    );

    test(
      'readPlaybackProgress answers a fraction for every unfinished title',
      () async {
        // The data behind the green bar on a poster card. Three properties are
        // load-bearing and all three are invisible without a query of their own:
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 12),
          duration: const Duration(minutes: 90),
        );
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm2',
          position: const Duration(minutes: 45),
          duration: const Duration(minutes: 60),
        );
        // A different kind: the series tab's rows are episodes, and the movie
        // map must not answer with them.
        await db.savePlaybackPosition(
          'src',
          ContentKind.episode,
          'e1',
          position: const Duration(minutes: 3),
          duration: const Duration(minutes: 42),
        );
        // Another source's movie: keyed by source too.
        await db.savePlaybackPosition(
          'other',
          ContentKind.movie,
          'm9',
          position: const Duration(minutes: 5),
          duration: const Duration(minutes: 100),
        );
        // Just under the finish threshold: this one *does* get a bar, and it is
        // the highest fraction *this* read can ever return — the DB side of the
        // split: [savePlaybackPosition] deletes the row at
        // [AppDatabase.kFinishedFraction], so the partial-bar map never carries
        // a ~100% bar. A finished poster's *full* bar comes from watched_media
        // (see the watched-ids tests below), not from this method.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm3',
          position: const Duration(minutes: 84),
          duration: const Duration(minutes: 90),
        );

        final progress = await db.readPlaybackProgress(
          'src',
          ContentKind.movie,
        );
        expect(progress.keys, unorderedEquals(['m1', 'm2', 'm3']));
        expect(progress['m1'], closeTo(12 / 90, 0.001));
        expect(progress['m2'], closeTo(45 / 60, 0.001));
        expect(progress['m3'], lessThan(AppDatabase.kFinishedFraction));
        expect(
          await db.readPlaybackProgress('src', ContentKind.episode),
          contains('e1'),
        );
        expect(
          await db.readPlaybackProgress('other', ContentKind.movie),
          contains('m9'),
        );
        await db.close();
      },
    );

    test(
      'a finished title has no bar, and an unusable duration draws nothing',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        // Past the finished threshold: the row is *deleted*, so this title's
        // card must come back with no entry at all rather than a ~100% bar.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'done',
          position: const Duration(minutes: 88),
          duration: const Duration(minutes: 90),
        );
        // A zero duration cannot produce a fraction at all (SQLite answers NULL
        // for the division), so it is absent rather than 0.0 — a zero-width bar
        // draws nothing, and an entry would cost every card a Stack child.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'noDuration',
          position: const Duration(minutes: 5),
          duration: Duration.zero,
        );
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'real',
          position: const Duration(minutes: 5),
          duration: const Duration(minutes: 100),
        );

        final progress = await db.readPlaybackProgress(
          'src',
          ContentKind.movie,
        );
        expect(progress.keys, ['real']);
        expect(progress['real'], closeTo(0.05, 0.001));
        await db.close();
      },
    );

    group('watched marks (played to the end)', () {
      test(
        'finishing a title marks it watched and keeps the no-bar contract',
        () async {
          final db = await AppDatabase.openAt(dbPath());
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'done',
            position: const Duration(minutes: 88),
            duration: const Duration(minutes: 90),
          );
          // The resume row is gone (the rail drops finished titles)...
          expect(
            await db.readPlaybackPosition('src', ContentKind.movie, 'done'),
            isNull,
          );
          // ...but the finished *fact* survives, separately, for the card's bar.
          expect(
            await db.readWatchedIds('src', ContentKind.movie),
            contains('done'),
          );
          // And the partial-bar read stays clean of it: the full bar comes from
          // the watched set, so the two maps answer different questions.
          expect(
            await db.readPlaybackProgress('src', ContentKind.movie),
            isNot(contains('done')),
          );
          await db.close();
        },
      );

      test('a new in-progress session clears the watched mark', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.markWatched('src', ContentKind.movie, 'm1');
        // Under the threshold, over the 10 s floor: a real session is running
        // again, so the title is in progress, not done.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 30),
          duration: const Duration(minutes: 120),
        );
        expect(await db.readWatchedIds('src', ContentKind.movie), isEmpty);
        expect(
          await db.readPlaybackPosition('src', ContentKind.movie, 'm1'),
          isNotNull,
        );
        await db.close();
      });

      test('a sub-10-second write neither marks nor un-watches', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.markWatched('src', ContentKind.movie, 'm1');
        // A stray report a hair over the start (a reopened player, a native
        // close a few seconds in) must not un-watch a finished film.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(seconds: 5),
          duration: const Duration(minutes: 120),
        );
        expect(await db.readWatchedIds('src', ContentKind.movie), {'m1'});
        // And it cannot *finish* a film whose duration is unknown: no mark
        // without a duration to measure the threshold against.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'unknown',
          position: const Duration(seconds: 5),
          duration: Duration.zero,
        );
        expect(await db.readWatchedIds('src', ContentKind.movie), {'m1'});
        await db.close();
      });

      test(
        're-finishing an already-watched title stays a single mark',
        () async {
          final db = await AppDatabase.openAt(dbPath());
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'm1',
            position: const Duration(minutes: 88),
            duration: const Duration(minutes: 90),
          );
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'm1',
            position: const Duration(minutes: 90),
            duration: const Duration(minutes: 90),
          );
          expect(await db.readWatchedIds('src', ContentKind.movie), {'m1'});
          await db.close();
        },
      );

      test(
        'an explicit completion marks watched regardless of position',
        () async {
          final db = await AppDatabase.openAt(dbPath());
          // A clean server-side EOF (`completed: true`) is the ground truth that
          // the title played out, even when the last polled position never
          // reached the 95% threshold — a native closed-relay or a final tick
          // well under it must still finish the film.
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'eof',
            position: const Duration(minutes: 10),
            duration: const Duration(minutes: 90),
            completed: true,
          );
          expect(await db.readWatchedIds('src', ContentKind.movie), {'eof'});
          expect(
            await db.readPlaybackPosition('src', ContentKind.movie, 'eof'),
            isNull,
          );
          // It reaches past an unknown duration too: EOF is the fact, so a
          // zero-length report can't block the mark the way the fraction can.
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'eof-nolen',
            position: Duration.zero,
            duration: Duration.zero,
            completed: true,
          );
          expect(await db.readWatchedIds('src', ContentKind.movie), {
            'eof',
            'eof-nolen',
          });
          await db.close();
        },
      );
    });

    group('watch state outbox (cloud delta)', () {
      test(
        'a position write queues one row, a completion replaces it',
        () async {
          final db = await AppDatabase.openAt(dbPath());
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'm1',
            position: const Duration(minutes: 12),
            duration: const Duration(minutes: 90),
          );
          var pending = await db.readWatchOutbox();
          expect(pending.single.itemId, 'm1');
          expect(pending.single.watched, isFalse);
          expect(pending.single.positionMs, 12 * 60 * 1000);

          // The same title finishing is still one row, carrying the final state:
          // a title has one state, not a history of them.
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'm1',
            position: const Duration(minutes: 90),
            duration: const Duration(minutes: 90),
          );
          pending = await db.readWatchOutbox();
          expect(pending.single.itemId, 'm1');
          expect(pending.single.watched, isTrue);
          expect(pending.single.cleared, isFalse);
          await db.close();
        },
      );

      test('removing an entry queues a clear, not a silent absence', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 12),
          duration: const Duration(minutes: 90),
        );
        await db.clearPlaybackPosition('src', ContentKind.movie, 'm1');
        final pending = await db.readWatchOutbox();
        expect(pending.single.cleared, isTrue);
        expect(pending.single.watched, isFalse);
        await db.close();
      });

      test('a sub-10-second write queues nothing', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(seconds: 4),
          duration: const Duration(minutes: 90),
        );
        expect(await db.readWatchOutbox(), isEmpty);
        await db.close();
      });

      test('live and season kinds are never queued', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.markWatched('src', ContentKind.live, 'ch1');
        await db.markWatched('src', ContentKind.season, 's1');
        expect(await db.readWatchOutbox(), isEmpty);
        // The local marks themselves still land: only the cloud copy is
        // restricted to resumable kinds.
        expect(
          await db.readWatchedIds('src', ContentKind.live),
          contains('ch1'),
        );
        await db.close();
      });

      test('a pulled state is applied without being queued back', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.applyWatchStates([
          WatchState(
            sourceId: 'src',
            kind: ContentKind.movie,
            itemId: 'm1',
            positionMs: 90000,
            durationMs: 5400000,
          ),
          WatchState(
            sourceId: 'src',
            kind: ContentKind.episode,
            itemId: 'e1',
            watched: true,
          ),
        ]);
        expect(await db.readWatchOutbox(), isEmpty);
        final position = await db.readPlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
        );
        expect(position!.position, const Duration(seconds: 90));
        expect(
          await db.readWatchedIds('src', ContentKind.episode),
          contains('e1'),
        );

        // A clear removes both halves.
        await db.applyWatchStates([
          WatchState(sourceId: 'src', kind: ContentKind.movie, itemId: 'm1'),
          WatchState(sourceId: 'src', kind: ContentKind.episode, itemId: 'e1'),
        ]);
        expect(
          await db.readPlaybackPosition('src', ContentKind.movie, 'm1'),
          isNull,
        );
        expect(await db.readWatchedIds('src', ContentKind.episode), isEmpty);
        await db.close();
      });

      test('the push snapshot comes from the catalogue by id', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.replaceMediaLibrary('src', ContentKind.movie, const [], const [
          MediaItem(
            id: 'm1',
            title: 'A film',
            kind: ContentKind.movie,
            year: '2026',
            poster: 'https://cdn.example/p.jpg',
            backdrop: 'https://cdn.example/w.jpg',
          ),
        ]);
        final meta = await db.readWatchMetadata([
          WatchState(
            sourceId: 'src',
            kind: ContentKind.movie,
            itemId: 'm1',
            positionMs: 1000,
          ),
          // An id the catalogue no longer holds contributes nothing: the push
          // sends no metadata and the server keeps whatever it stored.
          WatchState(
            sourceId: 'src',
            kind: ContentKind.movie,
            itemId: 'gone',
            positionMs: 1000,
          ),
        ]);
        expect(meta, hasLength(1));
        final entry = meta.values.single;
        expect(entry.title, 'A film');
        expect(entry.year, '2026');
        expect(entry.poster, 'https://cdn.example/p.jpg');
        expect(entry.backdrop, 'https://cdn.example/w.jpg');
        await db.close();
      });

      test(
        'readWatchStates merges both tables, newest stamp winning',
        () async {
          final db = await AppDatabase.openAt(dbPath());
          await db.savePlaybackPosition(
            'src',
            ContentKind.movie,
            'm1',
            position: const Duration(minutes: 3),
            duration: const Duration(minutes: 90),
          );
          await db.markWatched('src', ContentKind.movie, 'm2');
          final states = await db.readWatchStates(['src', 'other']);
          expect(states, hasLength(2));
          final byId = {for (final s in states) s.itemId: s};
          expect(byId['m1']!.positionMs, 3 * 60 * 1000);
          expect(byId['m1']!.watched, isFalse);
          expect(byId['m2']!.watched, isTrue);
          await db.close();
        },
      );

      test('delivered rows are cleared only when still unchanged', () async {
        final db = await AppDatabase.openAt(dbPath());
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 3),
          duration: const Duration(minutes: 90),
        );
        final sent = await db.readWatchOutbox();
        // A newer position replaces the row while the push is in flight.
        await db.savePlaybackPosition(
          'src',
          ContentKind.movie,
          'm1',
          position: const Duration(minutes: 4),
          duration: const Duration(minutes: 90),
        );
        await db.clearWatchOutbox(sent);
        final pending = await db.readWatchOutbox();
        expect(pending.single.positionMs, 4 * 60 * 1000);
        await db.close();
      });
    });

    test('upgrading seeds the watch outbox with existing progress', () async {
      // Same data-loss guard as the favorites seed: the first pull after the
      // upgrade mirrors the profile, which has never heard of this history.
      // Without the seed every resume point and watched mark of the
      // cloud-managed sources would be deleted by a sync the user never asked
      // for.
      final path = dbPath();
      await createReleasedDatabaseFixture(path, 12);
      final db = await AppDatabase.openAt(path);

      final pending = await db.readWatchOutbox();
      final seeded = pending.where((e) => e.itemId == 'movie-1').single;
      expect(seeded.kind, ContentKind.movie);
      expect(seeded.positionMs, 60000);
      expect(seeded.durationMs, 600000);
      expect(seeded.watched, isFalse);
      // The local row itself is untouched by the seeding.
      expect(
        (await db.readPlaybackPosition(
          'released-source',
          ContentKind.movie,
          'movie-1',
        ))!.position,
        const Duration(seconds: 60),
      );
      await db.close();
    });

    test('a queued clear survives the watch-outbox branch re-running', () async {
      // There is no onDowngrade: an older build re-stamps the version down and a
      // newer one then re-runs every branch. `watch_outbox` already holds the
      // clear, so OR IGNORE must not resurrect the in-progress row the seed
      // would otherwise compute from a stale local row.
      final path = dbPath();
      final first = await AppDatabase.openAt(path);
      await first.savePlaybackPosition(
        'released-source',
        ContentKind.movie,
        'movie-1',
        position: const Duration(minutes: 5),
        duration: const Duration(minutes: 90),
      );
      await first.clearPlaybackPosition(
        'released-source',
        ContentKind.movie,
        'movie-1',
      );
      expect((await first.readWatchOutbox()).single.cleared, isTrue);
      await first.close();

      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.setVersion(15);
      await raw.close();

      final second = await AppDatabase.openAt(path);
      expect(
        (await second.readWatchOutbox()).single.cleared,
        isTrue,
        reason: 'a re-run must not turn a pending clear back into progress',
      );
      await second.close();
    });

    test('v10 database gains the playback_positions table on upgrade', () async {
      // Simulate a pre-v11 install: open at v10 (no positions table), then
      // reopen through AppDatabase so the oldV < 11 repair branch runs.
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final raw = await openDatabase(
        dbPath(),
        version: 10,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE sources (id TEXT PRIMARY KEY, '
            'name TEXT NOT NULL, synced_at INTEGER, epg_synced_at INTEGER)',
          );
          // `programmes` has existed since onCreate/oldV<2, so a genuine v10
          // install always has it too — the v11->v12 index-add branch targets it.
          await db.execute(
            'CREATE TABLE programmes (source_id TEXT NOT NULL, '
            'channel_id TEXT NOT NULL, start INTEGER NOT NULL, '
            'stop INTEGER NOT NULL, title TEXT NOT NULL, description TEXT)',
          );
        },
      );
      await raw.close();

      final db = await AppDatabase.openAt(dbPath());
      await db.savePlaybackPosition(
        'src',
        ContentKind.movie,
        'm1',
        position: const Duration(minutes: 12),
        duration: const Duration(minutes: 90),
      );
      expect(
        await db.readPlaybackPosition('src', ContentKind.movie, 'm1'),
        isNotNull,
      );
      await db.close();
    });
  });

  group('AppDatabase programmes', () {
    test(
      'programmesForChannels batches the window query per channel',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h) => DateTime.utc(2024, 1, 1, h);
        await db.replaceEpg('src1', [
          Programme(channelId: 'ch1', start: t(10), stop: t(11), title: 'A'),
          Programme(channelId: 'ch1', start: t(11), stop: t(12), title: 'B'),
          Programme(channelId: 'ch2', start: t(10), stop: t(11), title: 'C'),
          Programme(
            channelId: 'ch3',
            start: t(1),
            stop: t(2),
            title: 'OutOfWindow',
          ),
        ]);

        final byChannel = await db.programmesForChannels(
          'src1',
          ['ch1', 'ch2', 'ch3'],
          from: t(10),
          to: t(12),
        );

        expect(byChannel['ch1']!.map((p) => p.title), ['A', 'B']);
        expect(byChannel['ch2']!.map((p) => p.title), ['C']);
        expect(byChannel.containsKey('ch3'), isFalse);
        expect(
          await db.programmesForChannels(
            'src1',
            const [],
            from: t(0),
            to: t(23),
          ),
          isEmpty,
        );
        await db.close();
      },
    );

    test(
      'returns a channel\'s programmes overlapping a window, ordered',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h, [int m = 0]) => DateTime.utc(2024, 1, 1, h, m);
        await db.replaceEpg('src1', [
          Programme(channelId: 'ch1', start: t(8), stop: t(9), title: 'Early'),
          Programme(channelId: 'ch1', start: t(10), stop: t(11), title: 'A'),
          Programme(channelId: 'ch1', start: t(11), stop: t(12), title: 'B'),
          Programme(channelId: 'ch1', start: t(13), stop: t(14), title: 'Late'),
          Programme(
            channelId: 'ch2',
            start: t(10),
            stop: t(11),
            title: 'Other',
          ),
        ]);

        final progs = await db.programmesForChannel(
          'src1',
          'ch1',
          from: t(10),
          to: t(12),
        );
        // Ordered by start; other channels excluded; out-of-window dropped.
        expect(progs.map((p) => p.title), ['A', 'B']);

        // Overlap, not containment: a window edge that cuts through A and B still
        // includes both (A ends after `from`, B starts before `to`).
        final overlap = await db.programmesForChannel(
          'src1',
          'ch1',
          from: t(10, 30),
          to: t(11, 30),
        );
        expect(overlap.map((p) => p.title), ['A', 'B']);

        // A window before any cached programme is empty.
        final empty = await db.programmesForChannel(
          'src1',
          'ch1',
          from: t(0),
          to: t(1),
        );
        expect(empty, isEmpty);
        await db.close();
      },
    );

    test(
      'a failure mid-insert rolls back the whole replaceEpg transaction',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h, [int m = 0]) => DateTime.utc(2024, 1, 1, h, m);
        // Seed the sources row first — replaceEpg's timestamp update is a
        // no-op without it, which would make `before` trivially null.
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        final good = Programme(
          channelId: 'ch1',
          start: t(10),
          stop: t(11),
          title: 'Good',
        );
        await db.replaceEpg('src1', [good]);
        final before = await db.lastEpgSynced('src1');
        expect(before, isNotNull);

        // The iterable yields one row, then throws mid-loop — proves the
        // delete + partial insert both roll back together with the timestamp.
        await expectLater(
          db.replaceEpg(
            'src1',
            _throwingProgrammes(
              Programme(
                channelId: 'ch1',
                start: t(12),
                stop: t(13),
                title: 'Partial',
              ),
            ),
          ),
          throwsA(isA<StateError>()),
        );

        final result = await db.nowNext('src1', t(10, 30));
        expect(result.now['ch1']?.title, 'Good');
        expect(await db.lastEpgSynced('src1'), before);
        await db.close();
      },
    );
  });

  group('AppDatabase.replaceEpgStream', () {
    test(
      'a success-empty stream clears stale rows and advances epg_synced_at',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h, [int m = 0]) => DateTime.utc(2024, 1, 1, h, m);
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        await db.replaceEpg('src1', [
          Programme(
            channelId: 'ch1',
            start: t(10),
            stop: t(11),
            title: 'Stale',
          ),
        ]);

        // Millisecond-truncated to match epg_synced_at's storage precision —
        // an empty stream is fast enough end-to-end that comparing against a
        // microsecond-precision `DateTime.now()` was flaky (the stored value
        // can floor into the same millisecond as a `beforeCall` that's a
        // fraction of a millisecond ahead of it).
        final beforeCall = DateTime.fromMillisecondsSinceEpoch(
          DateTime.now().millisecondsSinceEpoch,
        );
        await db.replaceEpgStream(
          'src1',
          const Stream<List<Programme>>.empty(),
        );

        final result = await db.nowNext('src1', t(10, 30));
        expect(result.now, isEmpty);
        final synced = await db.lastEpgSynced('src1');
        expect(synced, isNotNull);
        expect(
          synced!.isAtSameMomentAs(beforeCall) || synced.isAfter(beforeCall),
          isTrue,
        );
        await db.close();
      },
    );

    test(
      'a mid-stream error retains the last-good guide and old timestamp',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h, [int m = 0]) => DateTime.utc(2024, 1, 1, h, m);
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        await db.replaceEpg('src1', [
          Programme(channelId: 'ch1', start: t(10), stop: t(11), title: 'Good'),
        ]);
        final before = await db.lastEpgSynced('src1');
        expect(before, isNotNull);

        Stream<List<Programme>> throwingBatches() async* {
          yield [
            Programme(
              channelId: 'ch1',
              start: t(12),
              stop: t(13),
              title: 'Partial',
            ),
          ];
          throw StateError('epg batch feed failed mid-stream');
        }

        await expectLater(
          db.replaceEpgStream('src1', throwingBatches()),
          throwsA(isA<StateError>()),
        );

        final result = await db.nowNext('src1', t(10, 30));
        expect(result.now['ch1']?.title, 'Good');
        expect(await db.lastEpgSynced('src1'), before);
        await db.close();
      },
    );

    test(
      'the previous guide stays readable while its replacement stages',
      () async {
        // A large guide is written to a fresh generation in bounded
        // transactions; until the tiny active-generation flip, every read
        // keeps serving the old guide and never waits on a whole-ingest
        // transaction.
        final db = await AppDatabase.openAt(dbPath());
        DateTime t(int h) => DateTime.utc(2024, 1, 1, h);
        await db.replaceLibrary(
          'src1',
          'Src',
          const [Category(id: 'c1', title: 'News')],
          const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
        );
        await db.replaceEpg('src1', [
          Programme(
            channelId: 'ch1',
            start: t(10),
            stop: t(11),
            title: 'Old',
          ),
        ]);

        final staged = Completer<void>();
        final release = Completer<void>();
        Stream<List<Programme>> replacement() async* {
          yield [
            for (var i = 0; i < 600; i++)
              Programme(
                channelId: 'ch1',
                start: t(10),
                stop: t(11),
                title: 'New $i',
              ),
          ];
          staged.complete();
          await release.future;
          yield [
            Programme(
              channelId: 'ch1',
              start: t(11),
              stop: t(12),
              title: 'Tail',
            ),
          ];
        }

        final replacing = db.replaceEpgStream('src1', replacement());
        await staged.future;
        // One staging chunk has committed, yet the active guide is still old.
        final during = await db.nowNext(
          'src1',
          t(10).add(const Duration(minutes: 30)),
        );
        expect(during.now['ch1']?.title, 'Old');

        release.complete();
        await replacing;
        final after = await db.nowNext(
          'src1',
          t(10).add(const Duration(minutes: 30)),
        );
        expect(after.now['ch1']?.title, startsWith('New '));
        final tail = await db.programmesForChannel(
          'src1',
          'ch1',
          from: t(11),
          to: t(12),
        );
        expect(tail.single.title, 'Tail');
        expect(await db.lastEpgSynced('src1'), isNotNull);
        await db.close();
      },
    );

    test('a completed multi-batch stream lands all rows atomically', () async {
      final db = await AppDatabase.openAt(dbPath());
      DateTime t(int h, [int m = 0]) => DateTime.utc(2024, 1, 1, h, m);
      await db.replaceLibrary(
        'src1',
        'Src',
        const [Category(id: 'c1', title: 'News')],
        const [Channel(id: 'ch1', name: 'One', categoryId: 'c1')],
      );

      Stream<List<Programme>> batches() async* {
        yield [
          Programme(channelId: 'ch1', start: t(10), stop: t(11), title: 'A'),
        ];
        yield [
          Programme(channelId: 'ch1', start: t(11), stop: t(12), title: 'B'),
        ];
        yield [
          Programme(channelId: 'ch1', start: t(12), stop: t(13), title: 'C'),
        ];
      }

      final metrics = await db.replaceEpgStream('src1', batches());

      final progs = await db.programmesForChannel(
        'src1',
        'ch1',
        from: t(9),
        to: t(14),
      );
      expect(progs.map((p) => p.title), ['A', 'B', 'C']);
      expect(await db.lastEpgSynced('src1'), isNotNull);
      expect(metrics.providerDuration, isNot(Duration.zero));
      expect(metrics.databaseDuration, isNot(Duration.zero));
      await db.close();
    });
  });

  group('AppDatabase EPG index', () {
    Future<Set<String>> programmeIndexes(String path) async {
      // A fresh connection to inspect sqlite_master. `openDatabase` here is
      // singleInstance by default, so it must run *after* the AppDatabase
      // connection to the same path has been closed — otherwise it hands
      // back (and then closes) that very same shared connection.
      final raw = await databaseFactoryFfi.openDatabase(path);
      final rows = await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='index' "
        "AND tbl_name='programmes'",
      );
      await raw.close();
      return {for (final r in rows) r['name'] as String};
    }

    test('the EPG indexes exist on a fresh database', () async {
      final path = dbPath();
      final db = await AppDatabase.openAt(path);
      await db.close();
      expect(
        await programmeIndexes(path),
        containsAll([
          'idx_prog_lookup',
          'idx_prog_source_start',
          'idx_prog_now',
        ]),
      );
    });

    test(
      'a v11 database gains the EPG indexes on upgrade, keeping seeded EPG',
      () async {
        final path = dbPath();
        await createReleasedDatabaseFixture(path, 11);

        final db = await AppDatabase.openAt(path);
        // The fixture's seeded programme survived the upgrade to current.
        final progs = await db.programmesForChannel(
          'released-source',
          'channel-1',
          from: DateTime.fromMillisecondsSinceEpoch(0),
          to: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        expect(progs.map((p) => p.title), ['Fixture Programme']);
        await db.close();

        expect(
          await programmeIndexes(path),
          containsAll([
            'idx_prog_lookup',
            'idx_prog_source_start',
            'idx_prog_now',
          ]),
        );
      },
    );

    test('a v12 database gains idx_prog_now on upgrade', () async {
      final path = dbPath();
      await createReleasedDatabaseFixture(path, 12);
      expect(await programmeIndexes(path), isNot(contains('idx_prog_now')));

      final db = await AppDatabase.openAt(path);
      await db.close();

      expect(await programmeIndexes(path), contains('idx_prog_now'));
    });

    // Re-entrancy: an older build opened against a newer file silently
    // re-stamps the version down (no `onDowngrade` handler), so the upgrade
    // branches run again over a schema that already has their changes.
    test(
      're-running the v13 branch over the current schema is a no-op',
      () async {
        final path = dbPath();
        final db = await AppDatabase.openAt(path);
        await db.close();
        final before = await programmeIndexes(path);

        final raw = await databaseFactoryFfi.openDatabase(path);
        await raw.setVersion(12);
        await raw.close();

        final reopened = await AppDatabase.openAt(path);
        await reopened.close();
        expect(await programmeIndexes(path), before);
      },
    );

    group('now/next query plans', () {
      late AppDatabase db;
      final firstStart = DateTime.utc(2026, 1, 1);
      final at = firstStart.add(const Duration(minutes: 30));

      setUp(() async {
        db = await AppDatabase.openAt(dbPath());
        const channelCount = 2000;
        const perChannel = 10; // ~20k programmes total.
        await db.replaceEpg('perf-source', <Programme>[
          for (var c = 0; c < channelCount; c++)
            for (var i = 0; i < perChannel; i++)
              Programme(
                channelId: 'channel-$c',
                start: firstStart.add(Duration(hours: i)),
                stop: firstStart.add(Duration(hours: i + 1)),
                title: 'P$c-$i',
              ),
        ]);
      });

      tearDown(() => db.close());

      test('the "now" half is served by the covering idx_prog_now', () async {
        final plan = await db.explainNowQueryPlan('perf-source', at);
        expect(plan.any((d) => d.contains('idx_prog_now')), isTrue);
      });

      // Without the `INDEXED BY` pin the planner drives this off
      // `idx_prog_source_start` and has to sort every future programme into a
      // temp B-tree — same rows out, an order of magnitude slower. Results
      // alone can't catch that, so the plan is the assertion.
      test(
        'the "next" half streams off idx_prog_lookup with no temp B-tree',
        () async {
          final plan = await db.explainNextQueryPlan('perf-source', at);
          expect(plan.any((d) => d.contains('idx_prog_lookup')), isTrue);
          expect(plan.any((d) => d.contains('TEMP B-TREE')), isFalse);
        },
      );
    });
  });

  group('AppDatabase.nowNextForChannels', () {
    // Additive/windowed counterpart of `nowNext`, not yet wired into the UI.
    final firstStart = DateTime.utc(2026, 1, 1);

    Future<AppDatabase> seeded() async {
      final db = await AppDatabase.openAt(dbPath());
      await db.replaceEpg('src', <Programme>[
        for (final c in ['a', 'b', 'c'])
          for (var i = 0; i < 4; i++)
            Programme(
              channelId: c,
              start: firstStart.add(Duration(hours: i)),
              stop: firstStart.add(Duration(hours: i + 1)),
              title: '$c-$i',
            ),
      ]);
      return db;
    }

    test('matches nowNext restricted to the requested channels', () async {
      final db = await seeded();
      final at = firstStart.add(const Duration(minutes: 30));
      final full = await db.nowNext('src', at);
      final windowed = await db.nowNextForChannels('src', ['a', 'c'], at);

      expect(windowed.now.keys, unorderedEquals(['a', 'c']));
      expect(windowed.next.keys, unorderedEquals(['a', 'c']));
      for (final id in ['a', 'c']) {
        expect(windowed.now[id]!.title, full.now[id]!.title);
        expect(windowed.next[id]!.title, full.next[id]!.title);
        expect(windowed.now[id]!.start, full.now[id]!.start);
        expect(windowed.next[id]!.start, full.next[id]!.start);
      }
      await db.close();
    });

    test('empty ids, unknown ids, and duplicates are harmless', () async {
      final db = await seeded();
      final at = firstStart.add(const Duration(minutes: 30));
      final empty = await db.nowNextForChannels('src', const [], at);
      expect(empty.now, isEmpty);
      expect(empty.next, isEmpty);

      final mixed = await db.nowNextForChannels('src', ['a', 'a', 'zz'], at);
      expect(mixed.now.keys, ['a']);
      expect(mixed.next.keys, ['a']);
      await db.close();
    });

    test('chunks past the bound-variable limit', () async {
      final db = await seeded();
      final at = firstStart.add(const Duration(minutes: 30));
      // Well over the 500-id chunk so the loop runs several times.
      final ids = ['b', for (var i = 0; i < 1200; i++) 'filler-$i'];
      final result = await db.nowNextForChannels('src', ids, at);
      expect(result.now.keys, ['b']);
      expect(result.next.keys, ['b']);
      await db.close();
    });

    test('past the end of the guide there is no next', () async {
      final db = await seeded();
      final at = firstStart.add(const Duration(hours: 3, minutes: 30));
      final result = await db.nowNextForChannels('src', ['a'], at);
      expect(result.now['a']!.title, 'a-3');
      expect(result.next, isEmpty);
      await db.close();
    });
  });

  group('stable identity migration', () {
    test('moves cache, favorites, EPG, and positions atomically', () async {
      final db = await AppDatabase.openAt(dbPath());
      final now = DateTime.now();
      await db.replaceLibrary(
        'xtream:http://provider.invalid|old-user',
        'Provider',
        const [Category(id: 'news', title: 'News')],
        const [Channel(id: '42', name: 'Channel', categoryId: 'news')],
      );
      await db.replaceEpg('xtream:http://provider.invalid|old-user', [
        Programme(
          channelId: '42',
          start: now.subtract(const Duration(minutes: 5)),
          stop: now.add(const Duration(minutes: 25)),
          title: 'Now',
        ),
      ]);
      await db.setFavorite(
        'xtream:http://provider.invalid|old-user',
        ContentKind.live,
        '42',
        true,
      );
      await db.savePlaybackPosition(
        'xtream:http://provider.invalid|old-user',
        ContentKind.movie,
        'movie-7',
        position: const Duration(minutes: 12),
        duration: const Duration(minutes: 90),
      );
      await db.markWatched(
        'xtream:http://provider.invalid|old-user',
        ContentKind.movie,
        'movie-8',
      );

      await db.migrateSourceNamespace(
        'xtream:http://provider.invalid|old-user',
        'stable-source-uuid',
      );

      expect(await db.readChannels('stable-source-uuid'), hasLength(1));
      expect(await db.readFavoriteIds('stable-source-uuid', ContentKind.live), {
        '42',
      });
      expect(
        await db.readPlaybackPosition(
          'stable-source-uuid',
          ContentKind.movie,
          'movie-7',
        ),
        isNotNull,
      );
      expect(
        await db.readWatchedIds('stable-source-uuid', ContentKind.movie),
        contains('movie-8'),
      );
      expect(
        (await db.nowNext('stable-source-uuid', now)).now['42']?.title,
        'Now',
      );
      expect(
        await db.readChannels('xtream:http://provider.invalid|old-user'),
        isEmpty,
      );
      await db.close();
    });

    test('keeps the stable namespace when a legacy row collides', () async {
      final db = await AppDatabase.openAt(dbPath());
      const legacy = 'xtream:http://provider.invalid|old-user';
      const stable = 'stable-source-uuid';
      final now = DateTime.now();

      // Both namespaces describe the same provider, so they carry the same ids:
      // legacy `news`/`42` and stable `news`/`42`. Only the stable copy may
      // survive, and the legacy rows that do not collide (`sports`/`99`) must
      // still move. This is the shape that used to throw a UNIQUE violation out
      // of `main()` and stop the app from ever producing a first frame.
      await db.replaceLibrary(
        legacy,
        'Provider',
        const [
          Category(id: 'news', title: 'News'),
          Category(id: 'sports', title: 'Sports'),
        ],
        const [
          Channel(id: '42', name: 'Legacy 42', categoryId: 'news'),
          Channel(id: '99', name: 'Legacy 99', categoryId: 'sports'),
        ],
      );
      await db.replaceEpg(legacy, [
        Programme(
          channelId: '42',
          start: now.subtract(const Duration(minutes: 5)),
          stop: now.add(const Duration(minutes: 25)),
          title: 'Legacy Now',
        ),
      ]);
      await db.setFavorite(legacy, ContentKind.live, '42', true);

      await db.replaceLibrary(
        stable,
        'Provider',
        const [Category(id: 'news', title: 'News')],
        const [Channel(id: '42', name: 'Stable 42', categoryId: 'news')],
      );

      await db.migrateSourceNamespace(legacy, stable);

      expect(
        {for (final c in await db.readChannels(stable)) c.id: c.name},
        {'42': 'Stable 42', '99': 'Legacy 99'},
      );
      expect(await db.readCategories(stable), hasLength(2));
      expect(await db.readChannels(legacy), isEmpty);
      expect(await db.readCategories(legacy), isEmpty);
      expect(await db.readFavoriteIds(stable, ContentKind.live), {'42'});
      // The outbox rides along (it used to be left behind under the dead id).
      expect((await db.readFavoritesOutbox()).map((e) => e.sourceId).toSet(), {
        stable,
      });
      // The collided channel keeps the stable row but the (non-colliding) EPG
      // moves, so the stable namespace ends up with a working guide.
      expect((await db.nowNext(stable, now)).now['42']?.title, 'Legacy Now');
      await db.close();
    });

    test(
      'migrateAllSourceIdentities survives a colliding legacy namespace',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        const config = SourceConfig(
          id: 'stable-uuid',
          kind: SourceKind.xtream,
          label: 'Provider',
          fields: {
            'host': 'http://provider.invalid',
            'username': 'old-user',
            'password': 'p',
          },
        );
        final legacy = config.legacyCacheId;
        expect(legacy, isNot(config.id));
        await db.replaceLibrary(
          legacy,
          'Provider',
          const [Category(id: 'news', title: 'News')],
          const [Channel(id: '42', name: 'Legacy 42', categoryId: 'news')],
        );
        await db.replaceLibrary(
          config.id,
          'Provider',
          const [Category(id: 'news', title: 'News')],
          const [Channel(id: '42', name: 'Stable 42', categoryId: 'news')],
        );

        // The boot path: must complete rather than throw.
        await migrateAllSourceIdentities(db, [config]);

        expect(
          (await db.readChannels(config.id)).map((c) => c.name),
          contains('Stable 42'),
        );
        expect(await db.readChannels(legacy), isEmpty);
        await db.close();
      },
    );

    test(
      'rewrites legacy M3U URL keys without losing favorites or EPG',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        const locator =
            'HTTP://Example.Invalid:80/a/../live/1.ts?username=u&password=p';
        final stableId = stableM3uChannelId(locator);
        final now = DateTime.now();
        await db.replaceLibrary(
          'stable-m3u-source',
          'M3U',
          const [Category(id: 'news', title: 'News')],
          const [
            Channel(
              id: locator,
              name: 'Channel',
              categoryId: 'news',
              extra: {'url': locator, 'tvgId': 'channel.one'},
            ),
          ],
        );
        await db.replaceEpg('stable-m3u-source', [
          Programme(
            channelId: locator,
            start: now.subtract(const Duration(minutes: 5)),
            stop: now.add(const Duration(minutes: 25)),
            title: 'Now',
          ),
        ]);
        await db.setFavorite(
          'stable-m3u-source',
          ContentKind.live,
          locator,
          true,
        );

        await db.migrateM3uChannelIds('stable-m3u-source');

        expect(
          (await db.readChannels('stable-m3u-source')).single.id,
          stableId,
        );
        expect(
          await db.readFavoriteIds('stable-m3u-source', ContentKind.live),
          {stableId},
        );
        expect(
          (await db.nowNext('stable-m3u-source', now)).now[stableId]?.title,
          'Now',
        );
        await db.close();
      },
    );

    // `migrateM3uChannelIds` runs for every M3U source on every boot, twice
    // (main.dart before first paint, then HomeShell). The already-migrated
    // case has to cost nothing.
    test('an already-migrated M3U source performs no writes', () async {
      final path = dbPath();
      final db = await AppDatabase.openAt(path);
      const locator = 'http://example.invalid/live/1.ts';
      final stableId = stableM3uChannelId(locator);
      final now = DateTime.now();
      await db.replaceLibrary('m3u-src', 'M3U', const [], const [
        Channel(
          id: locator,
          name: 'Channel',
          extra: {'url': locator, 'tvgId': 'channel.one'},
        ),
      ]);
      await db.replaceEpg('m3u-src', [
        Programme(
          channelId: locator,
          start: now.subtract(const Duration(minutes: 5)),
          stop: now.add(const Duration(minutes: 25)),
          title: 'Now',
        ),
      ]);
      await db.setFavorite('m3u-src', ContentKind.live, locator, true);

      // `singleInstance` is on by default, so opening the same path while the
      // AppDatabase holds it hands back that very connection — which is what
      // makes `total_changes()` (a per-connection counter) observe the
      // migration's writes. Deliberately not closed: `db.close()` owns it.
      final shared = await databaseFactoryFfi.openDatabase(path);
      Future<int> totalChanges() async =>
          (await shared.rawQuery('SELECT total_changes() AS n')).first['n']
              as int;

      // Positive control: the first pass really does write. Without it a
      // regression that stopped `shared` being the same connection would make
      // the no-write assertion below pass vacuously.
      final beforeFirst = await totalChanges();
      await db.migrateM3uChannelIds('m3u-src');
      final afterFirst = await totalChanges();
      expect(afterFirst, greaterThan(beforeFirst));
      expect((await db.readChannels('m3u-src')).single.id, stableId);

      // Second pass: everything is already stable, so the probes short-circuit
      // and nothing is written.
      await db.migrateM3uChannelIds('m3u-src');
      expect(await totalChanges(), afterFirst);

      // …and the data is still intact.
      expect((await db.readChannels('m3u-src')).single.id, stableId);
      expect(await db.readFavoriteIds('m3u-src', ContentKind.live), {stableId});
      expect((await db.nowNext('m3u-src', now)).now[stableId]?.title, 'Now');
      await db.close();
    });

    test('a legacy favorite alone still triggers the migration', () async {
      // The channel cache can be empty (or already stable) while favorites and
      // EPG still carry legacy keys — the probe has to look at all three.
      final db = await AppDatabase.openAt(dbPath());
      const locator = 'http://example.invalid/live/2.ts';
      await db.setFavorite('m3u-src', ContentKind.live, locator, true);

      await db.migrateM3uChannelIds('m3u-src');

      expect(await db.readFavoriteIds('m3u-src', ContentKind.live), {
        stableM3uChannelId(locator),
      });
      await db.close();
    });

    test('a legacy programme key alone still triggers the migration', () async {
      final db = await AppDatabase.openAt(dbPath());
      const locator = 'http://example.invalid/live/3.ts';
      final now = DateTime.now();
      await db.replaceEpg('m3u-src', [
        Programme(
          channelId: locator,
          start: now.subtract(const Duration(minutes: 5)),
          stop: now.add(const Duration(minutes: 25)),
          title: 'Now',
        ),
      ]);

      await db.migrateM3uChannelIds('m3u-src');

      expect(
        (await db.nowNext(
          'm3u-src',
          now,
        )).now[stableM3uChannelId(locator)]?.title,
        'Now',
      );
      await db.close();
    });
  });

  group('AppDatabase batched favorites', () {
    test('clearFavorites removes only the given source and kind', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.setFavorite('a', ContentKind.live, '1', true);
      await db.setFavorite('a', ContentKind.movie, '2', true);
      await db.setFavorite('b', ContentKind.live, '3', true);

      await db.clearFavorites('a', ContentKind.live);

      expect(await db.readFavoriteIds('a', ContentKind.live), isEmpty);
      expect(await db.readFavoriteIds('a', ContentKind.movie), {'2'});
      expect(await db.readFavoriteIds('b', ContentKind.live), {'3'});
      await db.close();
    });

    test('setFavorites matches per-row setFavorite', () async {
      final db = await AppDatabase.openAt(dbPath());
      await db.setFavorites('a', ContentKind.live, ['1', '2', '2', '3']);
      expect(await db.readFavoriteIds('a', ContentKind.live), {'1', '2', '3'});

      // Upsert, exactly like setFavorite(..., true) on an existing row.
      await db.setFavorites('a', ContentKind.live, ['3', '4']);
      expect(await db.readFavoriteIds('a', ContentKind.live), {
        '1',
        '2',
        '3',
        '4',
      });

      await db.setFavorites('a', ContentKind.live, const []);
      expect(await db.readFavoriteIds('a', ContentKind.live), {
        '1',
        '2',
        '3',
        '4',
      });
      await db.close();
    });
  });

  group('LibraryRepository', () {
    test(
      'fetches from the source on a cold load, then serves from cache',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        final source = _FakeSource();
        final repo = LibraryRepository(source: source, db: db);

        final cold = await repo.load();
        expect(cold.fromCache, isFalse);
        expect(cold.channels, hasLength(2));
        expect(source.channelCalls, 1);

        final warm = await repo.load();
        expect(warm.fromCache, isTrue);
        expect(warm.channels, hasLength(2));
        // The cache served the second load without touching the provider again.
        expect(source.channelCalls, 1);

        final forced = await repo.load(forceRefresh: true);
        expect(forced.fromCache, isFalse);
        expect(source.channelCalls, 2);
        await db.close();
      },
    );

    test('archiveProgrammes gates on archive and honours the window', () async {
      final db = await AppDatabase.openAt(dbPath());
      final repo = LibraryRepository(source: _FakeSource(), db: db);
      final now = DateTime.now();

      await db.replaceEpg('fake', [
        // Inside a 2-day window (yesterday) and outside it (a week ago).
        Programme(
          channelId: 'ch1',
          start: now.subtract(const Duration(days: 1, hours: 1)),
          stop: now.subtract(const Duration(days: 1)),
          title: 'Yesterday',
        ),
        Programme(
          channelId: 'ch1',
          start: now.subtract(const Duration(days: 7, hours: 1)),
          stop: now.subtract(const Duration(days: 7)),
          title: 'LastWeek',
        ),
      ]);

      // A non-archive channel never touches the guide.
      final none = await repo.archiveProgrammes(
        const Channel(id: 'ch1', name: 'One'),
      );
      expect(none, isEmpty);

      // A 2-day archive channel sees only the in-window programme.
      final within = await repo.archiveProgrammes(
        const Channel(id: 'ch1', name: 'One', archiveDays: 2),
      );
      expect(within.map((p) => p.title), ['Yesterday']);
      await db.close();
    });

    test('resolveArchive delegates to the source', () async {
      final db = await AppDatabase.openAt(dbPath());
      final repo = LibraryRepository(source: _FakeSource(), db: db);
      // _FakeSource has no catch-up, so the passthrough surfaces its throw.
      await expectLater(
        repo.resolveArchive(
          const Channel(id: 'ch1', name: 'One', archiveDays: 2),
          Programme(
            channelId: 'ch1',
            start: DateTime(2024),
            stop: DateTime(2024, 1, 1, 1),
            title: 'X',
          ),
        ),
        throwsUnsupportedError,
      );
      await db.close();
    });

    test(
      'a success-empty EPG refresh clears stale programmes and advances the sync time',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        final source = _FakeSource()..epgResult = const [];
        final repo = LibraryRepository(source: source, db: db);
        final now = DateTime.now();

        await db.replaceEpg('fake', [
          Programme(
            channelId: 'a',
            start: now.subtract(const Duration(minutes: 30)),
            stop: now.add(const Duration(minutes: 30)),
            title: 'Stale',
          ),
        ]);

        final beforeLoad = DateTime.now();
        await repo.load(forceRefresh: true);
        // `load` returns as soon as the channel list is ready; the guide
        // refreshes behind it.
        await repo.pendingEpgRefresh;

        final result = await db.nowNext('fake', now);
        expect(result.now, isEmpty);
        final synced = await db.lastEpgSynced('fake');
        expect(synced, isNotNull);
        expect(
          synced!.isAtSameMomentAs(beforeLoad) || synced.isAfter(beforeLoad),
          isTrue,
        );
        await db.close();
      },
    );

    test(
      'a failed EPG refresh retains cached programmes and does not advance the sync time',
      () async {
        final db = await AppDatabase.openAt(dbPath());
        final now = DateTime.now();

        // Seed the sources row first (replaceLibrary), then the good EPG —
        // replaceEpg's timestamp update is a no-op if the sources row is
        // absent, so order matters for a meaningful t0.
        await db.replaceLibrary(
          'fake',
          'Fake',
          const [Category(id: 'c1', title: 'News')],
          const [
            Channel(id: 'a', name: 'A', categoryId: 'c1'),
            Channel(id: 'b', name: 'B', categoryId: 'c1'),
          ],
        );
        await db.replaceEpg('fake', [
          Programme(
            channelId: 'a',
            start: now.subtract(const Duration(minutes: 30)),
            stop: now.add(const Duration(minutes: 30)),
            title: 'Good',
          ),
        ]);
        final t0 = await db.lastEpgSynced('fake');
        expect(t0, isNotNull);

        final source = _FakeSource()..epgThrow = Exception('epg fetch failed');
        final repo = LibraryRepository(source: source, db: db);

        // Forced refresh: the channel-library replace no longer clobbers
        // epg_synced_at, and the EPG fetch itself fails; load()'s outer catch
        // swallows the exception so the channel list still loads.
        await repo.load(forceRefresh: true);
        await repo.pendingEpgRefresh;

        // replaceEpg is never reached on a failed fetch, so the earlier
        // delete-then-insert never ran — the cached programme survives, and
        // the EPG sync timestamp is untouched.
        final result = await db.nowNext('fake', now);
        expect(result.now['a']?.title, 'Good');
        expect(await db.lastEpgSynced('fake'), t0);
        await db.close();
      },
    );

    test('load returns the channel list without waiting for the guide', () async {
      // The whole point of the change: one extra guide used to add its download
      // and parse to the time the user spent looking at a spinner.
      final db = await AppDatabase.openAt(dbPath());
      final now = DateTime.now();
      final source = _FakeSource()
        ..epgGate = Completer<void>()
        ..epgResult = [
          Programme(
            channelId: 'a',
            start: now.subtract(const Duration(minutes: 5)),
            stop: now.add(const Duration(minutes: 55)),
            title: 'Late arrival',
          ),
        ];
      final repo = LibraryRepository(source: source, db: db);

      final snapshot = await repo.load(forceRefresh: true);
      expect(snapshot.channels, hasLength(2));
      await source.epgStarted.future;

      // Still in flight, and nothing about it reached the cache yet.
      expect((await db.nowNext('fake', now)).now, isEmpty);
      expect(repo.pendingEpgRefresh, isNotNull);

      source.epgGate!.complete();
      await repo.pendingEpgRefresh;

      expect((await db.nowNext('fake', now)).now['a']?.title, 'Late arrival');
      await db.close();
    });

    test('announces the guide once it lands, naming the source', () async {
      // The live list is already built by then, so it has to be told rather
      // than wait — otherwise it shows the previous guide until its next
      // one-minute poll.
      final db = await AppDatabase.openAt(dbPath());
      final announced = <String>[];
      final subscription = db.epgChanged.listen(announced.add);
      final repo = LibraryRepository(source: _FakeSource(), db: db);

      await repo.load(forceRefresh: true);
      await repo.pendingEpgRefresh;
      await pumpEventQueue();

      expect(announced, ['fake']);
      await subscription.cancel();
      await db.close();
    });

    test(
      'a fresh guide is not re-fetched, and reports nothing pending',
      () async {
        // `pendingEpgRefresh` is what the status line reads to say "updating
        // guide", so a load with no work to do must leave it null rather than
        // hand back an already-completed future.
        final db = await AppDatabase.openAt(dbPath());
        final source = _FakeSource();
        final repo = LibraryRepository(source: source, db: db);

        await repo.load(forceRefresh: true);
        await repo.pendingEpgRefresh;
        expect(source.epgStarted.isCompleted, isTrue);

        final second = LibraryRepository(source: _FakeSource(), db: db);
        await second.load();
        expect(second.pendingEpgRefresh, isNull);
        await db.close();
      },
    );

    test('a newer load supersedes the guide refresh still running', () async {
      // Two repositories, one database — the shape of a source switch. The
      // outgoing refresh is for a source the user has already left.
      final db = await AppDatabase.openAt(dbPath());
      final outgoing = _FakeSource()..epgGate = Completer<void>();
      final first = LibraryRepository(source: outgoing, db: db);
      await first.load(forceRefresh: true);
      await outgoing.epgStarted.future;

      final incoming = _FakeSource();
      final second = LibraryRepository(source: incoming, db: db);
      final loaded = second.load(forceRefresh: true);

      // The incoming source's channel list does not queue behind the outgoing
      // guide — that deadlock is what made the first attempt at this
      // unshippable.
      expect((await loaded).channels, hasLength(2));

      outgoing.epgGate!.complete();
      await first.pendingEpgRefresh;
      await second.pendingEpgRefresh;
      expect(db.epgIngest.isBusy, isFalse);
      await db.close();
    });

    test(
      'a failed refresh is recorded, and a later good one clears it',
      () async {
        // The verdict the live status line reads to say "guide unavailable".
        final db = await AppDatabase.openAt(dbPath());
        final source = _FakeSource()..epgThrow = StateError('guide refused');
        final repo = LibraryRepository(source: source, db: db);

        await repo.load(forceRefresh: true);
        await repo.pendingEpgRefresh;
        expect(repo.lastEpgRefreshFailed, isTrue);

        source.epgThrow = null;
        await repo.load(forceRefresh: true);
        await repo.pendingEpgRefresh;
        expect(repo.lastEpgRefreshFailed, isFalse);
        await db.close();
      },
    );

    test('a superseded refresh leaves the previous verdict standing', () async {
      // Cancelled is not an outcome. Recording one as a *success* cleared a
      // real failure verdict and took "guide unavailable" off the screen with
      // nothing actually fixed — which is what happened while `_ensureEpg`
      // returned normally on a cancelled token instead of throwing.
      final db = await AppDatabase.openAt(dbPath());
      final source = _FakeSource()..epgThrow = StateError('guide refused');
      final repo = LibraryRepository(source: source, db: db);

      await repo.load(forceRefresh: true);
      await repo.pendingEpgRefresh;
      expect(repo.lastEpgRefreshFailed, isTrue);

      // A second refresh, held inside `epg()` so a newer one can take the
      // coordinator's slot out from under it.
      source
        ..epgThrow = null
        ..epgGate = Completer<void>()
        ..epgReentered = Completer<void>();
      await repo.load(forceRefresh: true);
      await source.epgReentered!.future;

      // Awaiting the *load* is enough to know the slot changed hands: the
      // refresh is scheduled before `load` returns.
      final other = LibraryRepository(source: _FakeSource(), db: db);
      await other.load(forceRefresh: true);

      source.epgGate!.complete();
      await repo.pendingEpgRefresh;
      await other.pendingEpgRefresh;

      expect(repo.lastEpgRefreshFailed, isTrue);
      await db.close();
    });
  });
}

/// Yields [first], then throws — used to exercise `replaceEpg` rolling back a
/// partially-inserted batch when the source iterable fails mid-stream.
Iterable<Programme> _throwingProgrammes(Programme first) sync* {
  yield first;
  throw StateError('epg source failed mid-stream');
}

/// Minimal in-memory [Source] that records how often the heavy fetch runs.
class _FakeSource implements Source {
  int channelCalls = 0;

  @override
  String get id => 'fake';

  @override
  String get name => 'Fake';

  @override
  Future<void> connect() async {}

  @override
  Future<List<Category>> categories() async => const [
    Category(id: 'c1', title: 'News'),
  ];

  @override
  Future<List<Channel>> channels({String? categoryId}) async {
    channelCalls++;
    return const [
      Channel(id: 'a', name: 'A', categoryId: 'c1'),
      Channel(id: 'b', name: 'B', categoryId: 'c1'),
    ];
  }

  @override
  Future<StreamInfo> resolve(Channel channel) async =>
      const StreamInfo(url: 'http://stream');

  @override
  Future<StreamInfo> resolveArchive(
    Channel channel,
    Programme programme,
  ) async => throw UnsupportedError('no catch-up');

  /// Configurable EPG behaviour for tests; defaults preserve prior behaviour
  /// (a no-EPG source returning success-empty).
  List<Programme> epgResult = const [];
  Object? epgThrow;

  /// Held open to keep the guide fetch in flight, so a test can observe what
  /// `load()` does while the refresh has not finished.
  Completer<void>? epgGate;

  /// Completes the first time the guide fetch is entered.
  final Completer<void> epgStarted = Completer<void>();

  /// Completes when the guide fetch is next entered, if armed — re-armable,
  /// so a test can wait for a *second* refresh the way [epgStarted] waits for
  /// the first.
  Completer<void>? epgReentered;

  @override
  Future<List<Programme>> epg(List<Channel> channels) async {
    if (!epgStarted.isCompleted) epgStarted.complete();
    final reentered = epgReentered;
    if (reentered != null && !reentered.isCompleted) reentered.complete();
    if (epgGate != null) await epgGate!.future;
    if (epgThrow != null) throw epgThrow!;
    return epgResult;
  }

  @override
  Future<List<MediaCategory>> mediaCategories(ContentKind kind) async =>
      const [];

  @override
  Future<List<MediaItem>> mediaItems(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int? maxPages,
  }) async => const [];

  @override
  Future<MediaPage> mediaItemsPage(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int page = 1,
  }) async => MediaPage(items: const [], page: page, totalPages: page);

  @override
  Future<List<MediaItem>> searchMedia(
    ContentKind kind,
    String query, {
    String? categoryId,
  }) async => const [];

  @override
  Future<MediaItem> mediaDetails(MediaItem item) async => item;

  @override
  Future<StreamInfo> resolveMedia(MediaItem item) async =>
      throw UnsupportedError('not playable');

  @override
  Future<SubscriptionExpiry> subscriptionExpiry() async =>
      const SubscriptionExpiry.unknown();

  @override
  Future<void> dispose() async {}
}

/// Wraps the FFI factory just enough to capture the options `AppDatabase`
/// passes when it opens the database.
class _RecordingDatabaseFactory implements DatabaseFactory {
  _RecordingDatabaseFactory(this._open);

  final Future<Database> Function(String path, OpenDatabaseOptions? options)
  _open;

  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) =>
      _open(path, options);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'unexpected DatabaseFactory call: ${invocation.memberName}',
  );
}
