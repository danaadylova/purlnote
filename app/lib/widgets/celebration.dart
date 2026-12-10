import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';

/// A short celebration when a project is moved to Finished: confetti in the
/// app's colours falls behind a plum card that says so. It shows over every
/// screen, so it carries on while the edit screen closes, and goes away by
/// itself after a few seconds or on a tap. With reduced motion turned on,
/// only the card fades in and out.
void showFinishedCelebration(BuildContext context, String projectName) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  late final OverlayEntry entry;
  var removed = false;
  void remove() {
    if (removed) return;
    removed = true;
    entry.remove();
  }

  entry = OverlayEntry(builder: (_) => _Celebration(projectName: projectName, onDone: remove));
  overlay.insert(entry);
}

class _Celebration extends StatefulWidget {
  const _Celebration({required this.projectName, required this.onDone});

  final String projectName;
  final VoidCallback onDone;

  @override
  State<_Celebration> createState() => _CelebrationState();
}

class _CelebrationState extends State<_Celebration> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );

  /// The same pattern of confetti each time, so it looks considered.
  final List<_Piece> _pieces = _Piece.scatter(Random(11), count: 56);

  @override
  void initState() {
    super.initState();
    _controller.forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onDone,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          // In over the first 12%, out over the last 15%.
          final shown = t < 0.12 ? t / 0.12 : (t > 0.85 ? (1 - t) / 0.15 : 1.0);
          final pop = still ? 1.0 : 0.7 + 0.3 * Curves.elasticOut.transform(min(t / 0.35, 1.0));
          return Stack(
            children: [
              Positioned.fill(child: ColoredBox(color: PurlnoteColors.plum.withValues(alpha: 0.18 * shown))),
              if (!still) Positioned.fill(child: CustomPaint(painter: _ConfettiPainter(_pieces, t))),
              Center(
                child: Opacity(
                  opacity: shown.clamp(0.0, 1.0),
                  child: Transform.scale(scale: pop, child: _Card(projectName: widget.projectName)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.projectName});

  final String projectName;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: 'Finished! $projectName',
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 300),
          padding: const EdgeInsets.fromLTRB(32, 28, 32, 26),
          decoration: BoxDecoration(
            gradient: plumGlowBand,
            borderRadius: BorderRadius.circular(28),
            boxShadow: const [BoxShadow(color: Color(0x553B1C34), blurRadius: 30, offset: Offset(0, 12))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.celebration, size: 46, color: PurlnoteColors.marigold),
              const SizedBox(height: 12),
              const Text(
                'Finished!',
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: PurlnoteColors.cream),
              ),
              if (projectName.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  projectName,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17, color: PurlnoteColors.blush),
                ),
              ],
              const SizedBox(height: 4),
              const Text('Off the needles', style: TextStyle(fontSize: 14, color: PurlnoteColors.lilacMist)),
            ],
          ),
        ),
      ),
    );
  }
}

/// One bit of confetti: where it starts, how it falls and how it looks.
class _Piece {
  const _Piece({
    required this.x,
    required this.delay,
    required this.speed,
    required this.drift,
    required this.spin,
    required this.size,
    required this.color,
    required this.round,
  });

  static const _colors = [
    PurlnoteColors.marigold,
    PurlnoteColors.blush,
    PurlnoteColors.lilacMist,
    PurlnoteColors.mossLight,
    PurlnoteColors.plumGlow,
    PurlnoteColors.marigoldDark,
  ];

  static List<_Piece> scatter(Random random, {required int count}) {
    double between(double low, double high) => low + random.nextDouble() * (high - low);
    return [
      for (var i = 0; i < count; i++)
        _Piece(
          x: random.nextDouble(),
          delay: between(0, 0.3),
          speed: between(0.8, 1.25),
          drift: between(-0.06, 0.06),
          spin: between(-3, 3),
          size: between(7, 13),
          color: _colors[i % _colors.length],
          round: i % 4 == 0,
        ),
    ];
  }

  /// Across the screen, 0 to 1.
  final double x;

  /// How long after the start it begins to fall, as a share of the whole.
  final double delay;
  final double speed;

  /// How far it sways sideways, as a share of the width.
  final double drift;

  /// Turns over the fall.
  final double spin;
  final double size;
  final Color color;
  final bool round;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.pieces, this.t);

  final List<_Piece> pieces;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final fade = t > 0.8 ? (1 - t) / 0.2 : 1.0;
    final paint = Paint();
    for (final piece in pieces) {
      final fall = ((t - piece.delay) / (1 - piece.delay)).clamp(0.0, 1.0);
      if (fall <= 0) continue;
      final x = (piece.x + piece.drift * sin(fall * pi * 3)) * size.width;
      final y = (-0.05 + fall * piece.speed * 1.1) * size.height;
      paint.color = piece.color.withValues(alpha: fade.clamp(0.0, 1.0));
      canvas
        ..save()
        ..translate(x, y)
        ..rotate(piece.spin * fall * 2 * pi);
      if (piece.round) {
        canvas.drawCircle(Offset.zero, piece.size / 2.4, paint);
      } else {
        final rect = Rect.fromCenter(center: Offset.zero, width: piece.size, height: piece.size * 0.45);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(1.5)), paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.t != t;
}
