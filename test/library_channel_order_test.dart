// The live catalogue's listing order.
//
// Two paths feed the channel list: a **cold** load returns what the provider
// just sent, a **cached** one reads `ORDER BY number, name`. A panel that serves
// channels category by category gives every category its own `num`, so the raw
// provider order runs `… 5039, 5040, 5041, 3000, 3001 …` — reported from the
// Note as "with all channels selected the list is not sorted by chno", and it
// looked right again after a restart (the cached path). Both paths must answer
// the same order; [compareChannelsForListing] is that rule, and the repository
// applies it to the fetched list before anything is written or drawn.

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/sources/source.dart';
import 'support/temp_dir.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('compareChannelsForListing', () {
    Channel channel(String name, int? number) =>
        Channel(id: name, name: name, number: number);

    test('orders by channel number, then by name', () {
      final channels = [
        channel('third', 3),
        channel('second', 2),
        channel('first', 1),
        channel('second B', 2),
      ]..sort(compareChannelsForListing);

      expect(
        channels.map((c) => c.name),
        ['first', 'second', 'second B', 'third'],
      );
    });

    test('an unnumbered channel sorts first, as SQLite sorts a NULL', () {
      final channels = [
        channel('numbered', 5),
        channel('unnumbered', null),
        channel('another', 1),
      ]..sort(compareChannelsForListing);

      expect(channels.map((c) => c.name), ['unnumbered', 'another', 'numbered']);
    });

    test('numbers are compared numerically, not as text', () {
      final channels = [
        channel('ten', 10),
        channel('nine', 9),
        channel('hundred', 100),
      ]..sort(compareChannelsForListing);

      expect(channels.map((c) => c.number), [9, 10, 100]);
    });
  });

  group('the repository', () {
    late Directory tempDir;
    late AppDatabase db;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tempDir = Directory.systemTemp.createTempSync('iptvs_channel_order');
      db = await AppDatabase.openAt('${tempDir.path}/iptv.db');
    });

    tearDown(() async {
      await db.close();
      await deleteTestTempDir(tempDir);
    });

    test('a fresh load is ordered by number, exactly like the cached one', () async {
      final repo = LibraryRepository(source: _CategoryOrderSource(), db: db);

      // Cold: the provider's category-grouped order arrives as sent.
      final cold = await repo.load();
      expect(cold.fromCache, isFalse);
      expect(
        cold.channels.map((c) => c.number),
        [1, 2, 3000, 3001, 5039, 5040],
        reason: 'the fetched list must be sorted before it is drawn',
      );

      // Warm: the same list now comes out of the `channels` table, which sorts
      // by number itself — the two paths have to agree.
      final warm = await repo.load();
      expect(warm.fromCache, isTrue);
      expect(
        warm.channels.map((c) => c.number),
        [1, 2, 3000, 3001, 5039, 5040],
      );
    });

    test('a forced reload keeps the order too', () async {
      final repo = LibraryRepository(source: _CategoryOrderSource(), db: db);
      await repo.load();
      final reloaded = await repo.load(forceRefresh: true);

      expect(reloaded.fromCache, isFalse);
      expect(
        reloaded.channels.map((c) => c.number),
        [1, 2, 3000, 3001, 5039, 5040],
      );
    });
  });
}

/// A provider that answers the way an Xtream panel does: channels grouped by
/// category, each category numbering its own channels.
class _CategoryOrderSource extends Source {
  @override
  String get id => 'category-order';

  @override
  String get name => 'Category order';

  @override
  Future<void> connect() async {}

  @override
  Future<List<Category>> categories() async => const [
    Category(id: '2', title: 'Adult'),
    Category(id: '1', title: 'General'),
  ];

  @override
  Future<List<Channel>> channels({String? categoryId}) async => const [
    Channel(id: 'adult-a', name: 'Adult A', categoryId: '2', number: 5039),
    Channel(id: 'adult-b', name: 'Adult B', categoryId: '2', number: 5040),
    Channel(id: 'general-a', name: 'General A', categoryId: '1', number: 3000),
    Channel(id: 'general-b', name: 'General B', categoryId: '1', number: 3001),
    Channel(id: 'news-a', name: 'News A', categoryId: '1', number: 1),
    Channel(id: 'news-b', name: 'News B', categoryId: '1', number: 2),
  ];

  @override
  Future<StreamInfo> resolve(Channel channel) async =>
      const StreamInfo(url: 'http://stream');

  @override
  Future<List<MediaCategory>> mediaCategories(ContentKind kind) async =>
      const [];

  @override
  Future<MediaPage> mediaItemsPage(
    ContentKind kind, {
    String? categoryId,
    MediaItem? parent,
    int page = 1,
  }) async => const MediaPage(items: [], page: 1, totalPages: 1);
}
