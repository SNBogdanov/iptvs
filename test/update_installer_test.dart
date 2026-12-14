import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/update_installer.dart';
import 'package:iptvs/data/update_manifest.dart';

final _artifact = ReleaseArtifact(
  platform: 'android',
  url: Uri.parse('https://github.com/SNBogdanov/iptvs/releases/download/v1.4.2/artifact.apk'),
  filename: 'iptvs-1.4.2-android.apk',
  byteSize: 5,
  sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('accepts the signed byte size and digest', () {
    expect(
      () => validateDownloadedArtifact(
        artifact: _artifact,
        receivedBytes: 5,
        sha256Digest: _artifact.sha256,
      ),
      returnsNormally,
    );
  });

  test('rejects a truncated or extended artifact', () {
    for (final size in [4, 6]) {
      expect(
        () => validateDownloadedArtifact(
          artifact: _artifact,
          receivedBytes: size,
          sha256Digest: _artifact.sha256,
        ),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('rejects an artifact with a different digest', () {
    expect(
      () => validateDownloadedArtifact(
        artifact: _artifact,
        receivedBytes: 5,
        sha256Digest:
            'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  group('cached Android update', () {
    late Directory cache;
    late File apk;
    late ReleaseArtifact artifact;

    setUp(() async {
      cache = await Directory.systemTemp.createTemp('iptvs-update-test-');
      apk = File('${cache.path}/iptvs-1.4.2-android.apk');
      final bytes = [1, 2, 3, 4, 5];
      await apk.writeAsBytes(bytes);
      artifact = ReleaseArtifact(
        platform: 'android',
        url: Uri.parse('https://github.com/SNBogdanov/iptvs/releases/download/v1.4.2/artifact.apk'),
        filename: 'iptvs-1.4.2-android.apk',
        byteSize: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
    });

    tearDown(() => cache.delete(recursive: true));

    test('revalidates an unchanged cache-owned APK', () async {
      await validateCachedArtifact(apk, artifact, tempDirectory: cache);
    });

    test('rejects bytes changed during a settings detour', () async {
      await apk.writeAsBytes([5, 4, 3, 2, 1]);
      await expectLater(
        validateCachedArtifact(apk, artifact, tempDirectory: cache),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects a matching file outside the owned cache', () async {
      final outside = await Directory.systemTemp.createTemp('iptvs-outside-');
      addTearDown(() => outside.delete(recursive: true));
      final file = await apk.copy('${outside.path}/${artifact.filename}');
      await expectLater(
        validateCachedArtifact(file, artifact, tempDirectory: cache),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  test(
    'install permission request waits for and returns native result',
    () async {
      const channel = MethodChannel('iptvs/updates');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'requestInstallPermission');
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final installer = UpdateInstaller();
      addTearDown(installer.close);

      expect(await installer.requestInstallPermission(), isTrue);
    },
  );

  group('Windows MSI update script', () {
    final script = windowsMsiUpdateScript(
      pid: 42,
      msiPath: r"C:\Users\O'Brien\update.msi",
    );

    test('quotes user-controlled paths and waits for this process', () {
      expect(script, contains(r"$msiPath = 'C:\Users\O''Brien\update.msi'"));
      expect(script, contains('Wait-Process -Id 42'));
    });

    test('installs quietly and asks before relaunching', () {
      expect(script, contains("'msiexec.exe'"));
      expect(script, contains("'/i', \$msiPath, '/qn', '/norestart'"));
      expect(script, contains(r'HKLM:\SOFTWARE\SNBogdanov\IPTVS'));
      expect(script, contains(r"Join-Path $installDir 'iptvs.exe'"));
    });

    test('says which version was installed and starts it only when asked', () {
      // The app has already closed by the time this runs, so the helper is the
      // one thing that can tell the user the update succeeded — and when it is
      // safe to open the app again.
      expect(script, contains('IPTVS update complete'));
      expect(script, contains(r'$version has been installed.'));
      expect(script, contains('MessageBoxButtons]::YesNo'));
      expect(
        script,
        contains(r'if ($answer -eq [System.Windows.Forms.DialogResult]::Yes)'),
      );
      expect(script, contains('Start-Process \$exe'));
      // A headless/locked session still gets a working update: no prompt means
      // start it immediately, as before.
      expect(script, contains('completion prompt unavailable'));
    });

    test('reports a failed install in a message box, with the log path', () {
      expect(script, contains('IPTVS update failed'));
      expect(script, contains(r'Log: $logPath'));
      expect(script, contains('exit 1'));
    });

    test('accepts a reboot-required result and keeps an MSI log', () {
      expect(script, contains('3010'));
      expect(script, contains('iptvs_msi.log'));
    });

    test('records a transcript so a failed helper is diagnosable', () {
      expect(script, contains('Start-Transcript'));
      expect(script, contains("'iptvs_update.log'"));
    });

    test('writes the started marker before it touches anything', () {
      // The app waits for this file to tell a running helper from a declined
      // UAC prompt. It has to be the first thing the script does, or a failure
      // ahead of it reads as "the helper never started".
      final withMarker = windowsMsiUpdateScript(
        pid: 42,
        msiPath: r'C:\Temp\update.msi',
        startedMarkerPath: r"C:\Temp\iptvs_update.started",
      );
      expect(
        withMarker,
        contains(
          r"Set-Content -LiteralPath 'C:\Temp\iptvs_update.started' -Value $PID",
        ),
      );
      expect(
        withMarker.indexOf('iptvs_update.started'),
        lessThan(withMarker.indexOf(r'$msiPath =')),
        reason: 'the marker must be written before the install begins',
      );
      // No marker path, no line: an older caller keeps a working script.
      expect(windowsUpdateMarkerName, 'iptvs_update.started');
      expect(
        windowsMsiUpdateScript(pid: 42, msiPath: r'C:\Temp\update.msi'),
        isNot(contains('iptvs_update.started')),
      );
    });
  });

  group('Windows MSI updater launch', () {
    final launch = windowsUpdaterLaunch(r'C:\Temp\iptvs_update.ps1');

    test('asks for elevation through Start-Process -Verb RunAs', () {
      expect(launch.executable, 'powershell.exe');
      expect(launch.arguments, contains('-Command'));
      final command = launch.arguments.last;
      expect(command, contains('-Verb RunAs'));
      expect(command, contains("'-File','C:\\Temp\\iptvs_update.ps1'"));
    });

    test('runs the helper script hidden without a profile', () {
      expect(launch.arguments, contains('-NoProfile'));
      expect(launch.arguments, contains('-WindowStyle'));
    });
  });
  group('Linux AppImage update script', () {
    test('waits for the app and swaps whole files', () {
      expect(linuxUpdateScript, contains('kill -0 "\$old_pid"'));
      expect(linuxUpdateScript, contains('mv "\$target" "\$backup"'));
      expect(linuxUpdateScript, contains('mv "\$stage" "\$target"'));
      expect(linuxUpdateScript, contains('chmod 0755 "\$target"'));
    });

    test('restores and relaunches the previous AppImage on failure', () {
      expect(linuxUpdateScript, contains('rm -f "\$target"'));
      expect(linuxUpdateScript, contains('mv "\$backup" "\$target"'));
      expect(linuxUpdateScript, contains('"\$target" >/dev/null 2>&1 &'));
    });
  });
}
