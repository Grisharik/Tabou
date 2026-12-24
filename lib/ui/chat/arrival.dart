import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';

/// Lets a message that was sent just now rise from the input field, and the
/// reply to it fade in. Messages that were there before simply stand still.
class Arrival extends StatefulWidget {
  const Arrival({required this.message, required this.child, super.key});
  final ChatMessage message;
  final Widget child;

  /// Rows are built anew when the list jumps or scrolls; they arrive once.
  static String? _lastSent, _lastReply;

  @override
  State<Arrival> createState() => _ArrivalState();
}

class _ArrivalState extends State<Arrival>
    with SingleTickerProviderStateMixin {
  late final bool _sent = widget.message.role == MessageRole.user;
  AnimationController? _anim;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final m = widget.message;
    if (m.isEvent || (!_sent && m.status != MessageStatus.streaming)) return;
    if (m.id == (_sent ? Arrival._lastSent : Arrival._lastReply)) return;
    final age = DateTime.now().difference(m.createdAt);
    if (age.isNegative || age > const Duration(seconds: 2)) return;
    _sent ? Arrival._lastSent = m.id : Arrival._lastReply = m.id;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _anim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 340))
      ..forward();
  }

  @override
  void dispose() {
    _anim?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final anim = _anim;
    if (anim == null) return widget.child;
    if (!_sent) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: const Interval(.4, 1)),
        child: widget.child,
      );
    }
    return AnimatedBuilder(
      animation: anim,
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(anim.value);
        return Opacity(
          opacity: (anim.value * 3).clamp(0, 1),
          // Taking up its room bit by bit moves the messages above smoothly.
          child: Align(
            alignment: Alignment.topRight,
            heightFactor: t,
            child: Transform.translate(
              offset: Offset(0, 24 * (1 - t)),
              child: Transform.scale(
                scale: .92 + .08 * t,
                alignment: Alignment.bottomRight,
                child: child,
              ),
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}
