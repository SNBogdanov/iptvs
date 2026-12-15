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
}
