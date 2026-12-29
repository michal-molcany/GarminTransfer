import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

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
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isNotEmpty) await s.loadFromDisk(paths);
  }

  Future<void> _saveSelectedToDisk() async {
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: s.strings.get('BackToAccounts'),
                icon: const Icon(Icons.arrow_back),
                onPressed: widget.onBack,
              ),
              Text(
                s.strings.get('ScreenWorkspace'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 12),
              if (!s.isDonorConnected)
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
              if (s.activityText.isNotEmpty)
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
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 240,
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
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'Activities',
                        label: Text(s.strings.get('Activities')),
                      ),
                      ButtonSegment(
                        value: 'Workouts',
                        label: Text(s.strings.get('Workouts')),
                      ),
                      ButtonSegment(
                        value: 'Both',
                        label: Text(s.strings.get('Both')),
                      ),
                    ],
                    selected: {s.dataType},
                    onSelectionChanged: (v) =>
                        s.updateField(() => s.dataType = v.first),
                  ),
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
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _mergePanel(context),
        ),
        const SizedBox(height: 12),
        Expanded(child: _itemsTable(context)),
      ],
    );
  }

  Widget _mergePanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = s.isPairMode;
    final merged = s.mergedResult;
    return Card(
      color: active ? const Color(0xFFEFF6FF) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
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
                if (active)
                  OutlinedButton(
                    onPressed: s.busy
                        ? null
                        : () {
                            s.clearPair();
                            setState(() => _suggestedOffset = null);
                          },
                    child: Text(s.strings.get('ClearPair')),
                  ),
              ],
            ),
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
          Text(
            '$label: ',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          Text(
            value ?? '—',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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
                  // Short, fixed labels (P / HR): a selected chip is shown by
                  // its filled background. Full words ("Primary", "HR donor")
                  // overflowed this column into the activity name.
                  Tooltip(
                    message: s.strings.get('UseAsPrimaryTooltip'),
                    child: ActionChip(
                      avatar: const Icon(Icons.flag_outlined, size: 14),
                      label: const Text('P', style: TextStyle(fontSize: 11)),
                      backgroundColor: isPrimary
                          ? scheme.primaryContainer
                          : null,
                      side: BorderSide(
                        color: isPrimary
                            ? scheme.primary
                            : scheme.outlineVariant,
                      ),
                      onPressed: s.busy || item.kind != TrainingKind.activity
                          ? null
                          : () => isPrimary
                                ? s.clearPair()
                                : s.setPairPrimary(item),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: s.strings.get('UseAsDonorTooltip'),
                    child: ActionChip(
                      avatar: const Icon(Icons.favorite_border, size: 14),
                      label: const Text('HR', style: TextStyle(fontSize: 11)),
                      backgroundColor: isDonor ? const Color(0xFFFFE4E6) : null,
                      side: BorderSide(
                        color: isDonor
                            ? const Color(0xFFE11D48)
                            : scheme.outlineVariant,
                      ),
                      onPressed: s.busy || item.kind != TrainingKind.activity
                          ? null
                          : () =>
                                isDonor ? s.clearPair() : s.setPairDonor(item),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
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

  String _statusLabel(String status) => switch (status) {
    'Downloading' => s.strings.get('DownloadingStatus'),
    'Uploading' => s.strings.get('UploadingStatus'),
    'Done' => s.strings.get('DoneStatus'),
    'Failed' => s.strings.get('FailedStatus'),
    _ => s.strings.get('ReadyStatus'),
  };
}
