/* ===========================================================
   PHARMA+ — Logique métier SaaS (Super Admin)
   Mission Session 1 — Super Admin SaaS.

   Fonctions PURES (aucune dépendance Deno/Supabase/réseau) pour être
   testées avec `deno test` (saas_test.ts) et réutilisées par les routes
   de l'Edge Function (source de vérité côté serveur, jamais seulement
   dans l'interface).

   Périmètre : machine à états des demandes de souscription, validations
   des 5 étapes du formulaire public, contrôle des documents, calculs de
   dates de renouvellement réels, transitions de statut de licence.
   =========================================================== */

/* ---- Constantes miroir des contraintes SQL (migration
   20261223120000_saas_foundation.sql) ---- */

/** Statuts d'une demande de souscription (CHECK subscription_requests.status). */
export const REQUEST_STATUSES = [
  "pending",
  "corrections_requested",
  "approved",
  "rejected",
] as const;
export type RequestStatus = (typeof REQUEST_STATUSES)[number];

/** Événements tracés (CHECK subscription_request_events.event). */
export const REQUEST_EVENTS = [
  "submitted",
  "viewed",
  "corrections_requested",
  "approved",
  "rejected",
  "account_created",
  "note",
] as const;
export type RequestEvent = (typeof REQUEST_EVENTS)[number];

/** Types de documents justificatifs (CHECK doc_type). */
export const DOC_TYPES = ["id_proof", "authorization", "other"] as const;
export type DocType = (typeof DOC_TYPES)[number];

/** Formats autorisés (bucket saas-documents, allowed_mime_types). */
export const DOC_ALLOWED_MIME = [
  "image/jpeg",
  "image/png",
  "application/pdf",
] as const;

/** Taille maximale d'un document (bucket saas-documents, 10 Mo). */
export const DOC_MAX_SIZE_BYTES = 10 * 1024 * 1024;

/** Qualités du représentant légal (étape 1 du formulaire public). */
export const LEGAL_QUALITIES = [
  "owner",
  "manager",
  "legal_representative",
] as const;
export type LegalQuality = (typeof LEGAL_QUALITIES)[number];

/** Statut de l'officine (étape 2 du formulaire public). */
export const OFFICINE_STATUSES = ["authorized", "in_progress"] as const;
export type OfficineStatus = (typeof OFFICINE_STATUSES)[number];

/** Cycles de facturation (CHECK saas_plans / subscription_requests). */
export const BILLING_CYCLES = ["monthly", "annual"] as const;
export type BillingCycle = (typeof BILLING_CYCLES)[number];

/* ---- Types de résultat de validation ---- */

export interface FieldError {
  field: string;
  message: string;
}
export interface ValidationResult {
  ok: boolean;
  errors: FieldError[];
}

function fail(field: string, message: string): FieldError {
  return { field, message };
}

function okResult(errors: FieldError[]): ValidationResult {
  return { ok: errors.length === 0, errors };
}

/* ---- Validations de format (serveur, jamais seulement frontend) ---- */

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const PHONE_MA_RE = /^(\+212|0)[5-7]\d{8}$/;

/** Email valide (tolère les espaces de bord). */
export function isEmail(v: unknown): boolean {
  return typeof v === "string" && EMAIL_RE.test(v.trim());
}

/**
 * Téléphone marocain valide : +212 ou 0, suivi de 5-7 puis 8 chiffres.
 * Tolère séparateurs (espaces, points, tirets) en saisie.
 */
export function isPhoneMA(v: unknown): boolean {
  if (typeof v !== "string") return false;
  return PHONE_MA_RE.test(v.replace(/[\s.\-/]/g, ""));
}

/** Chaîne non vide après trim, longueur bornée. */
function isFilledString(
  v: unknown,
  field: string,
  errors: FieldError[],
  min = 1,
  max = 500,
): string | null {
  if (typeof v !== "string" || v.trim().length < min || v.trim().length > max) {
    errors.push(
      fail(
        field,
        `Champ obligatoire (${min} à ${max} caractères)`,
      ),
    );
    return null;
  }
  return v.trim();
}

/** Date ISO valide (AAAA-MM-JJ), pas de timestamp ni de format libre. */
function isValidIsoDate(v: unknown): v is string {
  if (typeof v !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(v)) return false;
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}

/* ---- Numéro de dossier unique ---- */

/**
 * Format du numéro de dossier : SUB-<année>-<séquence 5 chiffres>.
 * Miroir exact de la RPC SQL fn_next_saas_dossier_number()
 * (séquence saas_dossier_seq) — testé pour cohérence des deux côtés.
 */
export function formatDossierNumber(year: number, seq: number): string {
  return `SUB-${year}-${String(seq).padStart(5, "0")}`;
}

/* ---- Machine à états des demandes (règle absolue : une demande validée
   ne crée PAS automatiquement un compte actif ; 'approved' n'autorise que
   la création manuelle ultérieure du compte par le Super Admin) ---- */

const REQUEST_TRANSITIONS: Record<
  RequestStatus,
  ReadonlySet<RequestStatus>
> = {
  pending: new Set<RequestStatus>([
    "corrections_requested",
    "approved",
    "rejected",
  ]),
  corrections_requested: new Set<RequestStatus>(["approved", "rejected"]),
  approved: new Set<RequestStatus>(),
  rejected: new Set<RequestStatus>(),
};

/** Transition de statut autorisée entre deux statuts de demande. */
export function canTransitionRequest(from: string, to: string): boolean {
  const allowed = REQUEST_TRANSITIONS[from as RequestStatus];
  if (!allowed) return false;
  return allowed.has(to as RequestStatus);
}

/** Un statut terminal ne peut plus être modifié (historique préservé). */
export function isTerminalRequestStatus(status: string): boolean {
  return status === "approved" || status === "rejected";
}

/**
 * Valide une décision du Super Admin (étape 7 — traitement des demandes).
 * Refus et demande de corrections exigent un motif (obligatoire).
 */
export function validateDecision(
  status: unknown,
  reason: unknown,
): ValidationResult {
  const errors: FieldError[] = [];
  if (
    typeof status !== "string" ||
    !["approved", "rejected", "corrections_requested"].includes(status)
  ) {
    errors.push(fail("status", "Décision invalide"));
    return okResult(errors);
  }
  if (status !== "approved") {
    const r = typeof reason === "string" ? reason.trim() : "";
    if (r.length < 5 || r.length > 2000) {
      errors.push(
        fail("reason", "Le motif est obligatoire (5 à 2000 caractères)"),
      );
    }
  }
  return okResult(errors);
}

/* ---- Étape 1 : informations administratives ---- */

/**
 * Validation serveur des informations administratives du demandeur.
 * Clones attendus : full_name, cin, quality, phone_primary,
 * phone_secondary (facultatif), email, address, city, region.
 */
export function validateAdminInfo(info: unknown): ValidationResult {
  const errors: FieldError[] = [];
  const o = (info && typeof info === "object" ? info : {}) as Record<
    string,
    unknown
  >;

  isFilledString(o.full_name, "full_name", errors, 2, 120);
  isFilledString(o.cin, "cin", errors, 3, 30);

  if (
    typeof o.quality !== "string" ||
    !(LEGAL_QUALITIES as readonly string[]).includes(o.quality)
  ) {
    errors.push(
      fail("quality", "Qualité invalide (propriétaire, gérant ou représentant légal)"),
    );
  }

  if (!isPhoneMA(o.phone_primary)) {
    errors.push(fail("phone_primary", "Téléphone principal marocain invalide"));
  }
  if (
    o.phone_secondary !== undefined &&
    o.phone_secondary !== null &&
    String(o.phone_secondary).trim() !== "" &&
    !isPhoneMA(o.phone_secondary)
  ) {
    errors.push(fail("phone_secondary", "Téléphone secondaire invalide"));
  }
  if (!isEmail(o.email)) {
    errors.push(fail("email", "E-mail invalide"));
  }

  isFilledString(o.address, "address", errors, 5, 300);
  isFilledString(o.city, "city", errors, 2, 100);
  isFilledString(o.region, "region", errors, 2, 100);

  return okResult(errors);
}

/* ---- Étape 2 : identification de l'officine ---- */

/**
 * Validation serveur de l'identification de l'officine.
 * Clones attendus : commercial_name, pharmacist_name, authorization_number,
 * order_number (facultatif), address, city, region, postal_code (facultatif),
 * phone, professional_email, opening_date (AAAA-MM-JJ), officine_status.
 */
export function validatePharmacyInfo(info: unknown): ValidationResult {
  const errors: FieldError[] = [];
  const o = (info && typeof info === "object" ? info : {}) as Record<
    string,
    unknown
  >;

  isFilledString(o.commercial_name, "commercial_name", errors, 2, 150);
  isFilledString(o.pharmacist_name, "pharmacist_name", errors, 2, 120);
  isFilledString(o.authorization_number, "authorization_number", errors, 2, 60);

  if (
    o.order_number !== undefined &&
    o.order_number !== null &&
    String(o.order_number).trim() !== ""
  ) {
    isFilledString(o.order_number, "order_number", errors, 2, 60);
  }

  isFilledString(o.address, "address", errors, 5, 300);
  isFilledString(o.city, "city", errors, 2, 100);
  isFilledString(o.region, "region", errors, 2, 100);

  if (
    o.postal_code !== undefined &&
    o.postal_code !== null &&
    String(o.postal_code).trim() !== "" &&
    !/^\d{4,6}$/.test(String(o.postal_code).trim())
  ) {
    errors.push(fail("postal_code", "Code postal invalide (4 à 6 chiffres)"));
  }

  if (!isPhoneMA(o.phone)) {
    errors.push(fail("phone", "Téléphone de l'officine marocain invalide"));
  }
  if (!isEmail(o.professional_email)) {
    errors.push(fail("professional_email", "E-mail professionnel invalide"));
  }

  if (!isValidIsoDate(o.opening_date)) {
    errors.push(
      fail("opening_date", "Date d'ouverture invalide (format AAAA-MM-JJ)"),
    );
  }

  if (
    typeof o.officine_status !== "string" ||
    !(OFFICINE_STATUSES as readonly string[]).includes(o.officine_status)
  ) {
    errors.push(
      fail(
        "officine_status",
        "Statut d'officine invalide (autorisée ou en cours d'ouverture)",
      ),
    );
  }

  return okResult(errors);
}

/* ---- Étape 3 : documents justificatifs ---- */

/**
 * Validation serveur des métadonnées d'un document (format + taille),
 * en plus des contrôles du bucket Storage (défense en profondeur).
 */
export function validateDocumentMeta(
  docType: unknown,
  mimeType: unknown,
  sizeBytes: unknown,
): ValidationResult {
  const errors: FieldError[] = [];

  if (
    typeof docType !== "string" ||
    !(DOC_TYPES as readonly string[]).includes(docType)
  ) {
    errors.push(fail("doc_type", "Type de document invalide"));
  }
  if (
    typeof mimeType !== "string" ||
    !(DOC_ALLOWED_MIME as readonly string[]).includes(mimeType)
  ) {
    errors.push(
      fail("mime_type", "Format non autorisé (JPEG, PNG ou PDF uniquement)"),
    );
  }
  if (
    typeof sizeBytes !== "number" ||
    !Number.isInteger(sizeBytes) ||
    sizeBytes <= 0 ||
    sizeBytes > DOC_MAX_SIZE_BYTES
  ) {
    errors.push(
      fail("size_bytes", "Taille invalide (1 octet à 10 Mo)"),
    );
  }

  return okResult(errors);
}

/**
 * Pièces requises selon le statut de l'officine (étape 3) :
 * - officine déjà autorisée : pièce d'identité + autorisation officielle ;
 * - officine en cours d'ouverture : pièce d'identité uniquement
 *   (l'autorisation sera fournie ultérieurement).
 */
export function requiredDocTypes(officineStatus: unknown): DocType[] {
  return officineStatus === "authorized"
    ? ["id_proof", "authorization"]
    : ["id_proof"];
}

/* ---- Étape 4 : choix de l'abonnement ---- */

/**
 * Validation du choix d'offre côté serveur :
 * l'offre doit exister, être active, avoir un tarif configuré pour le
 * cycle choisi (un tarif NULL = non configurable => souscription refusée),
 * et le cycle doit être mensuel ou annuel.
 */
export function validatePlanSelection(
  plan: unknown,
  billingCycle: unknown,
): ValidationResult {
  const errors: FieldError[] = [];
  const p = (plan && typeof plan === "object" ? plan : {}) as Record<
    string,
    unknown
  >;

  if (typeof p.code !== "string" || p.code.length === 0) {
    errors.push(fail("plan", "Offre inconnue"));
    return okResult(errors);
  }
  if (p.is_active !== true) {
    errors.push(fail("plan", "Offre désactivée"));
  }

  if (
    typeof billingCycle !== "string" ||
    !(BILLING_CYCLES as readonly string[]).includes(billingCycle)
  ) {
    errors.push(fail("billing_cycle", "Cycle de facturation invalide"));
    return okResult(errors);
  }

  const price =
    billingCycle === "monthly" ? p.price_monthly : p.price_annual;
  if (price === null || price === undefined || price === "") {
    errors.push(
      fail("billing_cycle", "Tarif de cette offre non configuré"),
    );
  }

  return okResult(errors);
}

/* ---- Renouvellements : calculs de dates RÉELS (étape 10) ---- */

/**
 * Calcule la nouvelle date d'expiration d'une licence à partir d'une date
 * de base et d'un nombre de jours.
 * - base = expiration actuelle si elle est valide et dans le futur,
 *   sinon aujourd'hui (UTC) — pas de dérive cumulée sur les licences
 *   expirées depuis longtemps ;
 * - calcul en jour civil via UTC pour éviter les décalages de fuseau.
 */
export function computeRenewalExpiry(
  currentExpiry: string | null | undefined,
  days: number,
  today?: Date,
): string {
  if (!Number.isInteger(days) || days <= 0 || days > 3660) {
    throw new Error("Durée de renouvellement invalide (1 à 3660 jours)");
  }
  const now = today ?? new Date();
  const todayUtc = Date.UTC(
    now.getUTCFullYear(),
    now.getUTCMonth(),
    now.getUTCDate(),
  );
  let base = todayUtc;
  if (typeof currentExpiry === "string" && isValidIsoDate(currentExpiry)) {
    const expiryUtc = Date.parse(`${currentExpiry}T00:00:00Z`);
    if (!Number.isNaN(expiryUtc) && expiryUtc > todayUtc) {
      base = expiryUtc;
    }
  }
  const result = new Date(base + days * 86400000);
  return result.toISOString().slice(0, 10);
}

/** Nombre de jours restants avant expiration (négatif = expirée). */
export function daysUntilExpiry(
  expiry: string | null | undefined,
  today?: Date,
): number | null {
  if (typeof expiry !== "string" || !isValidIsoDate(expiry)) return null;
  const now = today ?? new Date();
  const todayUtc = Date.UTC(
    now.getUTCFullYear(),
    now.getUTCMonth(),
    now.getUTCDate(),
  );
  const expiryUtc = Date.parse(`${expiry}T00:00:00Z`);
  return Math.round((expiryUtc - todayUtc) / 86400000);
}

/**
 * Statut effectif d'une licence : 'expired' si la date d'expiration est
 * dépassée (ou du jour même), sinon le statut fourni ('active' par défaut).
 * Utilisé par les alertes d'expiration du dashboard SaaS (données réelles).
 */
export function effectiveLicenseStatus(
  status: string,
  expiry: string | null | undefined,
  today?: Date,
): string {
  const d = daysUntilExpiry(expiry, today);
  if (d !== null && d < 0 && status === "active") return "expired";
  return status;
}

/** Seuil d'alerte : licence arrivant à expiration (jours restants). */
export const EXPIRY_ALERT_DAYS = 30;

/** Une licence doit-elle déclencher une alerte d'expiration ? */
export function shouldAlertExpiry(
  status: string,
  expiry: string | null | undefined,
  today?: Date,
): boolean {
  if (status !== "active") return false;
  const d = daysUntilExpiry(expiry, today);
  return d !== null && d >= 0 && d <= EXPIRY_ALERT_DAYS;
}

/* ---- Cycle de vie des pharmacies (étape 2 — gestion centrale) ----
   Trois opérations DISTINCTES, jamais confondues :
   - Suspension : bloque l'accès sans supprimer les données (révocable) ;
   - Archivage  : compte inactif mais RESTAURABLE ;
   - Suppression définitive : opération séparée, protégée (double contrôle
     par saisie du nom/slug) et auditée. Politique de conservation : les
     données NE sont jamais purgées en SQL — le statut 'deleted' révoque
     l'accès et conserve l'historique (exigences légales/comptables). */

/** Statuts pharmacie (CHECK pharmacies.status, migration
 *  20261223120000_saas_foundation.sql). */
export const PHARMACY_STATUSES = [
  "trial",
  "active",
  "suspended",
  "archived",
  "deleted",
] as const;
export type PharmacyStatus = (typeof PHARMACY_STATUSES)[number];

/* Transitions de cycle de vie (suspendre / archiver / restaurer / activer).
   La suppression définitive n'est PAS une transition ici : elle est régie
   par isPharmacyDeletable() + validateDeleteConfirm() (contrôles dédiés). */
const PHARMACY_TRANSITIONS: Record<
  PharmacyStatus,
  ReadonlyArray<PharmacyStatus>
> = {
  trial: ["active", "suspended", "archived"],
  active: ["suspended", "archived"],
  suspended: ["active", "archived"],
  archived: ["active"],
  deleted: [],
};

/** Transition de statut pharmacie autorisée (machine à états serveur). */
export function canTransitionPharmacy(from: string, to: string): boolean {
  const allowed = PHARMACY_TRANSITIONS[from as PharmacyStatus];
  if (!allowed) return false;
  return allowed.includes(to as PharmacyStatus);
}

/**
 * Suppression définitive seulement si la pharmacie n'est PAS active
 * (trial, suspended ou archived) : une pharmacie active doit d'abord être
 * suspendue — garde-fou contre les suppressions accidentelles.
 */
export function isPharmacyDeletable(status: string): boolean {
  return (
    status === "trial" || status === "suspended" || status === "archived"
  );
}

/**
 * Double contrôle de la suppression définitive : le Super Admin doit saisir
 * EXACTEMENT le nom commercial ou le slug de la pharmacie (sensible à la
 * casse). Retourne une erreur explicite sinon.
 */
export function validateDeleteConfirm(
  pharmacyName: unknown,
  pharmacySlug: unknown,
  confirmText: unknown,
): ValidationResult {
  const errors: FieldError[] = [];
  const t = typeof confirmText === "string" ? confirmText.trim() : "";
  if (t.length === 0) {
    errors.push(
      fail(
        "confirm_text",
        "Confirmation obligatoire (saisir le nom ou le slug de la pharmacie)",
      ),
    );
    return okResult(errors);
  }
  const name =
    typeof pharmacyName === "string" ? pharmacyName.trim() : "";
  const slug = typeof pharmacySlug === "string" ? pharmacySlug.trim() : "";
  if (
    (name.length > 0 && t === name) ||
    (slug.length > 0 && t === slug)
  ) {
    return okResult(errors);
  }
  errors.push(
    fail(
      "confirm_text",
      "La saisie ne correspond ni au nom ni au slug de la pharmacie",
    ),
  );
  return okResult(errors);
}

/* ---- Montants (paiements SaaS — étape 10) ---- */

/** Arrondi monétaire au centime (MAD), miroir de round2 côté Flutter. */
export function money2(v: unknown): number | null {
  const n = typeof v === "string" ? Number(v) : v;
  if (typeof n !== "number" || !Number.isFinite(n) || n < 0) return null;
  return Math.round(n * 100) / 100;
}