import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../exports/export_helper.dart';

class FieldLogEntry {
  final DateTime timestamp;
  final String category;
  final String summary;
  final String details;

  const FieldLogEntry({
    required this.timestamp,
    required this.category,
    required this.summary,
    this.details = '',
  });

  Map<String, dynamic> toJson() => {
        'ts': timestamp.toIso8601String(),
        'cat': category,
        'sum': summary,
        'det': details,
      };

  factory FieldLogEntry.fromJson(Map<String, dynamic> j) => FieldLogEntry(
        timestamp: DateTime.tryParse(j['ts'] as String? ?? '') ?? DateTime.now(),
        category: j['cat'] as String? ?? 'ACTION',
        summary: j['sum'] as String? ?? '',
        details: j['det'] as String? ?? '',
      );

  String formatLine() {
    final ts = timestamp.toIso8601String().replaceFirst('T', ' ').substring(0, 19);
    return details.isEmpty
        ? '[$ts] [$category] $summary'
        : '[$ts] [$category] $summary | $details';
  }
}

/// Persistent per-project field logbook ("Carnet de Terrain") recording every
/// measurement, coding, station move/resection, project edit, and export.
class FieldLogbookService extends ChangeNotifier {
  FieldLogbookService._();
  static final FieldLogbookService instance = FieldLogbookService._();

  String _baseDir = '';
  int? _activeProjectId;
  final List<FieldLogEntry> _entries = [];

  List<FieldLogEntry> get entries => List.unmodifiable(_entries);

  void configureBaseDir(String appSupportPath) {
    _baseDir = appSupportPath;
  }

  File? _fileFor(int projectId) {
    if (_baseDir.isEmpty) return null;
    return File(
        '$_baseDir${Platform.pathSeparator}carnet_projet_$projectId.json');
  }

  Future<void> loadProject(int projectId) async {
    _activeProjectId = projectId;
    _entries.clear();
    final f = _fileFor(projectId);
    if (f != null && await f.exists()) {
      try {
        final raw = jsonDecode(await f.readAsString()) as List<dynamic>;
        for (final item in raw.whereType<Map<String, dynamic>>()) {
          _entries.add(FieldLogEntry.fromJson(item));
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> logAction({
    int? projectId,
    required String category,
    required String summary,
    String details = '',
  }) async {
    final pid = projectId ?? _activeProjectId;
    final entry = FieldLogEntry(
      timestamp: DateTime.now(),
      category: category,
      summary: summary,
      details: details,
    );
    if (pid == _activeProjectId || _activeProjectId == null) {
      _entries.add(entry);
      if (_entries.length > 2000) {
        _entries.removeAt(0);
      }
      notifyListeners();
    }
    if (pid != null) {
      await _persist(pid);
    }
  }

  Future<void> _persist(int projectId) async {
    final f = _fileFor(projectId);
    if (f == null) return;
    try {
      await f.writeAsString(
        jsonEncode(_entries.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  String exportText() => _entries.map((e) => e.formatLine()).join('\n');

  Future<void> clearCurrent() async {
    _entries.clear();
    if (_activeProjectId != null) {
      await _persist(_activeProjectId!);
    }
    notifyListeners();
  }
}

class FieldLogbookDialog extends StatefulWidget {
  final String projectName;

  const FieldLogbookDialog({super.key, required this.projectName});

  @override
  State<FieldLogbookDialog> createState() => _FieldLogbookDialogState();
}

class _FieldLogbookDialogState extends State<FieldLogbookDialog> {
  String _search = '';
  String? _catFilter;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: FieldLogbookService.instance,
      builder: (context, _) {
        final all = FieldLogbookService.instance.entries;
        final cats = all.map((e) => e.category).toSet().toList()..sort();
        final filtered = all.where((e) {
          if (_catFilter != null && e.category != _catFilter) return false;
          if (_search.trim().isEmpty) return true;
          final q = _search.trim().toLowerCase();
          return e.summary.toLowerCase().contains(q) ||
              e.details.toLowerCase().contains(q) ||
              e.category.toLowerCase().contains(q);
        }).toList();

        return AlertDialog(
          title: Text('Carnet de Terrain — ${widget.projectName} (${filtered.length})'),
          content: SizedBox(
            width: 760,
            height: 520,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 240,
                      child: TextField(
                        onChanged: (v) => setState(() => _search = v),
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search, size: 18),
                          hintText: 'Rechercher point, code, action...',
                          isDense: true,
                        ),
                      ),
                    ),
                    DropdownButton<String?>(
                      value: _catFilter,
                      hint: const Text('Toutes catégories'),
                      items: [
                        const DropdownMenuItem(
                            value: null, child: Text('Toutes catégories')),
                        ...cats.map((c) =>
                            DropdownMenuItem(value: c, child: Text(c))),
                      ],
                      onChanged: (v) => setState(() => _catFilter = v),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        final text = FieldLogbookService.instance.exportText();
                        await saveExportBytes(
                          dialogTitle: 'Exporter Carnet de Terrain (.txt)',
                          fileName: '${widget.projectName}_carnet.txt',
                          bytes: utf8.encode(text),
                        );
                      },
                      icon: const Icon(Icons.download, size: 16),
                      label: const Text('Exporter .txt'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text('Aucune action enregistrée pour le moment.'),
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final e = filtered[filtered.length - 1 - i];
                            final ts = e.timestamp
                                .toIso8601String()
                                .replaceFirst('T', ' ')
                                .substring(0, 19);
                            return ListTile(
                              dense: true,
                              leading: Chip(
                                label: Text(e.category,
                                    style: const TextStyle(fontSize: 10)),
                                visualDensity: VisualDensity.compact,
                              ),
                              title: Text(e.summary,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                '$ts${e.details.isNotEmpty ? " • ${e.details}" : ""}',
                                style: const TextStyle(
                                    fontFamily: 'monospace', fontSize: 11),
                              ),
                            );
                          },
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
      },
    );
  }
}
