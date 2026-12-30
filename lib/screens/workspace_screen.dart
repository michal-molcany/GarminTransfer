import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../models/training_item.dart';
import '../services/fit_merger.dart';
import '../services/garmin_connect_client.dart';
import '../state/app_state.dart';

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({super.key, required this.state, required this.onBack});
  final AppState state;
  final VoidCallback onBack;

  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  late final TextEditingController _filter = TextEditingController(
    text: widget.state.nameFilter,
  );
  late final TextEditingController _offset = TextEditingController(
    text: widget.state.hrOffsetSeconds.toString(),
  );
  int? _suggestedOffset;

  AppState get s => widget.state;

  @override
  void dispose() {
    _filter.dispose();
    _offset.dispose();
    super.dispose();
  }

  Future<void> _loadFromDisk() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['fit', 'zip'],
      dialogTitle: s.strings.get('LoadFromDisk'),
    );
    final paths = <String>[];
    for (final f in files) {
      if (f.path != null) {
        paths.add(f.path!);
      } else {
        // Android/iOS may return a content URI without a readable path:
        // materialize the pick into a temp file so loadFromDisk can read
        // it by path.
        final dir = await getTemporaryDirectory();
        final tmp = File('${dir.path}/${f.name}');
        await tmp.writeAsBytes(await f.readAsBytes(), flush: true);
        paths.add(tmp.path);
      }
    }
    if (paths.isNotEmpty) await s.loadFromDisk(paths);
  }

  Future<void> _saveSelectedToDisk() async {
    // Mobile has no writable-directory picker (on Android getDirectoryPath
    // returns a path the app usually cannot write to), so save each file
    // through the system save dialog instead, like _saveMerged below.
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      await s.saveSelectedWithPicker((fileName, bytes) async {
        final uri = await FilePicker.saveFile(
          dialogTitle: s.strings.get('SaveToDisk'),
          fileName: fileName,
          bytes: bytes,
        );
        return uri?.toFilePath();
      });
      return;
    }
    final dir = await FilePicker.getDirectoryPath(
      dialogTitle: s.strings.get('SaveToDisk'),
    );
    if (dir != null) await s.saveSelectedToDisk(dir);
  }

  Future<void> _saveMerged() async {
    final merged = s.mergedResult;
    if (merged == null) return;
    final uri = await FilePicker.saveFile(
      dialogTitle: s.strings.get('SaveMergedFile'),
      fileName: 'merged.fit',
      bytes: merged.bytes,
    );
    if (uri != null) {
      // saveFile already wrote the bytes; record the same log line as saveMergedTo.
      s.addLog(s.strings.f('MergedSaved', [uri.toFilePath()]));
    }
  }

  Future<void> _suggestOffset() async {
    final v = await s.suggestPairOffset();
    if (v != null) {
      setState(() => _suggestedOffset = v);
      s.updateField(() {
        s.hrOffsetSeconds = v;
        _offset.text = v.toString();
      });
      s.addLog(s.strings.f('SuggestedOffset', [v]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Phones (iPhone 16 ≈ 393dp, Pixel 6a ≈ 412dp wide): tighter padding
    // and no activity-status text in the header row (the log shows it).
    final phone = MediaQuery.sizeOf(context).width < 640;
    final pad = phone ? 12.0 : 20.0;
    final header = Padding(
      padding: EdgeInsets.fromLTRB(pad, 16, pad, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: s.strings.get('BackToAccounts'),
                icon: const Icon(Icons.arrow_back),
                onPressed: widget.onBack,
              ),
              Flexible(
                fit: FlexFit.loose,
                child: Text(
                  s.strings.get('ScreenWorkspace'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Desktop: the local-files hint as a chip in the header row.
              // Phones: full-width text below the row (see under the Row) —
              // the sentence is far too long for a chip at 393dp.
              if (!phone && !s.isDonorConnected)
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      s.strings.get('OnlyDiskHint'),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              const Spacer(),
              if (s.busy) ...[
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              if (!phone && s.activityText.isNotEmpty)
                Flexible(
                  child: Text(
                    s.activityText,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          if (phone && !s.isDonorConnected) ...[
            const SizedBox(height: 6),
            Text(
              s.strings.get('OnlyDiskHint'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
            ),
          ],
        ],
      ),
    );
    final controls = Padding(
      padding: EdgeInsets.fromLTRB(pad, 12, pad, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final inner = constraints.maxWidth;
              // No selected checkmark and single-line labels: with the check
              // shown, "Activities" wrapped mid-word ("Activitie s") in its
              // segment at phone width.
              final dataTypeSegmented = SegmentedButton<String>(
                segments: [
                  for (final entry in [
                    ('Activities', s.strings.get('Activities')),
                    ('Workouts', s.strings.get('Workouts')),
                    ('Both', s.strings.get('Both')),
                  ])
                    ButtonSegment(
                      value: entry.$1,
                      label: Text(
                        entry.$2,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                selected: {s.dataType},
                showSelectedIcon: false,
                onSelectionChanged: (v) =>
                    s.updateField(() => s.dataType = v.first),
              );
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: phone ? inner : 240,
                    child: TextField(
                      controller: _filter,
                      decoration: InputDecoration(
                        labelText: s.strings.get('TrainingName'),
                        hintText: s.strings.get('NameFilterTooltip'),
                        prefixIcon: const Icon(Icons.search, size: 18),
                      ),
                      onChanged: (v) => s.updateField(
                        () => s.nameFilter = v,
                        autosave: false,
                      ),
                      onSubmitted: (_) => s.loadTrainings(),
                    ),
                  ),
                  // Phones: full-width segmented control on its own line.
                  if (phone)
                    SizedBox(width: inner, child: dataTypeSegmented)
                  else
                    dataTypeSegmented,
                  FilledButton.icon(
                    onPressed: s.busy || !s.isDonorConnected
                        ? null
                        : () => s.loadTrainings(),
                    icon: const Icon(Icons.cloud_download_outlined, size: 18),
                    label: Text(s.strings.get('LoadTrainings')),
                  ),
                  OutlinedButton.icon(
                    onPressed: s.busy ? null : _loadFromDisk,
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: Text(s.strings.get('LoadFromDisk')),
                  ),
                  const VerticalDivider(width: 8),
                  OutlinedButton(
                    onPressed: s.busy || s.isPairMode
                        ? null
                        : () => s.selectAll(true),
                    child: Text(s.strings.get('SelectAll')),
                  ),
                  OutlinedButton(
                    onPressed: s.busy || s.isPairMode
                        ? null
                        : () => s.selectAll(false),
                    child: Text(s.strings.get('SelectNone')),
                  ),
                  OutlinedButton.icon(
                    onPressed: s.busy || s.isPairMode
                        ? null
                        : _saveSelectedToDisk,
                    icon: const Icon(Icons.save_alt_outlined, size: 18),
                    label: Text(s.strings.get('SaveToDisk')),
                  ),
                  FilledButton.icon(
                    onPressed: s.busy || s.isPairMode
                        ? null
                        : () => s.transferSelected(),
                    icon: const Icon(Icons.send_outlined, size: 18),
                    label: Text(s.strings.get('TransferToReceiver')),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    final merge = Padding(
      padding: EdgeInsets.fromLTRB(pad, 12, pad, 0),
      child: _mergePanel(context),
    );
    if (phone) {
      // Controls + merge panel + item cards in one scroll view: together
      // they are taller than a phone screen (iPhone 16 393x852, Pixel 6a
      // 412x915), so a fixed Column would overflow.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Expanded(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: controls),
                SliverToBoxAdapter(child: merge),
                const SliverToBoxAdapter(child: SizedBox(height: 12)),
                if (s.items.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        s.strings.get('NoItemsYet'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: s.items.length,
                    itemBuilder: (context, index) => Container(
                      margin: EdgeInsets.fromLTRB(pad, 0, pad, 8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: _itemCard(context, s.items[index]),
                    ),
                  ),
                if (s.progress > 0)
                  SliverToBoxAdapter(
                    child: LinearProgressIndicator(
                      value: s.progress / 100,
                      minHeight: 4,
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        controls,
        merge,
        const SizedBox(height: 12),
        Expanded(child: _itemsTable(context)),
      ],
    );
  }

  Widget _mergePanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = s.isPairMode;
    final merged = s.mergedResult;
    // Phones: title and hint stacked. In one Row the (long, localized) title
    // is inflexible and squeezed the hint into a ~30dp column that wrapped
    // per word/syllable.
    final phone = MediaQuery.sizeOf(context).width < 640;
    final clearPairButton = active
        ? OutlinedButton(
            onPressed: s.busy
                ? null
                : () {
                    s.clearPair();
                    setState(() => _suggestedOffset = null);
                  },
            child: Text(s.strings.get('ClearPair')),
          )
        : null;
    final header = phone
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.favorite,
                    color: active ? scheme.primary : scheme.outline,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.strings.get('MergePairTitle'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  if (clearPairButton != null) clearPairButton,
                ],
              ),
              const SizedBox(height: 6),
              Text(
                s.strings.get('PairHint'),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
              ),
            ],
          )
        : Row(
            children: [
              Icon(
                Icons.favorite,
                color: active ? scheme.primary : scheme.outline,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                s.strings.get('MergePairTitle'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.strings.get('PairHint'),
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
              if (clearPairButton != null) clearPairButton,
            ],
          );
    return Card(
      color: active ? const Color(0xFFEFF6FF) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _slotChip(
                  s.strings.get('PrimaryLabel'),
                  s.pairPrimary?.name,
                  Icons.flag_outlined,
                ),
                const Icon(Icons.add, size: 16),
                _slotChip(
                  s.strings.get('HrDonorLabel'),
                  s.pairDonor?.name,
                  Icons.favorite_border,
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _offset,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: s.strings.get('HrOffset'),
                    ),
                    onChanged: (v) {
                      final parsed = int.tryParse(v.trim());
                      if (parsed != null) {
                        s.updateField(
                          () => s.hrOffsetSeconds = parsed,
                          autosave: false,
                        );
                      }
                    },
                  ),
                ),
                OutlinedButton(
                  onPressed: s.busy || !s.pairComplete ? null : _suggestOffset,
                  child: Text(
                    s.strings
                        .get('SuggestedOffset')
                        .replaceAll('{0}', _suggestedOffset?.toString() ?? '…'),
                  ),
                ),
                FilledButton.icon(
                  onPressed: s.busy || !s.pairComplete
                      ? null
                      : () => s.mergePair(),
                  icon: const Icon(Icons.merge_type, size: 18),
                  label: Text(s.strings.get('MergeNow')),
                ),
                OutlinedButton.icon(
                  onPressed: s.busy || merged == null ? null : _saveMerged,
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: Text(s.strings.get('SaveMergedFile')),
                ),
                OutlinedButton.icon(
                  onPressed: s.busy || merged == null || !s.isReceiverConnected
                      ? null
                      : () => s.transferPairToReceiver(),
                  icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                  label: Text(s.strings.get('UploadMergedReceiver')),
                ),
                OutlinedButton.icon(
                  onPressed:
                      s.busy ||
                          merged == null ||
                          s.donor is! GarminConnectClient
                      ? null
                      : () => s.transferPairToDonor(),
                  icon: const Icon(Icons.replay, size: 18),
                  label: Text(s.strings.get('UploadMergedDonor')),
                ),
              ],
            ),
            if (merged != null) ...[
              const SizedBox(height: 8),
              Text(
                s.strings.f('MergeReport', [
                  merged.recordsWithHr,
                  merged.recordsTotal,
                  merged.coveragePercent.round(),
                  merged.donorSamples,
                  _fmtFitTime(merged.primaryStart),
                  _fmtFitTime(merged.primaryEnd),
                  _fmtFitTime(merged.donorStartAdjusted),
                  _fmtFitTime(merged.donorEndAdjusted),
                ]),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _slotChip(String label, String? value, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    final filled = value != null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: filled ? scheme.primaryContainer : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: filled ? scheme.primary : scheme.outlineVariant,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 16,
            color: filled ? scheme.onPrimaryContainer : scheme.outline,
          ),
          const SizedBox(width: 8),
          // Flexible + ellipsis on both texts: the localized labels are long
          // (CS/SK "HR donor (heart rate only)" ≈ 33 chars) and together with
          // a long activity name they overflowed the chip at phone width.
          // Name keeps a 220dp cap on wide screens.
          Flexible(
            child: Text(
              '$label: ',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                value ?? '—',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fmtFitTime(int? fitSeconds) {
    if (fitSeconds == null) return '-';
    final dt = kFitEpoch.add(Duration(seconds: fitSeconds)).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  /// One pair-assignment chip ("P" primary / "HR" donor). Short, fixed
  /// labels (full words overflowed the desktop column); a selected chip is
  /// shown by its filled/coloured background.
  Widget _pairChip(
    TrainingItem item, {
    required bool isPrimary,
    required bool selected,
    required Color? selectedColor,
    required Color selectedBorder,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: s.strings.get(
        isPrimary ? 'UseAsPrimaryTooltip' : 'UseAsDonorTooltip',
      ),
      child: ActionChip(
        avatar: Icon(
          isPrimary ? Icons.flag_outlined : Icons.favorite_border,
          size: 14,
        ),
        label: Text(
          isPrimary ? 'P' : 'HR',
          style: const TextStyle(fontSize: 11),
        ),
        backgroundColor: selected ? selectedColor : null,
        side: BorderSide(
          color: selected ? selectedBorder : scheme.outlineVariant,
        ),
        onPressed: s.busy || item.kind != TrainingKind.activity
            ? null
            : () => selected
                  ? s.clearPair()
                  : isPrimary
                  ? s.setPairPrimary(item)
                  : s.setPairDonor(item),
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
      ),
    );
  }

  Widget _itemsTable(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (s.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            s.strings.get('NoItemsYet'),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    // Desktop table; phones use _itemCard in the scroll view in build()
    // (the fixed-width columns below total 612dp+ and cannot fit 393dp).
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        children: [
          _headerRow(context),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: ListView.builder(
              itemCount: s.items.length,
              itemBuilder: (context, index) =>
                  _itemRow(context, s.items[index]),
            ),
          ),
          if (s.progress > 0)
            LinearProgressIndicator(value: s.progress / 100, minHeight: 4),
        ],
      ),
    );
  }

  Widget _headerRow(BuildContext context) {
    // Every header label is single-line with ellipsis, and the pair column
    // uses the short "Pair/Dvojice/Dvojica" label: the long
    // "Heart-rate merge pair" text warped into the neighbouring columns
    // in all languages.
    const style = TextStyle(fontWeight: FontWeight.w700, fontSize: 12);
    Widget cell(String key, double width) => SizedBox(
      width: width,
      child: Text(
        s.strings.get(key),
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          cell('HeaderTransfer', 56),
          cell('HeaderPair', 132),
          Expanded(
            child: Text(
              s.strings.get('HeaderName'),
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          cell('HeaderKind', 90),
          cell('HeaderDate', 120),
          cell('HeaderDuration', 104),
          cell('HeaderStatus', 110),
        ],
      ),
    );
  }

  Widget _itemRow(BuildContext context, TrainingItem item) {
    final scheme = Theme.of(context).colorScheme;
    final isPrimary = s.pairPrimary == item;
    final isDonor = s.pairDonor == item;
    final locked = s.isPairMode && !isPrimary && !isDonor;
    final kindLabel = item.kind == TrainingKind.activity
        ? s.strings.get('KindActivity')
        : s.strings.get('KindWorkout');
    final statusColor = switch (item.status) {
      'Done' => const Color(0xFF15803D),
      'Failed' => scheme.error,
      'Downloading' || 'Uploading' => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    return Container(
      color: isPrimary
          ? const Color(0xFFEFF6FF)
          : isDonor
          ? const Color(0xFFFFF1F2)
          : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 56,
              child: Checkbox(
                value: item.isSelected,
                onChanged: s.busy || locked
                    ? null
                    : (v) => s.toggleSelected(item, v ?? false),
              ),
            ),
            SizedBox(
              width: 132,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _pairChip(
                    item,
                    isPrimary: true,
                    selected: isPrimary,
                    selectedColor: scheme.primaryContainer,
                    selectedBorder: scheme.primary,
                  ),
                  const SizedBox(width: 6),
                  _pairChip(
                    item,
                    isPrimary: false,
                    selected: isDonor,
                    selectedColor: const Color(0xFFFFE4E6),
                    selectedBorder: const Color(0xFFE11D48),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: isPrimary || isDonor
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                  Text(
                    [
                      item.type,
                      item.isDisk
                          ? s.strings.get('FromDisk')
                          : s.strings.get('SourceGarmin'),
                      if (item.hasHr == true) 'HR',
                    ].where((e) => e.isNotEmpty).join(' · '),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: Text(
                kindLabel,
                style: const TextStyle(fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(
              width: 120,
              child: Text(
                item.dateLabel,
                style: const TextStyle(fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(
              width: 104,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.durationLabel,
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    item.distanceLabel,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 110,
              child: Text(
                _statusLabel(item.status),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Phone-width item card: checkbox + name/meta/status, pair chips stacked
  /// on the right. Same selection/pair actions as the desktop table row.
  Widget _itemCard(BuildContext context, TrainingItem item) {
    final scheme = Theme.of(context).colorScheme;
    final isPrimary = s.pairPrimary == item;
    final isDonor = s.pairDonor == item;
    final locked = s.isPairMode && !isPrimary && !isDonor;
    final kindLabel = item.kind == TrainingKind.activity
        ? s.strings.get('KindActivity')
        : s.strings.get('KindWorkout');
    final statusColor = switch (item.status) {
      'Done' => const Color(0xFF15803D),
      'Failed' => scheme.error,
      'Downloading' || 'Uploading' => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    final meta = [
      kindLabel,
      item.dateLabel,
      item.durationLabel,
      item.distanceLabel,
      item.type,
      item.isDisk ? s.strings.get('FromDisk') : s.strings.get('SourceGarmin'),
      if (item.hasHr == true) 'HR',
    ].where((e) => e.isNotEmpty).join(' · ');
    return Container(
      color: isPrimary
          ? const Color(0xFFEFF6FF)
          : isDonor
          ? const Color(0xFFFFF1F2)
          : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: item.isSelected,
              onChanged: s.busy || locked
                  ? null
                  : (v) => s.toggleSelected(item, v ?? false),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: isPrimary || isDonor
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _statusLabel(item.status),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: statusColor,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _pairChip(
                  item,
                  isPrimary: true,
                  selected: isPrimary,
                  selectedColor: scheme.primaryContainer,
                  selectedBorder: scheme.primary,
                ),
                const SizedBox(height: 6),
                _pairChip(
                  item,
                  isPrimary: false,
                  selected: isDonor,
                  selectedColor: const Color(0xFFFFE4E6),
                  selectedBorder: const Color(0xFFE11D48),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _statusLabel(String status) => switch (status) {
    'Downloading' => s.strings.get('DownloadingStatus'),
    'Uploading' => s.strings.get('UploadingStatus'),
    'Done' => s.strings.get('DoneStatus'),
    'Failed' => s.strings.get('FailedStatus'),
    _ => s.strings.get('ReadyStatus'),
  };
}
