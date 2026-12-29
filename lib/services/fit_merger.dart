import 'dart:typed_data';

/// Outcome of merging a heart-rate donor FIT file into a primary FIT file.
class FitMergeResult {
  FitMergeResult({
    required this.bytes,
    required this.recordsTotal,
    required this.recordsWithHr,
    required this.donorSamples,
    required this.primaryStart,
    required this.primaryEnd,
    required this.donorStartAdjusted,
    required this.donorEndAdjusted,
    required this.suggestedOffsetSeconds,
  });

  final Uint8List bytes;
  final int recordsTotal;
  final int recordsWithHr;
  final int donorSamples;
  final int? primaryStart;
  final int? primaryEnd;
  final int? donorStartAdjusted;
  final int? donorEndAdjusted;
  final int suggestedOffsetSeconds;

  double get coveragePercent =>
      recordsTotal == 0 ? 0 : 100.0 * recordsWithHr / recordsTotal;
}

/// Lightweight summary of a FIT file, used for files loaded from disk.
class FitSummary {
  FitSummary({
    this.startTime,
    this.durationSeconds,
    this.distanceMeters,
    this.sport,
    this.hasHr = false,
    this.recordCount = 0,
  });
  DateTime? startTime;
  double? durationSeconds;
  double? distanceMeters;
  String? sport;
  bool hasHr;
  int recordCount;
}

class FitFormatException implements Exception {
  FitFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// FIT epoch 1989-12-31 UTC; FIT timestamps are seconds since this epoch.
final DateTime kFitEpoch = DateTime.utc(1989, 12, 31);

/// Summarizes a FIT file from its session/record messages. Throws [FitFormatException]
/// for files that are not valid FIT.
FitSummary summarizeFit(Uint8List bytes) {
  final segments = FitMerger.parseFitFile(bytes);
  final summary = FitSummary();
  int? firstRecord;
  int? lastRecord;
  for (final seg in segments) {
    for (final msg in seg.messages) {
      if (msg.isDefinition) continue;
      final def = msg.snapshot!;
      if (def.global == 20) {
        summary.recordCount++;
        final ts = msg.resolvedTimestamp;
        if (ts != null) {
          firstRecord ??= ts;
          lastRecord = ts;
        }
        final hr = FitMerger.getFieldByte(msg, 3);
        if (hr != null && hr != 0xFF && hr != 0) summary.hasHr = true;
      } else if (def.global == 18) {
        final start = FitMerger.getFieldUInt32(msg, 2);
        if (start != null && start != 0 && start != 0xFFFFFFFF) {
          summary.startTime = kFitEpoch.add(Duration(seconds: start)).toLocal();
        }
        final elapsed = FitMerger.getFieldUInt32(msg, 7);
        if (elapsed != null && elapsed != 0xFFFFFFFF)
          summary.durationSeconds = elapsed.toDouble();
        final dist = FitMerger.getFieldUInt32(msg, 5);
        if (dist != null && dist != 0xFFFFFFFF)
          summary.distanceMeters = dist / 100.0;
        final sport = FitMerger.getFieldByte(msg, 5);
        if (sport != null) summary.sport = sport.toString();
      } else if (def.global == 132) {
        final bpms = FitMerger.getFieldBytes(msg, 6);
        if (bpms.any((b) => b != 0xFF && b != 0)) summary.hasHr = true;
      }
    }
  }
  summary.startTime ??= firstRecord != null
      ? kFitEpoch.add(Duration(seconds: firstRecord)).toLocal()
      : null;
  if (summary.durationSeconds == null &&
      firstRecord != null &&
      lastRecord != null &&
      lastRecord > firstRecord) {
    summary.durationSeconds = (lastRecord - firstRecord).toDouble();
  }
  return summary;
}

/// Merges the heart-rate series of a donor FIT file (e.g. a watch) into a primary
/// FIT file (e.g. a trainer app) that has no HR of its own.
///
/// Preservation-first port of the original C# FitMerger: every primary
/// message/field is copied through unchanged (including developer fields); the
/// only edits are adding/setting `heart_rate` on record messages, expanding
/// compressed-timestamp records when needed, patching avg/max HR in
/// session/lap summaries, and recomputing the FIT header size and CRCs.
/// Donor alignment is by absolute FIT timestamp plus an offset in seconds:
/// donorTime + offset = primaryTime.
class FitMerger {
  static const int _msgRecord = 20;
  static const int _msgSession = 18;
  static const int _msgLap = 19;
  static const int _msgHr = 132;

  static const int _fieldHeartRate = 3;
  static const int _fieldTimestamp = 253;
  static const int _fieldSessionAvgHr = 16;
  static const int _fieldSessionMaxHr = 17;
  static const int _fieldLapAvgHr = 15;
  static const int _fieldLapMaxHr = 16;
  static const int _fieldStartTime = 2;

  static const int _baseUint8 = 0x02;
  static const int _baseUint32 = 0x06;

  static const int _maxInterpolationGapSeconds = 10;

  static const List<int> _crcTable = [
    0x0000,
    0xCC01,
    0xD801,
    0x1400,
    0xF001,
    0x3C00,
    0x2800,
    0xE401,
    0xA001,
    0x6C00,
    0x7800,
    0xB401,
    0x5000,
    0x9C01,
    0x8801,
    0x4400,
  ];

  static FitMergeResult merge(
    Uint8List primaryBytes,
    Uint8List donorBytes,
    int offsetSeconds,
  ) {
    final primarySegments = parseFitFile(primaryBytes);
    final donorSegments = parseFitFile(donorBytes);

    final donorSeries = _extractHeartRateSeries(donorSegments, offsetSeconds);
    if (donorSeries.isEmpty) {
      throw FitFormatException(
        'The heart-rate file contains no HR samples (no record.heart_rate or hr messages with values).',
      );
    }

    final donorTimes = donorSeries.map((s) => s.$1).toList();
    final donorValues = donorSeries.map((s) => s.$2).toList();

    final primaryRecords = <({ParsedMessage msg, int? timestamp, int? hr})>[];
    for (final segment in primarySegments) {
      for (final msg in segment.messages) {
        if (msg.isDefinition || msg.snapshot!.global != _msgRecord) continue;
        final timestamp = msg.resolvedTimestamp;
        int? hr = timestamp != null
            ? _lookupHr(donorTimes, donorValues, timestamp)
            : null;
        if (hr == null) {
          final existing = getFieldByte(msg, _fieldHeartRate);
          if (existing != null && existing != 0xFF) hr = existing;
        }
        msg.mergedHeartRate = hr;
        primaryRecords.add((msg: msg, timestamp: timestamp, hr: hr));
      }
    }

    if (primaryRecords.isEmpty) {
      throw FitFormatException(
        'The primary FIT file contains no record messages to merge heart rate into.',
      );
    }

    final validPrimaryTimes = [
      for (final r in primaryRecords)
        if (r.timestamp != null) r.timestamp!,
    ];
    final validHrValues = [
      for (final r in primaryRecords)
        if (r.hr != null) r.hr!,
    ];

    final lapStats = <ParsedMessage, (int, int)?>{};
    for (final segment in primarySegments) {
      for (final msg in segment.messages) {
        if (msg.isDefinition || msg.snapshot!.global != _msgLap) continue;
        final start = getFieldUInt32(msg, _fieldStartTime) ?? 0;
        final end = msg.resolvedTimestamp ?? 0x7FFFFFFFFFFFFFFF;
        final values = [
          for (final r in primaryRecords)
            if (r.timestamp != null &&
                r.timestamp! >= (start == 0 ? -0x7FFFFFFFFFFFFFFF : start) &&
                r.timestamp! <= end &&
                r.hr != null)
              r.hr!,
        ];
        lapStats[msg] = values.isEmpty
            ? null
            : (
                values.reduce((a, b) => a + b) ~/ values.length,
                values.reduce((a, b) => a > b ? a : b),
              );
      }
    }

    (int, int)? sessionStats = validHrValues.isEmpty
        ? null
        : (
            validHrValues.reduce((a, b) => a + b) ~/ validHrValues.length,
            validHrValues.reduce((a, b) => a > b ? a : b),
          );

    final outBytes = BytesBuilder(copy: false);
    for (final segment in primarySegments) {
      final data = _writeSegment(segment, sessionStats, lapStats);
      _writeSegmentHeader(outBytes, segment, data.length);
      outBytes.add(data);
      final crc = _crc16(data);
      outBytes.addByte(crc & 0xFF);
      outBytes.addByte((crc >> 8) & 0xFF);
    }

    final suggested = _suggestOffset(primarySegments, donorSegments);
    return FitMergeResult(
      bytes: outBytes.toBytes(),
      recordsTotal: primaryRecords.length,
      recordsWithHr: primaryRecords.where((r) => r.hr != null).length,
      donorSamples: donorSeries.length,
      primaryStart: validPrimaryTimes.isEmpty
          ? null
          : validPrimaryTimes.reduce((a, b) => a < b ? a : b),
      primaryEnd: validPrimaryTimes.isEmpty
          ? null
          : validPrimaryTimes.reduce((a, b) => a > b ? a : b),
      donorStartAdjusted: donorSeries.isEmpty ? null : donorSeries.first.$1,
      donorEndAdjusted: donorSeries.isEmpty ? null : donorSeries.last.$1,
      suggestedOffsetSeconds: suggested,
    );
  }

  /// Offset (seconds to add to donor timestamps) aligning donor's first record
  /// with the primary's first record. Only a starting guess.
  static int suggestOffsetSeconds(
    Uint8List primaryBytes,
    Uint8List donorBytes,
  ) => _suggestOffset(parseFitFile(primaryBytes), parseFitFile(donorBytes));

  static int _suggestOffset(
    List<FitSegment> primarySegments,
    List<FitSegment> donorSegments,
  ) {
    final primary = _firstActivityTime(primarySegments);
    final donor = _firstActivityTime(donorSegments);
    if (primary == null || donor == null) return 0;
    final delta = primary - donor;
    return delta.clamp(-86400, 86400);
  }

  static int? _firstActivityTime(List<FitSegment> segments) {
    for (final segment in segments) {
      for (final msg in segment.messages) {
        if (msg.isDefinition) continue;
        if (msg.snapshot!.global == _msgRecord && msg.resolvedTimestamp != null)
          return msg.resolvedTimestamp;
      }
    }
    for (final segment in segments) {
      for (final msg in segment.messages) {
        if (msg.isDefinition) continue;
        final start = getFieldUInt32(msg, _fieldStartTime);
        if (msg.snapshot!.global == _msgSession && start != null && start != 0)
          return start;
      }
    }
    return null;
  }

  // ---------- donor HR extraction ----------

  static List<(int, int)> _extractHeartRateSeries(
    List<FitSegment> segments,
    int offsetSeconds,
  ) {
    final samples = <(int, int)>[]; // (time, hr)
    for (final segment in segments) {
      for (final msg in segment.messages) {
        if (msg.isDefinition) continue;
        if (msg.snapshot!.global == _msgRecord) {
          final t = msg.resolvedTimestamp;
          if (t == null) continue;
          final hr = getFieldByte(msg, _fieldHeartRate);
          if (hr != null && hr != 0xFF && hr != 0)
            samples.add((t + offsetSeconds, hr));
        } else if (msg.snapshot!.global == _msgHr) {
          final anchor = msg.resolvedTimestamp;
          if (anchor == null) continue;
          final bpms = getFieldBytes(msg, 6);
          final events = getFieldUInt32Array(msg, 9);
          final count = bpms.length < events.length
              ? bpms.length
              : events.length;
          if (count == 0) continue;
          final first = events[0] / 1024.0;
          for (var i = 0; i < count; i++) {
            final bpm = bpms[i];
            if (bpm == 0xFF || bpm == 0) continue;
            final t = anchor + (events[i] / 1024.0 - first).round();
            samples.add((t + offsetSeconds, bpm));
          }
        }
      }
    }
    // Stable sort by time (insertion order tie-break, records were added first).
    final indexed = [for (var i = 0; i < samples.length; i++) (i, samples[i])];
    indexed.sort((a, b) {
      final c = a.$2.$1.compareTo(b.$2.$1);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    final result = <(int, int)>[];
    for (final e in indexed) {
      if (result.isNotEmpty && result.last.$1 == e.$2.$1) continue;
      result.add(e.$2);
    }
    return result;
  }

  static int? _lookupHr(List<int> times, List<int> values, int t) {
    if (times.isEmpty || t < times.first || t > times.last) return null;
    var lo = 0, hi = times.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (times[mid] == t) return values[mid];
      if (times[mid] < t) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    final upper = lo;
    if (upper <= 0 || upper >= times.length) return null;
    final lower = upper - 1;
    final gap = times[upper] - times[lower];
    if (gap <= 0 || gap > _maxInterpolationGapSeconds) return null;
    final fraction = (t - times[lower]) / gap;
    return (values[lower] + fraction * (values[upper] - values[lower])).round();
  }

  // ---------- serialization ----------

  static Uint8List _writeSegment(
    FitSegment segment,
    (int, int)? sessionStats,
    Map<ParsedMessage, (int, int)?> lapStats,
  ) {
    final output = BytesBuilder(copy: false);
    final emitted = <int, String>{};
    for (final msg in segment.messages) {
      if (msg.isDefinition) continue;
      final snapshot = msg.snapshot!;
      final desired = _buildDesiredDefinition(
        snapshot,
        msg.compressed,
        sessionStats,
        lapStats,
        msg,
      );
      final signature = _signature(desired);
      if (emitted[desired.local] != signature) {
        _writeDefinition(output, desired);
        emitted[desired.local] = signature;
      }
      final data = _buildDataBytes(
        snapshot,
        desired,
        msg,
        sessionStats,
        lapStats,
      );
      output.addByte(desired.local);
      output.add(data);
    }
    return output.toBytes();
  }

  static FitDefinition _buildDesiredDefinition(
    FitDefinition snapshot,
    bool compressed,
    (int, int)? sessionStats,
    Map<ParsedMessage, (int, int)?> lapStats,
    ParsedMessage msg,
  ) {
    final fields = [...snapshot.fields];
    void ensure(int num, int size, int baseType) {
      if (fields.every((f) => f.num != num))
        fields.add(FieldDef(num, size, baseType));
    }

    if (snapshot.global == _msgRecord) {
      ensure(_fieldHeartRate, 1, _baseUint8);
      if (compressed) ensure(_fieldTimestamp, 4, _baseUint32);
    } else if (snapshot.global == _msgSession && sessionStats != null) {
      ensure(_fieldSessionAvgHr, 1, _baseUint8);
      ensure(_fieldSessionMaxHr, 1, _baseUint8);
    } else if (snapshot.global == _msgLap && lapStats[msg] != null) {
      ensure(_fieldLapAvgHr, 1, _baseUint8);
      ensure(_fieldLapMaxHr, 1, _baseUint8);
    }
    return FitDefinition(
      snapshot.local,
      snapshot.global,
      snapshot.bigEndian,
      fields,
      snapshot.devFields,
    );
  }

  static Uint8List _buildDataBytes(
    FitDefinition snapshot,
    FitDefinition desired,
    ParsedMessage msg,
    (int, int)? sessionStats,
    Map<ParsedMessage, (int, int)?> lapStats,
  ) {
    final result = Uint8List(desired.dataSize);
    result.fillRange(0, result.length, 0xFF);
    final snapshotOffsets = _fieldOffsets(snapshot);
    final desiredOffsets = _fieldOffsets(desired);
    for (final field in snapshot.fields) {
      final desiredOffset = desiredOffsets[field.num];
      if (desiredOffset == null) continue;
      final sourceOffset = snapshotOffsets[field.num]!;
      final desiredField = desired.fields.firstWhere((f) => f.num == field.num);
      final n = field.size < desiredField.size ? field.size : desiredField.size;
      result.setRange(desiredOffset, desiredOffset + n, msg.data, sourceOffset);
    }
    final devLength = _min(
      snapshot.devFields.fold<int>(0, (a, f) => a + f.size),
      desired.devFields.fold<int>(0, (a, f) => a + f.size),
    );
    if (devLength > 0) {
      result.setRange(
        _regularSize(desired),
        _regularSize(desired) + devLength,
        msg.data,
        _regularSize(snapshot),
      );
    }

    void setByte(int num, int value) {
      final offset = desiredOffsets[num];
      if (offset != null &&
          desired.fields.firstWhere((f) => f.num == num).size >= 1)
        result[offset] = value & 0xFF;
    }

    void setUInt32(int num, int value) {
      final offset = desiredOffsets[num];
      if (offset == null) return;
      if (desired.bigEndian) {
        result[offset] = (value >> 24) & 0xFF;
        result[offset + 1] = (value >> 16) & 0xFF;
        result[offset + 2] = (value >> 8) & 0xFF;
        result[offset + 3] = value & 0xFF;
      } else {
        result[offset] = value & 0xFF;
        result[offset + 1] = (value >> 8) & 0xFF;
        result[offset + 2] = (value >> 16) & 0xFF;
        result[offset + 3] = (value >> 24) & 0xFF;
      }
    }

    if (msg.compressed && msg.resolvedTimestamp != null)
      setUInt32(_fieldTimestamp, msg.resolvedTimestamp!);
    if (snapshot.global == _msgRecord) {
      setByte(_fieldHeartRate, msg.mergedHeartRate ?? 0xFF);
    } else if (snapshot.global == _msgSession && sessionStats != null) {
      setByte(_fieldSessionAvgHr, sessionStats.$1);
      setByte(_fieldSessionMaxHr, sessionStats.$2);
    } else if (snapshot.global == _msgLap && lapStats[msg] != null) {
      final lap = lapStats[msg]!;
      setByte(_fieldLapAvgHr, lap.$1);
      setByte(_fieldLapMaxHr, lap.$2);
    }
    return result;
  }

  static int _min(int a, int b) => a < b ? a : b;

  static Map<int, int> _fieldOffsets(FitDefinition def) {
    final offsets = <int, int>{};
    var offset = 0;
    for (final field in def.fields) {
      offsets.putIfAbsent(field.num, () => offset);
      offset += field.size;
    }
    return offsets;
  }

  static int _regularSize(FitDefinition def) =>
      def.fields.fold<int>(0, (a, f) => a + f.size);

  static String _signature(FitDefinition def) =>
      '${def.global}|${def.bigEndian ? 1 : 0}|'
      '${def.fields.map((f) => '${f.num}:${f.size}:${f.baseType}').join(',')}|'
      '${def.devFields.map((f) => '${f.num}:${f.size}:${f.index}').join(',')}';

  static void _writeDefinition(BytesBuilder output, FitDefinition def) {
    output.addByte(0x40 | def.local | (def.devFields.isNotEmpty ? 0x20 : 0));
    output.addByte(0);
    output.addByte(def.bigEndian ? 1 : 0);
    _writeUInt16(output, def.global, def.bigEndian);
    output.addByte(def.fields.length);
    for (final field in def.fields) {
      output.addByte(field.num);
      output.addByte(field.size);
      output.addByte(field.baseType);
    }
    if (def.devFields.isNotEmpty) {
      output.addByte(def.devFields.length);
      for (final field in def.devFields) {
        output.addByte(field.num);
        output.addByte(field.size);
        output.addByte(field.index);
      }
    }
  }

  static void _writeSegmentHeader(
    BytesBuilder output,
    FitSegment segment,
    int dataLength,
  ) {
    final header = Uint8List(12);
    header[0] = segment.headerSize;
    header[1] = segment.protocolVersion;
    header[2] = segment.profileVersion & 0xFF;
    header[3] = (segment.profileVersion >> 8) & 0xFF;
    header[4] = dataLength & 0xFF;
    header[5] = (dataLength >> 8) & 0xFF;
    header[6] = (dataLength >> 16) & 0xFF;
    header[7] = (dataLength >> 24) & 0xFF;
    header[8] = 0x2E; // '.'
    header[9] = 0x46; // 'F'
    header[10] = 0x49; // 'I'
    header[11] = 0x54; // 'T'
    output.add(header);
    if (segment.headerSize == 14) {
      final crc = _crc16(header);
      output.addByte(crc & 0xFF);
      output.addByte((crc >> 8) & 0xFF);
    }
  }

  // ---------- parsing ----------

  static List<FitSegment> parseFitFile(Uint8List bytes) {
    if (bytes.length < 14)
      throw FitFormatException('The file is too small to be a FIT file.');
    final segments = <FitSegment>[];
    var pos = 0;
    while (pos < bytes.length) {
      if (bytes.length - pos < 12) break;
      final headerSize = bytes[pos];
      if (headerSize != 12 && headerSize != 14) {
        throw FitFormatException(
          'Invalid FIT header size $headerSize at offset $pos.',
        );
      }
      if (pos + 12 > bytes.length ||
          bytes[pos + 8] != 0x2E ||
          bytes[pos + 9] != 0x46 ||
          bytes[pos + 10] != 0x49 ||
          bytes[pos + 11] != 0x54) {
        throw FitFormatException(
          'The file does not have a valid FIT header (.FIT signature missing).',
        );
      }
      final protocol = bytes[pos + 1];
      final profile = bytes[pos + 2] | (bytes[pos + 3] << 8);
      final dataSize =
          bytes[pos + 4] |
          (bytes[pos + 5] << 8) |
          (bytes[pos + 6] << 16) |
          (bytes[pos + 7] << 24);
      final dataStart = pos + headerSize;
      final dataEnd = dataStart + dataSize;
      if (dataEnd > bytes.length) {
        throw FitFormatException(
          'The FIT file is truncated (declared data size exceeds file length).',
        );
      }

      final messages = <ParsedMessage>[];
      final definitions = <int, FitDefinition>{};
      int? lastTimestamp;
      var p = dataStart;
      while (p < dataEnd) {
        final header = bytes[p++];
        final isCompressedHeader = (header & 0x80) != 0;
        if (!isCompressedHeader && (header & 0x40) != 0) {
          final local = header & 0x0F;
          final hasDev = (header & 0x20) != 0;
          p++; // reserved
          final bigEndian = bytes[p++] == 1;
          final global = _readUInt16(bytes, p, bigEndian);
          p += 2;
          final fieldCount = bytes[p++];
          final fields = <FieldDef>[];
          for (var i = 0; i < fieldCount; i++) {
            fields.add(FieldDef(bytes[p++], bytes[p++], bytes[p++]));
          }
          final devFields = <DevFieldDef>[];
          if (hasDev) {
            final devCount = bytes[p++];
            for (var i = 0; i < devCount; i++) {
              devFields.add(DevFieldDef(bytes[p++], bytes[p++], bytes[p++]));
            }
          }
          final def = FitDefinition(
            local,
            global,
            bigEndian,
            fields,
            devFields,
          );
          definitions[local] = def;
          messages.add(ParsedMessage(isDefinition: true, snapshot: def));
        } else {
          final compressed = isCompressedHeader;
          final local = compressed ? ((header >> 5) & 0x03) : (header & 0x0F);
          final def = definitions[local];
          if (def == null)
            throw FitFormatException(
              'FIT data message references undefined local message $local.',
            );
          final size = def.dataSize;
          if (p + size > dataEnd)
            throw FitFormatException(
              'The FIT file is truncated (message extends past the data block).',
            );
          final data = Uint8List.fromList(bytes.sublist(p, p + size));
          p += size;

          int? timestamp;
          final explicitTs = _getUInt32FromData(def, data, _fieldTimestamp);
          if (explicitTs != null && explicitTs != 0xFFFFFFFF) {
            timestamp = explicitTs;
            lastTimestamp = explicitTs;
          } else if (compressed && lastTimestamp != null) {
            final offsetBits = header & 0x1F;
            final delta = (offsetBits - (lastTimestamp & 0x1F) + 32) % 32;
            timestamp = lastTimestamp + delta;
            lastTimestamp = timestamp;
          }
          messages.add(
            ParsedMessage(
              snapshot: def,
              data: data,
              compressed: compressed,
              resolvedTimestamp: timestamp,
            ),
          );
        }
      }

      segments.add(FitSegment(headerSize, protocol, profile, messages));
      pos = dataEnd;
      final remaining = bytes.length - pos;
      if (remaining == 0) break;
      final nextIsHeader =
          remaining >= 12 &&
          bytes[pos + 8] == 0x2E &&
          bytes[pos + 9] == 0x46 &&
          bytes[pos + 10] == 0x49 &&
          bytes[pos + 11] == 0x54;
      if (!nextIsHeader && remaining >= 2) pos += 2;
      if (pos >= bytes.length) break;
      if (!nextIsHeader && remaining < 12) break;
    }
    if (segments.isEmpty)
      throw FitFormatException('No FIT data was found in the file.');
    return segments;
  }

  // ---------- field access helpers ----------

  static ({int offset, FieldDef field})? _findField(
    ParsedMessage msg,
    int num,
  ) {
    final def = msg.snapshot!;
    var offset = 0;
    for (final field in def.fields) {
      if (field.num == num) return (offset: offset, field: field);
      offset += field.size;
    }
    return null;
  }

  static int? getFieldByte(ParsedMessage msg, int num) {
    final found = _findField(msg, num);
    if (found == null || found.field.size < 1) return null;
    return msg.data[found.offset];
  }

  static List<int> getFieldBytes(ParsedMessage msg, int num) {
    final result = <int>[];
    final found = _findField(msg, num);
    if (found == null) return result;
    for (
      var i = 0;
      i < found.field.size && found.offset + i < msg.data.length;
      i++
    ) {
      result.add(msg.data[found.offset + i]);
    }
    return result;
  }

  static int? getFieldUInt32(ParsedMessage msg, int num) {
    final found = _findField(msg, num);
    if (found == null || found.field.size < 4) return null;
    return _readUInt32(msg.data, found.offset, msg.snapshot!.bigEndian);
  }

  static List<int> getFieldUInt32Array(ParsedMessage msg, int num) {
    final result = <int>[];
    final found = _findField(msg, num);
    if (found == null) return result;
    for (var i = 0; i + 4 <= found.field.size; i += 4) {
      result.add(
        _readUInt32(msg.data, found.offset + i, msg.snapshot!.bigEndian),
      );
    }
    return result;
  }

  static int? _getUInt32FromData(FitDefinition def, Uint8List data, int num) {
    var offset = 0;
    for (final field in def.fields) {
      if (field.num == num && field.size >= 4)
        return _readUInt32(data, offset, def.bigEndian);
      offset += field.size;
    }
    return null;
  }

  static int _readUInt16(Uint8List bytes, int offset, bool bigEndian) =>
      bigEndian
      ? ((bytes[offset] << 8) | bytes[offset + 1])
      : (bytes[offset] | (bytes[offset + 1] << 8));

  static int _readUInt32(Uint8List bytes, int offset, bool bigEndian) =>
      bigEndian
      ? ((bytes[offset] << 24) |
            (bytes[offset + 1] << 16) |
            (bytes[offset + 2] << 8) |
            bytes[offset + 3])
      : (bytes[offset] |
            (bytes[offset + 1] << 8) |
            (bytes[offset + 2] << 16) |
            (bytes[offset + 3] << 24));

  static void _writeUInt16(BytesBuilder output, int value, bool bigEndian) {
    if (bigEndian) {
      output.addByte((value >> 8) & 0xFF);
      output.addByte(value & 0xFF);
    } else {
      output.addByte(value & 0xFF);
      output.addByte((value >> 8) & 0xFF);
    }
  }

  static int _crc16(List<int> data) {
    var crc = 0;
    for (final b in data) {
      var tmp = _crcTable[(crc ^ b) & 0x0F];
      crc = ((crc >> 4) ^ tmp) & 0xFFFF;
      tmp = _crcTable[(crc ^ (b >> 4)) & 0x0F];
      crc = ((crc >> 4) ^ tmp) & 0xFFFF;
    }
    return crc;
  }
}

class FieldDef {
  const FieldDef(this.num, this.size, this.baseType);
  final int num;
  final int size;
  final int baseType;
}

class DevFieldDef {
  const DevFieldDef(this.num, this.size, this.index);
  final int num;
  final int size;
  final int index;
}

class FitDefinition {
  FitDefinition(
    this.local,
    this.global,
    this.bigEndian,
    this.fields,
    this.devFields,
  );
  final int local;
  final int global;
  final bool bigEndian;
  final List<FieldDef> fields;
  final List<DevFieldDef> devFields;
  int get dataSize =>
      fields.fold<int>(0, (a, f) => a + f.size) +
      devFields.fold<int>(0, (a, f) => a + f.size);
}

class ParsedMessage {
  ParsedMessage({
    this.isDefinition = false,
    this.snapshot,
    Uint8List? data,
    this.compressed = false,
    this.resolvedTimestamp,
  }) : data = data ?? Uint8List(0);
  final bool isDefinition;
  final FitDefinition? snapshot;
  final Uint8List data;
  final bool compressed;
  final int? resolvedTimestamp;
  int? mergedHeartRate;
}

class FitSegment {
  FitSegment(
    this.headerSize,
    this.protocolVersion,
    this.profileVersion,
    this.messages,
  );
  final int headerSize;
  final int protocolVersion;
  final int profileVersion;
  final List<ParsedMessage> messages;
}
