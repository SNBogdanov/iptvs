package com.gchofficial.iptvs.player

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.Locale

/** A selectable row in one of the player's list-menus (audio / subtitles / speed). */
data class TrackOption(val id: String, val label: String)

/** A live EPG programme snapshot (now or next), captured at play time. */
data class EpgEntry(
    val title: String,
    val startMs: Long,
    val stopMs: Long,
    val description: String? = null,
) {
    /** Fraction elapsed at [atMs] within [startMs]..[stopMs], clamped to 0..1. */
    fun progressAt(atMs: Long): Float {
        val span = (stopMs - startMs).coerceAtLeast(1L)
        return ((atMs - startMs).toFloat() / span).coerceIn(0f, 1f)
    }
}

/** Which list-menu, if any, is currently open. Mirrors the Windows single-menu model. */
enum class PlayerMenu { None, Audio, Subtitles, Speed, Aspect }

/**
 * Aspect/zoom modes, cycled by the aspect button — the same set, in the same
 * order, on every surface (Windows GDI, the shared Flutter overlay, the Linux
 * Lua OSD and iOS), because the label is just text those surfaces render and
 * the sequence is what a user learns.
 *
 * [Fill] and [Stretch] are different things and the distinction is the whole
 * reason both exist. `Fill` **crops** to fill while keeping the picture's
 * shape; `Stretch` **distorts** to fill and keeps every pixel. Neither is
 * strictly better: on a 20:9 handset, 16:9 content loses about a fifth of its
 * width to `Fill`, and 4:3 content loses far more — which is why a user who
 * wants the whole frame on screen asks for "stretch" and is not served by a
 * zoom.
 */
enum class AspectMode(val label: String) {
    Fit("Fit"),
    Fill("Fill"),
    Stretch("Stretch"),
    Ratio16x9("16:9"),
    Ratio4x3("4:3"),
}

/**
 * What a double tap on the picture does (Settings → "Double tap on the
 * picture"), seeded from `EXTRA_DOUBLE_TAP`.
 *
 * The halves are fixed: left goes back/previous, right forward/next. Only the
 * *action* is a preference, because the two serve different viewers — a film
 * watcher expects a seek, someone zapping expects the next channel. The wire
 * names match `DoubleTapAction.storageValue` in
 * `lib/player/double_tap_action.dart`.
 */
enum class DoubleTapAction(val wire: String) {
    PreviousNext("prev_next"),
    Seek("seek");

    companion object {
        fun fromWire(value: String?): DoubleTapAction =
            entries.firstOrNull { it.wire == value } ?: PreviousNext
    }
}

/**
 * How long the zap banner stays up after a press, before it fades.
 *
 * Long enough to read a channel name and its now/next after a single press,
 * short enough not to sit over the picture once the user has stopped zapping.
 * A half-typed number or a transient note keeps it up regardless
 * ([PlayerUiState.showZapBanner]).
 */
const val ZAP_BANNER_VISIBLE_MS = 3_000L

/**
 * How long the swipe level panel stays up after the last change.
 *
 * Shorter than the banner's: the panel is feedback for a gesture the user is
 * still performing, not information to read once they stop. Long enough to
 * confirm the final level after the finger lifts.
 */
const val LEVEL_PANEL_VISIBLE_MS = 1_200L

/** Which level the picture's panel is showing. */
enum class LevelPanelKind { Volume, Brightness }

/** Sentinel id for the "Off" subtitle option. */
const val SUBTITLE_OFF_ID = "off"

/** Playback speeds offered in the speed menu (VOD only) — mirrors Windows. */
val SPEED_OPTIONS = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f)

/**
 * Observable state backing the Compose control overlay. The Activity owns one
 * instance and mutates it from ExoPlayer's `Player.Listener`; the overlay reads
 * it and recomposes. Kept deliberately UI-shaped (labels, ids) so the Compose
 * layer stays free of ExoPlayer types.
 */
@Stable
class PlayerUiState(
    title: String,
    isLive: Boolean,
    sourceName: String? = null,
    isTv: Boolean = false,
    epgNow: EpgEntry? = null,
    epgNext: EpgEntry? = null,
) {
    // Presentation fields are mutable (not constructor vals) because a state can
    // outlive its first host: the shared preview engine's state is created
    // "faceless" (no title/EPG) and adopted by the fullscreen Activity, which
    // fills these in from its Intent extras. All observable for Compose.
    var title by mutableStateOf(title)
    var isLive by mutableStateOf(isLive)

    /** Active source's display name, shown as a top-bar badge. */
    var sourceName by mutableStateOf(sourceName)

    /** True on Android TV (drives TV-only geometry and the dated clock format). */
    var isTv by mutableStateOf(isTv)

    /**
     * Whether the overlay draws its wall clock (Settings → "Clock in the
     * player"), seeded from `EXTRA_SHOW_CLOCK` on the open Intent.
     *
     * **Not gated on [isTv] any more.** The badge used to be TV-only on the
     * reasoning that a phone already shows the clock in its status bar — but the
     * player runs immersive, so the status bar is gone exactly while a clock is
     * wanted, and "Clock in the player" silently did nothing on a phone. The
     * shared Flutter overlay has always drawn it on every device, with a bare
     * `HH:mm` off TV. What [isTv] still decides is the *format* — dated with a
     * weekday on a TV, `HH:mm` on a phone.
     */
    var showClock by mutableStateOf(true)
    /**
     * Whether the VOD scrubber draws its position/duration text (Settings →
     * "Playback time in the player"), seeded from `EXTRA_SHOW_TIMES`.
     *
     * Hides the two labels and keeps the slider, matching the Windows GDI
     * overlay and iOS: the bar stays draggable, so this costs an at-a-glance
     * position rather than the ability to seek. Live has no scrubber, so this
     * has nothing to answer there. Since the persistent HUD landed it also
     * gates the bottom-right readout drawn while the chrome is hidden.
     */
    var showPlaybackTimes by mutableStateOf(true)

    /**
     * Whether the overlay draws the channel/title name in the top bar and as the
     * top-left HUD pill while the chrome is hidden (Settings → "Channel name in
     * the player"), seeded from `EXTRA_SHOW_CHANNEL_NAME`.
     *
     * Defaults to true: the name is what the bar has always drawn, so only an
     * explicit `false` takes it away.
     */
    var showChannelName by mutableStateOf(true)

    /**
     * Which optional controls the control row draws, seeded from
     * `EXTRA_HIDDEN_CONTROLS` (Settings → "Player controls").
     *
     * All default to true, so an older Dart build that sends no list draws
     * exactly the chrome every install has always had. Play/pause has no flag:
     * it is the one control whose absence would leave nothing to press (and the
     * overlay's initial focus would have nowhere to go).
     */
    var showsPreviousNext by mutableStateOf(true)
    var showsSeek10 by mutableStateOf(true)
    var showsMute by mutableStateOf(true)
    var showsVolume by mutableStateOf(true)
    var showsQuickList by mutableStateOf(true)

    /**
     * The **"TV guide" button** in a live session. One of the optional controls
     * above, unlike the 1.0.5 build that had a switch of its own — that switch
     * hid the button only here, and the button is now listed with the rest of
     * the row's buttons because that is where a user looks for it.
     */
    var showsGuide by mutableStateOf(true)

    var showsFavorite by mutableStateOf(true)
    var showsSubtitles by mutableStateOf(true)
    var showsAspect by mutableStateOf(true)
    var showsPip by mutableStateOf(true)
    var showsInfo by mutableStateOf(true)

    /**
     * What a double tap on the picture does, seeded from `EXTRA_DOUBLE_TAP`.
     *
     * Absent reads as [DoubleTapAction.PreviousNext] — the default, and the only
     * one of the two that has something to do on live as well as on titles.
     */
    var doubleTapAction by mutableStateOf(DoubleTapAction.PreviousNext)

    /**
     * How far the ±seek buttons and a seek double tap move a title, in seconds
     * (Settings → "VOD seek step", `EXTRA_SEEK_STEP`).
     *
     * 10 by default, which is the step this overlay hard-coded before the
     * preference existed, so an absent extra keeps the old behaviour.
     */
    var seekStepSeconds by mutableStateOf(10)

    /** Live EPG now/next snapshot; null for VOD. */
    var epgNow by mutableStateOf(epgNow)
    var epgNext by mutableStateOf(epgNext)

    var isPlaying by mutableStateOf(false)
    var isBuffering by mutableStateOf(true)
    var ended by mutableStateOf(false)

    // True while the live reconnect watchdog is re-establishing a dropped stream.
    var reconnecting by mutableStateOf(false)

    var positionMs by mutableStateOf(0L)
    var durationMs by mutableStateOf(0L)
    var bufferedMs by mutableStateOf(0L)

    /**
     * The length the **store** knows for this title (the saved position's
     * duration), drawn until the engine reports one of its own.
     *
     * Opening a partly-watched film applies the saved position immediately, so
     * without this the scrubber had a position and no total: reported as
     * "the progress is drawn as 2 minutes out of 0". A provider stream that
     * never reports a duration left the whole session without one. 0 = unknown.
     */
    var knownDurationMs by mutableStateOf(0L)

    /**
     * The total the chrome draws: the engine's own the moment it arrives,
     * otherwise what the store already knew. Everything that needs a duration
     * (the scrubber, its labels, the times pill) reads this, never [durationMs].
     */
    val playbackDurationMs: Long
        get() = if (durationMs > 0L) durationMs else knownDurationMs

    var volume by mutableStateOf(1f) // 0..1
    var muted by mutableStateOf(false)

    /**
     * Last non-zero level. `volume` drops to 0 on mute, so this is what an
     * unmute restores and what the close result reports to Dart while muted.
     */
    var audibleVolume by mutableStateOf(1f)
    var speed by mutableStateOf(1.0f)

    // Fill, matching every other surface (Dart `_aspectModeIndex`, Swift
    // `.fill`). Crops to fill rather than letterboxing — identical to Fit
    // whenever the picture and the screen share a shape, which is most viewing.
    var aspect by mutableStateOf(AspectMode.Fill)

    /**
     * Whether [aspect] is this channel's own pin (from the long-press menu)
     * rather than the device-wide mode. Drives the menu's checkmark: a pinned
     * channel checks its mode, an unpinned one checks "Use global".
     */
    var aspectPinned by mutableStateOf(false)

    // Live-edge sync: true while at the live edge, false once the user has paused
    // (and thus fallen behind). Drives the grey LIVE badge + the go-to-live button.
    var liveSynced by mutableStateOf(true)

    // Favorite toggle (live channels only). `canFavorite` gates the overlay star
    // button; `isFavorite` is its current state. The Dart host owns the store —
    // it seeds the initial value via an Intent extra and reads the final value
    // back on exit (see HdrPlayerActivity.finish), so the channel list reflects
    // the toggle on return without a live method channel from this Activity.
    var canFavorite by mutableStateOf(false)
    var isFavorite by mutableStateOf(false)

    /**
     * Whether this route has a `LiveZapController` behind it.
     *
     * Seeded from `EXTRA_ZAP_ENABLED` on the open Intent (Dart's
     * `zapEnabled`), which is constant for the life of a route: the
     * controller either exists at `PlayerScreen` construction or it never
     * does. It is the Android twin of the Windows overlay's
     * `NativeControlState.zap_enabled`, and it exists for the same reason —
     * a live route opened *without* a controller (the EPG grid's own play
     * path) has Dart decline every zap command, so an affordance offered
     * there would simply do nothing.
     *
     * Only the quick-list button reads it today; [ZapKeyPolicy] deliberately
     * does not, so the key ring's behaviour is unchanged.
     */
    var canZap by mutableStateOf(false)

    /**
     * Whether the control row offers the quick-list opener.
     *
     * Pointer and mouse users have no other way in: Left and `GUIDE` are the
     * remote's route to the list, and neither exists on a touchscreen.
     */
    val showQuickListButton: Boolean get() = isLive && canZap && !inPip

    var audioTracks by mutableStateOf<List<TrackOption>>(emptyList())
    var selectedAudioId by mutableStateOf<String?>(null)
    var subtitleTracks by mutableStateOf<List<TrackOption>>(emptyList())
    var selectedSubtitleId by mutableStateOf<String?>(SUBTITLE_OFF_ID)

    // Stream-info readout (resolution / fps / HDR / codecs).
    var videoWidth by mutableStateOf(0)
    var videoHeight by mutableStateOf(0)

    /**
     * Coded pixel aspect ratio (**SAR**), 1 = square pixels.
     *
     * Anamorphic SD is the reason it exists: a 16:9 channel is often coded
     * 720×576 with SAR 16:11, so `videoWidth / videoHeight` (1.25) is **not**
     * the shape of the picture (1.78). Dividing the coded size directly was the
     * "PiP is shown in 4:3" report — the PiP window took 720:576 while the
     * picture inside was 16:9, so it letterboxed, and the fullscreen frame was
     * squashed the same way until Fill's crop hid part of it.
     */
    var videoSar by mutableStateOf(1f)

    /**
     * Display aspect ratio (width / height) of the picture, SAR-corrected;
     * 0 while nothing is known. Every aspect decision reads this, never the raw
     * coded size.
     */
    val videoAspectRatio: Float
        get() {
            if (videoWidth <= 0 || videoHeight <= 0) return 0f
            val sar = if (videoSar > 0f) videoSar else 1f
            return videoWidth * sar / videoHeight
        }

    var fps by mutableStateOf(0f)
    var dynamicRange by mutableStateOf("") // already-formatted label, e.g. "HDR10 · PQ"
    var videoCodec by mutableStateOf("")
    var audioCodec by mutableStateOf("")
    var audioChannels by mutableStateOf(0)

    // ── Live zapping (see `lib/player/live_zap_controller.dart`) ─────────────
    //
    // Pushed from Dart on `setZapBanner`. Dart owns the channel list and the
    // cursor; these fields are presentation only, and none of them decides
    // anything about playback.

    /** The cursor channel's provider number, when it has one. */
    var channelNumber by mutableStateOf<Int?>(null)

    /** The cursor channel's name — ahead of [title] while a zap is settling. */
    var channelName by mutableStateOf<String?>(null)

    /** Half-typed channel number, shown as a digit readout. */
    var digitBuffer by mutableStateOf("")

    /** Transient note ("No channel 123", a failed zap). */
    var zapMessage by mutableStateOf<String?>(null)

    /** 1-based cursor position in the zap range, and its size. */
    var zapPosition by mutableStateOf(0)
    var zapTotal by mutableStateOf(0)

    /** True while Dart is stopping/resolving/opening the settled channel. */
    var zapSettling by mutableStateOf(false)

    /**
     * Whether the zap banner is on screen. Set true by each `setZapBanner`
     * push and cleared by the overlay's own timer
     * ([ZAP_BANNER_VISIBLE_MS]) — **not** by [controlsVisible], because the
     * banner is the only acknowledgement a keypress gets while the chrome is
     * hidden, which is exactly when zapping is used.
     */
    var zapBannerVisible by mutableStateOf(false)

    /**
     * When the last banner push arrived. Keys the overlay's auto-hide effect,
     * so each new press restarts the timer rather than stacking timers.
     */
    var zapBannerAtMs by mutableStateOf(0L)

    /**
     * The quick list, as last pushed by Dart on `setQuickList`.
     *
     * Presentation only, like the banner fields above: Dart owns the list, the
     * cursor and the mode stack, and this is the parsed window it sent
     * ([QuickListState]). Starts [QuickListState.closed], and a push with
     * `open:false` puts it back there — a closed list is still pushed, so this
     * can never be left drawing one.
     */
    var quickList by mutableStateOf(QuickListState.closed)

    /** Whether the quick-list panel is on screen. */
    val showQuickList: Boolean get() = quickList.open && !inPip

    /**
     * The banner is drawn whenever there is something to acknowledge. A
     * half-typed number and a transient note outlive the plain banner timer
     * on purpose: both are mid-interaction states, and hiding them would take
     * the feedback away while the user is still typing.
     *
     * **The banner yields to the quick list.** Both describe the cursor's
     * channel and both sit in the lower-left, so drawn together they would
     * print it twice from two cursors. Dart already suppresses the banner
     * while the list is open; holding the same rule here keeps the two from
     * disagreeing across a frame of wire latency.
     */
    val showZapBanner: Boolean
        get() = isLive &&
            !inPip &&
            !quickList.open &&
            (zapBannerVisible || digitBuffer.isNotEmpty() || zapMessage != null)

    /**
     * Whether the bottom bar should draw the identity run.
     *
     * Only when it says something the top bar's title does not: a channel
     * number, a half-typed number, or a transient note. A session that never
     * zaps therefore renders byte-identically to before — nothing sets
     * [channelNumber] until Dart pushes a banner, which it does only on a
     * cursor move.
     */
    val showsChannelIdentity: Boolean
        get() = isLive &&
            (channelNumber != null || digitBuffer.isNotEmpty() || zapMessage != null)

    /** `12 · BBC One`, or just the name when the provider gave no number. */
    fun channelIdentityLabel(): String? {
        val name = channelName?.trim().orEmpty().ifEmpty { title.trim() }
        if (name.isEmpty()) return null
        val number = channelNumber
        return if (number != null) "$number · $name" else name
    }

    var openMenu by mutableStateOf(PlayerMenu.None)
    var infoOpen by mutableStateOf(false)
    var controlsVisible by mutableStateOf(true)

    /** In Android picture-in-picture: the overlay hides all chrome (video only). */
    var inPip by mutableStateOf(false)

    /**
     * Whether the previous/next transport pair is meaningful on this route:
     * live zapping or VOD stepping, decided by Dart (`stepEnabled` on the open
     * payload). Fails closed - an older Dart build draws no pair.
     */
    var stepEnabled by mutableStateOf(false)

    /** Live zap modes, pushed by Dart (`setZapModes`): the overflow menu's checkmarks. */
    var randomZapping by mutableStateOf(false)
    var autoSwitchEnabled by mutableStateOf(false)

    /**
     * The auto-switch pace, in seconds, and the ladder it was chosen from.
     *
     * Both are pushed by Dart, because `ChannelDwell` is Dart's enum and the
     * ladder's bounds are its decision (a period below the zap settle time
     * cannot work). This side only draws the long-press menu from it and sends
     * the chosen number back as `zap:dwell:<seconds>`.
     */
    var dwellSeconds by mutableStateOf(10)
    var dwellOptions by mutableStateOf(listOf(5, 10, 15, 20, 30, 60))

    /**
     * The pace menu, opened by a **long press** on the auto-switch button.
     *
     * A tap still just toggles the mode: the long press is where the number
     * lives, and it costs no extra control on a cluster that is already full.
     */
    var dwellMenuOpen by mutableStateOf(false)

    /**
     * When the pace menu opened ([android.os.SystemClock.elapsedRealtime]).
     *
     * A hold that opens a panel can also deliver a click at the release point —
     * on a television the pointer often lands where the menu just appeared — and
     * that click selected a row and closed the menu in the same instant. Selections
     * this soon after opening are ignored.
     */
    var dwellMenuOpenedAtMs by mutableStateOf(0L)

    /**
     * "Landscape locked" when true: the Activity asks for
     * `SCREEN_ORIENTATION_SENSOR_LANDSCAPE`, i.e. landscape only, with the
     * **sensor** choosing which of the two sides is up. False follows the
     * device in every orientation (the manifest's `fullSensor`).
     */
    var orientationLocked by mutableStateOf(false)

    /**
     * True when the **mute button** silenced this session, as opposed to the
     * level simply sitting at the swipe's floor.
     *
     * The engine couples the two (a zero volume *is* muted), so without this
     * flag the gesture could not tell "the user pressed mute" from "the user
     * swiped all the way down" — and the second case must stay adjustable,
     * because the swipe is a level control and never a mute. Set by the mute
     * button's own callback; cleared by it on unmute **and by any level the
     * user sets** (the volume slider or the swipe), because raising the level
     * is itself an unmute and must not leave the gesture gated behind it.
     */
    var mutedByButton by mutableStateOf(false)

    /**
     * The level panel the picture is showing, and at what value.
     *
     * One pair of fields for both gestures: volume and brightness differ in the
     * icon, the side and what the value is written to, not in how the feedback
     * behaves — and a single panel means the two can never be up at once with
     * two countdowns racing each other. `null` is "hidden".
     *
     * Keyed on a monotonic timestamp rather than a boolean flag so each swipe
     * restarts the hide countdown instead of stacking timers: a second swipe as
     * the panel is fading must keep it up, not leave it disappearing under the
     * finger. Deliberately independent of `controlsVisible` — the gesture is used
     * with the chrome down, which is when a viewer adjusts the sound or the
     * picture.
     */
    var levelPanelKind by mutableStateOf<LevelPanelKind?>(null)
    var levelPanelValue by mutableStateOf(0f)
    var levelPanelAtMs by mutableStateOf(0L)

    /**
     * Which side of the picture owns the **volume** swipe; the other side owns
     * brightness. Pushed by Dart on `open` (Settings → "Volume and brightness
     * swipes"), default volume left.
     */
    var volumeSwipeOnLeft by mutableStateOf(true)

    /**
     * The brightness this session has asked for (0..1), for the panel's readout.
     * The window attribute is the truth; this mirrors it so Compose can draw the
     * level without reading the window from a composable.
     */
    var brightness by mutableStateOf(0.5f)

    /**
     * "Go to live" is being held: the stream is playing at catch-up speed to
     * reach the live edge. Drawn by the chip's label, so a raised speed is
     * visible rather than a mystery.
     */
    var catchingUp by mutableStateOf(false)

    /** Whether this device can meaningfully lock its orientation at all. False on
     * a TV (no accelerometer): the chrome would otherwise draw a rotation button
     * that can never change anything.
     */
    var supportsOrientationLock by mutableStateOf(false)

    /** Whether the device supports PiP at all — gates the manual "Enter PiP" button. */
    var supportsPip by mutableStateOf(false)

    // Set when the stream carries a video track the device can't decode (e.g.
    // Dolby Vision Profile 5 on non-DV hardware): audio plays but there's no
    // picture, so we surface why instead of leaving a blank/artwork screen.
    var videoUnsupported by mutableStateOf(false)
    var videoUnsupportedReason by mutableStateOf("")

    /** Controls must stay pinned (no auto-hide) while a menu or the info panel is open. */
    val pinned: Boolean
        get() =
            openMenu != PlayerMenu.None ||
                infoOpen ||
                dwellMenuOpen ||
                // A **held** "Go to live" is the same kind of state: the user is
                // pressing this very control, and the chrome hiding under their
                // finger took the button away mid-hold ("кнопка исчезает, когда
                // держишь").
                catchingUp

    /** Audio button only when there's a real choice to make. */
    val showAudioButton: Boolean get() = audioTracks.size > 1
    /** Subtitle button only when there's at least one subtitle track to enable. */
    val showSubtitleButton: Boolean get() = subtitleTracks.any { it.id != SUBTITLE_OFF_ID }
    /** Speed / scrubber / ±10s are VOD-only. */
    val showSpeedButton: Boolean get() = !isLive

    /** Compact resolution badge for the top bar (matches Windows `ResolutionBadge`). */
    fun resolutionBadge(): String? {
        val h = videoHeight
        val w = videoWidth
        if (h <= 0 || w <= 0) return null
        return when {
            h >= 2000 || w >= 3500 -> "4K"
            h >= 1400 || w >= 2400 -> "1440p"
            h >= 1000 || w >= 1800 -> "1080p"
            h >= 700 || w >= 1200 -> "720p"
            else -> "SD"
        }
    }

    /** Compact HDR badge for the top bar (matches Windows `HdrBadge`); null when SDR/unknown. */
    fun hdrBadge(): String? = when {
        dynamicRange.contains("Dolby", ignoreCase = true) -> "DV"
        dynamicRange.contains("HDR10+") -> "HDR10+"
        dynamicRange.contains("HDR10") -> "HDR10"
        dynamicRange.contains("HLG") -> "HLG"
        dynamicRange.startsWith("HDR") -> "HDR"
        else -> null
    }

    /** Compact frame-rate badge for the top bar, e.g. "50fps" / "23.976fps"; null when unknown. */
    fun fpsBadge(): String? {
        if (fps <= 0f) return null
        val rounded = Math.round(fps * 1000f) / 1000f
        val n = if (rounded == rounded.toLong().toFloat()) {
            rounded.toLong().toString()
        } else {
            String.format(Locale.ROOT, "%.3f", rounded).trimEnd('0').trimEnd('.')
        }
        return "${n}fps"
    }

    /** Short source-name badge, truncated so a long provider label can't crowd the bar. */
    fun sourceBadge(): String? {
        val name = sourceName?.trim().orEmpty()
        if (name.isEmpty()) return null
        return if (name.length > 20) name.take(19) + "…" else name
    }

    fun speedLabel(): String {
        val r = speed
        return if (r == r.toLong().toFloat()) "${r.toLong()}×" else "${r}×".replace(".0×", "×")
    }
}
