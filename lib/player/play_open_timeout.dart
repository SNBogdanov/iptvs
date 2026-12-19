import 'dart:async';

/// Bound on the side reads the VOD launch path does before pushing the player
/// route (saved position, auto-advance preferences). A background guide/catalog
/// write can hold the single SQLite connection behind one long transaction; the
/// player must still open promptly instead of leaving the list's resolving bar
/// running until the write finishes.
const Duration kPlayOpenSideDataTimeout = Duration(milliseconds: 1500);

/// Awaits [future] up to [timeout], returning [fallback] and `timedOut: true`
/// instead of throwing on timeout. Non-timeout errors still propagate, so the
/// caller's normal error handling is unchanged.
Future<({T value, bool timedOut})> awaitPlayOpenSideData<T>({
  required Future<T> future,
  required T fallback,
  required String label,
  Duration timeout = kPlayOpenSideDataTimeout,
  void Function(String message)? onTimeout,
}) async {
  try {
    return (value: await future.timeout(timeout), timedOut: false);
  } on TimeoutException {
    onTimeout?.call(
      'play open proceeded without $label '
      '(timed out after ${timeout.inMilliseconds}ms)',
    );
    return (value: fallback, timedOut: true);
  }
}
