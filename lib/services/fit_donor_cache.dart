import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// On-disk cache for heart-rate donor FIT files downloaded from the sender.
/// Files live in the app-support hr-cache directory, keyed by a hash of
/// (sender account, activity id).
class FitDonorCache {
  FitDonorCache(this._directory);
  final Directory _directory;

  static Future<FitDonorCache> create() async {
    final base = await getApplicationSupportDirectory();
    return FitDonorCache(
      Directory(p.join(base.path, 'GarminTransfer', 'hr-cache')),
    );
  }

  Uint8List? tryGet(String accountKey, String activityId) {
    try {
      final file = File(_pathFor(accountKey, activityId));
      if (!file.existsSync()) return null;
      final bytes = file.readAsBytesSync();
      if (!_looksLikeFit(bytes)) {
        delete(accountKey, activityId);
        return null;
      }
      return bytes;
    } on IOException {
      return null;
    }
  }

  void store(String accountKey, String activityId, Uint8List fitBytes) {
    try {
      _directory.createSync(recursive: true);
      final path = _pathFor(accountKey, activityId);
      final tmp = File('$path.tmp');
      tmp.writeAsBytesSync(fitBytes, flush: true);
      tmp.renameSync(path);
    } on IOException {
      // Caching is best-effort; a failed write must not fail the transfer.
    }
  }

  void delete(String accountKey, String activityId) {
    try {
      final file = File(_pathFor(accountKey, activityId));
      if (file.existsSync()) file.deleteSync();
    } on IOException {
      // ignore
    }
  }

  String _pathFor(String accountKey, String activityId) {
    final hash = sha256.convert('$accountKey|$activityId'.codeUnits).toString();
    return p.join(_directory.path, '$hash.fit');
  }

  static bool _looksLikeFit(List<int> bytes) =>
      bytes.length >= 12 &&
      bytes[8] == 0x2E &&
      bytes[9] == 0x46 &&
      bytes[10] == 0x49 &&
      bytes[11] == 0x54;
}
