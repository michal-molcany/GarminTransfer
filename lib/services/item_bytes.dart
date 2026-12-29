import 'dart:io';
import 'dart:typed_data';

import '../models/training_item.dart';
import 'fit_donor_cache.dart';
import 'garmin_connect_client.dart';
import 'training_source.dart';
import 'zip_file_helper.dart';

/// Resolves FIT bytes for a [TrainingItem] from Garmin or from disk,
/// with donor caching for heart-rate donor files.
class ItemBytes {
  ItemBytes({this.donorCache});

  final FitDonorCache? donorCache;

  /// Downloads (Garmin) or reads (disk) the FIT bytes of [item].
  Future<Uint8List> load(
    ITrainingSource? garminSource,
    TrainingItem item, {
    bool useCache = false,
  }) async {
    if (item.isDisk) {
      final cached = item.diskBytes;
      if (cached != null) return cached;
      final path = item.localPath;
      if (path == null)
        throw GarminException('Local file has no path: ${item.name}');
      final raw = await File(path).readAsBytes();
      final bytes = ZipFileHelper.isZip(raw)
          ? ZipFileHelper.extractFit(raw)
          : raw;
      item.diskBytes = bytes;
      return bytes;
    }
    if (garminSource == null)
      throw GarminException('Connect the donor account first.');
    if (useCache && donorCache != null && item.kind == TrainingKind.activity) {
      final accountKey = garminSource.userName ?? garminSource.displayName;
      final cached = donorCache!.tryGet(accountKey, item.id);
      if (cached != null) return cached;
      final fresh = await garminSource.downloadActivity(item.id);
      donorCache!.store(accountKey, item.id, fresh);
      return fresh;
    }
    return garminSource.downloadActivity(item.id);
  }
}
