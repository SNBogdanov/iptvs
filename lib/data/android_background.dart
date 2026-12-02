import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Whether Android currently allows this app to run in the background.
///
/// The system decides when a minimized app's process is killed, and it is
/// especially eager on Samsung phones: the task survives in Recents, but the
/// Flutter engine behind the player does not. Returning to a restored player
/// then worked only halfway — play/pause and the menus are local, while every
/// command that crosses into Dart (next/previous, random zapping, the pace
/// menu) had nowhere to go. The player now hands back to a cold app start in
/// that case (see `HdrPlayerActivity`), and this exemption makes the kill much
/// less likely in the first place.
///
/// Android-only by nature: the calls answer `false`/`null` elsewhere, so a
/// caller gates the UI on [Platform.isAndroid] rather than on the answer.
const MethodChannel _channel = MethodChannel('iptvs/device');

/// True when the app is exempt from battery optimisation (the system's
/// "unrestricted" / "no restrictions" state, depending on the OEM wording).
Future<bool> isIgnoringBatteryOptimizations() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _channel.invokeMethod<bool>(
          'isIgnoringBatteryOptimizations',
        ) ??
        false;
  } catch (_) {
    // An older native build, or a device that refuses the query: report the
    // conservative answer rather than crashing a settings screen over it.
    return false;
  }
}

/// Asks the system to exempt the app.
///
/// Returns `launched` when the "Allow … to run in the background?" dialog was
/// shown, `settings` when the device had no handler for it and the list of
/// exempt apps was opened instead, and null when neither could be started.
/// This method says nothing about the user's answer — re-read
/// [isIgnoringBatteryOptimizations] on resume, because the dialog is answered
/// outside this app.
Future<String?> requestIgnoreBatteryOptimizations() async {
  if (!Platform.isAndroid) return null;
  try {
    return await _channel.invokeMethod<String>(
      'requestIgnoreBatteryOptimizations',
    );
  } catch (_) {
    return null;
  }
}

/// Opens the system list of apps exempt from battery optimisation.
///
/// The action for the **already exempt** case: the request dialog has nothing
/// left to ask once the exemption is granted, so tapping it there looked like a
/// dead tile (reported). The list is also where a user reviews or revokes the
/// choice, which makes it useful in both directions.
Future<bool> openBatteryOptimizationSettings() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _channel.invokeMethod<bool>(
          'openBatteryOptimizationSettings',
        ) ??
        false;
  } catch (_) {
    return false;
  }
}
