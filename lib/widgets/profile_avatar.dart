import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../data/diagnostics_log.dart';
import '../l10n/app_localizations.dart';

/// Cycling avatar palette shared by the boot-time profile picker and the
/// channel list's AppBar avatar.
const kProfileAvatarColors = [
  Color(0xFF2D6BE4),
  Color(0xFFE34040),
  Color(0xFF2DBE8C),
  Color(0xFFE87C26),
  Color(0xFF8B5CF6),
  Color(0xFFE84393),
];

Color profileAvatarColor(int colorIndex) =>
    kProfileAvatarColors[colorIndex % kProfileAvatarColors.length];

/// Stable palette slot for a cloud profile, derived from its id so the colour
/// doesn't shift when the account's profile list is reordered. (Local profiles
/// store an explicit colorIndex instead.)
int profileColorIndexFor(String id) {
  var h = 0;
  for (final c in id.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h % kProfileAvatarColors.length;
}

enum ProfileMenuAction { changeProfile, settings, profileSettings }

/// The avatar menu's entries, in the order the button shows them.
///
/// One list for both ways in — the AppBar avatar and the MENU-key / F10
/// shortcut (see [showProfileMenu]) — so a new entry cannot appear in one and
/// be missing from the other.
List<PopupMenuEntry<ProfileMenuAction>> _profileMenuItems({
  VoidCallback? onChangeProfile,
  VoidCallback? onProfileSettings,
  VoidCallback? onSettings,
  required AppLocalizations l10n,
}) => [
  if (onChangeProfile != null)
    PopupMenuItem(
      value: ProfileMenuAction.changeProfile,
      child: Row(
        children: [
          const Icon(Icons.switch_account_outlined, size: 18),
          const SizedBox(width: 10),
          Text(l10n.profileMenuChange),
        ],
      ),
    ),
  if (onSettings != null)
    PopupMenuItem(
      value: ProfileMenuAction.settings,
      child: Row(
        children: [
          const Icon(Icons.settings_outlined, size: 18),
          const SizedBox(width: 10),
          Text(l10n.settingsTitle),
        ],
      ),
    ),
  if (onProfileSettings != null)
    PopupMenuItem(
      value: ProfileMenuAction.profileSettings,
      child: Row(
        children: [
          const Icon(Icons.cloud_sync_outlined, size: 18),
          const SizedBox(width: 10),
          Text(l10n.profileMenuCloudSync),
        ],
      ),
    ),
];

void _profileMenuSelected(
  ProfileMenuAction? action, {
  VoidCallback? onChangeProfile,
  VoidCallback? onProfileSettings,
  VoidCallback? onSettings,
}) {
  switch (action) {
    case ProfileMenuAction.changeProfile:
      onChangeProfile?.call();
    case ProfileMenuAction.settings:
      onSettings?.call();
    case ProfileMenuAction.profileSettings:
      onProfileSettings?.call();
    case null:
      break;
  }
}

/// Opens the same menu the avatar opens, anchored at [anchor] in the nearest
/// overlay's coordinates.
///
/// This is the **remote/keyboard path to Settings**: the avatar lives in the
/// AppBar, and from the channel list the D-pad reaches it only after walking to
/// the top of the list — on a television that is a long scroll for a control
/// used once in a session. The MENU key (many TV remotes) and F10 (keyboards)
/// open it from anywhere in the screen instead.
Future<void> showProfileMenu(
  BuildContext context, {
  required Offset anchor,
  VoidCallback? onChangeProfile,
  VoidCallback? onProfileSettings,
  VoidCallback? onSettings,
}) async {
  final overlay =
      Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final items = _profileMenuItems(
    onChangeProfile: onChangeProfile,
    onProfileSettings: onProfileSettings,
    onSettings: onSettings,
    l10n: AppLocalizations.of(context),
  );
  if (items.isEmpty) return;
  DiagnosticsLog.instance.add(
    'profile',
    'menu open anchor=${anchor.dx.toStringAsFixed(0)},'
    '${anchor.dy.toStringAsFixed(0)} '
    'overlay=${overlay.size.width.toStringAsFixed(0)}x'
    '${overlay.size.height.toStringAsFixed(0)} items=${items.length}',
  );
  final action = await showMenu<ProfileMenuAction>(
    context: context,
    position: RelativeRect.fromLTRB(
      anchor.dx,
      anchor.dy,
      overlay.size.width - anchor.dx,
      overlay.size.height - anchor.dy,
    ),
    items: items,
  );
  DiagnosticsLog.instance.add(
    'profile',
    'menu closed action=${action?.name ?? 'dismissed'}',
  );
  _profileMenuSelected(
    action,
    onChangeProfile: onChangeProfile,
    onProfileSettings: onProfileSettings,
    onSettings: onSettings,
  );
}

/// The AppBar avatar: the active profile's initial in its colour, opening a
/// dropdown with "Change profile", "Settings" (global), and "Cloud sync" (the
/// cloud/pairing screen; always wired since option D).
class ProfileAvatarButton extends StatefulWidget {
  final String? profileName;
  final int colorIndex;
  final VoidCallback? onChangeProfile;
  final VoidCallback? onProfileSettings;
  final VoidCallback? onSettings;

  const ProfileAvatarButton({
    super.key,
    required this.profileName,
    required this.colorIndex,
    required this.onChangeProfile,
    required this.onProfileSettings,
    this.onSettings,
  });

  @override
  State<ProfileAvatarButton> createState() => _ProfileAvatarButtonState();
}

class _ProfileAvatarButtonState extends State<ProfileAvatarButton> {
  final GlobalKey _buttonKey = GlobalKey();
  int? _pointer;
  Offset? _downPosition;
  bool _menuOpen = false;

  static void _log(String message) =>
      DiagnosticsLog.instance.add('profile', message);

  Future<void> _openMenu() async {
    if (_menuOpen) return;
    final buttonContext = _buttonKey.currentContext;
    final box = buttonContext?.findRenderObject() as RenderBox?;
    final overlay =
        buttonContext == null
        ? null
        : Navigator.of(buttonContext).overlay?.context.findRenderObject()
            as RenderBox?;
    if (buttonContext == null || box == null || overlay == null) {
      _log(
        'avatar tap ignored box=${box != null} overlay=${overlay != null}',
      );
      return;
    }
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final anchor = Offset(origin.dx, origin.dy + box.size.height);
    _log(
      'avatar tap origin=${origin.dx.toStringAsFixed(0)},'
      '${origin.dy.toStringAsFixed(0)} '
      'box=${box.size.width.toStringAsFixed(0)}x'
      '${box.size.height.toStringAsFixed(0)}',
    );
    _menuOpen = true;
    try {
      await showProfileMenu(
        buttonContext,
        anchor: anchor,
        onChangeProfile: widget.onChangeProfile,
        onProfileSettings: widget.onProfileSettings,
        onSettings: widget.onSettings,
      );
    } finally {
      _menuOpen = false;
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryMouseButton) == 0) {
      return;
    }
    _pointer = event.pointer;
    _downPosition = event.position;
    _log('avatar pointer down');
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    final down = _downPosition;
    _pointer = null;
    _downPosition = null;
    final delta = down == null ? null : (event.position - down).distance;
    _log(
      'avatar pointer up delta=${delta?.toStringAsFixed(1) ?? 'none'}',
    );
    if (delta != null && delta <= 24) {
      // Open on release (a normal click), using the raw pointer pair: the
      // Flutter tap recognizer stopped firing for this button after the native
      // player closed even though pointer-down reached it. [_menuOpen] keeps
      // the IconButton's own onPressed and keyboard activation from opening a
      // second menu.
      unawaited(_openMenu());
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _pointer) {
      _pointer = null;
      _downPosition = null;
      _log('avatar pointer cancel');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final name =
        (widget.profileName?.isNotEmpty == true) ? widget.profileName! : null;
    final initial = name != null ? name[0].toUpperCase() : null;
    final color = profileAvatarColor(widget.colorIndex);
    final label = name ?? l10n.profileDefaultName;

    return Center(
      child: Listener(
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: IconButton(
          key: _buttonKey,
          tooltip: label,
          onPressed: () => unawaited(_openMenu()),
          padding: const EdgeInsets.all(8),
          icon: CircleAvatar(
            radius: 16,
            backgroundColor: color,
            child: initial != null
                ? Text(
                    initial,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                : const Icon(
                    Icons.person_outline,
                    color: Colors.white,
                    size: 18,
                  ),
          ),
        ),
      ),
    );
  }
}
