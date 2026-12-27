import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/topo_api.dart' as rust_api;
import '../../src/rust/coding/geometry.dart';
import '../../src/rust/db/models.dart';
import '../../src/rust/math/cogo.dart';
import '../projects/topo_project_controller.dart';
import '../settings/settings_service.dart';

class CogoDialog extends StatefulWidget {
  final TopoProjectController controller;

  const CogoDialog({super.key, required this.controller});

  @override
  State<CogoDialog> createState() => _CogoDialogState();
}

class _CogoDialogState extends State<CogoDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;

  final _pointNameCtrl = TextEditingController();

  String? _i1Key, _i2Key, _i3Key, _i4Key;
  String? _pTargetKey, _pSegAKey, _pSegBKey;
  ProjectionResultDto? _projRes;

  final List<int> _offsetIds = [];
  final _offsetDistCtrl = TextEditingController(text: '0.20');
  bool _offsetLeft = true;
  bool _offsetClosed = false;

  String? _divAKey, _divBKey;
  final _divPartsCtrl = TextEditingController(text: '4');

  // Rayonnement (Polaire)
  String? _rayOriginKey;
  final _rayGisCtrl = TextEditingController(text: '0.000');
  final _rayDhCtrl = TextEditingController(text: '5.000');
  final _rayDzCtrl = TextEditingController(text: '0.000');

  // Inverse & point sur segment
  String? _invAKey, _invBKey;
  final _segDistCtrl = TextEditingController(text: '1.000');

  String? _statusMsg;

  bool get _useGon => SettingsService.instance.angleUnit == AngleUnit.gon;
  String get _angleSym => _useGon ? 'gon' : '°';

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 6, vsync: this);
    final pts = widget.controller.points;
    final sts = widget.controller.stations;
    final allKeys = <String>[
      ...sts.map((s) => 'S:${s.id}'),
      ...pts.map((p) => 'P:${p.observationId}'),
    ];
    if (allKeys.length >= 4) {
      _i1Key = allKeys[0];
      _i2Key = allKeys[1];
      _i3Key = allKeys[2];
      _i4Key = allKeys[3];
    }
    if (allKeys.length >= 3) {
      _pTargetKey = allKeys[2];
      _pSegAKey = allKeys[0];
      _pSegBKey = allKeys[1];
    }
    if (allKeys.length >= 2) {
      _divAKey = allKeys[0];
      _divBKey = allKeys[1];
      _invAKey = allKeys[0];
      _invBKey = allKeys[1];
    }
    if (allKeys.isNotEmpty) {
      _rayOriginKey = allKeys.first;
    }
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _pointNameCtrl.dispose();
    _offsetDistCtrl.dispose();
    _divPartsCtrl.dispose();
    _rayGisCtrl.dispose();
    _rayDhCtrl.dispose();
    _rayDzCtrl.dispose();
    _segDistCtrl.dispose();
    super.dispose();
  }

  ({String label, double x, double y, double z})? _resolveKey(String? key) {
    if (key == null) return null;
    if (key.startsWith('P:')) {
      final id = int.tryParse(key.substring(2));
      final pt = widget.controller.points
          .where((p) => p.observationId.toInt() == id)
          .firstOrNull;
      if (pt == null) return null;
      return (label: pt.pointNumber, x: pt.x, y: pt.y, z: pt.z);
    }
    if (key.startsWith('S:')) {
      final id = int.tryParse(key.substring(2));
      final st = widget.controller.stations
          .where((s) => s.id.toInt() == id)
          .firstOrNull;
      if (st == null) return null;
      return (label: 'Station ${st.name}', x: st.x, y: st.y, z: st.z);
    }
    return null;
  }

  MeasuredPointDto _asTempPointDto(
      ({String label, double x, double y, double z}) t) {
    return MeasuredPointDto(
      observationId: 0,
      projectId: widget.controller.activeProject?.id ?? 0,
      surveyId: widget.controller.activeSurvey?.id ?? 0,
      stationId: widget.controller.activeStation?.id ?? 0,
      pointNumber: t.label,
      hzRad: 0,
      vRad: math.pi / 2,
      slopeDist: 0,
      targetHeight: 0,
      x: t.x,
      y: t.y,
      z: t.z,
      code: '',
      label: '',
      mode: 'PLAN',
      isReferencePoint: false,
      timestamp: '',
    );
  }

  String _nextTargetName() {
    final custom = _pointNameCtrl.text.trim();
    return custom.isEmpty ? widget.controller.nextPointNumber : custom;
  }

  void _clearCustomNameAfterCreate() {
    if (_pointNameCtrl.text.trim().isNotEmpty) {
      _pointNameCtrl.clear();
    }
  }

  Widget _targetPicker(
    String label,
    String? value,
    ValueChanged<String?> onChanged,
  ) {
    final pts = widget.controller.points;
    final sts = widget.controller.stations;
    return DropdownButtonFormField<String>(
      initialValue: _resolveKey(value) != null ? value : null,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: [
        ...sts.map(
          (s) => DropdownMenuItem<String>(
            value: 'S:${s.id}',
            child: Text(
              'Station ${s.name} (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)})',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        ...pts.map(
          (p) => DropdownMenuItem<String>(
            value: 'P:${p.observationId}',
            child: Text(
              '${p.pointNumber} (${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)})',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      onChanged: onChanged,
    );
  }

  Future<void> _runIntersection() async {
    final t1 = _resolveKey(_i1Key);
    final t2 = _resolveKey(_i2Key);
    final t3 = _resolveKey(_i3Key);
    final t4 = _resolveKey(_i4Key);
    if (t1 == null || t2 == null || t3 == null || t4 == null) return;
    try {
      final inter = await rust_api.cogoLineIntersection(
        p1: CadPoint3D(x: t1.x, y: t1.y, z: t1.z),
        p2: CadPoint3D(x: t2.x, y: t2.y, z: t2.z),
        p3: CadPoint3D(x: t3.x, y: t3.y, z: t3.z),
        p4: CadPoint3D(x: t4.x, y: t4.y, z: t4.z),
      );
      final name = _nextTargetName();
      await widget.controller.addManualPoint(
        pointNumber: name,
        x: inter.x,
        y: inter.y,
        z: (t1.z + t3.z) / 2.0,
        code: '',
        label: 'COGO Intersect',
      );
      _clearCustomNameAfterCreate();
      setState(() => _statusMsg =
          'Intersection créée : $name (${inter.x.toStringAsFixed(3)}, ${inter.y.toStringAsFixed(3)})');
    } catch (e) {
      setState(() => _statusMsg = 'Erreur : $e');
    }
  }

  Future<void> _runProjection() async {
    final tp = _resolveKey(_pTargetKey);
    final ta = _resolveKey(_pSegAKey);
    final tb = _resolveKey(_pSegBKey);
    if (tp == null || ta == null || tb == null) return;
    try {
      final res = await rust_api.cogoProjectPoint(
        p: CadPoint3D(x: tp.x, y: tp.y, z: tp.z),
        a: CadPoint3D(x: ta.x, y: ta.y, z: ta.z),
        b: CadPoint3D(x: tb.x, y: tb.y, z: tb.z),
      );
      setState(() {
        _projRes = res;
        _statusMsg = null;
      });
    } catch (e) {
      setState(() => _statusMsg = 'Erreur : $e');
    }
  }

  Future<void> _runOffset() async {
    final pts = widget.controller.points
        .where((p) => _offsetIds.contains(p.observationId.toInt()))
        .toList();
    if (pts.length < 2) return;
    final dist =
        double.tryParse(_offsetDistCtrl.text.replaceAll(',', '.')) ?? 0.2;
    try {
      final n = await widget.controller.cogoOffsetPoints(
        sourcePoints: pts,
        distance: dist,
        left: _offsetLeft,
        closed: _offsetClosed,
      );
      setState(() => _statusMsg = '$n point(s) d\'offset créé(s).');
    } catch (e) {
      setState(() => _statusMsg = 'Erreur : $e');
    }
  }

  Future<void> _runDivide() async {
    final ta = _resolveKey(_divAKey);
    final tb = _resolveKey(_divBKey);
    if (ta == null || tb == null) return;
    final parts = int.tryParse(_divPartsCtrl.text) ?? 4;
    try {
      final n = await widget.controller.cogoDivideSegment(
        a: _asTempPointDto(ta),
        b: _asTempPointDto(tb),
        parts: parts,
      );
      setState(() => _statusMsg = '$n point(s) intermédiaire(s) créé(s).');
    } catch (e) {
      setState(() => _statusMsg = 'Erreur : $e');
    }
  }

  Future<void> _runRayonnement() async {
    final orig = _resolveKey(_rayOriginKey);
    if (orig == null) return;
    final gisVal =
        double.tryParse(_rayGisCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final dh = double.tryParse(_rayDhCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final dz = double.tryParse(_rayDzCtrl.text.replaceAll(',', '.')) ?? 0.0;
    if (dh <= 0) {
      setState(() => _statusMsg = 'Distance Dh doit être > 0.');
      return;
    }
    final gisDeg = _useGon ? gisVal * 0.9 : gisVal;
    final gisRad = gisDeg * math.pi / 180.0;
    final nx = orig.x + dh * math.sin(gisRad);
    final ny = orig.y + dh * math.cos(gisRad);
    final nz = orig.z + dz;
    final name = _nextTargetName();
    await widget.controller.addManualPoint(
      pointNumber: name,
      x: nx,
      y: ny,
      z: nz,
      code: '',
      label: 'COGO Rayon.',
    );
    _clearCustomNameAfterCreate();
    setState(() => _statusMsg =
        'Point rayonné créé : $name (${nx.toStringAsFixed(3)}, ${ny.toStringAsFixed(3)}, ${nz.toStringAsFixed(3)})');
  }

  Future<void> _createPointAlongSegment({required bool midpoint}) async {
    final a = _resolveKey(_invAKey);
    final b = _resolveKey(_invBKey);
    if (a == null || b == null) return;
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    final dz = b.z - a.z;
    final dh = math.sqrt(dx * dx + dy * dy);
    if (dh < 1e-6) return;
    final t = midpoint
        ? 0.5
        : ((double.tryParse(_segDistCtrl.text.replaceAll(',', '.')) ?? 1.0) /
            dh);
    final nx = a.x + dx * t;
    final ny = a.y + dy * t;
    final nz = a.z + dz * t;
    final name = _nextTargetName();
    await widget.controller.addManualPoint(
      pointNumber: name,
      x: nx,
      y: ny,
      z: nz,
      code: '',
      label: midpoint ? 'COGO Milieu' : 'COGO Seg.',
    );
    _clearCustomNameAfterCreate();
    setState(() => _statusMsg =
        'Point créé : $name (${nx.toStringAsFixed(3)}, ${ny.toStringAsFixed(3)})');
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.controller.points;
    final invA = _resolveKey(_invAKey);
    final invB = _resolveKey(_invBKey);
    double? invDh, invDi, invDz, invGisDisplay, invSlopePct;
    if (invA != null && invB != null) {
      final dx = invB.x - invA.x;
      final dy = invB.y - invA.y;
      invDz = invB.z - invA.z;
      invDh = math.sqrt(dx * dx + dy * dy);
      invDi = math.sqrt(invDh * invDh + invDz * invDz);
      var gDeg = math.atan2(dx, dy) * 180.0 / math.pi;
      if (gDeg < 0) gDeg += 360.0;
      invGisDisplay = _useGon ? gDeg * 10.0 / 9.0 : gDeg;
      invSlopePct = invDh > 1e-6 ? (invDz / invDh) * 100.0 : 0.0;
    }

    return AlertDialog(
      title: const Text('Calculs COGO (Géométrie Topographique)'),
      content: SizedBox(
        width: 700,
        height: 490,
        child: Column(
          children: [
            TextField(
              controller: _pointNameCtrl,
              decoration: InputDecoration(
                labelText:
                    'Nom du point créé (vide = auto: ${widget.controller.nextPointNumber})',
                isDense: true,
                prefixIcon: const Icon(Icons.label_outline, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            TabBar(
              controller: _tabCtrl,
              isScrollable: true,
              tabs: const [
                Tab(text: 'Intersection'),
                Tab(text: 'Projection'),
                Tab(text: 'Offset'),
                Tab(text: 'Division'),
                Tab(text: 'Rayonnement'),
                Tab(text: 'Inverse / Seg.'),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  // 1. Intersection
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                                child: _targetPicker('Droite 1 - Pt A', _i1Key,
                                    (v) => setState(() => _i1Key = v))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _targetPicker('Droite 1 - Pt B', _i2Key,
                                    (v) => setState(() => _i2Key = v))),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                                child: _targetPicker('Droite 2 - Pt C', _i3Key,
                                    (v) => setState(() => _i3Key = v))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _targetPicker('Droite 2 - Pt D', _i4Key,
                                    (v) => setState(() => _i4Key = v))),
                          ],
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _runIntersection,
                          child: const Text('Calculer et créer le point'),
                        ),
                      ],
                    ),
                  ),

                  // 2. Projection
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _targetPicker('Point / Station à projeter', _pTargetKey,
                            (v) => setState(() => _pTargetKey = v)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                                child: _targetPicker('Segment A', _pSegAKey,
                                    (v) => setState(() => _pSegAKey = v))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _targetPicker('Segment B', _pSegBKey,
                                    (v) => setState(() => _pSegBKey = v))),
                          ],
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _runProjection,
                          child: const Text('Projeter sur le segment'),
                        ),
                        if (_projRes != null) ...[
                          const SizedBox(height: 10),
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'Abscisse : ${_projRes!.abscissa.toStringAsFixed(3)} m\n'
                                    'Déport perpendiculaire : ${_projRes!.offset.toStringAsFixed(3)} m '
                                    '(${_projRes!.offset >= 0 ? "Gauche" : "Droite"})\n'
                                    'Pied : X=${_projRes!.footX.toStringAsFixed(3)}, Y=${_projRes!.footY.toStringAsFixed(3)}',
                                    style: const TextStyle(
                                        fontFamily: 'monospace'),
                                  ),
                                  const SizedBox(height: 8),
                                  FilledButton.tonalIcon(
                                    onPressed: () async {
                                      final name = _nextTargetName();
                                      final pt = _resolveKey(_pTargetKey);
                                      await widget.controller.addManualPoint(
                                        x: _projRes!.footX,
                                        y: _projRes!.footY,
                                        z: pt?.z ?? 0.0,
                                        pointNumber: name,
                                        code: '',
                                        label: 'COGO Proj.',
                                      );
                                      _clearCustomNameAfterCreate();
                                      if (mounted) {
                                        setState(() => _statusMsg =
                                            'Point projeté enregistré : $name');
                                      }
                                    },
                                    icon: const Icon(Icons.add_location_alt,
                                        size: 16),
                                    label: const Text(
                                        'Enregistrer ce point sur le relevé'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // 3. Offset
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 140,
                            child: TextField(
                              controller: _offsetDistCtrl,
                              decoration: const InputDecoration(
                                  labelText: 'Décalage (m)', isDense: true),
                            ),
                          ),
                          ChoiceChip(
                            label: const Text('Gauche'),
                            selected: _offsetLeft,
                            onSelected: (_) =>
                                setState(() => _offsetLeft = true),
                          ),
                          ChoiceChip(
                            label: const Text('Droite'),
                            selected: !_offsetLeft,
                            onSelected: (_) =>
                                setState(() => _offsetLeft = false),
                          ),
                          FilterChip(
                            label: const Text('Fermé'),
                            selected: _offsetClosed,
                            onSelected: (v) =>
                                setState(() => _offsetClosed = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: ListView(
                          children: pts.map((p) {
                            final id = p.observationId.toInt();
                            return CheckboxListTile(
                              dense: true,
                              title: Text(p.pointNumber),
                              value: _offsetIds.contains(id),
                              onChanged: (v) {
                                setState(() {
                                  if (v == true) {
                                    _offsetIds.add(id);
                                  } else {
                                    _offsetIds.remove(id);
                                  }
                                });
                              },
                            );
                          }).toList(),
                        ),
                      ),
                      FilledButton(
                        onPressed: _runOffset,
                        child: const Text('Créer polyligne parallèle'),
                      ),
                    ],
                  ),

                  // 4. Division
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                                child: _targetPicker('Point / Station A',
                                    _divAKey, (v) => setState(() => _divAKey = v))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _targetPicker('Point / Station B',
                                    _divBKey, (v) => setState(() => _divBKey = v))),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _divPartsCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              labelText: 'Nombre de parties (N)'),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _runDivide,
                          child: const Text('Créer les N-1 points'),
                        ),
                      ],
                    ),
                  ),

                  // 5. Rayonnement (Polaire)
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _targetPicker('Départ (Point ou Station)',
                            _rayOriginKey,
                            (v) => setState(() => _rayOriginKey = v)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _rayGisCtrl,
                                decoration: InputDecoration(
                                    labelText: 'Gisement ($_angleSym)',
                                    isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _rayDhCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Distance Dh (m)', isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _rayDzCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'ΔZ (m)', isDense: true),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _runRayonnement,
                          child: const Text('Calculer et créer le point'),
                        ),
                      ],
                    ),
                  ),

                  // 6. Inverse & Point sur segment
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                                child: _targetPicker('Origine A', _invAKey,
                                    (v) => setState(() => _invAKey = v))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _targetPicker('Extrémité B', _invBKey,
                                    (v) => setState(() => _invBKey = v))),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (invDh != null)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Text(
                                'Dh : ${invDh.toStringAsFixed(4)} m  •  Di : ${invDi!.toStringAsFixed(4)} m\n'
                                'ΔZ : ${invDz!.toStringAsFixed(4)} m  •  Pente : ${invSlopePct!.toStringAsFixed(2)} %\n'
                                'Gisement A→B : ${invGisDisplay!.toStringAsFixed(4)} $_angleSym',
                                style: const TextStyle(
                                    fontFamily: 'monospace', fontSize: 12),
                              ),
                            ),
                          ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _segDistCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Distance depuis A (m)',
                                    isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: () =>
                                  _createPointAlongSegment(midpoint: false),
                              child: const Text('Créer à d'),
                            ),
                            const SizedBox(width: 6),
                            FilledButton(
                              onPressed: () =>
                                  _createPointAlongSegment(midpoint: true),
                              child: const Text('Créer Milieu'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_statusMsg != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _statusMsg!,
                  style: const TextStyle(
                      color: Colors.green, fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fermer'),
        ),
      ],
    );
  }
}
