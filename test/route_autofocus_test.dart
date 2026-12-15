// Route-aware autofocus, and the TV report it exists for: at boot the "Update
// available" dialog opened while the live catalogue was still loading, and the
// channel list's `Focus(autofocus: true)` then pulled the D-pad off the dialog
// onto the rows behind it. The list must not take focus while a route is on
// top of its own — and must take it back once that route closes.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/update_service.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/screens/update_flow.dart';
import 'package:iptvs/widgets/route_autofocus.dart';

void main() {
  final release = ReleaseInfo(
    version: '1.5.0',
    tagName: 'v1.5.0',
    name: 'iptvs 1.5.0',
    notes: 'Some release notes.',
    htmlUrl: Uri.parse('https://github.com/SNBogdanov/iptvs/releases'),
  );

  testWidgets('autofocuses when its route is the current one', (tester) async {
    final node = FocusNode(debugLabel: 'list');
    addTearDown(node.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: RouteAutofocus(focusNode: node, child: const SizedBox()),
      ),
    );
    await tester.pumpAndSettle();

    expect(node.hasFocus, isTrue);
  });

  testWidgets(
    'does not steal focus from the update dialog and gets it back after it closes',
    (tester) async {
      final node = FocusNode(debugLabel: 'list');
      addTearDown(node.dispose);
      final showList = ValueNotifier<bool>(false);
      addTearDown(showList.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ElevatedButton(
                      onPressed: () {
                        showUpdateDialog(context, release, '1.4.0');
                      },
                      child: const Text('open'),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: showList,
                      builder: (_, show, _) => show
                          ? RouteAutofocus(
                              focusNode: node,
                              child: const SizedBox(width: 10, height: 10),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Update available'), findsOneWidget);

      // The catalogue arrives after the dialog is already up: this is the
      // moment the list first builds.
      showList.value = true;
      await tester.pumpAndSettle();

      expect(
        node.hasFocus,
        isFalse,
        reason: 'the list must not steal the D-pad from the dialog',
      );
      final primary = FocusManager.instance.primaryFocus;
      expect(
        primary?.context?.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
        reason: 'the dialog keeps its primary action focused',
      );

      // Closing the dialog hands the D-pad back to the list.
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(
        node.hasFocus,
        isTrue,
        reason: 'the list takes focus back once the covering route is gone',
      );
    },
  );
}
