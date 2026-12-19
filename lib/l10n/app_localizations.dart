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

  /// Generic dialog primary button: install the downloaded update.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get commonInstall;

  /// Generic dialog button: postpone the action.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get commonLater;

  /// Title of the update prompt.
  ///
  /// In en, this message translates to:
  /// **'Update available — {version}'**
  String updateAvailableTitle(String version);

  /// Body of the update prompt: the running version and the new one.
  ///
  /// In en, this message translates to:
  /// **'You have {current}. Version {version} is available.'**
  String updateAvailableBody(String current, String version);

  /// Update prompt button: never offer this version again.
  ///
  /// In en, this message translates to:
  /// **'Skip this version'**
  String get updateSkipVersion;

  /// Update prompt primary button when an in-app install is possible.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get updateActionUpdate;

  /// Update prompt primary button when only a browser download is possible.
  ///
  /// In en, this message translates to:
  /// **'View release'**
  String get updateActionViewRelease;

  /// Snackbar when the update check request fails.
  ///
  /// In en, this message translates to:
  /// **'Update check failed: {error}'**
  String updateCheckFailed(String error);

  /// Snackbar after a manual update check that finds nothing newer.
  ///
  /// In en, this message translates to:
  /// **'You\'re on the latest version'**
  String get updateLatestVersion;

  /// Snackbar when the published-release check request fails.
  ///
  /// In en, this message translates to:
  /// **'Release check failed: {error}'**
  String releaseCheckFailed(String error);

  /// Snackbar when no release exists on GitHub.
  ///
  /// In en, this message translates to:
  /// **'No published release was found'**
  String get releaseNotFound;

  /// Snackbar when the published release is older than the running developer build.
  ///
  /// In en, this message translates to:
  /// **'The latest release ({version}) is older than this build ({current}) — nothing to install.'**
  String releaseOlderThanBuild(String version, String current);

  /// Title of the developer-build confirmation dialog.
  ///
  /// In en, this message translates to:
  /// **'Install release {version}?'**
  String installReleaseTitle(String version);

  /// Developer-build confirmation body (first paragraph).
  ///
  /// In en, this message translates to:
  /// **'This is a developer build ({current}).\n\nIPTVS Player {releaseVersion} is the published release. It is downloaded from GitHub and checked against its published size and SHA-256 before installation.'**
  String devReleaseBody(String current, String releaseVersion);

  /// Developer-build confirmation: the release replaces the running .direct build in place.
  ///
  /// In en, this message translates to:
  /// **'\n\nOn Android this release carries the same application id ({package}), so it installs over this build in place: one icon, and the app keeps its data. If Android refuses it because the two builds were signed with different keys, uninstall this build first.'**
  String devReleaseAndroidSameId(String package);

  /// Developer-build confirmation: the release installs as a separate app beside the running .dev build.
  ///
  /// In en, this message translates to:
  /// **'\n\nOn Android the release installs as a separate app ({releasePackage}) beside this build ({buildPackage}); uninstall this build afterwards if you no longer need it.'**
  String devReleaseAndroidSeparate(String releasePackage, String buildPackage);

  /// Title of the cached-update resume prompt.
  ///
  /// In en, this message translates to:
  /// **'Update ready to install — {version}'**
  String pendingUpdateTitle(String version);

  /// Body of the cached-update resume prompt.
  ///
  /// In en, this message translates to:
  /// **'The verified update is already downloaded. Continue installation without downloading it again?'**
  String get pendingUpdateBody;

  /// Snackbar when the cached APK fails verification.
  ///
  /// In en, this message translates to:
  /// **'The cached update expired and must be downloaded again'**
  String get cachedUpdateExpired;

  /// Snackbar: Android needs the install-unknown-apps permission to continue.
  ///
  /// In en, this message translates to:
  /// **'Update ready — allow app installs to continue'**
  String get updateAllowInstalls;

  /// Snackbar: the download finished and the install waits for permission.
  ///
  /// In en, this message translates to:
  /// **'Update downloaded — installation can be resumed'**
  String get updateDownloadedResume;

  /// Snackbar: the Windows elevation prompt was declined or never appeared.
  ///
  /// In en, this message translates to:
  /// **'The update needs administrator approval — nothing was installed'**
  String get updateNeedsElevation;

  /// Snackbar: the installer is running and the app is about to exit.
  ///
  /// In en, this message translates to:
  /// **'Updating — the app will restart…'**
  String get updateRestarting;

  /// Snackbar when the download or install throws.
  ///
  /// In en, this message translates to:
  /// **'Update failed: {error}'**
  String updateFailed(String error);

  /// Title of the Android install-permission prompt.
  ///
  /// In en, this message translates to:
  /// **'Allow app installs'**
  String get allowAppInstallsTitle;

  /// Body of the Android install-permission prompt.
  ///
  /// In en, this message translates to:
  /// **'To update from within the app, allow iptvs to install apps in the next screen, then tap Update again. You can also download it from the releases page instead.'**
  String get allowAppInstallsBody;

  /// Install-permission prompt button: open the release page instead.
  ///
  /// In en, this message translates to:
  /// **'Open in browser'**
  String get openInBrowser;

  /// Install-permission prompt primary button: open the OS settings page.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get openSettings;

  /// Title of the download progress dialog.
  ///
  /// In en, this message translates to:
  /// **'Downloading update'**
  String get downloadingUpdate;

  /// Help & about screen app-bar title.
  ///
  /// In en, this message translates to:
  /// **'Help & about'**
  String get helpTitle;

  /// Snackbar when launching the browser for a link fails.
  ///
  /// In en, this message translates to:
  /// **'Could not open the web page.'**
  String get helpOpenFailed;

  /// First paragraph of the Help & about screen.
  ///
  /// In en, this message translates to:
  /// **'IPTVS Player is a free, open-source player for the IPTV sources you already have access to. It ships no channels — bring your own Stalker portal, Xtream account, or M3U playlist, or try the built-in Demo (no account needed). Cloud sync is optional.'**
  String get helpAboutBody;

  /// Second paragraph of the Help & about screen.
  ///
  /// In en, this message translates to:
  /// **'This build is a fork of the original IPTVS Player, maintained at github.com/SNBogdanov/iptvs. The original project lives at github.com/GCHOfficial/iptvs. Please report problems with this build in the fork, not upstream.'**
  String get helpForkBody;

  /// Section heading above the in-app update cards.
  ///
  /// In en, this message translates to:
  /// **'Updates'**
  String get helpUpdatesHeading;

  /// Link card title: support / contacts page.
  ///
  /// In en, this message translates to:
  /// **'Support'**
  String get helpSupportTitle;

  /// Link card subtitle under 'Support'.
  ///
  /// In en, this message translates to:
  /// **'Troubleshooting and contact information'**
  String get helpSupportSubtitle;

  /// Link card title: guides and documentation site.
  ///
  /// In en, this message translates to:
  /// **'Knowledge base'**
  String get helpKnowledgeBaseTitle;

  /// Link card subtitle under 'Knowledge base'.
  ///
  /// In en, this message translates to:
  /// **'Guides for setup, pairing, and the TV remote'**
  String get helpKnowledgeBaseSubtitle;

  /// Link card title: this fork's repository.
  ///
  /// In en, this message translates to:
  /// **'This fork on GitHub'**
  String get helpForkLinkTitle;

  /// Link card subtitle under 'This fork on GitHub'.
  ///
  /// In en, this message translates to:
  /// **'Source code and issue tracker for this build'**
  String get helpForkLinkSubtitle;

  /// Link card title: the original upstream project.
  ///
  /// In en, this message translates to:
  /// **'Original project'**
  String get helpOriginalTitle;

  /// Link card subtitle under 'Original project'.
  ///
  /// In en, this message translates to:
  /// **'Upstream IPTVS Player, which this fork is based on'**
  String get helpOriginalSubtitle;

  /// Link card title: privacy policy page.
  ///
  /// In en, this message translates to:
  /// **'Privacy policy'**
  String get helpPrivacyTitle;

  /// Link card subtitle under 'Privacy policy'.
  ///
  /// In en, this message translates to:
  /// **'What the app stores and sends'**
  String get helpPrivacySubtitle;

  /// Link card title: delete the optional cloud account.
  ///
  /// In en, this message translates to:
  /// **'Delete cloud account'**
  String get helpDeleteCloudTitle;

  /// Link card subtitle under 'Delete cloud account'.
  ///
  /// In en, this message translates to:
  /// **'Permanently remove an optional panel account and its cloud data'**
  String get helpDeleteCloudSubtitle;

  /// Accessibility label of a Help & about link card.
  ///
  /// In en, this message translates to:
  /// **'{title}. {subtitle}. Opens in your browser.'**
  String helpLinkSemantics(String title, String subtitle);

  /// Help & about tile and dialog title: Stable vs Beta update track.
  ///
  /// In en, this message translates to:
  /// **'GitHub update track'**
  String get updateTrackTitle;

  /// Update-track dialog description.
  ///
  /// In en, this message translates to:
  /// **'Stable receives normal releases. Beta also receives signed GitHub prereleases intended for testing. Switching back to Stable never downgrades the app; it waits for a newer stable release.'**
  String get updateTrackBody;

  /// Update track name: stable releases.
  ///
  /// In en, this message translates to:
  /// **'Stable'**
  String get updateTrackStable;

  /// Update track name: prereleases.
  ///
  /// In en, this message translates to:
  /// **'Beta'**
  String get updateTrackBeta;

  /// Help & about tile title: manual update check.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get helpCheckUpdates;

  /// Update tile subtitle while the running version is being read.
  ///
  /// In en, this message translates to:
  /// **'Current version'**
  String get helpCurrentVersion;

  /// Update tile subtitle: the running app version.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String helpVersion(String version);

  /// Help & about tile title on a developer build: install the published release.
  ///
  /// In en, this message translates to:
  /// **'Return to release'**
  String get helpReturnToRelease;

  /// Subtitle under 'Return to release'.
  ///
  /// In en, this message translates to:
  /// **'Developer build — install the published release'**
  String get helpReturnToReleaseSubtitle;

  /// Hint under the profile grid when the device navigates with a D-pad (TV).
  ///
  /// In en, this message translates to:
  /// **'Use D-pad to choose a profile'**
  String get profileHintDpad;

  /// Hint under the profile grid on touch/pointer navigation.
  ///
  /// In en, this message translates to:
  /// **'Choose a profile to continue'**
  String get profileHintChoose;

  /// Title of the profile picker screen.
  ///
  /// In en, this message translates to:
  /// **'Who\'s watching?'**
  String get profileWhoWatching;

  /// Subtitle under 'Who's watching?'.
  ///
  /// In en, this message translates to:
  /// **'Select a profile to continue'**
  String get profileSelectContinue;

  /// Label under the '+' circle that creates a profile.
  ///
  /// In en, this message translates to:
  /// **'Add profile'**
  String get profileAdd;

  /// Title of the create-profile dialog.
  ///
  /// In en, this message translates to:
  /// **'New profile'**
  String get profileNewTitle;

  /// Create-profile dialog text field label.
  ///
  /// In en, this message translates to:
  /// **'Profile name'**
  String get profileNameLabel;

  /// Create-profile dialog text field hint.
  ///
  /// In en, this message translates to:
  /// **'e.g. Living room'**
  String get profileNameHint;

  /// Create-profile dialog primary button.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get profileCreate;

  /// Fallback name of an unnamed cloud profile.
  ///
  /// In en, this message translates to:
  /// **'Cloud profile'**
  String get profileCloudDefaultName;

  /// Fallback name of an unnamed profile in dialogs.
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get profileDefaultName;

  /// Profile picker link when a cloud server is configured but not paired.
  ///
  /// In en, this message translates to:
  /// **'Link to cloud account'**
  String get profileLinkCloud;

  /// Profile picker link when no cloud server is configured.
  ///
  /// In en, this message translates to:
  /// **'Connect cloud sync'**
  String get profileConnectCloud;

  /// Profile picker button: enter manage mode.
  ///
  /// In en, this message translates to:
  /// **'Manage profiles'**
  String get profileManage;

  /// Profile picker button: leave manage mode.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get profileDone;

  /// Profile picker button: continue without choosing a profile.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get profileSkip;

  /// Manage-profile menu item for a PIN-protected profile.
  ///
  /// In en, this message translates to:
  /// **'Change PIN'**
  String get profileChangePin;

  /// Manage-profile menu item for an open profile.
  ///
  /// In en, this message translates to:
  /// **'Set a PIN'**
  String get profileSetPin;

  /// Manage-profile menu item: clear the PIN.
  ///
  /// In en, this message translates to:
  /// **'Remove PIN'**
  String get profileRemovePin;

  /// Manage-profile menu item: delete a local profile.
  ///
  /// In en, this message translates to:
  /// **'Delete profile'**
  String get profileDelete;

  /// Confirmation dialog title before deleting a profile.
  ///
  /// In en, this message translates to:
  /// **'Delete profile?'**
  String get profileDeleteTitle;

  /// Confirmation dialog body before deleting a profile.
  ///
  /// In en, this message translates to:
  /// **'Delete “{name}”? This cannot be undone.'**
  String profileDeleteBody(String name);

  /// Destructive confirmation button.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get profileDeleteConfirm;

  /// Confirmation title when switching to another profile with a different snapshot.
  ///
  /// In en, this message translates to:
  /// **'Switch to {name}?'**
  String profileSwitchTitle(String name);

  /// Switch-profile confirmation body: how the source/metadata state changes.
  ///
  /// In en, this message translates to:
  /// **'{added, plural, =1{1 source} other{{added} sources}} will be added, {removed} removed, and {kept} kept.\nActive source: {activeSource}.\nMetadata settings: {metadataState}.\nCloud-managed sources: {managed}.'**
  String profileSwitchSummary(
    int added,
    int removed,
    int kept,
    String activeSource,
    String metadataState,
    int managed,
  );

  /// Extra line of the switch-profile body for a cloud profile.
  ///
  /// In en, this message translates to:
  /// **'\nThe latest panel state will then be pulled.'**
  String get profileSwitchCloudPull;

  /// Shown as the active source name when there is none.
  ///
  /// In en, this message translates to:
  /// **'none'**
  String get profileSwitchActiveNone;

  /// Metadata state in the switch-profile body: taken from the target profile.
  ///
  /// In en, this message translates to:
  /// **'replaced'**
  String get profileSwitchMetadataReplaced;

  /// Metadata state in the switch-profile body: stays as it is.
  ///
  /// In en, this message translates to:
  /// **'unchanged'**
  String get profileSwitchMetadataUnchanged;

  /// Switch-profile confirmation primary button.
  ///
  /// In en, this message translates to:
  /// **'Switch profile'**
  String get profileSwitchButton;

  /// Profile avatar menu item: go back to the profile picker.
  ///
  /// In en, this message translates to:
  /// **'Change profile'**
  String get profileMenuChange;

  /// Profile avatar menu item: open the cloud/pairing screen.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync'**
  String get profileMenuCloudSync;

  /// Profile PIN dialog title: choosing a new PIN.
  ///
  /// In en, this message translates to:
  /// **'Set a PIN'**
  String get pinTitleSet;

  /// Profile PIN dialog title: re-entering the new PIN.
  ///
  /// In en, this message translates to:
  /// **'Confirm the PIN'**
  String get pinTitleConfirm;

  /// Profile PIN dialog error after a wrong PIN.
  ///
  /// In en, this message translates to:
  /// **'Wrong PIN. Try again.'**
  String get pinWrong;

  /// Profile PIN dialog error when the two new PIN entries differ.
  ///
  /// In en, this message translates to:
  /// **'Those did not match. Start again.'**
  String get pinMismatch;

  /// Profile PIN dialog message when the stored verifier cannot be parsed.
  ///
  /// In en, this message translates to:
  /// **'This profile’s PIN was set by a newer version of the app. Update to open it.'**
  String get pinUnreadable;

  /// Profile PIN dialog message during the lockout cooldown.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Try again in {seconds} s.'**
  String pinCooling(int seconds);

  /// Profile PIN dialog message when unlocking a profile.
  ///
  /// In en, this message translates to:
  /// **'Enter the PIN for this profile.'**
  String get pinEnterPrompt;

  /// Profile PIN dialog message when setting a new PIN.
  ///
  /// In en, this message translates to:
  /// **'Choose a {digits}-digit PIN for “{name}”.'**
  String pinChoosePrompt(int digits, String name);

  /// Profile PIN dialog message when re-entering the new PIN.
  ///
  /// In en, this message translates to:
  /// **'Enter it once more to confirm.'**
  String get pinConfirmPrompt;

  /// Profile PIN dialog hint on desktop where no on-screen keypad is drawn.
  ///
  /// In en, this message translates to:
  /// **'Type the digits on your keyboard.'**
  String get pinTypeKeyboard;

  /// Accessibility label of the PIN dots.
  ///
  /// In en, this message translates to:
  /// **'{filled} of {total} digits entered'**
  String pinDigitsEntered(int filled, int total);

  /// Accessibility label of the backspace key on the PIN keypad.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get pinBackspace;

  /// Generic destructive button.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get commonDelete;

  /// Sources screen app-bar title.
  ///
  /// In en, this message translates to:
  /// **'Sources'**
  String get sourcesTitle;

  /// Sources app-bar action: open the profile picker.
  ///
  /// In en, this message translates to:
  /// **'Profiles'**
  String get sourcesProfiles;

  /// Sources app-bar action and screen title: metadata settings.
  ///
  /// In en, this message translates to:
  /// **'Metadata'**
  String get sourcesMetadata;

  /// Tooltip on the Metadata action.
  ///
  /// In en, this message translates to:
  /// **'Posters, ratings and descriptions'**
  String get sourcesMetadataTooltip;

  /// Sources app-bar action: open Help & about.
  ///
  /// In en, this message translates to:
  /// **'Privacy & support'**
  String get sourcesPrivacySupport;

  /// Button / add-source form title.
  ///
  /// In en, this message translates to:
  /// **'Add source'**
  String get sourcesAdd;

  /// Edit-source form title.
  ///
  /// In en, this message translates to:
  /// **'Edit source'**
  String get sourcesEditTitle;

  /// Empty state on the Sources screen.
  ///
  /// In en, this message translates to:
  /// **'No sources yet — add one'**
  String get sourcesEmpty;

  /// Confirmation title before deleting a source.
  ///
  /// In en, this message translates to:
  /// **'Delete source?'**
  String get sourcesDeleteTitle;

  /// Confirmation body before deleting a source.
  ///
  /// In en, this message translates to:
  /// **'Remove \"{label}\"?'**
  String sourcesDeleteBody(String label);

  /// Snackbar when activating a source whose credentials are locked or missing.
  ///
  /// In en, this message translates to:
  /// **'This source is missing its credentials. Unlock this profile in the panel (or edit the source) before activating it.'**
  String get sourcesMissingCredentials;

  /// Source card action tooltip: move up.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get sourcesMoveUp;

  /// Source card action tooltip: move down.
  ///
  /// In en, this message translates to:
  /// **'Move down'**
  String get sourcesMoveDown;

  /// Source card action tooltip: edit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get sourcesEdit;

  /// Pill marking the active source.
  ///
  /// In en, this message translates to:
  /// **'ACTIVE'**
  String get sourcesActive;

  /// Badge on a source whose credentials are locked or missing.
  ///
  /// In en, this message translates to:
  /// **'Needs attention — credentials locked. Unlock in the panel.'**
  String get sourcesNeedsAttention;

  /// Subtitle of the built-in demo source.
  ///
  /// In en, this message translates to:
  /// **'Demo streams'**
  String get sourcesDemoStreams;

  /// Capability summary: catch-up supported, with the provider mode.
  ///
  /// In en, this message translates to:
  /// **'Catch-up {mode}'**
  String sourcesCatchupSupported(String mode);

  /// Capability summary: catch-up not available.
  ///
  /// In en, this message translates to:
  /// **'Catch-up unavailable'**
  String get sourcesCatchupUnavailable;

  /// Capability summary: catch-up depends on the playlist.
  ///
  /// In en, this message translates to:
  /// **'Catch-up playlist-dependent'**
  String get sourcesCatchupPlaylist;

  /// Capability summary: EPG supported.
  ///
  /// In en, this message translates to:
  /// **'EPG supported'**
  String get sourcesEpgSupported;

  /// Capability summary: EPG not available.
  ///
  /// In en, this message translates to:
  /// **'EPG unavailable'**
  String get sourcesEpgUnavailable;

  /// Capability summary: EPG depends on the playlist.
  ///
  /// In en, this message translates to:
  /// **'EPG playlist-dependent'**
  String get sourcesEpgPlaylist;

  /// Capability summary: resolution is decided by the provider.
  ///
  /// In en, this message translates to:
  /// **'Resolution provider-defined'**
  String get sourcesResolutionProvider;

  /// Capability summary: resolution is decided by the playlist.
  ///
  /// In en, this message translates to:
  /// **'Resolution playlist-defined'**
  String get sourcesResolutionPlaylist;

  /// Capability summary: fixed resolution.
  ///
  /// In en, this message translates to:
  /// **'Resolution fixed'**
  String get sourcesResolutionFixed;

  /// Capability summary: unknown resolution.
  ///
  /// In en, this message translates to:
  /// **'Resolution unknown'**
  String get sourcesResolutionUnknown;

  /// Expiry chip: the provider query failed.
  ///
  /// In en, this message translates to:
  /// **'Expiry unavailable'**
  String get sourcesExpiryUnavailable;

  /// Expiry chip: the provider did not give a date.
  ///
  /// In en, this message translates to:
  /// **'Expiry unknown'**
  String get sourcesExpiryUnknown;

  /// Expiry chip: subscription has no end date.
  ///
  /// In en, this message translates to:
  /// **'Unlimited'**
  String get sourcesUnlimited;

  /// Expiry chip for a past date.
  ///
  /// In en, this message translates to:
  /// **'Expired {date}'**
  String sourcesExpiredOn(String date);

  /// Expiry chip for a future date.
  ///
  /// In en, this message translates to:
  /// **'Expires {date}'**
  String sourcesExpiresOn(String date);

  /// Add/edit source form: provider type dropdown label.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get sourcesTypeLabel;

  /// Add/edit source form: display name field label.
  ///
  /// In en, this message translates to:
  /// **'Label (optional)'**
  String get sourcesLabelOptional;

  /// Add/edit source form: display name hint.
  ///
  /// In en, this message translates to:
  /// **'e.g. Living room IPTV'**
  String get sourcesLabelHint;

  /// Stalker source field label: portal URL.
  ///
  /// In en, this message translates to:
  /// **'Portal URL'**
  String get sourceFieldPortal;

  /// Stalker source field label: MAC address.
  ///
  /// In en, this message translates to:
  /// **'MAC address'**
  String get sourceFieldMac;

  /// Xtream source field label: host.
  ///
  /// In en, this message translates to:
  /// **'Host'**
  String get sourceFieldHost;

  /// Xtream source field label: username.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get sourceFieldUsername;

  /// Xtream source field label: password.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get sourceFieldPassword;

  /// M3U source field label: playlist URL.
  ///
  /// In en, this message translates to:
  /// **'Playlist URL'**
  String get sourceFieldPlaylist;

  /// M3U source field label: EPG URL.
  ///
  /// In en, this message translates to:
  /// **'EPG / XMLTV URL (optional)'**
  String get sourceFieldEpg;

  /// M3U source field label: user agent.
  ///
  /// In en, this message translates to:
  /// **'User-Agent (optional)'**
  String get sourceFieldUserAgent;

  /// Form validation error for a missing required source field.
  ///
  /// In en, this message translates to:
  /// **'{label} is required'**
  String sourceFieldRequired(String label);

  /// Form validation error for a malformed URL field.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid URL starting with http:// or https://'**
  String get sourceFieldInvalidUrl;

  /// Save button label while saving.
  ///
  /// In en, this message translates to:
  /// **'Saving'**
  String get sourcesSaving;

  /// Add/edit source form primary button.
  ///
  /// In en, this message translates to:
  /// **'Save source'**
  String get sourcesSave;

  /// Metadata settings screen app-bar title.
  ///
  /// In en, this message translates to:
  /// **'Metadata'**
  String get metadataTitle;

  /// Metadata settings: provider section heading.
  ///
  /// In en, this message translates to:
  /// **'Metadata provider'**
  String get metadataProviderTitle;

  /// Metadata settings: provider section description.
  ///
  /// In en, this message translates to:
  /// **'Pick the preferred poster/details provider. The other configured visual provider is used as fallback; MDBList adds ratings when possible.'**
  String get metadataProviderBody;

  /// Metadata settings: TMDB credential field label.
  ///
  /// In en, this message translates to:
  /// **'TMDB API credential'**
  String get metadataTmdbLabel;

  /// Metadata settings: TMDB credential field hint.
  ///
  /// In en, this message translates to:
  /// **'Paste a v3 API key or v4 Read Access Token'**
  String get metadataTmdbHint;

  /// Metadata settings: TVDB key field label.
  ///
  /// In en, this message translates to:
  /// **'TVDB API key'**
  String get metadataTvdbLabel;

  /// Metadata settings: TVDB key field hint.
  ///
  /// In en, this message translates to:
  /// **'Used as preferred or fallback visual provider'**
  String get metadataTvdbHint;

  /// Metadata settings: TVDB PIN field label.
  ///
  /// In en, this message translates to:
  /// **'TVDB PIN'**
  String get metadataTvdbPinLabel;

  /// Metadata settings: TVDB PIN field hint.
  ///
  /// In en, this message translates to:
  /// **'Optional user-supported key PIN'**
  String get metadataTvdbPinHint;

  /// Metadata settings: MDBList key field label.
  ///
  /// In en, this message translates to:
  /// **'MDBList API key'**
  String get metadataMdbListLabel;

  /// Metadata settings: MDBList key field hint.
  ///
  /// In en, this message translates to:
  /// **'Optional ratings enrichment'**
  String get metadataMdbListHint;

  /// Metadata settings: note under the key fields.
  ///
  /// In en, this message translates to:
  /// **'Changes apply after returning to the library.'**
  String get metadataChangesApply;

  /// Metadata settings: background enrichment switch.
  ///
  /// In en, this message translates to:
  /// **'Auto-enrich loaded lists'**
  String get metadataAutoEnrichTitle;

  /// Metadata settings: background enrichment switch description.
  ///
  /// In en, this message translates to:
  /// **'Fetch metadata in the background after movies or series load.'**
  String get metadataAutoEnrichSubtitle;

  /// Metadata settings: button to clear the metadata cache.
  ///
  /// In en, this message translates to:
  /// **'Clear metadata cache'**
  String get metadataClearCache;

  /// Metadata settings: button to reset enriched display fields.
  ///
  /// In en, this message translates to:
  /// **'Reset enriched display'**
  String get metadataResetDisplay;

  /// Confirmation title for clearing the metadata cache.
  ///
  /// In en, this message translates to:
  /// **'Clear metadata cache?'**
  String get metadataClearTitle;

  /// Confirmation body for clearing the metadata cache.
  ///
  /// In en, this message translates to:
  /// **'This removes cached external metadata. Refresh the source afterward if you want provider titles/posters restored before re-enrichment.'**
  String get metadataClearBody;

  /// Confirm button for clearing the metadata cache.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get metadataClearConfirm;

  /// Snackbar after clearing the metadata cache.
  ///
  /// In en, this message translates to:
  /// **'Metadata cache cleared'**
  String get metadataClearedSnack;

  /// Snackbar after saving metadata settings.
  ///
  /// In en, this message translates to:
  /// **'Metadata settings saved'**
  String get metadataSavedSnack;

  /// Confirmation title for resetting enriched display data.
  ///
  /// In en, this message translates to:
  /// **'Reset enriched display?'**
  String get metadataResetTitle;

  /// Confirmation body for resetting enriched display data.
  ///
  /// In en, this message translates to:
  /// **'This clears external metadata and restores cached movie/series display fields from source-provided data where possible.'**
  String get metadataResetBody;

  /// Confirm button for resetting enriched display data.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get metadataResetConfirm;

  /// Snackbar after resetting enriched display data.
  ///
  /// In en, this message translates to:
  /// **'Metadata display reset'**
  String get metadataResetSnack;

  /// Metadata settings save button.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get metadataSave;

  /// App-bar title of the per-source settings screen.
  ///
  /// In en, this message translates to:
  /// **'{name} · settings'**
  String sourceSettingsTitle(String name);

  /// Snackbar when turning off the last visible section.
  ///
  /// In en, this message translates to:
  /// **'At least one section has to stay visible'**
  String get sourceSettingsAtLeastOneSection;

  /// Snackbar after saving EPG guides.
  ///
  /// In en, this message translates to:
  /// **'EPG guides saved — applied on next reload'**
  String get sourceSettingsEpgSaved;

  /// Snackbar after saving catch-up overrides.
  ///
  /// In en, this message translates to:
  /// **'Catch-up overrides saved'**
  String get sourceSettingsCatchupSaved;

  /// Snackbar when the M3U→Xtream probe fails.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t reach an Xtream panel at that address — the source is unchanged.'**
  String get sourceSettingsUpgradeFailed;

  /// Snackbar after a successful M3U→Xtream upgrade.
  ///
  /// In en, this message translates to:
  /// **'Upgraded to Xtream. Movies and Series are now available — push to the cloud panel to keep it across your devices.'**
  String get sourceSettingsUpgradeDone;

  /// Source settings: intro above the category visibility list.
  ///
  /// In en, this message translates to:
  /// **'Turn categories off to hide them — and everything in them — from browsing for this source.'**
  String get sourceSettingsCategoriesHint;

  /// Source settings: category search field hint.
  ///
  /// In en, this message translates to:
  /// **'Search categories'**
  String get sourceSettingsSearchCategories;

  /// Bulk action: show every category/section.
  ///
  /// In en, this message translates to:
  /// **'Show all'**
  String get sourceSettingsShowAll;

  /// Bulk action: hide every category/section.
  ///
  /// In en, this message translates to:
  /// **'Hide all'**
  String get sourceSettingsHideAll;

  /// Source settings: sections heading.
  ///
  /// In en, this message translates to:
  /// **'Sections'**
  String get sourceSettingsSectionsHeading;

  /// Source settings: sections description.
  ///
  /// In en, this message translates to:
  /// **'Which sections this source offers. A hidden section is skipped entirely — its tab, its catalogue and, for Live, its preview pane. At least one has to stay.'**
  String get sourceSettingsSectionsHint;

  /// Section toggle tile label: live TV.
  ///
  /// In en, this message translates to:
  /// **'Live section'**
  String get sourceSettingsLiveSection;

  /// Section toggle tile label: movies.
  ///
  /// In en, this message translates to:
  /// **'Movies section'**
  String get sourceSettingsMoviesSection;

  /// Section toggle tile label: series.
  ///
  /// In en, this message translates to:
  /// **'Series section'**
  String get sourceSettingsSeriesSection;

  /// Section toggle hint: live TV.
  ///
  /// In en, this message translates to:
  /// **'Live channels, their categories and the preview pane.'**
  String get sourceSettingsLiveSectionHint;

  /// Section toggle hint: movies.
  ///
  /// In en, this message translates to:
  /// **'The Movies tab and its catalogue.'**
  String get sourceSettingsMoviesSectionHint;

  /// Section toggle hint: series.
  ///
  /// In en, this message translates to:
  /// **'The Series tab and its catalogue.'**
  String get sourceSettingsSeriesSectionHint;

  /// Title of a two-state setting tile: label and On/Off (or a value).
  ///
  /// In en, this message translates to:
  /// **'{label}: {state}'**
  String sourceSettingsTileTitle(String label, String state);

  /// Accessibility label of a two-state setting tile that toggles on activation.
  ///
  /// In en, this message translates to:
  /// **'{label}: {state}. {hint} Activate to turn it {next}.'**
  String sourceSettingsToggleSemantics(
    String label,
    String state,
    String hint,
    String next,
  );

  /// Lower-case on state for accessibility labels.
  ///
  /// In en, this message translates to:
  /// **'on'**
  String get stateLowerOn;

  /// Lower-case off state for accessibility labels.
  ///
  /// In en, this message translates to:
  /// **'off'**
  String get stateLowerOff;

  /// Settings tile: resume the last channel on start.
  ///
  /// In en, this message translates to:
  /// **'Resume last channel'**
  String get sourceSettingsResumeTitle;

  /// Settings tile description: resume last channel on start.
  ///
  /// In en, this message translates to:
  /// **'When this app starts, put the cursor back on the channel this device was last watching and show its preview. Off starts the channel list as usual.'**
  String get sourceSettingsResumeHint;

  /// Source settings: section heading above the on-start setting.
  ///
  /// In en, this message translates to:
  /// **'On start'**
  String get sourceSettingsOnStartHeading;

  /// Settings tile: how long each channel stays on screen when auto-switching.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch dwell'**
  String get sourceSettingsDwellTitle;

  /// Settings tile description: auto-switch dwell.
  ///
  /// In en, this message translates to:
  /// **'How long each channel stays on screen when auto-switching. No shortcut acts on this yet.'**
  String get sourceSettingsDwellHint;

  /// Accessibility label of the auto-switch dwell tile.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch dwell: {value}. {hint} Activate to change.'**
  String sourceSettingsDwellSemantics(String value, String hint);

  /// Auto-switch dwell hint for 5 seconds.
  ///
  /// In en, this message translates to:
  /// **'Very fast. Each channel is barely on screen.'**
  String get dwellVeryFastHint;

  /// Auto-switch dwell hint for 10 seconds.
  ///
  /// In en, this message translates to:
  /// **'Default. Long enough to see what a channel is.'**
  String get dwellDefaultHint;

  /// Auto-switch dwell hint for 15/20 seconds.
  ///
  /// In en, this message translates to:
  /// **'A relaxed pace, for browsing rather than skimming.'**
  String get dwellRelaxedHint;

  /// Auto-switch dwell hint for 30 seconds.
  ///
  /// In en, this message translates to:
  /// **'Slow. Good for leaving a wall of channels running.'**
  String get dwellSlowHint;

  /// Auto-switch dwell hint for 60 seconds.
  ///
  /// In en, this message translates to:
  /// **'Very slow. Longest of the options.'**
  String get dwellVerySlowHint;

  /// Settings tile: catalogue refresh interval.
  ///
  /// In en, this message translates to:
  /// **'Catalogue refresh'**
  String get sourceSettingsRefreshTitle;

  /// Settings tile description: catalogue refresh interval.
  ///
  /// In en, this message translates to:
  /// **'How often new channels and VOD titles are fetched in the background. The TV guide keeps its own schedule. Activate to change.'**
  String get sourceSettingsRefreshHint;

  /// Accessibility label of the catalogue refresh tile.
  ///
  /// In en, this message translates to:
  /// **'Catalogue refresh: {value}. {hint}'**
  String sourceSettingsRefreshSemantics(String value, String hint);

  /// Refresh interval value: on every app start.
  ///
  /// In en, this message translates to:
  /// **'At startup'**
  String get refreshAtStartup;

  /// Refresh interval value: every 6 hours.
  ///
  /// In en, this message translates to:
  /// **'Every 6 hours'**
  String get refreshEvery6Hours;

  /// Refresh interval value: every 12 hours.
  ///
  /// In en, this message translates to:
  /// **'Every 12 hours'**
  String get refreshEvery12Hours;

  /// Refresh interval value: every 24 hours.
  ///
  /// In en, this message translates to:
  /// **'Every 24 hours'**
  String get refreshEvery24Hours;

  /// Refresh interval value: every 48 hours.
  ///
  /// In en, this message translates to:
  /// **'Every 48 hours'**
  String get refreshEvery48Hours;

  /// Source settings: heading above the playback buffer tile.
  ///
  /// In en, this message translates to:
  /// **'Playback buffer'**
  String get sourceSettingsBufferTitle;

  /// Title of the playback buffer tile: label plus preset name.
  ///
  /// In en, this message translates to:
  /// **'Buffer size: {value}'**
  String sourceSettingsBufferValue(String value);

  /// Accessibility label of the playback buffer tile.
  ///
  /// In en, this message translates to:
  /// **'Playback buffer: {label}. {hint} Activate to change.'**
  String sourceSettingsBufferSemantics(String label, String hint);

  /// Playback buffer preset: small.
  ///
  /// In en, this message translates to:
  /// **'Small'**
  String get bufferSmall;

  /// Playback buffer preset: normal (default).
  ///
  /// In en, this message translates to:
  /// **'Normal'**
  String get bufferNormal;

  /// Playback buffer preset: large.
  ///
  /// In en, this message translates to:
  /// **'Large'**
  String get bufferLarge;

  /// Playback buffer preset: extra large.
  ///
  /// In en, this message translates to:
  /// **'Extra large'**
  String get bufferExtraLarge;

  /// Playback buffer hint: small.
  ///
  /// In en, this message translates to:
  /// **'Playback starts slightly faster, but a brief network hiccup is more likely to interrupt it.'**
  String get bufferSmallHint;

  /// Playback buffer hint: normal.
  ///
  /// In en, this message translates to:
  /// **'Balanced. Use this unless playback stutters.'**
  String get bufferNormalHint;

  /// Playback buffer hint: large.
  ///
  /// In en, this message translates to:
  /// **'Rides out an unsteady connection. Uses more memory; it cannot help if the connection is simply too slow.'**
  String get bufferLargeHint;

  /// Playback buffer hint: extra large.
  ///
  /// In en, this message translates to:
  /// **'The deepest buffer available. Uses noticeably more memory, and it still cannot help a connection that never gets ahead, or a provider that drops the stream on a timer.'**
  String get bufferExtraLargeHint;

  /// Source settings: heading above the auto-switch dwell tile.
  ///
  /// In en, this message translates to:
  /// **'Channel switching'**
  String get sourceSettingsChannelSwitchingHeading;

  /// Source settings: heading above the metadata enrichment tile.
  ///
  /// In en, this message translates to:
  /// **'Metadata'**
  String get sourceSettingsMetadataHeading;

  /// Settings tile: per-source metadata enrichment.
  ///
  /// In en, this message translates to:
  /// **'Metadata enrichment'**
  String get sourceSettingsEnrichTitle;

  /// Settings tile description: per-source metadata enrichment.
  ///
  /// In en, this message translates to:
  /// **'Enrich movies and series with posters, descriptions and ratings from TMDB/TVDB. Off shows this source exactly as the provider lists it.'**
  String get sourceSettingsEnrichHint;

  /// Source settings: heading above the catch-up overrides.
  ///
  /// In en, this message translates to:
  /// **'Advanced catch-up'**
  String get sourceSettingsAdvancedCatchup;

  /// Source settings: catch-up overrides description.
  ///
  /// In en, this message translates to:
  /// **'Leave these empty to use provider values. A fixed offset takes precedence over the timezone.'**
  String get sourceSettingsAdvancedCatchupHint;

  /// Catch-up override field label: provider timezone.
  ///
  /// In en, this message translates to:
  /// **'Provider timezone'**
  String get sourceSettingsTimezoneLabel;

  /// Catch-up override field hint: timezone example.
  ///
  /// In en, this message translates to:
  /// **'Europe/London or UTC'**
  String get sourceSettingsTimezoneHint;

  /// Catch-up override field label: fixed offset minutes.
  ///
  /// In en, this message translates to:
  /// **'Fixed offset in minutes'**
  String get sourceSettingsOffsetLabel;

  /// Catch-up override field hint: offset example.
  ///
  /// In en, this message translates to:
  /// **'e.g. 120'**
  String get sourceSettingsOffsetHint;

  /// Catch-up override field label: maximum archive days.
  ///
  /// In en, this message translates to:
  /// **'Maximum archive days'**
  String get sourceSettingsDaysLabel;

  /// Catch-up override field hint: days example.
  ///
  /// In en, this message translates to:
  /// **'e.g. 7'**
  String get sourceSettingsDaysHint;

  /// Button: save the catch-up overrides.
  ///
  /// In en, this message translates to:
  /// **'Save catch-up overrides'**
  String get sourceSettingsSaveCatchup;

  /// Validation error: catch-up timezone.
  ///
  /// In en, this message translates to:
  /// **'Use an IANA timezone such as Europe/London, UTC, or a fixed offset.'**
  String get catchupErrTimezone;

  /// Validation error: catch-up fixed offset range.
  ///
  /// In en, this message translates to:
  /// **'Fixed offset must be minutes between -840 and 840.'**
  String get catchupErrOffset;

  /// Validation error: catch-up archive window range.
  ///
  /// In en, this message translates to:
  /// **'Archive window must be between 1 and 365 days.'**
  String get catchupErrDays;

  /// Source settings: heading above the extra EPG guides.
  ///
  /// In en, this message translates to:
  /// **'EPG guides'**
  String get sourceSettingsEpgGuidesHeading;

  /// Source settings: EPG guides description.
  ///
  /// In en, this message translates to:
  /// **'Extra XMLTV guides, used in order to fill in channels the guide above them does not cover. A channel is only ever served by one guide.'**
  String get sourceSettingsEpgGuidesHint;

  /// Read-only EPG guide row: an Xtream panel's own guide.
  ///
  /// In en, this message translates to:
  /// **'The panel\'s own guide (xmltv.php)'**
  String get builtInGuideXtream;

  /// Read-only EPG guide row: a Stalker portal's own guide.
  ///
  /// In en, this message translates to:
  /// **'The portal\'s own guide'**
  String get builtInGuideStalker;

  /// Read-only EPG guide row: the M3U source's epgUrl field.
  ///
  /// In en, this message translates to:
  /// **'The EPG URL set on this source'**
  String get builtInGuideM3uUrl;

  /// Read-only EPG guide row: the M3U playlist's url-tvg guide.
  ///
  /// In en, this message translates to:
  /// **'The playlist\'s own url-tvg guide, if it has one'**
  String get builtInGuideM3uTvg;

  /// EPG guides validation error: duplicate URL.
  ///
  /// In en, this message translates to:
  /// **'That guide is already in the list.'**
  String get epgErrDuplicate;

  /// Button: add another EPG guide row.
  ///
  /// In en, this message translates to:
  /// **'Add guide'**
  String get sourceSettingsAddGuide;

  /// Button: save the EPG guides.
  ///
  /// In en, this message translates to:
  /// **'Save EPG guides'**
  String get sourceSettingsSaveEpgGuides;

  /// Label of an editable EPG guide URL field.
  ///
  /// In en, this message translates to:
  /// **'Guide {position}'**
  String sourceSettingsGuideLabel(int position);

  /// Source settings: heading above the M3U→Xtream upgrade offer.
  ///
  /// In en, this message translates to:
  /// **'Source type'**
  String get sourceSettingsSourceTypeHeading;

  /// Source settings: Xtream upgrade offer description.
  ///
  /// In en, this message translates to:
  /// **'This playlist URL looks like an Xtream panel. As an Xtream source it also gives Movies, Series and the subscription expiry, which a playlist can’t carry.'**
  String get sourceSettingsSourceTypeHint;

  /// Tile title: upgrade the M3U source to Xtream.
  ///
  /// In en, this message translates to:
  /// **'Upgrade to Xtream'**
  String get sourceSettingsUpgradeTitle;

  /// Tile description: upgrade the M3U source to Xtream.
  ///
  /// In en, this message translates to:
  /// **'Checks the panel first — nothing changes if it does not answer.'**
  String get sourceSettingsUpgradeSubtitle;

  /// Trailing action label of the upgrade tile.
  ///
  /// In en, this message translates to:
  /// **'Upgrade'**
  String get sourceSettingsUpgradeAction;

  /// Accessibility label of the upgrade tile.
  ///
  /// In en, this message translates to:
  /// **'Upgrade to Xtream, unlocks Movies, Series and the subscription expiry'**
  String get sourceSettingsUpgradeSemantics;

  /// Source settings: heading above the Xtream live stream format tile.
  ///
  /// In en, this message translates to:
  /// **'Live stream format'**
  String get sourceSettingsStreamFormatHeading;

  /// Source settings: live stream format description.
  ///
  /// In en, this message translates to:
  /// **'Some providers only serve one stream format — switch this if channels fail to load.'**
  String get sourceSettingsStreamFormatHeadingHint;

  /// Tile title: Xtream live stream format override.
  ///
  /// In en, this message translates to:
  /// **'Stream format'**
  String get sourceSettingsStreamFormatTitle;

  /// Stream format value: follow the channel's format.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get streamFormatAuto;

  /// Stream format value: always .ts.
  ///
  /// In en, this message translates to:
  /// **'Always .ts'**
  String get streamFormatTs;

  /// Stream format value: always .m3u8.
  ///
  /// In en, this message translates to:
  /// **'Always .m3u8'**
  String get streamFormatM3u8;

  /// Stream format hint: automatic.
  ///
  /// In en, this message translates to:
  /// **'Follows each channel\'s format, or this device\'s default.'**
  String get streamFormatAutoHint;

  /// Stream format hint: always .ts.
  ///
  /// In en, this message translates to:
  /// **'Live channels always request the .ts format.'**
  String get streamFormatTsHint;

  /// Stream format hint: always .m3u8.
  ///
  /// In en, this message translates to:
  /// **'Live channels always request the .m3u8 format.'**
  String get streamFormatM3u8Hint;

  /// Tile title: use the panel's direct_source link for live playback.
  ///
  /// In en, this message translates to:
  /// **'Use provider\'s direct link'**
  String get directSourceTitle;

  /// Direct-source hint when on.
  ///
  /// In en, this message translates to:
  /// **'Plays the channel\'s own address, when the provider gives one.'**
  String get directSourceOnHint;

  /// Direct-source hint when off.
  ///
  /// In en, this message translates to:
  /// **'Off — the app builds each channel\'s own address, so an expiring link cannot break it.'**
  String get directSourceOffHint;

  /// Source settings: category list heading for live channels.
  ///
  /// In en, this message translates to:
  /// **'Live TV'**
  String get sourceSettingsLiveTvHeading;

  /// Source settings: category list heading for movies.
  ///
  /// In en, this message translates to:
  /// **'Movies'**
  String get sourcesMoviesHeading;

  /// Source settings: category list heading for series.
  ///
  /// In en, this message translates to:
  /// **'Series'**
  String get sourcesSeriesHeading;

  /// Category list empty state: the source has not been loaded yet.
  ///
  /// In en, this message translates to:
  /// **'Browse this source once to load its categories.'**
  String get sourceSettingsNoCategoriesYet;

  /// Category list empty state: search found nothing.
  ///
  /// In en, this message translates to:
  /// **'No categories match your search.'**
  String get sourceSettingsNoCategoriesMatch;

  /// App-bar title of the Cloud sync screen.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync'**
  String get cloudSyncTitle;

  /// Cloud sync banner: the server is too old to report its schema version.
  ///
  /// In en, this message translates to:
  /// **'Server schema is not reported (an older server). Apply the database migrations to enable device settings backup.'**
  String get cloudSchemaLegacy;

  /// Cloud sync banner: the server schema is older than this app supports.
  ///
  /// In en, this message translates to:
  /// **'Server schema {version}; this app expects {current}. Some cloud features are disabled until the server is updated.'**
  String cloudSchemaOutdated(int version, int current);

  /// Cloud sync banner: the server schema is newer than this app supports.
  ///
  /// In en, this message translates to:
  /// **'Server schema {version} is newer than this app ({current}). Update the app to use all cloud features.'**
  String cloudSchemaNewer(int version, int current);

  /// Confirm dialog title: acknowledge an E2EE downgrade.
  ///
  /// In en, this message translates to:
  /// **'Encryption turned off?'**
  String get cloudEncryptionOffTitle;

  /// Confirm dialog body: acknowledge an E2EE downgrade.
  ///
  /// In en, this message translates to:
  /// **'Only continue if you turned end-to-end encryption off yourself in the panel. If you did not, this device will start sending credentials the server can read.'**
  String get cloudEncryptionOffBody;

  /// Confirm dialog confirm action: acknowledge an E2EE downgrade.
  ///
  /// In en, this message translates to:
  /// **'I turned it off'**
  String get cloudEncryptionOffConfirm;

  /// Cloud sync error: no active profile selected.
  ///
  /// In en, this message translates to:
  /// **'No profile to sync — create one in the panel.'**
  String get cloudNoProfileToSync;

  /// Cloud sync status prefix after the first pull following pairing.
  ///
  /// In en, this message translates to:
  /// **'Paired — '**
  String get cloudPairedPrefix;

  /// Cloud sync status: number of sources pulled from the panel.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Synced {count} source} other{Synced {count} sources}}'**
  String cloudSyncedSources(int count);

  /// Cloud sync pull status suffix when metadata settings were updated.
  ///
  /// In en, this message translates to:
  /// **' · metadata updated'**
  String get cloudMetadataUpdatedSuffix;

  /// Snackbar after copying the pairing code.
  ///
  /// In en, this message translates to:
  /// **'Code copied'**
  String get cloudCodeCopied;

  /// Snackbar when opening the panel link with no panel URL configured.
  ///
  /// In en, this message translates to:
  /// **'No panel address configured for this server.'**
  String get cloudNoPanelAddress;

  /// Snackbar when the panel link could not be opened in a browser.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t open the link — visit it manually'**
  String get cloudOpenLinkFailed;

  /// Cloud sync error: no active profile selected when pushing.
  ///
  /// In en, this message translates to:
  /// **'No profile selected.'**
  String get cloudNoProfileSelected;

  /// Confirm dialog title: the remote profile changed since last sync.
  ///
  /// In en, this message translates to:
  /// **'Panel changed'**
  String get cloudPanelChangedTitle;

  /// Confirm dialog body: the remote profile changed since last sync.
  ///
  /// In en, this message translates to:
  /// **'This profile changed on the panel since this device last synced. Pushing will replace those newer changes.'**
  String get cloudPanelChangedBody;

  /// Confirm dialog destructive action: overwrite newer panel changes.
  ///
  /// In en, this message translates to:
  /// **'Replace panel profile'**
  String get cloudPanelChangedReplace;

  /// Confirm dialog title: push local sources to the panel.
  ///
  /// In en, this message translates to:
  /// **'Push to panel?'**
  String get cloudPushConfirmTitle;

  /// Confirm dialog body: push local sources to the panel.
  ///
  /// In en, this message translates to:
  /// **'This replaces the source list, metadata settings, and favorites of the selected profile ({profile}) with the ones on this device. Anything in that profile that isn\'t on this device will be removed.'**
  String cloudPushConfirmBody(String profile);

  /// Confirm dialog destructive action: push to panel.
  ///
  /// In en, this message translates to:
  /// **'Push'**
  String get cloudPushAction;

  /// Cloud sync status after a successful push.
  ///
  /// In en, this message translates to:
  /// **'Pushed {count, plural, =1{{count} source} other{{count} sources}} · metadata · favorites · progress to {profile}.'**
  String cloudPushedStatus(int count, String profile);

  /// Fallback profile name (lower-case) when the cloud profile has no name.
  ///
  /// In en, this message translates to:
  /// **'profile'**
  String get cloudProfileFallbackName;

  /// Fallback profile reference used in a sentence when no profile name is available.
  ///
  /// In en, this message translates to:
  /// **'the profile'**
  String get cloudProfileFallbackThe;

  /// Cloud server setup error: invalid address.
  ///
  /// In en, this message translates to:
  /// **'Enter an https:// address.'**
  String get cloudServerEnterHttps;

  /// Cloud server setup error: no well-known configuration found.
  ///
  /// In en, this message translates to:
  /// **'No IPTVS cloud configuration at that address. You can enter the URL and key manually.'**
  String get cloudServerNoConfig;

  /// Cloud server setup error: manual panel address required.
  ///
  /// In en, this message translates to:
  /// **'Enter the panel address — the page where the pairing code is entered.'**
  String get cloudServerPanelRequired;

  /// Cloud server setup error: manual server fields invalid.
  ///
  /// In en, this message translates to:
  /// **'Check the address and the publishable key.'**
  String get cloudServerCheckManual;

  /// Cloud server setup error: configuration not read yet.
  ///
  /// In en, this message translates to:
  /// **'Read the server configuration first, or enter it manually.'**
  String get cloudServerReadFirst;

  /// Cloud server setup error: saving the endpoint failed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the server: {error}'**
  String cloudServerSaveFailed(String error);

  /// Confirm dialog title: forget the configured cloud server.
  ///
  /// In en, this message translates to:
  /// **'Forget this server?'**
  String get cloudForgetServerTitle;

  /// Confirm dialog body: forget the configured cloud server.
  ///
  /// In en, this message translates to:
  /// **'This device will be unpaired and its cloud caches removed. Sources, favorites and progress stored on this device stay.'**
  String get cloudForgetServerBody;

  /// Action that forgets the configured cloud server.
  ///
  /// In en, this message translates to:
  /// **'Forget'**
  String get cloudForgetAction;

  /// Action that opens the cloud server setup form.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get cloudChangeAction;

  /// Dialog title after changing the cloud server while a client is running.
  ///
  /// In en, this message translates to:
  /// **'Restart required'**
  String get cloudRestartRequiredTitle;

  /// Dialog body after changing the cloud server while a client is running.
  ///
  /// In en, this message translates to:
  /// **'The cloud server was saved. Close IPTVS and open it again to use it.'**
  String get cloudRestartRequiredBody;

  /// Dialog action on Windows: restart the app.
  ///
  /// In en, this message translates to:
  /// **'Restart now'**
  String get cloudRestartNow;

  /// Dialog action outside Windows: close the app.
  ///
  /// In en, this message translates to:
  /// **'Close app'**
  String get cloudCloseApp;

  /// Dialog action: defer the restart.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get cloudLater;

  /// Cloud sync row: configured server host.
  ///
  /// In en, this message translates to:
  /// **'Server: {host}'**
  String cloudServerHost(String host);

  /// Cloud sync row: server schema version.
  ///
  /// In en, this message translates to:
  /// **'Schema {version}'**
  String cloudSchemaLabel(int version);

  /// Cloud sync heading: restart pending after a server change.
  ///
  /// In en, this message translates to:
  /// **'Restart to apply the server'**
  String get cloudRestartApplyTitle;

  /// Cloud sync body: restart pending after a server change.
  ///
  /// In en, this message translates to:
  /// **'The server setting was saved. Close IPTVS and open it again; until then the cloud screen stays off rather than talking to the previous server with the new setting.'**
  String get cloudRestartApplyBody;

  /// Cloud sync heading: server setup form.
  ///
  /// In en, this message translates to:
  /// **'Connect a cloud server'**
  String get cloudConnectServerTitle;

  /// Cloud sync body: server setup form.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync needs a server: your own IPTVS cloud or a shared one. Enter its address; if it publishes its configuration, the key is read automatically.'**
  String get cloudConnectServerBody;

  /// Cloud server setup field label: server URL.
  ///
  /// In en, this message translates to:
  /// **'Server address'**
  String get cloudServerAddressLabel;

  /// Cloud server setup button: read the well-known configuration.
  ///
  /// In en, this message translates to:
  /// **'Check server'**
  String get cloudCheckServer;

  /// Cloud server setup result: discovered server host.
  ///
  /// In en, this message translates to:
  /// **'Found: {host}'**
  String cloudServerFound(String host);

  /// Cloud server setup link: hide the manual URL/key fields.
  ///
  /// In en, this message translates to:
  /// **'Hide manual entry'**
  String get cloudHideManualEntry;

  /// Cloud server setup link: show the manual URL/key fields.
  ///
  /// In en, this message translates to:
  /// **'Enter the URL and key manually'**
  String get cloudEnterManual;

  /// Cloud server setup field label: anon key.
  ///
  /// In en, this message translates to:
  /// **'Publishable (anon) key'**
  String get cloudAnonKeyLabel;

  /// Cloud server setup helper text below the anon key field.
  ///
  /// In en, this message translates to:
  /// **'Public by design. Never the service_role key.'**
  String get cloudAnonKeyHelper;

  /// Cloud server setup field label: panel URL.
  ///
  /// In en, this message translates to:
  /// **'Panel address'**
  String get cloudPanelAddressLabel;

  /// Cloud server setup helper text below the panel address field.
  ///
  /// In en, this message translates to:
  /// **'Where the pairing code is entered.'**
  String get cloudPanelAddressHelper;

  /// Cloud server setup button: save the endpoint.
  ///
  /// In en, this message translates to:
  /// **'Save server'**
  String get cloudSaveServer;

  /// Cloud sync heading: pairing code state.
  ///
  /// In en, this message translates to:
  /// **'Pair this device'**
  String get cloudPairDeviceTitle;

  /// Cloud sync instructions above the pairing code.
  ///
  /// In en, this message translates to:
  /// **'Open the panel on your phone or computer, sign in, and enter this code under Devices:'**
  String get cloudPairInstructions;

  /// Cloud sync hint below the pairing code.
  ///
  /// In en, this message translates to:
  /// **'Tap the code to copy it'**
  String get cloudTapCodeToCopy;

  /// Cloud sync hint naming the suggested device label.
  ///
  /// In en, this message translates to:
  /// **'This device will appear as \"{label}\". You can give it another name in the panel.'**
  String cloudDeviceWillAppear(String label);

  /// Cloud sync button: request a new pairing code.
  ///
  /// In en, this message translates to:
  /// **'New code'**
  String get cloudNewCode;

  /// Cloud sync button: open the server setup form.
  ///
  /// In en, this message translates to:
  /// **'Use a different server'**
  String get cloudUseDifferentServer;

  /// Cloud sync heading: paired state.
  ///
  /// In en, this message translates to:
  /// **'This device is paired'**
  String get cloudDevicePaired;

  /// Cloud sync body explaining pull and push.
  ///
  /// In en, this message translates to:
  /// **'Sync this device with a profile in the panel. Pull replaces the cloud-managed sources, metadata, and favorites here with the profile\'s (sources you added locally are kept). Push sends this device\'s set up, replacing the profile\'s. Newest change wins.'**
  String get cloudPairedBody;

  /// Cloud sync button: pull from panel.
  ///
  /// In en, this message translates to:
  /// **'Pull now'**
  String get cloudPullNow;

  /// Cloud sync button: push to panel.
  ///
  /// In en, this message translates to:
  /// **'Push to panel'**
  String get cloudPushToPanel;

  /// Cloud sync button: open the authorise-another-device screen.
  ///
  /// In en, this message translates to:
  /// **'Authorise another device'**
  String get cloudAuthoriseAnotherDevice;

  /// Cloud sync button: unpair this device.
  ///
  /// In en, this message translates to:
  /// **'Unpair this device'**
  String get cloudUnpairDevice;

  /// Snackbar after authorising another device.
  ///
  /// In en, this message translates to:
  /// **'Device authorised — it will finish pairing on its own.'**
  String get cloudDeviceAuthorised;

  /// Cloud sync status line: E2EE is off.
  ///
  /// In en, this message translates to:
  /// **'End-to-end encryption: off (secrets protected by the server\'s access control and TLS).'**
  String get cloudCryptoOff;

  /// Cloud sync status line: E2EE is on and this device can sync credentials.
  ///
  /// In en, this message translates to:
  /// **'End-to-end encryption: on — this device is set up and can sync credentials.'**
  String get cloudCryptoReady;

  /// Cloud sync status line: E2EE is locked on this device.
  ///
  /// In en, this message translates to:
  /// **'This profile is end-to-end encrypted. Open the panel and unlock it to finish setting up this device. Until then, Push is disabled and sources without saved credentials need attention.'**
  String get cloudCryptoLocked;

  /// Cloud sync action: acknowledge an E2EE downgrade.
  ///
  /// In en, this message translates to:
  /// **'I turned encryption off on purpose'**
  String get cloudTurnedOffPurpose;

  /// Cloud error: the profile's encryption was downgraded on the server. Must match kCloudE2eeDowngradedMessage in English.
  ///
  /// In en, this message translates to:
  /// **'This profile was end-to-end encrypted, but the server now reports it as off (or at an older key). Nothing is being sent in the clear. Open the panel and verify this profile\'s Security settings.'**
  String get cloudErrDowngraded;

  /// Cloud error: push blocked because the profile is E2EE-locked. Must match kCloudE2eeLockedMessage in English.
  ///
  /// In en, this message translates to:
  /// **'This profile is end-to-end encrypted. Open the panel and unlock it to finish setting up this device.'**
  String get cloudErrLocked;

  /// Cloud error: permission/RLS denial.
  ///
  /// In en, this message translates to:
  /// **'Not allowed.'**
  String get cloudErrNotAllowed;

  /// Cloud error: generic server-side failure.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync failed. Please try again.'**
  String get cloudErrGenericServer;

  /// Cloud error: generic client/network failure.
  ///
  /// In en, this message translates to:
  /// **'Cloud sync failed. Check your connection and try again.'**
  String get cloudErrGenericClient;

  /// Cloud sync empty state: account has no profiles.
  ///
  /// In en, this message translates to:
  /// **'No profiles yet — create one in the panel, then pull.'**
  String get cloudNoProfilesYet;

  /// Cloud sync heading above the profile picker.
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get cloudProfileHeading;

  /// Cloud sync hint below the profile picker heading.
  ///
  /// In en, this message translates to:
  /// **'Pick which profile this device syncs.'**
  String get cloudProfilePickHint;

  /// Fallback profile row title when the cloud profile has no name.
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get cloudProfileFallbackTitle;

  /// App-bar title of the authorise-another-device screen.
  ///
  /// In en, this message translates to:
  /// **'Authorise a device'**
  String get connectDeviceTitle;

  /// Instructions at the top of the authorise-another-device screen.
  ///
  /// In en, this message translates to:
  /// **'On the TV, open Cloud sync — it shows a code and a QR code. Point this camera at the QR, or type the eight characters below. This device\'s cloud account authorises the TV; no panel login is needed.'**
  String get connectDeviceInstructions;

  /// Scanner error placeholder: camera unavailable, with the error code.
  ///
  /// In en, this message translates to:
  /// **'Camera unavailable — enter the code below.\n{code}'**
  String connectDeviceCameraUnavailable(String code);

  /// Divider label between the QR scanner and the typed code field.
  ///
  /// In en, this message translates to:
  /// **'or enter the code'**
  String get connectDeviceOrEnterCode;

  /// Text field label: pairing code.
  ///
  /// In en, this message translates to:
  /// **'Pairing code'**
  String get connectDeviceCodeLabel;

  /// Submit button: authorise the device with the entered code.
  ///
  /// In en, this message translates to:
  /// **'Authorise this device'**
  String get connectDeviceSubmit;

  /// Authorise-device error: code expired or already used.
  ///
  /// In en, this message translates to:
  /// **'That code has expired or was already used. Show a fresh one on the TV and try again.'**
  String get connectDeviceErrExpired;

  /// Authorise-device error: this device is not paired.
  ///
  /// In en, this message translates to:
  /// **'This device is not paired with a cloud account yet, so it cannot authorise another one.'**
  String get connectDeviceErrNotPaired;

  /// Authorise-device error: the code belongs to this device itself.
  ///
  /// In en, this message translates to:
  /// **'That is this device\'s own code. Enter the code shown on the other device.'**
  String get connectDeviceErrOwnCode;

  /// Authorise-device error fallback with the raw error text.
  ///
  /// In en, this message translates to:
  /// **'Could not authorise the device: {error}'**
  String connectDeviceErrGeneric(String error);

  /// App-bar title of the Diagnostics screen.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get diagnosticsTitle;

  /// Diagnostics toolbar tooltip: copy the log.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get diagnosticsCopyTooltip;

  /// Snackbar after copying the diagnostics log.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics copied'**
  String get diagnosticsCopied;

  /// Diagnostics toolbar tooltip: clear the log.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get diagnosticsClearTooltip;

  /// Diagnostics empty state.
  ///
  /// In en, this message translates to:
  /// **'No diagnostics yet'**
  String get diagnosticsEmpty;

  /// Cache statistics summary line.
  ///
  /// In en, this message translates to:
  /// **'Cache  {channels} channels · {programmes} programmes · {media} media\nLast refresh: {lastRefresh}  EPG: {epg}'**
  String diagnosticsCacheLine(
    int channels,
    int programmes,
    int media,
    String lastRefresh,
    String epg,
  );

  /// Cache statistics: timestamp never recorded.
  ///
  /// In en, this message translates to:
  /// **'never'**
  String get diagnosticsNever;

  /// Tooltip: refresh cache statistics.
  ///
  /// In en, this message translates to:
  /// **'Refresh cache statistics'**
  String get diagnosticsRefreshStats;

  /// Tooltip: rebuild the source cache.
  ///
  /// In en, this message translates to:
  /// **'Re-ingest source cache'**
  String get diagnosticsReingest;

  /// Debug-only section title for resource counters.
  ///
  /// In en, this message translates to:
  /// **'Resource counters (debug)'**
  String get diagnosticsResourceCounters;

  /// Tooltip: refresh resource counters.
  ///
  /// In en, this message translates to:
  /// **'Refresh counters'**
  String get diagnosticsRefreshCounters;

  /// Resource counters loading placeholder.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get diagnosticsLoading;

  /// Resource counters empty state.
  ///
  /// In en, this message translates to:
  /// **'No counters reported'**
  String get diagnosticsNoCounters;

  /// Generic close button.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get commonClose;

  /// Retry button in error views.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get commonTryAgain;

  /// App-bar title of the EPG grid screen.
  ///
  /// In en, this message translates to:
  /// **'TV guide'**
  String get epgTitle;

  /// Tooltip of the EPG grid action that jumps to the current time.
  ///
  /// In en, this message translates to:
  /// **'Jump to now'**
  String get epgJumpToNow;

  /// EPG grid empty state: no channels to list.
  ///
  /// In en, this message translates to:
  /// **'No channels'**
  String get epgNoChannels;

  /// EPG grid detail bar for a channel row without guide data.
  ///
  /// In en, this message translates to:
  /// **'{channel} · no guide data · OK to watch'**
  String epgNoGuideData(String channel);

  /// Programme details dialog action: play a past programme via catch-up.
  ///
  /// In en, this message translates to:
  /// **'Watch catch-up'**
  String get epgWatchCatchup;

  /// Programme details dialog action: play the channel live.
  ///
  /// In en, this message translates to:
  /// **'Play live'**
  String get epgPlayLive;

  /// Accessibility label of an EPG programme cell.
  ///
  /// In en, this message translates to:
  /// **'{title}, {channel}, {start} to {stop}, {position} of {total}'**
  String epgCellSemantics(
    String title,
    String channel,
    String start,
    String stop,
    int position,
    int total,
  );

  /// First-run empty state heading when no source is configured.
  ///
  /// In en, this message translates to:
  /// **'No source configured'**
  String get homeNoSourceTitle;

  /// First-run empty state body explaining how to add a source.
  ///
  /// In en, this message translates to:
  /// **'Bring your own IPTV provider — a Stalker portal, an Xtream account, or an M3U playlist. No account is needed to try the Demo.'**
  String get homeNoSourceBody;

  /// First-run empty state button: open the Sources screen.
  ///
  /// In en, this message translates to:
  /// **'Add a source'**
  String get homeAddSource;

  /// First-run empty state button: enable the demo source.
  ///
  /// In en, this message translates to:
  /// **'Use demo streams'**
  String get homeUseDemo;

  /// Content tab label: live TV.
  ///
  /// In en, this message translates to:
  /// **'Live'**
  String get contentTabLive;

  /// Content tab label: movies.
  ///
  /// In en, this message translates to:
  /// **'Movies'**
  String get contentTabMovies;

  /// Content tab label: series.
  ///
  /// In en, this message translates to:
  /// **'Series'**
  String get contentTabSeries;

  /// Category dropdown / picker: no category filter.
  ///
  /// In en, this message translates to:
  /// **'All categories'**
  String get categoriesAll;

  /// Category picker: favorites view.
  ///
  /// In en, this message translates to:
  /// **'Favorites'**
  String get categoriesFavorites;

  /// Category picker: all channels view.
  ///
  /// In en, this message translates to:
  /// **'All channels'**
  String get categoriesAllChannels;

  /// Title of the multi-category picker dialog.
  ///
  /// In en, this message translates to:
  /// **'Categories'**
  String get categoriesTitle;

  /// Hint at the bottom of the multi-category picker dialog.
  ///
  /// In en, this message translates to:
  /// **'Tap to switch. Hold a category to add several.'**
  String get categoriesMultiHint;

  /// Multi-category picker dialog: apply a multi-category selection.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get categoriesApply;

  /// Multi-category picker summary when several categories are selected.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} category} other{{count} categories}}'**
  String categoriesCount(int count);

  /// Media sort mode: release date descending.
  ///
  /// In en, this message translates to:
  /// **'Newest first'**
  String get sortNewestFirst;

  /// Media sort mode: release date ascending.
  ///
  /// In en, this message translates to:
  /// **'Oldest first'**
  String get sortOldestFirst;

  /// Media sort mode: title ascending.
  ///
  /// In en, this message translates to:
  /// **'Name A-Z'**
  String get sortNameAZ;

  /// Media sort mode: title descending.
  ///
  /// In en, this message translates to:
  /// **'Name Z-A'**
  String get sortNameZA;

  /// Media sort mode: provider order.
  ///
  /// In en, this message translates to:
  /// **'As provided'**
  String get sortAsProvided;

  /// Live TV: label for the currently airing programme.
  ///
  /// In en, this message translates to:
  /// **'Now · {title}'**
  String liveNowProgramme(String title);

  /// Live TV: label for the upcoming programme.
  ///
  /// In en, this message translates to:
  /// **'Next · {title}'**
  String liveNextProgramme(String title);

  /// Live TV error view: loading the source failed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load this source.\n{error}'**
  String liveErrorLoadSource(String error);

  /// Live TV empty state when a search/category filter matches nothing.
  ///
  /// In en, this message translates to:
  /// **'No channels match'**
  String get liveNoChannelsMatch;

  /// Live TV empty state when the source has no channels at all.
  ///
  /// In en, this message translates to:
  /// **'This source has no channels — try Reload from the toolbar or check the source.'**
  String get liveSourceNoChannels;

  /// Live TV category sidebar header.
  ///
  /// In en, this message translates to:
  /// **'Playlists'**
  String get livePlaylistsHeading;

  /// Accessibility label of a live category row.
  ///
  /// In en, this message translates to:
  /// **'{label}, {position} of {total}'**
  String liveCategorySemantics(String label, int position, int total);

  /// Pointer verb used in preview hints on touch platforms.
  ///
  /// In en, this message translates to:
  /// **'tap'**
  String get livePointerTap;

  /// Pointer verb used in preview hints on desktop platforms.
  ///
  /// In en, this message translates to:
  /// **'click'**
  String get livePointerClick;

  /// Preview panel hint: a preview is running, activate again for fullscreen.
  ///
  /// In en, this message translates to:
  /// **'OK or {pointer} again for fullscreen'**
  String livePreviewHintFullscreenAgain(String pointer);

  /// Preview panel hint: a preview is running, activate for fullscreen (desktop).
  ///
  /// In en, this message translates to:
  /// **'OK/Select or {pointer} for fullscreen'**
  String livePreviewHintFullscreen(String pointer);

  /// Preview panel hint: activate to start a preview.
  ///
  /// In en, this message translates to:
  /// **'OK or {pointer} to preview'**
  String livePreviewHintPreview(String pointer);

  /// Preview panel: preview stream failed.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable'**
  String get livePreviewUnavailable;

  /// Preview panel: badge shown while a preview is active.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get livePreviewBadge;

  /// Live TV: shown when the channel has no current programme data.
  ///
  /// In en, this message translates to:
  /// **'No programme information'**
  String get liveNoProgrammeInfo;

  /// Tooltip of the catch-up/archive button.
  ///
  /// In en, this message translates to:
  /// **'Catch-up'**
  String get liveCatchupTooltip;

  /// Title of the catch-up archive sheet.
  ///
  /// In en, this message translates to:
  /// **'Catch-up · {channel}'**
  String liveCatchupTitle(String channel);

  /// Catch-up sheet day header: today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get liveToday;

  /// Catch-up sheet day header: yesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get liveYesterday;

  /// Preview sheet button: play the channel fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Play fullscreen'**
  String get livePlayFullscreen;

  /// Accessibility action: add channel to favorites.
  ///
  /// In en, this message translates to:
  /// **'Add to favorites'**
  String get liveAddFavorite;

  /// Accessibility action: remove channel from favorites.
  ///
  /// In en, this message translates to:
  /// **'Remove from favorites'**
  String get liveRemoveFavorite;

  /// Channel row accessibility label suffix: owning source name.
  ///
  /// In en, this message translates to:
  /// **', from {source}'**
  String liveFromSource(String source);

  /// Channel row accessibility label suffix: position in the list.
  ///
  /// In en, this message translates to:
  /// **', {position} of {total}'**
  String livePositionSuffix(int position, int total);

  /// Channel row accessibility label suffix: channel is a favorite.
  ///
  /// In en, this message translates to:
  /// **', Favorite'**
  String get liveSemanticsFavorite;

  /// Channel row accessibility label suffix: channel is not a favorite.
  ///
  /// In en, this message translates to:
  /// **', Not favorite'**
  String get liveSemanticsNotFavorite;

  /// Snackbar after removing an item from Continue watching.
  ///
  /// In en, this message translates to:
  /// **'Removed “{title}” from Continue watching'**
  String mediaRemovedFromContinue(String title);

  /// Snackbar action: undo the removal.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get mediaUndo;

  /// Movies tab error view.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load movies.\n{error}'**
  String mediaLoadMoviesFailed(String error);

  /// Series tab error view.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load series.\n{error}'**
  String mediaLoadSeriesFailed(String error);

  /// Movies empty state with hide-watched and a filter active.
  ///
  /// In en, this message translates to:
  /// **'No unwatched movies match'**
  String get mediaNoUnwatchedMoviesMatch;

  /// Movies empty state with hide-watched on.
  ///
  /// In en, this message translates to:
  /// **'No unwatched movies'**
  String get mediaNoUnwatchedMovies;

  /// Series empty state with hide-watched and a filter active.
  ///
  /// In en, this message translates to:
  /// **'No unwatched series match'**
  String get mediaNoUnwatchedSeriesMatch;

  /// Series empty state with hide-watched on.
  ///
  /// In en, this message translates to:
  /// **'No unwatched series'**
  String get mediaNoUnwatchedSeries;

  /// Button: reveal watched titles in the hide-watched empty state.
  ///
  /// In en, this message translates to:
  /// **'Show watched'**
  String get mediaShowWatched;

  /// Movies empty state when a search/category filter matches nothing.
  ///
  /// In en, this message translates to:
  /// **'No movies match'**
  String get mediaNoMoviesMatch;

  /// Series empty state when a search/category filter matches nothing.
  ///
  /// In en, this message translates to:
  /// **'No series match'**
  String get mediaNoSeriesMatch;

  /// Movies empty state when the source has no movies at all.
  ///
  /// In en, this message translates to:
  /// **'This source has no movies — try Reload from the toolbar or check the source.'**
  String get mediaSourceNoMovies;

  /// Series empty state when the source has no series at all.
  ///
  /// In en, this message translates to:
  /// **'This source has no series — try Reload from the toolbar or check the source.'**
  String get mediaSourceNoSeries;

  /// Movies empty state while only the category list is loaded and no category has been chosen yet.
  ///
  /// In en, this message translates to:
  /// **'Choose a category to load movies.'**
  String get mediaChooseCategoryMovies;

  /// Series empty state while only the category list is loaded and no category has been chosen yet.
  ///
  /// In en, this message translates to:
  /// **'Choose a category to load series.'**
  String get mediaChooseCategorySeries;

  /// Continue-watching remaining time: under a minute.
  ///
  /// In en, this message translates to:
  /// **'Less than a min left'**
  String get mediaLessThanMinLeft;

  /// Continue-watching remaining time in minutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min left'**
  String mediaMinutesLeft(int minutes);

  /// Continue-watching remaining time in whole hours.
  ///
  /// In en, this message translates to:
  /// **'{hours} hr left'**
  String mediaHoursLeft(int hours);

  /// Continue-watching remaining time in hours and minutes.
  ///
  /// In en, this message translates to:
  /// **'{hours} hr {minutes} min left'**
  String mediaHoursMinutesLeft(int hours, int minutes);

  /// Season/episode abbreviation, e.g. S2 · E5.
  ///
  /// In en, this message translates to:
  /// **'S{season} · E{episode}'**
  String mediaSeasonEpisodeShort(int season, int episode);

  /// Accessibility label for a season/episode pair.
  ///
  /// In en, this message translates to:
  /// **'season {season} episode {episode}'**
  String mediaSeasonEpisodeSemantics(int season, int episode);

  /// Header of the Continue watching rail.
  ///
  /// In en, this message translates to:
  /// **'Continue watching'**
  String get mediaContinueWatching;

  /// Accessibility label of the Remove button under a Continue watching tile.
  ///
  /// In en, this message translates to:
  /// **'Remove {title} from Continue watching'**
  String mediaRemoveFromContinue(String title);

  /// Remove button label under a Continue watching tile.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get mediaRemove;

  /// Position indicator, e.g. 3 of 12.
  ///
  /// In en, this message translates to:
  /// **'{position} of {total}'**
  String commonPositionOf(int position, int total);

  /// Accessibility label suffix: item is a favorite.
  ///
  /// In en, this message translates to:
  /// **'Favorite'**
  String get mediaFavorite;

  /// Accessibility label: item was watched to the end.
  ///
  /// In en, this message translates to:
  /// **'Watched'**
  String get mediaWatched;

  /// Accessibility label: watch progress percentage.
  ///
  /// In en, this message translates to:
  /// **'{percent}% watched'**
  String mediaPercentWatched(int percent);

  /// Snackbar when refreshing external metadata fails.
  ///
  /// In en, this message translates to:
  /// **'Metadata refresh failed: {error}'**
  String mediaMetadataRefreshFailed(String error);

  /// Details sheet: the provider's own title for an item.
  ///
  /// In en, this message translates to:
  /// **'Source title: {title}'**
  String mediaSourceTitle(String title);

  /// Details sheet play button: resume from a saved position.
  ///
  /// In en, this message translates to:
  /// **'Resume from {position}'**
  String mediaResumeFrom(String position);

  /// Details sheet play button.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get mediaPlay;

  /// Details sheet button: play from the beginning.
  ///
  /// In en, this message translates to:
  /// **'From start'**
  String get mediaFromStart;

  /// Details sheet metadata status: no cached metadata yet.
  ///
  /// In en, this message translates to:
  /// **'Provider metadata'**
  String get mediaProviderMetadata;

  /// Tooltip: refresh external metadata.
  ///
  /// In en, this message translates to:
  /// **'Refresh metadata'**
  String get mediaRefreshMetadata;

  /// Relative time: under a minute ago.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get mediaJustNow;

  /// Relative time in minutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m ago'**
  String mediaMinutesAgo(int minutes);

  /// Relative time in hours.
  ///
  /// In en, this message translates to:
  /// **'{hours}h ago'**
  String mediaHoursAgo(int hours);

  /// Relative time in days.
  ///
  /// In en, this message translates to:
  /// **'{days}d ago'**
  String mediaDaysAgo(int days);

  /// Series browser error loading seasons.
  ///
  /// In en, this message translates to:
  /// **'Could not load seasons: {error}'**
  String mediaLoadSeasonsFailed(String error);

  /// Series browser empty state for seasons.
  ///
  /// In en, this message translates to:
  /// **'No seasons found'**
  String get mediaNoSeasons;

  /// Lower-case season name used to compare the provider's title.
  ///
  /// In en, this message translates to:
  /// **'season {season}'**
  String mediaSeasonLower(int season);

  /// Season subtitle when the provider title is only the season number.
  ///
  /// In en, this message translates to:
  /// **'Season {season}'**
  String mediaSeasonTitle(int season);

  /// Series browser error loading episodes.
  ///
  /// In en, this message translates to:
  /// **'Could not load episodes: {error}'**
  String mediaLoadEpisodesFailed(String error);

  /// Series browser empty state for episodes.
  ///
  /// In en, this message translates to:
  /// **'No episodes found'**
  String get mediaNoEpisodes;

  /// Cross-source Favorites category/pseudo-row title.
  ///
  /// In en, this message translates to:
  /// **'Favorites · All sources'**
  String get categoriesFavoritesAllSources;

  /// Multi-category title when more than two categories are selected.
  ///
  /// In en, this message translates to:
  /// **'{first} + {more} more'**
  String categoriesMultiMore(String first, int more);

  /// Channel-list AppBar action: zap back to the previously played channel.
  ///
  /// In en, this message translates to:
  /// **'Last channel'**
  String get appBarLastChannel;

  /// Channel-list AppBar action label: Help & about.
  ///
  /// In en, this message translates to:
  /// **'Help'**
  String get appBarHelp;

  /// Channel-list AppBar action label: reload from the source.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get appBarRefresh;

  /// Tooltip of the channel-list Refresh action.
  ///
  /// In en, this message translates to:
  /// **'Refresh from source'**
  String get refreshFromSource;

  /// Snackbar on first Back press at the root screen.
  ///
  /// In en, this message translates to:
  /// **'Press Back again to exit'**
  String get pressBackAgainToExit;

  /// Snackbar when starting playback fails.
  ///
  /// In en, this message translates to:
  /// **'Could not play: {error}'**
  String playbackErrorPlay(String error);

  /// Snackbar when starting catch-up playback fails.
  ///
  /// In en, this message translates to:
  /// **'Could not play catch-up: {error}'**
  String playbackErrorCatchup(String error);

  /// Snackbar when opening media details fails.
  ///
  /// In en, this message translates to:
  /// **'Could not open: {error}'**
  String playbackErrorOpen(String error);

  /// Snackbar when opening catch-up with no cached programmes.
  ///
  /// In en, this message translates to:
  /// **'No catch-up guide cached for this channel yet'**
  String get catchupNoGuideCached;

  /// Live list status: number of channels shown (count is pre-formatted).
  ///
  /// In en, this message translates to:
  /// **'{count} channels'**
  String liveChannelsCount(String count);

  /// Status suffix: shown from cache, last synced at {ago}.
  ///
  /// In en, this message translates to:
  /// **' · cached, synced {ago}'**
  String liveStatusCachedSynced(String ago);

  /// Status suffix: last synced at {ago}.
  ///
  /// In en, this message translates to:
  /// **' · synced {ago}'**
  String liveStatusSynced(String ago);

  /// Live list status suffix: EPG is refreshing.
  ///
  /// In en, this message translates to:
  /// **' · updating guide…'**
  String get liveStatusUpdatingGuide;

  /// Live list status suffix: EPG refresh failed.
  ///
  /// In en, this message translates to:
  /// **' · guide unavailable'**
  String get liveStatusGuideUnavailable;

  /// Lower-case noun used inside media status sentences.
  ///
  /// In en, this message translates to:
  /// **'movies'**
  String get mediaNounMovies;

  /// Lower-case noun used inside media status sentences.
  ///
  /// In en, this message translates to:
  /// **'series'**
  String get mediaNounSeries;

  /// Media status while searching: number of hits.
  ///
  /// In en, this message translates to:
  /// **'Found {count} {noun}'**
  String mediaStatusFound(String count, String noun);

  /// Media status: shown items out of the loaded total.
  ///
  /// In en, this message translates to:
  /// **'Showing {count} of {total} {noun}'**
  String mediaStatusShowingOf(String count, String total, String noun);

  /// Media status: number of items shown.
  ///
  /// In en, this message translates to:
  /// **'Showing {count} {noun}'**
  String mediaStatusShowing(String count, String noun);

  /// Media status suffix: category is Favorites.
  ///
  /// In en, this message translates to:
  /// **' in Favorites'**
  String get mediaStatusInFavorites;

  /// Media status suffix: named category.
  ///
  /// In en, this message translates to:
  /// **' in {category}'**
  String mediaStatusInCategory(String category);

  /// Media status suffix: watched titles are hidden.
  ///
  /// In en, this message translates to:
  /// **' · watched hidden'**
  String get mediaStatusWatchedHidden;

  /// Media status suffix: explicit TV paging position.
  ///
  /// In en, this message translates to:
  /// **' · pages {loaded}/{total}'**
  String mediaStatusPages(int loaded, int total);

  /// Media status while a provider search runs.
  ///
  /// In en, this message translates to:
  /// **'Searching provider...'**
  String get mediaSearchingProvider;

  /// Media status while metadata enrichment runs with progress.
  ///
  /// In en, this message translates to:
  /// **'Refreshing metadata {done}/{total} · press stop to cancel'**
  String mediaRefreshingProgress(String done, String total);

  /// Media status while metadata enrichment runs.
  ///
  /// In en, this message translates to:
  /// **'Refreshing metadata · press stop to cancel'**
  String get mediaRefreshing;

  /// Tooltip: stop metadata enrichment.
  ///
  /// In en, this message translates to:
  /// **'Cancel metadata refresh'**
  String get mediaCancelMetadataRefresh;

  /// Tooltip: enrich displayed items.
  ///
  /// In en, this message translates to:
  /// **'Refresh displayed metadata'**
  String get mediaRefreshDisplayedMetadata;

  /// Tooltip: jump to the first unwatched movie.
  ///
  /// In en, this message translates to:
  /// **'Jump to first unwatched'**
  String get mediaJumpToFirstUnwatched;

  /// Tooltip: reveal watched movies.
  ///
  /// In en, this message translates to:
  /// **'Show watched movies'**
  String get mediaShowWatchedMovies;

  /// Tooltip: hide watched movies.
  ///
  /// In en, this message translates to:
  /// **'Hide watched movies'**
  String get mediaHideWatchedMovies;

  /// Search field hint on the live tab.
  ///
  /// In en, this message translates to:
  /// **'Search channels'**
  String get searchChannels;

  /// Search field hint on the movies tab.
  ///
  /// In en, this message translates to:
  /// **'Search movies'**
  String get searchMovies;

  /// Search field hint on the series tab.
  ///
  /// In en, this message translates to:
  /// **'Search series'**
  String get searchSeries;

  /// Player transport button: pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get playerPause;

  /// Player transport button: play.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get playerPlay;

  /// Player button / semantics label: previous entry.
  ///
  /// In en, this message translates to:
  /// **'Previous'**
  String get playerPrevious;

  /// Player button / semantics label: next entry.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get playerNext;

  /// Player button tooltip with keyboard shortcut: previous entry.
  ///
  /// In en, this message translates to:
  /// **'Previous (PgUp)'**
  String get playerPreviousWithKey;

  /// Player button tooltip with keyboard shortcut: next entry.
  ///
  /// In en, this message translates to:
  /// **'Next (PgDown)'**
  String get playerNextWithKey;

  /// Player volume button: mute.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get playerMute;

  /// Mini-player button: return to the full player.
  ///
  /// In en, this message translates to:
  /// **'Back to player'**
  String get playerBackToPlayer;

  /// Mini-player button semantics: return to fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Back to player, fullscreen'**
  String get playerBackToPlayerFullscreen;

  /// Mini-player button: close the application.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get playerClose;

  /// Mini-player button semantics: close the application.
  ///
  /// In en, this message translates to:
  /// **'Close application'**
  String get playerCloseApplication;

  /// Touch player top bar: exit playback.
  ///
  /// In en, this message translates to:
  /// **'Exit'**
  String get playerExit;

  /// Player top bar / error overlay: go back.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get playerBack;

  /// Player seek button: rewind by N seconds.
  ///
  /// In en, this message translates to:
  /// **'Back {seconds} seconds'**
  String playerBackSeconds(int seconds);

  /// Player seek button: forward by N seconds.
  ///
  /// In en, this message translates to:
  /// **'Forward {seconds} seconds'**
  String playerForwardSeconds(int seconds);

  /// Player toggle: random zapping.
  ///
  /// In en, this message translates to:
  /// **'Random zapping'**
  String get playerRandomZapping;

  /// Player toggle tooltip with shortcut: random zapping.
  ///
  /// In en, this message translates to:
  /// **'Random zapping (Ctrl+R)'**
  String get playerRandomZappingKey;

  /// Player toggle: auto-switch channels.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch channels'**
  String get playerAutoSwitch;

  /// Player toggle tooltip with shortcut: auto-switch channels.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch channels (Ctrl+Z)'**
  String get playerAutoSwitchKey;

  /// Player button: open the in-player quick list.
  ///
  /// In en, this message translates to:
  /// **'Channel list'**
  String get playerChannelList;

  /// Player button tooltip with shortcut: channel list.
  ///
  /// In en, this message translates to:
  /// **'Channel list (G)'**
  String get playerChannelListKey;

  /// Player button: jump to the live edge.
  ///
  /// In en, this message translates to:
  /// **'Go to live'**
  String get playerGoToLive;

  /// Player button: add to favorites.
  ///
  /// In en, this message translates to:
  /// **'Add favorite'**
  String get playerAddFavorite;

  /// Player button: remove from favorites.
  ///
  /// In en, this message translates to:
  /// **'Remove favorite'**
  String get playerRemoveFavorite;

  /// Player button and info card title: stream information.
  ///
  /// In en, this message translates to:
  /// **'Stream information'**
  String get playerStreamInfo;

  /// Player button: picture in picture.
  ///
  /// In en, this message translates to:
  /// **'Picture in picture'**
  String get playerPictureInPicture;

  /// Player button tooltip with shortcut: picture in picture.
  ///
  /// In en, this message translates to:
  /// **'Picture in picture (P)'**
  String get playerPictureInPictureKey;

  /// Player button tooltip with shortcut: leave fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Leave fullscreen (F)'**
  String get playerLeaveFullscreenKey;

  /// Player button tooltip with shortcut: enter fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Fullscreen (F)'**
  String get playerFullscreenKey;

  /// Player live EPG strip: next programme line.
  ///
  /// In en, this message translates to:
  /// **'Next · {range} · {title}'**
  String playerEpgNextStrip(String range, String title);

  /// Top bar programme line suffix: next programme.
  ///
  /// In en, this message translates to:
  /// **'  •  Next {start} – {stop} · {title}'**
  String playerProgrammeNextLine(String start, String stop, String title);

  /// Quick list empty state when no label was supplied.
  ///
  /// In en, this message translates to:
  /// **'Nothing here'**
  String get playerNothingHere;

  /// Player menu tooltip/label: audio track.
  ///
  /// In en, this message translates to:
  /// **'Audio track'**
  String get playerAudioTrack;

  /// Player menu tooltip/label: subtitles.
  ///
  /// In en, this message translates to:
  /// **'Subtitles'**
  String get playerSubtitles;

  /// Player menu tooltip/label: playback speed.
  ///
  /// In en, this message translates to:
  /// **'Playback speed'**
  String get playerPlaybackSpeed;

  /// Playback speed menu entry: 1.0x.
  ///
  /// In en, this message translates to:
  /// **'Normal (1.0×)'**
  String get playerSpeedNormal;

  /// Stream information row label: resolution.
  ///
  /// In en, this message translates to:
  /// **'Resolution'**
  String get playerInfoResolution;

  /// Stream information row label: dynamic range.
  ///
  /// In en, this message translates to:
  /// **'Dynamic range'**
  String get playerInfoDynamicRange;

  /// Stream information row label: video codec.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get playerInfoVideo;

  /// Stream information row label: audio codec.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get playerInfoAudio;

  /// Stream information row label: frame rate.
  ///
  /// In en, this message translates to:
  /// **'Frame rate'**
  String get playerInfoFrameRate;

  /// Aspect ratio button tooltip: a per-channel pin is active.
  ///
  /// In en, this message translates to:
  /// **'Pinned for this channel — hold for the menu'**
  String get playerAspectPinnedTooltip;

  /// Aspect ratio button tooltip: short press cycles, long press opens pin menu.
  ///
  /// In en, this message translates to:
  /// **'Cycle aspect ratio — hold to pin one to this channel'**
  String get playerAspectCycleTooltip;

  /// Aspect ratio button accessibility label when pinned.
  ///
  /// In en, this message translates to:
  /// **'Aspect ratio, {label}, pinned'**
  String playerAspectSemanticsPinned(String label);

  /// Aspect ratio button accessibility label.
  ///
  /// In en, this message translates to:
  /// **'Aspect ratio, {label}'**
  String playerAspectSemantics(String label);

  /// Aspect ratio menu entry: drop the per-channel pin.
  ///
  /// In en, this message translates to:
  /// **'Use global'**
  String get playerAspectUseGlobal;

  /// Aspect mode label: fit inside the frame.
  ///
  /// In en, this message translates to:
  /// **'Fit'**
  String get aspectFit;

  /// Aspect mode label: fill the frame keeping shape.
  ///
  /// In en, this message translates to:
  /// **'Fill'**
  String get aspectFill;

  /// Aspect mode label: stretch to fill the frame.
  ///
  /// In en, this message translates to:
  /// **'Stretch'**
  String get aspectStretch;

  /// Subtitle track: automatic selection.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get playerSubtitleAuto;

  /// Subtitle track: subtitles off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get playerSubtitleOff;

  /// Subtitle track fallback label when no title or language is known.
  ///
  /// In en, this message translates to:
  /// **'Subtitle {id}'**
  String playerSubtitleFallback(String id);

  /// Track codec fallback when the codec is not reported.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get playerCodecUnknown;

  /// Player reconnect chip.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting…'**
  String get playerReconnecting;

  /// Player error overlay: ignore and move to the next item.
  ///
  /// In en, this message translates to:
  /// **'Ignore'**
  String get playerErrorIgnore;

  /// Player error overlay: retry playback.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get playerErrorRetry;

  /// Player top bar live badge.
  ///
  /// In en, this message translates to:
  /// **'LIVE'**
  String get playerLiveBadge;

  /// Default heading of the in-player channel range.
  ///
  /// In en, this message translates to:
  /// **'Channels'**
  String get zapRangeChannels;

  /// Zap banner message: random zapping enabled.
  ///
  /// In en, this message translates to:
  /// **'Random zapping on'**
  String get zapRandomOn;

  /// Zap banner message: random zapping disabled.
  ///
  /// In en, this message translates to:
  /// **'Random zapping off'**
  String get zapRandomOff;

  /// Zap banner message: auto-switch pace changed.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch every {seconds}s'**
  String zapAutoSwitchEvery(int seconds);

  /// Zap banner message: chosen category has no channels.
  ///
  /// In en, this message translates to:
  /// **'No channels in {category}'**
  String zapNoChannelsIn(String category);

  /// Quick list empty state: categories.
  ///
  /// In en, this message translates to:
  /// **'No categories'**
  String get zapNoCategories;

  /// Quick list empty state: schedule.
  ///
  /// In en, this message translates to:
  /// **'No guide for today'**
  String get zapNoGuideForToday;

  /// Quick list programme badge: airing now.
  ///
  /// In en, this message translates to:
  /// **'ON NOW'**
  String get zapOnNow;

  /// Quick list programme badge: available via catch-up.
  ///
  /// In en, this message translates to:
  /// **'CATCH-UP'**
  String get zapCatchup;

  /// Zap banner message: auto-switch enabled.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch on · {seconds}s'**
  String zapAutoSwitchOn(int seconds);

  /// Zap banner message: auto-switch disabled.
  ///
  /// In en, this message translates to:
  /// **'Auto-switch off'**
  String get zapAutoSwitchOff;

  /// Auto-switch chip: remaining seconds.
  ///
  /// In en, this message translates to:
  /// **'{seconds}s'**
  String zapCountdown(int seconds);

  /// Auto-switch chip: held while switching channels.
  ///
  /// In en, this message translates to:
  /// **'{period} s · switching'**
  String zapHoldSwitching(int period);

  /// Auto-switch chip: held while the quick list is open.
  ///
  /// In en, this message translates to:
  /// **'{period} s · list open'**
  String zapHoldQuickList(int period);

  /// Auto-switch chip: held because there is only one channel.
  ///
  /// In en, this message translates to:
  /// **'{period} s · one channel'**
  String zapHoldOneChannel(int period);

  /// Auto-switch chip: held because the app is hidden in the tray.
  ///
  /// In en, this message translates to:
  /// **'{period} s · hidden'**
  String zapHoldHidden(int period);

  /// Player controls screen: first group heading.
  ///
  /// In en, this message translates to:
  /// **'Transport'**
  String get playerControlsGroupTransport;

  /// Player controls screen: second group heading.
  ///
  /// In en, this message translates to:
  /// **'Buttons'**
  String get playerControlsGroupButtons;

  /// Player controls screen: footer note.
  ///
  /// In en, this message translates to:
  /// **'Play/pause is always shown: it is the one control whose absence would leave nothing to press.'**
  String get playerControlsFooter;

  /// Player controls screen row title: previous/next buttons.
  ///
  /// In en, this message translates to:
  /// **'Previous / Next'**
  String get playerControlPrevNext;

  /// Player controls screen row title: seek buttons with the configured step.
  ///
  /// In en, this message translates to:
  /// **'Back / forward {step} s'**
  String playerControlSeek(int step);

  /// Player controls screen row title: mute button.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get playerControlMute;

  /// Player controls screen row title: volume slider.
  ///
  /// In en, this message translates to:
  /// **'Volume bar'**
  String get playerControlVolume;

  /// Player controls screen row title: channel-list button.
  ///
  /// In en, this message translates to:
  /// **'Channel list'**
  String get playerControlQuickList;

  /// Player controls screen row title: TV guide button.
  ///
  /// In en, this message translates to:
  /// **'TV guide'**
  String get playerControlGuide;

  /// Player controls screen row title: favorite star.
  ///
  /// In en, this message translates to:
  /// **'Favorite'**
  String get playerControlFavorite;

  /// Player controls screen row title: subtitles menu.
  ///
  /// In en, this message translates to:
  /// **'Subtitles'**
  String get playerControlSubtitles;

  /// Player controls screen row title: aspect-ratio chip.
  ///
  /// In en, this message translates to:
  /// **'Aspect ratio'**
  String get playerControlAspect;

  /// Player controls screen row title: picture-in-picture button.
  ///
  /// In en, this message translates to:
  /// **'Picture in picture'**
  String get playerControlPip;

  /// Player controls screen row title: stream information button.
  ///
  /// In en, this message translates to:
  /// **'Stream info'**
  String get playerControlInfo;

  /// Player controls screen row description: previous/next.
  ///
  /// In en, this message translates to:
  /// **'Step to the previous or next channel (or film) from the player.'**
  String get playerControlSubPrevNext;

  /// Player controls screen row description: seek buttons.
  ///
  /// In en, this message translates to:
  /// **'The -{step} s and +{step} s buttons. Films and episodes only — live has no position to seek. Change the step under \"VOD seek step\".'**
  String playerControlSubSeek(int step);

  /// Player controls screen row description: mute.
  ///
  /// In en, this message translates to:
  /// **'The mute button.'**
  String get playerControlSubMute;

  /// Player controls screen row description: volume slider.
  ///
  /// In en, this message translates to:
  /// **'The volume slider beside mute. The phone\'s own volume keys keep working either way.'**
  String get playerControlSubVolume;

  /// Player controls screen row description: channel list.
  ///
  /// In en, this message translates to:
  /// **'The channel-list button for a live session, where a controller exists.'**
  String get playerControlSubQuickList;

  /// Player controls screen row description: TV guide.
  ///
  /// In en, this message translates to:
  /// **'The calendar button in a live session. It opens the TV guide on the channel you are watching; holding a finger on the picture does the same thing, so the button can be hidden without losing the guide.'**
  String get playerControlSubGuide;

  /// Player controls screen row description: favorite.
  ///
  /// In en, this message translates to:
  /// **'The favorite star on a live channel.'**
  String get playerControlSubFavorite;

  /// Player controls screen row description: subtitles.
  ///
  /// In en, this message translates to:
  /// **'The subtitle menu, when the stream carries a subtitle track.'**
  String get playerControlSubSubtitles;

  /// Player controls screen row description: aspect ratio.
  ///
  /// In en, this message translates to:
  /// **'The aspect-ratio chip.'**
  String get playerControlSubAspect;

  /// Player controls screen row description: picture in picture.
  ///
  /// In en, this message translates to:
  /// **'The picture-in-picture button, where the device has it.'**
  String get playerControlSubPip;

  /// Player controls screen row description: stream information.
  ///
  /// In en, this message translates to:
  /// **'The stream-information button.'**
  String get playerControlSubInfo;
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
