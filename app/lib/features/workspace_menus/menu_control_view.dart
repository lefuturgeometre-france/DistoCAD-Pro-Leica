import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/constants.dart';
import '../../src/rust/api/topo_api.dart' as rust_api;
import '../../src/rust/db/sqlite.dart';
import '../cogo/cogo_dialog.dart';
import '../diagnostics/field_logbook_service.dart';
import '../hardware/disto_hardware_service.dart';
import '../importers/import_dialog.dart';
import '../projects/topo_project_controller.dart';
import '../settings/settings_service.dart';
import '../stations/device_check_dialog.dart';

class MenuControlView extends StatefulWidget {
  final TopoProjectController controller;
  final DistoHardwareService hardware;

  const MenuControlView({
    super.key,
    required this.controller,
    required this.hardware,
  });

  @override
  State<MenuControlView> createState() => _MenuControlViewState();
}

class _MenuControlViewState extends State<MenuControlView> {
  StationDeviationReportDto? _report;
  bool _loadingReport = false;

  @override
  void initState() {
    super.initState();
    _loadReport();
  }

  Future<void> _loadReport() async {
    final sid = widget.controller.activeSurvey?.id;
    if (sid == null) return;
    setState(() => _loadingReport = true);
    try {
      final rep = await rust_api.getStationDeviationReport(
        surveyId: sid,
        warnThresholdMm: 5.0,
        failThresholdMm: 10.0,
      );
      if (mounted) {
        setState(() {
          _report = rep;
          _loadingReport = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingReport = false);
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'OK':
        return Colors.green;
      case 'ATTENTION':
        return Colors.orange;
      default:
        return Colors.redAccent;
    }
  }

  DataRow _buildInterStationRow(dynamic a, dynamic b) {
    final dx = (b.x as double) - (a.x as double);
    final dy = (b.y as double) - (a.y as double);
    final dz = (b.z as double) - (a.z as double);
    final dh = math.sqrt(dx * dx + dy * dy);
    final di = math.sqrt(dh * dh + dz * dz);
    var gDeg = math.atan2(dx, dy) * 180.0 / math.pi;
    if (gDeg < 0) gDeg += 360.0;
    return DataRow(cells: [
      DataCell(Text('${a.name} ↔ ${b.name}',
          style: const TextStyle(fontWeight: FontWeight.bold))),
      DataCell(Text(dh.toStringAsFixed(4))),
      DataCell(Text(di.toStringAsFixed(4))),
      DataCell(Text(dz.toStringAsFixed(4))),
      DataCell(Text(SettingsService.instance.formatAngle(gDeg))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final stations = controller.stations;
    final checks = controller.deviceCheckResults;
    final completedChecks = checks.where((c) => c.isComplete).toList();

    final sysLayers = <(String, String, Color)>[
      (AppConstants.sysLayerPoints, 'Points (Croix)', Colors.lightBlueAccent),
      (AppConstants.sysLayerNumbers, 'Numéros de points', Colors.white70),
      (AppConstants.sysLayerAltitudes, 'Altitudes Z', Colors.amber),
      (AppConstants.sysLayerReferences, 'Points de repère', Colors.amberAccent),
      (AppConstants.sysLayerStations, 'Stations', Colors.red),
      (AppConstants.sysLayerSightlines, 'Lignes de visée', Colors.blueGrey),
      (AppConstants.sysLayerManual, 'Édition manuelle', Colors.orange),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Contrôle, Écarts & Double Retournement',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _loadReport,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Actualiser'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => FieldLogbookDialog(
                        projectName:
                            controller.activeProject?.name ?? 'Projet',
                      ),
                    ),
                    icon: const Icon(Icons.menu_book_outlined, size: 16),
                    label: const Text('Carnet'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => CogoDialog(controller: controller),
                    ),
                    icon: const Icon(Icons.calculate_outlined, size: 16),
                    label: const Text('Calculs COGO'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => ImportDialog(controller: controller),
                    ),
                    icon: const Icon(Icons.file_upload_outlined, size: 16),
                    label: const Text('Importer DXF / CSV'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 1. Vérification Appareil — Double Retournement (F1/F2)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'Vérification Appareil — Double Retournement (F1 / F2)',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          if (checks.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: () =>
                                  controller.setDeviceCheckResults(const []),
                              icon: const Icon(Icons.delete_outline, size: 16),
                              label: const Text('Effacer'),
                            ),
                          FilledButton.icon(
                            onPressed: () async {
                              await showDialog(
                                context: context,
                                builder: (_) => DeviceCheckDialog(
                                  controller: controller,
                                  hardware: widget.hardware,
                                ),
                              );
                              if (mounted) setState(() {});
                            },
                            icon: const Icon(Icons.flip_camera_android, size: 16),
                            label: const Text('Mesurer / Tester (F1/F2)'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (completedChecks.isEmpty)
                    const Text(
                      'Aucun test en double retournement enregistré sur ce relevé. Lancez un test pour contrôler 2c, 2i, ΔDi et l\'inclure automatiquement aux PDF.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    )
                  else
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 32,
                        dataRowMinHeight: 30,
                        dataRowMaxHeight: 36,
                        columns: const [
                          DataColumn(label: Text('Cible')),
                          DataColumn(label: Text('ΔDi (mm)')),
                          DataColumn(label: Text('2c Hz (mgon)')),
                          DataColumn(label: Text('2i V (mgon)')),
                          DataColumn(label: Text('ΔXY (mm)')),
                          DataColumn(label: Text('ΔZ (mm)')),
                        ],
                        rows: completedChecks.map((c) {
                          return DataRow(cells: [
                            DataCell(Text(c.label,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold))),
                            DataCell(Text(((c.di2M! - c.di1M!) * 1000.0)
                                .toStringAsFixed(1))),
                            DataCell(
                                Text(c.collimation2cMgon.toStringAsFixed(1))),
                            DataCell(
                                Text(c.verticalIndex2iMgon.toStringAsFixed(1))),
                            DataCell(Text(c.deltaXyMm.toStringAsFixed(1))),
                            DataCell(Text(c.deltaZMm.toStringAsFixed(1))),
                          ]);
                        }).toList(),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 2. Écarts & Visualisation des Stations
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Écarts des Stations & Détail des Recalages',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ),
                      if (_report != null)
                        Chip(
                          label: Text(
                            _report!.globalStatus,
                            style: const TextStyle(
                                fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                          backgroundColor: _statusColor(_report!.globalStatus)
                              .withValues(alpha: 0.2),
                        ),
                    ],
                  ),
                  if (_loadingReport)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_report == null || _report!.stations.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'Aucune station enregistrée sur ce relevé.',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    )
                  else ...[
                    Text(
                      'RMS Global XY : ${_report!.globalRmsXyMm.toStringAsFixed(2)} mm  •  '
                      'RMS Z : ${_report!.globalRmsZMm.toStringAsFixed(2)} mm  •  '
                      'Écart Max : ${_report!.globalMaxDxyMm.toStringAsFixed(2)} mm',
                      style: const TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 32,
                        dataRowMinHeight: 30,
                        dataRowMaxHeight: 38,
                        columns: const [
                          DataColumn(label: Text('Station')),
                          DataColumn(label: Text('Mode')),
                          DataColumn(label: Text('G0')),
                          DataColumn(label: Text('ΔDh (mm)')),
                          DataColumn(label: Text('RMS XY (mm)')),
                          DataColumn(label: Text('RMS Z (mm)')),
                          DataColumn(label: Text('Statut')),
                        ],
                        rows: _report!.stations.map((s) {
                          return DataRow(cells: [
                            DataCell(Text(s.stationName,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold))),
                            DataCell(Text(s.stationType)),
                            DataCell(
                                Text(SettingsService.instance.formatAngle(s.g0Deg))),
                            DataCell(
                                Text(s.controlDistDiffMm.toStringAsFixed(1))),
                            DataCell(Text(s.rmsXyMm.toStringAsFixed(2))),
                            DataCell(Text(s.rmsZMm.toStringAsFixed(2))),
                            DataCell(Text(
                              s.status,
                              style: TextStyle(
                                color: _statusColor(s.status),
                                fontWeight: FontWeight.bold,
                              ),
                            )),
                          ]);
                        }).toList(),
                      ),
                    ),
                    for (final s in _report!.stations)
                      if (s.residuals.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Résidus ${s.stationName} (${s.stationType}) :',
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 12),
                        ),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: DataTable(
                            headingRowHeight: 28,
                            dataRowMinHeight: 26,
                            dataRowMaxHeight: 32,
                            columns: const [
                              DataColumn(label: Text('Cible')),
                              DataColumn(label: Text('ΔX (mm)')),
                              DataColumn(label: Text('ΔY (mm)')),
                              DataColumn(label: Text('ΔXY (mm)')),
                              DataColumn(label: Text('ΔZ (mm)')),
                            ],
                            rows: s.residuals
                                .map((r) => DataRow(cells: [
                                      DataCell(Text(r.label)),
                                      DataCell(
                                          Text(r.dxMm.toStringAsFixed(1))),
                                      DataCell(
                                          Text(r.dyMm.toStringAsFixed(1))),
                                      DataCell(
                                          Text(r.dxyMm.toStringAsFixed(1))),
                                      DataCell(
                                          Text(r.dzMm.toStringAsFixed(1))),
                                    ]))
                                .toList(),
                          ),
                        ),
                      ],
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 3. Distances & Dénivelés Inter-Stations
          if (stations.length >= 2)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Distances & Écarts Inter-Stations',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 32,
                        dataRowMinHeight: 28,
                        dataRowMaxHeight: 34,
                        columns: const [
                          DataColumn(label: Text('Liaison')),
                          DataColumn(label: Text('Dh (m)')),
                          DataColumn(label: Text('Di (m)')),
                          DataColumn(label: Text('ΔZ (m)')),
                          DataColumn(label: Text('Gisement')),
                        ],
                        rows: [
                          for (var i = 0; i < stations.length; i++)
                            for (var j = i + 1; j < stations.length; j++)
                              _buildInterStationRow(stations[i], stations[j]),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (stations.length >= 2) const SizedBox(height: 12),

          // 4. Calques & Accrochage OSNAP
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Calques & Accrochage OSNAP',
                      style: Theme.of(context).textTheme.titleSmall),
                  SwitchListTile(
                    dense: true,
                    secondary: const Icon(Icons.gps_fixed, size: 18),
                    title: const Text('Accrochage OSNAP aux sommets DXF'),
                    value: controller.osnapEnabled,
                    onChanged: controller.setOsnapEnabled,
                  ),
                  const Divider(),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final (id, label, color) in sysLayers)
                        FilterChip(
                          avatar: Icon(Icons.circle, size: 12, color: color),
                          label:
                              Text(label, style: const TextStyle(fontSize: 12)),
                          selected: controller.isLayerVisible(id),
                          onSelected: (_) =>
                              controller.toggleLayerVisibility(id),
                        ),
                      for (final l in controller.cadScene.layers)
                        FilterChip(
                          label: Text('${l.name} (${l.entityCount})',
                              style: const TextStyle(fontSize: 12)),
                          selected: controller.isLayerVisible(l.name),
                          onSelected: (_) =>
                              controller.toggleLayerVisibility(l.name),
                        ),
                      for (final u in controller.underlays)
                        FilterChip(
                          label: Text('DXF: ${u.name}',
                              style: const TextStyle(fontSize: 12)),
                          selected:
                              controller.isLayerVisible('UNDERLAY_${u.id}'),
                          onSelected: (_) => controller
                              .toggleLayerVisibility('UNDERLAY_${u.id}'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
