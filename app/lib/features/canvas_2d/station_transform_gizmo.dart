import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Interactive CAD/point-cloud transform gizmo (outer rotation ring + 4 nudge
/// arrows + central translation handle), modeled after Leica/CAD manipulators.
class StationTransformGizmo extends StatefulWidget {
  final Offset screenCenter;
  final double previewRotationRad;
  final Offset previewDragScreen;
  final void Function(double deltaRad) onRotateDelta;
  final VoidCallback onRotateEnd;
  final void Function(Offset screenDelta) onTranslateDelta;
  final VoidCallback onTranslateEnd;
  final void Function(double dxScreenDir, double dyScreenDir) onNudge;

  const StationTransformGizmo({
    super.key,
    required this.screenCenter,
    required this.previewRotationRad,
    required this.previewDragScreen,
    required this.onRotateDelta,
    required this.onRotateEnd,
    required this.onTranslateDelta,
    required this.onTranslateEnd,
    required this.onNudge,
  });

  @override
  State<StationTransformGizmo> createState() => _StationTransformGizmoState();
}

class _StationTransformGizmoState extends State<StationTransformGizmo> {
  static const double _outerRadius = 74.0;
  static const double _centerRadius = 22.0;

  double? _lastRingAngle;

  @override
  Widget build(BuildContext context) {
    final center = widget.screenCenter + widget.previewDragScreen;
    final boxSize = (_outerRadius + 24) * 2;
    final half = boxSize / 2;

    return Positioned(
      left: center.dx - half,
      top: center.dy - half,
      width: boxSize,
      height: boxSize,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Outer rotation ring gesture area
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (details) {
              final v = details.localPosition - Offset(half, half);
              _lastRingAngle = math.atan2(v.dy, v.dx);
            },
            onPanUpdate: (details) {
              final v = details.localPosition - Offset(half, half);
              if (v.distance < _centerRadius + 6) return;
              final ang = math.atan2(v.dy, v.dx);
              if (_lastRingAngle != null) {
                var delta = ang - _lastRingAngle!;
                while (delta > math.pi) {
                  delta -= 2 * math.pi;
                }
                while (delta < -math.pi) {
                  delta += 2 * math.pi;
                }
                // Screen Y is down, world Y is up, G0 is clockwise from North:
                // dragging clockwise gives delta > 0, which increases G0 clockwise.
                widget.onRotateDelta(delta);
              }
              _lastRingAngle = ang;
            },
            onPanEnd: (_) {
              _lastRingAngle = null;
              widget.onRotateEnd();
            },
            onPanCancel: () {
              _lastRingAngle = null;
              widget.onRotateEnd();
            },
            child: CustomPaint(
              size: Size(boxSize, boxSize),
              painter: _GizmoRingPainter(
                outerRadius: _outerRadius,
                centerRadius: _centerRadius,
                rotationRad: widget.previewRotationRad,
              ),
            ),
          ),

          // 4 directional nudge arrows (5 cm step)
          Positioned(
            top: half - 50,
            child: _NudgeArrow(
              icon: Icons.arrow_drop_up,
              onTap: () => widget.onNudge(0, 1),
            ),
          ),
          Positioned(
            bottom: half - 50,
            child: _NudgeArrow(
              icon: Icons.arrow_drop_down,
              onTap: () => widget.onNudge(0, -1),
            ),
          ),
          Positioned(
            left: half - 50,
            child: _NudgeArrow(
              icon: Icons.arrow_left,
              onTap: () => widget.onNudge(-1, 0),
            ),
          ),
          Positioned(
            right: half - 50,
            child: _NudgeArrow(
              icon: Icons.arrow_right,
              onTap: () => widget.onNudge(1, 0),
            ),
          ),

          // Central translation handle
          GestureDetector(
            onPanUpdate: (details) => widget.onTranslateDelta(details.delta),
            onPanEnd: (_) => widget.onTranslateEnd(),
            onPanCancel: () => widget.onTranslateEnd(),
            child: Container(
              width: _centerRadius * 2,
              height: _centerRadius * 2,
              decoration: BoxDecoration(
                color: const Color(0xFF5C6BC0),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2.5),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black45,
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: Center(
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NudgeArrow extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _NudgeArrow({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 28,
            color: const Color(0xFF7986CB),
          ),
        ),
      ),
    );
  }
}

class _GizmoRingPainter extends CustomPainter {
  final double outerRadius;
  final double centerRadius;
  final double rotationRad;

  const _GizmoRingPainter({
    required this.outerRadius,
    required this.centerRadius,
    required this.rotationRad,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // Subtle translucent disc inside ring
    canvas.drawCircle(
      center,
      outerRadius,
      Paint()..color = const Color(0xFF5C6BC0).withValues(alpha: 0.08),
    );

    // Outer rotation ring
    canvas.drawCircle(
      center,
      outerRadius,
      Paint()
        ..color = const Color(0xFF7986CB)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0,
    );

    // Rotation knob indicator on the ring
    final knobPos = Offset(
      center.dx + outerRadius * math.cos(rotationRad - math.pi / 2),
      center.dy + outerRadius * math.sin(rotationRad - math.pi / 2),
    );
    canvas.drawCircle(
      knobPos,
      7,
      Paint()..color = const Color(0xFF7986CB),
    );
    canvas.drawCircle(
      knobPos,
      7,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _GizmoRingPainter oldDelegate) =>
      oldDelegate.rotationRad != rotationRad ||
      oldDelegate.outerRadius != outerRadius;
}
