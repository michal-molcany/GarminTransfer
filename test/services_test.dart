import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garmin_transfer/l10n/strings.dart';
import 'package:garmin_transfer/models/app_settings.dart';
import 'package:garmin_transfer/models/training_item.dart';
import 'package:garmin_transfer/services/credential_store.dart';
import 'package:garmin_transfer/services/garmin_connect_client.dart';
import 'package:garmin_transfer/services/http_util.dart';
import 'package:garmin_transfer/services/oauth1_signer.dart';
import 'package:garmin_transfer/services/zip_file_helper.dart';
import 'package:garmin_transfer/state/app_state.dart';
import 'package:garmin_transfer/version.dart';

/// Fake HTTP layer: answers the OAuth token exchange and social profile,
/// so session-restore tests never touch the real SSO endpoint.
class _FakeGarminHttp extends GarminHttp {
  _FakeGarminHttp(this.exchangeStatus);
  final int exchangeStatus;
  int ssoLoginHits = 0;

  @override
  Future<HttpResult> send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? bodyBytes,
    String? contentType,
  }) async {
    if (uri.toString().contains('/sso/') ||
        uri.toString().contains('sign-in')) {
      ssoLoginHits++;
    }
    if (uri.path.contains('/oauth-service/oauth/exchange')) {
      final ok = exchangeStatus == 200;
      return HttpResult(
        exchangeStatus,
        Uint8List.fromList(
          utf8.encode(
            ok
                ? jsonEncode({'access_token': 'tok', 'expires_in': 3600})
                : 'denied',
          ),
        ),
      );
    }
    return HttpResult(
      200,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'userName': 'tester@example.com'})),
      ),
    );
  }
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = {};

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
  }) async => values[key] = value ?? '';

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values.remove(key);
}

void main() {
  group('OAuth1Signer', () {
    test('deterministic with fixed nonce/timestamp and contains signature', () {
      String header() => OAuth1Signer.authorizationHeader(
        'GET',
        'https://connectapi.garmin.com/oauth-service/oauth/preauthorized?ticket=abc&login-url=https%3A%2F%2Fx%2Fy',
        'consumer-key',
        'consumer-secret',
        null,
        null,
        nonce: 'abc123',
        timestamp: '1700000000',
      );
      final h1 = header();
      expect(h1, header());
      expect(h1, startsWith('OAuth '));
      expect(h1, contains('oauth_consumer_key="consumer-key"'));
      expect(h1, contains('oauth_nonce="abc123"'));
      expect(h1, contains('oauth_signature='));
    });
  });

  group('GarminConnectClient session restore (avoids SSO login / 429)', () {
    test('valid saved OAuth token restores session without SSO', () async {
      final http = _FakeGarminHttp(200);
      final client = GarminConnectClient(
        http: http,
        consumer: ('key', 'secret'),
      );
      final restored = await client.tryRestoreSession(
        'saved-token',
        'saved-secret',
        'mfa123',
      );
      expect(restored, isTrue);
      expect(client.userName, 'tester@example.com');
      expect(client.sessionTokens?.token, 'saved-token');
      expect(http.ssoLoginHits, 0);
    });

    test(
      'rejected saved token reports failure so caller falls back to login',
      () async {
        final http = _FakeGarminHttp(401);
        final client = GarminConnectClient(
          http: http,
          consumer: ('key', 'secret'),
        );
        final restored = await client.tryRestoreSession(
          'stale',
          'secret',
          null,
        );
        expect(restored, isFalse);
        expect(http.ssoLoginHits, 0);
      },
    );
  });

  group('GarminConnectClient.ensureEstimatedDuration', () {
    test('keeps a valid duration', () {
      final node = <String, dynamic>{
        'estimatedDurationInSecs': 600,
        'workoutSegments': [],
      };
      GarminConnectClient.ensureEstimatedDuration(node);
      expect(node['estimatedDurationInSecs'], 600);
    });

    test('derives duration from timed steps and repeats when null', () {
      final node = <String, dynamic>{
        'estimatedDurationInSecs': null,
        'workoutSegments': [
          {
            'workoutSteps': [
              {
                'type': 'Repeat',
                'numberOfIterations': 3,
                'workoutSteps': [
                  {
                    'endCondition': {'conditionTypeKey': 'time'},
                    'endConditionValue': 60,
                  },
                  {
                    'endCondition': {'conditionTypeKey': 'lap.button'},
                    'endConditionValue': 0,
                  },
                ],
              },
              {
                'endCondition': {'conditionTypeKey': 'time'},
                'endConditionValue': 120,
              },
            ],
          },
        ],
      };
      GarminConnectClient.ensureEstimatedDuration(node);
      // 3 * 60 + 120 = 300
      expect(node['estimatedDurationInSecs'], 300);
    });

    test('falls back to 0 for rep-based workout', () {
      final node = <String, dynamic>{
        'estimatedDurationInSecs': null,
        'workoutSegments': [
          {
            'workoutSteps': [
              {
                'endCondition': {'conditionTypeKey': 'rep'},
                'endConditionValue': 10,
              },
            ],
          },
        ],
      };
      GarminConnectClient.ensureEstimatedDuration(node);
      expect(node['estimatedDurationInSecs'], 0);
    });
  });

  group('ZipFileHelper', () {
    test('extracts FIT from zip and passes raw FIT through', () {
      final fitBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      final archive = Archive()
        ..addFile(ArchiveFile('activity.fit', fitBytes.length, fitBytes));
      final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive));
      expect(ZipFileHelper.extractFit(zipBytes), fitBytes);
      expect(ZipFileHelper.extractFit(fitBytes), fitBytes);
    });
  });

  group('version', () {
    test('kAppVersion matches pubspec.yaml version', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
        r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(
        match,
        isNotNull,
        reason: 'pubspec.yaml must have version: X.Y.Z+build',
      );
      expect(
        kAppVersion,
        match!.group(1),
        reason: 'Bump pubspec.yaml and lib/version.dart together after every change',
      );
    });
  });

  group('CredentialStore prefills after save', () {
    late Directory tmpDir;
    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('gt_cred_test');
    });
    tearDown(() async {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    AppSettings settingsWithCreds() {
      final s = AppSettings();
      s.sender.mode = 'ConnectLogin';
      s.sender.email = 'a@b.c';
      s.sender.password = 'secret-pw';
      s.receiver.email = 'r@b.c';
      s.receiver.password = 'recv-pw';
      s.saveCredentials = true;
      return s;
    }

    test('broken secure storage: save reports false but load still prefills via fallback', () async {
      final store = CredentialStore(
        ThrowingSecureStorage(),
        supportDir: () async => tmpDir,
      );
      final ok = await store.save(settingsWithCreds());
      expect(ok, isFalse);

      final reloaded = await CredentialStore(
        ThrowingSecureStorage(),
        supportDir: () async => tmpDir,
      ).load();
      expect(reloaded.sender.email, 'a@b.c');
      expect(reloaded.sender.password, 'secret-pw');
      expect(reloaded.receiver.email, 'r@b.c');
      expect(reloaded.sender.mode, 'ConnectLogin');
    });

    test('working secure storage: save reports true and secrets stay out of the file', () async {
      final secure = _MemorySecureStorage();
      final store = CredentialStore(secure, supportDir: () async => tmpDir);
      final ok = await store.save(settingsWithCreds());
      expect(ok, isTrue);
      expect(secure.values['sender.email'], 'a@b.c');

      final fileText = File('${tmpDir.path}/GarminTransfer/settings.json')
          .readAsStringSync();
      expect(fileText, isNot(contains('secret-pw')));

      final reloaded = await CredentialStore(
        secure,
        supportDir: () async => tmpDir,
      ).load();
      expect(reloaded.sender.email, 'a@b.c');
      expect(reloaded.sender.password, 'secret-pw');
    });

    test(
      'OAuth session tokens survive via fallback when secure storage is broken',
      () async {
        final store = CredentialStore(
          ThrowingSecureStorage(),
          supportDir: () async => tmpDir,
        );
        await store.saveOAuth1('donor', (
          token: 'tok',
          secret: 'sec',
          mfaToken: 'mfa',
        ));
        final loaded = await CredentialStore(
          ThrowingSecureStorage(),
          supportDir: () async => tmpDir,
        ).loadOAuth1('donor');
        expect(loaded?.token, 'tok');
        expect(loaded?.secret, 'sec');
        expect(loaded?.mfaToken, 'mfa');
      },
    );
  });

  group('localization parity', () {
    test('cs and sk contain every en key', () {
      final en = kStrings['en']!.keys.toSet();
      expect(kStrings['cs']!.keys.toSet(), containsAll(en));
      expect(kStrings['sk']!.keys.toSet(), containsAll(en));
    });
  });

  group('merge pair selection rules', () {
    late AppState state;
    late TrainingItem a, b, c;

    setUp(() {
      state = AppState(CredentialStore(const FlutterSecureStorage()));
      a = TrainingItem(id: 'a', kind: TrainingKind.activity, name: 'A');
      b = TrainingItem(id: 'b', kind: TrainingKind.activity, name: 'B');
      c = TrainingItem(id: 'c', kind: TrainingKind.activity, name: 'C');
      state.items.addAll([a, b, c]);
    });

    test(
      'primary and donor are distinct slots; same item cannot fill both',
      () {
        state.setPairPrimary(a);
        state.setPairDonor(b);
        expect(state.pairPrimary, a);
        expect(state.pairDonor, b);
        expect(state.pairComplete, isTrue);

        // Marking A as donor replaces it out of the primary slot.
        state.setPairDonor(a);
        expect(state.pairPrimary, isNull);
        expect(state.pairDonor, a);
      },
    );

    test(
      'in pair mode normal selection is locked (only the pair transfers)',
      () {
        state.setPairPrimary(a);
        state.setPairDonor(b);
        state.toggleSelected(c, true);
        expect(c.isSelected, isFalse);
        state.selectAll(true);
        expect(state.items.every((i) => !i.isSelected), isTrue);

        state.clearPair();
        state.selectAll(true);
        expect(state.items.every((i) => i.isSelected), isTrue);
      },
    );

    test('donor mode toggle works in both directions (Connect login bug)', () {
      expect(state.usePersonalKey, isTrue);
      state.usePersonalKey = false; // tap "Connect login" segment
      expect(state.useConnectLogin, isTrue);
      expect(state.settings.sender.mode, 'ConnectLogin');
      state.usePersonalKey = true; // tap "Personal API key" segment
      expect(state.usePersonalKey, isTrue);
      expect(state.settings.sender.mode, 'PersonalApiKey');
    });

    test('workouts cannot be pair members', () {
      final w = TrainingItem(id: 'w', kind: TrainingKind.workout, name: 'W');
      state.setPairPrimary(w);
      expect(state.pairPrimary, isNull);
    });
  });
}
