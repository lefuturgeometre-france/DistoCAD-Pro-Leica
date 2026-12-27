import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import '../../src/rust/api/topo_api.dart' as rust_api;
import '../../src/rust/coding/parser.dart';
import '../../src/rust/db/models.dart';
import '../../src/rust/db/sqlite.dart';
import '../../src/rust/math/smart_room.dart';
import '../diagnostics/diagnostics_service.dart';
import '../diagnostics/field_logbook_service.dart';
import '../photo_measure/photo_measure_view.dart';
import '../projects/topo_project_controller.dart';
import '../smart_room/smart_room_models.dart';
import 'pdf_report_generator.dart';

class ProjectZipExporter {
  static String _safe(String s) =>
      s.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  /// Builds a complete ZIP archive containing the project `.distocad`, SQLite DB,
  /// all PDFs, DXF/DWG/CSV/LandXML for every survey, photos + annotations, and logs.
  static Future<Uint8List> buildFullProjectZipBytes({
    required TopoProjectController controller,
  }) async {
    final project = controller.activeProject;
    if (project == null) {
      throw StateError('Aucun projet actif.');
    }

    final tmpDir = await getTemporaryDirectory();
    final workDir = Directory(
      '${tmpDir.path}${Platform.pathSeparator}zip_${DateTime.now().millisecondsSinceEpoch}',
    );
    await workDir.create(recursive: true);

    final archive = Archive();
    void addBytes(String name, Uint8List data) {
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    Future<void> addFileIfExists(String archivePath, String filePath) async {
      final f = File(filePath);
      if (await f.exists()) {
        addBytes(archivePath, await f.readAsBytes());
      }
    }

    try {
      final projSafe = _safe(project.name);

      // 1. Portable .distocad archive
      final distocadPath =
          '${workDir.path}${Platform.pathSeparator}$projSafe.distocad';
      try {
        await controller.exportDistocadArchive(project, distocadPath);
        await addFileIfExists('projet/$projSafe.distocad', distocadPath);
      } catch (e) {
        addBytes('projet/erreur_distocad.txt',
            Uint8List.fromList(utf8.encode('$e')));
      }

      // 2. SQLite database copy
      try {
        final appDir = await getApplicationDocumentsDirectory();
        final dbCandidates = [
          '${appDir.path}${Platform.pathSeparator}distocad.sqlite',
          '${appDir.path}${Platform.pathSeparator}distocad_pro.db',
          '${appDir.path}${Platform.pathSeparator}distocad.db',
        ];
        for (final p in dbCandidates) {
          if (await File(p).exists()) {
            await addFileIfExists(
                'database/${p.split(Platform.pathSeparator).last}', p);
          }
        }
      } catch (_) {}

      // 3. Surveys data (PDFs + CAD exports)
      final surveysData = <({
        SurveyDto survey,
        List<MeasuredPointDto> points,
        CadSceneDto cadScene,
        List<SmartRoomModel> smartRooms,
        List<RoomMetricsDto> roomMetrics,
        StationDeviationReportDto stationReport,
      })>[];

      for (final s in controller.surveys) {
        final sSafe = _safe(s.name);
        final pts = await rust_api.listSurveyPoints(surveyId: s.id);
        final stations = await rust_api.listSurveyStations(surveyId: s.id);
        final scene = await rust_api.buildSurveyCadScene(surveyId: s.id);
        final rawRooms = await rust_api.listSmartRooms(surveyId: s.id);
        final rooms = rawRooms
            .map((r) =>
                SmartRoomModel.fromJson(jsonDecode(r) as Map<String, dynamic>))
            .toList();
        final metrics = <RoomMetricsDto>[];
        for (final r in rooms) {
          metrics.add(await rust_api.computeSmartRoomMetrics(
              roomJson: jsonEncode(r.toJson())));
        }
        final rep = await rust_api.getStationDeviationReport(
          surveyId: s.id,
          warnThresholdMm: 5.0,
          failThresholdMm: 10.0,
        );
        surveysData.add((
          survey: s,
          points: pts,
          cadScene: scene,
          smartRooms: rooms,
          roomMetrics: metrics,
          stationReport: rep,
        ));

        // Survey PDFs
        final p1 = '${workDir.path}${Platform.pathSeparator}${sSafe}_rapport.pdf';
        await PdfReportGenerator.generatePdf(
          project: project,
          survey: s,
          stations: stations,
          points: pts,
          cadScene: scene,
          photos: controller.photos,
          outputPath: p1,
          stationReport: rep,
          deviceChecks: controller.deviceCheckResults,
          instrumentInfo: controller.lastInstrumentInfo,
        );
        await addFileIfExists('pdfs/releves/${sSafe}_rapport.pdf', p1);

        final p2 = '${workDir.path}${Platform.pathSeparator}${sSafe}_plan.pdf';
        await PdfReportGenerator.generatePlanOnlyPdf(
          project: project,
          survey: s,
          points: pts,
          cadScene: scene,
          smartRooms: rooms,
          outputPath: p2,
        );
        await addFileIfExists('pdfs/releves/${sSafe}_plan.pdf', p2);

        final p3 =
            '${workDir.path}${Platform.pathSeparator}${sSafe}_technique.pdf';
        await PdfReportGenerator.generateTechnicalReportPdf(
          project: project,
          survey: s,
          stationReport: rep,
          roomsWithMetrics: List.generate(
              rooms.length, (i) => (rooms[i], metrics[i])),
          outputPath: p3,
          deviceChecks: controller.deviceCheckResults,
          instrumentInfo: controller.lastInstrumentInfo,
        );
        await addFileIfExists('pdfs/releves/${sSafe}_technique.pdf', p3);

        final p4 =
            '${workDir.path}${Platform.pathSeparator}${sSafe}_stations.pdf';
        await PdfReportGenerator.generateStationReportPdf(
          projectName: project.name,
          surveyName: s.name,
          report: rep,
          deviceChecks: controller.deviceCheckResults,
          instrumentInfo: controller.lastInstrumentInfo,
          outputPath: p4,
        );
        await addFileIfExists('pdfs/releves/${sSafe}_ecarts_stations.pdf', p4);

        // CAD exports (DXF, DWG, CSV, LandXML)
        final dxfPath = '${workDir.path}${Platform.pathSeparator}$sSafe.dxf';
        await rust_api.exportSurveyDxf(
          surveyId: s.id,
          outputPath: dxfPath,
          mode: 'PLAN',
          decimals: 3,
          facadePlane: null,
        );
        await addFileIfExists('cad/$sSafe.dxf', dxfPath);

        final dwgPath = '${workDir.path}${Platform.pathSeparator}$sSafe.dwg';
        try {
          await rust_api.exportSurveyDwg(
            surveyId: s.id,
            outputPath: dwgPath,
            mode: 'PLAN',
            decimals: 3,
            facadePlane: null,
            dwgVersion: 'ACAD2018',
            odaOverridePath: null,
          );
          await addFileIfExists('cad/$sSafe.dwg', dwgPath);
        } catch (_) {}

        final csvPath = '${workDir.path}${Platform.pathSeparator}$sSafe.csv';
        await rust_api.exportSurveyCsv(
          surveyId: s.id,
          outputPath: csvPath,
          separator: ';',
          columns: const [
            'Matricule',
            'X',
            'Y',
            'Z',
            'Code',
            'Libelle',
            'Station',
            'Hz',
            'V',
            'Di',
          ],
        );
        await addFileIfExists('cad/$sSafe.csv', csvPath);

        final xmlPath = '${workDir.path}${Platform.pathSeparator}$sSafe.xml';
        await rust_api.exportSurveyLandxml(
          surveyId: s.id,
          projectName: project.name,
          outputPath: xmlPath,
        );
        await addFileIfExists('cad/$sSafe.xml', xmlPath);
      }

      // 4. Photos + annotations + annotated photo PDFs
      final annotatedPhotos = <(ProjectPhotoDto, List<PhotoAnnotationItem>)>[];
      for (final ph in controller.photos) {
        final raw = await rust_api.loadPhotoAnnotations(photoId: ph.id);
        final anns = raw == null
            ? <PhotoAnnotationItem>[]
            : (jsonDecode(raw) as List<dynamic>)
                .whereType<Map<String, dynamic>>()
                .map(PhotoAnnotationItem.fromJson)
                .toList();
        annotatedPhotos.add((ph, anns));

        final photoName = _safe(ph.filePath.split(Platform.pathSeparator).last);
        await addFileIfExists('photos/${ph.id}_$photoName', ph.filePath);
        if (raw != null && raw.isNotEmpty) {
          addBytes(
            'photos/annotations/${ph.id}_annotations.json',
            Uint8List.fromList(utf8.encode(raw)),
          );
        }
        try {
          final phPdf =
              '${workDir.path}${Platform.pathSeparator}photo_${ph.id}.pdf';
          await PdfReportGenerator.generateAnnotatedPhotoPdf(
            project: project,
            photo: ph,
            annotations: anns,
            outputPath: phPdf,
          );
          await addFileIfExists('pdfs/photos/photo_${ph.id}_cotee.pdf', phPdf);
        } catch (_) {}
      }

      // 5. Full project dossier PDF
      final fullPdfPath =
          '${workDir.path}${Platform.pathSeparator}${projSafe}_dossier_complet.pdf';
      await PdfReportGenerator.generateFullProjectPdf(
        project: project,
        notes: controller.notes,
        surveysData: surveysData,
        annotatedPhotos: annotatedPhotos,
        outputPath: fullPdfPath,
        deviceChecks: controller.deviceCheckResults,
        logbookEntries: FieldLogbookService.instance.entries,
        instrumentInfo: controller.lastInstrumentInfo,
      );
      await addFileIfExists(
          'pdfs/${projSafe}_dossier_complet.pdf', fullPdfPath);

      // 6. Diagnostics / BLE logs & Carnet de Terrain
      final logsText = DiagnosticsService.instance.entries
          .map((e) => e.formatLine())
          .join('\n');
      addBytes('logs/diagnostics.txt', Uint8List.fromList(utf8.encode(logsText)));
      final carnetText = FieldLogbookService.instance.exportText();
      addBytes('carnet/carnet_de_terrain.txt',
          Uint8List.fromList(utf8.encode(carnetText)));

      final encoded = ZipEncoder().encode(archive);
      return Uint8List.fromList(encoded);
    } finally {
      try {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }
}
