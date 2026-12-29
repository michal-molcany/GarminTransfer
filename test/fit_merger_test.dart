import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:garmin_transfer/services/fit_merger.dart';

/// Builds a minimal one-segment FIT file:
/// local 0 = record (timestamp, [heart_rate]), local 1 = session (start_time).
Uint8List buildFit({
  required int startTime,
  required List<int> recordTimes,
  List<int>? heartRates,
  int seconds = 0,
}) {
  final data = BytesBuilder(copy: false);
  // Definition: record, fields timestamp(253,4,0x06) + optional heart_rate(3,1,0x02)
  data.addByte(0x40);
  data.addByte(0);
  data.addByte(0); // little endian
  data.add([20, 0]); // global record
  data.addByte(heartRates == null ? 1 : 2);
  data.add([253, 4, 0x06]);
  if (heartRates != null) data.add([3, 1, 0x02]);
  // Definition: session, field start_time(2,4,0x06)
  data.addByte(0x41);
  data.addByte(0);
  data.addByte(0);
  data.add([18, 0]);
  data.addByte(1);
  data.add([2, 4, 0x06]);

  for (var i = 0; i < recordTimes.length; i++) {
    final t = recordTimes[i];
    data.addByte(0x00);
    data.addByte(t & 0xFF);
    data.addByte((t >> 8) & 0xFF);
    data.addByte((t >> 16) & 0xFF);
    data.addByte((t >> 24) & 0xFF);
    if (heartRates != null) data.addByte(heartRates[i]);
  }
  // Session message
  data.addByte(0x01);
  final st = startTime + seconds;
  data.addByte(st & 0xFF);
  data.addByte((st >> 8) & 0xFF);
  data.addByte((st >> 16) & 0xFF);
  data.addByte((st >> 24) & 0xFF);

  final segmentData = data.toBytes();
  final header = Uint8List(14);
  header[0] = 14;
  header[1] = 0x20;
  header[2] = 0; // profile 16.0 low byte area: minor/major
  header[3] = 16;
  header[4] = segmentData.length & 0xFF;
  header[5] = (segmentData.length >> 8) & 0xFF;
  header[6] = (segmentData.length >> 16) & 0xFF;
  header[7] = (segmentData.length >> 24) & 0xFF;
  header[8] = 0x2E;
  header[9] = 0x46;
  header[10] = 0x49;
  header[11] = 0x54;
  // bytes 12-13 header CRC left zero; parser does not verify CRC.
  final out = BytesBuilder(copy: false)
    ..add(header)
    ..add(segmentData)
    ..add([0, 0]); // trailing file CRC (ignored by parser)
  return out.toBytes();
}

void main() {
  const t0 = 1150000000;

  test('merge injects donor HR into every primary record', () {
    final primary = buildFit(
      startTime: t0,
      recordTimes: [for (var i = 0; i < 10; i++) t0 + i],
    );
    final donor = buildFit(
      startTime: t0,
      recordTimes: [for (var i = 0; i < 10; i++) t0 + i],
      heartRates: [for (var i = 0; i < 10; i++) 100 + i],
    );

    final result = FitMerger.merge(primary, donor, 0);
    expect(result.recordsTotal, 10);
    expect(result.recordsWithHr, 10);
    expect(result.coveragePercent, 100);
    expect(result.donorSamples, 10);

    // Re-parse merged output: every record carries the donor HR.
    final segments = FitMerger.parseFitFile(result.bytes);
    final hrs = <int>[];
    for (final seg in segments) {
      for (final msg in seg.messages) {
        if (msg.isDefinition || msg.snapshot!.global != 20) continue;
        hrs.add(FitMerger.getFieldByte(msg, 3)!);
      }
    }
    expect(hrs, [for (var i = 0; i < 10; i++) 100 + i]);
  });

  test('merge with offset aligns donor series', () {
    final primary = buildFit(
      startTime: t0 + 5,
      recordTimes: [for (var i = 0; i < 5; i++) t0 + 5 + i],
    );
    final donor = buildFit(
      startTime: t0,
      recordTimes: [for (var i = 0; i < 10; i++) t0 + i],
      heartRates: [for (var i = 0; i < 10; i++) 90 + i],
    );
    expect(FitMerger.suggestOffsetSeconds(primary, donor), 5);

    final result = FitMerger.merge(primary, donor, 5);
    expect(result.recordsWithHr, 5);
  });

  test('summarizeFit reports HR presence and start', () {
    final noHr = buildFit(startTime: t0, recordTimes: [t0, t0 + 1]);
    final withHr = buildFit(
      startTime: t0,
      recordTimes: [t0, t0 + 1],
      heartRates: [120, 121],
    );
    expect(summarizeFit(noHr).hasHr, isFalse);
    expect(summarizeFit(withHr).hasHr, isTrue);
    expect(summarizeFit(withHr).recordCount, 2);
    expect(
      summarizeFit(withHr).startTime,
      DateTime.utc(1989, 12, 31).add(Duration(seconds: t0)).toLocal(),
    );
  });

  test('invalid FIT is rejected', () {
    expect(
      () => summarizeFit(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<FitFormatException>()),
    );
    final bad = Uint8List.fromList(fillGarbage(64));
    expect(
      () => FitMerger.parseFitFile(bad),
      throwsA(isA<FitFormatException>()),
    );
  });
}

List<int> fillGarbage(int n) => List.generate(n, (i) => i % 251);
