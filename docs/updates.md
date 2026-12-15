# In-app updates — full detail

The app self-updates from its own **GitHub Releases** (`SNBogdanov/iptvs`; the `release.yml`
pipeline attaches the per-ABI Android APKs, the universal fallback APK, `iptvs-<ver>.msi` and an
**`update.json`** manifest to a `v<ver>` tag).
The compact rules live in CLAUDE.md; read this before changing the update flow, the release
pipeline, or the update dialog.

The manifest shape follows `tremotesf`: one object per platform with a direct URL, byte size and
SHA-256, read from `releases/latest/download/update.json` (no GitHub API, no rate limit, no
signature — the trust anchor is HTTPS to GitHub plus the per-file hash):

```json
{
  "version": "1.2.3",
  "minimum_version": "1.0.0",
  "windows": {"url": "…/iptvs-1.2.3.msi", "size": 73422891, "sha256": "…"},
  "android": {"url": "…/iptvs-1.2.3-android.apk", "size": 157054876, "sha256": "…"},
  "android_arm64_v8a": {"url": "…/iptvs-1.2.3-android-arm64-v8a.apk", "size": 58123456, "sha256": "…"},
  "android_armeabi_v7a": {"url": "…/iptvs-1.2.3-android-armeabi-v7a.apk", "size": 55123456, "sha256": "…"},
  "android_x86_64": {"url": "…/iptvs-1.2.3-android-x86_64.apk", "size": 59123456, "sha256": "…"}
}
```

**Android is keyed by ABI.** Since 1.0.6 the pipeline builds `flutter build apk --split-per-abi`, so
a phone or TV downloads the ~60 MB split for its own ABI instead of the ~150 MB universal file. The
client resolves the entry in `ReleaseManifest.androidArtifact` from `Abi.current()` —
`android-arm64-v8a`, `android-armeabi-v7a`, `android-x86_64` (`androidPlatformForAbi`) — and
**falls back to the flat `android` entry** when the release has no split for that ABI. The flat
`android` entry is also what a client older than 1.0.6 reads: it knows nothing about the `android_*`
keys, which its parser ignores like any other unknown key.

`--split-per-abi` normally prefixes each APK's `versionCode` with an ABI number (arm64 →
`2_000_000 + code`). The pipeline passes `-Pforce-version-code-ignoring-abi=true`, so every split
carries the same `versionCodeFromName(version)` as the universal APK (`android/app/build.gradle.kts`)
— the split upgrades the universal install it replaces, and a split/universal mix at the same version
is not a downgrade. **Always pass that property together with `--split-per-abi`** for anything that
lands on a device; without it the version scheme and the codes a device sees disagree.

The universal APK (and the flat `android` key) is a **transition fallback**: it is built for the one
release that introduces splits, so installs too old to know about `android_*` still get offered an
update. Drop both once every install in the wild is ABI-aware, leaving the `android_*` keys alone.

**There is no `linux` entry, and this fork publishes no Linux build**: Linux is untested here, so no
AppImage is produced for a release (`tool/package_linux_appimage.sh` remains for a local build). The
client still knows the `linux` key — a manifest that carries one would be accepted — it simply never
receives one.

There is no `windows.cert`: an MSI needs no publisher trust to install. The old field named the
certificate the updater imported into `Cert:\LocalMachine\TrustedPeople` before `Add-AppxPackage`;
the MSIX path, and that field with it, is gone.

## Cutting one

Two routes, and **the tag is what the release is addressed by either way**. Pushing a `v<ver>` tag
runs the pipeline directly. A manual `workflow_dispatch` (the only way to reach the `beta` track)
takes the version as an input and **creates the tag itself** at the dispatched commit, because the
publish step runs `gh release create --verify-tag` and refuses a tag that does not exist — a
dispatch without that step builds all three platforms and then aborts at the last one.

That step probes for the tag with a **REST status check**, the same idiom the publish step uses
for the release itself and for the same reason: `gh api --jq` prints a 404's error body to
*stdout*, so a missing tag came back as the string `{"message":"Not Found",...}` and the guard
read every absent tag as an existing one — a dispatch could never create its own tag, and died
here with `already exists at {"message":"Not Found"...}`. Only a real HTTP 404 counts as absent;
anything else is transient and fails the step rather than being mistaken for it.

That step never *moves* an existing tag. A published release is addressed by it, users may already
hold the artifacts it named, and `update.json` names one exact build (URL + size + SHA-256) — so a
tag that exists at a different commit is a hard failure asking for a new version instead. An
**annotated** tag's ref points at a tag object rather than the commit, so the guard dereferences it
(`/git/tags/<sha>`) before comparing; without that, every annotated tag looked like "already exists
at <tag object sha>" and the publish job aborted after all three builds had succeeded (v1.0.1).

## Release changelog

The release body opens with a short **AI-generated changelog** (release.yml's "Generate AI
changelog" step: commit subjects since the previous tag → Gemini, key in the `GEMINI_API_KEY`
repo secret → `--notes-file`), with GitHub's auto-generated notes appended below. It tries
`gemini-3.5-flash` → `gemini-3.1-flash-lite` → `gemini-3-flash-preview` (two attempts each — the
primary 503s under load, which cut v0.1.29 without a changelog). The step is fail-open — no key /
no previous tag / API error just yields the auto notes — and the body is what the in-app update
dialog renders.

## Release publishing

The publish step drives the `gh` CLI directly with per-command retries (5 attempts, linear
backoff) — a GitHub API 503 mid-publish previously failed the whole job. Release existence is
probed with a raw `gh api` status check because `gh release view` reports "release not found"
for *any* REST failure, so an outage would misroute an existing release into `gh release
create` and a persistent "already exists" error; only a real HTTP 404 selects the create path,
anything non-404 goes back through retry. Re-runs converge: an existing release is edited
(title/notes/prerelease) and assets re-uploaded with `--clobber`, and an empty AI-changelog
body never overwrites an existing release's notes on the edit path. `--verify-tag` keeps a
manual dispatch from minting a release for a tag that was never pushed.

### What the pipeline needs

| Kind | Name | What it is |
|---|---|---|
| secret | `ANDROID_RELEASE_KEYSTORE_BASE64` | `secrets/iptvs-release.jks`, base64-encoded |
| secret | `ANDROID_RELEASE_KEYSTORE_PASSWORD`, `ANDROID_RELEASE_KEY_ALIAS`, `ANDROID_RELEASE_KEY_PASSWORD` | keystore credentials |
| var | `ANDROID_RELEASE_CERT_SHA256` | expected APK signer fingerprint (see `docs/android-signing.md`) |
| var | `SUPABASE_URL`, `SUPABASE_ANON_KEY` | **panel deploy only** (`pages.yml`); app artifacts are built without them |
| secret | `GEMINI_API_KEY`, `DISCORD_RELEASE_WEBHOOK` | optional changelog / announcement |
| secret | `SUPABASE_DB_URL` | **migrations only** (`db-migrate.yml`), Session pooler URI; a release tag does not apply migrations |

**App artifacts deliberately contain no cloud endpoint.** Since option D the server is a per-device
setting (`cloud/runtime-server.md`), normally discovered from a panel's
`/.well-known/iptvs-cloud.json`, so the release builds pass no `SUPABASE_*` defines: a downloaded
APK/MSI has nowhere to go until the user connects a server, and the project URL/key are not in the
artifact. The repository Variables are still required by the **panel** deploy, which bakes them
into the panel bundle and emits the discovery file. (The old gate that failed a release without
them existed because a silently cloud-less build was a bug; unconfigured is now the intended state.)

The Android job fails when its keystore secrets are missing rather than publishing an unsigned APK.
Windows needs **no secrets**: the MSI is not signed, it installs per-machine without certificate
trust (see "Manifest and package signing"). Assets attached to the tag:
`iptvs-<ver>-android-arm64-v8a.apk`, `iptvs-<ver>-android-armeabi-v7a.apk`,
`iptvs-<ver>-android-x86_64.apk`, the universal fallback `iptvs-<ver>-android.apk`, `iptvs-<ver>.msi`
and `update.json` — no Linux AppImage (see above). Every APK is checked against the release
certificate and the updater manifest policy, not just the universal one.
Nothing signs the manifest any more — the Ed25519 secrets and the
`UPDATE_MANIFEST_PUBLIC_KEY` variable are gone, together with the `--dart-define` that embedded the
public key.

## Discord announcement

The last step of the publish job posts the release to Discord (`DISCORD_RELEASE_WEBHOOK` repo
secret; the step is skipped when it is absent, so forks neither post nor fail). Three things
about it are deliberate:

- **It runs after `gh release upload`, not before.** An announcement that lands before the
  assets exist points people at a release with nothing attached, and the upload is the step
  most likely to need a retry.
- **It reuses `body.md`** — the same Gemini changelog that becomes the release notes and feeds
  the in-app update dialog — so the three never disagree. That file is empty whenever the
  changelog step failed open, which is handled rather than posting a blank embed.
- **It is fail-open and payload-safe.** The release is already published by the time it runs, so
  a Discord outage logs a warning instead of turning a successful release red. The description
  is truncated to Discord's 4096-character embed cap (a longer changelog would otherwise get the
  *whole payload* rejected), and the JSON is built with `jq --arg` so markdown quotes, newlines
  and backslashes cannot break or inject into it.

GitHub-direct builds expose a Stable/Beta selector in settings. **This fork publishes one channel**:
both values read `releases/latest/download/update.json`, and GitHub's `latest` excludes prereleases,
so a `beta` dispatch is downloadable from the release page but never auto-served. Development and
AltStore builds do not run or show the GitHub updater (`ownsDirectUpdates`), and there is no store
build at all — this fork has no Google Play or Microsoft Store publishing path.

## Adding a release platform (forward-compatibility)

`update.json` carries one object per platform under a lowercase key, and a client reads only the
keys in `kReleaseManifestKeys` (`android`, the three `android_*` splits, `windows`, `linux`).
Unknown keys are **ignored** — the tolerant parser is what makes adding a platform safe, and it is
also what lets the ABI keys ship before every install understands them.

That tolerance is worth keeping because its absence was catastrophic once. The predecessor of this
parser was fail-closed: a manifest with any unknown platform threw, and the client rejected the whole
thing. 0.1.38 was the first release to add a `linux-x86_64` artifact, so every ≤0.1.37 client (strict
`{android, windows-x64}` parser) failed to parse the manifest — on Windows and Android too, not just
Linux — and auto-update went down for all of them.

Rules when introducing a new platform artifact into the manifest:

- **Adding a key is safe only while clients ignore unknown keys.** Every release ≥0.1.38 does; a
  build older than that cannot be fixed remotely, because the broken parser is baked in and
  auto-update is exactly what is down. A fork whose users all run a modern build (this one) has no
  such cohort, but the rule still holds for anything published to the upstream population.
- **Rescue path for an already-broken cohort:** cut a release whose manifest lists *only* the keys
  the stuck parser accepts, so `/latest` serves them something they can parse and lands them on a
  tolerant build. Cost: the newly-added platform gets no auto-update for that release and must
  update manually once (its installs are new and treat a missing entry as "no asset", not a crash).
  Restore the full manifest once the old cohort has drained.
  **Status:** the 0.1.38 rescue is complete — every relevant install has the skip-unknown parser, so
  `linux-x86_64` is published normally again.

## Layering

Layered like everything else — a shared Dart service does the network check + version compare;
the final install step is the only platform-specific part.

- **`lib/data/update_manifest.dart`** — the `update.json` schema: `version`, `minimum_version`,
  and one object per platform with `url` (HTTPS), `size` and `sha256`. Values are validated
  (file extension per platform, hash shape, size ceilings) and **unknown platform keys are skipped,
  not rejected**
  (`kReleaseManifestKeys`): the parse loop ignores keys this build does not recognise, so a
  release that adds a platform cannot break an older client — the fail-closed behaviour this
  replaced once rejected a whole manifest over one unknown platform. `androidArtifact(abiPlatform:)`
  picks the running ABI's split and falls back to the universal `android` entry. There is **no
  signature**; see "Manifest and package signing" below.
- **`lib/data/update_service.dart`** — `ReleaseInfo` and `UpdateService.fetchLatest()`, which GETs
  `https://github.com/SNBogdanov/iptvs/releases/latest/download/update.json` (GitHub's own redirect
  to the newest non-draft, non-prerelease release — no API, no rate limit; 404 = "no releases yet"
  = up to date, not an error) and builds the platform assets from it, resolving the Android APK for
  `Abi.current()` via `androidPlatformForAbi`. `appVersion()` (via
  `package_info_plus` — the CI build-name, i.e. the tag minus `v`, so a release build reports
  `1.2.3` and compares equal to tag `v1.2.3`; local `flutter run` builds report the pubspec
  `1.0.0`), and the pure `compareVersions` / `isNewer` / `shouldAutoCheck` (unit-tested in
  `test/update_service_test.dart`). `UpdateTrack` is retained for the settings UI, but this fork
  publishes one channel: both values read the same asset.
- **`lib/data/update_store.dart`** — `skippedVersion` + `lastCheck` prefs in the keychain
  (mirrors `LocalProfileStore`; the app has no SharedPreferences), plus the authenticated
  metadata/path for a fully downloaded Android APK awaiting user installation. The pending
  record is cleared after the installed version catches up or when cache revalidation fails.
- **`lib/data/update_installer.dart`** — `download()` permits only HTTPS GitHub release hosts and
  approved redirect hosts, streams to a `.partial` temp file with a signed-size ceiling, verifies
  exact received length and SHA-256, and only then renames it to the install filename. Failure
  deletes the partial file. It then hands the verified file to the platform: **Android** fires the
  system package-installer over the **`iptvs/updates`** MethodChannel (`installApk`) only after
  native code confirms the APK is inside this app's cache, has the same package name, and has the
  same signing-certificate set as the installed app. Installation needs the
  `REQUEST_INSTALL_PACKAGES` permission + a **FileProvider** (`${applicationId}.fileprovider`,
  `@xml/file_paths` → `<cache-path>`, since `getTemporaryDirectory()` = the Android cache dir) —
  falls back to `requestInstallPermission` (unknown-sources settings) or the browser. The
  permission call completes only when Android returns from settings, allowing the same APK to be
  retried without a second download. Any later resume rechecks the cache-owned path, exact byte
  length, and SHA-256 before native package/signer verification runs again; **Windows** downloads
  the `.msi`, verifies its size and SHA-256, and writes a PowerShell helper
  (`windowsMsiUpdateScript`) that waits for our PID (`msiexec` cannot replace files a running
  process still holds), runs `msiexec /i <msi> /qn /norestart /l*v %TEMP%\iptvs_msi.log`, treats
  exit codes `0` and `3010` as success, and relaunches the installed `iptvs.exe` from
  `HKLM\SOFTWARE\SNBogdanov\IPTVS\InstallDir` — the value the MSI itself writes, with
  `C:\Program Files\IPTVS` only as a fallback for a machine whose registry entry was cleaned away.
  The helper is spawned **elevated** (`windowsUpdaterLaunch` -> `Start-Process -Verb RunAs`,
  the UAC prompt the user sees), because a per-machine MSI installs into Program Files; the app
  `exit(0)`s right after, so the files are not held open. A `Start-Transcript` lands in
  `%TEMP%\iptvs_update.log`, and a failed run exits non-zero instead of silently no-opping.
  **The helper ends with a message box, because the app is already gone by then.** It reads the
  installed `iptvs.exe`'s `ProductVersion`, reports "<version> has been installed. Start it now?"
  and starts the app only on **Yes** — before this the window simply disappeared and the app came
  back (or did not) with no word on whether the update worked or when it was safe to open it. A
  failed install gets the matching **"IPTVS update failed"** box with the exception and the
  transcript path, which is what support asks for. A session with no desktop to show a box on
  (locked screen, service context) falls back to starting the app immediately, the old behaviour.
  MSI
  upgrades **in place**: `MajorUpgrade` with the package's permanent `UpgradeCode` removes the
  previous version in the same transaction, so the old install never coexists with the new one and
  a failed install rolls back to it. `flutter run` and an unpacked folder are not what the MSI
  upgrades, so they fall back to the release page. **Linux** is not published, but the client code still handles a `linux` manifest entry
for anyone building the AppImage locally: it copies the verified AppImage beside the running
`APPIMAGE`, then a detached POSIX helper waits for our PID, atomically swaps the file, relaunches
it, and restores the backup if startup fails; in-app updates are available only from a writable
AppImage.
- **`lib/screens/update_flow.dart`** — `runUpdateCheck(context, manual:)` drives prompt →
  download → install (the "Update available" dialog with **Skip this version / Later / Update**,
  and the progress dialog). Entry points: a **manual** "Check for updates" `FocusableCard` on the
  **Help & about** page (`legal_screen.dart`, `_UpdateCard`) next to the GitHub update-track row,
  and a **throttled startup** check in `home_shell.dart`
  (post-frame, release platforms only, honours the skipped version). Android records a verified
  APK before launching the system installer. Returning after an OEM Auto Blocker/settings detour,
  or recreating the app process, presents a **ready to install** prompt that reuses the cached APK;
  an already-upgraded app silently clears the pending record.
- **`runReleaseInstall` — "Return to release" on a developer build.** A build made for testing
  (`--dart-define=IPTVS_DEV_BUILD=true`, see `DistributionConfig.devBuild`; the release pipeline
  never sets it) is signed with the release key and carries the release package id, so the published
  release installs **over** it. Its Help & about page therefore shows **"Return to release"**
  instead of the track and check rows: the question there is not "is something newer" but "put me
  back on the release", which must work **at the same version number** — that is exactly the
  workflow of installing an iteration APK, finding and fixing a bug, cutting the release, and then
  returning to it from the device. A `.dev` build (development channel) shows the same card, for the
  same reason; on Android its release lands beside the `.dev` app rather than over it. The
  confirmation names which of the two applies from the **running build's application id**
  (`developmentReleaseDialogText`): the release id is upgraded in place, a `.dev` build gets a second
  app; with no package metadata the dialog claims neither.

  It reads `update.json` and compares **before downloading**: `releaseInstallAllowed` is
  `release >= current`, and an **older** release is refused with a snackbar rather than silently
  downgrading. The confirmed install reuses the same verified download path.

  **The startup check runs on a developer build too.** It used to be gated on
  `DistributionConfig.directUpdaterEnabled`, which is false for a development/iteration channel — so
  side-loading an iteration APK silently switched update checking off, and nothing ever pointed back
  at the release. `HomeShell._maybeCheckForUpdate` now takes the `devBuild` branch to
  `runReleaseInstall(manual: false)`: the same throttle (`shouldAutoCheck`) applies, the published
  release is offered **even at the same version** (`release >= current`), and a declined prompt
  records the skipped version so it stops asking — the explicit "Return to release" card remains the
  manual way back. The manual path keeps reporting "older" / "no release" through snackbars; the
  startup path is silent about both.

  **An iteration build is one patch ahead, so it is not offered the release it replaced.** Since the
  patch is bumped right after a release (`1.0.5` → `1.0.6`), a side-loaded iteration build reports
  `1.0.6` while the published release is `1.0.5` — `releaseInstallAllowed` refuses an older release,
  so the boot prompt does not fire, and the manual "Return to release" card reports that the latest
  release is older than this build. That is the intended state: the iteration *is* the newer build.

### A manual MSI install closes the running player

The in-app path exits the player itself before `msiexec`, but a manual MSI install has no such
helper. The package therefore carries `util:CloseApplication` from the WiX Util extension: before
files are copied it sends the player a `WM_CLOSE`, waits three seconds and then terminates anything
left. The termination is what makes it work - the app defaults to **Close to tray**, so a polite
close only hides the window. `RebootPrompt` is off (the extension rejects it together with
termination) and nothing is relaunched afterwards; the in-app updater still relaunches the app, and
a manual install leaves the user to open it from the shortcut. The wizard's `FilesInUse` and
`MsiRMFilesInUse` dialogs are deliberately **not authored**: they run at the UI's `InstallValidate`,
*before* the execute sequence and therefore before the close action, so they would ask the user to
close the app by hand - the question the MSI now answers itself. A first-time install and the silent
updater path find no process and pay nothing (the close action is a no-op).

**One running instance per Windows session, and the updater's relaunch wins.** Nothing used to stop
a second `iptvs.exe` opening the same SQLite file and image-cache index — the reported shape was
"database is locked" while setting WAL and on `BEGIN IMMEDIATE` at boot, then the cache-index rename
failing because "another process" held it, one second apart. The runner now claims a session-local
named mutex (`Local\SNBogdanov.iptvs.SingleInstance`, this fork's own name so it can never hand off
to an upstream build installed beside it) before COM or the engine start. A second launch finds the
primary's main window — tagged with a window property, since the class is Flutter's stock one — and,
if it answers `WM_NULL` within a second, restores it, brings it to the front and exits **0**; the
updater reads a non-zero early exit of the process it relaunched as a failed update. If the old
process is still tearing down, the launch keeps waiting for the mutex (90 s, `WAIT_ABANDONED`
included) rather than handing off to a dying window. `windows/runner/single_instance.{h,cpp}`.

**`CloseMessage` is `no`, and that is load-bearing.** With `yes` the extension pops a modal message
box from a custom action; Windows Installer cannot show it when the install runs elevated or
silently and aborts with **error 2803**, which is exactly what both paths do — the in-app updater
starts `msiexec /qn`, and a manual MSI run elevates. That failure is the "update downloads, the app
closes, nothing installs" report, and the same 2803 when running the installer by hand with the
player open. A silent close with a three-second grace is the behaviour we want anyway.

**Restart Manager is disabled (`MSIRESTARTMANAGERCONTROL=Disable`), and that is the other 2803.**
With the player running, `InstallValidate` starts Restart Manager, finds `iptvs.exe` in use and asks
for the system **`MsiRMFilesInUse`** dialog — which this package does not author, by the paragraph
above. A dialog named by the engine but absent from the package aborts the UI with error 2803
("Dialog View did not find a record for the dialog"; the log shows `Note: 1: 2262 2: ListBox`
immediately before it) and the installer hangs until it is killed. Disabling Restart Manager skips
that step: the close action handles the running player before files are copied, and a file that is
still locked afterwards is left to the installer's own reboot scheduling instead of a prompt. The
log is the diagnostic (`msiexec /i … /l*v`): `2262 ListBox` + 2803 means this, not a broken package.

**The custom pages' rules stop at 366 px.** Windows Installer's dialog client area is 366 wide, so a
full-width `Line` authored at 373 (`BannerLine`/`BottomLine`, copied from a 370-dialog example) makes
the wizard answer with **2826 "Control … extends beyond the boundaries of the dialog … by 7 pixels"**
— cosmetic, the install still completes, but it puts an error box in front of the user. All three
custom dialogs use `Width="366"` for those rules.

**`AllowSameVersionUpgrades` is on, deliberately.** Each build gets a fresh `ProductCode`, so
re-installing the same version (every iteration build) used to be read as a downgrade and refused
with *"A newer version of IPTVS Player is already installed"* — reported from a machine whose
registry carried 1.0.6 while its files were 1.0.5, and from the build box re-running its own MSI.
With the flag a same-version package replaces the installed one; genuinely older packages are still
refused with that message.

**The upgrade replaces the unversioned payload too, and the app checks that the elevated helper
actually started.** Two failures made an in-app update end with "the version does not change":

- Windows Installer replaces a packaged file over the installed copy by **version**, and for an
  unversioned file (`data\app.so`, the icon font, `flutter_assets`) it falls back to dates — an
  installed copy that looks newer stays. A real 1.0.10 MSI install replaced `iptvs.exe` and left
  `data\app.so` at the 1.0.9 build, so the app kept running the old Dart code. The packaging script
  now emits `<RemoveFile On="install">` for every file **without** a version resource
  (`tool/package_windows_msi.ps1`), which deletes the old copy at `InstallValidate`, before
  `InstallFiles` — rollback-capable, so a failed install restores it. Verified by installing the
  rebuilt MSI over the stale one: `app.so` and the font were replaced.
- `_launchWindowsMsiUpdater` returned success as soon as the intermediate `Start-Process -Verb RunAs`
  wrapper started, even when the UAC prompt was declined and the elevated helper never ran. The app
  then said "Updating — the app will restart", exited, and nothing was installed. The helper now
  writes `%TEMP%\iptvs_update.started` as its first act, the app waits up to
  `windowsUpdateMarkerTimeout` for it and reports `InstallOutcome.needsElevation` instead of exiting
  — the flow shows "The update needs administrator approval — nothing was installed" and stays open.

## D-pad behaviour

Each dialog's **primary action autofocuses** (so a TV remote's OK acts immediately — the modal's
focus scope otherwise lands on nothing until an arrow press), and the progress dialog carries an
autofocused **Cancel** (a focus target on TV + aborts a slow download; remote/system Back cancels
too). The "Update available" dialog (`_UpdateDialog`) **traps D-pad focus**: a boundary `Focus`
consumes bare Up/Down (they previously fell through the modal barrier onto the channel list
behind it on a TV) and cycles them between the actions and a focusable, scrollable changelog
rendered by `ReleaseNotesView` (formatted, not raw markdown). The public `showUpdateDialog` /
`UpdateChoice` exist so `test/update_dialog_test.dart` can pin the autofocus + focus-trap
behaviour.
**The screen behind the dialog must not grab the D-pad back.** The channel list autofocused with a
plain `Focus(autofocus: true)`, which fires whenever the widget attaches — and at boot the update
prompt opens while the live catalogue is still loading, so the list built *under* the dialog and
pulled focus off it (reported on TV: "the focus lands on the channel list instead of the update
window"). `RouteAutofocus` (`lib/widgets/route_autofocus.dart`) takes focus only while its route is
current and hands it back when the covering route closes; the live channel list uses it. Pinned by
`test/route_autofocus_test.dart`.
The cached-update prompt follows the same primary-action rule: **Install** autofocuses, while
**Later** keeps the verified pending record for the next resume.

## Manifest and package signing

**The manifest itself is not signed.** `update.json` is read over HTTPS from GitHub's release CDN
and every artifact it names is checked against the size and SHA-256 it carries; a signature shipped
next to the file it authenticates would add little over that, and the previous Ed25519 manifest
needed a private key this fork does not have (its public key was compiled into upstream builds, and
`setup_update_signing.sh` generated the pair for upstream's `release` environment).

What *is* signed is the Android APK (`docs/android-signing.md`). The Windows **MSI is not signed**:
it installs per-machine without any certificate trust, so there is no `.cer` asset and no
`TrustedPeople` import. What must never change instead is the package's `UpgradeCode`
(`{B2F1C0DE-3E4A-4C55-9B7E-1D5C2A8F6E31}`, in `windows/packaging/Product.wxs.in`): it is what tells
Windows that a new release replaces this product, and changing it turns every release into a second
parallel install with the old one left behind — the MSI equivalent of the MSIX identity trap. The
install directory `C:\Program Files\IPTVS` is equally permanent: the updater relaunches from the
`HKLM\SOFTWARE\SNBogdanov\IPTVS\InstallDir` value the package writes.

`tool/package_windows_msi.ps1` builds the package with WiX v4 (pinned 4.0.6, with the
`WixToolset.UI.wixext` UI extension and `WixToolset.Util.wixext`, whose `CloseApplication` action
closes a running player before its files are replaced — see "A manual MSI install closes the
running player" above)
from the Flutter Release payload, adding one component per file. **Each file's component GUID is
derived from its install-relative path**, not generated per build: `MajorUpgrade` removes the old
product *after* installing the new one, so a random `Guid="*"` would let that removal delete the
files the new product had just written (the failure where a shortcut survived but
`C:\Program Files\IPTVS` was left without `iptvs.exe`). A build produced before this rule still has
random component GUIDs; uninstall it rather than upgrading over it once.
The wizard is WixUI with our own
fonts and artwork, a folder/shortcut page for the first install, an "Upgrade" notice when
`FindRelatedProducts` found an older version, and a Repair/Remove page (no Change — the feature set
is fixed) reachable from "Изменить" in Programs and features. `ARPNOREMOVE` is set so removing the
app happens on that page, where it can say that sources, history and settings are kept.

Android APK signing is separate and documented in `docs/android-signing.md` (the fork's permanent
keystore, `CN=IPTVS`, SHA-256 `333b31f4…25aa6f`). Keep two offline copies of it.
