import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// PHASE 4 : BarcodeFormat (enum) pour le scanner HID via ScanResult.
import 'package:mobile_scanner/mobile_scanner.dart' show BarcodeFormat;
import '../../core/l10n/strings.dart';
import '../../core/models/medication.dart';
import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import '../../core/services/auth_store.dart';
import '../../core/services/cash_session_service.dart';
import '../../core/services/receipt_pdf.dart';
import '../../core/services/offline_store.dart';
import '../../core/theme/colors.dart';
import '../../core/utils/calculations.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/barcode_scanner.dart';
import '../../core/widgets/marble_texture.dart';
import '../../core/widgets/product_art.dart';
import '../../core/widgets/product_image_status.dart';
import '../../core/widgets/stock_notification.dart';
import '../shell/shell_nav.dart';
import '../dashboard/pos_category_grid.dart';
import '../sales_day/controllers/sales_day_controller.dart';
import 'pos_models.dart';
import 'payment_models.dart';

/// Parse décimal acceptant la virgule des claviers AZERTY/fr (P1 clavier).
double _parseAmount(String raw) =>
    double.tryParse(raw.trim().replaceFirst(',', '.')) ?? 0;

class PosPage extends StatefulWidget {
  final List<Medication>? initialItems;
  final List<CartLine>? initialLines;
  final double initialDiscount;
  final bool initialDiscountIsPercent;
  final double? initialReceived;
  final PaymentResult? initialPayment;
  final String? initialCustomerId;
  const PosPage({
    super.key,
    this.initialItems,
    this.initialLines,
    this.initialDiscount = 0,
    this.initialDiscountIsPercent = true,
    this.initialReceived,
    this.initialPayment,
    this.initialCustomerId,
  });

  @override
  State<PosPage> createState() => _PosPageState();
}

class _PosPageState extends State<PosPage> {
  final Cart _cart = Cart();
  final _search = TextEditingController();
  final _receivedCtrl = TextEditingController();
  final _discountCtrl = TextEditingController();
  final FocusNode _searchFocus =
      FocusNode(); // FocusNode pour navigation clavier
  List<Medication> _results = [];
  bool _searching = false;
  bool _checkout = false;
  Timer? _searchDebounce;
  int _emptyReloads = 0;
  // ── État hors-ligne du catalogue (fraîcheur des données affichées) ──
  bool _offlineMode = false;
  DateTime? _catalogSyncedAt;
  List<Map<String, dynamic>> _branches = [];
  String? _branchId;
  List<Map<String, dynamic>> _customers = [];
  String? _customerId;

  // ── Remise ──
  bool _discountIsPercent = true;

  // ── Mode de paiement intégré ──
  String _paymentMode = 'cash'; // cash | visa | mastercard
  double _received = 0;

  // Isolation des rebuilds : le champ « montant reçu » notifie uniquement
  // les widgets concernés (monnaie/ bouton Payer) au lieu de reconstruire
  // toute la page POS à chaque frappe → saisie fluide sur PC modeste.
  final ValueNotifier<double> _receivedVN = ValueNotifier<double>(0);

  // ── Catégories : facettes réelles du catalogue (formes) ──
  List<Medication> _catalog = [];
  String? _activeForm;
  List<Map<String, dynamic>> _facetForms = [];
  bool _indicationsAvailable = false;
  String? _activePathologie;
  List<Map<String, dynamic>> _pathologies = const [];
  final Map<String, double> _stock = {};

  // Dernier utilisateur connu : détection du changement de caissier
  // (caisse partagée) pour ne jamais transférer le panier en cours.
  String? _lastUserId;

  static const _kHeldKey = 'pmg_pos_held_sales';

  // Ventes suspendues : liste des ventes de L'UTILISATEUR courant
  // (même clé et même format que le mini-POS du dashboard).
  List<Map<String, dynamic>> _heldSales = [];
  bool _resuming = false;
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    _lastUserId = AuthStore.instance.user?.id;
    AuthStore.instance.addListener(_onAuthChanged);
    _loadBranches();
    _loadCustomers();
    _loadFacets();
    _loadHeld();
    _searchMedications('');
    final lines = widget.initialLines;
    final items = widget.initialItems;
    if (lines != null && lines.isNotEmpty) {
      for (final l in lines) {
        _cart.lines.add(l);
      }
    } else if (items != null && items.isNotEmpty) {
      for (final m in items) {
        _cart.add(m);
      }
    }
    if (widget.initialDiscount > 0) {
      _discountIsPercent = widget.initialDiscountIsPercent;
      if (widget.initialDiscountIsPercent) {
        _cart.globalDiscountPercent = widget.initialDiscount;
      } else {
        _cart.globalDiscountFixed = widget.initialDiscount;
      }
      final d = widget.initialDiscount;
      _discountCtrl.text =
          d == d.roundToDouble() ? d.round().toString() : d.toStringAsFixed(2);
    }
    if (widget.initialCustomerId != null) {
      _customerId = widget.initialCustomerId;
    }
  }

  @override
  void dispose() {
    AuthStore.instance.removeListener(_onAuthChanged);
    _search.dispose();
    _receivedCtrl.dispose();
    _discountCtrl.dispose();
    _searchDebounce?.cancel();
    _receivedVN.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// Changement d'utilisateur détecté : le panier en cours est suspendu
  /// (sauvegardé sous le nom de l'employé précédent) puis vidé — aucun
  /// panier n'est jamais transféré au nouvel employé.
  void _onAuthChanged() {
    final uid = AuthStore.instance.user?.id;
    if (uid == _lastUserId) return;
    final prev = _lastUserId;
    _lastUserId = uid;
    if (_cart.isEmpty || prev == null) return;
    _holdCart(asUserId: prev).whenComplete(() {
      if (!mounted) return;
      setState(() {
        _cart.clear();
        _received = 0;
        _receivedCtrl.clear();
        _discountCtrl.clear();
        _discountIsPercent = true;
      });
      _receivedVN.value = 0;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Panier suspendu — reprenez-le après la vente.')));
      // La liste des suspensions est propre à chaque employé : le nouvel
      // utilisateur doit voir les SIENNES après un changement de session.
      _loadHeld();
    });
  }

  /// Sauvegarde le panier courant dans les ventes suspendues locales
  /// (même magasin que PosPanel, portée par userId).
  Future<void> _holdCart({String? asUserId}) async {
    if (_cart.isEmpty || _holding) return; // anti double-clic
    _holding = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing =
          jsonDecode(prefs.getString(_kHeldKey) ?? '[]') as List? ?? [];
      final uid = asUserId ?? AuthStore.instance.user?.id;
      existing.add({
        'id': 'H${DateTime.now().microsecondsSinceEpoch}',
        'userId': uid,
        'savedAt': DateTime.now().toIso8601String(),
        'discount': _discountIsPercent
            ? _cart.globalDiscountPercent
            : _cart.globalDiscountFixed,
        'isPercent': _discountIsPercent,
        'items': [
          for (final l in _cart.lines)
            {
              'id': l.medication.id,
              'name': l.medication.name,
              'price_sale': l.unitPrice,
              'qty': l.quantity,
              // Workflow photo : conservé pour que la reprise au POS garde
              // le même visuel (jamais affiché sans statut `verified`).
              'photo_url': l.medication.photoUrl,
              'image_status': l.medication.imageStatus,
            }
        ],
      });
      await prefs.setString(_kHeldKey, jsonEncode(existing));
      // Rendre la vente suspendue immédiatement visible/reprendable dans le
      // POS : sans ce rechargement, la liste n'apparaissait qu'au prochain
      // démarrage et le bouton « Suspendre » semblait perdu.
      if (mounted) await _loadHeld();
    } finally {
      _holding = false;
    }
  }

  /// Recharge les ventes suspendues de l'utilisateur courant depuis
  /// SharedPreferences (même clé que le mini-POS : le mini-POS et le
  /// POS complet partagent les suspensions).
  Future<void> _loadHeld() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final raw = prefs.getString(_kHeldKey);
    if (raw == null) {
      setState(() => _heldSales = []);
      return;
    }
    try {
      final uid = AuthStore.instance.user?.id;
      // Verrou multi-employés : chacun ne voit que SES ventes suspendues
      // (les entrées sans propriétaire restent visibles : héritage).
      final list = (jsonDecode(raw) as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .where((e) => e['userId'] == null || e['userId'] == uid)
          .toList();
      setState(() => _heldSales = list);
    } catch (_) {}
  }

  /// Supprime définitivement une vente suspendue (annulation autorisée).
  Future<void> _dropHeld(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kHeldKey) ?? '[]';
    await prefs.setString(
        _kHeldKey,
        jsonEncode((jsonDecode(raw) as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .where((e) => '${e['id']}' != id)
            .toList()));
    if (!mounted) return;
    setState(() => _heldSales.removeWhere((e) => '${e['id']}' == id));
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vente suspendue supprimée')));
  }

  /// Reprend une vente suspendue : restaure lignes + remise sans perte,
  /// retire l'entrée, puis revérifie le stock (message explicite si un
  /// produit est devenu indisponible — correction possible au panier).
  Future<void> _resumeHeld(String id) async {
    if (_resuming) return; // anti double-clic / deux reprises rapprochées
    _resuming = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kHeldKey);
      Map<String, dynamic>? held;
      if (raw != null) {
        for (final e in (jsonDecode(raw) as List? ?? const [])
            .whereType<Map<String, dynamic>>()) {
          if ('${e['id']}' == id) {
            held = Map<String, dynamic>.from(e);
            break;
          }
        }
      }
      if (held == null) return;
      // Un employé ne reprend que ses propres ventes suspendues.
      final owner = held['userId'];
      if (owner != null && owner != AuthStore.instance.user?.id) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Vente suspendue par un autre employé')));
        await _loadHeld();
        return;
      }
      final items = (held['items'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      // Pré-vérification stock (lots réels) : la validation finale
      // revérifie côté serveur (trigger), mais l'utilisateur est averti
      // explicitement AVANT le paiement si un produit manque.
      final problems = <String>[];
      try {
        final r = await ApiClient.instance.get('/catalog/medications/stock',
            query: {'ids': items.map((e) => '${e['id']}').join(',')},
            timeout: const Duration(seconds: 10));
        if (r.success && r.data is List) {
          final avail = <String, double>{};
          for (final e in r.data as List) {
            if (e is Map) {
              avail['${e['medication_id']}'] =
                  (e['quantity'] as num?)?.toDouble() ?? 0;
            }
          }
          for (final it in items) {
            final want = (it['qty'] as num?)?.toDouble() ?? 1;
            final have = avail['${it['id']}'];
            final name = '${it['name'] ?? it['id']}';
            if (have == null || have <= 0) {
              problems.add('$name : indisponible');
            } else if (want > have) {
              problems.add(
                  '$name : ${want.toStringAsFixed(0)} demandés, ${have.toStringAsFixed(0)} en stock');
            }
          }
        }
      } catch (_) {}
      if (!mounted) return;
      final isPercent = held['isPercent'] == true;
      final disc = (held['discount'] as num?)?.toDouble() ?? 0;
      setState(() {
        // Restaure les lignes AVEC les prix/remises enregistrés. Une même
        // présentation déjà présente au panier est fusionnée (quantités
        // additionnées) pour ne pas créer de doublons de ligne.
        for (final it in items) {
          final med = Medication(
            id: '${it['id']}',
            name: '${it['name'] ?? ''}',
            priceSale: (it['price_sale'] as num?)?.toDouble() ?? 0,
            photoUrl: it['photo_url'] is String ? it['photo_url'] as String : null,
            imageStatus:
                it['image_status'] is String ? it['image_status'] as String : 'missing',
          );
          final qty = (it['qty'] as num?)?.toDouble() ?? 1;
          final existingLine = _cart.lines
              .where((l) => l.medication.id == med.id)
              .firstOrNull;
          if (existingLine != null) {
            existingLine.quantity += qty;
          } else {
            _cart.lines.add(CartLine(
              medication: med,
              quantity: qty,
              unitPrice: (it['price_sale'] as num?)?.toDouble(),
            ));
          }
        }
        final d = disc;
        if (isPercent) {
          _cart.globalDiscountPercent = d;
        } else {
          _cart.globalDiscountFixed = d;
        }
        _discountIsPercent = isPercent;
        _discountCtrl.text = d == 0
            ? ''
            : (d == d.roundToDouble() ? '${d.round()}' : d.toStringAsFixed(2));
        _heldSales.removeWhere((e) => '${e['id']}' == id);
      });
      // Relire la liste la plus récente pour ne pas écraser une suspension
      // créée pendant la vérification de stock (course entre actions).
      final latest = prefs.getString(_kHeldKey) ?? '[]';
      await prefs.setString(
          _kHeldKey,
          jsonEncode((jsonDecode(latest) as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .where((e) => '${e['id']}' != id)
              .toList()));
      if (!mounted) return;
      if (problems.isNotEmpty) {
        await showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Stock à corriger'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                      'Vente reprise, mais ces produits ne sont plus disponibles en quantité suffisante :'),
                  const SizedBox(height: 8),
                  for (final p in problems)
                    Text('• $p',
                        style: const TextStyle(color: AppColors.danger)),
                  const SizedBox(height: 8),
                  const Text(
                      'Ajustez les quantités avant le paiement — le stock est revérifié au moment de la validation.'),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Corriger le panier')),
            ],
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Vente suspendue reprise — vérifiez puis payez.')));
      }
    } finally {
      _resuming = false;
    }
  }

  /// Recherche avec debounce (350 ms) : sans lui, chaque frappe = 1 requête
  /// API (ancien comportement : flood réseau + jank sur bas de gamme).
  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    if (query.trim().isEmpty) {
      _emptyReloads = 0;
      _searchMedications('');
      return;
    }
    _searchDebounce = Timer(
        const Duration(milliseconds: 350), () => _searchMedications(query));
  }

  // ──────────────── DATA ────────────────

  Future<void> _loadBranches() async {
    try {
      final r = await ApiClient.instance
          .get('/branches', timeout: const Duration(seconds: 10));
      if (!mounted) return;
      if (r.success) {
        final list = (r.data as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        final auth = context.read<AuthStore>();
        setState(() {
          _branches = list;
          _branchId = auth.user?.branchId ??
              (list.isNotEmpty ? '${list[0]['id']}' : null);
        });
        if ((widget.initialPayment != null || widget.initialReceived != null) &&
            _cart.lines.isNotEmpty &&
            _branchId != null &&
            !_checkout) {
          final payment = widget.initialPayment ??
              PaymentResult.cash(
                amount: _cart.total,
                received: widget.initialReceived!,
                change: calculateChange(
                    received: widget.initialReceived!, total: _cart.total),
              );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_checkout) _checkoutFlow(payment);
          });
        }
      }
    } catch (e, stack) {
      debugPrint('[POS] _loadBranches exception: $e\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Erreur chargement branches : $e'),
          backgroundColor: AppColors.danger,
        ));
      }
    }
  }

  Future<void> _loadCustomers() async {
    try {
      final r = await ApiClient.instance.get('/customers',
          query: {'limit': 200}, timeout: const Duration(seconds: 10));
      if (!mounted) return;
      if (r.success) {
        setState(() {
          _customers = (r.data as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .toList();
        });
      }
    } catch (e, stack) {
      debugPrint('[POS] _loadCustomers exception: $e\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Erreur chargement clients : $e'),
          backgroundColor: AppColors.danger,
        ));
      }
    }
  }

  String _branchName() {
    final b = _branches.where((e) => '${e['id']}' == _branchId).firstOrNull;
    final name = b?['name'];
    return (name != null && '$name'.trim().isNotEmpty) ? '$name' : 'PHARMA+';
  }

  // ──────────────── SEARCH + FILTER ────────────────

  /// Facettes réelles : formes les plus fréquentes + disponibilité des
  /// données d'indication (carte Pathologie).
  Future<void> _loadFacets() async {
    try {
      final r = await ApiClient.instance.get('/catalog/medications/facets',
          timeout: const Duration(seconds: 10));
      if (!mounted || !r.success || r.data is! Map) return;
      final d = Map<String, dynamic>.from(r.data as Map);
      setState(() {
        _facetForms = (d['forms'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .take(11)
            .toList();
        _indicationsAvailable = ((d['indications_total'] as num?) ?? 0) > 0;
      });
      // Liste des pathologies tracees (reellement filtree cote Edge) —
      // chargee uniquement si des indications existent.
      if (_indicationsAvailable) {
        final pr = await ApiClient.instance.get(
            '/catalog/medications/pathologies',
            timeout: const Duration(seconds: 10));
        if (!mounted || !pr.success) return;
        setState(() => _pathologies = ApiList.of(pr.data));
      }
    } catch (e, stack) {
      debugPrint('[POS] _loadFacets exception: $e\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Erreur chargement facettes : $e'),
          backgroundColor: AppColors.danger,
        ));
      }
    }
  }

  Future<void> _searchMedications(String query) async {
    setState(() => _searching = true);
    try {
      final q = query.trim();
      final Map<String, dynamic> params = {'limit': 60};
      if (q.isNotEmpty) params['q'] = q;
      final form = _activeForm;
      if (form != null && form.isNotEmpty) params['form'] = 'eq.$form';
      final patho = _activePathologie;
      if (patho != null && patho.isNotEmpty) params['pathologie'] = patho;
      final result = await ApiClient.instance.get('/catalog/medications',
          query: params, timeout: const Duration(seconds: 15));
      if (!mounted) return;
      List<Map<String, dynamic>> rows;
      if (result.success) {
        _offlineMode = false;
        rows = ApiList.of(result.data);
        // Alimente le cache local pour que la recherche fonctionne hors-ligne.
        try {
          await OfflineStore.instance.saveCatalogRows(rows);
          _catalogSyncedAt = await OfflineStore.instance.catalogSyncedAt();
        } catch (_) {}
      } else if (result.error?.code == 'NETWORK_ERROR' ||
          result.error?.code == 'TIMEOUT') {
        // Hors-ligne : repli sur le catalogue mis en cache (recherche locale).
        _offlineMode = true;
        try {
          _catalogSyncedAt = await OfflineStore.instance.catalogSyncedAt();
        } catch (_) {}
        rows = await _offlineSearch(q, form);
      } else {
        rows = <Map<String, dynamic>>[];
      }
      _catalog = rows.map(Medication.fromJson).toList();
      _applyFilter();
      _loadStockForPage();
      if (mounted) setState(() => _searching = false);
      // Rechargement « cata vide » borné : max 3 tentatives, sinon boucle
      // infinie (1 req/1,2 s à vie si le catalogue est réellement vide).
      // Non déclenché hors-ligne (result non success => pas de reload).
      if (query.trim().isEmpty && _catalog.isEmpty && result.success) {
        if (_emptyReloads >= 3) return;
        _emptyReloads++;
        await Future.delayed(const Duration(milliseconds: 1200));
        if (!mounted) return;
        if (_catalog.isEmpty && !_searching) _searchMedications('');
      } else if (_catalog.isNotEmpty) {
        _emptyReloads = 0;
      }
    } catch (e, stack) {
      // Une exception Dart (pas une erreur HTTP) laisse _searching = true
      // pour toujours → gel de l'interface. On l'attrape, on réinitialise
      // l'état de chargement et on signale l'erreur sans masquer la cause.
      debugPrint('[POS] _searchMedications exception: $e\n$stack');
      if (mounted) setState(() => _searching = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Erreur de chargement du catalogue : $e'),
          backgroundColor: AppColors.danger,
        ));
      }
    }
  }

  /// Recherche locale sur le cache hors-ligne (texte + forme). Le filtre
  /// pathologie nécessite medicine_indications (vide) => ignoré offline.
  Future<List<Map<String, dynamic>>> _offlineSearch(
      String q, String? form) async {
    try {
      final cached = await OfflineStore.instance.cachedCatalog();
      final ql = q.toLowerCase();
      return cached.where((r) {
        final name = (r['name'] ?? '').toString().toLowerCase();
        final lab = (r['laboratory_name'] ?? '').toString().toLowerCase();
        final ean = (r['barcode_ean13'] ?? '').toString();
        final matchesQ = ql.isEmpty ||
            name.contains(ql) ||
            lab.contains(ql) ||
            ean.contains(q);
        final matchesForm = form == null ||
            form.isEmpty ||
            (r['form'] ?? '').toString() == form;
        return matchesQ && matchesForm;
      }).toList();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  /// Le filtre catégorie est appliqué côté serveur (param form=eq.*) :
  /// plus de filtrage local sur categoryName qui masquait des produits.
  /// Filtre aussi les produits avec stock <= 0 (rupture).
  void _applyFilter() {
    setState(() {
      _results = _catalog.where((m) {
        final stock = _stock[m.id];
        // Si le stock n'est pas encore chargé (null), on affiche le produit
        // (il sera masqué automatiquement quand le stock sera chargé s'il est à 0)
        if (stock == null) return true;
        // Masquer les produits avec stock <= 0 (rupture)
        return stock > 0;
      }).toList();
    });
  }

  /// Stock réel par lot pour les ids affichés (badge stock des cartes).
  /// Filtre aussi les produits avec stock <= 0 (rupture).
  Future<void> _loadStockForPage() async {
    final ids = _catalog
        .map((m) => m.id)
        .where((id) => !_stock.containsKey(id))
        .toList();
    if (ids.isEmpty) return;
    final r = await ApiClient.instance.get('/catalog/medications/stock',
        query: {'ids': ids.take(100).join(',')},
        timeout: const Duration(seconds: 10));
    if (!mounted || !r.success || r.data is! List) return;
    setState(() {
      // Filtrer les produits avec stock <= 0 (rupture)
      final toRemove = <String>[];
      for (final e in r.data as List) {
        if (e is Map) {
          final id = '${e['medication_id']}';
          final qty = (e['quantity'] as num?)?.toDouble() ?? 0;
          _stock[id] = qty;
          if (qty <= 0) {
            toRemove.add(id);
          }
        }
      }
      // Retirer les produits en rupture du résultat affiché
      for (final id in toRemove) {
        _catalog.removeWhere((m) => m.id == id);
        _results.removeWhere((m) => m.id == id);
      }
    });
  }

  /// Vérifie le stock avant ajout au panier. Retourne true si l'ajout est autorisé.
  /// - Stock inconnu (null) → notification « stock impossible à vérifier »
  /// - Stock = 0 → notification « stock indisponible »
  /// - Stock insuffisant → notification « stock insuffisant » avec quantités
  Future<bool> _checkStockAndAdd(Medication m, {double quantity = 1}) async {
    // S'assurer que le stock est chargé pour ce médicament
    if (!_stock.containsKey(m.id)) {
      try {
        final r = await ApiClient.instance
            .get('/catalog/medications/stock', query: {'ids': m.id});
        if (r.success && r.data is List) {
          for (final e in r.data as List) {
            if (e is Map) {
              _stock['${e['medication_id']}'] =
                  (e['quantity'] as num?)?.toDouble() ?? 0;
            }
          }
        }
      } catch (_) {}
    }

    final available = _stock[m.id];

    // Stock inconnu / non initialisé
    if (available == null) {
      _showStockNotification(
          'stock_impossible',
          'Vérification du stock impossible',
          'Impossible de vérifier le stock. Réessayez.');
      return false;
    }

    // Stock zéro
    if (available <= 0) {
      _showStockNotification('stock_zero', 'Stock indisponible',
          'Ce produit n\'est pas disponible en stock.\nStock disponible : 0');
      return false;
    }

    // Vérifier la quantité déjà dans le panier + celle qu'on ajoute
    final inCart = _cart.lines
        .where((l) => l.medication.id == m.id)
        .fold<double>(0, (sum, l) => sum + l.quantity);
    if (inCart + quantity > available) {
      _showStockNotification(
          'stock_insuffisant',
          'Stock insuffisant',
          'Quantité demandée supérieure au stock disponible.\n'
              'Demandée : ${(inCart + quantity).round()} · Disponible : ${available.round()}');
      return false;
    }

    setState(() => _cart.add(m, quantity: quantity));
    return true;
  }

  /// Affiche une notification compacte de stock en haut de l'écran POS.
  void _showStockNotification(String key, String title, String message) {
    StockNotification.show(
      context,
      key: key,
      title: title,
      message: message,
    );
  }

  /// Fiche rapide POS : infos complètes sans quitter la caisse.
  /// GET /catalog/medications/{id}/details (médicament + labo + stock +
  /// provenance + référence liée), fallback sur les données locales.
  Future<void> _showQuickInfo(Medication m) async {
    Map<String, dynamic>? details;
    final r = await ApiClient.instance.get(
        '/catalog/medications/${m.id}/details',
        timeout: const Duration(seconds: 10));
    if (r.success && r.data is Map) {
      details = Map<String, dynamic>.from(r.data as Map);
    }
    if (!mounted) return;
    final med = details?['medication'] as Map<String, dynamic>? ??
        <String, dynamic>{
          'name': m.name,
          'dci': m.dci,
          'dosage': m.dosage,
          'form': m.form,
          'presentation': m.presentation,
          'laboratory_name': m.laboratoryName,
          'therapeutic_class': m.therapeuticClass,
          'substance_active': m.substanceActive,
          'barcode_ean13': m.barcodeEan13,
          'price_sale': m.priceSale,
          'photo_url': m.photoUrl,
          'image_status': m.imageStatus,
        };
    final lab = details?['laboratory'] as Map<String, dynamic>?;
    final prov = details?['provenance'] as Map<String, dynamic>?;
    final quickPhotoUrl = (med['photo_url'] ?? m.photoUrl) as String?;
    final quickPhotoStatus = (med['image_status'] ?? m.imageStatus) as String?;
    String v(Object? x) =>
        (x == null || '$x'.trim().isEmpty) ? 'Non renseigné' : '$x';
    String row(String k, Object? val) => '$k : ${v(val)}';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.pharmaSurface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PosProductThumb(
                    image: quickPhotoUrl,
                    status: quickPhotoStatus,
                    size: 64,
                    semanticLabel: v(med['name']),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(v(med['name']),
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800)),
                    ),
                  ),
                  IconButton(
                      icon: const Icon(Icons.close_rounded,
                          color: AppColors.pharmaMuted, size: 20),
                      onPressed: () => Navigator.pop(context)),
                ],
              ),
            const SizedBox(height: 6),
            Text(
              [
                row('DCI', med['dci']),
                row('Dosage', med['dosage']),
                row('Forme', med['form']),
                row('Présentation', med['presentation']),
                row('Laboratoire', lab?['name'] ?? med['laboratory_name']),
                row('Classe thérapeutique', med['therapeutic_class']),
                row('Substance active', med['substance_active']),
                row('EAN', med['barcode_ean13']),
                'PPV : ${Fmt.money((med['price_sale'] as num?)?.toDouble() ?? m.priceSale)}',
                row('Pathologie', 'Données non disponibles'),
                row('Source', prov?['source_name'] ?? prov?['source_url']),
                'Stock : ${_stock[m.id]?.round().toString() ?? 'Non renseigné'}',
              ].join('\n'),
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontSize: 12,
                  height: 1.7),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: AppColors.emerald,
                    foregroundColor: Colors.white),
                icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                label: const Text('Ajouter au panier'),
                onPressed: () async {
                  Navigator.pop(context);
                  await _checkStockAndAdd(m);
                },
              ),
            ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _scan() async {
    final code =
        await BarcodeScannerSheet.show(context, title: 'Scanner produit');
    if (code != null) await _addScannedToCart(code);
  }

  /// SCAN CONTINU POS : l'écran caméra reste ouvert, chaque lecture ajoute
  /// le produit au panier (encaissement rapide d'un caddy entier).
  Future<void> _scanContinuous() async {
    await BarcodeScannerSheet.showContinuous(context,
        title: 'Scan continu (panier)',
        onScan: (result) => _addScannedToCart(result, continuous: true));
  }

  /// Ajout au panier d'un produit scanné (mode simple ou continu).
  Future<void> _addScannedToCart(ScanResult scanned,
      {bool continuous = false}) async {
    final lookup = scanned.lookupCode.trim();
    if (lookup.isEmpty || !mounted) return;
    final result = await ApiClient.instance.get(
      '/catalog/medications/barcode/${Uri.encodeComponent(lookup)}',
      timeout: const Duration(seconds: 10),
    );
    if (!mounted) return;
    final medication = result.data;
    if (!result.success || medication == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(continuous
                ? 'Produit non reconnu ($lookup) — ignoré.'
                : S.t('unknownBarcode', context.read<AuthStore>().locale))),
      );
      return;
    }
    final medMap = medication is Map
        ? Map<String, dynamic>.from(medication)
        : <String, dynamic>{};
    final med = Medication.fromJson(medMap);
    final added = await _checkStockAndAdd(med);
    if (!added || !mounted) return;
    if (continuous) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 1),
          content:
              Text('+ ${med.name} — panier : ${_cart.lines.length} ligne(s)')));
    }
  }

  // ──────────────── PAYMENT + CHECKOUT ────────────────

  bool get _cashSufficient =>
      isPaymentSufficient(received: _received, total: _cart.total) ||
      _paymentMode != 'cash';

  /// Monnaie rendue arrondie au centime, comme le serveur (change_amount).
  double get _change =>
      calculateChange(received: _received, total: _cart.total);
  double get _due => remainingDue(received: _received, total: _cart.total);

  void _setReceived(String v) {
    _received = double.tryParse(v.replaceAll(',', '.')) ?? 0;
    // Notifie uniquement les widgets « monnaie / Payer » (ValueListenableBuilder)
    // au lieu de setState() qui reconstruirait toute la page POS.
    _receivedVN.value = _received;
  }

  void _quickReceived(double v) {
    final next = v == _cart.total ? v : _received + v;
    _receivedCtrl.text = next == next.roundToDouble()
        ? next.round().toString()
        : next.toStringAsFixed(2);
    _received = next;
    _receivedVN.value = next;
  }

  Future<void> _confirmPayment() async {
    if (_cart.isEmpty || _checkout) return;
    final auth = context.read<AuthStore>();
    if (_branchId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('selectBranch', auth.locale))),
      );
      return;
    }
    PaymentResult pay;
    if (_paymentMode == 'cash') {
      if (!_cashSufficient) {
        // Feedback explicite : le bouton ne doit JAMAIS sembler « mort ».
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  'Montant reçu insuffisant — reste ${Fmt.money(_due)} MAD à payer')),
        );
        return;
      }
      pay = PaymentResult.cash(
          amount: _cart.total, received: _received, change: _change);
    } else if (_paymentMode == 'visa') {
      pay = PaymentResult.card(amount: _cart.total, cardType: 'visa');
    } else {
      pay = PaymentResult.card(amount: _cart.total, cardType: 'mastercard');
    }
    await _checkoutFlow(pay);
  }

  // ── PHASE 4 : navigation clavier professionnelle (F2/F4/F9/Échap/Ctrl+F) ──

  /// F2 / Ctrl+F : focus sur la recherche produit, avec sélection du texte
  /// existant pour une frappe directe (clavier ou scanner HID).
  void _focusSearch() {
    _searchFocus.requestFocus();
    final text = _search.text;
    if (text.isNotEmpty) {
      _search.selection =
          TextSelection(baseOffset: 0, extentOffset: text.length);
    }
  }

  /// Échap : « annuler l'action en cours » — vide la recherche et rend le
  /// focus à la page. Dans une modale, Échap ferme D'ABORD la modale
  /// (comportement Flutter standard, prioritaire sur ce handler) : aucun
  /// risque d'effacement accidentel pendant une opération.
  void _onEscapePos() {
    if (_search.text.isNotEmpty) {
      _search.clear();
      _onSearchChanged('');
    }
    if (_searchFocus.hasFocus) _searchFocus.unfocus();
  }

  /// F4 : sélection rapide du client. Le menu déroulant intégré reste
  /// utilisable au tactile ; cette feuille apporte un parcours clavier natif
  /// (Tab + flèches + Entrée) et un balayage rapide de la liste.
  Future<void> _showCustomerPicker() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.menu,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(children: const [
                Icon(Icons.person_outline_rounded,
                    size: 18, color: AppColors.pharmaGold),
                SizedBox(width: 8),
                Text('Sélection du client',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w700)),
              ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.storefront_rounded,
                        size: 20, color: AppColors.pharmaMuted),
                    title: const Text('Client comptoir',
                        style: TextStyle(color: Colors.white, fontSize: 13)),
                    selected: _customerId == null,
                    onTap: () => Navigator.pop(sheetCtx, ''),
                  ),
                  ..._customers.map((c) {
                    final id = '${c['id']}';
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.person_rounded,
                          size: 20, color: AppColors.pharmaMuted),
                      title: Text(
                        '${c['first_name'] ?? ''} ${c['last_name'] ?? ''}'
                            .trim(),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      selected: _customerId == id,
                      onTap: () => Navigator.pop(sheetCtx, id),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || picked == null) return; // null = fermeture sans choix
    setState(() => _customerId = picked.isEmpty ? null : picked);
  }

  /// Aide raccourcis (bouton clavier de la barre du POS) — les raccourcis
  /// sont documentés DANS l'interface comme exigé par la mission.
  void _showKeyboardHelp() {
    showDialog<void>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        backgroundColor: AppColors.menu,
        title: Row(children: const [
          Icon(Icons.keyboard_alt_outlined, color: AppColors.pharmaGold),
          SizedBox(width: 10),
          Text('Raccourcis clavier',
              style: TextStyle(color: Colors.white, fontSize: 16)),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _shortcutRow(
                'F2 / Ctrl+F', 'Recherche produit (focus + sélection)'),
            _shortcutRow('F4', 'Sélection du client'),
            _shortcutRow('F9', 'Encaisser la vente'),
            _shortcutRow('Échap', 'Vider la recherche / annuler'),
            _shortcutRow('Tab / Maj+Tab', 'Champ suivant / précédent'),
            _shortcutRow('↓', 'Aller aux résultats depuis la recherche'),
            _shortcutRow(
                'Scanner USB (HID)', 'Code EAN + Entrée → ajout au panier'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  Widget _shortcutRow(String keys, String action) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 150,
              child: Text(keys,
                  style: const TextStyle(
                      color: AppColors.pharmaGold,
                      fontSize: 12,
                      fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: Text(action,
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ),
          ],
        ),
      );

  /// PHASE 4 : scanner HID / USB (wedge clavier) — le lecteur saisit le code
  /// dans le champ de recherche puis envoie « Entrée ». Un code
  /// exclusivement numérique (≥ 8 caractères : EAN-13, GTIN, code nu) suit le
  /// MÊME flux que le scan caméra (recherche par code-barres + contrôle de
  /// stock → un seul ajout par Entrée, pas de doublon), puis le champ est
  /// vidé en conservant le focus pour le scan suivant. La saisie libre
  /// (texte) reste une recherche classique inchangée.
  Future<void> _onSearchSubmitted(String value) async {
    final code = value.trim();
    if (code.length < 8 || !RegExp(r'^\d+$').hasMatch(code)) return;
    await _addScannedToCart(ScanResult(code, BarcodeFormat.ean13));
    if (mounted && _search.text == code) {
      _search.clear();
      _onSearchChanged('');
    }
  }

  Future<void> _checkoutFlow([PaymentResult? payment]) async {
    if (_cart.isEmpty || _checkout) return;
    final auth = context.read<AuthStore>();
    if (_branchId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('selectBranch', auth.locale))),
      );
      return;
    }
    setState(() => _checkout = true);
    // Feedback IMMEDIAT (avant la réponse réseau) : le bouton ne doit
    // jamais sembler « mort » pendant l'enregistrement.
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Enregistrement de la vente…')),
    );
    try {
      final pay = payment ??
          PaymentResult.cash(
              amount: _cart.total, received: _cart.total, change: 0);
      // Identifiant unique de vente (idempotence hors-ligne) : le serveur
      // refuse tout doublon → une vente n'est JAMAIS enregistrée 2 fois.
      // On conserve la chaîne COMPLÈTE (millis + aléa) SANS .hashCode :
      // hashCode réduit à un entier 32-bit signé (valeurs négatives) et peut
      // entrer en collision entre deux ventes → la seconde serait refusée à
      // tort par l'idempotence. nextInt(max) exige 0 < max < 2^32 ; sur Web
      // (dart2js) `1 << 32` vaut 0 → RangeError, d'où 2^31-1.
      final clientSaleId =
          '${DateTime.now().millisecondsSinceEpoch}-${math.Random().nextInt(0x7fffffff)}';
      final saleBody = <String, dynamic>{
        'branchId': _branchId,
        'saleType': 'pos',
        'clientSaleId': clientSaleId,
        'items': _cart.lines.map((l) => l.toPayload()).toList(),
        if (_cart.globalDiscountPercent > 0)
          'discount_percent': _cart.globalDiscountPercent,
        if (_cart.globalDiscountFixed > 0)
          'discount_amount': _cart.globalDiscountFixed,
        if (_customerId != null) 'customerId': _customerId,
        'payments': [pay.toPayload()],
      };
      final result = await ApiClient.instance
          .post('/sales', body: saleBody, timeout: const Duration(seconds: 60));
      if (result.success) {
        final change = pay.change ??
            calculateChange(received: pay.amount, total: _cart.total);
        final lines = _cart.lines
            .map((l) => CartLineLike(
                  name: l.medication.name,
                  quantity: l.quantity,
                  unitPrice: l.unitPrice,
                  tvaRate: l.tvaRate,
                ))
            .toList();
        final gdp = _cart.globalDiscountPercent;
        final discountAmount = _totals.discount;
        final pharmacyName = _branchName();
        final saleNumber = (result.data is Map)
            ? '${(result.data as Map)['number'] ?? ''}'
            : '';
        _cart.clear();
        _received = 0;
        _receivedVN.value = 0;
        _receivedCtrl.clear();
        _paymentMode = 'cash';
        // Invalider le cache Sales Intelligence : la vente confirmée doit
        // apparaître immédiatement dans les KPI et la liste des transactions.
        SalesDayController.invalidateAllCaches();
        if (mounted) {
          final msg = (pay.method == 'card'
                  ? '${S.t('saleSuccess', auth.locale)} · Carte ${pay.cardType ?? ''}'
                  : change > 0
                      ? '${S.t('saleSuccess', auth.locale)} · Monnaie : ${Fmt.money(change)} MAD'
                      : S.t('saleSuccess', auth.locale)) +
              (saleNumber.isNotEmpty ? ' · $saleNumber' : '');
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              duration: const Duration(seconds: 6), content: Text(msg)));
          ReceiptPdf.printSaleReceipt(
            lines: lines,
            pharmacyName: pharmacyName,
            locale: auth.locale,
            globalDiscountPercent: gdp,
            globalDiscountAmount: discountAmount,
            amountReceived: pay.received ?? pay.amount,
            change: change,
          );
        }
      } else if (result.error?.code == 'NETWORK_ERROR') {
        // File hors-ligne : vente COMPLÈTE (articles + remise + paiement),
        // jamais perdue, rejeu idempotent grâce à clientSaleId.
        await OfflineStore.instance.savePendingSale(
          'sale-$clientSaleId',
          saleBody,
        );
        await OfflineStore.instance
            .enqueue(method: 'POST', path: '/sales', body: saleBody);
        _cart.clear();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(S.t('offline', auth.locale))));
        }
      } else {
        // DIALOG PERSISTANT : une erreur de vente doit être LUE, jamais
        // un SnackBar éphémère que l'opérateur rate pendant la caisse.
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Vente non enregistrée'),
              content: Text(result.error?.readableMessage ??
                  'Erreur serveur (code ${result.statusCode}).'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK — réessayer')),
              ],
            ),
          );
        }
      }
    } catch (e) {
      // EXCEPTION VISIBLE EN DIALOG (jamais masquée) : le texte exact
      // permet de corriger la cause racine au retour utilisateur.
      debugPrint('[POS] _checkoutFlow exception: $e');
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Erreur de vente'),
            content: Text('$e'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkout = false);
    }
  }

  // ──────────────── BUILD ────────────────

  // ──────────────── CAISSE : sessions (phases 9-12) ────────────────
  Future<void> _showCaisseDialog() async {
    if (_branchId == null) return;
    final summary = await CashSessionService.openSession(branchId: _branchId);
    if (!mounted) return;
    if (summary == null) {
      await _openCashSessionDialog();
    } else {
      await _cashSessionManagerDialog(summary);
    }
    if (mounted) setState(() {});
  }

  Future<void> _openCashSessionDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.pharmaSurface,
        title: const Text('Ouverture de caisse',
            style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
                'Crée une session unique (numéro, date, utilisateur, statut OUVERTE).',
                style: TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*[.,]?\d*')),
              ],
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Montant initial (MAD)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Ouvrir')),
        ],
      ),
    );
    if (ok != true) return;
    final initial = _parseAmount(ctrl.text);
    final done = await CashSessionService.open(
        branchId: _branchId!, initialCash: initial);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text(done ? 'Caisse ouverte · $initial MAD' : "Échec d'ouverture"),
        backgroundColor: done ? AppColors.success : AppColors.danger,
      ));
    }
  }

  Widget _cashRow(String label, String value, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    color: Colors.white70,
                    fontWeight: bold ? FontWeight.w800 : null)),
            Text(value,
                style: TextStyle(
                    color: Colors.white,
                    fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
          ],
        ),
      );

  Future<void> _cashSessionManagerDialog(Map<String, dynamic> summary) async {
    final session = summary['session'] as Map<String, dynamic>;
    final sessionId = session['id'] as String;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.pharmaSurface,
        title: Text('Caisse ${session['number'] ?? ''}',
            style: const TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _cashRow('Ventes', '${summary['salesCount']}'),
              _cashRow('Total ventes', '${summary['salesTotal']} MAD'),
              _cashRow('Espèces', '${summary['cashSales']} MAD'),
              _cashRow('Visa', '${summary['cardVisa']} MAD'),
              _cashRow('Mastercard', '${summary['cardMastercard']} MAD'),
              _cashRow('Autres', '${summary['otherPayments']} MAD'),
              _cashRow('Entrées', '${summary['entries']} MAD'),
              _cashRow('Sorties', '${summary['exits']} MAD'),
              _cashRow('Remboursements', '${summary['refunds']} MAD'),
              const Divider(),
              _cashRow('Espèces théoriques', '${summary['expectedCash']} MAD',
                  bold: true),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fermer la fenêtre')),
          TextButton(
              onPressed: () async {
                Navigator.pop(context);
                await _cashEventDialog(sessionId, 'entry');
              },
              child: const Text('Entrée')),
          TextButton(
              onPressed: () async {
                Navigator.pop(context);
                await _cashEventDialog(sessionId, 'exit');
              },
              child: const Text('Sortie')),
          FilledButton(
              onPressed: () async {
                Navigator.pop(context);
                await _closeCashSessionDialog(summary);
              },
              child: const Text('Fermer la caisse')),
        ],
      ),
    );
  }

  Future<void> _cashEventDialog(String sessionId, String type) async {
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final label = type == 'entry' ? 'Entrée de caisse' : 'Sortie de caisse';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.pharmaSurface,
        title: Text(label, style: const TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amountCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*[.,]?\d*')),
              ],
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Montant (MAD)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(labelText: 'Note (optionnel)'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Enregistrer')),
        ],
      ),
    );
    if (ok != true) return;
    final amount = _parseAmount(amountCtrl.text);
    if (amount <= 0) return;
    final done = await CashSessionService.addEvent(
      sessionId: sessionId,
      eventType: type,
      amount: amount,
      note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(done ? '$label enregistrée' : 'Échec enregistrement'),
        backgroundColor: done ? AppColors.success : AppColors.danger,
      ));
    }
  }

  Future<void> _closeCashSessionDialog(Map<String, dynamic> summary) async {
    final session = summary['session'] as Map<String, dynamic>;
    final sessionId = session['id'] as String;
    final expected = (summary['expectedCash'] as num?)?.toDouble() ?? 0;
    final ctrl = TextEditingController(text: expected.toStringAsFixed(2));
    double diff = 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: AppColors.pharmaSurface,
          title: const Text('Fermeture de caisse',
              style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _cashRow(
                  'Espèces théoriques', '${expected.toStringAsFixed(2)} MAD'),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'^\d*[.,]?\d*')),
                ],
                autofocus: true,
                onChanged: (v) {
                  final counted = _parseAmount(v);
                  setState(() => diff = counted - expected);
                },
                decoration:
                    const InputDecoration(labelText: 'Espèces comptées (MAD)'),
              ),
              const SizedBox(height: 12),
              _cashRow('ÉCART (réel − théorique)',
                  '${diff >= 0 ? '+' : ''}${diff.toStringAsFixed(2)} MAD',
                  bold: true),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Annuler')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Clôturer')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final counted = _parseAmount(ctrl.text);
    final result = await CashSessionService.close(
        sessionId: sessionId, countedCash: counted);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(result != null
            ? 'Caisse fermée · Écart : ${result['difference']} MAD (historisé)'
            : 'Échec de fermeture'),
        backgroundColor: result != null ? AppColors.success : AppColors.danger,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    // PHASE 4 (mission 08/11) : navigation clavier professionnelle du POS.
    // Tab / Shift+Tab restent gérés nativement par Flutter (parcours de
    // champs) — ils ne sont volontairement PAS détournés ici. F2/F4/F9,
    // Ctrl+F (⌘F sur Mac) et Échap sont câblés sur la page entière ; les
    // feuilles modales (route poussée au-dessus) conservent le comportement
    // Flutter standard (Échap ferme d'abord la modale).
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.f2): _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.f4): _showCustomerPicker,
        const SingleActivator(LogicalKeyboardKey.f9): _confirmPayment,
        const SingleActivator(LogicalKeyboardKey.escape): _onEscapePos,
        // NOTE : la flèche ↓ n'est PAS interceptée globalement. Un binding
        // page entière empêchait le curseur de se déplacer dans les champs
        // « Montant reçu » / « Remise » sans offrir de navigation réelle
        // dans les résultats (_searchArrowDown ne faisait que unfocus()).
      },
      child: Focus(
        // Pas d'autofocus ici : le focus initial doit aller directement au
        // champ de recherche, sinon le premier scan HID est perdu.
        child: _buildPosScaffold(locale),
      ),
    );
  }

  Widget _buildPosScaffold(String locale) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: Text(S.t('pos', locale)),
        actions: [
          IconButton(
            tooltip:
                'Raccourcis clavier (F2 recherche · F4 client · F9 encaisser · Échap annuler)',
            icon: const Icon(Icons.keyboard_alt_outlined,
                color: Colors.white70, size: 20),
            onPressed: _showKeyboardHelp,
          ),
          IconButton(
            tooltip: 'Caisse',
            icon: const Icon(Icons.point_of_sale_rounded,
                color: Color(0xFFE9C873)),
            onPressed: _branchId == null ? null : _showCaisseDialog,
          ),
          if (_branches.isNotEmpty)
            DropdownButton<String>(
              value: _branchId,
              hint: Text(S.t('branch', locale)),
              underline: const SizedBox.shrink(),
              items: _branches
                  .map((b) => DropdownMenuItem(
                      value: '${b['id']}',
                      child: Text('${b['name'] ?? b['code']}')))
                  .toList(),
              onChanged: (v) => setState(() => _branchId = v),
            ),
        ],
      ),
      body: Stack(
        children: [
          // Fond ADAPTIF : marbre (thème principal) en clair,
          // image pharmacie (scene) en sombre - la texture graphite est
          // remplacee par l'image pharmacie dans la partie sombre.
          Positioned.fill(
            child: Theme.of(context).brightness == Brightness.dark
                ? Image.asset(
                    'assets/images/background.webp',
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const ColoredBox(color: Color(0xFF12171B)),
                  )
                : const MarbleBackground(dark: false),
          ),
          Positioned.fill(
            child: GestureDetector(
              onTap: () => FocusScope.of(context).unfocus(),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth > 768;
                  // ── PC/Mac : deux colonnes, boutons fixés en bas de la colonne droite ──
                  if (isWide) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ── GAUCHE : scrollable ──
                          Expanded(
                            flex: 5,
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildSearchRow(locale),
                                  const SizedBox(height: 8),
                                  _buildCategoriesGrid(locale,
                                      aspectRatio: 3.5),
                                  const SizedBox(height: 10),
                                  _buildResultsTable(locale),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          // ── DROITE : scroll + boutons fixes en bas ──
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: SingleChildScrollView(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        _buildHeldSales(locale),
                                        _buildClientRow(locale),
                                        const SizedBox(height: 8),
                                        _buildDiscountRow(locale),
                                        const SizedBox(height: 8),
                                        _buildTotals(locale),
                                        const SizedBox(height: 10),
                                        _buildPaymentMode(locale),
                                        const SizedBox(height: 8),
                                        if (_paymentMode == 'cash' &&
                                            !_cart.isEmpty)
                                          _buildCashReceived(locale),
                                        if (_paymentMode == 'cash' &&
                                            !_cart.isEmpty)
                                          const SizedBox(height: 12),
                                      ],
                                    ),
                                  ),
                                ),
                                // ── Boutons fixes en bas de la colonne droite ──
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: AppColors.pharmaSurface
                                        .withValues(alpha: 0.92),
                                    border: Border(
                                      top: BorderSide(
                                          color: AppColors.goldBorder
                                              .withValues(alpha: 0.3)),
                                    ),
                                  ),
                                  child: _buildActions(locale),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  // ── Mobile/Tablet : scroll + boutons fixes en bas ──
                  return Column(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildSearchRow(locale),
                              const SizedBox(height: 8),
                              _buildCategoriesGrid(locale),
                              const SizedBox(height: 10),
                              _buildResultsTable(locale),
                              const SizedBox(height: 10),
                              _buildHeldSales(locale),
                              _buildClientRow(locale),
                              const SizedBox(height: 8),
                              _buildDiscountRow(locale),
                              const SizedBox(height: 8),
                              _buildTotals(locale),
                              const SizedBox(height: 10),
                              _buildPaymentMode(locale),
                              const SizedBox(height: 8),
                              if (_paymentMode == 'cash' && !_cart.isEmpty)
                                _buildCashReceived(locale),
                              if (_paymentMode == 'cash' && !_cart.isEmpty)
                                const SizedBox(height: 12),
                            ],
                          ),
                        ),
                      ),
                      // ── Boutons fixes en bas ──
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color:
                              AppColors.pharmaSurface.withValues(alpha: 0.92),
                          border: Border(
                            top: BorderSide(
                                color: AppColors.goldBorder
                                    .withValues(alpha: 0.3)),
                          ),
                        ),
                        child: _buildActions(locale),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 2 : RECHERCHE + SCANNER (sous la barre)
  // ══════════════════════════════════════════
  // ══════════════════════════════════════════
  //  VENTES SUSPENDUES (reprise côté POS complet)
  // ══════════════════════════════════════════
  Widget _buildHeldSales(String locale) {
    if (_heldSales.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF232B31),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF3A424A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('VENTES SUSPENDUES (${_heldSales.length})',
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: AppColors.pharmaGold,
                  letterSpacing: 0.5)),
          const SizedBox(height: 6),
          for (final h in _heldSales)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  const Icon(Icons.pause_circle_outline_rounded,
                      size: 16, color: Color(0xFFB98A1F)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Tooltip(
                      message: _heldDetails(h),
                      waitDuration: const Duration(milliseconds: 400),
                      child: Text(
                        _heldSummary(h),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _resumeHeld('${h['id']}'),
                    child: const Text('Reprendre',
                        style: TextStyle(
                            fontSize: 11, color: AppColors.sageGreen)),
                  ),
                  IconButton(
                    tooltip: 'Supprimer la vente suspendue',
                    visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
                    icon: const Icon(Icons.delete_outline_rounded,
                        size: 15, color: AppColors.danger),
                    onPressed: () => _dropHeld('${h['id']}'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _heldSummary(Map<String, dynamic> h) {
    final items = h['items'] as List? ?? const [];
    var qty = 0;
    final names = <String>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      qty += ((raw['qty'] as num?)?.toInt() ?? 0);
      final name = '${raw['name'] ?? ''}'.trim();
      if (name.isNotEmpty) names.add(name);
    }
    final products = names.isEmpty
        ? '${items.length} produit(s)'
        : names.length <= 2
            ? names.join(', ')
            : '${names.first} +${names.length - 1}';
    var when = '${h['savedAt'] ?? ''}';
    if (when.length > 16) when = when.replaceFirst('T', ' ').substring(0, 16);
    return '$qty art. · $products · $when';
  }

  String _heldDetails(Map<String, dynamic> h) {
    final items = h['items'] as List? ?? const [];
    final parts = <String>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? ''}'.trim();
      final q = (raw['qty'] as num?)?.toInt() ?? 0;
      if (name.isNotEmpty) parts.add('$name × $q');
    }
    var when = '${h['savedAt'] ?? ''}';
    if (when.length > 16) when = when.replaceFirst('T', ' ').substring(0, 16);
    return '${parts.isEmpty ? 'Vente suspendue' : parts.join('\n')}\nSuspendue le $when';
  }

  Widget _buildSearchRow(String locale) {
    return Column(
      children: [
        // ── Barre de recherche (≤ 380 px : règle des 10 cm) ──
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              // Correctif P0 : le lecteur HID (wedge clavier) émet vers le
              // widget focalisé. Sans autofocus ici, le premier EAN allait au
              // Focus générique de la page et était perdu.
              autofocus: true,
              onChanged: _onSearchChanged,
              // PHASE 4 : le scanner HID (wedge clavier) saisit l'EAN puis
              // envoie « Entrée » — onSubmitted route le code vers le même
              // flux que le scan caméra (voir _onSearchSubmitted).
              onSubmitted: _onSearchSubmitted,
              // PHASE 4 corr. : Échap est géré par le CallbackShortcuts de la
              // page (_onEscapePos). La flèche ↓ reste au comportement natif
              // (curseur dans le champ). L'ancien RawKeyboardListener partageait
              // _searchFocus entre
              // Focus + RawKeyboardListener + TextField (assertion child != this
              // → exception à la construction, cause du gel).
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: InputDecoration(
                hintText: S.t('search', locale),
                prefixIcon: const Icon(Icons.search,
                    color: AppColors.pharmaMuted, size: 20),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : null,
                fillColor: AppColors.pharmaSurface,
                filled: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.goldBorder)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.goldBorder)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.pharmaGold)),
              ),
            ),
          ),
        ),
        // ── Bandeau hors-ligne : signale que prix/stock ne sont pas garantis
        // à jour (données servies depuis le cache local, dernière synchro). ──
        if (_offlineMode)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0x26FF9800), // orange ~15% opacité
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.orangeAccent),
            ),
            child: Row(children: [
              const Icon(Icons.cloud_off, size: 15, color: Colors.orangeAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _catalogSyncedAt != null
                      ? '${S.t('offline', locale)} — '
                          'données du ${_catalogSyncedAt!.hour.toString().padLeft(2, '0')}:'
                          '${_catalogSyncedAt!.minute.toString().padLeft(2, '0')} '
                          '(prix/stock non garantis à jour)'
                      : '${S.t('offline', locale)} — cache local '
                          '(prix/stock non garantis à jour)',
                  style:
                      const TextStyle(fontSize: 11, color: Colors.orangeAccent),
                ),
              ),
            ]),
          ),
        const SizedBox(height: 8),
        // ── Scanner sous la barre (simple + continu) ──
        Row(children: [
          Expanded(
            child: InkWell(
              onTap: _scan,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF232B31), Color(0xFF171D22)],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.goldBorder),
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.qr_code_scanner_rounded,
                        color: Color(0xFFE9C873), size: 20),
                    SizedBox(width: 8),
                    Text('Scanner un produit',
                        style: TextStyle(
                            color: Color(0xFFE9C873),
                            fontSize: 13,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: _scanContinuous,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF232B31), Color(0xFF171D22)],
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.goldBorder),
              ),
              child: const Row(children: [
                Icon(Icons.all_inclusive_rounded,
                    color: Color(0xFFE9C873), size: 20),
                SizedBox(width: 6),
                Text('Continu',
                    style: TextStyle(
                        color: Color(0xFFE9C873),
                        fontSize: 13,
                        fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ]),
      ],
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 3 : CATÉGORIES 3D (facettes réelles)
  // ══════════════════════════════════════════
  Widget _buildCategoriesGrid(String locale, {double aspectRatio = 1.0}) {
    // Cartes = formes réelles du catalogue (avec comptage), pas de
    // catégories théoriques en dur.
    final cards = <(String, String?)>[
      ('Tous', null),
      for (final f in _facetForms) ('${f['value']}', '${f['value']}'),
      ('Pathologie', 'pathologie'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          S.t('categories', locale),
          style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.pharmaMuted),
        ),
        const SizedBox(height: 6),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: aspectRatio,
          ),
          itemCount: cards.length,
          itemBuilder: (context, index) {
            final (label, form) = cards[index];
            final isPatho = form == 'pathologie';
            final active = !isPatho && form != null && _activeForm == form;
            final tile = PosCategoryTile(
              label: label,
              selected: active,
              onTap: isPatho
                  ? () {
                      if (!_indicationsAvailable) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text(
                                'Données non disponibles : aucune indication/pathologie enregistrée.')));
                        return;
                      }
                      _pickPathologie(context);
                    }
                  : () {
                      setState(() {
                        _activeForm = active ? null : form;
                      });
                      _search.clear();
                      _searchMedications('');
                    },
            );
            if (!isPatho) return tile;
            return Opacity(
                opacity: _indicationsAvailable ? 1 : 0.45, child: tile);
          },
        ),
        if (_activePathologie != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Chip(
                  label: Text('Pathologie : $_activePathologie',
                      style: const TextStyle(fontSize: 11)),
                  onDeleted: () {
                    setState(() => _activePathologie = null);
                    _searchMedications('');
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// Choix d'une pathologie parmi les valeurs tracees (table
  /// medicine_indications). Aucune donnee fabriquee : liste vide =
  /// message honnete, aucun filtre applique.
  Future<void> _pickPathologie(BuildContext context) async {
    if (_pathologies.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Aucune pathologie enregistrée pour le moment.')));
      return;
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Filtrer par pathologie',
                  style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            for (final p in _pathologies)
              ListTile(
                dense: true,
                title: Text('${p['pathologie']}'),
                trailing: Text('${p['count'] ?? 0}',
                    style: const TextStyle(color: AppColors.textMuted)),
                onTap: () => Navigator.pop(ctx, '${p['pathologie']}'),
              ),
          ],
        ),
      ),
    );
    if (choice == null || choice.isEmpty || !mounted) return;
    setState(() {
      _activeForm = null;
      _activePathologie = choice;
    });
    _search.clear();
    _searchMedications('');
  }

  // ══════════════════════════════════════════
  //  SECTION 4 : TABLEAU PRODUIT / QTÉ / TOTAL
  // ══════════════════════════════════════════
  Widget _buildResultsTable(String locale) {
    if (_cart.isEmpty && _results.isEmpty && !_searching) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: AppColors.pharmaSurface.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(14),
          border:
              Border.all(color: AppColors.goldBorder.withValues(alpha: 0.4)),
        ),
        child: const Center(
          child: Text('Recherchez ou scannez un produit pour commencer',
              style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: AppColors.pharmaSurface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.goldBorder.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Header ──
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.pharmaGold.withValues(alpha: 0.12),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(14)),
            ),
            child: const Row(
              children: [
                Expanded(
                    flex: 4,
                    child: Row(
                      children: [
                        SizedBox(width: 46),
                        Expanded(
                          child: Text('PRODUIT',
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.pharmaGold,
                                  letterSpacing: 0.5)),
                        ),
                      ],
                    )),
                Expanded(
                    flex: 2,
                    child: Text('QTÉ',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: AppColors.pharmaGold,
                            letterSpacing: 0.5))),
                Expanded(
                    flex: 2,
                    child: Text('TOTAL',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: AppColors.pharmaGold,
                            letterSpacing: 0.5))),
                SizedBox(width: 24),
              ],
            ),
          ),
          // ── Cart lines ──
          if (_cart.isEmpty && _searching)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.emerald)),
            )
          else if (_cart.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: Text('Panier vide — ajoutez un produit',
                    style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.4),
                        fontSize: 11)),
              ),
            )
          else
            ...List.generate(_cart.lines.length, (i) {
              final line = _cart.lines[i];
              return _ProductRow(
                name: line.medication.name,
                photoUrl: line.medication.photoUrl,
                imageStatus: line.medication.imageStatus,
                qty: line.quantity.round(),
                lineTotal: line.total,
                onMinus: () {
                  setState(() {
                    if (line.quantity > 1) {
                      line.quantity -= 1;
                    } else {
                      _cart.removeLine(line.medication.id);
                    }
                  });
                },
                onPlus: () {
                  final stock = _stock[line.medication.id];
                  if (stock != null && line.quantity + 1 > stock) {
                    _showStockNotification(
                        'stock_insuffisant',
                        'Stock insuffisant',
                        'Quantité demandée supérieure au stock disponible.\n'
                            'Demandée : ${(line.quantity + 1).round()} · Disponible : ${stock.round()}');
                    return;
                  }
                  setState(() => line.quantity += 1);
                },
                onDelete: () =>
                    setState(() => _cart.removeLine(line.medication.id)),
              );
            }),
          // ── Search results to add ──
          if (_results.isNotEmpty)
            ...List.generate(_results.length, (i) {
              final m = _results[i];
              final stockQty = _stock[m.id];
              final meta = [
                if ((m.laboratoryName ?? '').trim().isNotEmpty)
                  m.laboratoryName!,
                if ((m.dosage ?? '').trim().isNotEmpty) m.dosage!,
                if ((m.form ?? '').trim().isNotEmpty) m.form!,
                if ((m.presentation ?? '').trim().isNotEmpty) m.presentation!,
              ].join(' · ');
              return InkWell(
                onTap: () => _checkStockAndAdd(m),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(
                            color: Colors.white.withValues(alpha: 0.06))),
                  ),
                  child: Row(
                    children: [
                      _PosProductThumb(
                        image: m.photoUrl,
                        status: m.imageStatus,
                        size: 28,
                        semanticLabel: m.name,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tooltip(
                              message: m.name,
                              waitDuration: const Duration(milliseconds: 500),
                              child: Text(m.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600)),
                            ),
                            if (meta.isNotEmpty)
                              Text(meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color:
                                          Colors.white.withValues(alpha: 0.45),
                                      fontSize: 9.5)),
                            Text(
                                'PPV ${Fmt.money(m.priceSale)}  ·  Stock : ${stockQty == null ? 'Non renseigné' : stockQty.round()}',
                                style: TextStyle(
                                    color: stockQty == null
                                        ? Colors.white.withValues(alpha: 0.4)
                                        : AppColors.emerald,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Fiche rapide',
                        visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
                        icon: const Icon(Icons.info_outline_rounded,
                            size: 18, color: AppColors.pharmaGold),
                        onPressed: () => _showQuickInfo(m),
                      ),
                      const Icon(Icons.add_circle_outline,
                          size: 18, color: AppColors.emerald),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 5 : CLIENT
  // ══════════════════════════════════════════
  Widget _buildClientRow(String locale) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.pharmaSurface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.goldBorder.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.person_outline_rounded,
              size: 20, color: AppColors.pharmaGold),
          const SizedBox(width: 10),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _customerId,
                isExpanded: true,
                dropdownColor: AppColors.menu,
                iconEnabledColor: Colors.white70,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                items: [
                  const DropdownMenuItem(
                    value: null,
                    child:
                        Text('Client comptoir', style: TextStyle(fontSize: 13)),
                  ),
                  ..._customers.map((c) => DropdownMenuItem(
                        value: '${c['id']}',
                        child: Text(
                          '${c['first_name'] ?? ''} ${c['last_name'] ?? ''}'
                              .trim(),
                          style: const TextStyle(fontSize: 13),
                        ),
                      )),
                ],
                onChanged: (v) => setState(() => _customerId = v),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 6 : REMISE
  // ══════════════════════════════════════════
  Widget _buildDiscountRow(String locale) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _discountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'^\d*[.,]?\d{0,2}')),
            ],
            onChanged: (v) {
              final d = double.tryParse(v.replaceAll(',', '.')) ?? 0;
              setState(() {
                _cart.globalDiscountPercent = _discountIsPercent ? d : 0;
                if (!_discountIsPercent) _cart.globalDiscountFixed = d;
              });
            },
            style: const TextStyle(color: Colors.white, fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: S.t('discount', locale),
              prefixIcon: const Icon(Icons.local_offer_outlined, size: 16),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              fillColor: AppColors.pharmaSurface,
              filled: true,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: AppColors.goldBorder)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: AppColors.goldBorder)),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _DiscountToggle(
          isPercent: _discountIsPercent,
          onChanged: (v) => setState(() => _discountIsPercent = v),
        ),
      ],
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 7+8 : SOUS-TOTAL / TOTAL
  // ══════════════════════════════════════════
  Widget _buildTotals(String locale) {
    final t = _totals;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.pharmaSurface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.goldBorder.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          _TotalLine(label: S.t('subtotal', locale), value: t.subtotal),
          if (t.discount > 0)
            _TotalLine(
                label:
                    '${S.t('discount', locale)} (${_discountIsPercent ? "${_cart.globalDiscountPercent.toStringAsFixed(0)}%" : Fmt.money(_cart.globalDiscountFixed)})',
                value: -t.discount,
                color: AppColors.danger),
          _TotalLine(label: S.t('tva', locale), value: t.tva),
          const Divider(height: 12, color: AppColors.goldBorder),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('TOTAL',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: Colors.white)),
              Text('${Fmt.money(t.total)} MAD',
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      color: AppColors.pharmaGold)),
            ],
          ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 9 : MODE DE PAIEMENT
  // ══════════════════════════════════════════
  Widget _buildPaymentMode(String locale) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.pharmaSurface.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.goldBorder.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('MODE DE PAIEMENT',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: AppColors.pharmaMuted,
                  letterSpacing: 0.6)),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                  child: _PaymentChip(
                icon: Icons.payments_rounded,
                label: 'Espèces',
                selected: _paymentMode == 'cash',
                onTap: () => setState(() => _paymentMode = 'cash'),
                selectedColor: AppColors.sageGreen,
              )),
              const SizedBox(width: 6),
              Expanded(
                  child: _PaymentChip(
                icon: Icons.credit_card,
                label: 'Visa',
                selected: _paymentMode == 'visa',
                onTap: () => setState(() => _paymentMode = 'visa'),
                logo: _buildVisaLogo(_paymentMode == 'visa'),
                selectedColor: const Color(0xFF1A1F71),
              )),
              const SizedBox(width: 6),
              Expanded(
                  child: _PaymentChip(
                icon: Icons.credit_card,
                label: 'Mastercard',
                selected: _paymentMode == 'mastercard',
                onTap: () => setState(() => _paymentMode = 'mastercard'),
                logo: _buildMastercardLogo(),
                selectedColor: const Color(0xFFD4760A),
              )),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVisaLogo(bool active) {
    return Container(
      width: 42,
      height: 26,
      decoration: BoxDecoration(
        gradient: active
            ? const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                    Color(0xFF1A237E),
                    Color(0xFF283593),
                    Color(0xFF1A1F71)
                  ])
            : null,
        color: active ? null : const Color(0xFF1A1F71),
        borderRadius: BorderRadius.circular(4),
        boxShadow: active
            ? [
                BoxShadow(
                  color: const Color(0xFF1A1F71).withValues(alpha: 0.5),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: const Text('VISA',
          style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.2)),
    );
  }

  Widget _buildMastercardLogo() {
    return SizedBox(
      width: 40,
      height: 24,
      child: CustomPaint(painter: _MastercardLogoPainter()),
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 10 : MONTANT REÇU / MONNAIE
  // ══════════════════════════════════════════
  Widget _buildCashReceived(String locale) {
    // Reconstruit UNIQUEMENT ce bloc (et le bouton Payer via son propre
    // écouteur) quand « montant reçu » change — pas toute la page.
    return ValueListenableBuilder<double>(
      valueListenable: _receivedVN,
      builder: (context, _, __) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('MONTANT REÇU (MAD)',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: AppColors.pharmaMuted,
                    letterSpacing: 0.6)),
            const SizedBox(height: 6),
            TextField(
              controller: _receivedCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*[.,]?\d{0,2}')),
              ],
              onChanged: _setReceived,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w900),
              decoration: InputDecoration(
                hintText: '0,00',
                hintStyle: TextStyle(
                    color: Colors.white.withValues(alpha: 0.25), fontSize: 22),
                fillColor: AppColors.pharmaSurface,
                filled: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                        color: _cashSufficient
                            ? AppColors.emerald
                            : AppColors.danger)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                        color: _cashSufficient
                            ? AppColors.emerald
                            : AppColors.danger)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.pharmaGold)),
                suffixIcon: _received > 0
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded,
                            size: 18, color: Colors.white54),
                        onPressed: () {
                          _receivedCtrl.clear();
                          _received = 0;
                          _receivedVN.value = 0;
                        })
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            // Quick amounts
            Row(
              children: [
                _QuickBtn(label: '+20', onTap: () => _quickReceived(20)),
                const SizedBox(width: 4),
                _QuickBtn(label: '+50', onTap: () => _quickReceived(50)),
                const SizedBox(width: 4),
                _QuickBtn(label: '+100', onTap: () => _quickReceived(100)),
                const SizedBox(width: 4),
                _QuickBtn(label: '+200', onTap: () => _quickReceived(200)),
                const SizedBox(width: 4),
                _QuickBtn(
                    label: 'Exact',
                    onTap: () {
                      _receivedCtrl.text =
                          _cart.total == _cart.total.roundToDouble()
                              ? _cart.total.round().toString()
                              : Fmt.money(_cart.total);
                      _received = _cart.total;
                      _receivedVN.value = _cart.total;
                    }),
              ],
            ),
            const SizedBox(height: 10),
            // Change / Due
            if (_received > 0)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _cashSufficient
                      ? AppColors.emerald.withValues(alpha: 0.12)
                      : AppColors.danger.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: _cashSufficient
                          ? AppColors.emerald
                          : AppColors.danger),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_cashSufficient ? 'MONNAIE / RENDU' : 'RESTE À PAYER',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: _cashSufficient
                                ? AppColors.emerald
                                : AppColors.danger)),
                    Text(
                        '${_cashSufficient ? Fmt.money(_change) : Fmt.money(_due)} MAD',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: _cashSufficient
                                ? AppColors.emerald
                                : AppColors.danger)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  // ══════════════════════════════════════════
  //  SECTION 11 : ACTIONS
  // ══════════════════════════════════════════
  Widget _buildActions(String locale) {
    // Le bouton Payer dépend de _cashSufficient → _received : on limite
    // la reconstruction à cette rangée quand le montant reçu change.
    return ValueListenableBuilder<double>(
      valueListenable: _receivedVN,
      builder: (context, _, __) {
        final canPay = !_cart.isEmpty &&
            !_checkout &&
            (_paymentMode != 'cash' || _cashSufficient);
        return Row(
          children: [
            Expanded(
              child: _PosButton(
                label: 'Vider',
                icon: Icons.delete_outline_rounded,
                color: const Color(0xFFB3372F),
                enabled: !_cart.isEmpty,
                onTap: () {
                  if (_cart.isEmpty) return;
                  showDialog(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Vider le panier ?'),
                      content:
                          const Text('Tous les produits seront supprimés.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Annuler')),
                        TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              setState(() {
                                _cart.clear();
                                _received = 0;
                                _receivedCtrl.clear();
                              });
                              _receivedVN.value = 0;
                            },
                            child: const Text('Vider',
                                style: TextStyle(color: AppColors.danger))),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _PosButton(
                label: 'Suspendre',
                icon: Icons.pause_circle_outline_rounded,
                color: const Color(0xFFB98A1F),
                enabled: !_cart.isEmpty,
                onTap: () async {
                  if (_cart.isEmpty) return;
                  await _holdCart();
                  if (!mounted) return;
                  setState(() {
                    _cart.clear();
                    _received = 0;
                    _receivedCtrl.clear();
                    _discountCtrl.clear();
                    _discountIsPercent = true;
                  });
                  _receivedVN.value = 0;
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text('Vente suspendue — reprenez-la ici.')),
                  );
                },
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _PayButton(
                label: _checkout
                    ? 'Enregistrement…'
                    : canPay
                        ? 'Payer'
                        : _paymentMode == 'cash' &&
                                _received > 0 &&
                                !_cashSufficient
                            ? 'Montant insuffisant'
                            : 'Payer',
                enabled: canPay || _checkout,
                onTap: canPay ? () => _confirmPayment() : null,
                // Feedback EXPLICITE : le tap ne doit JAMAIS sembler « mort ».
                onDisabledTap: () {
                  final reason = _cart.isEmpty
                      ? 'Ajoutez au moins un produit au panier.'
                      : _checkout
                          ? 'Enregistrement en cours…'
                          : _paymentMode == 'cash' && !_cashSufficient
                              ? 'Montant reçu insuffisant — reste ${Fmt.money(_due)} MAD à payer.'
                              : 'Paiement impossible pour le moment.';
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(reason)),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  // ── Totaux ──
  /// Source unique : le montant affiché est le montant encaissé et le montant
  /// que l'Edge enregistrera (TVA incluse recalculée après remise).
  SaleTotals get _totals => SaleTotals(
    subtotal: _cart.subtotal,
    discount: _cart.globalDiscount,
    tva: _cart.tvaTotal,
    total: _cart.total,
  );
}

// ════════════════════════════════════════
//  WIDGETS PRIVÉS
// ════════════════════════════════════════

/// Vignette produit POS : surfaces toujours sombres → thème sombre forcé
/// pour garantir le contraste WCAG AA des états photo (visuel neutre si la
/// photo n'est pas `verified` avec URL).
class _PosProductThumb extends StatelessWidget {
  final String? image;
  final String? status;
  final double size;
  final String? semanticLabel;
  const _PosProductThumb({
    required this.image,
    required this.status,
    required this.size,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(brightness: Brightness.dark),
      child: ProductThumb(
        art: ProductArt.generic,
        image: image,
        status: ProductImageStatus.normalize(status),
        tint: AppColors.sageGreen,
        size: size,
        semanticLabel: semanticLabel,
        showUnavailableLabel: size >= 64,
      ),
    );
  }
}

class _ProductRow extends StatelessWidget {
  final String name;
  final String? photoUrl;
  final String? imageStatus;
  final int qty;
  final double lineTotal;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onDelete;
  const _ProductRow({
    required this.name,
    this.photoUrl,
    this.imageStatus,
    required this.qty,
    required this.lineTotal,
    required this.onMinus,
    required this.onPlus,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        border: Border(
            bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06))),
      ),
      child: Row(
        children: [
          // Product thumbnail + name
          Expanded(
            flex: 4,
            child: Row(
              children: [
                _PosProductThumb(
                  image: photoUrl,
                  status: imageStatus,
                  size: 28,
                  semanticLabel: name,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: name,
                    waitDuration: const Duration(milliseconds: 500),
                    child: Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
          // Qty controls
          Expanded(
            flex: 2,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _QtyBtn(icon: Icons.remove, onTap: onMinus),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text('$qty',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w800)),
                ),
                _QtyBtn(icon: Icons.add, onTap: onPlus),
              ],
            ),
          ),
          // Total
          Expanded(
            flex: 2,
            child: Text(Fmt.money(lineTotal),
                textAlign: TextAlign.right,
                style: const TextStyle(
                    color: AppColors.pharmaGold,
                    fontSize: 12,
                    fontWeight: FontWeight.w800)),
          ),
          // Delete
          GestureDetector(
            onTap: onDelete,
            child: const Padding(
              padding: EdgeInsets.only(left: 8),
              child:
                  Icon(Icons.close_rounded, size: 16, color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
  }
}

class _QtyBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _QtyBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // Zone de toucher 44x44 (norme tactile) avec un visuel compact de 28x28
    // centré : l'apparence reste identique mais la cible devient tactile.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: AppColors.emerald.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 14, color: AppColors.emerald),
          ),
        ),
      ),
    );
  }
}

class _TotalLine extends StatelessWidget {
  final String label;
  final double value;
  final Color? color;
  const _TotalLine({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  color: Colors.white.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w500)),
          Text('${value < 0 ? '-' : ''}${Fmt.money(value.abs())} MAD',
              style: TextStyle(
                  fontSize: 12,
                  color: color ?? Colors.white,
                  fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _PaymentChip extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? logo;
  final Color? selectedColor;
  const _PaymentChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.logo,
    this.selectedColor,
  });

  @override
  State<_PaymentChip> createState() => _PaymentChipState();
}

class _PaymentChipState extends State<_PaymentChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac;
  late final Animation<double> _glow;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200));
    _glow = Tween<double>(begin: 0.3, end: 0.8)
        .animate(CurvedAnimation(parent: _ac, curve: Curves.easeInOut));
    // Animation continue UNIQUEMENT si le chip est sélectionné : sinon
    // le contrôleur tournerait à 60 fps inutilement (CPU gaspillé).
    if (widget.selected) _ac.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _PaymentChip old) {
    super.didUpdateWidget(old);
    if (widget.selected != old.selected) {
      if (widget.selected) {
        _ac.repeat(reverse: true);
      } else {
        _ac.stop();
        _ac.value = 0;
      }
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sc = widget.selectedColor ?? AppColors.emerald;
    return GestureDetector(
      onTap: widget.onTap,
      child: AnimatedBuilder(
        animation: _glow,
        builder: (context, child) {
          final g = widget.selected ? _glow.value : 0.0;
          return AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              gradient: widget.selected
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        sc.withValues(alpha: 0.25 + g * 0.2),
                        sc.withValues(alpha: 0.1),
                      ],
                    )
                  : null,
              color: widget.selected
                  ? null
                  : AppColors.pharmaSurface.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.selected
                    ? sc.withValues(alpha: 0.6 + g * 0.3)
                    : AppColors.goldBorder,
                width: widget.selected ? 1.6 : 0.8,
              ),
              boxShadow: widget.selected
                  ? [
                      BoxShadow(
                        color: sc.withValues(alpha: g * 0.4),
                        blurRadius: 8 + g * 4,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.logo != null) ...[
                  widget.logo!,
                  const SizedBox(height: 6),
                ] else ...[
                  Icon(widget.icon,
                      size: 20,
                      color: widget.selected
                          ? sc
                          : Colors.white.withValues(alpha: 0.6)),
                  const SizedBox(height: 6),
                ],
                Text(widget.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: widget.selected
                            ? sc
                            : Colors.white.withValues(alpha: 0.6))),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DiscountToggle extends StatelessWidget {
  final bool isPercent;
  final ValueChanged<bool> onChanged;
  const _DiscountToggle({required this.isPercent, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.pharmaSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.goldBorder),
      ),
      child: Row(
        children: [
          _ToggleBtn(
              label: '%', selected: isPercent, onTap: () => onChanged(true)),
          _ToggleBtn(
              label: 'MAD',
              selected: !isPercent,
              onTap: () => onChanged(false)),
        ],
      ),
    );
  }
}

class _ToggleBtn extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ToggleBtn(
      {required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.emerald : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(label,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: selected ? Colors.white : Colors.white54)),
        ),
      ),
    );
  }
}

class _QuickBtn extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _QuickBtn({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: AppColors.pharmaSurface,
            borderRadius: BorderRadius.circular(8),
            border:
                Border.all(color: AppColors.goldBorder.withValues(alpha: 0.4)),
          ),
          child: Center(
            child: Text(label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.pharmaGold)),
          ),
        ),
      ),
    );
  }
}

class _PosButton extends StatefulWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool enabled;
  final VoidCallback? onTap;
  const _PosButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.enabled,
    this.onTap,
  });

  @override
  State<_PosButton> createState() => _PosButtonState();
}

class _PosButtonState extends State<_PosButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac;
  late final Animation<double> _glow;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200));
    _glow = Tween<double>(begin: 0.4, end: 0.8)
        .animate(CurvedAnimation(parent: _ac, curve: Curves.easeInOut));
    // Animation continue UNIQUEMENT si le bouton est actif : sinon le
    // contrôleur tournerait à 60 fps inutilement (CPU gaspillé).
    if (widget.enabled) _ac.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _PosButton old) {
    super.didUpdateWidget(old);
    if (widget.enabled != old.enabled) {
      if (widget.enabled) {
        _ac.repeat(reverse: true);
      } else {
        _ac.stop();
        _ac.value = 0;
      }
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
    return GestureDetector(
      onTap: widget.enabled ? widget.onTap : null,
      child: AnimatedBuilder(
        animation: _glow,
        builder: (context, child) {
          final g = widget.enabled ? _glow.value : 0.0;
          return Container(
            height: 38,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: widget.enabled
                    ? [
                        c.withValues(alpha: 0.35 + g * 0.25),
                        c.withValues(alpha: 0.15),
                      ]
                    : [
                        Colors.white.withValues(alpha: 0.04),
                        Colors.white.withValues(alpha: 0.02),
                      ],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: widget.enabled
                    ? c.withValues(alpha: 0.5 + g * 0.3)
                    : Colors.white.withValues(alpha: 0.08),
                width: widget.enabled ? 1.4 : 0.8,
              ),
              boxShadow: widget.enabled
                  ? [
                      BoxShadow(
                        color: c.withValues(alpha: g * 0.35),
                        blurRadius: 8 + g * 4,
                        offset: const Offset(0, 3),
                      ),
                      BoxShadow(
                        color: c.withValues(alpha: 0.15),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                        spreadRadius: -1,
                      ),
                    ]
                  : null,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(widget.icon,
                      size: 15,
                      color: widget.enabled
                          ? c
                          : Colors.white.withValues(alpha: 0.25)),
                  const SizedBox(width: 5),
                  // Responsive : le libellé se réduit pour tenir dans le
                  // bouton aux largeurs intermédiaires (aucun débordement,
                  // aucune information masquée).
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(widget.label,
                          maxLines: 1,
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: widget.enabled
                                  ? Colors.white.withValues(alpha: 0.9)
                                  : Colors.white.withValues(alpha: 0.25))),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PayButton extends StatefulWidget {
  final String label;
  final bool enabled;
  final VoidCallback? onTap;
  final VoidCallback? onDisabledTap;
  const _PayButton({
    required this.label,
    required this.enabled,
    this.onTap,
    this.onDisabledTap,
  });

  @override
  State<_PayButton> createState() => _PayButtonState();
}

class _PayButtonState extends State<_PayButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac;
  late final Animation<double> _glow;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1400));
    _glow = Tween<double>(begin: 0.4, end: 1.0)
        .animate(CurvedAnimation(parent: _ac, curve: Curves.easeInOut));
    // Animation continue UNIQUEMENT si le bouton Payer est actif : sinon
    // le contrôleur tournerait à 60 fps inutilement (CPU gaspillé).
    if (widget.enabled) _ac.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _PayButton old) {
    super.didUpdateWidget(old);
    if (widget.enabled != old.enabled) {
      if (widget.enabled) {
        _ac.repeat(reverse: true);
      } else {
        _ac.stop();
        _ac.value = 0;
      }
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // Tap TOUJOURS actif : si désactivé, onDisabledTap affiche la raison.
      onTap: widget.enabled ? widget.onTap : (widget.onDisabledTap ?? () {}),
      child: AnimatedBuilder(
        animation: _glow,
        builder: (context, child) {
          final g = widget.enabled ? _glow.value : 0.0;
          return Container(
            height: 38,
            decoration: BoxDecoration(
              gradient: widget.enabled
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.lerp(AppColors.sageGreen,
                            AppColors.sageGreenLight, g * 0.4)!,
                        AppColors.sageGreenDark,
                      ],
                    )
                  : null,
              color:
                  widget.enabled ? null : Colors.white.withValues(alpha: 0.03),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: widget.enabled
                    ? const Color(0xFF3A424A).withValues(alpha: 0.6 + g * 0.3)
                    : Colors.white.withValues(alpha: 0.08),
              ),
              boxShadow: widget.enabled
                  ? [
                      BoxShadow(
                        color: AppColors.sageGreen.withValues(alpha: g * 0.45),
                        blurRadius: 10 + g * 6,
                        offset: const Offset(0, 3),
                      ),
                      BoxShadow(
                        color:
                            AppColors.sageGreenLight.withValues(alpha: g * 0.2),
                        blurRadius: 16 + g * 8,
                        offset: const Offset(0, 0),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Icon(Icons.payments_outlined,
                      size: 14,
                      color: widget.enabled
                          ? AppColors.sageGreenInk
                          : Colors.white.withValues(alpha: 0.25)),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(widget.label,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: widget.enabled
                              ? AppColors.sageGreenInk
                              : Colors.white.withValues(alpha: 0.25))),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _MastercardLogoPainter extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final cx = s.width / 2, cy = s.height / 2;
    final r = s.height * 0.38;
    c.drawCircle(
        Offset(cx - r * 0.55, cy),
        r + 1,
        Paint()
          ..color = const Color(0x30000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
    c.drawCircle(
        Offset(cx + r * 0.55, cy),
        r + 1,
        Paint()
          ..color = const Color(0x30000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
    c.drawCircle(
        Offset(cx - r * 0.55, cy),
        r,
        Paint()
          ..shader = ui.Gradient.radial(Offset(cx - r * 0.55 - 3, cy - 3), r,
              [const Color(0xFFFF4D4D), const Color(0xFFEB001B)]));
    c.drawCircle(
        Offset(cx + r * 0.55, cy),
        r,
        Paint()
          ..shader = ui.Gradient.radial(Offset(cx + r * 0.55 - 3, cy - 3), r,
              [const Color(0xFFFFC733), const Color(0xFFF79E1B)]));
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
