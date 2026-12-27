import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/core/widgets/product_art.dart';
import 'package:pharma_maroc_gold/features/pos/pos_page.dart';

/// Session 3 — POS : affichage photo (visuel neutre si non vérifié) et
/// suspension / reprise d'une ou plusieurs ventes dans le POS complet.

HttpOverrides? _previousOverrides;

class _FakeHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient();
}

String _medicationsJson() => jsonEncode({
      'data': [
        {
          'id': 'm1',
          'name': 'Paracétamol 500 mg',
          'dosage': '500 mg',
          'form': 'Comprimé',
          'laboratory_name': 'Labo Test',
          'price_sale': 10.0,
          'tva_rate': 0,
          'photo_url': 'https://exemple.test/non-verifiee.jpg',
          // Aucun image_status : statut effectif = missing.
        },
        {
          'id': 'm2',
          'name': 'Ibuprofène 400 mg',
          'dosage': '400 mg',
          'form': 'Comprimé',
          'laboratory_name': 'Labo Test',
          'price_sale': 15.0,
          'tva_rate': 0,
          'photo_url': 'https://exemple.test/verifiee.jpg',
          'image_status': 'verified',
        },
      ],
    });

(String, int) _responseFor(Uri url) {
  final path = url.path;
  if (path.endsWith('/catalog/medications')) {
    return (_medicationsJson(), 200);
  }
  if (path.endsWith('/catalog/medications/facets')) {
    return (jsonEncode({'data': {'forms': [], 'indications_total': 0}}), 200);
  }
  if (path.endsWith('/catalog/medications/stock')) {
    return (
      jsonEncode({
        'data': [
          {'medication_id': 'm1', 'quantity': 50},
          {'medication_id': 'm2', 'quantity': 50},
        ],
      }),
      200,
    );
  }
  if (path.endsWith('/branches')) {
    return (
      jsonEncode({
        'data': [
          {'id': 'b1', 'name': 'Branche Test'}
        ],
      }),
      200,
    );
  }
  if (path.endsWith('/customers')) {
    return (jsonEncode({'data': <dynamic>[]}), 200);
  }
  if (path.endsWith('/notifications')) {
    return (jsonEncode({'data': <dynamic>[]}), 200);
  }
  return (jsonEncode({'data': <dynamic>[]}), 200);
}

class _FakeHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  bool followRedirects = true;
  int maxRedirects = 5;
  bool persistentConnection = true;
  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeRequest(url);

  @override
  Future<void> close({bool force = false}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = {};
  int _contentLength = -1;

  @override
  int get contentLength => _contentLength;

  @override
  set contentLength(int? value) => _contentLength = value ?? -1;

  @override
  bool chunkedTransferEncoding = false;

  @override
  bool persistentConnection = false;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = ['$value'];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    (_values[name.toLowerCase()] ??= []).add('$value');
  }

  @override
  String? value(String name) {
    final key = name.toLowerCase();
    if (key == 'content-type' && !_values.containsKey(key)) {
      return 'application/json; charset=utf-8';
    }
    return _values[key]?.join(', ');
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    if (!_values.containsKey('content-type')) {
      action('content-type', ['application/json; charset=utf-8']);
    }
    _values.forEach(action);
  }

  @override
  void remove(String name, Object value) {}

  @override
  void removeAll(String name) {}

  @override
  void clear() => _values.clear();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._uri);

  final Uri _uri;
  final _FakeHeaders _headers = _FakeHeaders();

  @override
  HttpHeaders get headers => _headers;

  int _contentLength = -1;

  @override
  int get contentLength => _contentLength;

  @override
  set contentLength(int? value) => _contentLength = value ?? -1;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  bool bufferOutput = true;

  int bufferSize = 8192;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  Future<HttpClientResponse> close() async {
    final (body, status) = _responseFor(_uri);
    return _FakeResponse(status, utf8.encode(body));
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode, this._bytes);

  @override
  final int statusCode;
  final List<int> _bytes;

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers => _FakeHeaders();

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  String get reasonPhrase => 'OK';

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
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 50));
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
}

Future<void> _pumpPos(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1200, 900));
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: const PosPage(),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  await _settle(tester);
}

Future<List<dynamic>> _heldFromPrefs() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString('pmg_pos_held_sales');
  if (raw == null) return <dynamic>[];
  return jsonDecode(raw) as List<dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AuthStore.instance.unlock();
    _previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _FakeHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = _previousOverrides;
    AuthStore.instance.unlock();
  });

  testWidgets(
      'POS : vignettes photo neutres/vérifiées + suspension et reprise de plusieurs ventes',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpPos(tester);
    expect(tester.takeException(), isNull);

    // Résultats : m1 (sans statut) → missing, m2 (verified) → verified.
    final resultThumbs = tester
        .widgetList<ProductThumb>(find.byType(ProductThumb))
        .toList();
    expect(resultThumbs.length, greaterThanOrEqualTo(2));
    final missing = resultThumbs.where((t) => t.status == 'missing').toList();
    expect(missing, isNotEmpty);
    expect(missing.any((t) => t.image == 'https://exemple.test/non-verifiee.jpg'),
        isTrue);
    expect(resultThumbs.any((t) => t.status == 'verified'), isTrue);

    // Vente 1 : ajouter Paracétamol puis suspendre.
    await tester.tap(find.text('Paracétamol 500 mg').first);
    await _settle(tester);
    await tester.tap(find.text('Suspendre'));
    await _settle(tester);
    expect(find.textContaining('VENTES SUSPENDUES (1)'), findsOneWidget,
        reason: 'la suspension doit apparaître immédiatement dans le POS');
    expect(find.textContaining('Paracétamol 500 mg'), findsWidgets);
    var held = await _heldFromPrefs();
    expect(held, hasLength(1));
    expect((held.first as Map)['items'][0]['name'], 'Paracétamol 500 mg');
    expect((held.first as Map)['items'][0]['photo_url'],
        'https://exemple.test/non-verifiee.jpg');

    // Vente 2 : ajouter Ibuprofène puis suspendre → deux ventes listées.
    await tester.tap(find.text('Ibuprofène 400 mg').first);
    await _settle(tester);
    await tester.tap(find.text('Suspendre'));
    await _settle(tester);
    expect(find.textContaining('VENTES SUSPENDUES (2)'), findsOneWidget);
    held = await _heldFromPrefs();
    expect(held, hasLength(2));

    // Reprendre la première vente : elle quitte la liste, la seconde reste.
    await tester.tap(find.text('Reprendre').first);
    await _settle(tester);
    expect(find.textContaining('VENTES SUSPENDUES (1)'), findsOneWidget);
    expect(await _heldFromPrefs(), hasLength(1));

    // Reprendre la seconde : plus aucune suspension, panier restauré.
    await tester.tap(find.text('Reprendre').first);
    await _settle(tester);
    expect(find.textContaining('VENTES SUSPENDUES'), findsNothing);
    expect(await _heldFromPrefs(), isEmpty);
    // Les deux présentations reprises sont dans le panier (lignes produit).
    expect(find.text('Paracétamol 500 mg'), findsWidgets);
    expect(find.text('Ibuprofène 400 mg'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
