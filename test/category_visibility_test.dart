// The category hide/allowlist rule: once the user has hidden categories, a
// category the provider adds later must stay hidden.
//
// Pure tests over SourceConfig and category_visibility.dart: no provider, no
// database, no widget tree.

import 'package:flutter_test/flutter_test.dart';

import 'package:iptvs/data/category_visibility.dart';
import 'package:iptvs/sources/source.dart';
import 'package:iptvs/sources/source_config.dart';

SourceConfig _config() => const SourceConfig(
  id: 's1',
  kind: SourceKind.xtream,
  label: 'Xtream',
  fields: {},
);

void main() {
  group('effectiveHiddenCategoryIds', () {
    test('no allowlist means the explicit hidden set only', () {
      expect(
        effectiveHiddenCategoryIds(
          hidden: {'a'},
          visible: null,
          currentIds: ['a', 'b', 'c'],
        ),
        {'a'},
      );
    });

    test('a current id outside the allowlist is hidden (new category)', () {
      expect(
        effectiveHiddenCategoryIds(
          hidden: {'a'},
          visible: {'b'},
          currentIds: ['a', 'b', 'c'],
        ),
        {'a', 'c'},
      );
    });

    test('an empty allowlist hides everything, including a future id', () {
      expect(
        effectiveHiddenCategoryIds(
          hidden: {'a', 'b'},
          visible: <String>{},
          currentIds: ['a', 'b', 'c'],
        ),
        {'a', 'b', 'c'},
      );
    });
  });

  group('categoryAllowlistFor', () {
    test('records exactly what is visible now', () {
      expect(
        categoryAllowlistFor(hidden: {'a'}, currentIds: ['a', 'b', 'c']),
        {'b', 'c'},
      );
    });
  });

  group('isCategoryHidden', () {
    test('uses the hidden set when there is no allowlist', () {
      expect(
        isCategoryHidden(hidden: {'a'}, visible: null, id: 'b'),
        isFalse,
      );
    });

    test('a new id outside the allowlist is hidden', () {
      expect(
        isCategoryHidden(hidden: {'a'}, visible: {'b'}, id: 'c'),
        isTrue,
      );
    });
  });

  group('SourceConfig visibility', () {
    test('hiding one category stores the allowlist of the rest', () {
      final next = _config().withCategoryVisibility(
        ContentKind.live,
        hidden: {'a'},
        visible: {'b', 'c'},
      );
      expect(next.hiddenCategoryIds(ContentKind.live), {'a'});
      expect(next.visibleCategoryIds(ContentKind.live), {'b', 'c'});
      // A provider category added later is outside the allowlist.
      expect(
        effectiveHiddenCategoryIds(
          hidden: next.hiddenCategoryIds(ContentKind.live),
          visible: next.visibleCategoryIds(ContentKind.live),
          currentIds: ['a', 'b', 'c', 'd'],
        ),
        {'a', 'd'},
      );
    });

    test('an all-hidden kind keeps an empty allowlist', () {
      final next = _config().withCategoryVisibility(
        ContentKind.movie,
        hidden: {'a', 'b'},
        visible: <String>{},
      );
      expect(next.visibleCategoryIds(ContentKind.movie), isEmpty);
      final hidden = effectiveHiddenCategoryIds(
        hidden: next.hiddenCategoryIds(ContentKind.movie),
        visible: next.visibleCategoryIds(ContentKind.movie),
        currentIds: ['a', 'b', 'new'],
      );
      expect(hidden, {'a', 'b', 'new'});
    });

    test('showing everything clears the allowlist', () {
      var next = _config().withCategoryVisibility(
        ContentKind.live,
        hidden: {'a'},
        visible: {'b'},
      );
      next = next.withCategoryVisibility(
        ContentKind.live,
        hidden: <String>{},
        visible: null,
      );
      expect(next.hiddenCategoryIds(ContentKind.live), isEmpty);
      expect(next.visibleCategoryIds(ContentKind.live), isNull);
      expect(
        effectiveHiddenCategoryIds(
          hidden: next.hiddenCategoryIds(ContentKind.live),
          visible: next.visibleCategoryIds(ContentKind.live),
          currentIds: ['a', 'b', 'new'],
        ),
        isEmpty,
      );
    });

    test('the kinds are independent', () {
      final next = _config().withCategoryVisibility(
        ContentKind.live,
        hidden: {'a'},
        visible: {'b'},
      );
      expect(next.visibleCategoryIds(ContentKind.movie), isNull);
    });
  });
}
