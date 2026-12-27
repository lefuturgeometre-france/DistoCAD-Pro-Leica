import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/constants.dart';
import '../../src/rust/db/models.dart';
import '../../src/rust/api/topo_api.dart' as rust_api;
import '../../src/rust/db/sqlite.dart';
import '../../src/rust/math/auto_match.dart';
import '../../src/rust/math/helmert.dart';
import '../hardware/disto_hardware_service.dart';
import '../projects/topo_project_controller.dart';
import '../settings/settings_service.dart';

class _FaceShot {
  final double hzDeg;
  final double vDeg;
  final double diM;

  const _FaceShot({
    required this.hzDeg,
    required this.vDeg,
    required this.diM,
  });
}

class _DoubleFaceMean {
  final double hzDeg;
  final double vDeg;
  final double diM;
  final double twoCMgon;
  final double deltaDiMm;

  const _DoubleFaceMean({
    required this.hzDeg,
    required this.vDeg,
    required this.diM,
    required this.twoCMgon,
    required this.deltaDiMm,
  });
}

_DoubleFaceMean _computeDoubleFaceMean(_FaceShot f1, _FaceShot f2) {
  final hz2Equiv = (((f2.hzDeg - 180.0) % 360.0) + 360.0) % 360.0;
  final diffDeg = ((hz2Equiv - f1.hzDeg + 540.0) % 360.0) - 180.0;
  final hzMean = (((f1.hzDeg + diffDeg / 2.0) % 360.0) + 360.0) % 360.0;
  final v2Equiv = f2.vDeg > 180.0 ? (360.0 - f2.vDeg) : f2.vDeg;
  final vMean = (f1.vDeg + v2Equiv) / 2.0;
  final diMean = (f1.diM + f2.diM) / 2.0;
  return _DoubleFaceMean(
    hzDeg: hzMean,
    vDeg: vMean,
    diM: diMean,
    twoCMgon: diffDeg * 1000.0 / 0.9,
    deltaDiMm: (f2.diM - f1.diM) * 1000.0,
  );
}

class _SavedSightingData {
  String hzText;
  String vText;
  String diText;
  String htText;
  bool measured;
  String? matchedLabel;
  String? manualTargetKey;
  _FaceShot? f1Shot;
  _FaceShot? f2Shot;
  double? twoCMgon;
  double? deltaDiMm;

  _SavedSightingData({
    required this.hzText,
    required this.vText,
    required this.diText,
    required this.htText,
    this.measured = false,
    this.matchedLabel,
    this.manualTargetKey,
    this.f1Shot,
    this.f2Shot,
    this.twoCMgon,
    this.deltaDiMm,
  });
}

class _FreeStationDraft {
  String stationName;
  String hiText;
  String tolCmText;
  bool manualMode;
  bool doubleFaceMode;
  int nextAutoFillIdx;
  int nextAutoFace;
  List<_SavedSightingData> sightings;

  _FreeStationDraft({
    required this.stationName,
    required this.hiText,
    required this.tolCmText,
    this.manualMode = false,
    this.doubleFaceMode = false,
    this.nextAutoFillIdx = 0,
    this.nextAutoFace = 1,
    required this.sightings,
  });
}

class _AutoSightingRow {
  final TextEditingController hzCtrl;
  final TextEditingController vCtrl;
  final TextEditingController diCtrl;
  final TextEditingController htCtrl;
  bool measured = false;
  String? matchedLabel;
  String? manualTargetKey;
  _FaceShot? f1Shot;
  _FaceShot? f2Shot;
  double? twoCMgon;
  double? deltaDiMm;

  _AutoSightingRow({
    String hz = '0.000',
    String v = '100.000',
    String di = '5.0000',
    String? ht,
    this.measured = false,
    this.matchedLabel,
    this.manualTargetKey,
    this.f1Shot,
    this.f2Shot,
    this.twoCMgon,
    this.deltaDiMm,
  })  : hzCtrl = TextEditingController(text: hz),
        vCtrl = TextEditingController(text: v),
        diCtrl = TextEditingController(text: di),
        htCtrl = TextEditingController(
          text: ht ?? AppConstants.defaultTargetHeight.toStringAsFixed(2),
        );

  void dispose() {
    hzCtrl.dispose();
    vCtrl.dispose();
    diCtrl.dispose();
    htCtrl.dispose();
  }
}

class HelmertResectionDialog extends StatefulWidget {
  final TopoProjectController controller;
  final DistoHardwareService hardware;

  const HelmertResectionDialog({
    super.key,
    required this.controller,
    required this.hardware,
  });

  @override
  State<HelmertResectionDialog> createState() => _HelmertResectionDialogState();
}

class _HelmertResectionDialogState extends State<HelmertResectionDialog>
    with SingleTickerProviderStateMixin {
  static final Map<int, _FreeStationDraft> _draftsBySurvey = {};

  late final TabController _tabCtrl;
  StreamSubscription<RawDistoMeasurement>? _measSub;

  // Mode A: Return to existing station
  StationDto? _modeAStation;
  String? _modeATargetKey;
  final _modeAHzCtrl = TextEditingController();
  final _modeAVCtrl = TextEditingController();
  final _modeADiCtrl = TextEditingController(text: '5.0000');
  bool _modeADoubleFace = false;
  _FaceShot? _modeAF1;
  _FaceShot? _modeAF2;
  int _modeAPendingFace = 1;
  double? _modeA2cMgon;
  double? _modeADeltaDiMm;
  double? _modeANewG0Rad;
  double? _modeADeltaG0Deg;
  double? _modeADeltaDistMm;

  // Mode B: Free station (Auto or Manual)
  late final TextEditingController _stationNameCtrl;
  late final TextEditingController _hiCtrl;
  late final TextEditingController _tolCmCtrl;
  final List<_AutoSightingRow> _sightings = [];
  bool _manualMode = false;
  bool _doubleFaceMode = false;
  int _nextAutoFillIdx = 0;
  int _nextAutoFace = 1;
  int? _pendingShotRowIdx;
  int? _pendingShotFace;
  HelmertResult? _helmertResult;
  String? _calcError;

  // Mode C: Antenna traverse (1 backsight from known setup point)
  late final TextEditingController _antNameCtrl;
  late final TextEditingController _antHiCtrl;
  String? _antSetupKey;
  String? _antBackKey;
  final _antHzCtrl = TextEditingController();
  final _antVCtrl = TextEditingController();
  final _antDiCtrl = TextEditingController(text: '5.0000');
  double? _antComputedG0Rad;
  double? _antDeltaDhMm;
  double? _antDeltaZMm;

  bool get _useGon => SettingsService.instance.angleUnit == AngleUnit.gon;
  String get _angleSym => _useGon ? 'gon' : '°';
  double _degToDisplay(double deg) => _useGon ? deg * 10.0 / 9.0 : deg;
  double _displayToDeg(double val) => _useGon ? val * 0.9 : val;
  double _displayToRad(double val) => _displayToDeg(val) * math.pi / 180.0;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    final nextIdx = widget.controller.stations.length + 1;
    _antNameCtrl = TextEditingController(text: 'S$nextIdx');
    _antHiCtrl = TextEditingController(
      text: SettingsService.instance.defaultInstrumentHeight.toStringAsFixed(2),
    );
    if (widget.controller.points.isNotEmpty) {
      _antSetupKey = 'P:${widget.controller.points.last.observationId}';
    }
    if (widget.controller.activeStation != null) {
      _antBackKey = 'S:${widget.controller.activeStation!.id}';
    } else if (widget.controller.stations.isNotEmpty) {
      _antBackKey = 'S:${widget.controller.stations.first.id}';
    }
    _antHzCtrl.text = _degToDisplay(0.0).toStringAsFixed(3);
    _antVCtrl.text = _degToDisplay(90.0).toStringAsFixed(3);
    _modeAStation = widget.controller.activeStation ??
        widget.controller.stations.firstOrNull;
    final defaultRefPt = widget.controller.points
            .where((p) => p.isReferencePoint)
            .firstOrNull ??
        widget.controller.points.firstOrNull;
    if (defaultRefPt != null) {
      _modeATargetKey = 'P:${defaultRefPt.observationId}';
    } else {
      final otherSt = widget.controller.stations
          .where((s) => s.id != _modeAStation?.id)
          .firstOrNull;
      if (otherSt != null) {
        _modeATargetKey = 'S:${otherSt.id}';
      }
    }
    _modeAHzCtrl.text = _degToDisplay(0.0).toStringAsFixed(3);
    _modeAVCtrl.text = _degToDisplay(90.0).toStringAsFixed(3);

    final sid = widget.controller.activeSurvey?.id.toInt() ?? 0;
    final draft = _draftsBySurvey[sid];
    if (draft != null && draft.sightings.isNotEmpty) {
      _stationNameCtrl = TextEditingController(text: draft.stationName);
      _hiCtrl = TextEditingController(text: draft.hiText);
      _tolCmCtrl = TextEditingController(text: draft.tolCmText);
      _manualMode = draft.manualMode;
      _doubleFaceMode = draft.doubleFaceMode;
      _nextAutoFillIdx = draft.nextAutoFillIdx % draft.sightings.length;
      _nextAutoFace = draft.nextAutoFace;
      for (final s in draft.sightings) {
        _sightings.add(_AutoSightingRow(
          hz: s.hzText,
          v: s.vText,
          di: s.diText,
          ht: s.htText,
          measured: s.measured,
          matchedLabel: s.matchedLabel,
          manualTargetKey: s.manualTargetKey,
          f1Shot: s.f1Shot,
          f2Shot: s.f2Shot,
          twoCMgon: s.twoCMgon,
          deltaDiMm: s.deltaDiMm,
        ));
      }
    } else {
      final nextIdx = widget.controller.stations.length + 1;
      _stationNameCtrl = TextEditingController(text: 'S$nextIdx');
      _hiCtrl = TextEditingController(
        text: SettingsService.instance.defaultInstrumentHeight.toStringAsFixed(2),
      );
      _tolCmCtrl = TextEditingController(text: '2.0');
      final defHz = _degToDisplay(0.0).toStringAsFixed(3);
      final defV = _degToDisplay(90.0).toStringAsFixed(3);
      for (var i = 0; i < 3; i++) {
        _sightings.add(_AutoSightingRow(hz: defHz, v: defV));
      }
    }

    _measSub = widget.hardware.measurementStream.listen(_onDistoMeasurement);
  }

  void _saveDraft() {
    final sid = widget.controller.activeSurvey?.id.toInt() ?? 0;
    _draftsBySurvey[sid] = _FreeStationDraft(
      stationName: _stationNameCtrl.text,
      hiText: _hiCtrl.text,
      tolCmText: _tolCmCtrl.text,
      manualMode: _manualMode,
      doubleFaceMode: _doubleFaceMode,
      nextAutoFillIdx: _nextAutoFillIdx,
      nextAutoFace: _nextAutoFace,
      sightings: _sightings
          .map((s) => _SavedSightingData(
                hzText: s.hzCtrl.text,
                vText: s.vCtrl.text,
                diText: s.diCtrl.text,
                htText: s.htCtrl.text,
                measured: s.measured,
                matchedLabel: s.matchedLabel,
                manualTargetKey: s.manualTargetKey,
                f1Shot: s.f1Shot,
                f2Shot: s.f2Shot,
                twoCMgon: s.twoCMgon,
                deltaDiMm: s.deltaDiMm,
              ))
          .toList(),
    );
  }

  ({String label, double x, double y, double z, double ht})? _resolveTargetKey(
      String? key) {
    if (key == null) return null;
    if (key.startsWith('P:')) {
      final id = int.tryParse(key.substring(2));
      final pt = widget.controller.points
          .where((p) => p.observationId.toInt() == id)
          .firstOrNull;
      if (pt == null) return null;
      return (
        label: pt.pointNumber,
        x: pt.x,
        y: pt.y,
        z: pt.z,
        ht: pt.targetHeight,
      );
    }
    if (key.startsWith('S:')) {
      final id = int.tryParse(key.substring(2));
      final st = widget.controller.stations
          .where((s) => s.id.toInt() == id)
          .firstOrNull;
      if (st == null) return null;
      return (
        label: 'Station ${st.name}',
        x: st.x,
        y: st.y,
        z: st.z,
        ht: 0.0,
      );
    }
    return null;
  }

  void _applyModeAMeasurementValues(double hzDeg, double vDeg, double diM) {
    final st = _modeAStation;
    final ref = _resolveTargetKey(_modeATargetKey);
    if (st == null || ref == null) return;
    _modeAHzCtrl.text = _degToDisplay(hzDeg).toStringAsFixed(3);
    _modeAVCtrl.text = _degToDisplay(vDeg).toStringAsFixed(3);
    _modeADiCtrl.text = diM.toStringAsFixed(4);

    final dx = ref.x - st.x;
    final dy = ref.y - st.y;
    final theoDist = math.sqrt(dx * dx + dy * dy);
    final measDh = diM * math.sin(vDeg * math.pi / 180.0);
    final theoBearing = math.atan2(dx, dy);
    var newG0 = theoBearing - (hzDeg * math.pi / 180.0);
    while (newG0 < 0) {
      newG0 += 2 * math.pi;
    }
    var deltaDeg = (newG0 - st.g0Orientation) * 180.0 / math.pi;
    while (deltaDeg > 180) {
      deltaDeg -= 360;
    }
    while (deltaDeg < -180) {
      deltaDeg += 360;
    }

    setState(() {
      _modeANewG0Rad = newG0;
      _modeADeltaG0Deg = deltaDeg;
      _modeADeltaDistMm = (measDh - theoDist) * 1000.0;
    });
  }

  void _applyRowShot(int idx, int face, RawDistoMeasurement m) {
    final row = _sightings[idx];
    final shot = _FaceShot(hzDeg: m.hzDeg, vDeg: m.vDeg, diM: m.slopeDistM);
    if (!_doubleFaceMode) {
      row.hzCtrl.text = _degToDisplay(m.hzDeg).toStringAsFixed(3);
      row.vCtrl.text = _degToDisplay(m.vDeg).toStringAsFixed(3);
      row.diCtrl.text = m.slopeDistM.toStringAsFixed(4);
      row.f1Shot = shot;
      row.f2Shot = null;
      row.twoCMgon = null;
      row.deltaDiMm = null;
      row.measured = true;
      _nextAutoFillIdx = (idx + 1) % _sightings.length;
      _nextAutoFace = 1;
      return;
    }

    if (face == 1) {
      row.f1Shot = shot;
      if (row.f2Shot == null) {
        row.hzCtrl.text = _degToDisplay(m.hzDeg).toStringAsFixed(3);
        row.vCtrl.text = _degToDisplay(m.vDeg).toStringAsFixed(3);
        row.diCtrl.text = m.slopeDistM.toStringAsFixed(4);
      }
      _nextAutoFillIdx = idx;
      _nextAutoFace = 2;
    } else {
      row.f2Shot = shot;
      if (row.f1Shot != null) {
        final mean = _computeDoubleFaceMean(row.f1Shot!, row.f2Shot!);
        row.hzCtrl.text = _degToDisplay(mean.hzDeg).toStringAsFixed(3);
        row.vCtrl.text = _degToDisplay(mean.vDeg).toStringAsFixed(3);
        row.diCtrl.text = mean.diM.toStringAsFixed(4);
        row.twoCMgon = mean.twoCMgon;
        row.deltaDiMm = mean.deltaDiMm;
        row.measured = true;
      }
      _nextAutoFillIdx = (idx + 1) % _sightings.length;
      _nextAutoFace = 1;
    }
  }

  void _onDistoMeasurement(RawDistoMeasurement m) {
    if (!mounted) return;
    if (_tabCtrl.index == 0) {
      if (_modeADoubleFace) {
        final shot = _FaceShot(hzDeg: m.hzDeg, vDeg: m.vDeg, diM: m.slopeDistM);
        setState(() {
          if (_modeAPendingFace == 1) {
            _modeAF1 = shot;
            _modeAPendingFace = 2;
            if (_modeAF2 == null) {
              _applyModeAMeasurementValues(m.hzDeg, m.vDeg, m.slopeDistM);
            }
          } else {
            _modeAF2 = shot;
            _modeAPendingFace = 1;
          }
          if (_modeAF1 != null && _modeAF2 != null) {
            final mean = _computeDoubleFaceMean(_modeAF1!, _modeAF2!);
            _modeA2cMgon = mean.twoCMgon;
            _modeADeltaDiMm = mean.deltaDiMm;
            _applyModeAMeasurementValues(mean.hzDeg, mean.vDeg, mean.diM);
          }
        });
      } else {
        _applyModeAMeasurementValues(m.hzDeg, m.vDeg, m.slopeDistM);
      }
      return;
    }
    if (_tabCtrl.index == 2) {
      _applyAntennaShot(m.hzDeg, m.vDeg, m.slopeDistM);
      return;
    }
    if (_tabCtrl.index != 1 || _sightings.isEmpty) return;
    final targetIdx = (_pendingShotRowIdx != null &&
            _pendingShotRowIdx! < _sightings.length)
        ? _pendingShotRowIdx!
        : (_nextAutoFillIdx % _sightings.length);
    final targetFace = _pendingShotFace ?? _nextAutoFace;
    _pendingShotRowIdx = null;
    _pendingShotFace = null;
    setState(() {
      _applyRowShot(targetIdx, targetFace, m);
    });
    _saveDraft();
  }

  @override
  void dispose() {
    _saveDraft();
    _measSub?.cancel();
    _tabCtrl.dispose();
    _modeAHzCtrl.dispose();
    _modeAVCtrl.dispose();
    _modeADiCtrl.dispose();
    _stationNameCtrl.dispose();
    _hiCtrl.dispose();
    _tolCmCtrl.dispose();
    _antNameCtrl.dispose();
    _antHiCtrl.dispose();
    _antHzCtrl.dispose();
    _antVCtrl.dispose();
    _antDiCtrl.dispose();
    for (final s in _sightings) {
      s.dispose();
    }
    super.dispose();
  }

  double _parse(TextEditingController c, double fallback) =>
      double.tryParse(c.text.replaceAll(',', '.')) ?? fallback;

  Future<void> _measureModeA({int? face}) async {
    final st = _modeAStation;
    final ref = _resolveTargetKey(_modeATargetKey);
    if (st == null || ref == null) return;
    final targetFace = face ?? _modeAPendingFace;
    try {
      if (widget.hardware.isSimulated) {
        final baseHzDeg = _displayToDeg(_parse(_modeAHzCtrl, 0.0));
        final simHzDeg = (face == 2) ? (baseHzDeg + 180.0) % 360.0 : baseHzDeg;
        final m = await widget.hardware.measureManual(
          hzDeg: simHzDeg,
          vDeg: _displayToDeg(_parse(_modeAVCtrl, _degToDisplay(90.0))),
          slopeDistM: _parse(_modeADiCtrl, 5.0),
        );
        if (!mounted) return;
        if (_modeADoubleFace) {
          final shot = _FaceShot(hzDeg: m.hzDeg, vDeg: m.vDeg, diM: m.slopeDistM);
          setState(() {
            if (targetFace == 1) {
              _modeAF1 = shot;
              _modeAPendingFace = 2;
              if (_modeAF2 == null) {
                _applyModeAMeasurementValues(m.hzDeg, m.vDeg, m.slopeDistM);
              }
            } else {
              _modeAF2 = shot;
              _modeAPendingFace = 1;
            }
            if (_modeAF1 != null && _modeAF2 != null) {
              final mean = _computeDoubleFaceMean(_modeAF1!, _modeAF2!);
              _modeA2cMgon = mean.twoCMgon;
              _modeADeltaDiMm = mean.deltaDiMm;
              _applyModeAMeasurementValues(mean.hzDeg, mean.vDeg, mean.diM);
            }
          });
        } else {
          _applyModeAMeasurementValues(m.hzDeg, m.vDeg, m.slopeDistM);
        }
      } else {
        setState(() => _modeAPendingFace = targetFace);
        await widget.hardware.triggerSingleMeasurement();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _applyModeA() async {
    final st = _modeAStation;
    final g0 = _modeANewG0Rad;
    if (st == null || g0 == null) return;
    await widget.controller.updateStationOrientation(
      station: st,
      newG0Rad: g0,
    );
    final sid = widget.controller.activeSurvey?.id;
    final ref = _resolveTargetKey(_modeATargetKey);
    if (sid != null) {
      final resList = <StationResidualReportDto>[
        if (ref != null)
          StationResidualReportDto(
            label: ref.label,
            knownX: ref.x,
            knownY: ref.y,
            knownZ: ref.z,
            measuredX: ref.x,
            measuredY: ref.y,
            measuredZ: ref.z,
            dxMm: 0.0,
            dyMm: 0.0,
            dxyMm: (_modeADeltaDistMm ?? 0.0).abs(),
            dzMm: 0.0,
          ),
      ];
      await rust_api.saveStationResectionReport(
        surveyId: sid,
        stationId: st.id,
        stationType: 'RETOUR',
        rmsXyMm: (_modeADeltaDistMm ?? 0.0).abs(),
        rmsZMm: 0.0,
        maxDxyMm: (_modeADeltaDistMm ?? 0.0).abs(),
        scaleFactor: 1.0,
        deltaG0Deg: _modeADeltaG0Deg ?? 0.0,
        controlDistDiffMm: _modeADeltaDistMm ?? 0.0,
        residuals: resList,
      );
    }
    _draftsBySurvey.remove(widget.controller.activeSurvey?.id.toInt() ?? 0);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _measureSighting(int idx, {int? face}) async {
    final row = _sightings[idx];
    final targetFace = face ?? (_doubleFaceMode ? _nextAutoFace : 1);
    try {
      if (widget.hardware.isSimulated) {
        final baseHzDeg = _displayToDeg(_parse(row.hzCtrl, 0.0));
        final simHzDeg =
            (_doubleFaceMode && targetFace == 2) ? (baseHzDeg + 180.0) % 360.0 : baseHzDeg;
        final m = await widget.hardware.measureManual(
          hzDeg: simHzDeg,
          vDeg: _displayToDeg(_parse(row.vCtrl, _degToDisplay(90.0))),
          slopeDistM: _parse(row.diCtrl, 5.0),
        );
        if (!mounted) return;
        setState(() {
          _applyRowShot(idx, targetFace, m);
        });
        _saveDraft();
      } else {
        setState(() {
          _pendingShotRowIdx = idx;
          _pendingShotFace = targetFace;
        });
        await widget.hardware.triggerSingleMeasurement();
      }
    } catch (e) {
      _pendingShotRowIdx = null;
      _pendingShotFace = null;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _runFreeStationCalc() async {
    if (_manualMode) {
      final refs = <HelmertReferenceInput>[];
      for (var i = 0; i < _sightings.length; i++) {
        final r = _sightings[i];
        if (!r.measured || r.manualTargetKey == null) continue;
        final target = _resolveTargetKey(r.manualTargetKey);
        if (target == null) continue;
        r.matchedLabel = target.label;
        refs.add(HelmertReferenceInput(
          label: target.label,
          knownX: target.x,
          knownY: target.y,
          knownZ: target.z,
          hzRad: _displayToRad(_parse(r.hzCtrl, 0.0)),
          vRad: _displayToRad(_parse(r.vCtrl, _degToDisplay(90.0))),
          slopeDist: _parse(r.diCtrl, 1.0),
          targetHeight: _parse(r.htCtrl, 1.5),
        ));
      }
      if (refs.length < 2) {
        setState(() {
          _calcError =
              'En mode Manuel, mesurez et sélectionnez au moins 2 points de référence.';
          _helmertResult = null;
        });
        return;
      }
      try {
        final res = await rust_api.computeHelmertResection(
          references: refs,
          instrumentHeight: _parse(_hiCtrl, 1.5),
          useScale: false,
        );
        setState(() {
          _helmertResult = res;
          _calcError = null;
        });
      } catch (e) {
        setState(() {
          _helmertResult = null;
          _calcError = e.toString();
        });
      }
      return;
    }

    final inputs = <AutoMatchSighting>[];
    for (var i = 0; i < _sightings.length; i++) {
      final r = _sightings[i];
      if (!r.measured) continue;
      inputs.add(
        AutoMatchSighting(
          sightingIndex: i + 1,
          hzRad: _displayToRad(_parse(r.hzCtrl, 0.0)),
          vRad: _displayToRad(_parse(r.vCtrl, _degToDisplay(90.0))),
          slopeDist: _parse(r.diCtrl, 1.0),
          targetHeight: _parse(r.htCtrl, 1.5),
        ),
      );
    }

    if (inputs.length < 3) {
      setState(() {
        _calcError = 'Mesurez au moins 3 visées pour la détection automatique.';
        _helmertResult = null;
      });
      return;
    }

    try {
      final tolM = _parse(_tolCmCtrl, 2.0) / 100.0;
      final res = await widget.controller.autoMatchReferences(
        sightings: inputs,
        instrumentHeight: _parse(_hiCtrl, 1.5),
        toleranceM: tolM,
      );

      for (final r in _sightings) {
        r.matchedLabel = null;
      }
      for (final m in res.matches) {
        final idx = m.sightingIndex.toInt() - 1;
        if (idx >= 0 && idx < _sightings.length) {
          _sightings[idx].matchedLabel = m.pointNumber;
        }
      }

      setState(() {
        _helmertResult = res.helmert;
        _calcError = null;
      });
    } catch (e) {
      setState(() {
        _helmertResult = null;
        _calcError = e.toString();
      });
    }
  }

  Color _residualColor(double meters) {
    final mm = meters.abs() * 1000.0;
    if (mm < 5.0) return Colors.green;
    if (mm <= 10.0) return Colors.orange;
    return Colors.red;
  }

  Future<void> _applyModeB() async {
    final res = _helmertResult;
    if (res == null) return;
    await widget.controller.applyHelmertStation(
      stationName: _stationNameCtrl.text.isEmpty
          ? 'S_NEW'
          : _stationNameCtrl.text,
      result: res,
      instrumentHeight: _parse(_hiCtrl, 1.5),
    );
    final sid = widget.controller.activeSurvey?.id;
    final activeSt = widget.controller.activeStation;
    if (sid != null && activeSt != null) {
      double maxDxyMm = 0.0;
      final resDtos = res.residuals.map((r) {
        final dxyMm = r.dxy * 1000.0;
        if (dxyMm > maxDxyMm) maxDxyMm = dxyMm;
        return StationResidualReportDto(
          label: r.label,
          knownX: 0,
          knownY: 0,
          knownZ: 0,
          measuredX: r.dx,
          measuredY: r.dy,
          measuredZ: r.dz,
          dxMm: r.dx * 1000.0,
          dyMm: r.dy * 1000.0,
          dxyMm: dxyMm,
          dzMm: r.dz * 1000.0,
        );
      }).toList();
      await rust_api.saveStationResectionReport(
        surveyId: sid,
        stationId: activeSt.id,
        stationType: 'LIBRE_HELMERT',
        rmsXyMm: res.rmsXy * 1000.0,
        rmsZMm: res.rmsZ * 1000.0,
        maxDxyMm: maxDxyMm,
        scaleFactor: res.scaleFactor,
        deltaG0Deg: 0.0,
        controlDistDiffMm: 0.0,
        residuals: resDtos,
      );
    }
    _draftsBySurvey.remove(widget.controller.activeSurvey?.id.toInt() ?? 0);
    if (mounted) Navigator.pop(context);
  }

  void _applyAntennaShot(double hzDeg, double vDeg, double diM) {
    final setup = _resolveTargetKey(_antSetupKey);
    final back = _resolveTargetKey(_antBackKey);
    if (setup == null || back == null) return;
    _antHzCtrl.text = _degToDisplay(hzDeg).toStringAsFixed(3);
    _antVCtrl.text = _degToDisplay(vDeg).toStringAsFixed(3);
    _antDiCtrl.text = diM.toStringAsFixed(4);

    final dx = back.x - setup.x;
    final dy = back.y - setup.y;
    final theoDh = math.sqrt(dx * dx + dy * dy);
    if (theoDh < 1e-6) return;
    final measDh = diM * math.sin(vDeg * math.pi / 180.0);
    final theoBearing = math.atan2(dx, dy);
    var g0 = theoBearing - (hzDeg * math.pi / 180.0);
    while (g0 < 0) {
      g0 += 2 * math.pi;
    }
    final hi = _parse(_antHiCtrl, 1.5);
    final calcBackZ =
        setup.z + hi + diM * math.cos(vDeg * math.pi / 180.0) - back.ht;

    setState(() {
      _antComputedG0Rad = g0;
      _antDeltaDhMm = (measDh - theoDh) * 1000.0;
      _antDeltaZMm = (calcBackZ - back.z) * 1000.0;
    });
  }

  Future<void> _measureAntenna() async {
    try {
      if (widget.hardware.isSimulated) {
        final m = await widget.hardware.measureManual(
          hzDeg: _displayToDeg(_parse(_antHzCtrl, 0.0)),
          vDeg: _displayToDeg(_parse(_antVCtrl, _degToDisplay(90.0))),
          slopeDistM: _parse(_antDiCtrl, 5.0),
        );
        if (!mounted) return;
        _applyAntennaShot(m.hzDeg, m.vDeg, m.slopeDistM);
      } else {
        await widget.hardware.triggerSingleMeasurement();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _applyAntennaStation() async {
    final setup = _resolveTargetKey(_antSetupKey);
    final back = _resolveTargetKey(_antBackKey);
    final g0 = _antComputedG0Rad;
    if (setup == null || g0 == null) return;
    await widget.controller.createStation(
      name: _antNameCtrl.text.trim().isEmpty
          ? 'S_ANT'
          : _antNameCtrl.text.trim(),
      x: setup.x,
      y: setup.y,
      z: setup.z,
      g0Deg: g0 * 180.0 / math.pi,
      instrumentHeight: _parse(_antHiCtrl, 1.5),
    );
    final sid = widget.controller.activeSurvey?.id;
    final activeSt = widget.controller.activeStation;
    if (sid != null && activeSt != null) {
      final dDh = _antDeltaDhMm ?? 0.0;
      final dZ = _antDeltaZMm ?? 0.0;
      await rust_api.saveStationResectionReport(
        surveyId: sid,
        stationId: activeSt.id,
        stationType: 'ANTENNE',
        rmsXyMm: dDh.abs(),
        rmsZMm: dZ.abs(),
        maxDxyMm: dDh.abs(),
        scaleFactor: 1.0,
        deltaG0Deg: 0.0,
        controlDistDiffMm: dDh,
        residuals: [
          if (back != null)
            StationResidualReportDto(
              label: '${setup.label} → ${back.label}',
              knownX: back.x,
              knownY: back.y,
              knownZ: back.z,
              measuredX: back.x,
              measuredY: back.y,
              measuredZ: back.z + dZ / 1000.0,
              dxMm: 0.0,
              dyMm: 0.0,
              dxyMm: dDh.abs(),
              dzMm: dZ,
            ),
        ],
      );
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final stations = widget.controller.stations;
    final points = widget.controller.points;

    return AlertDialog(
      title: const Text('Changement de Station / Recalage'),
      content: SizedBox(
        width: 780,
        height: 560,
        child: Column(
          children: [
            TabBar(
              controller: _tabCtrl,
              tabs: const [
                Tab(text: 'Existante'),
                Tab(text: 'Libre (Auto)'),
                Tab(text: 'Antenne (1 visée)'),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  // MODE A
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DropdownButtonFormField<int>(
                          isExpanded: true,
                          initialValue: _modeAStation?.id.toInt(),
                          decoration: const InputDecoration(
                            labelText: 'Station existante',
                          ),
                          items: stations
                              .map(
                                (s) => DropdownMenuItem<int>(
                                  value: s.id.toInt(),
                                  child: Text(
                                    '${s.name} (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)}, ${s.z.toStringAsFixed(2)})',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (id) {
                            setState(() {
                              _modeAStation = stations
                                  .where((s) => s.id.toInt() == id)
                                  .firstOrNull;
                            });
                          },
                        ),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: _resolveTargetKey(_modeATargetKey) != null
                              ? _modeATargetKey
                              : null,
                          decoration: const InputDecoration(
                            labelText: 'Cible connue visée (Point ou Station)',
                          ),
                          items: [
                            ...stations
                                .where((s) => s.id != _modeAStation?.id)
                                .map(
                                  (s) => DropdownMenuItem<String>(
                                    value: 'S:${s.id}',
                                    child: Text(
                                      'Station ${s.name} • (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)})',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                            ...points.map(
                              (p) => DropdownMenuItem<String>(
                                value: 'P:${p.observationId}',
                                child: Text(
                                  '${p.pointNumber} ${p.isReferencePoint ? "(Repère)" : ""} • (${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (key) {
                            setState(() {
                              _modeATargetKey = key;
                            });
                          },
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            FilterChip(
                              label: const Text('Double retournement (F1+F2)'),
                              selected: _modeADoubleFace,
                              onSelected: (v) => setState(() {
                                _modeADoubleFace = v;
                                _modeAF1 = null;
                                _modeAF2 = null;
                                _modeAPendingFace = 1;
                                _modeA2cMgon = null;
                                _modeADeltaDiMm = null;
                              }),
                            ),
                            if (_modeADoubleFace && _modeA2cMgon != null) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '2c: ${_modeA2cMgon!.toStringAsFixed(1)} mgon • ΔDi: ${_modeADeltaDiMm!.toStringAsFixed(1)} mm',
                                  style: const TextStyle(fontSize: 11),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _modeAHzCtrl,
                                decoration: InputDecoration(
                                    labelText: 'Hz ($_angleSym)', isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _modeAVCtrl,
                                decoration: InputDecoration(
                                    labelText: 'V ($_angleSym)', isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _modeADiCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Di (m)', isDense: true),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (!_modeADoubleFace)
                          FilledButton.tonalIcon(
                            onPressed: () => _measureModeA(),
                            icon: const Icon(Icons.radar, size: 16),
                            label: const Text('Mesurer référence'),
                          )
                        else
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () => _measureModeA(face: 1),
                                  icon: Icon(
                                    _modeAF1 != null
                                        ? Icons.check_circle
                                        : Icons.radar,
                                    size: 16,
                                    color:
                                        _modeAF1 != null ? Colors.green : null,
                                  ),
                                  label: const Text('Mesurer F1 (CG)'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () => _measureModeA(face: 2),
                                  icon: Icon(
                                    _modeAF2 != null
                                        ? Icons.check_circle
                                        : Icons.flip_camera_android,
                                    size: 16,
                                    color:
                                        _modeAF2 != null ? Colors.green : null,
                                  ),
                                  label: const Text('Mesurer F2 (CD)'),
                                ),
                              ),
                            ],
                          ),
                        const SizedBox(height: 14),
                        if (_modeANewG0Rad != null)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Nouveau G0 : ${_degToDisplay(_modeANewG0Rad! * 180 / math.pi).toStringAsFixed(4)}$_angleSym',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  Text(
                                    'Écart angulaire vs précédent G0 : ${_degToDisplay(_modeADeltaG0Deg!).toStringAsFixed(4)}$_angleSym',
                                  ),
                                  Text(
                                    'Écart distance Dh : ${_modeADeltaDistMm!.toStringAsFixed(1)} mm',
                                    style: TextStyle(
                                      color: _residualColor(
                                          _modeADeltaDistMm! / 1000.0),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _modeANewG0Rad == null ? null : _applyModeA,
                          child: const Text('Recalibrer G0 et activer'),
                        ),
                      ],
                    ),
                  ),

                  // MODE B
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            SizedBox(
                              width: 120,
                              child: TextField(
                                controller: _stationNameCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Station', isDense: true),
                              ),
                            ),
                            SizedBox(
                              width: 80,
                              child: TextField(
                                controller: _hiCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'hi (m)', isDense: true),
                              ),
                            ),
                            SizedBox(
                              width: 95,
                              child: TextField(
                                controller: _tolCmCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Tol. (cm)', isDense: true),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: () {
                                setState(() {
                                  _sightings.add(_AutoSightingRow(
                                    hz: _degToDisplay(0.0).toStringAsFixed(3),
                                    v: _degToDisplay(90.0).toStringAsFixed(3),
                                  ));
                                });
                              },
                              icon: const Icon(Icons.add, size: 16),
                              label: const Text('Visée'),
                            ),
                            SegmentedButton<bool>(
                              showSelectedIcon: false,
                              style: ButtonStyle(
                                visualDensity: VisualDensity.compact,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              segments: const [
                                ButtonSegment(value: false, label: Text('Auto')),
                                ButtonSegment(value: true, label: Text('Manuel')),
                              ],
                              selected: {_manualMode},
                              onSelectionChanged: (s) =>
                                  setState(() => _manualMode = s.first),
                            ),
                            FilterChip(
                              label: const Text('Double retournement (F1+F2)'),
                              selected: _doubleFaceMode,
                              onSelected: (v) {
                                setState(() {
                                  _doubleFaceMode = v;
                                  _nextAutoFace = 1;
                                });
                                _saveDraft();
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _doubleFaceMode
                              ? 'Prochaine visée DISTO : Visée ${(_nextAutoFillIdx % _sightings.length) + 1} • Face $_nextAutoFace (${_nextAutoFace == 1 ? "CG" : "CD"})'
                              : 'Prochaine visée DISTO : Visée ${(_nextAutoFillIdx % _sightings.length) + 1} (remplissage en boucle 1→${_sightings.length})',
                          style: const TextStyle(
                              fontSize: 11, color: Colors.cyanAccent),
                        ),
                        const SizedBox(height: 8),
                        ..._sightings.asMap().entries.map((entry) {
                          final idx = entry.key;
                          final r = entry.value;
                          final isNext = idx == (_nextAutoFillIdx % _sightings.length);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 6),
                            shape: isNext
                                ? RoundedRectangleBorder(
                                    side: const BorderSide(
                                        color: Colors.cyanAccent, width: 1.5),
                                    borderRadius: BorderRadius.circular(10),
                                  )
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          r.matchedLabel == null
                                              ? 'Visée ${idx + 1}${isNext ? " (suivante)" : ""}'
                                              : 'Visée ${idx + 1} → ${r.matchedLabel}',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: r.matchedLabel != null
                                                ? Colors.green
                                                : null,
                                          ),
                                        ),
                                      ),
                                      if (_sightings.length > 2)
                                        IconButton(
                                          tooltip: 'Supprimer cette visée',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () {
                                            setState(() {
                                              final removed =
                                                  _sightings.removeAt(idx);
                                              removed.dispose();
                                              if (_nextAutoFillIdx >=
                                                  _sightings.length) {
                                                _nextAutoFillIdx = 0;
                                              }
                                            });
                                            _saveDraft();
                                          },
                                          icon: const Icon(Icons.delete_outline,
                                              size: 18, color: Colors.redAccent),
                                        ),
                                      if (!_doubleFaceMode)
                                        FilledButton.tonalIcon(
                                          style: FilledButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10),
                                          ),
                                          onPressed: () => _measureSighting(idx),
                                          icon: Icon(
                                            r.measured
                                                ? Icons.check_circle
                                                : Icons.radar,
                                            size: 16,
                                            color: r.measured
                                                ? Colors.green
                                                : null,
                                          ),
                                          label: const Text('Mesurer'),
                                        )
                                      else ...[
                                        FilledButton.tonalIcon(
                                          style: FilledButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8),
                                          ),
                                          onPressed: () =>
                                              _measureSighting(idx, face: 1),
                                          icon: Icon(
                                            r.f1Shot != null
                                                ? Icons.check_circle
                                                : Icons.radar,
                                            size: 14,
                                            color: r.f1Shot != null
                                                ? Colors.green
                                                : null,
                                          ),
                                          label: const Text('F1'),
                                        ),
                                        const SizedBox(width: 4),
                                        FilledButton.tonalIcon(
                                          style: FilledButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8),
                                          ),
                                          onPressed: () =>
                                              _measureSighting(idx, face: 2),
                                          icon: Icon(
                                            r.f2Shot != null
                                                ? Icons.check_circle
                                                : Icons.flip_camera_android,
                                            size: 14,
                                            color: r.f2Shot != null
                                                ? Colors.green
                                                : null,
                                          ),
                                          label: const Text('F2'),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (_doubleFaceMode && r.twoCMgon != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        'Moyenne F1/F2 • 2c: ${r.twoCMgon!.toStringAsFixed(1)} mgon • ΔDi: ${r.deltaDiMm!.toStringAsFixed(1)} mm',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.greenAccent,
                                        ),
                                      ),
                                    ),
                                  if (_manualMode) ...[
                                    const SizedBox(height: 6),
                                    DropdownButtonFormField<String>(
                                      isExpanded: true,
                                      initialValue:
                                          _resolveTargetKey(r.manualTargetKey) !=
                                                  null
                                              ? r.manualTargetKey
                                              : null,
                                      decoration: const InputDecoration(
                                        labelText:
                                            'Point ou Station de référence connu',
                                        isDense: true,
                                      ),
                                      items: [
                                        ...stations.map(
                                          (s) => DropdownMenuItem<String>(
                                            value: 'S:${s.id}',
                                            child: Text(
                                              'Station ${s.name} (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)})',
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                        ...points.map(
                                          (p) => DropdownMenuItem<String>(
                                            value: 'P:${p.observationId}',
                                            child: Text(
                                              '${p.pointNumber}${p.isReferencePoint ? " ★" : ""} (${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)})',
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                      ],
                                      onChanged: (v) {
                                        setState(() {
                                          r.manualTargetKey = v;
                                          final target = _resolveTargetKey(v);
                                          r.matchedLabel = target?.label;
                                          if (target != null) {
                                            r.htCtrl.text = target.ht
                                                .toStringAsFixed(2);
                                          }
                                        });
                                        _saveDraft();
                                      },
                                    ),
                                  ],
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: r.hzCtrl,
                                          decoration: InputDecoration(
                                              labelText: 'Hz ($_angleSym)',
                                              isDense: true),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: TextField(
                                          controller: r.vCtrl,
                                          decoration: InputDecoration(
                                              labelText: 'V ($_angleSym)',
                                              isDense: true),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: TextField(
                                          controller: r.diCtrl,
                                          decoration: const InputDecoration(
                                              labelText: 'Di (m)',
                                              isDense: true),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      SizedBox(
                                        width: 68,
                                        child: TextField(
                                          controller: r.htCtrl,
                                          decoration: const InputDecoration(
                                              labelText: 'ht (m)',
                                              isDense: true),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: _runFreeStationCalc,
                          icon: Icon(_manualMode
                              ? Icons.calculate
                              : Icons.auto_fix_high),
                          label: Text(_manualMode
                              ? 'Calculer Station (Manuel)'
                              : 'Détecter automatiquement les repères & Calculer'),
                        ),
                        const SizedBox(height: 8),
                        if (_calcError != null)
                          Text(_calcError!,
                              style: const TextStyle(color: Colors.orange)),
                        if (_helmertResult != null)
                          Card(
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.25),
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Station : X=${_helmertResult!.stationX.toStringAsFixed(3)}  '
                                    'Y=${_helmertResult!.stationY.toStringAsFixed(3)}  '
                                    'Z=${_helmertResult!.stationZ.toStringAsFixed(3)}  '
                                    'G0=${_degToDisplay(_helmertResult!.g0OrientationRad * 180 / math.pi).toStringAsFixed(3)}$_angleSym',
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    'RMS XY : ${(_helmertResult!.rmsXy * 1000).toStringAsFixed(1)} mm   •   '
                                    'RMS Z : ${(_helmertResult!.rmsZ * 1000).toStringAsFixed(1)} mm',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  DataTable(
                                    headingRowHeight: 30,
                                    dataRowMinHeight: 28,
                                    dataRowMaxHeight: 32,
                                    columns: const [
                                      DataColumn(label: Text('Repère')),
                                      DataColumn(label: Text('ΔX (mm)')),
                                      DataColumn(label: Text('ΔY (mm)')),
                                      DataColumn(label: Text('ΔXY (mm)')),
                                      DataColumn(label: Text('ΔZ (mm)')),
                                    ],
                                    rows: _helmertResult!.residuals.map((res) {
                                      final c = _residualColor(res.dxy);
                                      return DataRow(
                                        cells: [
                                          DataCell(Text(res.label)),
                                          DataCell(Text((res.dx * 1000)
                                              .toStringAsFixed(1))),
                                          DataCell(Text((res.dy * 1000)
                                              .toStringAsFixed(1))),
                                          DataCell(
                                            Text(
                                              (res.dxy * 1000)
                                                  .toStringAsFixed(1),
                                              style: TextStyle(
                                                color: c,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                          DataCell(Text((res.dz * 1000)
                                              .toStringAsFixed(1))),
                                        ],
                                      );
                                    }).toList(),
                                  ),
                                  const SizedBox(height: 8),
                                  FilledButton(
                                    onPressed: _applyModeB,
                                    child: const Text(
                                        'Valider et activer la station'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  // MODE C: Antenne (1 visée arrière)
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.blueGrey.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'Cheminement en antenne (1 visée) : visez d\'abord ce futur emplacement depuis la station précédente, puis installez-vous dessus et faites 1 seule visée arrière vers la station ou un repère connu.',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _antNameCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Nom nouvelle station',
                                    isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 100,
                              child: TextField(
                                controller: _antHiCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'hi (m)', isDense: true),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: _resolveTargetKey(_antSetupKey) != null
                              ? _antSetupKey
                              : null,
                          decoration: const InputDecoration(
                            labelText:
                                'Point connu où vous êtes installé (visé depuis S1)',
                            isDense: true,
                          ),
                          items: [
                            ...points.map(
                              (p) => DropdownMenuItem<String>(
                                value: 'P:${p.observationId}',
                                child: Text(
                                  '${p.pointNumber} (${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)}, ${p.z.toStringAsFixed(2)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            ...stations.map(
                              (s) => DropdownMenuItem<String>(
                                value: 'S:${s.id}',
                                child: Text(
                                  'Station ${s.name} (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _antSetupKey = v),
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: _resolveTargetKey(_antBackKey) != null
                              ? _antBackKey
                              : null,
                          decoration: const InputDecoration(
                            labelText:
                                'Visée arrière connue (Station S1 ou repère)',
                            isDense: true,
                          ),
                          items: [
                            ...stations.map(
                              (s) => DropdownMenuItem<String>(
                                value: 'S:${s.id}',
                                child: Text(
                                  'Station ${s.name} (${s.x.toStringAsFixed(2)}, ${s.y.toStringAsFixed(2)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            ...points.map(
                              (p) => DropdownMenuItem<String>(
                                value: 'P:${p.observationId}',
                                child: Text(
                                  '${p.pointNumber} (${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _antBackKey = v),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _antHzCtrl,
                                decoration: InputDecoration(
                                    labelText: 'Hz ($_angleSym)', isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _antVCtrl,
                                decoration: InputDecoration(
                                    labelText: 'V ($_angleSym)', isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _antDiCtrl,
                                decoration: const InputDecoration(
                                    labelText: 'Di (m)', isDense: true),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonalIcon(
                          onPressed: _measureAntenna,
                          icon: const Icon(Icons.radar, size: 16),
                          label: const Text('Mesurer la visée arrière'),
                        ),
                        if (_antComputedG0Rad != null) ...[
                          const SizedBox(height: 10),
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'G0 calculé : ${_degToDisplay(_antComputedG0Rad! * 180 / math.pi).toStringAsFixed(4)} $_angleSym',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  Text(
                                    'Contrôle distance Dh : ${_antDeltaDhMm!.toStringAsFixed(1)} mm  •  ΔZ : ${_antDeltaZMm!.toStringAsFixed(1)} mm',
                                    style: TextStyle(
                                      color: _residualColor(
                                          _antDeltaDhMm! / 1000.0),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _antComputedG0Rad == null
                              ? null
                              : _applyAntennaStation,
                          child: const Text(
                              'Créer et activer la station en antenne'),
                        ),
                      ],
                    ),
                  ),
                ],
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
