import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Minimal OAuth 1.0a HMAC-SHA1 signer used only for Garmin's
/// preauthorized-token and token-exchange endpoints (port of the C# signer).
class OAuth1Signer {
  static String authorizationHeader(
    String httpMethod,
    String url,
    String consumerKey,
    String consumerSecret,
    String? token,
    String? tokenSecret, {
    List<MapEntry<String, String>> bodyParameters = const [],
    String? nonce,
    String? timestamp,
  }) {
    final uri = Uri.parse(url);
    final parameters = <MapEntry<String, String>>[];
    parameters.addAll(_parseQuery(uri.query));
    parameters.addAll(bodyParameters);

    final rng = Random.secure();
    final nonceValue =
        nonce ??
        List.generate(
          16,
          (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
    final tsValue =
        timestamp ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();

    parameters.add(MapEntry('oauth_consumer_key', consumerKey));
    parameters.add(MapEntry('oauth_nonce', nonceValue));
    parameters.add(MapEntry('oauth_signature_method', 'HMAC-SHA1'));
    parameters.add(MapEntry('oauth_timestamp', tsValue));
    if (token != null && token.isNotEmpty)
      parameters.add(MapEntry('oauth_token', token));
    parameters.add(const MapEntry('oauth_version', '1.0'));

    final encoded =
        parameters
            .map(
              (p) =>
                  (key: _percentEncode(p.key), value: _percentEncode(p.value)),
            )
            .toList()
          ..sort((a, b) {
            final c = a.key.compareTo(b.key);
            return c != 0 ? c : a.value.compareTo(b.value);
          });
    final normalized = encoded.map((p) => '${p.key}=${p.value}').join('&');

    final baseUrl = '${uri.scheme}://${uri.host}${uri.path}';
    final signatureBase =
        '${httpMethod.toUpperCase()}&${_percentEncode(baseUrl)}&${_percentEncode(normalized)}';
    final signingKey =
        '${_percentEncode(consumerSecret)}&${_percentEncode(tokenSecret ?? '')}';

    final signature = base64Encode(
      Hmac(
        sha1,
        ascii.encode(signingKey),
      ).convert(ascii.encode(signatureBase)).bytes,
    );

    final headerParams = parameters
        .where((p) => p.key.startsWith('oauth_'))
        .map((p) => '${_percentEncode(p.key)}="${_percentEncode(p.value)}"')
        .toList();
    headerParams.add('oauth_signature="${_percentEncode(signature)}"');
    return 'OAuth ${headerParams.join(', ')}';
  }

  static Iterable<MapEntry<String, String>> _parseQuery(String query) sync* {
    if (query.isEmpty) return;
    for (final segment in query.split('&').where((s) => s.isNotEmpty)) {
      final index = segment.indexOf('=');
      final key = index < 0 ? segment : segment.substring(0, index);
      final value = index < 0 ? '' : segment.substring(index + 1);
      yield MapEntry(Uri.decodeComponent(key), Uri.decodeComponent(value));
    }
  }

  static String _percentEncode(String value) => Uri.encodeComponent(value);
}
