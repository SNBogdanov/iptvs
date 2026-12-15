import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../data/app_language.dart';
import '../data/app_settings_store.dart';
import '../data/android_background.dart';
import '../data/device_class.dart';
import '../data/local_profile_store.dart';
import '../data/proxy_config.dart';
import '../data/stream_kind.dart';
import '../data/vod_card_orientation.dart';
import '../l10n/app_localizations.dart';
import '../player/double_tap_action.dart';
import '../player/next_video_policy.dart';
import '../player/player_chrome_prefs.dart';
import '../player/player_controls_prefs.dart';
import '../player/seek_step.dart';
import '../player/tray.dart';
import '../player/window_placement.dart';
import '../theme.dart';
import '../widgets/focusable_card.dart';

/// Global, profile-independent settings (docs/player.md "System tray icon").
///
/// Reachable from the avatar menu whatever profile is active: the settings made
/// here are device preferences, never per-profile ones, and they must keep
/// working across a profile switch.
class SettingsScreen extends StatefulWidget {
  final AppSettingsStore store;

  const SettingsScreen({super.key, required this.store});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  bool? _closeToTray;
  bool? _randomZapping;
  bool? _alwaysOnTop;
  bool? _rememberPlacement;
  bool? _showClock;
  bool? _showPlaybackTimes;
  bool? _showChannelName;

  /// Android's battery-optimisation exemption, or null while it is being read.
  /// Android-only; the tile is absent elsewhere, so nothing reads it there.
  bool? _backgroundAllowed;

  VodCardOrientation? _cards;
  bool? _autoPlayNext;
  bool? _movieQuickPlay;
  NextVideoPlayedBehavior? _nextBehavior;
  int? _seekStep;
  ProxyConfig? _proxy;
  DoubleTapAction? _doubleTap;
  AppLanguage? _language;
  ProfilePickerStartup? _pickerStartup;

  /// Per content kind, whether its **stream** is opened through the proxy.
  /// Absent until [_load] answers; the tiles read `?? false`, the stored
  /// default.
  final Map<StreamKind, bool> _streamProxy = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
    if (Platform.isAndroid) unawaited(_loadBackgroundState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The battery dialog is answered outside this app, so the answer is only
    // knowable on the way back.
    if (state == AppLifecycleState.resumed && Platform.isAndroid) {
      unawaited(_loadBackgroundState());
    }
  }

  Future<void> _loadBackgroundState() async {
    final allowed = await isIgnoringBatteryOptimizations();
    if (!mounted) return;
    if (allowed != _backgroundAllowed) {
      setState(() => _backgroundAllowed = allowed);
    }
  }

  /// Opens the system's "run in the background" prompt (or its exemption
  /// list), then re-reads the state when the user comes back.
  ///
  /// **Already exempt opens the list, not the request dialog.** The dialog has
  /// nothing left to ask in that state and the system silently does nothing,
  /// which made the tile look dead right after the user granted the exemption
  /// in system settings.
  Future<void> _requestBackground() async {
    if (_backgroundAllowed == true) {
      await openBatteryOptimizationSettings();
      return;
    }
    await requestIgnoreBatteryOptimizations();
    await _loadBackgroundState();
  }

  Future<void> _load() async {
    final closeToTray = await widget.store.closeToTray();
    final randomZapping = await widget.store.randomZapping();
    final alwaysOnTop = await widget.store.alwaysOnTop();
    final rememberPlacement = await widget.store.rememberWindowPlacement();
    final showClock = await widget.store.showPlayerClock();
    final showPlaybackTimes = await widget.store.showPlaybackTimes();
    final showChannelName = await widget.store.showChannelName();
    final cards = VodCardOrientation.parse(
      await widget.store.rawVodCardOrientation(),
    );
    final autoPlayNext = await widget.store.autoPlayNextVideo();
    final movieQuickPlay = await widget.store.movieQuickPlay();
    final nextBehavior = await widget.store.nextVideoPlayedBehavior();
    final seekStep = await widget.store.seekStepSeconds();
    final proxyRaw = await widget.store.rawProxyConfig();
    final streamProxy = {
      for (final kind in StreamKind.values)
        kind: await widget.store.streamProxy(kind),
    };
    final doubleTap = DoubleTapAction.parse(
      await widget.store.rawDoubleTapAction(),
    );
    final language = AppLanguage.parse(await widget.store.rawAppLanguage());
    final pickerStartup = await const LocalProfileStore().pickerStartup();
    if (mounted) {
      setState(() {
        _closeToTray = closeToTray;
        _randomZapping = randomZapping;
        _alwaysOnTop = alwaysOnTop;
        _rememberPlacement = rememberPlacement;
        _showClock = showClock;
        _showPlaybackTimes = showPlaybackTimes;
        _showChannelName = showChannelName;
        _cards = cards;
        _autoPlayNext = autoPlayNext;
        _movieQuickPlay = movieQuickPlay;
        _nextBehavior = nextBehavior;
        _seekStep = seekStep;
        _doubleTap = doubleTap;
        _language = language;
        _pickerStartup = pickerStartup;
        _streamProxy
          ..clear()
          ..addAll(streamProxy);
        _proxy = ProxyConfig(
          mode: ProxyMode.parse(proxyRaw?['mode']),
          host: proxyRaw?['host'] ?? '',
          port: int.tryParse(proxyRaw?['port'] ?? '') ?? 0,
        );
      });
    }
  }

  Future<void> _toggleCloseToTray() async {
    final next = !(_closeToTray ?? true);
    setState(() => _closeToTray = next);
    await widget.store.setCloseToTray(next);
    await applyCloseToTray(next);
  }

  Future<void> _toggleMovieQuickPlay() async {
    final next = !(_movieQuickPlay ?? false);
    setState(() => _movieQuickPlay = next);
    await widget.store.setMovieQuickPlay(next);
  }

  Future<void> _toggleRandomZapping() async {
    final next = !(_randomZapping ?? false);
    setState(() => _randomZapping = next);
    await widget.store.setRandomZapping(next);
  }

  /// "Ask for a profile at startup." On = the picker appears whenever there is
  /// a choice to make (the historical `auto` behaviour); off = boot straight
  /// into the last profile, which stays the active one in the keychain. A
  /// profile with a PIN still asks for it — that gate lives in the picker and
  /// is not something this switch may bypass.
  Future<void> _toggleAskForProfile() async {
    final asking =
        (_pickerStartup ?? ProfilePickerStartup.auto) !=
        ProfilePickerStartup.off;
    final next = asking ? ProfilePickerStartup.off : ProfilePickerStartup.auto;
    setState(() => _pickerStartup = next);
    await const LocalProfileStore().setPickerStartup(next);
  }

  Future<void> _toggleAlwaysOnTop() async {
    final next = !(_alwaysOnTop ?? false);
    setState(() => _alwaysOnTop = next);
    alwaysOnTopEnabled.value = next;
    await widget.store.setAlwaysOnTop(next);
    // Turning it off mid-playback must drop the style immediately; turning it
    // on mid-playback must raise it. The active screen re-syncs on its next
    // playback-state change, but this applies the setting's own effect now.
    if (!next) {
      await applyAlwaysOnTop(false);
    }
  }

  Future<void> _toggleRememberPlacement() async {
    final next = !(_rememberPlacement ?? true);
    setState(() => _rememberPlacement = next);
    // Turning it on records the window where it is *now*, rather than waiting
    // for the next hide - otherwise the first run after the switch opens where
    // Windows put it, which is the one run the user is watching for the effect.
    await widget.store.setRememberWindowPlacement(next);
    if (next) {
      await recordWindowPlacement(store: widget.store);
    }
  }

  /// Two shapes only, so this cycles rather than opening a picker: one less
  /// stop for a remote to reach, and the tile's trailing label already prints
  /// which one is current.
  Future<void> _cycleCardOrientation() async {
    final next = otherVodCardOrientation(_cards ?? VodCardOrientation.portrait);
    setState(() => _cards = next);
    // Publishes through the notifier the grid listens to, so the cards behind
    // this route redraw straight away instead of on some later rebuild.
    await setVodCardOrientation(next, store: widget.store);
  }

  Future<void> _toggleShowClock() async {
    final next = !(_showClock ?? true);
    setState(() => _showClock = next);
    // Publishes to the notifier every chrome surface reads, so the next player
    // opened draws the badge the user just asked for. Nothing is listening while
    // this route is up (Settings is unreachable from a player), so a running
    // playback is deliberately left alone rather than repainted mid-session.
    showPlayerClock.value = next;
    await widget.store.setShowPlayerClock(next);
  }

  Future<void> _toggleShowPlaybackTimes() async {
    final next = !(_showPlaybackTimes ?? true);
    setState(() => _showPlaybackTimes = next);
    showPlaybackTimes.value = next;
    await widget.store.setShowPlaybackTimes(next);
  }

  Future<void> _toggleShowChannelName() async {
    final next = !(_showChannelName ?? true);
    setState(() => _showChannelName = next);
    showChannelName.value = next;
    await widget.store.setShowChannelName(next);
  }

  Future<void> _toggleAutoPlayNext() async {
    final next = !(_autoPlayNext ?? false);
    setState(() => _autoPlayNext = next);
    await widget.store.setAutoPlayNextVideo(next);
  }

  /// Cycles System → Custom → Off. A cycle rather than a picker for the same
  /// reason as the other three-way tiles: one focus stop, trailing label prints
  /// the current choice.
  Future<void> _cycleProxyMode() async {
    final current = _proxy ?? const ProxyConfig();
    final next = current.copyWith(mode: current.mode.next);
    setState(() => _proxy = next);
    await setProxyConfig(next, store: widget.store);
  }

  /// Opens the host/port editor. Saving a usable address also switches the mode
  /// to Custom: typing a server and leaving the mode on System would look like
  /// the address was ignored, which is exactly the confusion this setting
  /// exists to avoid.
  Future<void> _editProxyServer() async {
    final current = _proxy ?? const ProxyConfig();
    final edited = await showDialog<ProxyConfig>(
      context: context,
      builder: (context) => _ProxyServerDialog(initial: current),
    );
    if (edited == null) return;
    final value = edited.host.trim().isEmpty || edited.port <= 0
        ? current.copyWith(host: edited.host, port: edited.port)
        : edited.copyWith(mode: ProxyMode.custom);
    setState(() => _proxy = value);
    await setProxyConfig(value, store: widget.store);
  }

  /// Two policies, so this cycles rather than opening a picker — the same
  /// one-less-stop reasoning as the card-shape tile, and the trailing label
  /// already prints which one is current. Its effect is a no-op until
  /// auto-play is on; the subtitle says so.
  Future<void> _cycleNextBehavior() async {
    final next = (_nextBehavior ?? NextVideoPlayedBehavior.resumeOrSkip).other;
    setState(() => _nextBehavior = next);
    await widget.store.setNextVideoPlayedBehavior(next);
  }

  /// A fixed ladder (5/10/15/30/60 s), so this cycles rather than opening a
  /// picker — one less stop for a remote, and the trailing label already prints
  /// the current step. Publishes through the notifier the player chrome reads,
  /// so the next player opened seeks by what the user just chose.
  Future<void> _cycleSeekStep() async {
    final next = nextSeekStep(_seekStep ?? kDefaultSeekStepSeconds);
    setState(() => _seekStep = next);
    seekStepSeconds.value = next;
    await widget.store.setSeekStepSeconds(next);
  }

  /// System → English → Русский, cycled on one tile. Publishes through the
  /// [appLanguage] notifier `MaterialApp` listens to, so the whole UI (this
  /// screen included) switches language the moment the tile is activated — the
  /// trailing label and every localized tile re-render in the new locale.
  Future<void> _cycleLanguage() async {
    final next = nextAppLanguage(_language ?? AppLanguage.system);
    setState(() => _language = next);
    await setAppLanguage(next, store: widget.store);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String onOff(bool value) => value ? l10n.commonOn : l10n.commonOff;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsTitle)),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          children: [
            _SettingTile(
              icon: Icons.language,
              title: l10n.settingsLanguage,
              subtitle: l10n.settingsLanguageSubtitle,
              trailing: switch (_language ?? AppLanguage.system) {
                AppLanguage.system => l10n.languageSystem,
                AppLanguage.english => l10n.languageEnglish,
                AppLanguage.russian => l10n.languageRussian,
              },
              onTap: _cycleLanguage,
            ),
            _SettingTile(
              icon: Icons.switch_account_outlined,
              title: l10n.askProfileTitle,
              subtitle: l10n.askProfileSubtitle,
              trailing:
                  (_pickerStartup ?? ProfilePickerStartup.auto) ==
                      ProfilePickerStartup.off
                  ? l10n.commonOff
                  : l10n.commonOn,
              onTap: _toggleAskForProfile,
            ),
            if (Platform.isWindows)
              _SettingTile(
                icon: Icons.close_fullscreen_outlined,
                title: l10n.closeToTrayTitle,
                subtitle: l10n.closeToTraySubtitle,
                trailing: onOff(_closeToTray ?? true),
                onTap: _toggleCloseToTray,
              ),
            _SettingTile(
              icon: Icons.shuffle,
              title: l10n.randomZappingTitle,
              subtitle: l10n.randomZappingSubtitle,
              trailing: onOff(_randomZapping ?? false),
              onTap: _toggleRandomZapping,
            ),
            if (Platform.isWindows)
              _SettingTile(
                icon: Icons.vertical_align_top,
                title: l10n.alwaysOnTopTitle,
                subtitle: l10n.alwaysOnTopSubtitle,
                trailing: onOff(_alwaysOnTop ?? false),
                onTap: _toggleAlwaysOnTop,
              ),
            if (Platform.isWindows)
              _SettingTile(
                icon: Icons.crop_free,
                title: l10n.rememberPlacementTitle,
                subtitle: l10n.rememberPlacementSubtitle,
                trailing: onOff(_rememberPlacement ?? true),
                onTap: _toggleRememberPlacement,
              ),
            _SettingTile(
              icon: Icons.grid_view_outlined,
              title: l10n.cardShapeTitle,
              subtitle: l10n.cardShapeSubtitle,
              trailing: switch (_cards ?? VodCardOrientation.portrait) {
                VodCardOrientation.portrait => l10n.cardShapePortrait,
                VodCardOrientation.landscape => l10n.cardShapeLandscape,
              },
              onTap: _cycleCardOrientation,
            ),
            _SettingTile(
              icon: Icons.play_circle_outline,
              title: l10n.movieQuickPlayTitle,
              subtitle: l10n.movieQuickPlaySubtitle,
              trailing: onOff(_movieQuickPlay ?? false),
              onTap: _toggleMovieQuickPlay,
            ),
            _SettingTile(
              icon: Icons.skip_next_outlined,
              title: l10n.autoPlayNextTitle,
              subtitle: l10n.autoPlayNextSubtitle,
              trailing: onOff(_autoPlayNext ?? false),
              onTap: _toggleAutoPlayNext,
            ),
            _SettingTile(
              icon: Icons.replay_circle_filled_outlined,
              title: l10n.nextBehaviorTitle,
              subtitle: l10n.nextBehaviorSubtitle,
              trailing: switch (_nextBehavior ??
                  NextVideoPlayedBehavior.resumeOrSkip) {
                NextVideoPlayedBehavior.resumeOrSkip =>
                  l10n.nextBehaviorContinueSkip,
                NextVideoPlayedBehavior.startOver => l10n.nextBehaviorStartOver,
              },
              onTap: _cycleNextBehavior,
            ),
            _SettingTile(
              icon: Icons.schedule_outlined,
              title: l10n.playerClockTitle,
              subtitle: l10n.playerClockSubtitle,
              trailing: onOff(_showClock ?? true),
              onTap: _toggleShowClock,
            ),
            _SettingTile(
              icon: Icons.timelapse_outlined,
              title: l10n.playbackTimeTitle,
              subtitle: l10n.playbackTimeSubtitle,
              trailing: onOff(_showPlaybackTimes ?? true),
              onTap: _toggleShowPlaybackTimes,
            ),
            _SettingTile(
              icon: Icons.fast_forward_outlined,
              title: l10n.seekStepTitle,
              subtitle: l10n.seekStepSubtitle,
              trailing: l10n.secondsShort(_seekStep ?? kDefaultSeekStepSeconds),
              onTap: _cycleSeekStep,
            ),
            _SettingTile(
              icon: Icons.label_outline,
              title: l10n.channelNameTitle,
              subtitle: l10n.channelNameSubtitle,
              trailing: onOff(_showChannelName ?? true),
              onTap: _toggleShowChannelName,
            ),
            _SettingTile(
              icon: Icons.vpn_lock_outlined,
              title: l10n.proxyTitle,
              subtitle: l10n.proxySubtitle,
              trailing: switch ((_proxy ?? const ProxyConfig()).mode) {
                ProxyMode.system => l10n.proxyModeSystem,
                ProxyMode.custom => l10n.proxyModeCustom,
                ProxyMode.off => l10n.proxyModeOff,
              },
              onTap: _cycleProxyMode,
            ),
            _SettingTile(
              icon: Icons.dns_outlined,
              title: l10n.proxyServerTitle,
              subtitle: l10n.proxyServerSubtitle,
              trailing: _proxyServerLabel(),
              onTap: _editProxyServer,
            ),
            // The proxy above describes how the app reaches a provider's API
            // and guides. A video stream is a different connection — opened by
            // the player, not by the app's own HTTP client — so it gets its own
            // switch, per kind, and defaults off (the direct route every build
            // had before these existed).
            for (final kind in StreamKind.values)
              _SettingTile(
                icon: switch (kind) {
                  StreamKind.live => Icons.live_tv_outlined,
                  StreamKind.movie => Icons.movie_outlined,
                  StreamKind.series => Icons.video_library_outlined,
                },
                title: l10n.streamProxyTitle(switch (kind) {
                  StreamKind.live => l10n.kindLive,
                  StreamKind.movie => l10n.kindMovies,
                  StreamKind.series => l10n.kindSeries,
                }),
                subtitle: switch (kind) {
                  StreamKind.live => l10n.streamProxyLiveSubtitle,
                  StreamKind.movie => l10n.streamProxyMovieSubtitle,
                  StreamKind.series => l10n.streamProxySeriesSubtitle,
                },
                trailing: onOff(_streamProxy[kind] ?? false),
                onTap: () => _toggleStreamProxy(kind),
              ),
            _SettingTile(
              icon: Icons.tune,
              title: l10n.playerControlsTitle,
              subtitle: l10n.playerControlsSubtitle,
              trailing: _playerControlsTrailing(l10n),
              onTap: _openPlayerControls,
            ),
            // Touch gestures: only the phone/tablet surfaces wire them. A TV has
            // a remote; a desktop overlay keeps the double *click* as "toggle
            // fullscreen" and never reads this setting.
            if (hasTouchPlayerGestures)
              _SettingTile(
                icon: Icons.touch_app_outlined,
                title: l10n.doubleTapTitle,
                subtitle: l10n.doubleTapSubtitle,
                trailing: switch (_doubleTap ?? DoubleTapAction.previousNext) {
                  DoubleTapAction.previousNext => l10n.doubleTapPrevNext,
                  DoubleTapAction.seek => l10n.doubleTapSeek,
                },
                onTap: _cycleDoubleTap,
              ),
            if (Platform.isAndroid && hasTouchPlayerGestures)
              _SettingTile(
                icon: Icons.swap_horiz_outlined,
                title: l10n.swipeSidesTitle,
                subtitle: l10n.swipeSidesSubtitle,
                trailing: volumeSwipeOnLeft.value
                    ? l10n.swipeVolumeLeft
                    : l10n.swipeBrightnessLeft,
                onTap: _toggleSwipeSides,
              ),
            // Android kills a minimized app at will; the exemption makes that
            // far less likely, which is what stops a player in Recents from
            // coming back without its Dart half (see android_background.dart).
            if (Platform.isAndroid)
              _SettingTile(
                icon: Icons.battery_saver_outlined,
                title: l10n.backgroundTitle,
                subtitle: l10n.backgroundSubtitle,
                trailing: switch (_backgroundAllowed) {
                  true => l10n.backgroundAllowed,
                  false => l10n.backgroundNotAllowed,
                  null => '…',
                },
                // Already allowed taps through to the system list, so the tile
                // always answers a press.
                onTap: _requestBackground,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _cycleDoubleTap() async {
    final current = _doubleTap ?? DoubleTapAction.previousNext;
    final next = current.other;
    setState(() => _doubleTap = next);
    await setDoubleTapAction(next, store: widget.store);
  }

  /// Flips which side of the picture the volume swipe lives on.
  ///
  /// The tile's trailing label reads [volumeSwipeOnLeft] directly, so a
  /// `setState` is only there to repaint this route; the notifier is what the
  /// next player session reads from the `open` payload.
  Future<void> _toggleSwipeSides() async {
    final next = !volumeSwipeOnLeft.value;
    volumeSwipeOnLeft.value = next;
    setState(() {});
    await widget.store.setPlayerVolumeSwipeOnLeft(next);
  }

  /// Flips whether [kind]'s **stream** itself is fetched through the proxy.
  ///
  /// Takes effect on the next stream opened: the value is read when a player
  /// route resolves its stream, so a playing video never changes route mid-way.
  Future<void> _toggleStreamProxy(StreamKind kind) async {
    final next = !(_streamProxy[kind] ?? false);
    setState(() => _streamProxy[kind] = next);
    await widget.store.setStreamProxy(kind, next);
  }

  Future<void> _openPlayerControls() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const PlayerControlsScreen()),
    );
    // The tile's trailing count reads the notifier directly, so only a rebuild
    // of this route is needed after the sub-screen pops.
    if (mounted) setState(() {});
  }

  /// "All" or "n of m", counted over the controls **this device** offers: a
  /// television has no picture-in-picture, so a total that included it would
  /// read "9 of 10" on a screen that only lists nine rows.
  String _playerControlsTrailing(AppLocalizations l10n) {
    final available = playerControlsForDevice();
    final prefs = playerControlsPrefs.value;
    if (prefs.hidden.isEmpty) return l10n.playerControlsAll;
    final shown = available.where(prefs.shows).length;
    return l10n.playerControlsCount(shown, available.length);
  }

  String _proxyServerLabel() {
    final proxy = _proxy ?? const ProxyConfig();
    if (proxy.host.trim().isEmpty || proxy.port <= 0) return '—';
    return '${proxy.host.trim()}:${proxy.port}';
  }
}

/// Host/port editor for the Custom proxy mode.
///
/// Two text fields rather than a single `host:port` string: a phone keyboard is
/// the common case, and parsing a colon out of typed input is a failure mode
/// with no upside — the port field can be numeric and clamped there.
class _ProxyServerDialog extends StatefulWidget {
  final ProxyConfig initial;

  const _ProxyServerDialog({required this.initial});

  @override
  State<_ProxyServerDialog> createState() => _ProxyServerDialogState();
}

class _ProxyServerDialogState extends State<_ProxyServerDialog> {
  late final TextEditingController _host = TextEditingController(
    text: widget.initial.host,
  );
  late final TextEditingController _port = TextEditingController(
    text: widget.initial.port > 0 ? '${widget.initial.port}' : '',
  );
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  void _save() {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim());
    if (host.isEmpty && _port.text.trim().isEmpty) {
      // Clearing both is how a user removes an address they no longer need;
      // it is not an error.
      Navigator.of(context).pop(widget.initial.copyWith(host: '', port: 0));
      return;
    }
    if (host.isEmpty) {
      setState(
        () => _error = AppLocalizations.of(context).proxyErrorHost,
      );
      return;
    }
    if (port == null || port <= 0 || port > 65535) {
      setState(
        () => _error = AppLocalizations.of(context).proxyErrorPort,
      );
      return;
    }
    Navigator.of(context).pop(widget.initial.copyWith(host: host, port: port));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.proxyServerTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _host,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: l10n.proxyHostLabel,
              hintText: '192.168.1.4',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _port,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: l10n.proxyPortLabel,
              hintText: '8888',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppColors.accent)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(onPressed: _save, child: Text(l10n.commonSave)),
      ],
    );
  }
}

/// A single focus-stop toggle row, mirroring the source-settings tiles so the
/// D-pad needs no sub-menu and the trailing indicator is a "On"/"Off" label
/// rather than a separately-focusable [Switch].
class _SettingTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String trailing;
  final VoidCallback onTap;

  const _SettingTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FocusableCard(
      onTap: onTap,
      scrollOnFocus: false,
      debugLabel: 'settings.$title',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.textLo),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textLo,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              trailing,
              style: TextStyle(
                color: trailing == l10n.commonOn
                    ? AppColors.accent
                    : AppColors.textLo,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which optional controls the player's chrome draws.
///
/// A route of its own rather than ten more rows in Settings: the parent list is
/// already long, and this is one coherent question ("what does the player look
/// like") asked because the overlay felt cluttered. Every row is a plain
/// toggle — the trailing "On"/"Off" is the state and the tap is the only
/// action, the same one-focus-stop rule the rest of Settings uses.
class PlayerControlsScreen extends StatelessWidget {
  const PlayerControlsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.playerControlsTitle)),
      body: SafeArea(
        top: false,
        child: ListenableBuilder(
          // The seek row's label prints the configured step, so this screen
          // rebuilds when it changes too — the same notifier the player reads.
          listenable: Listenable.merge([playerControlsPrefs, seekStepSeconds]),
          builder: (context, _) {
            final prefs = playerControlsPrefs.value;
            final step = seekStepSeconds.value;
            // A television offers no picture-in-picture, so its row is not
            // drawn at all — see [playerControlsForDevice].
            final available = playerControlsForDevice().toSet();
            Widget tile(PlayerControl control) => _SettingTile(
              icon: _iconFor(control),
              title: _titleFor(control, step, l10n),
              subtitle: _subtitleFor(control, step, l10n),
              trailing: prefs.shows(control) ? l10n.commonOn : l10n.commonOff,
              onTap: () => unawaited(
                setPlayerControlVisible(control, !prefs.shows(control)),
              ),
            );
            return ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: [
                _GroupLabel(l10n.playerControlsGroupTransport),
                for (final control in const [
                  PlayerControl.previousNext,
                  PlayerControl.seek10,
                  PlayerControl.mute,
                  PlayerControl.volume,
                ])
                  if (available.contains(control)) tile(control),
                _GroupLabel(l10n.playerControlsGroupButtons),
                for (final control in const [
                  PlayerControl.quickList,
                  PlayerControl.guide,
                  PlayerControl.favorite,
                  PlayerControl.subtitles,
                  PlayerControl.aspect,
                  PlayerControl.pip,
                  PlayerControl.info,
                ])
                  if (available.contains(control)) tile(control),
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                    l10n.playerControlsFooter,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  static IconData _iconFor(PlayerControl control) => switch (control) {
    PlayerControl.previousNext => Icons.skip_next_outlined,
    PlayerControl.seek10 => Icons.replay_10_outlined,
    PlayerControl.mute => Icons.volume_off_outlined,
    PlayerControl.volume => Icons.linear_scale,
    PlayerControl.quickList => Icons.format_list_bulleted,
    PlayerControl.guide => Icons.calendar_view_day_rounded,
    PlayerControl.favorite => Icons.star_outline_rounded,
    PlayerControl.subtitles => Icons.closed_caption_outlined,
    PlayerControl.aspect => Icons.aspect_ratio,
    PlayerControl.pip => Icons.picture_in_picture_alt_outlined,
    PlayerControl.info => Icons.info_outline,
  };

  /// The row's title. Only the seek row varies: its number is the
  /// **configured** step. Localized here rather than through
  /// [playerControlTitle], whose English strings are pinned by unit tests.
  static String _titleFor(
    PlayerControl control,
    int step,
    AppLocalizations l10n,
  ) => switch (control) {
    PlayerControl.previousNext => l10n.playerControlPrevNext,
    PlayerControl.seek10 => l10n.playerControlSeek(step),
    PlayerControl.mute => l10n.playerControlMute,
    PlayerControl.volume => l10n.playerControlVolume,
    PlayerControl.quickList => l10n.playerControlQuickList,
    PlayerControl.guide => l10n.playerControlGuide,
    PlayerControl.favorite => l10n.playerControlFavorite,
    PlayerControl.subtitles => l10n.playerControlSubtitles,
    PlayerControl.aspect => l10n.playerControlAspect,
    PlayerControl.pip => l10n.playerControlPip,
    PlayerControl.info => l10n.playerControlInfo,
  };

  static String _subtitleFor(
    PlayerControl control,
    int step,
    AppLocalizations l10n,
  ) => switch (control) {
    PlayerControl.previousNext => l10n.playerControlSubPrevNext,
    PlayerControl.seek10 => l10n.playerControlSubSeek(step),
    PlayerControl.mute => l10n.playerControlSubMute,
    PlayerControl.volume => l10n.playerControlSubVolume,
    PlayerControl.quickList => l10n.playerControlSubQuickList,
    PlayerControl.guide => l10n.playerControlSubGuide,
    PlayerControl.favorite => l10n.playerControlSubFavorite,
    PlayerControl.subtitles => l10n.playerControlSubSubtitles,
    PlayerControl.aspect => l10n.playerControlSubAspect,
    PlayerControl.pip => l10n.playerControlSubPip,
    PlayerControl.info => l10n.playerControlSubInfo,
  };
}

class _GroupLabel extends StatelessWidget {
  final String text;

  const _GroupLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, top: 2),
      child: Text(
        text,
        style: const TextStyle(color: AppColors.textLo, fontSize: 12),
      ),
    );
  }
}
