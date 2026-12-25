/// Médicament (entité catalogue, sous-ensemble utilisé par POS & stock).
class Medication {
  final String id;
  final String name;
  final String? dci;
  final String? genericName;
  final String? dosage;
  final String? form;
  final String? presentation;
  final String? photoUrl;
  final String? barcodeEan13;
  final double pricePurchase;
  final double priceSale;
  final double tvaRate;
  final bool prescriptionRequired;
  final double reorderLevel;
  final double minStock;
  final String status;
  final double? stockQuantity;
  final String? categoryId;
  final String? categoryName;
  final String? parentCategoryName;

  /// Emplacement physique : identifiant de zone du Plan 3D (ex: 'meds').
  final String? shelfLocation;

  /// Laboratoire / fabricant (texte libre, saisie pharmacien).
  final String? laboratoryName;

  /// Classe th�rapeutique (texte libre, saisie pharmacien).
  final String? therapeuticClass;

  /// Substance active (colonne additive 933).
  final String? substanceActive;

  /// Composition libre (colonne additive 933).
  final String? composition;

  /// Prix hors / PPC (colonnes additives 935, copie fidele reference).
  final double? ph;
  final double? ppc;

  /// FK vers laboratories (laboratoire rattache au produit).
  final String? laboratoryId;

  /// Numero AMM (colonne additive 20261012170000_medications_amm_number).
  final String? ammNumber;

  /// Identite complete de presentation (colonnes additives Session 3).
  final int? unitsPerBox;
  final String? packagingType;
  final String? volumeWeight;

  /// Workflow photo Session 3 : statut, source et preuve de verification.
  /// Statuts : missing | discovered | ambiguous | verified | rejected |
  /// needs_review. Une photo n'est affichable que si `hasVerifiedPhoto`.
  final String imageStatus;
  final String? imageSourceType;
  final String? imageSourceUrl;
  final String? imageVerifiedAt;
  final String? imageVerifiedBy;
  final String? imageReviewNote;
  final String? imageUpdatedAt;

  /// Vrai si la reponse API contenait la colonne `image_status`
  /// (migration Session 3 appliquee). Sert a ne jamais envoyer de champs
  /// inconnus du backend avant migration.
  final bool hasImageWorkflow;

  const Medication({
    required this.id,
    required this.name,
    this.ammNumber,
    this.unitsPerBox,
    this.packagingType,
    this.volumeWeight,
    this.imageStatus = 'missing',
    this.imageSourceType,
    this.imageSourceUrl,
    this.imageVerifiedAt,
    this.imageVerifiedBy,
    this.imageReviewNote,
    this.imageUpdatedAt,
    this.hasImageWorkflow = false,
    this.dci,
    this.genericName,
    this.dosage,
    this.form,
    this.presentation,
    this.photoUrl,
    this.barcodeEan13,
    this.pricePurchase = 0,
    this.priceSale = 0,
    this.tvaRate = 0,
    this.prescriptionRequired = false,
    this.reorderLevel = 0,
    this.minStock = 0,
    this.status = 'available',
    this.stockQuantity,
    this.categoryId,
    this.categoryName,
    this.parentCategoryName,
    this.shelfLocation,
    this.laboratoryName,
    this.therapeuticClass,
    this.substanceActive,
    this.composition,
    this.ph,
    this.ppc,
    this.laboratoryId,
  });

  /// Zone du Plan 3D ou se trouve le medicament (derivee de `shelfLocation`).
  String? get zone => shelfLocation;

  /// Une photo n'est affichee comme EXACTE que si elle est verifiee et
  /// possede une URL. Tout autre etat affiche un visuel neutre
  /// "Photo non disponible" (jamais de photo approximative).
  bool get hasVerifiedPhoto =>
      imageStatus == 'verified' &&
      photoUrl != null &&
      photoUrl!.trim().isNotEmpty;

  bool get inStock => (stockQuantity ?? 0) > 0;
  bool get isLowStock => (stockQuantity ?? 0) <= minStock;

  factory Medication.fromJson(Map<String, dynamic> json) => Medication(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        dci: json['dci'] as String?,
        genericName:
            json['generic_name'] as String? ?? json['genericName'] as String?,
        dosage: json['dosage'] as String?,
        form: json['form'] as String?,
        presentation: json['presentation'] as String?,
        photoUrl: json['photo_url'] as String? ?? json['photoUrl'] as String?,
        barcodeEan13:
            json['barcode_ean13'] as String? ?? json['barcodeEan13'] as String?,
        pricePurchase: _d(json['price_purchase'] ?? json['pricePurchase']),
        priceSale: _d(json['price_sale'] ?? json['priceSale']),
        tvaRate: _d(json['tva_rate'] ?? json['tvaRate'], 0),
        prescriptionRequired: json['prescription_required'] as bool? ??
            json['prescriptionRequired'] as bool? ??
            false,
        reorderLevel: _d(json['reorder_level'] ?? json['reorderLevel']),
        minStock: _d(json['min_stock'] ?? json['minStock']),
        status: json['status'] as String? ?? 'available',
        categoryId: json['category_id'] as String?,
        categoryName: json['category_name'] as String?,
        parentCategoryName: json['parent_category_name'] as String?,
        shelfLocation: json['shelf_location'] as String?,
        laboratoryName: json['laboratory_name'] as String? ??
            json['laboratoryName'] as String?,
        therapeuticClass: json['therapeutic_class'] as String? ??
            json['therapeuticClass'] as String?,
        substanceActive: json['substance_active'] as String?,
        composition: json['composition'] as String?,
        ph: json['ph'] == null ? null : _d(json['ph']),
        ppc: json['ppc'] == null ? null : _d(json['ppc']),
        laboratoryId: json['laboratory_id'] as String?,
        ammNumber: (json['amm_number'] ?? json['ammNumber']) as String?,
        unitsPerBox: (json['units_per_box'] as num?)?.toInt(),
        packagingType:
            (json['packaging_type'] ?? json['packagingType']) as String?,
        volumeWeight:
            (json['volume_weight'] ?? json['volumeWeight']) as String?,
        imageStatus: (json['image_status'] ?? json['imageStatus']) as String? ??
            'missing',
        imageSourceType: (json['image_source_type'] ??
            json['imageSourceType']) as String?,
        imageSourceUrl:
            (json['image_source_url'] ?? json['imageSourceUrl']) as String?,
        imageVerifiedAt: (json['image_verified_at'] ??
            json['imageVerifiedAt'])?.toString(),
        imageVerifiedBy: (json['image_verified_by'] ??
            json['imageVerifiedBy'])?.toString(),
        imageReviewNote:
            (json['image_review_note'] ?? json['imageReviewNote']) as String?,
        imageUpdatedAt: (json['image_updated_at'] ??
            json['imageUpdatedAt'])?.toString(),
        hasImageWorkflow: json.containsKey('image_status') ||
            json.containsKey('imageStatus'),
        stockQuantity: json['stock_quantity'] != null
            ? _d(json['stock_quantity'])
            : (json['stock'] != null ? _d(json['stock']) : null),
      );

  static double _d(dynamic value, [double fallback = 0]) {
    if (value == null) return fallback;
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? fallback;
  }
}
