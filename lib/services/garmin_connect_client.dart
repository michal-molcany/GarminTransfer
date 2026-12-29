import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/training_item.dart';
import 'http_util.dart';
import 'oauth1_signer.dart';
import 'training_source.dart';
import 'zip_file_helper.dart';

typedef MfaPrompt = Future<String> Function(String method);

class GarminException implements Exception {
  GarminException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Garmin Connect session client (port of the original C# client). Used for the
/// receiver (uploads) and, optionally, for the sender when planned workouts or
/// an official key are not available. The endpoints are the ones used by
/// Garmin's own web/mobile clients; they are not part of the official API.
class GarminConnectClient implements ITrainingSource, ITrainingSink {
  GarminConnectClient({
    GarminHttp? http,
    String displayName = 'Garmin Connect',
    (String, String)? consumer,
  }) : _http = http ?? GarminHttp(),
       _displayName = displayName,
       _consumerCache = consumer;

  static const _clientId = 'GCM_ANDROID_DARK';
  static const _serviceUrl =
      'https://mobile.integration.garmin.com/gcm/android';
  static const _ssoBase = 'https://sso.garmin.com';
  static const _connectBase = 'https://connectapi.garmin.com';
  static const _consumerUrl =
      'https://thegarth.s3.amazonaws.com/oauth_consumer.json';
  static const _fallbackConsumerKey = 'fc3e99d2-118c-44b8-8ae3-03370dde24c0';
  static const _fallbackConsumerSecret = 'E08WAR897WEy2knn7aFBrvegVAf0AFdWBBF';
  static const _browserUserAgent =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148';
  static const _apiUserAgent = 'GCM-iOS-5.22.1.4';
  static const _oauthUserAgent = 'com.garmin.android.apps.connectmobile';

  final GarminHttp _http;
  final String _displayName;

  ({String token, String secret, String? mfaToken})? _oauth1;
  String? _accessToken;
  DateTime? _accessTokenExpiresAt;
  String? _userName;
  (String, String)? _consumerCache;

  @override
  String get displayName => _displayName;
  @override
  bool get supportsWorkouts => true;
  @override
  String? get userName => _userName;

  void close() => _http.close();

  /// Persistable OAuth 1.0 session tokens (null until a login/restore succeeded).
  /// Restoring these avoids a fresh SSO login — Garmin rate-limits those
  /// aggressively (HTTP 429) after only a few attempts from one IP.
  ({String token, String secret, String? mfaToken})? get sessionTokens =>
      _oauth1;

  /// Tries to resume a previously persisted session without contacting SSO:
  /// exchanges the OAuth 1.0 token for an access token and verifies it
  /// against the social-profile endpoint. Returns false (caller should do a
  /// full login) when the stored token is missing, expired or revoked.
  Future<bool> tryRestoreSession(
    String token,
    String secret,
    String? mfaToken,
  ) async {
    _oauth1 = (token: token, secret: secret, mfaToken: mfaToken);
    try {
      await _exchangeForAccessToken(withAudience: false);
      final response = await _apiRequest(
        'GET',
        '/userprofile-service/socialProfile',
      );
      if (!response.isSuccess) return false;
      final decoded = jsonDecode(response.body);
      if (decoded is Map) _userName = _getString(decoded, 'userName');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> login(String email, String password, MfaPrompt mfaPrompt) async {
    if (email.trim().isEmpty || password.isEmpty) {
      throw GarminException('Enter the Garmin Connect email and password.');
    }
    final loginParameters =
        'clientId=$_clientId&locale=en-US&service=${Uri.encodeComponent(_serviceUrl)}';

    // Establish SSO cookies first.
    final page = await _http.get(
      Uri.parse('$_ssoBase/mobile/sso/en/sign-in?clientId=$_clientId'),
      headers: {..._ssoHeaders(), 'Sec-Fetch-Site': 'none'},
    );
    if (!page.isSuccess)
      throw GarminException('Garmin SSO page failed (${page.statusCode}).');

    final loginBody = jsonEncode({
      'username': email.trim(),
      'password': password,
      'rememberMe': false,
      'captchaToken': '',
    });
    final loginResponse = await _http.post(
      Uri.parse('$_ssoBase/mobile/api/login?$loginParameters'),
      headers: _ssoHeaders(),
      bodyBytes: utf8.encode(loginBody),
      contentType: 'application/json',
    );
    if (loginResponse.statusCode == 429) {
      throw GarminException(
        'Garmin is rate-limiting sign-in right now (HTTP 429). Wait a few minutes, then try again.',
      );
    }
    final root = _parseJson(loginResponse.body, 'Garmin Connect sign-in');
    final status = root['responseStatus'] is Map
        ? _getString(root['responseStatus'] as Map, 'type')
        : '';

    String ticket;
    if (status == 'SUCCESSFUL') {
      ticket = _getString(root, 'serviceTicketId');
    } else if (status == 'MFA_REQUIRED') {
      final info = root['customerMfaInfo'];
      final method = info is Map
          ? _getString(info, 'mfaLastMethodUsed', 'email')
          : 'email';
      final code = await mfaPrompt(method.isEmpty ? 'email' : method);
      ticket = await _verifyMfa(
        loginParameters,
        method.isEmpty ? 'email' : method,
        code,
      );
    } else {
      var message = root['responseStatus'] is Map
          ? _getString(root['responseStatus'] as Map, 'message')
          : '';
      if (message.isEmpty) message = shorten(loginResponse.body);
      throw GarminException(
        'Garmin Connect sign-in failed ($status): $message',
      );
    }
    if (ticket.isEmpty)
      throw GarminException('Garmin did not return a service ticket.');

    // Best-effort: sets the load-balancer cookie for the backend API.
    try {
      await _http.get(
        Uri.parse('$_ssoBase/portal/sso/embed'),
        headers: {
          ..._ssoHeaders(),
          'Sec-Fetch-Site': 'same-origin',
          'Referer': '$_ssoBase/mobile/sso/en/sign-in?clientId=$_clientId',
        },
      );
    } catch (_) {
      // Not required for login to work.
    }

    await _exchangeTicket(ticket);
    await _loadUserName();
  }

  @override
  Future<List<TrainingItem>> listActivities(
    String? nameFilter,
    int limit,
  ) async {
    var query = '?start=0&limit=$limit&sortBy=startLocal&sortOrder=DESC';
    if (nameFilter != null && nameFilter.trim().isNotEmpty) {
      query += '&search=${Uri.encodeComponent(nameFilter.trim())}';
    }
    final response = await _apiRequest(
      'GET',
      '/activitylist-service/activities/search/activities$query',
    );
    if (!response.isSuccess)
      throw GarminException(
        'Could not list activities: ${shorten(response.body)}',
      );
    final decoded = jsonDecode(response.body);
    final result = <TrainingItem>[];
    if (decoded is! List) return result;
    for (final element in decoded) {
      if (element is! Map) continue;
      final type = element['activityType'] is Map
          ? _getString(element['activityType'] as Map, 'typeKey')
          : '';
      final item = TrainingItem(
        id: _getString(element, 'activityId'),
        name: _getString(element, 'activityName', '(unnamed activity)'),
        type: type,
        kind: TrainingKind.activity,
        startTime:
            _getDate(element, 'startTimeLocal') ??
            _getDate(element, 'startTimeGMT'),
        durationSeconds: _getDouble(element, 'duration'),
        distanceMeters: _getDouble(element, 'distance'),
      );
      if (nameFilter != null &&
          nameFilter.trim().isNotEmpty &&
          !item.name.toLowerCase().contains(nameFilter.trim().toLowerCase())) {
        continue;
      }
      result.add(item);
    }
    return result;
  }

  @override
  Future<List<TrainingItem>> listWorkouts(String? nameFilter, int limit) async {
    final response = await _apiRequest(
      'GET',
      '/workout-service/workouts?start=0&limit=$limit',
    );
    if (!response.isSuccess)
      throw GarminException(
        'Could not list workouts: ${shorten(response.body)}',
      );
    final decoded = jsonDecode(response.body);
    final result = <TrainingItem>[];
    if (decoded is! List) return result;
    for (final element in decoded) {
      if (element is! Map) continue;
      final sport = element['sportType'] is Map
          ? _getString(element['sportType'] as Map, 'sportTypeKey')
          : '';
      final item = TrainingItem(
        id: _getString(element, 'workoutId'),
        name: _getString(element, 'workoutName', '(unnamed workout)'),
        type: sport,
        kind: TrainingKind.workout,
        durationSeconds: _getDouble(element, 'estimatedDurationInSecs'),
        distanceMeters: _getDouble(element, 'estimatedDistanceInMeters'),
      );
      if (nameFilter != null &&
          nameFilter.trim().isNotEmpty &&
          !item.name.toLowerCase().contains(nameFilter.trim().toLowerCase())) {
        continue;
      }
      result.add(item);
    }
    return result;
  }

  @override
  Future<Uint8List> downloadActivity(String activityId) async {
    final response = await _apiRequest(
      'GET',
      '/download-service/files/activity/$activityId',
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Could not download activity $activityId: ${response.statusCode}',
      );
    }
    return ZipFileHelper.extractFit(response.bodyBytes);
  }

  @override
  Future<Map<String, dynamic>> getWorkout(String workoutId) async {
    final response = await _apiRequest(
      'GET',
      '/workout-service/workout/$workoutId',
    );
    if (!response.isSuccess)
      throw GarminException(
        'Could not download workout $workoutId: ${shorten(response.body)}',
      );
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>)
      throw GarminException('Unexpected workout payload for $workoutId.');
    return decoded;
  }

  @override
  Future<String> uploadActivity(String fileName, Uint8List fitBytes) async {
    final response = await _apiRequest(
      'POST',
      '/upload-service/upload',
      contentFactory: () => _multipartBody(fileName, fitBytes),
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Activity upload failed (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final id = _getString(decoded, 'activityId');
        return id.isEmpty ? 'Uploaded' : 'Uploaded as activity #$id';
      }
    } catch (_) {
      // fall through
    }
    return 'Uploaded';
  }

  ({Uint8List bytes, String contentType}) _multipartBody(
    String fileName,
    Uint8List fitBytes,
  ) {
    final boundary =
        '----GarminTransferBoundary${DateTime.now().microsecondsSinceEpoch}';
    final builder = BytesBuilder(copy: false);
    builder.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$fileName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    builder.add(fitBytes);
    builder.add(utf8.encode('\r\n--$boundary--\r\n'));
    return (
      bytes: builder.toBytes(),
      contentType: 'multipart/form-data; boundary=$boundary',
    );
  }

  @override
  Future<String> uploadWorkout(Map<String, dynamic> workout) async {
    final node = jsonDecode(jsonEncode(workout)) as Map<String, dynamic>;
    for (final field in const [
      'workoutId',
      'workoutUuid',
      'createdDate',
      'updateDate',
      'ownerId',
      'ownerDisplayName',
      'sourceId',
      'workoutSourceId',
      'sourceType',
    ]) {
      node.remove(field);
    }
    ensureEstimatedDuration(node);
    final json = jsonEncode(node);
    final response = await _apiRequest(
      'POST',
      '/workout-service/workout',
      contentFactory: () =>
          (bytes: utf8.encode(json), contentType: 'application/json'),
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Workout upload failed (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final id = _getString(decoded, 'workoutId');
        return id.isEmpty ? 'Uploaded' : 'Uploaded as workout #$id';
      }
    } catch (_) {
      // fall through
    }
    return 'Uploaded';
  }

  // ---------- workout upload helpers (static, unit-tested) ----------

  /// Garmin requires estimatedDurationInSecs on POST; some source workouts have
  /// it null (distance/rep-based plans), which otherwise fails with HTTP 400
  /// "Estimated Duration cannot be Null".
  static void ensureEstimatedDuration(Map<String, dynamic> node) {
    final existing = _readNumber(node['estimatedDurationInSecs']);
    final seconds = (existing != null && existing > 0)
        ? existing
        : _estimateWorkoutSeconds(node['workoutSegments']);
    node['estimatedDurationInSecs'] = seconds.round();
  }

  static double _estimateWorkoutSeconds(dynamic segments) {
    if (segments is! List) return 0;
    var total = 0.0;
    for (final segment in segments) {
      total += _estimateStepSeconds(segment);
    }
    return total;
  }

  static double _estimateStepSeconds(dynamic stepNode) {
    if (stepNode is! Map) return 0;
    final step = stepNode.cast<String, dynamic>();
    if (step['workoutSteps'] is List) {
      var childSeconds = 0.0;
      for (final child in step['workoutSteps'] as List) {
        childSeconds += _estimateStepSeconds(child);
      }
      final iterations = _readNumber(step['numberOfIterations']) ?? 1;
      final isRepeat = (_readString(step['type']) ?? '').toLowerCase().contains(
        'repeat',
      );
      return isRepeat
          ? childSeconds * (iterations > 1 ? iterations : 1)
          : childSeconds;
    }
    final endCondition = step['endCondition'];
    final conditionKey = endCondition is Map
        ? (_readString(endCondition['conditionTypeKey']) ?? '')
        : '';
    final value = _readNumber(step['endConditionValue']) ?? 0;
    final keyLower = conditionKey.toLowerCase();
    if (keyLower.contains('time')) return value;
    if (keyLower.contains('distance'))
      return _estimateDistanceSeconds(step, value);
    final duration = step['duration'];
    if (duration is Map) {
      final amount = _readNumber(duration['value']) ?? 0;
      final unit = (_readString(duration['unit']) ?? '').toLowerCase();
      if (unit.contains('minute')) return amount * 60;
      if (unit.contains('second')) return amount;
    }
    return 0;
  }

  static double _estimateDistanceSeconds(
    Map<String, dynamic> step,
    double distanceMeters,
  ) {
    final low = _readNumber(step['targetValueOne']);
    final high = _readNumber(step['targetValueTwo']);
    double? pace;
    if (low == null && high == null) {
      pace = null;
    } else if (low == null) {
      pace = high;
    } else if (high == null) {
      pace = low;
    } else {
      pace = (low + high) / 2;
    }
    final targetType = step['targetType'];
    final key = targetType is Map
        ? (_readString(targetType['workoutTargetTypeKey']) ?? '')
        : '';
    final isPaceOrSpeed =
        key.toLowerCase().contains('pace') ||
        key.toLowerCase().contains('speed');
    if (!isPaceOrSpeed || pace == null || pace <= 0 || distanceMeters <= 0)
      return 0;
    return distanceMeters / pace;
  }

  static double? _readNumber(dynamic node) =>
      node is num ? node.toDouble() : null;
  static String? _readString(dynamic node) => node is String ? node : null;

  // ---------- authentication helpers ----------

  Future<String> _verifyMfa(
    String loginParameters,
    String method,
    String code,
  ) async {
    final body = jsonEncode({
      'mfaMethod': method,
      'mfaVerificationCode': code.trim(),
      'rememberMyBrowser': false,
      'reconsentList': <dynamic>[],
      'mfaSetup': false,
    });
    final response = await _http.post(
      Uri.parse('$_ssoBase/mobile/api/mfa/verifyCode?$loginParameters'),
      headers: _ssoHeaders(),
      bodyBytes: utf8.encode(body),
      contentType: 'application/json',
    );
    if (response.statusCode == 429) {
      throw GarminException(
        'Garmin is rate-limiting verification right now (HTTP 429). Wait a few minutes, then try again.',
      );
    }
    final root = _parseJson(response.body, 'MFA verification');
    final statusObj = root['responseStatus'];
    final type = statusObj is Map ? _getString(statusObj, 'type') : '';
    if (type != 'SUCCESSFUL') {
      final message = statusObj is Map
          ? _getString(statusObj, 'message', 'MFA verification failed.')
          : 'MFA verification failed.';
      throw GarminException(message);
    }
    return _getString(root, 'serviceTicketId');
  }

  Future<void> _exchangeTicket(String ticket) async {
    final url =
        '$_connectBase/oauth-service/oauth/preauthorized'
        '?ticket=${Uri.encodeComponent(ticket)}'
        '&login-url=${Uri.encodeComponent(_serviceUrl)}'
        '&accepts-mfa-tokens=true';
    final consumer = await _getOAuthConsumer();
    final response = await _http.get(
      Uri.parse(url),
      headers: {
        'Authorization': OAuth1Signer.authorizationHeader(
          'GET',
          url,
          consumer.$1,
          consumer.$2,
          null,
          null,
        ),
        'User-Agent': _oauthUserAgent,
      },
    );
    if (!response.isSuccess) {
      throw GarminException(
        'OAuth ticket exchange failed (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    final values = _parseForm(response.body);
    final token = values['oauth_token'];
    final secret = values['oauth_token_secret'];
    if (token == null || secret == null || token.isEmpty || secret.isEmpty) {
      throw GarminException('Garmin did not return OAuth 1.0 tokens.');
    }
    _oauth1 = (token: token, secret: secret, mfaToken: values['mfa_token']);
    await _exchangeForAccessToken(withAudience: true);
  }

  Future<void> _exchangeForAccessToken({required bool withAudience}) async {
    final oauth1 = _oauth1;
    if (oauth1 == null) throw GarminException('Connect the account first.');
    const url = '$_connectBase/oauth-service/oauth/exchange/user/2.0';
    final bodyParameters = <MapEntry<String, String>>[];
    if (withAudience)
      bodyParameters.add(
        const MapEntry('audience', 'GARMIN_CONNECT_MOBILE_ANDROID_DI'),
      );
    if (oauth1.mfaToken != null && oauth1.mfaToken!.isNotEmpty) {
      bodyParameters.add(MapEntry('mfa_token', oauth1.mfaToken!));
    }
    final consumer = await _getOAuthConsumer();
    final body = bodyParameters
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    final response = await _http.post(
      Uri.parse(url),
      headers: {
        'Authorization': OAuth1Signer.authorizationHeader(
          'POST',
          url,
          consumer.$1,
          consumer.$2,
          oauth1.token,
          oauth1.secret,
          bodyParameters: bodyParameters,
        ),
        'User-Agent': _oauthUserAgent,
      },
      bodyBytes: utf8.encode(body),
      contentType: 'application/x-www-form-urlencoded',
    );
    if (!response.isSuccess) {
      throw GarminException(
        'OAuth access token exchange failed (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    final root = _parseJson(response.body, 'OAuth access token exchange');
    _accessToken = _getString(root, 'access_token');
    if (_accessToken == null || _accessToken!.isEmpty) {
      throw GarminException('Garmin did not return an access token.');
    }
    final expiresIn = _getDouble(root, 'expires_in') ?? 3600;
    final safeSeconds = expiresIn - 60 < 60 ? 60 : expiresIn - 60;
    _accessTokenExpiresAt = DateTime.now().toUtc().add(
      Duration(seconds: safeSeconds.round()),
    );
  }

  Future<void> _ensureValidToken() async {
    if (_accessToken != null &&
        _accessTokenExpiresAt != null &&
        DateTime.now().toUtc().isBefore(_accessTokenExpiresAt!)) {
      return;
    }
    await _exchangeForAccessToken(withAudience: false);
  }

  Future<HttpResult> _apiRequest(
    String method,
    String path, {
    ({Uint8List bytes, String contentType}) Function()? contentFactory,
    bool allowRetry = true,
  }) async {
    await _ensureValidToken();
    final content = contentFactory?.call();
    final response = await _http.send(
      method,
      Uri.parse('$_connectBase$path'),
      headers: {
        'Authorization': 'Bearer $_accessToken',
        'User-Agent': _apiUserAgent,
      },
      bodyBytes: content?.bytes,
      contentType: content?.contentType,
    );
    if (response.statusCode == 401 && allowRetry) {
      await _exchangeForAccessToken(withAudience: false);
      return _apiRequest(
        method,
        path,
        contentFactory: contentFactory,
        allowRetry: false,
      );
    }
    return response;
  }

  Future<void> _loadUserName() async {
    try {
      final response = await _apiRequest(
        'GET',
        '/userprofile-service/socialProfile',
      );
      if (!response.isSuccess) return;
      final decoded = jsonDecode(response.body);
      if (decoded is Map) _userName = _getString(decoded, 'userName');
    } catch (_) {
      _userName = null;
    }
  }

  Future<(String, String)> _getOAuthConsumer() async {
    final cached = _consumerCache;
    if (cached != null) return cached;
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      try {
        final request = await client
            .getUrl(Uri.parse(_consumerUrl))
            .timeout(const Duration(seconds: 15));
        final response = await request.close().timeout(
          const Duration(seconds: 15),
        );
        final text = await utf8.decoder.bind(response).join();
        if (response.statusCode == 200) {
          final decoded = jsonDecode(text);
          if (decoded is Map) {
            final key = _getString(decoded, 'consumer_key');
            final secret = _getString(decoded, 'consumer_secret');
            if (key.isNotEmpty && secret.isNotEmpty) {
              _consumerCache = (key, secret);
              return _consumerCache!;
            }
          }
        }
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      // Fall through to bundled values.
    }
    return (_fallbackConsumerKey, _fallbackConsumerSecret);
  }

  Map<String, String> _ssoHeaders() => {
    'User-Agent': _browserUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
    'Sec-Fetch-Mode': 'navigate',
    'Sec-Fetch-Dest': 'document',
  };

  static Map<String, dynamic> _parseJson(String body, String context) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      throw GarminException(
        '$context returned an unexpected response: ${shorten(body)}',
      );
    } on FormatException {
      throw GarminException(
        '$context returned an unexpected response: ${shorten(body)}',
      );
    }
  }

  static Map<String, String> _parseForm(String body) {
    final result = <String, String>{};
    for (final part in body.split('&').where((s) => s.isNotEmpty)) {
      final index = part.indexOf('=');
      if (index < 0) continue;
      result[Uri.decodeComponent(part.substring(0, index))] =
          Uri.decodeComponent(part.substring(index + 1));
    }
    return result;
  }

  static DateTime? _getDate(Map<dynamic, dynamic> e, String name) {
    final v = e[name];
    if (v is String) {
      final parsed = DateTime.tryParse(v);
      if (parsed != null) return parsed.toLocal();
    }
    return null;
  }

  static double? _getDouble(Map<dynamic, dynamic> e, String name) {
    final v = e[name];
    return v is num ? v.toDouble() : null;
  }

  static String _getString(
    Map<dynamic, dynamic> e,
    String name, [
    String fallback = '',
  ]) {
    final v = e[name];
    if (v is String) return v;
    if (v is num) return v.toString();
    return fallback;
  }
}
