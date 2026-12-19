# TV / remote navigation — full detail

The app targets Android TV (the same APK as the phone, per-ABI or universal) and must be fully
D-pad-navigable, not just touch/mouse. This doc records the full design, its invariants, and the failure history that
produced them. The compact rules live in CLAUDE.md; read this before changing any focus or
navigation code.

## Core widgets

- **Lists/grids** use `FocusableCard` (`lib/widgets/focusable_card.dart`): a
  `FocusableActionDetector` tile that shows an accent focus ring, activates on OK/Enter/Select
  (`ActivateIntent`), and scrolls itself into view on focus. First item gets `autofocus`.
  **The ring paints from `hasFocus`, not `onShowFocusHighlight`** — the latter is gated on
  `FocusManager.highlightMode == traditional`, which starts as `touch` on Android, so a cold start
  into the Movies tab drew *no* ring on the autofocused tile until some key was pressed, and any
  TV box whose remote emits pointer events never got one at all. (The live tab was always immune
  because its cursor is drawn from `hasFocus`; this brings the card in line.) Tapping never
  focuses a card — the inner `InkWell` sets `canRequestFocus: false` — so touch interaction
  produces no rings. An explicit `autofocus: true` **does** now ring on a phone (the first media
  tile, the first Legal link): deliberate, and the same resting-cursor behaviour the live list
  has always had on touch.
  **The ring is a `foregroundDecoration`, and the box's own border is a fixed-width transparent
  spacer (`kFocusableCardBorderWidth`).** A `BoxDecoration`'s border is what insets a
  `Container`'s child, so the old `Border.all(width: _focused ? 2 : 1)` on `decoration` meant
  focusing a card narrowed its whole subtree by 2 logical px — through ~7 interpolated fractional
  widths, since the `AnimatedContainer` lerps it over 120 ms. Harmless for text; expensive for
  artwork. A poster sized from its own constraints feeds that width to `imageCacheSize`, and
  `memCacheWidth` is part of the `ResizeImage` cache key: every frame of the animation minted a
  fresh key, i.e. a cache miss, an asynchronous re-resolve and a re-decode with the `placeholder`
  on screen. Walking the media grid therefore made each poster visibly reload on the way in *and*
  on the way out, for artwork that had been decoded seconds earlier — reported as "posters
  refresh when hovered over", and not TV-specific (keyboard traversal on desktop does the same
  thing). Painting the ring over the child instead leaves the layout identical in both states.
  Grids that reserve the border in their own arithmetic (`MediaGridMetrics.tileBorder`) take the
  constant from the widget rather than restating it — the two drifting apart is what previously
  overflowed a focused tile by ~1.6 px. Keep any future focus affordance out of the layout:
  scale, paint and colour are free; anything that changes constraints is not.
  **Exception: the two live-tab lists and the EPG grid.** They are *selection models* (one focus
  node + a selected index; rows aren't focusable) — see below. Reach for `FocusableCard` for
  short, fixed sets (media grid, sources, sheets); reach for a selection model when it's a long
  lazy list a D-pad has to walk, because per-row focus in a lazy `ListView` cannot focus an
  unbuilt row.
- **Text inputs** use `TvTextField` (`lib/widgets/tv_text_field.dart`) — never a bare `TextField`
  on a TV-facing screen. A plain `TextField` traps D-pad focus (its editor eats the arrow keys).
  `TvTextField` is an **"OK to edit" cell**: in traversal it's one focusable stop the D-pad passes
  over; OK/Select (or tap) enters edit mode (the inner field — `ExcludeFocus`'d +
  `IgnorePointer`'d until then — takes focus and the keyboard opens); the IME action or **Back**
  (via `PopScope`, *not* `BackButtonListener`, which needs a `Router` this app doesn't have) exits
  edit and returns focus to the cell. Applied to the channel search box and every
  `sources_screen` credential/config field. It also takes an optional **`errorText`**, rendered
  below the field in `AppColors.danger` and tinting the cell's own border to match — the focused
  /editing accent ring still wins, so validation never fights the focus indicator. That exists so
  add/edit-source validation reports *at* the field instead of in a `SnackBar` at the far edge of
  the screen, which on a TV is nowhere near where the user is looking. Callers own when to set and
  clear it; it does not gate submission. **The mask follows the field, not the cell's position**:
  `didUpdateWidget` re-syncs `_obscured` from `widget.obscureText`, and the source editor keys its
  fields by spec key. Without both, switching the source kind (Stalker → Xtream) rebuilt the field
  list at the same positions and Username inherited MAC's `_obscured = true` — dots with no
  show/hide toggle, because the toggle reads `widget.obscureText` while the text read the stale
  state (`tv_text_field_test.dart` pins it). Implementation notes: its prefix/suffix icons live
  *outside* the `InputDecoration` in a manually centered Row, and the field uses a collapsed
  `InputDecoration` with **every border slot explicitly `InputBorder.none`** — not the
  `InputDecoration.collapsed` constructor, whose null border slots get filled from the theme's
  `OutlineInputBorder`s by `applyDefaults` and painted a second box inside the cell. The geometry
  and the no-inner-border invariant are pinned by platform-parameterized tests
  (`test/tv_text_field_test.dart`, which also guards that it builds under a plain `Navigator` —
  the regression that caught the `BackButtonListener`/`Router` crash).
  A **clear (×) affordance** (`showClear` + `onClear`) renders as its own **always-focusable
  sibling stop** outside the edit barrier — the same pattern as the password show/hide toggle,
  and for the same reason: anything inside the barrier (a `suffixIcon`) can never be a D-pad
  target, because entering edit mode hands focus to the editor which eats the arrows. Right from
  the cell reaches it while text is present; OK runs `onClear` and parks focus back on the cell
  (the button disappears once the text empties); Back from it is the exit prompt like anywhere
  else on the screen, and Left returns to the cell.
- **The same "always focusable when focused" model** governs the player's sliders (see
  docs/player.md) — Left/Right changes the value while the slider holds focus.
- **A control that removes itself must hand focus on first.** `TvTextField`'s clear (×) above does
  it (`onClear` parks focus on the cell before the button disappears); so does the player overlay's
  "Go to live", which vanishes the moment the reload reaches the live edge and used to take the
  D-pad with it — no focused node was left in the overlay, so no arrow key did anything until Back
  tore the player down (docs/player.md, "hands focus to play/pause before it disappears"). Any new
  *contextual* control — one whose visibility depends on state the control itself changes — owes the
  same treatment.
- **A screen reached after a native player must re-claim its cursor.** A native fullscreen
  player is a second Activity; on some TV boxes the return leaves the Flutter route's focus on the
  channel list underneath, while the screen that the user opens next (Sources) is drawn with no
  cursor of its own. Left/Right then move the hidden list and read as dead. Sources now re-claims
  its first card once the data is loaded, again on `resumed` while that route is current, and its
  Left/Right chain falls back to normal traversal when the primary focus is not one of the card's
  action nodes. This is the same "restart fixes it" family as the post-player black screen: prefer
  re-claiming focus over asking the user to relaunch.

- **Content-kind selector** (`channel_list_chrome.dart` `ChannelContentTabs`) is a focusable chip
  strip (not
  `SegmentedButton`), the natural top of the focus order — reached by Up or the Back ladder. The
  chips deliberately **don't** autofocus, so on entry focus lands in the content (the first
  channel / grid tile, so OK plays immediately) rather than being stranded on the strip by the
  load-time autofocus race. AppBar actions and the body are each wrapped in a
  `FocusTraversalGroup` so D-pad arrows stay within the body instead of jumping sideways into the
  app bar (Flutter's directional traversal is geometry-based).

  **Sections can be hidden per source, and the row disappears when one is left.** The switches live in
  **Source settings → Sections** and write the source's own `settings['hiddenSections']`, so a
  provider without films does not force an empty Movies tab on every other source and the choice
  travels with the profile it belongs to. `SourceConfig.providedSections` limits the list to what the
  **kind** can offer at all — an M3U playlist gives Live and Movies (our parser never builds a series
  catalogue from one), Xtream/Stalker/demo give all three — so an M3U source is never offered a Series
  switch it could not honour. The model guards itself: `visibleSections` reads "all hidden" back as
  everything the source provides, and the source screen refuses to turn the last one off (with a
  snackbar). `ChannelListScreen` derives its tabs from `widget.config.visibleSections`, follows a
  change in `didUpdateWidget` (the choice is edited on a pushed route), and **does not draw
  `ChannelContentTabs` at all when only one is visible** — a single chip would only restate what is
  already on screen. With Live hidden the screen also skips the live catalogue load, the EPG
  refreshers and the preview pane; `_focusTabs` then hands Up to the AppBar instead.
  The retired device-wide key (`app_visible_content_tabs`, until 1.0.6) is deleted at boot and its
  value is deliberately **not** copied onto the sources: copying it would give every source the same
  choice, which is exactly what per-source settings exist to avoid.

**Settings are one key away, not a scroll away.** The avatar menu lives in the AppBar, and the
D-pad reaches the AppBar only after walking to the top of the channel list — a long scroll for a
control used once a session, reported from a television. `ChannelListScreen` therefore binds the
remote's **MENU** key (`LogicalKeyboardKey.contextMenu`) and **F10** to the same menu, from anywhere
in the screen and in every section: `_openProfileMenuFromShortcut` calls `showProfileMenu`, which
builds its entries from the avatar's own list (`_profileMenuItems` in `profile_avatar.dart`), so the
shortcut cannot drift from the button, and anchors under the avatar's corner. Nothing is claimed
while a route is pushed (the focus is not in this screen then), and an empty menu is a no-op.

## The live tab selection model

The live tab is a selection model (`live_focus_coordinator.dart`) — the same pattern the TV guide
uses, and for the same reason. The channel list and the category sidebar each have exactly **one**
focus node (`live.channels` / `live.categories`) and a **selected index**; rows are *not* focus
targets (they stay tappable for touch), and the coordinator drives the scroll itself with exact
arithmetic. The category sidebar keeps a uniform `itemExtent` (`kCategoryRowExtent` 48, with the
2 px visual gap drawn *inside* it). The **channel list is per-row**: `kChannelRowExtentWithEpg` 112
when the row draws now/next, `kChannelRowExtentPlain` 72 when it has no programme — the list takes
its extents from `LiveRowLayout` (`itemExtentBuilder`) and the coordinator reveals from the same
object's prefix sums, so a catalog whose guide covers a handful of channels no longer holds every
row at 112 px with an empty band. `LiveLayoutMetrics` reduces both heights within guarded
minimums on short wide viewports and on Android TV; the coordinator receives the same computed
values the rows are built with, so index→offset cannot drift from the rendered list.

Because `_reveal` scrolls a row against `position.viewportDimension`, the **viewport itself** has to
exclude the system-bar insets, or a revealed row lands underneath the bar. That is why the channel
list screen's body is wrapped in `SafeArea(top: false)` rather than the list carrying bottom
padding: `SafeArea` shrinks the body's constraints, so every existing index→offset calculation stays
correct with no arithmetic change. Padding the list would have left `viewportDimension` including
the covered strip. Android TV reports zero insets, so this is a no-op there; it matters on phones
under edge-to-edge (targetSdk 35+), where in **landscape** the bar is a *side* inset, not a bottom
one. The same reasoning puts the EPG grid's `SafeArea` outside its `LayoutBuilder`, since the
timeline width is derived from those constraints too.

**`MediaQuery`'s window width is the sole wide/narrow authority for the live tab — never the
SafeArea-shrunk body constraints.** `ChannelListScreen._isWide()` (`MediaQuery.sizeOf(context).width
>= kWideLayoutMinWidth`) is what the coordinator takes as its `isWide` callback (deciding where Up
escapes to and whether Left/Back reach the sidebar) and what the Back ladder's `wideLive` reads
(`_handleRootBack`); `live_tab_view.dart`'s own wide/narrow branch and `LiveLayoutMetrics.forSize`
read the same window size. This used to be a `LayoutBuilder` reading `constraints.maxWidth` — the
body's *own* width, which `SafeArea` shrinks by the left/right system-bar and cutout insets in
Android landscape — instead. **A real shipping bug on tablets with a landscape nav bar**: a window
just over `kWideLayoutMinWidth` rendered the phone layout from `constraints.maxWidth` while every
other branch, reading the unshrunk window width, still believed it was wide. That band was a dead
zone — no preview panel and no long-press sheet, so the preview was unreachable, a tap started an
audible preview with nothing on screen to show it, and, worst, **the Back ladder stalled forever at
rung 2**: `focusCategories()` requested focus on a sidebar node the mismatched layout had never
built, and Flutter's `FocusNode.requestFocus` silently no-ops on a node that isn't attached to the
tree — no exception, no fallback, just a Back press that does nothing. Keep every future
wide/narrow branch in the live tab reading `MediaQuery`'s window size, never a `LayoutBuilder`'s
post-`SafeArea` constraints.

The selection model replaced a per-row-focus
design that kept producing bugs: an off-screen row in a lazy `ListView` has no context, so
`requestFocus` silently no-ops, which forced a *jump-scroll → post-frame requestFocus → re-assert
retry* pipeline that key auto-repeat outran, that geometry traversal leaked out of, and that stale
re-asserts fought. Selecting row N is now a synchronous integer assignment that cannot fail or
race.

The coordinator also retains the selected channel's stable id. After an async
refresh inserts, removes, or reorders rows, it reconciles the numeric cursor to
that id before repainting; if the channel disappeared it clamps to the nearest
valid index. An explicit search resets to the first result, and a category change
does too **only when the new view cannot show the channel the cursor was on** —
a channel listed in both views keeps the cursor (see `focusChannelsFromCategory`:
carried channel, else the row that category was left on, else the top of the new
list).

Wide-layout geometry is platform-, height- and **text-scale**-aware. Android TV images can expose
either a 960×540 or 1920×1080 logical viewport on a 4K panel, so logical height alone cannot
identify the required density. Android wide layouts use a compact 0.625 geometry scale, with 56/88
px live rows and a 120 px preview. Other platforms scale from 0.75–1.0 when their viewport is
short — and **"short" is not a wide-layout privilege**: an 800×360 landscape phone is short for
the same reason a 1280×600 desktop window is, and at full density it fitted two channel rows, so
narrow layouts below `kShortViewportMaxHeight` scale too. Phone *portrait* (tall and narrow)
retains the normal scale. Category rows retain a 40 px D-pad target.

`MediaQuery` text scaling **feeds the extents** (clamped at `kMaxLiveTextScale`) rather than being
ignored. It has to: the tall EPG row had ~1.10× headroom and the compact 88 px row ~3% at default
scale, while Android's first font step is already 1.15 and iOS reaches 1.35. The scaler must be
read at
**both** `LiveLayoutMetrics.forSize` call sites (`live_tab_view.dart` and
`ChannelListScreen._liveChannelRowExtent`/`_liveCategoryRowExtent`), because the selection model
scrolls by `index * extent` — if the view lays out one extent while the coordinator scrolls by
another, every D-pad move drifts. **Predicting text height is a hint, never the guarantee.** `_epgRowContentHeight` only decides
*when the "Next" line is dropped*; the row's text `Column` sits in `ClipRect` → `OverflowBox`, so
an unbounded main axis makes a `RenderFlex` overflow structurally impossible whatever the estimate
says. That split exists because the estimate was wrong three times running: the bundled Inter lays
out at **~1.41**, not the ~1.21 an earlier comment claimed, *and* the engine rounds each line's
ascent and descent to whole logical pixels on top of that — ~4.3 px per four-line row, which no
amount of chrome tuning was going to close. `test/layout_overflow_test.dart` pins it with the real
font loaded, because `flutter_test`'s default font makes every line exactly `1.0 × fontSize` and
hides the whole class of bug. The channel logo is sized from the **plain** row
(`LiveLayoutMetrics.logoSize`) — one badge for every row, because sizing it from the row it sits in
made it jump the moment a source's guide arrived (and back for channels the guide has nothing
for), which read as the list resizing itself — and it is bounded so it can never be what overflows.

A channel with no logo gets a **number badge** in that tile, and it has to behave like the artwork
it replaces: the number is arbitrary width, so it is laid out as one line (`maxLines: 1`) inside a
`FittedBox(scaleDown)` at a font size proportional to the tile. As ordinary text it both *wrapped*
— a four-digit number printing as `123` over `4` inside a 36 px tile — and sat at body size, so it
read as a stray caption rather than as the logo's place. A badge's glyph is scaled at paint time, so
a test that reads `getSize` sees the unwrapped text and must read `getRect` to see what the user
sees; `live_tab_layout_test.dart` pins both the one-line fit and the glyph-to-tile ratio.

`LiveTabView.build` asserts the two agree; the assert is what
caught `live_tab_layout_test.dart` hard-coding the base constants while the view scaled them.
Relatedly, the "drop the *Next* line" test is a **content-height** comparison, not
`extent < kChannelRowExtentWithEpg` — the latter fired on any scaling at all, so a 700 px-tall
desktop window dropped the line with ~19 px to spare.

Movie/series grids are **not** part of the platform fork any more. One continuous ladder divides
the viewport width by `kMediaPosterTargetWidth`, clamped 3–16 columns, so a poster stays in a
~176–230 px band from a 600 px window to a 4K panel. It reproduces the Android-TV counts the fork
existed to produce (960 → 5, 1920 → 10) and desktop's 1280 → 6 exactly, so the fork bought nothing
but divergence — an Android tablet used to show 7 columns where an iPad of the same width showed
6. Only the tighter gutters survive, keyed off viewport size rather than the platform. The
grid/list switch is two-dimensional (`kMediaGridMinWidth` × `kMediaGridMinHeight`) so a tablet in
portrait no longer flips to a list while its own landscape shows a grid. Metric regressions pin
both Android TV viewport forms, the ladder's reproduction of the old column counts, and the
tile-width band.

- **The cross-source Favorites view adds no navigation surface.** "Favorites · All sources" is an
  ordinary entry in the category list, so it costs the Back ladder nothing — no new rung, no new
  focus node, and the channel list stays the same selection model (its rows carry a guide of their
  own, so a foreign row with a programme takes the taller row and one without stays compact —
  decided per row by the same `LiveRowLayout` the rest of the list uses, reading `epgFor`). That
  was the reason for preferring it over a dedicated screen, which would have duplicated the list,
  preview pane, EPG strip and D-pad model. It also behaves like one: OK previews and a second OK
  goes fullscreen, exactly as anywhere else — the preview simply resolves through the row's own
  source (CLAUDE.md, cross-source favorites). What makes that safe is that the preview is
  identified by `(sourceId, channelId)`, never the id alone; on a remote the symptom of getting
  that wrong would be a second OK opening a different channel than the one on screen.
  Its rows carry a **source chip inline with the channel
  name** rather than on a line of their own: a shared line is what keeps the chip from changing the
  row's height class (with or without EPG), so a foreign row stays comparable to a local one. The
  chip's font stays below the title's so the line height — and therefore the extent — is still set
  by the title alone, and `layout_overflow_test.dart` sweeps it with real font metrics at text
  scales up to 2.0.

- **The preview picture is a play target through one pointer gesture.** With nothing running the
  panel shows the selected channel's logo, and a **single click** there is the pointer's "preview
  this" — it runs the same `onActivate` (`onPlayChannel`) a *row* tap does, so the deliberate-preview
  reconciliation applies unchanged and a preview still resolving is not superseded. With a preview
  actually running the **same single click** goes fullscreen — the second activation OK/Select runs
  on the row, and exactly what the hint beneath the panel promises ("… again for fullscreen"). There
  is deliberately **no double-click rung**: the hint always described one gesture, and a double-click
  that a two-single-click user could not discover was the mismatch. The detector is
  **`HitTestBehavior.opaque`**, and that is load-bearing rather than tidy: the running video inside
  the panel is deliberately wrapped in `IgnorePointer` (the panel's own controls live on top of it),
  so under the default `deferToChild` there is nothing at the middle of the picture for the gesture to
  hit and the click vanishes into the background. The panel's own rect answers for the picture, and
  `previewSurfaceKey` names it so a test can aim at it — pointing a finder at the video would only
  ever warn, since that is the one widget in there that is guaranteed not to be a tap target.
  Pinned by the `preview picture as a play target` group in `test/live_tab_layout_test.dart`.
- **Movement rules (deliberately asymmetric).** **Down wraps** at the end of the channel list and
  of the category list — the *only* infinite motion in the tab. **Up never wraps**: at the first
  row it **escapes upward** — categories → the search box; channels → the preview controls
  (`live.preview.favorite`/`catchup`), or the search box on a phone (no preview panel). The old
  design wrapped Up in the sidebar too, so the only ways out were Right or Back — that is what
  left users **"stuck in the categories"**. **Right** first enters the selected channel row's
  favorite star (the intra-row action cursor, below) before being consumed; **Left** peels the
  star column back to the row body before crossing to the sidebar. Beyond that Left/Right cross
  between the panes, and every arrow is consumed, so Flutter's geometry traversal never runs
  inside the live body. Pinned by `test/live_focus_coordinator_test.dart` (pure index logic) and
  `test/channel_list_focus_test.dart` (real key events).
- **Up from the search box has two ceilings, because the tab row is conditional.** With two or
  three sections the row is drawn and Up lands on the current tab. With **one** section left the row
  is not drawn at all, so Up goes to the AppBar's action row instead (`_appBarFocusNode`, carried by
  the Sources action, or Diagnostics when no Sources action is wired) — it used to go nowhere, which
  read as a dead Up on a box whose other sections are hidden. Down from there returns to the search
  box, so the AppBar is not a trap; the profile avatar sits in a `PopupMenuButton` (no external
  focus node) and is reached with MENU/F10 as before. **The AppBar action row goes back down to
  the Live/Movies/Series tab row first** when that row is drawn; only when it is hidden (one section
  enabled) does Down fall through to the search row beneath it. Movies/Series own
  `_mediaSearchFocusNode` on their toolbar search cell for that fallback (the old live-only
  `focusSearch()` was a silent no-op there), and Up from it climbs to the current tab — or the
  AppBar itself when the tab row is hidden. Down from the media search cell stays ordinary body
  traversal into the media controls/rail/grid.
- **Category activation: a tap switches, a hold adds.** Up/Down moves only the sidebar cursor; a
  **quick OK** applies that category **alone** and enters the first/resumed channel in the filtered
  list — where "resumed" means the channel the cursor was already on when the new category also lists
  it, else the row that category was last left on, else the first row. **Holding OK** (500 ms) instead
  adds or removes that category in the multi-select union and **keeps the D-pad in the sidebar**
  (`onCategoryToggled`), so building a union no longer costs a trip into the channel list and back for
  every extra category. The press is captured and resolved on release: a hold never also switches,
  a tap never also toggles, and a timer that outlives the sidebar (a pane change mid-hold) does
  nothing because it re-checks that the sidebar still owns the focus. The row's checkbox is the
  union indicator, not a separate focus stop — a remote has nothing to put on a 18 px box.
  If a provider exposes an empty category,
  focus remains in the sidebar rather than moving to a channel pane with no activation target —
  `focusChannels()` falls back to `focusCategories()` when the visible list is empty, because
  every caller has already consumed the key press and returning silently left the D-pad dead
  (Down from the search cell went nowhere). The sidebar is guaranteed to still be there: on a wide
  layout the empty-state message replaces only the **channel list**, never the whole tab. That
  matters more than it sounds — `ChannelListScreen` nulls the toolbar's category dropdown whenever
  live && wide, so an empty state that unmounted the sidebar removed *every* caller of
  `_selectCategory` at once, and picking a zero-channel category (common on portals) was
  unrecoverable short of restarting the app.
  Pointer taps and the phone dropdown apply the same filter without forcing D-pad focus.
- **The phone's category sheet: tap switches, hold adds.** Live supports a union of categories, but
  a union is the exception, so the sheet's default gesture is the ordinary one: a **tap** applies that
  category alone and closes (All channels and Favorites are single-tap views); a **long press** adds
  or removes that category in a union, keeping the sheet open so more can be added, and Apply commits.
  Rows draw a bare **checkmark** — the old checkbox read as a form and made each tap look like it
  "joined" the selection, which is what users reported. The **active category is ticked even when it
  is a single one**: a one-category filter lives in `selectedCategoryId`, not in the union set, and
  reading only the set left the sheet with no checkmark on the category the list was filtered by.
  A long press starts from that active category, so `A` + hold `B` is the union of both rather than
  `B` alone. Pinned by `test/category_picker_test.dart`. The "Only <previous single>" footer went with
  the old gesture: one tap does that now, and nothing has to be un-done.
- **Drawing the cursor.** Each list draws its cursor row accented **only while it owns the D-pad**
  (`listFocused`), and subdued (a panel-lift, no accent) when it doesn't — so the accent always
  telegraphs *which pane you are in*, while the resting mark still shows where you'll land on
  return. Since the cursor is drawn from `hasFocus` and a focus change rebuilds nothing on its
  own, the coordinator **notifies on focus change** (it listens to its own nodes); without that
  the accent stayed stuck in the channel list after Left/Back moved the D-pad to the categories.
- **Notification granularity.** That focus-change notify, plus one per cursor move, used to run
  through a single aggregate listener wrapping the *entire* live body — so one Down press
  rebuilt the sidebar, the whole preview panel (gradient, nested `LayoutBuilder`, video/image
  `Stack`, EPG text) and the channel list, when two rows had changed. Under key auto-repeat that
  was the dominant per-frame cost on weak Android TV silicon. The coordinator is still the single
  owner of the selection state, but it publishes **narrow slices** — `channelSelection`,
  `categorySelection`, `previewRegion`, `digitEntry` — and each pane subscribes to the one it
  draws. Each pane's *focus node* is folded into its own slice, so a handover still repaints both
  sides (the losing pane's node fires too). Every mutation also pulses the aggregate
  `notifyListeners()`, so whole-coordinator listeners are unaffected. `ChannelListScreen`
  therefore keeps `_focus` **out** of `_bodyListenable`, and the preview channel is resolved
  through a callback inside the preview pane's own rebuild rather than passed down as a value.
  Pinned by the `notification granularity` group in `test/live_focus_coordinator_test.dart` —
  if those collapse back to "everything notifies everything", the split has silently regressed.
- A fixed row height means the tallest row (name + `Now ·` + progress + `Next ·`) must *fit*
  `kChannelRowExtentWithEpg`, or it overflows. Every source in the tests except `_EpgSource`
  returns an empty EPG, so that one test is the only thing guarding it — keep it.
- **The remote's channel rocker steps the list** (`CHANNEL_UP`/`CHANNEL_DOWN`, bound through a
  `CallbackShortcuts` around the live body — `ChannelListScreen._stepChannel`). It applies the
  in-player rule to the list: **the next channel is the next row down**, both ends wrap, and the key
  does what OK on that row does — on a TV that starts its (silent) preview, on a phone it opens the
  player. Dedicated channel keys are unambiguous, so the binding ignores the chrome and the focus
  ring, exactly like `ZapKeyPolicy` does inside the player; before this, the list bound nothing to
  those two codes and a remote's rocker did nothing on the screen the user watches from.

## Typed channel numbers

Typing digits in the live tab jumps to a channel by number. Two surfaces accept it — the live list
and the fullscreen player — and they share **one** implementation, `ChannelNumberEntry`
(`lib/screens/channel_number_entry.dart`): the buffer, the match, the commit rules and the chip's
second line. A chip is a thing the user learns once; two copies of the entry would be two sets of
answers to "what does 200 mean", and that is precisely the disagreement this feature cannot afford.

- **The rules, in the order they run.** 1–4 digits (`kMaxChannelNumberDigits`); an **exact** number
  match anywhere in the catalog beats a prefix match, then the **first prefix match in catalog
  order**; a match at four digits **commits on the keystroke** (nothing can disambiguate it, so
  waiting out the timeout is dead time); a shorter or unmatched buffer waits `kChannelNumberCommitDelay`
  (1500 ms), restarts its clock on every digit, and commits on **Enter, Numpad-Enter or Select** —
  three buttons for three devices, and Select is the same physical OK the list plays on. A commit
  with **no** match is a no-op beyond clearing: the chip already said `No Data Found`, and there
  must be no silent jump to whatever happened to be selected. Exact-before-prefix is the rule that
  makes `200` reach channel `200` even when `2001` is listed above it, while `200` still lands on
  `2001` on a source that has no `200` at all.
- **Digits are handled before the empty-list bail.** `handleChannelsKey` returns `ignored` when the
  group draws no rows, and that check used to come first — which made the one way *out* of an empty
  group a number that could not be typed. A direction key still drops a half-typed number there
  (nothing moves, but the chip must not hang over an empty group until the timeout), and a direction
  key always drops one: navigating away is a decision to stop entering it, and a chip left over a
  moving cursor reads as a pending jump about to fire.
- **The search space is every channel some view can draw** — the catalog minus the categories the
  user disabled, *plus* the favorites (a favorite is drawn from a disabled category on purpose, so
  it is reachable and therefore matchable). It is deliberately not `_visible`: matching against the
  current group would make the same digits resolve to different channels depending on where the
  user happened to be, and would put everything outside the current group out of the keyboard's
  reach entirely. A channel no view can draw is *not* in the space, because the chip would name it as
  the destination and then select nothing, and re-enabling a category the user turned off in source
  settings is not a keystroke's decision. The cross-source Favorites view answers with its own rows
  (a cache read across sources, not a filter over the loaded catalog).
- **The coordinator does not perform the jump — the host does.** `LiveFocusCoordinator` owns the
  digits and hands the matched `Channel` to `onNumberCommitted`; it used to move its own cursor,
  which was only correct for a channel already on screen. The live list is a selection model, so a
  channel it does not draw cannot be selected at all, and widening the view is the host's business
  (it owns the groups, the search box and the focus nodes). `planNumberJumpGroup` is the pure
  ladder — current group → "All channels" → Favorites — and the caller supplies a *search-ignoring*
  "would this group draw it" predicate, because the search is not a group and is handled separately:
  an active name search is cleared first, the number having just answered the question it was asking.
- **What committing means, per surface.** *List:* reveal, then select, then take the D-pad.
  *Window (a running preview):* retarget it, so a jump that moved the cursor under a still-running
  preview does not leave the two disagreeing about what is on screen — but **not** when the preview
  is already showing that exact channel (pair-keyed, so a same-numbered channel in another source
  *does* get retargeted), because a restart would spend a fresh single-use `create_link` and
  visibly reload a correct picture to answer a selection move. And never *starting* one that is not
  running: on a wide layout the selection change already arms the desktop auto-preview, and on a TV
  remote the preview is deliberate, so a number must not quietly unmute one. *Full screen:* the same
  same-engine swap a zap does, because it **is** a zap there — the player reads the live
  `LiveZapController`'s `numberEntry` rather than owning one (see
  [docs/player.md](player.md#typed-channel-numbers-full-screen)); the list behind is realigned to the
  target but **not** focused, since the player route owns the D-pad and pulling focus under it leaves
  the remote nowhere to send Back. **Both live player routes build a zap controller**, so both carry
  the entry for free: `_openLivePlayer` (the preview-adopted wide path) *and* `_openFullscreenDirect`
  (the narrow-window path, and the cross-source-favorite path on a wide screen). The second one
  originally passed `onZapChannel` and nothing else, so PgDn/PgUp worked there while typed numbers
  were inert — the whole feature silently missing on a phone and on every foreign favorite. What
  made that failure invisible was a *null gate*: it could not fail loudly, and the screen-level
  wiring is not unit-tested. **Prefer a capability that is present or absent to one that is null** —
  a route that plays a channel from the shared catalog gets a `LiveZapController`, and the typed
  entry comes with it; catch-up and VOD legitimately have no live range to step through.
- **Revealing a jumped-to channel is two steps, and the scroll is the deferred one.** After a group
  switch the cursor moves *synchronously* (state, preview and the row's own selection are all correct
  at once) but the **scroll waits for the frame that renders the new group**. This list scrolls by
  `index * extent` arithmetic, so a reveal issued into a group that is not on screen yet is measured
  against the *outgoing* list: `index * extent` clamps to that list's `maxScrollExtent` and lands at
  the top, and `_selectCategory`'s post-frame `jumpTo(0)` overrides the reveal regardless — a jump
  that selects correctly and looks like it did nothing, its row above the viewport. So
  `_selectCategory` takes `scrollToTop: false` for a reveal that names its own row, and the host
  calls `selectChannel(index, reveal: false)` then `revealSelectedChannel()` in a post-frame
  callback, which reads the cursor as it is *then* — so a second number typed inside the same frame
  scrolls to the newer target instead of undoing the first. Pinned by the `revealing a jumped-to
  channel` group in `test/live_focus_coordinator_test.dart`, whose second case is the negative
  control: the same index against the outgoing list, landing the cursor on the wrong channel.
- **The chip is two lines, and the second is the point.** `ChannelNumberChip`
  (`lib/widgets/channel_number_chip.dart`) draws `Ch <digits>` over the name the digits currently
  resolve to, so a partial number is readable as a jump *before* it commits; the no-match case is
  the explicit `kNoChannelNumberMatch` rather than a blank gap, and it is dimmed. The name is
  single-line and width-bounded — the digits are the input, the name only confirms them.
- **Only the list's own buffer is on the coordinator's `digitEntry` slice**, and a digit change still
  pulses the aggregate `notifyListeners()` like every other slice: a whole-coordinator listener (the
  Back ladder's reads, the screen's own wiring) has to see the buffer come up and go back down.
- **Pinned by** `test/channel_number_entry_test.dart` (matcher, timing, the jump ladder),
  `test/channel_number_chip_test.dart`, and the `number entry` group in
  `test/live_focus_coordinator_test.dart`. The screen-level wiring is not unit-tested — it needs a
  real preview player, so `channel_list_focus_test.dart` covers it only where libmpv exists.

## Starting up on the last channel

The live list comes up on the channel this profile was last watching, with its preview already
running — the one place the D-pad does not have to be touched, and the one exception to "the preview
is deliberate": a start-up resume is a deliberate OK the user gave on a previous run.

`ChannelListScreen._maybeResumeLastChannel` runs at the end of the **first** `_loadLive`, after the
catalog and the cross-source favorites are in (the last is what decides what a view may draw), and
`_resumeAttempted` keeps it to once per screen — a Reload or a source change does not re-run it.
`planResumeAction` (`lib/data/last_channel_store.dart`) is a pure function, so the rules are tested
with no keychain, widget or provider:

| rule | why |
| --- | --- |
| the source's `autoResumeLastChannel` allows it | the preference is per source, absent = on |
| a record exists for the **active profile** | a channel is remembered per profile, not per install |
| `record.sourceId == active source id` | a channel id is unique only *within* a provider, so a record from another source names a row this list cannot draw |
| the channel is one a view can draw | same requirement the typed-number jump has |
| nothing is resolving or previewing already | resolving into a running preview is the double-connect a single-connection portal cannot survive |

Three refusals are load-bearing:

- **Never fullscreen.** A launch that drops the user into a player hides the list they may have
  wanted, and on a phone it reads as a bug. Selection plus a preview says "this is where you were"
  while leaving one press from anywhere else.
- **Never a preview on the narrow layout.** There is no preview panel there, so the engine would
  spend a provider connection on video nobody can see.
- **Never unmuted.** Muted on every platform, Android's deliberate preview included — the rule is
  about *previews*, not about how they were started: unprompted sound is a worse failure than a
  silent picture, and the preview panel's own mute button is the one way up. The level is not only
  applied at start: `SharedEngine` applies it before the stream loads, re-applies it when the pane's
  surface (re)attaches, and `MainActivity.onResume` re-asserts it (detaching an adopted engine whose
  player Activity is gone), so a mute that was left at fullscreen's level cannot survive a return to
  the list — the shape of the reported "preview has sound on the TV" that a restart cleared.

Two implementation notes that are easy to get wrong:

- It must **not** reuse `_revealAndPreview` — the typed-number helper returns early unless a preview
  is *already* running, because a selection move must never start one. The resume is the single
  caller that wants a start, so it reveals and starts the preview itself.
- The reveal is `_revealChannelInList`'s, so it inherits the deferred scroll: the cursor is placed
  synchronously and the reveal runs in a post-frame callback (`selectChannel(index, reveal: false)`
  first) for the same reason the number jump does it — an index→offset reveal issued against the
  outgoing list is clamped to nothing.

**Pinned by** `test/last_channel_resume_test.dart` — the store (per-profile isolation, malformed
blob, forgotten profile), `planResumeAction`'s seven cases, and four narrow-layout widget tests
that the cursor lands on the stored channel and that three near-miss records leave a normal start
alone. The widget tests run **without libmpv**: `LivePreviewController` creates its media_kit
player lazily and the narrow layout draws no preview panel, so the whole select-and-reveal path is
exercised on a plain `flutter test` rather than skipping the way the focus suite does.

## When the body has no rows

A selection model's rows are not focus targets, which is the whole point — but it means a body
that renders *instead* of the rows has no focus targets either, and Flutter has nothing to give
focus to. That is fine for an empty-category message, which is text. It is not fine for the
**load-error body**, which carries the only control that can recover the screen.

The symptom on a television: "Try again" drawn, plainly the only action available, and
unpressable. The first OK went nowhere and there was nothing to arrow towards, because
`handleChannelsKey` correctly returns `ignored` when there are no visible channels — so no key
was being *stolen*; there was simply no focusable widget in the subtree. A source that fails to
load is exactly the moment the user cannot route around the problem.

Both tabs' error bodies are now `SourceErrorView` (`lib/widgets/source_error_view.dart`) and its
retry **autofocuses**, the same rule the delete-confirmation dialog follows. Autofocus is safe
here specifically because this body only mounts on a failed load, which replaces the list
wholesale: whatever focus the body held is already gone, so there is nothing to steal it from.

Pinned by `test/source_error_view_test.dart`, which asserts the button holds focus on arrival and
that a single `select` press with no navigation first runs the retry.

## Where a media tab opens its focus

The movies/series tab is not a selection model — it is ordinary focus nodes — but its **initial**
focus follows a priority rule, because the "Continue watching" rail is drawn *above* the poster
grid and used to be invisible to focus entirely.

The bug: `_ContinueWatchingRail` built its cards with no `autofocus` and no focus node, while the
grid's rule was "autofocus `lastPlayedId`, else item 0". `lastPlayedId` is set only by
`MediaTabController.notePlayed`, so on a **fresh open** it is null, item 0 took the focus, and the
things the user had actually been watching sat right above the cursor — drawn, pressable, and
never where the D-pad started. The rail is what that tab *is* when it exists, and it is the first
thing drawn, so a first focus there is the only answer that matches what the screen says.

The rule, as `railTakesFocus` in `MediaTabView`'s `LayoutBuilder`:

| rail drawn? | `lastPlayedId` still in the grid? | focus lands on |
|---|---|---|
| yes | no | the rail's **newest** entry (`autofocusFirst && i == 0`; the rail is newest-first) |
| yes | yes | that grid tile — **unchanged on purpose** |
| no | no | grid item 0 — the old behaviour |
| no (searching) | — | the first search result; the rail is not drawn at all |
| loading / error / empty body | — | **not the rail**: the body's own action owns it |

Two of those rows are deliberate refusals rather than omissions:

- **`lastPlayedId` still wins.** Coming back from a details sheet must land on the exact tile you
  left, not at the top of the tab; overriding it would trade one wrong first focus for another.
  (That tile is by construction also the newest rail entry, since watching it wrote its position.)
- **The status body never lets the rail have it.** Above: a body that renders *instead of* the rows
  has no focus targets of its own except its retry, and `SourceErrorView` autofocusing that button
  is the whole fix. A rail autofocusing over it would re-break the one rule that makes a failed load
  recoverable — while buying nothing, since the rail was already reachable by arrowing up.

**Exactly one autofocus candidate per tab** is part of the rule, not a detail: two widgets
requesting autofocus in the same frame race, and the winner is decided by tree order. Both the rail
and `autofocusFor(i)` are gated on the same `railTakesFocus`, and the rail's sliver is built by a
closure (`railSliverFor(autofocusFirst:)`) rather than once above the `LayoutBuilder`, precisely
because the answer is only known inside it.

**A pending "jump to the first unwatched" outranks every candidate above.** The jump's own widget
(`_MediaJumpTargetScroll`) scrolls to the target and calls `requestFocus` on it, so while a
`jumpTargetId` is pending `autofocusFor(i)` is false for every tile, the rail does not take focus,
and `focusNodeFor(i)` hands `jumpFocusNode` to the target alone. Before that, "hide watched" + jump
put the target and the last-played tile into the same frame as two requesters, and — after the list
re-windowed — several tiles kept the accent ring. `FocusableCard` therefore paints its ring from its
node's **current** `hasFocus`, not from the last `onFocusChange`, so a card re-parented by a
rebuild can never keep a ring it no longer owns.

Pinned by `test/media_tab_focus_test.dart`, which asserts the autofocus set as a *list* (so "two of
them" fails), checks real `hasFocus` on the rail tile rather than only the flag, sweeps all five
rows of the table above, and pins the pending-jump case (no autofocus at all, one tile carrying
`jumpFocusNode`).

## Per-row favorite button + intra-row action cursor

Every channel row carries an **always-visible star cell** (`_ChannelTile` in `live_tab_view.dart`):
filled accent when favorited, low-contrast outline when not. It replaced the old OK-hold context
menu dialog — favoriting the focused channel is now one **Right + OK** away, entirely in place,
with no dialog to route focus through and no hold-timing gesture to discover.

- **The channel cursor has two intra-row columns** (`ChannelRowColumn` in
  `live_focus_coordinator.dart`): `body` (default; OK plays on key-down) and `favorite` (OK
  toggles). **Right** moves body → favorite and is consumed even when already on the star (or the
  list is empty); **Left** peels favorite → body first — only a second Left crosses to the
  category pane. **Up/Down**, and every (re)entry into the channel pane (`selectChannel`,
  `focusChannels`, `focusChannelsFromCategory`, the Up-escape at row 0), reset the column to
  `body`, so the star column is never sticky across rows.
- **Back does not mirror Left any more**: Back is the exit prompt (below), so the star column is
  left only by Left/Up/Down. Arrows are the way out of the column, the same as every other
  intra-row cursor.
- **Drawing**: the row body carries the accent border only while the `body` column holds the
  cursor; on the `favorite` column the star cell draws its own accent ring + panel lift instead.
  That border is a **`foregroundDecoration`, not a `decoration`** — `Container` reserves
  `decoration.border` as padding but never the foreground one, so drawing the ring the obvious way
  gave the cursor row 4 px less content space than every other row and overflowed it *only when
  focused*. Both wrap the same rect, so the ring looks identical and now costs no layout.
  The selected row's `panelHi` fill stays either way, so the row remains visible. The star cell
  fits inside the row extents, which are no longer fixed: they scale with density *and* with the platform text scale, and the star target scales with the text scale alongside them.
- **The star cell's own ring is a `foregroundDecoration` for a second, sharper reason.** As a
  `decoration` border it *added* its 4 px to the cell: 20 (icon) + 12 (padding) + 4 = 36, which
  fits the 44 px pointer target but **not** the ten-foot 32 px one
  (`LiveLayoutMetrics.favoriteTargetSize`). The `Center` above it then squeezed the cell back to
  32, the `Icon` collapsed 20 → 16, and a 20 px glyph paints from the **top-left** of the box it
  overflows — so on a television the star sat about 2 px down and right of the ring drawn around
  it, and *only* while focused, which is the one state where a ring is there to show the offset.
  Measured off a photograph of the panel and reproduced exactly by the test. With the ring painted
  instead of laid out, the cell is 32 in both states, fits the ten-foot target, and the glyph stays
  centred. Pinned by the "favorite star cell" group in `test/live_tab_layout_test.dart`, which
  asserts the `Icon` is 20x20 and its centre unmoved across the ring appearing.
- **Touch**: tapping the star toggles directly (selecting the row first, so cursor and pointer
  never disagree). Tapping the row body **plays only on a phone** — on a wide layout the first tap
  starts/switches the preview and a second tap (or tap while already previewing that channel) goes
  fullscreen, the same `onPlayChannel` → `_play` path OK runs (`channel_list_screen.dart`), because
  that's the only touch affordance that can reach the preview panel on a wide touch layout (no
  remote, so there's no OK to fall back to). The hint text under the panel is deliberately
  **input-neutral** ("OK or tap/click to preview") rather than naming an input the device might not
  have, and the compact chip variant is length-bounded to ellipsize past roughly 22 characters on
  its ~170 px thumbnail. On a **phone**, long-press opens the audible preview sheet
  (`PhonePreviewSheet` — Play / favorite / catch-up); on wide layouts long-press does nothing (the
  preview panel is always on screen).
- **Deliberately dropped**: the menu's per-row **Catch-up** entry on TV. Catch-up stays reachable
  from the preview panel's catch-up button (`live.preview.catchup`) and from the EPG grid's past
  programmes.

## The Back ladder

`channel_list_screen` `_handleRootBack`: **Back leaves.** One press arms the exit confirmation
("Press Back again to exit", 2 s window), the next exits (stopping the preview engine on the way
out). A text field still owns Back while it is being edited (`TvTextField.field`), and a pushed
`channel_list_screen` (should it ever become one) pops instead of exiting.

It used to peel **one rung per press** — favorite star → row body, list cursor → first channel,
list → categories/search, category cursor → first category, search → tabs, tabs → exit. That made
leaving the app from the player cost four or five presses, two of which (the jump to the first row,
the hop into the search box) read as unrelated navigation rather than "getting out", and the number
of presses depended on where the cursor happened to be. Arrows already move between the sidebar,
the search box and the tabs on every layout, so none of those rungs was the only way anywhere.

Media keeps no rungs either: Back no longer scrolls a grid to its top. The in-player surface has
its own ladder (menu → info → hide chrome → exit, docs/player.md), which is separate and unchanged.

Pinned end-to-end by `test/channel_list_focus_test.dart` (whose `_ManySource` gives both lists
enough rows to actually scroll).

**iOS has no hardware Back**, so *both* iOS player surfaces render the same peel/exit shape
through touch. This paragraph describes the presented `IptvsPlayerViewController`
(docs/ios.md, docs/player.md "iOS"); the **embedded Flutter overlay on the mpv-routed path**
(`EmbeddedPlayerControls` with `touch: true` — docs/player.md "iOS") deliberately mirrors it,
tap-peeling the info panel, then hiding the chrome, then revealing it, with an **X** that exits
outright. They must not diverge: a Stalker source always routes to mpv (`create_link` returns
extension-less locators, so `selectIosEngine` rule 4 applies), so for those users the embedded
overlay is the *only* player surface they ever see — a different interaction model there would
be a different app, not a fallback. The presented controller:
tapping outside the chrome (on the scrim, or the exposed-video area with the chrome already
open) closes an open menu, then the info panel — the same menu → info ladder rungs Android's
`ControlsOverlay` and the Windows/Linux overlays use — while tapping the exposed video with
chrome hidden just toggles the chrome visible, matching every other platform's tap-to-show.
The overlay's **X** is a dedicated Exit control that skips the ladder entirely and dismisses
outright, mirroring the other platforms' explicit back-arrow-always-exits behavior (docs/player.md
Windows: "the on-screen back-*arrow* button still exits directly"). `isModalInPresentation = true`
(docs/ios.md "Native player") disables the system interactive-swipe dismiss gesture for the same
reason the ladder is enforced everywhere else: a stray edge swipe must not exit the player outside
an explicit control, since nothing else on iOS plays the role a hardware/remote Back press does on
the other platforms.

## The EPG grid (TV-guide timeline)

`epg_grid_screen.dart` is the TV-guide timeline (one row per channel on a shared time axis) — it
navigates with an explicit **selection-cursor** model (a single `epg.grid` focus node + a
`cursorTime` **and a `_selectedCol` programme index**), *not* Flutter geometry traversal:
**Left/Right step by programme index** (`_selectedCol`, *not* a re-resolution of `cursorTime` — so
overlapping/duplicate/gappy guide data can no longer trap the cursor, the fixed "can't go right /
highlight jumps between programmes" reports), Up/Down change channel while **holding the time
column** (re-deriving `_selectedCol` on the new row via `_selectedIndexIn`, which prefers the
**latest-starting** containing programme so it matches the front-painted cell), and the screen
drives the pan/scroll itself, so navigation never depends on a lazy/async cell being built; the
vertical reveal **centers** the selected row in the viewport (a bottom-aligned row was covered by
the detail bar).

**The horizontal reveal must measure the cell the row actually painted.** Rows are horizontally
virtualized — a cell outside `[offset - 240, offset + timelineWidth + 240]` is never built — so a
reveal that pans away from the cursor doesn't merely hide it, it stops building it, and the grid
shows a selected row with no highlight anywhere on it. That is exactly the "browse right along one
channel until the guide jumps somewhere with no apparent focus" report, and it needs one bad guide
entry on one channel to reproduce. Two things caused it, both now fixed in `_revealProgrammeAt`
(pinned in `test/epg_grid_test.dart`):

- `_cellWidth` truncates an entry that overruns the next one's start (bad guide runtimes), but the
  reveal called it **without `nextStart`** and so measured a span the row never drew. An entry
  claiming 30 hours is painted 30 minutes wide and revealed as thousands of pixels, panning to the
  far-right clamp of the 25-hour window with the real cell left far behind. The reveal now takes
  the row's list and an index, so it computes exactly the geometry `_layouts()` does.
- A cell **wider than the viewport** can't be framed by its trailing edge at all: the title is
  drawn at the cell's left edge, so an end-aligned pan scrolls it away and leaves a blank stretch
  of fill as the only sign of the cursor. `width >= timelineWidth` therefore takes the same
  leading-edge branch as "it's off the left edge".

**OK watches; the details dialog is a long press.** A short press (or a tap) on a programme playsit: a past programme on an archive-capable channel opens catch-up, everything else plays the channel
live. A **hold on OK** (or a touch long-press) opens the details dialog instead — and because the
action now depends on the release, `_onKey` collects the press and resolves it on `KeyUpEvent`,
swallowing the repeats in between (opening the dialog under a held key would leave the remaining
repeats to press a button in it). A **channel with no guide data** is a channel too: its row is still
selectable, its detail strip says `no guide data · OK to watch`, OK plays it, and tapping anywhere on
its row plays it. That last part is new: the whole row body is one tap target (`onTapChannel` on the
timeline `GestureDetector`, with programme cells above it winning their own taps), because a guide-less
row used to be watchable only through its name cell — every other pixel did nothing. Pinned by
`test/epg_grid_test.dart`.

**Every channel owns a full-width row band.** The row is filled (`AppColors.panel`, the accent-tinted
blend for the selected one) from the channel column to the right edge, with a hairline between rows.
Before this, only the programme cells were painted: the track before the first programme, the gaps
between two, and the whole stretch after a channel's last entry showed the page background and read
as a hole in the grid ("пустое поле") — most visible on a channel with no guide data at all.

**It can be opened from the player, on the channel being watched.** A long press on the picture (a
hold on OK with the chrome down, on every surface) asks for the guide: `PlayerScreen._requestGuide`
raises `requestPlayerGuide()`, which bumps the global `playerGuideRequests` notifier, and the player
closes. `ChannelListScreen` **listens** for that event and opens the grid — with
`initialChannelId` set to the channel that was playing (remembered when the player opened) — as soon
as it is the current route again. It is deliberately *not* driven by the `Navigator.push` future the
list is awaiting: closing the native Activity disposes the Dart player route without ever completing
that future (measured on a device — execution stops right after `nativeClosed`), so the listener plus
a bounded wait for `ModalRoute.isCurrent` is the only path that works. The handover is a **handover**,
not an overlay: on a television the player is a native Activity with a SurfaceView, so Flutter cannot
draw a route over it. The gesture lives on the exposed video area — the overlay's gesture layer sits
*behind* the bars, so a control press never reaches it.

**The handover scrolls to that channel.** `_revealRow(row, settleFromAbove: true)` first lands one
viewport above the target and then eases the last screenful (420 ms, `easeOutCubic`) — entering the
guide from a channel *visibly scrolls to it*. Animating the whole distance from row 0 is a sub-second
blur on a portal with hundreds of channels, and teleporting read as "no effect"; the ordinary row
reveal (D-pad moves) keeps its 220 ms.

**Watching from the guide leaves the guide.** OK on a channel (or a past programme) in the grid pops
the grid *before* starting playback, so Back from the player lands on the channel list the viewer came
from — the player used to be pushed on top of the grid, and Back dropped them back into it
(`leftViaPlayback` in `_openEpgGrid` also keeps the "exit the guide to the channel you were watching"
resume from starting that channel a second time). The zap range the grid hands to the player carries
the grid's **own category** (`_liveRangeIdentity`, `zapCategoryId`/`zapLabel`), so the player's
channel-list button is captioned with that category and pre-selects it in categories mode instead of
saying "All channels".

**Focus restoration after playback is route-scoped.** The main screen's
`_restoreListFocusAfterPlayback` (channel_list_screen.dart) bails when its route isn't the
visible top route (`ModalRoute.isCurrent == false`): when playback was launched *from* the pushed
EPG grid, the grid is still on top after the player pops, and Flutter's own route focus
restoration re-focuses `epg.grid`. Without the guard, the covered channel-list node stole
`primaryFocus` cross-route (FocusManager has no notion of routes) and the grid's `onKeyEvent`
never fired again — the "guide is dead after watching a channel" report. The guard pattern is
pinned by the route-scoped test in `test/epg_grid_test.dart`.

Overlong guide entries (a programme whose bad runtime overlaps the next one) are **visually
clamped at the next programme's start** in `_cellWidth`, and the selected cell is appended last to
its row's `Stack` so its highlight always paints on top — the detail bar still shows the real
times.

**Pan-frame budget.** The whole grid pans by moving one shared `_hOffset`
`ValueNotifier`, so every visible row's `ValueListenableBuilder` re-runs at 60 fps for the
duration of a pan. Nothing that is *invariant across a pan* may be computed inside that builder:
each programme's `(left, width)` and its semantics label are precomputed once per row build into
`_CellLayout` (index-parallel to the row's programme list, built in `_ChannelRow.build`), and the
airing state (`isCurrent`/`isPast`) comes from **one** `DateTime.now()` per row per frame, passed
down to the cells rather than read per cell. The hour ruler depends only on the `late final`
window bounds, so it is built once (`_hourHeaderWidget`) and returned by identity — the element
tree then skips the ~50 tick widgets on every `setState`. Keep the builder's output shape
unchanged when touching this: `test/epg_grid_test.dart` pins the exact `Positioned.width` values
(240 for the clamped overlong cell), the selected cell being appended **last** to the row `Stack`,
and the label format `'$title, $channel, $hm to $hm, $n of $total'`.

The selected cell **and** its channel row are accent-highlighted (a solid accent-tinted
cell fill + bold title, plus a full-row lift and an accent bar beside the channel name) so the
cursor reads clearly from across the room — the fix for the "looks like nothing's selected /
screen isn't working" report; the bottom detail bar gives the synopsis its own **multi-line** row
(title / channel·time / up-to-3-line description) rather than truncating it. Cells are
deliberately lightweight (no per-cell `FocusableCard`) and horizontally virtualized to the visible
window (safe precisely because they aren't focus targets); pinned by `test/epg_grid_test.dart`
(incl. an overlapping-programme row).

## In-player navigation

The fullscreen live player has its own key map — the Dart spine (Phase 1) plus, on Android, Windows
and Linux, a native key policy that speaks the same vocabulary (Phase 2 Android, Phases 4/5
Windows/Linux, all implemented; see docs/player.md "Live zapping" for the state machine,
"Android native input + banner (Phase 2)" for Android, and the "Windows"/"Linux" sections for the
other two). Separate from every model above because it isn't one: there's no focus ring and no
D-pad geometry, just a cursor over a snapshot list and a set of keys that either move it or don't
apply.

- **Arrows zap only when `live && !chromeVisible`.** With the transport chrome on screen Up/Down
  stay volume and Left/Right stay seek — a live stream's own `_seekBy` is already a no-op, so
  these were dead keys there before zapping existed, but the chrome being *visible* is still the
  gate: revealing it on the first arrow press would hand the second press to the control row
  instead of the next channel, which is the opposite of what was pressed for. None of the zap keys
  ever reveal the chrome, for the same reason.
- **Up = the next higher list index (`index + 1`); Down = the previous. Both directions wrap.**
  This is a **deliberate divergence** from the live tab's selection model, where Up never wraps
  because it escapes to another pane (category list, favorite star). There is nothing to escape to
  inside the player — a remote that stops dead at the end of the list reads as broken, not as
  reaching a boundary — so both directions wrap here.
- **Right is the "previous channel" toggle** (classic last-channel recall; a no-op until two
  channels have actually played — **counting earlier fullscreen sessions**: fullscreen A, Back,
  fullscreen B, and Right recalls A; recalling a channel the quick list re-ranged away
  from brings its range back with it). **Left opens the quick list** — see "The in-player
  quick list" below — as does the dedicated `GUIDE` key, which (being unambiguous) works whether
  the chrome is up or not and closes the list on a second press. **No desktop keyboard has a
  `GUIDE` key, so every desktop surface also binds `G`** with exactly the same toggle semantics:
  the Windows native key ring, the Lua OSD's `g` (registered per stream like every zap-only key —
  see "Linux's key map" below), and the shared Flutter overlay's own `LogicalKeyboardKey.keyG`.
  The Flutter one was the gap: Windows SDR live lands on that overlay, so a PC keyboard there had
  no guide key at all. It collides with nothing — that key map binds only `F`, `M`, `I` and `S`.
- **Digits, PageUp/Down, CHANNEL_UP/DOWN and the last-channel key are live regardless of chrome** —
  unlike the arrows, these have no other meaning on this screen to be ambiguous with.
- **OK commits a pending digit buffer early**; otherwise it isn't consumed and falls through to the
  ordinary play/pause toggle. **Back/Escape clears a half-typed buffer first**, the same
  peel-one-rung shape the live tab's own Back ladder uses, before it means anything else on this
  screen.
- **Back/Escape then peels the in-player ladder one rung per press: menu → info → hide chrome →
  exit.** Every surface answers that same table (Kotlin's `nextPlayerBackAction`, the Windows GDI
  overlay, the Lua OSD's `handle_back`) and the shared Flutter overlay now does too:
  `EmbeddedPlayerControlsState.handleBackPeel` used to close the info panel *only* and return
  false otherwise, so Escape with the chrome up skipped the hide rung and left the player
  outright — reported on Windows SDR live, which is exactly the surface that overlay serves. The
  menu rung is owned by the Navigator there (the track/subtitle/speed menus are modal routes that
  answer Escape themselves, so the press never reaches the route's binding). Two consequences
  worth stating: the route's Escape binding is the **one** key binding that deliberately does not
  reveal the chrome first — revealing it would make the hide rung undo the reveal and the exit
  rung unreachable — and the on-screen back arrow still exits directly, skipping the ladder, on
  every surface. Rungs pinned by `test/player_overlay_test.dart`.
- The shared Flutter overlay's own `CallbackShortcuts` binding covers embedded playback and the
  Windows SDR preview→fullscreen path (the same media_kit `_player`, before any HDR escalation) —
  never the Windows native HWND surface's *own* key ring, and never Android's embedded fallback,
  whose stock media_kit controls are focus targets a D-pad walks with Up/Down; binding the arrows
  there would strand the remote on that surface. **Android, Windows and Linux each implement the
  same rules as a separate, native key policy**, none of them reusing the Dart `CallbackShortcuts`
  path: `ZapKeyPolicy` (Android — `HdrPlayerActivity` is a self-contained Activity with its own
  Compose overlay, not a route inside the Flutter engine), `windows/runner/zap_key_policy.h`
  (consulted in `FlutterWindow::MessageHandler` before every other key branch on the native HWND
  surface, and again in each child `WndProc` to decide whether the ordinary reveal-on-input post
  should fire), and the Lua OSD's `zap_key_command` (`sync_zap_bindings` registers the zap-only keys
  — PGUP/PGDWN, digits, Enter, Backspace — only while the current stream is live, with
  `complex = true` so a held key repeats). **All three still gate the arrows on `live &&
  !chromeVisible`, and none of them ever reveals the chrome for a zap key** — the same rule the
  Dart spine and Android's Phase 2 policy already state above; see docs/player.md "Windows" and
  "Linux" for what each surface's key ring reads to answer "is the chrome up" and "is a digit
  pending" synchronously, without a round trip to Dart. iOS has none yet.
- **The key policy is now four independent implementations of one rule set** — the Dart
  `CallbackShortcuts` map, Kotlin `ZapKeyPolicy`, C++ `zap_key_policy.h`, and the Lua OSD's
  `zap_key_command` — pinned respectively by Dart widget/unit tests, `ZapKeyPolicyTest` (JUnit),
  `static_assert`s against the real `VK_*` constants in `flutter_window.cpp`, and
  `overlay_layout_test.lua`'s headless harness. A divergence between them is a navigation rule that
  differs per surface, which is exactly what the shared `parseZapCommand`/`zap:*` vocabulary exists
  to prevent on the Dart side of the wire.
- **The quick list is the same kind of thing as the banner, only browsable** — one cursor, no
  focus ring, keys owned by the surface's own policy. Its rungs are below. It is the **one state
  where the chrome gate does not apply**: with the list up its surface claims the arrows whether
  the transport chrome is showing or not, because the gate exists to leave the control row its
  keys and the list has already taken the screen from it (the surface hides the chrome as the
  list opens, for the same reason).
- **The zap banner is a readout, never a focus target.** It never receives focus, is never part of
  any focus ring, and pressing a zap key never reveals the transport chrome to show it — the banner
  itself is the only acknowledgement a keypress gets while the chrome is hidden, on every surface
  that draws one (see CLAUDE.md "The live chrome is one layout on every surface").

### The in-player quick list

Left (live, chrome hidden) or `GUIDE` opens a browsable list over the video. It is a **mode
stack**, not a three-column panel: `categories` → `channels` (each with a now-playing line) →
that channel's schedule for today. Right/OK descends, Left/Back ascends, and Back at the top
closes. Full behaviour, and the frozen `setQuickList` payload every surface renders it from, are
in docs/player.md "The quick list (Phase 6)"; what belongs here is the navigation model. Rendered
today by all four surfaces — the shared Flutter overlay, Android's Compose overlay (Phase 6b — the
key table with the list open is under "Android's key map" below), the Windows GDI overlay (6c) and
the Linux Lua OSD (6d).

**It also has a pointer/touch opener**: a quick-list button in the player's control row, in one
slot on every surface — immediately **left of the "Go to live" chip**, which itself sits left of
the favorite star — drawn only on a live stream with a zap session, at the row's ordinary button
geometry, tinted by nothing (it opens a panel; it is not a toggle). Pressing it is exactly
`zap:list` — except on the Windows native HWND surface, where it **toggles**
(`zap:list`/`zap:close`), because that surface alone keeps its chrome up over an open list and
the button therefore stays under the pointer. Everywhere else opening the list **stands the
chrome down** (for the reason in the bullet above), which takes the button off screen and makes
a second press impossible. Before it the list was keyboard/remote-only: a mouse or a finger had
no way to open it at all. It is a focus stop like the favorite star wherever the surface has a
focus ring; the glyph is each platform's **list** picture (Material `format_list_bulleted`,
Compose `Icons.AutoMirrored.Filled.List`, U+E2B8 in the Lua OSD, MDL2 `\xE8FD` in the GDI
overlay) — the **bolt** is the zapping-mode toggle, not this opener.

**Once it is open the pointer drives it too** — a click on a row is the keys' OK verbatim (cursor
to that row, then play it), and a wheel notch moves the cursor three rows. The wheel is **claimed**
from the enclosing `ListView` (`PointerSignalResolver.register`), or the page scrolls on the same
notch and fights the cursor re-centre. A press the rows do not claim — the panel's header/margin, or
the video outside it — **closes the list**, the way an outside click dismisses any popup. The opener
was the first half; without this the panel on screen was readable but not usable without a keyboard,
which on a desktop is the same as broken. **A row names itself — this is not geometry traversal**,
and no focus ring moves: the selection model is unchanged, and rows are still not focus targets. Only
the two surfaces that can host a Flutter or GDI overlay implement it today (the shared Flutter
overlay and the Windows GDI one); Android Compose and the Lua OSD are keyboard/keyring surfaces and
stay as they are. The arrows it *was* reached by are a separate matter, and the ordering there is
load-bearing: **an open list claims them even while the chrome is visible**, because the chrome can
come back *underneath* it — a mouse hover over the video reveals it — and a gate that asked
"chrome hidden?" first handed Up/Down to volume instead of the cursor. The native key ring already
ordered it `quick_list_open` before `controls_visible` (`zap_key_policy.h`); the Dart gate now
matches.

- **It is a selection model, and the strictest case of one in the app.** One cursor (an integer
  per mode), rows that are *not* focus targets, an explicit `itemExtent` so the reveal is exact
  `index * extent` arithmetic. That is not a stylistic choice here: the channels mode is routinely
  the whole 250k-channel catalog, Dart ships the surfaces a **window** of ~40 rows around the
  cursor, and a row outside that window does not exist to focus. The same reason the live tab and
  the EPG grid are selection models, at a larger scale.
- **It is a readout, not a focus target** — like the zap banner above. The Flutter overlay's panel
  holds no `FocusNode` at all and is `IgnorePointer`; the keys belong to the route's own
  `CallbackShortcuts` (and, on the natives, to their own key rings). Giving a row focus would
  fight the key policy that already owns the arrows on that surface.
- **The cursor clamps at both ends; it never wraps.** A deliberate divergence *back* from the
  player's Up/Down, which wrap: a bare video has no visible ends, a list does, and `zap:move`
  carries an arbitrary signed delta, so wrapping a 250k-row list on a page key would be a jump the
  opposite key cannot undo.
- **D-pad Up moves the highlight up; the dedicated channel keys move by one in list order.**
  `CHANNEL_UP`/`PAGE_UP` mean "the next channel", which is the next row *down* — the same meaning
  they have for playback. The arrows therefore send `zap:move:∓1` while the list is open, and the
  dedicated keys keep sending `zap:up`/`zap:down`. Both rules are decided in Dart; a surface sends
  the key it was pressed and holds none of the meaning.
- **The list's own Back rungs sit above the player's chrome ladder**, one peel per press, and are
  consumed before anything else can see the key:

  0. quick list, `schedule` mode → the **channels** mode;
  1. quick list, `channels` mode → the **categories** mode;
  2. quick list, `categories` mode → **closed**;
  3. …then the player's ordinary ladder (a half-typed digit buffer, then menu → info → hide →
     exit).

  A half-typed channel number still peels first, exactly as it does with no list open — the digit
  rung is above these, for the same reason it sits above `nextPlayerBackAction`'s ladder.
- **On the surfaces that own a key ring, every arrow is claimed while the list is open, whatever
  the chrome is doing.** The chrome gate exists because a hidden chrome means the arrows have no
  other job; an open list gives them one *regardless*, and handing Up back to the volume control
  mid-walk would be two cursors for one press. Linux implements this today (below); Kotlin and C++
  implement it when their renderers land.
- **Nothing changes channel while the list is up except an explicit OK on a row.** Digits move the
  cursor instead of zapping, "previous channel" is consumed and inert, and the zap banner hides —
  a list the user is reading must not have channels changing behind it.
- **With the list open, the arrows stop being chrome-gated.** They are contested only while the
  alternative is the transport control row; a list on screen makes them unambiguous, and handing
  Up to the control row there would move two cursors with one press. The same goes for
  Back/Escape, which the list claims with the chrome up because its rungs sit above the chrome
  ladder. That is a property of the list being visible, not of which surface drew it, so every
  renderer applies it.

### Windows' key map with the list open (`zap_key_policy.h`, implemented)

The native HWND surface's key ring (`windows/runner/zap_key_policy.h`, consulted in
`FlutterWindow::MessageHandler` before every other key branch, and again in each child `WndProc`
through `IsZapKeyPress` to decide whether the reveal-on-input post should fire) takes a
`quick_list_open` argument, read from the native mirror of `setQuickList`'s `open` — a
synchronous decision, for the same reason `digits_pending` is a mirror. With it set, the whole
frozen mapping applies:

| Key | List closed | List open |
| --- | --- | --- |
| Left | `zap:list` (chrome hidden only) | `zap:back` |
| Right | `zap:prev` (chrome hidden only) | `zap:descend` |
| Up / Down | `zap:up` / `zap:down` (chrome hidden only) | `zap:move:-1` / `zap:move:1` |
| Return / `VK_SELECT` | a pending digit buffer only | `zap:activate` |
| Escape / Backspace | a pending digit buffer, else the Back ladder below | `zap:back`, ahead of the ordinary back branch |
| Page Down / Page Up | `zap:up` / `zap:down` | `zap:move:39` / `zap:move:-39` - a **pageful**, not a row |
| Digits / numpad digits | `zap:digit:N` | `zap:digit:N` (Dart moves the cursor) |
| `G` | `zap:list` | `zap:close` |

**Escape below those two rungs is now the ordinary Back ladder, natively**: with no digit buffer
and no list open it peels **menu → info → hide chrome → exit**, one rung per press
(`windows/runner/player_back_policy.h`, a Win32-free mirror of Kotlin's
`nextPlayerBackAction`). It used to exit outright from any state. The ladder deliberately carries
no quick-list rung — the key ring above already claimed that press — and repeats are swallowed.
The runner also had to stop the child window procedures' posted reveal message from firing for
Escape (`SuppressesControlsReveal()`), or a press with the chrome hidden would raise the bars and
then hide the bars it had just raised, forever. Detail: docs/player.md "The Escape back ladder on
the native HWND surface".

Repeats: the cursor arrows repeat (holding one is how a long list is scanned, and the cursor
clamps rather than wraps); every other list key is **swallowed** on repeat — consumed with no
command, never let through — so a held key cannot leak into the overlay's own focus ring. `G` is
this surface's stand-in for a remote's `GUIDE`, which has no Win32 virtual-key code at all: the
same kind of stand-in the page keys make for a remote's channel keys, which is also why they run
*against* `CHANNEL_UP`/`CHANNEL_DOWN` instead of mirroring them, chosen against the
letters this screen already uses (F/M/I/S) and toggling, because a dedicated key that does
nothing the second time reads as a dead remote.

**The ring is a three-row model, and the VOD scrubber is its own row.** `FocusRowOf` puts Back on
row 0, the scrubber on row 1 (present only when `has_scrubber`, i.e. VOD/catch-up), and everything
else on row 2. Up/Down step one row at a time — transport → scrubber → Back, never skipping a row,
and live has no scrubber so Up/Down go Back ↔ transport exactly as the old two-row form did.
Left/Right **on the scrubber row seek** — the same `seekBack`/`seekForward` command the `-N`/`+N`
buttons send, in the device-wide step (Settings → "VOD seek step"), so the arrow is the scrub
gesture and never moves the ring; OK there is a deliberate no-op. Everywhere else Left/Right walk
the row you are on (and off Back into the transport row), unchanged. Detail: docs/player.md "The
VOD seek step and the selectable progress bar".

**The control row's focus ring now includes the quick-list opener, leftmost in the right
cluster**: quick list → "Go to live" → favourite star → speed/audio/CC → aspect → info →
fullscreen (`FocusableItems`), matching the visual order. It is an ordinary focus stop, exactly
like the star, and it is the one opener that **toggles** (`zap:list`/`zap:close`) — this surface
keeps its chrome up over an open list, so the button stays reachable under the pointer; a row press
answers "play this row", and a press the rows do not claim — the panel's margin, or the video
outside it — closes the list, the way an outside click closes any popup. Every other surface's opener
only opens, because opening stands their chrome down.

The rendered *panel* is a **selection model**, never a focus target — and its rows are a pointer
target and nothing more (a click names a row; it does not move a focus ring). That is what
`WS_EX_TRANSPARENT` was doing before the rows became clickable: with only the list (or the banner)
drawn, a mouse move over its band had to reach the video surface's `WM_MOUSEMOVE`, the only thing
that reveals the chrome. The **banner keeps that pass-through; the open list does not** — it drops
the style for as long as it is up so its rows take the press, and a press in its margin (or on the
video outside it, which the video surface handles) **closes the list** rather than falling through as
a chrome toggle. See docs/player.md "The quick list on the native HWND surface (Phase 6c)".

### Android's key map (`ZapKeyPolicy`, implemented)

`android/.../player/ZapKeyPolicy.kt` is a pure, Android-free policy object — consulted at the same
Activity boundary `PlayerBackPolicy`/`ReconnectPolicy` already are, pinned by plain-JUnit tests in
`ZapKeyPolicyTest` — and implements the rules above one key at a time:

| Key(s) | Chrome-gated? | Repeat |
| --- | --- | --- |
| Digits (`0`–`9`, numpad `0`–`9`) | No — always live | Swallowed (consumed, no command) |
| `CHANNEL_UP` / `PAGE_UP` | No | Passes through (`zap:up` on every repeat) |
| `CHANNEL_DOWN` / `PAGE_DOWN` | No | Passes through (`zap:down` on every repeat) |
| `LAST_CHANNEL` | No | Swallowed |
| D-pad Up | Yes — only while `live && !controlsVisible` | Passes through |
| D-pad Down | Yes — only while `live && !controlsVisible` | Passes through |
| D-pad Right (previous-channel) | Yes | Swallowed |
| D-pad Left (open the quick list) | Yes | Swallowed |
| `GUIDE` (toggle the quick list) | No — a dedicated key is unambiguous | Swallowed |
| OK / Enter / numpad Enter, while a digit is pending | No (digit-pending overrides chrome) | Swallowed |
| Back, while a digit is pending | No (digit-pending overrides chrome) | Swallowed |

**With the quick list open** (`decide(quickListOpen = true)`, Phase 6b) the same policy answers a
second, smaller table — and the chrome gate **does not apply to any of it**, because the gate
exists to leave the control row its keys and the list has already taken the screen from the
control row:

| Key(s) | Command | Repeat |
| --- | --- | --- |
| D-pad Up / Down | `zap:move:-1` / `zap:move:1` — the *highlight*, so the opposite sign to the channel keys beside them | Passes through |
| D-pad Left, Back | `zap:back` (one rung up the mode stack; at the top, close) | Swallowed |
| D-pad Right | `zap:descend` | Swallowed |
| OK / Enter / numpad Enter | `zap:activate` | Swallowed |
| `GUIDE` | `zap:close` | Swallowed |
| `CHANNEL_UP/DOWN`, `PAGE_UP/DOWN`, `LAST_CHANNEL`, digits | unchanged — Dart re-reads the same commands with the list open | unchanged |
| anything else | not claimed — the list is a readout over a running player, not a modal | — |

`QUICK_LIST_ENABLED` is now **true**. It gated Left and `GUIDE` out of the policy while Dart
answered `zap:list` "not consumed" — `dispatchKeyEvent` has to answer synchronously, so claiming
the key into a decided no-op would have silently broken Left's other job (revealing the chrome).
It stays as the one switch that removes the feature, and `ZapKeyPolicyTest` pins both settings.
Whether the list is open is read from the last `setQuickList` push **plus an optimistic mirror**
(`HdrPlayerActivity.zapQuickListOpenOptimistic`), the same shortcut the digit buffer takes and
for the same reason; only `zap:list`/`zap:close` move it, since whether `zap:back` or
`zap:activate` closes the list is a question about a mode stack only Dart holds.

**The list's Back rung *is* on `nextPlayerBackAction`'s ladder** (its top rung,
`PlayerBackAction.QuickListBack` → `zap:back`), unlike the digit rung below. The difference is the
one that kept digits out: a gesture Back has no digit buffer behind it, but it does have a visible
list to close, and leaving the list off the ladder would make it uncloseable on a phone using
gesture navigation. One press still peels one rung — `ZapKeyPolicy` claims a *key* Back outright
while the list is open, so `handleSystemBack` never runs for that press.

A digit-pending Back clears the buffer instead of peeling a chrome layer, but that rung is
`ZapKeyPolicy`'s alone — it is not added to `nextPlayerBackAction`'s ladder, because it only exists
on the key-dispatch path (a gesture Back has no digit buffer behind it) and a second copy there
would peel two layers for one press. Whether a digit is pending is read from a **native mirror** of
`setZapBanner`'s `digits` field plus a short-lived optimistic bit set the instant a digit is
dispatched (`HdrPlayerActivity.zapDigitsPendingOptimistic`) — not a round trip to Dart, since key
dispatch must return synchronously and Dart's authoritative answer is a frame or two away.

**The digit-entry buffer is one implementation, used in two places.** `kDigitEntryCommitDelay`
(idle timeout), `kDigitEntryMaxDigits` and the `kDigitEntryKeys` key map live in
`player/zap_command.dart` and are shared by `LiveFocusCoordinator` (the live tab's own digit entry)
— typing a channel number on a remote is the same gesture whether the list is on screen or the
player is fullscreen, and two copies of the timing would be two behaviours to learn. The one
difference is scope: the live tab's digit entry searches the whole visible list, while the
in-player buffer searches **only the launch range** — the list Up/Down is already walking. Falling
back to "the whole source" would land the player on a channel the cursor can't then step away from,
and the cross-source Favorites launch range has no single "whole source" to fall back to anyway. A
number no channel in range carries shows "No channel `N`" in the banner and leaves playback
untouched, exactly like a miss in the live tab.

#### Boxes that never deliver the rocker

Some Android TV boxes consume `CHANNEL_UP`/`CHANNEL_DOWN` in the system layer: the keys never reach
`dispatchKeyEvent`, so no ordinary app can bind them. (Verified on a 4K dongle: a key test shows
`channel_up`/`channel_down` only for an app holding the Accessibility "extended access" permission,
and Sparkle TV without it sees nothing either — same as this player.) That is a platform limit, not
a gap in `ZapKeyPolicy`, and it is not worth an `AccessibilityService` of our own: such a service
receives *all* input and has to be granted by the user.

The supported workaround is an external per-app remapper (Key Mapper, Button Mapper): map the
rocker to **`MEDIA_NEXT` / `MEDIA_PREVIOUS`**. Those are already bound on both surfaces —
`ZapKeyPolicy` treats 87/88 as channel up/down, and the live tab binds
`LogicalKeyboardKey.mediaTrackNext` / `mediaTrackPrevious` — so one mapping works in the channel
list *and* in fullscreen, on live and on VOD (where the same commands step titles). Mapping to
`PAGE_UP`/`PAGE_DOWN` also works in the player, but not in the list.

### Linux's key map (the Lua OSD, implemented)

`linux/mpv/iptvs_overlay.lua`'s `zap_key_command` is the same rule set again, in mpv's own key
vocabulary. What is structurally different from Android and Windows is **registration**: mpv's
forced bindings cannot fall through, so a key this overlay claims is a key mpv can never be given
back. The keys zapping *takes over* (digits, PageUp/Down, Enter, Backspace, and the quick list's
`g`) are therefore bound only while the current stream is live (`sync_zap_bindings`), and the keys
it merely *shares* (`ESC`, the four arrows) stay bound always, with their ordinary behaviour as the
policy's fallback. That second arrangement is also what makes the quick list need no bookkeeping:
the policy is consulted per press, so an arrow reverts to seek/volume the instant the pushed
`quickList.open` goes false.

| Key | Chrome-gated? | List closed | List open |
| --- | --- | --- | --- |
| D-pad Left | Yes | opens the list (`zap:list`); repeat swallowed | one rung up (`zap:back`); repeat swallowed |
| D-pad Right | Yes | previous channel; repeat swallowed | descend (`zap:descend`); repeat swallowed |
| D-pad Up / Down | Yes | channel up/down; repeats pass | move the highlight ∓1; repeats pass |
| `PGDWN` / `PGUP` | No | next / previous channel (Page Down advances) | page the highlight by a windowful: `zap:move:39` / `zap:move:-39` |
| Digits, numpad digits | No | number entry | number entry (Dart moves the cursor) |
| Enter / numpad Enter | No | commits a pending number | activates the selected row |
| `ESC` / Backspace | No | clears a pending number, else the Back ladder | one rung up, ahead of the ladder |
| `g` | No | opens the list | closes it |

**While the list is open the chrome gate stops applying to the arrows** — the list is the on-screen
cursor whether the bars are up or not. Opening the list also stands the chrome down once, on the
closed→open edge, because the panel draws over the bars and would otherwise bury the transport
row's buttons under something that has just taken its arrows away.

**`g` is Linux's `GUIDE` key.** Neither X11 nor Wayland has a `GUIDE` keysym, so a letter is the
only way to offer an opener that works with the chrome up; `g` is unbound in mpv's own defaults
(unlike `f`/`s`/`i`, which this overlay already claims), and it is registered per stream like every
other zap-only key, so VOD keeps whatever mpv would do with it. Pinned, with the whole matrix
above, by `linux/mpv/overlay_layout_test.lua`.
