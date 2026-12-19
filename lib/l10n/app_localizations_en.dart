// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'IPTV Player';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsLanguageSubtitle =>
      'Follow the device language, or force English or Russian. Applies to the whole app immediately.';

  @override
  String get languageSystem => 'System';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageRussian => 'Русский';

  @override
  String get commonOn => 'On';

  @override
  String get commonOff => 'Off';

  @override
  String get commonSave => 'Save';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get askProfileTitle => 'Ask for a profile at startup';

  @override
  String get askProfileSubtitle =>
      'Off opens the last used profile straight away. A profile protected by a PIN still asks for it.';

  @override
  String get closeToTrayTitle => 'Close to tray';

  @override
  String get closeToTraySubtitle =>
      'Closing the window hides it to the tray instead of quitting. Quit from the tray icon menu, or the in-app exit.';

  @override
  String get randomZappingTitle => 'Random zapping';

  @override
  String get randomZappingSubtitle =>
      'Zapping and the auto-switch timer pick a random channel instead of the next one.';

  @override
  String get alwaysOnTopTitle => 'Always on top in fullscreen';

  @override
  String get alwaysOnTopSubtitle =>
      'While fullscreen playback is active, the window stays above other windows. The windowed preview stays normal.';

  @override
  String get rememberPlacementTitle => 'Remember window position and size';

  @override
  String get rememberPlacementSubtitle =>
      'Reopen the window where you left it. If the monitor it was on is gone, Windows decides where it opens instead.';

  @override
  String get cardShapeTitle => 'VOD and series card shape';

  @override
  String get cardShapeSubtitle =>
      'Portrait shows whole 2:3 posters; landscape crops them to a 16:9 band and fits far more titles on screen. Applies to the poster grid and to the list row artwork a phone shows instead. The Continue watching thumbnails stay landscape either way.';

  @override
  String get cardShapePortrait => 'Portrait';

  @override
  String get cardShapeLandscape => 'Landscape';

  @override
  String get movieQuickPlayTitle => 'Play movies immediately';

  @override
  String get movieQuickPlaySubtitle =>
      'Selecting a movie starts playback instead of opening its details sheet with a Play button. A saved resume point is still used. Series keep their details sheet.';

  @override
  String get autoPlayNextTitle => 'Auto-play the next video';

  @override
  String get autoPlayNextSubtitle =>
      'When a film or episode finishes, move on to the next one in the same list automatically. Live channels never finish, so this changes nothing there.';

  @override
  String get nextBehaviorTitle => 'Next video already watched';

  @override
  String get nextBehaviorSubtitle =>
      'What a title you have seen before does when playback moves on to it: resume a partly-watched one and skip a finished one, or always start it over. Applies to auto-play and to the Next button in the player.';

  @override
  String get nextBehaviorContinueSkip => 'Continue / skip';

  @override
  String get nextBehaviorStartOver => 'Start over';

  @override
  String get playerClockTitle => 'Clock in the player';

  @override
  String get playerClockSubtitle =>
      'Show the wall clock: in the player\'s top bar while the controls are up, and top-right over the picture once they fade, on every surface.';

  @override
  String get playbackTimeTitle => 'Playback time in the player';

  @override
  String get playbackTimeSubtitle =>
      'Show how far into a film or episode you are: in the control row beside the progress bar, and bottom-right over the picture once the controls fade. Live channels have no progress bar, so this changes nothing there.';

  @override
  String get seekStepTitle => 'VOD seek step';

  @override
  String get seekStepSubtitle =>
      'How far Left/Right on the progress bar, and the -/+ buttons beside it, move a film or episode. Live channels have no progress bar, so this changes nothing there.';

  @override
  String secondsShort(int seconds) {
    return '$seconds s';
  }

  @override
  String get channelNameTitle => 'Channel name in the player';

  @override
  String get channelNameSubtitle =>
      'Show the channel or title. When on, the name also stays on screen top-left while the controls are hidden, mirroring the clock top-right.';

  @override
  String get proxyTitle => 'Proxy';

  @override
  String get proxySubtitle =>
      'System follows this device\'s own proxy (the Wi-Fi network on a phone, Internet options on Windows). Custom uses the server below, Off connects directly. Artwork always tries a direct connection first and only falls back to this proxy. Video streams follow the three switches below, which need this mode to be on.';

  @override
  String get proxyModeSystem => 'System';

  @override
  String get proxyModeCustom => 'Custom';

  @override
  String get proxyModeOff => 'Off';

  @override
  String get proxyServerTitle => 'Proxy server';

  @override
  String get proxyServerSubtitle =>
      'Host and port for Custom mode, for example 192.168.1.4 and 8888. Saving an address also switches the mode above to Custom. The bypass list stays whatever the system proxy declares.';

  @override
  String get proxyHostLabel => 'Host';

  @override
  String get proxyPortLabel => 'Port';

  @override
  String get proxyErrorHost => 'Enter a host name or IP address.';

  @override
  String get proxyErrorPort => 'The port must be a number from 1 to 65535.';

  @override
  String streamProxyTitle(String kind) {
    return 'Streams through the proxy: $kind';
  }

  @override
  String get streamProxyLiveSubtitle =>
      'Fetch the channel stream itself through the proxy above. Off opens channels directly.';

  @override
  String get streamProxyMovieSubtitle =>
      'Fetch film streams through the proxy above. Off opens them directly.';

  @override
  String get streamProxySeriesSubtitle =>
      'Fetch episode streams through the proxy above. Off opens them directly.';

  @override
  String get kindLive => 'Live';

  @override
  String get kindMovies => 'Movies';

  @override
  String get kindSeries => 'Series';

  @override
  String get playerControlsTitle => 'Player controls';

  @override
  String get playerControlsSubtitle =>
      'Choose which buttons the player shows over the picture — including the TV guide. Play/pause always stays.';

  @override
  String get playerControlsAll => 'All';

  @override
  String playerControlsCount(int shown, int total) {
    return '$shown of $total';
  }

  @override
  String get doubleTapTitle => 'Double tap on the picture';

  @override
  String get doubleTapSubtitle =>
      'Double tap the left half for back / previous, the right half for forward / next. **Live channels always step** — this choice is for films and episodes: Previous/Next steps to the neighbouring title, Seek moves by the VOD seek step below.';

  @override
  String get doubleTapPrevNext => 'Previous / Next';

  @override
  String get doubleTapSeek => 'Seek';

  @override
  String get swipeSidesTitle => 'Volume and brightness swipes';

  @override
  String get swipeSidesSubtitle =>
      'A vertical swipe on the picture changes one level per side. Muting is still the button, and the brightness applies to this player only.';

  @override
  String get swipeVolumeLeft => 'Volume left';

  @override
  String get swipeBrightnessLeft => 'Brightness left';

  @override
  String get backgroundTitle => 'Keep running in the background';

  @override
  String get backgroundSubtitle =>
      'Android may stop a minimized app, and a restarted player loses the controls that come from the app (next/previous, random zapping, the pace menu). Allow iptvs to run without battery restrictions. On Samsung also check Device care → Battery → Background usage limits and Auto-launch.';

  @override
  String get backgroundAllowed => 'Allowed';

  @override
  String get backgroundNotAllowed => 'Not allowed';

  @override
  String get commonInstall => 'Install';

  @override
  String get commonLater => 'Later';

  @override
  String updateAvailableTitle(String version) {
    return 'Update available — $version';
  }

  @override
  String updateAvailableBody(String current, String version) {
    return 'You have $current. Version $version is available.';
  }

  @override
  String get updateSkipVersion => 'Skip this version';

  @override
  String get updateActionUpdate => 'Update';

  @override
  String get updateActionViewRelease => 'View release';

  @override
  String updateCheckFailed(String error) {
    return 'Update check failed: $error';
  }

  @override
  String get updateLatestVersion => 'You\'re on the latest version';

  @override
  String releaseCheckFailed(String error) {
    return 'Release check failed: $error';
  }

  @override
  String get releaseNotFound => 'No published release was found';

  @override
  String releaseOlderThanBuild(String version, String current) {
    return 'The latest release ($version) is older than this build ($current) — nothing to install.';
  }

  @override
  String installReleaseTitle(String version) {
    return 'Install release $version?';
  }

  @override
  String devReleaseBody(String current, String releaseVersion) {
    return 'This is a developer build ($current).\n\nIPTVS Player $releaseVersion is the published release. It is downloaded from GitHub and checked against its published size and SHA-256 before installation.';
  }

  @override
  String devReleaseAndroidSameId(String package) {
    return '\n\nOn Android this release carries the same application id ($package), so it installs over this build in place: one icon, and the app keeps its data. If Android refuses it because the two builds were signed with different keys, uninstall this build first.';
  }

  @override
  String devReleaseAndroidSeparate(String releasePackage, String buildPackage) {
    return '\n\nOn Android the release installs as a separate app ($releasePackage) beside this build ($buildPackage); uninstall this build afterwards if you no longer need it.';
  }

  @override
  String pendingUpdateTitle(String version) {
    return 'Update ready to install — $version';
  }

  @override
  String get pendingUpdateBody =>
      'The verified update is already downloaded. Continue installation without downloading it again?';

  @override
  String get cachedUpdateExpired =>
      'The cached update expired and must be downloaded again';

  @override
  String get updateAllowInstalls =>
      'Update ready — allow app installs to continue';

  @override
  String get updateDownloadedResume =>
      'Update downloaded — installation can be resumed';

  @override
  String get updateNeedsElevation =>
      'The update needs administrator approval — nothing was installed';

  @override
  String get updateRestarting => 'Updating — the app will restart…';

  @override
  String updateFailed(String error) {
    return 'Update failed: $error';
  }

  @override
  String get allowAppInstallsTitle => 'Allow app installs';

  @override
  String get allowAppInstallsBody =>
      'To update from within the app, allow iptvs to install apps in the next screen, then tap Update again. You can also download it from the releases page instead.';

  @override
  String get openInBrowser => 'Open in browser';

  @override
  String get openSettings => 'Open settings';

  @override
  String get downloadingUpdate => 'Downloading update';

  @override
  String get helpTitle => 'Help & about';

  @override
  String get helpOpenFailed => 'Could not open the web page.';

  @override
  String get helpAboutBody =>
      'IPTVS Player is a free, open-source player for the IPTV sources you already have access to. It ships no channels — bring your own Stalker portal, Xtream account, or M3U playlist, or try the built-in Demo (no account needed). Cloud sync is optional.';

  @override
  String get helpForkBody =>
      'This build is a fork of the original IPTVS Player, maintained at github.com/SNBogdanov/iptvs. The original project lives at github.com/GCHOfficial/iptvs. Please report problems with this build in the fork, not upstream.';

  @override
  String get helpUpdatesHeading => 'Updates';

  @override
  String get helpSupportTitle => 'Support';

  @override
  String get helpSupportSubtitle => 'Troubleshooting and contact information';

  @override
  String get helpKnowledgeBaseTitle => 'Knowledge base';

  @override
  String get helpKnowledgeBaseSubtitle =>
      'Guides for setup, pairing, and the TV remote';

  @override
  String get helpForkLinkTitle => 'This fork on GitHub';

  @override
  String get helpForkLinkSubtitle =>
      'Source code and issue tracker for this build';

  @override
  String get helpOriginalTitle => 'Original project';

  @override
  String get helpOriginalSubtitle =>
      'Upstream IPTVS Player, which this fork is based on';

  @override
  String get helpPrivacyTitle => 'Privacy policy';

  @override
  String get helpPrivacySubtitle => 'What the app stores and sends';

  @override
  String get helpDeleteCloudTitle => 'Delete cloud account';

  @override
  String get helpDeleteCloudSubtitle =>
      'Permanently remove an optional panel account and its cloud data';

  @override
  String helpLinkSemantics(String title, String subtitle) {
    return '$title. $subtitle. Opens in your browser.';
  }

  @override
  String get updateTrackTitle => 'GitHub update track';

  @override
  String get updateTrackBody =>
      'Stable receives normal releases. Beta also receives signed GitHub prereleases intended for testing. Switching back to Stable never downgrades the app; it waits for a newer stable release.';

  @override
  String get updateTrackStable => 'Stable';

  @override
  String get updateTrackBeta => 'Beta';

  @override
  String get helpCheckUpdates => 'Check for updates';

  @override
  String get helpCurrentVersion => 'Current version';

  @override
  String helpVersion(String version) {
    return 'Version $version';
  }

  @override
  String get helpReturnToRelease => 'Return to release';

  @override
  String get helpReturnToReleaseSubtitle =>
      'Developer build — install the published release';

  @override
  String get profileHintDpad => 'Use D-pad to choose a profile';

  @override
  String get profileHintChoose => 'Choose a profile to continue';

  @override
  String get profileWhoWatching => 'Who\'s watching?';

  @override
  String get profileSelectContinue => 'Select a profile to continue';

  @override
  String get profileAdd => 'Add profile';

  @override
  String get profileNewTitle => 'New profile';

  @override
  String get profileNameLabel => 'Profile name';

  @override
  String get profileNameHint => 'e.g. Living room';

  @override
  String get profileCreate => 'Create';

  @override
  String get profileCloudDefaultName => 'Cloud profile';

  @override
  String get profileDefaultName => 'Profile';

  @override
  String get profileLinkCloud => 'Link to cloud account';

  @override
  String get profileConnectCloud => 'Connect cloud sync';

  @override
  String get profileManage => 'Manage profiles';

  @override
  String get profileDone => 'Done';

  @override
  String get profileSkip => 'Skip';

  @override
  String get profileChangePin => 'Change PIN';

  @override
  String get profileSetPin => 'Set a PIN';

  @override
  String get profileRemovePin => 'Remove PIN';

  @override
  String get profileDelete => 'Delete profile';

  @override
  String get profileDeleteTitle => 'Delete profile?';

  @override
  String profileDeleteBody(String name) {
    return 'Delete “$name”? This cannot be undone.';
  }

  @override
  String get profileDeleteConfirm => 'Delete';

  @override
  String profileSwitchTitle(String name) {
    return 'Switch to $name?';
  }

  @override
  String profileSwitchSummary(
    int added,
    int removed,
    int kept,
    String activeSource,
    String metadataState,
    int managed,
  ) {
    String _temp0 = intl.Intl.pluralLogic(
      added,
      locale: localeName,
      other: '$added sources',
      one: '1 source',
    );
    return '$_temp0 will be added, $removed removed, and $kept kept.\nActive source: $activeSource.\nMetadata settings: $metadataState.\nCloud-managed sources: $managed.';
  }

  @override
  String get profileSwitchCloudPull =>
      '\nThe latest panel state will then be pulled.';

  @override
  String get profileSwitchActiveNone => 'none';

  @override
  String get profileSwitchMetadataReplaced => 'replaced';

  @override
  String get profileSwitchMetadataUnchanged => 'unchanged';

  @override
  String get profileSwitchButton => 'Switch profile';

  @override
  String get profileMenuChange => 'Change profile';

  @override
  String get profileMenuCloudSync => 'Cloud sync';

  @override
  String get pinTitleSet => 'Set a PIN';

  @override
  String get pinTitleConfirm => 'Confirm the PIN';

  @override
  String get pinWrong => 'Wrong PIN. Try again.';

  @override
  String get pinMismatch => 'Those did not match. Start again.';

  @override
  String get pinUnreadable =>
      'This profile’s PIN was set by a newer version of the app. Update to open it.';

  @override
  String pinCooling(int seconds) {
    return 'Too many attempts. Try again in $seconds s.';
  }

  @override
  String get pinEnterPrompt => 'Enter the PIN for this profile.';

  @override
  String pinChoosePrompt(int digits, String name) {
    return 'Choose a $digits-digit PIN for “$name”.';
  }

  @override
  String get pinConfirmPrompt => 'Enter it once more to confirm.';

  @override
  String get pinTypeKeyboard => 'Type the digits on your keyboard.';

  @override
  String pinDigitsEntered(int filled, int total) {
    return '$filled of $total digits entered';
  }

  @override
  String get pinBackspace => 'Delete';

  @override
  String get commonDelete => 'Delete';

  @override
  String get sourcesTitle => 'Sources';

  @override
  String get sourcesProfiles => 'Profiles';

  @override
  String get sourcesMetadata => 'Metadata';

  @override
  String get sourcesMetadataTooltip => 'Posters, ratings and descriptions';

  @override
  String get sourcesPrivacySupport => 'Privacy & support';

  @override
  String get sourcesAdd => 'Add source';

  @override
  String get sourcesEditTitle => 'Edit source';

  @override
  String get sourcesEmpty => 'No sources yet — add one';

  @override
  String get sourcesDeleteTitle => 'Delete source?';

  @override
  String sourcesDeleteBody(String label) {
    return 'Remove \"$label\"?';
  }

  @override
  String get sourcesMissingCredentials =>
      'This source is missing its credentials. Unlock this profile in the panel (or edit the source) before activating it.';

  @override
  String get sourcesMoveUp => 'Move up';

  @override
  String get sourcesMoveDown => 'Move down';

  @override
  String get sourcesEdit => 'Edit';

  @override
  String get sourcesActive => 'ACTIVE';

  @override
  String get sourcesNeedsAttention =>
      'Needs attention — credentials locked. Unlock in the panel.';

  @override
  String get sourcesDemoStreams => 'Demo streams';

  @override
  String sourcesCatchupSupported(String mode) {
    return 'Catch-up $mode';
  }

  @override
  String get sourcesCatchupUnavailable => 'Catch-up unavailable';

  @override
  String get sourcesCatchupPlaylist => 'Catch-up playlist-dependent';

  @override
  String get sourcesEpgSupported => 'EPG supported';

  @override
  String get sourcesEpgUnavailable => 'EPG unavailable';

  @override
  String get sourcesEpgPlaylist => 'EPG playlist-dependent';

  @override
  String get sourcesResolutionProvider => 'Resolution provider-defined';

  @override
  String get sourcesResolutionPlaylist => 'Resolution playlist-defined';

  @override
  String get sourcesResolutionFixed => 'Resolution fixed';

  @override
  String get sourcesResolutionUnknown => 'Resolution unknown';

  @override
  String get sourcesExpiryUnavailable => 'Expiry unavailable';

  @override
  String get sourcesExpiryUnknown => 'Expiry unknown';

  @override
  String get sourcesUnlimited => 'Unlimited';

  @override
  String sourcesExpiredOn(String date) {
    return 'Expired $date';
  }

  @override
  String sourcesExpiresOn(String date) {
    return 'Expires $date';
  }

  @override
  String get sourcesTypeLabel => 'Type';

  @override
  String get sourcesLabelOptional => 'Label (optional)';

  @override
  String get sourcesLabelHint => 'e.g. Living room IPTV';

  @override
  String get sourceFieldPortal => 'Portal URL';

  @override
  String get sourceFieldMac => 'MAC address';

  @override
  String get sourceFieldHost => 'Host';

  @override
  String get sourceFieldUsername => 'Username';

  @override
  String get sourceFieldPassword => 'Password';

  @override
  String get sourceFieldPlaylist => 'Playlist URL';

  @override
  String get sourceFieldEpg => 'EPG / XMLTV URL (optional)';

  @override
  String get sourceFieldUserAgent => 'User-Agent (optional)';

  @override
  String sourceFieldRequired(String label) {
    return '$label is required';
  }

  @override
  String get sourceFieldInvalidUrl =>
      'Enter a valid URL starting with http:// or https://';

  @override
  String get sourcesSaving => 'Saving';

  @override
  String get sourcesSave => 'Save source';

  @override
  String get metadataTitle => 'Metadata';

  @override
  String get metadataProviderTitle => 'Metadata provider';

  @override
  String get metadataProviderBody =>
      'Pick the preferred poster/details provider. The other configured visual provider is used as fallback; MDBList adds ratings when possible.';

  @override
  String get metadataTmdbLabel => 'TMDB API credential';

  @override
  String get metadataTmdbHint => 'Paste a v3 API key or v4 Read Access Token';

  @override
  String get metadataTvdbLabel => 'TVDB API key';

  @override
  String get metadataTvdbHint =>
      'Used as preferred or fallback visual provider';

  @override
  String get metadataTvdbPinLabel => 'TVDB PIN';

  @override
  String get metadataTvdbPinHint => 'Optional user-supported key PIN';

  @override
  String get metadataMdbListLabel => 'MDBList API key';

  @override
  String get metadataMdbListHint => 'Optional ratings enrichment';

  @override
  String get metadataChangesApply =>
      'Changes apply after returning to the library.';

  @override
  String get metadataAutoEnrichTitle => 'Auto-enrich loaded lists';

  @override
  String get metadataAutoEnrichSubtitle =>
      'Fetch metadata in the background after movies or series load.';

  @override
  String get metadataClearCache => 'Clear metadata cache';

  @override
  String get metadataResetDisplay => 'Reset enriched display';

  @override
  String get metadataClearTitle => 'Clear metadata cache?';

  @override
  String get metadataClearBody =>
      'This removes cached external metadata. Refresh the source afterward if you want provider titles/posters restored before re-enrichment.';

  @override
  String get metadataClearConfirm => 'Clear';

  @override
  String get metadataClearedSnack => 'Metadata cache cleared';

  @override
  String get metadataSavedSnack => 'Metadata settings saved';

  @override
  String get metadataResetTitle => 'Reset enriched display?';

  @override
  String get metadataResetBody =>
      'This clears external metadata and restores cached movie/series display fields from source-provided data where possible.';

  @override
  String get metadataResetConfirm => 'Reset';

  @override
  String get metadataResetSnack => 'Metadata display reset';

  @override
  String get metadataSave => 'Save';

  @override
  String sourceSettingsTitle(String name) {
    return '$name · settings';
  }

  @override
  String get sourceSettingsAtLeastOneSection =>
      'At least one section has to stay visible';

  @override
  String get sourceSettingsEpgSaved =>
      'EPG guides saved — applied on next reload';

  @override
  String get sourceSettingsCatchupSaved => 'Catch-up overrides saved';

  @override
  String get sourceSettingsUpgradeFailed =>
      'Couldn\'t reach an Xtream panel at that address — the source is unchanged.';

  @override
  String get sourceSettingsUpgradeDone =>
      'Upgraded to Xtream. Movies and Series are now available — push to the cloud panel to keep it across your devices.';

  @override
  String get sourceSettingsCategoriesHint =>
      'Turn categories off to hide them — and everything in them — from browsing for this source.';

  @override
  String get sourceSettingsSearchCategories => 'Search categories';

  @override
  String get sourceSettingsShowAll => 'Show all';

  @override
  String get sourceSettingsHideAll => 'Hide all';

  @override
  String get sourceSettingsSectionsHeading => 'Sections';

  @override
  String get sourceSettingsSectionsHint =>
      'Which sections this source offers. A hidden section is skipped entirely — its tab, its catalogue and, for Live, its preview pane. At least one has to stay.';

  @override
  String get sourceSettingsLiveSection => 'Live section';

  @override
  String get sourceSettingsMoviesSection => 'Movies section';

  @override
  String get sourceSettingsSeriesSection => 'Series section';

  @override
  String get sourceSettingsLiveSectionHint =>
      'Live channels, their categories and the preview pane.';

  @override
  String get sourceSettingsMoviesSectionHint =>
      'The Movies tab and its catalogue.';

  @override
  String get sourceSettingsSeriesSectionHint =>
      'The Series tab and its catalogue.';

  @override
  String sourceSettingsTileTitle(String label, String state) {
    return '$label: $state';
  }

  @override
  String sourceSettingsToggleSemantics(
    String label,
    String state,
    String hint,
    String next,
  ) {
    return '$label: $state. $hint Activate to turn it $next.';
  }

  @override
  String get stateLowerOn => 'on';

  @override
  String get stateLowerOff => 'off';

  @override
  String get sourceSettingsResumeTitle => 'Resume last channel';

  @override
  String get sourceSettingsResumeHint =>
      'When this app starts, put the cursor back on the channel this device was last watching and show its preview. Off starts the channel list as usual.';

  @override
  String get sourceSettingsOnStartHeading => 'On start';

  @override
  String get sourceSettingsDwellTitle => 'Auto-switch dwell';

  @override
  String get sourceSettingsDwellHint =>
      'How long each channel stays on screen when auto-switching. No shortcut acts on this yet.';

  @override
  String sourceSettingsDwellSemantics(String value, String hint) {
    return 'Auto-switch dwell: $value. $hint Activate to change.';
  }

  @override
  String get dwellVeryFastHint =>
      'Very fast. Each channel is barely on screen.';

  @override
  String get dwellDefaultHint =>
      'Default. Long enough to see what a channel is.';

  @override
  String get dwellRelaxedHint =>
      'A relaxed pace, for browsing rather than skimming.';

  @override
  String get dwellSlowHint =>
      'Slow. Good for leaving a wall of channels running.';

  @override
  String get dwellVerySlowHint => 'Very slow. Longest of the options.';

  @override
  String get sourceSettingsRefreshTitle => 'Catalogue refresh';

  @override
  String get sourceSettingsRefreshHint =>
      'How often new channels and VOD titles are fetched in the background. The TV guide keeps its own schedule. Activate to change.';

  @override
  String sourceSettingsRefreshSemantics(String value, String hint) {
    return 'Catalogue refresh: $value. $hint';
  }

  @override
  String get refreshAtStartup => 'At startup';

  @override
  String get refreshEvery6Hours => 'Every 6 hours';

  @override
  String get refreshEvery12Hours => 'Every 12 hours';

  @override
  String get refreshEvery24Hours => 'Every 24 hours';

  @override
  String get refreshEvery48Hours => 'Every 48 hours';

  @override
  String get sourceSettingsBufferTitle => 'Playback buffer';

  @override
  String sourceSettingsBufferValue(String value) {
    return 'Buffer size: $value';
  }

  @override
  String sourceSettingsBufferSemantics(String label, String hint) {
    return 'Playback buffer: $label. $hint Activate to change.';
  }

  @override
  String get bufferSmall => 'Small';

  @override
  String get bufferNormal => 'Normal';

  @override
  String get bufferLarge => 'Large';

  @override
  String get bufferExtraLarge => 'Extra large';

  @override
  String get bufferSmallHint =>
      'Playback starts slightly faster, but a brief network hiccup is more likely to interrupt it.';

  @override
  String get bufferNormalHint => 'Balanced. Use this unless playback stutters.';

  @override
  String get bufferLargeHint =>
      'Rides out an unsteady connection. Uses more memory; it cannot help if the connection is simply too slow.';

  @override
  String get bufferExtraLargeHint =>
      'The deepest buffer available. Uses noticeably more memory, and it still cannot help a connection that never gets ahead, or a provider that drops the stream on a timer.';

  @override
  String get sourceSettingsChannelSwitchingHeading => 'Channel switching';

  @override
  String get sourceSettingsMetadataHeading => 'Metadata';

  @override
  String get sourceSettingsEnrichTitle => 'Metadata enrichment';

  @override
  String get sourceSettingsEnrichHint =>
      'Enrich movies and series with posters, descriptions and ratings from TMDB/TVDB. Off shows this source exactly as the provider lists it.';

  @override
  String get sourceSettingsAdvancedCatchup => 'Advanced catch-up';

  @override
  String get sourceSettingsAdvancedCatchupHint =>
      'Leave these empty to use provider values. A fixed offset takes precedence over the timezone.';

  @override
  String get sourceSettingsTimezoneLabel => 'Provider timezone';

  @override
  String get sourceSettingsTimezoneHint => 'Europe/London or UTC';

  @override
  String get sourceSettingsOffsetLabel => 'Fixed offset in minutes';

  @override
  String get sourceSettingsOffsetHint => 'e.g. 120';

  @override
  String get sourceSettingsDaysLabel => 'Maximum archive days';

  @override
  String get sourceSettingsDaysHint => 'e.g. 7';

  @override
  String get sourceSettingsSaveCatchup => 'Save catch-up overrides';

  @override
  String get catchupErrTimezone =>
      'Use an IANA timezone such as Europe/London, UTC, or a fixed offset.';

  @override
  String get catchupErrOffset =>
      'Fixed offset must be minutes between -840 and 840.';

  @override
  String get catchupErrDays => 'Archive window must be between 1 and 365 days.';

  @override
  String get sourceSettingsEpgGuidesHeading => 'EPG guides';

  @override
  String get sourceSettingsEpgGuidesHint =>
      'Extra XMLTV guides, used in order to fill in channels the guide above them does not cover. A channel is only ever served by one guide.';

  @override
  String get builtInGuideXtream => 'The panel\'s own guide (xmltv.php)';

  @override
  String get builtInGuideStalker => 'The portal\'s own guide';

  @override
  String get builtInGuideM3uUrl => 'The EPG URL set on this source';

  @override
  String get builtInGuideM3uTvg =>
      'The playlist\'s own url-tvg guide, if it has one';

  @override
  String get epgErrDuplicate => 'That guide is already in the list.';

  @override
  String get sourceSettingsAddGuide => 'Add guide';

  @override
  String get sourceSettingsSaveEpgGuides => 'Save EPG guides';

  @override
  String sourceSettingsGuideLabel(int position) {
    return 'Guide $position';
  }

  @override
  String get sourceSettingsSourceTypeHeading => 'Source type';

  @override
  String get sourceSettingsSourceTypeHint =>
      'This playlist URL looks like an Xtream panel. As an Xtream source it also gives Movies, Series and the subscription expiry, which a playlist can’t carry.';

  @override
  String get sourceSettingsUpgradeTitle => 'Upgrade to Xtream';

  @override
  String get sourceSettingsUpgradeSubtitle =>
      'Checks the panel first — nothing changes if it does not answer.';

  @override
  String get sourceSettingsUpgradeAction => 'Upgrade';

  @override
  String get sourceSettingsUpgradeSemantics =>
      'Upgrade to Xtream, unlocks Movies, Series and the subscription expiry';

  @override
  String get sourceSettingsStreamFormatHeading => 'Live stream format';

  @override
  String get sourceSettingsStreamFormatHeadingHint =>
      'Some providers only serve one stream format — switch this if channels fail to load.';

  @override
  String get sourceSettingsStreamFormatTitle => 'Stream format';

  @override
  String get streamFormatAuto => 'Automatic';

  @override
  String get streamFormatTs => 'Always .ts';

  @override
  String get streamFormatM3u8 => 'Always .m3u8';

  @override
  String get streamFormatAutoHint =>
      'Follows each channel\'s format, or this device\'s default.';

  @override
  String get streamFormatTsHint =>
      'Live channels always request the .ts format.';

  @override
  String get streamFormatM3u8Hint =>
      'Live channels always request the .m3u8 format.';

  @override
  String get directSourceTitle => 'Use provider\'s direct link';

  @override
  String get directSourceOnHint =>
      'Plays the channel\'s own address, when the provider gives one.';

  @override
  String get directSourceOffHint =>
      'Off — the app builds each channel\'s own address, so an expiring link cannot break it.';

  @override
  String get sourceSettingsLiveTvHeading => 'Live TV';

  @override
  String get sourcesMoviesHeading => 'Movies';

  @override
  String get sourcesSeriesHeading => 'Series';

  @override
  String get sourceSettingsNoCategoriesYet =>
      'Browse this source once to load its categories.';

  @override
  String get sourceSettingsNoCategoriesMatch =>
      'No categories match your search.';

  @override
  String get cloudSyncTitle => 'Cloud sync';

  @override
  String get cloudSchemaLegacy =>
      'Server schema is not reported (an older server). Apply the database migrations to enable device settings backup.';

  @override
  String cloudSchemaOutdated(int version, int current) {
    return 'Server schema $version; this app expects $current. Some cloud features are disabled until the server is updated.';
  }

  @override
  String cloudSchemaNewer(int version, int current) {
    return 'Server schema $version is newer than this app ($current). Update the app to use all cloud features.';
  }

  @override
  String get cloudEncryptionOffTitle => 'Encryption turned off?';

  @override
  String get cloudEncryptionOffBody =>
      'Only continue if you turned end-to-end encryption off yourself in the panel. If you did not, this device will start sending credentials the server can read.';

  @override
  String get cloudEncryptionOffConfirm => 'I turned it off';

  @override
  String get cloudNoProfileToSync =>
      'No profile to sync — create one in the panel.';

  @override
  String get cloudPairedPrefix => 'Paired — ';

  @override
  String cloudSyncedSources(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Synced $count sources',
      one: 'Synced $count source',
    );
    return '$_temp0';
  }

  @override
  String get cloudMetadataUpdatedSuffix => ' · metadata updated';

  @override
  String get cloudCodeCopied => 'Code copied';

  @override
  String get cloudNoPanelAddress =>
      'No panel address configured for this server.';

  @override
  String get cloudOpenLinkFailed =>
      'Couldn\'t open the link — visit it manually';

  @override
  String get cloudNoProfileSelected => 'No profile selected.';

  @override
  String get cloudPanelChangedTitle => 'Panel changed';

  @override
  String get cloudPanelChangedBody =>
      'This profile changed on the panel since this device last synced. Pushing will replace those newer changes.';

  @override
  String get cloudPanelChangedReplace => 'Replace panel profile';

  @override
  String get cloudPushConfirmTitle => 'Push to panel?';

  @override
  String cloudPushConfirmBody(String profile) {
    return 'This replaces the source list, metadata settings, and favorites of the selected profile ($profile) with the ones on this device. Anything in that profile that isn\'t on this device will be removed.';
  }

  @override
  String get cloudPushAction => 'Push';

  @override
  String cloudPushedStatus(int count, String profile) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sources',
      one: '$count source',
    );
    return 'Pushed $_temp0 · metadata · favorites · progress to $profile.';
  }

  @override
  String get cloudProfileFallbackName => 'profile';

  @override
  String get cloudProfileFallbackThe => 'the profile';

  @override
  String get cloudServerEnterHttps => 'Enter an https:// address.';

  @override
  String get cloudServerNoConfig =>
      'No IPTVS cloud configuration at that address. You can enter the URL and key manually.';

  @override
  String get cloudServerPanelRequired =>
      'Enter the panel address — the page where the pairing code is entered.';

  @override
  String get cloudServerCheckManual =>
      'Check the address and the publishable key.';

  @override
  String get cloudServerReadFirst =>
      'Read the server configuration first, or enter it manually.';

  @override
  String cloudServerSaveFailed(String error) {
    return 'Could not save the server: $error';
  }

  @override
  String get cloudForgetServerTitle => 'Forget this server?';

  @override
  String get cloudForgetServerBody =>
      'This device will be unpaired and its cloud caches removed. Sources, favorites and progress stored on this device stay.';

  @override
  String get cloudForgetAction => 'Forget';

  @override
  String get cloudChangeAction => 'Change';

  @override
  String get cloudRestartRequiredTitle => 'Restart required';

  @override
  String get cloudRestartRequiredBody =>
      'The cloud server was saved. Close IPTVS and open it again to use it.';

  @override
  String get cloudRestartNow => 'Restart now';

  @override
  String get cloudCloseApp => 'Close app';

  @override
  String get cloudLater => 'Later';

  @override
  String cloudServerHost(String host) {
    return 'Server: $host';
  }

  @override
  String cloudSchemaLabel(int version) {
    return 'Schema $version';
  }

  @override
  String get cloudRestartApplyTitle => 'Restart to apply the server';

  @override
  String get cloudRestartApplyBody =>
      'The server setting was saved. Close IPTVS and open it again; until then the cloud screen stays off rather than talking to the previous server with the new setting.';

  @override
  String get cloudConnectServerTitle => 'Connect a cloud server';

  @override
  String get cloudConnectServerBody =>
      'Cloud sync needs a server: your own IPTVS cloud or a shared one. Enter its address; if it publishes its configuration, the key is read automatically.';

  @override
  String get cloudServerAddressLabel => 'Server address';

  @override
  String get cloudCheckServer => 'Check server';

  @override
  String cloudServerFound(String host) {
    return 'Found: $host';
  }

  @override
  String get cloudHideManualEntry => 'Hide manual entry';

  @override
  String get cloudEnterManual => 'Enter the URL and key manually';

  @override
  String get cloudAnonKeyLabel => 'Publishable (anon) key';

  @override
  String get cloudAnonKeyHelper =>
      'Public by design. Never the service_role key.';

  @override
  String get cloudPanelAddressLabel => 'Panel address';

  @override
  String get cloudPanelAddressHelper => 'Where the pairing code is entered.';

  @override
  String get cloudSaveServer => 'Save server';

  @override
  String get cloudPairDeviceTitle => 'Pair this device';

  @override
  String get cloudPairInstructions =>
      'Open the panel on your phone or computer, sign in, and enter this code under Devices:';

  @override
  String get cloudTapCodeToCopy => 'Tap the code to copy it';

  @override
  String cloudDeviceWillAppear(String label) {
    return 'This device will appear as \"$label\". You can give it another name in the panel.';
  }

  @override
  String get cloudNewCode => 'New code';

  @override
  String get cloudUseDifferentServer => 'Use a different server';

  @override
  String get cloudDevicePaired => 'This device is paired';

  @override
  String get cloudPairedBody =>
      'Sync this device with a profile in the panel. Pull replaces the cloud-managed sources, metadata, and favorites here with the profile\'s (sources you added locally are kept). Push sends this device\'s set up, replacing the profile\'s. Newest change wins.';

  @override
  String get cloudPullNow => 'Pull now';

  @override
  String get cloudPushToPanel => 'Push to panel';

  @override
  String get cloudAuthoriseAnotherDevice => 'Authorise another device';

  @override
  String get cloudUnpairDevice => 'Unpair this device';

  @override
  String get cloudDeviceAuthorised =>
      'Device authorised — it will finish pairing on its own.';

  @override
  String get cloudCryptoOff =>
      'End-to-end encryption: off (secrets protected by the server\'s access control and TLS).';

  @override
  String get cloudCryptoReady =>
      'End-to-end encryption: on — this device is set up and can sync credentials.';

  @override
  String get cloudCryptoLocked =>
      'This profile is end-to-end encrypted. Open the panel and unlock it to finish setting up this device. Until then, Push is disabled and sources without saved credentials need attention.';

  @override
  String get cloudTurnedOffPurpose => 'I turned encryption off on purpose';

  @override
  String get cloudErrDowngraded =>
      'This profile was end-to-end encrypted, but the server now reports it as off (or at an older key). Nothing is being sent in the clear. Open the panel and verify this profile\'s Security settings.';

  @override
  String get cloudErrLocked =>
      'This profile is end-to-end encrypted. Open the panel and unlock it to finish setting up this device.';

  @override
  String get cloudErrNotAllowed => 'Not allowed.';

  @override
  String get cloudErrGenericServer => 'Cloud sync failed. Please try again.';

  @override
  String get cloudErrGenericClient =>
      'Cloud sync failed. Check your connection and try again.';

  @override
  String get cloudNoProfilesYet =>
      'No profiles yet — create one in the panel, then pull.';

  @override
  String get cloudProfileHeading => 'Profile';

  @override
  String get cloudProfilePickHint => 'Pick which profile this device syncs.';

  @override
  String get cloudProfileFallbackTitle => 'Profile';

  @override
  String get connectDeviceTitle => 'Authorise a device';

  @override
  String get connectDeviceInstructions =>
      'On the TV, open Cloud sync — it shows a code and a QR code. Point this camera at the QR, or type the eight characters below. This device\'s cloud account authorises the TV; no panel login is needed.';

  @override
  String connectDeviceCameraUnavailable(String code) {
    return 'Camera unavailable — enter the code below.\n$code';
  }

  @override
  String get connectDeviceOrEnterCode => 'or enter the code';

  @override
  String get connectDeviceCodeLabel => 'Pairing code';

  @override
  String get connectDeviceSubmit => 'Authorise this device';

  @override
  String get connectDeviceErrExpired =>
      'That code has expired or was already used. Show a fresh one on the TV and try again.';

  @override
  String get connectDeviceErrNotPaired =>
      'This device is not paired with a cloud account yet, so it cannot authorise another one.';

  @override
  String get connectDeviceErrOwnCode =>
      'That is this device\'s own code. Enter the code shown on the other device.';

  @override
  String connectDeviceErrGeneric(String error) {
    return 'Could not authorise the device: $error';
  }

  @override
  String get diagnosticsTitle => 'Diagnostics';

  @override
  String get diagnosticsCopyTooltip => 'Copy';

  @override
  String get diagnosticsCopied => 'Diagnostics copied';

  @override
  String get diagnosticsClearTooltip => 'Clear';

  @override
  String get diagnosticsEmpty => 'No diagnostics yet';

  @override
  String diagnosticsCacheLine(
    int channels,
    int programmes,
    int media,
    String lastRefresh,
    String epg,
  ) {
    return 'Cache  $channels channels · $programmes programmes · $media media\nLast refresh: $lastRefresh  EPG: $epg';
  }

  @override
  String get diagnosticsNever => 'never';

  @override
  String get diagnosticsRefreshStats => 'Refresh cache statistics';

  @override
  String get diagnosticsReingest => 'Re-ingest source cache';

  @override
  String get diagnosticsResourceCounters => 'Resource counters (debug)';

  @override
  String get diagnosticsRefreshCounters => 'Refresh counters';

  @override
  String get diagnosticsLoading => 'Loading…';

  @override
  String get diagnosticsNoCounters => 'No counters reported';

  @override
  String get commonClose => 'Close';

  @override
  String get commonTryAgain => 'Try again';

  @override
  String get epgTitle => 'TV guide';

  @override
  String get epgJumpToNow => 'Jump to now';

  @override
  String get epgNoChannels => 'No channels';

  @override
  String epgNoGuideData(String channel) {
    return '$channel · no guide data · OK to watch';
  }

  @override
  String get epgWatchCatchup => 'Watch catch-up';

  @override
  String get epgPlayLive => 'Play live';

  @override
  String epgCellSemantics(
    String title,
    String channel,
    String start,
    String stop,
    int position,
    int total,
  ) {
    return '$title, $channel, $start to $stop, $position of $total';
  }

  @override
  String get homeNoSourceTitle => 'No source configured';

  @override
  String get homeNoSourceBody =>
      'Bring your own IPTV provider — a Stalker portal, an Xtream account, or an M3U playlist. No account is needed to try the Demo.';

  @override
  String get homeAddSource => 'Add a source';

  @override
  String get homeUseDemo => 'Use demo streams';

  @override
  String get contentTabLive => 'Live';

  @override
  String get contentTabMovies => 'Movies';

  @override
  String get contentTabSeries => 'Series';

  @override
  String get categoriesAll => 'All categories';

  @override
  String get categoriesFavorites => 'Favorites';

  @override
  String get categoriesAllChannels => 'All channels';

  @override
  String get categoriesTitle => 'Categories';

  @override
  String get categoriesMultiHint =>
      'Tap to switch. Hold a category to add several.';

  @override
  String get categoriesApply => 'Apply';

  @override
  String categoriesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count categories',
      one: '$count category',
    );
    return '$_temp0';
  }

  @override
  String get sortNewestFirst => 'Newest first';

  @override
  String get sortOldestFirst => 'Oldest first';

  @override
  String get sortNameAZ => 'Name A-Z';

  @override
  String get sortNameZA => 'Name Z-A';

  @override
  String get sortAsProvided => 'As provided';

  @override
  String liveNowProgramme(String title) {
    return 'Now · $title';
  }

  @override
  String liveNextProgramme(String title) {
    return 'Next · $title';
  }

  @override
  String liveErrorLoadSource(String error) {
    return 'Couldn\'t load this source.\n$error';
  }

  @override
  String get liveNoChannelsMatch => 'No channels match';

  @override
  String get liveSourceNoChannels =>
      'This source has no channels — try Reload from the toolbar or check the source.';

  @override
  String get livePlaylistsHeading => 'Playlists';

  @override
  String liveCategorySemantics(String label, int position, int total) {
    return '$label, $position of $total';
  }

  @override
  String get livePointerTap => 'tap';

  @override
  String get livePointerClick => 'click';

  @override
  String livePreviewHintFullscreenAgain(String pointer) {
    return 'OK or $pointer again for fullscreen';
  }

  @override
  String livePreviewHintFullscreen(String pointer) {
    return 'OK/Select or $pointer for fullscreen';
  }

  @override
  String livePreviewHintPreview(String pointer) {
    return 'OK or $pointer to preview';
  }

  @override
  String get livePreviewUnavailable => 'Preview unavailable';

  @override
  String get livePreviewBadge => 'Preview';

  @override
  String get liveNoProgrammeInfo => 'No programme information';

  @override
  String get liveCatchupTooltip => 'Catch-up';

  @override
  String liveCatchupTitle(String channel) {
    return 'Catch-up · $channel';
  }

  @override
  String get liveToday => 'Today';

  @override
  String get liveYesterday => 'Yesterday';

  @override
  String get livePlayFullscreen => 'Play fullscreen';

  @override
  String get liveAddFavorite => 'Add to favorites';

  @override
  String get liveRemoveFavorite => 'Remove from favorites';

  @override
  String liveFromSource(String source) {
    return ', from $source';
  }

  @override
  String livePositionSuffix(int position, int total) {
    return ', $position of $total';
  }

  @override
  String get liveSemanticsFavorite => ', Favorite';

  @override
  String get liveSemanticsNotFavorite => ', Not favorite';

  @override
  String mediaRemovedFromContinue(String title) {
    return 'Removed “$title” from Continue watching';
  }

  @override
  String get mediaUndo => 'Undo';

  @override
  String mediaLoadMoviesFailed(String error) {
    return 'Couldn\'t load movies.\n$error';
  }

  @override
  String mediaLoadSeriesFailed(String error) {
    return 'Couldn\'t load series.\n$error';
  }

  @override
  String get mediaNoUnwatchedMoviesMatch => 'No unwatched movies match';

  @override
  String get mediaNoUnwatchedMovies => 'No unwatched movies';

  @override
  String get mediaNoUnwatchedSeriesMatch => 'No unwatched series match';

  @override
  String get mediaNoUnwatchedSeries => 'No unwatched series';

  @override
  String get mediaShowWatched => 'Show watched';

  @override
  String get mediaNoMoviesMatch => 'No movies match';

  @override
  String get mediaNoSeriesMatch => 'No series match';

  @override
  String get mediaSourceNoMovies =>
      'This source has no movies — try Reload from the toolbar or check the source.';

  @override
  String get mediaSourceNoSeries =>
      'This source has no series — try Reload from the toolbar or check the source.';

  @override
  String get mediaChooseCategoryMovies => 'Choose a category to load movies.';

  @override
  String get mediaChooseCategorySeries => 'Choose a category to load series.';

  @override
  String get mediaLessThanMinLeft => 'Less than a min left';

  @override
  String mediaMinutesLeft(int minutes) {
    return '$minutes min left';
  }

  @override
  String mediaHoursLeft(int hours) {
    return '$hours hr left';
  }

  @override
  String mediaHoursMinutesLeft(int hours, int minutes) {
    return '$hours hr $minutes min left';
  }

  @override
  String mediaSeasonEpisodeShort(int season, int episode) {
    return 'S$season · E$episode';
  }

  @override
  String mediaSeasonEpisodeSemantics(int season, int episode) {
    return 'season $season episode $episode';
  }

  @override
  String get mediaContinueWatching => 'Continue watching';

  @override
  String mediaRemoveFromContinue(String title) {
    return 'Remove $title from Continue watching';
  }

  @override
  String get mediaRemove => 'Remove';

  @override
  String commonPositionOf(int position, int total) {
    return '$position of $total';
  }

  @override
  String get mediaFavorite => 'Favorite';

  @override
  String get mediaWatched => 'Watched';

  @override
  String mediaPercentWatched(int percent) {
    return '$percent% watched';
  }

  @override
  String mediaMetadataRefreshFailed(String error) {
    return 'Metadata refresh failed: $error';
  }

  @override
  String mediaSourceTitle(String title) {
    return 'Source title: $title';
  }

  @override
  String mediaResumeFrom(String position) {
    return 'Resume from $position';
  }

  @override
  String get mediaPlay => 'Play';

  @override
  String get mediaFromStart => 'From start';

  @override
  String get mediaProviderMetadata => 'Provider metadata';

  @override
  String get mediaRefreshMetadata => 'Refresh metadata';

  @override
  String get mediaJustNow => 'just now';

  @override
  String mediaMinutesAgo(int minutes) {
    return '${minutes}m ago';
  }

  @override
  String mediaHoursAgo(int hours) {
    return '${hours}h ago';
  }

  @override
  String mediaDaysAgo(int days) {
    return '${days}d ago';
  }

  @override
  String mediaLoadSeasonsFailed(String error) {
    return 'Could not load seasons: $error';
  }

  @override
  String get mediaNoSeasons => 'No seasons found';

  @override
  String mediaSeasonLower(int season) {
    return 'season $season';
  }

  @override
  String mediaSeasonTitle(int season) {
    return 'Season $season';
  }

  @override
  String mediaLoadEpisodesFailed(String error) {
    return 'Could not load episodes: $error';
  }

  @override
  String get mediaNoEpisodes => 'No episodes found';

  @override
  String get categoriesFavoritesAllSources => 'Favorites · All sources';

  @override
  String categoriesMultiMore(String first, int more) {
    return '$first + $more more';
  }

  @override
  String get appBarLastChannel => 'Last channel';

  @override
  String get appBarHelp => 'Help';

  @override
  String get appBarRefresh => 'Refresh';

  @override
  String get refreshFromSource => 'Refresh from source';

  @override
  String get pressBackAgainToExit => 'Press Back again to exit';

  @override
  String playbackErrorPlay(String error) {
    return 'Could not play: $error';
  }

  @override
  String playbackErrorCatchup(String error) {
    return 'Could not play catch-up: $error';
  }

  @override
  String playbackErrorOpen(String error) {
    return 'Could not open: $error';
  }

  @override
  String get catchupNoGuideCached =>
      'No catch-up guide cached for this channel yet';

  @override
  String liveChannelsCount(String count) {
    return '$count channels';
  }

  @override
  String liveStatusCachedSynced(String ago) {
    return ' · cached, synced $ago';
  }

  @override
  String liveStatusSynced(String ago) {
    return ' · synced $ago';
  }

  @override
  String get liveStatusUpdatingGuide => ' · updating guide…';

  @override
  String get liveStatusGuideUnavailable => ' · guide unavailable';

  @override
  String get mediaNounMovies => 'movies';

  @override
  String get mediaNounSeries => 'series';

  @override
  String mediaStatusFound(String count, String noun) {
    return 'Found $count $noun';
  }

  @override
  String mediaStatusShowingOf(String count, String total, String noun) {
    return 'Showing $count of $total $noun';
  }

  @override
  String mediaStatusShowing(String count, String noun) {
    return 'Showing $count $noun';
  }

  @override
  String get mediaStatusInFavorites => ' in Favorites';

  @override
  String mediaStatusInCategory(String category) {
    return ' in $category';
  }

  @override
  String get mediaStatusWatchedHidden => ' · watched hidden';

  @override
  String mediaStatusPages(int loaded, int total) {
    return ' · pages $loaded/$total';
  }

  @override
  String get mediaSearchingProvider => 'Searching provider...';

  @override
  String mediaRefreshingProgress(String done, String total) {
    return 'Refreshing metadata $done/$total · press stop to cancel';
  }

  @override
  String get mediaRefreshing => 'Refreshing metadata · press stop to cancel';

  @override
  String get mediaCancelMetadataRefresh => 'Cancel metadata refresh';

  @override
  String get mediaRefreshDisplayedMetadata => 'Refresh displayed metadata';

  @override
  String get mediaJumpToFirstUnwatched => 'Jump to first unwatched';

  @override
  String get mediaShowWatchedMovies => 'Show watched movies';

  @override
  String get mediaHideWatchedMovies => 'Hide watched movies';

  @override
  String get searchChannels => 'Search channels';

  @override
  String get searchMovies => 'Search movies';

  @override
  String get searchSeries => 'Search series';

  @override
  String get playerPause => 'Pause';

  @override
  String get playerPlay => 'Play';

  @override
  String get playerPrevious => 'Previous';

  @override
  String get playerNext => 'Next';

  @override
  String get playerPreviousWithKey => 'Previous (PgUp)';

  @override
  String get playerNextWithKey => 'Next (PgDown)';

  @override
  String get playerMute => 'Mute';

  @override
  String get playerBackToPlayer => 'Back to player';

  @override
  String get playerBackToPlayerFullscreen => 'Back to player, fullscreen';

  @override
  String get playerClose => 'Close';

  @override
  String get playerCloseApplication => 'Close application';

  @override
  String get playerExit => 'Exit';

  @override
  String get playerBack => 'Back';

  @override
  String playerBackSeconds(int seconds) {
    return 'Back $seconds seconds';
  }

  @override
  String playerForwardSeconds(int seconds) {
    return 'Forward $seconds seconds';
  }

  @override
  String get playerRandomZapping => 'Random zapping';

  @override
  String get playerRandomZappingKey => 'Random zapping (Ctrl+R)';

  @override
  String get playerAutoSwitch => 'Auto-switch channels';

  @override
  String get playerAutoSwitchKey => 'Auto-switch channels (Ctrl+Z)';

  @override
  String get playerChannelList => 'Channel list';

  @override
  String get playerChannelListKey => 'Channel list (G)';

  @override
  String get playerGoToLive => 'Go to live';

  @override
  String get playerAddFavorite => 'Add favorite';

  @override
  String get playerRemoveFavorite => 'Remove favorite';

  @override
  String get playerStreamInfo => 'Stream information';

  @override
  String get playerPictureInPicture => 'Picture in picture';

  @override
  String get playerPictureInPictureKey => 'Picture in picture (P)';

  @override
  String get playerLeaveFullscreenKey => 'Leave fullscreen (F)';

  @override
  String get playerFullscreenKey => 'Fullscreen (F)';

  @override
  String playerEpgNextStrip(String range, String title) {
    return 'Next · $range · $title';
  }

  @override
  String playerProgrammeNextLine(String start, String stop, String title) {
    return '  •  Next $start – $stop · $title';
  }

  @override
  String get playerNothingHere => 'Nothing here';

  @override
  String get playerAudioTrack => 'Audio track';

  @override
  String get playerSubtitles => 'Subtitles';

  @override
  String get playerPlaybackSpeed => 'Playback speed';

  @override
  String get playerSpeedNormal => 'Normal (1.0×)';

  @override
  String get playerInfoResolution => 'Resolution';

  @override
  String get playerInfoDynamicRange => 'Dynamic range';

  @override
  String get playerInfoVideo => 'Video';

  @override
  String get playerInfoAudio => 'Audio';

  @override
  String get playerInfoFrameRate => 'Frame rate';

  @override
  String get playerAspectPinnedTooltip =>
      'Pinned for this channel — hold for the menu';

  @override
  String get playerAspectCycleTooltip =>
      'Cycle aspect ratio — hold to pin one to this channel';

  @override
  String playerAspectSemanticsPinned(String label) {
    return 'Aspect ratio, $label, pinned';
  }

  @override
  String playerAspectSemantics(String label) {
    return 'Aspect ratio, $label';
  }

  @override
  String get playerAspectUseGlobal => 'Use global';

  @override
  String get aspectFit => 'Fit';

  @override
  String get aspectFill => 'Fill';

  @override
  String get aspectStretch => 'Stretch';

  @override
  String get playerSubtitleAuto => 'Auto';

  @override
  String get playerSubtitleOff => 'Off';

  @override
  String playerSubtitleFallback(String id) {
    return 'Subtitle $id';
  }

  @override
  String get playerCodecUnknown => 'Unknown';

  @override
  String get playerReconnecting => 'Reconnecting…';

  @override
  String get playerErrorIgnore => 'Ignore';

  @override
  String get playerErrorRetry => 'Retry';

  @override
  String get playerLiveBadge => 'LIVE';

  @override
  String get zapRangeChannels => 'Channels';

  @override
  String get zapRandomOn => 'Random zapping on';

  @override
  String get zapRandomOff => 'Random zapping off';

  @override
  String zapAutoSwitchEvery(int seconds) {
    return 'Auto-switch every ${seconds}s';
  }

  @override
  String zapNoChannelsIn(String category) {
    return 'No channels in $category';
  }

  @override
  String get zapNoCategories => 'No categories';

  @override
  String get zapNoGuideForToday => 'No guide for today';

  @override
  String get zapOnNow => 'ON NOW';

  @override
  String get zapCatchup => 'CATCH-UP';

  @override
  String zapAutoSwitchOn(int seconds) {
    return 'Auto-switch on · ${seconds}s';
  }

  @override
  String get zapAutoSwitchOff => 'Auto-switch off';

  @override
  String zapCountdown(int seconds) {
    return '${seconds}s';
  }

  @override
  String zapHoldSwitching(int period) {
    return '$period s · switching';
  }

  @override
  String zapHoldQuickList(int period) {
    return '$period s · list open';
  }

  @override
  String zapHoldOneChannel(int period) {
    return '$period s · one channel';
  }

  @override
  String zapHoldHidden(int period) {
    return '$period s · hidden';
  }

  @override
  String get playerControlsGroupTransport => 'Transport';

  @override
  String get playerControlsGroupButtons => 'Buttons';

  @override
  String get playerControlsFooter =>
      'Play/pause is always shown: it is the one control whose absence would leave nothing to press.';

  @override
  String get playerControlPrevNext => 'Previous / Next';

  @override
  String playerControlSeek(int step) {
    return 'Back / forward $step s';
  }

  @override
  String get playerControlMute => 'Mute';

  @override
  String get playerControlVolume => 'Volume bar';

  @override
  String get playerControlQuickList => 'Channel list';

  @override
  String get playerControlGuide => 'TV guide';

  @override
  String get playerControlFavorite => 'Favorite';

  @override
  String get playerControlSubtitles => 'Subtitles';

  @override
  String get playerControlAspect => 'Aspect ratio';

  @override
  String get playerControlPip => 'Picture in picture';

  @override
  String get playerControlInfo => 'Stream info';

  @override
  String get playerControlSubPrevNext =>
      'Step to the previous or next channel (or film) from the player.';

  @override
  String playerControlSubSeek(int step) {
    return 'The -$step s and +$step s buttons. Films and episodes only — live has no position to seek. Change the step under \"VOD seek step\".';
  }

  @override
  String get playerControlSubMute => 'The mute button.';

  @override
  String get playerControlSubVolume =>
      'The volume slider beside mute. The phone\'s own volume keys keep working either way.';

  @override
  String get playerControlSubQuickList =>
      'The channel-list button for a live session, where a controller exists.';

  @override
  String get playerControlSubGuide =>
      'The calendar button in a live session. It opens the TV guide on the channel you are watching; holding a finger on the picture does the same thing, so the button can be hidden without losing the guide.';

  @override
  String get playerControlSubFavorite => 'The favorite star on a live channel.';

  @override
  String get playerControlSubSubtitles =>
      'The subtitle menu, when the stream carries a subtitle track.';

  @override
  String get playerControlSubAspect => 'The aspect-ratio chip.';

  @override
  String get playerControlSubPip =>
      'The picture-in-picture button, where the device has it.';

  @override
  String get playerControlSubInfo => 'The stream-information button.';
}
