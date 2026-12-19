import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/player/play_open_timeout.dart';

void main() {
  test('returns the value when it lands before the cap', () async {
    String? logged;
    final result = await awaitPlayOpenSideData<int>(
      future: Future.value(42),
      fallback: -1,
      label: 'value',
      timeout: const Duration(milliseconds: 50),
      onTimeout: (message) => logged = message,
    );
    expect(result.value, 42);
    expect(result.timedOut, isFalse);
    expect(logged, isNull);
  });

  test(
    'returns the fallback and logs when the future misses the cap',
    () async {
      final never = Completer<int>();
      String? logged;
      final result = await awaitPlayOpenSideData<int>(
        future: never.future,
        fallback: -1,
        label: 'slow read',
        timeout: const Duration(milliseconds: 20),
        onTimeout: (message) => logged = message,
      );
      expect(result.value, -1);
      expect(result.timedOut, isTrue);
      expect(logged, contains('slow read'));
      expect(logged, contains('20ms'));
    },
  );

  test('propagates non-timeout errors', () async {
    expect(
      () => awaitPlayOpenSideData<int>(
        future: Future<int>.error(StateError('boom')),
        fallback: -1,
        label: 'failing read',
        timeout: const Duration(milliseconds: 50),
      ),
      throwsStateError,
    );
  });
}
