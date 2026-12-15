#include "flutter_window.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <ctime>
#include <cstdint>
#include <iterator>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#include <wingdi.h>
#pragma comment(lib, "Msimg32.lib")

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <windowsx.h>

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "ole32.lib")

// Windows 11 per-window border colour (SDK 10.0.22000+). Defined locally so an
// older SDK still compiles; the call simply no-ops on older Windows.
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_COLOR_NONE
#define DWMWA_COLOR_NONE 0xFFFFFFFE
#endif
#ifndef DWMWA_COLOR_DEFAULT
#define DWMWA_COLOR_DEFAULT 0xFFFFFFFF
#endif

#include "flutter/generated_plugin_registrant.h"
#include "player_back_policy.h"
#include "resource.h"
#include "zap_key_policy.h"
#include "zap_quick_list_state.h"

// The zap key policy mirrors its virtual-key codes rather than including
// <windows.h>, so it can be read (and, if this runner ever grows a C++ test
// harness, exercised) without a Win32 toolchain. These are the ZapKeyPolicyTest
// equivalent: a typo in the mirror fails the build instead of shipping a key
// that silently means nothing.
static_assert(iptvs::kZapVkBack == VK_BACK, "VK_BACK mirror");
static_assert(iptvs::kZapVkReturn == VK_RETURN, "VK_RETURN mirror");
static_assert(iptvs::kZapVkEscape == VK_ESCAPE, "VK_ESCAPE mirror");
static_assert(iptvs::kZapVkPrior == VK_PRIOR, "VK_PRIOR mirror");
static_assert(iptvs::kZapVkNext == VK_NEXT, "VK_NEXT mirror");
static_assert(iptvs::kZapVkLeft == VK_LEFT, "VK_LEFT mirror");
static_assert(iptvs::kZapVkUp == VK_UP, "VK_UP mirror");
static_assert(iptvs::kZapVkRight == VK_RIGHT, "VK_RIGHT mirror");
static_assert(iptvs::kZapVkDown == VK_DOWN, "VK_DOWN mirror");
static_assert(iptvs::kZapVkSelect == VK_SELECT, "VK_SELECT mirror");
static_assert(iptvs::kZapVkDigit0 == '0', "digit-0 mirror");
static_assert(iptvs::kZapVkDigit9 == '9', "digit-9 mirror");
static_assert(iptvs::kZapVkNumpad0 == VK_NUMPAD0, "VK_NUMPAD0 mirror");
static_assert(iptvs::kZapVkNumpad9 == VK_NUMPAD9, "VK_NUMPAD9 mirror");
// The quick list's guide key is a plain letter, not a `VK_*`: Win32 has no
// virtual-key code for a remote's GUIDE at all (see kZapVkGuide). Asserted
// here anyway, so the mirror is checked the same way as the rest.
static_assert(iptvs::kZapVkGuide == 'G', "guide-key mirror");

FlutterWindow::FlutterWindow(const flutter::DartProject &project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

namespace {

// Native GDI overlay strings follow the Windows display language (the same
// source the clock badge reads through the OS regional APIs). The Flutter UI's
// own Language setting cannot reach the runner without a new channel, so
// System is what the native surfaces honour.
bool UiRussian() {
  static const bool russian = []() {
    return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_RUSSIAN;
  }();
  return russian;
}

std::wstring Tr(const wchar_t* en, const wchar_t* ru) {
  return UiRussian() ? std::wstring(ru) : std::wstring(en);
}

std::wstring LocalizedAspectLabel(const std::wstring& label) {
  if (label.empty() || label == L"Fit") return Tr(L"Fit", L"По размеру");
  if (label == L"Fill") return Tr(L"Fill", L"Заполнить");
  if (label == L"Stretch") return Tr(L"Stretch", L"Растянуть");
  return label;
}

constexpr const wchar_t kNativeVideoSurfaceClassName[] =
    L"IPTVS_NATIVE_VIDEO_SURFACE";
constexpr const wchar_t kNativeControlsClassName[] =
    L"IPTVS_NATIVE_VIDEO_CONTROLS";
constexpr const char kNativeHdrPlayerChannel[] = "iptvs/native_hdr_player";
constexpr const char kTrayChannel[] = "iptvs/tray";
// The user's regional date/time format, asked for once by the Dart overlay
// (`clock_format.dart`) so its clock badge reads the same as the GDI one this
// file draws. One source - the machine's own settings - for two surfaces.
constexpr const char kClockChannel[] = "iptvs/clock";
// Defined next to ApplyWindowPlacement below; declared here because
// RestoreFromTray uses the same monitor-clamped placement path.
bool ApplyFramePlacement(HWND hwnd, const RECT& wanted, bool maximized);
constexpr UINT kNativeVideoSurfaceInputMessage = WM_APP + 0x4D;
constexpr UINT kNativeControlCommandMessage = WM_APP + 0x4E;
constexpr UINT kNativeControlsLayoutMessage = WM_APP + 0x4F;
// Asks the root window to begin a captured mini-player drag (posted by the
// native video surface; the embedded surface calls `beginWindowDrag`).
//
// **A distinct id from the tray callback**: both used `WM_APP + 0x50`, and the
// tray branch is handled before the message switch, so every native-surface
// drag request was swallowed by the tray handler and the mini window could not
// be dragged by its picture at all. That is the "PiP does not drag" report.
constexpr UINT kMiniDragStartMessage = WM_APP + 0x51;
// Applies a topmost-state change on the next message-loop turn. `setAlwaysOnTop`
// used to call SetWindowPos synchronously from the platform-channel callback,
// which runs inside the engine's window-procedure dispatch; a dump of a hung
// instance showed the UI thread blocked in NtUserSetWindowPos there, so the
// window-manager call is deferred to this posted message instead.
constexpr UINT kApplyAlwaysOnTopMessage = WM_APP + 0x52;

constexpr UINT_PTR kNativeControlsHideTimer = 0x5031;
constexpr UINT_PTR kNativeVideoResyncTimer = 0x5032;
constexpr UINT_PTR kNativeZapBannerTimer = 0x5033;
// A press on the auto-switch (bolt) button held this long is the **pace menu**,
// not a toggle. Android's long-press threshold is the same 500 ms, so the two
// surfaces ask for the same gesture; short enough that a deliberate hold feels
// immediate and long enough that a click never turns into a menu.
constexpr UINT_PTR kNativeZapHoldTimer = 0x5034;
constexpr UINT kNativeZapHoldMs = 500;
// System tray icon (docs/player.md "Windows tray icon"): the shell-notification
// callback message and the popup menu's command ids. uID and callback message
// must match between NIM_ADD and NIM_DELETE, hence named constants rather than
// literals scattered across two sites.
constexpr UINT kTrayCallbackMessage = WM_APP + 0x50;
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuShowHide = 0x5141;
constexpr UINT kTrayMenuExit = 0x5142;
// How long the zap banner stays up after a press. Mirrors Kotlin
// `ZAP_BANNER_VISIBLE_MS` and the Lua OSD's `ZAP_BANNER_VISIBLE_S`: long
// enough to read a channel name and its now/next after a single press, short
// enough not to sit over the picture once the user has stopped zapping. A
// half-typed number or a transient note outlives it (see ZapBannerShown).
constexpr UINT kNativeZapBannerVisibleMs = 3000;
// Verification passes after a discrete window transition (fullscreen /
// mini-player). The immediate resync in ResizeNativeVideoSurface covers the
// common case; these re-checks catch an mpv VO window that is (re)created
// moments *after* the transition — chiefly the HDR embedded→native
// escalation, which hot-swaps `wid`/`vo` on an already-playing player.
constexpr UINT kNativeVideoResyncIntervalMs = 250;
constexpr int kNativeVideoResyncPasses = 4;
constexpr int kNativeTopControlsHeight = 64;
// Additional height the top bar takes when it draws the VOD description block
// below the title: two lines of 13 px text plus a little padding. The title,
// back button and badges stay anchored to the ordinary 64 px band, so this only
// ever extends the bar downward.
constexpr int kNativeDescriptionBlockHeight = 44;
// Lines of the description block the ellipsizer will fill before it truncates.
constexpr int kNativeDescriptionMaxLines = 2;
// The bottom bar is a single row for live (no scrubber) and two rows for VOD
// (scrubber row + control row).
constexpr int kNativeBottomControlsHeightLive = 90;
constexpr int kNativeBottomControlsHeightVod = 116;
// Live with an EPG snapshot gets a taller bar: a programme row (title + progress
// + next) sits where the VOD scrubber would be.
constexpr int kNativeBottomControlsHeightLiveEpg = 152;
// Picture-in-picture / mini-player chrome: one compact transport row, no top
// bar and no scrubber (see ComputeBottomLayout's mini branch).
constexpr int kNativeBottomControlsHeightMini = 64;
// The live EPG strip's own height, from its top edge to the bottom of the
// "Next ·" line. The one number both the bottom bar and the zap banner lay
// their copy of the strip out against (DrawLiveEpgStrip).
constexpr int kNativeEpgStripHeight = 54;
// The channel-identity run ("12 · BBC One"), drawn above the strip. 26 px is
// Kotlin's `ChannelIdentityRow` and the Lua OSD's `IDENTITY_ROW_PX`.
constexpr int kNativeIdentityRowHeight = 28;
// Gap between the identity run and the strip below it (Compose's
// `Spacer(10.dp)`).
constexpr int kNativeIdentityRowGap = 10;
constexpr int kNativeMenuWidth = 300;
constexpr int kNativeMenuHeaderHeight = 36;
constexpr int kNativeMenuRowHeight = 40;
// The list menus (audio/subtitle/speed) show this many rows before scrolling.
// The speed menu carries exactly six entries (0.5x..2.0x), so a cap below six
// forced its last row behind the scrollbar — the "all rows, no scroll" report.
constexpr int kNativeMenuMaxRows = 6;
constexpr int kNativeMenuPadding = 10;
constexpr int kNativeControlsKindOverlay = 0;
#ifndef NDEBUG
// Debug-only native resource counters, surfaced via the "debugCounters"
// method on kNativeHdrPlayerChannel. Touched only from the platform/UI
// thread (all FlutterWindow methods run there), so plain ints are fine.
int g_debug_surface_count = 0;
int g_debug_overlay_count = 0;
// Counts the cached overlay back-buffer DIB/DC pair (0 or 1). Surfaced via
// debugCounters as "windowsOverlayDibs"; the lifecycle soak asserts it returns
// to 0 after the overlay is destroyed (ReleaseOverlayBackBuffer, called from
// DestroyNativeControls). Not folded into windowsOverlays because that counts
// windows, not the paint-time back-buffer.
int g_debug_overlay_dib_count = 0;
#endif

// Cached back-buffer for the layered controls overlay. The overlay is a
// full-window layered window, but only the top/bottom bars (+ any open
// menu/info panel) are ever drawn or visible (the rest is clipped away by the
// window region). Previously every WM_PAINT allocated a fresh full-window ARGB
// DIB, ZeroMemory'd it, and UpdateLayeredWindow'd the whole surface — a ~33 MB
// alloc + memset + composite per paint at 4K, several times a second while the
// overlay is up (and pinned visible through a reconnect). This caches the DIB +
// memory DC and reuses them across paints, recreating only when the client size
// changes; each paint clears and re-composites just the union of the control
// rects (see PaintNativeControlBar). It lives at file scope, alongside
// g_native_control_state, because PaintNativeControlBar is a free function
// driven by the overlay WndProc and there is exactly one overlay window per
// process — the same single-overlay invariant those globals already assume.
struct OverlayBackBuffer {
  HDC dc = nullptr;
  HBITMAP bitmap = nullptr;
  HBITMAP old_bitmap = nullptr;
  void *bits = nullptr;
  int width = 0;
  int height = 0;
  // Control rects touched by the previous paint, so the next paint can clear
  // and re-composite anything a shrinking/closing control vacated (making
  // correctness independent of when the window region is rebuilt).
  std::vector<RECT> prev_rects;
};
OverlayBackBuffer g_overlay_back_buffer;
bool g_native_video_cursor_visible = true;
// DPI source for the native OSD fonts. The Flutter overlay sizes its text in
// dp and scales with the devicePixelRatio; the layered GDI overlay is fixed-px
// by construction, so without this its text renders progressively smaller than
// the Flutter overlay on any scaled display — visible as the OSD "shrinking"
// the moment an HDR channel escalates to the native HDR surface. Set when the
// controls overlay is created; see UiFont/NativeControlsDpi.
HWND g_native_controls_dpi_window = nullptr;

int NativeControlsDpi() {
  if (g_native_controls_dpi_window) {
    const UINT dpi = GetDpiForWindow(g_native_controls_dpi_window);
    if (dpi != 0) {
      return static_cast<int>(dpi);
    }
  }
  return 96;
}

// DPI-scale a geometry value (pixel), the same factor `UiFont` applies to font
// sizes. Fonts already scale by DPI; every *layout* number the overlay draws
// with was still fixed-px, so on a >100% display the bars rendered smaller
// than the Flutter overlay beside the window's own dp, and fixed-width slots
// (the EPG time column) clipped their now-bigger text. All geometry must go
// through this so the whole OSD tracks the display, not just its text.
int NativeScale(int px) { return MulDiv(px, NativeControlsDpi(), 96); }
// Mini-player mode (see SetNativeWindowMiniPlayer): dragging the video moves
// the whole window.
bool g_native_window_mini = false;
// Where the mini-player returns to: true when it was entered from fullscreen.
// The restore button draws the *destination* (expand for fullscreen, collapse
// for a normal window), because a glyph that promises a mode the press does not
// deliver is exactly the confusion this pairing exists to avoid.
bool g_native_mini_return_fullscreen = false;
POINT g_last_video_mouse{-1, -1};
POINT g_last_controls_mouse{-1, -1};
int g_native_menu_scroll_offset = 0;
int g_native_focus_index = 0;
bool g_native_keyboard_focus_visible = false;

// Which slider the pointer is currently dragging, if any.
//
// The overlay used to act on `WM_LBUTTONDOWN` alone, so both sliders answered a
// *click* and ignored a drag outright — press-and-move did nothing, and because
// nothing captured the mouse the gesture also swallowed the button-up that
// would have ended it. Grabbing them behaves like a slider now: capture on
// press, track on move, release on up.
enum class NativeSliderDrag { kNone, kVolume, kSeek };
NativeSliderDrag g_native_slider_drag = NativeSliderDrag::kNone;

// While the seek bar is being dragged, the ratio the thumb is drawn at.
//
// Volume is applied continuously (it is cheap, and hearing the change is the
// point), but a seek is not: dragging across a full-width scrubber would ask
// the player for a thousand seeks. So the drag paints a preview and commits
// once, on release — which is also what the Flutter scrubber does. Negative
// means "not dragging"; the painter falls back to the real position.
double g_native_seek_preview = -1.0;

// Last ratio a live drag posted, so a move within the same pixel stays silent.
double g_native_slider_last_sent = -1.0;

enum class NativeFocusItem {
  kBack,
  // The VOD progress bar. Its own focus row (below Back, above the transport
  // row): arrows reach it, and Left/Right on it *seek* rather than walk the
  // ring — the only control that is also a gesture axis. Live has no scrubber,
  // so this item is absent there and Up/Down step Back <-> transport as before.
  kScrubber,
  kFavorite,
  kPlay,
  // Previous / next entry - the music-player slot beside play/pause. One pair
  // for both modes: on live it steps channels, on VOD the entries of the
  // route's list. Absent rather than disabled, so a route with no list to walk
  // shows no affordance it cannot honour.
  kStepPrevious,
  kStepNext,
  kSeekBack,
  kSeekForward,
  kMute,
  kSpeed,
  kAudio,
  kSubtitles,
  kAspect,
  kInfo,
  kFullscreen,
  // Switches the top-level window into the always-on-top mini-player. Drawn in
  // the ordinary chrome only; the mini bar swaps it for kRestore/kClose.
  kMiniPlayer,
  // Mini-player chrome only: restore the previous windowed/fullscreen mode, and
  // close the app through the same close-to-tray policy as the X button.
  kRestore,
  kClose,
  kGoLive,
  // The quick-list opener: the pointer/keyboard way into a panel that
  // otherwise only a remote's Left or `G` could reach.
  kQuickList,
  // The two live mode toggles (random zapping / auto-switch). Both are also on
  // the key ring, so a keyboard-only user is not forced to know Ctrl+R/Ctrl+Z.
  kZapRandom,
  kZapAuto,
};

HWND NativeControlsOwner(HWND hwnd) {
  if (HWND owner = GetWindow(hwnd, GW_OWNER)) {
    return owner;
  }
  return GetParent(hwnd);
}

struct NativeMenuOption {
  std::string id;
  std::wstring label;
};

// Which secondary list-menu (if any) is currently open. The menus all share one
// rendering / hit-test / scroll path; only the backing option list differs.
enum class NativeMenuKind { kNone, kAudio, kSubtitles, kSpeed, kZapPace };

struct NativeControlState {
  std::wstring title;
  bool is_live = false;
  bool live_synced = true; // at the live edge (red badge) vs behind (grey + button)
  bool can_favorite = false; // live channel with a favorites store (show the star)
  bool is_favorite = false;  // current favorite state (Dart owns the store)
  // The two live **mode toggles**, mirrored from Dart's `setZapModes`: a zap
  // picks a random channel, and the auto-switch countdown ("zapping" mode) is
  // running. Display state only — the shuffle bag and the timer live in
  // `LiveZapController`, the buttons here just send `zap:random` / `zap:auto`
  // and the next push moves the accent.
  bool zap_random = false;
  bool zap_auto = false;
  // The auto-switch pace (seconds) and the ladder it has to be chosen from,
  // mirrored from the same `setZapModes` push. The ladder is Dart's
  // (`ChannelDwell.values`), so this surface renders the numbers it is sent and
  // never invents a rung; `selected_dwell_id` is the option id the pace menu
  // checks, and `dwell_menu_options` is its rendered list.
  int zap_dwell_seconds = 10;
  std::vector<int> zap_dwell_options;
  std::string selected_dwell_id = "10";
  std::vector<NativeMenuOption> dwell_menu_options;
  bool reconnecting = false; // live reconnect watchdog re-establishing the stream
  // A terminal VOD error, mirrored from Dart so the overlay can draw it: the
  // Flutter PlayerErrorOverlay sits behind the native video HWND on this
  // surface, so a failed open there was invisible (a plain black screen).
  std::wstring error;
  // The stream is opening/buffering and has produced no picture yet. The video
  // is this window's child HWND, so a Flutter loading spinner would sit *behind*
  // it — the overlay draws its own centred indicator instead (see
  // NativeLoadingRect).
  bool loading = false;
  bool playing = false;
  bool fullscreen = false;
  NativeMenuKind open_menu = NativeMenuKind::kNone;
  bool info_open = false;
  double position_ms = 0.0;
  double duration_ms = 0.0;
  double volume = 100.0;
  std::string selected_subtitle_id = "auto";
  std::string selected_audio_id = "auto";
  std::string selected_speed_id;
  std::vector<NativeMenuOption> subtitle_tracks;
  std::vector<NativeMenuOption> audio_tracks;
  std::vector<NativeMenuOption> speed_options;
  std::wstring aspect_label;
  // Stream info (for the badges + info panel). Empty / zero means "unknown",
  // in which case the corresponding row/badge is omitted.
  int video_width = 0;
  int video_height = 0;
  double fps = 0.0;
  std::wstring dynamic_range;
  std::wstring video_codec;
  std::wstring audio_codec;
  std::wstring audio_channels;
  // Active source name (badge).
  std::wstring source_name;
  // VOD/catch-up synopsis for the current title, shown in the top bar's
  // description block when the chrome is up. Empty means "nothing to show" and
  // the top bar stays its ordinary height. Live never carries one.
  std::wstring description;
  // Whether this route has a `LiveZapController` behind it (Windows-only key
  // on setControlState). The key ring reads it to decide whether the arrows
  // belong to zapping: a live route opened *without* a controller (the EPG
  // grid's own play path) must keep them, or Dart would decline the command
  // and they would become dead keys.
  bool zap_enabled = false;
  // Whether this route has *any* list to step through - live zapping or a VOD
  // step session (`PlayerScreen._canStepEntry`). One flag for both modes rather
  // than a second `vodStepEnabled`, because the pair of buttons does exactly
  // the same thing either way: send the same two commands and let the route
  // decide what they mean (zap on live, previous/next film or episode on VOD).
  // Fails closed - an older Dart build that never sends it draws no buttons.
  bool step_enabled = false;
  // Device-wide chrome preferences (Settings → "Clock in the player" / "Playback
  // time in the player"), pushed on every setControlState. Both default to
  // **true**, which is what this overlay draws today — so a Dart build that
  // predates the keys, or a push that omits them, leaves the chrome unchanged
  // rather than silently losing a badge. Mirrors `showPlayerClock` /
  // `showPlaybackTimes` in lib/player/player_chrome_prefs.dart, and the
  // same two names appear in PlayerUiState.kt and PlayerChromeState.swift.
  bool show_clock = true;
  // VOD only: hides the position/duration text either side of the scrubber and
  // leaves the scrubber itself alone, so seeking still works without it.
  bool show_playback_times = true;
  // Optional controls the user hid in Settings → Player controls, as the
  // `PlayerControl.storageName` wire names from Dart's `hiddenControls`. Empty
  // means everything is shown (the default for an older Dart build).
  std::vector<std::string> hidden_controls;
  // Device-wide "Channel name in the player" (Settings): the top-left HUD pill
  // that stays on screen while the chrome is hidden — the channel name on live,
  // the title on VOD/catch-up. Mirrors `showChannelName` in
  // lib/player/player_chrome_prefs.dart, and matches the shared Flutter
  // overlay's `_persistentHud` name element. Default true so an older Dart build
  // that predates the key keeps the pill the shared overlay already drew.
  bool show_channel_name = true;
  // Device-wide VOD seek step (Settings → "VOD seek step"), in seconds. Labels
  // and steps the `-N`/`+N` transport buttons; the Left/Right-on-scrubber seek
  // is resolved Dart-side from the same value. Defaults to 10 (the hardcoded
  // step these buttons used to print) so a Dart build that omits the key, or a
  // route opened before the first push, labels and steps exactly as before.
  // Mirrors `seekStepSeconds` in lib/player/player_chrome_prefs.dart.
  int seek_step_seconds = 10;
  // Live EPG now/next snapshot (epoch ms; 0 = absent).
  std::wstring epg_now_title;
  double epg_now_start_ms = 0.0;
  double epg_now_stop_ms = 0.0;
  std::wstring epg_now_desc;
  std::wstring epg_next_title;
  double epg_next_start_ms = 0.0;
  double epg_next_stop_ms = 0.0;
};

NativeControlState g_native_control_state;

// Whether the user hid the optional control named [storage_name] on Settings →
// Player controls. Mirrors `PlayerControlsPrefs.shows` on the Flutter side.
bool ControlHidden(const char *storage_name) {
  const auto &hidden = g_native_control_state.hidden_controls;
  return std::find(hidden.begin(), hidden.end(), storage_name) != hidden.end();
}

// A press on the auto-switch (bolt) button that may turn into the pace menu.
//
// Mouse: the press is held here until the button goes up — the timer opens the
// menu while the button is still down, and the release either toggles the mode
// (a click) or does nothing (the menu is already up).
//
// Keyboard: a remote has no long press, so holding the focused button is read
// from key repeats (`WM_KEYDOWN` with the repeat bit) and resolved on
// **release**, the rule Android's `IconControlButton` follows — opening the
// menu while the key is still down would let the remaining repeats act on it.
struct NativeZapHoldState {
  bool mouse_down = false;
  bool mouse_opened = false;
  bool key_armed = false;
  bool key_repeated = false;
};
NativeZapHoldState g_native_zap_hold;

// The fullscreen back button is resolved on release like a normal button.
// Acting on WM_LBUTTONDOWN closed the native player while the mouse button was
// still held over its top-left corner, and the release that followed landed on
// the channel list's profile avatar at the same spot (opening its menu right
// after playback closed).
bool g_native_back_armed = false;

// A long OK on the picture, with the chrome down, opens the TV guide: the first
// press of that gesture used to merely reveal the bar, so the hold is tracked
// here and resolved on release (a repeat means "held"). Short press keeps the
// reveal.
bool g_guide_ok_armed = false;
bool g_guide_ok_long = false;

// In-player live zapping (docs/player.md "Live zapping").
//
// Pushed from Dart on `setZapBanner` — **not** folded into setControlState,
// whose 2 Hz coalescer would drop presses: a banner has to track every key,
// not the state a few times a second. Dart owns the channel list and the
// cursor; every field here is presentation only, and none of them decides
// anything about playback.
//
// It describes the **cursor's** channel, which during a held key is ahead of
// the one playing — that is the whole point of the banner, and why it cannot
// reuse `NativeControlState`'s `epg_now_*`/`epg_next_*`, which describe the
// channel actually on screen.
struct NativeZapState {
  // Set by the first push, so a session that never zaps renders exactly as it
  // did before this existed (the Lua OSD's `zap_block() ~= nil`).
  bool has_banner = false;
  bool has_channel_number = false;
  int channel_number = 0;
  std::wstring channel_name;
  // Half-typed channel number.
  std::wstring digits;
  // Transient note ("No channel 123", a failed zap). Empty = none.
  std::wstring message;
  // True while Dart is stopping/resolving/opening the settled channel. Nothing
  // draws it; it exists so UpdateNativeControlState can tell a zap's
  // deliberate stop from a user pause (see the `zap_settling` guard there).
  bool settling = false;
  // 1-based cursor position in the launch range, and the range's size.
  int position = 0;
  int total = 0;
  // The **cursor** channel's now/next (epoch ms; 0 = absent).
  std::wstring epg_now_title;
  double epg_now_start_ms = 0.0;
  double epg_now_stop_ms = 0.0;
  std::wstring epg_next_title;
  double epg_next_start_ms = 0.0;
  double epg_next_stop_ms = 0.0;
  // Within the kNativeZapBannerVisibleMs window since the last push. Owned by
  // this side, exactly as it is Compose's on Android: Dart says *what* the
  // banner reads and *that the user pressed something*, never whether it is on
  // screen.
  bool visible = false;
  // Dart's `atMs` stamp (0 before the first zap). Only a changed stamp restarts
  // the banner timer, so the once-a-second auto-switch push refreshes the mode
  // chip without holding the banner open forever.
  long long last_at_ms = 0;
  // `bannerPayload`'s printed mode state: the shuffle marker for random
  // zapping, and the already-formatted auto-switch countdown (`null`/absent
  // when off). Printed by Dart so every surface shows the same seconds.
  bool random = false;
  std::wstring auto_switch_label;
};

NativeZapState g_native_zap_state;

// The in-player quick list, as the last `setQuickList` push described it
// (docs/player.md "The quick list"). Parsed into a Win32-free value type
// (`zap_quick_list_state.h`) so the windowing arithmetic this renderer depends
// on can be reasoned about — and compiled — without a Win32 toolchain.
//
// Dart owns the list, the cursor and the mode stack; this is a view. Nothing
// here is ever mutated by a key press, only replaced by the next push.
iptvs::QuickListState g_native_quick_list;

// Mirror of the chrome's visibility for the free functions in this namespace
// (the authority is FlutterWindow::native_controls_visible_, which writes this
// in ShowNativeControls). The overlay window can be visible while the chrome
// is not — that is precisely the zap-banner case — so the paint, the clip
// region and the key policy all need to tell the two apart.
bool g_native_controls_chrome_visible = true;

// Set the moment a digit key is dispatched, cleared by the next
// `setZapBanner`, which carries the authoritative buffer.
//
// The round trip to Dart and back is asynchronous, and the very next key — OK
// to commit, Back to clear — can arrive before the banner does. Without this
// that key falls through to the chrome and the half-typed number is stranded.
// Kotlin's `HdrPlayerActivity` keeps the same optimistic flag beside its own
// mirror, for the same reason.
bool g_native_zap_digits_optimistic = false;

// A live route with a zap controller behind it.
bool ZapActive() {
  return g_native_control_state.is_live && g_native_control_state.zap_enabled;
}

bool ZapDigitsPending() {
  return !g_native_zap_state.digits.empty() || g_native_zap_digits_optimistic;
}

// Whether the quick list is on screen. `open` is Dart's instruction and the
// only input — a closed list is still pushed, so an absent field cannot be
// read as "leave it up".
bool QuickListShown() {
  return g_native_control_state.is_live && g_native_quick_list.open;
}

// Whether the banner has anything to acknowledge. A half-typed number and a
// transient note outlive the plain 3 s timer on purpose: both are
// mid-interaction states, and hiding them would take the feedback away while
// the user is still typing. Mirrors Kotlin `showZapBanner` / the Lua OSD's
// `show_zap_banner`; the "chrome is hidden" half of the gate lives at the call
// sites, same as on both of those.
bool ZapBannerShown() {
  const NativeZapState &z = g_native_zap_state;
  // **The banner yields to the list.** Both sit in the lower-left and both
  // describe the cursor's channel, so drawn together they would print it
  // twice, from two different cursors — the same rule Dart's
  // `_zapBannerVisible` applies to the shared Flutter overlay. Enforced here
  // rather than at the call sites because the paint, the clip region and the
  // overlay's own visibility all have to agree about it.
  if (QuickListShown()) {
    return false;
  }
  return g_native_control_state.is_live && z.has_banner &&
         (z.visible || !z.digits.empty() || !z.message.empty());
}

// Whether the mode-status chip (shuffle marker / auto-switch countdown) has
// something to say. Mirrors the shared Flutter overlay's `_autoSwitchChip`,
// which stays on screen outside the banner timer and outside the chrome's
// auto-hide while either mode is on.
bool ZapModeChipShown() {
  if (!g_native_control_state.is_live || g_native_window_mini) {
    return false;
  }
  const NativeZapState &z = g_native_zap_state;
  return z.has_banner && (z.random || !z.auto_switch_label.empty());
}

// Whether the **bottom bar** draws the identity run: only when it says
// something the top bar's title does not — a channel number, a half-typed
// number, or a transient note. Mirrors Kotlin `showsChannelIdentity`, so a
// session that never zaps keeps the layout it always had.
bool ShowsChannelIdentity() {
  const NativeZapState &z = g_native_zap_state;
  return g_native_control_state.is_live && z.has_banner &&
         (z.has_channel_number || !z.digits.empty() || !z.message.empty());
}

void ResetNativeZapState() {
  g_native_zap_state = NativeZapState{};
  g_native_quick_list = iptvs::QuickListState{};
  g_native_zap_digits_optimistic = false;
}

bool ControlsPinnedByOverlay() {
  return g_native_control_state.open_menu != NativeMenuKind::kNone ||
         g_native_control_state.info_open ||
         // A live reconnect pins the chrome, so the "Reconnecting…" badge
         // cannot auto-hide out from under a stall. Windows draws that badge
         // *inside* the auto-hiding overlay, so without this the platform's
         // primary live path (native HDR) showed a frozen picture with no
         // explanation at all. Android and iOS instead draw their notice
         // outside the visibility gate; the Linux Lua OSD both draws it
         // ungated and pins. Pinning is the smaller change here and gives the
         // same user-visible result for the auto-hide case, which is the one
         // that actually bites — the hide timer is the only thing that takes
         // the chrome away mid-stall.
         g_native_control_state.reconnecting;
}

const std::vector<NativeMenuOption> &MenuOptions(NativeMenuKind kind) {
  static const std::vector<NativeMenuOption> kEmpty;
  switch (kind) {
  case NativeMenuKind::kAudio:
    return g_native_control_state.audio_tracks;
  case NativeMenuKind::kSubtitles:
    return g_native_control_state.subtitle_tracks;
  case NativeMenuKind::kSpeed:
    return g_native_control_state.speed_options;
  case NativeMenuKind::kZapPace:
    return g_native_control_state.dwell_menu_options;
  default:
    return kEmpty;
  }
}

const std::string &MenuSelectedId(NativeMenuKind kind) {
  static const std::string kNone;
  switch (kind) {
  case NativeMenuKind::kAudio:
    return g_native_control_state.selected_audio_id;
  case NativeMenuKind::kSubtitles:
    return g_native_control_state.selected_subtitle_id;
  case NativeMenuKind::kSpeed:
    return g_native_control_state.selected_speed_id;
  case NativeMenuKind::kZapPace:
    return g_native_control_state.selected_dwell_id;
  default:
    return kNone;
  }
}

std::wstring MenuHeader(NativeMenuKind kind) {
  switch (kind) {
  case NativeMenuKind::kAudio:
    return Tr(L"Audio", L"Аудио");
  case NativeMenuKind::kSubtitles:
    return Tr(L"Subtitles", L"Субтитры");
  case NativeMenuKind::kSpeed:
    return Tr(L"Playback speed", L"Скорость воспроизведения");
  case NativeMenuKind::kZapPace:
    // The same wording Android's Compose menu uses, so one gesture reads the
    // same on both surfaces.
    return Tr(L"Auto-switch every", L"Автопереключение каждые");
  default:
    return L"";
  }
}

std::string MenuSelectCommandPrefix(NativeMenuKind kind) {
  switch (kind) {
  case NativeMenuKind::kAudio:
    return "audioTrack:";
  case NativeMenuKind::kSubtitles:
    return "subtitleTrack:";
  case NativeMenuKind::kSpeed:
    return "speed:";
  case NativeMenuKind::kZapPace:
    // The shared zap vocabulary (`parseZapCommand` → `zap:dwell:<seconds>`),
    // so the pace the user picks is applied and persisted by the controller
    // that already owns it.
    return "zap:dwell:";
  default:
    return "";
  }
}

// The pace menu's rows, rebuilt from the ladder Dart pushed. The label is the
// "10 s" the phone's Compose menu prints, and the option id is the number
// `zap:dwell:` carries — one vocabulary, one meaning.
void RebuildDwellMenuOptions() {
  g_native_control_state.dwell_menu_options.clear();
  for (const int seconds : g_native_control_state.zap_dwell_options) {
    if (seconds <= 0) {
      continue;
    }
    NativeMenuOption option;
    option.id = std::to_string(seconds);
    option.label = std::to_wstring(seconds) + (UiRussian() ? L" с" : L" s");
    g_native_control_state.dwell_menu_options.push_back(std::move(option));
  }
  g_native_control_state.selected_dwell_id =
      std::to_string(g_native_control_state.zap_dwell_seconds);
}

// The pace one rung up or down Dart's ladder, or [current] when there is no
// neighbour. The keyboard path steps the value with it: a menu the pointer
// cannot reach has to be driven by the arrows, and stepping the **value** (with
// the checkmark moving) is the same result a click on a row gives.
int NeighbourDwellSeconds(int current, int direction) {
  const auto &ladder = g_native_control_state.zap_dwell_options;
  if (ladder.empty()) {
    return current;
  }
  int index = -1;
  for (size_t i = 0; i < ladder.size(); i++) {
    if (ladder[i] == current) {
      index = static_cast<int>(i);
      break;
    }
  }
  if (index < 0) {
    index = 0;
  }
  index = std::clamp(index + direction, 0, static_cast<int>(ladder.size()) - 1);
  return ladder[static_cast<size_t>(index)];
}

std::wstring Utf8ToWide(const std::string &value) {
  if (value.empty()) {
    return L"";
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0);
  if (size <= 0) {
    return L"";
  }
  std::wstring wide(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                      wide.data(), size);
  return wide;
}

int EncodableIntArg(const flutter::EncodableValue *args, const char *key,
                    int fallback) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return fallback;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) {
    return fallback;
  }
  if (std::holds_alternative<int32_t>(found->second)) {
    return std::get<int32_t>(found->second);
  }
  if (std::holds_alternative<int64_t>(found->second)) {
    return static_cast<int>(std::get<int64_t>(found->second));
  }
  return fallback;
}

// Whether [key] is present and non-null. Needed where "absent" and "zero" are
// different answers — `channelNumber`, which `bannerPayload` omits entirely
// for a channel the provider gave no number for.
bool EncodableHasKey(const flutter::EncodableValue *args, const char *key) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return false;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  return found != map.end() &&
         !std::holds_alternative<std::monostate>(found->second);
}

bool EncodableBoolArg(const flutter::EncodableValue *args, const char *key,
                      bool fallback) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return fallback;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end() || !std::holds_alternative<bool>(found->second)) {
    return fallback;
  }
  return std::get<bool>(found->second);
}

double EncodableDoubleArg(const flutter::EncodableValue *args, const char *key,
                          double fallback) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return fallback;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) {
    return fallback;
  }
  if (std::holds_alternative<double>(found->second)) {
    return std::get<double>(found->second);
  }
  if (std::holds_alternative<int32_t>(found->second)) {
    return static_cast<double>(std::get<int32_t>(found->second));
  }
  if (std::holds_alternative<int64_t>(found->second)) {
    return static_cast<double>(std::get<int64_t>(found->second));
  }
  return fallback;
}

std::wstring EncodableStringArg(const flutter::EncodableValue *args,
                                const char *key, const std::wstring &fallback) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return fallback;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end() ||
      !std::holds_alternative<std::string>(found->second)) {
    return fallback;
  }
  return Utf8ToWide(std::get<std::string>(found->second));
}

std::string EncodableStdStringArg(const flutter::EncodableValue *args,
                                  const char *key,
                                  const std::string &fallback) {
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return fallback;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end() ||
      !std::holds_alternative<std::string>(found->second)) {
    return fallback;
  }
  return std::get<std::string>(found->second);
}

std::vector<NativeMenuOption> ParseMenuOptions(
    const flutter::EncodableValue *args, const char *key) {
  std::vector<NativeMenuOption> out;
  if (!args || !std::holds_alternative<flutter::EncodableMap>(*args)) {
    return out;
  }
  const auto &map = std::get<flutter::EncodableMap>(*args);
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end() ||
      !std::holds_alternative<flutter::EncodableList>(found->second)) {
    return out;
  }
  for (const auto &item : std::get<flutter::EncodableList>(found->second)) {
    if (!std::holds_alternative<flutter::EncodableMap>(item)) {
      continue;
    }
    const auto &item_map = std::get<flutter::EncodableMap>(item);
    const auto id = item_map.find(flutter::EncodableValue("id"));
    const auto label = item_map.find(flutter::EncodableValue("label"));
    if (id == item_map.end() || label == item_map.end() ||
        !std::holds_alternative<std::string>(id->second) ||
        !std::holds_alternative<std::string>(label->second)) {
      continue;
    }
    out.push_back(NativeMenuOption{
        std::get<std::string>(id->second),
        Utf8ToWide(std::get<std::string>(label->second)),
    });
  }
  return out;
}

std::wstring FormatTime(double milliseconds) {
  const int total_seconds = std::max(0, static_cast<int>(milliseconds / 1000));
  const int hours = total_seconds / 3600;
  const int minutes = (total_seconds % 3600) / 60;
  const int seconds = total_seconds % 60;
  wchar_t buffer[32];
  if (hours > 0) {
    swprintf_s(buffer, L"%d:%02d:%02d", hours, minutes, seconds);
  } else {
    swprintf_s(buffer, L"%d:%02d", minutes, seconds);
  }
  return buffer;
}

bool HasPointerMoved(LPARAM lparam, POINT *last_point) {
  const POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  if (point.x == last_point->x && point.y == last_point->y) {
    return false;
  }
  *last_point = point;
  return true;
}

RECT RectFrom(int left, int top, int right, int bottom) {
  return RECT{left, top, right, bottom};
}

int MaxInt(int a, int b) { return a > b ? a : b; }

int RectWidth(const RECT &rect) {
  return MaxInt(0, static_cast<int>(rect.right - rect.left));
}

int RectHeight(const RECT &rect) {
  return MaxInt(0, static_cast<int>(rect.bottom - rect.top));
}

bool PointInRect(int x, int y, const RECT &rect) {
  return x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
}

// Loads the bundled Inter weights (embedded as RCDATA) so the GDI overlay can
// render in the app's typeface without requiring Inter to be installed.
void LoadBundledFonts() {
  static bool loaded = false;
  if (loaded) {
    return;
  }
  loaded = true;
  HMODULE module = GetModuleHandle(nullptr);
  const int ids[] = {IDR_FONT_INTER_REGULAR, IDR_FONT_INTER_SEMIBOLD,
                     IDR_FONT_INTER_BOLD};
  for (int id : ids) {
    HRSRC res = FindResource(module, MAKEINTRESOURCE(id), RT_RCDATA);
    if (!res) {
      continue;
    }
    HGLOBAL handle = LoadResource(module, res);
    if (!handle) {
      continue;
    }
    void *data = LockResource(handle);
    const DWORD size = SizeofResource(module, res);
    if (data && size > 0) {
      DWORD count = 0;
      AddFontMemResourceEx(data, size, nullptr, &count);
    }
  }
}

// Default family is Inter (bundled). Inter's SemiBold is a separate GDI family
// ("Inter SemiBold"); Regular/Bold share the "Inter" family via weight. Pass an
// explicit [family] (e.g. the Segoe MDL2 icon font) to bypass this mapping.
HFONT UiFont(int size, int weight = FW_NORMAL, const wchar_t *family = nullptr) {
  const wchar_t *face = family;
  int lf_weight = weight;
  if (face == nullptr) {
    if (weight >= FW_SEMIBOLD && weight < FW_BOLD) {
      face = L"Inter SemiBold";
      lf_weight = FW_NORMAL;
    } else {
      face = L"Inter";
    }
  }
  // Scale to the display DPI (see NativeControlsDpi): the OSD must match the
  // Flutter overlay, which sizes in dp and already scales with the display.
  size = MulDiv(size, NativeControlsDpi(), 96);
  // **Grayscale AA, not ClearType.** This overlay is a per-pixel-alpha layered
  // window (`UpdateLayeredWindowIndirect` over a premultiplied ARGB DIB), and
  // GDI's ClearType is a subpixel filter that writes RGB without ever touching
  // the alpha channel it is being blended through. The result is coloured
  // fringing along every glyph edge, worst on the thinnest strokes — which is
  // why button labels read as rough while the heavier badges looked fine, and
  // why it stands out most on an HDR surface, where the compositor lifts SDR
  // content into a higher-luminance space and lifts the fringes with it.
  // `ANTIALIASED_QUALITY` is the correct choice for a layered surface.
  return CreateFont(size, 0, 0, 0, lf_weight, FALSE, FALSE, FALSE,
                    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                    ANTIALIASED_QUALITY, DEFAULT_PITCH | FF_SWISS, face);
}

void FillRectColor(HDC hdc, const RECT &rect, COLORREF color) {
  HBRUSH brush = CreateSolidBrush(color);
  FillRect(hdc, &rect, brush);
  DeleteObject(brush);
}

HBITMAP Create32BitDIBSection(HDC hdc, int width, int height, void **bits) {
  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = width;
  bmi.bmiHeader.biHeight = -height;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;
  return CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, bits, nullptr, 0);
}

// Frees the cached overlay back-buffer (see OverlayBackBuffer). Called from
// DestroyNativeControls, and by EnsureOverlayBackBuffer on a size change.
void ReleaseOverlayBackBuffer() {
  OverlayBackBuffer &b = g_overlay_back_buffer;
  if (b.dc) {
    if (b.old_bitmap) {
      SelectObject(b.dc, b.old_bitmap);
    }
    DeleteDC(b.dc);
  }
  if (b.bitmap) {
    DeleteObject(b.bitmap);
#ifndef NDEBUG
    --g_debug_overlay_dib_count;
#endif
  }
  b.prev_rects.clear();
  b.dc = nullptr;
  b.bitmap = nullptr;
  b.old_bitmap = nullptr;
  b.bits = nullptr;
  b.width = 0;
  b.height = 0;
}

// Returns the cached back-buffer, (re)creating the DIB + memory DC only when
// the target size changes. A fresh CreateDIBSection is zero-initialised (fully
// transparent), and prev_rects is seeded to the whole window so the first paint
// after a (re)create composites the entire surface once.
OverlayBackBuffer &EnsureOverlayBackBuffer(HDC hdc, int width, int height) {
  OverlayBackBuffer &b = g_overlay_back_buffer;
  if (b.dc && b.bitmap && b.width == width && b.height == height) {
    return b;
  }
  ReleaseOverlayBackBuffer();
  b.dc = CreateCompatibleDC(hdc);
  b.bitmap = Create32BitDIBSection(hdc, width, height, &b.bits);
  b.old_bitmap = static_cast<HBITMAP>(SelectObject(b.dc, b.bitmap));
  b.width = width;
  b.height = height;
  b.prev_rects = {RECT{0, 0, width, height}};
#ifndef NDEBUG
  if (b.bitmap) {
    ++g_debug_overlay_dib_count;
  }
#endif
  return b;
}

// Zeroes (fully transparent) the pixels of one rect in the top-down DIB,
// clamped to the buffer bounds. Used to reset only the control bands each
// paint instead of ZeroMemory'ing the whole (mostly transparent) surface.
void ZeroDibRect(uint32_t *pixels, int dib_width, int dib_height,
                 const RECT &r) {
  const int left = std::max(0, static_cast<int>(r.left));
  const int top = std::max(0, static_cast<int>(r.top));
  const int right = std::min(dib_width, static_cast<int>(r.right));
  const int bottom = std::min(dib_height, static_cast<int>(r.bottom));
  if (right <= left || bottom <= top) {
    return;
  }
  const size_t span = static_cast<size_t>(right - left) * sizeof(uint32_t);
  for (int y = top; y < bottom; ++y) {
    ZeroMemory(pixels + static_cast<size_t>(y) * dib_width + left, span);
  }
}

// One stop of a vertical black-scrim ramp: [position] runs 0 (top edge of the
// rect) to 1 (bottom edge), [alpha] is 0-255.
struct ScrimStop {
  double position;
  int alpha;
};

// Fills [rect] with a vertical black scrim whose alpha follows a piecewise
// linear ramp through [stops], writing premultiplied ARGB straight into the
// top-down DIB.
//
// This replaced a flat 20%-black fill so the native bars fade into the video
// the way the shared Flutter overlay's `LinearGradient`s do
// (`player_overlay.dart`). A Windows user moves between the two surfaces
// routinely — native for HDR, embedded for the SDR preview->fullscreen handoff
// — so a hard-edged bar on one and a fade on the other read as two different
// players. The ramps here mirror that overlay's: top bar 0xB3 at the window
// edge fading to nothing, bottom bar nothing at the video edge deepening
// through 0x99 (45%) to 0xCC at the window edge.
//
// Premultiplication is free because the scrim is pure black: every colour
// channel is 0 whatever the alpha, so a pixel is just `alpha << 24`, which is
// exactly what `UpdateLayeredWindow`'s AC_SRC_ALPHA blend wants.
//
// **The alpha floor of 1 is load-bearing.** GDI leaves the alpha byte at 0 on
// everything it draws, and NormalizeNativeControlBitmapAlpha relies on exactly
// that to tell drawn pixels (forced opaque) from the pre-filled backdrop (left
// alone). A scanline that reached a true 0 would be indistinguishable from
// drawn content and come back **opaque black** — a solid bar where the fade
// should be. 1/255 of black is not visible.
//
// The ramp is measured against the unclipped [rect] so clamping to the DIB
// bounds shifts nothing.
void FillVerticalScrim(uint32_t *pixels, int dib_width, int dib_height,
                       const RECT &rect, const ScrimStop *stops,
                       size_t stop_count) {
  if (pixels == nullptr || stops == nullptr || stop_count == 0) {
    return;
  }
  const int left = std::max(0, static_cast<int>(rect.left));
  const int top = std::max(0, static_cast<int>(rect.top));
  const int right = std::min(dib_width, static_cast<int>(rect.right));
  const int bottom = std::min(dib_height, static_cast<int>(rect.bottom));
  if (right <= left || bottom <= top) {
    return;
  }
  const double last_row =
      std::max(1.0, static_cast<double>(rect.bottom - rect.top) - 1.0);
  for (int y = top; y < bottom; ++y) {
    const double t = std::clamp(
        (static_cast<double>(y) - static_cast<double>(rect.top)) / last_row,
        0.0, 1.0);
    double alpha = static_cast<double>(stops[0].alpha);
    for (size_t i = 1; i < stop_count; ++i) {
      const ScrimStop &prev = stops[i - 1];
      const ScrimStop &next = stops[i];
      if (t <= next.position || i == stop_count - 1) {
        const double span = next.position - prev.position;
        const double local =
            span <= 0.0 ? 1.0
                        : std::clamp((t - prev.position) / span, 0.0, 1.0);
        alpha = static_cast<double>(prev.alpha) +
                (static_cast<double>(next.alpha) -
                 static_cast<double>(prev.alpha)) *
                    local;
        break;
      }
    }
    const uint32_t a = static_cast<uint32_t>(
        std::clamp(static_cast<int>(alpha + 0.5), 1, 255));
    const uint32_t pixel = a << 24;
    uint32_t *row = pixels + static_cast<size_t>(y) * dib_width;
    for (int x = left; x < right; ++x) {
      row[x] = pixel;
    }
  }
}

// Collapses overlapping rects into disjoint bounding boxes (N is tiny: the two
// bars plus at most one open menu/info panel). Non-overlapping rects — chiefly
// the top and bottom bars with the transparent middle between them — stay
// separate, so each is cleared/composited without touching the gap.
std::vector<RECT> MergeDirtyRects(std::vector<RECT> rects) {
  rects.erase(std::remove_if(rects.begin(), rects.end(),
                             [](const RECT &r) {
                               return r.right <= r.left || r.bottom <= r.top;
                             }),
              rects.end());
  bool merged = true;
  while (merged) {
    merged = false;
    for (size_t i = 0; i < rects.size() && !merged; ++i) {
      for (size_t j = i + 1; j < rects.size(); ++j) {
        RECT scratch;
        if (IntersectRect(&scratch, &rects[i], &rects[j])) {
          UnionRect(&rects[i], &rects[i], &rects[j]);
          rects.erase(rects.begin() + j);
          merged = true;
          break;
        }
      }
    }
  }
  return rects;
}

// How much of the pixel centred on ([px], [py]) a rounded rect covers, in
// [0, 1]. Only the four corners ever return a fraction; everywhere else inside
// the rect the nearest corner-circle centre clamps onto the pixel itself.
double RoundRectCoverage(double px, double py, const RECT &rect,
                         double radius) {
  const double cx = std::clamp(px, static_cast<double>(rect.left) + radius,
                               static_cast<double>(rect.right) - radius);
  const double cy = std::clamp(py, static_cast<double>(rect.top) + radius,
                               static_cast<double>(rect.bottom) - radius);
  const double dx = px - cx;
  const double dy = py - cy;
  return std::clamp(radius + 0.5 - std::sqrt(dx * dx + dy * dy), 0.0, 1.0);
}

// Rounds the corners of an already-composited region by scaling its
// premultiplied pixels down to the shape's coverage.
//
// It has to be a post-pass because nothing in GDI can say "transparent here":
// `RoundRect` leaves the pixels outside its curve untouched, and
// [NormalizeNativeControlBitmapAlpha] then reads an untouched pixel's zero
// alpha as "GDI drew this" and forces it **fully opaque**. So a rounded panel
// floating over the video came back as a hard black square with the rounded
// fill invisible inside it — which is what the stream-info panel looked like.
// Only shapes that sit *outside* the control bars need this; a button's corner
// falls on the bars' gradient backdrop, which already carries a non-zero alpha
// and is left alone.
//
// Coverage is fractional at the curve, so the corners come out smooth — GDI's
// own `RoundRect` is not antialiased.
void ApplyRoundRectAlphaMask(uint32_t *pixels, int width, int height,
                             const RECT &rect, int radius) {
  if (pixels == nullptr) {
    return;
  }
  const double r = std::min(
      {static_cast<double>(radius), RectWidth(rect) / 2.0,
       RectHeight(rect) / 2.0});
  if (r <= 0.0) {
    return;
  }
  const int left = std::max(0, static_cast<int>(rect.left));
  const int top = std::max(0, static_cast<int>(rect.top));
  const int right = std::min(width, static_cast<int>(rect.right));
  const int bottom = std::min(height, static_cast<int>(rect.bottom));
  for (int y = top; y < bottom; ++y) {
    uint32_t *row = pixels + (static_cast<size_t>(y) * width);
    for (int x = left; x < right; ++x) {
      const double coverage =
          RoundRectCoverage(x + 0.5, y + 0.5, rect, r);
      if (coverage >= 1.0) {
        continue;
      }
      uint32_t &pixel = row[x];
      if (coverage <= 0.0) {
        pixel = 0;
        continue;
      }
      // Premultiplied, so every channel scales with the alpha. Written by bit
      // position rather than by name: this DIB's channel order is whatever
      // [NormalizeNativeControlBitmapAlpha] wrote, and the operation is the
      // same for all four either way.
      const uint32_t a =
          static_cast<uint32_t>(((pixel >> 24) & 0xFF) * coverage + 0.5);
      const uint32_t c2 =
          static_cast<uint32_t>(((pixel >> 16) & 0xFF) * coverage + 0.5);
      const uint32_t c1 =
          static_cast<uint32_t>(((pixel >> 8) & 0xFF) * coverage + 0.5);
      const uint32_t c0 =
          static_cast<uint32_t>((pixel & 0xFF) * coverage + 0.5);
      pixel = (a << 24) | (c2 << 16) | (c1 << 8) | c0;
    }
  }
}

void NormalizeNativeControlBitmapAlpha(uint32_t *pixels,
                                       int width,
                                       int height,
                                       const RECT &rect,
                                       COLORREF background_color,
                                       BYTE background_alpha) {
  const uint32_t background_rgb = (GetBValue(background_color)) |
                                  (GetGValue(background_color) << 8) |
                                  (GetRValue(background_color) << 16);
  for (int y = rect.top; y < rect.bottom; ++y) {
    uint32_t *row = pixels + (y * width);
    for (int x = rect.left; x < rect.right; ++x) {
      uint32_t &pixel = row[x];
      const uint32_t rgb = pixel & 0x00FFFFFF;
      uint32_t alpha = pixel >> 24;
      if (rgb == background_rgb) {
        alpha = background_alpha;
      } else if (alpha == 0) {
        alpha = 0xFF;
      }
      const uint32_t red = (GetRValue(pixel) * alpha + 127) / 255;
      const uint32_t green = (GetGValue(pixel) * alpha + 127) / 255;
      const uint32_t blue = (GetBValue(pixel) * alpha + 127) / 255;
      pixel = (alpha << 24) | (blue << 16) | (green << 8) | red;
    }
  }
}

// The DIB the overlay is currently painting into.
//
// A file-scope target rather than a parameter threaded through every draw
// helper: there is exactly one overlay, painting is synchronous, and the
// alternative is changing the signature of every `Draw*` in this file plus each
// of their call sites. [FillRoundRectAA] falls back to GDI when no target is
// set, so nothing depends on it having been established.
struct OverlayPaintTarget {
  uint32_t *pixels = nullptr;
  int width = 0;
  int height = 0;
};
OverlayPaintTarget g_overlay_paint_target;

// Scopes [g_overlay_paint_target] to one paint, including the early returns.
class ScopedOverlayPaintTarget {
public:
  ScopedOverlayPaintTarget(uint32_t *pixels, int width, int height) {
    g_overlay_paint_target = OverlayPaintTarget{pixels, width, height};
  }
  ~ScopedOverlayPaintTarget() { g_overlay_paint_target = OverlayPaintTarget{}; }
  ScopedOverlayPaintTarget(const ScopedOverlayPaintTarget &) = delete;
  ScopedOverlayPaintTarget &
  operator=(const ScopedOverlayPaintTarget &) = delete;
};

// [radius] is a **corner radius**, as everywhere else in this app.
//
// GDI's `RoundRect` does not take one: its last two arguments are the width and
// height of the ellipse the corner is a quarter of, i.e. twice the radius. Every
// call here used to pass the radius straight through, so a shape asking for 12
// was drawn with a 6px corner — half of what the same constant means in the
// Flutter and Compose overlays, and half of what [FillRoundRectAA] and
// [ApplyRoundRectAlphaMask] produce from the same number.
void FillRoundRect(HDC hdc, const RECT &rect, int radius, COLORREF color) {
  HBRUSH brush = CreateSolidBrush(color);
  HBRUSH old_brush = static_cast<HBRUSH>(SelectObject(hdc, brush));
  HPEN pen = CreatePen(PS_SOLID, 1, color);
  HPEN old_pen = static_cast<HPEN>(SelectObject(hdc, pen));
  RoundRect(hdc, rect.left, rect.top, rect.right, rect.bottom, radius * 2,
            radius * 2);
  SelectObject(hdc, old_pen);
  SelectObject(hdc, old_brush);
  DeleteObject(pen);
  DeleteObject(brush);
}

// An **antialiased** rounded fill, composited straight into the overlay's DIB.
//
// GDI's `RoundRect` has no antialiasing, so every corner in the control bars
// was a visible staircase — obvious on a button sitting over a bright frame,
// and worst on the volume thumb, which is a circle drawn as a round rect. There
// is no GDI quality flag for this; the shape has to be rasterized with coverage.
//
// **Only safe over pixels whose alpha is already correct**, which in this
// overlay means the control bars' gradient backdrop (written directly by
// [FillVerticalScrim]) and anything already composited by this function. It
// must *not* be used over a surface GDI drew, because GDI leaves the alpha byte
// at 0 until [NormalizeNativeControlBitmapAlpha] runs at the very end of the
// paint — blending against that reads the destination as transparent. That is
// why the floating panels and the menu's own rows stay on plain [FillRoundRect]
// plus [ApplyRoundRectAlphaMask], and everything inside the bars uses this.
void FillRoundRectAA(HDC hdc, const RECT &rect, int radius, COLORREF color) {
  const OverlayPaintTarget target = g_overlay_paint_target;
  if (target.pixels == nullptr) {
    FillRoundRect(hdc, rect, radius, color);
    return;
  }
  // GDI batches drawing per thread; anything still queued for this DC has to
  // land before the CPU touches the same bits.
  GdiFlush();
  const double r =
      std::min({static_cast<double>(radius), RectWidth(rect) / 2.0,
                RectHeight(rect) / 2.0});
  // A COLORREF is 0x00BBGGRR; a 32bpp BI_RGB DIB is B,G,R,A in memory, i.e.
  // blue in the low bits. (`NormalizeNativeControlBitmapAlpha` names its
  // channels the other way round, which is harmless there because it only ever
  // scales each one in place.)
  const uint32_t src_b = GetBValue(color);
  const uint32_t src_g = GetGValue(color);
  const uint32_t src_r = GetRValue(color);
  const int left = std::max(0, static_cast<int>(rect.left));
  const int top = std::max(0, static_cast<int>(rect.top));
  const int right = std::min(target.width, static_cast<int>(rect.right));
  const int bottom = std::min(target.height, static_cast<int>(rect.bottom));
  for (int y = top; y < bottom; ++y) {
    uint32_t *row = target.pixels + (static_cast<size_t>(y) * target.width);
    for (int x = left; x < right; ++x) {
      const double coverage =
          r <= 0.0 ? 1.0 : RoundRectCoverage(x + 0.5, y + 0.5, rect, r);
      if (coverage <= 0.0) {
        continue;
      }
      uint32_t &pixel = row[x];
      if (coverage >= 1.0) {
        pixel = (0xFFu << 24) | (src_r << 16) | (src_g << 8) | src_b;
        continue;
      }
      // Source-over, both sides premultiplied; the source is opaque, so its
      // premultiplied contribution is simply `channel * coverage`.
      const double inv = 1.0 - coverage;
      const uint32_t a = static_cast<uint32_t>(
          255.0 * coverage + ((pixel >> 24) & 0xFF) * inv + 0.5);
      if (a == 0) {
        // Leaving it untouched matters: a zero-alpha pixel is what
        // [NormalizeNativeControlBitmapAlpha] reads as "GDI drew here" and
        // forces opaque, so writing one would plant a black dot.
        continue;
      }
      const uint32_t nr = static_cast<uint32_t>(
          src_r * coverage + ((pixel >> 16) & 0xFF) * inv + 0.5);
      const uint32_t ng = static_cast<uint32_t>(
          src_g * coverage + ((pixel >> 8) & 0xFF) * inv + 0.5);
      const uint32_t nb =
          static_cast<uint32_t>(src_b * coverage + (pixel & 0xFF) * inv + 0.5);
      pixel = (std::min(a, 255u) << 24) | (std::min(nr, 255u) << 16) |
              (std::min(ng, 255u) << 8) | std::min(nb, 255u);
    }
  }
}

// One size for every control-bar button, shared with the other two overlays.
//
// The Flutter overlay's pointer metrics are 44x40 with a 12px radius
// (`EmbeddedOverlayMetrics`, `_chrome`), and Android's Compose overlay is 44dp
// (`PlayerDimens.ButtonSize`). This surface had grown four different sizes —
// play 42x42, the seek buttons 44x36, the icon buttons 36x36 and the aspect
// button 52x36 — so the row stepped up and down across its own length while the
// other two players stayed uniform. Text buttons still set their own width;
// nothing sets its own height.
constexpr int kNativeButtonWidth = 44;
constexpr int kNativeButtonHeight = 40;
constexpr int kNativeButtonRadius = 12;

// Padding either side of a measured text chip's label. Mirrors the Lua OSD's
// `text_button_width` (`pad_h * 2 + measure(text)`), so the two surfaces size a
// chip the same way rather than one measuring and the other guessing.
constexpr int kNativeChipPaddingX = 14;

// The palette the zap banner and the identity run share with Kotlin
// `PlayerColors` and the Lua OSD's `COLOR` table, named here because those two
// surfaces draw the same rows and must not drift apart on colour either.
// `kNativeLiveColor` is this file's existing LIVE-badge red, reused rather
// than a second red introduced beside it.
const COLORREF kNativeAccentColor = RGB(123, 108, 246);
const COLORREF kNativeTextHiColor = RGB(238, 240, 247);
const COLORREF kNativeTextLoColor = RGB(154, 161, 178);
const COLORREF kNativeLiveColor = RGB(255, 64, 112);
const COLORREF kNativeZapBannerBg = RGB(22, 24, 31);

// The zap banner's own geometry, mirroring the Lua OSD's `draw_zap_banner`
// (which mirrors Compose's `ZapBanner` padding).
constexpr int kNativeZapBannerMarginX = 20;
constexpr int kNativeZapBannerMarginBottom = 18;
constexpr int kNativeZapBannerPadX = 16;
constexpr int kNativeZapBannerPadY = 12;
constexpr int kNativeZapBannerRadius = 12;

// The two floating surfaces. Named because their corners are rounded twice —
// once by GDI's fill, once by [ApplyRoundRectAlphaMask] cutting the alpha —
// and the two radii have to agree.
constexpr int kNativeInfoPanelRadius = 12;
constexpr int kNativeMenuRadius = 16;

// The in-player quick list, drawn as a **mode of the existing list menu**:
// same background, same radius, same header height, same padding, same fonts
// — only the rows differ, because a quick-list row carries a second line, a
// badge and a playing marker where a track row carries a label. Two panels
// that look like two different apps is exactly the drift the shared "Go to
// live"/badge copy rules exist to prevent, and this one shows up beside the
// audio menu on the same screen.
constexpr int kNativeQuickListWidth = 360;
constexpr int kNativeQuickListRowHeight = 46;
constexpr int kNativeQuickListMaxRows = 9;
// Left-anchored on the banner's own margin, so the list and the banner it
// replaces start at the same x.
constexpr int kNativeQuickListMarginX = kNativeZapBannerMarginX;
// The panel is banded **between where the bars would be**, whether they are on
// screen or not: the chrome can be revealed over an open list (a mouse move
// does it), and a panel that jumped when the bars appeared would move the
// cursor's row out from under the eye. It also keeps the panel clear of both
// bars' own alpha normalization, which must not run twice over one pixel.
constexpr int kNativeQuickListMarginTop = kNativeTopControlsHeight + 10;
constexpr int kNativeQuickListMarginBottom =
    kNativeBottomControlsHeightLiveEpg + 10;
// Below this there is no room for a legible panel, and it is not drawn at all.
constexpr int kNativeQuickListMinWidth = 180;

void DrawTextWithFont(HDC hdc, const std::wstring &text, RECT rect, UINT format,
                      HFONT font, COLORREF color) {
  HFONT old_font = static_cast<HFONT>(SelectObject(hdc, font));
  SetTextColor(hdc, color);
  DrawText(hdc, text.c_str(), -1, &rect, format);
  SelectObject(hdc, old_font);
}

// Draws [text] wrapped to at most [max_lines] lines inside [rect], appending an
// ellipsis when it cannot fit. GDI's `DT_END_ELLIPSIS` only truncates a single
// line, so the fit is found by measuring: a binary search for the longest prefix
// that still measures within [max_lines] lines once the ellipsis is appended.
// Each `DT_CALCRECT | DT_WORDBREAK` pass wraps the candidate against [rect]'s
// width, which is what makes the answer the real laid-out height.
void DrawWrappedTextEllipsized(HDC hdc, const std::wstring &text, RECT rect,
                               HFONT font, COLORREF color, int max_lines) {
  const int width = RectWidth(rect);
  if (text.empty() || max_lines <= 0 || width <= 0) {
    return;
  }
  HFONT old_font = static_cast<HFONT>(SelectObject(hdc, font));
  SetTextColor(hdc, color);
  auto measure_height = [&](const std::wstring &s) {
    RECT r = {0, 0, width, 0};
    DrawText(hdc, s.c_str(), -1, &r, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
    return static_cast<int>(r.bottom - r.top);
  };
  RECT line = {0, 0, width, 0};
  DrawText(hdc, L"Ag", -1, &line, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
  const int line_h = std::max(1, static_cast<int>(line.bottom - line.top));
  const int max_h = line_h * max_lines;
  std::wstring out = text;
  if (measure_height(out) > max_h) {
    const std::wstring ellipsis = L"\x2026";
    size_t lo = 0;
    size_t hi = text.size();
    while (lo < hi) {
      const size_t mid = (lo + hi + 1) / 2;
      if (measure_height(text.substr(0, mid) + ellipsis) <= max_h) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    out = text.substr(0, lo) + ellipsis;
  }
  DrawText(hdc, out.c_str(), -1, &rect, DT_WORDBREAK | DT_NOPREFIX);
  SelectObject(hdc, old_font);
}

// [active] is the *focused/engaged* chrome (accent fill). [fg_override] tints
// only the glyph, which is a different thing: the favorite star is accent when
// favourited but keeps a neutral background unless it is also focused — the
// same split the Flutter overlay draws, where `_button` takes an icon `color`
// independently of its `active` flag.
// Loads the Flutter bundle's tree-shaken MaterialIcons font as a private
// process font so the GDI overlay can draw the exact same glyphs as the shared
// Flutter overlay (shuffle / bolt) instead of the thinner Segoe MDL2 outlines.
bool MaterialIconsAvailable() {
  static const bool loaded = []() {
    wchar_t exe_path[MAX_PATH];
    const DWORD len = GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) {
      return false;
    }
    std::wstring path(exe_path, len);
    const size_t slash = path.find_last_of(L"\\/");
    if (slash == std::wstring::npos) {
      return false;
    }
    path.resize(slash + 1);
    path += L"data\\flutter_assets\\fonts\\MaterialIcons-Regular.otf";
    return AddFontResourceExW(path.c_str(), FR_PRIVATE, nullptr) > 0;
  }();
  return loaded;
}

void DrawMaterialIconButton(HDC hdc, const RECT &rect, wchar_t codepoint,
                            bool focused, bool on, int icon_size = 20) {
  constexpr COLORREF kIdleBg = RGB(18, 20, 28);
  // Matches the shared Flutter overlay's `Color.alphaBlend(accent 30%,
  // panel)` focus/active fallback and `AppColors.accentFill` pressed fill.
  constexpr COLORREF kActiveBg = RGB(52, 49, 96);
  constexpr COLORREF kPressedBg = RGB(111, 95, 236);
  const COLORREF bg = on ? kPressedBg : (focused ? kActiveBg : kIdleBg);
  const COLORREF fg =
      (focused || on) ? RGB(255, 255, 255) : RGB(232, 235, 244);
  FillRoundRectAA(hdc, rect, NativeScale(kNativeButtonRadius), bg);
  HFONT icon_font = UiFont(icon_size, FW_NORMAL, L"Material Icons");
  const std::wstring glyph(1, codepoint);
  DrawTextWithFont(hdc, glyph, rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                   icon_font, fg);
  DeleteObject(icon_font);
}

void DrawIconButton(HDC hdc, const RECT &rect, const std::wstring &icon,
                    bool active = false,
                    std::optional<COLORREF> fg_override = std::nullopt,
                    int radius = kNativeButtonRadius, int icon_size = 20,
                    std::optional<COLORREF> bg_override = std::nullopt) {
  const COLORREF bg =
      bg_override.value_or(active ? RGB(52, 49, 96) : RGB(18, 20, 28));
  const COLORREF fg = fg_override.value_or(active ? RGB(255, 255, 255)
                                                  : RGB(232, 235, 244));
  FillRoundRectAA(hdc, rect, NativeScale(radius), bg);
  HFONT icon_font = UiFont(icon_size, FW_NORMAL, L"Segoe MDL2 Assets");
  DrawTextWithFont(hdc, icon, rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                   icon_font, fg);
  DeleteObject(icon_font);
}

// "Enter fullscreen", drawn as four corner brackets pointing **outward**.
//
// Segoe MDL2's nearest glyph is `E740`, which on Windows 10/11 is a single
// two-headed diagonal arrow — not the four-corner icon every other surface uses
// (Material's `Icons.fullscreen`). Reported twice on VOD: "an arrow with two
// ends instead of icon 1". Drawn for the same reason as the exit glyph below, in
// the same button box and colours.
void DrawFullscreenEnterButton(HDC hdc, const RECT &rect, bool active = false,
                               int radius = kNativeButtonRadius) {
  const COLORREF bg = active ? RGB(52, 49, 96) : RGB(18, 20, 28);
  const COLORREF fg = active ? RGB(255, 255, 255) : RGB(232, 235, 244);
  FillRoundRectAA(hdc, rect, NativeScale(radius), bg);

  const int cx = (rect.left + rect.right) / 2;
  const int cy = (rect.top + rect.bottom) / 2;
  const int s = NativeScale(8);   // half the icon's box
  const int a = NativeScale(5);   // arm length
  const int t = std::max(2, NativeScale(2)); // stroke
  HPEN pen = CreatePen(PS_SOLID, t, fg);
  if (pen == nullptr) return;
  HGDIOBJ old_pen = SelectObject(hdc, pen);
  // Vertex on the outer corner, arms running inward: the bracket opens toward
  // the centre, matching the shared overlay's icon and the exit glyph mirrored.
  const POINT top_left[3] = {{cx - s, cy - s}, {cx - s + a, cy - s},
                             {cx - s, cy - s + a}};
  const POINT top_right[3] = {{cx + s, cy - s}, {cx + s - a, cy - s},
                              {cx + s, cy - s + a}};
  const POINT bottom_left[3] = {{cx - s, cy + s}, {cx - s + a, cy + s},
                                {cx - s, cy + s - a}};
  const POINT bottom_right[3] = {{cx + s, cy + s}, {cx + s - a, cy + s},
                                 {cx + s, cy + s - a}};
  for (const auto *corner : {top_left, top_right, bottom_left, bottom_right}) {
    MoveToEx(hdc, corner[0].x, corner[0].y, nullptr);
    LineTo(hdc, corner[1].x, corner[1].y);
    MoveToEx(hdc, corner[0].x, corner[0].y, nullptr);
    LineTo(hdc, corner[2].x, corner[2].y);
  }
  SelectObject(hdc, old_pen);
  DeleteObject(pen);
}

// "Leave fullscreen" / "return to a normal window", drawn as four corner
// brackets pointing **inward**.
//
// Segoe MDL2 has no such glyph: its pair is `E740` (a two-headed diagonal
// arrow) and `E73F` BackToWindow (two arrows pointing at each other). The two
// surfaces then disagreed — the shared Flutter overlay draws Material's
// `fullscreen_exit`, which is four brackets inward — so the same state looked
// like two different actions depending on which chrome was up. Drawn rather than
// set in a font, in the same button box and colours `DrawIconButton` uses.
void DrawFullscreenExitButton(HDC hdc, const RECT &rect, bool active = false,
                              int radius = kNativeButtonRadius) {
  const COLORREF bg = active ? RGB(52, 49, 96) : RGB(18, 20, 28);
  const COLORREF fg = active ? RGB(255, 255, 255) : RGB(232, 235, 244);
  FillRoundRectAA(hdc, rect, NativeScale(radius), bg);

  const int cx = (rect.left + rect.right) / 2;
  const int cy = (rect.top + rect.bottom) / 2;
  const int s = NativeScale(8);   // half the icon's box
  const int a = NativeScale(5);   // arm length
  const int t = std::max(2, NativeScale(2)); // stroke
  HPEN pen = CreatePen(PS_SOLID, t, fg);
  if (pen == nullptr) return;
  HGDIOBJ old_pen = SelectObject(hdc, pen);
  // The arms leave the vertex that sits **nearest the centre** and run out
  // toward the two edges, so the corner points in — the mirror of the enter
  // glyph, whose vertex is the outer corner. The earlier version put the vertex
  // on the edge and one arm along it, which read as a bracket with a spur rather
  // than Material's `fullscreen_exit`.
  const POINT top_left[3] = {{cx - s, cy - s + a},
                             {cx - s + a, cy - s + a},
                             {cx - s + a, cy - s}};
  const POINT top_right[3] = {{cx + s, cy - s + a},
                              {cx + s - a, cy - s + a},
                              {cx + s - a, cy - s}};
  const POINT bottom_left[3] = {{cx - s, cy + s - a},
                                {cx - s + a, cy + s - a},
                                {cx - s + a, cy + s}};
  const POINT bottom_right[3] = {{cx + s, cy + s - a},
                                 {cx + s - a, cy + s - a},
                                 {cx + s - a, cy + s}};
  for (const auto *corner : {top_left, top_right, bottom_left, bottom_right}) {
    // The middle point is the vertex; both arms leave it.
    MoveToEx(hdc, corner[0].x, corner[0].y, nullptr);
    LineTo(hdc, corner[1].x, corner[1].y);
    MoveToEx(hdc, corner[1].x, corner[1].y, nullptr);
    LineTo(hdc, corner[2].x, corner[2].y);
  }
  SelectObject(hdc, old_pen);
  DeleteObject(pen);
}

// "Picture in picture": Material's `picture_in_picture_alt` — a rounded frame
// with the inset screen at the bottom-right.
//
// Segoe MDL2 has no PiP glyph (the "Picture" codepoint is missing from some
// installed builds and renders as a placeholder box), so this used to be a text
// chip reading "PiP". Android and the Flutter overlay draw the Material icon,
// so the native bar draws the same picture at the same weight.
void DrawPictureInPictureButton(HDC hdc, const RECT &rect, bool active = false,
                                int radius = kNativeButtonRadius) {
  const COLORREF bg = active ? RGB(52, 49, 96) : RGB(18, 20, 28);
  const COLORREF fg = active ? RGB(255, 255, 255) : RGB(232, 235, 244);
  FillRoundRectAA(hdc, rect, NativeScale(radius), bg);

  const int cx = (rect.left + rect.right) / 2;
  const int cy = (rect.top + rect.bottom) / 2;
  const int s = NativeScale(8);              // half the icon's box
  const int h = NativeScale(5);              // half the frame's height
  const int t = std::max(2, NativeScale(2)); // frame stroke
  const RECT frame{cx - s, cy - h, cx + s, cy + h};
  // Ring first (outer filled, inner cut back to the button's own background),
  // then the screen flush inside the bottom-right corner — the same
  // construction as the rest of the drawn glyphs, so edges stay antialiased.
  FillRoundRectAA(hdc, frame, NativeScale(1), fg);
  const RECT inner{frame.left + t, frame.top + t, frame.right - t,
                   frame.bottom - t};
  FillRoundRectAA(hdc, inner, std::max(1, NativeScale(1)), bg);
  const int sw = NativeScale(5);
  const int sh = NativeScale(3);
  const RECT screen{frame.right - t - sw, frame.bottom - t - sh,
                    frame.right - t, frame.bottom - t};
  FillRoundRectAA(hdc, screen, std::max(1, NativeScale(1)), fg);
}

// Width of a text chip sized to its own label, the way every other overlay
// does it.
//
// The chip used to carry a hand-set width covering the *longest* label in its
// cycle, which meant every shorter label sat in an oversized box — visibly so
// once "Stretch" joined the aspect cycle and dragged "Fit" out to its width.
// The Flutter and Compose overlays wrap their content, and the Lua OSD measures
// (`text_button_width`); this makes the Windows chip agree with all three.
//
// Measured against a screen DC because `ComputeBottomLayout` runs outside a
// paint and has no device context of its own. It uses the same font
// `DrawTextButton` will draw with, so the number is the real glyph width rather
// than an estimate. Floored at an icon button's width so a two-letter label
// never renders narrower than the buttons beside it.
int MeasureTextChipWidth(const std::wstring &label) {
  // Cached per label. `ComputeBottomLayout` runs from the paint, the hit test
  // and the focus-ring walk — several times a frame while the overlay is up —
  // and creating a font plus a screen DC for each of those, to re-measure one
  // of five fixed strings, is work with a known answer. The key set is the
  // aspect cycle, so the map never grows past a handful of entries. UI thread
  // only, like everything else in this file's layout path.
  static std::map<std::wstring, int> cache;
  const auto hit = cache.find(label);
  if (hit != cache.end()) {
    return hit->second;
  }
  HDC screen = GetDC(nullptr);
  if (screen == nullptr) {
    return kNativeButtonWidth;
  }
  HFONT font = UiFont(13, FW_BOLD);
  HFONT old_font = static_cast<HFONT>(SelectObject(screen, font));
  SIZE size{};
  GetTextExtentPoint32(screen, label.c_str(), static_cast<int>(label.size()),
                       &size);
  SelectObject(screen, old_font);
  DeleteObject(font);
  ReleaseDC(nullptr, screen);
  const int width = size.cx + NativeScale(kNativeChipPaddingX) * 2;
  const int clamped =
      width < NativeScale(kNativeButtonWidth) ? NativeScale(kNativeButtonWidth) : width;
  cache.emplace(label, clamped);
  return clamped;
}

void DrawTextButton(HDC hdc, const RECT &rect, const std::wstring &label,
                    bool active = false) {
  const COLORREF bg = active ? RGB(52, 49, 96) : RGB(18, 20, 28);
  const COLORREF fg = active ? RGB(255, 255, 255) : RGB(232, 235, 244);
  FillRoundRectAA(hdc, rect, NativeScale(kNativeButtonRadius), bg);
  // Bold, matching the badges — a button label is a handful of short words at
  // 13px on top of moving video, and SemiBold left them looking thin next to
  // the badge row drawn a few pixels above.
  HFONT font = UiFont(13, FW_BOLD);
  DrawTextWithFont(hdc, label, rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                   font, fg);
  DeleteObject(font);
}

double RatioFromX(int x, const RECT &rect) {
  return std::clamp(static_cast<double>(x - rect.left) /
                        static_cast<double>(std::max(1, RectWidth(rect))),
                    0.0, 1.0);
}

// Whether the **top bar** draws the VOD description block under its title:
// only for a non-live route that actually carries a synopsis, so every live
// route and every description-less film keep the bar they always had. The key
// arrives empty on every push that has nothing to say (see
// UpdateNativeControlState), so this is the single gate the whole feature hangs
// off — height, region, paint and hit-test all read it through TopControlsHeight.
bool ShowsDescription() {
  return !g_native_control_state.is_live &&
         !g_native_control_state.description.empty();
}

int TopControlsHeight() {
  // The mini-player has no title bar: the picture is the chrome, and the top
  // band would eat a third of a ~360 px tall window.
  if (g_native_window_mini) {
    return 0;
  }
  int height = kNativeTopControlsHeight;
  if (ShowsDescription()) {
    height += kNativeDescriptionBlockHeight;
  }
  return NativeScale(height);
}

RECT TopControlsRect(const RECT &rect) {
  return RectFrom(0, 0, rect.right, TopControlsHeight());
}

bool HasLiveEpg() {
  return g_native_control_state.is_live &&
         !g_native_control_state.epg_now_title.empty() &&
         g_native_control_state.epg_now_stop_ms >
             g_native_control_state.epg_now_start_ms;
}

int BottomControlsHeight() {
  // One compact transport row; no scrubber/EPG/identity in the mini-player.
  if (g_native_window_mini) {
    return NativeScale(kNativeBottomControlsHeightMini);
  }
  if (g_native_control_state.is_live) {
    int height = HasLiveEpg() ? kNativeBottomControlsHeightLiveEpg
                              : kNativeBottomControlsHeightLive;
    // The identity run adds its own row above the strip, on the same terms as
    // the strip itself: only when there is something to say (see
    // ShowsChannelIdentity), so a non-zapping session's bar is unchanged.
    if (ShowsChannelIdentity()) {
      height += kNativeIdentityRowHeight + kNativeIdentityRowGap;
    }
    return NativeScale(height);
  }
  return NativeScale(kNativeBottomControlsHeightVod);
}

RECT BottomControlsRect(const RECT &rect) {
  return RectFrom(0, MaxInt(0, rect.bottom - BottomControlsHeight()),
                  rect.right, rect.bottom);
}

RECT OffsetRectToLocal(RECT rect, int dx, int dy) {
  rect.left -= dx;
  rect.right -= dx;
  rect.top -= dy;
  rect.bottom -= dy;
  return rect;
}

// Single source of truth for the bottom-bar geometry, shared by paint,
// hit-testing, the click-through region, and the menu anchor. The right cluster
// is laid out from the right edge leftward so hidden (contextual) buttons don't
// leave gaps.
struct BottomLayout {
  RECT bottom;
  int control_center_y = 0;
  RECT play;
  // Previous / next entry. The pair or neither, never one: a lone step button
  // has no direction to point in.
  bool has_step = false;
  RECT step_previous;
  RECT step_next;
  bool has_seek = false;
  RECT seek_back;
  RECT seek_forward;
  bool has_mute = true;
  RECT mute;
  bool has_volume = true;
  RECT volume; // thin slider track
  bool has_scrubber = false;
  RECT progress; // thin slider track
  RECT position_text;
  RECT duration_text;
  // The zap identity run ("12 · BBC One"), above the strip. Drawn only while
  // it says something the top bar's title does not.
  bool has_identity = false;
  RECT identity;
  // Live EPG strip (programme title + progress + next), where the scrubber
  // sits. One band: DrawLiveEpgStrip lays its three rows out inside it, so the
  // bar and the zap banner cannot end up with two different strips.
  bool has_epg = false;
  RECT epg;
  bool has_speed = false;
  bool has_audio = false;
  bool has_subtitles = false;
  bool has_aspect = true;
  bool has_info = true;
  bool has_pip = true;
  RECT speed;
  RECT audio;
  RECT subtitles;
  RECT aspect;
  RECT info;
  RECT fullscreen;
  // Picture-in-picture entry, left of the fullscreen button in the ordinary bar.
  RECT mini;
  // Mini-player bar (see the branch at the top of ComputeBottomLayout): no top
  // bar, one row, and its own restore/close affordances.
  bool is_mini = false;
  RECT restore;
  RECT close;
  bool has_go_live = false;
  RECT go_live; // live-only "jump to live edge" button
  bool has_favorite = false;
  RECT favorite;
  // The quick-list opener, left end of the right cluster (see
  // ComputeBottomLayout for why it sits there and not beside the star).
  bool has_quick_list = false;
  RECT quick_list;
  // Random zapping and the auto-switch ("zapping") toggles, left of the list.
  bool has_zap_modes = false;
  RECT zap_random;
  RECT zap_auto;
};

BottomLayout ComputeBottomLayout(const RECT &rect) {
  BottomLayout l;
  l.bottom = BottomControlsRect(rect);
  const int by = l.bottom.top;
  const int right = MaxInt(0, static_cast<int>(rect.right));
  const int kBtn = NativeScale(kNativeButtonWidth);
  const int kBtnHeight = NativeScale(kNativeButtonHeight);
  if (g_native_window_mini) {
    // Compact row: transport on the left, window affordances on the right. The
    // whole client area outside this bar drags the window (video surface
    // WndProc), so the bar must not cover more than the controls need.
    l.is_mini = true;
    const int cy = by + BottomControlsHeight() / 2;
    l.control_center_y = cy;
    const int top = cy - kBtnHeight / 2;
    const int bot = top + kBtnHeight;
    int x = NativeScale(16);
    l.play = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(8);
    // Same gate as the full bar: a route with no step target draws no pair.
    l.has_step = g_native_control_state.step_enabled;
    if (l.has_step) {
      l.step_previous = RectFrom(x, top, x + kBtn, bot);
      x += kBtn + NativeScale(8);
      l.step_next = RectFrom(x, top, x + kBtn, bot);
      x += kBtn + NativeScale(8);
    }
    l.mute = RectFrom(x, top, x + kBtn, bot);
    int rx = right - NativeScale(16);
    l.close = RectFrom(rx - kBtn, top, rx, bot);
    rx -= kBtn + NativeScale(8);
    l.restore = RectFrom(rx - kBtn, top, rx, bot);
    return l;
  }
  const bool live = g_native_control_state.is_live;
  // Control row sits 14px above the bottom edge (40px button height => centre
  // 34px from the bottom), matching the Flutter overlay's bottom padding.
  const int cy = by + (BottomControlsHeight() - NativeScale(34));
  l.control_center_y = cy;
  const int top = cy - kBtnHeight / 2;
  const int bot = top + NativeScale(kNativeButtonHeight);

  const int inset = NativeScale(20);
  int x = inset;
  l.play = RectFrom(x, top, x + kBtn, bot);
  x += kBtn + NativeScale(8);
  // The step pair sits in the transport beside play/pause, ahead of the seek
  // buttons - the music-player slot, and deliberately *not* in the right-hand
  // cluster with aspect and info: those are settings for the item on screen,
  // while these move between items. Same order as the shared Flutter overlay
  // (`player_overlay.dart`, the transport Row).
  l.has_step =
      g_native_control_state.step_enabled && !ControlHidden("previous_next");
  if (l.has_step) {
    l.step_previous = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(8);
    l.step_next = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(8);
  }
  l.has_seek = !live && !ControlHidden("seek10");
  if (l.has_seek) {
    l.seek_back = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(8);
    l.seek_forward = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(14);
  }
  l.has_mute = !ControlHidden("mute");
  if (l.has_mute) {
    l.mute = RectFrom(x, top, x + kBtn, bot);
    x += kBtn + NativeScale(8);
  }
  l.has_volume = !ControlHidden("volume");
  if (l.has_volume) {
    l.volume = RectFrom(x, cy - NativeScale(3), x + NativeScale(84),
                        cy + NativeScale(3));
  }

  int rx = right - inset;
  const auto place = [&](RECT &out, int w) {
    out = RectFrom(rx - w, top, rx, bot);
    rx -= w + NativeScale(8);
  };
  place(l.fullscreen, kBtn);
  l.has_pip = !ControlHidden("pip");
  if (l.has_pip) {
    place(l.mini, kBtn);
  }
  l.has_info = !ControlHidden("info");
  if (l.has_info) {
    place(l.info, kBtn);
  }
  // Sized to the label it is about to draw. `DrawTextButton` renders with
  // `DT_SINGLELINE` and no `DT_NOCLIP`, so a chip narrower than its text clips
  // rather than overflowing visibly — and a chip sized for the cycle's longest
  // label leaves every shorter one rattling around in it.
  l.has_aspect = !ControlHidden("aspect");
  if (l.has_aspect) {
    place(l.aspect,
          MeasureTextChipWidth(
              LocalizedAspectLabel(g_native_control_state.aspect_label)));
  }
  l.has_subtitles = !g_native_control_state.subtitle_tracks.empty() &&
                    !ControlHidden("subtitles");
  if (l.has_subtitles) {
    place(l.subtitles, kBtn);
  }
  l.has_audio = !g_native_control_state.audio_tracks.empty();
  if (l.has_audio) {
    place(l.audio, kBtn);
  }
  l.has_speed = !g_native_control_state.speed_options.empty();
  if (l.has_speed) {
    // Left as a constant: every speed label is within a few pixels of the
    // others ("0.5x" to "1.25x"), so there is no oversized-box problem to
    // solve, and `ShortSpeed` is defined below this function.
    place(l.speed, NativeScale(54));
  }
  // The favorite star, between "Go to live" and speed — the slot Android's
  // `RightCluster` puts it in. It used to live in the *top* bar among the
  // badges at compact size; here it is an ordinary member of this row and takes
  // the row's geometry, so all three overlays agree on place and size.
  l.has_favorite =
      g_native_control_state.can_favorite && !ControlHidden("favorite");
  if (l.has_favorite) {
    place(l.favorite, kBtn);
  }
  // "Go to live" button, shown only once behind the live edge; left end of the
  // right cluster. 92px carries the full label at 13px semibold (the old 54
  // sized a bare "LIVE").
  l.has_go_live = live && !g_native_control_state.live_synced;
  if (l.has_go_live) {
    place(l.go_live, NativeScale(92));
  }
  // The quick-list opener, **immediately left of "Go to live"** — the slot
  // every surface that draws its own chrome puts it in (Android `RightCluster`,
  // the shared Flutter cluster, the Linux Lua OSD). Placed last because this
  // cluster is laid out right-to-left, so "last placed" is "leftmost drawn".
  //
  // Gated on [ZapActive], not on `live` alone: a live route opened without a
  // `LiveZapController` — the EPG grid's own play path — has Dart decline
  // `zap:list`, and a button that does nothing is worse than no button. It is
  // the same predicate the key ring uses for Left and `G`, so the pointer
  // affordance and the keys can never disagree about whether the list exists.
  l.has_quick_list = ZapActive() && !ControlHidden("quick_list");
  if (l.has_quick_list) {
    place(l.quick_list, kBtn);
  }
  // The two mode toggles sit left of the list opener — the same order Android's
  // `RightCluster` draws (Random, then Zapping, then the list). Same gate: no
  // zap controller means no modes to toggle.
  l.has_zap_modes = ZapActive();
  if (l.has_zap_modes) {
    place(l.zap_auto, kBtn);
    place(l.zap_random, kBtn);
  }

  l.has_scrubber = !live;
  if (l.has_scrubber) {
    const int sy = by + NativeScale(30);
    const int time_w = NativeScale(62);
    l.position_text =
        RectFrom(inset, sy - NativeScale(12), inset + time_w,
                 sy + NativeScale(12));
    l.duration_text = RectFrom(right - inset - time_w, sy - NativeScale(12),
                               right - inset, sy + NativeScale(12));
    l.progress = RectFrom(inset + time_w + NativeScale(12),
                          sy - NativeScale(3),
                          right - inset - time_w - NativeScale(12),
                          sy + NativeScale(3));
  }

  // The live block sits in the upper part of the (taller) live bar, well clear
  // of the control row below: the identity run first when there is one, then
  // the programme strip. Mirrors the shared Flutter overlay's pointer metrics:
  // 36 top padding, identity row, 10 gap, programme strip, 8 gap, transport
  // row, 14 bottom padding.
  int ey = by + NativeScale(36);
  l.has_identity = ShowsChannelIdentity();
  if (l.has_identity) {
    l.identity = RectFrom(inset, ey, MaxInt(NativeScale(20), right - inset),
                          ey + NativeScale(kNativeIdentityRowHeight));
    ey += NativeScale(kNativeIdentityRowHeight + kNativeIdentityRowGap);
  }
  l.has_epg = HasLiveEpg();
  if (l.has_epg) {
    // Upstream's layout: one band, laid out inside by DrawLiveEpgStrip — the
    // same band the zap banner draws (PaintZapBanner), so the two agree.
    l.epg = RectFrom(inset, ey, MaxInt(NativeScale(20), right - inset),
                     ey + NativeScale(kNativeEpgStripHeight));
  }
  return l;
}

int MenuAnchorX(const BottomLayout &l) {
  switch (g_native_control_state.open_menu) {
  case NativeMenuKind::kAudio:
    return (l.audio.left + l.audio.right) / 2;
  case NativeMenuKind::kSubtitles:
    return (l.subtitles.left + l.subtitles.right) / 2;
  case NativeMenuKind::kSpeed:
    return (l.speed.left + l.speed.right) / 2;
  case NativeMenuKind::kZapPace:
    // The bolt the hold was on, so the panel appears above the control the
    // user is still pressing.
    return (l.zap_auto.left + l.zap_auto.right) / 2;
  default:
    return (l.fullscreen.left + l.fullscreen.right) / 2;
  }
}

// What the quick-list button sends: members of the shared zap vocabulary,
// parsed by Dart's `parseZapCommand` exactly like the ones Left and `G` send.
//
// **It toggles**, unlike Android's, and the difference is forced by what the
// chrome does on each surface. Opening the list stands the chrome down on
// Android and Linux, so the button is off screen while the list is up and one
// command is all it can ever send; this surface deliberately leaves the chrome
// alone (the panel is banded clear of the bars, and the key ring claims the
// arrows whether they are up or not), so the button stays under the pointer —
// and a visible control whose second click does nothing reads as broken. This
// is also the only way a mouse-only user closes the list: the panel itself is
// not a hit target, by design, so otherwise only Escape would shut it.
std::string QuickListToggleCommand() {
  return QuickListShown() ? "zap:close" : "zap:list";
}

// The overlay is three rows for arrow-key navigation: Back on top, the VOD
// scrubber beneath it, and the transport/utility row at the bottom. Up/Down
// step between rows; Left/Right walk within a row (and, on the scrubber, seek).
// Live has no scrubber, so row 1 is simply absent there and Up/Down step
// Back <-> transport exactly as the old two-row form did.
int FocusRowOf(NativeFocusItem item) {
  switch (item) {
  case NativeFocusItem::kBack:
    return 0;
  case NativeFocusItem::kScrubber:
    return 1;
  default:
    return 2;
  }
}

std::vector<NativeFocusItem> FocusableItems(const BottomLayout &l) {
  std::vector<NativeFocusItem> out;
  // The mini bar has no Back/top bar and no settings cluster; its ring is just
  // the row it draws, in visual order.
  if (l.is_mini) {
    out.push_back(NativeFocusItem::kPlay);
    if (l.has_step) {
      out.push_back(NativeFocusItem::kStepPrevious);
      out.push_back(NativeFocusItem::kStepNext);
    }
    out.push_back(NativeFocusItem::kMute);
    out.push_back(NativeFocusItem::kRestore);
    out.push_back(NativeFocusItem::kClose);
    return out;
  }
  out.push_back(NativeFocusItem::kBack);
  if (l.has_scrubber) out.push_back(NativeFocusItem::kScrubber);
  out.push_back(NativeFocusItem::kPlay);
  if (l.has_step) {
    out.push_back(NativeFocusItem::kStepPrevious);
    out.push_back(NativeFocusItem::kStepNext);
  }
  if (l.has_seek) {
    out.push_back(NativeFocusItem::kSeekBack);
    out.push_back(NativeFocusItem::kSeekForward);
  }
  if (l.has_mute) out.push_back(NativeFocusItem::kMute);
  // Match visual order: the quick-list opener is leftmost in the right
  // cluster, then "Go to live" and the favourite star, then speed/audio/CC,
  // aspect, info, and fullscreen.
  if (l.has_zap_modes) {
    out.push_back(NativeFocusItem::kZapRandom);
    out.push_back(NativeFocusItem::kZapAuto);
  }
  if (l.has_quick_list) out.push_back(NativeFocusItem::kQuickList);
  if (l.has_go_live) out.push_back(NativeFocusItem::kGoLive);
  if (l.has_favorite) out.push_back(NativeFocusItem::kFavorite);
  if (l.has_speed) out.push_back(NativeFocusItem::kSpeed);
  if (l.has_audio) out.push_back(NativeFocusItem::kAudio);
  if (l.has_subtitles) out.push_back(NativeFocusItem::kSubtitles);
  if (l.has_aspect) out.push_back(NativeFocusItem::kAspect);
  if (l.has_info) out.push_back(NativeFocusItem::kInfo);
  if (l.has_pip) out.push_back(NativeFocusItem::kMiniPlayer);
  out.push_back(NativeFocusItem::kFullscreen);
  return out;
}

std::string CommandForFocusedItem(NativeFocusItem item) {
  switch (item) {
  case NativeFocusItem::kBack:
    return "back";
  // The scrubber has no OK action: Left/Right seek (handled before the command
  // path), and OK is a deliberate no-op rather than a second play/pause.
  case NativeFocusItem::kScrubber:
    return "show";
  case NativeFocusItem::kFavorite:
    return "favorite";
  case NativeFocusItem::kPlay:
    return "playPause";
  // The **existing** zap vocabulary, deliberately: `zap:down` is
  // `channelDown` (Previous) and `zap:up` is `channelUp` (Next) in
  // `player/zap_command.dart`, and the route dispatches both to the live
  // cursor or the VOD step list. Reusing them means this surface invents no
  // command of its own, and the direction rule - which reads backwards
  // between PgUp/PgDn and live/VOD - stays in exactly one place.
  case NativeFocusItem::kStepPrevious:
    return "zap:down";
  case NativeFocusItem::kStepNext:
    return "zap:up";
  case NativeFocusItem::kSeekBack:
    return "seekBack";
  case NativeFocusItem::kSeekForward:
    return "seekForward";
  case NativeFocusItem::kMute:
    return "muteToggle";
  case NativeFocusItem::kSpeed:
    return "menu:speed";
  case NativeFocusItem::kAudio:
    return "menu:audio";
  case NativeFocusItem::kSubtitles:
    return "menu:subtitles";
  case NativeFocusItem::kAspect:
    return "aspect";
  case NativeFocusItem::kInfo:
    return "info";
  case NativeFocusItem::kFullscreen:
    return "fullscreen";
  case NativeFocusItem::kMiniPlayer:
    return "miniPlayer";
  // Restoring is the same toggle in the other direction; both land in Dart's
  // `miniPlayer` command so `_isNativeMiniPlayer` stays the one owner of the
  // state.
  case NativeFocusItem::kRestore:
    return "miniPlayer";
  // Handled natively before it reaches the command channel: a post to WM_CLOSE
  // runs the same close-to-tray policy as the window's X button.
  case NativeFocusItem::kClose:
    return "closeWindow";
  case NativeFocusItem::kQuickList:
    return QuickListToggleCommand();
  case NativeFocusItem::kZapRandom:
    return "zap:random";
  case NativeFocusItem::kZapAuto:
    return "zap:auto";
  case NativeFocusItem::kGoLive:
    return "goLive";
  }
  return "show";
}

void EnsureSelectedMenuVisible();

void ApplyOverlayOwnedCommand(HWND controls_hwnd,
                              HWND owner_hwnd,
                              const std::string &command) {
  if (command.rfind("menu:", 0) == 0) {
    const NativeMenuKind kind = command == "menu:audio"
                                    ? NativeMenuKind::kAudio
                                : command == "menu:subtitles"
                                    ? NativeMenuKind::kSubtitles
                                : command == "menu:speed"
                                    ? NativeMenuKind::kSpeed
                                : command == "menu:pace"
                                    ? NativeMenuKind::kZapPace
                                    : NativeMenuKind::kNone;
    if (g_native_control_state.open_menu == kind) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
    } else {
      g_native_control_state.open_menu = kind;
      g_native_control_state.info_open = false;
      g_native_menu_scroll_offset = 0;
      EnsureSelectedMenuVisible();
    }
    if (owner_hwnd) {
      KillTimer(owner_hwnd, kNativeControlsHideTimer);
      PostMessage(owner_hwnd, kNativeControlsLayoutMessage, 0, 0);
    }
    if (controls_hwnd) {
      InvalidateRect(controls_hwnd, nullptr, FALSE);
    }
    return;
  }

  if (command == "info") {
    g_native_control_state.info_open = !g_native_control_state.info_open;
    if (g_native_control_state.info_open) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
    }
    if (owner_hwnd) {
      KillTimer(owner_hwnd, kNativeControlsHideTimer);
      PostMessage(owner_hwnd, kNativeControlsLayoutMessage, 0, 0);
    }
    if (controls_hwnd) {
      InvalidateRect(controls_hwnd, nullptr, FALSE);
    }
  }
}

int MenuVisibleRowCount() {
  const auto &options = MenuOptions(g_native_control_state.open_menu);
  if (options.empty()) {
    return 1;
  }
  return std::clamp(static_cast<int>(options.size()), 1, kNativeMenuMaxRows);
}

int MenuMaxScrollOffset() {
  const auto &options = MenuOptions(g_native_control_state.open_menu);
  return MaxInt(0, static_cast<int>(options.size()) - kNativeMenuMaxRows);
}

void ClampMenuScrollOffset() {
  g_native_menu_scroll_offset =
      std::clamp(g_native_menu_scroll_offset, 0, MenuMaxScrollOffset());
}

void EnsureSelectedMenuVisible() {
  const auto &options = MenuOptions(g_native_control_state.open_menu);
  const auto &selected_id = MenuSelectedId(g_native_control_state.open_menu);
  int selected = -1;
  for (size_t i = 0; i < options.size(); i++) {
    if (options[i].id == selected_id) {
      selected = static_cast<int>(i);
      break;
    }
  }
  if (selected < 0) {
    ClampMenuScrollOffset();
    return;
  }
  if (selected < g_native_menu_scroll_offset) {
    g_native_menu_scroll_offset = selected;
  } else if (selected >= g_native_menu_scroll_offset + kNativeMenuMaxRows) {
    g_native_menu_scroll_offset = selected - kNativeMenuMaxRows + 1;
  }
  ClampMenuScrollOffset();
}

RECT MenuRect(const RECT &rect, int anchor_x) {
  const auto &options = MenuOptions(g_native_control_state.open_menu);
  const int width = RectWidth(rect);
  const int height = RectHeight(rect);
  const int menu_width =
      std::min(NativeScale(kNativeMenuWidth), MaxInt(1, width - NativeScale(24)));
  const int rows =
      std::clamp(static_cast<int>(options.empty() ? 1 : options.size()), 1,
                 kNativeMenuMaxRows);
  const int menu_height = NativeScale(kNativeMenuHeaderHeight) +
                          rows * NativeScale(kNativeMenuRowHeight) +
                          NativeScale(kNativeMenuPadding);
  const int menu_left =
      std::clamp(anchor_x - (menu_width / 2), NativeScale(12),
                 MaxInt(NativeScale(12), width - menu_width - NativeScale(12)));
  const int menu_top =
      MaxInt(8, height - BottomControlsHeight() - menu_height - 8);
  return RectFrom(menu_left, menu_top, menu_left + menu_width,
                  menu_top + menu_height);
}

RECT CurrentMenuRect(const RECT &rect) {
  if (g_native_control_state.open_menu == NativeMenuKind::kNone) {
    return RectFrom(0, 0, 0, 0);
  }
  const BottomLayout layout = ComputeBottomLayout(rect);
  return MenuRect(rect, MenuAnchorX(layout));
}

// Row geometry inside the list menu, in the panel's local pixels.
//
// **Every offset here must be `NativeScale`d.** `MenuRect` sizes the panel from
// scaled constants and `UiFont` scales the text drawn into it, but this list
// used to step by the raw logical constants — so at 150% DPI the panel came out
// 369px tall while the five rows it was sized for spanned only 236px, leaving
// the bottom half of the menu empty and unclickable. The failure looked exactly
// like "the window is tall but the speeds only fill half of it", and it hit the
// hit-test too, because `NativeControlsWndProc` reads this same function: paint
// and click agreed, so the dead band was uniformly dead rather than
// mis-registered.
std::vector<RECT> MenuOptionRects(const RECT &rect) {
  std::vector<RECT> out;
  const int visible_rows = MenuVisibleRowCount();
  const int left = NativeScale(10);
  const int right = rect.right - NativeScale(10);
  int top = NativeScale(kNativeMenuHeaderHeight);
  for (int i = 0; i < visible_rows; i++) {
    out.push_back(RectFrom(left, top, right,
                         top + NativeScale(kNativeMenuRowHeight) -
                             NativeScale(4)));
    top += NativeScale(kNativeMenuRowHeight);
  }
  return out;
}

// Tiers match Kotlin `PlayerUiState.resolutionBadge`, Swift
// `BadgeFormatting.resolutionBadge` and Dart `resolutionBadgeLabel`. They are
// deliberately loose: a 1088-tall or 1912-wide stream (both common from IPTV
// providers) is still 1080p, which the old exact `h >= 1080` test called 720p.
std::wstring ResolutionBadge() {
  const int w = g_native_control_state.video_width;
  const int h = g_native_control_state.video_height;
  if (w <= 0 || h <= 0) {
    return L"";
  }
  if (h >= 2000 || w >= 3500) {
    return L"4K";
  }
  if (h >= 1400 || w >= 2400) {
    return L"1440p";
  }
  if (h >= 1000 || w >= 1800) {
    return L"1080p";
  }
  if (h >= 700 || w >= 1200) {
    return L"720p";
  }
  return L"SD";
}

std::wstring HdrBadge() {
  const std::wstring &dr = g_native_control_state.dynamic_range;
  if (dr.find(L"Dolby") != std::wstring::npos ||
      dr.find(L"DV") != std::wstring::npos) {
    return L"DV";
  }
  if (dr.find(L"HDR10+") != std::wstring::npos) {
    return L"HDR10+";
  }
  if (dr.find(L"HDR10") != std::wstring::npos) {
    return L"HDR10";
  }
  if (dr.find(L"HLG") != std::wstring::npos) {
    return L"HLG";
  }
  if (dr.find(L"HDR") != std::wstring::npos) {
    return L"HDR";
  }
  return L"";
}

std::wstring FormatFps(double fps) {
  if (fps <= 0.0) {
    return L"";
  }
  wchar_t buffer[32];
  if (std::abs(fps - std::round(fps)) < 0.01) {
    swprintf_s(buffer, L"%.0f fps", fps);
  } else {
    swprintf_s(buffer, L"%.3f fps", fps);
    std::wstring text(buffer);
    const size_t space = text.find(L' ');
    std::wstring number = text.substr(0, space);
    while (!number.empty() && number.back() == L'0') {
      number.pop_back();
    }
    if (!number.empty() && number.back() == L'.') {
      number.pop_back();
    }
    return number + L" fps";
  }
  return buffer;
}

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

// One locale attribute as text, or empty when Windows has nothing for it.
std::wstring LocaleInfoString(LCTYPE type) {
  wchar_t buffer[128];
  int n = GetLocaleInfoEx(LOCALE_NAME_USER_DEFAULT, type, buffer, 128);
  return n > 1 ? std::wstring(buffer) : std::wstring();
}

// The long date for **now**, produced by NLS from the user's own picture
// (`LOCALE_SLONGDATE`, e.g. `d MMMM yyyy 'г.'`). Letting GetDateFormatEx apply
// the mask is what inflects the month - NLS reads a day number next to a full
// month name and prints the genitive ("6 октября 2026 г."), where the standalone
// month constant is nominative ("Октябрь"). Rebuilding the date from month
// constants in Dart is exactly how the badge once printed "6 октябрь 2026 г.".
std::wstring LongDateNow() {
  SYSTEMTIME st{};
  GetLocalTime(&st);
  const std::wstring picture = LocaleInfoString(LOCALE_SLONGDATE);
  wchar_t date[128];
  const int n = GetDateFormatEx(
      LOCALE_NAME_USER_DEFAULT, picture.empty() ? DATE_LONGDATE : 0, &st,
      picture.empty() ? nullptr : picture.c_str(), date, 128, nullptr);
  return n > 0 ? std::wstring(date) : std::wstring();
}

std::wstring ShortTimeNow() {
  SYSTEMTIME st{};
  GetLocalTime(&st);
  const std::wstring picture = LocaleInfoString(LOCALE_SSHORTTIME);
  wchar_t time[64];
  const int n = GetTimeFormatEx(
      LOCALE_NAME_USER_DEFAULT, picture.empty() ? TIME_NOSECONDS : 0, &st,
      picture.empty() ? nullptr : picture.c_str(), time, 64);
  return n > 0 ? std::wstring(time) : std::wstring();
}

// UTF-8 for the method-channel boundary: `EncodableValue` carries `std::string`,
// never `std::wstring`, and the regional date this runner sends Dart is the
// first thing on that channel that is not ASCII (Cyrillic month and weekday
// names).
std::string ToUtf8(const std::wstring &text) {
  if (text.empty()) {
    return std::string();
  }
  const int size = WideCharToMultiByte(
      CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), nullptr, 0,
      nullptr, nullptr);
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

// The regional date/time format, as the Dart overlay needs it
// (`clock_format.dart`): the long date **already formatted by NLS for today**,
// plus the short-time picture and the AM/PM designators. Only the time travels
// as a picture, because it ticks - Dart formats that one each minute - while the
// date is constant for the day and is best left to the same
// `GetDateFormatEx` the GDI badge calls, so the two cannot disagree.
//
// `shortDate` is the `LOCALE_SSHORTDATE` picture (`dd.MM.yyyy`, `M/d/yyyy`) with
// no date applied - the clock badge has no use for it, but the VOD card does:
// a provider's `2026-09-29` is printed back the machine's way
// (`release_date.dart`'s `formatReleaseDate`) instead of in the portal's own
// shape.
flutter::EncodableMap ClockFormatMap() {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("longDate")] =
      flutter::EncodableValue(ToUtf8(LongDateNow()));
  map[flutter::EncodableValue("shortTime")] =
      flutter::EncodableValue(ToUtf8(LocaleInfoString(LOCALE_SSHORTTIME)));
  map[flutter::EncodableValue("am")] =
      flutter::EncodableValue(ToUtf8(LocaleInfoString(LOCALE_S1159)));
  map[flutter::EncodableValue("pm")] =
      flutter::EncodableValue(ToUtf8(LocaleInfoString(LOCALE_S2359)));
  map[flutter::EncodableValue("shortDate")] =
      flutter::EncodableValue(ToUtf8(LocaleInfoString(LOCALE_SSHORTDATE)));
  return map;
}

// Date + time for the top-bar clock badge, in the user's Windows regional
// format - the OS long date plus its short time, e.g.
// "пятница, 6 октября 2026 г. · 12:34". This used to be a C-locale `wcsftime`
// with `%a %#d %b · %H:%M`, so the badge was English on a non-English desktop;
// the Dart overlay's `playerClockLabel` now reads the same settings through
// `iptvs/clock`, and the two share these two helpers so they cannot diverge.
std::wstring FormatClock() {
  const std::wstring date = LongDateNow();
  const std::wstring time = ShortTimeNow();
  if (date.empty() || time.empty()) {
    return L"";
  }
  return date + L" · " + time;
}

// Wall-clock HH:mm for EPG programme start/stop labels.
std::wstring FormatClockHm(double epoch_ms) {
  if (epoch_ms <= 0.0) {
    return L"";
  }
  std::time_t t = static_cast<std::time_t>(epoch_ms / 1000.0);
  std::tm local{};
  if (localtime_s(&local, &t) != 0) {
    return L"";
  }
  wchar_t buffer[16];
  if (wcsftime(buffer, 16, L"%H:%M", &local) == 0) {
    return L"";
  }
  return buffer;
}

// Badge form of the frame rate: "25fps" / "23.976fps", **no space** — matching
// Kotlin `fpsBadge`, Swift `BadgeFormatting.fpsBadge` and Dart `fpsBadgeLabel`.
// The info panel keeps [FormatFps]'s spaced "25 fps", which is a reading line
// rather than a badge (the natives split it the same way).
std::wstring FpsBadge(double fps) {
  std::wstring text = FormatFps(fps);
  const size_t space = text.find(L' ');
  if (space != std::wstring::npos) {
    text.erase(space, 1);
  }
  return text;
}

std::wstring TruncateBadge(const std::wstring &text, size_t max_len) {
  if (text.size() <= max_len) {
    return text;
  }
  return text.substr(0, max_len - 1) + L"…";
}

std::vector<std::pair<std::wstring, std::wstring>> InfoRows() {
  std::vector<std::pair<std::wstring, std::wstring>> rows;
  const auto &s = g_native_control_state;
  if (s.video_width > 0 && s.video_height > 0) {
    rows.push_back({Tr(L"Resolution", L"Разрешение"),
                    std::to_wstring(s.video_width) + L"×" +
                        std::to_wstring(s.video_height)});
  }
  const std::wstring fps = FormatFps(s.fps);
  if (!fps.empty()) {
    rows.push_back({Tr(L"Frame rate", L"Частота кадров"), fps});
  }
  if (!s.dynamic_range.empty()) {
    rows.push_back({Tr(L"Dynamic range", L"Динамический диапазон"),
                    s.dynamic_range});
  }
  if (!s.video_codec.empty()) {
    rows.push_back({Tr(L"Video", L"Видео"), s.video_codec});
  }
  if (!s.audio_codec.empty() || !s.audio_channels.empty()) {
    std::wstring audio = s.audio_codec;
    if (!s.audio_channels.empty()) {
      if (!audio.empty()) {
        audio += L" ";
      }
      audio += s.audio_channels;
    }
    rows.push_back({Tr(L"Audio", L"Аудио"), audio});
  }
  return rows;
}

bool HasInfoPanel() {
  return g_native_control_state.info_open && !InfoRows().empty();
}

RECT InfoPanelRect(const RECT &rect) {
  const int rows = static_cast<int>(InfoRows().size());
  const int width = NativeScale(224);
  const int height =
      NativeScale(12) + NativeScale(28) + rows * NativeScale(22) +
      NativeScale(10);
  const int left =
      MaxInt(NativeScale(12), static_cast<int>(rect.right) - NativeScale(14) -
                                  width);
  const int top = TopControlsHeight() + NativeScale(10);
  return RectFrom(left, top, left + width, top + height);
}

void DrawSlider(HDC hdc, const RECT &track, double ratio, int thumb_radius) {
  const int cy = (track.top + track.bottom) / 2;
  const int h3 = NativeScale(3);
  FillRoundRectAA(hdc, RectFrom(track.left, cy - h3, track.right, cy + h3),
                  NativeScale(6), RGB(39, 43, 58));
  const int fill_x =
      track.left + static_cast<int>(RectWidth(track) * std::clamp(ratio, 0.0,
                                                                  1.0));
  FillRoundRectAA(hdc, RectFrom(track.left, cy - h3, fill_x, cy + h3),
                  NativeScale(6), RGB(123, 108, 246));
  // A square of side 2r at radius r is a circle — and now a smooth one.
  const int tr = NativeScale(thumb_radius);
  FillRoundRectAA(hdc, RectFrom(fill_x - tr, cy - tr, fill_x + tr, cy + tr),
                  tr, RGB(154, 141, 255));
}

// Draws a pill badge ending at [right_edge]; returns the horizontal space it
// consumed (badge width + trailing gap) so callers can stack badges leftward.
// [aa] is false for a badge drawn inside a floating panel, whose background
// GDI has just laid down with its alpha still at 0 — the antialiased
// compositor would read that as transparent and blend into nothing. Same
// split as FillRoundRectMaybeAA, which is declared below this and so cannot
// be called from here.
int DrawBadge(HDC hdc, int right_edge, int center_y, const std::wstring &text,
              COLORREF bg, COLORREF fg, bool aa = true) {
  HFONT font = UiFont(11, FW_BOLD);
  HFONT old_font = static_cast<HFONT>(SelectObject(hdc, font));
  SIZE size{};
  GetTextExtentPoint32(hdc, text.c_str(), static_cast<int>(text.size()),
                       &size);
  SelectObject(hdc, old_font);
  const int width = size.cx + NativeScale(18);
  const RECT badge =
      RectFrom(right_edge - width, center_y - NativeScale(11), right_edge,
               center_y + NativeScale(11));
  if (aa) {
    FillRoundRectAA(hdc, badge, NativeScale(7), bg);
  } else {
    FillRoundRect(hdc, badge, NativeScale(7), bg);
  }
  DrawTextWithFont(hdc, text, badge, DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                   font, fg);
  DeleteObject(font);
  return width + 8;
}

std::wstring ShortSpeed(const std::string &id) {
  if (id.empty()) {
    return L"1×";
  }
  const double value = atof(id.c_str());
  wchar_t buffer[16];
  if (std::abs(value - std::round(value)) < 0.01) {
    swprintf_s(buffer, L"%.0f×", value);
    return buffer;
  }
  swprintf_s(buffer, L"%.2f×", value);
  std::wstring text(buffer);
  const size_t mult = text.find(L'×');
  std::wstring number = text.substr(0, mult);
  while (!number.empty() && number.back() == L'0') {
    number.pop_back();
  }
  if (!number.empty() && number.back() == L'.') {
    number.pop_back();
  }
  return number + L"×";
}

std::wstring TrimmedText(const std::wstring &value) {
  const wchar_t *kSpace = L" \t\r\n";
  const size_t begin = value.find_first_not_of(kSpace);
  if (begin == std::wstring::npos) {
    return L"";
  }
  const size_t end = value.find_last_not_of(kSpace);
  return value.substr(begin, end - begin + 1);
}

int MeasureTextWidth(HDC hdc, const std::wstring &text, HFONT font) {
  HFONT old_font = static_cast<HFONT>(SelectObject(hdc, font));
  SIZE size{};
  GetTextExtentPoint32(hdc, text.c_str(), static_cast<int>(text.size()),
                       &size);
  SelectObject(hdc, old_font);
  return static_cast<int>(size.cx);
}

// `12 · BBC One`, or just the name when the provider gave no number. Falls
// back to the route's own title when the cursor has no name yet, exactly as
// Kotlin `channelIdentityLabel()` and the Lua OSD's
// `channel_identity_label()` do.
std::wstring ChannelIdentityLabel() {
  const NativeZapState &z = g_native_zap_state;
  std::wstring name = TrimmedText(z.channel_name);
  if (name.empty()) {
    name = TrimmedText(g_native_control_state.title);
  }
  if (name.empty()) {
    return L"";
  }
  if (!z.has_channel_number) {
    return name;
  }
  return std::to_wstring(z.channel_number) + L" \x00B7 " + name;
}

// [aa] picks between the antialiased compositor and GDI's own aliased fill.
// The split is not cosmetic: FillRoundRectAA blends against the destination's
// alpha, which is only correct over pixels this overlay wrote itself (the
// bars' gradient backdrop). Inside a floating panel the background came from
// GDI with its alpha still at 0 — NormalizeNativeControlBitmapAlpha fixes that
// at the very end of the paint — so blending there would read the panel as
// transparent. Same split PaintListMenu and PaintInfoPanel already make.
void FillRoundRectMaybeAA(HDC hdc, const RECT &rect, int radius,
                          COLORREF color, bool aa) {
  if (aa) {
    FillRoundRectAA(hdc, rect, radius, color);
  } else {
    FillRoundRect(hdc, rect, radius, color);
  }
}

// The three-row live EPG strip — programme title with its HH:mm – HH:mm
// right-aligned opposite it, a thin elapsed-progress bar, then
// "Next · HH:mm – HH:mm · title" — drawn between [x1] and [x2] with its top
// edge at [top_y]. Returns the height it consumed.
//
// Shared by the bottom bar and the zap banner for exactly the reason Kotlin
// shares one composable between `BottomBar` and `ZapBanner`, and the Lua OSD
// one `draw_live_epg_strip`: a channel seen through the banner and the same
// channel seen with the chrome up must read identically. This is the fifth
// surface that has to agree about this strip (docs/player.md), and a second
// copy inside one file would be the easiest of all of them to let drift.
int DrawLiveEpgStrip(HDC hdc, int x1, int x2, int top_y,
                     const std::wstring &now_title, double now_start_ms,
                     double now_stop_ms, const std::wstring &next_title,
                     double next_start_ms, double next_stop_ms, bool aa) {
  const int title_h = NativeScale(20);
  const int gap = NativeScale(6);
  const int progress_h = NativeScale(4);
  const int next_h = NativeScale(18);
  const int meta_font_size = 12;
  HFONT meta_font = UiFont(meta_font_size, FW_NORMAL);
  const std::wstring range = FormatClockHm(now_start_ms) + L" \x2013 " +
                             FormatClockHm(now_stop_ms);
  // The range is rigid and takes its natural width (Flutter lays the row out
  // as Expanded(title) + SizedBox(8) + Text(range)); measuring it here is what
  // stops HH:mm - HH:mm from being clipped at non-100% display scaling.
  const int range_w = MeasureTextWidth(hdc, range, meta_font);
  const int title_right = MaxInt(x1 + 4, x2 - range_w - NativeScale(8));
  HFONT title_font = UiFont(14, FW_SEMIBOLD);
  DrawTextWithFont(hdc, now_title,
                   RectFrom(x1, top_y, title_right, top_y + title_h),
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                   title_font, kNativeTextHiColor);
  DeleteObject(title_font);

  DrawTextWithFont(hdc, range,
                   RectFrom(x2 - range_w, top_y, x2, top_y + title_h),
                   DT_RIGHT | DT_VCENTER | DT_SINGLELINE, meta_font,
                   kNativeTextLoColor);

  // Programme progress: a thin track + elapsed fill (no thumb), 6px below the
  // title row and 4px tall, matching the Flutter overlay.
  const double span = std::max(1.0, now_stop_ms - now_start_ms);
  const double progress = std::clamp(
      (static_cast<double>(NowMs()) - now_start_ms) / span, 0.0, 1.0);
  const int track_top = top_y + title_h + gap;
  const int track_cy = track_top + progress_h / 2;
  const int half_progress = std::max(1, progress_h / 2);
  FillRoundRectMaybeAA(
      hdc, RectFrom(x1, track_cy - half_progress, x2, track_cy + half_progress),
      half_progress, RGB(39, 43, 58), aa);
  const int fill_x = x1 + static_cast<int>((x2 - x1) * progress);
  if (fill_x > x1) {
    FillRoundRectMaybeAA(
        hdc, RectFrom(x1, track_cy - half_progress, fill_x,
                      track_cy + half_progress),
        half_progress, kNativeAccentColor, aa);
  }

  if (!next_title.empty()) {
    // "Next · HH:mm – HH:mm · title" — the one next-programme format the app
    // uses (Kotlin `LiveEpgStrip`, Swift `playerEpgNextLabel`, Dart
    // `_liveEpgStrip`, the Lua OSD).
    const std::wstring next_range = FormatClockHm(next_start_ms) +
                                    L" \x2013 " + FormatClockHm(next_stop_ms);
    DrawTextWithFont(hdc,
                     Tr(L"Next \x00B7 ", L"Далее \x00B7 ") + next_range +
                         L" \x00B7 " + next_title,
                     RectFrom(x1, top_y + title_h + gap + progress_h + gap, x2,
                              top_y + title_h + gap + progress_h + gap +
                                  next_h),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     meta_font, kNativeTextLoColor);
  }
  DeleteObject(meta_font);
  return NativeScale(kNativeEpgStripHeight);
}

// `12 · BBC One`, with the half-typed channel number leading it (accent, and
// the headline while it exists — mid-entry the number being built is the thing
// the user is looking at) and either a transient note or the `position/total`
// place in the launch range trailing it.
//
// Shared by the bottom bar and the banner, field for field with Kotlin
// `ChannelIdentityRow` and the Lua OSD's `draw_channel_identity_row`.
void DrawChannelIdentityRow(HDC hdc, const RECT &row) {
  const NativeZapState &z = g_native_zap_state;
  const std::wstring identity = ChannelIdentityLabel();
  if (identity.empty() && z.digits.empty() && z.message.empty()) {
    return;
  }
  int x = static_cast<int>(row.left);
  const int right = static_cast<int>(row.right);

  if (!z.digits.empty()) {
    HFONT digit_font = UiFont(24, FW_BOLD);
    const int width = MeasureTextWidth(hdc, z.digits, digit_font);
    DrawTextWithFont(hdc, z.digits,
                     RectFrom(x, row.top, x + width, row.bottom),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE, digit_font,
                     kNativeAccentColor);
    DeleteObject(digit_font);
    x += width + NativeScale(12);
  }

  // The trailing run is measured first: it is right-anchored, and the identity
  // between them takes whatever is left (Compose's `weight(1f)`).
  std::wstring trailing;
  COLORREF trailing_color = kNativeTextLoColor;
  if (!z.message.empty()) {
    trailing = z.message;
    trailing_color = kNativeLiveColor;
  } else if (z.position > 0 && z.total > 0) {
    trailing = std::to_wstring(z.position) + L"/" + std::to_wstring(z.total);
  }
  // The Flutter row gives the identity text `Expanded` (flex 1) and the
  // trailing count/message `Flexible` (also flex 1, after an 8px gap). With a
  // short trailing run (1/37) that places it near the middle of the bar, well
  // clear of the mode chip at the right edge; a long transient message
  // ellipsizes within its half instead of running under the chip.
  const int gap = NativeScale(8);
  // The Flutter row's logo slot (28px logo + 10px gap) is non-flexible ahead
  // of the identity text, so the two flex children split what is left after
  // it; reserving the same slot keeps 1/37 at the same middle-of-the-bar
  // position even though this renderer does not draw the logo image itself.
  const int logo_slot = NativeScale(38);
  const int flex =
      trailing.empty() ? 0 : MaxInt(0, right - x - gap - logo_slot);
  const int half = flex / 2;
  const int identity_right = trailing.empty() ? right : x + half;
  const int trailing_left =
      trailing.empty() ? right : x + logo_slot + half + gap;
  HFONT trailing_font = UiFont(12, FW_NORMAL);
  if (!trailing.empty()) {
    DrawTextWithFont(hdc, trailing,
                     RectFrom(trailing_left, row.top, trailing_left + half,
                              row.bottom),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     trailing_font, trailing_color);
  }
  DeleteObject(trailing_font);

  if (!identity.empty()) {
    HFONT font = UiFont(16, FW_SEMIBOLD);
    DrawTextWithFont(hdc, identity,
                     RectFrom(x, row.top,
                              MaxInt(x + NativeScale(40), identity_right),
                              row.bottom),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     font, kNativeTextHiColor);
    DeleteObject(font);
  }
}

// The cursor channel's own guide, which is what the banner shows — not the
// playing channel's (NativeControlState's `epg_now_*`).
bool ZapBannerHasEpg() {
  const NativeZapState &z = g_native_zap_state;
  return !z.epg_now_title.empty() &&
         z.epg_now_stop_ms > z.epg_now_start_ms;
}

// Where the banner sits: the bottom-bar slot, so a channel change lands where
// the chrome would have said the same thing. Empty when the window is too
// small to hold it — every caller checks, and nothing paints or clips to an
// empty rect (NormalizeNativeControlBitmapAlpha does not bounds-check, so the
// rect this returns must always be inside the client area).
int ZapBannerContentHeightLogical() {
  int content = kNativeIdentityRowHeight;
  if (ZapBannerHasEpg()) {
    content += kNativeIdentityRowGap + kNativeEpgStripHeight;
  }
  return content;
}

RECT ZapBannerRect(const RECT &rect) {
  const int panel_height =
      NativeScale(ZapBannerContentHeightLogical() + kNativeZapBannerPadY * 2);
  const int left = NativeScale(kNativeZapBannerMarginX);
  const int right = static_cast<int>(rect.right) -
                    NativeScale(kNativeZapBannerMarginX);
  const int bottom =
      static_cast<int>(rect.bottom) - NativeScale(kNativeZapBannerMarginBottom);
  const int top = bottom - panel_height;
  if (right <= left || top < 0) {
    return RectFrom(0, 0, 0, 0);
  }
  return RectFrom(left, top, right, bottom);
}

// The floating mode-status chip from the Flutter overlay's `_autoSwitchChip`:
// a right-aligned pill above the zap banner slot, on screen for as long as
// random zapping or the auto-switch countdown is on (independent of the banner
// timer and the chrome auto-hide). The returned rect is a right-aligned band;
// the paint measures the label and right-aligns the actual pill inside it.
RECT ZapModeChipRect(const RECT &rect) {
  if (!ZapModeChipShown()) {
    return RectFrom(0, 0, 0, 0);
  }
  const int panel_height =
      NativeScale(ZapBannerContentHeightLogical() + kNativeZapBannerPadY * 2);
  const int chip_height = NativeScale(26);
  const int bottom = static_cast<int>(rect.bottom) -
                     NativeScale(kNativeZapBannerMarginBottom) - panel_height -
                     NativeScale(8);
  const int right = static_cast<int>(rect.right) -
                    NativeScale(kNativeZapBannerMarginX);
  const int width = NativeScale(260);
  const int top = bottom - chip_height;
  if (top < 0 || right - width < 0) {
    return RectFrom(0, 0, 0, 0);
  }
  return RectFrom(right - width, top, right, bottom);
}

// The banner: what a channel change says while the chrome is hidden. It
// carries the same two pieces the bar's live block does — the identity run and
// the EPG strip — rather than a layout of its own, so a channel seen through
// the banner and the same channel seen with the controls up read identically
// (Kotlin `ZapBanner`, the Lua OSD's `draw_zap_banner`).
//
// A floating panel, so it follows the FillRoundRect + normalize +
// ApplyRoundRectAlphaMask path the info panel and the list menu use, not the
// bars' antialiased compositor (see FillRoundRectMaybeAA).
void PaintZapBanner(HDC hdc, uint32_t *pixels, int width, int height,
                    const RECT &panel) {
  if (RectWidth(panel) <= 0 || RectHeight(panel) <= 0) {
    return;
  }
  FillRoundRect(hdc, panel, NativeScale(kNativeZapBannerRadius),
                kNativeZapBannerBg);
  const int x1 =
      static_cast<int>(panel.left) + NativeScale(kNativeZapBannerPadX);
  const int x2 =
      static_cast<int>(panel.right) - NativeScale(kNativeZapBannerPadX);
  if (x2 <= x1) {
    return;
  }
  int y = static_cast<int>(panel.top) + NativeScale(kNativeZapBannerPadY);
  const int identity_h = NativeScale(kNativeIdentityRowHeight);
  DrawChannelIdentityRow(hdc, RectFrom(x1, y, x2, y + identity_h));
  y += identity_h;
  if (ZapBannerHasEpg()) {
    const NativeZapState &z = g_native_zap_state;
    DrawLiveEpgStrip(hdc, x1, x2, y + NativeScale(kNativeIdentityRowGap),
                     z.epg_now_title, z.epg_now_start_ms, z.epg_now_stop_ms,
                     z.epg_next_title, z.epg_next_start_ms, z.epg_next_stop_ms,
                     /*aa=*/false);
  }
  // Everything above was GDI; the two passes below read and write the DIB's
  // bits directly. FillRoundRectAA flushes for itself, but this path never
  // calls it (`aa=false` throughout), so the flush has to be explicit.
  GdiFlush();
  NormalizeNativeControlBitmapAlpha(pixels, width, height, panel,
                                    kNativeZapBannerBg, 0xFF);
  ApplyRoundRectAlphaMask(pixels, width, height, panel,
                          NativeScale(kNativeZapBannerRadius));
}

// Paints the floating status chip for random zapping (shuffle marker) and the
// auto-switch countdown (autorenew marker + Dart's printed label), on the
// same row the shared Flutter overlay uses. Follows the floating-panel alpha
// path: GDI leaves alpha 0, so normalize then mask the rounded pill.
void PaintZapModeChip(HDC hdc, uint32_t *pixels, int width, int height,
                      const RECT &area) {
  if (!ZapModeChipShown() || RectWidth(area) <= 0 || RectHeight(area) <= 0) {
    return;
  }
  const NativeZapState &z = g_native_zap_state;
  const bool has_countdown = !z.auto_switch_label.empty();
  if (!z.random && !has_countdown) {
    return;
  }
  HFONT text_font = UiFont(12, FW_SEMIBOLD);
  const int icon_size = NativeScale(14);
  const int gap = NativeScale(6);
  const int pad_h = NativeScale(10);
  const int text_w =
      has_countdown ? MeasureTextWidth(hdc, z.auto_switch_label, text_font) : 0;
  int content_w = 0;
  if (z.random) {
    content_w += icon_size;
  }
  if (z.random && has_countdown) {
    content_w += gap;
  }
  if (has_countdown) {
    content_w += icon_size + gap + text_w;
  }
  const int chip_w = content_w + pad_h * 2;
  if (chip_w > RectWidth(area)) {
    DeleteObject(text_font);
    return;
  }
  const RECT pill = RectFrom(area.right - chip_w, area.top, area.right,
                             area.bottom);
  const int radius = NativeScale(10);
  // Source-over rounded fill: in the chrome-visible mode this sits on top of
  // the bottom bar's already-composited pixels, so the corners must blend
  // with what is behind them instead of being masked after the fact (masking
  // the bar pixels left a dark square remnant around the rounded corners).
  FillRoundRectAA(hdc, pill, radius, RGB(22, 24, 31));
  const int cy = (pill.top + pill.bottom) / 2;
  const bool material = MaterialIconsAvailable();
  HFONT icon_font =
      UiFont(14, FW_NORMAL, material ? L"Material Icons" : L"Segoe MDL2 Assets");
  const COLORREF accent = RGB(123, 108, 246);
  const auto draw_icon = [&](wchar_t cp, int x) {
    std::wstring glyph(1, cp);
    DrawTextWithFont(hdc, glyph,
                     RectFrom(x, cy - icon_size / 2, x + icon_size,
                              cy + icon_size / 2),
                     DT_CENTER | DT_VCENTER | DT_SINGLELINE, icon_font, accent);
  };
  int x = pill.left + pad_h;
  if (z.random) {
    draw_icon(material ? L'\xE5A1' : L'\xE8B1', x);
    x += icon_size;
    if (has_countdown) {
      x += gap;
    }
  }
  if (has_countdown) {
    draw_icon(material ? L'\xE0C1' : L'\xE72C', x);
    x += icon_size + gap;
    DrawTextWithFont(hdc, z.auto_switch_label,
                     RectFrom(x, pill.top, x + text_w + 2, pill.bottom),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE, text_font,
                     RGB(255, 255, 255));
  }
  DeleteObject(icon_font);
  DeleteObject(text_font);
  GdiFlush();
  // GDI text/icon glyphs carry alpha 0; mark only those glyph pixels opaque.
  // The pill's own antialiased edges already hold correct premultiplied alpha
  // from FillRoundRectAA, so they must not be normalized/masked a second time.
  const int left = std::max(0, static_cast<int>(pill.left));
  const int top = std::max(0, static_cast<int>(pill.top));
  const int right = std::min(width, static_cast<int>(pill.right));
  const int bottom = std::min(height, static_cast<int>(pill.bottom));
  for (int y = top; y < bottom; ++y) {
    uint32_t *row = pixels + static_cast<size_t>(y) * width;
    for (int px = left; px < right; ++px) {
      uint32_t &pixel = row[px];
      if ((pixel >> 24) == 0 && (pixel & 0x00FFFFFFu) != 0) {
        pixel |= 0xFF000000u;
      }
    }
  }
}

// Composites the dirty bands of the cached back-buffer onto the layered
// window, each as a prcDirty sub-update, instead of re-uploading the whole
// (mostly transparent) surface every paint. Falls back to a plain blit onto
// [window_hdc] if UpdateLayeredWindowIndirect refuses.
//
// Extracted so the chrome paint and the banner-only paint cannot end up with
// two different compositing paths.
void CompositeOverlayBands(HWND hwnd, HDC window_hdc, HDC paint_hdc, int width,
                           int height,
                           const std::vector<RECT> &dirty_rects) {
  HDC screen_dc = GetDC(nullptr);
  SIZE size = {width, height};
  POINT pt_src = {0, 0};
  BLENDFUNCTION blend = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  const std::vector<RECT> bands = MergeDirtyRects(dirty_rects);
  bool composited = true;
  for (RECT band : bands) {
    band.left = std::max<LONG>(0, band.left);
    band.top = std::max<LONG>(0, band.top);
    band.right = std::min<LONG>(width, band.right);
    band.bottom = std::min<LONG>(height, band.bottom);
    if (band.right <= band.left || band.bottom <= band.top) {
      continue;
    }
    UPDATELAYEREDWINDOWINFO info = {};
    info.cbSize = sizeof(info);
    info.hdcDst = screen_dc;
    info.pptDst = nullptr; // don't move the window
    info.psize = &size;
    info.hdcSrc = paint_hdc;
    info.pptSrc = &pt_src;
    info.pblend = &blend;
    info.dwFlags = ULW_ALPHA;
    info.prcDirty = &band;
    if (!UpdateLayeredWindowIndirect(hwnd, &info)) {
      composited = false;
      break;
    }
  }
  if (!composited) {
    BitBlt(window_hdc, 0, 0, width, height, paint_hdc, 0, 0, SRCCOPY);
  }
  ReleaseDC(nullptr, screen_dc);
}

void PaintInfoPanel(HDC hdc, const RECT &rect) {
  const auto rows = InfoRows();
  if (rows.empty()) {
    return;
  }
  const RECT panel = InfoPanelRect(rect);
  // A plain filled surface, no outline — the Android Compose `InfoPanel` and
  // the shared Flutter `_infoPanel` are both a rounded fill with no border, and
  // the accent stroke this used to draw was the only thing of its kind on any
  // of the three. Its corners are rounded for real by
  // [ApplyRoundRectAlphaMask], run after the alpha normalizer.
  FillRoundRect(hdc, panel, NativeScale(kNativeInfoPanelRadius),
                RGB(10, 11, 16));
  HFONT header_font = UiFont(11, FW_SEMIBOLD);
  DrawTextWithFont(
      hdc, Tr(L"STREAM INFO", L"ИНФОРМАЦИЯ О ПОТОКЕ"),
      RectFrom(panel.left + 14, panel.top + 10, panel.right - 14,
               panel.top + 28),
      DT_LEFT | DT_VCENTER | DT_SINGLELINE, header_font, RGB(154, 161, 178));
  DeleteObject(header_font);
  HFONT label_font = UiFont(12, FW_SEMIBOLD);
  HFONT value_font = UiFont(12, FW_BOLD);
  int y = panel.top + NativeScale(34);
  for (const auto &row : rows) {
    const bool hdr = row.first == Tr(L"Dynamic range", L"Динамический диапазон") &&
                     (row.second.find(L"HDR") != std::wstring::npos ||
                      row.second.find(L"HLG") != std::wstring::npos ||
                      row.second.find(L"PQ") != std::wstring::npos ||
                      row.second.find(L"Dolby") != std::wstring::npos);
    DrawTextWithFont(hdc, row.first,
                     RectFrom(panel.left + NativeScale(14), y,
                              panel.left + NativeScale(110),
                              y + NativeScale(20)),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE, label_font,
                     RGB(154, 161, 178));
    DrawTextWithFont(hdc, row.second,
                     RectFrom(panel.left + NativeScale(110), y,
                              panel.right - NativeScale(14),
                              y + NativeScale(20)),
                     DT_RIGHT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     value_font,
                     hdr ? RGB(154, 141, 255) : RGB(238, 240, 247));
    y += NativeScale(22);
  }
  DeleteObject(label_font);
  DeleteObject(value_font);
}

void PaintListMenu(HDC hdc, const RECT &rect) {
  const NativeMenuKind kind = g_native_control_state.open_menu;
  if (kind == NativeMenuKind::kNone) {
    return;
  }
  const auto &options = MenuOptions(kind);
  const std::string &selected_id = MenuSelectedId(kind);
  const RECT menu = CurrentMenuRect(rect);
  const RECT menu_local = OffsetRectToLocal(menu, menu.left, menu.top);
  FillRoundRect(hdc, menu, NativeScale(kNativeMenuRadius), RGB(8, 9, 14));
  HFONT label_font = UiFont(13, FW_SEMIBOLD);
  // Scaled on the same rule as `MenuOptionRects`: the panel's header band is
  // `NativeScale(kNativeMenuHeaderHeight)` tall, so an unscaled 16/4/32 landed
  // the label in the top third of the band with the rows starting well below it.
  DrawTextWithFont(
      hdc, MenuHeader(kind),
      RectFrom(menu.left + NativeScale(16), menu.top + NativeScale(4),
               menu.right - NativeScale(16),
               menu.top + NativeScale(32)),
      DT_LEFT | DT_VCENTER | DT_SINGLELINE, label_font, RGB(154, 161, 178));
  const auto option_rects = MenuOptionRects(menu_local);
  if (options.empty()) {
    DrawTextWithFont(
        hdc,
        Tr(L"Nothing available", L"Нет доступных вариантов"),
        option_rects.empty() ? RectFrom(menu.left + NativeScale(16),
                                        menu.top + NativeScale(36),
                                        menu.right - NativeScale(16),
                                        menu.bottom - NativeScale(10))
                             : RectFrom(menu.left + option_rects[0].left,
                                        menu.top + option_rects[0].top,
                                        menu.left + option_rects[0].right,
                                        menu.top + option_rects[0].bottom),
        DT_LEFT | DT_VCENTER | DT_SINGLELINE, label_font, RGB(184, 190, 204));
  } else {
    for (size_t i = 0; i < option_rects.size(); i++) {
      const int option_index =
          g_native_menu_scroll_offset + static_cast<int>(i);
      if (option_index >= static_cast<int>(options.size())) {
        break;
      }
      const auto &option = options[option_index];
      const bool active = option.id == selected_id;
      const RECT option_rect = RectFrom(menu.left + option_rects[i].left,
                                        menu.top + option_rects[i].top,
                                        menu.left + option_rects[i].right,
                                        menu.top + option_rects[i].bottom);
      FillRoundRect(hdc, option_rect, 12,
                    active ? RGB(123, 108, 246) : RGB(26, 29, 40));
      DrawTextWithFont(hdc, option.label,
                       RectFrom(option_rect.left + 12, option_rect.top,
                                option_rect.right - 12, option_rect.bottom),
                       DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                       label_font,
                       active ? RGB(255, 255, 255) : RGB(218, 222, 233));
    }
    if (MenuMaxScrollOffset() > 0) {
      const int track_top = menu.top + NativeScale(kNativeMenuHeaderHeight);
      const int track_bottom = menu.bottom - NativeScale(kNativeMenuPadding);
      FillRoundRect(
          hdc, RectFrom(menu.right - 6, track_top, menu.right - 3, track_bottom),
          4, RGB(39, 43, 58));
      const double visible_ratio = static_cast<double>(MenuVisibleRowCount()) /
                                   static_cast<double>(options.size());
      const int thumb_height = MaxInt(
          24, static_cast<int>((track_bottom - track_top) * visible_ratio));
      const double scroll_ratio =
          static_cast<double>(g_native_menu_scroll_offset) /
          static_cast<double>(MenuMaxScrollOffset());
      const int thumb_top =
          track_top + static_cast<int>(
                          (track_bottom - track_top - thumb_height) *
                          scroll_ratio);
      FillRoundRect(hdc,
                    RectFrom(menu.right - 7, thumb_top, menu.right - 2,
                             thumb_top + thumb_height),
                    5, RGB(123, 108, 246));
    }
  }
  DeleteObject(label_font);
}

// How many quick-list rows the panel can draw in [client], before the window
// it was sent is taken into account.
int QuickListVisibleRows(const RECT &client) {
  const int content = RectHeight(client) - kNativeQuickListMarginTop -
                      kNativeQuickListMarginBottom - kNativeMenuHeaderHeight -
                      kNativeMenuPadding;
  return iptvs::QuickListVisibleRowCount(content, kNativeQuickListRowHeight,
                                         kNativeQuickListMaxRows);
}

// The rows actually drawn, as [start, start + count) into the pushed window.
//
// Two levels of windowing, both deliberate: Dart cuts ~40 rows out of a range
// that is routinely the whole catalog, and this cuts what fits on screen out
// of those. `QuickListVisibleStart` is the same centre-and-clamp arithmetic
// Dart's `zapWindowStart` uses, so the cursor is always inside the slice — a
// slice that missed it would draw a list with no visible selection, which on
// a remote is indistinguishable from a frozen screen.
void QuickListSlice(const RECT &client, int *start, int *count) {
  const int rows = static_cast<int>(g_native_quick_list.rows.size());
  const int visible = std::min(QuickListVisibleRows(client), rows);
  const int selected = MaxInt(0, g_native_quick_list.SelectedInWindow());
  *count = visible;
  *start = iptvs::QuickListVisibleStart(rows, selected, visible);
}

// Where the panel sits. Empty when the window is too small to hold it — every
// caller checks, and nothing may paint or clip to an empty rect (the alpha
// normalizer does not bounds-check, so what this returns must always be
// inside the client area).
RECT QuickListRect(const RECT &client) {
  const int width =
      std::min(kNativeQuickListWidth,
               RectWidth(client) - kNativeQuickListMarginX * 2);
  if (width < kNativeQuickListMinWidth) {
    return RectFrom(0, 0, 0, 0);
  }
  int rows = QuickListVisibleRows(client);
  const int pushed = static_cast<int>(g_native_quick_list.rows.size());
  if (pushed > 0) {
    rows = std::min(rows, pushed);
  } else {
    // Loading, or an empty list: one row's worth of space for the label that
    // stands in for the rows.
    rows = 1;
  }
  const int height = kNativeMenuHeaderHeight +
                     rows * kNativeQuickListRowHeight + kNativeMenuPadding;
  const int top = kNativeQuickListMarginTop;
  if (top + height > static_cast<int>(client.bottom)) {
    return RectFrom(0, 0, 0, 0);
  }
  return RectFrom(kNativeQuickListMarginX, top,
                  kNativeQuickListMarginX + width, top + height);
}

// Whether a press landed on a **row** of the quick list, and how far the
// cursor has to move to get there (0 when it is already on it).
//
// A row click is the one press on this surface that means *two* commands, and
// `NativeControlCommandFromPoint` returns a single string by contract, so this
// is asked separately by the `WM_LBUTTONDOWN` branch that emits them in order
// - put the cursor on the row, then play it. That is the order the Flutter
// overlay's row handler emits them in, and it is what makes a click on an
// unselected row one gesture instead of two.
//
// The row band is taken from the **painted** geometry - `PaintQuickList`
// starts its rows at `panel_top + kNativeMenuHeaderHeight` and steps by
// `kNativeQuickListRowHeight` - rather than from restated constants, because a
// hit test that disagrees with the paint by a couple of pixels is a row that
// cannot be clicked at the place it is drawn. Everything outside the rows
// (heading, padding, and the empty/loading body) is not a row: the caller
// swallows those presses inside the panel rather than answering them, so a
// press in the margin can never be read as a channel change.
//
// Returns false when the list is closed, empty or not under the point, leaving
// the caller to decide between "swallow it as panel" and "not my hit at all".
bool QuickListRowHit(const RECT &client, int x, int y, int *move_delta) {
  *move_delta = 0;
  if (!QuickListShown() || g_native_quick_list.rows.empty()) {
    return false;
  }
  const RECT list_rect = QuickListRect(client);
  if (RectWidth(list_rect) <= 0 || RectHeight(list_rect) <= 0 ||
      !PointInRect(x, y, list_rect)) {
    return false;
  }
  int start = 0;
  int count = 0;
  QuickListSlice(client, &start, &count);
  if (count <= 0) {
    return false;
  }
  // `PaintQuickList` lays the first row out at `panel_top +
  // kNativeMenuHeaderHeight` and steps by the row height; a click below the
  // last row is clamped onto it, since the panel's bottom padding is drawn
  // over the same pixels.
  const int rel = y - (static_cast<int>(list_rect.top) + kNativeMenuHeaderHeight);
  if (rel < 0) {
    return false;
  }
  int idx_in_window = rel / kNativeQuickListRowHeight;
  if (idx_in_window >= count) {
    idx_in_window = count - 1;
  }
  if (idx_in_window < 0 || idx_in_window >= count) {
    return false;
  }
  *move_delta = iptvs::QuickListRowMoveDelta(g_native_quick_list, idx_in_window);
  return true;
}

// One quick-list row. [row_rect] is the full-width slot; the row draws its own
// highlight inside it.
//
// Everything here is plain GDI (`FillRoundRect`, `DrawText`) rather than the
// antialiased compositor, because this is a floating panel: its background
// was written by GDI with the alpha byte still at 0, and blending against
// that reads the destination as transparent (see FillRoundRectMaybeAA). The
// panel's alpha is fixed up once, at the end of PaintQuickList.
void DrawQuickListRow(HDC hdc, const RECT &row_rect,
                      const iptvs::QuickListRow &row) {
  const bool selected = row.selected;
  if (selected) {
    // The same accent fill the list menu gives its active row — this panel is
    // a mode of that one, and a second selection idiom on the same surface is
    // how two lists start looking like two different apps.
    FillRoundRect(hdc, row_rect, 12, kNativeAccentColor);
  }
  const int row_top = static_cast<int>(row_rect.top);
  const int row_bottom = static_cast<int>(row_rect.bottom);
  const int center_y = (row_top + row_bottom) / 2;
  int left = static_cast<int>(row_rect.left) + 12;
  int right = static_cast<int>(row_rect.right) - 12;

  if (row.playing) {
    // The channel actually playing, which is not necessarily the selected one
    // — the whole reason the cursor and the playing channel are two different
    // things in `LiveZapController`.
    const RECT marker = RectFrom(left, center_y - 9, left + 16, center_y + 9);
    HFONT icon_font = UiFont(13, FW_NORMAL, L"Segoe MDL2 Assets");
    DrawTextWithFont(hdc, L"\xE768", marker,
                     DT_CENTER | DT_VCENTER | DT_SINGLELINE, icon_font,
                     selected ? RGB(255, 255, 255) : kNativeAccentColor);
    DeleteObject(icon_font);
    left += 20;
  }

  if (!row.badge.empty()) {
    // Final copy from Dart (`ON NOW`, `CATCH-UP`) — never re-derived here, and
    // never re-worded. Neutral colours, matching the shared Flutter overlay's
    // `_badge`, so the two surfaces read alike.
    right -= DrawBadge(hdc, right, center_y, row.badge, RGB(26, 29, 40),
                       RGB(206, 210, 224), /*aa=*/false);
  }
  // **`archive` needs no mark of its own**: `LiveZapController` sets the
  // badge to `CATCH-UP` for exactly the rows it sets `archive` on, so a
  // second affordance beside that chip would say the same thing twice — and
  // this renderer's job is to print Dart's copy, not to add to it.
  if (right <= left) {
    return;
  }

  // A past programme is dimmed, not hidden: it is still playable (catch-up),
  // and the schedule reads as a day rather than as a list that starts at
  // "now". `past` is a flag on the wire precisely so this side never has to
  // compare a timestamp to decide it.
  const COLORREF label_color =
      selected ? RGB(255, 255, 255)
               : (row.past ? kNativeTextLoColor : kNativeTextHiColor);
  const COLORREF secondary_color =
      selected ? RGB(226, 224, 255)
               : (row.past ? RGB(120, 126, 142) : kNativeTextLoColor);

  if (row.secondary.empty()) {
    HFONT font = UiFont(14, FW_SEMIBOLD);
    DrawTextWithFont(hdc, row.label, RectFrom(left, row_top, right, row_bottom),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     font, label_color);
    DeleteObject(font);
    return;
  }
  HFONT font = UiFont(14, FW_SEMIBOLD);
  DrawTextWithFont(hdc, row.label,
                   RectFrom(left, center_y - 17, right, center_y + 1),
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                   font, label_color);
  DeleteObject(font);
  HFONT secondary_font = UiFont(12, FW_NORMAL);
  DrawTextWithFont(hdc, row.secondary,
                   RectFrom(left, center_y + 1, right, center_y + 17),
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                   secondary_font, secondary_color);
  DeleteObject(secondary_font);
}

// The quick list itself: a heading, a position readout, and the visible slice
// of the pushed window. A **readout and a selection model**, never a pointer
// target (docs/tv-navigation.md) — the keys belong to this surface's own key
// ring, and the overlay window carries WS_EX_TRANSPARENT while the chrome is
// down exactly as it does for the banner.
//
// Floating panel, so the same FillRoundRect + normalize + mask path the info
// panel, the list menu and the banner use.
void PaintQuickList(HDC hdc, uint32_t *pixels, int width, int height,
                    const RECT &panel) {
  if (RectWidth(panel) <= 0 || RectHeight(panel) <= 0) {
    return;
  }
  const iptvs::QuickListState &list = g_native_quick_list;
  FillRoundRect(hdc, panel, kNativeMenuRadius, RGB(8, 9, 14));
  const int panel_left = static_cast<int>(panel.left);
  const int panel_top = static_cast<int>(panel.top);
  const int panel_right = static_cast<int>(panel.right);
  const int panel_bottom = static_cast<int>(panel.bottom);

  HFONT header_font = UiFont(13, FW_SEMIBOLD);
  int position_w = 0;
  if (list.total > 0) {
    // `selectedIndex` is absolute, so this is the cursor's place in the whole
    // list, not in the window — the readout the Flutter panel draws too.
    const std::wstring position = std::to_wstring(list.selected_index + 1) +
                                  L"/" + std::to_wstring(list.total);
    position_w = MeasureTextWidth(hdc, position, header_font) + 10;
    DrawTextWithFont(hdc, position,
                     RectFrom(panel_right - 16 - position_w, panel_top + 4,
                              panel_right - 16, panel_top + 32),
                     DT_RIGHT | DT_VCENTER | DT_SINGLELINE, header_font,
                     kNativeTextLoColor);
  }
  // The heading names the rung above the one on screen (the source, the
  // category, the channel). No mode glyph beside it: the list menu's own
  // header on this surface is text, and a third icon font in a panel that has
  // to stay legible over video buys nothing the words don't already say.
  DrawTextWithFont(
      hdc, list.heading,
      RectFrom(panel_left + 16, panel_top + 4,
               MaxInt(panel_left + 56, panel_right - 16 - position_w),
               panel_top + 32),
      DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS, header_font,
      kNativeTextHiColor);

  const int rows_left = panel_left + 10;
  const int rows_right = panel_right - 10;
  int y = panel_top + kNativeMenuHeaderHeight;

  if (list.rows.empty()) {
    // Loading and empty are different answers, and Dart sends the copy for
    // the second one ("No guide for today", "No channels here") — a renderer
    // that invented its own would be the fifth wording of the same thing.
    const std::wstring label =
        list.loading
            ? Tr(L"Loading\x2026", L"Загрузка\x2026")
            : (list.empty_label.empty()
                   ? Tr(L"Nothing here", L"Здесь пусто")
                   : list.empty_label);
    DrawTextWithFont(hdc, label,
                     RectFrom(rows_left + 6, y, rows_right - 6,
                              y + kNativeQuickListRowHeight),
                     DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                     header_font, RGB(184, 190, 204));
    DeleteObject(header_font);
  } else {
    DeleteObject(header_font);
    RECT client = RectFrom(0, 0, width, height);
    int start = 0;
    int count = 0;
    QuickListSlice(client, &start, &count);
    for (int i = 0; i < count; i++) {
      const int index = start + i;
      if (index >= static_cast<int>(list.rows.size())) {
        break;
      }
      DrawQuickListRow(hdc,
                       RectFrom(rows_left, y, rows_right,
                                y + kNativeQuickListRowHeight - 4),
                       list.rows[index]);
      y += kNativeQuickListRowHeight;
    }
    // The scrollbar is drawn against the **full** list, not the pushed
    // window: `index` is absolute for exactly this reason, so a 250k-row
    // range shows a thumb that means something.
    if (list.total > count && count > 0) {
      const int track_top = panel_top + kNativeMenuHeaderHeight;
      const int track_bottom = panel_bottom - kNativeMenuPadding;
      FillRoundRect(hdc,
                    RectFrom(panel_right - 6, track_top, panel_right - 3,
                             track_bottom),
                    4, RGB(39, 43, 58));
      const double visible_ratio =
          static_cast<double>(count) / static_cast<double>(list.total);
      const int thumb_height = MaxInt(
          24, static_cast<int>((track_bottom - track_top) * visible_ratio));
      const double scroll_ratio =
          list.total > 1
              ? std::clamp(static_cast<double>(list.selected_index) /
                               static_cast<double>(list.total - 1),
                           0.0, 1.0)
              : 0.0;
      const int thumb_top =
          track_top + static_cast<int>(
                          (track_bottom - track_top - thumb_height) *
                          scroll_ratio);
      FillRoundRect(hdc,
                    RectFrom(panel_right - 7, thumb_top, panel_right - 2,
                             thumb_top + thumb_height),
                    5, kNativeAccentColor);
    }
  }

  // Everything above was GDI, which leaves the alpha byte at 0; the two
  // passes below read and write the DIB directly, so the batch has to be
  // flushed first (nothing here calls FillRoundRectAA, which would flush for
  // itself).
  GdiFlush();
  NormalizeNativeControlBitmapAlpha(pixels, width, height, panel,
                                    RGB(8, 9, 14), 0xFF);
  ApplyRoundRectAlphaMask(pixels, width, height, panel, kNativeMenuRadius);
}

// The persistent clock / VOD time readout drawn over the video while the chrome
// is hidden (Settings → "Clock in the player" / "Playback time in the player").
// Mirrors the shared Flutter overlay's `_persistentHud`: the clock top-right,
// the VOD position/duration bottom-right. On the native Windows surface the VOD
// route runs *here* (mpv presents straight to the D3D11 child window, not the
// Flutter texture), so without this the two preferences had no effect on a movie
// at all — the Flutter HUD is only built for the embedded surface.
bool NativeHudShown() {
  // The mini-player keeps its own chrome pinned; the persistent clock/time/name
  // HUD would only cover the small picture.
  if (g_native_window_mini) return false;
  if (g_native_controls_chrome_visible) return false;
  return g_native_control_state.show_clock ||
         (!g_native_control_state.is_live &&
          g_native_control_state.show_playback_times) ||
         (g_native_control_state.show_channel_name &&
          !TrimmedText(g_native_control_state.title).empty());
}

// The click-through bands the HUD is clipped to (see UpdateNativeControlsRegion).
// Sized generously for the longest strings: the desktop clock is **dated**
// (`Sat 8 Aug · 16:02`), and the VOD readout can be `1:23:45 / 2:00:00`, so a
// tight band cut the badge's left edge off — which reads as the text being
// punched out (the clipped glyphs show the video through them). The badge itself
// is drawn centred inside.
RECT NativeHudClockRect(const RECT &rect) {
  return RectFrom(rect.right - NativeScale(340), rect.top, rect.right,
                  rect.top + NativeScale(56));
}

RECT NativeHudTimeRect(const RECT &rect) {
  return RectFrom(rect.right - NativeScale(360), rect.bottom - NativeScale(56),
                  rect.right, rect.bottom);
}

// The top-left name/title pill band (see the HUD paint): the channel name on
// live, the title on VOD/catch-up — the mirror of the clock's corner, exactly
// where the shared Flutter overlay's `_persistentHud` puts it. Capped at 60% of
// the width (the same cap `_persistentHud` uses) so a long title can never reach
// the clock on the other end of the same edge; the pill inside is left-aligned
// and ellipsizes within the band.
RECT NativeHudNameRect(const RECT &rect) {
  const int cap = RectWidth(rect) * 6 / 10;
  return RectFrom(rect.left, rect.top, rect.left + cap,
                  rect.top + NativeScale(56));
}

// Watched-progress hairline pinned to the bottom edge of the mini-player, for
// VOD/catch-up only — live has no timeline.
//
// Deliberately **outside** the auto-hiding mini bar: the bar exists to answer
// "how much is left" at a glance, which is exactly the state the floating
// window spends most of its time in (the chrome hides 3.5 s after playback
// starts). No numbers: three logical pixels is enough to judge progress, and
// the PiP window is far too small for a time readout. It mirrors the Flutter
// overlay's `kMiniProgressBarKey` bar so both surfaces look the same.
constexpr int kNativeMiniProgressHeight = 3;

bool MiniProgressShown() {
  return g_native_window_mini && !g_native_control_state.is_live &&
         g_native_control_state.duration_ms > 0.0;
}

RECT MiniProgressRect(const RECT &rect) {
  const int height = MaxInt(1, NativeScale(kNativeMiniProgressHeight));
  return RectFrom(rect.left, rect.bottom - height, rect.right, rect.bottom);
}

// Track then fill: the whole band is opaque (GDI leaves alpha at 0 and the
// caller normalizes it), so the track is a dark neutral rather than a
// translucent grey that the compositor would punch through.
void PaintMiniProgress(HDC hdc, const RECT &rect) {
  if (!MiniProgressShown()) return;
  const RECT bar = MiniProgressRect(rect);
  FillRectColor(hdc, bar, RGB(38, 41, 51));
  const double duration = std::max(1.0, g_native_control_state.duration_ms);
  const double progress =
      std::clamp(g_native_control_state.position_ms / duration, 0.0, 1.0);
  const int filled = static_cast<int>(RectWidth(bar) * progress);
  if (filled <= 0) return;
  FillRectColor(hdc, RectFrom(bar.left, bar.top, bar.left + filled, bar.bottom),
                RGB(123, 108, 246));  // AppColors.accent
}

// The centred "Loading…" pill drawn while the stream is opening/buffering and
// has produced no picture. The overlay is the *only* thing that can show it on
// this surface: the video is a child HWND covering the Flutter view, so a
// Flutter spinner would sit behind it (the reported symptom was a plain black
// screen with no progress at all).
RECT NativeLoadingRect(const RECT &rect) {
  const int width = NativeScale(200);
  const int height = NativeScale(52);
  const int cx = (rect.left + rect.right) / 2;
  const int cy = (rect.top + rect.bottom) / 2;
  return RectFrom(cx - width / 2, cy - height / 2, cx + width / 2,
                  cy + height / 2);
}

// Paints the centred "Loading…" pill. Unlike the bars/HUD it sits in the middle
// of the picture, so it normalizes its own alpha and gets its own region band
// (both callers add [NativeLoadingRect] to their rect/region lists).
void PaintNativeLoading(HDC hdc, uint32_t *pixels, int width, int height,
                        const RECT &rect) {
  FillRoundRectAA(hdc, rect, NativeScale(12), RGB(22, 24, 31));
  HFONT font = UiFont(13, FW_SEMIBOLD);
  DrawTextWithFont(hdc, Tr(L"Loading\x2026", L"Загрузка\x2026"), rect,
                   DT_CENTER | DT_VCENTER | DT_SINGLELINE, font,
                   RGB(214, 218, 230));
  DeleteObject(font);
  NormalizeNativeControlBitmapAlpha(pixels, width, height, rect, RGB(0, 0, 0),
                                    0);
}

// Flutter's `PlayerReconnectChip` is centred horizontally near the top of the
// video (`Positioned(top: 24, left: 0, right: 0, child: Center(...))`), not a
// badge in the top-right information cluster. The GDI overlay mirrors that
// with its own centred pill: accent spinner, 14px label, panel background and
// 8px corners.
RECT NativeReconnectRect(const RECT &rect) {
  const int width = NativeScale(260);
  const int height = NativeScale(40);
  const int cx = (rect.left + rect.right) / 2;
  const int top = NativeScale(24);
  return RectFrom(cx - width / 2, top, cx + width / 2, top + height);
}

void PaintReconnectChip(HDC hdc, const RECT &area, bool aa) {
  if (RectWidth(area) <= 0 || RectHeight(area) <= 0 ||
      !g_native_control_state.reconnecting) {
    return;
  }
  const std::wstring label = Tr(
      L"Reconnecting\x2026",
      L"\u041F\u0435\u0440\u0435\u043F\u043E\u0434\u043A\u043B\u044E\u0447"
      L"\u0435\u043D\u0438\u0435\u2026");
  HFONT font = UiFont(14, FW_NORMAL);
  const int text_w = MeasureTextWidth(hdc, label, font);
  const int spinner = NativeScale(16);
  const int gap = NativeScale(10);
  const int pad_h = NativeScale(16);
  const int pill_w = spinner + gap + text_w + pad_h * 2;
  const int pill_h = NativeScale(40);
  const int cx = (area.left + area.right) / 2;
  const int cy = (area.top + area.bottom) / 2;
  const RECT pill = RectFrom(cx - pill_w / 2, cy - pill_h / 2,
                             cx - pill_w / 2 + pill_w, cy - pill_h / 2 + pill_h);
  if (aa) {
    FillRoundRectAA(hdc, pill, NativeScale(8), RGB(22, 24, 31));
  } else {
    FillRoundRect(hdc, pill, NativeScale(8), RGB(22, 24, 31));
  }
  const int sp_cx = pill.left + pad_h + spinner / 2;
  const int sp_cy = (pill.top + pill.bottom) / 2;
  const int radius = spinner / 2;
  HPEN pen = CreatePen(PS_SOLID, std::max(1, NativeScale(2)),
                       RGB(123, 108, 246));
  HPEN old_pen = static_cast<HPEN>(SelectObject(hdc, pen));
  HBRUSH null_brush =
      static_cast<HBRUSH>(SelectObject(hdc, GetStockObject(NULL_BRUSH)));
  Ellipse(hdc, sp_cx - radius, sp_cy - radius, sp_cx + radius,
          sp_cy + radius);
  SelectObject(hdc, old_pen);
  SelectObject(hdc, null_brush);
  DeleteObject(pen);
  DrawTextWithFont(hdc, label,
                   RectFrom(pill.left + pad_h + spinner + gap, pill.top,
                            pill.right - pad_h, pill.bottom),
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE, font,
                   kNativeTextHiColor);
  DeleteObject(font);
}

// The centred VOD error panel: title, message and two buttons — Retry (re-open)
// and Ignore (remember this title cannot play here and move on). Both are hit
// targets that post their command back to Dart. Native for the same reason as
// the loading pill — the Flutter PlayerErrorOverlay is behind the video HWND
// here.
//
// Ignore is VOD/series only: live has no "watched" notion and nothing to step
// to, so its panel keeps the single centred Retry button.
bool NativeErrorShowsIgnore() {
  return !g_native_control_state.error.empty() &&
         !g_native_control_state.is_live;
}

RECT NativeErrorRect(const RECT &rect) {
  const int width = std::min(
      NativeScale(520),
      std::max(NativeScale(280), RectWidth(rect) - NativeScale(64)));
  const int height = NativeScale(176);
  const int cx = (rect.left + rect.right) / 2;
  const int cy = (rect.top + rect.bottom) / 2;
  return RectFrom(cx - width / 2, cy - height / 2, cx + width / 2,
                  cy + height / 2);
}

RECT NativeErrorRetryRect(const RECT &panel) {
  const int w = NativeScale(110);
  const int h = NativeScale(38);
  const int gap = NativeScale(12);
  const int cx = (panel.left + panel.right) / 2;
  // Ignore sits left of Retry; alone, Retry stays centred.
  const int left = NativeErrorShowsIgnore() ? cx + gap / 2 : cx - w / 2;
  return RectFrom(left, panel.bottom - NativeScale(16) - h, left + w,
                  panel.bottom - NativeScale(16));
}

RECT NativeErrorIgnoreRect(const RECT &panel) {
  const int w = NativeScale(110);
  const int h = NativeScale(38);
  const int gap = NativeScale(12);
  const int cx = (panel.left + panel.right) / 2;
  const int right = cx - gap / 2;
  return RectFrom(right - w, panel.bottom - NativeScale(16) - h, right,
                  panel.bottom - NativeScale(16));
}

void PaintNativeError(HDC hdc, uint32_t *pixels, int width, int height,
                      const RECT &panel, const RECT &retry,
                      const std::wstring &message) {
  FillRoundRectAA(hdc, panel, NativeScale(12), RGB(18, 20, 27));
  HFONT title_font = UiFont(17, FW_BOLD);
  const RECT title =
      RectFrom(panel.left + NativeScale(20), panel.top + NativeScale(16),
               panel.right - NativeScale(20), panel.top + NativeScale(46));
  DrawTextWithFont(hdc, Tr(L"Playback error", L"Ошибка воспроизведения"), title,
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE, title_font,
                   RGB(246, 247, 251));
  DeleteObject(title_font);
  HFONT body_font = UiFont(13, FW_NORMAL);
  const RECT body =
      RectFrom(panel.left + NativeScale(20), title.bottom + NativeScale(2),
               panel.right - NativeScale(20), retry.top - NativeScale(10));
  DrawWrappedTextEllipsized(hdc, message, body, body_font, RGB(184, 190, 204),
                            3);
  DeleteObject(body_font);
  if (NativeErrorShowsIgnore()) {
    DrawTextButton(hdc, NativeErrorIgnoreRect(panel),
                   Tr(L"Ignore", L"Пропустить"), false);
  }
  DrawTextButton(hdc, retry, Tr(L"Retry", L"Повторить"), false);
  NormalizeNativeControlBitmapAlpha(pixels, width, height, panel, RGB(0, 0, 0),
                                    0);
}

void PaintNativeControlBar(HWND hwnd, int control_kind) {
  PAINTSTRUCT paint;
  HDC hdc = BeginPaint(hwnd, &paint);
  RECT rect;
  GetClientRect(hwnd, &rect);
  const int width = RectWidth(rect);
  const int height = RectHeight(rect);
  if (width <= 0 || height <= 0) {
    EndPaint(hwnd, &paint);
    return;
  }

  OverlayBackBuffer &buffer = EnsureOverlayBackBuffer(hdc, width, height);
  HDC paint_hdc = buffer.dc;
  uint32_t *pixels = static_cast<uint32_t *>(buffer.bits);
  // Lets the shape helpers rasterize with coverage instead of calling GDI's
  // aliased `RoundRect`. Scoped, so an early return below cannot leave a
  // dangling buffer pointer behind for the next paint.
  const ScopedOverlayPaintTarget paint_target(pixels, width, height);

  // Chrome hidden: the overlay window is up only to carry the zap banner (see
  // FlutterWindow::NativeOverlayTargetVisible), so it draws that and nothing
  // else — no bars, no scrims. Anything the previous paint left behind is
  // still cleared, which is what takes the bars away on the transition.
  if (!g_native_controls_chrome_visible) {
    // The banner and the quick list are mutually exclusive (ZapBannerShown
    // yields to the list), but both are handled here rather than as an
    // either/or: the two rects are different shapes, and the clear-plus-
    // composite below is driven by the union either way.
    const RECT banner =
        ZapBannerShown() ? ZapBannerRect(rect) : RectFrom(0, 0, 0, 0);
    const RECT quick_list =
        QuickListShown() ? QuickListRect(rect) : RectFrom(0, 0, 0, 0);
    const RECT mode_chip = ZapModeChipRect(rect);
    const RECT reconnect = g_native_control_state.reconnecting
                               ? NativeReconnectRect(rect)
                               : RectFrom(0, 0, 0, 0);
    std::vector<RECT> current_rects;
    if (RectWidth(banner) > 0 && RectHeight(banner) > 0) {
      current_rects.push_back(banner);
    }
    if (RectWidth(quick_list) > 0 && RectHeight(quick_list) > 0) {
      current_rects.push_back(quick_list);
    }
    if (RectWidth(mode_chip) > 0 && RectHeight(mode_chip) > 0) {
      current_rects.push_back(mode_chip);
    }
    if (RectWidth(reconnect) > 0 && RectHeight(reconnect) > 0) {
      current_rects.push_back(reconnect);
    }
    // The persistent clock / VOD time readout (see NativeHudShown).
    const bool hud = NativeHudShown();
    const RECT hud_clock = (hud && g_native_control_state.show_clock)
                               ? NativeHudClockRect(rect)
                               : RectFrom(0, 0, 0, 0);
    const RECT hud_time =
        (hud && !g_native_control_state.is_live &&
         g_native_control_state.show_playback_times)
            ? NativeHudTimeRect(rect)
            : RectFrom(0, 0, 0, 0);
    // The top-left name/title pill: live's channel name or VOD's title, the
    // counterpart of the clock (see NativeHudNameRect).
    const std::wstring hud_name_text =
        TrimmedText(g_native_control_state.title);
    const RECT hud_name =
        (hud && g_native_control_state.show_channel_name &&
         !hud_name_text.empty())
            ? NativeHudNameRect(rect)
            : RectFrom(0, 0, 0, 0);
    const RECT loading =
        g_native_control_state.loading ? NativeLoadingRect(rect)
                                       : RectFrom(0, 0, 0, 0);
    const RECT error = !g_native_control_state.error.empty()
                           ? NativeErrorRect(rect)
                           : RectFrom(0, 0, 0, 0);
    // The mini-player's watched-progress hairline stays up with the chrome
    // down — that is the state it exists for (see MiniProgressShown).
    const RECT mini_progress =
        MiniProgressShown() ? MiniProgressRect(rect) : RectFrom(0, 0, 0, 0);
    if (RectWidth(hud_clock) > 0 && RectHeight(hud_clock) > 0) {
      current_rects.push_back(hud_clock);
    }
    if (RectWidth(hud_time) > 0 && RectHeight(hud_time) > 0) {
      current_rects.push_back(hud_time);
    }
    if (RectWidth(hud_name) > 0 && RectHeight(hud_name) > 0) {
      current_rects.push_back(hud_name);
    }
    if (RectWidth(loading) > 0 && RectHeight(loading) > 0) {
      current_rects.push_back(loading);
    }
    if (RectWidth(error) > 0 && RectHeight(error) > 0) {
      current_rects.push_back(error);
    }
    if (RectWidth(mini_progress) > 0 && RectHeight(mini_progress) > 0) {
      current_rects.push_back(mini_progress);
    }
    std::vector<RECT> dirty_rects = current_rects;
    dirty_rects.insert(dirty_rects.end(), buffer.prev_rects.begin(),
                       buffer.prev_rects.end());
    for (const RECT &r : dirty_rects) {
      ZeroDibRect(pixels, width, height, r);
    }
    SetBkMode(paint_hdc, TRANSPARENT);
    if (RectWidth(banner) > 0 && RectHeight(banner) > 0) {
      PaintZapBanner(paint_hdc, pixels, width, height, banner);
    }
    if (RectWidth(mode_chip) > 0 && RectHeight(mode_chip) > 0) {
      PaintZapModeChip(paint_hdc, pixels, width, height, mode_chip);
    }
    if (RectWidth(quick_list) > 0 && RectHeight(quick_list) > 0) {
      PaintQuickList(paint_hdc, pixels, width, height, quick_list);
    }
    if (RectWidth(reconnect) > 0 && RectHeight(reconnect) > 0) {
      PaintReconnectChip(paint_hdc, reconnect, /*aa=*/true);
      NormalizeNativeControlBitmapAlpha(pixels, width, height, reconnect,
                                        RGB(0, 0, 0), 0);
    }
    const COLORREF hud_bg = RGB(30, 33, 45);
    const COLORREF hud_fg = RGB(206, 210, 224);
    if (RectWidth(hud_clock) > 0 && RectHeight(hud_clock) > 0) {
      DrawBadge(paint_hdc, hud_clock.right - NativeScale(12),
                hud_clock.top + NativeScale(23), FormatClock(), hud_bg, hud_fg);
    }
    if (RectWidth(hud_time) > 0 && RectHeight(hud_time) > 0) {
      const std::wstring label =
          FormatTime(g_native_control_state.position_ms) + L" / " +
          FormatTime(g_native_control_state.duration_ms);
      DrawBadge(paint_hdc, hud_time.right - NativeScale(12),
                hud_time.bottom - NativeScale(23), label, hud_bg, hud_fg);
    }
    if (RectWidth(hud_name) > 0 && RectHeight(hud_name) > 0) {
      // Left-aligned, unlike DrawBadge (which is right-anchored): the pill's
      // left edge is a fixed inset and its width follows the text, capped at the
      // band so a long title ellipsizes instead of running under the clock.
      // **The text is inset by half the pill's padding on each side.** The pill
      // is `text + 18`, and drawing with DT_LEFT against the pill itself put all
      // 18 px on the right: the title sat flush against the rounded left corner
      // and read as "the text is shifted to the left inside the black box"
      // (reported). The Flutter HUD pill uses symmetric 8 px padding; this is
      // the same shape.
      HFONT name_font = UiFont(11, FW_BOLD);
      HFONT old_font = static_cast<HFONT>(SelectObject(paint_hdc, name_font));
      SIZE text_size{};
      GetTextExtentPoint32(paint_hdc, hud_name_text.c_str(),
                           static_cast<int>(hud_name_text.size()), &text_size);
      SelectObject(paint_hdc, old_font);
      const int pad = NativeScale(9);
      int pill_width = text_size.cx + pad * 2;
      const int band_width = RectWidth(hud_name);
      if (pill_width > band_width) pill_width = band_width;
      const int pill_left = hud_name.left + NativeScale(12);
      const int pill_center_y = hud_name.top + NativeScale(23);
      const RECT pill =
          RectFrom(pill_left, pill_center_y - NativeScale(11),
                   pill_left + pill_width, pill_center_y + NativeScale(11));
      FillRoundRectAA(paint_hdc, pill, NativeScale(7), hud_bg);
      DrawTextWithFont(
          paint_hdc, hud_name_text,
          RectFrom(pill.left + pad, pill.top, pill.right - pad, pill.bottom),
          DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS, name_font,
          hud_fg);
      DeleteObject(name_font);
    }
    // GDI leaves the alpha byte 0 on everything it draws, and the compositor
    // treats alpha 0 as transparent — so the badge text needs the same
    // normalization the chrome bars get, or only the rounded background shows
    // and the glyphs are punched out. The transparent margin inside the band is
    // pure black and reads as `background_color` with alpha 0, i.e. left alone.
    if (RectWidth(hud_clock) > 0 && RectHeight(hud_clock) > 0) {
      NormalizeNativeControlBitmapAlpha(pixels, width, height, hud_clock,
                                        RGB(0, 0, 0), 0);
    }
    if (RectWidth(hud_time) > 0 && RectHeight(hud_time) > 0) {
      NormalizeNativeControlBitmapAlpha(pixels, width, height, hud_time,
                                        RGB(0, 0, 0), 0);
    }
    if (RectWidth(hud_name) > 0 && RectHeight(hud_name) > 0) {
      NormalizeNativeControlBitmapAlpha(pixels, width, height, hud_name,
                                        RGB(0, 0, 0), 0);
    }
    if (RectWidth(loading) > 0 && RectHeight(loading) > 0) {
      PaintNativeLoading(paint_hdc, pixels, width, height, loading);
    }
    if (RectWidth(error) > 0 && RectHeight(error) > 0) {
      PaintNativeError(paint_hdc, pixels, width, height, error,
                       NativeErrorRetryRect(error),
                       g_native_control_state.error);
    }
    if (RectWidth(mini_progress) > 0 && RectHeight(mini_progress) > 0) {
      PaintMiniProgress(paint_hdc, rect);
      // GDI's alpha byte is 0; the compositor treats that as transparent, so
      // the band needs the same normalization the HUD badges get or the bar
      // simply would not show. Neither colour is the (0,0,0)/0 sentinel
      // ("untouched"), so both the track and the fill become opaque.
      NormalizeNativeControlBitmapAlpha(pixels, width, height, mini_progress,
                                        RGB(0, 0, 0), 0);
    }
    CompositeOverlayBands(hwnd, hdc, paint_hdc, width, height, dirty_rects);
    buffer.prev_rects = std::move(current_rects);
    EndPaint(hwnd, &paint);
    return;
  }

  const RECT top = TopControlsRect(rect);
  const RECT bottom = BottomControlsRect(rect);
  // The union of the control rects drawn/visible this paint. Everything outside
  // them (the transparent middle) is never touched and stays clipped by the
  // window region, so it needs neither clearing nor compositing.
  std::vector<RECT> current_rects = {top, bottom};
  if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
    current_rects.push_back(CurrentMenuRect(rect));
  }
  if (HasInfoPanel()) {
    current_rects.push_back(InfoPanelRect(rect));
  }
  // The quick list stays up when the chrome is revealed over it (a mouse move
  // does that) — it is Dart's to close, not the auto-hide's.
  const RECT quick_list_rect =
      QuickListShown() ? QuickListRect(rect) : RectFrom(0, 0, 0, 0);
  const bool draws_quick_list =
      RectWidth(quick_list_rect) > 0 && RectHeight(quick_list_rect) > 0;
  if (draws_quick_list) {
    current_rects.push_back(quick_list_rect);
  }
  const RECT loading =
      g_native_control_state.loading ? NativeLoadingRect(rect)
                                     : RectFrom(0, 0, 0, 0);
  if (RectWidth(loading) > 0 && RectHeight(loading) > 0) {
    current_rects.push_back(loading);
  }
  const RECT error =
      !g_native_control_state.error.empty() ? NativeErrorRect(rect)
                                            : RectFrom(0, 0, 0, 0);
  if (RectWidth(error) > 0 && RectHeight(error) > 0) {
    current_rects.push_back(error);
  }
  // The random/auto-switch status chip stays visible while the chrome/info
  // overlay is up too (the Flutter overlay draws `_autoSwitchChip` outside the
  // banner timer and the chrome auto-hide).
  const RECT mode_chip = ZapModeChipRect(rect);
  if (RectWidth(mode_chip) > 0 && RectHeight(mode_chip) > 0) {
    current_rects.push_back(mode_chip);
  }
  // Clear the current rects plus anything the previous paint touched, so a
  // closed menu / shrunk bar is erased from the reused buffer rather than left
  // stale. Only these bands are cleared; the middle is skipped.
  std::vector<RECT> dirty_rects = current_rects;
  dirty_rects.insert(dirty_rects.end(), buffer.prev_rects.begin(),
                     buffer.prev_rects.end());
  for (const RECT &r : dirty_rects) {
    ZeroDibRect(pixels, width, height, r);
  }

  // Bar backdrops: a gradient that fades toward the middle of the view rather
  // than a flat fill, matching the shared Flutter overlay's bars (see
  // FillVerticalScrim). Both ramps live entirely inside the existing bar rects,
  // so the window region (UpdateNativeControlsRegion) needs no extra room — the
  // fade reaches ~0 exactly where the region already stops clipping, which is
  // what removes the old hard 20%-to-nothing step at the bar edge.
  static constexpr ScrimStop kTopScrim[] = {{0.0, 0xB3}, {1.0, 0x00}};
  // With a description the top bar is taller; hold the scrim solid through the
  // title row and most of the description block, then fade over the last third
  // so the bottom edge stays as soft as the ordinary bar's and the wrapped text
  // keeps a readable backdrop.
  static constexpr ScrimStop kTopScrimWithDescription[] = {
      {0.0, 0xB3}, {0.72, 0xB3}, {1.0, 0x00}};
  static constexpr ScrimStop kBottomScrim[] = {
      {0.0, 0x00}, {0.45, 0x99}, {1.0, 0xCC}};
  const bool shows_description = ShowsDescription();
  FillVerticalScrim(pixels, width, height, top,
                    shows_description ? kTopScrimWithDescription : kTopScrim,
                    shows_description ? std::size(kTopScrimWithDescription)
                                      : std::size(kTopScrim));
  FillVerticalScrim(pixels, width, height, bottom, kBottomScrim,
                    std::size(kBottomScrim));

  SetBkMode(paint_hdc, TRANSPARENT);

  const BottomLayout l = ComputeBottomLayout(rect);
  const auto focusables = FocusableItems(l);
  if (!focusables.empty()) {
    g_native_focus_index =
        std::clamp(g_native_focus_index, 0,
                   static_cast<int>(focusables.size()) - 1);
  } else {
    g_native_focus_index = 0;
  }
  const auto is_focused = [&](NativeFocusItem item) {
    return g_native_keyboard_focus_visible && !focusables.empty() &&
           focusables[g_native_focus_index] == item;
  };

  // Mini-player: no top bar, no badges, no title - the picture is the chrome.
  if (!l.is_mini) {
  // Anchor the title row to the ordinary 64 px band even when the bar has grown
  // for a description, so the back button, badges and title never move.
  const int top_cy = NativeScale(kNativeTopControlsHeight) / 2;
  DrawIconButton(paint_hdc,
                 RectFrom(NativeScale(16), top_cy - NativeScale(19),
                          NativeScale(54), top_cy + NativeScale(19)),
                 L"\xE72B",
                 is_focused(NativeFocusItem::kBack));
  // Top-right badges, stacked leftward: clock, fps, dynamic range, resolution,
  // LIVE, then source name — i.e. left-to-right they read source, LIVE,
  // resolution, HDR, fps, clock, the order Kotlin `TopBadges`, iOS
  // `badgesStack` and Dart `_badges()` all use. This cluster used to sit at
  // fps/resolution/LIVE in a different order, which made the Windows SDR
  // (embedded Flutter) overlay and this one disagree on a channel's chrome
  // depending only on whether the stream was HDR.
  const COLORREF kNeutralBg = RGB(30, 33, 45);
  const COLORREF kNeutralFg = RGB(206, 210, 224);
  int badge_right = rect.right - NativeScale(16);
  const std::wstring clock = FormatClock();
  if (g_native_control_state.show_clock && !clock.empty()) {
    badge_right -=
        DrawBadge(paint_hdc, badge_right, top_cy, clock, kNeutralBg, kNeutralFg);
  }
  const std::wstring fps_badge = FpsBadge(g_native_control_state.fps);
  if (!fps_badge.empty()) {
    badge_right -= DrawBadge(paint_hdc, badge_right, top_cy, fps_badge,
                             kNeutralBg, kNeutralFg);
  }
  const std::wstring hdr_badge = HdrBadge();
  if (!hdr_badge.empty()) {
    badge_right -= DrawBadge(paint_hdc, badge_right, top_cy, hdr_badge,
                             RGB(60, 52, 137), RGB(206, 203, 246));
  }
  const std::wstring res_badge = ResolutionBadge();
  if (!res_badge.empty()) {
    badge_right -= DrawBadge(paint_hdc, badge_right, top_cy, res_badge,
                             RGB(60, 52, 137), RGB(206, 203, 246));
  }
  if (g_native_control_state.is_live) {
    // Red at the live edge; grey once behind (paired with the go-to-live button).
    const bool synced = g_native_control_state.live_synced;
    badge_right -= DrawBadge(
        paint_hdc, badge_right, top_cy, Tr(L"\x25CF LIVE", L"\x25CF ЭФИР"),
        synced ? RGB(255, 64, 112) : RGB(74, 80, 94),
        synced ? RGB(255, 255, 255) : RGB(200, 205, 216));
  }
  if (!g_native_control_state.source_name.empty()) {
    badge_right -=
        DrawBadge(paint_hdc, badge_right, top_cy,
                  // 20, the same ceiling Kotlin `sourceBadge`, Swift
                  // `BadgeFormatting.sourceBadge` and Dart `sourceBadgeLabel`
                  // apply.
                  TruncateBadge(g_native_control_state.source_name, 20),
                  kNeutralBg, kNeutralFg);
  }

  HFONT title_font = UiFont(22, FW_BOLD);
  DrawTextWithFont(paint_hdc, g_native_control_state.title,
                   RectFrom(NativeScale(66), top.top,
                            MaxInt(NativeScale(80), badge_right - NativeScale(12)),
                            NativeScale(kNativeTopControlsHeight)),
                   DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS,
                   title_font, RGB(246, 247, 251));
  DeleteObject(title_font);

  if (shows_description) {
    // The VOD/catch-up synopsis, wrapped to two lines under the title. Aligned
    // with the title's left edge so the two read as one block; the bottom
    // padding keeps the fade from eating the second line.
    HFONT desc_font = UiFont(13, FW_NORMAL);
    DrawWrappedTextEllipsized(
        paint_hdc, g_native_control_state.description,
        RectFrom(NativeScale(66),
                 NativeScale(kNativeTopControlsHeight) + NativeScale(3),
                 top.right - NativeScale(16), top.bottom - NativeScale(5)),
        desc_font, RGB(200, 205, 216), kNativeDescriptionMaxLines);
    DeleteObject(desc_font);
  }
  if (g_native_control_state.reconnecting) {
    PaintReconnectChip(paint_hdc, NativeReconnectRect(rect), /*aa=*/true);
  }
  }  // !l.is_mini (top bar)

  if (!l.is_mini) {
  DrawIconButton(
      paint_hdc, l.play,
      g_native_control_state.playing ? L"\xE769" : L"\xE768",
      is_focused(NativeFocusItem::kPlay));
  if (l.has_step) {
    // Segoe MDL2 "Previous" / "Next" - the same two glyphs the shared Flutter
    // overlay draws for `Icons.skip_previous` / `Icons.skip_next`, at this row's
    // ordinary button geometry. Tinted by nothing: they are an action, not a
    // state, so the filled background still means keyboard focus alone.
    DrawIconButton(paint_hdc, l.step_previous, L"\xE892",
                   is_focused(NativeFocusItem::kStepPrevious));
    DrawIconButton(paint_hdc, l.step_next, L"\xE893",
                   is_focused(NativeFocusItem::kStepNext));
  }
  if (l.has_seek) {
    // The step is a device-wide setting (Settings → "VOD seek step"); the label
    // prints it so the button never claims a distance it does not apply.
    const std::wstring step = std::to_wstring(g_native_control_state.seek_step_seconds);
    DrawTextButton(paint_hdc, l.seek_back, L"-" + step,
                   is_focused(NativeFocusItem::kSeekBack));
    DrawTextButton(paint_hdc, l.seek_forward, L"+" + step,
                   is_focused(NativeFocusItem::kSeekForward));
  }
  if (l.has_mute) {
    DrawIconButton(paint_hdc, l.mute,
                   g_native_control_state.volume <= 0 ? L"\xE74F" : L"\xE767",
                   is_focused(NativeFocusItem::kMute));
  }
  if (l.has_volume) {
    DrawSlider(paint_hdc, l.volume,
               std::clamp(g_native_control_state.volume / 100.0, 0.0, 1.0), 5);
  }

  if (l.has_scrubber) {
    HFONT time_font = UiFont(13, FW_SEMIBOLD);
    // The two readouts and the bar between them are separable on purpose: the
    // device-wide "Playback time in the player" preference hides the text and
    // keeps the scrubber, so a user who wants the picture cleaner can still
    // seek. Same rule as Kotlin's `Scrubber` and iOS's `positionLabel` /
    // `durationLabel`, which are hidden rather than the row being dropped.
    if (g_native_control_state.show_playback_times) {
      DrawTextWithFont(paint_hdc, FormatTime(g_native_control_state.position_ms),
                       l.position_text,
                       DT_LEFT | DT_VCENTER | DT_SINGLELINE, time_font,
                       RGB(184, 190, 204));
    }
    const double duration = std::max(1.0, g_native_control_state.duration_ms);
    // Focus marks the whole track: the 6 px bar is too thin to read as a focus
    // stop on its own, and this is the one control Left/Right acts on rather
    // than walks past. Same fill as a focused button (the `active` colour in
    // DrawIconButton/DrawTextButton), drawn under the bar and thumb.
    if (is_focused(NativeFocusItem::kScrubber)) {
      RECT ring = l.progress;
      const int pad = NativeScale(8);
      ring.left -= pad;
      ring.right += pad;
      ring.top -= pad;
      ring.bottom += pad;
      FillRoundRectAA(paint_hdc, ring, NativeScale(kNativeButtonRadius),
                      RGB(52, 49, 96));
    }
    // While the scrubber is being dragged the thumb follows the pointer; the
    // seek itself is committed on release.
    DrawSlider(paint_hdc, l.progress,
               g_native_seek_preview >= 0.0
                   ? g_native_seek_preview
                   : g_native_control_state.position_ms / duration,
               6);
    if (g_native_control_state.show_playback_times) {
      DrawTextWithFont(paint_hdc, FormatTime(g_native_control_state.duration_ms),
                       l.duration_text,
                       DT_RIGHT | DT_VCENTER | DT_SINGLELINE, time_font,
                       RGB(184, 190, 204));
    }
    DeleteObject(time_font);
  }

  // The identity run and the strip are the same two pieces the zap banner
  // draws, through the same two functions — see DrawChannelIdentityRow and
  // DrawLiveEpgStrip.
  if (l.has_identity) {
    DrawChannelIdentityRow(paint_hdc, l.identity);
  }
  if (l.has_epg) {
    const auto &s = g_native_control_state;
    // Upstream's shared strip: the bottom bar and the zap banner draw the same
    // band through this one function, so neither can drift from the other.
    DrawLiveEpgStrip(paint_hdc, static_cast<int>(l.epg.left),
                     static_cast<int>(l.epg.right),
                     static_cast<int>(l.epg.top), s.epg_now_title,
                     s.epg_now_start_ms, s.epg_now_stop_ms, s.epg_next_title,
                     s.epg_next_start_ms, s.epg_next_stop_ms, /*aa=*/true);
  }

  if (l.has_speed) {
    DrawTextButton(paint_hdc, l.speed,
                   ShortSpeed(g_native_control_state.selected_speed_id),
                   is_focused(NativeFocusItem::kSpeed));
  }
  if (l.has_audio) {
    DrawIconButton(paint_hdc, l.audio, L"\xE8D6",
                   is_focused(NativeFocusItem::kAudio) ||
                       g_native_control_state.open_menu == NativeMenuKind::kAudio);
  }
  if (l.has_subtitles) {
    DrawIconButton(
        paint_hdc, l.subtitles, L"\xE190",
        is_focused(NativeFocusItem::kSubtitles) ||
            g_native_control_state.open_menu == NativeMenuKind::kSubtitles);
  }
  if (l.has_aspect) {
    DrawTextButton(paint_hdc, l.aspect,
                   LocalizedAspectLabel(g_native_control_state.aspect_label),
                   is_focused(NativeFocusItem::kAspect));
  }
  if (l.has_info) {
    DrawIconButton(paint_hdc, l.info, L"\xE946",
                   is_focused(NativeFocusItem::kInfo) ||
                       g_native_control_state.info_open);
  }
  // Four brackets outward = "enter fullscreen"; four inward = "leave". Both are
  // **drawn**, because Segoe MDL2 has no four-corner pair at all — its `E740` is
  // a two-headed diagonal arrow and `E73F` is two arrows pointing at each other,
  // while the shared Flutter overlay draws Material's four-corner pair. One
  // state, one picture, on every surface.
  if (g_native_control_state.fullscreen) {
    DrawFullscreenExitButton(paint_hdc, l.fullscreen,
                             is_focused(NativeFocusItem::kFullscreen));
  } else {
    DrawFullscreenEnterButton(paint_hdc, l.fullscreen,
                               is_focused(NativeFocusItem::kFullscreen));
  }
  if (l.has_pip) {
    DrawPictureInPictureButton(paint_hdc, l.mini,
                               is_focused(NativeFocusItem::kMiniPlayer));
  }
  if (l.has_favorite) {
    // Dart owns the store: a click sends "favorite" back and Dart pushes the
    // new state via setControlState. The accent tints the **glyph**, not the
    // button — the filled background means keyboard focus, which is what
    // `active` is for, and the Flutter overlay draws the same split.
    const bool favorited = g_native_control_state.is_favorite;
    DrawIconButton(paint_hdc, l.favorite, favorited ? L"\xE735" : L"\xE734",
                   is_focused(NativeFocusItem::kFavorite),
                   favorited ? std::optional<COLORREF>(RGB(123, 108, 246))
                             : std::nullopt);
  }
  if (l.has_go_live) {
    // The label is the action, not the state: this button used to read "LIVE",
    // duplicating the LIVE *status* badge in the top bar (which greys at the
    // very moment this appears) with a word that says nothing about what
    // clicking it does. Same wording now on Android, iOS, Linux and the shared
    // Flutter overlay.
    DrawTextButton(paint_hdc, l.go_live, Tr(L"Go to live", L"К эфиру"),
                   is_focused(NativeFocusItem::kGoLive));
  }
  if (l.has_quick_list) {
    // Segoe MDL2 "BulletedList" — the channel list, which is what this opens.
    // The **zapping** toggle is the bolt (`Icons.Filled.Bolt` on Android), not
    // this button. The filled background means focus *or* engaged, the same
    // split the audio/subtitle/info buttons above use for their own open
    // panels — here "engaged" is the list being on screen.
    DrawIconButton(paint_hdc, l.quick_list, L"\xE8FD",
                   is_focused(NativeFocusItem::kQuickList) || QuickListShown());
  }
  if (l.has_zap_modes) {
    // The same two glyphs Android uses: `Icons.Filled.Shuffle` and
    // `Icons.Filled.Bolt`. Two different fills, deliberately: focus is the
    // dim chrome highlight every button shares, while **the mode being on** is
    // the accent fill with a white glyph — the same "pressed" look the shared
    // Flutter overlay draws, and the one Android's `IconControlButton` uses for
    // `active`. Dart pushes the state back on `setZapModes`, so the button and
    // the session can never disagree. The bolt carries the countdown on
    // Android; here the number stays in the banner, already on screen.
    const bool random_on = g_native_control_state.zap_random;
    const bool auto_on = g_native_control_state.zap_auto;
    const bool random_focused = is_focused(NativeFocusItem::kZapRandom);
    const bool auto_focused = is_focused(NativeFocusItem::kZapAuto);
    if (MaterialIconsAvailable()) {
      // The same filled Material glyphs the shared Flutter overlay draws:
      // `Icons.shuffle` (U+E5A1) and `Icons.bolt` (U+E0EE).
      DrawMaterialIconButton(paint_hdc, l.zap_random, L'\xE5A1',
                             random_focused, random_on);
      DrawMaterialIconButton(paint_hdc, l.zap_auto, L'\xE0EE', auto_focused,
                             auto_on);
    } else {
      const COLORREF accent_fill = RGB(111, 95, 236);  // AppColors.accentFill
      DrawIconButton(
          paint_hdc, l.zap_random, L"\xE8B1", random_focused || random_on,
          std::nullopt, kNativeButtonRadius, 20,
          random_on ? std::optional<COLORREF>(accent_fill) : std::nullopt);
      DrawIconButton(paint_hdc, l.zap_auto, L"\xE945",
                     auto_focused || auto_on, std::nullopt,
                     kNativeButtonRadius, 20,
                     auto_on ? std::optional<COLORREF>(accent_fill)
                             : std::nullopt);
    }
  }
  }  // !l.is_mini (full chrome)
  else {
    // Compact picture-in-picture bar: transport, mute, then restore and close.
    DrawIconButton(
        paint_hdc, l.play,
        g_native_control_state.playing ? L"\xE769" : L"\xE768",
        is_focused(NativeFocusItem::kPlay));
    if (l.has_step) {
      DrawIconButton(paint_hdc, l.step_previous, L"\xE892",
                     is_focused(NativeFocusItem::kStepPrevious));
      DrawIconButton(paint_hdc, l.step_next, L"\xE893",
                     is_focused(NativeFocusItem::kStepNext));
    }
    DrawIconButton(paint_hdc, l.mute,
                   g_native_control_state.volume <= 0 ? L"\xE74F" : L"\xE767",
                   is_focused(NativeFocusItem::kMute));
    // By **destination**: outward brackets when this PiP returns to fullscreen,
    // inward brackets when it returns to a normal window. Same two pictures the
    // full bar uses, so the pair never changes meaning between modes.
    if (g_native_mini_return_fullscreen) {
      DrawFullscreenEnterButton(paint_hdc, l.restore,
                               is_focused(NativeFocusItem::kRestore));
    } else {
      DrawFullscreenExitButton(paint_hdc, l.restore,
                               is_focused(NativeFocusItem::kRestore));
    }
    // "Cancel" (X): every MDL2 build carries it, unlike ChromeClose. Posts
    // WM_CLOSE, so the close-to-tray preference still owns what "close" means.
    DrawIconButton(paint_hdc, l.close, L"\xE711",
                   is_focused(NativeFocusItem::kClose));
    // The watched-progress hairline rides along the very bottom edge, under
    // the transport row, so the window always answers "how far in" even after
    // this bar auto-hides (see MiniProgressShown).
    PaintMiniProgress(paint_hdc, rect);
  }

  PaintListMenu(paint_hdc, rect);
  RECT info_panel_rect = {0};
  if (HasInfoPanel()) {
    PaintInfoPanel(paint_hdc, rect);
    info_panel_rect = InfoPanelRect(rect);
  }

  const RECT top_bar = TopControlsRect(rect);
  const RECT bottom_bar = BottomControlsRect(rect);
  // Force everything GDI drew into the bars fully opaque (GDI leaves the alpha
  // byte at 0), while leaving the gradient backdrop FillVerticalScrim laid down
  // untouched — that is exactly what the `alpha == 0` test distinguishes, and
  // why the scrim's alpha never reaches 0. The RGB(3,4,7)/0x33 pair is a legacy
  // sentinel for a flat backdrop colour nothing paints any more; it is kept
  // only because a drawn pixel that happened to land on it should stay a
  // backdrop pixel rather than turn opaque.
  NormalizeNativeControlBitmapAlpha(pixels, width, height, top_bar,
                                     RGB(3, 4, 7), 0x33);
  NormalizeNativeControlBitmapAlpha(pixels, width, height, bottom_bar,
                                     RGB(3, 4, 7), 0x33);
  // If a menu is open (audio/subtitles/speed), make its background
  // semi-opaque (~40%) so the menu is easier to read.
  RECT menu_rect = CurrentMenuRect(rect);
  if (menu_rect.right > menu_rect.left && menu_rect.bottom > menu_rect.top) {
    const BYTE menu_alpha =
        g_native_control_state.open_menu == NativeMenuKind::kSubtitles
            ? 0x66
            : 0xFF;
    NormalizeNativeControlBitmapAlpha(pixels, width, height, menu_rect,
                                       RGB(8, 9, 14), menu_alpha);
    ApplyRoundRectAlphaMask(pixels, width, height, menu_rect,
                            NativeScale(kNativeMenuRadius));
  }
  if (info_panel_rect.right > info_panel_rect.left &&
      info_panel_rect.bottom > info_panel_rect.top) {
    NormalizeNativeControlBitmapAlpha(pixels, width, height, info_panel_rect,
                                       RGB(10, 11, 16), 0xFF);
    ApplyRoundRectAlphaMask(pixels, width, height, info_panel_rect,
                            NativeScale(kNativeInfoPanelRadius));
  }
  // Painted *after* the bars' and panels' alpha passes, because it runs its
  // own normalize + corner mask over its rect (PaintQuickList) and a pixel
  // normalized twice comes back double-darkened. Its band is banded clear of
  // both bars by construction (kNativeQuickListMarginTop/Bottom), so the two
  // passes can never meet.
  if (draws_quick_list) {
    PaintQuickList(paint_hdc, pixels, width, height, quick_list_rect);
  }
  if (RectWidth(loading) > 0 && RectHeight(loading) > 0) {
    PaintNativeLoading(paint_hdc, pixels, width, height, loading);
  }
  if (RectWidth(error) > 0 && RectHeight(error) > 0) {
    PaintNativeError(paint_hdc, pixels, width, height, error,
                     NativeErrorRetryRect(error),
                     g_native_control_state.error);
  }
  // Painted after the bars' alpha passes so its own normalize + rounded-corner
  // mask is not overwritten by the bottom bar's normalization.
  if (RectWidth(mode_chip) > 0 && RectHeight(mode_chip) > 0) {
    PaintZapModeChip(paint_hdc, pixels, width, height, mode_chip);
  }

  // Composite only the dirty bands (current + previously-touched control rects,
  // merged), each as a prcDirty sub-update of the layered surface, instead of
  // re-uploading the whole (mostly transparent) window every paint.
  CompositeOverlayBands(hwnd, hdc, paint_hdc, width, height, dirty_rects);

  // Keep the cached DIB/DC; remember this paint's rects for the next clear.
  buffer.prev_rects = std::move(current_rects);
  EndPaint(hwnd, &paint);
}

std::string NativeControlCommandFromPoint(HWND hwnd, int control_kind, int x,
                                          int y) {
  RECT rect;
  GetClientRect(hwnd, &rect);
  // The error panel owns its band: Retry inside the button, a no-op elsewhere so
  // a press on the message does not fall through to the chrome behind it.
  if (!g_native_control_state.error.empty()) {
    const RECT panel = NativeErrorRect(rect);
    if (PointInRect(x, y, panel)) {
      if (PointInRect(x, y, NativeErrorRetryRect(panel))) return "retry";
      if (NativeErrorShowsIgnore() &&
          PointInRect(x, y, NativeErrorIgnoreRect(panel))) {
        return "ignore";
      }
      return "show";
    }
  }
  const RECT top = TopControlsRect(rect);
  if (PointInRect(x, y, top)) {
    if (PointInRect(x, y,
                    RectFrom(NativeScale(12), NativeScale(8),
                             NativeScale(60), NativeScale(56)))) {
      return "back";
    }
    // Favorite star, drawn rightmost in the top bar (see PaintNativeControlBar).
    return "show";
  }

  if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
    const RECT menu = CurrentMenuRect(rect);
    if (PointInRect(x, y, menu)) {
      const auto &options = MenuOptions(g_native_control_state.open_menu);
      const RECT menu_local = OffsetRectToLocal(menu, menu.left, menu.top);
      const auto option_rects = MenuOptionRects(menu_local);
      for (size_t i = 0; i < option_rects.size(); i++) {
        const RECT option_rect = RectFrom(menu.left + option_rects[i].left,
                                          menu.top + option_rects[i].top,
                                          menu.left + option_rects[i].right,
                                          menu.top + option_rects[i].bottom);
        if (PointInRect(x, y, option_rect)) {
          const int option_index =
              g_native_menu_scroll_offset + static_cast<int>(i);
          if (option_index >= 0 &&
              option_index < static_cast<int>(options.size())) {
            return MenuSelectCommandPrefix(g_native_control_state.open_menu) +
                   options[option_index].id;
          }
        }
      }
      return "show";
    }
  }

  // Clicking inside the info panel keeps it (and the controls) up.
  if (HasInfoPanel() && PointInRect(x, y, InfoPanelRect(rect))) {
    return "show";
  }

  const BottomLayout l = ComputeBottomLayout(rect);
  if (!PointInRect(x, y, l.bottom)) {
    return "show";
  }
  if (l.is_mini) {
    if (PointInRect(x, y, l.play)) {
      return "playPause";
    }
    if (l.has_step && PointInRect(x, y, l.step_previous)) {
      return "zap:down";
    }
    if (l.has_step && PointInRect(x, y, l.step_next)) {
      return "zap:up";
    }
    if (PointInRect(x, y, l.mute)) {
      return "muteToggle";
    }
    if (PointInRect(x, y, l.restore)) {
      return "miniPlayer";
    }
    if (PointInRect(x, y, l.close)) {
      return "closeWindow";
    }
    return "show";
  }
  if (PointInRect(x, y, l.play)) {
    return "playPause";
  }
  if (l.has_step && PointInRect(x, y, l.step_previous)) {
    return "zap:down";
  }
  if (l.has_step && PointInRect(x, y, l.step_next)) {
    return "zap:up";
  }
  if (l.has_seek) {
    if (PointInRect(x, y, l.seek_back)) {
      return "seekBack";
    }
    if (PointInRect(x, y, l.seek_forward)) {
      return "seekForward";
    }
  }
  if (l.has_scrubber &&
      PointInRect(x, y,
                  RectFrom(l.progress.left, l.progress.top - 14,
                           l.progress.right, l.progress.bottom + 14))) {
    return "seekPercent:" + std::to_string(RatioFromX(x, l.progress));
  }
  if (l.has_mute && PointInRect(x, y, l.mute)) {
    return "muteToggle";
  }
  if (l.has_volume &&
      PointInRect(x, y,
                  RectFrom(l.volume.left, l.volume.top - 14, l.volume.right,
                           l.volume.bottom + 14))) {
    return "volumePercent:" + std::to_string(RatioFromX(x, l.volume));
  }
  if (l.has_speed && PointInRect(x, y, l.speed)) {
    return "menu:speed";
  }
  if (l.has_audio && PointInRect(x, y, l.audio)) {
    return "menu:audio";
  }
  if (l.has_subtitles && PointInRect(x, y, l.subtitles)) {
    return "menu:subtitles";
  }
  if (l.has_aspect && PointInRect(x, y, l.aspect)) {
    return "aspect";
  }
  if (l.has_info && PointInRect(x, y, l.info)) {
    return "info";
  }
  if (PointInRect(x, y, l.fullscreen)) {
    return "fullscreen";
  }
  if (l.has_pip && PointInRect(x, y, l.mini)) {
    return "miniPlayer";
  }
  if (l.has_go_live && PointInRect(x, y, l.go_live)) {
    return "goLive";
  }
  if (l.has_favorite && PointInRect(x, y, l.favorite)) {
    return "favorite";
  }
  if (l.has_quick_list && PointInRect(x, y, l.quick_list)) {
    return QuickListToggleCommand();
  }
  if (l.has_zap_modes && PointInRect(x, y, l.zap_random)) {
    return "zap:random";
  }
  if (l.has_zap_modes && PointInRect(x, y, l.zap_auto)) {
    return "zap:auto";
  }
  // A press on an **open** quick list never reaches here: its rows and its
  // margin are answered in `NativeControlsWndProc`'s `WM_LBUTTONDOWN`, which
  // returns before this is called - a row needs two commands (move, then
  // activate) and a panel press needs none, neither of which this
  // one-string-per-point contract can express. Left out on purpose rather than
  // half-implemented.
  return "show";
}

// Where along its track the pointer is, for the slider currently being dragged.
//
// Deliberately recomputed from the *track* rather than hit-tested from the
// point: a drag is expected to keep working when the pointer wanders off the
// 6px-tall groove, or past either end of it. [RatioFromX] clamps, so dragging
// beyond the track pins to 0 or 1.
double SliderRatioFromX(HWND hwnd, NativeSliderDrag drag, int x) {
  RECT rect;
  GetClientRect(hwnd, &rect);
  const BottomLayout l = ComputeBottomLayout(rect);
  return RatioFromX(x, drag == NativeSliderDrag::kVolume ? l.volume
                                                         : l.progress);
}

// Finishes a slider drag, optionally committing the value under [x].
//
// The state is cleared *before* `ReleaseCapture`, because that call sends
// `WM_CAPTURECHANGED` straight back into this window — and that handler's job
// is to abandon a drag it finds still live, which would otherwise wipe the very
// values this function is about to use.
void EndNativeSliderDrag(HWND hwnd, bool commit, int x) {
  const NativeSliderDrag drag = g_native_slider_drag;
  if (drag == NativeSliderDrag::kNone) {
    return;
  }
  g_native_slider_drag = NativeSliderDrag::kNone;
  g_native_slider_last_sent = -1.0;
  const bool had_preview = g_native_seek_preview >= 0.0;
  g_native_seek_preview = -1.0;
  if (GetCapture() == hwnd) {
    ReleaseCapture();
  }
  if (had_preview) {
    InvalidateRect(hwnd, nullptr, FALSE);
  }
  if (!commit) {
    return;
  }
  HWND parent = NativeControlsOwner(hwnd);
  if (parent == nullptr) {
    return;
  }
  const std::string command =
      (drag == NativeSliderDrag::kSeek ? std::string("seekPercent:")
                                       : std::string("volumePercent:")) +
      std::to_string(SliderRatioFromX(hwnd, drag, x));
  PostMessage(parent, kNativeControlCommandMessage,
              reinterpret_cast<WPARAM>(new std::string(command)), 0);
}

bool IsKeyRepeat(LPARAM lparam) { return ((lparam >> 30) & 1) != 0; }

// Whether this press belongs to zapping, and so must **not** be treated as the
// "user activity" that reveals the chrome.
//
// Load-bearing, not an optimisation: both child window procedures *post*
// kNativeVideoSurfaceInputMessage ahead of the key itself, and that message
// calls ShowNativeControls(true). Posted messages are processed in order, so
// without this check the chrome would already be up by the time
// MessageHandler decided the key was an arrow — and the arrows only zap while
// it is hidden, which means zapping could never start from a remote at all.
// The key-up is suppressed on the same terms, or the release would reveal what
// the press deliberately did not.
bool IsZapKeyPress(UINT message, WPARAM wparam, LPARAM lparam) {
  if (message != WM_KEYDOWN && message != WM_KEYUP) {
    return false;
  }
  const bool is_repeat = message == WM_KEYDOWN && IsKeyRepeat(lparam);
  return iptvs::DecideZapKey(static_cast<int>(wparam), ZapActive(),
                             g_native_controls_chrome_visible,
                             ZapDigitsPending(), is_repeat, QuickListShown())
      .consumed();
}

// Whether this press must **not** raise the chrome before `MessageHandler`
// gets to decide what it means.
//
// Same trap `IsZapKeyPress` documents, one key wider. Both child window
// procedures *post* kNativeVideoSurfaceInputMessage ahead of the key itself,
// and that message calls ShowNativeControls(true); posted messages are
// processed in order, so any key whose handling reads the chrome's state sees
// it already `true` by the time it is decided.
//
// Escape joined the list when it grew a Back ladder
// (`iptvs::NextPlayerBackAction`): with the chrome hidden, Escape means
// "leave the player", but the reveal would land first and turn every press
// into "hide the chrome I just raised" — a key that toggles the bars forever
// and never exits. It was safe while Escape sent "back" unconditionally,
// which is exactly why the ladder had to bring this with it.
bool SuppressesControlsReveal(UINT message, WPARAM wparam, LPARAM lparam) {
  if ((message == WM_KEYDOWN || message == WM_KEYUP) && wparam == VK_ESCAPE) {
    return true;
  }
  return IsZapKeyPress(message, wparam, lparam);
}

LRESULT CALLBACK NativeControlsWndProc(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept {
  switch (message) {
  case WM_ERASEBKGND:
    return 1;
  case WM_PAINT: {
    const int control_kind =
        static_cast<int>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
    // The window's *current* mode, read at paint time. Every push and every
    // transition tries to keep the cached flag right, but the bar is what the
    // user sees: a stale `fullscreen` here drew the inward "leave" arrows on a
    // windowed player (reported on VOD right after a Live/PiP session). The
    // style of the **owner** window is the only authority — the overlay itself
    // is a layered popup, so `GetAncestor(..., GA_ROOT)` would always read
    // "fullscreen" — and it costs one call per paint.
    HWND owner = NativeControlsOwner(hwnd);
    if (g_native_window_mini) {
      g_native_control_state.fullscreen = false;
    } else if (owner) {
      const LONG_PTR style = GetWindowLongPtr(owner, GWL_STYLE);
      g_native_control_state.fullscreen =
          (style & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW;
    }
    PaintNativeControlBar(hwnd, control_kind);
    return 0;
  }
  case WM_SETCURSOR:
    if (!g_native_video_cursor_visible) {
      SetCursor(nullptr);
      return TRUE;
    }
    break;
  case WM_MOUSEACTIVATE:
    return MA_NOACTIVATE;
  case WM_KEYDOWN:
  case WM_KEYUP:
  case WM_SYSKEYDOWN:
  case WM_SYSKEYUP:
    if (HWND parent = NativeControlsOwner(hwnd)) {
      if (!SuppressesControlsReveal(message, wparam, lparam)) {
        PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
      }
      PostMessage(parent, message, wparam, lparam);
      return 0;
    }
    break;
  case WM_MOUSEMOVE: {
    // Mouse interaction takes over from keyboard navigation, so hide the
    // keyboard focus ring until arrows/OK are used again.
    g_native_keyboard_focus_visible = false;
    if (g_native_slider_drag != NativeSliderDrag::kNone) {
      // A capture can outlive the button (an Alt-Tab away and back, a system
      // dialog stealing input); the button state in `wparam` is the reliable
      // signal that the gesture is over.
      if ((wparam & MK_LBUTTON) == 0) {
        EndNativeSliderDrag(hwnd, false, GET_X_LPARAM(lparam));
        return 0;
      }
      const int x = GET_X_LPARAM(lparam);
      const double ratio = SliderRatioFromX(hwnd, g_native_slider_drag, x);
      if (g_native_slider_drag == NativeSliderDrag::kSeek) {
        if (ratio != g_native_seek_preview) {
          g_native_seek_preview = ratio;
          InvalidateRect(hwnd, nullptr, FALSE);
        }
      } else if (ratio != g_native_slider_last_sent) {
        g_native_slider_last_sent = ratio;
        if (HWND parent = NativeControlsOwner(hwnd)) {
          PostMessage(
              parent, kNativeControlCommandMessage,
              reinterpret_cast<WPARAM>(
                  new std::string("volumePercent:" + std::to_string(ratio))),
              0);
        }
      }
      // The bar must not auto-hide out from under the thumb mid-gesture.
      if (HWND parent = NativeControlsOwner(hwnd)) {
        KillTimer(parent, kNativeControlsHideTimer);
        SetTimer(parent, kNativeControlsHideTimer, 3500, nullptr);
      }
      return 0;
    }
    if (!HasPointerMoved(lparam, &g_last_controls_mouse)) {
      return 0;
    }
    if (g_native_control_state.playing) {
      if (HWND parent = NativeControlsOwner(hwnd)) {
        KillTimer(parent, kNativeControlsHideTimer);
        SetTimer(parent, kNativeControlsHideTimer, 3500, nullptr);
      }
    }
    break;
  }
  case WM_LBUTTONUP:
    if (g_native_back_armed) {
      g_native_back_armed = false;
      if (GetCapture() == hwnd) {
        ReleaseCapture();
      }
      const int control_kind =
          static_cast<int>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
      if (NativeControlCommandFromPoint(
              hwnd, control_kind, GET_X_LPARAM(lparam),
              GET_Y_LPARAM(lparam)) == "back") {
        if (HWND parent = NativeControlsOwner(hwnd)) {
          PostMessage(parent, kNativeControlCommandMessage,
                      reinterpret_cast<WPARAM>(new std::string("back")), 0);
        }
      }
      return 0;
    }
    if (g_native_zap_hold.mouse_down) {
      // The bolt's press resolves here: a click toggles the mode, a hold that
      // already opened the pace menu leaves it standing, and a release off the
      // button does nothing — ordinary button semantics.
      const bool opened = g_native_zap_hold.mouse_opened;
      g_native_zap_hold.mouse_down = false;
      g_native_zap_hold.mouse_opened = false;
      if (HWND owner = NativeControlsOwner(hwnd)) {
        KillTimer(owner, kNativeZapHoldTimer);
      }
      if (GetCapture() == hwnd) {
        ReleaseCapture();
      }
      RECT client;
      GetClientRect(hwnd, &client);
      const BottomLayout layout = ComputeBottomLayout(client);
      const bool on_button =
          layout.has_zap_modes &&
          PointInRect(GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam),
                      layout.zap_auto);
      if (!opened && on_button) {
        if (HWND owner = NativeControlsOwner(hwnd)) {
          PostMessage(owner, kNativeControlCommandMessage,
                      reinterpret_cast<WPARAM>(new std::string("zap:auto")), 0);
        }
      }
      return 0;
    }
    if (g_native_slider_drag != NativeSliderDrag::kNone) {
      EndNativeSliderDrag(hwnd, true, GET_X_LPARAM(lparam));
      return 0;
    }
    break;
  case WM_CAPTURECHANGED:
    // Something else took the mouse — abandon rather than commit a value the
    // user never released on.
    g_native_back_armed = false;
    if (g_native_zap_hold.mouse_down) {
      g_native_zap_hold.mouse_down = false;
      g_native_zap_hold.mouse_opened = false;
      if (HWND owner = NativeControlsOwner(hwnd)) {
        KillTimer(owner, kNativeZapHoldTimer);
      }
    }
    EndNativeSliderDrag(hwnd, false, 0);
    return 0;
  case WM_LBUTTONDOWN: {
    g_native_keyboard_focus_visible = false;
    // A press on a quick-list **row** is the one hit on this surface that
    // means two commands - put the cursor on the row, then play it - and
    // `NativeControlCommandFromPoint` returns a single string by contract, so
    // the pair is emitted here, in that order, at the press. Same order as the
    // Flutter overlay's row handler (`player_overlay.dart`), which is what
    // makes a click on an unselected row one gesture instead of two, and what
    // keeps "click a row" meaning the same thing on both Windows surfaces.
    if (QuickListShown()) {
      RECT client;
      GetClientRect(hwnd, &client);
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      int move_delta = 0;
      if (QuickListRowHit(client, x, y, &move_delta)) {
        if (HWND parent = NativeControlsOwner(hwnd)) {
          if (move_delta != 0) {
            PostMessage(parent, kNativeControlCommandMessage,
                        reinterpret_cast<WPARAM>(new std::string(
                            "zap:move:" + std::to_string(move_delta))),
                        0);
          }
          PostMessage(parent, kNativeControlCommandMessage,
                      reinterpret_cast<WPARAM>(
                          new std::string("zap:activate")),
                      0);
        }
        return 0;
      }
      // The panel's own area - the header, the padding around the rows, the
      // empty/loading body - is a dismiss target: a press there closes the
      // list, the way an outside click closes any popup. It must not fall
      // through to the chrome toggle underneath either.
      if (PointInRect(x, y, QuickListRect(client))) {
        if (HWND parent = NativeControlsOwner(hwnd)) {
          PostMessage(parent, kNativeControlCommandMessage,
                      reinterpret_cast<WPARAM>(
                          new std::string("zap:close")),
                      0);
        }
        return 0;
      }
    }
    // A press anywhere outside an open popup menu dismisses it and goes no
    // further. Selecting a speed is the *menu item* hit test inside the rect;
    // an outside press must not also act on the control (or empty video) under
    // it — that is how an outside click left the speed window hanging or
    // reached a button the user was not aiming for. A dismiss is a dismiss,
    // not a click-through.
    if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
      RECT client_rect;
      GetClientRect(hwnd, &client_rect);
      if (!PointInRect(GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam),
                       CurrentMenuRect(client_rect))) {
        g_native_control_state.open_menu = NativeMenuKind::kNone;
        InvalidateRect(hwnd, nullptr, FALSE);
        if (HWND parent = NativeControlsOwner(hwnd)) {
          PostMessage(parent, kNativeControlsLayoutMessage, 0, 0);
        }
        return 0;
      }
    }
    const int control_kind =
        static_cast<int>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
    const std::string command = NativeControlCommandFromPoint(
        hwnd, control_kind, GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam));
    if (command == "back") {
      g_native_back_armed = true;
      SetCapture(hwnd);
      return 0;
    }
    // The auto-switch button is one gesture deeper than a toggle: a **hold**
    // opens the pace menu, a click still flips the mode. The button is the
    // only control with a second action, so this is the one place the press is
    // resolved on release instead of here.
    if (command == "zap:auto") {
      g_native_zap_hold.mouse_down = true;
      g_native_zap_hold.mouse_opened = false;
      SetCapture(hwnd);
      if (HWND owner = NativeControlsOwner(hwnd)) {
        // A bar that hides while the button is held would take the button (and
        // the release) out from under the gesture.
        KillTimer(owner, kNativeControlsHideTimer);
        SetTimer(owner, kNativeZapHoldTimer, kNativeZapHoldMs, nullptr);
      }
      return 0;
    }
    // Both sliders become drags from here. Capture is what makes the gesture
    // survive the pointer leaving the track — without it the window stops
    // seeing moves, and never sees the button-up either.
    if (command.rfind("volumePercent:", 0) == 0) {
      g_native_slider_drag = NativeSliderDrag::kVolume;
      g_native_slider_last_sent =
          SliderRatioFromX(hwnd, NativeSliderDrag::kVolume,
                           GET_X_LPARAM(lparam));
      SetCapture(hwnd);
      // Falls through: volume applies immediately, on press and on every move.
    } else if (command.rfind("seekPercent:", 0) == 0) {
      g_native_slider_drag = NativeSliderDrag::kSeek;
      g_native_seek_preview = SliderRatioFromX(
          hwnd, NativeSliderDrag::kSeek, GET_X_LPARAM(lparam));
      SetCapture(hwnd);
      InvalidateRect(hwnd, nullptr, FALSE);
      // Committed on release instead — a drag across a full-width scrubber
      // would otherwise ask the player for a seek per pixel. A plain click
      // still seeks: it is a press and a release with nothing in between.
      return 0;
    }
    // Menu open/close and the info panel are owned entirely by the overlay; they
    // don't round-trip to Dart (the option lists arrive via setControlState).
    ApplyOverlayOwnedCommand(hwnd, NativeControlsOwner(hwnd), command);
    if (command.rfind("menu:", 0) == 0 || command == "info") {
      return 0;
    }
    if (command.rfind("audioTrack:", 0) == 0 ||
        command.rfind("subtitleTrack:", 0) == 0 ||
        command.rfind("speed:", 0) == 0 ||
        command.rfind("zap:dwell:", 0) == 0) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
      if (HWND parent = NativeControlsOwner(hwnd)) {
        PostMessage(parent, kNativeControlsLayoutMessage, 0, 0);
      }
    }
    if (HWND parent = NativeControlsOwner(hwnd)) {
      PostMessage(parent, kNativeControlCommandMessage,
                  reinterpret_cast<WPARAM>(new std::string(command)), 0);
    }
    return 0;
  }
  case WM_MOUSEWHEEL: {
    RECT rect;
    GetClientRect(hwnd, &rect);
    POINT point;
    if (!GetCursorPos(&point)) {
      break;
    }
    ScreenToClient(hwnd, &point);
    if (g_native_control_state.open_menu != NativeMenuKind::kNone &&
        PointInRect(point.x, point.y, CurrentMenuRect(rect)) &&
        MenuMaxScrollOffset() > 0) {
      const int delta = GET_WHEEL_DELTA_WPARAM(wparam);
      g_native_menu_scroll_offset += delta > 0 ? -1 : 1;
      ClampMenuScrollOffset();
      SetWindowPos(hwnd, HWND_TOP, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
      InvalidateRect(hwnd, nullptr, FALSE);
      return 0;
    }
    if (QuickListShown() && PointInRect(point.x, point.y, QuickListRect(rect))) {
      const int delta = iptvs::QuickListWheelDelta(
          GET_WHEEL_DELTA_WPARAM(wparam));
      if (delta != 0 && NativeControlsOwner(hwnd)) {
        const std::string cmd = "zap:move:" + std::to_string(delta);
        PostMessage(NativeControlsOwner(hwnd), kNativeControlCommandMessage,
                    reinterpret_cast<WPARAM>(new std::string(cmd)), 0);
      }
      return 0;
    }
    break;
  }
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

LRESULT CALLBACK NativeVideoSurfaceWndProc(HWND hwnd, UINT message,
                                           WPARAM wparam,
                                           LPARAM lparam) noexcept {
  switch (message) {
  case WM_ERASEBKGND:
    return 1;
  case WM_SETCURSOR:
    if (!g_native_video_cursor_visible) {
      SetCursor(nullptr);
      return TRUE;
    }
    break;
  case WM_KEYDOWN:
  case WM_KEYUP:
  case WM_SYSKEYDOWN:
  case WM_SYSKEYUP:
    if (HWND parent = GetParent(hwnd)) {
      if (!SuppressesControlsReveal(message, wparam, lparam)) {
        PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
      }
      PostMessage(parent, message, wparam, lparam);
      return 0;
    }
    break;
  case WM_MOUSEMOVE:
    if (!HasPointerMoved(lparam, &g_last_video_mouse)) {
      return 0;
    }
    if (HWND parent = GetParent(hwnd)) {
      PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
    }
    break;
  case WM_LBUTTONDOWN:
    // While the quick list is open this surface is, by construction, the area
    // *outside* the list: the overlay's region covers only the panel, so a
    // press arriving here did not land on it. It dismisses the list, exactly as
    // a press in the panel margin does on the overlay — a dismiss, not a
    // click-through, so it must not also reveal the chrome or act on the video.
    if (QuickListShown()) {
      if (HWND parent = GetParent(hwnd)) {
        PostMessage(parent, kNativeControlCommandMessage,
                    reinterpret_cast<WPARAM>(new std::string("zap:close")), 0);
      }
      return 0;
    }
    // A press on the video is an outside press while a popup menu is up — the
    // controls overlay's region covers only its bars and the menu, so this
    // surface is the rest of the window. The overlay closes on a press on its
    // own chrome; this must dismiss the same menu the same way and swallow the
    // press (no chrome reveal, no click-through), or an outside click leaves
    // the speed window hanging — which is exactly the "click outside must close
    // without changing the selection" report. The `kNativeControlsLayoutMessage`
    // round-trip to the parent is what the overlay's own dismiss uses to
    // rebuild the region (the menu rect leaves it) and repaint.
    if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
      if (HWND parent = GetParent(hwnd)) {
        PostMessage(parent, kNativeControlsLayoutMessage, 0, 0);
      }
      return 0;
    }
    if (HWND parent = GetParent(hwnd)) {
      PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
    }
    // Mini-player: dragging anywhere on the video moves the window. Deliberately
    // not a system HTCAPTION move loop: Windows' own edge snap rewrote the size
    // of the frameless window the moment it reached a screen edge. The root
    // window runs a small captured drag of its own (StartMiniPlayerDrag), which
    // also means the work-area snap is ours alone.
    if (g_native_window_mini) {
      if (HWND root = GetAncestor(hwnd, GA_ROOT)) {
        PostMessage(root, kMiniDragStartMessage, 0, 0);
        return 0;
      }
    }
    break;
  case WM_MOUSEWHEEL: {
    // Win32 sends WM_MOUSEWHEEL to the **focus** window, not to the one under
    // the cursor - and the focus sits on this surface for as long as native
    // playback runs (see the `SetFocus` in the chrome-visibility pass). So this,
    // not the overlay window, is where a wheel over the quick list actually
    // arrives. The overlay's own handler stays for the case where it does hold
    // focus, and the two answer identically: both derive the panel rect from
    // the client rect, and this surface fills it.
    if (QuickListShown()) {
      RECT rect;
      GetClientRect(hwnd, &rect);
      POINT point;
      if (GetCursorPos(&point)) {
        ScreenToClient(hwnd, &point);
        if (PointInRect(point.x, point.y, QuickListRect(rect))) {
          const int delta =
              iptvs::QuickListWheelDelta(GET_WHEEL_DELTA_WPARAM(wparam));
          if (delta != 0) {
            if (HWND parent = GetParent(hwnd)) {
              PostMessage(parent, kNativeControlCommandMessage,
                          reinterpret_cast<WPARAM>(new std::string(
                              "zap:move:" + std::to_string(delta))),
                          0);
            }
          }
          // Swallowed either way: the panel is open over the video, so a
          // notch over it means "move the cursor", never "scroll the page".
          return 0;
        }
      }
    }
    if (HWND parent = GetParent(hwnd)) {
      PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
    }
    break;
  }
  case WM_LBUTTONDBLCLK:
    // Double click on the picture toggles fullscreen, the same gesture the
    // shared Flutter overlay has always had. On this surface the video is a
    // child HWND that covers the Flutter view, so the gesture never reached
    // the overlay: VOD (which opens here) ignored it while live — usually the
    // adopted SDR preview on the embedded surface — worked, reported as "double
    // click does nothing in a film". Mini is excluded: there a press picks the
    // window up, and a double click must not also restyle it mid-gesture.
    if (!g_native_window_mini) {
      if (HWND parent = GetParent(hwnd)) {
        PostMessage(parent, kNativeControlCommandMessage,
                    reinterpret_cast<WPARAM>(new std::string("fullscreen")), 0);
      }
      return 0;
    }
    break;
  case WM_RBUTTONDOWN:
  case WM_MBUTTONDOWN:
    if (HWND parent = GetParent(hwnd)) {
      PostMessage(parent, kNativeVideoSurfaceInputMessage, 0, 0);
    }
    break;
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

void EnsureNativeVideoSurfaceClass() {
  static bool registered = false;
  if (registered) {
    return;
  }
  WNDCLASS window_class{};
  window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
  window_class.lpszClassName = kNativeVideoSurfaceClassName;
  window_class.style = CS_HREDRAW | CS_VREDRAW | CS_OWNDC | CS_DBLCLKS;
  window_class.cbClsExtra = 0;
  window_class.cbWndExtra = 0;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.hIcon = nullptr;
  window_class.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
  window_class.lpszMenuName = nullptr;
  window_class.lpfnWndProc = NativeVideoSurfaceWndProc;
  RegisterClass(&window_class);
  registered = true;
}

void EnsureNativeControlsClass() {
  static bool registered = false;
  if (registered) {
    return;
  }
  WNDCLASS window_class{};
  window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
  window_class.lpszClassName = kNativeControlsClassName;
  window_class.style = CS_HREDRAW | CS_VREDRAW;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.hbrBackground = nullptr;
  window_class.lpfnWndProc = NativeControlsWndProc;
  RegisterClass(&window_class);
  registered = true;
}

} // namespace

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  LoadBundledFonts();

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterNativeHdrPlayerChannel();
  RegisterTrayChannel();
  RegisterClockChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // The tray icon outlives the first frame: it is the one affordance left after
  // the window hides to the tray, so it must exist even before Dart has drawn.
  CreateTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // Last chance to remember where the mini-player sat: quitting from PiP (the
  // mini bar's X, close-to-tray, or a route exit) never passes through the
  // restore leg, so without this the next visit used the frame from the
  // previous drag. The channel is still alive here; NotifyMiniPlacement is a
  // no-op outside mini mode.
  NotifyMiniPlacement();
  ResetZapBanner();
  SetNativeWindowFullscreen(false);
  DestroyNativeControls();
  DestroyNativeVideoSurface();
  DestroyTrayIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

// ── system tray icon ───────────────────────────────────────────────────────

void FlutterWindow::CreateTrayIcon() {
  HWND hwnd = GetHandle();
  if (!hwnd || tray_icon_created_) {
    return;
  }
  HICON icon = nullptr;
  // Load the app icon at the shell's small-icon size. The module handle must be
  // explicit: `LoadIconW(nullptr, ...)` reads the low word of the resource id as
  // a *predefined* Windows icon id (101 is not one), so it returned NULL and the
  // tray fell back to the generic IDI_APPLICATION glyph.
  const int icon_size = GetSystemMetrics(SM_CXSMICON);
  icon = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
      icon_size, icon_size, LR_SHARED));
  if (!icon) {
    icon = LoadIconW(nullptr, IDI_APPLICATION);
  }

  NOTIFYICONDATAW nid = {};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = icon;
  lstrcpynW(nid.szTip, L"iptvs", _countof(nid.szTip));

  if (Shell_NotifyIconW(NIM_ADD, &nid)) {
    tray_icon_created_ = true;
    tray_owner_hwnd_ = hwnd;
  }
}

void FlutterWindow::DestroyTrayIcon() {
  if (!tray_icon_created_) {
    return;
  }
  HWND hwnd = tray_owner_hwnd_ ? tray_owner_hwnd_ : GetHandle();
  NOTIFYICONDATAW nid = {};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_icon_created_ = false;
  tray_owner_hwnd_ = nullptr;
}

void FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  // Close-to-tray is how the app usually "closes" from PiP: the window is
  // hidden, not destroyed, so this is the save point for the frame the user
  // left it at (OnDestroy covers the quit path).
  NotifyMiniPlacement();
  if (hwnd && GetWindowRect(hwnd, &tray_hidden_frame_)) {
    // A monitor can sleep or be re-docked while the window is hidden, and
    // Windows may then park the hidden HWND on the primary monitor. Capture the
    // frame before hiding so RestoreFromTray can put it back on the monitor the
    // user actually hid it on (if that monitor is still present).
    tray_hidden_maximized_ = IsZoomed(hwnd) != FALSE;
    has_tray_hidden_placement_ = true;
  }
  if (hwnd) {
    ShowWindow(hwnd, SW_HIDE);
  }
  // The controls overlay is an *owned* WS_POPUP of the top-level, and Windows
  // auto-hides owned windows only when the owner is minimized — `SW_HIDE`
  // leaves it up alone, still drawing the chrome on an otherwise hidden
  // window. The video surface is a WS_CHILD and hides with the parent, which
  // is exactly the reported shape (VOD on the native HDR surface). Hide it
  // alongside the window; RestoreFromTray re-applies its tracked state.
  if (native_controls_overlay_) {
    ShowWindow(native_controls_overlay_, SW_HIDE);
  }
  // Tell Dart to silence playback directly: `SW_HIDE` does not drive the
  // engine to `AppLifecycleState.hidden` on Windows, so the lifecycle observers
  // never fire and the stream keeps playing behind the hidden window.
  if (tray_channel_) {
    tray_channel_->InvokeMethod(
        "trayHidden", std::make_unique<flutter::EncodableValue>(true));
  }
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  // Undo any move Windows made while the window was hidden (a display
  // sleep/wake can collapse it onto the primary). ApplyFramePlacement refuses
  // the saved rect if that monitor is gone, leaving the window where Windows
  // put it instead of restoring it off-screen.
  if (has_tray_hidden_placement_) {
    const RECT frame = tray_hidden_frame_;
    const bool maximized = tray_hidden_maximized_;
    has_tray_hidden_placement_ = false;
    ApplyFramePlacement(hwnd, frame, maximized);
  }
  ShowWindow(hwnd, SW_SHOW);
  // Mirror of HideToTray's explicit overlay hide: reshow it if the tracked
  // chrome state calls for one.
  ApplyNativeControlsVisibility();
  SetForegroundWindow(hwnd);
  // Mirror of HideToTray's `trayHidden`: tell Dart the window came back so the
  // preview/player the hide paused can resume.
  if (tray_channel_) {
    tray_channel_->InvokeMethod(
        "trayShown", std::make_unique<flutter::EncodableValue>(true));
  }
}

namespace {

// Adds/removes this window's taskbar button. WS_EX_TOOLWINDOW alone keeps the
// button from coming back, but an existing button survives the style change
// until the shell is told — ITaskbarList is the direct, flicker-free way (a
// hide/show cycle would trip the tray-hidden playback pause).
void SetTaskbarTab(HWND hwnd, bool show) {
  if (!hwnd) {
    return;
  }
  ITaskbarList *taskbar = nullptr;
  if (FAILED(CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&taskbar))) ||
      taskbar == nullptr) {
    return;
  }
  if (SUCCEEDED(taskbar->HrInit())) {
    if (show) {
      taskbar->AddTab(hwnd);
    } else {
      taskbar->DeleteTab(hwnd);
    }
  }
  taskbar->Release();
}

}  // namespace

void FlutterWindow::SetAlwaysOnTop(bool on) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  // Always-on-top is a window style, not a one-shot raise: HWND_TOPMOST keeps
  // the window above non-topmost windows for as long as the style holds, and
  // HWND_NOTOPMOST removes it. No size/move/activate side effects.
  SetWindowPos(hwnd, on ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

flutter::EncodableMap FlutterWindow::CurrentWindowPlacement() {
  flutter::EncodableMap out;
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return out;
  }
  // GetWindowRect, not GetClientRect: what the user positions is the frame, and
  // restoring client coordinates would shave the border off the window on every
  // run and ratchet it smaller. Physical pixels, matching SetWindowPos below.
  RECT frame;
  bool maximized;
  if (native_window_mini_ && mini_restore_frame_valid_) {
    // Quitting from PiP must record the **main** window, not the compact one:
    // otherwise the next boot opens at the PiP position/size. The restore frame
    // captured on entry (and the saved maximize state) is that main window.
    frame = mini_restore_frame_;
    maximized = mini_restore_maximized_;
  } else if (has_tray_hidden_placement_ && !IsWindowVisible(hwnd)) {
    // A display sleep/wake can move a hidden HWND to the primary monitor. What
    // the user considers "the window's position" is the frame it had when it
    // was hidden, not where Windows parked it meanwhile, so record that frame
    // if the app quits while still hidden. (The same frame drives restore.)
    frame = tray_hidden_frame_;
    maximized = tray_hidden_maximized_;
  } else {
    if (!GetWindowRect(hwnd, &frame)) {
      return out;
    }
    maximized = IsZoomed(hwnd) != FALSE;
  }
  out[flutter::EncodableValue("x")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.left));
  out[flutter::EncodableValue("y")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.top));
  out[flutter::EncodableValue("width")] = flutter::EncodableValue(
      static_cast<int64_t>(frame.right - frame.left));
  out[flutter::EncodableValue("height")] = flutter::EncodableValue(
      static_cast<int64_t>(frame.bottom - frame.top));
  out[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(maximized);
  return out;
}

namespace {

// Applies a frame rectangle and, when asked, maximizes on the monitor that
// rectangle belongs to. Returns false when no monitor still contains it (an
// undocked display): the caller then keeps the window's current place.
//
// A monitor can be gone by the time the app is reopened: an undocked dock, a
// projector left behind, a docking station on the other side of the building.
// Restoring the rectangle anyway parks the window where the user cannot reach
// it. `MONITOR_DEFAULTTONULL` means "no", where `NEAREST` would silently accept
// one. A partially offscreen rect passes on purpose: the user can drag it back.
// Sizes are clamped to the work area so a window remembered on a 4K panel does
// not open larger than the monitor actually in use.
//
// `SW_MAXIMIZE` maximizes on whichever monitor *currently* contains the window,
// so the move has to happen first; otherwise a window closed maximized on a
// secondary monitor restores on the primary.
bool ApplyFramePlacement(HWND hwnd, const RECT& wanted, bool maximized) {
  HMONITOR monitor = MonitorFromRect(&wanted, MONITOR_DEFAULTTONULL);
  if (monitor == nullptr) {
    return false;
  }
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) {
    return false;
  }

  const RECT& work = info.rcWork;
  LONG x = wanted.left;
  LONG y = wanted.top;
  LONG w = wanted.right - wanted.left;
  LONG h = wanted.bottom - wanted.top;
  if (w > work.right - work.left) {
    w = work.right - work.left;
  }
  if (h > work.bottom - work.top) {
    h = work.bottom - work.top;
  }
  if (x + w < work.left) {
    x = work.left;
  }
  if (y + h < work.top) {
    y = work.top;
  }

  SetWindowPos(hwnd, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
  if (maximized) {
    ShowWindow(hwnd, SW_MAXIMIZE);
  }
  return true;
}

}  // namespace

bool FlutterWindow::ApplyWindowPlacement(const flutter::EncodableMap& args) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  auto number = [&args](const char* key, int64_t fallback) -> int64_t {
    auto it = args.find(flutter::EncodableValue(key));
    if (it == args.end()) {
      return fallback;
    }
    // Flutter's standard codec encodes a Dart int as **int32** when it fits in
    // 32 bits (`StandardMessageCodec.writeValue`), so the window geometry
    // usually arrives as `int32_t`, not `int64_t`. Reading only `int64_t` made
    // every field fall back to 0, `width < 320` then refused the restore, and
    // the saved position never came back. Accept both widths.
    if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
      return *v32;
    }
    if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
      return *v64;
    }
    return fallback;
  };
  const int64_t width = number("width", 0);
  const int64_t height = number("height", 0);
  // A degenerate size from a corrupt record is not worth restoring: it produces
  // a window the user cannot resize its way out of easily. 320x240 is below any
  // layout this app has to be usable at.
  if (width < 320 || height < 240) {
    return false;
  }
  const RECT wanted{static_cast<LONG>(number("x", 0)),
                    static_cast<LONG>(number("y", 0)),
                    static_cast<LONG>(number("x", 0) + width),
                    static_cast<LONG>(number("y", 0) + height)};

  bool maximized = false;
  auto it = args.find(flutter::EncodableValue("maximized"));
  if (it != args.end()) {
    const auto* value = std::get_if<bool>(&it->second);
    maximized = value != nullptr && *value;
  }
  return ApplyFramePlacement(hwnd, wanted, maximized);
}

void FlutterWindow::ShowTrayMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  const bool visible = IsWindowVisible(GetHandle());
  AppendMenuW(
      menu, MF_STRING, kTrayMenuShowHide,
      (visible ? Tr(L"Hide window", L"Скрыть окно")
               : Tr(L"Show window", L"Показать окно"))
          .c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayMenuExit,
              Tr(L"Exit", L"Выход").c_str());

  POINT pt;
  GetCursorPos(&pt);
  // Without a foreground window the popup menu will not dismiss on an outside
  // click; a momentary foreground grab is the standard fix.
  SetForegroundWindow(GetHandle());

  const UINT cmd = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y, 0,
      GetHandle(), nullptr);
  DestroyMenu(menu);

  switch (cmd) {
    case kTrayMenuShowHide:
      if (IsWindowVisible(GetHandle())) {
        HideToTray();
      } else {
        RestoreFromTray();
      }
      break;
    case kTrayMenuExit:
      force_quit_ = true;
      PostMessage(GetHandle(), WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

LRESULT FlutterWindow::HandleTrayCallback(LPARAM lparam) {
  const UINT event = LOWORD(lparam);
  switch (event) {
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK:
      // A single click restores, so a window hidden to the tray is one click
      // from being back — matching the menu's "Show window".
      RestoreFromTray();
      return 0;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      ShowTrayMenu();
      return 0;
    default:
      return 0;
  }
}

namespace {

// Keeps the mini-player at the aspect ratio it entered with. WM_SIZING is the
// only place the proposed frame is visible before Windows commits it, so the
// dragged edge(s) (`edge`) decide which dimension follows the other: a
// top/bottom drag re-centres horizontally, a left/right drag re-anchors
// vertically, and a corner keeps the opposite corner fixed.
//
// Edges that are currently snapped to the work area are hard constraints: a
// snapped side stays glued while the opposite side is dragged, including the
// corner cases. When both sides of an axis are glued (the window spans the
// work area) that axis is fixed and the other follows the aspect ratio.
void EnforceMiniAspect(HWND hwnd, RECT *rect, WPARAM edge, double aspect,
                       bool snap_left, bool snap_right, bool snap_top,
                       bool snap_bottom) {
  if (rect == nullptr || aspect <= 0.0) {
    return;
  }
  RECT frame{};
  RECT client{};
  if (!GetWindowRect(hwnd, &frame) || !GetClientRect(hwnd, &client)) {
    return;
  }
  // The non-client delta is constant while dragging; deriving it from the live
  // window avoids hardcoding WS_THICKFRAME's invisible border at each DPI.
  int frame_w = (frame.right - frame.left) - client.right;
  int frame_h = (frame.bottom - frame.top) - client.bottom;
  if (frame_w < 0) frame_w = 0;
  if (frame_h < 0) frame_h = 0;

  int width = (rect->right - rect->left) - frame_w;
  int height = (rect->bottom - rect->top) - frame_h;
  if (width < 1) width = 1;
  if (height < 1) height = 1;

  RECT work{};
  bool have_work = false;
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(MONITORINFO);
  if (GetMonitorInfoW(MonitorFromRect(rect, MONITOR_DEFAULTTONEAREST),
                      &monitor_info)) {
    work = monitor_info.rcWork;
    have_work = true;
  }
  const bool h_fixed = have_work && snap_left && snap_right;
  const bool v_fixed = have_work && snap_top && snap_bottom;
  if (h_fixed && v_fixed) {
    rect->left = work.left;
    rect->right = work.right;
    rect->top = work.top;
    rect->bottom = work.bottom;
    return;
  }

  const bool vertical_drag = edge == WMSZ_TOP || edge == WMSZ_BOTTOM;
  if (h_fixed) {
    width = (work.right - work.left) - frame_w;
    height = static_cast<int>(std::lround(width / aspect));
  } else if (v_fixed) {
    height = (work.bottom - work.top) - frame_h;
    width = static_cast<int>(std::lround(height * aspect));
  } else if (vertical_drag) {
    width = static_cast<int>(std::lround(height * aspect));
  } else {
    height = static_cast<int>(std::lround(width / aspect));
  }
  // Floor keeps the compact bar usable and the picture visible. A snapped axis
  // is already guaranteed by the work area and must not be overridden.
  const int min_width = NativeScale(320);
  const int min_height = NativeScale(180);
  if (!h_fixed && width < min_width) {
    width = min_width;
    if (!v_fixed) height = static_cast<int>(std::lround(width / aspect));
  }
  if (!v_fixed && height < min_height) {
    height = min_height;
    if (!h_fixed) width = static_cast<int>(std::lround(height * aspect));
  }

  const int win_w = width + frame_w;
  const int win_h = height + frame_h;

  // Horizontal placement: glued side wins, then the dragged edge, and the
  // opposite edge follows.
  if (have_work && snap_left && snap_right) {
    rect->left = work.left;
    rect->right = work.right;
  } else if (have_work && snap_left) {
    rect->left = work.left;
    rect->right = rect->left + win_w;
  } else if (have_work && snap_right) {
    rect->right = work.right;
    rect->left = rect->right - win_w;
  } else {
    switch (edge) {
      case WMSZ_LEFT:
      case WMSZ_TOPLEFT:
      case WMSZ_BOTTOMLEFT:
        rect->left = rect->right - win_w;
        break;
      case WMSZ_RIGHT:
      case WMSZ_TOPRIGHT:
      case WMSZ_BOTTOMRIGHT:
        rect->right = rect->left + win_w;
        break;
      default:
        // Top/bottom drags keep the horizontal centre.
        {
          const int cx = (rect->left + rect->right) / 2;
          rect->left = cx - win_w / 2;
          rect->right = rect->left + win_w;
        }
        break;
    }
  }

  // Vertical placement, the same rule: a glued edge wins, then the dragged one.
  if (have_work && snap_top && snap_bottom) {
    rect->top = work.top;
    rect->bottom = work.bottom;
  } else if (have_work && snap_top) {
    rect->top = work.top;
    rect->bottom = rect->top + win_h;
  } else if (have_work && snap_bottom) {
    rect->bottom = work.bottom;
    rect->top = rect->bottom - win_h;
  } else if (edge == WMSZ_TOP || edge == WMSZ_TOPLEFT ||
             edge == WMSZ_TOPRIGHT) {
    rect->top = rect->bottom - win_h;
  } else {
    rect->bottom = rect->top + win_h;
  }
}

// Snaps the mini-player frame to the monitor work area and reports which edges
// are glued. Called on WM_EXITSIZEMOVE, so dragging away from an edge unsnaps
// it on the next gesture; resizing then keeps whatever is currently glued (see
// EnforceMiniAspect).
void SnapMiniWindowToWorkArea(RECT *rect, bool *snap_left, bool *snap_right,
                              bool *snap_top, bool *snap_bottom) {
  *snap_left = false;
  *snap_right = false;
  *snap_top = false;
  *snap_bottom = false;
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(MONITORINFO);
  if (!GetMonitorInfoW(MonitorFromRect(rect, MONITOR_DEFAULTTONEAREST),
                       &monitor_info)) {
    return;
  }
  const RECT &work = monitor_info.rcWork;
  const int threshold = NativeScale(14);
  *snap_left = std::abs(rect->left - work.left) <= threshold;
  *snap_right = std::abs(rect->right - work.right) <= threshold;
  *snap_top = std::abs(rect->top - work.top) <= threshold;
  *snap_bottom = std::abs(rect->bottom - work.bottom) <= threshold;
  if (*snap_left) rect->left = work.left;
  if (*snap_right) rect->right = work.right;
  if (*snap_top) rect->top = work.top;
  if (*snap_bottom) rect->bottom = work.bottom;
}

// Snaps the current frame and records the glued edges. Used both when a resize
// gesture ends and at the end of the custom mini-player drag.
void ApplyMiniWorkAreaSnap(HWND hwnd, bool *snap_left, bool *snap_right,
                           bool *snap_top, bool *snap_bottom) {
  RECT frame{};
  if (!GetWindowRect(hwnd, &frame)) {
    return;
  }
  bool left = false;
  bool right = false;
  bool top = false;
  bool bottom = false;
  SnapMiniWindowToWorkArea(&frame, &left, &right, &top, &bottom);
  *snap_left = left;
  *snap_right = right;
  *snap_top = top;
  *snap_bottom = bottom;
  if (left || right || top || bottom) {
    SetWindowPos(hwnd, nullptr, frame.left, frame.top, frame.right - frame.left,
                 frame.bottom - frame.top, SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

}  // namespace

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // System tray icon (docs/player.md "Windows tray icon"). These must run
  // before every other branch: WM_CLOSE on a native-video-surface session would
  // otherwise fall through to the surface teardown below and close outright.
  if (message == kTrayCallbackMessage) {
    return HandleTrayCallback(lparam);
  }
  // Custom mini-player drag: capture lives on the root window, so these are the
  // only mouse messages while it lasts. Moving the window ourselves keeps
  // Windows' own edge snap (which resized the frameless window) out of it.
  if (mini_dragging_) {
    if (message == WM_MOUSEMOVE) {
      POINT point{};
      RECT frame{};
      if (GetCursorPos(&point) && GetWindowRect(hwnd, &frame)) {
        const int width = frame.right - frame.left;
        const int height = frame.bottom - frame.top;
        int left = point.x - mini_drag_offset_.x;
        int top = point.y - mini_drag_offset_.y;
        MONITORINFO monitor_info{};
        monitor_info.cbSize = sizeof(MONITORINFO);
        if (GetMonitorInfoW(MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST),
                            &monitor_info)) {
          const RECT &work = monitor_info.rcWork;
          const RECT &monitor = monitor_info.rcMonitor;
          const int threshold = NativeScale(14);
          // Multi-monitor: an edge shared with another monitor is not a screen
          // boundary. Probe just outside each side of this monitor's *monitor*
          // rect (not the work rect - taskbars/gaps differ per side); if a
          // neighbour is there, the frame must be free to cross instead of
          // snapping or clamping to that edge.
          const int probe_x = std::clamp(static_cast<int>(left) + width / 2,
                                         static_cast<int>(monitor.left) + 1,
                                         static_cast<int>(monitor.right) - 2);
          const int probe_y = std::clamp(static_cast<int>(top) + height / 2,
                                         static_cast<int>(monitor.top) + 1,
                                         static_cast<int>(monitor.bottom) - 2);
          const auto monitor_at = [](int x, int y) {
            return MonitorFromPoint(POINT{x, y}, MONITOR_DEFAULTTONULL) !=
                   nullptr;
          };
          const bool neighbour_left = monitor_at(monitor.left - 2, probe_y);
          const bool neighbour_right = monitor_at(monitor.right + 2, probe_y);
          const bool neighbour_top = monitor_at(probe_x, monitor.top - 2);
          const bool neighbour_bottom = monitor_at(probe_x, monitor.bottom + 2);

          const int max_left = std::max(static_cast<int>(work.left),
                                        static_cast<int>(work.right) - width);
          const int max_top = std::max(static_cast<int>(work.top),
                                       static_cast<int>(work.bottom) - height);
          // When crossing onto a neighbour we still keep the frame on the
          // virtual desktop, so it can never be lost in the void between
          // displays of different sizes.
          const int virtual_left = GetSystemMetrics(SM_XVIRTUALSCREEN);
          const int virtual_top = GetSystemMetrics(SM_YVIRTUALSCREEN);
          const int virtual_right =
              virtual_left + GetSystemMetrics(SM_CXVIRTUALSCREEN);
          const int virtual_bottom =
              virtual_top + GetSystemMetrics(SM_CYVIRTUALSCREEN);

          // Snap when *approaching* an edge from inside. Crossing a shared
          // (neighbour) edge is allowed once the frame is pushed past it.
          // The grab offset is re-anchored only when a real edge clamps the
          // frame: re-anchoring on every snap made the window impossible to
          // pull away (each mouse move re-created the same 1-2 px gap), while
          // never re-anchoring after a clamp makes the cursor travel the whole
          // overshoot before the window follows.
          bool anchored_x = false;
          bool anchored_y = false;
          if (left < static_cast<int>(work.left)) {
            if (!neighbour_left) {
              left = work.left;
              anchored_x = true;
            }
          } else if (left <= static_cast<int>(work.left) + threshold) {
            left = work.left;
          }
          if (left > max_left) {
            if (!neighbour_right) {
              left = max_left;
              anchored_x = true;
            }
          } else if (left >= max_left - threshold) {
            left = max_left;
          }
          if (top < static_cast<int>(work.top)) {
            if (!neighbour_top) {
              top = work.top;
              anchored_y = true;
            }
          } else if (top <= static_cast<int>(work.top) + threshold) {
            top = work.top;
          }
          if (top > max_top) {
            if (!neighbour_bottom) {
              top = max_top;
              anchored_y = true;
            }
          } else if (top >= max_top - threshold) {
            top = max_top;
          }
          // Even on a shared edge the frame must stay on the virtual desktop.
          left = std::clamp(left, virtual_left,
                            std::max(virtual_left, virtual_right - width));
          top = std::clamp(top, virtual_top,
                           std::max(virtual_top, virtual_bottom - height));
          if (anchored_x) mini_drag_offset_.x = point.x - left;
          if (anchored_y) mini_drag_offset_.y = point.y - top;
        }
        SetWindowPos(hwnd, nullptr, left, top, 0, 0,
                     SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
      }
      return 0;
    }
    if (message == WM_LBUTTONUP) {
      mini_dragging_ = false;
      ReleaseCapture();
      if (native_window_mini_) {
        ApplyMiniWorkAreaSnap(hwnd, &mini_snap_left_, &mini_snap_right_,
                              &mini_snap_top_, &mini_snap_bottom_);
        NotifyMiniPlacement();
      }
      return 0;
    }
    if (message == WM_CAPTURECHANGED || message == WM_CANCELMODE ||
        (message == WM_KEYDOWN && wparam == VK_ESCAPE)) {
      mini_dragging_ = false;
      if (GetCapture() == hwnd) {
        ReleaseCapture();
      }
      return 0;
    }
  }
  // Mirror every *actual* top-level visibility transition to Dart, whichever
  // path caused it. HideToTray/RestoreFromTray send their own `trayHidden`/
  // `trayShown`, but they are the tray's call sites only: a window restored by
  // any other route — an OS-driven show, a surviving taskbar button — left the
  // tray-hide's silence in force, so playback stayed paused and the auto-switch
  // countdown stayed frozen at "hidden" with no event to release it. `wparam`
  // is TRUE when the window is becoming visible. `IsIconic` keeps ordinary
  // minimize/restore out of this: a minimize is not a hide. Deliberately not
  // consumed — the base handler still runs.
  if (message == WM_SHOWWINDOW && wparam && has_tray_hidden_placement_ &&
      !IsIconic(hwnd)) {
    // Any show route gets the same monitor fix as RestoreFromTray. Clear the
    // flag first so the SW_MAXIMIZE inside ApplyFramePlacement cannot recurse
    // back into this branch.
    const RECT frame = tray_hidden_frame_;
    const bool maximized = tray_hidden_maximized_;
    has_tray_hidden_placement_ = false;
    ApplyFramePlacement(hwnd, frame, maximized);
  }
  if (message == WM_SHOWWINDOW && tray_channel_ && !IsIconic(hwnd)) {
    tray_channel_->InvokeMethod(
        wparam ? "trayShown" : "trayHidden",
        std::make_unique<flutter::EncodableValue>(true));
  }
  if (message == WM_CLOSE) {
    if (close_to_tray_ && !force_quit_) {
      // Hide to the tray instead of quitting. The Dart side's lifecycle handler
      // sees the window go hidden and stops the preview, so no stream keeps
      // running behind a window the user cannot see.
      HideToTray();
      return 0;
    }
    // A real close: hand it to the base handler, whose DefWindowProc path
    // destroys the window and (quit_on_close_) posts the quit message.
    return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  }

  if (message == WM_KEYDOWN && wparam == VK_F12) {
    // Boss key: F12 instantly hides the window to the tray. This branch exists
    // for the native HDR surface, which forwards its keys here instead of to
    // the Flutter view; the windowed and embedded cases are handled Dart-side
    // (`HardwareKeyboard`), and both end in the same HideToTray.
    HideToTray();
    return 0;
  }

  // The release half of the bolt's "hold = pace menu" gesture. Handled here,
  // before the Flutter handoff, for the same reason every other player key is:
  // while the *video surface* holds focus a raw keyup must not reach the
  // engine's keyboard intake.
  if (message == WM_KEYUP && g_native_zap_hold.key_armed &&
      (wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT)) {
    const bool repeated = g_native_zap_hold.key_repeated;
    g_native_zap_hold.key_armed = false;
    g_native_zap_hold.key_repeated = false;
    if (native_video_surface_ != nullptr) {
      if (repeated && !g_native_control_state.dwell_menu_options.empty()) {
        // Held long enough to mean the pace: the same menu a mouse hold opens.
        ApplyOverlayOwnedCommand(native_controls_overlay_, hwnd, "menu:pace");
        InvalidateNativeControls();
      } else {
        ShowNativeControls(true);
        NotifyNativeControlCommand("zap:auto");
      }
      return 0;
    }
  }

  // The release half of the OK-on-the-picture gesture: a short press reveals
  // the chrome (what the first OK always did), a hold asks Dart for the guide.
  if (message == WM_KEYUP && g_guide_ok_armed &&
      (wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT)) {
    const bool held = g_guide_ok_long;
    g_guide_ok_armed = false;
    g_guide_ok_long = false;
    if (native_video_surface_ != nullptr) {
      if (held) {
        NotifyNativeControlCommand("epg");
      } else {
        ShowNativeControls(true);
      }
      return 0;
    }
  }

  if (message == WM_KEYDOWN && native_video_surface_ != nullptr) {
    // Ctrl+R / Ctrl+Z: the same two mode toggles the shared Flutter overlay
    // binds in PlayerScreen. The native surface holds Windows focus, so the
    // keys never reach Flutter's CallbackShortcuts and must be translated to
    // the shared zap vocabulary here.
    if ((GetKeyState(VK_CONTROL) & 0x8000) != 0 &&
        (wparam == 'R' || wparam == 'Z')) {
      if (!IsKeyRepeat(lparam)) {
        NotifyNativeControlCommand(wparam == 'R' ? "zap:random" : "zap:auto");
      }
      return 0;
    }
    // In-player live zapping claims its keys before every other branch on
    // this surface — including the Escape/Back one below, because a
    // half-typed channel number is the first rung of this screen's Back
    // ladder (docs/tv-navigation.md "In-player navigation"). One physical
    // press must not be read once here and again by the overlay's focus ring,
    // which is the same Activity-boundary placement Android gives
    // `ZapKeyPolicy`.
    const iptvs::ZapKeyDecision zap = iptvs::DecideZapKey(
        static_cast<int>(wparam), ZapActive(), native_controls_visible_,
        ZapDigitsPending(), IsKeyRepeat(lparam), QuickListShown());
    if (zap.consumed()) {
      const std::string command = zap.command();
      if (!command.empty()) {
        if (zap.action == iptvs::ZapKeyAction::kDigit) {
          g_native_zap_digits_optimistic = true;
        }
        NotifyNativeControlCommand(command);
      }
      // Deliberately no ShowNativeControls(true): revealing the chrome on the
      // first Up would hand the second Up to the control row instead of the
      // next channel, which is the opposite of what the key was pressed for.
      // The banner is what acknowledges the press.
      return 0;
    }

    // **A long OK on the picture opens the TV guide**; a short one keeps its
    // meaning (reveal the bar). Claimed here, before the activation branch,
    // because acting on the press would reveal the chrome and hand the repeats
    // to the control ring — the gesture would be gone before it could happen.
    //
    // **Not in the mini-player.** There the picture is the window's drag handle,
    // so a hold belongs to the window; handing the session to the guide closed
    // the player and left the drag broken. The mini bar has no guide button
    // either, so the gesture is simply unavailable until the player is restored.
    const bool is_guide_key =
        wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT;
    if (is_guide_key && !native_controls_visible_ && !g_native_window_mini) {
      if (IsKeyRepeat(lparam)) {
        g_guide_ok_long = true;
      } else {
        g_guide_ok_armed = true;
        g_guide_ok_long = false;
      }
      return 0;
    }

    if (wparam == VK_ESCAPE) {
      // One press, one layer (`player_back_policy.h`) — the same ladder
      // Android's `handleSystemBack` walks. This used to call
      // `ShowNativeControls(true)` and send "back" unconditionally, so Escape
      // tore the player down from underneath an open menu, an open info panel
      // or a control row the user had only just revealed.
      //
      // The two rungs above this one — a half-typed channel number and the
      // quick list's own mode stack — were already claimed by `DecideZapKey`
      // at the top of this branch, which is why neither appears here.
      //
      // A held key peels one rung, not the whole ladder — the same rule
      // `HdrPlayerActivity.dispatchKeyEvent` applies to Android's Back, and
      // the same one `DecideZapKey` applies by swallowing its own Escape
      // repeats. Consumed rather than passed on, or the repeat would fall
      // through to Flutter and be read a second time.
      if (IsKeyRepeat(lparam)) {
        return 0;
      }
      // A live reconnect pins the chrome, and while the stream is not playing
      // the paused-media rule re-shows it after every hide. Treating that
      // pinned chrome as "visible" made Escape hide it forever and never reach
      // the exit rung - the reported "no way to close while Reconnecting".
      // Menus/info still peel first; with neither open, Back exits.
      const bool controls_block_exit =
          native_controls_visible_ && !g_native_control_state.reconnecting;
      switch (iptvs::NextPlayerBackAction(
          g_native_control_state.open_menu != NativeMenuKind::kNone,
          g_native_control_state.info_open, controls_block_exit)) {
      case iptvs::PlayerBackAction::kCloseMenu:
        g_native_control_state.open_menu = NativeMenuKind::kNone;
        // The same repaint/region/hide-timer path a click on the menu's own
        // button takes (`ApplyOverlayOwnedCommand`), so a menu closed by key
        // and one closed by mouse leave identical state behind.
        PostMessage(hwnd, kNativeControlsLayoutMessage, 0, 0);
        break;
      case iptvs::PlayerBackAction::kCloseInfo:
        g_native_control_state.info_open = false;
        PostMessage(hwnd, kNativeControlsLayoutMessage, 0, 0);
        break;
      case iptvs::PlayerBackAction::kHideControls:
        KillTimer(hwnd, kNativeControlsHideTimer);
        ShowNativeControls(false);
        break;
      case iptvs::PlayerBackAction::kExit:
        NotifyNativeControlCommand("back");
        break;
      }
      return 0;
    }

    // The pace menu with no pointer: Up/Down step the value itself, and Dart    // applies + persists it through the same `zap:dwell:` command a click on a
    // row sends — the accent moves with the checkmark, so the panel stays the
    // readout of what is in force. OK/Space closes it; Escape is handled above
    // by the ordinary menu rung.
    if (g_native_control_state.open_menu == NativeMenuKind::kZapPace) {
      const int step = wparam == VK_UP ? -1 : (wparam == VK_DOWN ? 1 : 0);
      if (step != 0) {
        const int next = NeighbourDwellSeconds(
            g_native_control_state.zap_dwell_seconds, step);
        if (next != g_native_control_state.zap_dwell_seconds) {
          ShowNativeControls(true);
          KillTimer(hwnd, kNativeControlsHideTimer);
          NotifyNativeControlCommand("zap:dwell:" + std::to_string(next));
        }
        return 0;
      }
      if (wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT) {
        if (!IsKeyRepeat(lparam)) {
          ApplyOverlayOwnedCommand(native_controls_overlay_, hwnd, "menu:pace");
          InvalidateNativeControls();
        }
        return 0;
      }
    }

    // A visible error panel owns OK/Enter: retry, the same command its button
    // posts — a remote with no pointer must be able to recover. (Back above
    // already exits; the loading pill owns no key.)
    if (!g_native_control_state.error.empty() &&
        (wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT)) {
      if (!IsKeyRepeat(lparam)) {
        NotifyNativeControlCommand("retry");
      }
      return 0;
    }

    const bool is_activate =
        wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_SELECT;
    const bool is_nav = wparam == VK_LEFT || wparam == VK_RIGHT ||
                        wparam == VK_UP || wparam == VK_DOWN;
    if (is_activate || is_nav) {
      g_native_keyboard_focus_visible = true;
      const bool was_controls_visible = native_controls_visible_;
      ShowNativeControls(true);
      ScheduleNativeControlsHide();

      // First OK/Enter press only reveals HUD; activation happens on the next
      // press after the user has moved focus.
      if (is_activate && !was_controls_visible) {
        InvalidateNativeControls();
        return 0;
      }

      RECT rect;
      GetClientRect(hwnd, &rect);
      const BottomLayout l = ComputeBottomLayout(rect);
      const auto focusables = FocusableItems(l);
      if (!focusables.empty()) {
        g_native_focus_index = std::clamp(g_native_focus_index, 0,
                                          static_cast<int>(focusables.size()) -
                                              1);
        const auto focus_index_of = [&](NativeFocusItem item) {
          auto it = std::find(focusables.begin(), focusables.end(), item);
          if (it == focusables.end()) return -1;
          return static_cast<int>(it - focusables.begin());
        };

        if (is_nav) {
          const int row = FocusRowOf(focusables[g_native_focus_index]);
          if (wparam == VK_UP) {
            // Up never skips a row: transport -> scrubber -> Back.
            int target = g_native_focus_index;
            if (row == 2) {
              target = focus_index_of(l.has_scrubber
                                          ? NativeFocusItem::kScrubber
                                          : NativeFocusItem::kBack);
            } else if (row == 1) {
              target = focus_index_of(NativeFocusItem::kBack);
            }
            if (target >= 0) g_native_focus_index = target;
          } else if (wparam == VK_DOWN) {
            int target = g_native_focus_index;
            if (row == 0) {
              target = focus_index_of(l.has_scrubber
                                          ? NativeFocusItem::kScrubber
                                          : NativeFocusItem::kPlay);
            } else if (row == 1) {
              target = focus_index_of(NativeFocusItem::kPlay);
            }
            if (target >= 0) g_native_focus_index = target;
          } else if (row == 1) {
            // The scrubber row: Left/Right is the seek gesture itself, not a
            // focus move. The step is resolved Dart-side from the same
            // device-wide setting that labels the -N/+N buttons, so this routes
            // through the ordinary command path and never moves the ring.
            NotifyNativeControlCommand(wparam == VK_LEFT ? "seekBack"
                                                         : "seekForward");
            InvalidateNativeControls();
            return 0;
          } else {
            // Back (row 0) and the transport/utility row (row 2). Left/Right
            // walks the row you are on; from Back it steps off into the bottom
            // row — Right lands on the first item and Left on the last — the
            // long-standing form, kept rather than special-cased, since the top
            // row has held more than one before and may again.
            std::vector<int> top_indices;
            std::vector<int> bottom_indices;
            for (int i = 0; i < static_cast<int>(focusables.size()); ++i) {
              const int r = FocusRowOf(focusables[i]);
              if (r == 0) {
                top_indices.push_back(i);
              } else if (r == 2) {
                bottom_indices.push_back(i);
              }
            }
            const bool go_left = (wparam == VK_LEFT);
            if (row == 0) {
              int pos = 0;
              for (int i = 0; i < static_cast<int>(top_indices.size()); ++i) {
                if (top_indices[i] == g_native_focus_index) {
                  pos = i;
                  break;
                }
              }
              const int next = pos + (go_left ? -1 : 1);
              if (next < 0) {
                if (!bottom_indices.empty()) {
                  g_native_focus_index = bottom_indices.back();
                }
              } else if (next >= static_cast<int>(top_indices.size())) {
                if (!bottom_indices.empty()) {
                  g_native_focus_index = bottom_indices.front();
                }
              } else {
                g_native_focus_index = top_indices[next];
              }
            } else if (!bottom_indices.empty()) {
              int current_bottom_pos = 0;
              for (int i = 0; i < static_cast<int>(bottom_indices.size()); ++i) {
                if (bottom_indices[i] == g_native_focus_index) {
                  current_bottom_pos = i;
                  break;
                }
              }
              const int dir = go_left ? -1 : 1;
              const int count = static_cast<int>(bottom_indices.size());
              current_bottom_pos = (current_bottom_pos + dir + count) % count;
              g_native_focus_index = bottom_indices[current_bottom_pos];
            }
          }
          InvalidateNativeControls();
          return 0;
        }

        if (!native_controls_visible_) {
          InvalidateNativeControls();
          return 0;
        }

        const std::string command =
            CommandForFocusedItem(focusables[g_native_focus_index]);
        // The bolt's press is resolved on **release**: a tap toggles the mode,
        // a held key opens the pace menu. Sending on keydown would fire the
        // toggle once per key repeat (the bug Android's `IconControlButton`
        // had), and there would be no way to ask for a pace from a remote.
        if (command == "zap:auto") {
          if (IsKeyRepeat(lparam)) {
            if (g_native_zap_hold.key_armed) {
              g_native_zap_hold.key_repeated = true;
              return 0;
            }
          } else {
            g_native_zap_hold.key_armed = true;
            g_native_zap_hold.key_repeated = false;
            // A bar that hides while the button is held would take the button
            // out from under the gesture.
            KillTimer(hwnd, kNativeControlsHideTimer);
            InvalidateNativeControls();
            return 0;
          }
        }
        // "Go to live" removes itself once the reload reaches the live edge, and
        // the ring is rebuilt from scratch on the next paint — so the index left
        // behind silently points at whatever control slid into that slot (or is
        // clamped to the end). Park focus on play/pause instead, the same
        // landing spot Compose uses for the same disappearing control. Done
        // before the command is sent, so the rebuild can only find it here.
        if (command == "goLive") {
          const auto play = std::find(focusables.begin(), focusables.end(),
                                      NativeFocusItem::kPlay);
          if (play != focusables.end()) {
            g_native_focus_index =
                static_cast<int>(std::distance(focusables.begin(), play));
          }
        }
        // The mini-player's close button runs the ordinary close path, so
        // close-to-tray still decides whether this hides or quits. Native, not a
        // Dart command: the policy lives in this window.
        if (command == "closeWindow") {
          PostMessage(hwnd, WM_CLOSE, 0, 0);
          return 0;
        }
        ApplyOverlayOwnedCommand(native_controls_overlay_, hwnd, command);
        if (command.rfind("menu:", 0) == 0 || command == "info") {
          InvalidateNativeControls();
          return 0;
        }
        const bool pauses_playback =
            command == "playPause" && g_native_control_state.playing;
        const bool fullscreen_toggle = command == "fullscreen";
        if (fullscreen_toggle) {
          native_controls_pinned_ = true;
        }
        NotifyNativeControlCommand(command);
        if (pauses_playback || fullscreen_toggle) {
          KillTimer(hwnd, kNativeControlsHideTimer);
        }
        InvalidateNativeControls();
        return 0;
      }
    }
    // The native HUD owns ESC/Enter/Space/arrows; route the player keys the
    // same way the HUD buttons do — a command string over the native-control
    // channel — never as raw WM_KEYDOWN to the Flutter view. While the *video
    // surface* — not the view — holds Windows focus, feeding the engine's
    // keyboard intake synthetic keystrokes trips its fail-fast (0xC0000409)
    // and, even before that, left F/PgUp/PgDn/M silently dead on the native
    // HDR surface. The command channel is the path the HUD itself uses and
    // reaches Dart's `_handleNativeControlCommand` without the engine intake.
    //
    // Everything not named below falls through to `return 0` below, i.e. a key
    // the native surface swallows. Typed channel numbers used to die exactly
    // there, which is why digits work on the embedded surface and were silently
    // dead on this one — so they are a command like the rest, not an omission.
    static const char *const kDigitCommands[10] = {
        "digit:0", "digit:1", "digit:2", "digit:3", "digit:4",
        "digit:5", "digit:6", "digit:7", "digit:8", "digit:9"};
    const char *command = nullptr;
    if (wparam >= '0' && wparam <= '9') {
      command = kDigitCommands[static_cast<int>(wparam - '0')];
    } else if (wparam >= VK_NUMPAD0 && wparam <= VK_NUMPAD9) {
      command = kDigitCommands[static_cast<int>(wparam - VK_NUMPAD0)];
    }
    switch (wparam) {
    case 'F':       // fullscreen toggle
    case 'f':
      command = "fullscreen";
      break;
    case 'M':       // mini-player on the native surface, mute elsewhere
    case 'm':
      command = "miniPlayer";
      break;
    // `P` is the same toggle on every surface: on the embedded (Flutter)
    // surface Dart binds it, here it is the native HUD's key.
    case 'P':
    case 'p':
      command = "miniPlayer";
      break;
    // Both page keys are normally claimed far above, by `DecideZapKey`, which
    // returns before this switch is ever reached. These two cases are the
    // legacy routing and they are **inert**: `zapDown`/`zapUp` are not the
    // shared vocabulary (`parseZapCommand` reads `zap:up`/`zap:down`), so
    // Dart acts on neither, which is why the strings can disagree with the key
    // ring below without anything breaking. The direction is recorded anyway
    // so nobody re-arms this path the wrong way round: **Page Down advances**
    // and Page Up steps back, so the next channel is the `zapUp` *string* here.
    case VK_NEXT:   // PgDn: next live channel
      command = "zapDown";
      break;
    case VK_PRIOR:  // PgUp: previous live channel
      command = "zapUp";
      break;
    case 'S':       // go live
    case 's':
      command = "goLive";
      break;
    default:
      break;
    }
    if (command != nullptr) {
      ShowNativeControls(true);
      NotifyNativeControlCommand(command);
      return 0;
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
  case WM_FONTCHANGE:
    flutter_controller_->engine()->ReloadSystemFonts();
    break;
  case WM_SIZING:
    if (native_window_mini_) {
      EnforceMiniAspect(hwnd, reinterpret_cast<RECT *>(lparam), wparam,
                        mini_aspect_, mini_snap_left_, mini_snap_right_,
                        mini_snap_top_, mini_snap_bottom_);
      return TRUE;
    }
    break;
  case WM_DPICHANGED:
    // Monitors with different scaling: the base handler would apply Windows'
    // suggested rect verbatim, which changes the PiP window's aspect. Keep the
    // aspect captured on entry, re-centre vertically on the suggestion, and
    // keep the frame inside that monitor's work area.
    if (native_window_mini_) {
      RECT suggested = *reinterpret_cast<RECT *>(lparam);
      const int width = suggested.right - suggested.left;
      const int height =
          static_cast<int>(std::lround(width / mini_aspect_));
      const int center_y = (suggested.top + suggested.bottom) / 2;
      suggested.top = center_y - height / 2;
      suggested.bottom = suggested.top + height;
      MONITORINFO monitor_info{};
      monitor_info.cbSize = sizeof(MONITORINFO);
      if (GetMonitorInfoW(MonitorFromRect(&suggested, MONITOR_DEFAULTTONEAREST),
                          &monitor_info)) {
        const RECT &work = monitor_info.rcWork;
        const int win_width = suggested.right - suggested.left;
        const int win_height = suggested.bottom - suggested.top;
        if (win_width <= work.right - work.left) {
          suggested.left = std::clamp<LONG>(suggested.left, work.left,
                                            work.right - win_width);
        } else {
          suggested.left = work.left;
        }
        if (win_height <= work.bottom - work.top) {
          suggested.top = std::clamp<LONG>(suggested.top, work.top,
                                           work.bottom - win_height);
        } else {
          suggested.top = work.top;
        }
        suggested.right = suggested.left + win_width;
        suggested.bottom = suggested.top + win_height;
      }
      SetWindowPos(hwnd, nullptr, suggested.left, suggested.top,
                   suggested.right - suggested.left,
                   suggested.bottom - suggested.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
      ApplyMiniWorkAreaSnap(hwnd, &mini_snap_left_, &mini_snap_right_,
                            &mini_snap_top_, &mini_snap_bottom_);
      return 0;
    }
    break;
  case WM_EXITSIZEMOVE:
    // Snapping is applied when the gesture ends, not on every WM_MOVING: moving
    // the drag rectangle under Windows' modal move loop mid-gesture turned the
    // rest of the drag into a resize on some setups. The glued edges are still
    // recorded here, so WM_SIZING can keep them pinned afterwards.
    if (native_window_mini_) {
      ApplyMiniWorkAreaSnap(hwnd, &mini_snap_left_, &mini_snap_right_,
                            &mini_snap_top_, &mini_snap_bottom_);
      NotifyMiniPlacement();
    } else if (tray_channel_) {
      // A window move/resize just ended: hand the frame to Dart so the
      // remembered placement follows the user even if the app later exits
      // through a path that never reaches the lifecycle observer.
      tray_channel_->InvokeMethod(
          "windowPlacementChanged",
          std::make_unique<flutter::EncodableValue>(
              CurrentWindowPlacement()));
    }
    break;
  case WM_MOVE:
    ResizeNativeControls();
    break;
  case WM_SIZE: {
    const LRESULT result =
        Win32Window::MessageHandler(hwnd, message, wparam, lparam);
    ResizeNativeVideoSurface();
    ResizeNativeControls();
    BringNativeControlsToFront();
    return result;
  }
  case WM_TIMER:
    if (wparam == kNativeVideoResyncTimer) {
      // force_event: these passes follow a discrete transition, so they also
      // retry a swapchain resize that mpv abandoned mid-frame. Cheap here (a
      // few per fullscreen toggle) and never reached while dragging a window.
      ResyncNativeVideoRenderer(true);
      if (--native_video_resync_passes_ <= 0) {
        KillTimer(hwnd, kNativeVideoResyncTimer);
      }
      return 0;
    }
    if (wparam == kNativeZapBannerTimer) {
      KillTimer(hwnd, kNativeZapBannerTimer);
      HideZapBanner();
      return 0;
    }
    if (wparam == kNativeZapHoldTimer) {
      KillTimer(hwnd, kNativeZapHoldTimer);
      // The bolt has been held long enough to mean the pace, not the toggle.
      // The menu opens now, while the button is still down; the release that
      // follows is swallowed (see WM_LBUTTONUP).
      if (g_native_zap_hold.mouse_down && !g_native_zap_hold.mouse_opened &&
          !g_native_control_state.dwell_menu_options.empty()) {
        g_native_zap_hold.mouse_opened = true;
        ApplyOverlayOwnedCommand(native_controls_overlay_, hwnd, "menu:pace");
        InvalidateNativeControls();
      }
      return 0;
    }
    if (wparam == kNativeControlsHideTimer) {
      KillTimer(hwnd, kNativeControlsHideTimer);
      if (native_controls_pinned_) {
        ShowNativeControls(true);
        return 0;
      }
      if (!g_native_control_state.playing) {
        ShowNativeControls(true);
        return 0;
      }
      if (ControlsPinnedByOverlay()) {
        ShowNativeControls(true);
        return 0;
      }
      if (IsCursorOverNativeControls()) {
        ScheduleNativeControlsHide();
        return 0;
      }
      ShowNativeControls(false);
      return 0;
    }
    break;
  case kMiniDragStartMessage:
    StartMiniPlayerDrag();
    return 0;
  case kApplyAlwaysOnTopMessage:
    SetAlwaysOnTop(wparam != 0);
    return 0;
  case kNativeVideoSurfaceInputMessage:
    if (GetTickCount64() < native_ignore_input_until_) {
      return 0;
    }
    ShowNativeControls(true);
    ScheduleNativeControlsHide();
    return 0;
  case kNativeControlCommandMessage: {
    std::unique_ptr<std::string> command(
        reinterpret_cast<std::string *>(wparam));
    // Same close-to-tray-policy close as the keyboard ring's Close button.
    if (*command == "closeWindow") {
      PostMessage(hwnd, WM_CLOSE, 0, 0);
      return 0;
    }
    const bool pauses_playback =
        *command == "playPause" && g_native_control_state.playing;
    const bool fullscreen_toggle = *command == "fullscreen";
    if (fullscreen_toggle) {
      native_controls_pinned_ = true;
    }
    ShowNativeControls(true);
    NotifyNativeControlCommand(*command);
    if (pauses_playback) {
      KillTimer(hwnd, kNativeControlsHideTimer);
    } else if (fullscreen_toggle) {
      KillTimer(hwnd, kNativeControlsHideTimer);
    } else {
      ScheduleNativeControlsHide();
    }
    return 0;
  }
  case kNativeControlsLayoutMessage:
    ShowNativeControls(true);
    if (!ControlsPinnedByOverlay()) {
      ScheduleNativeControlsHide();
    } else {
      KillTimer(hwnd, kNativeControlsHideTimer);
    }
    ResizeNativeControls();
    ApplyNativeControlsVisibility();
    InvalidateNativeControls();
    return 0;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

HWND FlutterWindow::CreateNativeVideoSurface() {
  if (native_video_surface_) {
    ResizeNativeVideoSurface();
    ShowWindow(native_video_surface_, SW_SHOW);
    SetWindowPos(native_video_surface_, HWND_TOP, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    SetFocus(native_video_surface_);
    CreateNativeControls();
    return native_video_surface_;
  }

  EnsureNativeVideoSurfaceClass();
  RECT frame = GetClientArea();
  native_video_surface_ = CreateWindowEx(
      0, kNativeVideoSurfaceClassName, L"",
      WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS, frame.left, frame.top,
      frame.right - frame.left, frame.bottom - frame.top, GetHandle(), nullptr,
      GetModuleHandle(nullptr), nullptr);
  ResizeNativeVideoSurface();
  if (native_video_surface_) {
    SetWindowPos(native_video_surface_, HWND_TOP, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    SetFocus(native_video_surface_);
#ifndef NDEBUG
    ++g_debug_surface_count;
#endif
  }
  CreateNativeControls();
  return native_video_surface_;
}

void FlutterWindow::DestroyNativeVideoSurface() {
  KillTimer(GetHandle(), kNativeVideoResyncTimer);
  native_video_resync_passes_ = 0;
  if (native_video_surface_) {
    DestroyWindow(native_video_surface_);
    native_video_surface_ = nullptr;
#ifndef NDEBUG
    --g_debug_surface_count;
#endif
  }
}

void FlutterWindow::ResizeNativeVideoSurface() {
  if (!native_video_surface_) {
    return;
  }
  RECT frame = GetClientArea();
  const int width = frame.right - frame.left;
  const int full_height = frame.bottom - frame.top;
  const int top = native_controls_overlay_
                      ? 0
                      : std::max(0, native_video_surface_top_inset_);
  const int bottom = native_controls_overlay_
                         ? 0
                         : std::max(0, native_video_surface_bottom_inset_);
  const int height = std::max(1, full_height - top - bottom);
  MoveWindow(native_video_surface_, frame.left, frame.top + top, width, height,
             TRUE);
  SetWindowPos(native_video_surface_, HWND_TOP, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  ResyncNativeVideoRenderer();
  BringNativeControlsToFront();
}

// Size mpv's own VO window to the surface instead of trusting mpv to notice.
//
// In `--wid` embedding mpv tracks the parent through a hook of its own
// (`resize_child_win` in w32_common.c) and reaches its D3D11 `ResizeBuffers`
// *only* when that hook produces a real `WM_SIZE` on its child window — the VO
// re-checks the swapchain on `VO_EVENT_RESIZE` and nothing else, and its own
// `EqualRect` early-out means a size it never learned about is never revisited.
// That hook edge goes missing in practice: captured live on a fullscreen
// transition, the surface was 1920x1080 while mpv's child sat at the
// pre-fullscreen 1264x681, painting the old size into the top-left with black
// filling the rest — permanently, since mpv only re-checks on a size *change*.
// Re-asserting the size here is exactly the stimulus mpv uses on itself, at the
// one moment it may not fire. When the hook did fire this is a no-op: matching
// sizes produce no `WM_SIZE` at all.
//
// |force_event| additionally covers the *sibling* failure, where the window
// sizes already agree but the swapchain is still stale: mpv's `resize()` gives
// up when a frame is in flight ("Attempt at resizing while a frame was in
// progress!") and, exactly as above, never retries. That looks identical on
// screen but is invisible to a size comparison — and to `osd-dimensions`, which
// reports `vo->dwidth/dheight` and is already correct in that case. So when the
// sizes match, step through a 1px-shorter height to manufacture the
// `VO_EVENT_RESIZE` that re-runs `ResizeBuffers`. Used only on the discrete
// post-transition passes, never on live window dragging.
void FlutterWindow::ResyncNativeVideoRenderer(bool force_event) {
  if (!native_video_surface_) {
    return;
  }
  RECT client;
  if (!GetClientRect(native_video_surface_, &client)) {
    return;
  }
  const int width = client.right - client.left;
  const int height = client.bottom - client.top;
  if (width <= 0 || height <= 0) {
    return;
  }
  // Direct children only: the surface hosts nothing but mpv's VO window (the
  // controls overlay is an owned WS_POPUP of the top-level, not a child here).
  for (HWND child = GetWindow(native_video_surface_, GW_CHILD); child;
       child = GetWindow(child, GW_HWNDNEXT)) {
    RECT r;
    if (!GetClientRect(child, &r)) {
      continue;
    }
    const bool matches =
        r.right - r.left == width && r.bottom - r.top == height;
    if (matches && !force_event) {
      continue;
    }
    // SWP_ASYNCWINDOWPOS because the window belongs to mpv's VO thread, not
    // this one — a synchronous SetWindowPos would block the UI thread until
    // mpv serviced it. mpv passes the same flags in resize_child_win, for the
    // same reason.
    constexpr UINT kFlags = SWP_ASYNCWINDOWPOS | SWP_NOACTIVATE | SWP_NOMOVE |
                            SWP_NOZORDER | SWP_NOOWNERZORDER |
                            SWP_NOSENDCHANGING;
    if (matches) {
      // Sizes already agree, so the call below would generate no `WM_SIZE` on
      // its own. Land on a genuinely different size first (see |force_event|).
      SetWindowPos(child, nullptr, 0, 0, width, std::max(1, height - 1),
                   kFlags);
    }
    SetWindowPos(child, nullptr, 0, 0, width, height, kFlags);
  }
}

// Re-check for a short while after a discrete window transition, so an mpv VO
// window created just *after* the transition is caught too.
void FlutterWindow::ScheduleNativeVideoRendererResync() {
  if (!native_video_surface_) {
    return;
  }
  native_video_resync_passes_ = kNativeVideoResyncPasses;
  SetTimer(GetHandle(), kNativeVideoResyncTimer, kNativeVideoResyncIntervalMs,
           nullptr);
}

void FlutterWindow::SetNativeVideoSurfaceInsets(int top, int bottom) {
  native_video_surface_top_inset_ = std::max(0, top);
  native_video_surface_bottom_inset_ = std::max(0, bottom);
  ResizeNativeVideoSurface();
}

void FlutterWindow::CreateNativeControls() {
  EnsureNativeControlsClass();
  HWND parent = GetHandle();
  if (!parent) {
    return;
  }
  g_native_controls_dpi_window = parent;
  if (!native_controls_overlay_) {
    native_controls_overlay_ =
        CreateWindowEx(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                       kNativeControlsClassName, L"", WS_POPUP, 0, 0, 1, 1,
                       parent, nullptr, GetModuleHandle(nullptr), nullptr);
    SetWindowLongPtr(native_controls_overlay_, GWLP_USERDATA,
                     kNativeControlsKindOverlay);
#ifndef NDEBUG
    if (native_controls_overlay_) {
      ++g_debug_overlay_count;
    }
#endif
  }
  ResizeNativeControls();
  native_controls_visible_ = false;
  ShowNativeControls(true);
  ScheduleNativeControlsHide();
}

void FlutterWindow::DestroyNativeControls() {
  KillTimer(GetHandle(), kNativeControlsHideTimer);
  // The drag globals outlive the window they belong to. A seek preview left
  // set would pin the *next* player's scrubber to a ratio the user chose for a
  // stream that has since closed.
  g_native_slider_drag = NativeSliderDrag::kNone;
  g_native_slider_last_sent = -1.0;
  g_native_seek_preview = -1.0;
  g_native_back_armed = false;
  if (native_controls_overlay_) {
    SetWindowRgn(native_controls_overlay_, nullptr, TRUE);
    DestroyWindow(native_controls_overlay_);
    native_controls_overlay_ = nullptr;
#ifndef NDEBUG
    --g_debug_overlay_count;
#endif
  }
  ReleaseOverlayBackBuffer();
  native_controls_region_dirty_ = true;
}

void FlutterWindow::RecreateNativeControls() {
  DestroyNativeControls();
  native_controls_visible_ = false;
  CreateNativeControls();
  ShowNativeControls(true);
  InvalidateNativeControls();
}

void FlutterWindow::ResizeNativeControls() {
  if (!native_controls_overlay_) {
    return;
  }
  RECT frame = GetClientArea();
  const int width = frame.right - frame.left;
  const int height = frame.bottom - frame.top;
  POINT origin{frame.left, frame.top};
  ClientToScreen(GetHandle(), &origin);
  MoveWindow(native_controls_overlay_, origin.x, origin.y, width, height, TRUE);
  native_controls_region_dirty_ = true;
  ApplyNativeControlsVisibility();
  BringNativeControlsToFront();
}

// Whether the overlay *window* should be on screen. Wider than
// native_controls_visible_, which is the chrome: with the chrome hidden the
// window is still up while the zap banner has something to say, while the quick
// list is open, while the persistent HUD is showing, or while the stream is
// still loading (the spinner must not vanish with the chrome).
bool FlutterWindow::NativeOverlayTargetVisible() const {
  return native_controls_visible_ || ZapBannerShown() || QuickListShown() ||
         ZapModeChipShown() || NativeHudShown() || MiniProgressShown() ||
         g_native_control_state.loading ||
         !g_native_control_state.error.empty();
}

void FlutterWindow::BringNativeControlsToFront() {
  // `SWP_SHOWWINDOW` is the one re-show that does not run through
  // ApplyNativeControlsVisibility's tray gate (ResizeNativeVideoSurface calls
  // this directly), so it carries the same must-not-appear-while-hidden rule.
  if (!NativeOverlayTargetVisible() || !IsWindowVisible(GetHandle())) {
    return;
  }
  if (native_controls_overlay_) {
    SetWindowPos(native_controls_overlay_, HWND_TOP, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  }
}

void FlutterWindow::UpdateNativeControlsRegion() {
  if (!native_controls_overlay_) {
    return;
  }
  RECT rect;
  GetClientRect(native_controls_overlay_, &rect);
  if (RectWidth(rect) <= 0 || RectHeight(rect) <= 0) {
    return;
  }
  if (!native_controls_visible_) {
    // Chrome hidden: the overlay exists only to carry the zap banner or the
    // quick list, so the clip region is theirs. Without this they would be
    // clipped away by the bars' region and never appear at all — and anything
    // outside it must stay unpainted, because the region is also what keeps
    // the rest of the window out of the way.
    const RECT banner =
        ZapBannerShown() ? ZapBannerRect(rect) : RectFrom(0, 0, 0, 0);
    // CreateRoundRectRgn's last two arguments are the corner *ellipse* size,
    // i.e. twice the radius — the same conversion FillRoundRect makes, so the
    // clip follows the painted curve instead of cutting inside it.
    HRGN banner_region =
        (RectWidth(banner) > 0 && RectHeight(banner) > 0)
            ? CreateRoundRectRgn(banner.left, banner.top, banner.right,
                                 banner.bottom,
                                 NativeScale(kNativeZapBannerRadius) * 2,
                                 NativeScale(kNativeZapBannerRadius) * 2)
            : CreateRectRgn(0, 0, 0, 0);
    const RECT quick_list =
        QuickListShown() ? QuickListRect(rect) : RectFrom(0, 0, 0, 0);
    if (RectWidth(quick_list) > 0 && RectHeight(quick_list) > 0) {
      HRGN list_region = CreateRoundRectRgn(
          quick_list.left, quick_list.top, quick_list.right, quick_list.bottom,
          kNativeMenuRadius * 2, kNativeMenuRadius * 2);
      CombineRgn(banner_region, banner_region, list_region, RGN_OR);
      DeleteObject(list_region);
    }
    const RECT mode_chip = ZapModeChipRect(rect);
    if (RectWidth(mode_chip) > 0 && RectHeight(mode_chip) > 0) {
      HRGN chip_region = CreateRectRgn(mode_chip.left, mode_chip.top,
                                       mode_chip.right, mode_chip.bottom);
      CombineRgn(banner_region, banner_region, chip_region, RGN_OR);
      DeleteObject(chip_region);
    }
    if (g_native_control_state.reconnecting) {
      const RECT reconnect = NativeReconnectRect(rect);
      HRGN reconnect_region = CreateRectRgn(
          reconnect.left, reconnect.top, reconnect.right, reconnect.bottom);
      CombineRgn(banner_region, banner_region, reconnect_region, RGN_OR);
      DeleteObject(reconnect_region);
    }
    // The persistent HUD rides in the same hidden-chrome region: the clock
    // top-right and, on VOD, the time readout bottom-right.
    if (NativeHudShown()) {
      if (g_native_control_state.show_clock) {
        const RECT clock = NativeHudClockRect(rect);
        HRGN clock_region =
            CreateRectRgn(clock.left, clock.top, clock.right, clock.bottom);
        CombineRgn(banner_region, banner_region, clock_region, RGN_OR);
        DeleteObject(clock_region);
      }
      if (!g_native_control_state.is_live &&
          g_native_control_state.show_playback_times) {
        const RECT time = NativeHudTimeRect(rect);
        HRGN time_region =
            CreateRectRgn(time.left, time.top, time.right, time.bottom);
        CombineRgn(banner_region, banner_region, time_region, RGN_OR);
        DeleteObject(time_region);
      }
      if (g_native_control_state.show_channel_name &&
          !TrimmedText(g_native_control_state.title).empty()) {
        const RECT name = NativeHudNameRect(rect);
        HRGN name_region =
            CreateRectRgn(name.left, name.top, name.right, name.bottom);
        CombineRgn(banner_region, banner_region, name_region, RGN_OR);
        DeleteObject(name_region);
      }
    }
    if (g_native_control_state.loading) {
      const RECT loading = NativeLoadingRect(rect);
      HRGN loading_region = CreateRectRgn(loading.left, loading.top,
                                          loading.right, loading.bottom);
      CombineRgn(banner_region, banner_region, loading_region, RGN_OR);
      DeleteObject(loading_region);
    }
    if (!g_native_control_state.error.empty()) {
      const RECT error = NativeErrorRect(rect);
      HRGN error_region =
          CreateRectRgn(error.left, error.top, error.right, error.bottom);
      CombineRgn(banner_region, banner_region, error_region, RGN_OR);
      DeleteObject(error_region);
    }
    // The mini-player's watched-progress hairline is a band of its own while the
    // chrome is down (see MiniProgressShown): without this it is clipped away
    // with the rest of the bottom bar.
    if (MiniProgressShown()) {
      const RECT progress = MiniProgressRect(rect);
      HRGN progress_region = CreateRectRgn(progress.left, progress.top,
                                           progress.right, progress.bottom);
      CombineRgn(banner_region, banner_region, progress_region, RGN_OR);
      DeleteObject(progress_region);
    }
    SetWindowRgn(native_controls_overlay_, banner_region, FALSE);
    native_controls_region_dirty_ = false;
    return;
  }

  const RECT top = TopControlsRect(rect);
  const RECT bottom = BottomControlsRect(rect);
  HRGN region = CreateRectRgn(top.left, top.top, top.right, top.bottom);
  HRGN bottom_region =
      CreateRectRgn(bottom.left, bottom.top, bottom.right, bottom.bottom);
  CombineRgn(region, region, bottom_region, RGN_OR);
  DeleteObject(bottom_region);
  if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
    ClampMenuScrollOffset();
    const RECT menu = CurrentMenuRect(rect);
    HRGN menu_region = CreateRoundRectRgn(menu.left, menu.top, menu.right,
                                          menu.bottom, 16, 16);
    CombineRgn(region, region, menu_region, RGN_OR);
    DeleteObject(menu_region);
  }
  if (HasInfoPanel()) {
    const RECT panel = InfoPanelRect(rect);
    HRGN panel_region = CreateRoundRectRgn(panel.left, panel.top, panel.right,
                                           panel.bottom, 12, 12);
    CombineRgn(region, region, panel_region, RGN_OR);
    DeleteObject(panel_region);
  }
  if (QuickListShown()) {
    // The chrome can come up over an open list, so the bars' region has to
    // make room for it too.
    const RECT quick_list = QuickListRect(rect);
    if (RectWidth(quick_list) > 0 && RectHeight(quick_list) > 0) {
      HRGN list_region = CreateRoundRectRgn(
          quick_list.left, quick_list.top, quick_list.right, quick_list.bottom,
          kNativeMenuRadius * 2, kNativeMenuRadius * 2);
      CombineRgn(region, region, list_region, RGN_OR);
      DeleteObject(list_region);
    }
  }
  if (g_native_control_state.loading) {
    const RECT loading = NativeLoadingRect(rect);
    HRGN loading_region =
        CreateRectRgn(loading.left, loading.top, loading.right, loading.bottom);
    CombineRgn(region, region, loading_region, RGN_OR);
    DeleteObject(loading_region);
  }
  if (!g_native_control_state.error.empty()) {
    const RECT error = NativeErrorRect(rect);
    HRGN error_region =
        CreateRectRgn(error.left, error.top, error.right, error.bottom);
    CombineRgn(region, region, error_region, RGN_OR);
    DeleteObject(error_region);
  }
  SetWindowRgn(native_controls_overlay_, region, FALSE);
  native_controls_region_dirty_ = false;
}

bool FlutterWindow::IsCursorOverNativeControls() const {
  POINT point;
  if (!GetCursorPos(&point)) {
    return false;
  }
  if (!native_controls_overlay_ || !IsWindowVisible(native_controls_overlay_)) {
    return false;
  }
  RECT rect;
  if (!GetWindowRect(native_controls_overlay_, &rect) ||
      !PtInRect(&rect, point)) {
    return false;
  }
  ScreenToClient(native_controls_overlay_, &point);
  RECT client;
  GetClientRect(native_controls_overlay_, &client);
  return PointInRect(point.x, point.y, TopControlsRect(client)) ||
         PointInRect(point.x, point.y, BottomControlsRect(client)) ||
         (g_native_control_state.open_menu != NativeMenuKind::kNone &&
          PointInRect(point.x, point.y, CurrentMenuRect(client))) ||
         (HasInfoPanel() && PointInRect(point.x, point.y, InfoPanelRect(client)));
}

void FlutterWindow::ShowNativeControls(bool visible) {
  const bool visibility_changed = native_controls_visible_ != visible;
  native_controls_visible_ = visible;
  // The free functions in this file's anonymous namespace (the paint, the key
  // policy) need the chrome's state, and the overlay window's own visibility
  // no longer answers that question — the zap banner keeps it up with the
  // chrome down.
  g_native_controls_chrome_visible = visible;
  if (visibility_changed) {
    // The chrome and the banner clip to different regions, so every crossing
    // has to rebuild it.
    native_controls_region_dirty_ = true;
  }
  if (!visible) {
    native_ignore_input_until_ = GetTickCount64() + 650;
    if (g_native_control_state.open_menu != NativeMenuKind::kNone ||
        g_native_control_state.info_open) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
      g_native_control_state.info_open = false;
      native_controls_region_dirty_ = true;
    }
  } else {
    native_ignore_input_until_ = 0;
  }
  if (g_native_video_cursor_visible != visible) {
    g_native_video_cursor_visible = visible;
    SetCursor(visible ? LoadCursor(nullptr, IDC_ARROW) : nullptr);
  }
  const bool currently_visible =
      native_controls_overlay_ &&
      IsWindowVisible(native_controls_overlay_) != FALSE;
  if (visibility_changed ||
      currently_visible != NativeOverlayTargetVisible() ||
      native_controls_region_dirty_) {
    ApplyNativeControlsVisibility();
  }
  if (visibility_changed && NativeOverlayTargetVisible()) {
    // The overlay window stays up across this crossing — the zap banner keeps
    // it there with the chrome down — so what is composited on it is now the
    // wrong half, and the region has just been rebuilt to match the other
    // one. An auto-hide has nothing else that would repaint it.
    InvalidateNativeControls();
  }
  if (!visible && visibility_changed) {
    if (native_video_surface_) {
      POINT point;
      if (GetCursorPos(&point)) {
        ScreenToClient(native_video_surface_, &point);
        g_last_video_mouse = point;
      }
    }
    g_last_controls_mouse = {-1, -1};
  }

  // Keep keyboard focus on the native video surface while native playback is
  // active, so D-pad / keyboard input always routes through the native handler.
  // Only while it is actually on screen: after prepareExit hides the surface a
  // late showControls push must not pull focus back to the hidden window.
  if (native_video_surface_ && IsWindowVisible(native_video_surface_) &&
      GetFocus() != native_video_surface_) {
    SetFocus(native_video_surface_);
  }
}

void FlutterWindow::ApplyNativeControlsVisibility() {
  if (!native_controls_overlay_) {
    return;
  }
  // While the top-level is hidden (tray), the overlay must stay hidden no
  // matter what Dart sends. Silencing a paused player pins the chrome
  // (`native_controls_pinned_`), and the re-show from that call would otherwise
  // put the owned WS_POPUP right back over the hidden window within a
  // millisecond of HideToTray. RestoreFromTray shows the window first, so this
  // gate reopens in the same breath.
  if (!IsWindowVisible(GetHandle())) {
    if (IsWindowVisible(native_controls_overlay_) != FALSE) {
      ShowWindow(native_controls_overlay_, SW_HIDE);
    }
    return;
  }
  if (native_controls_region_dirty_) {
    UpdateNativeControlsRegion();
  }
  const bool target_visible = NativeOverlayTargetVisible();
  // While only the **banner** is drawn the overlay is decoration: it has no hit
  // target, and swallowing the pointer over its band would stop a mouse move
  // there from reaching the video surface, whose WM_MOUSEMOVE is the only thing
  // that reveals the controls. **The quick list is the exception** - its rows are
  // mouse targets now, the same press that plays a row on the shared Flutter
  // overlay - so it must take the clicks, which means dropping
  // WS_EX_TRANSPARENT for as long as it is up. Its rect is already in the window
  // region (`UpdateNativeControlsRegion` ORs it in with the chrome down, or the
  // panel would be clipped away entirely), so the rows stay reachable without it
  // and nothing changes about the banner's pass-through. **The error panel is the
  // other exception**: its Retry button must take clicks even with the chrome
  // down (the loading pill, by contrast, is decoration and stays pass-through).
  const bool wants_transparent = !native_controls_visible_ &&
                                 !QuickListShown() &&
                                 g_native_control_state.error.empty();
  const LONG_PTR ex_style =
      GetWindowLongPtr(native_controls_overlay_, GWL_EXSTYLE);
  const LONG_PTR wanted_ex_style =
      wants_transparent
          ? (ex_style | WS_EX_TRANSPARENT)
          : (ex_style & ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT));
  if (wanted_ex_style != ex_style) {
    SetWindowLongPtr(native_controls_overlay_, GWL_EXSTYLE, wanted_ex_style);
  }
  const bool currently_visible =
      IsWindowVisible(native_controls_overlay_) != FALSE;
  if (currently_visible != target_visible) {
    ShowWindow(native_controls_overlay_,
               target_visible ? SW_SHOWNOACTIVATE : SW_HIDE);
    if (target_visible) {
      BringNativeControlsToFront();
    }
  }
}

void FlutterWindow::InvalidateNativeControls(bool include_subtitles) {
  if (NativeOverlayTargetVisible() && native_controls_overlay_) {
    InvalidateRect(native_controls_overlay_, nullptr, FALSE);
    UpdateWindow(native_controls_overlay_);
  }
}

void FlutterWindow::ScheduleNativeControlsHide() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  KillTimer(hwnd, kNativeControlsHideTimer);
  if (native_controls_pinned_) {
    return;
  }
  if (g_native_control_state.playing && !ControlsPinnedByOverlay()) {
    SetTimer(hwnd, kNativeControlsHideTimer, 3500, nullptr);
  }
}

void FlutterWindow::NotifyNativeControlCommand(const std::string &command) {
  if (!native_hdr_channel_) {
    return;
  }
  native_hdr_channel_->InvokeMethod("nativeControl",
                                    std::make_unique<flutter::EncodableValue>(
                                        flutter::EncodableValue(command)));
}

void FlutterWindow::UpdateNativeControlState(
    const flutter::EncodableValue *args) {
  const bool was_playing = g_native_control_state.playing;
  const bool was_pinned = native_controls_pinned_;
  // The bottom bar grows for live-with-EPG; if its height changes (e.g. the EPG
  // snapshot arrives after the first frame), the clip region must be rebuilt or
  // the taller bar is clipped until the next resize. The top bar grows the same
  // way when a VOD route carries a description.
  const int prev_bottom_height = BottomControlsHeight();
  const int prev_top_height = TopControlsHeight();
  // The mini-player's progress hairline is a clip region of its own while the
  // chrome is down (UpdateNativeControlsRegion), so its appearing/disappearing
  // — a live route, or the duration finally arriving — has to rebuild that
  // region or the band stays clipped until some unrelated resize.
  const bool was_mini_progress = MiniProgressShown();
  g_native_control_state.title =
      EncodableStringArg(args, "title", g_native_control_state.title);
  g_native_control_state.is_live =
      EncodableBoolArg(args, "isLive", g_native_control_state.is_live);
  g_native_control_state.live_synced =
      EncodableBoolArg(args, "liveSynced", g_native_control_state.live_synced);
  g_native_control_state.can_favorite =
      EncodableBoolArg(args, "canFavorite", g_native_control_state.can_favorite);
  g_native_control_state.is_favorite =
      EncodableBoolArg(args, "isFavorite", g_native_control_state.is_favorite);
  g_native_control_state.reconnecting =
      EncodableBoolArg(args, "reconnecting", g_native_control_state.reconnecting);
  const bool was_loading = g_native_control_state.loading;
  g_native_control_state.loading =
      EncodableBoolArg(args, "loading", g_native_control_state.loading);
  // The loading pill is a region band of its own (the middle of the picture), so
  // a change needs the region rebuilt or it is clipped away.
  if (g_native_control_state.loading != was_loading) {
    native_controls_region_dirty_ = true;
  }
  const std::wstring was_error = g_native_control_state.error;
  g_native_control_state.error =
      EncodableStringArg(args, "error", g_native_control_state.error);
  if (g_native_control_state.error != was_error) {
    native_controls_region_dirty_ = true;
  }
  g_native_control_state.playing =
      EncodableBoolArg(args, "playing", g_native_control_state.playing);
  // **The window owns this on Windows, not Dart.** The glyph drawn in the bar is
  // `fullscreen ? "leave" : "enter"`, so a cached flag that disagrees with the
  // real style shows the wrong button — reported as VOD showing the inward
  // arrows while Live showed "Full", which is what made PiP confusing. Read it
  // back from the window here and after every mode transition.
  SyncFullscreenCache();
  g_native_control_state.position_ms = EncodableDoubleArg(
      args, "positionMs", g_native_control_state.position_ms);
  g_native_control_state.duration_ms = EncodableDoubleArg(
      args, "durationMs", g_native_control_state.duration_ms);
  if (MiniProgressShown() != was_mini_progress) {
    native_controls_region_dirty_ = true;
  }
  g_native_control_state.volume =
      EncodableDoubleArg(args, "volume", g_native_control_state.volume);
  g_native_control_state.selected_subtitle_id = EncodableStdStringArg(
      args, "selectedSubtitleId", g_native_control_state.selected_subtitle_id);
  g_native_control_state.selected_audio_id = EncodableStdStringArg(
      args, "selectedAudioId", g_native_control_state.selected_audio_id);
  g_native_control_state.selected_speed_id = EncodableStdStringArg(
      args, "selectedSpeedId", g_native_control_state.selected_speed_id);
  if (args && std::holds_alternative<flutter::EncodableMap>(*args)) {
    g_native_control_state.subtitle_tracks =
        ParseMenuOptions(args, "subtitleTracks");
    g_native_control_state.audio_tracks = ParseMenuOptions(args, "audioTracks");
    g_native_control_state.speed_options =
        ParseMenuOptions(args, "speedOptions");
  }
  g_native_control_state.aspect_label =
      EncodableStringArg(args, "aspectLabel", g_native_control_state.aspect_label);
  g_native_control_state.video_width =
      EncodableIntArg(args, "videoWidth", g_native_control_state.video_width);
  g_native_control_state.video_height =
      EncodableIntArg(args, "videoHeight", g_native_control_state.video_height);
  g_native_control_state.fps =
      EncodableDoubleArg(args, "fps", g_native_control_state.fps);
  g_native_control_state.dynamic_range = EncodableStringArg(
      args, "dynamicRange", g_native_control_state.dynamic_range);
  g_native_control_state.video_codec =
      EncodableStringArg(args, "videoCodec", g_native_control_state.video_codec);
  g_native_control_state.audio_codec =
      EncodableStringArg(args, "audioCodec", g_native_control_state.audio_codec);
  g_native_control_state.audio_channels = EncodableStringArg(
      args, "audioChannels", g_native_control_state.audio_channels);
  g_native_control_state.source_name =
      EncodableStringArg(args, "sourceName", g_native_control_state.source_name);
  // Defaults to empty like the EPG fields: the block is VOD-only and a push
  // that omits the key (every live frame, or an older Dart build) must clear it
  // rather than keep the previous film's synopsis.
  g_native_control_state.description =
      EncodableStringArg(args, "description", L"");
  g_native_control_state.zap_enabled =
      EncodableBoolArg(args, "zapEnabled", g_native_control_state.zap_enabled);
  g_native_control_state.step_enabled =
      EncodableBoolArg(args, "stepEnabled", g_native_control_state.step_enabled);
  // Absent key keeps the previous value, so the default-true init above is what
  // an older Dart build renders (and what a native route opened before the first
  // push ever drew).
  g_native_control_state.show_clock =
      EncodableBoolArg(args, "showClock", g_native_control_state.show_clock);
  g_native_control_state.show_playback_times = EncodableBoolArg(
      args, "showPlaybackTimes", g_native_control_state.show_playback_times);
  g_native_control_state.show_channel_name = EncodableBoolArg(
      args, "showChannelName", g_native_control_state.show_channel_name);
  // Absent key keeps the previous value, so the default-10 init is what an
  // older Dart build renders. The step is only ever read as a label/seek amount,
  // so clamping to a sane floor guards a zero/negative a hand-edited payload
  // could otherwise make a dead button out of.
  g_native_control_state.seek_step_seconds = std::max(
      1, EncodableIntArg(args, "seekStepSeconds",
                         g_native_control_state.seek_step_seconds));
  // Optional controls hidden in Settings → Player controls, as a comma list of
  // `PlayerControl.storageName` wire names. Empty (or absent) shows everything,
  // matching the Flutter overlay's default.
  g_native_control_state.hidden_controls.clear();
  {
    std::string raw = EncodableStdStringArg(args, "hiddenControls", "");
    size_t start = 0;
    while (start <= raw.size()) {
      const size_t comma = raw.find(',', start);
      std::string part = raw.substr(
          start, comma == std::string::npos ? std::string::npos : comma - start);
      while (!part.empty() && (part.back() == ' ' || part.back() == '\t')) {
        part.pop_back();
      }
      size_t lead = 0;
      while (lead < part.size() && (part[lead] == ' ' || part[lead] == '\t')) {
        lead++;
      }
      part.erase(0, lead);
      if (!part.empty()) {
        g_native_control_state.hidden_controls.push_back(std::move(part));
      }
      if (comma == std::string::npos) {
        break;
      }
      start = comma + 1;
    }
  }
  // EPG now/next ride along on every setControlState, so default to empty: that
  // clears them for VOD and keeps live in sync.
  g_native_control_state.epg_now_title =
      EncodableStringArg(args, "epgNowTitle", L"");
  g_native_control_state.epg_now_start_ms =
      EncodableDoubleArg(args, "epgNowStartMs", 0.0);
  g_native_control_state.epg_now_stop_ms =
      EncodableDoubleArg(args, "epgNowStopMs", 0.0);
  g_native_control_state.epg_now_desc =
      EncodableStringArg(args, "epgNowDesc", L"");
  g_native_control_state.epg_next_title =
      EncodableStringArg(args, "epgNextTitle", L"");
  g_native_control_state.epg_next_start_ms =
      EncodableDoubleArg(args, "epgNextStartMs", 0.0);
  g_native_control_state.epg_next_stop_ms =
      EncodableDoubleArg(args, "epgNextStopMs", 0.0);

  if (BottomControlsHeight() != prev_bottom_height) {
    native_controls_region_dirty_ = true;
  }
  // Same for the top bar's description block: a synopsis arriving or clearing
  // moves the clip region's top edge.
  if (TopControlsHeight() != prev_top_height) {
    native_controls_region_dirty_ = true;
  }

  // If the open menu lost all its options (e.g. tracks changed), close it. Same
  // for the info panel if there is nothing left to show.
  if (g_native_control_state.open_menu != NativeMenuKind::kNone) {
    native_controls_region_dirty_ = true;
    if (MenuOptions(g_native_control_state.open_menu).empty()) {
      g_native_control_state.open_menu = NativeMenuKind::kNone;
    } else {
      ClampMenuScrollOffset();
    }
  }
  if (g_native_control_state.info_open && InfoRows().empty()) {
    g_native_control_state.info_open = false;
    native_controls_region_dirty_ = true;
  }

  // A zap deliberately stops the stream between channels (`_zapStopCurrent`),
  // so `playing` goes false for the length of the settle. Without this the
  // paused-media reveal below would throw the chrome up on every channel
  // change — taking the banner down with it (the two are mutually exclusive)
  // and handing the arrows back to the control row mid-zap, which is the one
  // moment the user is certainly still holding one.
  const bool zap_settling = g_native_zap_state.settling && ZapActive();
  const bool paused = !g_native_control_state.playing && !zap_settling;

  native_controls_pinned_ = paused || ControlsPinnedByOverlay();
  if (native_video_surface_) {
    if (paused) {
      KillTimer(GetHandle(), kNativeControlsHideTimer);
      ShowNativeControls(true);
    } else if (ControlsPinnedByOverlay()) {
      KillTimer(GetHandle(), kNativeControlsHideTimer);
    } else if (!was_playing || was_pinned) {
      ScheduleNativeControlsHide();
    }
  }
  ApplyNativeControlsVisibility();
  InvalidateNativeControls();
}

// The inbound half of `setZapBanner` (docs/player.md "Live zapping"). Its own
// method, never folded into setControlState: that path is coalesced at 2 Hz
// and a banner has to track every press.
void FlutterWindow::UpdateZapBanner(const flutter::EncodableValue *args) {
  NativeZapState &z = g_native_zap_state;
  z.has_banner = true;
  // Absent and zero are different answers here: `bannerPayload` omits
  // `channelNumber` entirely for a channel the provider gave no number for,
  // and the identity run reads "BBC One" rather than "0 · BBC One" for it.
  z.has_channel_number = EncodableHasKey(args, "channelNumber");
  z.channel_number = EncodableIntArg(args, "channelNumber", 0);
  z.channel_name = EncodableStringArg(args, "channelName", L"");
  z.digits = EncodableStringArg(args, "digits", L"");
  z.message = EncodableStringArg(args, "message", L"");
  z.settling = EncodableBoolArg(args, "settling", false);
  z.position = EncodableIntArg(args, "position", 0);
  z.total = EncodableIntArg(args, "total", 0);
  // Every field defaults to empty rather than to what was there before: the
  // payload describes the cursor's channel in full, so a channel with no
  // guide must clear the last one's rather than inherit it.
  z.epg_now_title = EncodableStringArg(args, "epgNowTitle", L"");
  z.epg_now_start_ms = EncodableDoubleArg(args, "epgNowStartMs", 0.0);
  z.epg_now_stop_ms = EncodableDoubleArg(args, "epgNowStopMs", 0.0);
  z.epg_next_title = EncodableStringArg(args, "epgNextTitle", L"");
  z.epg_next_start_ms = EncodableDoubleArg(args, "epgNextStartMs", 0.0);
  z.epg_next_stop_ms = EncodableDoubleArg(args, "epgNextStopMs", 0.0);
  z.random = EncodableBoolArg(args, "random", false);
  z.auto_switch_label = EncodableStringArg(args, "autoSwitch", L"");
  // `atMs` is 0 before the first zap and bumps on each cursor move / transient
  // message. The once-a-second auto-switch tick re-sends the same stamp: it
  // refreshes the countdown label without counting as a new press (otherwise
  // the banner would never fade while the mode is on).
  const long long at_ms =
      static_cast<long long>(EncodableDoubleArg(args, "atMs", 0.0));
  const bool new_press = at_ms != 0 && at_ms != z.last_at_ms;
  if (at_ms != 0) {
    z.last_at_ms = at_ms;
  }
  if (new_press) {
    z.visible = true;
  }
  // The authoritative buffer has arrived; drop the optimistic mirror the key
  // ring set when it dispatched the digit.
  g_native_zap_digits_optimistic = false;

  if (new_press) {
    if (HWND hwnd = GetHandle()) {
      // Restart rather than stack: each press gets the full window.
      KillTimer(hwnd, kNativeZapBannerTimer);
      SetTimer(hwnd, kNativeZapBannerTimer, kNativeZapBannerVisibleMs, nullptr);
    }
  }
  // Two reasons at once, both region-invalidating: the banner's own rect grows
  // and shrinks with whether the cursor channel has a guide, and the bottom
  // bar's height moves with the identity run (BottomControlsHeight).
  native_controls_region_dirty_ = true;
  ApplyNativeControlsVisibility();
  InvalidateNativeControls();
}

// The inbound half of `setQuickList` (docs/player.md "The quick list"), and
// the one place a wire payload becomes a [iptvs::QuickListState].
//
// Everything below the `EncodableValue` unwrapping is Win32-free by design
// (`zap_quick_list_state.h`): the interesting part of this feature on this
// surface is the windowing arithmetic, and it is testable without a
// toolchain, while this adapter is not.
void FlutterWindow::UpdateQuickList(const flutter::EncodableValue *args) {
  const bool was_shown = QuickListShown();
  iptvs::QuickListState next;
  next.open = EncodableBoolArg(args, "open", false);
  next.mode = iptvs::QuickListModeFromName(
      EncodableStdStringArg(args, "mode", "channels"));
  next.heading = EncodableStringArg(args, "heading", L"");
  next.selected_index = EncodableIntArg(args, "selectedIndex", 0);
  next.window_start = EncodableIntArg(args, "windowStart", 0);
  next.total = EncodableIntArg(args, "total", 0);
  next.loading = EncodableBoolArg(args, "loading", false);
  // Optional on the wire: absent while loading or non-empty.
  next.empty_label = EncodableStringArg(args, "emptyLabel", L"");
  next.revision = EncodableIntArg(args, "revision", 0);
  if (args && std::holds_alternative<flutter::EncodableMap>(*args)) {
    const auto &map = std::get<flutter::EncodableMap>(*args);
    const auto rows = map.find(flutter::EncodableValue("rows"));
    if (rows != map.end() &&
        std::holds_alternative<flutter::EncodableList>(rows->second)) {
      for (const auto &item : std::get<flutter::EncodableList>(rows->second)) {
        if (!std::holds_alternative<flutter::EncodableMap>(item)) {
          continue;
        }
        // The existing Encodable*Arg helpers take any value that *holds* a
        // map, so a row element parses with no second set of helpers.
        iptvs::QuickListRow row;
        row.index = EncodableIntArg(&item, "index", 0);
        row.id = EncodableStdStringArg(&item, "id", "");
        row.label = EncodableStringArg(&item, "label", L"");
        row.secondary = EncodableStringArg(&item, "secondary", L"");
        row.badge = EncodableStringArg(&item, "badge", L"");
        row.kind = iptvs::QuickListRowKindFromName(
            EncodableStdStringArg(&item, "kind", "channel"));
        row.selected = EncodableBoolArg(&item, "selected", false);
        row.playing = EncodableBoolArg(&item, "playing", false);
        row.archive = EncodableBoolArg(&item, "archive", false);
        row.past = EncodableBoolArg(&item, "past", false);
        row.live = EncodableBoolArg(&item, "live", false);
        next.rows.push_back(std::move(row));
      }
    }
  }
  g_native_quick_list = std::move(next);

  const bool is_shown = QuickListShown();
  if (!was_shown && !is_shown) {
    // A closed list is pushed on **every** controller notification, i.e. on
    // every keypress of a held zap. Rebuilding the clip region and asking for
    // a repaint for each of those would be churn with a known answer.
    return;
  }
  // The panel's height moves with the row count, and the banner it suppresses
  // has a different rect entirely, so any crossing needs a new region.
  native_controls_region_dirty_ = true;
  if (was_shown && !is_shown && !native_controls_visible_) {
    // Same trap HideZapBanner documents: a layered window keeps whatever was
    // last composited into it, so taking the overlay down with the list still
    // on its surface would flash the list for a frame the next time anything
    // brought the window back. Repaint directly — InvalidateNativeControls
    // would decline, the overlay's target visibility having just gone false —
    // and only then let ApplyNativeControlsVisibility hide it.
    if (native_controls_overlay_) {
      InvalidateRect(native_controls_overlay_, nullptr, FALSE);
      UpdateWindow(native_controls_overlay_);
    }
  }
  ApplyNativeControlsVisibility();
  InvalidateNativeControls();
}

// The 3 s timer expiring. A half-typed number or a transient note outlives it
// (ZapBannerShown), so this is a repaint request, not an unconditional hide.
void FlutterWindow::HideZapBanner() {
  if (!g_native_zap_state.visible) {
    return;
  }
  g_native_zap_state.visible = false;
  native_controls_region_dirty_ = true;
  // Repaint *before* hiding, and directly rather than through
  // InvalidateNativeControls (which would now decline, the overlay's target
  // visibility having just gone false). A layered window keeps whatever was
  // last composited into it, so one hidden with the banner still on its
  // surface would flash that banner for a frame the next time the chrome came
  // up. The paint sees ZapBannerShown() already false, so it clears the band
  // and composites transparency over it.
  if (native_controls_overlay_) {
    InvalidateRect(native_controls_overlay_, nullptr, FALSE);
    UpdateWindow(native_controls_overlay_);
  }
  ApplyNativeControlsVisibility();
}

// The inbound half of `setZapModes` (docs/player.md "Live zapping"): whether
// random zapping and the auto-switch countdown are on.
//
// Display state only, and deliberately so: the shuffle bag and the timer are
// `LiveZapController`'s, the buttons send `zap:random` / `zap:auto`, and Dart
// pushes the resulting mode back here. A copy that could be toggled locally
// would be a second source of truth that disagrees the moment a key does the
// same thing.
void FlutterWindow::UpdateNativeZapModes(const flutter::EncodableValue *args) {
  const bool random = EncodableBoolArg(args, "random", false);
  const bool auto_switch = EncodableBoolArg(args, "autoSwitch", false);
  const int dwell = EncodableIntArg(
      args, "dwellSeconds", g_native_control_state.zap_dwell_seconds);
  // The ladder, verbatim: Dart pushes `ChannelDwell.values`, and this surface
  // must not add or drop a rung — a pace that is not in Dart's ladder is
  // refused by the controller, so offering it would be a dead menu row.
  std::vector<int> ladder;
  if (args && std::holds_alternative<flutter::EncodableMap>(*args)) {
    const auto &map = std::get<flutter::EncodableMap>(*args);
    const auto found = map.find(flutter::EncodableValue("dwellOptions"));
    if (found != map.end() &&
        std::holds_alternative<flutter::EncodableList>(found->second)) {
      for (const auto &value :
           std::get<flutter::EncodableList>(found->second)) {
        if (std::holds_alternative<int32_t>(value)) {
          ladder.push_back(std::get<int32_t>(value));
        } else if (std::holds_alternative<int64_t>(value)) {
          ladder.push_back(static_cast<int>(std::get<int64_t>(value)));
        }
      }
    }
  }
  const bool ladder_changed =
      !ladder.empty() && ladder != g_native_control_state.zap_dwell_options;
  const bool dwell_changed = dwell > 0 && dwell != g_native_control_state.zap_dwell_seconds;
  if (random == g_native_control_state.zap_random &&
      auto_switch == g_native_control_state.zap_auto && !dwell_changed &&
      !ladder_changed) {
    return;
  }
  g_native_control_state.zap_random = random;
  g_native_control_state.zap_auto = auto_switch;
  if (dwell > 0) {
    g_native_control_state.zap_dwell_seconds = dwell;
  }
  if (ladder_changed) {
    g_native_control_state.zap_dwell_options = ladder;
    RebuildDwellMenuOptions();
  } else {
    g_native_control_state.selected_dwell_id =
        std::to_string(g_native_control_state.zap_dwell_seconds);
  }
  // Only the two buttons' fill and the pace menu's check changed, but they live
  // in the same composited region as the rest of the chrome — the same path
  // `setControlState` uses.
  native_controls_region_dirty_ = true;
  ApplyNativeControlsVisibility();
  InvalidateNativeControls();
}

// Session teardown for the banner **and the quick list** (ResetNativeZapState
// clears both — they are one feature's state, and a list left standing after
// `destroySurface` would hold the overlay window up with nothing behind it).
// Deliberately *not* called from DestroyNativeControls, which also runs on a
// fullscreen / mini-player transition (via RecreateNativeControls) — dropping
// them there would leave a held key unacknowledged, and killing the timer
// without clearing `visible` would leave the banner up forever.
void FlutterWindow::ResetZapBanner() {
  KillTimer(GetHandle(), kNativeZapBannerTimer);
  ResetNativeZapState();
  native_controls_region_dirty_ = true;
}

void FlutterWindow::SyncFullscreenCache() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  // The mini-player's `WS_POPUP` restyle has no `WS_OVERLAPPEDWINDOW`, so it
  // must not be read as fullscreen — otherwise every push while in PiP latched
  // "fullscreen" and the restored window kept drawing the "leave fullscreen"
  // arrows.
  const bool mini = g_native_window_mini;
  const LONG_PTR style = GetWindowLongPtr(hwnd, GWL_STYLE);
  const bool full =
      !mini && (style & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW;
  native_window_fullscreen_ = full;
  g_native_control_state.fullscreen = full;
}

void FlutterWindow::SetNativeWindowFullscreen(bool fullscreen) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  // Fullscreen and mini-player are mutually exclusive; leave mini first so
  // the saved windowed placement isn't overwritten with the mini geometry
  // *and* so the mini's frameless style isn't read as an already-fullscreen
  // window below. Then derive the *actual* state from the window style rather
  // than the cached flag. A channel can reach here fullscreen without ever
  // having gone through this function (the SDR-embedded fullscreen stays as-is
  // when PQ/HLG escalation puts video on the native HWND, and the embedded path
  // never told the runner). In that case native_window_fullscreen_ is false
  // while the window is already borderless — toggling on the stale cache made
  // the first press *re-enter* fullscreen (capturing the fullscreen rect as
  // the windowed placement and re-grinding style bits, visually nothing) and
  // the second press *restore that same fullscreen rect* (visually nothing
  // again): the button silently refused both directions until an unrelated
  // window restore. A maximized window (WS_MAXIMIZE) keeps WS_OVERLAPPEDWINDOW
  // and so is correctly not treated as fullscreen here.
  if (fullscreen && native_window_mini_) {
    SetNativeWindowMiniPlayer(false);
  }
  const LONG_PTR actual_style = GetWindowLongPtr(hwnd, GWL_STYLE);
  const bool actually_fullscreen =
      (actual_style & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW;
  if (actually_fullscreen == fullscreen) {
    // Target already matches the window's real state. Align the cache instead
    // of no-oping silently: Dart toggles on the cached value, so a stale false
    // would make the button keep re-entering (and never exiting) a window that
    // is already fullscreen.
    SyncFullscreenCache();
    return;
  }

  if (fullscreen) {
    native_windowed_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    native_windowed_ex_style_ = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
    native_windowed_placement_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(hwnd, &native_windowed_placement_);

    HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO monitor_info{};
    monitor_info.cbSize = sizeof(MONITORINFO);
    GetMonitorInfo(monitor, &monitor_info);

    SetWindowLongPtr(hwnd, GWL_STYLE,
                     native_windowed_style_ & ~WS_OVERLAPPEDWINDOW);
    SetWindowLongPtr(hwnd, GWL_EXSTYLE, native_windowed_ex_style_);
    SetWindowPos(hwnd, HWND_TOP, monitor_info.rcMonitor.left,
                 monitor_info.rcMonitor.top,
                 monitor_info.rcMonitor.right - monitor_info.rcMonitor.left,
                 monitor_info.rcMonitor.bottom - monitor_info.rcMonitor.top,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    native_window_fullscreen_ = true;
  } else {
    // Safe restore: only put real geometry back if we ever captured a genuine
    // windowed state. The Dart takeover in _createWindowsNativeHdrSurface exits
    // media_kit's fullscreen before the native surface appears, so the runner
    // always owns a captured placement by the time an exit can be requested —
    // but if that handoff was ever skipped, `native_windowed_*` remain their
    // defaults and restoring them would strip the window's chrome entirely.
    // Degrade to "border back on, keep current geometry" instead.
    if (native_windowed_placement_.length == sizeof(WINDOWPLACEMENT)) {
      SetWindowLongPtr(hwnd, GWL_STYLE,
                       native_windowed_style_ | WS_OVERLAPPEDWINDOW);
      SetWindowLongPtr(hwnd, GWL_EXSTYLE, native_windowed_ex_style_);
      SetWindowPlacement(hwnd, &native_windowed_placement_);
      SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    } else {
      const LONG_PTR fallback_style = GetWindowLongPtr(hwnd, GWL_STYLE);
      SetWindowLongPtr(hwnd, GWL_STYLE,
                       fallback_style | WS_OVERLAPPEDWINDOW);
      SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    }
    native_window_fullscreen_ = false;
  }
  // After the style round-trip, re-read the truth so the bar's glyph is right
  // for the mode we just entered.
  SyncFullscreenCache();
  ResizeNativeVideoSurface();
  ScheduleNativeVideoRendererResync();
  RecreateNativeControls();
  ShowNativeControls(true);
  if (native_controls_pinned_ || !g_native_control_state.playing) {
    KillTimer(hwnd, kNativeControlsHideTimer);
  } else {
    ScheduleNativeControlsHide();
  }
}

// Always-on-top mini-player: shrink the top level window to a compact,
// frameless (but resizable), topmost video window docked at the bottom-right
// of the work area. WM_NCHITTEST (see MessageHandler) makes the client area
// drag the window. Restoring puts the saved windowed style/placement back.
void FlutterWindow::SetNativeWindowMiniPlayer(bool mini) {
  HWND hwnd = GetHandle();
  if (!hwnd || native_window_mini_ == mini) {
    return;
  }
  // A drag still armed from the previous mode would eat the next press: the
  // capture lives on this window, and while `mini_dragging_` is set
  // `StartMiniPlayerDrag` refuses to start another one (reported as "dragging
  // stopped working" after the player was closed mid-gesture, e.g. by the guide
  // handover). Leaving or entering the mode always ends any drag.
  if (mini_dragging_) {
    mini_dragging_ = false;
    if (GetCapture() == hwnd) {
      ReleaseCapture();
    }
  }
  if (mini) {
    // Capture the mode before leaving fullscreen: that call clears the flag.
    // Derived from the window style rather than the cached flag, for the same
    // reason `SetNativeWindowFullscreen` derives it — a fullscreen the runner
    // never initiated (the embedded surface's F) leaves the cache false, and
    // then leaving PiP would restore a windowed frame instead of fullscreen.
    const LONG_PTR style_now = GetWindowLongPtr(hwnd, GWL_STYLE);
    mini_return_fullscreen_ =
        (style_now & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW;
    native_window_fullscreen_ = mini_return_fullscreen_;
    g_native_mini_return_fullscreen = mini_return_fullscreen_;
  }
  if (mini && native_window_fullscreen_) {
    SetNativeWindowFullscreen(false);
  }

  if (mini) {
    native_windowed_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    native_windowed_ex_style_ = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
    native_windowed_placement_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(hwnd, &native_windowed_placement_);
    // Capture the *frame* as well as the placement: SetWindowPlacement alone
    // came back with a correctly-labelled but still compact window, so the
    // restore path re-applies this rect explicitly. A maximized window is
    // restored to its normal frame **first** and that frame is captured: its
    // `rcNormalPosition` is in workspace coordinates and, on a secondary
    // monitor, could fail the monitor check in `ApplyFramePlacement` (the
    // fallback then re-created the "maximized at PiP size" bug).
    mini_restore_maximized_ = IsZoomed(hwnd) != FALSE;
    if (mini_restore_maximized_) {
      ShowWindow(hwnd, SW_RESTORE);
    }
    mini_restore_frame_valid_ =
        GetWindowRect(hwnd, &mini_restore_frame_) != FALSE;

    HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO monitor_info{};
    monitor_info.cbSize = sizeof(MONITORINFO);
    GetMonitorInfo(monitor, &monitor_info);
    const RECT &work = monitor_info.rcWork;

    // **The shape of what is being shown**, in this order:
    //  1. a **fixed** aspect — the setting (or a per-channel pin) is `16:9` or
    //     `4:3`, which states the shape the user asked for, so the window is
    //     that shape whatever the stream reports;
    //  2. the picture's **display** aspect, sent by Dart on `setMiniPlayer`
    //     (mpv's `video-params/aspect`, which already accounts for non-square
    //     pixels — the coded frame does not: 720x576 anamorphic is 1.25 there
    //     and 1.78 on screen);
    //  3. otherwise **16:9**, the broadcast norm. The window used to inherit the
    //     *window* ratio at entry, so opening PiP from a fullscreen window on an
    //     ultrawide display pillarboxed a 16:9 channel (`Fit`/`Fill`/`Stretch`
    //     fit the picture to the window, and `WM_SIZING` then preserved the
    //     wrong ratio through every resize).
    // `WM_SIZING` keeps the result while the user drags.
    {
      const std::wstring &mode = g_native_control_state.aspect_label;
      bool shape_known = false;
      if (mode == L"16:9") {
        mini_aspect_ = 16.0 / 9.0;
        shape_known = true;
      } else if (mode == L"4:3") {
        mini_aspect_ = 4.0 / 3.0;
        shape_known = true;
      }
      if (!shape_known) {
        if (mini_aspect_from_dart_) {
          shape_known = true;
        } else {
          mini_aspect_ = 16.0 / 9.0;
        }
      }
      mini_aspect_from_dart_ = false;
    }

    // A quarter of the work-area width, at the picture's shape. The numbers are
    // **client** sizes: `WS_THICKFRAME`'s invisible border is not part of the
    // picture, so the window rect is grown by the non-client delta below — a
    // window sized with the client numbers left the video a few pixels wider
    // than the target ratio, i.e. permanent thin side bars.
    int width = (work.right - work.left) / 4;
    if (width < 384) width = 384;
    if (width > 640) width = 640;
    int height = static_cast<int>(std::lround(width / mini_aspect_));
    const int margin = 16;
    int left = work.right - width - margin;
    int top = work.bottom - height - margin;
    // Frameless but resizable (WS_THICKFRAME keeps the sizing borders).
    // The style is derived **before** the pending-frame conversion below, which
    // needs exactly this style to turn the saved window rect back into client
    // coordinates.
    const DWORD mini_style = static_cast<DWORD>(
        (native_windowed_style_ &
         ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW | WS_MAXIMIZE |
                                WS_MINIMIZE)) |
        WS_POPUP | WS_THICKFRAME);
    // PiP lives in the tray only: tool-window ex-style keeps it off the
    // taskbar and out of Alt+Tab, and DeleteTab drops the button that already
    // exists. Restored with the other windowed styles on exit.
    const DWORD mini_ex_style = static_cast<DWORD>(
        (native_windowed_ex_style_ | WS_EX_TOOLWINDOW) & ~WS_EX_APPWINDOW);

    // Re-entering PiP returns to the frame the user left it at (Dart keeps it
    // in the keychain and passes it on `setMiniPlayer`). The **width** is the
    // one we keep; the height is reshaped to the video, otherwise a frame saved
    // while the window-ratio lock was in force carried its pillarbox forever.
    if (mini_has_pending_frame_) {
      const RECT saved_frame = mini_pending_frame_;
      mini_has_pending_frame_ = false;
      // `NotifyMiniPlacement` records a **window** rect (GetWindowRect), while
      // the dock maths below speaks in **client** coordinates. Convert once,
      // with the style this window is about to take: the client width is the
      // frame width minus the sizing border, and the client origin sits inside
      // the saved frame by the same border.
      RECT border{0, 0, 0, 0};
      const bool has_border =
          AdjustWindowRectEx(&border, mini_style, FALSE, mini_ex_style) != FALSE;
      const int border_w = has_border ? border.right - border.left : 0;
      const int border_h = has_border ? border.bottom - border.top : 0;
      MONITORINFO saved_info{};
      saved_info.cbSize = sizeof(MONITORINFO);
      if (GetMonitorInfoW(
              MonitorFromRect(&saved_frame, MONITOR_DEFAULTTONEAREST),
              &saved_info)) {
        const RECT &saved_work = saved_info.rcWork;
        width = std::max(
            1,
            static_cast<int>(saved_frame.right - saved_frame.left) - border_w);
        width = std::min(
            width,
            static_cast<int>(saved_work.right - saved_work.left) - border_w);
        height = static_cast<int>(std::lround(width / mini_aspect_));
        const int max_height =
            static_cast<int>(saved_work.bottom - saved_work.top) - border_h;
        if (height > max_height) {
          height = max_height;
          width = static_cast<int>(std::lround(height * mini_aspect_));
        }
        // The client origin that puts the **frame** back exactly where it was;
        // the conversion below adds the border back. Clamping happens after the
        // conversion, on the frame, so the window can never hang past the work
        // area (and under the taskbar) by one border.
        left = static_cast<int>(saved_frame.left) - border.left;
        top = static_cast<int>(saved_frame.top) - border.top;
      }
    }

    SetWindowLongPtr(hwnd, GWL_STYLE, mini_style);
    SetWindowLongPtr(hwnd, GWL_EXSTYLE, mini_ex_style);
    // No caption to draw, but Windows 11 still paints its accent-coloured
    // 1 px (and slightly thicker on top) DWM border, which reads as a leftover
    // title strip and invites dragging the window by it. Remove it while the
    // mini-player is up and restore the default border on exit.
    const COLORREF no_border = DWMWA_COLOR_NONE;
    DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &no_border,
                          sizeof(no_border));
    // Windows 10 has no border-colour attribute; disabling DWM's non-client
    // rendering is the equivalent that removes the accent frame there.
    DWMNCRENDERINGPOLICY nc_policy = DWMNCRP_DISABLED;
    DwmSetWindowAttribute(hwnd, DWMWA_NCRENDERING_POLICY, &nc_policy,
                          sizeof(nc_policy));
    // **Client numbers → window rect.** `width`/`height` above describe the
    // picture; `WS_THICKFRAME`'s resize border is not part of it. Handing the
    // client size to `SetWindowPos` made the window a few pixels wider than the
    // target ratio, so the picture sat inside it with thin bars on two sides —
    // and because `EnforceMiniAspect` then preserves that (wrong) shape, the bars
    // survived every resize. `AdjustWindowRectEx` is what turns one into the
    // other; it also shifts the origin, so the visible frame lands where the
    // dock maths meant it to.
    {
      RECT adjusted{0, 0, width, height};
      const DWORD style = static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_STYLE));
      const DWORD ex_style =
          static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_EXSTYLE));
      if (AdjustWindowRectEx(&adjusted, style, FALSE, ex_style)) {
        // `adjusted` maps the client rect outward: its left/top are **negative**
        // (the sizing border sits outside the client). Adding them is what moves
        // the origin to the frame's corner; subtracting pushed the whole window
        // one border down and right on every entry, so a PiP re-entered from a
        // work-area corner landed flush over the taskbar instead of back on its
        // frame ("PiP уехал вниз", reported).
        left += adjusted.left;
        top += adjusted.top;
        width = adjusted.right - adjusted.left;
        height = adjusted.bottom - adjusted.top;
      }
    }
    // Clamp the **frame** — not the client — to the monitor's work area. The
    // client clamp let the frame hang one border past the edge, which is how a
    // restored PiP ended up overlapping the taskbar.
    {
      RECT frame = RectFrom(left, top, left + width, top + height);
      MONITORINFO info{};
      info.cbSize = sizeof(MONITORINFO);
      if (GetMonitorInfoW(
              MonitorFromRect(&frame, MONITOR_DEFAULTTONEAREST), &info)) {
        const RECT &work_area = info.rcWork;
        if (width > RectWidth(work_area)) width = RectWidth(work_area);
        if (height > RectHeight(work_area)) height = RectHeight(work_area);
        left = std::clamp<int>(left, work_area.left,
                               work_area.right - width);
        top = std::clamp<int>(top, work_area.top,
                              work_area.bottom - height);
      }
    }
    SetWindowPos(hwnd, HWND_TOPMOST, left, top, width, height,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    GetWindowRect(hwnd, &mini_applied_frame_);
    SetTaskbarTab(hwnd, false);
    native_window_mini_ = true;
    g_native_window_mini = true;
    // Fresh dock position: no edge is glued until the user drags it there.
    mini_snap_left_ = false;
    mini_snap_right_ = false;
    mini_snap_top_ = false;
    mini_snap_bottom_ = false;
    NotifyMiniPlacement();
    // PiP stays clean: the compact bar auto-hides under the usual timer and
    // comes back on mouse movement over the video. Paused playback keeps it
    // up (the timer logic already re-shows it), so the exit affordance is
    // always one move away. The previous pin state is restored on exit.
    mini_prev_pinned_ = native_controls_pinned_;
    native_controls_pinned_ = !g_native_control_state.playing;
    // Menus/info belong to the full bars; a small window has nowhere to put
    // them and no button to reopen them.
    g_native_control_state.open_menu = NativeMenuKind::kNone;
    g_native_control_state.info_open = false;
  } else {
    // Save the frame while the window is still the mini one: the restore below
    // re-applies the main-window frame, and a visit that ended without a drag
    // (snap applied at the previous gesture's end, then straight back to the
    // player) must still be remembered exactly as it stood.
    NotifyMiniPlacement();
    const bool restore_fullscreen = mini_return_fullscreen_;
    mini_return_fullscreen_ = false;
    SetWindowLongPtr(hwnd, GWL_STYLE, native_windowed_style_);
    SetWindowLongPtr(hwnd, GWL_EXSTYLE, native_windowed_ex_style_);
    const COLORREF default_border = DWMWA_COLOR_DEFAULT;
    DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &default_border,
                          sizeof(default_border));
    DWMNCRENDERINGPOLICY nc_policy = DWMNCRP_USEWINDOWSTYLE;
    DwmSetWindowAttribute(hwnd, DWMWA_NCRENDERING_POLICY, &nc_policy,
                          sizeof(nc_policy));
    SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
    SetTaskbarTab(hwnd, true);
    // SetWindowPlacement after a style round-trip came back with a
    // correctly-labelled but still compact window ("maximized" at PiP size), so
    // restore the captured frame explicitly; the placement call is the fallback
    // for the rare case the frame was not captured or its monitor is gone.
    bool restored = false;
    if (mini_restore_frame_valid_) {
      // A capture that equals the PiP frame is not a main-window frame; it
      // would restore the compact size. Fall through to the placement path.
      // Compared with a few pixels of slack: the frame `GetWindowRect` reports
      // and the one captured after `SetWindowPos` can differ by DWM rounding.
      const bool same_as_pip =
          abs((mini_restore_frame_.right - mini_restore_frame_.left) -
              (mini_applied_frame_.right - mini_applied_frame_.left)) <= 4 &&
          abs((mini_restore_frame_.bottom - mini_restore_frame_.top) -
              (mini_applied_frame_.bottom - mini_applied_frame_.top)) <= 4;
      if (!same_as_pip) {
        restored = ApplyFramePlacement(hwnd, mini_restore_frame_,
                                       mini_restore_maximized_);
      }
      mini_restore_frame_valid_ = false;
    }
    if (!restored) {
      // `SetWindowPlacement` alone is the call that left a "maximized at PiP
      // size" window after a style round-trip. Apply the placement's normal
      // rect explicitly and then the show command; this is only reached when
      // the captured frame was unusable or its monitor is gone.
      const RECT normal = native_windowed_placement_.rcNormalPosition;
      const int normal_width = normal.right - normal.left;
      const int normal_height = normal.bottom - normal.top;
      // ...and it can itself be the PiP frame: once a restore has landed at the
      // compact size (or a PiP-sized window was what the user entered from),
      // the next restore would faithfully reproduce it — the reported "coming
      // back from PiP gives a PiP-sized window again". A tiny frame is not a
      // main window, so fall back to the work area instead of trusting it.
      const bool normal_is_pip =
          normal_width <= 700 &&
          abs(normal_width -
              (mini_applied_frame_.right - mini_applied_frame_.left)) <= 4 &&
          abs(normal_height -
              (mini_applied_frame_.bottom - mini_applied_frame_.top)) <= 4;
      if (normal_is_pip) {
        HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO info{};
        info.cbSize = sizeof(MONITORINFO);
        if (GetMonitorInfo(monitor, &info)) {
          const RECT &work = info.rcWork;
          const int width = (work.right - work.left) * 7 / 10;
          const int height = (work.bottom - work.top) * 7 / 10;
          const int left = work.left + ((work.right - work.left) - width) / 2;
          const int top = work.top + ((work.bottom - work.top) - height) / 2;
          SetWindowPos(hwnd, nullptr, left, top, width, height,
                       SWP_NOZORDER | SWP_NOACTIVATE);
          restored = true;
        }
      }
      if (!restored) {
        SetWindowPos(hwnd, nullptr, normal.left, normal.top, normal_width,
                     normal_height, SWP_NOZORDER | SWP_NOACTIVATE);
        if (native_windowed_placement_.showCmd == SW_SHOWMAXIMIZED) {
          ShowWindow(hwnd, SW_SHOWMAXIMIZED);
        } else if (native_windowed_placement_.showCmd == SW_SHOWNORMAL) {
          ShowWindow(hwnd, SW_RESTORE);
        }
      }
    }
    native_window_mini_ = false;
    g_native_window_mini = false;
    mini_snap_left_ = false;
    mini_snap_right_ = false;
    mini_snap_top_ = false;
    mini_snap_bottom_ = false;
    native_controls_pinned_ = mini_prev_pinned_;
    // Returning to a fullscreen player has to re-enter fullscreen, not merely
    // restore the windowed rectangle the fullscreen capture saved.
    if (restore_fullscreen) {
      SetNativeWindowFullscreen(true);
    }
  }
  // Authoritative mode, because the mini-player can also be left by entering
  // fullscreen (F) rather than by the toggle; Dart's cached flag would otherwise
  // ask for the wrong direction on the next press.
  if (native_hdr_channel_) {
    native_hdr_channel_->InvokeMethod(
        "miniPlayerChanged",
        std::make_unique<flutter::EncodableValue>(native_window_mini_));
    // Entering PiP from fullscreen leaves fullscreen *natively* (above), and
    // nothing used to tell Dart: its cached flag stayed true, so the GDI bar
    // drew "leave fullscreen" on a windowed player and the next fullscreen
    // press asked for a direction that was already taken. Report the
    // authoritative flag alongside the mini one.
    native_hdr_channel_->InvokeMethod(
        "fullscreenChanged",
        std::make_unique<flutter::EncodableValue>(native_window_fullscreen_));
  }
  // The GDI controls overlay belongs to the native HWND surface. The embedded
  // (media_kit texture) path has its own Flutter overlay, so creating a native
  // one here would paint a second, state-less bar on top of it.
  if (native_video_surface_) {
    ResizeNativeVideoSurface();
    ScheduleNativeVideoRendererResync();
    RecreateNativeControls();
    ShowNativeControls(true);
    if (native_controls_pinned_ || !g_native_control_state.playing) {
      KillTimer(hwnd, kNativeControlsHideTimer);
    } else {
      ScheduleNativeControlsHide();
    }
  } else {
    DestroyNativeControls();
  }
  // Either direction changes the style (`WS_POPUP` in, overlapped back out), so
  // the cached fullscreen state is re-read here rather than trusted: a push that
  // arrived while still mini would otherwise leave `fullscreen = true` on a
  // restored window, drawing "leave fullscreen" for the rest of the session.
  SyncFullscreenCache();
}

// Starts the mini-player's own drag: capture the mouse on the root window,
// remember where inside the frame it was pressed, and let MessageHandler's
// mini_dragging_ branch move the frame on WM_MOUSEMOVE. Avoids the system
// caption move loop, whose Aero Snap resized this frameless window at the
// screen edges.
// Hands the current PiP frame to Dart, which owns the keychain. Sent on entry
// and after every drag/resize gesture, so a quit from PiP still has the latest
// frame even though the process never reaches a normal window save.
void FlutterWindow::NotifyMiniPlacement() {
  if (!native_hdr_channel_ || !native_window_mini_) {
    return;
  }
  HWND hwnd = GetHandle();
  RECT frame{};
  if (!hwnd || !GetWindowRect(hwnd, &frame)) {
    return;
  }
  flutter::EncodableMap args;
  args[flutter::EncodableValue("x")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.left));
  args[flutter::EncodableValue("y")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.top));
  args[flutter::EncodableValue("width")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.right - frame.left));
  args[flutter::EncodableValue("height")] =
      flutter::EncodableValue(static_cast<int64_t>(frame.bottom - frame.top));
  native_hdr_channel_->InvokeMethod(
      "miniPlacementChanged",
      std::make_unique<flutter::EncodableValue>(args));
}

void FlutterWindow::StartMiniPlayerDrag() {
  HWND hwnd = GetHandle();
  if (!hwnd || !native_window_mini_ || mini_dragging_) {
    return;
  }
  POINT point{};
  RECT frame{};
  if (!GetCursorPos(&point) || !GetWindowRect(hwnd, &frame)) {
    return;
  }
  mini_drag_offset_.x = point.x - frame.left;
  mini_drag_offset_.y = point.y - frame.top;
  mini_dragging_ = true;
  SetCapture(hwnd);
}

void FlutterWindow::RegisterClockChannel() {
  clock_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kClockChannel,
          &flutter::StandardMethodCodec::GetInstance());

  clock_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue> &call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "locale") {
          result->Success(flutter::EncodableValue(ClockFormatMap()));
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::RegisterNativeHdrPlayerChannel() {
  native_hdr_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kNativeHdrPlayerChannel,
          &flutter::StandardMethodCodec::GetInstance());

  native_hdr_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "createSurface") {
          SetNativeVideoSurfaceInsets(
              EncodableIntArg(call.arguments(), "topInset", 0),
              EncodableIntArg(call.arguments(), "bottomInset", 0));
          // A new session must not inherit the previous route's chrome: every
          // field here is pushed by Dart *after* the surface exists, and until
          // that first push the overlay would otherwise paint the last film's
          // title, synopsis and scrubber over a live channel (reported exactly
          // like that, with the live banner mixed into VOD controls).
          g_native_control_state = NativeControlState{};
          native_controls_region_dirty_ = true;
          HWND surface = CreateNativeVideoSurface();
          if (!surface) {
            result->Error("surface_unavailable",
                          "Could not create native video surface");
            return;
          }
          result->Success(flutter::EncodableValue(
              static_cast<int64_t>(reinterpret_cast<intptr_t>(surface))));
          return;
        }

        if (call.method_name() == "destroySurface") {
          ResetZapBanner();
          // A drag can outlive the route when the player closes mid-gesture (the
          // guide handover does exactly that): the capture is on this window and
          // `mini_dragging_` would make every later press a no-op — the
          // "dragging stopped working" report. The route is going away, so the
          // gesture goes with it.
          if (mini_dragging_) {
            mini_dragging_ = false;
            if (GetCapture() == GetHandle()) {
              ReleaseCapture();
            }
          }
          // Nothing of this route may outlive it: a hidden overlay window that
          // keeps its state shows the old film's chrome the moment any later
          // push repaints it.
          g_native_control_state = NativeControlState{};
          native_controls_region_dirty_ = true;
          DestroyNativeControls();
          if (native_video_surface_) {
            ShowWindow(native_video_surface_, SW_HIDE);
          }
          DestroyNativeVideoSurface();
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "hideSurface") {
          ShowNativeControls(false);
          if (native_video_surface_) {
            ShowWindow(native_video_surface_, SW_HIDE);
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "recordWindowedState") {
          // Dart calls this *before* media_kit's EnterNativeFullscreen puts the
          // window into embedded fullscreen (the SDR preview→fullscreen handoff
          // runs on the embedded texture). The runner cannot see media_kit's
          // saved pre-fullscreen rect, so without this it would have to restore
          // the window to windowed to learn it — a visible flash on the first
          // SDR→HDR switch. Record the genuine windowed placement now; when the
          // native surface later takes over an already-fullscreen window,
          // SetNativeWindowFullscreen(true) hits the actual==target shortcut and
          // the recorded placement simply stays put. Only record while the
          // window really is windowed, so a stray call cannot stash a
          // fullscreen rect as the windowed placement.
          HWND record_hwnd = GetHandle();
          if (record_hwnd) {
            const LONG_PTR record_style =
                GetWindowLongPtr(record_hwnd, GWL_STYLE);
            if ((record_style & WS_OVERLAPPEDWINDOW) == WS_OVERLAPPEDWINDOW) {
              native_windowed_style_ = record_style;
              native_windowed_ex_style_ =
                  GetWindowLongPtr(record_hwnd, GWL_EXSTYLE);
              native_windowed_placement_.length = sizeof(WINDOWPLACEMENT);
              GetWindowPlacement(record_hwnd, &native_windowed_placement_);
            }
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "prepareExit") {
          ResetZapBanner();
          // The route is leaving: blank the state with it. `prepareExit` hides
          // the overlay rather than destroying the surface, so a later push from
          // *another* route (a live zap banner, say) could repaint this one's
          // title, synopsis and scrubber over the new picture.
          g_native_control_state = NativeControlState{};
          native_controls_region_dirty_ = true;
          SetNativeWindowFullscreen(false);
          SetNativeWindowMiniPlayer(false);
          // Drop any capture a native window still holds (slider drag / zap
          // hold) before its windows go away: a capture on a native child keeps
          // steering mouse input away from the Flutter view. `IsChild` only
          // checks direct children, so walk the parent chain instead - mpv's VO
          // window is a grandchild of the top-level window.
          g_native_zap_hold.mouse_down = false;
          g_native_zap_hold.mouse_opened = false;
          if (HWND capture = GetCapture(); capture != nullptr) {
            for (HWND ancestor = capture; ancestor != nullptr;
                 ancestor = GetParent(ancestor)) {
              if (ancestor == GetHandle()) {
                ReleaseCapture();
                break;
              }
            }
          }
          DestroyNativeControls();
          // Keep the surface window for the next native open (hiding it is
          // enough to stop it taking input); destroying it while mpv's VO child
          // window belongs to the render thread can leave the other window in a
          // state that later window positioning calls trip over.
          if (native_video_surface_) {
            ShowWindow(native_video_surface_, SW_HIDE);
          }
          // Native playback kept keyboard focus on the video surface; hand it
          // back to the Flutter view or F10/MENU and the D-pad stay dead until
          // the user clicks a Flutter control.
          if (flutter_controller_ && flutter_controller_->view()) {
            HWND flutter_view = flutter_controller_->view()->GetNativeWindow();
            if (GetForegroundWindow() != GetHandle()) {
              SetForegroundWindow(GetHandle());
            }
            SetFocus(flutter_view);
          }
          g_native_control_state.open_menu = NativeMenuKind::kNone;
          g_native_control_state.info_open = false;
          g_native_menu_scroll_offset = 0;
          g_native_video_cursor_visible = true;
          SetCursor(LoadCursor(nullptr, IDC_ARROW));
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setCursorVisible") {
          bool visible = true;
          const auto *args = call.arguments();
          if (args && std::holds_alternative<bool>(*args)) {
            visible = std::get<bool>(*args);
          }
          g_native_video_cursor_visible = visible;
          SetCursor(visible ? LoadCursor(nullptr, IDC_ARROW) : nullptr);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setControlState") {
          UpdateNativeControlState(call.arguments());
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setZapBanner") {
          UpdateZapBanner(call.arguments());
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setZapModes") {
          UpdateNativeZapModes(call.arguments());
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setQuickList") {
          UpdateQuickList(call.arguments());
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "showControls") {
          bool visible = true;
          bool schedule_hide = true;
          const auto *args = call.arguments();
          if (args && std::holds_alternative<bool>(*args)) {
            visible = std::get<bool>(*args);
          } else if (args &&
                     std::holds_alternative<flutter::EncodableMap>(*args)) {
            visible = EncodableBoolArg(args, "visible", visible);
            schedule_hide =
                EncodableBoolArg(args, "scheduleHide", schedule_hide);
          }
          // A late push from a route that has already exited must not touch
          // focus/cursor of the Flutter window the user is back on.
          if (!native_video_surface_ ||
              !IsWindowVisible(native_video_surface_)) {
            result->Success(flutter::EncodableValue(true));
            return;
          }
          ShowNativeControls(visible);
          if (visible && schedule_hide) {
            ScheduleNativeControlsHide();
          } else {
            KillTimer(GetHandle(), kNativeControlsHideTimer);
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setFullscreen") {
          bool fullscreen = false;
          bool pin_controls = !g_native_control_state.playing;
          const auto *args = call.arguments();
          if (args && std::holds_alternative<bool>(*args)) {
            fullscreen = std::get<bool>(*args);
          } else if (args &&
                     std::holds_alternative<flutter::EncodableMap>(*args)) {
            fullscreen = EncodableBoolArg(args, "fullscreen", fullscreen);
            pin_controls = EncodableBoolArg(args, "pinControls", pin_controls);
          }
          native_controls_pinned_ = pin_controls;
          SetNativeWindowFullscreen(fullscreen);
          ShowNativeControls(true);
          if (native_controls_pinned_) {
            KillTimer(GetHandle(), kNativeControlsHideTimer);
          }
          result->Success(flutter::EncodableValue(native_window_fullscreen_));
          return;
        }

        if (call.method_name() == "setInsets") {
          SetNativeVideoSurfaceInsets(
              EncodableIntArg(call.arguments(), "topInset", 0),
              EncodableIntArg(call.arguments(), "bottomInset", 0));
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "isFullscreen") {
          result->Success(flutter::EncodableValue(native_window_fullscreen_));
          return;
        }

        if (call.method_name() == "setMiniPlayer") {
          bool mini = false;
          const auto *args = call.arguments();
          mini_has_pending_frame_ = false;
          if (args && std::holds_alternative<bool>(*args)) {
            mini = std::get<bool>(*args);
          } else if (args &&
                     std::holds_alternative<flutter::EncodableMap>(*args)) {
            mini = EncodableBoolArg(args, "mini", mini);
            // The picture's display aspect, computed by Dart from mpv (already
            // PAR-corrected). Used for the compact window's shape unless a fixed
            // 16:9 / 4:3 mode says otherwise — see SetNativeWindowMiniPlayer.
            if (mini) {
              const auto aspect_it =
                  std::get<flutter::EncodableMap>(*args).find(
                      flutter::EncodableValue("aspect"));
              if (aspect_it != std::get<flutter::EncodableMap>(*args).end()) {
                double aspect = 0.0;
                if (std::holds_alternative<double>(aspect_it->second)) {
                  aspect = std::get<double>(aspect_it->second);
                } else if (std::holds_alternative<int32_t>(aspect_it->second)) {
                  aspect = std::get<int32_t>(aspect_it->second);
                } else if (std::holds_alternative<int64_t>(aspect_it->second)) {
                  aspect = static_cast<double>(
                      std::get<int64_t>(aspect_it->second));
                }
                if (aspect >= 1.0 && aspect <= 3.0) {
                  mini_aspect_ = aspect;
                  mini_aspect_from_dart_ = true;
                }
              }
            }
            // Optional remembered PiP frame from Dart (`x,y,width,height`).
            if (mini && EncodableHasKey(args, "width") &&
                EncodableHasKey(args, "height")) {
              const int x = EncodableIntArg(args, "x", 0);
              const int y = EncodableIntArg(args, "y", 0);
              const int width = EncodableIntArg(args, "width", 0);
              const int height = EncodableIntArg(args, "height", 0);
              if (width >= 160 && height >= 90) {
                mini_pending_frame_ = RECT{x, y, x + width, y + height};
                mini_has_pending_frame_ = true;
              }
            }
          }
          SetNativeWindowMiniPlayer(mini);
          result->Success(flutter::EncodableValue(native_window_mini_));
          return;
        }

        if (call.method_name() == "debugCounters") {
          flutter::EncodableMap counters;
#ifndef NDEBUG
          counters[flutter::EncodableValue("windowsSurfaces")] =
              flutter::EncodableValue(g_debug_surface_count);
          counters[flutter::EncodableValue("windowsOverlays")] =
              flutter::EncodableValue(g_debug_overlay_count);
          counters[flutter::EncodableValue("windowsOverlayDibs")] =
              flutter::EncodableValue(g_debug_overlay_dib_count);
#endif
          result->Success(flutter::EncodableValue(counters));
          return;
        }

        if (call.method_name() == "setCloseToTray") {
          bool close_to_tray = true;
          const auto *args = call.arguments();
          if (args && std::holds_alternative<bool>(*args)) {
            close_to_tray = std::get<bool>(*args);
          }
          close_to_tray_ = close_to_tray;
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "closeWindow") {
          // The embedded (Flutter) mini bar's Close: the ordinary close path,
          // so `close_to_tray_` still decides between hide and quit.
          PostMessage(GetHandle(), WM_CLOSE, 0, 0);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "beginWindowDrag") {
          // The embedded mini-player has no native video surface to start the
          // drag from, so Flutter asks here when its drag layer is pressed.
          StartMiniPlayerDrag();
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "hideToTray") {
          HideToTray();
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "restoreWindow") {
          RestoreFromTray();
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "exitApp") {
          // An explicit in-app quit must not be intercepted by the close-to-tray
          // policy: force the real close path.
          force_quit_ = true;
          PostMessage(GetHandle(), WM_CLOSE, 0, 0);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "setAlwaysOnTop") {
          bool on = false;
          const auto *args = call.arguments();
          if (args && std::holds_alternative<bool>(*args)) {
            on = std::get<bool>(*args);
          }
          // Defer the SetWindowPos call out of the platform-channel dispatch:
          // see kApplyAlwaysOnTopMessage.
          if (HWND hwnd = GetHandle()) {
            PostMessage(hwnd, kApplyAlwaysOnTopMessage, on ? 1 : 0, 0);
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (call.method_name() == "getWindowPlacement") {
          result->Success(flutter::EncodableValue(CurrentWindowPlacement()));
          return;
        }

        if (call.method_name() == "setWindowPlacement") {
          bool applied = false;
          const auto* args = call.arguments();
          if (args && std::holds_alternative<flutter::EncodableMap>(*args)) {
            applied =
                ApplyWindowPlacement(std::get<flutter::EncodableMap>(*args));
          }
          // A refusal is an answer, not an error: the caller keeps the runner's
          // own startup placement, and there is nothing for Dart to recover.
          result->Success(flutter::EncodableValue(applied));
          return;
        }

        result->NotImplemented();
      });
}

void FlutterWindow::RegisterTrayChannel() {
  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kTrayChannel,
          &flutter::StandardMethodCodec::GetInstance());
}

