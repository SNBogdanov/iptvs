import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ru.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ru'),
  ];

  /// Application title (task switcher / window title). Brand name — normally left untranslated.
  ///
  /// In en, this message translates to:
  /// **'IPTV Player'**
  String get appTitle;

  /// Settings screen app-bar title.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// Settings tile title: the app's UI language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguage;

  /// Settings tile description under the Language title.
  ///
  /// In en, this message translates to:
  /// **'Follow the device language, or force English or Russian. Applies to the whole app immediately.'**
  String get settingsLanguageSubtitle;

  /// Language choice meaning 'follow the device language'.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get languageSystem;

  /// Language choice: English. Shown in its own language.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// Language choice: Russian. Shown in its own language.
  ///
  /// In en, this message translates to:
  /// **'Русский'**
  String get languageRussian;

  /// Trailing label of a switch that is on.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get commonOn;

  /// Trailing label of a switch that is off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get commonOff;

  /// Generic dialog primary button.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get commonSave;

  /// Generic dialog cancel button.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get commonCancel;

  /// Settings tile title: show the profile picker on launch.
  ///
  /// In en, this message translates to:
  /// **'Ask for a profile at startup'**
  String get askProfileTitle;

  /// Settings tile description under 'Ask for a profile at startup'.
  ///
  /// In en, this message translates to:
  /// **'Off opens the last used profile straight away. A profile protected by a PIN still asks for it.'**
  String get askProfileSubtitle;

  /// Settings tile title: closing the window hides it to the system tray (Windows).
  ///
  /// In en, this message translates to:
  /// **'Close to tray'**
  String get closeToTrayTitle;

  /// Settings tile description under 'Close to tray'.
  ///
  /// In en, this message translates to:
  /// **'Closing the window hides it to the tray instead of quitting. Quit from the tray icon menu, or the in-app exit.'**
  String get closeToTraySubtitle;

  /// Settings tile title: channel up/down picks a random channel.
  ///
  /// In en, this message translates to:
  /// **'Random zapping'**
  String get randomZappingTitle;

  /// Settings tile description under 'Random zapping'.
  ///
  /// In en, this message translates to:
  /// **'Zapping and the auto-switch timer pick a random channel instead of the next one.'**
  String get randomZappingSubtitle;

  /// Settings tile title: keep the fullscreen window above other windows (Windows).
  ///
  /// In en, this message translates to:
  /// **'Always on top in fullscreen'**
  String get alwaysOnTopTitle;

  /// Settings tile description under 'Always on top in fullscreen'.
  ///
  /// In en, this message translates to:
  /// **'While fullscreen playback is active, the window stays above other windows. The windowed preview stays normal.'**
  String get alwaysOnTopSubtitle;

  /// Settings tile title: restore the window placement on launch (Windows).
  ///
  /// In en, this message translates to:
  /// **'Remember window position and size'**
  String get rememberPlacementTitle;

  /// Settings tile description under 'Remember window position and size'.
  ///
  /// In en, this message translates to:
  /// **'Reopen the window where you left it. If the monitor it was on is gone, Windows decides where it opens instead.'**
  String get rememberPlacementSubtitle;

  /// Settings tile title: poster orientation in the VOD/series grid.
  ///
  /// In en, this message translates to:
  /// **'VOD and series card shape'**
  String get cardShapeTitle;

  /// Settings tile description under 'VOD and series card shape'.
  ///
  /// In en, this message translates to:
  /// **'Portrait shows whole 2:3 posters; landscape crops them to a 16:9 band and fits far more titles on screen. Applies to the poster grid and to the list row artwork a phone shows instead. The Continue watching thumbnails stay landscape either way.'**
  String get cardShapeSubtitle;

  /// Card shape choice: 2:3 poster.
  ///
  /// In en, this message translates to:
  /// **'Portrait'**
  String get cardShapePortrait;

  /// Card shape choice: 16:9 cropped band.
  ///
  /// In en, this message translates to:
  /// **'Landscape'**
  String get cardShapeLandscape;

  /// Settings tile title: selecting a movie starts playback instead of opening the details sheet.
  ///
  /// In en, this message translates to:
  /// **'Play movies immediately'**
  String get movieQuickPlayTitle;

  /// Settings tile description under 'Play movies immediately'.
  ///
  /// In en, this message translates to:
  /// **'Selecting a movie starts playback instead of opening its details sheet with a Play button. A saved resume point is still used. Series keep their details sheet.'**
  String get movieQuickPlaySubtitle;

  /// Settings tile title: auto-advance to the next sibling when a title finishes.
  ///
  /// In en, this message translates to:
  /// **'Auto-play the next video'**
  String get autoPlayNextTitle;

  /// Settings tile description under 'Auto-play the next video'.
  ///
  /// In en, this message translates to:
  /// **'When a film or episode finishes, move on to the next one in the same list automatically. Live channels never finish, so this changes nothing there.'**
  String get autoPlayNextSubtitle;

  /// Settings tile title: policy for the next title when it was already watched.
  ///
  /// In en, this message translates to:
  /// **'Next video already watched'**
  String get nextBehaviorTitle;

  /// Settings tile description under 'Next video already watched'.
  ///
  /// In en, this message translates to:
  /// **'What a title you have seen before does when playback moves on to it: resume a partly-watched one and skip a finished one, or always start it over. Applies to auto-play and to the Next button in the player.'**
  String get nextBehaviorSubtitle;

  /// Next-video policy choice: resume partly-watched, skip finished.
  ///
  /// In en, this message translates to:
  /// **'Continue / skip'**
  String get nextBehaviorContinueSkip;

  /// Next-video policy choice: always play the next title from the beginning.
  ///
  /// In en, this message translates to:
  /// **'Start over'**
  String get nextBehaviorStartOver;

  /// Settings tile title: wall-clock badge in the player.
  ///
  /// In en, this message translates to:
  /// **'Clock in the player'**
  String get playerClockTitle;

  /// Settings tile description under 'Clock in the player'.
  ///
  /// In en, this message translates to:
  /// **'Show the wall clock: in the player\'s top bar while the controls are up, and top-right over the picture once they fade, on every surface.'**
  String get playerClockSubtitle;

  /// Settings tile title: position/duration readout in the player.
  ///
  /// In en, this message translates to:
  /// **'Playback time in the player'**
  String get playbackTimeTitle;

  /// Settings tile description under 'Playback time in the player'.
  ///
  /// In en, this message translates to:
  /// **'Show how far into a film or episode you are: in the control row beside the progress bar, and bottom-right over the picture once the controls fade. Live channels have no progress bar, so this changes nothing there.'**
  String get playbackTimeSubtitle;

  /// Settings tile title: how far a seek moves in VOD.
  ///
  /// In en, this message translates to:
  /// **'VOD seek step'**
  String get seekStepTitle;

  /// Settings tile description under 'VOD seek step'.
  ///
  /// In en, this message translates to:
  /// **'How far Left/Right on the progress bar, and the -/+ buttons beside it, move a film or episode. Live channels have no progress bar, so this changes nothing there.'**
  String get seekStepSubtitle;

  /// Trailing value for the seek step, e.g. '15 s'.
  ///
  /// In en, this message translates to:
  /// **'{seconds} s'**
  String secondsShort(int seconds);

  /// Settings tile title: show the channel or title name in the player.
  ///
  /// In en, this message translates to:
  /// **'Channel name in the player'**
  String get channelNameTitle;

  /// Settings tile description under 'Channel name in the player'.
  ///
  /// In en, this message translates to:
  /// **'Show the channel or title. When on, the name also stays on screen top-left while the controls are hidden, mirroring the clock top-right.'**
  String get channelNameSubtitle;

  /// Settings tile title: HTTP proxy for API/guide requests.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get proxyTitle;

  /// Settings tile description under 'Proxy'.
  ///
  /// In en, this message translates to:
  /// **'System follows this device\'s own proxy (the Wi-Fi network on a phone, Internet options on Windows). Custom uses the server below, Off connects directly. Artwork always tries a direct connection first and only falls back to this proxy. Video streams follow the three switches below, which need this mode to be on.'**
  String get proxySubtitle;

  /// Proxy mode: follow the device proxy.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get proxyModeSystem;

  /// Proxy mode: use the configured host and port.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get proxyModeCustom;

  /// Proxy mode: connect directly.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get proxyModeOff;

  /// Settings tile title and dialog title: proxy host and port.
  ///
  /// In en, this message translates to:
  /// **'Proxy server'**
  String get proxyServerTitle;

  /// Settings tile description under 'Proxy server'.
  ///
  /// In en, this message translates to:
  /// **'Host and port for Custom mode, for example 192.168.1.4 and 8888. Saving an address also switches the mode above to Custom. The bypass list stays whatever the system proxy declares.'**
  String get proxyServerSubtitle;

  /// Proxy dialog text field label: host name or IP.
  ///
  /// In en, this message translates to:
  /// **'Host'**
  String get proxyHostLabel;

  /// Proxy dialog text field label: port.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get proxyPortLabel;

  /// Proxy dialog validation error: host is required when a port was given.
  ///
  /// In en, this message translates to:
  /// **'Enter a host name or IP address.'**
  String get proxyErrorHost;

  /// Proxy dialog validation error: port is out of range.
  ///
  /// In en, this message translates to:
  /// **'The port must be a number from 1 to 65535.'**
  String get proxyErrorPort;

  /// Settings tile title for one stream kind through the proxy.
  ///
  /// In en, this message translates to:
  /// **'Streams through the proxy: {kind}'**
  String streamProxyTitle(String kind);

  /// Settings tile description: live streams through the proxy.
  ///
  /// In en, this message translates to:
  /// **'Fetch the channel stream itself through the proxy above. Off opens channels directly.'**
  String get streamProxyLiveSubtitle;

  /// Settings tile description: movie streams through the proxy.
  ///
  /// In en, this message translates to:
  /// **'Fetch film streams through the proxy above. Off opens them directly.'**
  String get streamProxyMovieSubtitle;

  /// Settings tile description: series streams through the proxy.
  ///
  /// In en, this message translates to:
  /// **'Fetch episode streams through the proxy above. Off opens them directly.'**
  String get streamProxySeriesSubtitle;

  /// Content kind name: live TV channels.
  ///
  /// In en, this message translates to:
  /// **'Live'**
  String get kindLive;

  /// Content kind name: movies.
  ///
  /// In en, this message translates to:
  /// **'Movies'**
  String get kindMovies;

  /// Content kind name: series.
  ///
  /// In en, this message translates to:
  /// **'Series'**
  String get kindSeries;

  /// Settings tile title: which optional player controls are shown.
  ///
  /// In en, this message translates to:
  /// **'Player controls'**
  String get playerControlsTitle;

  /// Settings tile description under 'Player controls'.
  ///
  /// In en, this message translates to:
  /// **'Choose which buttons the player shows over the picture — including the TV guide. Play/pause always stays.'**
  String get playerControlsSubtitle;

  /// Trailing value when every optional player control is shown.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get playerControlsAll;

  /// Trailing value: number of shown controls out of the available ones.
  ///
  /// In en, this message translates to:
  /// **'{shown} of {total}'**
  String playerControlsCount(int shown, int total);

  /// Settings tile title: touch double-tap action in the player (phone/tablet).
  ///
  /// In en, this message translates to:
  /// **'Double tap on the picture'**
  String get doubleTapTitle;

  /// Settings tile description under 'Double tap on the picture'.
  ///
  /// In en, this message translates to:
  /// **'Double tap the left half for back / previous, the right half for forward / next. **Live channels always step** — this choice is for films and episodes: Previous/Next steps to the neighbouring title, Seek moves by the VOD seek step below.'**
  String get doubleTapSubtitle;

  /// Double-tap action: step to previous/next title or channel.
  ///
  /// In en, this message translates to:
  /// **'Previous / Next'**
  String get doubleTapPrevNext;

  /// Double-tap action: seek by the VOD seek step.
  ///
  /// In en, this message translates to:
  /// **'Seek'**
  String get doubleTapSeek;

  /// Settings tile title: vertical swipes on the player change volume/brightness.
  ///
  /// In en, this message translates to:
  /// **'Volume and brightness swipes'**
  String get swipeSidesTitle;

  /// Settings tile description under 'Volume and brightness swipes'.
  ///
  /// In en, this message translates to:
  /// **'A vertical swipe on the picture changes one level per side. Muting is still the button, and the brightness applies to this player only.'**
  String get swipeSidesSubtitle;

  /// Trailing value: volume swipe lives on the left half.
  ///
  /// In en, this message translates to:
  /// **'Volume left'**
  String get swipeVolumeLeft;

  /// Trailing value: brightness swipe lives on the left half.
  ///
  /// In en, this message translates to:
  /// **'Brightness left'**
  String get swipeBrightnessLeft;

  /// Settings tile title: Android battery-optimisation exemption.
  ///
  /// In en, this message translates to:
  /// **'Keep running in the background'**
  String get backgroundTitle;

  /// Settings tile description under 'Keep running in the background'.
  ///
  /// In en, this message translates to:
  /// **'Android may stop a minimized app, and a restarted player loses the controls that come from the app (next/previous, random zapping, the pace menu). Allow iptvs to run without battery restrictions. On Samsung also check Device care → Battery → Background usage limits and Auto-launch.'**
  String get backgroundSubtitle;

  /// Trailing value: the app is exempt from battery optimisation.
  ///
  /// In en, this message translates to:
  /// **'Allowed'**
  String get backgroundAllowed;

  /// Trailing value: the app is not exempt from battery optimisation.
  ///
  /// In en, this message translates to:
  /// **'Not allowed'**
  String get backgroundNotAllowed;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ru'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ru':
      return AppLocalizationsRu();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
