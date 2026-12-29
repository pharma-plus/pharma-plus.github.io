import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Support de test HTTP simulé pour les pages Flutter (API JSON + images).
///
/// Les URL d'images sont reconnues par l'hôte `cdn.test` et servies selon
/// [FakeImageMode] :
///  - [FakeImageMode.pending] : requête qui ne se termine jamais (test du
///    chargement lent : spinner visible, données de la page non bloquées) ;
///  - [FakeImageMode.ok] : vrai PNG décodable (horizontal ou vertical) ;
///  - [FakeImageMode.notFound] : 404 (test de l'erreur réseau/fallback) ;
///  - [FakeImageMode.garbage] : 200 mais octets non décodables (erreur de
///    décodage → même fallback neutre).
enum FakeImageMode { pending, ok, notFound, garbage }

/// PNG réels générés pour les tests (emballage horizontal 4x1, vertical 1x4).
final Uint8List kHorizontalPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAABCAYAAAD5PA/NAAAAAXNSR0IArs4c6QAAAARnQU1BAACx'
  'jwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAAQSURBVBhXY9CrNfqPwEb/ATr5B3H0A/52'
  'AAAAAElFTkSuQmCC',
);
final Uint8List kVerticalPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAAECAYAAABP2FU6AAAAAXNSR0IArs4c6QAAAARnQU1BAACx'
  'jwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAARSURBVBhXY9CrNfqPQhj9BwBGJAdx6LWa+wAA'
  'AABJRU5ErkJggg==',
);

bool isFakeImageUrl(Uri url) => url.host == 'cdn.test';

/// Configuration mutable partagée : `NetworkImage` et `ApiClient` créent leurs
/// `HttpClient` une seule fois par processus de test et les réutilisent. Le
/// client simulé lit donc la configuration courante à chaque requête, ce qui
/// permet de basculer entre images lentes / OK / 404 / corrompues d'un test à
/// l'autre sans client « figé ».
class FakeHttpRuntime {
  static (String, int) Function(Uri url) apiResponse = (_) =>
      ('{"data":[]}', 200);
  static FakeImageMode imageMode = FakeImageMode.pending;
  static Uint8List imageBytes = kHorizontalPng;
  static bool Function(Uri url) imagePredicate = isFakeImageUrl;

  static void reset() {
    apiResponse = (_) => ('{"data":[]}', 200);
    imageMode = FakeImageMode.pending;
    imageBytes = kHorizontalPng;
    imagePredicate = isFakeImageUrl;
  }
}

class FakeApiHttpOverrides extends HttpOverrides {
  FakeApiHttpOverrides({
    (String, int) Function(Uri url)? apiResponse,
    FakeImageMode imageMode = FakeImageMode.pending,
    Uint8List? imageBytes,
    bool Function(Uri url)? imagePredicate,
  }) {
    if (apiResponse != null) FakeHttpRuntime.apiResponse = apiResponse;
    FakeHttpRuntime.imageMode = imageMode;
    FakeHttpRuntime.imageBytes = imageBytes ?? kHorizontalPng;
    FakeHttpRuntime.imagePredicate = imagePredicate ?? isFakeImageUrl;
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient();
}

class _FakeHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (FakeHttpRuntime.imagePredicate(url)) {
      switch (FakeHttpRuntime.imageMode) {
        case FakeImageMode.pending:
          // Ne se termine jamais : simule un réseau très lent.
          return Completer<HttpClientRequest>().future;
        case FakeImageMode.ok:
          return Future.value(_FakeRequest(
              url, (200, FakeHttpRuntime.imageBytes, 'image/png')));
        case FakeImageMode.notFound:
          return Future.value(
              _FakeRequest(url, (404, const <int>[], 'image/png')));
        case FakeImageMode.garbage:
          return Future.value(_FakeRequest(
              url, (200, const <int>[1, 2, 3, 4, 5], 'image/png')));
      }
    }
    final (body, status) = FakeHttpRuntime.apiResponse(url);
    // Charset UTF-8 explicite : sans en-tête, `http` décode le corps en
    // Latin-1 et les accents français deviennent « Ã© » côté application.
    return Future.value(_FakeRequest(
        url,
        (
          status,
          utf8.encode(body),
          'application/json; charset=utf-8',
        )));
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<void> close({bool force = false}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHeaders implements HttpHeaders {
  _FakeHeaders({this.contentLength = -1, String? contentType})
      : _contentType = contentType;
  @override
  int contentLength;
  final String? _contentType;

  @override
  ContentType? get contentType {
    final ct = _contentType;
    return ct == null ? null : ContentType.parse(ct);
  }

  @override
  set contentType(ContentType? value) {}

  @override
  bool chunkedTransferEncoding = false;
  @override
  bool persistentConnection = false;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  String? value(String name) {
    if (name.toLowerCase() == 'content-type') return _contentType;
    return null;
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    // `package:http` IOClient reconstruit les en-têtes via forEach : sans cela
    // le content-type (et donc le charset UTF-8) est perdu.
    final ct = _contentType;
    if (ct != null) action('content-type', [ct]);
  }

  @override
  void remove(String name, Object value) {}

  @override
  void removeAll(String name) {}

  @override
  void clear() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._uri, this._response);
  final Uri _uri;
  final (int, List<int>, String?) _response;
  final _FakeHeaders _headers = _FakeHeaders();

  @override
  HttpHeaders get headers => _headers;
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;
  @override
  bool bufferOutput = true;
  @override
  int contentLength = -1;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  Future<HttpClientResponse> close() async => _FakeResponse(
      _response.$1, _response.$2, _response.$3, _uri.toString());

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode, this._bytes, this._contentType, this._url);
  @override
  final int statusCode;
  final List<int> _bytes;
  final String? _contentType;
  final String _url;

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers =>
      _FakeHeaders(contentLength: _bytes.length, contentType: _contentType);

  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'ERR';
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  List<Cookie> get cookies => const [];
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable([_bytes]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  String toString() => 'FakeResponse($statusCode $_url, ${_bytes.length} o)';

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
