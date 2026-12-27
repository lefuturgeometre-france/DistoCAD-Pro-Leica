import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class GpsAddressService {
  static const _channel = MethodChannel('distocad/hardware_cmd');

  /// Fetches the current GPS position and reverse-geocodes it into a postal
  /// address (or `Lat: ..., Lon: ...` if offline).
  static Future<String> detectCurrentAddress() async {
    if (Platform.isAndroid || Platform.isIOS) {
      final status = await Permission.locationWhenInUse.request();
      if (!status.isGranted) {
        throw StateError('Permission de localisation refusée.');
      }
      final res = await _channel.invokeMapMethod<String, dynamic>('getGpsAddress');
      if (res == null) {
        throw StateError('Position GPS indisponible.');
      }
      final addr = (res['address'] as String?)?.trim() ?? '';
      final lat = (res['lat'] as num?)?.toDouble();
      final lon = (res['lon'] as num?)?.toDouble();
      if (addr.isNotEmpty) return addr;
      if (lat != null && lon != null) {
        final remote = await _reverseGeocodeNominatim(lat, lon);
        if (remote != null && remote.isNotEmpty) return remote;
        return 'GPS: ${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
      }
      throw StateError('Position GPS indisponible (activez le GPS).');
    }

    if (Platform.isWindows) {
      final coords = await _getWindowsCoords();
      if (coords != null) {
        final remote = await _reverseGeocodeNominatim(coords.$1, coords.$2);
        if (remote != null && remote.isNotEmpty) return remote;
        return 'GPS: ${coords.$1.toStringAsFixed(5)}, ${coords.$2.toStringAsFixed(5)}';
      }
    }

    throw StateError('Localisation GPS indisponible sur cet appareil.');
  }

  static Future<(double, double)?> _getWindowsCoords() async {
    try {
      const psScript = r'''
Add-Type -AssemblyName System.Device
$w = New-Object System.Device.Location.GeoCoordinateWatcher
$w.TryStart($false, [TimeSpan]::FromMilliseconds(4000)) | Out-Null
$deadline = [DateTime]::UtcNow.AddSeconds(4)
while ($w.Position.Location.IsUnknown -and [DateTime]::UtcNow -lt $deadline) {
  Start-Sleep -Milliseconds 200
}
if (-not $w.Position.Location.IsUnknown) {
  Write-Output "$($w.Position.Location.Latitude)|$($w.Position.Location.Longitude)"
}
$w.Stop()
''';
      final result = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', psScript],
      ).timeout(const Duration(seconds: 7));
      final out = (result.stdout as String).trim();
      if (out.contains('|')) {
        final parts = out.split('|');
        final lat = double.tryParse(parts[0].replaceAll(',', '.'));
        final lon = double.tryParse(parts[1].replaceAll(',', '.'));
        if (lat != null && lon != null) return (lat, lon);
      }
    } catch (_) {}
    return null;
  }

  static Future<String?> _reverseGeocodeNominatim(
      double lat, double lon) async {
    try {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 5);
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$lat&lon=$lon&accept-language=fr',
      );
      final req = await client.getUrl(uri);
      req.headers.set('User-Agent', 'DistoCADPro/1.0');
      final resp = await req.close();
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final disp = (data['display_name'] as String?)?.trim();
        if (disp != null && disp.isNotEmpty) return disp;
      }
      client.close();
    } catch (_) {}
    return null;
  }
}
