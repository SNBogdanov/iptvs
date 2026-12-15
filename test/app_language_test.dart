// The UI language preference: the enum, the stored key, the notifier
// MaterialApp listens to, and the generated ARB translations.

import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_language.dart';
import 'package:iptvs/data/app_settings_store.dart';
import 'package:iptvs/l10n/app_localizations.dart';
import 'package:iptvs/screens/settings_screen.dart';
import 'package:iptvs/widgets/focusable_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => appLanguage.value = AppLanguage.system);

  group('AppLanguage', () {
    test('system is the default and forces no locale', () {
      expect(AppLanguage.system.locale, isNull);
      expect(AppLanguage.system.storageValue, isNull);
      expect(AppLanguage.english.locale, const Locale('en'));
      expect(AppLanguage.russian.locale, const Locale('ru'));
    });

    test('parse round-trips every forced value and reads unknown as system',
        () {
      for (final value in AppLanguage.values) {
        expect(AppLanguage.parse(value.storageValue), value);
      }
      expect(AppLanguage.parse('de'), AppLanguage.system);
      expect(AppLanguage.parse(''), AppLanguage.system);
      expect(AppLanguage.parse(null), AppLanguage.system);
    });

    test('the tile cycle is system -> english -> russian -> system', () {
      expect(nextAppLanguage(AppLanguage.system), AppLanguage.english);
      expect(nextAppLanguage(AppLanguage.english), AppLanguage.russian);
      expect(nextAppLanguage(AppLanguage.russian), AppLanguage.system);
    });
  });

  group('the stored language', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('absence reads as system and only a forced value is written',
        () async {
      const store = AppSettingsStore();
      expect(AppLanguage.parse(await store.rawAppLanguage()), AppLanguage.system);

      await setAppLanguage(AppLanguage.russian, store: store);
      expect(appLanguage.value, AppLanguage.russian);
      expect(await store.rawAppLanguage(), 'ru');

      await setAppLanguage(AppLanguage.system, store: store);
      expect(appLanguage.value, AppLanguage.system);
      expect(
        await store.rawAppLanguage(),
        isNull,
        reason: 'the default is absence, not a stored "system"',
      );
    });

    test('loadAppLanguage fills the notifier from the store', () async {
      const store = AppSettingsStore();
      await store.setRawAppLanguage('en');
      expect(appLanguage.value, AppLanguage.system);
      await loadAppLanguage(store: store);
      expect(appLanguage.value, AppLanguage.english);
    });
  });

  group('translations', () {
    test('en is the template and ru has its own strings', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final ru = await AppLocalizations.delegate.load(const Locale('ru'));
      expect(en.settingsLanguage, 'Language');
      expect(ru.settingsLanguage, 'Язык');
      expect(ru.languageSystem, 'Система');
      expect(ru.settingsLanguageSubtitle, contains('Русский'));
      expect(
        AppLocalizations.supportedLocales.map((l) => l.languageCode),
        containsAll(<String>['en', 'ru']),
      );
    });
  });

  group('the Settings language tile', () {
    testWidgets('cycles System -> English -> Русский and switches the UI at once',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // The same wiring as `IptvApp`: the app rebuilds in the new locale as
      // soon as `appLanguage` changes.
      await tester.pumpWidget(
        ValueListenableBuilder<AppLanguage>(
          valueListenable: appLanguage,
          builder: (context, language, _) => MaterialApp(
            locale: language.locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: const SettingsScreen(store: AppSettingsStore()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Finder tile(String label) => find.byWidgetPredicate(
        (widget) => widget is FocusableCard && widget.debugLabel == label,
      );

      expect(find.text('Language'), findsWidgets);
      // The proxy tile also reads "System", so the language tile's own value is
      // checked through its Russian label ("Система"), which nothing else uses.
      expect(find.text('Система'), findsNothing);

      await tester.tap(tile('settings.Language'));
      await tester.pumpAndSettle();
      expect(appLanguage.value, AppLanguage.english);
      expect(find.text('English'), findsWidgets);

      await tester.tap(tile('settings.Language'));
      await tester.pumpAndSettle();
      expect(appLanguage.value, AppLanguage.russian);
      // The whole screen is Russian now, without a restart.
      expect(find.text('Язык'), findsWidgets);
      expect(find.text('Система'), findsNothing);

      await tester.tap(tile('settings.Язык'));
      await tester.pumpAndSettle();
      expect(appLanguage.value, AppLanguage.system);
      expect(find.text('Language'), findsWidgets);
      expect(await const AppSettingsStore().rawAppLanguage(), isNull);
    });
  });
}
