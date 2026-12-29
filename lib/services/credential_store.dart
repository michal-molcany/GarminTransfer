import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/app_settings.dart';

/// Stores settings in the app-support directory (settings.json).
/// Secrets go to the OS secure storage (macOS Keychain / Windows Credential
/// Manager) via flutter_secure_storage, the cross-platform replacement for
/// the original app's Windows DPAPI.
class CredentialStore {
  CredentialStore(this._storage);
  final FlutterSecureStorage _storage;

  static const _kSenderMode = 'sender.mode';
  static const _kSenderApiKey = 'sender.apiKey';
  static const _kSenderEmail = 'sender.email';
  static const _kSenderPassword = 'sender.password';
  static const _kReceiverEmail = 'receiver.email';
  static const _kReceiverPassword = 'receiver.password';

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'GarminTransfer'));
    dir.createSync(recursive: true);
    return dir;
  }

  Future<AppSettings> load() async {
    final settings = AppSettings();
    try {
      final file = File(p.join((await _dir()).path, 'settings.json'));
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        settings.nameFilter = json['nameFilter'] as String? ?? '';
        settings.dataType = json['dataType'] as String? ?? 'Activities';
        settings.language = json['language'] as String? ?? 'en';
        settings.saveCredentials = json['saveCredentials'] as bool? ?? true;
        settings.hrOffsetSeconds = json['hrOffsetSeconds'] as int? ?? 0;
        settings.sender.mode =
            json['senderMode'] as String? ?? 'PersonalApiKey';
      }
    } catch (_) {
      // Corrupt/missing settings: start with defaults.
    }
    try {
      settings.sender.apiKey = await _storage.read(key: _kSenderApiKey) ?? '';
      settings.sender.email = await _storage.read(key: _kSenderEmail) ?? '';
      settings.sender.password =
          await _storage.read(key: _kSenderPassword) ?? '';
      settings.receiver.email = await _storage.read(key: _kReceiverEmail) ?? '';
      settings.receiver.password =
          await _storage.read(key: _kReceiverPassword) ?? '';
    } catch (_) {
      // Secure storage unavailable (e.g. unsigned dev build): keep empties.
    }
    return settings;
  }

  Future<void> save(AppSettings settings) async {
    final file = File(p.join((await _dir()).path, 'settings.json'));
    await file.writeAsString(
      jsonEncode({
        'nameFilter': settings.nameFilter,
        'dataType': settings.dataType,
        'language': settings.language,
        'saveCredentials': settings.saveCredentials,
        'hrOffsetSeconds': settings.hrOffsetSeconds,
        'senderMode': settings.sender.mode,
      }),
    );
    try {
      await _storage.write(key: _kSenderMode, value: settings.sender.mode);
      if (settings.saveCredentials) {
        await _storage.write(
          key: _kSenderApiKey,
          value: settings.sender.apiKey,
        );
        await _storage.write(key: _kSenderEmail, value: settings.sender.email);
        await _storage.write(
          key: _kSenderPassword,
          value: settings.sender.password,
        );
        await _storage.write(
          key: _kReceiverEmail,
          value: settings.receiver.email,
        );
        await _storage.write(
          key: _kReceiverPassword,
          value: settings.receiver.password,
        );
      } else {
        await clearSecrets();
      }
    } catch (_) {
      // Secure storage unavailable: settings file (without secrets) still saved.
    }
  }

  Future<void> clearSecrets() async {
    for (final key in [
      _kSenderApiKey,
      _kSenderEmail,
      _kSenderPassword,
      _kReceiverEmail,
      _kReceiverPassword,
    ]) {
      try {
        await _storage.delete(key: key);
      } catch (_) {
        // ignore
      }
    }
  }

  /// Clears only one side's secrets (logout).
  Future<void> clearSideSecrets(bool senderSide) async {
    final keys = senderSide
        ? [_kSenderApiKey, _kSenderEmail, _kSenderPassword]
        : [_kReceiverEmail, _kReceiverPassword];
    for (final key in keys) {
      try {
        await _storage.delete(key: key);
      } catch (_) {
        // ignore
      }
    }
  }
}
