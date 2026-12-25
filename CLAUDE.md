# CLAUDE.md

Guidance for working in this repository. Keep it accurate — update it when the architecture
changes. This file is the compact, always-loaded layer: the map, the invariants, the rules.
Deep detail (mechanisms, rationale, failure history) lives in `docs/*.md` — **read the relevant
doc before working in its area**, and update doc + this file together when behavior changes:

- [docs/implementation-plan.md](docs/implementation-plan.md) — temporary audit-remediation ledger; update its checklist, evidence, decisions, and progress entry in every related PR.
- [docs/validation-baseline.md](docs/validation-baseline.md) — reproducible large-ingestion workloads, public schema history, performance evidence, and native-device validation matrix.
- [docs/android-signing.md](docs/android-signing.md) — signing-compromise evidence, package-identity recovery decision, protected release-key setup, and APK certificate gates.
- [docs/ios.md](docs/ios.md) — **player implemented, nothing shipped to users yet.** The iOS scope: why the App Store is deliberately skipped, AltStore Classic sideloading (worldwide, $0, 7-day expiry) and its source manifest, and the player — a **single full-hybrid release** (no staged mpv-only tier): a presented `IptvsPlayerViewController` owning an `AVPlayerLayer` (default engine, real HDR/PiP/AirPlay) with libmpv via `media_kit` as the fallback for containers AVFoundation refuses (always SDR on iOS). Compiles, `swift test`, and simulator builds are green; on-device validation (real HDR, real provider headers) is still outstanding. The audio-session blocker is resolved via a git-pin to media_kit's unreleased `iosManageAudioSession` (upstream cadence has stalled — assume a git-pin, not a release, is the long-term posture). AltStore PAL and tvOS are out of scope, with the PAL rejection recorded as a revisitable decision.
- [docs/sources.md](docs/sources.md) — the provider layer's intricate corners: Stalker adult ("censored") genres that `get_all_channels` omits, multiple EPG guides per source (the claim rules that decide which guide serves a channel, and why a row union would be wrong), how each provider obtains a subscription expiry (Stalker's authorize-before-asking ordering, field/format coverage, the far-future sentinel and its phone-number trap, the shape-only diagnostics), the device-local expiry cache and its staleness rules, and the M3U→Xtream upgrade — where it runs, why cloud-managed sources are skipped, and why the web panel suggests while only the app can prove — plus the stable-identity namespace migration: why the destination may already be populated, why the **stable** namespace wins a collision, and why it can never block the first frame.
- [docs/tv-navigation.md](docs/tv-navigation.md) — the D-pad/focus system: selection models, the Back ladder, `TvTextField`/`FocusableCard` internals, the EPG grid cursor.
- [docs/player.md](docs/player.md) — the playback stack: Android dual-engine + HDR, Windows native surface, iOS native surface (implemented, on-device validation pending), the shared-engine preview handoff, auto-reconnect, PiP.
- [docs/cloud-sync.md](docs/cloud-sync.md) — the Supabase panel, pairing, the RLS security model, cloud + device-side profiles.
- [docs/updates.md](docs/updates.md) — the self-update pipeline: release changelog, per-platform install, update-dialog focus behavior.

**Upkeep rule:** documentation updates land **in the same commit/PR** as the change that
invalidates them. If a change alters behavior described in a detail doc, update that doc; if it
alters a rule or invariant summarized here, update this file too. Subagents are instructed to
flag doc impact in their reports — the orchestrator owns making the updates happen before the
work is considered done.

## What this is

`iptvs` is a cross-platform Flutter IPTV player (**Windows** and **Android incl. Android TV** are the
supported, built and published targets; the usual Flutter targets exist in the tree, and Linux is
explicitly unsupported — no CI job builds or tests it). It connects to user-configured IPTV providers, caches their
channel/VOD/EPG data locally, enriches movie/series metadata from public APIs, and plays streams
with libmpv (via `media_kit`) so it handles HEVC / AC-3 / MPEG-TS that an HTML video element
can't. There is no backend for playback — the app talks directly to user-supplied provider panels
and public metadata APIs. The one *optional* backend is a Supabase-backed cloud source panel
(docs/cloud-sync.md); it never touches playback, and since option D the server is a **per-device
setting** — a public build ships with no server until the user connects one.

## Commands

```bash
flutter analyze        # must be clean before committing
flutter test           # full suite: release gate (see below), ~30 minutes
flutter test test/persistence_test.dart   # targeted: the iteration default
flutter run -d windows
flutter run -d android --flavor development --dart-define=DISTRIBUTION_CHANNEL=development
flutter build apk --debug --flavor development --dart-define-from-file=dart_define.android.json --dart-define=DISTRIBUTION_CHANNEL=development
```

**One command per action (project root, PowerShell).** These wrap the commands above with the
build lock, the version from `pubspec.yaml`, the cloud defines and the freshness checks, so a local
build does not have to re-derive any of it:

```powershell
.\setup-build-env.ps1               # detect (and install) the whole toolchain; -CheckOnly to report only
.\build-android.ps1                 # iteration APK (debug, githubDirect, IPTVS_DEV_BUILD) + copy to Y:\Install
.\build-android.ps1 -Install        # ...and `adb install -r` on the Note and the TV box
.\build-android.ps1 -Release        # the signed githubDirect release APK
.\build-windows.ps1                 # Windows release payload + verification gate (app.so vs content-keyed AOT)
.\build-installer.ps1 -BuildFirst   # Windows payload, then the MSI in build\msi\ (needs WiX v4 on PATH)
```

Each takes `-Tests test/a.dart,test/b.dart` for the targeted suite and `-SkipAnalyze`; the build lock
is taken and released by the script itself, so two of them can never overlap.

**The cloud server is a per-device setting** (`cloud/runtime-server.md`). Shipped and CI builds
carry **no** `SUPABASE_*` or `PANEL_URL` defines: the first launch shows the connect form, and a
server is normally discovered from a panel's `/.well-known/iptvs-cloud.json` (enter the panel's
domain). A local `dart_define*.json` may deliberately pass defaults for a preconfigured debug build
(including `PANEL_URL`, which is only the QR fallback), but this checkout ships them empty and the
setting can always be replaced in the app. Keep the flavor on the installed package: `development`
(`.dev`, debug keystore) for a phone that already runs it; `googlePlay`/`microsoftStore` no longer
exist in this fork, so the only distributable Android artifact is `githubDirect` (`.direct`), which
cannot update a `development` install in place.

**`flutter test` is a release gate, not an iteration step.** The full suite takes about 30
minutes here and runs in its own process, so any build lock has to wrap the whole command
(`build-lock.ps1 run -CommandLine "..."`) rather than an `acquire` around a shell. While
iterating, run `flutter analyze` plus the test files for the areas you touched; run the whole
suite before a release/tag, and before a commit that changes shared code (the data layer, the
player chrome, `main.dart`).

**On Windows, a fix is not finished until `build\windows\x64\runner\Release\data\app.so` has been
rebuilt — see "Verification gate" below. `flutter test` proves the logic, not the artifact the
user actually runs.**

Lints: `package:flutter_lints`. CI ([`.github/workflows/build.yml`](.github/workflows/build.yml)):
analyze + test **on Windows** (the platform this fork ships; there is no Linux job any more — the
suite used to run on ubuntu with `libmpv-dev`, which exercised Linux-only paths that no supported
platform has) + the panel's `npm test` (`pages.yml` is deploy-only and post-merge, so this job is
the panel suite's only pull-request gate), then Windows and an Android APK. The Windows libmpv DLL
is fetched at configure time by `windows/CMakeLists.txt`; the Android libdovi AAR comes from **Git
LFS** (`android/app/libs/libmpv-dovi.aar`), so a clone needs LFS to build Android. The Windows
runner compiles `/utf-8` (non-ASCII literals trip C4066 under `/WX`). A fixed public debug keystore is
committed for non-distributable debug builds. Release builds fail closed unless protected signing
environment variables are present, and the release workflow verifies the resulting certificate.
PR CI also runs one release build signed with that public debug key — solely so release lint
(`lintVital*`, which debug builds skip; it broke v0.1.44) gates PRs; the APK is deleted, never uploaded;
see `docs/android-signing.md` before touching package identity or signing.
Direct in-app updates read an **unsigned `update.json`** from the latest release
(`SNBogdanov/iptvs`, `releases/latest/download/update.json`) — one URL + byte size + SHA-256 per
platform, the `tremotesf` model — and fail closed on any mismatch; the Windows artifact is a signed
MSI that the helper installs with `msiexec` into `C:\Program Files\IPTVS`. See `docs/updates.md`
before changing release assets.
Linux is **not a build target and not published**: no CI job builds or tests it, `update.json`
carries no `linux` key, and the AppImage packaging script exists only for a local build.

## Localization (l10n)

The UI ships in **English** (template) and **Russian**. Strings live in `lib/l10n/app_en.arb`
(template, every key carries an `@key.description`) and `lib/l10n/app_ru.arb` (the Russian
translation of exactly the same keys); `l10n.yaml` points `gen-l10n` at them and
`flutter pub get` / any build regenerates `lib/l10n/app_localizations*.dart` (committed, so a plain
`flutter analyze` works after `pub get` without a separate step). Use a string via
`AppLocalizations.of(context).key` (non-null getter; the delegates are installed on the root
`MaterialApp` in `lib/main.dart`). Add a key to **both** ARB files — a key missing from `app_ru.arb`
falls back to the English template at runtime, which hides a forgotten translation.

**The language is a device preference**: `AppLanguage` (`lib/data/app_language.dart`, `system` /
`english` / `russian`, default `system` = follow the device locale, falling back to English),
persisted in `AppSettingsStore.rawAppLanguage()` (`app_language`), mirrored in the `appLanguage`
`ValueNotifier` that `IptvApp` wraps `MaterialApp` in — so the Settings → **Language** tile
(`System → English → Русский`) switches the whole UI immediately, no restart. Boot reads it in the
awaited boot group (`main.dart`), so the first frame is already in the right language.

- Tests run in English (`Localizations` resolves to the template locale) — `find.text('...')`
  assertions keep working; a widget test that pumps a screen using `AppLocalizations` must include
  `localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales:
  AppLocalizations.supportedLocales` in its `MaterialApp` (see `test/settings_screen_test.dart`).
- **Settings, Help & about, the profile picker, the PIN dialog and the update flow are migrated.**
  Settings: all
  tiles + the Proxy server dialog; its enum labels (`NextVideoPlayedBehavior.label` /
  `ProxyMode.label` / `DoubleTapAction.label` / `StreamKind.label` / `VodCardOrientation.label`)
  are mapped to localized ARB strings in the screen, since the enums are shared with logic and
  tests. Its English strings in `app_en.arb` must stay identical to the old literals — tests and
  `debugLabel: 'settings.$title'` selectors (`settings.Auto-play…`, `settings.VOD seek step`, …)
  are written against them. Help & about (`legal_screen.dart`): paragraphs, link cards (title,
  subtitle and `helpLinkSemantics`), update-track dialog, check-for-updates and return-to-release
  cards; the update track names are localized (`updateTrackStable`/`updateTrackBeta`) rather than
  read from `UpdateTrack.displayName`. Profile picker (`profile_pick_screen.dart`) +
  `profile_avatar.dart` (avatar menu items and tooltip); the pure `profileSelectionHint` now takes
  the `AppLocalizations`, and the switch-profile body is one ICU-plural message
  (`profileSwitchSummary`). Profile PIN dialog (`lib/widgets/pin_entry.dart`): `_title`/`_message`
  take the `AppLocalizations`, the dots' semantics label and the backspace key label follow the
  locale. Update flow (`lib/screens/update_flow.dart`): every prompt, progress
  dialog, permission dialog and snackbar, including the pure `developmentReleaseDialogText`, which
  takes the `AppLocalizations`. Sources (`lib/screens/sources_screen.dart`): the list (AppBar
  actions, empty state, card badges/capability/expiry chips, tooltips, delete dialog), the
  add/edit source form (`_specs(kind, l10n)` builds the localized field labels,
  `_validate(specs, l10n)` the localized errors) and `MetadataSettingsScreen` (in the same file,
  including its confirm dialogs and snackbars). Per-source settings
  (`lib/screens/source_settings_screen.dart`): the AppBar title, category search/bulk buttons,
  sections and section toggle tiles, on-start/dwell/refresh/buffer/metadata-enrichment tiles
  (the `BufferPreset` / `ChannelDwell` / `SourceRefreshInterval` labels are mapped locally —
  `_bufferLabel`, `_dwellHint`, `_refreshLabel` — the enum `.label` getters stay English for
  tests/logic; the dwell value uses `secondsShort`), catch-up overrides and their validation,
  the EPG guides editor (built-in guide labels per source kind, row labels, save/duplicate/URL
  errors), the M3U→Xtream upgrade offer, and the Xtream stream-format/direct-link tiles.
  Cloud sync (`lib/screens/cloud_sync_screen.dart`): server row and schema banners, server setup
  form and manual-entry fields, pairing and paired states, profile picker, E2EE status lines,
  push/pull/forget/restart dialogs and snackbars; `friendlyCloudError` takes an optional
  `AppLocalizations` (`l10n:`) for the generic/permission/E2EE messages (tests calling it without
  `l10n` keep the English literals). Authorise-device screen (`connect_device_screen.dart`) and
  Diagnostics (`diagnostics_screen.dart`, incl. cache stats and the debug resource counters).
  EPG grid (`epg_grid_screen.dart`: app bar, jump-to-now, empty state, detail bar, programme
  dialog, cell semantics via `epgCellSemantics` — English format unchanged) and the first-run
  empty state in `home_shell.dart` (reuses `appTitle`/`helpTitle`). Channel-list chrome
  (`channel_list_chrome.dart`): content tabs (`Live`/`Movies`/`Series`), category dropdowns and
  the multi-category sheet (`categories*`), and the media sort dropdown (the `MediaSort` labels
  are mapped in `_sortLabel` — enum `.label` stays English for logic/tests). Live tab
  (`live_tab_view.dart`): shared programme labels (`nowProgrammeLabel`/`nextProgrammeLabel` now
  take the `AppLocalizations`), error/empty states, sidebar header and category semantics, the
  preview panel hints/badges, catch-up sheet (day headers, title, tooltip), the phone preview
  sheet, and channel-row semantics/favorite actions. Media tab (`media_tab_view.dart`): the
  Continue-watching rail (remove snackbar/Undo, header, remove button, subtitle/semantics),
  movies/series error and empty states (incl. hide-watched), details sheet (source title,
  Play/Resume/From start, metadata status/relative time, seasons/episodes browser states) and
  the grid/list semantics suffixes. Channel list screen (`channel_list_screen.dart`): AppBar
  actions and tooltips, Back-to-exit snackbar, Favorites / Favorites · All sources / multi-select
  category titles (`categoriesFavoritesAllSources`, `categoriesMultiMore`), live and media status
  lines (reusing `mediaJustNow`/`media*` relative time), empty-watch snackbar, playback/catch-up/
  open error snackbars, search hints, toolbar tooltips and the zap catalog's quick-list
  categories. Helpers that run outside build (status lines, zap range labels) read the
  localizations through the State's `_l10n` getter. Embedded player overlay
  (`lib/player/player_overlay.dart`): every control tooltip/semantics label (play/pause, seek,
  zapping/quick list, favorite, aspect, PiP/fullscreen, menus), stream-information card title and
  row labels, aspect-mode labels mapped through `_aspectLabelText` (`Fit`/`Fill`/`Stretch` keep
  their stored English names; `kAspectModes` is unchanged), audio/subtitle track labels, top-bar
  and live-EPG programme lines, quick-list empty label, reconnect chip, playback-error buttons
  and the LIVE badge; `playerClockLabel`'s hand-rolled English fallback is kept (the OS regional
  format is used whenever available). `SourceErrorView`'s retry button uses `commonTryAgain`.
  Live zap controller (`live_zap_controller.dart`, `auto_switch.dart`): takes an optional
  `AppLocalizations` (`l10n:`); when null (unit tests) the English defaults stay, when provided the
  banner messages (`zapRandom*`, `zapAutoSwitch*`, `zapNoChannelsIn`), quick-list empty labels
  (`zapNoCategories`, `zapNoGuideForToday`), `ON NOW`/`CATCH-UP` badges, the default `Channels`
  range label and the auto-switch chip (`autoSwitchChipLabel` takes `l10n:`) follow the locale;
  `channel_list_screen` passes `_l10n` to the controller and `player_screen` passes it to the
  chip. The widget tests that pump these screens/dialogs
  (`settings_screen_test`, `legal_screen_test`, `profile_pick_screen_test`, `pin_entry_test`,
  `sources_screen_test`, `source_settings_test`, `cloud_server_setup_test`, `connect_device_test`,
  `epg_grid_test`, `update_dialog_test`, `route_autofocus_test`) install the localization
  delegates in their `MaterialApp`.
- **Native surfaces**: the Android Compose player/mini-player uses `stringResource` with
  `res/values/strings.xml` (English) and `res/values-ru/strings.xml` (Russian) — the OS locale
  picks the translation (the Flutter Language setting does not cross the method channel); covered
  are `PlayerControls.kt` (transport, seek, zapping/quick list, favorite, aspect, orientation, PiP,
  info, menus' labels/descriptions, live badge, EPG next line, reconnect/audio notices),
  `ListMenu.kt` (menu headers, pace/speed/aspect options, quick-list close) and `InfoPanel.kt`
  (title + row labels + channel unit). The Windows GDI overlay runs the same strings through
  `Tr(en, ru)` / `LocalizedAspectLabel` in `windows/runner/flutter_window.cpp`, keyed on
  `GetUserDefaultUILanguage()` (`LANG_RUSSIAN`); the aspect-mode identity strings (`Fit`/`Fill`/
  `Stretch`, `16:9`, `4:3`) remain the stored English keys and are translated only for display.
  The iOS player plugin (`packages/iptvs_ios_player`) is still English and is a separate pass.

## Release cycle

The user's standing rule, triggered by **«сборка release»**.

1. **The version is already the next patch.** Right after a release the patch is bumped once
   (`1.0.5+6` → `1.0.6+7`) and every iteration build carries it; «сборка release» publishes **that**
   version without bumping again (bump only if the current name equals the last published release).
   The build number is bookkeeping only. Android's `versionCode` is **derived from the name** in
   `android/app/build.gradle.kts` (`versionCodeFromName`: `1.0.2` → `1_000_002`), which is what
   makes a release upgrade every earlier install — a plain `+N` counter once produced 2001 for a
   split arm64 build and 2 for the universal one, so a "new" release could be a downgrade. Flutter's
   `--build-number` is deliberately ignored. `--split-per-abi` **is** used (since 1.0.6 the release
   ships per-ABI APKs, ~60 MB instead of ~150 MB), but only together with
   `-Pforce-version-code-ignoring-abi=true`: without that property Flutter prefixes the code with
   an ABI number (arm64 → `2_000_000 + code`) and the scheme above stops matching what a device
   sees. A published version is never reused.
2. **Full gate, then artifacts.** `flutter analyze` plus the complete `flutter test` (the only time
   the full suite runs), then the Windows MSI (`tool/package_windows_msi.ps1`, WiX v4), the Android
   per-ABI `githubDirect` APKs plus the one universal fallback APK, signed with
   `secrets/iptvs-release.jks` and checked against the certificate
   SHA-256 in `docs/android-signing.md`, and the Linux AppImage
   (`tool/package_linux_appimage.sh`).
3. **Publish.** Commit, tag `v<version>`, push branch and tag (via `/commit`); `release.yml` then
   builds and publishes the release with `update.json`. Until the `release` environment holds the
   signing secrets, publish the same asset names by hand with `gh release create`, and generate
   `update.json` exactly as the workflow does (`docs/updates.md` "Create update.json").
4. **After a release the patch is bumped once, and every build of that next version is
   release-signed.** The phone keeps one installation, exactly as the user asked: `debug` uses the
   release signing config (see
   `buildTypes.debug` — it falls back to the public debug key only when no keystore is configured,
   so PR CI still works), so `flutter build apk --debug --flavor githubDirect` replaces the release
   build it sits on (`adb install -r`, same package `.direct`, same code for the same version).
   `development` (`.dev`) is a different app id and never goes on the Note (`RF8N30P85JJ`).
5. The signing keys never change: a new Android key means no further updates for every installed
   build, and an MSI `UpgradeCode` change turns each release into a second install.

## Verification gate

**Never hand work to the user — or to another agent — to try out until the artifact they will
actually run has been rebuilt from the current source. Green tests are not a build.**

```powershell
# Windows: close the running app FIRST (it locks the output and leaves a stale exe behind)
& "$env:TEMP\opencode\rebuild3.ps1"
```

The script prints `FRESH OK`; confirm the change is really in there before handing over:

```powershell
# `Select-String ... -Encoding Default` does NOT work here and must not be used:
# on a 10 MB binary it silently fails to decode whole regions, so a string that is
# provably present reports 0 matches — the inverse of this section's stale-binary
# trap, a *correct* build that looks stale. Search the bytes instead.
$latin = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes(
    'build\windows\x64\runner\Release\data\app.so'))
'<new literal>'.Contains($latin)   # $true when the change really is in the artifact
```

A negative answer is worth double-checking against a **known-present** literal (e.g.
`iptvs/native_hdr_player`) before believing it: the failure mode above is a false *negative*.

**`app.so`'s timestamp is *not* a freshness proof on its own, and treating it as one is actively
harmful.** Flutter caches the AOT snapshot **by content** and the copy keeps the *original*
mtime, so an unchanged payload legitimately keeps an old timestamp; a `git rebase`/`checkout`
rewrites every `lib/*.dart` mtime without changing a byte of content. The script therefore
compares `app.so`'s SHA-256 against the content-keyed AOT in `.dart_tool\flutter_build\*\app.so`
and reports `FRESH OK (content-cached AOT, mtime unchanged)` when they are identical — that hash
match *is* the proof, because the cached snapshot is what Flutter itself reuses. **Never delete
`iptvs.exe` to "force" a rebuild.** Doing so once left the Release directory with **no executable
at all**: the mtime check called a current payload stale, the retry loop deleted the exe eight
times, and only a plain `flutter build windows --release --no-pub` brought it back. If the hash
does not match, the sources really did change — rebuild, don't delete.

Why this is a hard rule and not a nicety, all of it observed on this repo:

- **A Dart change lands in `data\app.so`, never in `iptvs.exe`.** A Dart-only fix leaves `iptvs.exe`
  at its old timestamp, which reads as "nothing changed" — so a correct fix gets reported back as
  not working, and the whole round is spent re-deriving a bug that was already closed. Check
  `app.so`, not `iptvs.exe`; the exe only moves when `windows/runner` native code changed.
- **Do not hold the build hostage to an unrelated open question.** The two number-entry fixes sat
  finished, analysed and fully green, waiting on the user's answer about a video band in a different
  subsystem — and the user spent a run testing a binary from before them. A fix that needs no
  decision gets built immediately, in the same breath as the change.
- **A stale binary produces a log that looks like evidence.** The missing `number jump settled` line
  was the honest output of code that had never been compiled in, and it cost several rounds of
  guessing before anyone checked the artifact's payload instead of trusting the log.
- **Close the app before rebuilding.** A running `iptvs.exe` fails the link; a retried build that
  reuses the old one reports success and leaves the user on the previous binary.

This applies to the same rule as the rest of this file: report what the artifact contains, not what
the source says.

## Orchestration workflow

The lead session (Opus 5) is the **orchestrator**: plan, decompose, synthesize — and keep its own
context lean by delegating rather than doing mechanical work itself.

- **Reasoning-heavy phases** (architecture, debugging complex issues, algorithm design — in this
  repo: focus/D-pad logic, the player stack, `LibraryRepository` merge paths, migrations, RLS)
  → **deep-reasoner** (Opus 5, `.claude/agents/deep-reasoner.md`).
- **Mechanical work** (boilerplate, tests following existing patterns, formatting, simple edits)
  → **fast-worker** (Sonnet 5, `.claude/agents/fast-worker.md`).
- **Registration:** discovery happens at session startup, reads `.claude/agents/*.md` at
  **project level**, and **fails silently on malformed YAML frontmatter**. No `~/.claude/agents/`
  symlinks are needed — that older advice was wrong, and the directory does not exist on the
  current machine while project-level discovery works fine. The classic failure is an unquoted
  `description:` whose text contains a `": "` (e.g. "In this repo: writing tests") — YAML rejects
  the plain scalar and the agent vanishes with no error, which is exactly how `fast-worker` went
  missing. **Always quote `description:`.** Fixing a definition re-registers the agent *mid-session*
  (observed), so a restart is not required — but the fixed agent only becomes callable once that
  re-registration lands. **Fallback** while a named type still isn't registered ("agent type not
  found"): spawn
  `general-purpose` with the matching `model`
  override and make the agent's first instruction "read `.claude/agents/<name>.md` and adopt it
  as your operating rules" — keep the definition file the single source of truth instead of
  paraphrasing it into the prompt.
- **High-stakes decisions**: one deep-reasoner pass that must develop **≥2 competing designs and
  argue the winner**; the orchestrator adjudicates. Reserve a true second, independently framed
  run for hard-to-reverse decisions (schema migrations, RLS changes).
- **Plan waves by file overlap.** Agents whose edits can't collide run in parallel in the same
  tree; every implementing agent's prompt carries an explicit file-ownership list ("you own X;
  don't touch Y"). Clusters that share files run in sequence — or run the shared-file cluster as
  a **read-only diagnose/design pass** in the first wave (no file footprint, so it parallelizes
  freely) and implement from its report in the next.
- **Handoffs between waves**: pass the design report verbatim, plus two caveats — line numbers
  may be stale (match by function name), and the tree contains uncommitted work from other
  agents (build on top; never revert unexpected diffs). A handoff that says "done" carries the
  same obligation as a handoff to the user: **the artifact must be rebuilt first** (see
  "Verification gate"). An agent that ends with green tests and a stale binary has handed over
  a bug report waiting to happen, and the next wave inherits the misdiagnosis, not the work.
- **An agent that changes runnable code rebuilds as its last step, not as a follow-up task.** A
  deferred build is the one omission nobody catches, because every check still passes.
- If an agent dies mid-task (rate limit, crash), **resume it via SendMessage** — its context
  (spec, files already read) survives; a fresh spawn re-pays the whole cold start. Stagger heavy
  Opus agents that don't strictly need to run concurrently — parallel Opus waves can hit
  session usage limits.
- When delegating work in an area covered by a `docs/*.md` detail doc, tell the agent to read
  that doc first — agents get this file automatically, but not the detail docs.

## Architecture

Layered, provider-agnostic. The golden rule: **the UI and cache never know which kind of provider
they're talking to** — everything goes through the `Source` interface.

```
screens/  ──▶  LibraryRepository  ──▶  Source (Stalker | Xtream | M3U | Demo)
                      │                        │
                      ▼                        ▼
                 AppDatabase (SQLite)    MetadataProvider (TMDB | TVDB | MDBList)
```

- **`lib/sources/source.dart`** — the core domain models (`Channel`, `MediaItem`, `Category`,
  `Programme`, `StreamInfo`, `ContentKind`) and the `Source` interface. To add a provider you
  implement this one interface and change nothing else. Read the doc comments here first.
- **`lib/sources/*_source.dart`** — provider implementations: `stalker_source.dart` (MAG portal,
  the largest/most intricate), `xtream_source.dart`, `m3u_source.dart`, `demo_source.dart` (used
  by tests). `Source.subscriptionExpiry()` feeds the sources screen's expiry badge as an explicit
  dated/unlimited/unknown value (never collapse unlimited into unknown); shared parsing lives in
  `expiry.dart` — **read [docs/sources.md](docs/sources.md) before touching expiry or the
  M3U→Xtream upgrade.** Stalker also backfills adult ("censored") genres that
  `get_all_channels` omits, via per-genre `get_ordered_list` (docs/sources.md). Invariants: Stalker **authorizes before asking** (`connect()`, i.e.
  handshake **+ `get_profile`**, before `account_info` — `_call` only guarantees the handshake, and
  the sources screen builds a fresh source per card, which is why the badge read unknown on every
  portal). A far-future sentinel is **unlimited**, but only when written as a date — a bare number
  that far out is a phone number, not a lifetime. An unknown answer logs the payload as key *names*
  plus `expiryValueShape` masks, never values (`phone`/`fname`/`ls` are customer PII). Answers are
  cached device-side (`data/expiry_cache.dart`) — **never in `SourceConfig.settings`**, which rides
  the source row into the cloud; serving from cache is logged and saving a source forces a
  re-check, because a cache that can hide a diagnostic has to say when it is doing so.
  An M3U source that is really an Xtream `get.php` panel is **upgraded** (`upgradeM3uToXtream`):
  fails closed on anything but a real `player_api.php` authentication, keeps the same source id,
  runs on edit-save, at load time (`HomeShell`, background, never on the boot path), and from
  `source_settings_screen`'s tile. **Load time skips cloud-managed sources** — a pull would revert
  them. The web panel detects the same shape but only ever *suggests*: a browser cannot verify a
  provider (mixed content, then CORS, then an unreadable opaque response), so the panel asks and
  the app proves.
- **`lib/data/library_repository.dart`** — orchestration between a `Source` and the cache: serves
  from SQLite when fresh, refreshes EPG on its own schedule, handles paging (`loadMore*`), runs
  metadata enrichment. The most logic-dense file; treat its cache/refresh/merge paths carefully.
  EPG contract: a normally completed empty `Source.epg` result is **success** and atomically
  replaces the cache (clears stale rows, advances `epg_synced_at`); a thrown error retains the
  last good guide with the un-advanced timestamp as the failure record. `replaceEpgStream` is
  the streamed counterpart (large XMLTV guides via the optional `BatchedEpgSource` capability):
  same success-empty semantics, and a cancelled feed must end in a thrown `LoadCancelledException`
  — never a quiet stream close — so its staged rows are discarded instead of activating a
  half-fed guide. **Both replace paths stage under a fresh `programmes.generation`** in short
  transactions (500 rows, multi-row INSERTs, 3 ms yields) and only then flip `epg_active` and
  `epg_synced_at` in one tiny transaction; every programme read filters to the active generation
  (`nowNext`, `nowNextForChannels`, `programmesForChannel(s)`, the grid), old generations are
  swept in chained background chunked deletes (`< newGeneration`, awaited before the next refresh
  and on `close()`), and `pruneExpiredProgrammes` touches only the active generation. Never
  reintroduce one long whole-ingest write transaction: on a TV box it held the single sqflite
  connection for tens of seconds and blocked VOD category reads.
  **`load` returns as soon as the channels are ready and refreshes the guide behind them** —
  `ProgrammeSpool` (`data/programme_spool.dart`) drains the merged guide to a temp file *before*
  database work, and `AppDatabase.epgIngest` (`data/epg_ingest.dart`) keeps one refresh at a time
  app-wide and *waits for* a superseded one to stop, not merely cancels it — and `close()` must
  `await epgIngest.shutdown()`, because an ingest mid-write doesn't stop when the connection
  closes; skipping the wait just moves it into `_db.close()`, which has no cancellation and logs
  nothing (a widget test hung there for its full ten-minute timeout). A replaced
  guide is announced on `AppDatabase.epgChanged` **carrying the source id** (a refresh for the
  source the user just left reaches the same stream, and re-reading for it would blank the current
  source's now/next). Staleness is decided in `load` before scheduling, so a load with nothing to
  do leaves `pendingEpgRefresh` null — the live status line reads that to say `· updating guide…`.
  Don't reintroduce an `await` on the refresh, and don't feed a lazy provider stream straight into
  `replaceEpgStream`. `LiveController.load` issues its cached now/next read **before** calling
  `repo.load()`, so the first publish carries the cached guide instead of losing it behind the
  refresh's first staging chunk. **A repository's identity is a load signal, not a formality**:
  `ChannelListScreen.didUpdateWidget` watches it with `!identical(old.repo, widget.repo)` and re-runs
  `_loadLive()` on a new one, so `HomeShell._loadActive` must not rebuild the repository for an edit
  that left the cache valid — that made leaving the sources screen cost a full channel load. It reuses
  the loaded one (hence `LibraryRepository.source` being settable) when
  `SourceConfig.hasSameCatalogInputs` and `MetadataConfig.sameConfiguration` both hold, and keeps the
  *source* too when `sameSourceInputs` does. The EPG guide list rides in `fields`, so editing guides
  still re-ingests — the refresh `invalidateEpg` schedules must not be deferred — and a reused
  repository's old source is **retired, not disposed** (`_retiredSources`: `dispose()` force-closes
  the HTTP client an in-flight load is still reading through). See [docs/sources.md](docs/sources.md)
  "Leaving the sources screen must not re-ingest the catalog".
  Because the guide now lands *after* the list is built, two states are
  surfaced that used to be impossible: `LiveController.expectsEpg` sizes rows tall while a refresh
  runs on a source whose `capabilitiesOf(...).epg` is `supported` (an `unknown` source waits and
  sees, so it isn't sized tall for a guide that never comes), and `epgUnavailable` —
  `lastEpgRefreshFailed` **and** an empty guide — reads `· guide unavailable`, since a failure
  behind a *cached* guide is the retain policy working. See [docs/sources.md](docs/sources.md). Don't reintroduce an `isNotEmpty` guard before `replaceEpg`/
  `replaceEpgStream`, and don't write the `sources` row with `INSERT OR REPLACE` (it destroys
  columns the writer doesn't own — see `replaceLibrary`).
- **`lib/data/app_database.dart`** — local SQLite cache keyed by `Source.id`, versioned schema
  with hand-rolled `onUpgrade`. See "Database migrations" below. **Bulk writes must flush sqflite
  batches in bounded pieces (`_writeBatchChunk`)** — a single batch is one platform-channel
  message encoded on the UI thread and decoded on Android's main thread; one full VOD catalogue in
  a single `replaceMediaLibrary` batch froze the TV box into an input-dispatch ANR. The same rule
  covers `replaceLibrary`, `appendMediaItems`, media field updates and outbox clears.
- **`lib/data/*_client.dart`** + **`metadata_provider.dart`** — `MetadataProvider`s enriching
  `MediaItem`s with posters/overviews/ratings. `ratingsOnly` providers (MDBList) only contribute
  ratings and run after a visual provider has matched.
- **`lib/data/source_store.dart`** — persists `SourceConfig`s (credentials included) in the OS
  keychain via `flutter_secure_storage`, plus the active source and metadata config. The whole
  source list lives under one storage key (fine: the Windows v4 backend is a DPAPI file with no
  per-entry size cap; Android likewise).
- **`lib/data/local_profile_store.dart`** — device profiles: keychain-persisted `LocalProfile`s,
  per-cloud-profile `ProfileSnapshot`s, the picker's startup mode. See docs/cloud-sync.md.
- **A form that rebuilds `fields`/`settings` from its own controllers must carry forward the
  keys it doesn't render.** `EditSourceScreen._save` and the panel's source form both do this:
  the Dart side keeps unrendered `fields` entries, the panel re-merges unrendered *secret* keys
  (`carryUnrenderedSecrets`) because `set_source_secret` replaces the payload wholesale. Both are
  gated on the kind being unchanged, since field keys are provider-specific. Without it an
  unrelated edit — fixing a label typo, renaming a source in the panel — silently destroys
  `epgUrls` on every paired device. This has now bitten twice (hidden categories and catch-up
  overrides via `settings`, then EPG guides via `fields`); write new keys to be safe by default.
- **`lib/screens/`** — UI. `home_shell.dart` resolves the active source and builds its
  repository. The main browsing UI: `channel_list_screen.dart` (screen state, routes, dialogs,
  and controller/focus ownership), `channel_list_chrome.dart` (tabs, toolbar, dropdowns —
  controller notifications rebuild scoped `ListenableBuilder` subtrees, never the whole screen),
  `live_tab_view.dart` (live body: channel list, category pane, preview panel, catch-up +
  phone-preview sheets), `media_tab_view.dart` (movies/series grid, details sheet, series
  browser; its **"Continue watching" rail leads with the series name**, resolved
  episode -> season -> series by `readSeriesTitlesForEpisodes` — an episode row's own
  `title` is the *episode* name, so a rail of those read as unrelated titles. The tile has exactly
  two single-line runs and its rail height is derived from that, so the episode name lives in the
  semantics label rather than a third line). **A started, unfinished movie card carries a green
  watched-progress bar across the bottom of its poster** — `WatchProgressBar`, one shared widget
  for the card *and* the rail (the rail moved off `AppColors.accent` onto `AppColors.success` so
  the two agree). It's a `Positioned` child **inside the poster's `Stack`**, which is what keeps
  `childAspectRatio`, `textBudget` and `memCacheWidth` untouched; a bar below the poster would make
  the cell geometry follow a value that changes while you scroll. A **finished** film keeps
  the bar, full, rather than losing it: `savePlaybackPosition` clears the position row past
  `kFinishedFraction` (95%, sub-10 s ignored) — the rail for that reason, and the card's
  *finished* fact in its own `watched_media` table (v15) that `_loadResumeProgress` merges
  in as `1.0`, with a new in-progress session clearing the mark so the bar always shows the
  title's current state. **The bars are read even when no title is in progress**:
  `loadContinueWatching`'s empty-`playback_positions` branch clears the *rail* but still calls
  `_loadResumeProgress` — a finished title has no position row, so clearing the map there erased
  every watched bar the moment the last in-progress title ended (an auto-advance finishing a film
  whose next-title fetch then failed), until some other title was played. **Movie tab only** — a movie row's `itemId` *is* the card's id, while a
  series tab's rows are episodes and its grid lists series, so `_loadResumeProgress` publishes an
  empty map there rather than an episode-keyed one that can never match a card (which would read as
  the feature working and invite an invented "average of your started episodes" aggregate).
  **The read runs *after* the rail publishes, not before** — `load()` calls
  `loadContinueWatching()` unawaited, so an extra round trip ahead of the rail pushed the rail's own
  publish a tick later and made `test/media_tab_controller_test.dart`'s generation tests flaky (they
  gate on one `_flush()`); the map lands as an additive `mapEquals`-guarded publish, and `_set` does
  not compare, so that guard is load-bearing. It fails soft. Pinned by the `card progress` group in
  `test/media_tab_controller_test.dart`, `test/media_progress_bar_test.dart`, and the DB group in
  `test/persistence_test.dart`; detail: docs/player.md "The card's watched-progress bar".
  **The movie grid can hide finished titles and jump to the first unfinished one.** Both are
  session-scoped and movie-only (`MediaTabController.hideWatched`): a title is hidden only when its
  `resumeProgress` is `1.0`, so started-but-unfinished films stay visible; the jump filters through
  the same path, then `_MediaJumpTargetScroll` widens the display window and reveals/focuses the
  target, extending `_mediaDisplayPages` so paging stays consistent. An all-watched filter shows
  an autofocusing "Show watched" action rather than leaving a D-pad with no rows. Pinned by
  `test/media_watch_filter_test.dart`, `test/media_jump_focus_test.dart` and the watched-filter
  group in `test/media_tab_controller_test.dart`.
  **The movie and series grids are
   reorderable; live, the Continue Watching rail and the season/episode lists
   deliberately are not** (`media_sort.dart`, `MediaTabController.sort`). The five modes are
   release date both ways (default: newest first), name both ways, and **"As provided"** — the escape
   hatch back to the panel's own arrangement, since a portal with deliberate grouping has a reason for
   its order. The choices are **per VOD tab and session-scoped**, not persisted: no preference key, no
   cloud surface, nothing for another device to agree about. **A sorted mode loads the whole catalogue
   (`loadAll`), because global release-date ordering needs every page** — so paging there is a pure
   *display window*: `MediaTabView.displayPages` (owned per kind by `ChannelListScreen._mediaDisplayPages`)
   reveals page 1 at **`firstScreen`** items — what actually fits below the Continue-watching rail — and
   every later page at `firstScreen + (p - 1) * screen`. **There is no paging card any more**: the old
   "Next page" tile took the last cell of every screen, and on a television that meant walking to the
   bottom-right corner, being pulled back up by the rows it revealed, and walking down again for the next
   page. The tail of the window is now a **non-focusable** spinner (`_MediaLoadingTail`) while a page is in
   flight. On a television the page gesture is **Down on the last shown row** (`MediaTabView.downPagerFor`,
   attached only to that row's cards): it calls `onLoadMore()` and then `FocusNode.focusInDirection(down)`
   after the rebuild, so the cursor lands on the nearest card below — the same column, one row down.
   Everywhere else (`!isTelevision`) the scroll listener near the bottom reveals the window, as touch
   always did. For content shorter than the viewport the window report (`onShown -> _onMediaWindowShown`)
   re-runs the loader despite the 500 ms cooldown: with nothing to scroll no scroll event will ever
   arrive, and the reveal must keep growing until `extentAfter > 400` or the catalogue runs out. The
   screenful is computed from what actually fits the viewport
   (`MediaTabView._mediaPageSize` — grid columns × visible rows, or the list's visible rows), and a row
   counts only when **at least half of it is visible**, so a sliver of the next row is not "fitting".
   Because the screenful is re-read every build, a resize re-lands the window on the last row with no
   stored bookkeeping. A
   provider-order ("As provided") tab still fetches a page at a time (`_mediaPagesPerLoad` = 1) and its
   page gesture also pulls the next page when the controller has unfetched pages. The window resets to
   one screen on every dataset-replacing load, category change and sort change. Note the two fetch
   paths still record the page differently, and must not be "tidied" into agreement: `loadMedia` stores
   the **requested** page (`loadedPages = page`) while `loadMoreMedia` stores the page the provider
   **echoed** (`fetched.page`), because a portal that renumbers is authoritative only mid-stream.
   Pinned by `test/media_paging_test.dart` and `test/media_display_paging_test.dart`. **A cold VOD tab loads categories before any items:** `LibraryRepository.loadMedia(categoriesOnly: true)` stores the provider's category list and returns an empty-items snapshot (`MediaTabController.awaitingCategory` drives the "Choose a category" prompt); choosing a category fetches only that category, while a cached catalogue returns immediately (if its cached category list is empty, the warm path repairs just that list from the provider and persists it without re-fetching items) and an explicit "All categories" choice still fetches the full catalogue. Pinned by `test/media_tab_controller_test.dart` and `test/media_paging_test.dart`. **Card shape is a global device preference, portrait (2:3) or
   landscape (16:9)** (`VodCardOrientation`, `AppSettingsStore`, cycled in Settings), and the whole
   setting is one number: `MediaGridMetrics.posterAspectRatio` is an instance field set by
   `forSize`'s `orientation` argument, which **defaults to portrait** because the column ladder and
   every pinned metric were established against 2:3. `childAspectRatio` already derives the cell
   height from that ratio plus a fixed `textBudget`, so landscape is just a shorter cell. **The
   column ladder must stay width-only** — tile width feeds `memCacheWidth`, which is part of the
   image cache key, so moving it re-decodes every poster for a preference that only claims to change
   height. The grid **listens** (`ListenableBuilder` on the notifier) rather than reading once: the
   tile is toggled from the Settings route pushed *over* the media tab, so nothing there rebuilds on
   its own. The Continue Watching rail stays 16:9 in both modes (its thumbnails are video frames,
   already landscape). The narrow **list** thumbnail — what a phone shows instead of the grid,
   since the grid needs a >=600 x 500 dp window — follows the preference too, and **only in width**:
   its height is fixed at 84 (the paging math counts rows by `84 + 24`), so Landscape widens it
   to a 16:9 band rather than shrinking it to 33 px beside the text. Pinned by
   `test/vod_card_orientation_test.dart`, the shape group in
   `test/media_grid_metrics_test.dart`, and the both-shapes sweep in `test/layout_overflow_test.dart`;
   detail: docs/player.md "VOD/series card shape". **"Hide watched" is a per-source view preference**,
   stored in `AppSettingsStore` as `app_hide_watched_<source>_<kind>` (`false` deletes the key) and
   preloaded with the remembered categories into `media_category_cache.dart`, so a tab restores it
   synchronously on its first build instead of flashing the finished titles. The toolbar toggle
   writes through `MediaTabController.setHideWatched`, so a repository swap (profile switch, source
   edit) keeps the button where the user left it; the cache is cleared by
   `resetMediaCategoryCacheForTest`. Pinned by the `hide watched` group in
   `test/media_tab_controller_test.dart`. **The pages readout is only where pages are
   asked for with an explicit gesture**: `Showing 1 234 movies · pages 1/34` names the provider pages
   a television walks through with Down on the last row; everywhere else the tab infinite-scrolls, so
   that suffix is dropped. Dates come from `MediaItem.year`, a
   provider-supplied **`String?`** holding ISO `2026-09-29`, dotted/slashed `29.09.2026`, a bare
   `2026`, or something unparseable — so `releaseSortKey` normalises shape into one integer
   (`yyyyMMdd`) and **an unparseable row sorts last in both directions**, never as year 1: "unknown"
dragging a name sort or reading as ancient is worse than admitting the provider said nothing.
    **Cards don't print the raw shape either:** the grid tile, list row and details sheet run the
    value through `formatReleaseDate` (`sources/release_date.dart`), which applies the OS's
    short-date picture (`LOCALE_SSHORTDATE`, carried by the `iptvs/clock` answer) over the *same*
    `releaseDateParts` parse `releaseSortKey` uses, so display and ordering agree — `2026-09-29`
    reads `29.09.2026` on a Russian Windows, `9/29/2026` on an American one; a bare year, an
    unparseable string, or any platform without a resolved picture keeps the raw value.
    Day-first vs month-first slash dates is genuinely ambiguous, and `releaseSortKey` picks **day-first
    for every row**, never per row — a convention misread uniformly still leaves relative order intact,
   while guessing per row does not. A row with only a year takes part in both directions. **Opening a
   card must not move it**: `_openMedia` keeps the catalogue row's `year` on the in-grid copy
   (`_sameSortPosition`, `channel_list_screen.dart`) because a provider's `get_vod_info` can report a
   different `releasedate` than the `get_vod_streams` row — replacing the row would re-sort the
   newest-first grid and the card would vanish from under the user (it returns on restart, the cache
   still holding the catalogue row). **Ties keep
   their incoming order** (`favorites_order.dart`'s explicit-last rule, same reason: `List.sort` is not
   stable), which is why Favorites is `orderedByCatalog`-grouped *first* and sorted after — and the
   visible-list memo keys on `sort`, since the snapshot itself is never reloaded. Pinned by
   `test/media_sort_test.dart` and the "grid ordering" group in `test/media_tab_controller_test.dart`
   (`setSort` is idempotent and `_set`-gated, like every other controller publish), `live_focus_coordinator.dart` (the live D-pad selection model),
  `epg_grid_screen.dart` (the TV-guide timeline, selection-cursor model) — both navigation models
  are documented in docs/tv-navigation.md. `sources_screen.dart` manages provider configs
  (add/edit/delete/activate, ↑/↓ reorder via `SourceStore.setAll`); `source_settings_screen.dart`
  toggles a source's categories, edits advanced catch-up timezone/offset/window overrides, and cycles
  the per-source **catalogue refresh interval** (`settings['refreshInterval']`, startup/6/12/24/48 h,
  default 24 — `lib/sources/refresh_interval.dart` + `SourceRefreshStore`); it refreshes **channels +
  VOD, never the EPG**, runs after the cached load (never instead of it), is decided once per screen
  by the pure `planSourceRefresh`, and stores *when it last ran* device-locally in the keychain, not in
  `settings` (which rides the cloud). A manual refresh resets that timestamp. **A VOD tab also acts
  on its own cache age when opened**: `MediaTabController` is given the interval and, after painting a
  snapshot that came from the cache with `media_sync.synced_at` older than it, runs one silent
  `forceRefresh: true` (once per tab per screen, logged as `media refresh check … due=…`). Without
  that, Movies/Series kept their first-visit catalogue until Reload — the screen-level check runs
  right after the live load, when no VOD tab is open yet. See docs/sources.md
  "Scheduled catalogue refresh". Those edits are persisted on `SourceConfig.settings`; its category rows are **lazy slivers**, because
  `ListView(children: [...])` builds every child up front and a portal with thousands of
  categories rebuilt all of them on every keystroke and every toggle — the D-pad took seconds to
  answer. The filtered lists are cached on the query and the hidden-id set is resolved once per
  section, since `hiddenCategoryIds` rebuilds a `Set` per call. `SourceCapabilityReporter` owns the EPG/catch-up/
  resolution summary; the UI preserves `unknown` for playlist-dependent M3U behavior rather
  than guessing. Favorites are tagged from
  the per-item surfaces and appear as a "Favorites" entry atop each category list. Live adds a
  second **"Favorites · All sources"** entry when favorites exist in a source *other* than the
  active one (`kAllSourcesFavoritesCategoryId`, `global_favorites_controller.dart`): it is **not**
  a filter over the loaded catalog but a cache read across every `source_id`, so it lists channels
  the active source has never heard of. It inherits the profile scope rather than adding one: the
  `favorites` key is `(profile_id, source_id, kind, item_id)` (schema v18 — the bound profile
  lives on `AppDatabase.bindFavoritesProfile`, set from `_loadActive`, and the cloud pull/push
  name theirs explicitly), and `SecretLocatorVault` is process-wide, not per-source —
  and it plays a row through a repository built for its *owning* config (`_repoFor`), never the
  active one. Rows carry an **EPG keyed by `(sourceId, channelId)`**
  (`GlobalFavoritesController.epgFor`, refreshed on the same one-minute cadence as the active
  guide) — never the *active* source's maps, which are keyed by a channel id a foreign row can
  collide with, so reading them would print another provider's programme against this channel.
  Every surface that prints a programme resolves through the owning source (`_epgFor`): the row,
  the preview panel, the phone sheet and the fullscreen player. `LiveTabView.epgFor` is that
  pair-keyed path, and `showsEpg` — not `now.isNotEmpty` — is now the row-height input, because a
  view served by `epgFor` has empty maps while its rows are the tall kind. A foreign source's
  guide is only refreshed while that source is active and so can be stale; that degrades to
  *nothing* rather than to something wrong, since both halves of the query are bounded by the
  current instant. The refresh uses the channel-constrained `nowNextForChannels` (the row set is a
  small known list — the case that query exists for), not the whole-source `nowNext`.
  A favorite starred on the **active** source reaches this view immediately through
  `applyLocalChange`, which inserts the row in catalog order with no I/O: the write goes through
  `FavoritesController`, which knows nothing about this controller, so without it the view only
  caught up on the next full reload. It is an insertion rather than a reload because it runs on
  every star press, and a reload re-reads the OS keychain and requeries every contributing source.
  They **do preview**, on the owning source's repository
  (`LivePreviewController.start(from:)`), and go fullscreen through the same seamless handoff as
  any other row (`_openLivePlayer(repo:)`); the star and the reconnect re-resolve are likewise
  routed to the owning source. The controller **fails soft** — a keychain or cache
  error empties the view rather than taking the main channel list down with it.
  **The preview's identity is `(sourceId, channelId)`, never the channel id alone**
  (`LivePreviewController.isPreviewing`, the screen's `_isPreviewing`/`_repoForChannel`). Channel
  ids are unique only *within* a provider, and this view is exactly where two of them meet — an id
  match alone can be a different provider's channel, which silently means going fullscreen on the
  wrong stream, suppressing a hover re-arm that should have fired, or locking the preview panel to
  the wrong row. Every "is this the previewing channel?" comparison in `channel_list_screen` and
  `live_tab_view` goes through that pair; the one inside `_openLivePlayer`'s read-once block reads
  `previewSourceId` as a local beside `previewChannelId` rather than calling the helper, because
  re-reading the controller mid-decision is the desync that block exists to prevent.
  **Every Favorites view is ordered by the catalog, never by insertion**
  (`favorites_order.dart`): source order (the sources screen's own arrangement) → category order
  → the channel's order inside that category. Favorites are a *set* keyed by
  `(profile_id, source_id, kind, item_id)` synced as a delta, so there is deliberately nowhere to
  store a sequence — two devices could not agree on one, which is the conflict class the delta
  exists to avoid — and the order is therefore derived at display time. Callers pass rows
  **already filtered out of the catalog in catalog order** and `orderedByCatalog` only regroups
  them, so there is no index to build over a 250k-channel list and nothing that can drift out of
  step with it; the
  incoming order survives as the innermost tie-break, which is **explicit because `List.sort` is
  not stable**. An unranked row (category dropped by a refresh, null `categoryId`, deleted source)
  sorts *last* — it is still a deliberate pick, and ranking it 0 would float the least
  identifiable rows to the top. The live view ranks against the **full** category list, not the
  visible one, because a favorite is shown even when its category is disabled. The category order
  it ranks against is now stable in its own right — see "Category order" below.
  Live channels
  with an archive (`Channel.hasArchive`) get a catch-up button (`CatchupSheet`, played via
  `Source.resolveArchive`). `diagnostics_screen.dart` views/exports the in-memory log;
  `profile_pick_screen.dart` is the boot-time profile picker.
- **`lib/widgets/`** — shared widgets: `focusable_card.dart` and `tv_text_field.dart` (central to
  TV navigation — see docs/tv-navigation.md), `app_bar_action.dart` (AppBar actions are icon +
  **label** on the wide layout — every TV, where a remote can't hover a tooltip — and icon-only
  with a tooltip below it; use it rather than a bare `IconButton` for AppBar actions),
  `profile_avatar.dart`, `favorite_controls.dart`,
  `release_notes_view.dart` (dependency-free changelog renderer used by the update dialog), and
  `image_utils.dart` (all network images go through `cached_network_image` with display-sized
  decode — don't add bare `Image.network`). **Pass `memCacheWidth` alone, never both dimensions:**
  both non-null selects `ResizeImagePolicy.exact`, which decodes to the target aspect *regardless
  of the source's* — i.e. `BoxFit.fill` at decode time, leaving the `BoxFit.cover` that was meant
  to crop with nothing to crop. Every VOD poster was stretched 5–38% (varying tile to tile in one
  row, since the box aspect moved with how much text a tile carried) and a backdrop-less
  continue-watching thumb squashed 2:3 into 16:9. Use `ResizeImage(..., policy: .fit)` explicitly
  if a ceiling on the other axis is ever genuinely wanted.
  **`memCacheWidth` is part of the cache key, so a size that wobbles is a re-decode** — a miss
  re-runs the whole async resolve with the `placeholder` on screen. Decode widths snap *up* to
  `kImageCacheSizeBucket` (32 physical px) so a window drag / text-scale change / fractional grid
  division reuses the bitmap, and — the bug that prompted it — **a focus indicator must never
  change layout**: `FocusableCard`'s ring is a `foregroundDecoration` behind a fixed-width
  transparent border (`kFocusableCardBorderWidth`, which `MediaGridMetrics.tileBorder` reads
  rather than restates), because a `decoration` border insets the child and animating it
  1→2 px re-decoded every poster the D-pad walked over (docs/tv-navigation.md). Every `errorWidget` must call
  `logImageFailure` (`image` diagnostics scope, redacted, throttled): call sites deliberately render
  the *same* widget for `placeholder` and `errorWidget`, so a screen of fallbacks is otherwise
  indistinguishable from one still loading — which is exactly why a real "no artwork until restart"
  report left nothing in the exported log. **Every `CachedNetworkImage` passes
  `cacheManager: artworkCacheManager`** (`lib/widgets/artwork_cache.dart`): it is the default cache
  key with a `FileService` behind it that fetches artwork **direct first and through the configured
  proxy only if that fails** (a LAN poster must not be sent through a phone's Wi-Fi proxy, and a
  filtered CDN must still load), while API traffic follows the proxy setting outright. **XMLTV guides
  follow the same direct-first rule** (`DirectFirstTransport`, `lib/data/direct_first_transport.dart`,
  used by the m3u/xtream/stalker guide downloads) and share one per-host failure memory with artwork
  (`shouldTryDirectFirst`/`noteDirectFailure`), so a guide beside the panel is a LAN fetch too. The proxy
  itself is `lib/data/proxy_config.dart` (System/Custom/Off, resolved per platform, bypass list
  honoured); detail: docs/sources.md "The HTTP proxy". **A LAN address is always `DIRECT`** —
  dotless names, `.local`, `localhost` and the private IPv4/IPv6 ranges never reach the proxy
  (`ProxyEndpoint.isLocalHost`): a proxy closes a request for `http://transmission/...`, which is
  exactly the "Connection closed before full header was received" failure the panel reported.
  **The video stream has its own per-kind switches** (`Settings -> Proxy`, "Streams through the
  proxy: Live / Movies / Series"; `StreamKind`, `streamProxyEndpointFor`). They default off, because a
  player (ExoPlayer/mpv) never used `HttpOverrides` and every older install fetched streams directly.
  Every stream-opening path must ask that one function: the Android `open` payload, `SharedEngine`
  (its proxy is part of the engine-reuse key), the embedded mpv `http-proxy`, and the Linux-native
  `--http-proxy`. Detail: docs/sources.md "The HTTP proxy".
- **`lib/theme.dart` carries the design tokens, the breakpoints, and the motion helper.**
  **The wide/narrow choice goes through `isWideLayout(size)`, never a bare width comparison** — a
  television is the two-pane layout whatever its logical width says. Logical width is physical
  pixels over the device pixel ratio, so one 4K panel reports 960 at dpr 4.0 and 873 at dpr 4.4:
  a set-top box lands either side of `kWideLayoutMinWidth` on a density it picked, and the phone
  layout it falls into is silent (no category pane, no preview panel, so no shared-engine preview
  path at all). `isTelevision` (`data/device_class.dart`) is resolved **once, awaited in `main`
  before the first frame** off the existing `iptvs/device` channel, and fails closed to false.
  Kotlin answers it from `UiModeManager` **or** the leanback/television system features, because
  boxes that report `UI_MODE_TYPE_NORMAL` while being televisions are common. Don't lower
  `kWideLayoutMinWidth` to fix a TV — that band exists to keep large phones in landscape on the
  handset layout.
  `AppColors` includes semantic `danger`/`warning`/`success` (they exist because six call sites had
  hand-rolled the same red) and `accentFill` — `accent` darkened just enough that white 14 px bold
  clears WCAG AA 4.5:1 on a filled button (measured 4.64:1; plain `accent` is 3.95:1), while
  `accent` itself stays the brand hue for rings and progress, where it sits on the dark ground.
  Every breakpoint lives here and **must be measured against `MediaQuery.sizeOf`**, never a
  `LayoutBuilder`'s post-`SafeArea` constraints. Route explicit animation durations through
  `appMotion(context, …)` — Flutter honours the "remove animations" accessibility flag for its own
  route transitions but not for `AnimatedContainer` and friends, which is most of what this app
  animates.
- **`lib/player/player_screen.dart`** — playback lifecycle/native coordination;
  `player_overlay.dart` contains the embedded presentation widgets. See "Player" below +
  docs/player.md.

## Key conventions

- **Provider-specific data rides in `extra`.** `Channel`/`MediaItem` carry a
  `Map<String,dynamic> extra` that only the owning `Source` interprets (Stalker `cmd`, Xtream
  stream id, etc.). Keep provider details out of the shared models and out of the UI.
- **Resolve streams at play time, never ahead.** Stalker `create_link` URLs are short-lived.
  `Source.resolve` / `resolveMedia` are called right before playback.
- **Sealed playback locators: models come out of the cache encrypted; only `LibraryRepository`
  reveals them.** `protectSecretLocators` encrypts the locator fields of `extra` (`url`, `cmd`,
  `streamUrl`, …) into `extra['secretLocator']` on write; `readChannels`/`readMediaItems`/
  `readMediaItemsByIds` map rows **synchronously with no crypto** and hand back *sealed* models
  (decrypting a 250k-channel library to play one channel was the dominant cold-start cost — see
  docs/validation-baseline.md). `AppDatabase.revealChannel`/`revealMediaItem` decrypt one model,
  and are called at exactly these **reveal points** in `library_repository.dart`: `resolve`,
  `resolveArchive`, `resolveMedia`, `mediaDetails`, and the **`parent` argument** of `loadMedia`
  and `loadMoreMedia` (`StalkerSource._seasonPlaybackHints` reads a *cached* season's
  `extra['cmd']` to build playable episodes — the easiest one to miss). Reveal is a no-op on an
  already-plaintext model, so it's always safe to add one. Missing a reveal point makes that
  content silently unplayable, so every `Source` site that consumes a locator field carries a
  release-inert `assert(!hasSealedLocator(...))` (`m3u_source` resolve/resolveArchive,
  `stalker_source` resolve/resolveMedia/`_seasonPlaybackHints`) — keep that assert when adding a
  locator-consuming path. Write paths must survive a *sealed* model round-tripping back through
  them (`protectSecretLocators` preserves the existing ciphertext when it finds no plaintext
  locator); `resetEnrichedMediaDisplayFields` relies on this. On-disk format is unchanged — this
  is a model-lifetime contract, not a schema one. Pinned by `test/sealed_locator_reveal_test.dart`,
  the "AppDatabase sealed locators" group in `test/persistence_test.dart` (including a
  `SecretLocatorVault.decryptCount` assertion that a bulk read decrypts *nothing*), and
  `test/secret_locator_vault_test.dart`.
- **Async publishes are generation-guarded.** `MediaTabController`, `LiveController`, and
  `HomeShell._loadActive` each hold a monotonic `_loadGeneration`: only dataset-replacing ops
  (`load`, `setCategory`) bump it and publish results only if still current; subordinate ops
  (`loadMore`, `search`, `clearSearch`, `refreshNowNext`) read it without bumping and abandon
  superseded results — so a refresh always beats an in-flight pagination, never the reverse.
  Disposal is expressed solely through `_disposed`, checked in `_set` (the only
  `notifyListeners` site). Pinned by `test/media_tab_controller_test.dart` and
  `test/live_controller_test.dart` — keep new async publish paths behind these guards.
  Additive to (never instead of) the generation guard: a `LoadToken`
  (`lib/data/load_token.dart`) per generation stops a superseded load from **overwriting a
  populated cache** (the generation guard only stops the UI publish). It is
  delivered via the settable `LibraryRepository.loadToken` field — set in the same synchronous
  prologue as the call, read into a local before the method's first `await` — not a method
  parameter, because the pinned tests' `_GatedRepo` overrides would break on any signature change.
  **A settable field is inherited unless a caller claims it**, and the repository is shared: the
  movie and series `MediaTabController`s are built over one, each cancels only its own token, and
  `dispose` cancels one outright. So every caller sets `loadToken` in its own prologue — including
  the non-controller ones, `MediaDetailsSheet`'s season/episode drill-downs, which set it to
  **null** (nothing can supersede a load writing to its own `(kind, parentId)` key) rather than
  inheriting a token that may already be cancelled. Pinned by `test/media_details_episode_test.dart`.
  **Overwriting, not writing: a superseded load still *seeds an empty* cache**
  (`db.replaceLibrary`/`replaceMediaLibrary`'s `onlyIfAbsent`, whose predicate is evaluated
  *inside* the write transaction and is the exact complement of the matching cache-read gate).
  Refusing the write outright is how a device gets permanently stuck, and it is a field report,
  not a hypothesis: a 66 MB playlist costs ~55 s on a low-end TV box (29 s download + 26 s
  isolate parse), every repository rebuild cancelled the load — the load-time M3U→Xtream probe
  alone does one per app start — and the finished catalog was discarded, so the cache stayed
  empty and the next attempt paid the full 55 s again, forever. Overwriting stays barred because
  the channel cache has **no age check** (anything written stands until a forced refresh),
  commit order is not fetch order, and `upgradeM3uToXtream` keeps the source id — so a late M3U
  write can land playlist-shaped rows under a source that is now Xtream, whose `resolve` falls
  back to `channel.id`, silently unplaying every channel. `loadMoreMedia` keeps the plain skip:
  it guards page bookkeeping, not freshness, and returns early when there is no cache to seed.
  A superseded load also schedules **no** EPG refresh — `EpgIngestCoordinator` is last-start-wins,
  so a late one would take the slot from the correct refresh already running. `loadToken` does
  not reach the EPG batch path at all; the coordinator mints its own tokens for that. Pinned by
  `test/epg_batch_cancel_test.dart` and the "replaceLibrary onlyIfAbsent" group in
  `test/persistence_test.dart`.
- **Large provider payloads are ingested one-pass off the main isolate.** Xtream/Stalker
  catalogs ≥256 KB go bytes-in→typed-list-out through top-level workers
  (`decodeLiveChannelsBytes`/`decodeMediaItemsBytes`, Stalker `_ingestStalkerChannels`) — the
  dynamic JSON graph never crosses the isolate boundary; smaller payloads parse inline (isolate
  spawn would dominate). Downloaded XMLTV guides go **to a temp file, never to memory**
  (`xmltvGuideFeed` → `readToFile`), and the worker inflates and event-parses them from disk
  (`parseXmltvFileBatched`), skipping unmatched programmes at the start tag — so a guide's size
  costs disk and parse time, not RAM (`kEpgWorkload` 512 MiB body / 4 GiB decoded; don't
  reintroduce a whole-body read on that path — docs/sources.md "Guide size"). Batches stay
  bounded (single in-flight batch by design) on their way into `replaceEpgStream`.
  Sources with a batched guide implement the optional `BatchedEpgSource` capability interface —
  deliberately separate from `Source`, since `implements` doesn't inherit default bodies.
  Don't add new parse/map work on the main isolate for provider-sized payloads, and don't
  return both a dynamic and a typed graph from a worker.
  A source that memoizes its catalog in memory (Stalker `_channelCache`, M3U `_ensureParsed`,
  Xtream `_mediaListCache`) implements the same-shaped optional `RefreshableSource { invalidate() }`
  so a *forced* reload actually re-hits the provider: `LibraryRepository.load`/`loadMedia` call
  `invalidate()` (via `is RefreshableSource`) only when `forceRefresh` is true — never on a
  non-forced load or on `loadMoreMedia` pagination.
- **A source can carry several XMLTV guides, and they merge per *channel*, never per
  row.** `fields['epgUrls']` (newline-separated, **additional** guides only — the primary stays
  `epgUrl`/`url-tvg`, `xmltv.php` or `get_epg_info`, so an older build pulling this source still
  reads guide 1)
  feeds `mergeEpgGuides` (`sources/epg_guides.dart`), capped at `kMaxEpgGuides`. A channel is
  claimed by the first guide that carries it and later guides are filtered against those claims,
  because `nowNext`'s "now" half has no `GROUP BY` and folds rows into a map by channel id — two
  guides covering one channel would make its now-playing programme *nondeterministic* and draw
  overlapping cells in the EPG grid. **Failure policy turns on whether the failing guide had
  already yielded:** a guide that fails *before* yielding (refused, 404, bad gzip) wrote nothing
  and is skipped — the provider's own guide being the broken one is exactly why a user adds a
  top-up — while one that fails **mid-feed rethrows**, because its batches are already in the
  caller's transaction and completing normally would commit a *truncated* guide as a whole one,
  dropping the previous guide and advancing `epg_synced_at`. All failing likewise rethrows, since
  `replaceEpgStream` reads a normally-completed empty stream as a successful *empty* guide.
  Matching is `tvg-id` first, then normalised display names for whatever the ids missed
  (`sources/epg_matching.dart`), and **both indexes are many-valued — one guide entry claims
  *every* channel that carries its id or its name** (`kMaxMatchGroup` = 8 on each). That is the
  normal case, not a fallback: a panel gives every feed of one channel the same `epg_channel_id`
  (Xtream Codes: both the UHD and the FHD row of `Первый канал` carry `146`, because to the panel
  they are one channel with one schedule). `tvgIdToChannelId` used to be `tvg-id → one channel`
  with `map[tvg] = c.id` — *last row wins*, so the feeds collided, the last one took the whole
  guide, and the others were permanently bare, with no second path to them because a provider's own
  guide is id-only. **Names are for user-added guides only** (`epgNameIndexFor`) — a provider's
  guide and its playlist share ids by construction, so enabling names there would change every
  existing install's EPG on upgrade and put a 250k-channel index build on the main isolate for
  users who added nothing. On **Stalker**, whose channels carry no `tvg-id` at all, names are the
  only path — which makes `normalizeChannelName`'s token separator load-bearing rather than
  cosmetic: it is whitespace and punctuation and **never `[^a-z0-9]`**, because that class counts
  every non-Latin letter as a separator, so a Cyrillic name once reduced to the empty key and a
  Russian portal's guide matched nothing at all. Same trap on Xtream Codes for every feed the
  panel gave no `epg_channel_id` to (`mapLiveChannels`). Both halves are the same report: two
  feeds of one channel, **both** on `epg_channel_id: 146`, one guide entry declaring both names,
  fetched from a **link the user specified in the source's EPG settings** — the id map silently
  dropped one feed, and the name path could not pick it up either. Stalker's own guide is not
  XMLTV, so it joins the merge as a plain feed, and
  its third-party downloads deliberately bypass the portal transport, which would otherwise send
  the MAC cookie and Bearer token to an arbitrary user-supplied host. Saving the guide list calls
  `AppDatabase.invalidateEpg` (clears `epg_synced_at`, **keeps** the programmes), or the change
  would be invisible until the guide aged out. Read
  [docs/sources.md](docs/sources.md) before touching the claim rules.
- **Liveness is provider metadata, not inferred.** `StreamInfo.isLive` is set by the `Source`.
  Don't guess from stream duration (an HLS live window looks finite). Live = no seek bar.
- **Secrets must never reach logs, on-screen errors, or exported diagnostics.** Provider URLs and
  errors carry credentials. Use `redactUrl` (`lib/data/net.dart`) for any URL that goes into an
  error/log, and `redactText` (same file) for free-form text that may *embed* a URL — it redacts
  **every** URL in the text, not just the first (a line quoting the requested and the redirected
  address), and also
  scrubs credential-shaped *path* segments (`/live/user/pass/1.ts`): token/long-shaped segments,
  plus the two segments right after an IPTV route keyword (`live|movie|movies|series|timeshift|play`)
  regardless of length (the stream id/filename stays), which `redactUrl`'s query-focused redaction
  doesn't touch. Stalker additionally uses `redactStalkerDiagnostic` /
  `_redactUrl` for MAC/Bearer tokens. The diagnostics log is user-exportable — assume anything
  you log may be shared for support. **Redaction is not a reason to log nothing**: a failure line
  must name the *source* (`repo.source.name`) and carry the exception type plus its redacted text
  (`detail=`), because `sourceLoadErrorMessage` is a deliberately coarse bucket and an export of
  those alone could not tell an `HTTP 403` from a closed client — nor, on a four-source install,
  say which source failed.
- **A provider that answered with a status gets that status quoted back at the user.**
  `sourceLoadErrorMessage` reads `HTTP <nnn>` out of the thrown message and maps 401/403/407 to
  credentials, 404/410 to the URL, 429 to rate-limiting, and **everything else to the provider** —
  including codes outside the standard range, since a real report arrived as `HTTP 884`. The status
  is printed on purpose: the URL beside it is already redacted, so the number leaks nothing, and
  attributing a refusal to the provider stops the old generic "check its details and try again"
  sending users to re-type credentials that a `player_api.php` call had authenticated seconds
  earlier. The keyword path stays for status-less failures — `{"user_info":{"auth":0}}` arrives as
  HTTP 200 and only `XtreamSource.connect` knows it failed. Pinned by
  `test/source_load_error_test.dart`.
- **HTTP timeouts.** All `HttpClient`s set `connectionTimeout` (TCP handshake only). For the
  response, use `response.readBytes()` and `.timeout(kHttpReadTimeout)` on `request.close()`
  (both in `lib/data/net.dart`) — `connectionTimeout` does **not** cover a server that connects
  then stalls mid-body.

## TV / remote navigation (essentials)

Full D-pad navigability is a hard requirement (Android TV target). **Read
docs/tv-navigation.md before touching focus or navigation code** — the current design replaced a
per-row-focus approach whose races produced repeated D-pad bugs, and the doc records why.

- Lists/grids use `FocusableCard`; text inputs use `TvTextField` ("OK to edit") — never a bare
  `TextField` on a TV-facing screen (it traps D-pad focus). The profile-PIN dialog
  (`widgets/pin_entry.dart`) takes that further and uses **no text field at all** off desktop: a
  3x4 pad of `FocusableCard`s is arrow-navigable by construction and needs no IME, while hardware
  digits still bubble up from the focused button so a remote's number keys work
  (`pinKeypadForPlatform`). **That pad fits the window rather than scrolling** — a D-pad cannot
  scroll a modal, so a key below the fold is a profile that cannot be opened: `Flexible` +
  `FittedBox(scaleDown)`, the explanatory line dropped below a 420 px viewport, and digit labels
  opted out of text scaling. Swept over sizes and text scales in `test/layout_overflow_test.dart`.
- **Exception:** the two live-tab lists and the EPG grid are **selection models** — one focus
  node + a selected index; rows are *not* focus targets. Never add focus nodes to their rows.
  The category sidebar sets an explicit `itemExtent` (`kCategoryRowExtent` 48 in
  `live_tab_view.dart`). The channel list is **per-row**: a row with no programme takes
  `kChannelRowExtentPlain` (72) and one drawing now/next takes `kChannelRowExtentWithEpg` (112),
  through `LiveRowLayout` (`lib/screens/live_row_layout.dart`) — which is also what the coordinator
  scrolls by (exact prefix sums, not `index * extent`). Both the list's `itemExtentBuilder` and the
  coordinator read that one object, so index→offset cannot drift; the tallest EPG row must still
  fit `kChannelRowExtentWithEpg`.
- **The EPG grid's horizontal reveal must use the geometry the row painted, not the programme's
  own times.** Grid rows are horizontally virtualized, so a reveal that pans away from the cursor
  doesn't hide the selected cell — it stops building it, and the guide "jumps somewhere with no
  apparent focus". `_revealProgrammeAt` therefore takes (items, index) and passes `nextStart` to
  `_cellWidth` exactly as `_layouts()` does, and a cell `width >= _timelineWidth` is revealed from
  its **leading** edge (the title is drawn there).
- **Movement is deliberately asymmetric: Down wraps; Up never wraps — it escapes upward.**
  Right first enters the selected channel row's **favorite star** (the intra-row
  `ChannelRowColumn`; OK there toggles the favorite in place) and Left peels it back before
  crossing panes; beyond that Left/Right cross panes, and every arrow is consumed (geometry
  traversal never runs in the live body).
- **A body with no focusable rows must put focus on its own action.** The live tab is a
  selection model, so when a load fails there are no rows *and* no focus targets: the "Try again"
  button rendered, was the only thing on screen, and could not be pressed from a remote. Both
  tabs' error bodies are now `SourceErrorView` (`widgets/source_error_view.dart`), whose retry
  autofocuses — safe because that body only mounts on a failed load, which replaces the list
  wholesale. Pinned by `test/source_error_view_test.dart`.
- **A media tab opens its focus on its Continue-watching rail, when it has one.** The movies/series
  tab is ordinary focus nodes, but its *initial* one is a priority rule (`railTakesFocus` in
  `media_tab_view.dart`): rail drawn + nothing played this session → the rail's newest entry;
  rail drawn + `lastPlayedId` still visible → **that grid tile, unchanged on purpose** (returning
  from a details sheet must land where you left); no rail → grid item 0 (the old behaviour);
  searching → the results (the rail isn't drawn); loading/error/empty body → **not the rail**, the
  body's own action owns it. The rail used to be unfocusable entirely (no `autofocus`, no focus
  node) while the grid's `else i == 0` sent a fresh open to the catalog's *first* title with the
  recents drawn right above the cursor. **Exactly one autofocus candidate per tab** is part of the
  rule — two racing ones are decided by tree order — so both sites are gated on the same flag, and
  the rail's sliver is built by a closure because the answer is only known inside the
  `LayoutBuilder`. Pinned by `test/media_tab_focus_test.dart` (asserts the autofocus *set*, and real
  `hasFocus`). Detail: docs/tv-navigation.md "Where a media tab opens its focus".
- **Typed channel numbers are one shared entry, and the coordinator does not perform the jump.**
  `ChannelNumberEntry` (`screens/channel_number_entry.dart`) owns the digits, the match, the commit
  rules and the chip, and both surfaces that accept a number (the live list and the fullscreen
  player) use *that* one — a chip is learned once, and two entries would be two answers to "what
  does 200 mean". 1–4 digits; **exact match anywhere in the catalog beats a prefix match**, then the
  first prefix match in catalog order; a four-digit match **commits on the keystroke**; a shorter or
  unmatched buffer waits 1500 ms (clock restarts per digit) or Enter/Numpad-Enter/Select; a
  no-match commit is a no-op. The **search space is every channel some view can draw** (catalog
  minus disabled categories, plus favorites — a favorite is drawn from a disabled category on
  purpose), never `_visible`: matching against the current group would make the same digits mean
  different channels depending on where the user was. `LiveFocusCoordinator` handles digits **before**
  the empty-list bail (a number is the way *out* of an empty group) and hands the matched channel to
  the host's `onNumberCommitted` — it used to move its own cursor, which only worked for a channel
  already on screen, and the live list is a selection model that cannot select what it does not draw.
  The host reveals (search cleared first, then the pure `planNumberJumpGroup` ladder: current group →
  "All channels" → Favorites), selects, and then per surface: retarget a running preview (never
  restart one already showing that exact `(sourceId, channelId)`, never *start* one that is not
  running), or in full screen the same same-engine swap a zap does, realigning the list behind
  without focusing it. **Both live player routes must wire it** — `_openLivePlayer` *and*
  `_openFullscreenDirect` (narrow windows, cross-source favorites); the second one originally passed
  `onZapChannel` alone, so digits were inert on a phone and on every foreign favorite, and a null
  gate fails silently rather than visibly. **The reveal's scroll is deferred, the cursor is not:**
  after a group switch `selectChannel(index, reveal: false)` runs synchronously and
  `revealSelectedChannel()` runs in a post-frame callback, because the list scrolls by
  `index * extent` arithmetic and a reveal issued before the new group is rendered is clamped
  against the *outgoing* list (and `_selectCategory`'s post-frame `jumpTo(0)` would override it) —
  a jump that selects correctly and looks like it did nothing, with the row above the viewport.
  `_selectCategory` takes `scrollToTop: false` for that case. A channel no view can draw is not
  matchable, because the chip would name it and
  then select nothing — and re-enabling a category the user disabled is not a keystroke's decision.
  The preview **picture** is a play target through one pointer gesture: a single click starts the
  preview when the panel shows the logo and goes fullscreen when one is running — the row's second
  activation, so the "… again for fullscreen" hint is literally true — which requires
  `HitTestBehavior.opaque` because the running video is `IgnorePointer` and nothing else under the
  middle of the picture would satisfy a `deferToChild` detector.
  Pinned by `test/channel_number_entry_test.dart`, `test/channel_number_chip_test.dart`, the
  `number entry` and `revealing a jumped-to channel` groups in
  `test/live_focus_coordinator_test.dart` and the preview-picture group in
  `test/live_tab_layout_test.dart`. Detail: docs/tv-navigation.md "Typed channel numbers".
- **The Back ladder** (`channel_list_screen` `_handleRootBack`): **Back leaves.** One press arms
  the exit confirmation (snackbar, 2 s), the next exits — no per-press rungs through the list,
  sidebar, search box or tabs (arrows do that), and a text field still owns Back while editing.
  Exit is behind the double-Back snackbar. Why: from the player the old ladder cost four or five
  presses and two of them looked like unrelated navigation.
- Pinned by `test/live_focus_coordinator_test.dart`, `test/channel_list_focus_test.dart`,
  `test/epg_grid_test.dart`, `test/tv_text_field_test.dart` — keep them green.
- Selection-model rows still expose accessibility semantics: useful
  channel/programme labels, selected state, list position, activation, and
  favorite state/action. `FocusableCard` consumers should provide a concise
  `semanticsLabel` when visual descendants would otherwise read as a fragmented
  tile.
- **The fullscreen live player has its own key map, live only while chrome is hidden.** Arrows zap
  only when `live && !chromeVisible`: Up = the next higher list index (`index + 1`) and **both
  directions wrap** — a deliberate divergence from the live tab's Up-never-wraps rule, since there
  is nothing here for Up to escape *to*. Right is the "previous channel" toggle, and **Left (or
  GUIDE) opens the quick list** (Phase 6). Digits, PageUp/Down, CHANNEL_UP/DOWN
  and the last-channel key are
  live regardless of chrome, since they're unambiguous; none of the zap keys ever reveal the
  chrome — revealing it on the first Up would hand the second Up to the control row instead of the
  next channel. With chrome visible, Up/Down keep their ordinary volume binding. The digit-entry
  constants and key map (`kDigitEntryCommitDelay`/`kDigitEntryMaxDigits`/`kDigitEntryKeys`) are
  shared between `LiveFocusCoordinator` (the live tab) and `player/zap_command.dart` (in-player) —
  typing a channel number on a remote is the same gesture in both places. A digit match is scoped
  to the **zap range only** (never the whole source); a miss shows "No channel N" in the banner
  and leaves playback alone. **Android implements the same rules natively (Phase 2, done):**
  `ZapKeyPolicy` (Android-free, pinned like `PlayerBackPolicy`/`ReconnectPolicy`) is consulted in
  `HdrPlayerActivity.dispatchKeyEvent` ahead of Back/`super`, digit-pending Back/OK read a native
  mirror of `setZapBanner`'s buffer rather than round-tripping to Dart, and a settled `zapTo`
  rebuilds the engine only when headers or the buffer preset actually changed (resetting every
  watchdog counter either way, never `armHandoff`) — a rebuild of an adopted engine un-adopts via
  `SharedEngine.invalidateFromFullscreen` first. The favorite star reports **both** live (`nativeZap
  favorite:0|1`, so a session that has zapped away updates the right channel) and at close
  (`RESULT_FAVORITE`, the one guaranteed to survive a kill) — both absolute, never a toggle, so they
  can't disagree. **Phases 3–5 are now implemented too**: the shared Flutter overlay draws its own
  bottom-bar banner (`ZapBannerState`, pure — reused by Windows' SDR embedded surface), the Windows
  native HWND surface owns a C++ key ring (`zap_key_policy.h`, a structural mirror of `ZapKeyPolicy`)
  plus its own GDI banner, and the Linux Lua OSD registers its own zap-only key bindings per stream
  and draws the same banner. Only iOS's zap input remains outstanding.
  Detail: docs/player.md "Live zapping", "Android native input + banner (Phase 2)", "Windows",
  "Linux"; the key table is in docs/tv-navigation.md "In-player navigation".
- **The quick list (Phase 6) is a mode stack over one list, not a three-column panel.**
  categories → channels (each with a now-playing line) → that channel's schedule for **today**;
  Right/OK descends, Left/Back ascends, Back at the top closes. It opens on the *channels* mode
  positioned on the playing channel — the only rung that needs no fetch, so it draws on the frame
  of the keypress. **Picking a category re-ranges the session's Up/Down too** (an empty one is
  refused rather than applied, since a session with no entries has no channel to be on); on the
  cross-source Favorites range, whose rows have no provider categories, the top mode lists the
  **owning sources** instead. OK on a channel zaps to it through the ordinary settle path and
  closes; OK on a **past** programme of an archive channel does **not** play catch-up in place —
  catch-up is VOD-shaped, so the controller records `pendingCatchup`, asks the route to close, and
  the channel list opens it through the shipped `_playCatchup`. While the list is open it owns
  navigation: nothing changes channel except an explicit OK, digits move the cursor instead of
  zapping, and the zap banner yields to it. Dart owns cursor, mode and paging; natives get a
  **window** of ~40 preformatted rows (`setQuickList`, `kZapWindowRows`) and send
  `zap:list`/`zap:close`/`zap:move:±n`/`zap:activate`/`zap:descend`/`zap:back`. The frozen payload
  is in docs/player.md "The quick list (Phase 6)"; the selection model and its Back rungs are
  in docs/tv-navigation.md. **The pointer speaks the same vocabulary**: a click on a row is the keys'
  OK verbatim (`zap:move:<delta>` only when the row is not already under the cursor, then
  `zap:activate`), and one wheel notch is `zap:move:±kZapWheelRows` — a cursor move, never a channel
  change. That is a rule about *meaning*, not about focus: rows are still not focus targets, and a
  press the rows do not claim — the panel's header/margin, or the video outside it — **closes the
  list** (`zap:close`), the way an outside click closes any popup. The wheel must **claim** the
  pointer signal (`PointerSignalResolver.register`), not merely observe it: a Flutter
  `Listener.onPointerSignal` is a `void` callback, so the enclosing `Scrollable` registers its own
  handler and would scroll on the same notch, and the cursor move and the page scroll then fight —
  the "list jumps on every wheel notch" report. On the Windows native surface the outside press costs
  `WS_EX_TRANSPARENT`, which the **banner keeps** and the open list drops, and `QuickListShown()` is
  checked on the **video** surface too, because a press outside the panel's region lands there; the
  wheel likewise has to be handled on the video surface, because Win32 sends `WM_MOUSEWHEEL` to the
  focus window rather than to the one under the cursor. **Every surface renders it** (Flutter overlay, Android Compose, Windows
  GDI, Linux Lua) and every renderer **prints, never formats or derives**; the highlight is drawn at
  `selectedIndex - windowStart`, never from a row's own `selected` flag, so scroll and highlight are
  one computation. **While the list is open, its surface claims the arrows and Back regardless of
  chrome visibility** (the one exception to "arrows zap only while chrome is hidden" — a list on
  screen gives them an unambiguous job) and opening it stands the chrome down, since a control row
  left up behind it strands the D-pad. Desktops have no GUIDE key: Windows uses `G`, Linux `g`
  (registered per stream like every zap-only mpv key). Android's quick-list Back is a rung on
  `nextPlayerBackAction` (a gesture Back has a list to close) while the digit rung deliberately is not.

## Cloud sync + profiles (essentials)

Optional Supabase-backed web panel for managing sources; device pairs by code, pulls the profile's
sources/metadata/favorites/watch progress, and can push back. The server is **chosen per device**
(`cloud_runtime.dart`, keychain; build-time `SUPABASE_URL`/`SUPABASE_ANON_KEY` are only the
default seed) — with none configured the app does not initialize Supabase and the screen offers
the connect form. **Read docs/cloud-sync.md before touching sync, pairing, profiles, or
`supabase/`.** Non-negotiables:

- **Settings follow the physical device.** App preferences (`app_*` in
  `AppSettingsStore` plus the profile-picker choice) are backed up in `device_settings`, keyed by
  `DeviceIdentity`'s hashed Android `ANDROID_ID` / Windows file id, so a reinstall pulls them after
  pairing. `SettingsAutoSync` pushes debounced, on pause and on manual Push; a keychain without the
  sync marker is a fresh install and takes the cloud copy. The raw hardware id never leaves the
  phone. See docs/cloud-sync.md "Per-device settings backup".
- **The schema is versioned, and the app checks it.** `app_schema.version` is raised by every
  migration and read through the public `get_schema_version()` RPC; `CloudSchema` compares it with
  the build constant, `db-migrate.yml` applies migrations with the `SUPABASE_DB_URL` secret, and the
  Cloud sync screen names the mismatch. A release tag alone does not apply migrations.
- The **anon key ships in clients by design**; access control is *only* RLS + `SECURITY DEFINER`
  RPCs (`supabase/migrations/`, deny-by-default — read the first migration's header before
  changing it). The `service_role` key must never appear in any client or this repo.
- **Favorites are one of two collections that sync automatically** (`cloud_auto_sync.dart`, started
  from `HomeShell`; everything else stays manual Pull/Push). That works only because they push a
  **delta**, not a set: `push_favorites_delta` merges adds/removes per row under the profile's row
  lock, so same-row conflicts resolve by arrival order and **no `updated_at` revision guard is
  needed**. The delta comes from `favorites_outbox` (schema v14), written only by `setFavorite`
  (user intent) and never by the pull, which rebases the outbox onto the pulled state. Both local
  tables are keyed by the **profile** as well as the source (schema v18): two profiles can hold a
  source with the same id, and without that half a star pressed in one profile appeared in the
  other — the cloud already scoped favorites by profile, and `pullFavorites`/`pushFavorites(Delta)`
  pass theirs explicitly so a pull for a profile that isn't bound yet still mirrors the right one.
- **VOD/series watch state is the other one** (`push_watch_delta` / `pullWatchState`; a second
  `CloudAutoSync` on `watch_outbox`, schema v16). Progress is a keyed table, not an array, and its
  delta carries `position_ms`/`duration_ms`/`watched` per title — **`watched: false` with position
  0 is a deliberate "cleared" that deletes the row**, because an absence cannot express a removal.
  The push rhythm is a **ticket**, not a debounce: 30 s out on the first change, **+1 s per further
  change** (`CloudAutoSync.ticketExtend`), flushed immediately when the player stops
  (`AppDatabase.requestWatchSync`); a plain debounce would never fire under a position write every
  30 s. Pull pages the table (PostgREST `max_rows` truncation would otherwise look like deletions)
  and its merge rule is the pure `planWatchPull` in `lib/data/watch_state.dart`. Each row also
  carries a **display snapshot** (`title`/`year`/`poster`/`backdrop`, resolved from `media_items` at
  push time) because the cloud has no catalogue; the push omits unknown values and the server
  preserves them field-wise, so an older build can never blank another device's snapshot. The
  panel's **History** tab reads it with landscape (16:9) thumbnails, preferring the backdrop.
  **`ignored_media` (schema v19) is deliberately not part of this sync**: "this failed to open on
  this device" is not "watched", and pushing it would hide the title on every device. It stays
  local, is read only for ordering (card bar, unwatched filter, the skip walk), and a successful
  playback deletes it.
- **No tombstones in `profiles.favorites`, deliberately — don't add keys to that element shape.**
  A removal drops the element outright. Tombstones only pay off in a "changes since T" sync; this
  pull **mirrors** the profile, so an absent favorite is already a deletion on every device. More
  importantly the shipped `pullFavorites` reads only `source_id`/`kind`/`item_id`, so any new key
  is invisible to it — a `deleted_at` entry looked like an ordinary favorite, meaning an old store
  build would pull a deleted favorite back and push the resurrection to everyone. That is why the
  legacy whole-set `push_favorites` stays forever and why the migration is safe to deploy ahead of
  a store release: nothing changes what an old client reads or writes.
- Devices are anonymous users with **no direct table writes**; the only device→cloud write path
  is the owner-scoped `push_*` RPCs. Push is row-level last-write-wins **refined by field-preserve**:
  broad fields merge through `merge_preserving_nonempty(stored, incoming)` so a device push can
  never blank a stored non-empty value — **only a direct panel edit can clear one**.
- **Ownership is a schema invariant, not just an RPC predicate.** `profiles`/`sources` carry a
  redundant `unique (id, owner)` and every owner-bearing child is pinned by a composite FK
  `(parent_id, owner) → parent(id, owner)` (`..._tenant_isolation.sql`), so a row whose owner
  disagrees with its parent's is unrepresentable. This exists because an owner-guarded
  `ON CONFLICT` **skips silently instead of rejecting**, which let a crafted `push_sources` payload
  plant a credential on another account's source. Keep new child tables inside that pattern.
- **Never add `alter table … force row level security`.** The five RPC-only secret tables have
  zero policies by design and the `SECURITY DEFINER` RPCs run as `postgres`, which owns the tables
  — `FORCE` would make every one of those RPCs silently read and write nothing. Defence in depth is
  the table-level `REVOKE` (which also strips TRUNCATE — RLS does not filter TRUNCATE). Rationale
  in docs/cloud-sync.md.
- **Secrets are isolated + optionally E2EE (Phase 2/3 — implemented; docs/cloud-sync.md).** The
  cloud `sources.fields`/`metadata_configs.config` rows carry only **broad** keys (a server strip
  trigger enforces it); secret keys (`secret_keys.dart`: mac/username/password/playlistUrl/epgUrl/
  epgUrls/userAgent; tmdb/tvdb/tvdbPin/mdblist keys) travel through dedicated RPCs (`get_secrets`, a
  per-source `secret` element on `push_sources`, `p_secret` on the 3-arg `push_metadata`) as
  `{format:0|1,payload}`. **Absent secret = server preserves** (never blanks). When a profile opts
  into E2EE the secret is `format` 1 — AES-256-GCM under a per-profile content key the device
  unwraps with its own P-256 key pair (`cloud_crypto.dart`; **secret format is server-enforced**).
  `CloudCryptoStatus` = off/ready/**locked**; a locked device (no CK — devices never prompt for the
  passphrase) disables Push and badges credential-less sources as needs-attention (fail closed,
  never activate empty credentials). Pull applies a **defensive local overlay** so a locked/partial
  profile never blanks a locally-held secret. **The server is not trusted on E2EE state:** both
  clients keep a sticky per-profile mark (device `cloud_e2ee_marks`, panel `iptvs_e2ee_seen`), and a
  server reporting E2EE *off* — or an *older* `ck_version` — after a client has seen it on is treated
  as a **downgrade** and fails closed to `locked`, never to plaintext. Only an explicit local
  acknowledgement clears the mark, because a legitimate panel-side disable is indistinguishable from
  the attack. Write paths throw rather than emit `format 0`; the read path still degrades to empty.
  Crypto is protected vs DB-at-rest / operator / broad
  RLS bugs, **not** vs an unlocked/XSS'd panel or a paired device holding the CK; `rotate_content_key`
  is the revocation remedy (against a compromised *device* — not against a compromised backend). `package:cryptography` 2.9.0 has no VM/native ECDH, so P-256 is pure-Dart
  in `cloud_crypto.dart` (RFC-5903-validated); vectors in `test/fixtures/crypto_vectors.json`.
- **The pairing screen's QR is a shortcut over the existing code flow, not a new path.** It encodes
  `<panelUrl>/?code=…` (`pairingPanelLink`); the panel accepts it only in `gen_pairing_code()`'s
  exact shape (`pairingCodeFromUrl`), **stashes it in `localStorage` under the code's own 10-minute
  TTL** (`emailRedirectTo` carries no query and the magic link often opens a new tab, so nothing
  else survives sign-in — and widening the redirect would risk the exact allow-list), and **clears
  it only on a successful `claim_pairing`**: both `onAuthStateChange` and `getSession()` render on
  load, so a consume-on-render blanks the form the other pass just filled. The QR sits
  beside the printed code and link, never instead of them, and every failure (bad `PANEL_URL`,
  blank code, over-long payload) drops the QR rather than the screen. Rendering is
  `PairingQrView` (`lib/widgets/pairing_qr.dart`), swept over sizes/text scales in
  `test/pairing_qr_test.dart`: it sizes the symbol against the window (a fixed `size` narrower than
  its slot is clamped on **width only** and draws an unscannable rectangle) and bounds the link at
  `maxLinkLength`, because **`QrValidator.validate` reports `valid` for a payload that then throws
  in the painter** — `_calculateTypeNumberFromData` walks versions 1..39 and returns the largest
  when nothing fits rather than failing.
- **The panel re-renders on a change of signed-in *identity*, never on an auth event.**
  supabase-js re-emits `SIGNED_IN` on every hidden→visible transition and `TOKEN_REFRESHED` on its
  refresh ticker; `render()` rebuilds the tab body, and the panel's sub-views (source editor,
  metadata form, a half-typed Pair form) live only there — so the old handler threw the user's open
  form away, and re-locked the CK, every time they switched browser tabs. `sessionIdentityChanged`
  (`panel/src/validate.js`) gates it on the user id; `secrets.lock()` likewise notifies only when
  something was really unlocked. Read [docs/cloud-sync.md](docs/cloud-sync.md) before adding a
  `render()` to any listener.
- **A device is named at pairing time, and RPC overloads here are arity-distinct with no
  `DEFAULT`.** The device sends a platform-derived suggestion (`request_pairing(p_label)` →
  `pairings.suggested_label`); the panel's Pair form sends an optional name
  (`claim_pairing(p_code, p_label)`). Precedence is **panel > existing `devices.label` (same owner
  only) > suggestion > `''`** — the scalar form of the never-blank rule, so a blank panel field
  can't clobber a hand-chosen name, and a cross-account re-pair never inherits the old owner's
  name. `suggested_label` is attacker-controlled (anonymous device → another account's device
  list): bounded 256 (**must stay ≤ `devices_validate`'s limit**, or a device can deny its owner's
  claim), control-chars rejected, frozen on UPDATE, `esc()`-rendered. **Never add a `DEFAULT`
  beside a narrower overload** — PostgREST matches on the parameter-name set and answers
  `PGRST203`, breaking 100% of pairings; the narrow forms stay forever as delegates because app
  installs are arbitrarily old and a panel tab outlives a deploy. Device-side naming is
  deliberately zero-typing (read-only hint, no focus target) — the primary device is a TV remote.
- Every profile (local and cloud) owns a `ProfileSnapshot`; switching snapshots the outgoing
  state and restores the incoming one, keeping cloud-managed source ids scoped per profile so
  pulls never leak sources across profiles (`local_profile_store.dart`).
- **A profile can carry an optional 4-digit PIN, and it is a gate on a shared television — not a
  security control.** Ten thousand values means whoever holds the verifier recovers the PIN
  whatever the KDF cost, so `profiles.pin` is a **broad** column (encrypting it would buy nothing
  and would make the gate unenforceable on an E2EE-**locked** device, which is the one that most
  needs it), and `kProfilePinIterations` is sized for a set-top box verifying on the UI path, not
  for an attacker. What makes guessing impractical is the dialog's cooldown (5 misses → 30 s).
  The format `pbkdf2-sha256$<iters>$<salt>$<hash>` is a **three-implementation contract** —
  `profile_pin.dart` derives *and checks*, `panel/src/pin.js` only ever *sets* (a browser cannot
  be asked to prove a PIN), Postgres validates the shape only — and both client tests assert the
  same vectors, because nothing would reveal a mismatch later. An unparseable verifier **fails
  closed** (a future format must not read as "no PIN" on an older build), and the server's shape
  check is deliberately *narrower* than the app's parser — storing a verifier the device cannot
  read is the unopenable profile that check exists to prevent. Devices write it through
  `set_profile_pin`, never directly; a PIN change advances `profiles.updated_at` (deliberately
  *not* favorites-exempt). The wrong-PIN cooldown is **per profile, not per dialog** — in the
  dialog's state it reset on every Cancel, which made it decoration. Device-side: a locked *active* profile overrides the startup mode and
  withdraws Skip, the active profile isn't re-asked outside that boot, cloud verifiers are
  mirrored **with their names** in `LocalProfileStore.cloudPins` so an offline boot can still draw
  and unlock one, and manage-mode **delete is deliberately not behind the PIN** — it reveals
  nothing and is the only way out of a forgotten PIN on a local profile. Read
  [docs/cloud-sync.md](docs/cloud-sync.md) "Profile PINs" before touching any of it.
- The app boots into `ProfilePickScreen`, which self-decides via
  `shouldShowPickerAtStartup(mode, profileCount, activeProfileLocked:, hasActiveProfile:)` —
  single-profile installs boot straight to `HomeShell` unless the active profile is PIN-locked, or
  the device is **ownerless**: the state deleting the active profile leaves behind (empty
  baseline, nothing marked active — deliberately, so no snapshot is overwritten with state that
  isn't its own). The picker is the only thing that restores a snapshot, so short-circuiting past
  it there boots into an empty library that a relaunch cannot repair — `auto` with one profile
  left never opens the picker again. Ownerless is a **persisted mark**
  (`LocalProfileStore.ownerless`), never inferred from "is an entry drawn as active": an offline
  device can't draw its active cloud profile *and still holds its sources*, while a stale cloud
  `active_profile_id` (never cleared by switching to a local profile) would otherwise claim the
  empty baseline through both the boot short-circuit and `_selectProfile`'s identity shortcut.
  While it is set, `_check` marks no entry active at all. Delete-of-active also **adopts the sole
  survivor** when it is local and unlocked (`_adoptSoleSurvivor`); a locked or cloud survivor is
  left for the picker.
- Cloud writes are bounded by BEFORE-triggers on the tables (binding panel *direct* writes too)
  plus pre-mutation count/size guards in the push RPCs, and pushes are rate-limited DB-side —
  limits are sized ≥10x over a 250k-channel portal, and rejections are `iptvs: `-prefixed
  `check_violation` errors that never echo payload values. Every `SECURITY DEFINER` function pins
  `search_path = ''`. Last-write-wins timestamp authority is server `now()` — clients send no
  timestamps. `profiles.updated_at` is the whole-snapshot revision: source and metadata child
  mutations advance it through `touch_profile_snapshot_revision`, so destructive device pushes
  can detect intervening panel changes. **A favorites-only update is exempt** — `profiles_touch`
  preserves the revision when nothing but `favorites` moved, because favorites are device-owned
  (the panel never touches them) and automatic pushing would otherwise fire the "panel changed"
  overwrite warning constantly, training users to click through it. The child-revision path sets
  a transaction-local `iptvs.force_profile_revision` flag so its `updated_at`-only write is *not*
  exempt; both directions are pinned by `supabase/tests/15_profiles_favorites_revision.test.sql`,
  and the "still advances" cases matter most — a revision that silently stops moving disarms the
  guard. Client error surfaces (`friendlyCloudError`, panel `friendlyError`) must never
  render Postgres `details`/`hint` (CHECK-style "Failing row contains" leaks credentials).

## Category order

**`readCategories`/`readMediaCategories` order by `rowid`, which is the provider's own order —
never by `title`.** A fresh load shows `Source.categories()` (the provider's arrangement, the one
the user recognises) while the cached read used to re-sort alphabetically, so the pane silently
reshuffled between a forced refresh and the next app start — and once Favorites derived their
order from it (`favorites_order.dart`), the favorites list reshuffled too.

The **invariant that makes an implicit rowid sound is that these tables are never patched in
place**: `replaceLibrary`/`replaceMediaLibrary` delete the source's rows and re-insert the whole
list, in list order, in one transaction, so SQLite hands out ascending rowids along it. A stored
`position` column would be a second copy of a number the table already has, bought with a
migration. **If a path is ever added that updates a category row in place, add the column
instead.** (`replaceMediaLibrary`'s paged `parentId != null` branch re-inserts categories without
deleting first, so `ConflictAlgorithm.replace` moves them all to fresh rowids — harmless, because
it rewrites the whole list in order.) Two non-hazards, recorded so they aren't re-litigated:
`VACUUM` renumbers rowids but rewrites rows *in rowid order*, so relative order survives (and
nothing here vacuums); a duplicate category id inside one payload collapses to the *later*
position, the same row the alphabetical read would have shown. Pinned by `persistence_test.dart`.

## Database migrations

`AppDatabase` is at `schemaVersion = 20` (v20: staged guide replacement — `programmes.generation`
plus the `epg_active(source_id, generation)` table, defaulting to generation 0 so migrated caches
stay visible, with `idx_prog_now` rebuilt as `(source_id, generation, start, stop, channel_id)` so
the active guide still streams through the covering index; see the EPG contract above; v19: `ignored_media`, the titles a user marked **ignore** on
the player's error panel — local-only and deliberately **not** cloud-synced (a failed open is usually
this device's route, so pushing it would mark the title watched everywhere), treated like a finished
title for ordering: full card bar, skipped by the unwatched filter, stepped over by auto-advance and
Next; a successful playback clears it; v18: **favorites are per profile** — `profile_id` joins the
primary key of `favorites` and `favorites_outbox`, so two profiles holding a source with the same id
no longer share one set of stars; SQLite cannot alter a primary key, so both tables are rebuilt
(the owning index is dropped first — index names are global, and the rename would otherwise keep
`idx_favorites_source_kind` attached to the renamed table, making the `IF NOT EXISTS` create a no-op),
existing rows keep `profile_id = ''` and the first profile to bind adopts them
(`AppDatabase.bindFavoritesProfile`, re-bound from `_loadActive` with
`LastChannelStore.localProfileKey()`), and the cloud pull/push name their profile explicitly;
v17: `media_items.sort_date`, the release-date sort key
(`releaseSortKey` as `yyyyMMdd`, `NULL` until computed, `0` for a row with no usable date) that lets
the **paged** catalogue read order in SQL — the VOD tab no longer reads a 29k-item catalogue in one
query, which encoded 162 MB into a single platform-channel message and killed the process with
`OutOfMemoryError`; written by `_mediaItemRow`/`updateMediaDisplayFields`, backfilled for existing
rows in bounded batches by `AppDatabase.backfillMediaSortDates` (run from `main`, unawaited and
resumable, so it can never hold the first frame or be lost to a kill); v16: `watch_outbox`, the pending local
resume-point/watched-mark changes a cloud *delta* push sends — one row per title, replaced on
every position write, `watched` / `position_ms` / neither being the three mutually exclusive
states, and "neither" meaning a clear the server must hear about; written by the playback writers
(`savePlaybackPosition`, `markWatched`, `clearPlaybackPosition`, `clearWatched`) and never by the
pull, which applies through `applyWatchStates`; the branch **seeds** it from
`playback_positions` + `watched_media` with `OR IGNORE` so an upgrade does not hand the first pull
a profile that has never heard of the user's history, and so a re-run does not resurrect a pending
clear; v15: `watched_media`, the `(source_id, kind,
item_id)`-keyed "played to the end" marks behind a finished card's full progress bar —
separate from `playback_positions` by design, whose rows are unfinished by construction
(`savePlaybackPosition` clears a row at `kFinishedFraction`), while "watched once" is a
terminal fact that survives until a new in-progress session clears it; v14: `favorites_outbox`,
the pending local favorite
changes a cloud *delta* push sends — a favorite in the cloud but not locally is either "deleted
here" or "added there and not pulled yet", and `favorites` alone can't tell those apart; written
only by `setFavorite` (user intent), never by the pull, which mirrors through
`clearFavorites`/`setFavorites`; v9: `favorites` table, deliberately separate from
`channels`/`media_items` so a refresh never drops favorites; v10: `channels.archive_days` →
`Channel.hasArchive` / catch-up; v11: VOD playback positions / Continue Watching; v12:
`idx_prog_source_start(source_id, start)` on `programmes` for the source+time now/next lookup —
channel-scoped guide/catch-up queries keep using `idx_prog_lookup`; v13:
`idx_prog_now(source_id, start, stop, channel_id)`, the *covering* index for the now/next "now"
query — `stop` is in the index so the `stop > ?` term is decided without a table lookup per
candidate row). The two `nowNext` halves are index-pinned by design: "now" is served by
`idx_prog_now`, and "next" carries an explicit **`INDEXED BY idx_prog_lookup`** because the
planner otherwise picks `idx_prog_source_start` and sorts every future programme through a temp
B-tree (measured 952 ms vs 98 ms on a 960k-programme guide; `ANALYZE`, which production never
runs, picks the pinned index on its own). That pin is a hard dependency — dropping or renaming
`idx_prog_lookup` makes the query fail outright — so the v13 branch re-asserts it, and
`explainNowQueryPlan`/`explainNextQueryPlan` pin both plans in `persistence_test.dart`. When
changing the schema: bump `schemaVersion`, add an
`onUpgrade` branch, make new tables/columns idempotent (`CREATE TABLE IF NOT EXISTS`, the
`_isDuplicateColumn` guard) — **and keep every branch re-entrant**: there is no `onDowngrade`
handler, so an older build opened against a newer file silently re-stamps the version down
without undoing anything, and upgrading again re-runs the branches over a schema that already
has their changes. **Design trap:** upgrading from before v3 calls `_createMediaTables`,
which builds the *current* media schema, so later `oldV >= 3` ALTER branches are intentionally
skipped for those users — therefore **any table `_createMediaTables` doesn't create must also
have an `oldV < N` repair branch**, or fresh installs miss it (the v7 `external_metadata` bug:
created only in an `oldV >= 3 && oldV < 7` branch, fresh installs crashed on every metadata
query; v8 fixed it both ways). `AppDatabase.openAt(path)` is the `@visibleForTesting` seam used
by `test/persistence_test.dart`. **Opening must pass `rollbackActiveTransactionOnOpen: true`**
(not sqflite's release default `false`): Android keeps its native sqflite connections in a
process-wide static map, so when a cached process gets a new `MainActivity`/`FlutterEngine` after
the previous isolate was destroyed, `openDatabase` hands back the *same* connection. If the old
isolate died mid-transaction (a paged read, watch-outbox write, or background backfill), the
connection is still inside `BEGIN`; without the rollback, every statement of the new isolate is
queued forever behind it, `main()` never reaches `runApp`, and the TV sits on a black, ANR-prone
window until the process is killed. Pinned by `persistence_test.dart` ("opens with a stale
transaction rollback enabled"). Connection tuning lives in `onConfigure` (WAL, `synchronous =
NORMAL`, an 8 MB `cache_size`, `journal_size_limit = 64 MiB`); `sqflite` runs it outside the
migration transaction, which is
what makes `journal_mode` legal there. `temp_store` is deliberately left at the default —
`readChannels` sorts by `number, name` unindexed, so `MEMORY` would move an unbounded sorter
into RAM on a 250k-channel source. **The guide cache is the biggest thing in the file, so it is
bounded on purpose:** `programmes` keeps `AppDatabase.kEpgKeepPast` (36 h) back and
`kEpgKeepFuture` (7 d) ahead, applied by `pruneExpiredProgrammes()` from `main()` (unawaited, one
indexed delete per bound per source via `idx_prog_source_start`; filtering on `stop` instead would
scan the whole guide). A 15-day provider guide was 538 MiB of a 792 MiB phone database — 69% — and
half of that was the same provider stored under two duplicate sources. The write path deliberately
does **not** prune: a replace already bounds a source to the provider's own window, and pruning
inside that transaction made historical-date fixtures (and any replayed old guide) disappear.
**Deleting a source's config does not delete its cache** — that gap left 554 MiB of an unreachable
guide in the field — so `SourcesScreen._delete` calls `purgeSourceData` and `main()` runs
`pruneOrphanedSources(configuredIds)` (empty list ignored, so a failed keychain read cannot wipe the
cache) to cover cloud removals too. Both deletes go through `_deleteInChunks` (5000 rows, a 5 ms
yield between batches) and the whole housekeeping pass is scheduled **3 s after the first frame**:
the first cut deleted 343k guide rows in one transaction and blocked the only database connection
for ~50 s (`sqflite`'s "database has been locked for 0:00:10" × 5). It ends with `checkpointWal()`.
**The WAL is capped too:** a starved checkpoint left 278 MB of `iptv.db-wal` in the field, which
every open then scans for recovery. `checkpointWal()` runs `PRAGMA wal_checkpoint(TRUNCATE)` after a
guide write and on `AppLifecycleState.paused` (where no reader can block it); a non-zero `busy`
is logged and retried, not thrown. Shrinking an already-bloated file still needs a one-off
`VACUUM` — the retention only stops it growing. **Supported upgrades are the publicly shipped schemas only**
(8–12 → current; tag ranges in docs/validation-baseline.md), pinned by
`test/released_schema_fixtures_test.dart` — per released version: fixture → migrate →
pragma-based schema parity with a fresh install → seeded-data checks → stable second open. Keep
that suite green (and extend the fixtures) whenever the schema changes; pre-v8 branches are
best-effort dev-era repair paths outside the claim.

**A repair migration must never be able to stop the app from starting.** The one migration that
runs *before* `runApp` is `migrateAllSourceIdentities`, and the Windows window is shown on the
**first Dart frame** — so a throw there yields a live process with no window, no frame, and nothing
on screen to explain it. That is a real report, not a hypothetical: one install held the same
provider under three `sources` rows (two stable ids and a credential-derived legacy key), so
`migrateSourceNamespace`'s `UPDATE ... SET source_id` hit
`UNIQUE constraint failed: categories.source_id, categories.id` and the app "did not start". Two
invariants now hold, both pinned by the `stable identity migration` group in
`test/persistence_test.dart`: **the stable namespace wins a collision** (a legacy row whose key
already exists under the destination is deleted, every non-colliding legacy row still moves, and the
PK columns are read from `PRAGMA table_info` rather than hardcoded because they differ per table),
and **failure is non-fatal** (`migrateAllSourceIdentities` logs redacted and skips the source,
`main()` guards the call as a last resort). Don't move that call after `runApp`, don't let it throw
out of `main()`, and don't add a moved table to the list without checking the delta push and the
read paths that key on `source_id`. See docs/sources.md.

## Player (essentials)

`player_screen.dart` plays a resolved `StreamInfo` via `media_kit`, with native-HDR paths on
Android (`HdrPlayerActivity`: **ExoPlayer default**, **mpv fallback** only when ExoPlayer can't
decode — chiefly DV P5 on non-DV hardware, needing the vendored libdovi AAR), Windows (native
HWND surface, mpv d3d11 — for HDR; a same-channel **SDR** preview→fullscreen stays on the embedded
texture for a seamless handoff via `preferWindowsEmbedded`, escalating embedded→native once on
PQ/HLG detection, the same SDR-embedded/HDR-native split Linux uses). **VOD, catch-up and
preview-less live open on the native HWND surface** — they deliberately do *not* pass
`preferWindowsEmbedded`, so the constructor default (false) leaves them native. That is the 0.1.63
behaviour and the one that plays correctly: forcing them onto the embedded texture (a local
experiment) showed VOD as a black picture with working audio, and was reverted. Only the SDR adopted
preview→fullscreen handoff passes `preferWindowsEmbedded`
(`decision.adoptsEmbeddedPreview && Platform.isWindows && !streamLikelyHdr`); an HDR one escalates to
the real D3D11 surface. **Both Windows surfaces run `hwdec=auto-copy`, not `auto-safe`**, on their
respective paths (`lib/player/hwdec_policy.dart` for the embedded controller, `player_screen.dart`'s
`_configureNativePlayer` for the native one): `auto-safe` negotiates d3d11va zero-copy, which loses
the bottom chroma rows and draws the green stripe. See docs/player.md "The embedded Windows surface
asks for `hwdec=auto-copy`" and the native paragraph after it., and iOS (**implemented,
on-device validation pending** — a presented `UIViewController` owning an `AVPlayerLayer`, the
`HdrPlayerActivity` analogue: **AVPlayer default** for real HDR/PiP/AirPlay, **libmpv via
`media_kit` fallback**, always SDR on iOS, for containers AVFoundation refuses; see docs/ios.md
and docs/player.md "iOS"). Linux: embedded
`media_kit_video`/libmpv (with the shared Flutter
overlay) is the default fullscreen path, and a host-discovered (not bundled), version-gated
(>= 0.40, 0.41 recommended) native mpv window with an IPTVS-specific GPU/OSD Lua overlay is used
**only for an HDR stream on Wayland** (X11 has no HDR output path, and SDR gains nothing from the
non-adoptable native process) — same-channel-preview HDR is decided ahead in `_openLivePlayer`,
otherwise `PlayerScreen` escalates embedded→native once on PQ/HLG detection. Other platforms:
embedded `media_kit_video`, HDR tone-mapped to SDR.
**Read docs/player.md before touching playback, preview, or overlay code.** Non-negotiables:

- **Windows handoff: set `wid` before `vo`** in `_configureNativePlayer`, or mpv flashes a stray
  top-level window.
- **Windows system tray icon** (docs/player.md "System tray icon"): the runner puts the app icon in
  the notification area and intercepts `WM_CLOSE` so closing the window hides it to the tray instead
  of quitting. Restore = left-click; quit = tray **Exit** or the in-app double-Back exit, both of
  which set `force_quit_` so the close cannot be re-intercepted. The in-app exit must use the
  runner's `exitApp` method, not `SystemNavigator.pop()` — the Windows engine handles
  `System.exitApplication`, so a bare `pop()` is a no-op there. `close_to_tray_` (default true) is the
  X-button policy, settable via `setCloseToTray`; `OnDestroy` removes the icon through the retained
  `tray_owner_hwnd_` because the base class has already nulled its own handle by then. Hiding sends a
  native `trayHidden` event on `iptvs/tray` (the Windows `hidden` lifecycle does **not** fire for a
  `SW_HIDE`), and Dart pauses the preview/player on it via `silenceRequest`; restoring sends
  `trayShown` and resumes via `resumeRequest`. **For live, hide must STOP, not pause**: a paused live
  keeps its stale buffer and resumes seconds behind the edge (a visible break at the segment
  boundary), and its recovery paths reopen the source. `PlayerScreen` keeps `_silenced`: on hide it
  stops the live player (VOD still pauses), the error/EOF/watchdog reconnects stand down while set, and
  the restore leg calls `_goToLive()` — re-resolve and reopen at the live edge — not `play()`; the
  preview's EOF restart is already suppressed while the app paused it. **Hide/restore preserves the
  monitor**: `HideToTray` captures the frame and `IsZoomed` before `SW_HIDE` (a display sleep/wake can
  move a hidden HWND to the primary), `RestoreFromTray` re-applies it with the same
  `MonitorFromRect` guard, and `CurrentWindowPlacement` reports the captured frame while hidden so a
  tray quit still records the right monitor. The runner also
  mirrors the window's **actual**
  `WM_SHOWWINDOW` transition (guarded by `!IsIconic`) as those same events, because the explicit
  sends are the tray's call sites only — a restore by any other route left the silence in force, with
  playback paused and the auto-switch countdown frozen on `silenced` and no event to release it. The
  **boss key** is F12 (a `HardwareKeyboard` handler
  on the app root, plus a runner-side `WM_KEYDOWN`/`VK_F12` for the native HDR surface) and just calls
  `hideToTray`. A global Settings screen (avatar menu → Settings) hosts the close-to-tray, random
  zapping and always-on-top-in-fullscreen preferences in `AppSettingsStore`.
- **Windows remembers the window's position and size** (`lib/player/window_placement.dart`), on by
  default. Dart owns the record (keychain, `AppSettingsStore`) and the runner owns the HWND, so the whole
  native surface is `getWindowPlacement`/`setWindowPlacement` on `iptvs/native_hdr_player` — the
  **frame** rect in physical pixels (`GetWindowRect`, never `GetClientRect`: client coordinates shave
  the border off on every run), plus `IsZoomed`. Three rules are load-bearing. **Recording is by
  *moment*, never `WM_MOVE`** (a keychain write per drag frame): the tray hide (`silenceRequest`, where
  `GetWindowRect` still answers) and `paused`/`detached`/`hidden`. **A monitor can be gone**, so the
  runner requires the rect to still land on one via `MonitorFromRect` + **`MONITOR_DEFAULTTONULL`**
  (`NEAREST` would accept a detached monitor, and a window restored onto one is the failure that needs no
  bug report — the app looks like it did not start); a refusal is `false`, not an exception, and the
  runner's own startup placement stands. **A malformed record is discarded whole, never half-applied**,
  and `maximized` must be a real `bool` — it picks `SW_MAXIMIZE` vs an explicit rect, so coercing a
  corrupted value to `false` would open a maximized window as a resizable one at the maximized rect.
  **A maximized placement moves first**: `SW_MAXIMIZE` targets the window's current monitor, so the
  runner applies the saved rect before maximizing, and the first-frame `Show()` uses `SW_SHOW` (not
  `SW_SHOWNORMAL`, which would restore and move the window back). Turning the setting off deletes the
  record; a surviving record is still not applied. Pinned by
  `test/window_placement_test.dart`; detail: docs/player.md "System tray icon".
- **Windows: the runner sizes mpv's VO window itself** (`ResyncNativeVideoRenderer`) — never rely on
  mpv's `--wid` parent hook. mpv reaches `ResizeBuffers` only via a real `WM_SIZE` on its child HWND
  (`VO_EVENT_RESIZE`), and its `EqualRect` early-out never revisits a size it missed: a dropped edge
  left a `1920x1080` surface with mpv's child at the pre-fullscreen `1264x681`, painting the top-left
  with black around it, permanently. The post-transition passes additionally **force** a `WM_SIZE`
  (1px step) even when sizes agree, covering the sibling failure where `resize()` abandoned a
  swapchain resize mid-frame — same symptom, and undetectable from Dart (`osd-dimensions` reads
  `vo->dwidth/dheight`, already correct there). A repaint-level "VO refresh" fixes neither.
- **Android preview and fullscreen share one engine** (`SharedEngine` adoption) — only one
  provider connection ever exists (single-connection accounts); the Activity never releases an
  adopted engine and **hands it back in `finish()`, not `onDestroy`** (Dart's return leg runs as
  soon as the result arrives, and `onDestroy` can lag seconds on a TV box — a zapped return's
  stop/open used to land on a still-adopted engine and leave the preview black), and the preview is never paused around the *adopted* handoff. But **any
  *non*-adopted fullscreen (last-channel zap, EPG-grid play) must silence the running preview** in
  `_openLivePlayer` — even one previewing a *different* channel — or its audio doubles up behind the
  new pipeline: a same-channel preview is *paused* (resumed on return, `pausedPreview`), a
  different-channel one is *stopped* (`stoppedPreview`, releases the 2nd connection; not restarted).
  **iOS's AVPlayer↔mpv engine switch is a cross-engine case of the same rule: stop + re-resolve,
  never pause** — a paused media_kit engine still holds its provider connection, and accounts are
  single-connection, so pausing across a Dart↔Swift handoff would double-connect exactly like an
  unpaused different-channel preview would.
- **The preview→fullscreen handoff's *return* leg has its own liveness watch, in the engine.**
  `ExoPlayerEngine.attachPreviewSurface` arms `previewFrameWatch`: no frame within
  `PREVIEW_NO_FRAME_REBUILD_MS` (3 s, sized like the forward leg's `HANDOFF_NO_FRAME_STALL_MS`
  and for the same IDR-wait reason) triggers **one** `rebuildVideoDecoder`, then a log-only
  verify pass. It lives in the engine rather than in `HdrPlayerActivity` because the Activity —
  which owns the forward leg's `FrameLivenessWatch` and its ticker — is finishing by the time the
  return leg runs, so the return leg had no watchdog and no recovery at all. Coming back is the
  same output-surface transition as the claim, on the same hardware that re-instantiates a codec
  for one, and a `setOutputSurface` that produced no frames left the preview black
  **permanently**, with nothing in the log but silence where a `first frame sinceReattachMs=`
  should be. Found on a stream that changed codec mid-session (HEVC→H.264 across a `kind=ended`
  reconnect), so the codec handed back to the preview was one created against the *Activity's*
  SurfaceView — nothing channel-specific, and any reconnect during a long fullscreen session
  reaches it.
- On a TV remote the preview is **deliberate and locked**: only OK (or a pointer tap on the row)
  starts/switches it; D-pad focus movement never does. The one exception is the **start-up resume**
  (`lib/data/last_channel_store.dart`), which is a deliberate OK the user already gave on a previous
  run. The preview engine is stopped when the app backgrounds or exits. A second OK **while that
  same channel's preview is still resolving waits
  for the in-flight resolve and then goes fullscreen** (`decideChannelPlayAction` 
  `LivePreviewController.pendingStart`) - it must never fall through to "start a preview", which
  superseded the in-flight `create_link` with a second one and reloaded the running shared engine:
  the visible stream reload behind the Android TV "it reconnects when I go fullscreen" reports.
- **The preview's embedded `VideoController` is forced before its first `open`.** Its constructor
  sets mpv's `vo`/`hwdec`; the panel only builds `PreviewVideo` after `stream` is set, i.e. after
  the open. A cold first preview otherwise opened with no video output and stayed blank until a
  channel switch created the controller - the Windows "first click shows nothing, second channel
  fixes it" report. `LivePreviewController._start` now calls `_ensureEmbeddedController()` first,
  matching `PlayerScreen`'s ordering.
- **The start-up resume selects the last live channel once per screen, and starts its preview only
  on the wide layout.** `ChannelListScreen._maybeResumeLastChannel` runs at the end of the *first*
  `_loadLive` (guarded by `_resumeAttempted`, so a Reload or a source change inside the same screen
  does not re-run it) and never opens fullscreen - selection plus a preview says "this is where you
  were" while leaving one press from anywhere else. The decision is `planResumeAction`, a **pure
  function**, so the rules are tested without a keychain, a widget or a provider: the record must
  match the active `sourceId` (a channel id is unique only within a provider), the channel must be
  one a view can draw, and nothing may be playing already (`_resolving || _preview.hasPreview`) -
  resolving into a running preview is the double-connect single-connection portals cannot survive.
  Three things it deliberately does **not** do: never fullscreen, never a preview on the narrow
  layout (no panel to show it, and the engine would spend the user's one connection on video nobody
  can see), and never unmute - the preview it starts is muted on every platform including Android,
  because unprompted sound at launch is a worse failure than a silent picture. It must not go
  through `_revealAndPreview`, which only ever *retargets* an already-running preview (a selection
  move must never start one); it reveals and starts the preview itself. The record is
  **device-local, never `SourceConfig.settings`** - that blob rides the source row into the cloud,
  so a last-watched channel there would push a rewrite on every channel change, advance
  `profiles.updated_at` and hand a paired phone the television's channel; the same argument
  `ExpiryCache` makes, hence keychain and not a table. It is keyed by **profile** (local first, then
  cloud, then `kNoProfileResumeKey`) while the **preference** is per source
  (`settings['autoResumeLastChannel']`, `SourceConfig.autoResumeLastChannel`, absent = on and only
  `false` is ever written) beside `aspectMode` and `bufferPreset`. The record is written by
  `_notePlayedChannel`, which takes the `sourceId` for the same reason the preview's identity is
  pair-keyed - keep it that way, and note it now has **five** call sites including the zap quick
  list, so a zap is remembered as the last channel too. A failure to read it is a log line, never a
  snackbar: the app is fully usable starting normally. Pinned by `test/last_channel_resume_test.dart`.

- **Three device-wide preferences hide the clock badge, the VOD time readout and the channel
  name, and the shared overlay keeps all three on screen while the chrome is down.**
  `showPlayerClock` / `showPlaybackTimes` / `showChannelName` (Settings, `lib/player/player_chrome_prefs.dart`;
  default-on, only an explicit
  `false` written) gate the top-bar clock, the two texts either side of the VOD scrubber — hiding
  the readout keeps the scrubber — and the top-bar channel/title name. When the chrome auto-hides, `player_overlay.dart`'s
  `_persistentHud` draws the clock top-right, the readout bottom-right and the name top-left (`IgnorePointer`), so they
  are readable *during playback* rather than only while the mouse moves. The name pill leads with the
  live channel's **number** when the provider supplied one (`5 · Channel One`), fed from the zap
  session's settled entry so a zap re-renders the running number too. The clock/times preference reaches every
  surface (`showClock`/`showPlaybackTimes` on the native payloads); the channel name now reaches the **Windows
  GDI overlay** too (`showChannelName`, drawn as the top-left HUD pill — the channel name on live, the title on
  VOD/catch-up) **and Android's Compose overlay** (`EXTRA_SHOW_CHANNEL_NAME` → `PlayerUiState.showChannelName`,
  gating both the top-bar title and the same top-left HUD pill), while iOS and the Linux Lua OSD still have no
  persistent-HUD name element.
  The always-on HUD is implemented on the embedded/shared overlay, the Windows GDI overlay and Android's
  Compose overlay (name, clock and VOD readout); iOS and the Linux Lua OSD apply the preferences to their chrome only
  so far.
  **The dated clock badge is the machine's own regional format on Windows** — the OS long date
  (formatted by NLS from `LOCALE_SLONGDATE`, so the inflected month is right) + short time, sourced
  once over `iptvs/clock` (`clock_format.dart`) so the native GDI overlay and the shared Flutter
  overlay cannot disagree, with the hand-rolled English `Sat 8 Aug · 16:02` as the fail-closed
  fallback everywhere else.
  See docs/player.md "Player chrome preferences" and "The clock badge's regional format".
- **Which optional player buttons exist is a second, larger device-wide preference.** Settings →
  "Player controls" (`lib/player/player_controls_prefs.dart`) toggles ten of them — previous/next,
  back/forward 10 s, mute, volume bar, channel list, favorite, subtitles, aspect, PiP, stream info —
  stored as a comma list of **hidden** wire names (`PlayerControl.storageName`), so absence means
  "everything shown" and an untouched install is unchanged. Unknown names are dropped on decode
  (forward compatibility), and play/pause is deliberately not a toggle: it is the one control whose
  absence leaves nothing to press and holds the overlay's initial focus. The shared Flutter overlay
  reads the notifier at build time; Android receives one `hiddenControls` string on the open Intent
  (`EXTRA_HIDDEN_CONTROLS`) into `PlayerUiState.shows…` flags that gate `PlayerControls.kt`; the
  Windows GDI overlay receives `hiddenControls` on every `setControlState` (`_presentationControlState`)
  into `NativeControlState.hidden_controls`, which gates its layout, paint, focus ring and hit tests
  (`ControlHidden` in `flutter_window.cpp`). The **Player controls** screen itself is localized in
  `settings_screen.dart` (`PlayerControlsScreen`). Pinned by
  `test/player_controls_prefs_test.dart`; detail: docs/player.md "Player controls: which buttons the
  chrome draws".
- **A double tap on the picture acts on the half it lands in**: left = back/previous, right =
  forward/next. Only the action is a device-wide preference (Settings → "Double tap on the picture",
  `lib/player/double_tap_action.dart`): **Previous / Next** (default — the only one that does
  something on live as well as on titles) or **Seek** (titles only, and it moves by the **VOD seek
  step**, the same amount the ±`N` buttons move: `EXTRA_SEEK_STEP` →
  `PlayerUiState.seekStepSeconds`). It reuses `zap:up`/
  `zap:down`, so VOD steps an entry and live steps a channel; the Android Activity reads
  `EXTRA_DOUBLE_TAP` and the shared Flutter overlay answers touch through `onDoubleTapDown` +
  `onDoubleTap`. **Windows keeps its old double click — toggle fullscreen** (the Flutter overlay
  passes a pointer double tap to `onToggleFullscreen`, and the GDI overlay has no double-click
  action at all): the desktop gesture was in use, and the setting is a touch gesture. Watching the
  half means the single tap now waits out the double-tap window before toggling the chrome — the
  standard cost of the gesture. Pinned by `test/double_tap_action_test.dart`; detail: docs/player.md
  "Double tap on the picture".
- **The VOD description block lives in the Windows GDI top bar, under the title** (docs/player.md
  "The VOD description block"). Shown only for a non-live route with a synopsis, only while the
  chrome is up. `NativeControlState.description` rides every `setControlState`; `ShowsDescription()`
  is the one gate — `TopControlsHeight()` adds `kNativeDescriptionBlockHeight` and `TopControlsRect`,
  the region, the info-panel top, paint and hit-test all read it through that, so a grown bar clips
  and hit-tests right. **The title/back/badges stay anchored to the 64 px band** (`top_cy`, not the
  grown centre) and the block uses `kTopScrimWithDescription` + `DrawWrappedTextEllipsized`
  (`DT_END_ELLIPSIS` is single-line only). Dart's `_vodDescription` follows the **current** VOD item
  (stepped-to sibling included), and `_ensureVodDescription()` fills a missing one on demand via
  `LibraryRepository.describeMedia` — the item's own description, else cached/enriched metadata,
  else the provider's own `mediaDetails` (`get_vod_info`), since a catalogue listing often has no
  plot and a provider without a metadata key keeps the only synopsis in its details call. Called
  from `_open` and `_reopenOnCurrentSurface`, idempotent per item id, never blocks playback.
  **Windows-first: Android/iOS/Linux and the shared Flutter overlay do not draw it yet.** Pinned by
  the `describeMedia` group in `test/library_repository_enrich_test.dart`.
- **The Windows native surface shows a centred "Loading…" pill while the stream has no picture**
  (`NativeLoadingRect`/`PaintNativeLoading`, `flutter_window.cpp`). It must be native: the video is
  a child HWND **above** the Flutter view, so a Flutter spinner (and the Flutter VOD error overlay)
  is invisible there — a slow/failed provider looked like a plain black screen with no progress.
  `PlayerScreen` pushes `loading` on every `setControlState` as
  `_buffering && !_reconnecting && _error == null` (a reconnect owns its badge; an error is not
  "loading"), and the buffering listener pushes on change because position ticks don't run while
  buffering. It is its own region band (the overlay's region is otherwise the bars), the region is
  marked dirty when the flag flips, and the overlay stays up while loading even with the chrome
  hidden. **The error panel is the same surface's job** (`NativeErrorRect`/`PaintNativeError`):
  `_error` is mirrored as `error` on `setControlState` (redacted at the source — media_kit's text
  embeds the credential-bearing stream URL) and drawn as a centred "Playback error" panel with up to
  three lines and a **Retry** button. Retry is a hit target (`NativeControlCommandFromPoint` →
  `retry` → Dart `_open()`) and OK/Enter/Space do the same, so a remote recovers; it drops
  `WS_EX_TRANSPARENT` while shown (the loading pill stays pass-through). See docs/player.md
  "The Windows native loading indicator".
- **The VOD seek step is one device-wide preference, and the Windows GDI scrubber is a focus row.**
  `lib/player/seek_step.dart` (`kSeekStepChoices` 5/10/15/30/60, `kDefaultSeekStepSeconds` 10,
  `normalizeSeekStep`) is the ladder; the key is `app_seek_step_seconds` in `AppSettingsStore`,
  surfaced by the `seekStepSeconds` notifier in `player_chrome_prefs.dart` and cycled by the
  Settings "VOD seek step" tile. It is keychain-persisted, **never `SourceConfig.settings`** (a
  habit, not a per-provider fact — the same reason the chrome toggles and the last channel are
  device-local), only a non-default is written, and an out-of-ladder value reads as the default.
  The `-N`/`+N` transport labels, their tooltips/semantics and the arrow seek all read it (Material
  has `replay_N`/`forward_N` for 5/10/30 only; 15/60 fall back to the plain arrow with the exact
  number in the tooltip). **Windows' GDI overlay made the scrubber reachable.** `FocusRowOf` puts
  it on its own row (Back 0 / scrubber 1 / transport 2), so Up/Down step rows (Back ↔ scrubber ↔
  transport), Left/Right **on the scrubber seek** through `seekBack`/`seekForward` instead of
  moving the ring (OK there is a no-op), and Left/Right elsewhere still walk the row. Live has no
  scrubber, so its two-row behaviour is unchanged. Android/iOS/Linux untouched. See docs/player.md
  "The VOD seek step and the selectable progress bar".
- **The live chrome is one layout on every surface that draws its own overlay.** Where the VOD
  scrubber sits, live gets a three-row EPG strip (programme title + `HH:mm – HH:mm`, progress bar,
  `Next · HH:mm – HH:mm · title`); LIVE is a **top-bar badge**, and the badges read source, LIVE,
  resolution, HDR, fps, clock — in the compact labels every native uses (`1080p`, `HDR10`, `50fps`,
  **nothing** for SDR; Dart's pure `resolutionBadgeLabel`/`hdrBadgeLabel`/`fpsBadgeLabel`/
  `sourceBadgeLabel`/`playerClockLabel`). **Control buttons are one geometry across the surfaces**
  — 44x40 r12 in the Flutter pointer metrics (`EmbeddedOverlayMetrics`) and the Windows GDI overlay
  (`kNativeButtonWidth`/`kNativeButtonHeight`/`kNativeButtonRadius`), 44dp on Android
  (`PlayerDimens.ButtonSize`); a text button picks its own width, never its own height. The GDI
  overlay additionally draws text with **`ANTIALIASED_QUALITY`, never ClearType** — it is a
  per-pixel-alpha layered window, where ClearType's subpixel filter leaves colour fringes it never
  writes alpha for (docs/player.md "Windows"). The jump-to-live-edge control is a plain text chip reading
  **"Go to live"** on every surface — never "LIVE", which duplicated the status badge greying beside
  it — and it **hands focus to play/pause before it disappears** (it is the one control that removes
  itself while focused; on a D-pad that stranded the remote until Back). Android Compose, iOS UIKit,
  the Windows GDI overlay, the Linux Lua OSD and the shared Flutter `EmbeddedPlayerControls` must all
  agree — the two Windows surfaces show the same channel to the same user, chosen only by whether
  the stream is HDR. The Lua OSD is pinned by `linux/mpv/overlay_layout_test.lua` (headless ASS
  render, run in CI with `luac5.1 -p`) — the only thing that executes that script outside a
  Wayland+HDR session. **The in-player zap banner is a fifth thing all four surfaces must agree
  on**: an identity run (channel number · name, or an accent digit readout mid-entry, or a transient
  message/position-of-total), plus the same live EPG strip, in the same bottom-bar slot — reusing the
  bar's own drawing rather than a layout of its own (`ZapBannerState`/`_zapBanner` in Dart,
  `PaintZapBanner`/`DrawChannelIdentityRow` in the Windows GDI overlay, `draw_zap_banner` in the Lua
  OSD, `ZapBanner` in Compose). **The banner shows the cursor's channel and guide; the bottom bar
  shows the playing one** — a held key's acknowledgement has to be ahead of what is actually on
  screen, and reading the playing channel's fields there would show yesterday's channel through the
  banner during a fast scan.
- **Overlay Back is owned by the root `onPreviewKeyEvent`** (not the `BackHandler`) so a focused
  control can't eat the first press to clear its highlight; single-press peels menu→info→hide→exit.
  **Every surface answers that same ladder**, including the shared Flutter overlay
  (`EmbeddedPlayerControlsState.handleBackPeel`, which used to peel the info panel *only* — so Esc
  with the chrome up left the player outright) and, natively, the Windows HWND surface
  (`windows/runner/player_back_policy.h`, where Escape used to exit outright from any state; it
  carries no quick-list rung, because the key ring claims that press first). The Flutter menu
  rung is the Navigator's, since the track menus are modal routes that answer Escape themselves. The route's Escape binding is the one key
  binding that must **not** reveal the chrome first, or the hide rung would undo the reveal and
  the exit rung would be unreachable. The on-screen back arrow still exits directly.
  Relies on predictive back staying **off** (no `enableOnBackInvokedCallback`). Live channels get a
  **favorite star**, and it is in **one slot on every surface**: the control row, immediately right
  of "Go to live", at that row's ordinary button size (Kotlin `RightCluster`, iOS `clusterStack`,
  the Windows GDI `BottomLayout::favorite`, the Flutter `cluster`, the Lua OSD). **The quick-list
  opener has one slot the same way**, so the rule is a two-control one: the same row, the opener
  immediately *left* of "Go to live" and the star immediately *right*, both at ordinary button
  geometry, on every surface, the opener drawn only when the stream is **live and zap is
  enabled** (Android `EXTRA_ZAP_ENABLED`, Windows `zapEnabled` on `setControlState`, Flutter
  `zapEnabled`, Lua the presence of the pushed `quickList` block — all fail closed). It is tinted
  by nothing (it opens a panel; it isn't state) and is a focus stop like the star. It is the only
  way a mouse or a finger reaches the list. **Windows' opener toggles** (`zap:list`/`zap:close`,
  the only mouse-only way to close a panel that isn't a hit target) because that surface keeps
  its chrome up over the list; Android, Linux and the Flutter overlay only **open**, since
  opening stands their chrome down and takes the button off screen. Each surface draws its own
  icon set's bulleted-list glyph. The keyboard half is `GUIDE` **and `G`**, which every desktop
  surface binds (the Windows key ring, the Lua OSD's `g`, and the shared Flutter overlay's `keyG`
  — no PC keyboard has a `GUIDE` key, and Windows SDR live lands on that overlay). Windows/Flutter/Lua
  used to draw it in the top bar among the badges at three different sizes. The accent tints the
  *glyph*, never the button, whose filled state means focus. The native one round-trips state via
  Intent extra + a
  `RESULT_FAVORITE` reply on close (no live channel from the Activity to Dart).
- **Buffer depth is a per-source preset, and only the *sustained cushion* moves between the
  presets.** `settings['bufferPreset']` (`low`/`normal`/`high`, absent = normal) reaches ExoPlayer
  as a name on the native `open` payload — its `LoadControl` is a build-time argument, so
  `SharedEngine` rebuilds the engine when the preset changes, exactly as it does for changed
  headers — and mpv as **`cache-secs` only**, layered over `kLiveMpvOptions`
  (`player/buffer_preset.dart`, applied on the embedded, preview, Windows-native, Linux-native and
  Android-fallback paths). `demuxer-max-bytes` is deliberately left alone: media_kit already owns
  it via `PlayerConfiguration.bufferSize`, and this app sets it *per surface*, so driving it from
  the preset would override two deliberate different choices with one — and retune the VOD cache
  (sized for seek smoothness) from a control whose UI talks about stability.
  **The start gates deliberately do not move:** what absorbs network variance once playing is
  `min`/`maxBufferMs`, while the gates decide how long a zap stares at black — and they cannot
  rise far anyway, because a stream below the resume threshold sits in `STATE_BUFFERING` and
  `ReconnectPolicy.STALL_RECONNECT_MS` (8 s) of that reloads the source, so the 4x margin caps the
  resume threshold at 2 s. `normal` is byte-for-byte the previously hardcoded tuning on both
  engines (the mpv map is *empty*), so an untouched install plays exactly as before.
  iOS takes the same name on the same payload and applies it as
  `AVPlayerItem.preferredForwardBufferDuration`, held on the engine (not passed to `load`) so a
  reconnect or "Go to live" keeps it — a preset that survived only the first open would revert to
  automatic buffering on exactly the flaky link it was raised for. **`normal` leaves that property
  unset on purpose**: AVFoundation's default (0) means "the player chooses", and writing a concrete
  duration in its place would change the default install while claiming to preserve it — the same
  reason the mpv map for `normal` is empty. `ExoBufferPolicyTest` asserts every invariant for
  **every** preset, which is the point now that the durations are user-selectable.
- **The aspect cycle is Fit → Fill → Stretch → 16:9 → 4:3, and `Fill` ≠ `Stretch`.** Fill *crops*
  to fill and keeps the picture's shape (`RESIZE_MODE_ZOOM` / mpv `panscan=1.0` /
  `.resizeAspectFill` / `BoxFit.cover`); Stretch *distorts* to fill and keeps every pixel
  (`RESIZE_MODE_FILL` / mpv `keepaspect=no` / `.resize` / `BoxFit.fill`). Every mode restores
  `keepaspect` explicitly, because the modes are cycled and leaving Stretch must undo it.
  **The cycle is shared, not per-surface** (`player/aspect_mode.dart` — `kAspectModes`, pinned by
  `test/aspect_mode_test.dart`; it used to be private to `_PlayerScreenState`, so Kotlin and Swift
  were pinned and Dart was not). **The default is the container's shape, not the app's taste:**
  `defaultAspectModeIndex({container})` picks **Fill on a television** — a fixed 16:9 panel that
  never rotates and usually matches the content, where Fill and Fit are indistinguishable and
  differ only on 4:3 material — **Fit on a desktop**, whose window is whatever shape it was dragged
  to, so Fill would crop continuously and by an amount that changes as it is resized, and on a
  **handset/tablet whatever the window's own shape asks for**. That last one is the correction: a
  phone *rotates*, nothing pins the player to landscape, and in portrait Fill opened on a vertical
  sliver of the middle of the frame. The window's aspect is tested against `kFillMinContainerAspect`
  (4:3 — the narrowest shape TV material was authored for; above it Fill trims, below it Fill
  discards), so landscape still opens Fill and portrait and near-square foldables open Fit. The
  container is read from `PlatformDispatcher`'s view, **not a `MediaQuery`**, because the player
  resolves its mode in a `late` field initialiser that runs before the first build; an unreadable
  window **fails to Fit**, which shows every pixel. A stored choice still wins over all of it.
  Kotlin's and Swift's `Fill` initial values are the **seedless fallback**, not a second copy of
  this rule — every native open carries `aspect` on its payload — and are kept equal to each other
  so the two native surfaces can't disagree when neither was told. It keys off
  `isTelevision`/`Platform`/the window, **never off which rendering surface is in use**: on Windows
  the native and embedded surfaces are chosen purely by HDR, so keying off the surface would frame
  the same channel differently depending on its dynamic range. **The mode is device-wide; a channel can be pinned.**
  `AppSettingsStore.playerAspectMode()` holds one label for the whole device (`playerAspectLabel`
  is the synchronous mirror the routes read), so opening a second source no longer re-frames the
  picture for no visible reason. A short press cycles and saves that global value; a **long press**
  opens a menu (Flutter overlay and Android's `ListMenu` panel, the same dark surface as the
  track/speed menus) whose choice pins the mode to the
  current item in the owning source's `settings['aspectPins']` (channel or media id → label;
  cloud-synced, key removed when the last pin goes), and whose "Use global" clears it. Cycling on a
  pinned channel moves **its pin**, not the global — the button must change the picture on screen —
  and a zap resolves pin → global through `ZapCatalog.aspectLabelFor`/`aspectPinnedFor`. The old
  per-source `settings['aspectMode']` is a legacy fallback only. A pinned item shows it on the
  chip — accent border and accent label (`_textButton(active:)`, Compose
  `TextControlButton(active = …)`) — and the menu's checkmark sits on the current mode when pinned,
  on "Use global" otherwise. It
  round-trips through the native players too (`EXTRA_ASPECT`/`EXTRA_ASPECT_PINNED`/
  `EXTRA_GLOBAL_ASPECT` in, `RESULT_ASPECT` out on Android), so a change made in the native overlay
  persists exactly like one made on the Flutter side, and a
  label this build doesn't know is dropped rather than stored. The Windows native surface's
  initial `panscan`/`keepaspect`/`video-aspect-override` are **derived from the resolved index**,
  not hardcoded — they are halves of one statement, and the chip previously said "Fill" while
  the embedded surfaces rendered letterboxed; all three because a restored index can be `16:9` or
  `4:3`, which only the override expresses. `RESULT_ASPECT` comes back for **VOD too**, unlike the
  favorite beside it. The
  **embedded** surface is framed by Flutter (`Video(fit:)`), not by the mpv properties, so
  `AspectMode` carries both — the two surfaces swap on one machine on HDR alone, and framing must
  not change with a stream's dynamic range. iOS offers the three that map onto `videoGravity`
  exactly; 16:9/4:3 would need a hand-computed layer transform (docs/ios.md). Android's player
  theme sets `windowLayoutInDisplayCutoutMode=shortEdges` so video reaches into the notch — safe
  only because the Compose overlay insets itself with `safeDrawingPadding()`.
- **Live zap (PgDn/PgUp) swaps channels inside the fullscreen player on the same engine.**
  **Page Down advances and Page Up steps back, deliberately *against* `CHANNEL_UP`/`CHANNEL_DOWN`**
  (which keep their own direction — so the app has two keys meaning "next" and two meaning
  "previous", on purpose). The *commands* are the authority on meaning and are unchanged:
  `zap:up`/`channelUp` is the next channel (`_index + 1` — the next row *down* the launch list) and
  `zap:down`/`channelDown` the previous one, both wrapping. Only the **key→command** mapping was
  swapped, identically on all four surfaces (`player_screen.dart`'s `CallbackShortcuts`,
  Kotlin's `ZapKeyPolicy`, C++ `zap_key_policy.h`, Lua `zap_key_command`): `pageDown`/`PGDWN`/
  `VK_NEXT`/`KEYCODE_PAGE_DOWN` → `zap:up`, and `pageUp`/`PGUP`/`VK_PRIOR`/`KEYCODE_PAGE_UP` →
  `zap:down`. The reason is the remote's own idiom — Page Down is "step forward", the scrollbar
  gesture — and on a desktop keyboard the page pair is the *only* stand-in for a remote's channel
  keys, where "up" has no channel meaning to preserve. The arrows are untouched, and still differ
  between states: closed they zap, open (quick list) they become literal `zap:move:∓1` moves. The
  quick list's page keys inherit the new direction through the same commands, so Page Down now
  moves its highlight **down** — before the swap it moved against the way the key reads. Don't
  "fix" one surface's pair without the other three; the frozen command vocabulary is unchanged, so
  the direction lives in exactly one place per surface and must agree across all of them.
  `PlayerScreen.onZapChannel` is a host callback (`channel_list_screen._resolveZapTarget`) over the
  currently-visible list; the pure cursor is `liveZapIndex` (wrap at both ends, pinned by
  `test/live_zap_test.dart`). The target is applied by swapping the route's `_current*` mirrors and
  reopening the same `_player` — resolve-through-owning-repo, EPG through the pair-keyed path, and
  the favorite closure routed to the owner, because a zap can cross sources from the cross-source
  Favorites view. It is gated off `_separateEngineOwnsPlayback` exactly like every other Dart-side
  control (Linux native mpv window, Android/iOS native players own their input; **Windows' GDI
  overlay is not gated** — it forwards unclaimed keys back to Flutter, so the key works on the
  Windows-native surface too). When the player route adopted the shared preview engine and the user
  zapped, the pop re-seats the preview's **identity only** (`LivePreviewController.repointAdopted`:
  channel/stream/owning-repo/buffer-preset/EOF-restart bookkeeping, never an engine restart — a
  restart would double-connect a single-connection portal and re-apply the preview's mute). It takes
  `(Channel, StreamInfo)`, not a host-built `LiveZapTarget` — the host-side zap target type and its
  resolve/reopen path are **gone**; the controller owns the list, the cursor and the resolve. Its
  caller is still outstanding after that removal (docs/player.md "Live zapping" → Ownership). The
  buffering preset and aspect choice stay session-level across a zap. docs/player.md "Live zap".
- **Random zapping (Ctrl+R) and the auto-switch countdown are two session-scoped zapping modes.**
  The countdown (`lib/player/auto_switch.dart`, its own `ChangeNotifier` so its per-second tick never
  holds the zap banner up) walks the range on each source's `ChannelDwell` and advances through
  `channelUp`. Random (`LiveZapController.random`, toggled by Ctrl+R, persisted in
  `AppSettingsStore.randomZapping`) makes `channelUp`/`channelDown` pick a random index that is never
  the one under the cursor — inherited by the countdown's `channelUp` funnel, so an auto-walk also
  jumps randomly. The shuffle marker is `ZapBannerState.random`, drawn beside the countdown chip
  (which renders when the countdown is on **or** random is on, so the mode stays answerable with the
  chrome gone); `onRandomChanged` persists it back from the channel list. docs/player.md
  "Live zapping" → "Auto-switch countdown + random zapping". The countdown **holds (freezes), never
  reselects, while the window is hidden to the tray** (`AutoSwitchHold.silenced`, driven off the
  process-wide `silenceRequest`): the F12/close-to-tray hide pauses playback and swallows every
  input, so switching channels on is reconnects into a window nobody can see; restore un-freezes the
  same countdown rather than restarting it. Pinned by the `silenced` group in
  `test/auto_switch_test.dart` and the tray-hide test in `test/live_zap_controller_test.dart`.
- **A typed number in the fullscreen player is a zap, not a second input system.** `PlayerScreen`
  owns **no** `ChannelNumberEntry`: it reads the session's `LiveZapController.numberEntry` and draws
  the shared `ChannelNumberChip`, so a digit moves the same cursor PgDn/PgUp move, in the same range,
  through the same settle and the same resolve. The search space is the **zap range**
  (`digitMatch` over the cached `_rangeChannels`), not a host-passed catalog — the player cannot
  enumerate channels, so a "catalog" was the launch range in disguise. A miss is the **chip's**
  business: it reads `No Data Found` while buffering, and a commit on no match clears the entry and
  changes nothing — no resolve, no cursor move, and deliberately **no** `No channel N` banner, which
  would report a channel change that never happened (the banner slot is the zap cursor's `message`).
  A full-length number commits on the keystroke via the shared
  `kChannelNumberFullLengthCommitDelay`, and **while the quick list is open a digit moves the cursor
  without playing** — the list claims the digits the way it claims the arrows.
  `LiveZapController.playEntry(ZapEntry)` is the host activation path: inside the range it moves the
  cursor and plays, and its future **completes only once that channel is on screen**
  (`_moveTo(…, immediate: true)` returns the settle for that caller); outside the range it stashes
  `_hostTarget` for the next settle, which any cursor move supersedes. The entry is gated off
  `_separateEngineOwnsPlayback` exactly like a zap, except the chip's `isActive` is read *inside*
  its `ListenableBuilder` — an `if` on the entry's state outside the builder is a rebuild that a
  keystroke never causes. docs/player.md "Typed channel numbers".
- **Mute/volume is a device-wide `PlaybackAudioSession`** (top-level in `player_screen.dart`):
  `applied` is `0` while muted else `volume` (0–100), re-applied at every open/reopen (embedded,
  preview-adopted, zap, iOS mpv fallback), and mirrored back from the `volume` stream listener and
  the Android Activity's `RESULT_VOLUME` close relay (`EXTRA_VOLUME` carries it in). A zero records
  mute, a non-zero a level + unmute; the app's own unmute restores the remembered level rather than
  forcing `100`. Load-bearing broadcast subtlety: media_kit volume is **not replayed to late
  subscribers**, so the
  by-design-muted preview engine (muted before the listener attaches) can't poison the session with
  a mute the user never made. Every mute toggle — the M key (`_toggleMute`), the native GDI overlay's
  mute button and volume slider — **`record()`s into the session explicitly, never by reading the
  engine's raw `state.volume`**: mpv's volume event can lag or never arrive on the native surfaces,
  so a toggle against that stale read re-mutes instead of restoring sound, and a slider level that
  never reached the session reverts on the next zap; `apply()` never flips the session's own muted
  flag (it relies on the volume stream), so unmute clears it with its own `record()` first.
  docs/player.md "Playback audio is a device-wide session".
- **Live auto-reconnect reloads the source** (capped backoff, "Reconnecting…" indicator); VOD
  keeps the manual error/Retry overlay. **In a zapping mode, a channel whose HLS manifest carries
  `serve_not_available` is skipped instead of retried**: the panel answers a dead channel with a 200
  playlist that mpv accepts as live, so no error event ever fires and the watchdog would reload the
  dead URL forever. `_reconnectLive` probes the manifest (`_liveManifestUnavailable`, HLS only,
  bounded, fails soft to "available") and calls `channelUp()` when the marker is present and
  `autoSwitch.enabled || random`; outside a zapping mode the ordinary reconnect stands. **A clean
  EOF on the Dart watchdogs is a level, not an edge**: `_endedPending` is set by the `completed`
  listener and cleared only when a reload actually fires (or the stream is replaced), because the
  event is edge-triggered while `reconnectMinGapMs` is not — an EOF inside the rate-limit window was
  dropped and never retried, and the poll only read `buffering` (false at EOF), so the stream stayed
  dead silently. The poll uses `shouldReloadStalledLive` (ended = threshold 0) and the reconnect line
  carries `kind=ended|buffering|error` + `ahead=<ms>`. **Android's live reconnect rebuilds the
  playback engine from the second consecutive attempt** (`ReconnectPolicy.shouldRebuildEngine`,
  attempt >= 2): the first reload on the same ExoPlayer can stay stuck in buffering on HLS — or a
  channel that never rendered after a zap — while a fresh engine (what leaving and re-entering
  does) starts immediately. An adopted shared preview engine is replaced in place via
  `SharedEngine.beginAdoptedRebuild`/`adoptRebuiltEngine`, keeping the preview's stream and
  surface. **The
  Windows native Back ladder skips its hide-controls rung while reconnecting** - the pinned chrome
  is re-shown by the paused-media rule, so Escape would hide it forever and never exit; menu/info
  still close first and then Back exits.
  **A stall is three shapes on Android, not two:** buffering,
  ended, and **playing-but-not-rendering** — `isBuffering`/`ended` are the engine's own *claims*,
  and a decoder re-instantiated across the preview→fullscreen surface swap sits in `STATE_READY`
  reporting `isPlaying` with nothing on screen, so every flag read healthy and the freeze was
  permanent *and* unlogged. `FrameLivenessWatch` (pure, in `ReconnectPolicy.kt`) samples
  `PlaybackEngine.renderedFrameCount` on the existing 500 ms tick; `-1` (mpv, audio-only channels),
  any non-healthy state, **a decoder whose `droppedBufferCount` is climbing *inside the handoff
  window*** (dropping frames means decoding them — alive but behind, and the rebuild that window
  arms cannot make a decoder faster; **outside** it, dropping every frame is a frozen picture that
  a reload genuinely fixes, so it must still escalate), and **a counter never seen to advance** are
  all **inert**, never a stall —
  that last one because a counter that never moved can't be told apart from a decode path that
  doesn't report one, and a stream rendering *nothing* is a buffering stall the older watchdog
  already owns. **The one exception is the adopted handoff, where the proof already exists:** the
  Activity calls `armHandoff(now, renderedFrameCount)` when it adopts, because those frames were
  drawn by that same renderer moments ago — without it, a handoff that freezes the decoder *before
  its first frame* stays inert forever (measured: 11.2 s of black ending in the user pressing Back).
  **Inside the handoff window there are two clocks:** `HANDOFF_NO_FRAME_STALL_MS` (3 s) until the
  claimed surface draws a frame of its own, and `HANDOFF_POST_FRAME_STALL_MS` (1 s) once it has,
  because a live stream that drew a frame a second ago and claims to be playing unbuffered has
  drawn twenty-five more. The ticker drops to `HANDOFF_POLL_MS` (125 ms) while `inHandoffWindow`
  so 1 s is eight samples, not one gap. **Both clocks are deliberately generous, because the two
  errors are not symmetric.** They were 1.5 s / 500 ms, sized from a single healthy claim that drew
  in 251 ms — and an Amlogic set-top box then fired a *spurious* rebuild on two consecutive opens
  of the same 1080p channel: one at 1576 ms against a first frame that legitimately landed at
  `sinceClaimMs=1830` (first-frame latency after an output-surface switch is a wait for the next
  IDR — a whole GOP on broadcast MPEG-TS), one at 502 ms against `dropped=0 skipped=0 toKeyframe=0`,
  a decoder in no distress at all. Each false rebuild costs another codec release, another IDR wait
  and a dropped-frame catch-up against a still-running audio clock — i.e. it *is* the "black screen
  going fullscreen, then the picture runs behind the sound" report. A false **negative** costs only
  latency: `armHandoff` leaves `sawProgress` set, so the ordinary 6 s `NO_FRAME_STALL_MS` clock
  still catches the freeze once the window closes. Nothing goes undetected — it is decided later.
  Keep `HANDOFF_WINDOW_MS` clear of both clocks summed, or the window closes before its own
  recovery can run (`ReconnectPolicyTest` asserts it).
  **The frame counter must be read through `ExoPlayerEngine.videoCounters()`**, which calls
  `DecoderCounters.ensureUpdated()` — the fields are plain `int`s written on the playback thread and
  the entire stall decision is "this number did not change between polls", so without that barrier a
  stale read is indistinguishable from a wedged decoder. Never read `player.videoDecoderCounters`
  directly. **"Has drawn" comes from the renderer
  (`onClaimedSurfaceFirstFrame` → `markHandoffFirstFrame(now)`), never from the frame counter** — the
  counter is surface-agnostic and the claim is deferred, so preview frames would trip the short
  clock on a healthy handoff and rebuild (then reload) a working decoder. `markHandoffFirstFrame`
  also restarts the progress clock at that frame, because the post-frame clock means "drew, then
  stopped" and must be measured from the frame rather than from the last counter movement (which
  during a deferred claim is preview frames on the old texture).
  `attachOwnSurface`'s `playerView.player = null; … = player` is **not** a spare output transition
  and must not be replaced with a direct `setVideoSurfaceView`: `attachPreviewTexture` already
  nulled it, so the first line no-ops — and dropping the second leaves PlayerView player-less with
  its shutter closed over a rendering decoder (permanent black), plus no aspect resize or subtitles.
  Both clocks run for `HANDOFF_WINDOW_MS`
  (5 s) after the claim, and inside that window the **first recovery is a local decoder rebuild, not
  a reload** (`tryHandoffDecoderRebuild` → `PlaybackEngine.rebuildVideoDecoder` → a custom
  `PlayerMessage` making `HdrMediaCodecVideoRenderer` do `releaseCodec()` +
  `maybeInitCodecOrBypass()` — verbatim what media3 does for itself on a device it *knows*
  mishandles `MediaCodec.setOutputSurface`, decided by evidence instead of by a device list this
  chipset isn't on). One attempt, then the ordinary reload: a reload spends a provider round trip,
  the whole buffer and a second connection to replace the one thing that broke, and the evidence
  says only the decoder did (same URL, same surface, minutes of clean playback after).
  The Activity also reports surface-claim
  mode/wait, first-frame latency, stream shape, reconnect `kind=` + frame tallies
  (`rendered/dropped/toKeyframe/skipped/inits`, which separate "throwing frames away to catch up"
  from "stopped emitting"), re-resolve outcome and engine
  swaps into the **exportable** log — everything after `adopted=…` used to be silent, which is why
  a handoff report could arrive looking healthy. Keep that relay credential-free (docs/player.md).
  Four independent watchdogs (Kotlin for Android native;
  Dart for Windows/embedded; Dart-over-IPC for Linux native mpv; Swift for iOS native), sharing one
  timing policy (`reconnectMinGapMs`, mirrored by Kotlin `ReconnectPolicy` and Swift
  `ReconnectPolicy`). **All four now re-resolve before reloading** (Stalker `play_token`s are
  single-use, so retrying the same URL a portal already killed can never reconnect) — Android's
  and iOS's reload each go through a single-flight re-resolve gate shared with their own "Go to
  live", so a reconnect and a manual go-live can't both fire overlapping `create_link` calls.
  iOS's live watchdog is additionally inert before the stream's first frame: a stream that never
  starts hands off to the mpv fallback at 10s (`PlaybackStartBackstop`) rather than reconnecting on
  the usual 8/16/24/30s cadence. A **clean server-side EOF** on a continuous live stream is now
  absorbed inside ffmpeg: `reconnect_at_eof=1` is added per URL (`liveMpvOptionsForUrl` /
  `liveStreamLavfOForUrl`, Android `MpvLiveOptions.streamLavfO`) to every mpv surface, because a
  raw TS provider that closes each chunk otherwise forces a full reopen. It **must stay out of the
  HLS value** — on FFmpeg 8 it makes the finite manifest reconnect forever and the demuxer never
  probes. The flag is re-applied on every reopen (zap, go-to-live, reconnect, preview start), since
  one player can cross both shapes. When it is absent (HLS, and ExoPlayer's `ProgressiveMediaSource`,
  which has no equivalent) the old path still applies: media_kit `completed=true`/`buffering=false`
  is invisible to the buffering-gated stall poll, so live treats `completed` as a drop
  (`shouldReconnectOnCompleted`; VOD completing stays a legitimate end), and the preview
  auto-restarts its own channel on EOF, capped by the same policy.
  **One engine must never carry two live watchdogs.** The embedded seamless handoff
  (`decision.adoptsEmbeddedPreview`) builds the route with `existingPlayer: _preview.player`, so
  `LivePreviewController.adoptedByFullscreen` is set around the push and makes the preview's EOF
  recovery inert (`previewOwnsEofRecovery`) until the route pops. Without it a single clean EOF
  reopened the player twice *and* re-applied `setVolume(muted ? 0 : 100)` from the preview's
  remembered mute — a hover-started preview came back from a reconnect silent, and a
  single-connection provider saw two overlapping `create_link` calls. Live
  reloads **re-resolve** via
  `PlayerScreen.resolveAgain` when wired (Stalker `play_token`s are single-use — a stale URL can
  never reconnect after a portal-side kill).
- Playback headers go to both `Media(httpHeaders:)` and mpv `user-agent`/`referrer` properties;
  all playback logs go through `_logPlayback` (redacted). mpv's `http-header-fields` is a
  comma-parsed list — never naively join it: Linux sends a native JSON array over IPC, Android
  encodes items with mpv `%n%` raw-length quoting (`MpvOptionEncoding`).
- **mpv's own log is a separate, console-only stream, and FFmpeg's is filtered out of it.**
  media_kit calls `mpv_request_log_messages(ctx, 'warn')` — a *bare* level, i.e. warn-and-above
  for **every** module, including the `ffmpeg` one, so a provider's problems (`mime type is not
  rfc8216 compliant`, `non-existing SPS`, `PES packet size mismatch`, `Packet corrupt`) print in
  bulk. `kMpvLogFilter` pins `msg-level=all=warn,ffmpeg=error` and is applied wherever the other
  mpv options are (`_configureNativePlayer`, `LivePreviewController._createPlayer`). Both halves
  are load-bearing: **`all=warn` is restated** because setting `msg-level` after init *replaces*
  media_kit's request rather than adding to it, and **`ffmpeg=error` and not lower** because
  media_kit consumes error-level messages to populate its `errorController`, which is what
  surfaces a failure to the error/reconnect path — `fatal`/`no` starves recovery. One notch
  deliberately higher than Android's native `ffmpeg=fatal` (`player/MpvController.kt`), since a
  real decode failure prints at error (`Failed setup for format d3d11`, `no frame!`). Logging
  only: it never changes what mpv decodes — `hwdec` is decided separately (the embedded Windows
  surface defaults to `auto-copy`, Linux to `auto-safe` — see docs/player.md "The embedded Windows
  surface asks for `hwdec=auto-copy`"), and a stale
  `hwdec_override.txt` beside the exe silently wins over that default. Pinned by
  `test/mpv_log_filter_test.dart`. Detail: docs/player.md "mpv's own log, and why FFmpeg's is
  filtered out of it".
- **`media_kit_video` is vendored and patched — `packages/media_kit_video`, a `path:` dependency, not
  pub.dev 2.0.1.** Its Windows texture callbacks run **inside the Flutter engine** on the raster
  thread, where a C++ throw is fatal to the process: the engine *does* catch it (it is not an
  unhandled `std::terminate` — that reading was wrong and a dump corrected it), then deliberately
  calls `__fastfail(FAST_FAIL_FATAL_APP_EXIT)`, which surfaces as
  `STATUS_STACK_BUFFER_OVERRUN 0xC0000409` **with no Dart log at all**, despite the name
  implying a buffer overflow. Upstream's `pixel_buffer_textures_.at(texture_id_)` threw
  `std::out_of_range` there whenever a resize or teardown erased the entry while `texture_id_`
  was still live (it was cleared outside the mutex), killing the process with `0xC0000409`.
  Every lookup is now a non-throwing `find()`, the id is cleared under the lock, the `Post`/promise
  paths around teardown can't throw, **and every boundary the engine calls into is wrapped in
  `try`/`catch(...)` — both texture callbacks and `HandleMethodCall`** — because the dump's throwing
  frame could not be attributed to any line of ours (no `.at(` anywhere in the package, so it came
  from a header, and there is no Release PDB to name it). Re-applying this on a version bump is a documented checklist —
  `packages/media_kit_video/VENDORED.md`, every edit marked `// iptvs patch:` in place — and
  **`app.so` cannot witness it**, since no Dart changed: verify the `.text` section of
  `build/windows/x64/runner/Release/media_kit_video_plugin.dll` (a whole-file hash is useless, the PE
  `TimeDateStamp` differs between builds of identical source). Also set the file's mtime after copying a
  new version in: a pub-cache timestamp is older than the object file, MSBuild skips the recompile,
  and the build reports success while shipping the old DLL. Detail: docs/player.md "Windows".

- Both media_kit and the libmpv AAR ship `libmpv.so` — `jniLibs.pickFirsts` must keep the
  libdovi/libplacebo one.
- **Debug-only resource counters must balance.** Every player-lifecycle resource is counted in
  the layer that owns it — Dart `ResourceCounters` (media_kit players, the live watchdog timer,
  channel-owner claims, Linux native mpv IPC sessions), Kotlin `DebugCounters` (Exo/mpv engines, preview views, progress ticker,
  `SharedEngine` slot), C++ `windowsSurfaces`/`windowsOverlays`/`windowsOverlayDibs` (the last is
  the cached overlay back-buffer DIB), Swift (`iosAvPlayers`/`iosPlayerControllers`/
  `iosPipControllers`/`iosTimeObservers`/`iosAudioClients` — `iosTimeObservers` matters because an
  un-removed periodic time observer retains the `AVPlayer` forever) — all release-inert
  (`kDebugMode`/`BuildConfig.DEBUG`/`#ifndef NDEBUG`) and merged by `ResourceCounters.snapshot()`
  via a `debugCounters` method on the existing HDR channel, called on Android/Windows/iOS.
  Counters must return to zero after an
  open/close cycle; `integration_test/player_soak_test.dart` (owner-run on hardware, never CI)
  asserts it over 100 cycles. When adding a lifecycle resource or a new create/dispose path, keep
  the counting balanced. Detail: docs/player.md "Debug resource counters + lifecycle soak".
- **Inbound native channels are token-owned.** `iptvs/native_hdr_player` and
  `iptvs/native_preview` are process-static; handler registration goes through
  `ChannelHandlerOwner` (`lib/player/channel_owner.dart`): claim bumps a monotonic token,
  release clears only if still current, superseded owners' calls are ignored — so an old
  route's dispose can't null a newer route's handler. Cleanup is identical on Android, Windows
  and iOS (Dart-side; natives are owner-agnostic — the iOS plugin reuses the same
  `iptvs/native_hdr_player` channel name Android already registers). Real handlers keep a
  `mounted`/`_disposed` second gate. Pinned by `test/channel_owner_test.dart`.
- **`iosManageAudioSession: false` is set at both `PlayerConfiguration` sites**
  (`lib/player/player_screen.dart`, `lib/screens/live_preview_controller.dart`) — done, not
  pending. The option defaults to `true`, so dropping it at either site silently reintroduces
  mpv's `ao_audiounit` clobbering the process-wide `AVAudioSession` state AVPlayer owns.
  `media_kit` is git-pinned to the commit that adds the option (unreleased upstream — docs/ios.md
  Constraint 1). Both sites construct a `PlayerConfiguration` independently, so keep the line at
  each one when either site's construction changes.
- **iOS `engineFailed` never dead-ends** — the reopen gate is three vetoes (native PiP, native app
  state, Flutter lifecycle), any absence is not a veto, and a deferral that outlasts
  `kIosFallbackSurfaceAfter` surfaces Retry rather than waiting silently. Detail: docs/ios.md
  "What routes to which engine", docs/player.md "iOS".
- **In-player live zapping (channel up/down, previous-channel, digit entry) is Dart-authoritative
  (Phases 1–6 implemented on Android, the Flutter overlay, Windows and Linux; iOS zap input
  pending).** `LiveZapController`
  (`lib/player/live_zap_controller.dart`)
  owns the launch-range list, the cursor and the resolve; every native surface is an **input
  source and a view**, never a second copy of the list — the launch range's ordering rules (the
  category filter, favourites' catalog order, the cross-source Favorites view's per-row
  `SourceConfig`) already live in exactly one place, and re-deriving any of them in Kotlin/C++/Lua
  would be a second place for them to drift into playing provider B's channel through provider A's
  resolve. Every surface speaks **one command vocabulary**, parsed by `parseZapCommand`
  (`zap:up|down|prev|list|close|activate|back|digit:N|move:±N`, `favorite:0|1`) —
  Android's `nativeZap`, Windows' existing `nativeControl`, Linux's existing `iptvs-control`
  property, and the shared Flutter overlay's own key map, all through the same parser. Outbound:
  `zapTo` (the settled channel, carries the locator — **never logged**) and `setZapBanner` (the
  **cursor's** channel, so a held key shows where it's got to; deliberately not routed through the
  2 Hz `setControlState` coalescer, since a banner has to track every press). A cursor move waits
  `kZapSettleDelay` (600 ms) before it resolves and plays — a held key costs one `create_link`, not
  one per channel passed — and the settle is **stop → resolve → play**, because single-connection
  accounts refuse the new stream while the old one holds the slot; a failed zap reverts the cursor
  and re-plays the channel that was on screen. **The surface never changes on a zap** — no
  embedded↔native de-escalation path exists — but the one-shot HDR/PQ escalation is re-armed per
  zap, since a zapped-to channel deserves its own chance at a real HDR surface. **The embedded
  surface masks the reopen**: media_kit's texture keeps the old stream's last frame across
  `stop → resolve → open`, so `PlayerScreen` covers the video with black (`_zapBlackout`) until the
  *new* stream's `videoParams` reports a pixel format (`_endZapBlackout`, +150 ms grace) — not on the
  earlier "null format / w,h known" event.
  `PlayerScreen.resolveAgain` now re-resolves the channel **on screen** (`zap.resolveCurrent()`,
  not the route's launch channel), and the reconnect watchdog stands down while `zap.settling` — a
  settling zap deliberately stopped the stream it would otherwise reconnect. Favourite and aspect
  writes (including native `RESULT_FAVORITE`/`RESULT_ASPECT`) apply to the **current** entry's
  *owning* source, which a cross-source zap changes mid-session. A zap never *resumes* the live
  preview on return (`decidePreviewReturn`) — that would show the channel the user navigated away
  from — it **restarts** it (stop, then resolve) on the channel the session **ended** on, wherever
  an un-zapped return would have brought a preview back. The channel list restores selection to
  that ended channel, and **follows a quick-list re-range into its category** (`_followZapRange`;
  active-source categories only — the cross-source range's per-source sub-ranges are already inside
  the view it launched from), since otherwise the row isn't in the list and selection fell to row 0.
  "Previous channel" is a channel **plus the range it was played from**: recalling one the quick
  list re-ranged away from restores that range with it, rather than being a dead key. It also
  **outlives the session**: the ending controller's `ZapRecall` seeds the next one
  (`_zapRecall`), so fullscreen A → Back → fullscreen B recalls A. The launch range is a snapshot at open time, wrapped **lazily**
  (`zapEntriesOf`) so an unfiltered 250k-channel source costs nothing up front: cross-source
  Favorites contribute their own per-row `SourceConfig`; a search falls back to the whole active
  source minus hidden categories (a search result has no meaningful "next channel"); otherwise the
  visible category, in catalog order; the EPG grid hands over the list it is already showing.
  Detail: docs/player.md "Live zapping".
- **Auto-advance after a film or episode completes is two device-wide settings and one pure
  decision.** "Auto-play the next video" (off-absent) and, when it is on, what to do with an
  already-played next title — "Continue / skip" (default: resume a partly-watched one, skip a
  finished one) or "Start over". The trigger is a clean `completed` on the route's **own** engine,
  so it fires on embedded, the Windows native HWND and Linux's embedded fallback and **not** on
  Android/iOS, whose separate engines own the stream (bailing on `_separateEngineOwnsPlayback`) —
  the same gap the manual Previous/Next pair already has there. The finished title is persisted
  **first** (`savePlaybackPosition(completed: true)`, which marks watched regardless of the last
  polled position and drops the resume row), so its bar and the rail are correct even when nothing
  follows. The loop starts at `_vodIndex ?? session.index`, walks **forward only**, and
  **resolve-first, commit-later** like the manual step; `_advancingVod` stops a re-emitted
  `completed` cascading and `_steppingVod` stops it racing a manual step on the single provider
  connection. The rule is pure (`lib/player/next_video_policy.dart`, `nextVideoActionFor`), with the
  **finished check ordered before the resume check** — a finished title has no resume row by
  construction, so the wrong order would replay it instead of stepping past. **The player's Next
  button runs the same walk** (`firstVodStepIndex`): a manual forward step also steps over a finished
  sibling and resumes a partly-watched one, so the setting is not auto-play-only; Previous stays
  literal. A resumed sibling seeks
  through `_pendingEmbeddedResume` (so embedded + Windows native; the Linux-native mpv process can't
  be reached, same as the manual step). The rail's `onResume` now passes `_movieSiblings` so a film
  started from Continue watching carries a session and can advance too. Pinned by
  `test/next_video_policy_test.dart` and the watched-marks group in `test/persistence_test.dart`;
  detail: docs/player.md "Auto-advance (next film or episode)".

## In-app updates (essentials)

Self-updates from GitHub Releases (`GCHOfficial/iptvs`): shared Dart service
(`update_service.dart`, pure version compare, unit-tested) + keychain prefs (`update_store.dart`)
+ per-platform installer (`update_installer.dart`: Android system installer via FileProvider;
Windows PowerShell swap + `exit(0)`, spawned via `cmd /c start` — `windowsUpdaterLaunch` — not a
bare detached `powershell.exe`, which a GUI parent's exit killed mid-`Wait-Process` before any
work, silently no-opping the update). `update_flow.dart` drives prompt → download →
install; Android persists a verified pending APK, retries it after unknown-source settings, and
offers to resume it after OEM installer/settings detours with repeat cache hash + native
package/signer checks. Dialogs are D-pad-safe (primary action autofocuses; the update dialog traps focus).
Release bodies open with an AI-generated changelog (fail-open Gemini step in release.yml),
rendered by `ReleaseNotesView`. Detail: docs/updates.md.

## Testing notes

- **`flutter test` locally is not the same suite CI runs, and the difference is
  silently reported as "skipped".** `channel_list_focus_test.dart` builds a real preview player, so
  **22 of its 23 tests skip on any machine without libmpv** — which is every Windows dev box. The
  whole Back-ladder and live-focus model therefore runs *only* on CI's Linux runner. A local
  `flutter test` will happily print "All tests passed!" with a hard `assert` failure sitting in
  that suite. Read the `~N` skipped count, not just the pass count, and treat focus/Back-ladder
  changes as unverified until CI says otherwise.
- `test/layout_overflow_test.dart` is the one test that **loads real font assets** (Inter, from
  `android/app/src/main/res/font/`). `flutter_test`'s default font lays every line out at exactly
  `1.0 × fontSize`, so any bug that depends on real line metrics — the whole class of fixed-extent
  row/tile overflows — is invisible to every other test in the suite. Sweep window sizes *and*
  text scales there, and assert `tester.takeException()` is null.
- Mostly pure-logic / persistence unit tests; use `DemoSource` or a small fake `Source` rather
  than hitting the network. Real widget tests exist for `TvTextField`, focus/Back-ladder
  behavior, the EPG grid, and the update dialog — keep them green when touching those areas.
- **A test must never kill a process by image name.** `windows_update_script_test.dart` used
  `taskkill /F /IM iptvs.exe` to clean up the payload its updater script launched; that also
  matched the *installed* app in the user's session — the window vanished mid-playback with exit
  code 1 and no crash report, every time the suite ran. Scope a kill by executable path (see
  `_killStagedPayload`) and never by `IMAGENAME`. The same rule applies to any helper script a
  test writes.
- The data layer is well covered: Stalker series/episode parsing, Xtream mapping & paging, XMLTV,
  redaction, metadata config, source-hint language detection (`widget_test.dart` — mostly logic
  tests despite the name); redaction + DB migrations + repository cache behaviour (`net_test.dart`,
  `persistence_test.dart`).
- Migration coverage: `released_schema_fixtures_test.dart` pins every publicly shipped upgrade
  path (v8–v11 → current: schema parity with fresh install, seeded-data survival, stable second
  open); `persistence_test.dart` keeps the v1→current chain and the v7→8 `external_metadata`
  repair as regression tests. **Known gap:** the v3→7 ALTER/`media_page_state` rebuild branches
  are uncovered — dev-era paths outside the supported claim, worth tests only if they change.
- Kotlin has a small plain-JUnit harness (`android/app/src/test/kotlin/` — `PlayerBackPolicyTest`,
  `ReconnectPolicyTest`, `LiveResolveTest`; run via `./gradlew :app:testDevelopmentDebugUnitTest`)
  for pure logic
  extracted from the native player. `integration_test/player_soak_test.dart` is owner-run on real
  hardware only (see docs/player.md) — plain `flutter test` doesn't collect it.
- The Linux native OSD has its own harness, in Lua: `linux/mpv/overlay_layout_test.lua` stubs the
  three mpv modules `iptvs_overlay.lua` requires, renders a frame per scenario and asserts on the
  emitted ASS events (row order, badge order, the live strip clearing the transport row). Run it with
  `lua linux/mpv/overlay_layout_test.lua` — mpv's dialect is 5.1, and CI runs it plus `luac5.1 -p`.
  Nothing else in the suite executes that script: it only renders on Wayland+HDR. It also covers the
  zap banner (`draw_zap_banner`/`draw_channel_identity_row`) and the key policy
  (`zap_key_command`) and the quick list (`draw_quick_list`, its 40-row slice), exercised through a test-only seam the module exports rather than by
  simulating real mpv key dispatch.
- Credential-shaped test fixtures (`username=u&password=p` in URL literals) trip GitGuardian on
  every PR that adds one — it's a false positive to dismiss in their dashboard, or avoid the
  literal `username=…&password=…` pattern when the parser under test doesn't need it.
