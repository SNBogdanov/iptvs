import 'package:flutter/foundation.dart' show ValueNotifier;

/// A request for the TV guide, raised by the **player** as it hands the screen
/// back.
///
/// The guide is a Flutter route, and on a television the player is a native
/// Activity with a SurfaceView, so Flutter cannot draw over it: the handover
/// leaves playback first and the channel list then opens the guide.
///
/// A notifier rather than a flag read once after `Navigator.push` returns — that
/// Future does not complete on this path (the native Activity's close disposes
/// the route out from under the navigator), so the list **listens** instead and
/// opens the guide as soon as it is the current route again. The counter is the
/// event: bumping it fires even for two requests in a row.
final ValueNotifier<int> playerGuideRequests = ValueNotifier<int>(0);

/// The channel that was playing when the guide was asked for.
///
/// Carried **with the request**, from the player, which is the only place that
/// knows the answer after a zap. Reading it from the list's own state was wrong
/// by construction: the instance that opens the guide need not be the one that
/// opened the player, so the cursor landed on the first row.
String? playerGuideChannelId;

void requestPlayerGuide({String? channelId}) {
  if (channelId != null) playerGuideChannelId = channelId;
  playerGuideRequests.value++;
}
