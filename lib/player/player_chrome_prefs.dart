import 'package:flutter/foundation.dart';

import '../data/app_settings_store.dart';
import 'seek_step.dart';

/// Whether the player's wall-clock badge is drawn. Default **true** — the
/// clock every surface draws today.
///
/// Mirrored as a notifier for the same reason [alwaysOnTopEnabled] is: the
/// settings screen and the player chrome have to agree, and the chrome is built
/// from a value that has to be readable **synchronously** on the first frame,
/// because the badge is one `Text`/`Badge`/`BadgeLabel` inside a layout that a
/// late arrival would visibly repaint.
///
/// Deliberately *not* a clock drawn over hidden video. This hides the existing
/// badge; it never adds a persistent one, on any surface.
final ValueNotifier<bool> showPlayerClock = ValueNotifier<bool>(true);

/// Whether the VOD position/duration readout is drawn beside the scrubber.
/// Default true; hides the labels and keeps the bar draggable.
final ValueNotifier<bool> showPlaybackTimes = ValueNotifier<bool>(true);

/// Whether the channel/title name is drawn. Default **true** — the name the
/// chrome's top bar already carries.
///
/// The peer of [showPlayerClock] for the picture's other side: the shared
/// overlay keeps the name on screen **top-left** while the chrome is down,
/// mirroring the clock badge it keeps top-right.
final ValueNotifier<bool> showChannelName = ValueNotifier<bool>(true);

/// How far one Left/Right press, or one `-N`/`+N` tap, moves a VOD position,
/// in seconds. Default [kDefaultSeekStepSeconds] (10).
///
/// The peer of the toggles above, and a notifier for the same reason: the
/// Settings tile and the player chrome must agree, and the chrome reads it
/// **synchronously** — the `-N`/`+N` button labels and the arrow-step amount are
/// drawn from it on the frame the chrome appears. Unlike the toggles it is not a
/// bool, so [kSeekStepChoices] is the whole vocabulary and [normalizeSeekStep]
/// guards the read.
final ValueNotifier<int> seekStepSeconds = ValueNotifier<int>(
  kDefaultSeekStepSeconds,
);

/// Which side of the Android player's picture adjusts the **volume** on a
/// vertical swipe; the other side adjusts the **brightness**.
///
/// Default true (volume left), and a notifier for the same reason the chrome
/// toggles above are: the native player reads it **synchronously** when it is
/// handed the `open` payload, and the Settings tile has to agree with what the
/// next session will do. Session-wide and device-wide — not per source — because
/// it describes the hand, not the catalogue.
final ValueNotifier<bool> volumeSwipeOnLeft = ValueNotifier<bool>(true);

/// The device-wide aspect mode, as an [AspectMode.label], or null when the user
/// has never chosen one (the player then picks a platform default).
///
/// A notifier for the same reason as the others: a choice made in one player
/// applies to the next, synchronously, without re-reading the keychain, and the
/// Settings-independent nature of it (no tile) makes this the only channel.
/// `lib/player/aspect_mode.dart` owns the label vocabulary; this stays a string
/// so `lib/data/` keeps no dependency on the player package.
final ValueNotifier<String?> playerAspectLabel = ValueNotifier<String?>(null);

/// Whether the player's control row draws the "TV guide" button (live only).
/// The long press on the picture is the same action, so hiding the button is a
/// way to keep the row short, not to lose the guide.
final ValueNotifier<bool> showGuideButton = ValueNotifier<bool>(true);

/// Reads the persisted preferences into the notifiers, so the chrome reflects
/// the saved values from the first frame.
///
/// **Awaited** from `main()` before `runApp`, unlike the neighbouring
/// `unawaited` preference loads. Those push a runner window style and cannot be
/// observed in a frame; these gate chrome that is on screen at t=0, so a load
/// that landed after the first paint would briefly draw the clock the user had
/// turned off. All are local keychain reads (the Windows backend is a DPAPI
/// file), so the cost is a file read either way.
Future<void> loadPlayerChromePrefs({AppSettingsStore? store}) async {
  final settings = store ?? const AppSettingsStore();
  showPlayerClock.value = await settings.showPlayerClock();
  showPlaybackTimes.value = await settings.showPlaybackTimes();
  showChannelName.value = await settings.showChannelName();
  showGuideButton.value = await settings.showPlayerGuideButton();
  seekStepSeconds.value = await settings.seekStepSeconds();
  volumeSwipeOnLeft.value = await settings.playerVolumeSwipeOnLeft();
  playerAspectLabel.value = await settings.playerAspectMode();
}
