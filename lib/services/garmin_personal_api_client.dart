import 'dart:convert';
import 'dart:typed_data';

import '../models/training_item.dart';
import 'garmin_connect_client.dart' show GarminException;
import 'http_util.dart';
import 'training_source.dart';
import 'zip_file_helper.dart';

/// Garmin's official, read-only Personal API (personal "GCDC_..." API key).
/// Used for the sender/donor side. It cannot upload anything.
class GarminPersonalApiClient implements ITrainingSource {
  GarminPersonalApiClient({GarminHttp? http}) : _http = http ?? GarminHttp();

  static const _baseUrl = 'https://personal.connectapi.garmin.com';
  static const _tokenPath =
      '/personalapitoken-service/personal-api/personal-api-key/token';

  final GarminHttp _http;
  String? _bearerToken;
  DateTime? _expiresAt;
  String? _userName;

  @override
  String get displayName => 'Garmin Personal API (official, read-only)';
  @override
  String? get userName => _userName;
  @override
  bool get supportsWorkouts => false;

  void close() => _http.close();

  Future<void> connect(String apiKey) async {
    if (apiKey.trim().isEmpty) {
      throw GarminException(
        'Enter the Garmin Personal API key (starts with GCDC_).',
      );
    }
    final response = await _http.post(
      Uri.parse('$_baseUrl$_tokenPath'),
      headers: {
        'Authorization': 'ApiKey ${apiKey.trim()}',
        'Accept': '*/*',
        'User-Agent': 'GarminTransfer/2.0',
      },
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Personal API key rejected (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    _bearerToken = response.body.trim().replaceAll('"', '');
    _expiresAt =
        _readJwtExpiration(_bearerToken!) ??
        DateTime.now().toUtc().add(const Duration(hours: 23));
    _userName = null;
    try {
      final profile = await _getJson(
        '/userprofile-service/userprofile/settings',
      );
      _userName = _getString(profile, 'userName');
      if (_userName == null || _userName!.isEmpty)
        _userName = _getString(profile, 'displayName');
      if (_userName == null || _userName!.isEmpty)
        _userName = _getString(profile, 'fullName');
    } catch (_) {
      _userName = null;
    }
  }

  @override
  Future<List<TrainingItem>> listActivities(
    String? nameFilter,
    int limit,
  ) async {
    _ensureConnected();
    Map<String, dynamic> document;
    try {
      document = await _getJson(
        '/activitylist-service/activities/search/activities?start=0&limit=$limit${nameFilter != null && nameFilter.trim().isNotEmpty ? '&search=${Uri.encodeComponent(nameFilter.trim())}' : ''}',
        expectListRoot: true,
      );
    } catch (_) {
      document = await _getJson(
        '/activitylist-service/activities/search/activities?start=0&limit=$limit',
        expectListRoot: true,
      );
    }
    final items = <TrainingItem>[];
    final list = document['_list'] as List? ?? const [];
    for (final element in list) {
      if (element is! Map) continue;
      final item = _parseActivity(element);
      if (nameFilter != null &&
          nameFilter.trim().isNotEmpty &&
          !item.name.toLowerCase().contains(nameFilter.trim().toLowerCase())) {
        continue;
      }
      items.add(item);
    }
    return items;
  }

  @override
  Future<List<TrainingItem>> listWorkouts(String? nameFilter, int limit) {
    throw GarminException(
      "The official Personal API cannot list planned workouts. Choose 'Garmin Connect login' as the donor mode for workouts.",
    );
  }

  @override
  Future<Uint8List> downloadActivity(String activityId) async {
    _ensureConnected();
    final response = await _http.get(
      Uri.parse('$_baseUrl/download-service/files/activity/$activityId'),
      headers: {
        'Authorization': 'Bearer $_bearerToken',
        'Accept': 'application/zip, application/x-zip-compressed, application/octet-stream',
      },
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Could not download activity $activityId: ${response.statusCode}',
      );
    }
    return ZipFileHelper.extractFit(response.bodyBytes);
  }

  @override
  Future<Map<String, dynamic>> getWorkout(String workoutId) {
    throw GarminException(
      'Workouts are not available through the official Personal API.',
    );
  }

  void _ensureConnected() {
    if (_bearerToken == null)
      throw GarminException('Connect the donor account first.');
    if (_expiresAt != null && !DateTime.now().toUtc().isBefore(_expiresAt!)) {
      throw GarminException(
        'The Personal API token expired. Load the activities again.',
      );
    }
  }

  Future<Map<String, dynamic>> _getJson(
    String path, {
    bool expectListRoot = false,
  }) async {
    _ensureConnected();
    final response = await _http.get(
      Uri.parse('$_baseUrl$path'),
      headers: {
        'Authorization': 'Bearer $_bearerToken',
        'Accept': 'application/json',
      },
    );
    if (!response.isSuccess) {
      throw GarminException(
        'Personal API request failed (${response.statusCode}): ${shorten(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (expectListRoot) {
      if (decoded is List) return {'_list': decoded};
      return {'_list': <dynamic>[]};
    }
    if (decoded is Map<String, dynamic>) return decoded;
    throw GarminException('Personal API returned an unexpected response.');
  }

  static TrainingItem _parseActivity(Map element) {
    final type = element['activityType'] is Map
        ? _getString(element['activityType'] as Map, 'typeKey')
        : '';
    return TrainingItem(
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
  }

  static DateTime? _getDate(Map<dynamic, dynamic> e, String name) {
    final v = e[name];
    return v is String ? DateTime.tryParse(v)?.toLocal() : null;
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

  static DateTime? _readJwtExpiration(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length < 2) return null;
      var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final decoded = jsonDecode(utf8.decode(base64Decode(payload)));
      if (decoded is Map && decoded['exp'] is num) {
        return DateTime.fromMillisecondsSinceEpoch(
          (decoded['exp'] as num).toInt() * 1000,
          isUtc: true,
        );
      }
    } catch (_) {
      // Token will simply be treated as short-lived.
    }
    return null;
  }
}
