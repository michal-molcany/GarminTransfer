import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class HttpResult {
  HttpResult(this.statusCode, this.bodyBytes, this.headers);
  final int statusCode;
  final Uint8List bodyBytes;
  final HttpHeaders headers;
  String get body => utf8.decode(bodyBytes, allowMalformed: true);
  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Minimal desktop HTTP client with a cookie jar (needed for Garmin SSO),
/// mirroring the cookie-aware HttpClientHandler of the original WPF app.
class GarminHttp {
  GarminHttp({this.timeout = const Duration(seconds: 90)}) {
    _client = HttpClient()..connectionTimeout = timeout;
    _client.userAgent = null;
  }

  final Duration timeout;
  late final HttpClient _client;
  final Map<String, String> _cookies = {};

  void close() => _client.close(force: true);

  Future<HttpResult> send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? bodyBytes,
    String? contentType,
  }) async {
    final request = await _client.openUrl(method, uri).timeout(timeout);
    request.followRedirects = true;
    if (_cookies.isNotEmpty) {
      request.cookies.addAll(
        _cookies.entries.map((e) => Cookie(e.key, e.value)),
      );
    }
    headers?.forEach((k, v) => request.headers.set(k, v));
    if (contentType != null)
      request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    if (bodyBytes != null) request.add(bodyBytes);
    final response = await request.close().timeout(timeout);
    for (final cookie in response.cookies) {
      _cookies[cookie.name] = cookie.value;
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return HttpResult(response.statusCode, builder.toBytes(), response.headers);
  }

  Future<HttpResult> get(Uri uri, {Map<String, String>? headers}) =>
      send('GET', uri, headers: headers);

  Future<HttpResult> post(
    Uri uri, {
    Map<String, String>? headers,
    List<int>? bodyBytes,
    String? contentType,
  }) => send(
    'POST',
    uri,
    headers: headers,
    bodyBytes: bodyBytes,
    contentType: contentType,
  );

  /// Multipart/form-data upload of a single file field (Garmin activity upload).
  Future<HttpResult> postMultipartFile(
    Uri uri,
    String fieldName,
    String fileName,
    Uint8List fileBytes,
    Map<String, String> headers,
  ) async {
    final boundary =
        '----GarminTransferBoundary${DateTime.now().microsecondsSinceEpoch}';
    final builder = BytesBuilder(copy: false);
    builder.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="$fieldName"; filename="$fileName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    builder.add(fileBytes);
    builder.add(utf8.encode('\r\n--$boundary--\r\n'));
    return post(
      uri,
      headers: headers,
      bodyBytes: builder.toBytes(),
      contentType: 'multipart/form-data; boundary=$boundary',
    );
  }
}

String shorten(String value, [int max = 300]) =>
    value.length > max ? '${value.substring(0, max)}...' : value;
