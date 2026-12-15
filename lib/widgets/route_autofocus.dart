import 'package:flutter/widgets.dart';

/// A [Focus] whose autofocus is **route-aware**.
///
/// `Focus(autofocus: true)` claims primary focus the moment its widget attaches,
/// even when a modal route is already on top of its own. The boot-time "Update
/// available" dialog opens while the live catalogue is still loading, and the
/// channel list's autofocus then pulled the D-pad off the dialog onto the rows
/// behind it — reported on TV as "the focus lands on the channel list instead of
/// the update window". Flutter's autofocus is also one-shot: it is never
/// re-applied when the covering route closes, so a suppressed autofocus would
/// leave the list without focus after the dialog went away.
///
/// This widget does both: it takes focus only while its route is the current
/// one (or when there is no route, as in a bare `pumpWidget`), and when its
/// route becomes current again — a dialog or sheet on top was dismissed — it
/// hands focus back to [focusNode] unless something inside the route already
/// holds it (Flutter restores the previously focused child on pop).
class RouteAutofocus extends StatefulWidget {
  const RouteAutofocus({
    super.key,
    required this.focusNode,
    required this.child,
    this.onKeyEvent,
  });

  final FocusNode focusNode;
  final FocusOnKeyEventCallback? onKeyEvent;
  final Widget child;

  @override
  State<RouteAutofocus> createState() => _RouteAutofocusState();
}

class _RouteAutofocusState extends State<RouteAutofocus> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `ModalRoute.of` registers a dependency on the route's current-ness, so
    // this runs again when a dialog or sheet opens above us or closes over us.
    if (ModalRoute.of(context)?.isCurrent ?? true) {
      _takeFocusIfFree();
    }
  }

  /// Post-frame: the focus scope of a freshly pushed or popped route settles at
  /// the end of the frame, and a focus request made mid-build would be undone
  /// by that settle.
  void _takeFocusIfFree() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A route may have been pushed on top between the build and this callback
      // (the dialog opens on the very frame the catalogue arrives).
      if (ModalRoute.of(context)?.isCurrent == false) return;
      if (!widget.focusNode.canRequestFocus) return;
      final scope = FocusScope.of(context);
      final primary = FocusManager.instance.primaryFocus;
      // Something inside this route already owns the focus — a sibling control
      // or Flutter's own restoration after the dialog closed. Leave it alone.
      if (scope.hasFocus && primary != scope) return;
      widget.focusNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      // Deliberately not passed to `Focus`: its autofocus is not route-aware.
      onKeyEvent: widget.onKeyEvent,
      child: widget.child,
    );
  }
}
