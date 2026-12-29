import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Garmin's "original" download endpoint returns a ZIP containing one FIT file.
/// Some endpoints return a raw file instead, so accept both.
class ZipFileHelper {
  static Uint8List extractFit(Uint8List downloaded) {
    if (downloaded.length < 4) return downloaded;
    // ZIP local file header signature: PK\x03\x04
    if (downloaded[0] == 0x50 &&
        downloaded[1] == 0x4B &&
        downloaded[2] == 0x03 &&
        downloaded[3] == 0x04) {
      final zip = ZipDecoder().decodeBytes(downloaded);
      ArchiveFile? entry;
      for (final f in zip.files) {
        if (f.name.toLowerCase().endsWith('.fit')) {
          entry = f;
          break;
        }
      }
      entry ??= zip.files.where((f) => !f.name.endsWith('/')).firstOrNull;
      if (entry == null)
        throw const FormatException(
          'The downloaded ZIP contains no activity file.',
        );
      return Uint8List.fromList(entry.readBytes() ?? []);
    }
    return downloaded;
  }

  static bool isZip(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04;
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
