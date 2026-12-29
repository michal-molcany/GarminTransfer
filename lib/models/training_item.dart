import 'dart:typed_data';

enum TrainingKind { activity, workout }

/// Where an item comes from: a Garmin account or a file on disk.
enum ItemSource { garmin, disk }

class TrainingItem {
  TrainingItem({
    required this.id,
    required this.kind,
    required this.name,
    this.type = '',
    this.startTime,
    this.durationSeconds,
    this.distanceMeters,
    this.source = ItemSource.garmin,
    this.localPath,
    this.hasHr,
  });

  /// Garmin activity/workout id, or a unique local id for disk files.
  final String id;
  final TrainingKind kind;
  final String name;
  final String type;
  final DateTime? startTime;
  final double? durationSeconds;
  final double? distanceMeters;
  final ItemSource source;

  /// Absolute path for disk items.
  final String? localPath;

  /// For disk FIT files: whether the recording already contains heart rate.
  final bool? hasHr;

  bool isSelected = false;
  String status = 'Ready'; // Ready, Downloading, Uploading, Done, Failed

  String get dateLabel => startTime == null
      ? '-'
      : '${startTime!.year.toString().padLeft(4, '0')}-${startTime!.month.toString().padLeft(2, '0')}-${startTime!.day.toString().padLeft(2, '0')} '
            '${startTime!.hour.toString().padLeft(2, '0')}:${startTime!.minute.toString().padLeft(2, '0')}';

  String get durationLabel {
    if (durationSeconds == null) return '-';
    final s = durationSeconds!.round();
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(h)}:${two(m)}:${two(sec)}';
  }

  String get distanceLabel => distanceMeters == null
      ? '-'
      : '${(distanceMeters! / 1000).toStringAsFixed(2)} km';

  bool get isDisk => source == ItemSource.disk;

  /// FIT bytes for a disk item (read lazily by the transfer/merge code).
  Uint8List? diskBytes;
}
