// The media tab's "is there another page" decision. It used to be two
// different questions asked in two places: the D-pad path checked both kinds of
// more, while the touch scroll path checked only the provider page. On the
// default (sorted) order the whole catalogue is fetched up front and read back
// a cached window at a time, so `hasMore` is already false and a phone
// dead-ended at the first 240-row window - the "shows 240, the server has
// 2000+" report.
//
// Pure-function tests, so nothing here needs a provider, a database or a
// widget tree.

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/screens/media_paging.dart';

void main() {
  group('mediaSnapshotHasMore', () {
    test('the provider-paged mode asks for its next page', () {
      expect(
        mediaSnapshotHasMore(hasMore: true, hasMoreItems: false),
        isTrue,
      );
    });

    test('a sorted tab with more cached rows asks for the next window', () {
      // The reported dead end: every provider page is already fetched
      // (`hasMore` false), but the SQL read only returned the first window.
      expect(
        mediaSnapshotHasMore(hasMore: false, hasMoreItems: true),
        isTrue,
      );
    });

    test('both signals set is still just more', () {
      expect(
        mediaSnapshotHasMore(hasMore: true, hasMoreItems: true),
        isTrue,
      );
    });

    test('the catalogue is exhausted only when neither is set', () {
      expect(
        mediaSnapshotHasMore(hasMore: false, hasMoreItems: false),
        isFalse,
      );
    });
  });
}
