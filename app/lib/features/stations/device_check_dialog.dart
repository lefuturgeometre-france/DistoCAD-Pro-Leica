import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../hardware/disto_hardware_service.dart';
import '../projects/topo_project_controller.dart';
import '../settings/settings_service.dart';

class DeviceCheckEntry {
  final String label;
  double? hz1Deg;
  double? v1Deg;
  double? di1M;
  double? hz2Deg;
  double? v2Deg;
  double? di2M;

  DeviceCheckEntry({
    required this.label,
    this.hz1Deg,
    this.v1Deg,
    this.di1M,
    this.hz2Deg,
    this.v2Deg,
    this.di2M,
  });

  bool get isComplete =>
      hz1Deg != null &&
      v1Deg != null &&
      di1M != null &&
      hz2Deg != null &&
      v2Deg != null &&
      di2M != null;

  double get deltaDistMm => isComplete ? (di2M! - di1M!) * 1000.0 : 0.0;

  /// Horizontal collimation 2c in mgon: Hz2 - (Hz1 + 200 gon).
  double get collimation2cMgon {
    if (!isComplete) return 0.0;
    final hz1Gon = hz1Deg! * 10.0 / 9.0;
    final hz2Gon = hz2Deg! * 10.0 / 9.0;
    var diff = (hz2Gon - (hz1Gon + 200.0)) % 400.0;
    if (diff > 200.0) diff -= 400.0;
    if (diff < -200.0) diff += 400.0;
    return diff * 1000.0;
  }

  /// Vertical index error 2i in mgon:
  /// - If Face II is plunged (V2 > 180°): (V1 + V2) - 400 gon.
  /// - If Face II is rotated horizontally on DST 360 without plunging (V2 <= 180°): V2 - V1.
  double get verticalIndex2iMgon {
    if (!isComplete) return 0.0;
    final v1Gon = v1Deg! * 10.0 / 9.0;
    final v2Gon = v2Deg! * 10.0 / 9.0;
    double diff;
    if (v2Deg! > 180.0) {
      diff = (v1Gon + v2Gon) - 400.0;
    } else {
      diff = v2Gon - v1Gon;
    }
    while (diff > 200.0) {
      diff -= 400.0;
    }
    while (diff < -200.0) {
      diff += 400.0;
    }
    return diff * 1000.0;
  }

  /// 2D horizontal coordinate discrepancy (mm) between Face I and Face II.
  double get deltaXyMm {
    if (!isComplete) return 0.0;
    final dh1 = di1M! * math.sin(v1Deg! * math.pi / 180.0);
    final x1 = dh1 * math.sin(hz1Deg! * math.pi / 180.0);
    final y1 = dh1 * math.cos(hz1Deg! * math.pi / 180.0);

    final hz2Opp = (hz2Deg! - 180.0) * math.pi / 180.0;
    final v2EffRad = (v2Deg! > 180.0 ? (360.0 - v2Deg!) : v2Deg!) * math.pi / 180.0;
    final dh2 = di2M! * math.sin(v2EffRad);
    final x2 = dh2 * math.sin(hz2Opp);
    final y2 = dh2 * math.cos(hz2Opp);

    return math.sqrt((x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1)) * 1000.0;
  }

  /// Altitude discrepancy (mm) between Face I and Face II.
  double get deltaZMm {
    if (!isComplete) return 0.0;
    final dz1 = di1M! * math.cos(v1Deg! * math.pi / 180.0);
    final v2EffRad = (v2Deg! > 180.0 ? (360.0 - v2Deg!) : v2Deg!) * math.pi / 180.0;
    final dz2 = di2M! * math.cos(v2EffRad);
    return (dz2 - dz1) * 1000.0;
  }
}

class DeviceCheckDialog extends StatefulWidget {
  final TopoProjectController controller;
  final DistoHardwareService hardware;

  const DeviceCheckDialog({
    super.key,
    required this.controller,
    required this.hardware,
  });

  @override
  State<DeviceCheckDialog> createState() => _DeviceCheckDialogState();
}

class _DeviceCheckDialogState extends State<DeviceCheckDialog> {
  late final List<DeviceCheckEntry> _entries;
  StreamSubscription<RawDistoMeasurement>? _measSub;
  int _activeIdx = 0;
  int _activeFace = 1; // 1 = Face I (CG), 2 = Face II (CD)

  @override
  void initState() {
    super.initState();
    final existing = widget.controller.deviceCheckResults;
    if (existing.isNotEmpty) {
      _entries = existing
          .map((e) => DeviceCheckEntry(
                label: e.label,
                hz1Deg: e.hz1Deg,
                v1Deg: e.v1Deg,
                di1M: e.di1M,
                hz2Deg: e.hz2Deg,
                v2Deg: e.v2Deg,
                di2M: e.di2M,
              ))
          .toList();
    } else {
      _entries = [
        DeviceCheckEntry(label: 'Cible 1'),
        DeviceCheckEntry(label: 'Cible 2'),
      ];
    }
    _measSub = widget.hardware.measurementStream.listen(_onMeasurement);
  }

  @override
  void dispose() {
    _measSub?.cancel();
    super.dispose();
  }

  void _onMeasurement(RawDistoMeasurement m) {
    if (!mounted || _entries.isEmpty) return;
    final idx = _activeIdx.clamp(0, _entries.length - 1);
    final e = _entries[idx];
    setState(() {
      if (_activeFace == 1) {
        e.hz1Deg = m.hzDeg;
        e.v1Deg = m.vDeg;
        e.di1M = m.slopeDistM;
        _activeFace = 2;
      } else {
        e.hz2Deg = m.hzDeg;
        e.v2Deg = m.vDeg;
        e.di2M = m.slopeDistM;
        _activeFace = 1;
        _activeIdx = (idx + 1) % _entries.length;
      }
    });
    widget.controller.setDeviceCheckResults(_entries);
  }

  Future<void> _triggerFace(int idx, int face) async {
    setState(() {
      _activeIdx = idx;
      _activeFace = face;
    });
    if (widget.hardware.isSimulated) {
      final baseHz = 45.0 * (idx + 1);
      final m = await widget.hardware.measureManual(
        hzDeg: face == 1 ? baseHz : (baseHz + 180.02) % 360.0,
        vDeg: face == 1 ? 88.5 : 271.51,
        slopeDistM: 12.345 + (face == 2 ? 0.001 : 0.0),
      );
      _onMeasurement(m);
    } else {
      try {
        await widget.hardware.triggerSingleMeasurement();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Test Appareil — Double Retournement'),
      content: SizedBox(
        width: 720,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Mesurez chaque cible en Face I (CG) puis retournez de 200 gon en Face II (CD). Prochaine mesure : ${_entries.isNotEmpty ? _entries[_activeIdx].label : "-"} Face ${_activeFace == 1 ? "I" : "II"}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                itemCount: _entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (ctx, i) {
                  final e = _entries[i];
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  e.label,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                              ),
                              if (_entries.length > 1)
                                IconButton(
                                  tooltip: 'Supprimer',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () {
                                    setState(() {
                                      _entries.removeAt(i);
                                      if (_activeIdx >= _entries.length) {
                                        _activeIdx = 0;
                                      }
                                    });
                                    widget.controller
                                        .setDeviceCheckResults(_entries);
                                  },
                                  icon: const Icon(Icons.delete_outline,
                                      size: 18, color: Colors.redAccent),
                                ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () => _triggerFace(i, 1),
                                icon: Icon(
                                  e.di1M != null
                                      ? Icons.check_circle
                                      : Icons.radar,
                                  size: 16,
                                  color: e.di1M != null ? Colors.green : null,
                                ),
                                label: Text(e.di1M != null
                                    ? 'Face I : ${e.di1M!.toStringAsFixed(4)}m'
                                    : 'Mesurer Face I'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: () => _triggerFace(i, 2),
                                icon: Icon(
                                  e.di2M != null
                                      ? Icons.check_circle
                                      : Icons.radar,
                                  size: 16,
                                  color: e.di2M != null ? Colors.green : null,
                                ),
                                label: Text(e.di2M != null
                                    ? 'Face II : ${e.di2M!.toStringAsFixed(4)}m'
                                    : 'Mesurer Face II'),
                              ),
                            ],
                          ),
                          if (e.di1M != null || e.di2M != null) ...[
                            const SizedBox(height: 6),
                            if (e.di1M != null)
                              Text(
                                'F1: Hz=${SettingsService.instance.formatAngle(e.hz1Deg!)}  V=${SettingsService.instance.formatAngle(e.v1Deg!)}  Di=${e.di1M!.toStringAsFixed(4)}m',
                                style: const TextStyle(
                                    fontFamily: 'monospace', fontSize: 11),
                              ),
                            if (e.di2M != null)
                              Text(
                                'F2: Hz=${SettingsService.instance.formatAngle(e.hz2Deg!)}  V=${SettingsService.instance.formatAngle(e.v2Deg!)}  Di=${e.di2M!.toStringAsFixed(4)}m',
                                style: const TextStyle(
                                    fontFamily: 'monospace', fontSize: 11),
                              ),
                          ],
                          if (e.isComplete) ...[
                            const SizedBox(height: 4),
                            Text(
                              'ΔDi: ${e.deltaDistMm.toStringAsFixed(1)} mm  •  2c (Hz): ${e.collimation2cMgon.toStringAsFixed(1)} mgon  •  2i (V): ${e.verticalIndex2iMgon.toStringAsFixed(1)} mgon  •  ΔXY: ${e.deltaXyMm.toStringAsFixed(1)} mm  •  ΔZ: ${e.deltaZMm.toStringAsFixed(1)} mm',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: e.deltaXyMm <= 5.0
                                    ? Colors.green
                                    : e.deltaXyMm <= 15.0
                                        ? Colors.orange
                                        : Colors.redAccent,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                setState(() {
                  _entries.add(
                    DeviceCheckEntry(label: 'Cible ${_entries.length + 1}'),
                  );
                });
              },
              icon: const Icon(Icons.add),
              label: const Text('Ajouter une cible'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.controller.setDeviceCheckResults(_entries);
            Navigator.pop(context);
          },
          child: const Text('Fermer'),
        ),
      ],
    );
  }
}
