import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants.dart';
import '../../src/rust/db/models.dart';
import '../../src/rust/importers/dxf_importer.dart';
import '../hardware/disto_hardware_service.dart';
import '../hardware/simulated_disto_service.dart';
import '../photo_measure/photo_measure_view.dart';
import '../projects/topo_project_controller.dart';
import 'station_transform_gizmo.dart';
import 'topo_canvas_painter.dart';

class TopoCanvasView extends StatefulWidget {
  final TopoProjectController controller;
  final DistoHardwareService? hardware;
  final bool isFacadeMode;

  const TopoCanvasView({
    super.key,
    required this.controller,
    this.hardware,
    this.isFacadeMode = false,
  });

  @override
  State<TopoCanvasView> createState() => _TopoCanvasViewState();
}

class _TopoCanvasViewState extends State<TopoCanvasView> {
  Offset _worldCenter = const Offset(
    AppConstants.defaultStationX,
    AppConstants.defaultStationY,
  );
  double _pixelsPerMeter = 45.0;
  double _scaleStartPpm = 45.0;
  Offset? _cursorWorld;
  bool _hasCentered = false;
  bool _showFacadeDepth = true;
  bool _showStationGizmo = false;
  Offset _stationDragWorld = Offset.zero;
  double _stationPreviewRotateRad = 0.0;
  final List<Offset> _freeMeasurePoints = [];
  final List<Offset> _freeAreaPoints = [];
  bool _rightMouseRotating = false;
  Offset? _rightMouseLastPos;
  Size _viewportSize = const Size(600, 500);

  Future<void> _commitStationRotation() async {
    final deltaRad = _stationPreviewRotateRad;
    if (deltaRad.abs() <= 1e-4) {
      if (_stationPreviewRotateRad != 0.0) {
        setState(() => _stationPreviewRotateRad = 0.0);
      }
      return;
    }
    final st = widget.controller.activeStation;
    setState(() => _stationPreviewRotateRad = 0.0);
    if (st == null || st.isLocked) return;
    await widget.controller.moveStationAndPoints(
      station: st,
      newX: st.x,
      newY: st.y,
      newZ: st.z,
      newG0Rad: st.g0Orientation + deltaRad,
    );
  }

  Future<void> _commitStationTranslation() async {
    final delta = _stationDragWorld;
    if (delta.distance <= 1e-4) {
      if (_stationDragWorld != Offset.zero) {
        setState(() => _stationDragWorld = Offset.zero);
      }
      return;
    }
    final st = widget.controller.activeStation;
    setState(() => _stationDragWorld = Offset.zero);
    if (st == null || st.isLocked) return;
    await widget.controller.moveStationAndPoints(
      station: st,
      newX: st.x + delta.dx,
      newY: st.y + delta.dy,
      newZ: st.z,
      newG0Rad: st.g0Orientation,
    );
  }

  Future<void> _nudgeActiveStation(double dxDir, double dyDir) async {
    final st = widget.controller.activeStation;
    if (st == null || st.isLocked) return;
    const stepM = 0.05; // 5 cm per tap
    await widget.controller.moveStationAndPoints(
      station: st,
      newX: st.x + dxDir * stepM,
      newY: st.y + dyDir * stepM,
      newZ: st.z,
      newG0Rad: st.g0Orientation,
    );
  }

  @override
  void didUpdateWidget(covariant TopoCanvasView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hasCentered &&
        !widget.isFacadeMode &&
        widget.controller.activeStation != null) {
      _worldCenter = Offset(
        widget.controller.activeStation!.x,
        widget.controller.activeStation!.y,
      );
      _hasCentered = true;
    }
    if (widget.isFacadeMode && !oldWidget.isFacadeMode) {
      _zoomExtents();
    }
  }

  Offset _screenToWorld(Offset localPos, Size size) {
    final wx =
        _worldCenter.dx + (localPos.dx - size.width / 2) / _pixelsPerMeter;
    final wy =
        _worldCenter.dy - (localPos.dy - size.height / 2) / _pixelsPerMeter;
    return Offset(wx, wy);
  }

  Offset _worldToScreen(double wx, double wy, Size size) {
    final sx = size.width / 2 + (wx - _worldCenter.dx) * _pixelsPerMeter;
    final sy = size.height / 2 - (wy - _worldCenter.dy) * _pixelsPerMeter;
    return Offset(sx, sy);
  }

  void _zoomExtents() {
    if (widget.isFacadeMode) {
      final fps = widget.controller.facadePoints;
      if (fps.isEmpty) {
        setState(() {
          _worldCenter = const Offset(5, 100);
          _pixelsPerMeter = 45.0;
        });
        return;
      }
      final minU = fps.map((p) => p.u).reduce(math.min);
      final maxU = fps.map((p) => p.u).reduce(math.max);
      final minV = fps.map((p) => p.v).reduce(math.min);
      final maxV = fps.map((p) => p.v).reduce(math.max);
      final spanU = math.max(maxU - minU, 4.0);
      final spanV = math.max(maxV - minV, 3.0);
      final ppm = math.min(
        (_viewportSize.width * 0.78) / spanU,
        (_viewportSize.height * 0.78) / spanV,
      ).clamp(2.0, 400.0);
      setState(() {
        _worldCenter = Offset((minU + maxU) / 2, (minV + maxV) / 2);
        _pixelsPerMeter = ppm;
      });
      return;
    }

    final xs = <double>[
      ...widget.controller.stations.map((s) => s.x),
      ...widget.controller.points.map((p) => p.x),
    ];
    final ys = <double>[
      ...widget.controller.stations.map((s) => s.y),
      ...widget.controller.points.map((p) => p.y),
    ];

    if (xs.isEmpty || ys.isEmpty) {
      setState(() {
        _worldCenter = const Offset(
          AppConstants.defaultStationX,
          AppConstants.defaultStationY,
        );
        _pixelsPerMeter = 45.0;
      });
      return;
    }

    final minX = xs.reduce(math.min);
    final maxX = xs.reduce(math.max);
    final minY = ys.reduce(math.min);
    final maxY = ys.reduce(math.max);

    final spanX = math.max(maxX - minX, 4.0);
    final spanY = math.max(maxY - minY, 4.0);

    final ppmX = (_viewportSize.width * 0.78) / spanX;
    final ppmY = (_viewportSize.height * 0.78) / spanY;
    final nextPpm = math.min(ppmX, ppmY).clamp(2.0, 400.0);

    setState(() {
      _worldCenter = Offset((minX + maxX) / 2, (minY + maxY) / 2);
      _pixelsPerMeter = nextPpm;
    });
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final zoomFactor = event.scrollDelta.dy < 0 ? 1.15 : (1.0 / 1.15);
      final before = _screenToWorld(event.localPosition, _viewportSize);
      final nextPpm = (_pixelsPerMeter * zoomFactor).clamp(2.0, 600.0);
      setState(() {
        _pixelsPerMeter = nextPpm;
        final after = _screenToWorld(event.localPosition, _viewportSize);
        _worldCenter += before - after;
      });
    }
  }

  MeasuredPointDto? _findNearestPoint(Offset tapPos) {
    MeasuredPointDto? best;
    double bestDist = 18.0;
    for (final pt in widget.controller.points) {
      final s = _worldToScreen(pt.x, pt.y, _viewportSize);
      final d = (s - tapPos).distance;
      if (d < bestDist) {
        bestDist = d;
        best = pt;
      }
    }
    return best;
  }

  DxfVertex? _findNearestOsnapVertex(Offset tapPos) {
    if (!widget.controller.osnapEnabled) return null;
    DxfVertex? best;
    double bestDist = 18.0;
    for (final v in widget.controller.osnapVertices) {
      final s = _worldToScreen(v.x, v.y, _viewportSize);
      final d = (s - tapPos).distance;
      if (d < bestDist) {
        bestDist = d;
        best = v;
      }
    }
    return best;
  }

  double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final lenSq = ab.dx * ab.dx + ab.dy * ab.dy;
    if (lenSq < 1e-6) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / lenSq)
        .clamp(0.0, 1.0);
    final proj = Offset(a.dx + t * ab.dx, a.dy + t * ab.dy);
    return (p - proj).distance;
  }

  ManualEntityDto? _findNearestManualEntity(Offset tapPos) {
    final ptMap = {
      for (final p in widget.controller.points) p.observationId.toInt(): p,
    };
    ManualEntityDto? best;
    double bestDist = 20.0;
    for (final ent in widget.controller.manualEntities) {
      if (ent.entityType == 'TEXT_FREE' ||
          ent.entityType == 'TEXT_NOTE' ||
          ent.entityType == 'SITE_NOTE') {
        final s = _worldToScreen(ent.x, ent.y, _viewportSize);
        final d = (s - tapPos).distance;
        if (d < bestDist) {
          bestDist = d;
          best = ent;
        }
      } else {
        final ids = (jsonDecode(ent.pointIdsJson) as List)
            .map((e) => (e as num).toInt())
            .toList();
        for (var i = 0; i + 1 < ids.length; i++) {
          final p1 = ptMap[ids[i]];
          final p2 = ptMap[ids[i + 1]];
          if (p1 == null || p2 == null) continue;
          final d = _distToSegment(
            tapPos,
            _worldToScreen(p1.x, p1.y, _viewportSize),
            _worldToScreen(p2.x, p2.y, _viewportSize),
          );
          if (d < bestDist) {
            bestDist = d;
            best = ent;
          }
        }
      }
    }
    return best;
  }

  StationDto? _findNearestStation(Offset screenPos) {
    StationDto? best;
    double bestDist = 20.0;
    for (final s in widget.controller.stations) {
      final sp = _worldToScreen(s.x, s.y, _viewportSize);
      final d = (sp - screenPos).distance;
      if (d < bestDist) {
        bestDist = d;
        best = s;
      }
    }
    return best;
  }

  void _showStationQuickSheet(StationDto s) {
    final isMoved = (s.x - s.calcX).abs() > 1e-4 ||
        (s.y - s.calcY).abs() > 1e-4 ||
        (s.z - s.calcZ).abs() > 1e-4 ||
        (s.g0Orientation - s.calcG0Orientation).abs() > 1e-5;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Station ${s.name}${s.isActive ? " (Active)" : ""}',
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'X=${s.x.toStringAsFixed(3)}  Y=${s.y.toStringAsFixed(3)}  Z=${s.z.toStringAsFixed(3)}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!s.isActive)
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        await widget.controller.selectActiveStation(s);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.check_circle_outline, size: 16),
                      label: const Text('Activer'),
                    ),
                  FilledButton.icon(
                    onPressed: s.isLocked
                        ? null
                        : () async {
                            if (!s.isActive) {
                              await widget.controller.selectActiveStation(s);
                            }
                            setState(() => _showStationGizmo = true);
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                    icon: const Icon(Icons.control_camera, size: 16),
                    label: const Text('Gizmo Déplacer / Pivoter'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await widget.controller
                          .setStationLocked(s, !s.isLocked);
                      if (s.isLocked && s.isActive) {
                        setState(() => _showStationGizmo = true);
                      } else if (!s.isLocked && s.isActive) {
                        setState(() => _showStationGizmo = false);
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    icon: Icon(
                      s.isLocked ? Icons.lock_open : Icons.lock,
                      size: 16,
                    ),
                    label: Text(s.isLocked ? 'Déverrouiller' : 'Verrouiller'),
                  ),
                  if (isMoved)
                    OutlinedButton.icon(
                      onPressed: () async {
                        await widget.controller.resetStationToCalculated(s);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.restore, size: 16),
                      label: const Text('Position calculée'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleTapUp(TapUpDetails details) async {
    if (widget.isFacadeMode) return;
    final tool = widget.controller.manualTool;
    if (tool == ManualEditTool.none) {
      final tappedSt = _findNearestStation(details.localPosition);
      if (tappedSt != null) {
        _showStationQuickSheet(tappedSt);
        return;
      }
    }
    final tappedPt = _findNearestPoint(details.localPosition);
    final world = _screenToWorld(details.localPosition, _viewportSize);

    if (tool == ManualEditTool.connect) {
      if (tappedPt != null) {
        widget.controller
            .toggleManualConnectPoint(tappedPt.observationId.toInt());
      }
      return;
    }

    if (tool == ManualEditTool.arc3) {
      if (tappedPt != null) {
        widget.controller
            .toggleManualConnectPoint(tappedPt.observationId.toInt());
        if (widget.controller.manualConnectIds.length == 3) {
          await widget.controller.commitManualArc3();
        }
      }
      return;
    }

    if (tool == ManualEditTool.manualPoint) {
      final snap = _findNearestOsnapVertex(details.localPosition);
      final x = tappedPt?.x ?? snap?.x ?? world.dx;
      final y = tappedPt?.y ?? snap?.y ?? world.dy;
      final z = tappedPt?.z ??
          snap?.z ??
          (widget.controller.activeStation?.z ?? AppConstants.defaultStationZ);
      await _showManualPointDialog(initialX: x, initialY: y, initialZ: z);
      return;
    }

    if (tool == ManualEditTool.freeText) {
      final snap = _findNearestOsnapVertex(details.localPosition);
      final x = tappedPt?.x ?? snap?.x ?? world.dx;
      final y = tappedPt?.y ?? snap?.y ?? world.dy;
      final z = tappedPt?.z ??
          snap?.z ??
          (widget.controller.activeStation?.z ?? AppConstants.defaultStationZ);
      await _showFreeTextDialog(x: x, y: y, z: z);
      return;
    }

    if (tool == ManualEditTool.siteNote) {
      final snap = _findNearestOsnapVertex(details.localPosition);
      final x = tappedPt?.x ?? snap?.x ?? world.dx;
      final y = tappedPt?.y ?? snap?.y ?? world.dy;
      final z = tappedPt?.z ??
          snap?.z ??
          (widget.controller.activeStation?.z ?? AppConstants.defaultStationZ);
      await _showSiteNoteDialog(x: x, y: y, z: z);
      return;
    }

    if (tool == ManualEditTool.deleteLink) {
      final ent = _findNearestManualEntity(details.localPosition);
      if (ent != null) {
        await widget.controller.deleteManualEntity(ent.id.toInt());
      }
      return;
    }

    if (tool == ManualEditTool.measure2Pts) {
      final pt = tappedPt != null
          ? Offset(tappedPt.x, tappedPt.y)
          : Offset(world.dx, world.dy);
      setState(() => _freeMeasurePoints.add(pt));
      return;
    }

    if (tool == ManualEditTool.areaCalc) {
      final pt = tappedPt != null
          ? Offset(tappedPt.x, tappedPt.y)
          : Offset(world.dx, world.dy);
      setState(() => _freeAreaPoints.add(pt));
      return;
    }

    if (tool == ManualEditTool.photoPoint) {
      await _addPhotoAtPoint(
        x: tappedPt?.x ?? world.dx,
        y: tappedPt?.y ?? world.dy,
        z: tappedPt?.z ??
            (widget.controller.activeStation?.z ??
                AppConstants.defaultStationZ),
      );
      return;
    }

    // Normal mode: check if user clicked a SITE_NOTE pin first
    final nearEnt = _findNearestManualEntity(details.localPosition);
    if (nearEnt != null && nearEnt.entityType == 'SITE_NOTE') {
      await _showExistingSiteNoteDialog(nearEnt);
      return;
    }

    if (tappedPt != null) {
      widget.controller.selectPoint(tappedPt.observationId.toInt());
      if (tappedPt.code.toUpperCase() == 'PHOTO') {
        await _openPhotoForPoint(tappedPt);
      }
    }
  }

  Future<void> _addPhotoAtPoint({
    required double x,
    required double y,
    required double z,
  }) async {
    String? pickedPath;
    final isMobile = defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (isMobile) {
      final src = await showDialog<ImageSource>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Photo au point'),
          content: const Text('Choisissez la source de la photo :'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuler'),
            ),
            TextButton.icon(
              onPressed: () => Navigator.pop(ctx, ImageSource.gallery),
              icon: const Icon(Icons.photo_library),
              label: const Text('Galerie'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, ImageSource.camera),
              icon: const Icon(Icons.camera_alt),
              label: const Text('Caméra'),
            ),
          ],
        ),
      );
      if (src == null) return;
      final xfile = await ImagePicker().pickImage(source: src, imageQuality: 88);
      pickedPath = xfile?.path;
    } else {
      final res = await FilePicker.pickFiles(type: FileType.image);
      pickedPath = res.firstOrNull?.path;
    }
    if (pickedPath == null || !mounted) return;

    final capCtrl = TextEditingController(
      text: 'Photo ${widget.controller.photos.length + 1}',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Légende de la photo'),
        content: TextField(
          controller: capCtrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nom / Légende'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
    final caption = capCtrl.text.trim();
    capCtrl.dispose();
    if (ok != true || !mounted) return;

    await widget.controller.importPhotoFromPath(
      pickedPath,
      caption.isEmpty ? 'Photo terrain' : caption,
    );
    final addedPhoto = widget.controller.photos.lastOrNull;
    final label = addedPhoto != null
        ? 'PHOTO:${addedPhoto.id}:${addedPhoto.caption}'
        : caption;
    await widget.controller.addManualPoint(
      pointNumber: widget.controller.nextPointNumber,
      x: x,
      y: y,
      z: z,
      code: 'PHOTO',
      label: label,
    );
    widget.controller.setManualTool(ManualEditTool.none);
  }

  Future<void> _openPhotoForPoint(MeasuredPointDto pt) async {
    ProjectPhotoDto? target;
    if (pt.label.startsWith('PHOTO:')) {
      final parts = pt.label.split(':');
      if (parts.length >= 2) {
        final pid = int.tryParse(parts[1]);
        target = widget.controller.photos
            .where((p) => p.id.toInt() == pid)
            .firstOrNull;
      }
    }
    target ??= widget.controller.photos.lastOrNull;
    if (target == null || !mounted) return;
    final hw = widget.hardware ?? SimulatedDistoService();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(
              target!.caption.isEmpty
                  ? 'Photo ${pt.pointNumber}'
                  : target.caption,
            ),
          ),
          body: PhotoMeasureView(
            controller: widget.controller,
            hardware: hw,
            initialPhoto: target,
          ),
        ),
      ),
    );
  }

  Future<void> _showManualPointDialog({
    required double initialX,
    required double initialY,
    required double initialZ,
  }) async {
    final numCtrl =
        TextEditingController(text: widget.controller.nextPointNumber);
    final xCtrl = TextEditingController(text: initialX.toStringAsFixed(3));
    final yCtrl = TextEditingController(text: initialY.toStringAsFixed(3));
    final zCtrl = TextEditingController(text: initialZ.toStringAsFixed(3));
    final codeCtrl = TextEditingController(text: '0102');
    final labelCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Point manuel (X, Y, Z)'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: numCtrl,
                      decoration: const InputDecoration(labelText: 'N° Point'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: codeCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Code (4 chiffres)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: xCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'X (m)'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: yCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Y (m)'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: zCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Z (m)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(labelText: 'Libellé'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Créer point'),
          ),
        ],
      ),
    );

    if (ok == true) {
      await widget.controller.addManualPoint(
        x: double.tryParse(xCtrl.text.replaceAll(',', '.')) ?? initialX,
        y: double.tryParse(yCtrl.text.replaceAll(',', '.')) ?? initialY,
        z: double.tryParse(zCtrl.text.replaceAll(',', '.')) ?? initialZ,
        pointNumber: numCtrl.text,
        code: codeCtrl.text,
        label: labelCtrl.text,
      );
    }

    numCtrl.dispose();
    xCtrl.dispose();
    yCtrl.dispose();
    zCtrl.dispose();
    codeCtrl.dispose();
    labelCtrl.dispose();
  }

  Future<void> _showFreeTextDialog({
    required double x,
    required double y,
    required double z,
  }) async {
    final textCtrl = TextEditingController();
    final angleCtrl = TextEditingController(text: '0');
    final sizeCtrl = TextEditingController(text: '13');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Texte libre (DXF TEXT)'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: textCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Texte',
                  hintText: 'Ex: RUE VICTOR HUGO',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: angleCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: 'Orientation (°)'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: sizeCtrl,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Taille (px)'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Placer'),
          ),
        ],
      ),
    );

    if (ok == true && textCtrl.text.trim().isNotEmpty) {
      await widget.controller.addManualFreeText(
        text: textCtrl.text,
        x: x,
        y: y,
        z: z,
        angleDeg: double.tryParse(angleCtrl.text.replaceAll(',', '.')) ?? 0.0,
        fontSize: double.tryParse(sizeCtrl.text.replaceAll(',', '.')) ?? 13.0,
      );
    }

    textCtrl.dispose();
    angleCtrl.dispose();
    sizeCtrl.dispose();
  }

  Future<void> _showSiteNoteDialog({
    required double x,
    required double y,
    required double z,
  }) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Note de chantier'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'Commentaire détaillé',
            hintText: 'Ex: Regard bloqué, hauteur sous plafond 2.50m...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Épingler'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await widget.controller.addSiteNote(text: ctrl.text, x: x, y: y, z: z);
    }
    ctrl.dispose();
  }

  Future<void> _showExistingSiteNoteDialog(ManualEntityDto note) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.push_pin, color: Color(0xFFFF7043)),
            SizedBox(width: 8),
            Text('Note de chantier'),
          ],
        ),
        content: Text(note.textContent),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await widget.controller.deleteManualEntity(note.id.toInt());
            },
            child: const Text('Supprimer', style: TextStyle(color: Colors.red)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  Future<void> _showFacadeSetupDialog() async {
    final pts = widget.controller.points;
    if (pts.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Mesurez au moins 2 points pour définir la façade.'),
        ),
      );
      return;
    }

    final selectedIds = <int>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Définir le Plan Vertical de Façade'),
          content: SizedBox(
            width: 380,
            height: 320,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sélectionnez 2 points (axe exact) ou N points (ajustement moindres carrés) :',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    children: pts.map((p) {
                      final id = p.observationId.toInt();
                      return CheckboxListTile(
                        dense: true,
                        title: Text(
                            '${p.pointNumber} ${p.code.isNotEmpty ? "[${p.code}]" : ""}'),
                        subtitle: Text(
                            'X:${p.x.toStringAsFixed(2)} Y:${p.y.toStringAsFixed(2)} Z:${p.z.toStringAsFixed(2)}'),
                        value: selectedIds.contains(id),
                        onChanged: (v) {
                          setDialogState(() {
                            if (v == true) {
                              selectedIds.add(id);
                            } else {
                              selectedIds.remove(id);
                            }
                          });
                        },
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: selectedIds.length >= 2
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: const Text('Projeter la façade'),
            ),
          ],
        ),
      ),
    );

    if (ok == true) {
      await widget.controller.defineFacadePlane(selectedIds.toList());
      _zoomExtents();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tool = widget.controller.manualTool;

    return LayoutBuilder(
      builder: (context, constraints) {
        _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        final isSunlight = !isDark &&
            Theme.of(context).scaffoldBackgroundColor == Colors.white;
        return Container(
          decoration: BoxDecoration(
            color: isDark
                ? const Color(0xFF0E1218)
                : (isSunlight ? Colors.white : const Color(0xFFFAFBFC)),
            border: Border.all(
              color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.1),
            ),
            borderRadius: BorderRadius.circular(10),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Listener(
                onPointerSignal: _onPointerSignal,
                onPointerDown: (event) {
                  if (!widget.isFacadeMode &&
                      (event.buttons & kSecondaryMouseButton) != 0) {
                    _rightMouseRotating = true;
                    _rightMouseLastPos = event.localPosition;
                    setState(() => _stationPreviewRotateRad = 0.0);
                  }
                },
                onPointerMove: (event) {
                  if (!_rightMouseRotating || _rightMouseLastPos == null) return;
                  final st = widget.controller.activeStation;
                  if (st == null || st.isLocked) {
                    return;
                  }
                  final stPos = _worldToScreen(st.x, st.y, _viewportSize);
                  final prev = _rightMouseLastPos!;
                  final curr = event.localPosition;
                  double d;
                  if ((curr - stPos).distance > 12.0 &&
                      (prev - stPos).distance > 12.0) {
                    final a1 = math.atan2(prev.dy - stPos.dy, prev.dx - stPos.dx);
                    final a2 = math.atan2(curr.dy - stPos.dy, curr.dx - stPos.dx);
                    d = a2 - a1;
                    while (d > math.pi) {
                      d -= 2 * math.pi;
                    }
                    while (d < -math.pi) {
                      d += 2 * math.pi;
                    }
                  } else {
                    d = (curr.dx - prev.dx) * 0.008;
                  }
                  _rightMouseLastPos = curr;
                  setState(() => _stationPreviewRotateRad += d);
                },
                onPointerUp: (_) async {
                  if (_rightMouseRotating) {
                    _rightMouseRotating = false;
                    _rightMouseLastPos = null;
                    await _commitStationRotation();
                  }
                },
                onPointerCancel: (_) {
                  if (_rightMouseRotating) {
                    _rightMouseRotating = false;
                    _rightMouseLastPos = null;
                    setState(() => _stationPreviewRotateRad = 0.0);
                  }
                },
                child: MouseRegion(
                  onHover: (event) {
                    setState(() {
                      _cursorWorld =
                          _screenToWorld(event.localPosition, _viewportSize);
                    });
                  },
                  onExit: (_) => setState(() => _cursorWorld = null),
                  child: GestureDetector(
                    onTapUp: _handleTapUp,
                    onScaleStart: (_) {
                      _scaleStartPpm = _pixelsPerMeter;
                    },
                    onScaleUpdate: (details) {
                      if (_rightMouseRotating) return;
                      setState(() {
                        if ((details.scale - 1.0).abs() > 0.001) {
                          _pixelsPerMeter =
                              (_scaleStartPpm * details.scale).clamp(2.0, 600.0);
                        }
                        _worldCenter -= Offset(
                          details.focalPointDelta.dx / _pixelsPerMeter,
                          -details.focalPointDelta.dy / _pixelsPerMeter,
                        );
                      });
                    },
                    onScaleEnd: (_) async {
                      await _commitStationRotation();
                    },
                    child: CustomPaint(
                      size: _viewportSize,
                      painter: TopoCanvasPainter(
                        stations: widget.controller.stations,
                        activeStation: widget.controller.activeStation,
                        points: widget.controller.points,
                        manualEntities: widget.controller.manualEntities,
                        underlays: widget.controller.underlays,
                        underlayOpacity: widget.controller.underlayOpacity,
                        underlayGreyscale: widget.controller.underlayGreyscale,
                        cadScene: widget.controller.cadScene,
                        hiddenLayers: Set.of(widget.controller.hiddenLayers),
                        selectedPointId: widget.controller.selectedPointId,
                        manualConnectIds: widget.controller.manualConnectIds,
                        isFacadeMode: widget.isFacadeMode,
                        facadePoints: widget.controller.facadePoints,
                        showFacadeDepth: _showFacadeDepth,
                        isMeasure2Pts: tool == ManualEditTool.measure2Pts,
                        areaBadge: widget.controller.areaBadge,
                        worldCenter: _worldCenter,
                        pixelsPerMeter: _pixelsPerMeter,
                        isDark: isDark,
                        isSunlight: isSunlight,
                        liveLaserPoint: widget.controller.liveLaserPoint,
                        facadePlane: widget.controller.facadePlane,
                        stationPreviewRotationRad: _stationPreviewRotateRad,
                        stationPreviewDragWorld: _stationDragWorld,
                        freeMeasurePoints: _freeMeasurePoints,
                        freeAreaPoints: _freeAreaPoints,
                      ),
                    ),
                  ),
                ),
              ),
              if (!widget.isFacadeMode &&
                  _showStationGizmo &&
                  widget.controller.activeStation != null &&
                  !widget.controller.activeStation!.isLocked)
                StationTransformGizmo(
                  screenCenter: _worldToScreen(
                    widget.controller.activeStation!.x,
                    widget.controller.activeStation!.y,
                    _viewportSize,
                  ),
                  previewRotationRad: _stationPreviewRotateRad,
                  previewDragScreen: Offset(
                    _stationDragWorld.dx * _pixelsPerMeter,
                    -_stationDragWorld.dy * _pixelsPerMeter,
                  ),
                  onRotateDelta: (d) =>
                      setState(() => _stationPreviewRotateRad += d),
                  onRotateEnd: _commitStationRotation,
                  onTranslateDelta: (screenDelta) {
                    setState(() {
                      _stationDragWorld += Offset(
                        screenDelta.dx / _pixelsPerMeter,
                        -screenDelta.dy / _pixelsPerMeter,
                      );
                    });
                  },
                  onTranslateEnd: _commitStationTranslation,
                  onNudge: _nudgeActiveStation,
                ),
              if ((tool == ManualEditTool.measure2Pts &&
                      _freeMeasurePoints.isNotEmpty) ||
                  (tool == ManualEditTool.areaCalc &&
                      _freeAreaPoints.isNotEmpty))
                Positioned(
                  bottom: 14,
                  right: 14,
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      setState(() {
                        if (tool == ManualEditTool.measure2Pts) {
                          _freeMeasurePoints.clear();
                        } else {
                          _freeAreaPoints.clear();
                        }
                      });
                    },
                    icon: const Icon(Icons.clear, size: 16),
                    label: const Text('Effacer mesure'),
                  ),
                ),
              if (_stationPreviewRotateRad.abs() > 1e-4)
                Positioned(
                  top: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'Pivot nuage: ${(_stationPreviewRotateRad * 180 / math.pi).toStringAsFixed(1)}°',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ),

              // Top toolbar: Manual editing / Facade setup + Zoom étendu (never overlapping!)
              Positioned(
                top: 8,
                left: 8,
                right: 8,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: widget.isFacadeMode
                            ? Card(
                                margin: EdgeInsets.zero,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      FilledButton.tonalIcon(
                                        onPressed: _showFacadeSetupDialog,
                                        icon: const Icon(Icons.straighten,
                                            size: 16),
                                        label: Text(
                                          widget.controller.facadePlane == null
                                              ? 'Définir façade'
                                              : 'Redéfinir façade',
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      FilterChip(
                                        label: const Text('Profondeur W',
                                            style: TextStyle(fontSize: 11)),
                                        selected: _showFacadeDepth,
                                        onSelected: (v) => setState(
                                            () => _showFacadeDepth = v),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : Card(
                                margin: EdgeInsets.zero,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 4),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                              ChoiceChip(
                                label: const Text('Relier',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.connect,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v ? ManualEditTool.connect : ManualEditTool.none,
                                ),
                              ),
                              if (tool == ManualEditTool.connect &&
                                  widget.controller.manualConnectIds.length >= 2)
                                FilledButton(
                                  onPressed: () => widget.controller
                                      .commitManualConnectPolyline(),
                                  child: Text(
                                    'Tracer (${widget.controller.manualConnectIds.length})',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                              ChoiceChip(
                                label: const Text('Arc 3 pts',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.arc3,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v ? ManualEditTool.arc3 : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Point',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.manualPoint,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.manualPoint
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Texte libre',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.freeText,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.freeText
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Note',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.siteNote,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.siteNote
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Suppr.',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.deleteLink,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.deleteLink
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Photo',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.photoPoint,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.photoPoint
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Mesure',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.measure2Pts,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.measure2Pts
                                      : ManualEditTool.none,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Surface',
                                    style: TextStyle(fontSize: 11)),
                                selected: tool == ManualEditTool.areaCalc,
                                visualDensity: VisualDensity.compact,
                                onSelected: (v) => widget.controller.setManualTool(
                                  v
                                      ? ManualEditTool.areaCalc
                                      : ManualEditTool.none,
                                ),
                              ),
                              if (widget.controller.activeStation != null)
                                ChoiceChip(
                                  label: Text(
                                    widget.controller.activeStation!.isLocked
                                        ? 'Station 🔒'
                                        : 'Gizmo Station',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  selected: _showStationGizmo &&
                                      !widget.controller.activeStation!.isLocked,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: widget
                                          .controller.activeStation!.isLocked
                                      ? null
                                      : (v) => setState(
                                            () => _showStationGizmo = v,
                                          ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filledTonal(
                      tooltip: 'Zoom étendu',
                      onPressed: _zoomExtents,
                      icon: const Icon(Icons.fit_screen, size: 20),
                    ),
                  ],
                ),
              ),

              if (widget.isFacadeMode && widget.controller.facadePlane == null)
                Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Aucun plan de façade défini.',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 8),
                          FilledButton.icon(
                            onPressed: _showFacadeSetupDialog,
                            icon: const Icon(Icons.straighten),
                            label: const Text('Sélectionner 2+ points de façade'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // Zoom étendu integrated in top toolbar above.
              Positioned(
                bottom: 10,
                left: 10,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: (isDark ? Colors.black : Colors.white)
                        .withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: (isDark ? Colors.white : Colors.black)
                          .withValues(alpha: 0.12),
                    ),
                  ),
                  child: Text(
                    _cursorWorld == null
                        ? (widget.isFacadeMode ? 'U: —   Z: —' : 'X: —   Y: —')
                        : (widget.isFacadeMode
                            ? 'U: ${_cursorWorld!.dx.toStringAsFixed(2)} m   Z: ${_cursorWorld!.dy.toStringAsFixed(2)} m'
                            : 'X: ${_cursorWorld!.dx.toStringAsFixed(2)} m   Y: ${_cursorWorld!.dy.toStringAsFixed(2)} m'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
