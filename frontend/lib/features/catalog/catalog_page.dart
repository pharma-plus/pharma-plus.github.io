import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/l10n/strings.dart';
import '../../core/models/medication.dart';
import '../../core/models/zone.dart';
import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import '../floor_plan/pharmacy_plan_page.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/colors.dart';
import '../../core/widgets/barcode_scanner.dart';
import '../../core/utils/format.dart';
import '../../core/utils/validators.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/medication_image.dart';
import '../../core/widgets/product_image_status.dart';
import '../../core/widgets/shared.dart';
import '../shell/shell_nav.dart';
import 'catalog_image_admin.dart';

/// Une option de filtre (facette reelle renvoyee par l'API).
class _Facet {
  final String label;
  final String value;
  final int total;
  const _Facet(this.label, [this.value = '', this.total = 0]);
}

class CatalogPage extends StatefulWidget {
  const CatalogPage({super.key, this.parapharmacy = false, this.initialQuery});

  final bool parapharmacy;

  /// Pré-remplit la recherche (ex. produit cliqué depuis le Plan 3D).
  final String? initialQuery;

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  final _search = TextEditingController();
  List<Medication> _items = [];
  bool _loading = true;
  int _total = 0;
  int _page = 1;
  String? _error;
  late bool _paraMode = widget.parapharmacy;

  // Recherche : debounce 300 ms + séquence pour ignorer les résultats
  // obsolètes d'une requête antérieure (frappe rapide).
  Timer? _searchDebounce;
  int _loadSeq = 0;

  // Facettes reelles (alimentees par /catalog/medications/facets).
  List<_Facet> _labs = [];
  List<_Facet> _forms = [];
  List<_Facet> _dosages = [];
  List<_Facet> _statuses = [];
  int _indicationsTotal = 0;
  List<Map<String, dynamic>> _pathologies = const [];
  List<String> _stockIds = [];
  final Map<String, double> _stock = {};

  /* Barres de défilement du tableau (audit Phase 5) : le projet ne
     déclarait AUCUN Scrollbar, donc aucune barre n'apparaissait sur web
     et la molette de la zone horizontale était absorbée par le scroll
     vertical parent. */
  final ScrollController _hScroll = ScrollController();
  final ScrollController _vScroll = ScrollController();

  // Filtres actifs.
  String? _fLab;
  String? _fForm;
  String? _fDosage;
  String? _fStatus;
  String? _fAvail; // en_stock | hors_stock
  String? _fPrice; // tranche id ("0-50")
  String? _fPathologie; // valeur tracee medicine_indications
  String? _fImage; // statut photo Session 3 (si migration appliquee)

  /// Mode d'affichage : liste/tableau (défaut historique) ou grille
  /// responsive mettant les photos en avant. Les deux modes sont conservés.
  bool _gridView = false;

  /// Vrai des qu'une reponse API contient `image_status` : tant que la
  /// migration additive Session 3 n'est pas appliquee, aucun filtre/écriture
  /// photo n'est envoye au backend (aucune erreur de colonne inconnue).
  bool _imageWorkflowSupported = false;

  static const Map<String, List<num?>> _priceRanges = {
    '0-50': [0, 50],
    '50-100': [50, 100],
    '100-200': [100, 200],
    '200-500': [200, 500],
    '500+': [500, null],
  };

  bool get _hasFilters =>
      _fLab != null ||
      _fForm != null ||
      _fDosage != null ||
      _fStatus != null ||
      _fAvail != null ||
      _fPrice != null ||
      _fPathologie != null ||
      _fImage != null;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final q = widget.initialQuery;
    if (q != null && q.isNotEmpty) _search.text = q;
    _loadFacets();
    _load(query: q);
  }

  /// Facettes reelles : labos / formes / dosages / statuts + ids en stock +
  /// nombre d'indications (0 => filtre pathologie signale "non disponible").
  Future<void> _loadFacets() async {
    final f = await ApiClient.instance.get('/catalog/medications/facets');
    final s = await ApiClient.instance.get('/catalog/medications/stock-ids');
    if (!mounted) return;
    if (f.success && f.data is Map) {
      final d = f.data as Map;
      List<_Facet> parse(List? raw) => (raw ?? [])
          .map((e) => _Facet(
              '${e['label'] ?? ''}',
              '${e['value'] ?? e['label'] ?? ''}',
              (e['total'] as num?)?.toInt() ?? 0))
          .toList();
      setState(() {
        _labs = parse(d['laboratories'] as List?);
        _forms = parse(d['forms'] as List?);
        _dosages = parse(d['dosages'] as List?);
        _statuses = parse(d['statuses'] as List?);
        _indicationsTotal = (d['indications_total'] as num?)?.toInt() ?? 0;
      });
    }
    if (s.success && s.data is List) {
      setState(() => _stockIds = (s.data as List).map((e) => '$e').toList());
    }
    // Valeurs de pathologie tracees (filtre reel via medicine_indications).
    if (_indicationsTotal > 0) {
      final p =
          await ApiClient.instance.get('/catalog/medications/pathologies');
      if (mounted && p.success) {
        setState(() =>
            _pathologies = (ApiList.of(p.data)).cast<Map<String, dynamic>>());
      }
    }
  }

  Map<String, dynamic> _buildQuery(int page, String? query) {
    final q = <String, dynamic>{
      if (query != null && query.isNotEmpty) 'q': query,
      'is_parapharmacie': _paraMode,
      'page': page,
      'limit': 100,
      if (_fLab != null) 'laboratory_name': 'eq.$_fLab',
      if (_fForm != null) 'form': 'eq.$_fForm',
      if (_fDosage != null) 'dosage': 'eq.$_fDosage',
      if (_fStatus != null) 'status': 'eq.$_fStatus',
      if (_fPathologie != null) 'pathologie': _fPathologie,
      if (_fImage != null && _imageWorkflowSupported)
        'image_status': 'eq.$_fImage',
    };
    // Tranche de prix (PostgREST and= pour cumuler min+max).
    final range = _fPrice != null ? _priceRanges[_fPrice] : null;
    if (range != null) {
      final min = range[0];
      final max = range[1];
      if (max == null) {
        q['price_sale'] = 'gte.$min';
      } else {
        q['and'] = '(price_sale.gte.$min,price_sale.lte.$max)';
      }
    }
    // Disponibilite : liste courte des ids reels avec stock > 0.
    if (_fAvail != null && _stockIds.isNotEmpty && _stockIds.length <= 300) {
      final ids = _stockIds.join(',');
      q['id'] = _fAvail == 'en_stock' ? 'in.($ids)' : 'not.in.($ids)';
    }
    return q;
  }

  Future<void> _load({int page = 1, String? query}) async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    var result = await ApiClient.instance.get(
      '/catalog/medications',
      query: _buildQuery(page, query),
    );
    // Backend edge function incomplet : si la route /catalog/medications
    // n'est pas déployée (PGRST125), on retombe sur la table brute
    // /medications pour au moins afficher le catalogue existant.
    if (!result.success && result.error?.code == 'PGRST125') {
      result = await ApiClient.instance.get(
        '/medications',
        query: {'limit': 100, 'is_parapharmacie': _paraMode},
      );
    }
    if (!mounted || seq != _loadSeq) return; // résultat obsolète ignoré
    if (!result.success) {
      setState(() {
        _loading = false;
        _error = result.error?.message;
      });
      return;
    }
    setState(() {
      final rawRows = ApiList.of(result.data);
      final incoming = rawRows.map(Medication.fromJson).toList();
      if (rawRows.any((e) => e.containsKey('image_status'))) {
        _imageWorkflowSupported = true;
      }
      // "Charger plus" : cumuler les pages au lieu de remplacer la liste.
      _items = page > 1 ? [..._items, ...incoming] : incoming;
      _total = ApiList.total(result.data, result.meta);
      _page = page;
      _loading = false;
    });
    _loadStockForPage();
  }

  /// Stock reel par lot pour les ids de la page affichee.
  Future<void> _loadStockForPage() async {
    final ids =
        _items.map((m) => m.id).where((id) => !_stock.containsKey(id)).toList();
    if (ids.isEmpty) return;
    final r = await ApiClient.instance.get('/catalog/medications/stock',
        query: {'ids': ids.take(100).join(',')});
    if (!mounted || !r.success || r.data is! List) return;
    setState(() {
      for (final e in r.data as List) {
        if (e is Map) {
          _stock['${e['medication_id']}'] =
              (e['quantity'] as num?)?.toDouble() ?? 0;
        }
      }
    });
  }

  void _resetFilters() {
    setState(() {
      _fLab = null;
      _fForm = null;
      _fDosage = null;
      _fStatus = null;
      _fAvail = null;
      _fPrice = null;
      _fPathologie = null;
      _fImage = null;
    });
    _load(page: 1, query: _search.text);
  }

  /// Choix d'une pathologie parmi les valeurs tracees (medicine_indications).
  /// Aucune donnee fabriquee : liste vide = message honnete, aucun filtre.
  Future<void> _pickPathologie() async {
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
    setState(() => _fPathologie = choice);
    _load(page: 1, query: _search.text);
  }

  Future<void> _create() async {
    final created = await _showForm(null);
    if (created) _load(page: 1, query: _search.text);
  }

  String _notProvided(String? v) =>
      (v == null || v.trim().isEmpty) ? 'Non renseigné' : v;

  /// Fiche complete : GET /catalog/medications/{id}/details
  /// (medicament + labo + stock + provenance source + reference).
  void _showDetail(Medication medication) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: _MedicationDetail(
          medication: medication,
          stock: _stock[medication.id],
          onChanged: () => _load(page: _page, query: _search.text),
          onEdit: () {
            Navigator.pop(context);
            _showForm(medication).then((changed) {
              if (changed) _load(page: _page, query: _search.text);
            });
          },
        ),
      ),
    );
  }

  Future<bool> _showForm(Medication? medication) async {
    final formKey = GlobalKey<FormState>();
    final name = TextEditingController(text: medication?.name ?? '');
    final dci = TextEditingController(text: medication?.dci ?? '');
    final barcode = TextEditingController(text: medication?.barcodeEan13 ?? '');
    final purchase = TextEditingController(
        text: medication != null ? '${medication.pricePurchase}' : '');
    final sale = TextEditingController(
        text: medication != null ? '${medication.priceSale}' : '');
    final minStock = TextEditingController(
        text: medication != null ? '${medication.minStock}' : '');
    final dosage = TextEditingController(text: medication?.dosage ?? '');
    final form = TextEditingController(text: medication?.form ?? '');
    final presentation =
        TextEditingController(text: medication?.presentation ?? '');
    final unitsPerBox = TextEditingController(
        text: medication?.unitsPerBox?.toString() ?? '');
    final packaging =
        TextEditingController(text: medication?.packagingType ?? '');
    final volumeWeight =
        TextEditingController(text: medication?.volumeWeight ?? '');
    final amm = TextEditingController(text: medication?.ammNumber ?? '');
    final laboratory =
        TextEditingController(text: medication?.laboratoryName ?? '');
    final therapeuticClass =
        TextEditingController(text: medication?.therapeuticClass ?? '');
    final substance =
        TextEditingController(text: medication?.substanceActive ?? '');
    final composition =
        TextEditingController(text: medication?.composition ?? '');
    final phCtrl = TextEditingController(
        text: medication?.ph != null ? '${medication!.ph}' : '');
    final ppcCtrl = TextEditingController(
        text: medication?.ppc != null ? '${medication!.ppc}' : '');
    // TVA : taux du produit, sinon défaut Paramètres → Fiscalité
    // (medicament / parapharmacie) selon le mode actif.
    double tvaRate = medication?.tvaRate ?? 0;
    if (tvaRate <= 0) {
      final pharmacy = await ApiClient.instance.get('/pharmacies/me');
      final settings = (pharmacy.data is Map)
          ? ((pharmacy.data as Map)['settings'] as Map?)
          : null;
      final tva = settings?['tva'] as Map?;
      tvaRate = (tva?[_paraMode ? 'parapharmacie' : 'medication'] as num?)
              ?.toDouble() ??
          (_paraMode ? 20 : 0);
    }
    final tva = TextEditingController(text: '$tvaRate');
    String? selectedZone = medication?.shelfLocation;
    if (!mounted) return false;
    final locale = context.read<AuthStore>().locale;

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title:
              Text(medication == null ? 'Nouveau médicament' : medication.name),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _FormSection('Identité'),
                    TextFormField(
                        controller: name,
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        validator: (v) =>
                            validateRequired(v, S.t('requiredField', locale)),
                        decoration: const InputDecoration(labelText: 'Nom')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: dci,
                        decoration: const InputDecoration(labelText: 'DCI')),
                    const SizedBox(height: 10),
                    // Code-barres + lecteur intégré (bouton scanner pro).
                    TextField(
                        controller: barcode,
                        decoration: InputDecoration(
                          labelText: 'Code-barres (EAN-13)',
                          suffixIcon: IconButton(
                            tooltip: 'Scanner le code-barres',
                            icon: Icon(
                              Icons.qr_code_scanner_rounded,
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? AppColors.sageGreen
                                  : AppColors.sageGreenInk,
                            ),
                            onPressed: () async {
                              final r = await BarcodeScannerSheet.show(
                                context,
                                title: 'Scanner le code-barres du médicament',
                              );
                              if (r != null) {
                                barcode.text = r.lookupCode;
                              }
                            },
                          ),
                        )),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: selectedZone,
                      decoration:
                          InputDecoration(labelText: S.t('zone', locale)),
                      items: kPlanZones
                          .map((z) => DropdownMenuItem(
                                value: z.id,
                                child: Text(S.t(z.labelKey, locale)),
                              ))
                          .toList(),
                      onChanged: (v) => selectedZone = v,
                    ),
                    const _FormSection('Caractéristiques'),
                    TextField(
                        controller: dosage,
                        decoration: const InputDecoration(labelText: 'Dosage')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: form,
                        decoration: const InputDecoration(labelText: 'Forme')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: presentation,
                        decoration:
                            const InputDecoration(labelText: 'Présentation')),
                    const SizedBox(height: 10),
                    if (_imageWorkflowSupported) ...[
                      Row(children: [
                        Expanded(
                          child: TextField(
                              controller: unitsPerBox,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                  labelText: 'Unités / boîte',
                                  helperText: 'Entier > 0')),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                              controller: packaging,
                              decoration: const InputDecoration(
                                  labelText: 'Conditionnement')),
                        ),
                      ]),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                          child: TextField(
                              controller: volumeWeight,
                              decoration: const InputDecoration(
                                  labelText: 'Volume / poids')),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                              controller: amm,
                              decoration: const InputDecoration(
                                  labelText: 'N° AMM')),
                        ),
                      ]),
                      const SizedBox(height: 10),
                    ],
                    TextField(
                        controller: substance,
                        decoration: const InputDecoration(
                            labelText: 'Substance active')),
                    const SizedBox(height: 10),
                    TextField(
                        controller: composition,
                        maxLines: 2,
                        decoration:
                            const InputDecoration(labelText: 'Composition')),
                    const _FormSection('Laboratoire'),
                    // Combo searchable : suggestions des labs reels existants ;
                    // un nom nouveau est cree via l'API (anti-doublon local).
                    _SearchableField(
                      controller: laboratory,
                      label: 'Laboratoire / Fabricant',
                      hint: 'Rechercher ou saisisser un laboratoire…',
                      options: _labs.map((l) => l.label).toList(),
                    ),
                    const _FormSection('Prix'),
                    Row(children: [
                      Expanded(
                        child: TextFormField(
                            controller: sale,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) =>
                                validateRequired(
                                    v, S.t('requiredField', locale)) ??
                                validateNonNegativeNumber(
                                    v, S.t('invalidNumber', locale)),
                            decoration: const InputDecoration(
                                labelText: 'PPV — Prix de vente (DH)')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                            controller: purchase,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) => validateNonNegativeNumber(
                                v, S.t('invalidNumber', locale)),
                            decoration: const InputDecoration(
                                labelText: 'PFHT — Prix achat (DH)')),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(
                        child: TextFormField(
                            controller: phCtrl,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) => validateNonNegativeNumber(
                                v, S.t('invalidNumber', locale)),
                            decoration:
                                const InputDecoration(labelText: 'PH (DH)')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                            controller: ppcCtrl,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) => validateNonNegativeNumber(
                                v, S.t('invalidNumber', locale)),
                            decoration:
                                const InputDecoration(labelText: 'PPC (DH)')),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(
                        child: TextFormField(
                            controller: tva,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) => validateNonNegativeNumber(
                                v, S.t('invalidNumber', locale)),
                            decoration: const InputDecoration(
                                labelText: 'TVA (%)',
                                helperText: 'Défaut : Paramètres')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                            controller: minStock,
                            keyboardType: TextInputType.number,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: (v) => validateNonNegativeNumber(
                                v, S.t('invalidNumber', locale)),
                            decoration: const InputDecoration(
                                labelText: 'Stock minimum')),
                      ),
                    ]),
                    const _FormSection('Thérapeutique'),
                    TextField(
                        controller: therapeuticClass,
                        decoration: const InputDecoration(
                            labelText: 'Classe thérapeutique')),
                    const SizedBox(height: 6),
                    Text(
                      'Pathologie / Indication : Non renseignée (aucune source fiable disponible)',
                      style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).brightness == Brightness.dark
                              ? Colors.white54
                              : Colors.black45),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(S.t('cancel', context.read<AuthStore>().locale))),
            FilledButton(
                onPressed: () {
                  if (formKey.currentState?.validate() ?? false) {
                    Navigator.pop(context, true);
                  }
                },
                child: Text(S.t('save', context.read<AuthStore>().locale))),
          ],
        ),
      ),
    );
    if (saved != true) return false;

    // Laboratoire : anti-doublon (casse-insensible) sur les labs reels.
    var labId = medication?.laboratoryId;
    final labText = laboratory.text.trim();
    if (labText.isNotEmpty) {
      final match = _labs.firstWhere(
          (l) => l.label.toLowerCase() == labText.toLowerCase(),
          orElse: () => const _Facet(''));
      if (match.label.isNotEmpty) {
        laboratory.text = match.label; // nom canonique existant
      } else if (medication?.laboratoryName != labText) {
        // Nouveau laboratoire : creation via API (permission catalog:create).
        final lab = await ApiClient.instance
            .post('/catalog/laboratories', body: {'name': labText});
        if (lab.success && lab.data is Map) {
          labId = '${(lab.data as Map)['id']}';
        } else if (lab.error?.code == '409' ||
            (lab.error?.message ?? '').toLowerCase().contains('existe')) {
          // Doublon cote serveur : on garde le nom, sans FK.
          labId = null;
        }
      }
    }

    final unitsParsed = int.tryParse(unitsPerBox.text.trim());
    final payload = <String, dynamic>{
      'name': name.text.trim(),
      'dci': dci.text.trim(),
      'barcode_ean13': barcode.text.trim(),
      'price_purchase': double.tryParse(purchase.text) ?? 0,
      'price_sale': double.tryParse(sale.text) ?? 0,
      'ph': phCtrl.text.trim().isEmpty ? null : double.tryParse(phCtrl.text),
      'ppc': ppcCtrl.text.trim().isEmpty ? null : double.tryParse(ppcCtrl.text),
      'min_stock': double.tryParse(minStock.text) ?? 0,
      'shelf_location': selectedZone,
      'dosage': dosage.text.trim().isEmpty ? null : dosage.text.trim(),
      'form': form.text.trim().isEmpty ? null : form.text.trim(),
      'presentation':
          presentation.text.trim().isEmpty ? null : presentation.text.trim(),
      'substance_active':
          substance.text.trim().isEmpty ? null : substance.text.trim(),
      'composition':
          composition.text.trim().isEmpty ? null : composition.text.trim(),
      'laboratory_name': labText.isEmpty ? null : laboratory.text.trim(),
      if (labId != null) 'laboratory_id': labId,
      'therapeutic_class': therapeuticClass.text.trim().isEmpty
          ? null
          : therapeuticClass.text.trim(),
      'tva_rate': double.tryParse(tva.text) ?? 0,
      // Champs additifs Session 3 : envoyés uniquement si la migration est
      // détectée (évite toute erreur de colonne inconnue avant déploiement).
      if (_imageWorkflowSupported) ...{
        'units_per_box':
            unitsParsed != null && unitsParsed > 0 ? unitsParsed : null,
        'packaging_type':
            packaging.text.trim().isEmpty ? null : packaging.text.trim(),
        'volume_weight':
            volumeWeight.text.trim().isEmpty ? null : volumeWeight.text.trim(),
        'amm_number': amm.text.trim().isEmpty ? null : amm.text.trim(),
      },
    };
    if (medication == null) {
      payload['is_parapharmacie'] = _paraMode;
      final result =
          await ApiClient.instance.post('/catalog/medications', body: payload);
      if (mounted) _showResult(result.success, result.error?.message ?? 'Créé');
      return result.success;
    }
    // PATCH (partiel) et non PUT : un PUT réécrirait la ligne entière et
    // remettrait à zéro les colonnes photo (image_status, preuve...) absentes
    // du formulaire — perte silencieuse de vérifications.
    final result = await ApiClient.instance
        .patch('/catalog/medications/${medication.id}', body: payload);
    if (mounted) {
      _showResult(result.success, result.error?.message ?? 'Enregistré');
    }
    return result.success;
  }

  void _showResult(bool ok, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(message),
          backgroundColor: ok ? AppColors.success : AppColors.danger),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: Text(
            _paraMode ? S.t('parapharmacy', locale) : S.t('catalog', locale)),
        actions: [
          IconButton(
            tooltip: _gridView ? 'Vue liste' : 'Vue grille (photos)',
            onPressed: () => setState(() => _gridView = !_gridView),
            icon: Icon(
              _gridView ? Icons.view_list_rounded : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            tooltip: 'Contrôle des photos',
            onPressed: () => showCatalogImageAdmin(context),
            icon: const Icon(Icons.photo_library_outlined),
          ),
          IconButton(
            tooltip: 'Nouveau produit',
            onPressed: _create,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: Column(
        children: [
          Builder(
            builder: (context) {
              final compactHeight = MediaQuery.sizeOf(context).height < 520;
              final filterChildren = <Widget>[
                _filterDropdown(
                  label: 'Laboratoire',
                  value: _fLab,
                  enabled: _labs.isNotEmpty,
                  options: _labs,
                  onChanged: (v) {
                    setState(() => _fLab = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                _filterDropdown(
                  label: 'Forme',
                  value: _fForm,
                  enabled: _forms.isNotEmpty,
                  options: _forms,
                  onChanged: (v) {
                    setState(() => _fForm = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                _filterDropdown(
                  label: 'Dosage',
                  value: _fDosage,
                  enabled: _dosages.isNotEmpty,
                  options: _dosages,
                  onChanged: (v) {
                    setState(() => _fDosage = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                _filterDropdown(
                  label: 'Statut',
                  value: _fStatus,
                  enabled: _statuses.isNotEmpty,
                  options: _statuses,
                  onChanged: (v) {
                    setState(() => _fStatus = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                if (_imageWorkflowSupported)
                  _filterDropdown(
                    label: 'Photo',
                    value: _fImage,
                    enabled: true,
                    options: const [
                      _Facet('Photo vérifiée', 'verified'),
                      _Facet('Photo manquante', 'missing'),
                      _Facet('À vérifier', 'needs_review'),
                      _Facet('Trouvée (à vérifier)', 'discovered'),
                      _Facet('Ambigüe', 'ambiguous'),
                      _Facet('Rejetée', 'rejected'),
                    ],
                    onChanged: (v) {
                      setState(() => _fImage = v);
                      _load(page: 1, query: _search.text);
                    },
                  ),
                _filterDropdown(
                  label: 'Prix (DH)',
                  value: _fPrice,
                  enabled: true,
                  options: _priceRanges.entries
                      .map((e) => _Facet(
                          e.key.endsWith('+')
                              ? '${e.key} DH'
                              : '${e.key.replaceAll('-', ' - ')} DH',
                          e.key))
                      .toList(),
                  onChanged: (v) {
                    setState(() => _fPrice = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                _filterDropdown(
                  label: 'Disponibilité',
                  value: _fAvail,
                  enabled: true,
                  options: const [
                    _Facet('En stock', 'en_stock'),
                    _Facet('Sans stock suivi', 'hors_stock'),
                  ],
                  onChanged: (v) {
                    setState(() => _fAvail = v);
                    _load(page: 1, query: _search.text);
                  },
                ),
                Tooltip(
                  message: _indicationsTotal > 0
                      ? '$_indicationsTotal indications tracées'
                      : 'Aucune indication fournie par la source — données non disponibles',
                  child: FilterChip(
                    label: Text(_indicationsTotal > 0
                        ? (_fPathologie != null
                            ? 'Pathologie : $_fPathologie'
                            : 'Pathologie ($_indicationsTotal)')
                        : 'Pathologie : données non disponibles'),
                    selected: _fPathologie != null,
                    onSelected:
                        _indicationsTotal > 0 ? (_) => _pickPathologie() : null,
                    avatar: Icon(
                      _indicationsTotal > 0
                          ? Icons.filter_alt
                          : Icons.filter_alt_off_outlined,
                      size: 16,
                    ),
                  ),
                ),
                if (_hasFilters)
                  TextButton.icon(
                    onPressed: _resetFilters,
                    icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                    label: const Text('Réinitialiser les filtres'),
                  ),
              ];

              final filters = compactHeight
                  ? SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          for (var i = 0; i < filterChildren.length; i++) ...[
                            filterChildren[i],
                            if (i < filterChildren.length - 1)
                              const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: filterChildren,
                      ),
                    );

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding:
                        EdgeInsets.fromLTRB(12, compactHeight ? 8 : 12, 12, 0),
                    child: SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          icon: const Icon(Icons.medication_outlined, size: 18),
                          label: Text(S.t('catalog', locale)),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: const Icon(Icons.spa_outlined, size: 18),
                          label: Text(S.t('parapharmacy', locale)),
                        ),
                      ],
                      selected: {_paraMode},
                      onSelectionChanged: (selection) {
                        setState(() => _paraMode = selection.first);
                        _load(page: 1, query: _search.text);
                      },
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.all(compactHeight ? 8 : 12),
                    child: AppSearchField(
                      controller: _search,
                      hint: S.t('search', locale),
                      showFilterButton: false,
                      debounceDuration: Duration.zero,
                      onChanged: (q) {
                        _searchDebounce?.cancel();
                        _searchDebounce =
                            Timer(const Duration(milliseconds: 300), () {
                          if (mounted) _load(page: 1, query: q);
                        });
                      },
                    ),
                  ),
                  filters,
                  SizedBox(height: compactHeight ? 2 : 4),
                ],
              );
            },
          ),
          Expanded(
            child: _loading && _items.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!))
                    : _items.isEmpty
                        ? const Center(child: Text('Aucun produit'))
                        : RefreshIndicator(
                            onRefresh: () =>
                                _load(page: 1, query: _search.text),
                            child: _gridView
                                ? _buildCatalogGrid(isDark, locale)
                                : MediaQuery.sizeOf(context).width < 600 ||
                                        // Téléphone en paysage (390-430 px de
                                        // haut) : le tableau a besoin de 44 px
                                        // d'en-tête + des lignes ; on passe en
                                        // cartes défilables pour ne pas déborder.
                                        MediaQuery.sizeOf(context).height < 520
                                    ? SingleChildScrollView(
                                        controller: _vScroll,
                                        padding: const EdgeInsets.fromLTRB(
                                            12, 0, 12, 16),
                                        child: Column(
                                          children: [
                                            _buildMobileCards(isDark),
                                            if (_items.length < _total)
                                              _buildLoadMore(locale),
                                            if (_items.length >= _total &&
                                                _items.isNotEmpty)
                                              _buildTotalCounter(isDark),
                                          ],
                                        ),
                                      )
                                    : Column(
                                        children: [
                                          Expanded(
                                            child: Padding(
                                              padding: const EdgeInsets.fromLTRB(
                                                  12, 0, 12, 0),
                                              child: GlassCard(
                                                radius: BorderRadius.circular(16),
                                                padding: EdgeInsets.zero,
                                                child: _buildStickyTable(isDark),
                                              ),
                                            ),
                                          ),
                                          if (_items.length < _total)
                                            _buildLoadMore(locale),
                                          if (_items.length >= _total &&
                                              _items.isNotEmpty)
                                            _buildTotalCounter(isDark),
                                        ],
                                      ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _filterDropdown({
    required String label,
    required String? value,
    required bool enabled,
    required List<_Facet> options,
    required ValueChanged<String?> onChanged,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Smartphone : deux filtres par ligne (au lieu d'un seul) pour que la
    // barre de filtres ne consomme pas toute la hauteur de l'écran.
    final narrow = MediaQuery.sizeOf(context).width < 420;
    return SizedBox(
      width: narrow ? 140 : 168,
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label-$value'),
        initialValue: enabled ? value : null,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          filled: true,
          fillColor: enabled
              ? (isDark ? AppColors.pharmaSurface : Colors.white)
              : (isDark ? AppColors.pharmaSurface2 : Colors.grey[100]),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          suffixIcon: const Icon(Icons.arrow_drop_down, size: 18),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: AppColors.emerald, width: 1.6),
          ),
          disabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
        ),
        items: [
          DropdownMenuItem<String>(
            value: null,
            child: Text(enabled ? 'Tous' : '—',
                style: const TextStyle(fontSize: 13)),
          ),
          for (final o
              in options.where((o) => o.label.isNotEmpty && o.value.isNotEmpty))
            DropdownMenuItem<String>(
              value: o.value.isEmpty ? null : o.value,
              enabled: o.value.isNotEmpty,
              child: Text(
                o.total > 0 ? '${o.label} (${o.total})' : o.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
        ],
        onChanged: enabled ? onChanged : null,
      ),
    );
  }

  Widget _buildLoadMore(String locale) {
    return Center(
      child: TextButton(
        onPressed: () => _load(page: _page + 1, query: _search.text),
        child: Text(S.t('loadMore', locale)),
      ),
    );
  }

  Widget _buildTotalCounter(bool isDark) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        '${Fmt.number(_total)} produits',
        style: TextStyle(
            fontSize: 12, color: isDark ? Colors.white60 : Colors.black54),
      ),
    );
  }

  /* ------------------------------------------------------------------
     Tableau du catalogue — en-tête COLLANT + colonnes à largeurs fixes.

     Structure : un seul Scrollbar horizontal partagé enveloppe l'en-tête
     ET le corps (même SingleChildScrollView horizontal), tandis que le
     défilement vertical n'est lié qu'aux lignes. L'en-tête reste donc
     visible pendant le défilement vertical, opaque (fond primaire plein,
     plus d'alpha 0.9), et les colonnes numériques (PPV, Stock) sont
     alignées à droite avec des largeurs stables.
     ------------------------------------------------------------------ */
  Widget _buildStickyTable(bool isDark) {
    // Utilisation des largeurs standardisées depuis TableColumnWidths
    final fixedNonMed = TableColumnWidths.width(
            TableColumnType.description) + // DCI
        TableColumnWidths.width(TableColumnType.code) + // Dosage
        TableColumnWidths.width(TableColumnType.code) + // Forme
        TableColumnWidths.width(TableColumnType.description) + // Laboratoire
        TableColumnWidths.width(TableColumnType.money) + // PPV
        TableColumnWidths.width(TableColumnType.status) + // Statut
        TableColumnWidths.width(TableColumnType.quantity) + // Stock
        TableColumnWidths.width(TableColumnType.code) + // Posologie
        TableColumnWidths.width(TableColumnType.actionsWide); // Actions
    const medMin = 200.0;
    final muted = isDark ? Colors.white60 : Colors.black54;
    final stripe = isDark ? AppColors.pharmaSurface2 : const Color(0xFFF2F5F3);
    final divider = isDark ? AppColors.borderDark : AppColors.borderLight;

    return LayoutBuilder(builder: (context, constraints) {
      const rowPad = 24.0;
      final usable = constraints.maxWidth - rowPad;
      final totalW = usable >= medMin + fixedNonMed
          ? constraints.maxWidth
          : medMin + fixedNonMed + rowPad;
      final medW = totalW - rowPad - fixedNonMed;
      return Scrollbar(
        controller: _hScroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _hScroll,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: totalW,
            child: Column(
              children: [
                _tableHeader(medW: medW),
                Expanded(
                  child: Scrollbar(
                    controller: _vScroll,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: _vScroll,
                      child: Column(
                        children: [
                          for (var i = 0; i < _items.length; i++)
                            _tableRow(
                              _items[i],
                              i,
                              medW: medW,
                              isDark: isDark,
                              muted: muted,
                              stripe: stripe,
                              divider: divider,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  static const _headerStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w800,
      // En-tête vert clair (charte) → écriture TRÈS FONCÉE.
      color: AppColors.sageGreenInk);

  Widget _headerCell(double w, String label,
      {TextAlign align = TextAlign.left}) {
    return SizedBox(
      width: w,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Tooltip(
          message: label,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: _headerStyle,
          ),
        ),
      ),
    );
  }

  Widget _tableHeader({required double medW}) {
    return Container(
      height: 44,
      color: AppColors.primary,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _headerCell(medW, 'Médicament'),
          _headerCell(
              TableColumnWidths.width(TableColumnType.description), 'DCI'),
          _headerCell(TableColumnWidths.width(TableColumnType.code), 'Dosage'),
          _headerCell(TableColumnWidths.width(TableColumnType.code), 'Forme'),
          _headerCell(TableColumnWidths.width(TableColumnType.description),
              'Laboratoire'),
          _headerCell(TableColumnWidths.width(TableColumnType.money), 'PPV',
              align: TextAlign.right),
          _headerCell(
              TableColumnWidths.width(TableColumnType.status), 'Statut'),
          _headerCell(
              TableColumnWidths.width(TableColumnType.quantity), 'Stock',
              align: TextAlign.right),
          _headerCell(
              TableColumnWidths.width(TableColumnType.code), 'Posologie',
              align: TextAlign.center),
          _headerCell(
              TableColumnWidths.width(TableColumnType.actionsWide), 'Actions',
              align: TextAlign.center),
        ],
      ),
    );
  }

  Widget _dataCell(double w, Widget child, {TextAlign align = TextAlign.left}) {
    Widget inner = child;
    if (align != TextAlign.left) {
      inner = Align(
        alignment:
            align == TextAlign.right ? Alignment.centerRight : Alignment.center,
        child: child,
      );
    }
    return SizedBox(
      width: w,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: inner,
      ),
    );
  }

  /// Cellule texte tronquee visuellement mais TOUJOURS consultable en
  /// entier (tooltip) et dans la fiche detaillee (aucune info perdue).
  Widget _cellText(
    String text, {
    TextStyle? style,
    TextAlign align = TextAlign.left,
    int maxLines = 1,
  }) {
    final clean = text.trim().isEmpty ? 'Non renseigné' : text;
    return Tooltip(
      message: clean,
      waitDuration: const Duration(milliseconds: 500),
      child: Text(
        clean,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        style: style,
      ),
    );
  }

  Widget _tableRow(
    Medication m,
    int i, {
    required double medW,
    required bool isDark,
    required Color muted,
    required Color stripe,
    required Color divider,
  }) {
    const cellStyle = TextStyle(fontSize: 12.5);
    final qty = _stock[m.id];
    final statusLabel = m.status == 'available'
        ? 'Disponible'
        : (m.status == 'archived' ? 'Archivé' : m.status);
    final statusColor =
        m.status == 'available' ? AppColors.success : AppColors.warning;
    final stockText =
        qty == null ? 'Non suivi' : (qty > 0 ? Fmt.number(qty) : '0');
    final stockColor =
        qty == null ? muted : (qty > 0 ? AppColors.success : AppColors.danger);

    return Material(
      color: i.isOdd ? stripe : Colors.transparent,
      child: InkWell(
        onTap: () => _showDetail(m),
        child: Container(
          height: 48,
          decoration:
              BoxDecoration(border: Border(bottom: BorderSide(color: divider))),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              _dataCell(
                medW,
                Row(
                  children: [
                    MedicationImage(
                      variant: MedicationImageVariant.table,
                      photoUrl: m.photoUrl,
                      imageStatus: m.imageStatus,
                      semanticLabel: m.name,
                      name: m.name,
                      dosage: m.dosage,
                      form: m.form,
                      presentation: m.presentation,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _cellText(m.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12.5)),
                          if ((m.presentation ?? '').trim().isNotEmpty)
                            _cellText(m.presentation!,
                                style: TextStyle(fontSize: 11, color: muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.description),
                _cellText(_notProvided(m.dci),
                    style: cellStyle.copyWith(color: muted)),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.code),
                _cellText(_notProvided(m.dosage), style: cellStyle),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.code),
                _cellText(_notProvided(m.form), style: cellStyle),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.description),
                _cellText(_notProvided(m.laboratoryName), style: cellStyle),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.money),
                _cellText(
                    m.priceSale > 0 ? Fmt.money(m.priceSale) : 'Non renseigné',
                    align: TextAlign.right,
                    style: cellStyle.copyWith(fontWeight: FontWeight.w700)),
                align: TextAlign.right,
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.status),
                Tooltip(
                  message: statusLabel,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: statusColor)),
                  ),
                ),
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.quantity),
                Tooltip(
                  message: stockText,
                  child: Text(stockText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: stockColor)),
                ),
                align: TextAlign.right,
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.code),
                Center(
                  child: IconButton(
                    tooltip: 'Voir posologie',
                    icon: const Icon(Icons.medication_outlined,
                        size: 18, color: AppColors.gold),
                    onPressed: () => _showPosology(m),
                    // Cible tactile mesurée à 44x44 : VisualDensity.compact
                    // rendait 40x40 (sous le seuil), constraints est ignoré
                    // par IconButton dans cette version de Flutter.
                    visualDensity:
                        const VisualDensity(horizontal: -1, vertical: -1),
                    padding: EdgeInsets.zero,
                  ),
                ),
                align: TextAlign.center,
              ),
              _dataCell(
                TableColumnWidths.width(TableColumnType.actionsWide),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Fiche détaillée',
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      visualDensity:
                          const VisualDensity(horizontal: -1, vertical: -1),
                      onPressed: () => _showDetail(m),
                    ),
                    IconButton(
                      tooltip: 'Modifier',
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      visualDensity:
                          const VisualDensity(horizontal: -1, vertical: -1),
                      onPressed: () => _showForm(m).then((changed) {
                        if (changed) {
                          _load(page: _page, query: _search.text);
                        }
                      }),
                    ),
                  ],
                ),
                align: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Dialogue de posologie — accès rapide aux informations de dosage.
  /// Affiche les données disponibles et signale clairement ce qui manque.
  void _showPosology(Medication m) {
    final locale = context.read<AuthStore>().locale;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const unverified = 'Information non vérifiée ou indisponible';

    String np(String? v) => (v == null || v.trim().isEmpty) ? unverified : v;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? AppColors.pharmaSurface : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.medication_outlined,
                color: AppColors.gold, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(m.name,
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 18),
                  maxLines: 2),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _PosologyRow(label: 'Dosage', value: np(m.dosage)),
              _PosologyRow(label: 'Forme', value: np(m.form)),
              _PosologyRow(label: 'Présentation', value: np(m.presentation)),
              _PosologyRow(
                  label: 'Substance active', value: np(m.substanceActive)),
              _PosologyRow(label: 'Composition', value: np(m.composition)),
              const _PosologyRow(
                  label: 'Voie d\'administration', value: unverified),
              const _PosologyRow(label: 'Dose prescrite', value: unverified),
              const _PosologyRow(label: 'Fréquence', value: unverified),
              const _PosologyRow(
                  label: 'Durée du traitement', value: unverified),
              const _PosologyRow(label: 'Précautions', value: unverified),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.3)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline,
                        color: AppColors.warning, size: 20),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Cette posologie est indicative. Les informations de dose, fréquence, durée et précautions '
                        'ne sont pas disponibles dans la base catalogue. Seule une prescription médicale '
                        'fait foi pour l\'administration au patient.',
                        style:
                            TextStyle(fontSize: 12, color: AppColors.warning),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(S.t('close', locale)),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: Text(S.t('edit', locale)),
            onPressed: () {
              Navigator.pop(context);
              _showForm(m).then((changed) {
                if (changed) _load(page: _page, query: _search.text);
              });
            },
          ),
        ],
      ),
    );
  }

  /// Grille responsive multi-produits par ligne : les photos vérifiées sont
  /// mises en avant (variante `catalog`), avec nom, dosage, forme et
  /// conditionnement clairement distingués. Les données restent visibles
  /// pendant le chargement des photos (vignette seule en attente).
  Widget _buildCatalogGrid(bool isDark, String locale) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final cols = w < 360
          ? 1
          : (w < 620
              ? 2
              : (w < 900 ? 3 : (w < 1300 ? 4 : 5)));
      final pad = w < 620 ? 12.0 : 16.0;
      const spacing = 10.0;
      final cardW = (w - pad * 2 - spacing * (cols - 1)) / cols;
      // Photo carrée adaptative (ratio conservé via BoxFit.contain) bornée
      // pour rester dans la plage catalogue 120-180 px visuels.
      final inner = (cardW - 26).clamp(64.0, 150.0).toDouble();
      final extent = inner + 10 + 166;
      return CustomScrollView(
        controller: _vScroll,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 8, pad, 4),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: spacing,
                mainAxisSpacing: spacing,
                mainAxisExtent: extent,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) =>
                    _gridCard(_items[i], inner, isDark, cols == 1),
                childCount: _items.length,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Column(
              children: [
                if (_items.length < _total) _buildLoadMore(locale),
                if (_items.length >= _total && _items.isNotEmpty)
                  _buildTotalCounter(isDark),
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _gridCard(Medication m, double inner, bool isDark, bool singleCol) {
    final qty = _stock[m.id];
    final statusLabel = m.status == 'available'
        ? 'Disponible'
        : (m.status == 'archived' ? 'Archivé' : m.status);
    final statusColor =
        m.status == 'available' ? AppColors.success : AppColors.warning;
    final muted = isDark ? Colors.white70 : Colors.black54;
    final dosage = _notProvided(m.dosage);
    final form = _notProvided(m.form);
    final pres = (m.presentation ?? '').trim().isNotEmpty
        ? m.presentation!.trim()
        : ((m.packagingType ?? '').trim());
    final stockText = qty == null
        ? 'Non suivi'
        : (qty > 0 ? '${Fmt.number(qty)} en stock' : '0 sans stock');
    final stockColor = qty == null
        ? muted
        : (qty > 0 ? AppColors.success : AppColors.danger);

    return GlassCard(
      radius: BorderRadius.circular(16),
      padding: const EdgeInsets.all(10),
      onTap: () => _showDetail(m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: MedicationImage(
              variant: MedicationImageVariant.catalog,
              size: inner,
              photoUrl: m.photoUrl,
              imageStatus: m.imageStatus,
              semanticLabel: m.name,
              name: m.name,
              dosage: m.dosage,
              form: m.form,
              presentation: m.presentation,
            ),
          ),
          const SizedBox(height: 8),
          Tooltip(
            message: m.name,
            waitDuration: const Duration(milliseconds: 500),
            child: Text(
              m.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontWeight: FontWeight.w700, fontSize: 13, height: 1.15),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '$dosage · $form',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 11.5, height: 1.2, color: muted),
          ),
          if (pres.isNotEmpty)
            Text(
              pres,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: muted),
            ),
          const Spacer(),
          Row(
            children: [
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: statusColor),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                m.priceSale > 0 ? Fmt.money(m.priceSale) : '—',
                maxLines: 1,
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: singleCol ? 13.5 : 12.5,
                    color: isDark
                        ? AppColors.champagne
                        : AppColors.champagneInk),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            stockText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 10.5,
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: stockColor),
          ),
        ],
      ),
    );
  }

  /// Cartes produits pour les petits écrans (<600px) : le tableau à
  /// 12 colonnes y déborde horizontalement même avec son défilement dédié.
  Widget _buildMobileCards(bool isDark) {
    final muted = isDark ? Colors.white60 : Colors.black54;
    return Column(
      children: [
        for (final m in _items) _mobileCard(m, muted),
      ],
    );
  }

  Widget _mobileCard(Medication m, Color muted) {
    final qty = _stock[m.id];
    final statusLabel = m.status == 'available'
        ? 'Disponible'
        : (m.status == 'archived' ? 'Archivé' : m.status);
    final statusColor =
        m.status == 'available' ? AppColors.success : AppColors.warning;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassCard(
        radius: BorderRadius.circular(16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onTap: () => _showDetail(m),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MedicationImage(
              variant: MedicationImageVariant.list,
              photoUrl: m.photoUrl,
              imageStatus: m.imageStatus,
              semanticLabel: m.name,
              name: m.name,
              dosage: m.dosage,
              form: m.form,
              presentation: m.presentation,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: m.name,
                    child: Text(m.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13)),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      _notProvided(m.dci),
                      _notProvided(m.dosage),
                      _notProvided(m.form),
                      if ((m.presentation ?? '').trim().isNotEmpty)
                        m.presentation!,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: muted),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(statusLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: statusColor)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          qty == null
                              ? 'Non suivi'
                              : (qty > 0
                                  ? '${Fmt.number(qty)} (en stock)'
                                  : '0 (sans stock)'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: qty == null
                                  ? muted
                                  : (qty > 0
                                      ? AppColors.success
                                      : AppColors.danger)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  m.priceSale > 0 ? Fmt.money(m.priceSale) : '—',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? AppColors.champagne
                          : AppColors.champagneInk),
                ),
                const SizedBox(height: 2),
                IconButton(
                  tooltip: 'Modifier',
                  visualDensity:
                      const VisualDensity(horizontal: -1, vertical: -1),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: () => _showForm(m).then((changed) {
                    if (changed) _load(page: _page, query: _search.text);
                  }),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Ligne d'information pour le dialogue de posologie.
class _PosologyRow extends StatelessWidget {
  final String label;
  final String value;
  const _PosologyRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? Colors.white60 : Colors.black45;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 160,
            child: Text(label, style: TextStyle(fontSize: 13, color: muted)),
          ),
          Expanded(
            child: Text(value,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// Section de titre dans le formulaire d'ajout/modification.
class _FormSection extends StatelessWidget {
  final String title;
  const _FormSection(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(
        children: [
          const Icon(Icons.circle, size: 6, color: AppColors.gold),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: AppColors.gold,
                letterSpacing: 0.4),
          ),
          const SizedBox(width: 8),
          const Expanded(
              child: Divider(
                  color: AppColors.goldBorder, height: 1, thickness: 1)),
        ],
      ),
    );
  }
}

/// Champ avec suggestions (combo searchable) : tap => panneau de recherche.
class _SearchableField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String hint;
  final List<String> options;
  const _SearchableField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.options,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            suffixIcon: IconButton(
              tooltip: 'Choisir dans les laboratoires existants',
              icon: const Icon(Icons.search, size: 18),
              onPressed: () => _openPicker(context),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openPicker(BuildContext context) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        final filter = TextEditingController();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: StatefulBuilder(
              builder: (context, setSheetState) {
                final q = filter.text.trim().toLowerCase();
                final list = q.isEmpty
                    ? options
                    : options
                        .where((o) => o.toLowerCase().contains(q))
                        .toList();
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: filter,
                      autofocus: true,
                      onChanged: (_) => setSheetState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Rechercher un laboratoire…',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 320,
                      child: list.isEmpty
                          ? const Center(child: Text('Aucun laboratoire'))
                          : ListView.builder(
                              itemCount: list.length,
                              itemBuilder: (context, i) => ListTile(
                                dense: true,
                                title: Text(list[i]),
                                onTap: () => Navigator.pop(context, list[i]),
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
    if (selected != null) controller.text = selected;
  }
}

class _MedicationDetail extends StatefulWidget {
  final Medication medication;
  final double? stock;
  final VoidCallback onEdit;
  final VoidCallback? onChanged;
  const _MedicationDetail(
      {required this.medication,
      this.stock,
      required this.onEdit,
      this.onChanged});

  @override
  State<_MedicationDetail> createState() => _MedicationDetailState();
}

class _MedicationDetailState extends State<_MedicationDetail> {
  Map<String, dynamic>? _details;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    final r = await ApiClient.instance
        .get('/catalog/medications/${widget.medication.id}/details');
    if (!mounted) return;
    setState(() {
      if (r.success && r.data is Map) {
        _details = Map<String, dynamic>.from(r.data as Map);
      }
      _loading = false;
    });
  }

  static const String _unverified = 'Information non vérifiée ou indisponible';

  Future<void> _managePhoto() async {
    final changed = await showCatalogImageManager(
      context,
      medication: widget.medication,
      canEdit:
          context.read<AuthStore>().user?.hasPermission('catalog:edit') ??
              false,
    );
    if (changed) {
      widget.onChanged?.call();
      if (mounted) Navigator.of(context).maybePop();
    }
  }

  String _notProvided(dynamic v) {
    final s = v == null ? '' : '$v'.trim();
    return s.isEmpty ? 'Non renseigné' : s;
  }

  String _np(dynamic v) {
    if (v == null) return _unverified;
    final s = '$v'.trim();
    return s.isEmpty || s == '0.0' || s == '0' ? _unverified : s;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? Colors.white60 : Colors.black54;
    final locale = context.read<AuthStore>().locale;
    final m = widget.medication;
    final med = _details?['medication'] as Map<String, dynamic>?;
    final lab = _details?['laboratory'] as Map<String, dynamic>?;
    final prov = _details?['provenance'] as Map<String, dynamic>?;
    final ref = _details?['reference'] as Map<String, dynamic>?;
    final stockQty = _details != null
        ? ((_details!['stock'] as Map?)?['quantity'] as num?)?.toDouble()
        : widget.stock;

    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 165,
                child: Text(label, style: TextStyle(color: muted)),
              ),
              Expanded(
                child: Text(value,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        );

    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Row(children: [
            const Icon(Icons.circle, size: 6, color: AppColors.gold),
            const SizedBox(width: 8),
            Text(title,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppColors.gold)),
          ]),
        );

    final dci = med?['dci'] ?? m.dci ?? (ref?['dci'] as String?);
    final substance = med?['substance_active'] ?? ref?['substance_active'];
    final dosage = med?['dosage'] ?? m.dosage;
    final form = med?['form'] ?? m.form;
    final pres = med?['presentation'] ?? m.presentation;
    final labName = med?['laboratory_name'] ?? lab?['name'] ?? m.laboratoryName;
    final tva = med?['tva_rate'] ?? m.tvaRate;
    final classe = med?['therapeutic_class'] ?? m.therapeuticClass;
    final workflow = m.hasImageWorkflow ||
        (med != null && med.containsKey('image_status'));
    final photoStatus =
        (med?['image_status'] as String?) ?? m.imageStatus;
    final photoUrl = (med?['photo_url'] as String?) ?? m.photoUrl;
    final photoSourceType = (med?['image_source_type'] as String?) ??
        m.imageSourceType;
    final photoSourceUrl =
        (med?['image_source_url'] as String?) ?? m.imageSourceUrl;
    final photoVerifiedAt =
        (med?['image_verified_at'] as String?) ?? m.imageVerifiedAt;
    final photoVerifiedBy =
        (med?['image_verified_by']?.toString()) ?? m.imageVerifiedBy;
    final photoNote = (med?['image_review_note'] as String?) ??
        m.imageReviewNote;
    final photoUpdatedAt =
        (med?['image_updated_at']?.toString()) ?? m.imageUpdatedAt;

    final displayStatus = MedicationImage.normalizeStatus(
        workflow ? photoStatus : ProductImageStatus.missing);

    Widget infoBlock(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Nom complet : aucune troncature dans la fiche.
            Text(m.name,
                style: const TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              [
                _notProvided(dosage),
                _notProvided(form),
                if ('${pres ?? ''}'.trim().isNotEmpty)
                  '${pres ?? ''}'.trim(),
              ].join(' · '),
              style: TextStyle(fontSize: 12.5, color: muted),
            ),
            const SizedBox(height: 6),
            // Statut de vérification toujours visible (jamais implicite) :
            // avant migration, il est affiché honnêtement « Photo manquante ».
            MedicationImageStatusChip(imageStatus: displayStatus),
          ],
        );

    final editButton = IconButton(
        tooltip: 'Modifier',
        onPressed: widget.onEdit,
        icon: const Icon(Icons.edit_outlined));

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LayoutBuilder(builder: (context, constraints) {
              final narrow = constraints.maxWidth < 520;
              // Photo principale nettement plus grande qu'en liste ; le clic
              // ouvre l'aperçu agrandi (uniquement si photo vérifiée réelle).
              final side = narrow ? 110.0 : 170.0;
              final photo = MedicationImage(
                variant: MedicationImageVariant.detail,
                size: side,
                photoUrl: photoUrl,
                imageStatus: displayStatus,
                semanticLabel: m.name,
                name: m.name,
                dosage: dosage?.toString(),
                form: form?.toString(),
                presentation: pres?.toString(),
              );
              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        photo,
                        const SizedBox(width: 12),
                        Expanded(child: infoBlock(context)),
                      ],
                    ),
                    Align(
                        alignment: Alignment.centerRight, child: editButton),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  photo,
                  const SizedBox(width: 16),
                  Expanded(child: infoBlock(context)),
                  editButton,
                ],
              );
            }),
            const SizedBox(height: 4),
            Text(
              _details == null && _loading
                  ? 'Chargement…'
                  : (_details == null ? 'Détails indisponibles' : ''),
              style: TextStyle(fontSize: 12, color: muted),
            ),
            section('Photo'),
            if (!workflow)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'Workflow photo non déployé : la migration additive '
                  'Session 3 n\'est pas appliquée sur cet environnement. '
                  'Aucune photo n\'est affichée comme exacte.',
                  style: TextStyle(fontSize: 12, color: muted),
                ),
              )
            else ...[
              row('Statut photo', ProductImageStatus.label(photoStatus)),
              row('Type de source',
                  photoSourceType == null
                      ? _unverified
                      : catalogImageSourceLabel(photoSourceType)),
              row('URL de la photo', _np(photoUrl)),
              row('URL source (preuve)', _np(photoSourceUrl)),
              row('Vérifiée le', _np(photoVerifiedAt)),
              row('Vérifiée par', photoVerifiedBy ?? _unverified),
              row('Note de contrôle',
                  (photoNote ?? '').trim().isEmpty ? _unverified : photoNote!),
              row('Dernière mise à jour', _np(photoUpdatedAt)),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.photo_camera_back_outlined, size: 18),
                  label: const Text('Gérer la photo de cette présentation'),
                  onPressed: _managePhoto,
                ),
              ),
            ],
            section('Identité'),
            row('Nom commercial', m.name),
            row('DCI', _np(dci)),
            row('Code-barres (EAN-13)',
                _np(med?['barcode_ean13'] ?? m.barcodeEan13)),
            row('QR / DataMatrix', _np(med?['qr_code'])),
            section('Caractéristiques'),
            row('Dosage', _np(dosage)),
            row('Forme', _np(form)),
            row('Présentation', _np(pres)),
            row('Conditionnement',
                _np(med?['packaging_type'] ?? m.packagingType)),
            row('Unités par boîte',
                _np(med?['units_per_box'] ?? m.unitsPerBox)),
            row('Volume / poids',
                _np(med?['volume_weight'] ?? m.volumeWeight)),
            row('N° AMM',
                _np(med?['amm_number'] ?? ref?['amm_number'] ?? m.ammNumber)),
            row('Substance active', _np(substance)),
            row('Composition', _np(med?['composition'])),
            section('Laboratoire'),
            row('Laboratoire', _np(labName)),
            section('Prix'),
            row('PPV', m.priceSale > 0 ? Fmt.money(m.priceSale) : _unverified),
            row(
                'PH',
                (ref?['ph'] != null)
                    ? Fmt.money(double.parse('${ref!['ph']}'))
                    : _unverified),
            row(
                'PPC',
                (med?['ppc'] != null)
                    ? Fmt.money(double.parse('${med!['ppc']}'))
                    : ((ref?['ppc'] != null)
                        ? Fmt.money(double.parse('${ref!['ppc']}'))
                        : _unverified)),
            row('PFHT (achat)',
                m.pricePurchase > 0 ? Fmt.money(m.pricePurchase) : _unverified),
            row('TVA', '${_np(tva)} %'),
            section('Thérapeutique'),
            row('Classe thérapeutique', _np(classe)),
            row('Pathologie', _unverified),
            row('Indication', _unverified),
            row('RCP', _unverified),
            section('Stock'),
            row('Quantité',
                stockQty == null ? 'Non suivi' : Fmt.number(stockQty)),
            row(
                'Disponibilité',
                stockQty == null
                    ? _unverified
                    : (stockQty > 0 ? 'En stock' : 'Sans stock')),
            row('Stock minimum', _np(med?['min_stock'] ?? m.minStock)),
            row('Emplacement', _np(med?['shelf_location'] ?? m.shelfLocation)),
            section('Source'),
            row('Source', _np(prov?['source'])),
            row(
                'URL source',
                prov?['source_url'] == null
                    ? _unverified
                    : '${prov!['source_url']}'),
            row('Date source', _np(prov?['date_source'])),
            row('Date import', _np(prov?['date_import'])),
            if (ref != null) ...[
              row('Code produit', _np(ref['code_produit'])),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.view_in_ar),
                label: Text(S.t('viewInPlan', locale)),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PharmacyPlanPage(focusZoneId: m.zone),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
