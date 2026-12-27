import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

/// Saves [bytes] via [FilePicker.saveFile] safely on both Desktop (`file://`)
/// and Android (`content://`) without ever writing 0-byte files.
Future<String?> saveExportBytes({
  required String dialogTitle,
  required String fileName,
  required Uint8List bytes,
}) async {
  final uri = await FilePicker.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    bytes: bytes,
  );
  if (uri == null) return null;
  if (uri.scheme == 'file') {
    final path = uri.toFilePath();
    if (path.isNotEmpty) {
      await File(path).writeAsBytes(bytes, flush: true);
      return path;
    }
  }
  return fileName;
}

/// Generates a file into a temporary path, reads its bytes, and saves it
/// through [saveExportBytes] so Android SAF (`content://`) receives full bytes.
Future<String?> exportViaTempFile({
  required String dialogTitle,
  required String fileName,
  required Future<void> Function(String tmpPath) generator,
}) async {
  final tmpDir = await getTemporaryDirectory();
  final safeName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  final tmpPath =
      '${tmpDir.path}${Platform.pathSeparator}exp_${DateTime.now().millisecondsSinceEpoch}_$safeName';
  try {
    await generator(tmpPath);
    final f = File(tmpPath);
    if (!await f.exists()) {
      throw StateError('Le fichier généré est introuvable : $tmpPath');
    }
    final bytes = await f.readAsBytes();
    if (bytes.isEmpty) {
      throw StateError('Le fichier généré est vide ($fileName).');
    }
    return await saveExportBytes(
      dialogTitle: dialogTitle,
      fileName: fileName,
      bytes: bytes,
    );
  } finally {
    try {
      final f = File(tmpPath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
