// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get appTitle => 'IPTV Player';

  @override
  String get settingsLanguage => 'Язык';

  @override
  String get settingsLanguageSubtitle =>
      'Как в системе — или принудительно English / Русский. Применяется ко всему приложению сразу.';

  @override
  String get languageSystem => 'Система';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageRussian => 'Русский';
}
