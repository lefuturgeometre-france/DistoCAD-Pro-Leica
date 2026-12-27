import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/app_theme.dart';
import '../../core/constants.dart';
import '../../src/rust/api/topo_api.dart' as rust_api;

enum LengthUnit { m, cm, mm, ftIn }

enum AreaUnit { m2, sqFt }

enum AngleUnit { degrees, gon }

class SavedDistoDevice {
  final String name;
  final String mac;
  final bool isDefault;

  const SavedDistoDevice({
    required this.name,
    required this.mac,
    this.isDefault = false,
  });

  SavedDistoDevice copyWith({String? name, String? mac, bool? isDefault}) {
    return SavedDistoDevice(
      name: name ?? this.name,
      mac: mac ?? this.mac,
      isDefault: isDefault ?? this.isDefault,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'mac': mac,
        'isDefault': isDefault,
      };

  factory SavedDistoDevice.fromJson(Map<String, dynamic> j) => SavedDistoDevice(
        name: j['name'] as String? ?? 'Leica DISTO',
        mac: j['mac'] as String? ?? '',
        isDefault: j['isDefault'] as bool? ?? false,
      );
}

class SettingsService extends ChangeNotifier {
  SettingsService._();
  static final SettingsService instance = SettingsService._();

  static const _hardwareCmd = MethodChannel('distocad/hardware_cmd');

  // 1. Apparence
  AppThemeStyle themeStyle = AppThemeStyle.dark;
  double planTextSize = 11.0;

  // 2. Appareils & Connexion Auto
  List<SavedDistoDevice> savedDevices = [];
  bool autoConnectOnStartup = true;

  // 3. Unités & Précision
  LengthUnit lengthUnit = LengthUnit.m;
  int decimals = 3;
  AreaUnit areaUnit = AreaUnit.m2;
  AngleUnit angleUnit = AngleUnit.gon;
  bool slopeInPercent = true;

  // 4. Paramètres Chantier
  double defaultInstrumentHeight = AppConstants.defaultInstrumentHeight;
  double defaultTargetHeight = AppConstants.defaultTargetHeight;
  double defaultWallThicknessCm = 15.0;
  String pointPrefix = 'P';
  int pointStep = 1;
  double helmertToleranceMm = 5.0;
  double stakeoutToleranceMm = 5.0;
  double bubbleToleranceDeg = 1.5;
  bool soundFeedbackEnabled = true;
  bool hapticFeedbackEnabled = true;
  bool keepScreenOn = true;
  String defaultExportDir = '';
  int autoBackupIntervalMin = 5;

  static const List<String> allPointColumns = [
    'matricule',
    'code',
    'label',
    'x',
    'y',
    'z',
    'hz',
    'v',
    'di',
    'dh',
    'ht',
    'station',
    'mode',
  ];

  static const Map<String, String> pointColumnLabels = {
    'matricule': 'Matricule',
    'code': 'Code',
    'label': 'Libellé',
    'x': 'X (m)',
    'y': 'Y (m)',
    'z': 'Z (m)',
    'hz': 'Hz',
    'v': 'V',
    'di': 'Di (m)',
    'dh': 'Dh (m)',
    'ht': 'ht (m)',
    'station': 'Station',
    'mode': 'Mode',
  };

  List<String> visiblePointColumns = List.of(allPointColumns);

  bool _loaded = false;
  bool get isLoaded => _loaded;

  Future<File> _settingsFile() async {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}${Platform.pathSeparator}distocad_settings.json');
  }

  Future<void> load() async {
    try {
      final f = await _settingsFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        final map = jsonDecode(raw) as Map<String, dynamic>;
        themeStyle = _parseTheme(map['themeStyle'] as String?);
        planTextSize = (map['planTextSize'] as num?)?.toDouble() ?? 11.0;
        final devs = map['savedDevices'] as List<dynamic>? ?? const [];
        savedDevices = devs
            .whereType<Map<String, dynamic>>()
            .map(SavedDistoDevice.fromJson)
            .where((d) => d.mac.isNotEmpty)
            .toList();
        autoConnectOnStartup = map['autoConnectOnStartup'] as bool? ?? true;
        lengthUnit = _parseLengthUnit(map['lengthUnit'] as String?);
        decimals = ((map['decimals'] as num?)?.toInt() ?? 3).clamp(2, 3);
        areaUnit = _parseAreaUnit(map['areaUnit'] as String?);
        angleUnit = _parseAngleUnit(map['angleUnit'] as String?);
        slopeInPercent = map['slopeInPercent'] as bool? ?? true;
        defaultInstrumentHeight =
            (map['defaultInstrumentHeight'] as num?)?.toDouble() ??
                AppConstants.defaultInstrumentHeight;
        defaultTargetHeight =
            (map['defaultTargetHeight'] as num?)?.toDouble() ??
                AppConstants.defaultTargetHeight;
        defaultWallThicknessCm =
            ((map['defaultWallThicknessCm'] as num?)?.toDouble() ?? 15.0)
                .clamp(1.0, 200.0);
        pointPrefix = map['pointPrefix'] as String? ?? 'P';
        pointStep = ((map['pointStep'] as num?)?.toInt() ?? 1).clamp(1, 100);
        helmertToleranceMm =
            (map['helmertToleranceMm'] as num?)?.toDouble() ?? 5.0;
        stakeoutToleranceMm =
            (map['stakeoutToleranceMm'] as num?)?.toDouble() ?? 5.0;
        bubbleToleranceDeg =
            (map['bubbleToleranceDeg'] as num?)?.toDouble() ?? 1.5;
        soundFeedbackEnabled = map['soundFeedbackEnabled'] as bool? ?? true;
        hapticFeedbackEnabled = map['hapticFeedbackEnabled'] as bool? ?? true;
        keepScreenOn = map['keepScreenOn'] as bool? ?? true;
        defaultExportDir = map['defaultExportDir'] as String? ?? '';
        autoBackupIntervalMin =
            ((map['autoBackupIntervalMin'] as num?)?.toInt() ?? 5)
                .clamp(1, 60);
        final colsRaw = map['visiblePointColumns'] as List<dynamic>?;
        if (colsRaw != null && colsRaw.isNotEmpty) {
          final parsed = colsRaw
              .whereType<String>()
              .where(allPointColumns.contains)
              .toList();
          if (parsed.isNotEmpty) {
            visiblePointColumns = parsed;
          }
        }
      }
    } catch (_) {
      // Fallback safely to defaults if settings file is missing or unreadable.
    }
    _loaded = true;
    await applyWakelock();
    notifyListeners();
  }

  Map<String, dynamic> toJsonMap() => {
        'themeStyle': themeStyle.name,
        'planTextSize': planTextSize,
        'savedDevices': savedDevices.map((d) => d.toJson()).toList(),
        'autoConnectOnStartup': autoConnectOnStartup,
        'lengthUnit': lengthUnit.name,
        'decimals': decimals,
        'areaUnit': areaUnit.name,
        'angleUnit': angleUnit.name,
        'slopeInPercent': slopeInPercent,
        'defaultInstrumentHeight': defaultInstrumentHeight,
        'defaultTargetHeight': defaultTargetHeight,
        'defaultWallThicknessCm': defaultWallThicknessCm,
        'pointPrefix': pointPrefix,
        'pointStep': pointStep,
        'helmertToleranceMm': helmertToleranceMm,
        'stakeoutToleranceMm': stakeoutToleranceMm,
        'bubbleToleranceDeg': bubbleToleranceDeg,
        'soundFeedbackEnabled': soundFeedbackEnabled,
        'hapticFeedbackEnabled': hapticFeedbackEnabled,
        'keepScreenOn': keepScreenOn,
        'defaultExportDir': defaultExportDir,
        'autoBackupIntervalMin': autoBackupIntervalMin,
        'visiblePointColumns': visiblePointColumns,
      };

  String exportJson() =>
      const JsonEncoder.withIndent('  ').convert(toJsonMap());

  Future<void> importJson(String raw) async {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Fichier de paramètres JSON invalide.');
    }
    final f = await _settingsFile();
    await f.writeAsString(const JsonEncoder.withIndent('  ').convert(decoded));
    await load();
  }

  /// Bundles the entire application data (settings, SQLite DB, photos, device
  /// checks, and field logbooks) into a portable ZIP archive.
  Future<Uint8List> exportFullAppBackupZip() async {
    await save();
    final dir = await getApplicationSupportDirectory();
    final archive = Archive();
    if (await dir.exists()) {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          final rel = entity.path
              .substring(dir.path.length)
              .replaceAll('\\', '/')
              .replaceFirst(RegExp(r'^/'), '');
          if (rel.isEmpty) continue;
          final bytes = await entity.readAsBytes();
          archive.addFile(ArchiveFile(rel, bytes.length, bytes));
        }
      }
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// Restores all projects, photos, logbooks, and user settings from a full
  /// application backup ZIP.
  Future<void> importFullAppBackupZip(Uint8List zipBytes) async {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    if (archive.isEmpty) {
      throw const FormatException('Archive de sauvegarde vide ou invalide.');
    }
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    for (final file in archive) {
      if (!file.isFile) continue;
      final cleanName = file.name.replaceAll('..', '').replaceAll('\\', '/');
      if (cleanName.isEmpty) continue;
      final outFile = File(
        '${dir.path}${Platform.pathSeparator}${cleanName.replaceAll('/', Platform.pathSeparator)}',
      );
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(file.content as List<int>, flush: true);
    }
    final dbPath =
        '${dir.path}${Platform.pathSeparator}${AppConstants.dbFileName}';
    await rust_api.initDatabase(dbPath: dbPath);
    await load();
  }

  Future<void> save() async {
    try {
      final f = await _settingsFile();
      await f.writeAsString(exportJson());
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setThemeStyle(AppThemeStyle style) async {
    themeStyle = style;
    await save();
  }

  Future<void> saveDistoDevice(String name, String mac,
      {bool makeDefault = true}) async {
    if (mac.isEmpty) return;
    final cleanName = name.isEmpty ? 'Leica DISTO' : name;
    final updated = <SavedDistoDevice>[];
    bool found = false;
    for (final d in savedDevices) {
      if (d.mac.toUpperCase() == mac.toUpperCase()) {
        found = true;
        updated.add(d.copyWith(
          name: cleanName,
          isDefault: makeDefault ? true : d.isDefault,
        ));
      } else {
        updated.add(makeDefault ? d.copyWith(isDefault: false) : d);
      }
    }
    if (!found) {
      updated.add(SavedDistoDevice(
        name: cleanName,
        mac: mac,
        isDefault: makeDefault || updated.isEmpty,
      ));
    }
    savedDevices = updated;
    await save();
  }

  Future<void> setDefaultDevice(String mac) async {
    savedDevices = [
      for (final d in savedDevices)
        d.copyWith(isDefault: d.mac.toUpperCase() == mac.toUpperCase()),
    ];
    await save();
  }

  Future<void> removeDevice(String mac) async {
    savedDevices = savedDevices
        .where((d) => d.mac.toUpperCase() != mac.toUpperCase())
        .toList();
    if (savedDevices.isNotEmpty && !savedDevices.any((d) => d.isDefault)) {
      savedDevices[0] = savedDevices[0].copyWith(isDefault: true);
    }
    await save();
  }

  SavedDistoDevice? get defaultDevice {
    for (final d in savedDevices) {
      if (d.isDefault) return d;
    }
    return savedDevices.isNotEmpty ? savedDevices.first : null;
  }

  Future<void> applyWakelock() async {
    try {
      await _hardwareCmd.invokeMethod('setWakelock', {'enabled': keepScreenOn});
    } catch (_) {}
  }

  Future<void> playMeasurementFeedback() async {
    if (hapticFeedbackEnabled) {
      try {
        await HapticFeedback.mediumImpact();
      } catch (_) {}
    }
    if (soundFeedbackEnabled) {
      try {
        await SystemSound.play(SystemSoundType.click);
      } catch (_) {}
      try {
        await _hardwareCmd.invokeMethod('playBeep');
      } catch (_) {}
    }
  }

  // --- Formatting helpers ---
  String formatLength(double meters) {
    switch (lengthUnit) {
      case LengthUnit.m:
        return '${meters.toStringAsFixed(decimals)} m';
      case LengthUnit.cm:
        final cmDecimals = (decimals - 2).clamp(0, 2);
        return '${(meters * 100.0).toStringAsFixed(cmDecimals)} cm';
      case LengthUnit.mm:
        return '${(meters * 1000.0).toStringAsFixed(0)} mm';
      case LengthUnit.ftIn:
        final totalInches = meters / 0.0254;
        final feet = totalInches ~/ 12;
        final inches = totalInches - feet * 12;
        return "$feet' ${inches.toStringAsFixed(1)}\"";
    }
  }

  String formatArea(double areaM2) {
    switch (areaUnit) {
      case AreaUnit.m2:
        return '${areaM2.toStringAsFixed(2)} m²';
      case AreaUnit.sqFt:
        return '${(areaM2 * 10.7639104).toStringAsFixed(2)} sq ft';
    }
  }

  String formatAngle(double deg) {
    switch (angleUnit) {
      case AngleUnit.degrees:
        return '${deg.toStringAsFixed(decimals)}°';
      case AngleUnit.gon:
        return '${(deg * 10.0 / 9.0).toStringAsFixed(decimals)} gon';
    }
  }

  static AppThemeStyle _parseTheme(String? v) => switch (v) {
        'light' => AppThemeStyle.light,
        'sunlight' => AppThemeStyle.sunlight,
        _ => AppThemeStyle.dark,
      };

  static LengthUnit _parseLengthUnit(String? v) => switch (v) {
        'cm' => LengthUnit.cm,
        'mm' => LengthUnit.mm,
        'ftIn' => LengthUnit.ftIn,
        _ => LengthUnit.m,
      };

  static AreaUnit _parseAreaUnit(String? v) =>
      v == 'sqFt' ? AreaUnit.sqFt : AreaUnit.m2;

  static AngleUnit _parseAngleUnit(String? v) =>
      v == 'degrees' ? AngleUnit.degrees : AngleUnit.gon;
}
