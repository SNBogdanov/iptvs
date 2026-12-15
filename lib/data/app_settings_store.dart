import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../player/next_video_policy.dart';
import '../player/seek_step.dart';
import 'cloud_endpoint.dart';
import 'stream_kind.dart';

/// Global (profile-independent) app preferences, persisted in the OS keychain.
///
/// Deliberately separate from [SourceStore] (per-source) and the per-profile
/// stores: these are device-wide toggles that hold for every profile and
/// survive a profile switch. The app has no SharedPreferences, so the keychain
/// is the home for this the same way [UpdateStore] is for the updater.
class AppSettingsStore {
  static const _kCloseToTray = 'app_close_to_tray';
  static const _kRandomZapping = 'app_random_zapping';
  static const _kAlwaysOnTop = 'app_always_on_top';
  static const _kRememberPlacement = 'app_remember_window_placement';
  static const _kWindowPlacement = 'app_window_placement';
  // PiP keeps its own frame: re-entering the mini-player returns to where the
  // user left it, independently of the main window's saved placement.
  static const _kMiniPlayerPlacement = 'app_mini_player_placement';
  // Device-wide playback audio state, restored before the first player route
  // opens. Volume is the audible level; `muted` is the user's separate choice
  // (so unmuting restores the level, and a muted session survives a restart).
  static const _kPlaybackVolume = 'app_playback_volume';
  static const _kPlaybackMuted = 'app_playback_muted';
  // "Play movies immediately": selecting a movie starts it instead of opening
  // the details sheet with a Play button.
  static const _kMovieQuickPlay = 'app_movie_quick_play';
  static const _kVodCardOrientation = 'app_vod_card_orientation';
  // HTTP proxy choice: `system` (default, absent), `custom` with a host:port,
  // or `off`. Device-wide: it describes this machine's network, not a source.
  static const _kProxy = 'app_http_proxy';
  static const _kShowPlayerClock = 'app_show_player_clock';
  static const _kShowPlaybackTimes = 'app_show_playback_times';
  static const _kShowChannelName = 'app_show_channel_name';
  // The **retired** 1.0.5 guide-button key. From 1.0.6 the guide is one of the
  // `PlayerControl` entries (`app_hidden_player_controls`); this key is read once
  // at boot, folded into that set and deleted (see `loadPlayerControlsPrefs`).
  static const _kShowPlayerGuide = 'app_show_player_guide';
  // The **retired** device-wide section key (until 1.0.6). Only deleted now.
  static const _kVisibleContentTabs = 'app_visible_content_tabs';
  static const _kAutoPlayNext = 'app_auto_play_next';
  static const _kNextVideoBehavior = 'app_next_video_behavior';
  static const _kSeekStepSeconds = 'app_seek_step_seconds';
  // Which optional controls the player's chrome draws, as a comma list of wire
  // names (`PlayerControl.storageName`). Absent = everything shown.
  static const _kHiddenPlayerControls = 'app_hidden_player_controls';
  // What a double tap on the picture does (`DoubleTapAction.storageValue`).
  // Absent = previous/next, the default.
  static const _kDoubleTapAction = 'app_double_tap_action';
  // The app's UI language (`AppLanguage.languageCode`). Absent = follow the
  // device language.
  static const _kAppLanguage = 'app_language';

  final FlutterSecureStorage _storage;

  const AppSettingsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  /// Whether closing the window hides it to the tray instead of quitting
  /// (Windows only; docs/player.md "System tray icon"). Defaults to true — only
  /// an explicit `false` is written, so an absent key reads as "on" and a stray
  /// value can never read as a toggle the user did not make.
  Future<bool> closeToTray() async =>
      (await _storage.read(key: _kCloseToTray)) != 'false';

  Future<void> setCloseToTray(bool value) async {
    if (value) {
      await _delete(key: _kCloseToTray);
    } else {
      await _write(key: _kCloseToTray, value: 'false');
    }
  }

  /// Whether zapping picks a random channel instead of the next one
  /// (docs/player.md "System tray icon" → "Random zapping"). Defaults to false;
  /// only an explicit `true` is written, so an absent key reads as "off".
  Future<bool> randomZapping() async =>
      (await _storage.read(key: _kRandomZapping)) == 'true';

  Future<void> setRandomZapping(bool value) async {
    if (value) {
      await _write(key: _kRandomZapping, value: 'true');
    } else {
      await _delete(key: _kRandomZapping);
    }
  }

  /// Whether the window stays above other windows while playback is running
  /// (Windows only; docs/player.md "System tray icon" → "Always on top during
  /// playback"). Defaults to false; only an explicit `true` is written.
  Future<bool> alwaysOnTop() async =>
      (await _storage.read(key: _kAlwaysOnTop)) == 'true';

  Future<void> setAlwaysOnTop(bool value) async {
    if (value) {
      await _write(key: _kAlwaysOnTop, value: 'true');
    } else {
      await _delete(key: _kAlwaysOnTop);
    }
  }

  /// Whether the window's position and size are remembered between runs
  /// (Windows only). Defaults to true - remembering is the whole point of the
  /// feature, so an absent key reads as "on" and only an explicit `false` is
  /// written. Turning it off also forgets what was recorded, rather than
  /// keeping a stale record the setting claims no longer applies.
  Future<bool> rememberWindowPlacement() async =>
      (await _storage.read(key: _kRememberPlacement)) != 'false';

  Future<void> setRememberWindowPlacement(bool value) async {
    if (value) {
      await _delete(key: _kRememberPlacement);
      return;
    }
    await _write(key: _kRememberPlacement, value: 'false');
    await _delete(key: _kWindowPlacement);
  }

  /// The last recorded placement, as written by `WindowPlacement.encode`, or
  /// null when nothing was ever recorded. Physical pixels in the frame rect,
  /// the same space `setWindowPlacement` expects.
  Future<String?> windowPlacement() => _storage.read(key: _kWindowPlacement);

  Future<void> setWindowPlacement(String value) =>
      _write(key: _kWindowPlacement, value: value);

  /// The last PiP frame as `x,y,width,height`, or null when the mini-player was
  /// never used. Same physical-pixel frame space as [windowPlacement].
  Future<String?> miniPlayerPlacement() =>
      _storage.read(key: _kMiniPlayerPlacement);

  Future<void> setMiniPlayerPlacement(String value) =>
      _write(key: _kMiniPlayerPlacement, value: value);

  Future<String?> playbackVolume() => _storage.read(key: _kPlaybackVolume);

  Future<void> setPlaybackVolume(String value) =>
      _write(key: _kPlaybackVolume, value: value);

  Future<String?> playbackMuted() => _storage.read(key: _kPlaybackMuted);

  Future<void> setPlaybackMuted(String value) =>
      _write(key: _kPlaybackMuted, value: value);

  Future<bool> movieQuickPlay() async =>
      (await _storage.read(key: _kMovieQuickPlay)) == 'true';

  Future<void> setMovieQuickPlay(bool value) => value
      ? _write(key: _kMovieQuickPlay, value: 'true')
      : _delete(key: _kMovieQuickPlay);

  /// Which side of the Android player's picture adjusts the volume; the other
  /// side adjusts the screen brightness.
  ///
  /// Default **true** (volume left), and the default is stored by *deleting* the
  /// key like every other device preference here, so an untouched install keeps
  /// a clean keychain. The native player reads it synchronously from the `open`
  /// payload, which is why the value also lives in
  /// `player/player_chrome_prefs.dart`'s [volumeSwipeOnLeft] notifier.
  static const _kVolumeSwipeOnLeft = 'app_player_volume_swipe_on_left';

  Future<bool> playerVolumeSwipeOnLeft() async =>
      (await _storage.read(key: _kVolumeSwipeOnLeft)) != 'false';

  Future<void> setPlayerVolumeSwipeOnLeft(bool value) => value
      ? _delete(key: _kVolumeSwipeOnLeft)
      : _write(key: _kVolumeSwipeOnLeft, value: 'false');

  /// The device-wide player aspect mode (`Fit`/`Fill`/`Stretch`/`16:9`/`4:3`).
  ///
  /// **One choice for the whole device**, unlike the buffer preset: a wrong
  /// framing is about the screen and the viewer, not the provider, so opening a
  /// second source should not re-frame the picture. A channel that genuinely
  /// needs a different one carries a pin in its source's settings
  /// (`SourceConfig.aspectPins`), set by holding the aspect button.
  ///
  /// Absent means "never chosen" and falls back to the platform default
  /// (`defaultAspectModeIndex`).
  static const _kAspectMode = 'app_player_aspect_mode';

  Future<String?> playerAspectMode() async => _storage.read(key: _kAspectMode);

  Future<void> setPlayerAspectMode(String? label) =>
      (label == null || label.isEmpty)
      ? _delete(key: _kAspectMode)
      : _write(key: _kAspectMode, value: label);

  /// Per content kind, whether its **stream** is opened through the configured
  /// proxy (Settings → Proxy, "Streams: Live / Movies / Series").
  ///
  /// Default **off** and stored by deleting the key: streams were fetched
  /// directly before this existed, so an untouched install must keep exactly
  /// that route. Only the video stream is affected; catalogue, guide and
  /// artwork traffic keep following the proxy mode itself.
  String _streamProxyKey(StreamKind kind) =>
      'app_stream_proxy_${kind.storageName}';

  Future<bool> streamProxy(StreamKind kind) async =>
      (await _storage.read(key: _streamProxyKey(kind))) == 'true';

  Future<void> setStreamProxy(StreamKind kind, bool value) => value
      ? _write(key: _streamProxyKey(kind), value: 'true')
      : _delete(key: _streamProxyKey(kind));

  /// Last category browsed in a media tab, per source and kind ("movie" /
  /// "series"). Category ids are provider-specific, so the source id is part of
  /// the key: switching providers must not land in a category that only exists
  /// on another portal.
  String _mediaCategoryKey(String sourceId, String kind) =>
      'app_media_category_${sourceId}_$kind';

  Future<String?> mediaCategory(String sourceId, String kind) =>
      _storage.read(key: _mediaCategoryKey(sourceId, kind));

  /// Stores the selection; `null` means "All" and deletes the row so an
  /// untouched install keeps a clean keychain.
  Future<void> setMediaCategory(
    String sourceId,
    String kind,
    String? categoryId,
  ) {
    final key = _mediaCategoryKey(sourceId, kind);
    if (categoryId == null) {
      return _delete(key: key);
    }
    return _write(key: key, value: categoryId);
  }

  /// Whether a media tab hides the titles already watched, per source and kind.
  ///
  /// Per source for the same reason the category is: "watched" is device-local
  /// but the *catalogue* is the provider's, and a viewer who hides finished
  /// films on one portal expects the same on the other only if they asked
  /// there. `false` is the default and deletes the key, so an untouched install
  /// keeps a clean keychain.
  String _hideWatchedKey(String sourceId, String kind) =>
      'app_hide_watched_${sourceId}_$kind';

  Future<bool> hideWatchedMedia(String sourceId, String kind) async =>
      (await _storage.read(key: _hideWatchedKey(sourceId, kind))) == '1';

  Future<void> setHideWatchedMedia(
    String sourceId,
    String kind,
    bool hidden,
  ) {
    final key = _hideWatchedKey(sourceId, kind);
    if (!hidden) return _delete(key: key);
    return _write(key: key, value: '1');
  }

  /// Last category browsed in the live tab, per source.
  ///
  /// Keyed by source for the same reason the media tabs are: live category ids
  /// are the provider's own, so a two-provider install would otherwise restore
  /// a group that only exists on the other portal and land on an empty list.
  /// `null` is "All channels" and is never written.
  String _liveCategoryKey(String sourceId) => 'app_live_category_$sourceId';

  Future<String?> liveCategory(String sourceId) =>
      _storage.read(key: _liveCategoryKey(sourceId));

  /// Stores the selection; `null` ("All channels") deletes the row, so an
  /// untouched install keeps a clean keychain.
  Future<void> setLiveCategory(String sourceId, String? categoryId) {
    final key = _liveCategoryKey(sourceId);
    if (categoryId == null) {
      return _delete(key: key);
    }
    return _write(key: key, value: categoryId);
  }

  /// The stored VOD/series card orientation as `VodCardOrientation.storageValue`,
  /// or null when nothing was ever chosen — which reads as the default.
  ///
  /// Deliberately an opaque string rather than a typed getter, like
  /// [LastChannelStore]'s blob: the enum owns the encoding and this store owns
  /// none of it, so there is one place that knows what "landscape" is written
  /// as and it is not this file.
  Future<String?> rawVodCardOrientation() =>
      _storage.read(key: _kVodCardOrientation);

  /// Pass null to clear the key rather than to store an empty value — the
  /// default is *absence*, so a write of "portrait" would mean the same thing
  /// while making the keychain look like the user had chosen something.
  Future<void> setRawVodCardOrientation(String? value) async {
    if (value == null) {
      await _delete(key: _kVodCardOrientation);
    } else {
      await _write(key: _kVodCardOrientation, value: value);
    }
  }

  /// The stored proxy choice as `{mode, host, port}`, or null when the user
  /// never touched it — which reads as *system*, the behaviour every install
  /// had before the setting existed.
  ///
  /// One compact value rather than three keys: it is written and read as a
  /// whole, and a half-updated triple (mode flipped, host not yet) would be a
  /// state the user never chose. Hosts never contain `;`, so the separator is
  /// safe; anything unparseable reads as absent.
  Future<Map<String, String>?> rawProxyConfig() async {
    final raw = await _storage.read(key: _kProxy);
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(';');
    if (parts.length < 3) return null;
    return {'mode': parts[0], 'host': parts[1], 'port': parts[2]};
  }

  /// Writes the proxy choice. The default mode (system) with no address clears
  /// the key, so an untouched-or-reset preference does not look like a choice.
  Future<void> setRawProxyConfig(Map<String, String> value) async {
    final mode = value['mode'] ?? '';
    final host = value['host'] ?? '';
    final port = value['port'] ?? '';
    if (mode.isEmpty && host.isEmpty && port.isEmpty) {
      await _delete(key: _kProxy);
      return;
    }
    await _write(key: _kProxy, value: '$mode;$host;$port');
  }

  /// The comma list of optional player controls the user hid, or null when the
  /// default (everything shown) is in force.
  ///
  /// An opaque string like [rawVodCardOrientation]: `PlayerControl` owns the
  /// names, so this store never learns what a "volume bar" is. Absence is the
  /// default, so the whole-everything state is never written.
  Future<String?> rawHiddenPlayerControls() =>
      _storage.read(key: _kHiddenPlayerControls);

  Future<void> setRawHiddenPlayerControls(String? value) async {
    if (value == null || value.isEmpty) {
      await _delete(key: _kHiddenPlayerControls);
    } else {
      await _write(key: _kHiddenPlayerControls, value: value);
    }
  }

  /// The stored double-tap choice (`DoubleTapAction.storageValue`), or null for
  /// the default (previous/next).
  Future<String?> rawDoubleTapAction() => _storage.read(key: _kDoubleTapAction);

  Future<void> setRawDoubleTapAction(String? value) async {
    if (value == null || value.isEmpty) {
      await _delete(key: _kDoubleTapAction);
    } else {
      await _write(key: _kDoubleTapAction, value: value);
    }
  }

  /// The stored UI language (`AppLanguage.languageCode`), or null for "follow
  /// the device language".
  Future<String?> rawAppLanguage() => _storage.read(key: _kAppLanguage);

  Future<void> setRawAppLanguage(String? value) async {
    if (value == null || value.isEmpty) {
      await _delete(key: _kAppLanguage);
    } else {
      await _write(key: _kAppLanguage, value: value);
    }
  }

  /// Whether the player's wall-clock badge is drawn (docs/player.md "The live
  /// chrome is one layout on every surface").
  ///
  /// Defaults to true — the clock is what every surface draws today, so this
  /// hides an existing badge rather than adding one, and only an explicit
  /// `false` is written. **When on it also keeps the clock on screen during
  /// playback**: the shared Flutter overlay draws it top-right while the chrome
  /// is hidden, not only while a panel is up, so the wall clock stays readable
  /// without moving the mouse. See `player_overlay.dart`'s `_persistentHud`.
  ///
  /// Android is the one surface that answers a *second* question here — its
  /// clock badge is TV-only (`PlayerUiState.isTv`), because a phone already
  /// shows the system clock in its status bar. Turning this off hides the badge
  /// where it exists and changes nothing where it never was.
  Future<bool> showPlayerClock() async =>
      (await _storage.read(key: _kShowPlayerClock)) != 'false';

  Future<void> setShowPlayerClock(bool value) async {
    if (value) {
      await _delete(key: _kShowPlayerClock);
    } else {
      await _write(key: _kShowPlayerClock, value: 'false');
    }
  }

  /// Whether the VOD position/duration readout is drawn beside the scrubber.
  ///
  /// Defaults to true; only an explicit `false` is written. VOD/series only —
  /// live has no scrubber and no readout on any surface, so the key has nothing
  /// to answer there. **Hides the labels, not the bar**: the scrubber stays
  /// draggable and keeps reporting position, so a hidden readout costs the user
  /// an at-a-glance position, not the ability to seek. When on, the shared
  /// Flutter overlay also keeps the readout bottom-right while the chrome is
  /// hidden (see [showPlayerClock]).
  Future<bool> showPlaybackTimes() async =>
      (await _storage.read(key: _kShowPlaybackTimes)) != 'false';

  Future<void> setShowPlaybackTimes(bool value) async {
    if (value) {
      await _delete(key: _kShowPlaybackTimes);
    } else {
      await _write(key: _kShowPlaybackTimes, value: 'false');
    }
  }

  /// Whether the channel/title name is drawn. Defaults to true; only an
  /// explicit `false` is written.
  ///
  /// The name lives in the chrome's top bar, so this is the peer of
  /// [showPlayerClock] for the picture's other side: **when on, the shared
  /// Flutter overlay also keeps the name top-left while the chrome is
  /// hidden** (see [showPlayerClock]) — the top-left counterpart of the clock
  /// badge it keeps top-right, so a live session still says which channel
  /// is on without moving the mouse.
  Future<bool> showChannelName() async =>
      (await _storage.read(key: _kShowChannelName)) != 'false';

  Future<void> setShowChannelName(bool value) async {
    if (value) {
      await _delete(key: _kShowChannelName);
    } else {
      await _write(key: _kShowChannelName, value: 'false');
    }
  }

  /// Whether the player's control row draws the **"TV guide" button** (live
  /// only). Defaults to true — it is the discoverable way into the guide, and
  /// the long press on the picture is the same action for anyone who wants the
  /// row shorter. Only an explicit `false` is written.
  ///
  /// **Retired by the "Player controls" screen**: the guide is now one of the
  /// `PlayerControl` entries (`guide`), so it is stored in
  /// `app_hidden_player_controls` with every other button instead of under a key
  /// of its own. The reader is kept only so a 1.0.5 choice is not silently lost —
  /// [hiddenPlayerControls] folds an explicit `false` into the hidden set once.
  Future<bool> showPlayerGuideButton() async =>
      (await _storage.read(key: _kShowPlayerGuide)) != 'false';

  /// Deletes the retired guide-button key after it has been folded into the
  /// Player-controls set, so the migration runs exactly once.
  Future<void> clearShowPlayerGuideButton() => _delete(key: _kShowPlayerGuide);

  /// The **retired** device-wide section choice (until 1.0.6). Sections are a
  /// per-source setting now (`SourceConfig.visibleSections`), so the key is only
  /// deleted at boot — its value is deliberately *not* copied onto the sources:
  /// each one starts from what it can provide, and the user sets them apart.
  Future<void> clearRetiredVisibleContentTabs() =>
      _delete(key: _kVisibleContentTabs);

  /// Whether a film or episode moves on to its sibling when it plays to the
  /// end (VOD/series only; live never completes). Defaults to false, so only an
  /// explicit `true` is written and an untouched install stops at the credits
  /// as it always has.
  ///
  /// Read by `channel_list_screen._playMedia` and carried on
  /// [PlaybackContext]; the player resolves the next title off the session it
  /// was launched with, never the catalogue.
  Future<bool> autoPlayNextVideo() async =>
      (await _storage.read(key: _kAutoPlayNext)) == 'true';

  Future<void> setAutoPlayNextVideo(bool value) async {
    if (value) {
      await _write(key: _kAutoPlayNext, value: 'true');
    } else {
      await _delete(key: _kAutoPlayNext);
    }
  }

  /// How auto-advance treats a next title that was already played. A no-op
  /// until [autoPlayNextVideo] is on; absent reads as
  /// [NextVideoPlayedBehavior.resumeOrSkip]. The enum owns the encoding, so
  /// this store carries an opaque string (same contract as
  /// [rawVodCardOrientation]).
  Future<NextVideoPlayedBehavior> nextVideoPlayedBehavior() async =>
      NextVideoPlayedBehavior.parse(
        await _storage.read(key: _kNextVideoBehavior),
      );

  Future<void> setNextVideoPlayedBehavior(NextVideoPlayedBehavior value) async {
    // The default is absence, so writing it back would make the keychain look
    // like a choice the user made.
    if (value == NextVideoPlayedBehavior.resumeOrSkip) {
      await _delete(key: _kNextVideoBehavior);
    } else {
      await _write(key: _kNextVideoBehavior, value: value.storageValue);
    }
  }

  /// How far one Left/Right press, or one `-N`/`+N` tap, moves a VOD position
  /// (VOD/series only — live has no scrubber on any surface).
  ///
  /// Absent, or a value this build does not recognise, reads as
  /// [kDefaultSeekStepSeconds] (10 s — the step this preference replaced), so an
  /// install that never opens Settings seeks exactly as it always has. The
  /// allowed ladder lives in `player/seek_step.dart`; this store keeps only the
  /// number, and normalising on read means a hand-edited keychain cannot put a
  /// nonsense step on screen.
  Future<int> seekStepSeconds() async => normalizeSeekStep(
    int.tryParse(await _storage.read(key: _kSeekStepSeconds) ?? ''),
  );

  Future<void> setSeekStepSeconds(int value) async {
    final step = normalizeSeekStep(value);
    // Store the default as absence, the same contract as every other toggle
    // here: a written key should mean a choice the user actually made.
    if (step == kDefaultSeekStepSeconds) {
      await _delete(key: _kSeekStepSeconds);
    } else {
      await _write(key: _kSeekStepSeconds, value: '$step');
    }
  }

  // ---------------------------------------------------------------------------
  // Cloud server (option D: the server is a per-device setting, not a build
  // constant). See `cloud/runtime-server.md`.
  //
  // Three keys rather than one JSON blob: they are written once at setup and
  // read once at boot, and a partially written blob would read as "no server"
  // (silently losing the pairing) where separate keys fail the same way but
  // stay debuggable in the keychain.
  // ---------------------------------------------------------------------------

  static const _kCloudServerUrl = 'cloud_server_url';
  static const _kCloudServerKey = 'cloud_server_key';
  static const _kCloudServerPanel = 'cloud_server_panel';

  /// The server this device is configured to use, or null when none is set.
  ///
  /// Values are normalized by [CloudEndpoint.parse]; a stored value that no
  /// longer parses (hand-edited, older shape) reads as "not configured" rather
  /// than putting an unusable client on the boot path.
  Future<CloudEndpoint?> cloudEndpoint() async {
    final url = await _storage.read(key: _kCloudServerUrl);
    final key = await _storage.read(key: _kCloudServerKey);
    if (url == null || key == null) return null;
    final panel = await _storage.read(key: _kCloudServerPanel);
    // A hand-edited or older panel value must not throw away the server: fall
    // back to the server address, which is where a self-hosted stack serves it.
    return CloudEndpoint.parse(url: url, anonKey: key, panelUrl: panel) ??
        CloudEndpoint.parse(url: url, anonKey: key);
  }

  Future<void> setCloudEndpoint(CloudEndpoint endpoint) async {
    await _write(key: _kCloudServerUrl, value: endpoint.url);
    await _write(key: _kCloudServerKey, value: endpoint.anonKey);
    await _write(key: _kCloudServerPanel, value: endpoint.panelUrl);
  }

  Future<void> clearCloudEndpoint() async {
    await _delete(key: _kCloudServerUrl);
    await _delete(key: _kCloudServerKey);
    await _delete(key: _kCloudServerPanel);
  }

  // ---------------------------------------------------------------------------
  // Per-device settings backup (cloud sync).
  //
  // Everything stored as `app_*` plus the profile-picker preference is a
  // preference this device wants back after a reinstall. `cloud_*` is the
  // connection itself (it cannot be fetched before it is configured) and the
  // local-profile keys are profile data, not settings — both are excluded.
  // The marker is written by the sync service and is excluded too.
  // ---------------------------------------------------------------------------

  static const String _kSyncedPrefix = 'app_';
  static const String _kProfilePickerStartup = 'profile_picker_startup';
  static const String _kCloudSettingsSyncedAt = 'app_settings_cloud_synced_at';

  /// Bumped whenever a synced preference changes. `SettingsAutoSync` debounces
  /// a push from it; nothing else listens.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static bool _isSyncedSetting(String key) =>
      key.startsWith(_kSyncedPrefix) || key == _kProfilePickerStartup;

  Future<void> _write({required String key, required String value}) async {
    await _storage.write(key: key, value: value);
    if (_isSyncedSetting(key) && key != _kCloudSettingsSyncedAt) {
      changes.value++;
    }
  }

  Future<void> _delete({required String key}) async {
    await _storage.delete(key: key);
    if (_isSyncedSetting(key) && key != _kCloudSettingsSyncedAt) {
      changes.value++;
    }
  }

  /// The preference map sent to `push_device_settings` (values are the raw
  /// keychain strings, so no enum/format knowledge is duplicated here).
  Future<Map<String, String>> settingsForCloud() async {
    final all = await _storage.readAll();
    return <String, String>{
      for (final entry in all.entries)
        if (_isSyncedSetting(entry.key) && entry.key != _kCloudSettingsSyncedAt)
          entry.key: entry.value,
    };
  }

  /// Replaces every synced preference with [settings]. Keys absent from the
  /// map are deleted, which is how a default-valued preference is restored
  /// (the app stores defaults as absence).
  Future<void> applyCloudSettings(Map<String, String> settings) async {
    final all = await _storage.readAll();
    for (final key in all.keys.toList()) {
      if (_isSyncedSetting(key) && key != _kCloudSettingsSyncedAt) {
        await _storage.delete(key: key);
      }
    }
    for (final entry in settings.entries) {
      if (!_isSyncedSetting(entry.key) ||
          entry.key == _kCloudSettingsSyncedAt ||
          entry.value.isEmpty) {
        continue;
      }
      await _storage.write(key: entry.key, value: entry.value);
    }
    changes.value++;
  }

  /// Server `updated_at` of the last applied/pushed device settings, or null
  /// on a keychain that never synced (a fresh install).
  Future<DateTime?> cloudSettingsSyncedAt() async {
    final raw = await _storage.read(key: _kCloudSettingsSyncedAt);
    return raw == null ? null : DateTime.tryParse(raw)?.toUtc();
  }

  Future<void> setCloudSettingsSyncedAt(DateTime value) => _storage.write(
    key: _kCloudSettingsSyncedAt,
    value: value.toUtc().toIso8601String(),
  );
}
