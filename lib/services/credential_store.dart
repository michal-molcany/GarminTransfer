import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/app_settings.dart';

/// Stores settings in the app-support directory (settings.json).
/// Secrets go to the OS secure storage (macOS Keychain / Windows Credential
/// Manager) via flutter_secure_storage, the cross-platform replacement for
/// the original app's Windows DPAPI.
///
/// Secure-storage writes are verified by reading them back. If secure
/// storage is unavailable — e.g. an unsigned macOS debug build, where
/// Keychain writes fail silently from the app's point of view — the secret
/// falls back to the local settings file so credentials still prefill on
/// the next launch, and [save] reports `false` so the UI can tell the user.
class CredentialStore {
  CredentialStore(this._storage, {Future<Directory> Function()? supportDir})
    : _supportDir = supportDir ?? getApplicationSupportDirectory;
  final FlutterSecureStorage _storage;
  final Future<Directory> Function() _supportDir;

  static const _kSenderMode = 'sender.mode';
  static const _kSenderApiKey = 'sender.apiKey';
  static const _kSenderEmail = 'sender.email';
  static const _kSenderPassword = 'sender.password';
  static const _kReceiverEmail = 'receiver.email';
  static const _kReceiverPassword = 'receiver.password';

  Map<String, dynamic> _settingsJson = {};
  final Map<String, String> _fallbackSecrets = {};
  bool _fallbackLoaded = false;

  /// Loads fallback secrets from the settings file on first use, so
  /// [loadOAuth1] also works on a store instance that never called [load].
  Future<void> _ensureFallbackLoaded() async {
    if (_fallbackLoaded) return;
    _fallbackLoaded = true;
    try {
      final file = File(p.join((await _dir()).path, 'settings.json'));
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final fallback = json['fallbackSecrets'];
        if (fallback is Map) {
          _fallbackSecrets.addEntries(
            fallback.entries.map((e) => MapEntry('${e.key}', '${e.value}')),
          );
        }
      }
    } catch (_) {
      // No readable settings file yet.
    }
  }

  Future<Directory> _dir() async {
    final base = await _supportDir();
    final dir = Directory(p.join(base.path, 'GarminTransfer'));
    dir.createSync(recursive: true);
    return dir;
  }

  Future<String?> _readSecret(String key) async {
    await _ensureFallbackLoaded();
    try {
      final value = await _storage.read(key: key);
      if (value != null && value.isNotEmpty) return value;
    } catch (_) {
      // fall through to the local fallback copy
    }
    return _fallbackSecrets[key];
  }

  /// Writes via secure storage and verifies by reading back.
  /// Returns true when the secret is really in secure storage.
  Future<bool> _writeSecret(String key, String value) async {
    if (value.isEmpty) {
      await _deleteSecret(key);
      return true;
    }
    try {
      await _storage.write(key: key, value: value);
      final readBack = await _storage.read(key: key);
      if (readBack == value) {
        _fallbackSecrets.remove(key);
        return true;
      }
    } catch (_) {
      // fall through to fallback
    }
    _fallbackSecrets[key] = value;
    return false;
  }

  Future<void> _deleteSecret(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // ignore
    }
    _fallbackSecrets.remove(key);
  }

  Future<void> _persistSettingsFile() async {
    final file = File(p.join((await _dir()).path, 'settings.json'));
    final json = Map<String, dynamic>.from(_settingsJson);
    if (_fallbackSecrets.isEmpty) {
      json.remove('fallbackSecrets');
    } else {
      json['fallbackSecrets'] = Map<String, String>.from(_fallbackSecrets);
    }
    await file.writeAsString(jsonEncode(json));
  }

  Future<AppSettings> load() async {
    final settings = AppSettings();
    try {
      final file = File(p.join((await _dir()).path, 'settings.json'));
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        _settingsJson = json;
        _fallbackLoaded = true;
        final fallback = json['fallbackSecrets'];
        if (fallback is Map) {
          _fallbackSecrets
            ..clear()
            ..addEntries(
              fallback.entries.map((e) => MapEntry('${e.key}', '${e.value}')),
            );
        }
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
    settings.sender.apiKey = await _readSecret(_kSenderApiKey) ?? '';
    settings.sender.email = await _readSecret(_kSenderEmail) ?? '';
    settings.sender.password = await _readSecret(_kSenderPassword) ?? '';
    settings.receiver.email = await _readSecret(_kReceiverEmail) ?? '';
    settings.receiver.password = await _readSecret(_kReceiverPassword) ?? '';
    if (settings.sender.mode.isEmpty) settings.sender.mode = 'PersonalApiKey';
    return settings;
  }

  /// Saves settings and (when enabled) secrets.
  /// Returns true only when every secret really landed in secure storage;
  /// false means at least one secret is in the local fallback file.
  Future<bool> save(AppSettings settings) async {
    _settingsJson = {
      'nameFilter': settings.nameFilter,
      'dataType': settings.dataType,
      'language': settings.language,
      'saveCredentials': settings.saveCredentials,
      'hrOffsetSeconds': settings.hrOffsetSeconds,
      'senderMode': settings.sender.mode,
    };

    var allSecure = true;
    Future<void> put(String key, String value) async {
      if (!await _writeSecret(key, value)) allSecure = false;
    }

    await put(_kSenderMode, settings.sender.mode);
    if (settings.saveCredentials) {
      await put(_kSenderApiKey, settings.sender.apiKey);
      await put(_kSenderEmail, settings.sender.email);
      await put(_kSenderPassword, settings.sender.password);
      await put(_kReceiverEmail, settings.receiver.email);
      await put(_kReceiverPassword, settings.receiver.password);
    } else {
      await clearSecrets(persist: false);
    }
    await _persistSettingsFile();
    return allSecure;
  }

  static String _oauthKey(String side, String field) => '$side.oauth1.$field';

  static const _oauthFields = ['token', 'secret', 'mfa'];

  /// Loads persisted OAuth 1.0 session tokens for [side] ('donor'/'receiver'),
  /// or null when no session was saved. Lets reconnects skip the SSO login
  /// that Garmin rate-limits (HTTP 429).
  Future<({String token, String secret, String? mfaToken})?> loadOAuth1(
    String side,
  ) async {
    final token = await _readSecret(_oauthKey(side, 'token'));
    final secret = await _readSecret(_oauthKey(side, 'secret'));
    if (token == null || token.isEmpty || secret == null || secret.isEmpty) {
      return null;
    }
    final mfa = await _readSecret(_oauthKey(side, 'mfa'));
    return (token: token, secret: secret, mfaToken: mfa);
  }

  /// Persists OAuth 1.0 session tokens for [side]; passing null clears them.
  Future<void> saveOAuth1(
    String side,
    ({String token, String secret, String? mfaToken})? tokens,
  ) async {
    if (tokens == null) {
      for (final field in _oauthFields) {
        await _deleteSecret(_oauthKey(side, field));
      }
    } else {
      await _writeSecret(_oauthKey(side, 'token'), tokens.token);
      await _writeSecret(_oauthKey(side, 'secret'), tokens.secret);
      final mfa = tokens.mfaToken;
      if (mfa != null && mfa.isNotEmpty) {
        await _writeSecret(_oauthKey(side, 'mfa'), mfa);
      } else {
        await _deleteSecret(_oauthKey(side, 'mfa'));
      }
    }
    try {
      await _persistSettingsFile();
    } catch (_) {
      // Best effort: non-secret settings file may not exist yet.
    }
  }

  Future<void> clearSecrets({bool persist = true}) async {
    for (final key in [
      _kSenderApiKey,
      _kSenderEmail,
      _kSenderPassword,
      _kReceiverEmail,
      _kReceiverPassword,
      for (final side in ['donor', 'receiver'])
        for (final field in _oauthFields) _oauthKey(side, field),
    ]) {
      await _deleteSecret(key);
    }
    if (persist) {
      try {
        await _persistSettingsFile();
      } catch (_) {
        // ignore
      }
    }
  }

  /// Clears only one side's secrets (logout), including its OAuth session.
  Future<void> clearSideSecrets(bool senderSide) async {
    final side = senderSide ? 'donor' : 'receiver';
    for (final key in [
      if (senderSide) ...[
        _kSenderApiKey,
        _kSenderEmail,
        _kSenderPassword,
      ] else ...[
        _kReceiverEmail,
        _kReceiverPassword,
      ],
      for (final field in _oauthFields) _oauthKey(side, field),
    ]) {
      await _deleteSecret(key);
    }
    try {
      await _persistSettingsFile();
    } catch (_) {
      // ignore
    }
  }
}

@visibleForTesting
class ThrowingSecureStorage extends FlutterSecureStorage {
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: '-34018', message: 'missing entitlement');
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: '-34018', message: 'missing entitlement');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: '-34018', message: 'missing entitlement');
  }
}
