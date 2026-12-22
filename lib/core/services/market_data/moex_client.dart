import 'dart:async';

import 'package:http/http.dart' as http;

import 'moex_client_io.dart'
    if (dart.library.js_interop) 'moex_client_web.dart';

/// ISS uses a CA that isn't in every platform's trust store. Keep that trust
/// restricted to this origin, including when a server returns a redirect.
class MoexClient extends http.BaseClient {
  Future<http.Client>? _client;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    if (url.origin != 'https://iss.moex.com' ||
        url.userInfo.isNotEmpty ||
        !url.path.startsWith('/iss/') ||
        request.method != 'GET') {
      throw http.ClientException('Invalid MOEX request');
    }
    request.followRedirects = false;
    final client = await (_client ??= createMoexClient());
    return client.send(request);
  }

  @override
  void close() {
    unawaited(_client?.then((client) => client.close()));
    super.close();
  }
}
