import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';

import 'app_settings_store.dart';

/// The app's UI language: follow the device, or force one of the shipped
/// locales.
///
/// A device preference, like the card shape and the player chrome toggles — not
/// per-profile and not per-source. **On a television the device locale is often
/// English** while the viewer wants Russian, which is why forcing a language is
/// a setting and not just "use the system locale".
///
/// [system] is the default, so an untouched install keeps behaving exactly as
/// before localization existed.
enum AppLanguage {
  /// Follow the device language (falls back to English when the device asks
  /// for a locale the app does not ship).
  system(null),

  english('en'),

  russian('ru');

  const AppLanguage(this.languageCode);

  /// The locale this choice forces, or null for [system].
  final String? languageCode;

  /// The locale to pass to `MaterialApp.locale`; null lets Flutter resolve the
  /// device locale against `supportedLocales`.
  Locale? get locale =>
      languageCode == null ? null : Locale(languageCode!);

  /// What gets persisted, or null for the default ([system]).
  ///
  /// Only a non-default value is written, matching every other key in
  /// [AppSettingsStore]: absence reads as [system].
  String? get storageValue => this == AppLanguage.system ? null : languageCode;

  /// Unrecognised input reads as [system] rather than throwing — a value a
  /// newer build wrote must not break the language lookup of an older one.
  static AppLanguage parse(String? raw) {
    for (final value in AppLanguage.values) {
      if (value.languageCode != null && value.languageCode == raw) return value;
    }
    return AppLanguage.system;
  }
}

/// Live mirror of the stored [AppLanguage].
///
/// `MaterialApp` reads it in a `ValueListenableBuilder`, so a change in
/// Settings rebuilds the whole tree in the new language at once — no restart.
/// `loadAppLanguage` fills it once at boot (before the first frame, so the app
/// never starts in the wrong language and then flips).
final ValueNotifier<AppLanguage> appLanguage =
    ValueNotifier<AppLanguage>(AppLanguage.system);

/// Reads the stored preference into [appLanguage]. Called once at boot.
Future<void> loadAppLanguage({AppSettingsStore? store}) async {
  appLanguage.value = AppLanguage.parse(
    await (store ?? const AppSettingsStore()).rawAppLanguage(),
  );
}

/// Sets the language, publishes it and persists it.
///
/// Publishes before awaiting the keychain write, like `setVodCardOrientation`:
/// the write can be slow and the point of the toggle is the visible change.
Future<void> setAppLanguage(AppLanguage value, {AppSettingsStore? store}) async {
  appLanguage.value = value;
  await (store ?? const AppSettingsStore()).setRawAppLanguage(value.storageValue);
}

/// The next choice in the tile's cycle: System → English → Русский → System.
///
/// Three modes, cycled on one tile rather than opening a picker — the same
/// one-less-stop reasoning as the other device-wide tiles; the trailing label
/// prints the current choice.
AppLanguage nextAppLanguage(AppLanguage value) => switch (value) {
      AppLanguage.system => AppLanguage.english,
      AppLanguage.english => AppLanguage.russian,
      AppLanguage.russian => AppLanguage.system,
    };
