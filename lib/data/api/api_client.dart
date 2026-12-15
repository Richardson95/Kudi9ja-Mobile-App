import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;

import '../../core/constants/app_config.dart';
import '../../core/utils/formatters.dart' show decodeServerJson;
import 'api_exception.dart';
import 'token_store.dart';

/// Every call to the Kudi9ja server goes through here.
///
/// Four things live in this class because they must hold for *every* request,
/// and scattering them across call sites is how one endpoint quietly ends up
/// without them:
///
///   * **The bearer token**, attached when there is one.
///   * **Refresh on expiry.** An access token lasts fifteen minutes; a refresh
///     token thirty days and rotates on every use. When a request comes back
///     `TOKEN_EXPIRED`, the token is refreshed once and the request retried. A
///     second failure signs the customer out rather than looping.
///   * **The error envelope**, decoded into [ApiException] so no caller ever
///     matches on a status code or a message string.
///   * **Idempotency keys** on anything that moves money.
class ApiClient {
  ApiClient({
    required TokenStore tokens,
    http.Client? httpClient,
    String? baseUrl,
    this.onSessionLost,
  })  : _tokens = tokens,
        _http = httpClient ?? http.Client(),
        _baseUrl = (baseUrl ?? AppConfig.apiBaseUrl).replaceAll(RegExp(r'/+$'), '');

  final TokenStore _tokens;
  final http.Client _http;
  final String _baseUrl;

  /// Called when the session is gone for good and the customer has to sign in
  /// again. Fires once per loss, not once per failed request.
  final void Function()? onSessionLost;

  /// How long to wait for the server.
  ///
  /// Generous, because the free Render tier sleeps and a first request after
  /// idle can take the best part of a minute to wake it. A shorter timeout
  /// would show a connection error to a customer whose connection is fine.
  static const _timeout = Duration(seconds: 60);

  /// Serialises refreshes. Without this, six screens loading at once on a cold
  /// start each notice the expired token and fire their own refresh, and since
  /// the server rotates the refresh token on use, five of them present a token
  /// that has already been spent and the session is destroyed.
  Future<void>? _refreshing;

  TokenStore get tokens => _tokens;
  bool get hasSession => _tokens.hasSession;

  // ───────────────────────────────────────────────────────────────────────────
  // Verbs
  // ───────────────────────────────────────────────────────────────────────────

  Future<dynamic> get(String path, {Map<String, dynamic>? query}) =>
      _send('GET', path, query: query);

  Future<dynamic> post(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    String? idempotencyKey,
    bool authenticated = true,
  }) =>
      _send('POST', path,
          body: body,
          query: query,
          idempotencyKey: idempotencyKey,
          authenticated: authenticated);

  Future<dynamic> patch(String path, {Object? body, String? idempotencyKey}) =>
      _send('PATCH', path, body: body, idempotencyKey: idempotencyKey);

  Future<dynamic> put(String path, {Object? body, String? idempotencyKey}) =>
      _send('PUT', path, body: body, idempotencyKey: idempotencyKey);

  Future<dynamic> delete(String path, {Object? body}) =>
      _send('DELETE', path, body: body);

  /// A multipart upload, used for the pay-in receipt, which is the only place
  /// the app sends a file.
  Future<dynamic> upload(
    String path, {
    required String fieldName,
    required List<int> bytes,
    required String filename,
    String? contentType,
    Map<String, String> fields = const {},
    String? idempotencyKey,
  }) async {
    Future<http.Response> attempt() async {
      final request = http.MultipartRequest('POST', _uri(path, null))
        ..fields.addAll(fields)
        ..files.add(http.MultipartFile.fromBytes(
          fieldName,
          bytes,
          filename: filename,
          contentType: _mediaType(contentType),
        ));
      request.headers.addAll(await _headers(
        json: false,
        idempotencyKey: idempotencyKey,
        authenticated: true,
      ));
      final streamed = await _http.send(request).timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    return _withRefresh(attempt);
  }

  /// A multipart upload carrying several files and a JSON part.
  ///
  /// A loan application is four files, a bank statement and three photographs
  /// of the business, alongside a form with a guarantor nested in it. The
  /// form goes as one `application/json` part rather than as loose fields:
  /// flattening a repeated structure into `guarantor1Bvn`, `guarantor2Bvn`
  /// turns the shape into a naming convention both sides have to remember.
  Future<dynamic> uploadFiles(
    String path, {
    required List<UploadPart> files,
    Map<String, Object?> jsonParts = const {},
    Map<String, String> fields = const {},
    String? idempotencyKey,
  }) async {
    Future<http.Response> attempt() async {
      final request = http.MultipartRequest('POST', _uri(path, null))
        ..fields.addAll(fields);

      jsonParts.forEach((name, value) {
        request.files.add(http.MultipartFile.fromString(
          name,
          jsonEncode(value),
          filename: '$name.json',
          contentType: MediaType('application', 'json'),
        ));
      });

      for (final part in files) {
        request.files.add(http.MultipartFile.fromBytes(
          part.field,
          part.bytes,
          filename: part.filename,
          contentType: _mediaType(part.contentType),
        ));
      }

      request.headers.addAll(await _headers(
        json: false,
        idempotencyKey: idempotencyKey,
        authenticated: true,
      ));
      final streamed = await _http.send(request).timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    return _withRefresh(attempt);
  }

  /// Fetches a file with the session, a support attachment, a document on a
  /// loan, and returns its bytes and type.
  ///
  /// These are never public links: a photo of somebody's bank app is their
  /// account. The server wants the bearer as well as the path, so they cannot
  /// be handed to anything that would open them without it.
  Future<DownloadedFile> download(String pathOrUrl) async {
    Future<http.Response> attempt() async {
      final uri = pathOrUrl.startsWith('http')
          ? Uri.parse(pathOrUrl)
          : _uri(pathOrUrl.replaceFirst(RegExp(r'^/api/v1'), ''), null);
      final request = http.Request('GET', uri)
        ..headers.addAll(await _headers(json: false, authenticated: true))
        ..headers['Accept'] = '*/*';
      final streamed = await _http.send(request).timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    if (_tokens.hasSession && _tokens.isAccessExpired) await _refreshSession();
    http.Response response;
    try {
      response = await _attemptWithRetry(attempt);
      if (response.statusCode == 401 && await _refreshSession()) {
        response = await _attemptWithRetry(attempt);
      }
    } on TimeoutException {
      throw ApiException.offline(
          NetworkFailure.timeout, 'timed out after ${_timeout.inSeconds}s');
    } on SocketException catch (e) {
      throw ApiException.offline(NetworkFailure.unreachable, e.message);
    } on http.ClientException catch (e) {
      throw ApiException.offline(NetworkFailure.dropped, e.message);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _errorFrom(response);
    }
    final disposition = response.headers['content-disposition'] ?? '';
    final named = RegExp(r'filename="?([^";]+)"?').firstMatch(disposition)?.group(1);
    return DownloadedFile(
      bytes: response.bodyBytes,
      contentType: response.headers['content-type'] ?? '',
      filename: named ?? Uri.parse(pathOrUrl).pathSegments.lastOrNull ?? 'file',
    );
  }

  /// Holds a server-sent event stream open and yields each event as it comes.
  ///
  /// Help and complaints pushes a reply down this the moment it is saved, so
  /// a customer watching the thread sees it without pulling to refresh. The
  /// stream ends when the server closes it (it does every half hour) or the
  /// connection drops; the caller reconnects and catches up on what it missed
  /// with an ordinary read. No timeout: a quiet stream is a healthy one, and
  /// the server sends a heartbeat comment every 25 seconds.
  Stream<ServerEvent> events(String path) async* {
    if (_tokens.hasSession && _tokens.isAccessExpired) await _refreshSession();
    final request = http.Request('GET', _uri(path, null))
      ..headers.addAll(await _headers(json: false, authenticated: true))
      ..headers['Accept'] = 'text/event-stream'
      ..headers['Cache-Control'] = 'no-cache';

    // Sent on the shared client, which is never closed here: cancelling the
    // subscription is what ends this one connection.
    final response = await _http.send(request);
    if (response.statusCode == 401) {
      await _refreshSession();
      return;
    }
    if (response.statusCode != 200) return;

    var event = 'message';
    final data = StringBuffer();
    await for (final line in response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (data.isNotEmpty) {
          yield ServerEvent(event, data.toString());
        }
        event = 'message';
        data.clear();
      } else if (line.startsWith(':')) {
        // A heartbeat. Nothing to deliver.
      } else if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.write('\n');
        data.write(line.substring(5).trimLeft());
      }
    }
  }

  void close() => _http.close();

  // ───────────────────────────────────────────────────────────────────────────
  // Transport
  // ───────────────────────────────────────────────────────────────────────────

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    String? idempotencyKey,
    bool authenticated = true,
  }) {
    Future<http.Response> attempt() async {
      final uri = _uri(path, query);
      final headers = await _headers(
        json: body != null,
        idempotencyKey: idempotencyKey,
        authenticated: authenticated,
      );
      final encoded = body == null ? null : jsonEncode(body);

      final request = http.Request(method, uri)..headers.addAll(headers);
      if (encoded != null) request.body = encoded;

      final streamed = await _http.send(request).timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    return _withRefresh(attempt, authenticated: authenticated);
  }

  /// How long to wait before a second try at a server that was not ready.
  ///
  /// Short, because the failures this covers come back fast: a proxy answering
  /// 502 while the instance behind it starts does so in about a second.
  static const _retryPause = Duration(seconds: 3);

  /// Runs an attempt, and tries once more if the server was not ready.
  ///
  /// A sleeping instance does not refuse a request politely, it produces a
  /// timeout, a dropped connection, or the hosting proxy's own 502/503 while
  /// the container starts. All three are indistinguishable from being offline
  /// to the code that reads them, and all three are cured by asking again a
  /// moment later.
  ///
  /// Only once, and only for those. A refusal from the application itself,
  /// a wrong password, insufficient funds, is an answer, and asking again
  /// would get the same answer more slowly.
  ///
  /// Safe for money, because every money-moving request carries an idempotency
  /// key: if the first attempt reached the server after all, the second is
  /// recognised as the same request and returns the original result rather
  /// than moving the money twice.
  Future<http.Response> _attemptWithRetry(
      Future<http.Response> Function() attempt) async {
    try {
      final response = await attempt();
      if (!_serverNotReady(response)) return response;
      await Future<void>.delayed(_retryPause);
      return attempt();
    } on TimeoutException {
      await Future<void>.delayed(_retryPause);
      return attempt();
    } on SocketException {
      await Future<void>.delayed(_retryPause);
      return attempt();
    } on http.ClientException {
      await Future<void>.delayed(_retryPause);
      return attempt();
    }
  }

  /// Whether this is the host saying "not yet" rather than the application
  /// saying anything at all.
  ///
  /// Checked on the body as well as the status, because the application does
  /// legitimately return 503 for maintenance mode, and that one is a real
  /// answer, in the usual envelope, which must reach the customer rather than
  /// being retried behind their back.
  static bool _serverNotReady(http.Response response) {
    if (response.statusCode != 502 &&
        response.statusCode != 503 &&
        response.statusCode != 504) {
      return false;
    }
    final type = response.headers['content-type'] ?? '';
    return !type.contains('json');
  }

  /// Runs a request, refreshing the session once if the server says the access
  /// token has expired.
  Future<dynamic> _withRefresh(
    Future<http.Response> Function() attempt, {
    bool authenticated = true,
  }) async {
    // Refresh proactively when the token is known to be spent, so the common
    // case costs one round trip rather than a guaranteed failure and a retry.
    if (authenticated && _tokens.hasSession && _tokens.isAccessExpired) {
      await _refreshSession();
    }

    http.Response response;
    try {
      response = await _attemptWithRetry(attempt);
    } on TimeoutException {
      throw ApiException.offline(
          NetworkFailure.timeout, 'timed out after ${_timeout.inSeconds}s');
    } on SocketException catch (e) {
      throw ApiException.offline(NetworkFailure.unreachable, e.message);
    } on http.ClientException catch (e) {
      throw ApiException.offline(NetworkFailure.dropped, e.message);
    }

    if (response.statusCode != 401 || !authenticated) {
      return _decode(response);
    }

    // A 401 on a request we thought was authenticated. Refresh once and retry;
    // if it fails again the session is genuinely gone.
    final error = _errorFrom(response);
    if (!_tokens.hasSession || !error.isAuthFailure) {
      throw error;
    }

    final refreshed = await _refreshSession();
    if (!refreshed) throw error;

    try {
      return _decode(await _attemptWithRetry(attempt));
    } on TimeoutException {
      throw ApiException.offline(
          NetworkFailure.timeout, 'timed out after ${_timeout.inSeconds}s');
    } on SocketException catch (e) {
      throw ApiException.offline(NetworkFailure.unreachable, e.message);
    } on http.ClientException catch (e) {
      // Was missing, so a connection that died on the attempt after a refresh
      // escaped as a raw ClientException instead of an ApiException, and every
      // caller in the app catches ApiException.
      throw ApiException.offline(NetworkFailure.dropped, e.message);
    }
  }

  /// Exchanges the refresh token for a new pair.
  ///
  /// Returns whether there is a usable session afterwards. Concurrent callers
  /// all wait on the same in-flight refresh rather than starting their own,
  /// because the server rotates the refresh token and a second use of a spent
  /// one is treated as theft, it destroys the whole session.
  Future<bool> _refreshSession() {
    final running = _refreshing;
    if (running != null) return running.then((_) => _tokens.hasSession);

    final future = _doRefresh();
    _refreshing = future;
    return future.whenComplete(() => _refreshing = null).then((_) => _tokens.hasSession);
  }

  Future<void> _doRefresh() async {
    final refresh = _tokens.refreshToken;
    if (refresh == null) return;

    http.Response response;
    try {
      response = await _http
          .post(
            _uri('/auth/refresh', null),
            headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
            body: jsonEncode({'refreshToken': refresh}),
          )
          .timeout(_timeout);
    } catch (_) {
      // Offline. The session may still be perfectly good, so it is left alone,
      // signing the customer out because their train went into a tunnel would
      // lose their place for no reason.
      return;
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final body = _decode(response);
      if (body is Map<String, dynamic>) {
        await _tokens.save(
          accessToken: body['accessToken'] as String,
          refreshToken: body['refreshToken'] as String,
          expiresInSeconds: (body['expiresInSeconds'] as num?)?.toInt() ?? 900,
          sessionId: body['sessionId'] as String?,
        );
        return;
      }
    }

    // The server refused the refresh token: it has expired, been rotated away,
    // or the session was signed out elsewhere. This is the one case where the
    // customer really does have to sign in again.
    await _tokens.clear();
    onSessionLost?.call();
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Requests and responses
  // ───────────────────────────────────────────────────────────────────────────

  Uri _uri(String path, Map<String, dynamic>? query) {
    final normalised = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$_baseUrl$normalised');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      for (final entry in query.entries)
        if (entry.value != null) entry.key: '${entry.value}',
    });
  }

  Future<Map<String, String>> _headers({
    required bool json,
    required bool authenticated,
    String? idempotencyKey,
  }) async {
    await _tokens.load();
    return {
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
      if (idempotencyKey != null) 'Idempotency-Key': idempotencyKey,
      if (authenticated && _tokens.accessToken != null)
        'Authorization': 'Bearer ${_tokens.accessToken}',
    };
  }

  dynamic _decode(http.Response response) {
    final ok = response.statusCode >= 200 && response.statusCode < 300;

    if (response.bodyBytes.isEmpty) {
      if (ok) return null;
      throw ApiException(
        code: ApiErrorCode.unknown,
        message: 'Something went wrong. Please try again.',
        status: response.statusCode,
      );
    }

    dynamic body;
    try {
      body = decodeServerJson(utf8.decode(response.bodyBytes));
    } catch (_) {
      // Not JSON. Almost always an infrastructure page rather than the
      // application, a proxy's 502, or Render's own error while the service
      // wakes, so it is reported as unreachable rather than as a server bug.
      if (ok) return null;
      throw ApiException.offline(
          NetworkFailure.notTheApp, 'server returned ${response.statusCode}');
    }

    if (ok) return body;
    throw body is Map<String, dynamic>
        ? ApiException.fromBody(body, status: response.statusCode)
        : ApiException.offline(
            NetworkFailure.notTheApp, 'server returned ${response.statusCode}');
  }

  ApiException _errorFrom(http.Response response) {
    try {
      final body = decodeServerJson(utf8.decode(response.bodyBytes));
      if (body is Map<String, dynamic>) {
        return ApiException.fromBody(body, status: response.statusCode);
      }
    } catch (_) {
      // fall through
    }
    return ApiException(
      code: ApiErrorCode.unauthenticated,
      message: 'Please sign in again.',
      status: response.statusCode,
    );
  }

  /// The receipt's declared type, so the server stores it as what it is.
  ///
  /// A bad or missing value is dropped rather than guessed: `http` then omits
  /// the header, and the server falls back to the filename extension, which is
  /// exactly what it does for a browser upload.
  static MediaType? _mediaType(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      return MediaType.parse(value);
    } catch (_) {
      return null;
    }
  }
}

/// A file fetched with the session.
class DownloadedFile {
  const DownloadedFile({
    required this.bytes,
    required this.contentType,
    required this.filename,
  });

  final List<int> bytes;
  final String contentType;
  final String filename;

  bool get isImage => contentType.toLowerCase().startsWith('image/');
}

/// One server-sent event: its name and its data, still as text.
class ServerEvent {
  const ServerEvent(this.event, this.data);
  final String event;
  final String data;
}

/// One file on its way up, named by the form field it belongs to.
///
/// Several parts can share a field name, the three business photographs all
/// arrive as `businessPhotos`, which is how a list of files is sent.
class UploadPart {
  const UploadPart({
    required this.field,
    required this.filename,
    required this.bytes,
    this.contentType,
  });

  final String field;
  final String filename;
  final List<int> bytes;
  final String? contentType;
}
