import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../l10n/app_strings.dart';
import '../models/app_settings.dart';
import '../models/training_item.dart';
import '../services/credential_store.dart';
import '../services/fit_donor_cache.dart';
import '../services/fit_merger.dart';
import '../services/garmin_connect_client.dart';
import '../services/garmin_personal_api_client.dart';
import '../services/item_bytes.dart';
import '../services/training_source.dart';
import '../services/zip_file_helper.dart';

/// Central app state: accounts (donor/receiver), the activity list, the
/// HR-merge pair and transfers. UI watches this [ChangeNotifier].
class AppState extends ChangeNotifier {
  AppState(this._store, {FitDonorCache? donorCache})
    : _itemBytes = ItemBytes(donorCache: donorCache);

  final CredentialStore _store;
  final ItemBytes _itemBytes;

  final AppSettings settings = AppSettings();
  final AppStrings strings = AppStrings('en');

  ITrainingSource? donor;
  GarminConnectClient? receiver;

  // Donor / receiver form fields (mirrored into settings on save).
  String donorApiKey = '';
  String donorEmail = '';
  String donorPassword = '';
  String receiverEmail = '';
  String receiverPassword = '';

  String nameFilter = '';
  String dataType = 'Activities';
  int hrOffsetSeconds = 0;

  final List<TrainingItem> items = [];
  final List<String> log = [];

  bool busy = false;
  double progress = 0;
  String activityText = '';

  /// Merge pair: exactly one primary (all data) + one HR donor. When a pair
  /// member is set, merge mode is active and only this pair is transferred.
  TrainingItem? pairPrimary;
  TrainingItem? pairDonor;
  FitMergeResult? mergedResult;

  /// Set by the UI (dialog) to ask the user for a Garmin MFA code.
  MfaPrompt? mfaPrompt;

  bool get isDonorConnected => donor != null;
  bool get isReceiverConnected => receiver != null;
  String? get donorUserName => donor?.userName;
  String? get receiverUserName => receiver?.userName;
  bool get isPairMode => pairPrimary != null || pairDonor != null;
  bool get pairComplete => pairPrimary != null && pairDonor != null;

  bool get usePersonalKey => settings.sender.mode != 'ConnectLogin';
  set usePersonalKey(bool v) {
    // v == false means "Connect login": the mode must change in both
    // directions (guarding with `if (v && …)` here made the Connect-login
    // segment a no-op).
    final targetMode = v ? 'PersonalApiKey' : 'ConnectLogin';
    if (settings.sender.mode != targetMode) {
      settings.sender.mode = targetMode;
      _invalidateDonor();
      notifyListeners();
    }
  }

  bool get useConnectLogin => settings.sender.mode == 'ConnectLogin';
  set useConnectLogin(bool v) {
    if (v && settings.sender.mode != 'ConnectLogin') {
      settings.sender.mode = 'ConnectLogin';
      _invalidateDonor();
      notifyListeners();
    }
  }

  bool get saveCredentials => settings.saveCredentials;
  set saveCredentials(bool v) {
    settings.saveCredentials = v;
    notifyListeners();
  }

  String get language => strings.language;

  Future<void> init() async {
    final loaded = await _store.load();
    settings
      ..nameFilter = loaded.nameFilter
      ..dataType = loaded.dataType
      ..language = loaded.language
      ..saveCredentials = loaded.saveCredentials
      ..hrOffsetSeconds = loaded.hrOffsetSeconds
      ..sender.mode = loaded.sender.mode
      ..sender.apiKey = loaded.sender.apiKey
      ..sender.email = loaded.sender.email
      ..sender.password = loaded.sender.password
      ..receiver.email = loaded.receiver.email
      ..receiver.password = loaded.receiver.password;
    strings.language = settings.language;
    donorApiKey = settings.sender.apiKey;
    donorEmail = settings.sender.email;
    donorPassword = settings.sender.password;
    receiverEmail = settings.receiver.email;
    receiverPassword = settings.receiver.password;
    nameFilter = settings.nameFilter;
    dataType = ['Activities', 'Workouts', 'Both'].contains(settings.dataType)
        ? settings.dataType
        : 'Activities';
    hrOffsetSeconds = settings.hrOffsetSeconds;
    addLog(strings.f('TrainingsReady', [0]));
    log.clear();
    notifyListeners();
  }

  Future<void> setLanguage(String code) async {
    strings.language = code;
    settings.language = code;
    await _save();
    notifyListeners();
  }

  void _syncSettingsFromFields() {
    settings.sender.apiKey = donorApiKey;
    settings.sender.email = donorEmail;
    settings.sender.password = donorPassword;
    settings.receiver.email = receiverEmail;
    settings.receiver.password = receiverPassword;
    settings.nameFilter = nameFilter;
    settings.dataType = dataType;
    settings.hrOffsetSeconds = hrOffsetSeconds;
    settings.language = strings.language;
  }

  /// Returns true when secrets really are in OS secure storage.
  Future<bool> _save() async {
    _syncSettingsFromFields();
    try {
      return await _store.save(settings);
    } catch (_) {
      // Settings persistence is best-effort.
      return false;
    }
  }

  Future<void> saveSettingsManually() async {
    final secure = await _save();
    addLog(
      strings.get(
        !settings.saveCredentials
            ? 'SettingsSavedPlain'
            : secure
            ? 'SettingsSavedSecure'
            : 'SettingsSavedFallback',
      ),
    );
  }

  void addLog(String message) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    log.add(
      '[${two(now.hour)}:${two(now.minute)}:${two(now.second)}] $message',
    );
    notifyListeners();
  }

  void clearLog() {
    log.clear();
    notifyListeners();
  }

  void _setBusy(bool v, [String activity = '']) {
    busy = v;
    activityText = activity;
    notifyListeners();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    _setBusy(true);
    try {
      await action();
    } catch (e) {
      addLog('ERROR: ${_errorText(e)}');
    } finally {
      _setBusy(false);
      progress = 0;
      notifyListeners();
    }
  }

  String _errorText(Object e) {
    if (e is GarminException) return e.message;
    if (e is FitFormatException) return e.message;
    if (e is FormatException) return e.message;
    final s = e.toString();
    return s.startsWith('Exception: ') ? s.substring(11) : s;
  }

  Future<String> _promptMfa(String method) async {
    final prompt = mfaPrompt;
    if (prompt == null)
      throw GarminException(
        'Two-step verification code was requested but no prompt is available.',
      );
    return prompt(method);
  }

  // ---------- accounts ----------

  /// Connects a Garmin Connect account, preferring a persisted OAuth session
  /// over a fresh SSO login: Garmin rate-limits full sign-ins aggressively
  /// (HTTP 429 after only a few attempts from one IP), while resuming a
  /// saved session only exchanges tokens. Falls back to a full login (and
  /// persists the new session) when no valid saved session exists.
  Future<GarminConnectClient> _connectGarmin(
    String side,
    String email,
    String password,
  ) async {
    final displayName = strings.get('SenderConnect');
    if (settings.saveCredentials) {
      final saved = await _store.loadOAuth1(side);
      if (saved != null) {
        final restored = GarminConnectClient(displayName: displayName);
        if (await restored.tryRestoreSession(
          saved.token,
          saved.secret,
          saved.mfaToken,
        )) {
          addLog(strings.get('SessionRestored'));
          return restored;
        }
        restored.close();
        await _store.saveOAuth1(side, null); // stale/revoked: drop it
      }
    }
    final client = GarminConnectClient(displayName: displayName);
    await client.login(email, password, _promptMfa);
    final tokens = client.sessionTokens;
    if (settings.saveCredentials && tokens != null) {
      await _store.saveOAuth1(side, tokens);
    }
    return client;
  }

  Future<void> connectDonor() => _run(() async {
    addLog(strings.get('ConnectingSender'));
    ITrainingSource client;
    if (usePersonalKey) {
      final c = GarminPersonalApiClient();
      await c.connect(donorApiKey);
      client = c;
    } else {
      client = await _connectGarmin('donor', donorEmail, donorPassword);
    }
    donor = client;
    addLog(
      strings.f('SenderConnected', [client.displayName]) +
          (client.userName != null && client.userName!.isNotEmpty
              ? ' (${client.userName})'
              : ''),
    );
    await _save();
    notifyListeners();
  });

  Future<void> connectReceiver() => _run(() async {
    addLog(strings.get('ConnectingReceiver'));
    final c = await _connectGarmin('receiver', receiverEmail, receiverPassword);
    receiver = c;
    final suffix = c.userName != null && c.userName!.isNotEmpty
        ? strings.f('ReceiverConnectedAs', [c.userName])
        : '';
    addLog(strings.f('ReceiverConnected', [suffix]));
    await _save();
    notifyListeners();
  });

  Future<void> logoutDonor() async {
    _invalidateDonor();
    donorApiKey = '';
    donorPassword = '';
    await _save();
    await _store.clearSideSecrets(true);
    addLog(strings.get('SenderDisconnected'));
    notifyListeners();
  }

  Future<void> logoutReceiver() async {
    receiver?.close();
    receiver = null;
    receiverEmail = '';
    receiverPassword = '';
    await _save();
    await _store.clearSideSecrets(false);
    addLog(strings.get('ReceiverDisconnected'));
    notifyListeners();
  }

  void _invalidateDonor() {
    final d = donor;
    if (d is GarminConnectClient) d.close();
    if (d is GarminPersonalApiClient) d.close();
    donor = null;
    items.removeWhere((i) => i.source == ItemSource.garmin);
    if (!items.any((i) => i.source == ItemSource.garmin)) {
      // Pair may reference removed Garmin items.
      if (pairPrimary != null && pairPrimary!.source == ItemSource.garmin)
        pairPrimary = null;
      if (pairDonor != null && pairDonor!.source == ItemSource.garmin)
        pairDonor = null;
      mergedResult = null;
    }
    notifyListeners();
  }

  Future<void> swapAccounts() async {
    final oldDonor = donor;
    final oldReceiver = receiver;
    final oldMode = settings.sender.mode;
    final oldDonorEmail = donorEmail;
    final oldDonorPassword = donorPassword;

    settings.sender.mode = 'ConnectLogin';
    donorApiKey = '';
    donorEmail = receiverEmail;
    donorPassword = receiverPassword;
    receiverEmail = oldMode == 'ConnectLogin' ? oldDonorEmail : '';
    receiverPassword = oldMode == 'ConnectLogin' ? oldDonorPassword : '';

    donor = oldReceiver;
    receiver = oldDonor is GarminConnectClient ? oldDonor : null;

    // Persisted OAuth sessions follow their accounts when roles swap.
    final donorTokens = await _store.loadOAuth1('donor');
    final receiverTokens = await _store.loadOAuth1('receiver');
    await _store.saveOAuth1('donor', receiverTokens);
    await _store.saveOAuth1(
      'receiver',
      oldMode == 'ConnectLogin' ? donorTokens : null,
    );

    items.clear();
    pairPrimary = null;
    pairDonor = null;
    mergedResult = null;
    progress = 0;
    activityText = '';
    await _save();
    addLog(
      strings.get(
        donor != null && receiver != null ? 'SwapDone' : 'SwapReconnect',
      ),
    );
    notifyListeners();
  }

  // ---------- loading ----------

  Future<void> loadTrainings() => _run(() async {
    if (donor == null) {
      // Connect first, then load (same convenience as the original app).
      _setBusy(true);
      await connectDonorInternal();
      _setBusy(true);
    }
    final source = donor;
    if (source == null) throw GarminException(strings.get('LoadFirst'));
    items.removeWhere((i) => i.source == ItemSource.garmin);
    progress = 0;

    if (dataType == 'Activities' || dataType == 'Both') {
      activityText = strings.get('LoadingActivities');
      notifyListeners();
      final activities = await source.listActivities(nameFilter, 100);
      items.addAll(activities);
      addLog(strings.f('FoundActivities', [activities.length]));
    }
    if (dataType == 'Workouts' || dataType == 'Both') {
      activityText = strings.get('LoadingWorkouts');
      notifyListeners();
      if (!source.supportsWorkouts) {
        addLog(strings.get('WorkoutsSkipped'));
      } else {
        final workouts = await source.listWorkouts(nameFilter, 100);
        items.addAll(workouts);
        addLog(strings.f('FoundWorkouts', [workouts.length]));
      }
    }
    activityText = strings.f('TrainingsReady', [items.length]);
    addLog(strings.get('SelectPrompt'));
    await _save();
    notifyListeners();
  });

  /// Used by [loadTrainings] to connect without resetting the busy flag.
  Future<void> connectDonorInternal() async {
    addLog(strings.get('ConnectingSender'));
    if (usePersonalKey) {
      final c = GarminPersonalApiClient();
      await c.connect(donorApiKey);
      donor = c;
    } else {
      donor = await _connectGarmin('donor', donorEmail, donorPassword);
    }
    addLog(strings.f('SenderConnected', [donor!.displayName]));
    await _save();
    notifyListeners();
  }

  /// Adds FIT files from disk (also accepts ZIP archives containing a FIT).
  Future<void> loadFromDisk(List<String> paths) async {
    var loaded = 0;
    for (final path in paths) {
      try {
        final raw = await File(path).readAsBytes();
        final bytes = ZipFileHelper.isZip(raw)
            ? ZipFileHelper.extractFit(raw)
            : Uint8List.fromList(raw);
        final summary = summarizeFit(bytes);
        final fileName = p.basename(path);
        final item = TrainingItem(
          id: 'disk:$path',
          kind: TrainingKind.activity,
          name: fileName,
          type: summary.sport ?? '',
          startTime: summary.startTime,
          durationSeconds: summary.durationSeconds,
          distanceMeters: summary.distanceMeters,
          source: ItemSource.disk,
          localPath: path,
          hasHr: summary.hasHr,
        )..diskBytes = bytes;
        items.removeWhere((i) => i.id == item.id);
        items.add(item);
        loaded++;
      } catch (e) {
        addLog('ERROR: ${p.basename(path)}: ${_errorText(e)}');
      }
    }
    if (loaded > 0) addLog(strings.f('LocalFilesLoaded', [loaded]));
    notifyListeners();
  }

  // ---------- selection & merge pair ----------

  void selectAll(bool selected) {
    if (isPairMode) return; // In merge mode only the pair is transferred.
    for (final item in items) {
      item.isSelected = selected;
    }
    notifyListeners();
  }

  void toggleSelected(TrainingItem item, bool value) {
    if (isPairMode) return;
    item.isSelected = value;
    notifyListeners();
  }

  /// Sets the merge-pair primary (activity with all data). Only one primary
  /// at a time; the same item cannot be both primary and HR donor.
  void setPairPrimary(TrainingItem item) {
    if (item.kind != TrainingKind.activity) {
      addLog(strings.get('HrDonorMustBeActivity'));
      return;
    }
    if (pairDonor == item) pairDonor = null;
    pairPrimary = item;
    mergedResult = null;
    addLog(strings.f('PairReady', [_displayPair()]));
    notifyListeners();
  }

  /// Sets the merge-pair HR donor (activity supplying heart rate).
  void setPairDonor(TrainingItem item) {
    if (item.kind != TrainingKind.activity) {
      addLog(strings.get('HrDonorMustBeActivity'));
      return;
    }
    if (pairPrimary == item) pairPrimary = null;
    pairDonor = item;
    mergedResult = null;
    addLog(strings.f('PairReady', [_displayPair()]));
    notifyListeners();
  }

  String _displayPair() =>
      '${pairPrimary?.name ?? '-'} + ${pairDonor?.name ?? '-'}';

  void clearPair() {
    pairPrimary = null;
    pairDonor = null;
    mergedResult = null;
    notifyListeners();
  }

  /// Suggests the HR offset aligning the pair's recording starts.
  Future<int?> suggestPairOffset() async {
    final primary = pairPrimary;
    final donorItem = pairDonor;
    if (primary == null || donorItem == null) return null;
    try {
      final pBytes = await _itemBytes.load(donor, primary);
      final dBytes = await _itemBytes.load(donor, donorItem, useCache: true);
      return FitMerger.suggestOffsetSeconds(pBytes, dBytes);
    } catch (_) {
      return null;
    }
  }

  /// Merges HR from the donor into the primary. Returns the result; the
  /// merged bytes are kept for saving/uploading.
  Future<FitMergeResult?> mergePair() async {
    final primary = pairPrimary;
    final donorItem = pairDonor;
    if (primary == null || donorItem == null) {
      addLog(strings.get('SelectPairFirst'));
      return null;
    }
    FitMergeResult? result;
    await _run(() async {
      activityText = strings.f('MergingHr', [donorItem.name]);
      notifyListeners();
      final pBytes = await _itemBytes.load(donor, primary);
      final dBytes = await _itemBytes.load(donor, donorItem, useCache: true);
      result = FitMerger.merge(pBytes, dBytes, hrOffsetSeconds);
      mergedResult = result;
      addLog(
        strings.f('MergedLog', [
          donorItem.name,
          result!.recordsWithHr,
          result!.recordsTotal,
          result!.coveragePercent.round(),
          hrOffsetSeconds,
        ]),
      );
      if (result!.coveragePercent < 50) {
        addLog('WARNING: low HR coverage - check the HR offset.');
      }
      primary.status = 'Done';
      donorItem.status = 'Done';
      notifyListeners();
    });
    return result;
  }

  // ---------- transfer / save / upload ----------

  Future<void> transferPairToReceiver() => _run(() async {
    final sink = receiver;
    if (sink == null)
      throw GarminException(
        strings.get('ReceiverGroup') + ': ' + strings.get('NotConnected'),
      );
    await _ensureMerged();
    final primary = pairPrimary!;
    primary.status = 'Uploading';
    notifyListeners();
    final name = _mergedFileName(primary);
    final message = await sink.uploadActivity(name, mergedResult!.bytes);
    primary.status = 'Done';
    addLog(
      '$message (${mergedResult!.recordsWithHr}/${mergedResult!.recordsTotal} HR)',
    );
    notifyListeners();
  });

  /// Re-uploads the merged pair back to the donor account itself.
  Future<void> transferPairToDonor() => _run(() async {
    final sink = donor;
    if (sink is! GarminConnectClient) {
      throw GarminException(strings.get('UploadNote'));
    }
    await _ensureMerged();
    final primary = pairPrimary!;
    primary.status = 'Uploading';
    notifyListeners();
    final message = await sink.uploadActivity(
      _mergedFileName(primary),
      mergedResult!.bytes,
    );
    primary.status = 'Done';
    addLog(message);
    notifyListeners();
  });

  Future<void> _ensureMerged() async {
    if (mergedResult == null || pairPrimary == null || pairDonor == null) {
      if (!pairComplete) throw GarminException(strings.get('SelectPairFirst'));
      final primary = pairPrimary!;
      final donorItem = pairDonor!;
      final pBytes = await _itemBytes.load(donor, primary);
      final dBytes = await _itemBytes.load(donor, donorItem, useCache: true);
      mergedResult = FitMerger.merge(pBytes, dBytes, hrOffsetSeconds);
    }
  }

  String _mergedFileName(TrainingItem primary) {
    final base = primary.isDisk && primary.localPath != null
        ? p.basenameWithoutExtension(primary.localPath!)
        : primary.id;
    return '$base-merged.fit';
  }

  Future<void> saveMergedTo(String path) async {
    await _ensureMerged();
    await File(path).writeAsBytes(mergedResult!.bytes, flush: true);
    addLog(strings.f('MergedSaved', [path]));
    notifyListeners();
  }

  /// Transfers selected (non-pair) items to the receiver account.
  Future<void> transferSelected() => _run(() async {
    if (isPairMode) {
      addLog(strings.get('PairHint'));
      return;
    }
    final sink = receiver;
    if (sink == null) {
      addLog(strings.get('NotConnected') + ': ' + strings.get('ReceiverGroup'));
      // Try connecting the receiver first (original app behaviour).
      await connectReceiverInternal();
    }
    final target = receiver ?? sink;
    if (target == null) throw GarminException(strings.get('UploadNote'));

    final selected = items.where((i) => i.isSelected).toList();
    if (selected.isEmpty) {
      addLog(strings.get('SelectAtLeastOne'));
      return;
    }
    addLog(strings.f('Transferring', [selected.length]));
    for (var idx = 0; idx < selected.length; idx++) {
      final item = selected[idx];
      progress = selected.isEmpty ? 0 : (idx / selected.length) * 100;
      try {
        if (item.kind == TrainingKind.activity) {
          activityText = '${strings.get('DownloadingStatus')}: ${item.name}…';
          item.status = 'Downloading';
          notifyListeners();
          final bytes = await _itemBytes.load(donor, item);
          activityText = '${strings.get('UploadingStatus')}: ${item.name}…';
          item.status = 'Uploading';
          notifyListeners();
          final fileName = item.isDisk && item.localPath != null
              ? p.basename(item.localPath!)
              : '${item.id}.fit';
          final message = await target.uploadActivity(fileName, bytes);
          item.status = 'Done';
          addLog('[${idx + 1}/${selected.length}] $message — ${item.name}');
        } else {
          if (item.isDisk)
            throw GarminException(
              'Workouts can only come from a Garmin account.',
            );
          activityText = '${strings.get('UploadingStatus')}: ${item.name}…';
          item.status = 'Uploading';
          notifyListeners();
          final workout = await donor!.getWorkout(item.id);
          final message = await target.uploadWorkout(workout);
          item.status = 'Done';
          addLog('[${idx + 1}/${selected.length}] $message — ${item.name}');
        }
      } catch (e) {
        item.status = 'Failed';
        addLog('ERROR: ${item.name}: ${_errorText(e)}');
      }
      progress = ((idx + 1) / selected.length) * 100;
      notifyListeners();
    }
    addLog(strings.get('TransferFinished'));
  });

  Future<void> connectReceiverInternal() async {
    addLog(strings.get('ConnectingReceiver'));
    final c = await _connectGarmin('receiver', receiverEmail, receiverPassword);
    receiver = c;
    addLog(
      strings.f('ReceiverConnected', [
        c.userName != null && c.userName!.isNotEmpty
            ? strings.f('ReceiverConnectedAs', [c.userName])
            : '',
      ]),
    );
    await _save();
    notifyListeners();
  }

  /// File name + bytes for saving [item]: FIT bytes for activities (read
  /// from the local file for disk items), JSON for workout definitions.
  Future<({String fileName, Uint8List bytes})> _selectedFileContent(
    TrainingItem item,
  ) async {
    if (item.isDisk) {
      final path = item.localPath;
      if (path != null) {
        return (
          fileName: p.basename(path),
          bytes: await File(path).readAsBytes(),
        );
      }
      if (item.diskBytes != null) {
        return (fileName: item.name, bytes: item.diskBytes!);
      }
      return (fileName: '${item.id}.fit', bytes: Uint8List(0));
    }
    if (item.kind == TrainingKind.activity) {
      return (
        fileName: '${item.id}.fit',
        bytes: await _itemBytes.load(donor, item),
      );
    }
    final workout = await donor!.getWorkout(item.id);
    return (
      fileName: '${item.id}-workout.json',
      bytes: Uint8List.fromList(utf8.encode(jsonEncode(workout))),
    );
  }

  void _logSaved(TrainingItem item, String where) {
    item.status = 'Done';
    addLog(
      strings.f(
        item.kind == TrainingKind.activity ? 'SavedFile' : 'WorkoutJsonSaved',
        [item.name, where],
      ),
    );
  }

  /// Downloads selected Garmin activities / workout definitions to [directory].
  /// Disk items are reported as already on disk.
  Future<void> saveSelectedToDisk(String directory) => _run(() async {
    final selected = items.where((i) => i.isSelected).toList();
    if (selected.isEmpty) {
      addLog(strings.get('SelectAtLeastOne'));
      return;
    }
    for (final item in selected) {
      try {
        if (item.isDisk) {
          addLog(strings.f('SavedFile', [item.name, item.localPath ?? '']));
          continue;
        }
        final content = await _selectedFileContent(item);
        final path = p.join(directory, content.fileName);
        await File(path).writeAsBytes(content.bytes, flush: true);
        _logSaved(item, path);
      } catch (e) {
        item.status = 'Failed';
        addLog('ERROR: ${item.name}: ${_errorText(e)}');
      }
      notifyListeners();
    }
  });

  /// Mobile variant of [saveSelectedToDisk]: there is no writable directory
  /// path on Android/iOS, so the caller saves each file via the system save
  /// dialog ([saveOne] returns where it went, or null when cancelled — which
  /// stops the loop). Disk items are exported as copies here.
  Future<void> saveSelectedWithPicker(
    Future<String?> Function(String fileName, Uint8List bytes) saveOne,
  ) => _run(() async {
    final selected = items.where((i) => i.isSelected).toList();
    if (selected.isEmpty) {
      addLog(strings.get('SelectAtLeastOne'));
      return;
    }
    for (final item in selected) {
      try {
        final content = await _selectedFileContent(item);
        final where = await saveOne(content.fileName, content.bytes);
        if (where == null) break; // User cancelled the save dialog.
        _logSaved(item, where);
      } catch (e) {
        item.status = 'Failed';
        addLog('ERROR: ${item.name}: ${_errorText(e)}');
      }
      notifyListeners();
    }
  });

  /// Controls helpers for text fields.
  void updateField(void Function() change, {bool autosave = true}) {
    change();
    notifyListeners();
    if (autosave && settings.saveCredentials) {
      // Fire-and-forget autosave like the original app.
      _save();
    }
  }
}
