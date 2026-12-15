import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/screens/channel_list_chrome.dart';
import 'package:iptvs/sources/source.dart';

// The phone live category sheet: one tap selects (and closes), a long press
// builds a union. The state that has to be right is the checkmark — a category
// that is active in the list must be ticked when the sheet opens, and it is
// stored differently for one category (`selectedCategoryId`) than for several
// (`selectedCategoryIds`).
void main() {
  const categories = [
    Category(id: 'a', title: 'Alpha'),
    Category(id: 'b', title: 'Beta'),
    Category(id: 'c', title: 'Gamma'),
  ];

  Future<void> openSheet(
    WidgetTester tester, {
    String? selectedCategoryId,
    Set<String> selectedCategoryIds = const {},
    void Function(Set<String> ids, {String? exclusive})? onApply,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
localizationsDelegates: AppLocalizations.localizationsDelegates,
supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChannelCategoryMultiPicker(
            categories: categories,
            selectedCategoryId: selectedCategoryId,
            selectedCategoryIds: selectedCategoryIds,
            favoritesCategoryId: 'fav',
            onApply: onApply ?? (_, {exclusive}) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
  }

  testWidgets('the active single category is ticked when the sheet opens', (
    tester,
  ) async {
    await openSheet(tester, selectedCategoryId: 'b');

    expect(find.text('Categories'), findsOneWidget);
    final check = find.byIcon(Icons.check_rounded);
    expect(
      check,
      findsOneWidget,
      reason: 'exactly the active category carries the check',
    );
    // …and it sits on Beta's row, not on All channels. (The summary above the
    // sheet also says "Beta", so the row is named by its own subtree.)
    final row = find.ancestor(of: check, matching: find.byType(InkWell)).first;
    expect(
      find.descendant(of: row, matching: find.text('Beta')),
      findsOneWidget,
    );
  });

  testWidgets('a union ticks every member and nothing else', (tester) async {
    await openSheet(tester, selectedCategoryIds: {'a', 'c'});

    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
  });

  testWidgets('no filter ticks All channels', (tester) async {
    await openSheet(tester);

    final check = find.byIcon(Icons.check_rounded);
    expect(check, findsOneWidget);
    final row = find.ancestor(of: check, matching: find.byType(InkWell)).first;
    expect(
      find.descendant(of: row, matching: find.text('All channels')),
      findsOneWidget,
    );
  });

  testWidgets('a tap applies that category alone and closes', (tester) async {
    Set<String>? applied;
    String? appliedExclusive = 'unset';
    await openSheet(
      tester,
      selectedCategoryId: 'a',
      onApply: (ids, {exclusive}) {
        applied = ids;
        appliedExclusive = exclusive;
      },
    );

    await tester.tap(find.text('Gamma'));
    await tester.pumpAndSettle();

    expect(applied, {'c'});
    expect(appliedExclusive, isNull);
    expect(find.text('Categories'), findsNothing);
  });

  testWidgets('a long press adds to the active category instead of replacing', (
    tester,
  ) async {
    await openSheet(tester, selectedCategoryId: 'a');

    // Alpha is the active single category; holding Gamma makes it a union of
    // both, which the sheet shows with two ticks.
    await tester.longPress(find.text('Gamma'));
    await tester.pumpAndSettle();

    expect(find.text('Categories'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
  });
}
