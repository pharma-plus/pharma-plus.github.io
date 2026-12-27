import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";
import { decideLoginProfile } from "./login_policy.ts";
import {
  canTransitionPharmacy,
  computeRenewalExpiry,
  isPharmacyDeletable,
  validateDeleteConfirm,
} from "./saas.ts";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, accept, x-pharmacy-id",
  "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function b64urlDecode(s: string) {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/");
  const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
  const bin = atob(padded);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/* JWKS public du projet Supabase (cles de verification uniquement,
   aucune cle privee). Cache module, rechargement si kid inconnu. */
type JwksCache = { keys: Map<string, Record<string, string>>; fetchedAt: number };
let jwksCache: JwksCache | null = null;
const JWKS_TTL_MS = 10 * 60 * 1000;

function jwksUrl(): string {
  const explicit = Deno.env.get("SUPABASE_JWKS_URL");
  if (explicit) return explicit;
  const base = Deno.env.get("SUPABASE_URL");
  return base ? `${base.replace(/\/+$/, "")}/auth/v1/.well-known/jwks.json` : "";
}

async function fetchJwks(force = false): Promise<Map<string, Record<string, string>>> {
  if (!force && jwksCache && Date.now() - jwksCache.fetchedAt < JWKS_TTL_MS) {
    return jwksCache.keys;
  }
  const url = jwksUrl();
  if (!url) {
    console.error("[JWT] JWKS url manquante (SUPABASE_URL / SUPABASE_JWKS_URL)");
    return jwksCache?.keys ?? new Map();
  }
  try {
    const res = await fetch(url);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const body = await res.json();
    const keys = new Map<string, Record<string, string>>();
    for (const k of body?.keys ?? []) {
      if (k && typeof k.kid === "string" && k.kty === "EC" && k.crv === "P-256") {
        keys.set(k.kid, k);
      }
    }
    jwksCache = { keys, fetchedAt: Date.now() };
    return keys;
  } catch (e) {
    console.error("[JWT] echec recuperation JWKS:", String(e));
    return jwksCache?.keys ?? new Map();
  }
}

/* Verification ES256 (JWT Supabase) via le JWKS public du projet. */
async function verifyJWT(req: Request): Promise<Record<string, unknown> | null> {
  const auth = req.headers.get("authorization") ?? "";
  const m = auth.match(/^Bearer\s+(.+)$/i);
  if (!m) return null;
  try {
    const parts = m[1].split(".");
    if (parts.length !== 3) return null;
    const header = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[0])));
    if (header?.alg !== "ES256" || typeof header?.kid !== "string") return null;
    let keys = await fetchJwks(false);
    let jwk = keys.get(header.kid);
    if (!jwk) {
      keys = await fetchJwks(true);
      jwk = keys.get(header.kid);
    }
    if (!jwk) {
      console.error("[JWT] kid absent du JWKS");
      return null;
    }
    const { kid, alg, use, key_ops, ...keyData } = jwk;
    const key = await crypto.subtle.importKey(
      "jwk",
      keyData as JsonWebKey,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"],
    );
    const signature = b64urlDecode(parts[2]);
    const data = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
    const valid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      signature,
      data,
    );
    if (!valid) return null;
    const payload = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[1])));
    const exp = payload?.exp;
    if (typeof exp !== "number" || exp * 1000 <= Date.now()) return null;
    const base = Deno.env.get("SUPABASE_URL");
    const iss = typeof payload?.iss === "string" ? payload.iss : "";
    if (base && iss && !iss.startsWith(base.replace(/\/+$/, ""))) return null;
    return payload;
  } catch (e) {
    console.error("[JWT] erreur verification:", String(e));
    return null;
  }
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/* Client data module-level (service role), utilise pour resoudre le
   profil verifie avant la creation du client de la requete. */
let verifiedSb: any = null;
function verifiedClient() {
  if (!verifiedSb) {
    verifiedSb = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
      { auth: { persistSession: false, autoRefreshToken: false } },
    );
  }
  return verifiedSb;
}

type VerifiedIdentity = {
  payload: Record<string, unknown>;
  user: { id: string; pharmacy_id: string | null } | null;
};

const verifiedCache = new WeakMap<Request, Promise<VerifiedIdentity | null>>();

async function computeVerified(req: Request): Promise<VerifiedIdentity | null> {
  const payload = await verifyJWT(req);
  if (!payload) return null;
  const sub = typeof payload.sub === "string" ? payload.sub : "";
  const emailRaw = typeof payload.email === "string" ? payload.email : "";
  const email = emailRaw.trim().toLowerCase();
  const emailVerified =
    payload.email_verified === true ||
    payload.email_verified === "true" ||
    (typeof payload.email_confirmed_at === "string" && payload.email_confirmed_at.length > 0);
  const sb = verifiedClient();
  let byId: any = null;
  let byEmail: any = null;
  // Le sub du JWT Supabase (= auth.users.id) ne correspond pas forcement
  // a public.users.id : on resout par id puis par email du jeton verifie.
  if (sub && UUID_RE.test(sub)) {
    const { data } = await sb
      .from("users")
      .select("id, pharmacy_id, email, status, is_super_admin")
      .eq("id", sub)
      .maybeSingle();
    byId = data ?? null;
  }
  // Fallback email uniquement quand l'email du JWT est explicitement verifie.
  if (email && emailVerified) {
    const { data } = await sb
      .from("users")
      .select("id, pharmacy_id, email, status, is_super_admin")
      .ilike("email", email)
      .maybeSingle();
    byEmail = data ?? null;
  }
  // Incoherence explicite id/email => refus.
  if (byId?.id && byEmail?.id && byId.id !== byEmail.id) {
    return { payload, user: null };
  }
  let user: any = byId ?? null;
  if (!user && byEmail) {
    user = byEmail;
  }
  // Si email present dans JWT, il doit correspondre au profil resolu.
  if (
    user && email &&
    typeof user.email === "string" &&
    user.email.trim().toLowerCase() !== email
  ) {
    return { payload, user: null };
  }
  // Compte inactif => refus.
  if (user && user.status && user.status !== "active") {
    return { payload, user: null };
  }
  // Pharmacie suspendue/archivee/supprimee => refus (sauf super admin).
  if (user && user.is_super_admin !== true && user.pharmacy_id) {
    const { data: pharm } = await sb
      .from("pharmacies")
      .select("id, status")
      .eq("id", user.pharmacy_id)
      .maybeSingle();
    const st = typeof pharm?.status === "string" ? pharm.status : "";
    if (!pharm?.id || !["active", "trial"].includes(st)) {
      return { payload, user: null };
    }
  }
  // Compte sans pharmacie: reserve au super admin actif.
  if (user && user.is_super_admin !== true && !user.pharmacy_id) {
    return { payload, user: null };
  }
  return { payload, user };
}

/* Identite verifiee du requetrant : JWT Supabase valide (ES256/JWKS)
   + profil public.users resolu depuis le jeton. Memoise par requete. */
function verified(req: Request): Promise<VerifiedIdentity | null> {
  let p = verifiedCache.get(req);
  if (!p) {
    p = computeVerified(req);
    verifiedCache.set(req, p);
  }
  return p;
}

/* public.users.id de l'utilisateur authentifie : cible des cles
   etrangeres (user_id, received_by, started_by...). */
async function currentUserId(req: Request): Promise<string | null> {
  const v = await verified(req);
  const id = v?.user?.id ?? null;
  return id && UUID_RE.test(id) ? id : null;
}

/* Claim `sub` du JWT Supabase (= auth.users.id) : operations Supabase
   Auth telles que la mise a jour du mot de passe. */
async function authSubId(req: Request): Promise<string | null> {
  const v = await verified(req);
  const sub = v?.payload?.sub;
  const s = sub === undefined || sub === null ? "" : String(sub);
  return s && UUID_RE.test(s) ? s : null;
}

/* Verification argon2id/argon2i (format PHC) sans dependance native :
   WASM hash-wasm via esm.sh. L'ancienne reference @phc/argon2@0.1.1
   n'existe pas (404) et faisait echouer tout le repli de login. */
async function verifyArgon2phc(encodedHash: string, password: string): Promise<boolean> {
  const m = encodedHash.match(/^\$argon2(i|id)\$v=19\$m=(\d+),t=(\d+),p=(\d+)\$([^$]+)\$(.+)$/);
  if (!m) return false;
  const [, flavor, mem, iters, par, saltB64, hashB64] = m;
  const decode = (s: string): Uint8Array => {
    const b64 = s + "=".repeat((4 - (s.length % 4)) % 4);
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  };
  try {
    const wasm = await import("https://esm.sh/hash-wasm@4.9.0");
    const fn = flavor === "i" ? wasm.argon2i : wasm.argon2id;
    const salt = decode(saltB64);
    const expected = decode(hashB64);
    const encoded = await fn({
      password,
      salt,
      parallelism: Number(par),
      iterations: Number(iters),
      memorySize: Number(mem),
      hashLength: expected.length,
      outputType: "encoded",
    });
    const got = decode(String(encoded).split("$").pop() ?? "");
    if (got.length !== expected.length) return false;
    let diff = 0;
    for (let i = 0; i < got.length; i++) diff |= got[i] ^ expected[i];
    return diff === 0;
  } catch (e) {
    console.error("argon2 verify error:", String(e));
    return false;
  }
}

async function enrichProfile(sb: any, profile: any): Promise<any> {
  if (!profile) return null;
  const { data: role } = profile.role_id
    ? await sb
        .from("roles")
        .select("name")
        .eq("id", profile.role_id)
        .maybeSingle()
    : { data: null };
  const { data: pharmacy } = profile.pharmacy_id
    ? await sb
        .from("pharmacies")
        .select("name")
        .eq("id", profile.pharmacy_id)
        .maybeSingle()
    : { data: null };
  const { data: perms } = profile.role_id
    ? await sb
        .from("role_permissions")
        .select("permission_code")
        .eq("role_id", profile.role_id)
    : { data: null };
  /* pin_hash n'est JAMAIS exposé : seul un booléen d'état est renvoyé. */
  const { pin_hash: _pinHash, ...safe } = profile;
  return {
    ...safe,
    has_pin: !!_pinHash,
    is_super_admin: profile.is_super_admin ?? false,
    permissions: (perms ?? []).map((p: any) => p.permission_code),
    pharmacy_name: pharmacy?.name ?? null,
    role_name: role?.name ?? null,
  };
}

/* Fonction d'aide : journaliser une action dans audit_logs.
   Colonnes reellement presentes en base : pharmacy_id, user_id, action,
   module, entity, entity_id, old_values, new_values, ip_address, device,
   created_at. L'insertion est ATTENDUE (await) et une erreur est
   journalisee puis remontee : aucune operation ne doit reussir
   silencieusement sans trace d'audit. */
async function _logAction(
  sb: any,
  pharmacyId: string | null,
  {
    action,
    module,
    entityId,
    entity,
    performedBy,
    oldValues,
    newValues,
    req,
  }: {
    action: string;
    module: string;
    entityId?: string | null;
    entity?: string | null;
    performedBy?: string | null;
    oldValues?: Record<string, any> | null;
    newValues?: Record<string, any> | null;
    req?: Request;
  },
): Promise<void> {
  const userId = performedBy && UUID_RE.test(performedBy) ? performedBy : null;
  const fwd = req?.headers.get("x-forwarded-for") ?? "";
  const ipAddress =
    fwd.split(",")[0]?.trim() || req?.headers.get("x-real-ip") || null;
  const device = req?.headers.get("user-agent") ?? null;
  const { error } = await sb.from("audit_logs").insert({
    pharmacy_id: pharmacyId,
    user_id: userId,
    action,
    module,
    entity: entity ?? null,
    entity_id: entityId ?? null,
    old_values: oldValues ?? null,
    new_values: newValues ?? null,
    ip_address: ipAddress,
    device,
    created_at: new Date().toISOString(),
  });
  if (error) {
    console.error(
      "[Audit] ECHEC ECRITURE",
      JSON.stringify({
        action,
        module,
        entity: entity ?? null,
        entity_id: entityId ?? null,
        code: error.code ?? null,
        message: error.message ?? String(error),
      }),
    );
    throw new Error(
      `audit_logs: ecriture refusee (${error.message ?? "erreur inconnue"})`,
    );
  }
}

/* Routes accessibles sans JWT (avant authentification). */
const PUBLIC_PATHS = new Set([
  "health",
  "auth/login",
  "auth/refresh",
  "auth/verify-2fa",
]);
/* Pharmacie par defaut : utilisee uniquement sur les routes publiques
   (profil synthetique de login de derniere ressource). */
const DEFAULT_PHARMACY_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
/* Version unique de la fonction (routes /health et /). La version
   deploiee (2.1.0) ne porte pas les corrections de ce depot : le
   bump marque l'ecart jusqu'au prochain deploiement autorise.
   2.6.0 : fondation Super Admin SaaS — securisation des routes
   /licenses (etait accessible a tout authentifie, anomalie A02-P1)
   + audit des changements de statut/renewal de licence. */
const EDGE_VERSION = "2.6.0";

function publicPharmacyId(req: Request): string {
  const hdr = req.headers.get("x-pharmacy-id");
  return hdr && UUID_RE.test(hdr) ? hdr : DEFAULT_PHARMACY_ID;
}

/* Routes protegees : JWT Supabase verifie (ES256/JWKS) obligatoire ;
   pharmacy_id provient de public.users de l'utilisateur authentifie
   (le header x-pharmacy-id n'est plus une source de confiance). */
async function pharmacyId(req: Request): Promise<string> {
  const v = await verified(req);
  if (!v) throw new Error("JWT Supabase invalide ou expiré");
  if (!v.user) throw new Error("Utilisateur introuvable pour ce jeton");
  if (!v.user.pharmacy_id) throw new Error("Compte sans pharmacie associée");
  return String(v.user.pharmacy_id);
}

/* ---- Route helpers ---- */

/**
 * Contrôle de permission côté Edge : identité (claim `sub`) → rôle →
 * permissions. Contrairement aux checks historiques basés sur `email`
 * (absent du JWT signé par le backend), cette voie fonctionne toujours.
 */
async function hasPermission(
  sb: any,
  req: Request,
  code: string,
): Promise<{ allowed: boolean; userId: string | null }> {
  const userId = await currentUserId(req);
  if (!userId) return { allowed: false, userId: null };
  const { data: u } = await sb
    .from("users")
    .select("id, role_id, is_super_admin")
    .eq("id", userId)
    .maybeSingle();
  if (!u) return { allowed: false, userId };
  // SUPER ADMIN uniquement bypass. Un compte SANS role_id est REFUSÉ
  // (fix escalade de privilèges : !u.role_id → allowed:true laissait
  // tout compte sans rôle avoir toutes les permissions).
  if (u.is_super_admin) return { allowed: true, userId };
  if (!u.role_id) return { allowed: false, userId };
  const { data: perms } = await sb
    .from("role_permissions")
    .select("permission_code")
    .eq("role_id", u.role_id);
  const granted = (perms ?? []).map((p: any) => p.permission_code);
  return { allowed: granted.includes(code), userId };
}

/**
 * Vérification superadministrateur CÔTÉ SERVEUR : profil applicatif
 * résolu depuis le JWT vérifié + colonne is_super_admin (source de vérité
 * base) + compte actif. Une permission générique (ex. settings:edit) ne
 * suffit jamais pour les routes diagnostiques/sensibles (prompt §5).
 */
async function requireSuperAdmin(
  sb: any,
  req: Request,
): Promise<{ allowed: boolean; userId: string | null }> {
  const userId = await currentUserId(req);
  if (!userId) return { allowed: false, userId: null };
  const { data: u } = await sb
    .from("users")
    .select("id, status, is_super_admin")
    .eq("id", userId)
    .maybeSingle();
  if (!u || u.status !== "active") return { allowed: false, userId };
  return { allowed: u.is_super_admin === true, userId };
}

/**
 * Garde LOCATAIRE des routes users/:id/... (reset-password, pin).
 * Le client `sb` utilise la clé service-role et contourne donc la RLS :
 * sans ce filtre, un utilisateur détenteur de `users:edit` dans UNE
 * pharmacie pouvait réinitialiser le mot de passe ou écraser le PIN
 * d'un compte d'une AUTRE pharmacie (prise de contrôle inter-tenant,
 * + révocation des sessions de la cible = dénégation de service).
 * Même verrou que le handler générique `users/{uuid}` (pharmacy_id = pid),
 * avec contournement réservé au super administrateur (permissions globales).
 * Retourne une Response d'échec, ou null si la cible est dans le périmètre.
 */
async function assertUserInScope(
  sb: any,
  req: Request,
  pid: string,
  targetUserId: string,
): Promise<Response | null> {
  const sa = await requireSuperAdmin(sb, req);
  if (sa.allowed) return null;
  const { data: target, error } = await sb
    .from("users")
    .select("id")
    .eq("id", targetUserId)
    .eq("pharmacy_id", pid)
    .maybeSingle();
  if (error)
    return json({ error: { code: "VALIDATION", message: error.message } }, 400);
  if (!target)
    return json(
      { error: { code: "NOT_FOUND", message: "Utilisateur introuvable" } },
      404,
    );
  return null;
}

/* ===========================================================
   Mission Super Admin SaaS — étape 2 : cycle de vie des pharmacies.

   Suspension / Archivage / Restauration / Suppression définitive sont
   des opérations DISTINCTES (jamais confondues) :
   - Suspension : bloque l'accès sans supprimer les données (révocation
     des sessions applicatives) ;
   - Archivage  : rend le compte inactif tout en le rendant restaurable ;
   - Suppression définitive : opération séparée, protégée par double
     contrôle (saisie EXACTE du nom ou du slug), possible uniquement si la
     pharmacie n'est pas active, politique de conservation = aucune purge
     SQL (l'historique est conservé), systématiquement auditée.
   Machine à états côté serveur : saas.ts (testée — deno test saas_test.ts).
   =========================================================== */

/** Révoque toutes les sessions applicatives actives d'une pharmacie. */
async function revokePharmacySessions(
  sb: any,
  pharmacyId: string,
): Promise<number> {
  const { data, error } = await sb
    .from("user_sessions")
    .update({ revoked_at: new Date().toISOString() })
    .eq("pharmacy_id", pharmacyId)
    .is("revoked_at", null)
    .select("id");
  if (error) throw new Error(`revoke_sessions: ${error.message}`);
  return (data ?? []).length;
}

/**
 * Gestionnaire unique des routes de cycle de vie pharmacie :
 *   POST /pharmacies/:id/status  { status: 'active' | 'suspended' }
 *   POST /pharmacies/:id/archive
 *   POST /pharmacies/:id/restore
 *   POST /pharmacies/:id/delete  { confirmText: nom ou slug exact }
 * Super admin vérifié côté DB (requireSuperAdmin), machine à états
 * canTransitionPharmacy, audit_logs obligatoire (aucune opération ne
 * réussit silencieusement sans trace), révocation des sessions quand
 * l'accès est coupé.
 */
async function pharmacyLifecycle(
  sb: any,
  req: Request,
  target: string,
  action: "status" | "archive" | "restore" | "delete",
  body: Record<string, any>,
): Promise<Response> {
  const sa = await requireSuperAdmin(sb, req);
  if (!sa.allowed)
    return json(
      {
        error: {
          code: "FORBIDDEN",
          message: "Accès réservé au super administrateur",
        },
      },
      403,
    );

  const { data: ph, error: phErr } = await sb
    .from("pharmacies")
    .select("id, name, slug, status")
    .eq("id", target)
    .maybeSingle();
  if (phErr)
    return json(
      { error: { code: "QUERY_FAILED", message: phErr.message } },
      500,
    );
  if (!ph)
    return json(
      { error: { code: "NOT_FOUND", message: "Pharmacie introuvable" } },
      404,
    );

  let nextStatus: string;
  if (action === "archive") {
    nextStatus = "archived";
  } else if (action === "restore") {
    nextStatus = "active";
  } else if (action === "delete") {
    // Suppression définitive : opération protégée.
    if (!isPharmacyDeletable(String(ph.status))) {
      return json(
        {
          error: {
            code: "CONFLICT",
            message:
              ph.status === "active"
                ? "Pharmacie active : la suspendre d'abord avant suppression définitive"
                : `Suppression impossible depuis le statut '${ph.status}'`,
          },
        },
        409,
      );
    }
    const vc = validateDeleteConfirm(
      ph.name,
      ph.slug,
      body?.confirmText ?? body?.confirm_text,
    );
    if (!vc.ok)
      return json(
        {
          error: {
            code: "VALIDATION",
            message: vc.errors[0].message,
            details: vc.errors,
          },
        },
        400,
      );
    nextStatus = "deleted";
  } else {
    // action === "status" : uniquement active | suspended.
    const requested = String(body?.status ?? "");
    if (!["active", "suspended"].includes(requested)) {
      const hint =
        requested === "deleted"
          ? "La suppression définitive passe par POST /pharmacies/:id/delete (double contrôle + audit)"
          : requested === "archived"
          ? "L'archivage passe par POST /pharmacies/:id/archive"
          : `Statut invalide: ${requested}`;
      return json({ error: { code: "VALIDATION", message: hint } }, 400);
    }
    nextStatus = requested;
  }

  // Machine à états côté serveur (saas.ts — testée).
  if (!canTransitionPharmacy(String(ph.status), nextStatus)) {
    return json(
      {
        error: {
          code: "CONFLICT",
          message: `Transition interdite: ${ph.status} -> ${nextStatus}`,
        },
      },
      409,
    );
  }

  const { data: upd, error: upErr } = await sb
    .from("pharmacies")
    .update({ status: nextStatus })
    .eq("id", target)
    .select()
    .maybeSingle();
  if (upErr)
    return json(
      { error: { code: "UPDATE_FAILED", message: upErr.message } },
      400,
    );
  if (!upd)
    return json(
      { error: { code: "NOT_FOUND", message: "Pharmacie introuvable" } },
      404,
    );

  // Toute opération coupant l'accès révoque les sessions applicatives.
  let revokedSessions = 0;
  if (["suspended", "archived", "deleted"].includes(nextStatus)) {
    revokedSessions = await revokePharmacySessions(sb, target);
  }

  await _logAction(sb, target, {
    action: `pharmacy_${action === "status" ? "status_change" : action}`,
    module: "pharmacies",
    entityId: target,
    entity: "pharmacy",
    performedBy: sa.userId,
    oldValues: { status: ph.status },
    newValues: {
      status: nextStatus,
      revoked_sessions: revokedSessions,
      ...(action === "delete"
        ? { retention_policy: "donnees_conservees_aucune_purge_sql" }
        : {}),
    },
    req,
  });

  return json({ data: upd, meta: { revoked_sessions: revokedSessions } });
}

/* ===========================================================
   RBAC — matrice route -> module de permission.
   GET/POST/PUT/PATCH/DELETE -> module:view|create|edit|delete.
   Les codes existent tous dans public.permissions (grille
   module:action, aucun code invente). Les routes non listees
   ne sont pas concernees (auth, health, routes metier ayant
   deja leurs propres checks).
   =========================================================== */
const ROUTE_MODULE: Record<string, string> = {
  "catalog/medications": "catalog",
  "catalog/categories": "catalog",
  "catalog/laboratories": "catalog",
  "catalog/families": "catalog",
  suppliers: "suppliers",
  customers: "customers",
  employees: "employees",
  cameras: "settings",
  branches: "settings",
  roles: "users",
  role_permissions: "users",
  permissions: "users",
  users: "users",
  user_sessions: "users",
  notifications: "notifications",
  /* audit n'etait PAS mappe : GET /audit n'exigeait AUCUNE permission
     (tout compte authentifie lisait le journal de sa pharmacie).
     audit:view n'est detenu que par les deux roles administrateurs. */
  audit: "audit",
  prescriptions: "prescriptions",
  pharmacies: "settings",
  "purchases/orders": "purchases",
  "purchases/receptions": "purchases",
  sales: "sales",
  "sale-items": "sales",
  "sale-returns": "sales",
  payments: "sales",
  invoices: "sales",
  "invoice-items": "sales",
  "stock/adjustments": "stock",
  /* write-off : avant correctif, route HORS matrice RBAC — tout compte
     authentifie (y compris caisse) pouvait écrire à zéro du stock.
     Mappée sur le module stock + action forcée « edit » (ROUTE_FORCE). */
  "stock/write-off": "stock",
  "stock/balances": "stock",
  "stock/movements": "stock",
  "stock/lots": "stock",
  "stock/transfers": "stock",
  /* Inventaire : sessions/comptage hors matrice (seule la clôture
     exigeait inventory:approve). Mappées sur le module inventory :
     GET → inventory:view, POST (création/comptage) → inventory:create,
     et la clôture conserve son garde inventory:approve explicite. */
  "inventory/sessions": "inventory",
  "accounting/accounts": "accounting",
  "accounting/journal": "accounting",
  "accounting/expense-categories": "accounting",
  "accounting/expenses": "accounting",
  "accounting/registers": "accounting",
  "accounting/closings": "accounting",
  "attendance/leaves": "attendance",
  "attendance/schedules": "attendance",
  attendance: "attendance",
  "reference/categories": "reference",
  reference: "reference",
  "website/settings": "website",
  "website/blog/posts": "website",
  "support/tickets": "support",
  backups: "backups",
  "cash-sessions": "cashier",
};
/* Prefixes triés longueur decroissante : "purchases/orders" avant
   "purchases", "catalog/medications" avant "catalog/...". */
const ROUTE_MODULE_KEYS = Object.keys(ROUTE_MODULE).sort(
  (a, b) => b.length - a.length,
);

/* Exceptions au verbe HTTP derive (portage du backend Node qui
   exigeait attendance:approve / attendance:edit / reference:edit). */
const ROUTE_FORCE: { test: RegExp; method: string; action: string }[] = [
  { test: /^attendance\/leaves\/[^/]+\/decide$/, method: "POST", action: "approve" },
  { test: /^attendance\/(clock-in|clock-out|manual)$/, method: "POST", action: "edit" },
  { test: /^reference\/sync$/, method: "POST", action: "edit" },
  /* Écriture à zéro du stock = correction sensible → stock:edit
     (pas stock:create dérivé du verbe POST). */
  { test: /^stock\/write-off$/, method: "POST", action: "edit" },
];

function routePermissionFor(path: string): string | null {
  const p = path.replace(/^\/+/, "");
  const prefix = ROUTE_MODULE_KEYS.find(
    (k) => p === k || p.startsWith(k + "/"),
  );
  return prefix ? ROUTE_MODULE[prefix] : null;
}

/**
 * Enforcement RBAC globale des routes de donnees : un verbe HTTP exige
 * module:action correspondant. Super admin bypass (hasPermission).
 * Retourne une Response 403, ou null si autorise / route non mappee.
 */
async function enforcePathPermission(
  sb: any,
  req: Request,
  path: string,
): Promise<Response | null> {
  const module = routePermissionFor(path);
  if (!module) return null;
  const forced = ROUTE_FORCE.find(
    (f) =>
      f.method === req.method && f.test.test(path.replace(/^\/+/, "")),
  );
  const action =
    forced?.action ??
    (req.method === "GET"
      ? "view"
      : req.method === "POST"
        ? "create"
        : req.method === "PUT" || req.method === "PATCH"
          ? "edit"
          : req.method === "DELETE"
            ? "delete"
            : null);
  if (!action) {
    return json(
      { error: { code: "METHOD_NOT_ALLOWED", message: "Méthode non supportée" } },
      405,
    );
  }
  const code = `${module}:${action}`;
  const { allowed } = await hasPermission(sb, req, code);
  if (!allowed) {
    return json(
      { error: { code: "FORBIDDEN", message: `Permission ${code} requise` } },
      403,
    );
  }
  return null;
}

/* ===========================================================
   SESSIONS — une requête protegee exige une session active
   (user_sessions : access_token_hash du bearer, non revoquee,
   non expiree). Le refresh tourne le hash (voir auth/refresh).
   =========================================================== */
/* GoTrue renvoie expires_at en epoch secondes : new Date(n)
   donnerait 1970 et la session serait expiree des sa creation. */
function sessionExpiresIso(v: unknown): string {
  if (typeof v === "number" && Number.isFinite(v)) {
    // epoch secondes (v < 1e12) vs millisecondes
    return new Date(v < 1e12 ? v * 1000 : v).toISOString();
  }
  const d = new Date(String(v ?? ""));
  if (isNaN(d.getTime())) return new Date(Date.now() + 3600_000).toISOString();
  return d.toISOString();
}

/* Les64 premiers chars d'un JWT (header + debut payload) sont
   identiques pour des tokens crees a la meme seconde : hash
   discriminant = SHA-256 hex du jeton entier. */
async function sha256Hex(token: string): Promise<string> {
  const buf = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(token),
  );
  return [...new Uint8Array(buf)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function bearerHash(req: Request): Promise<string | null> {
  const a = req.headers.get("authorization") ?? "";
  const t = a.startsWith("Bearer ") ? a.slice(7).trim() : "";
  return t ? await sha256Hex(t) : null;
}

async function sessionActive(sb: any, req: Request): Promise<boolean> {
  const h = await bearerHash(req);
  if (!h) return false;
  const { data } = await sb
    .from("user_sessions")
    .select("id")
    .eq("access_token_hash", h)
    .is("revoked_at", null)
    .gt("expires_at", new Date().toISOString())
    .limit(1)
    .maybeSingle();
  return !!data;
}

/* Routes autorisees meme sur une session VERROUILLEE (locked_at non NULL) :
   deblocage PIN, verrouillage, deconnexion, changement d'employe (la
   cible est authentifiee par son propre PIN). Toutes les autres routes
   renvoient 423 SESSION_LOCKED tant que le verrou est actif. */
const LOCK_EXEMPT = new Set([
  "auth/pin/verify",
  "auth/lock",
  "auth/logout",
  "auth/switch-user",
  "auth/pin", // enrôlement du 1er PIN depuis le lock screen (D1)
]);

/* Applique un patch a la session courante identifiee par le jeton porteur.
   Utilise par /auth/lock (pose locked_at) et /auth/pin/verify (le retire). */
async function updateCurrentSession(
  sb: any,
  req: Request,
  patch: Record<string, unknown>,
): Promise<void> {
  const h = await bearerHash(req);
  if (!h) return;
  try {
    await sb.from("user_sessions").update(patch).eq("access_token_hash", h);
  } catch (e) {
    console.error("[session] update:", String(e));
  }
}

/* Vrai verrou d'ecran cote serveur : la session est marquee locked_at par
   /auth/lock et debloquee par /auth/pin/verify. Tant que locked_at est non
   NULL, les routes hors LOCK_EXEMPT sont refusees (423). */
async function sessionLocked(sb: any, req: Request): Promise<boolean> {
  const h = await bearerHash(req);
  if (!h) return false;
  const { data } = await sb
    .from("user_sessions")
    .select("locked_at")
    .eq("access_token_hash", h)
    .is("revoked_at", null)
    .limit(1)
    .maybeSingle();
  return !!data?.locked_at;
}

/* ===========================================================
   VERROUILLAGE COMPTE — failed_attempts / locked_until
   (5 echecs => verrou 15 min ; succes => remise a zero).
   =========================================================== */
const MAX_FAILED_ATTEMPTS = 5;
const LOCK_MINUTES = 15;

async function lockState(
  sb: any,
  userId: string,
): Promise<{ locked: boolean; minutes: number }> {
  const { data: u } = await sb
    .from("users")
    .select("locked_until")
    .eq("id", userId)
    .maybeSingle();
  const until = u?.locked_until ? new Date(u.locked_until).getTime() : 0;
  if (until > Date.now()) {
    return { locked: true, minutes: Math.ceil((until - Date.now()) / 60000) };
  }
  return { locked: false, minutes: 0 };
}

async function registerFailedLogin(sb: any, userId: string): Promise<void> {
  const { data: u } = await sb
    .from("users")
    .select("failed_attempts")
    .eq("id", userId)
    .maybeSingle();
  const n = (u?.failed_attempts ?? 0) + 1;
  const patch: Record<string, unknown> = { failed_attempts: n };
  if (n >= MAX_FAILED_ATTEMPTS) {
    patch.locked_until = new Date(Date.now() + LOCK_MINUTES * 60_000).toISOString();
  }
  await sb.from("users").update(patch).eq("id", userId);
}

async function clearFailedLogin(sb: any, userId: string): Promise<void> {
  await sb
    .from("users")
    .update({ failed_attempts: 0, locked_until: null })
    .eq("id", userId);
}

/* ===========================================================
   2FA — portage du backend Node (otplib TOTP + challenge JWT
   signe HMAC-SHA256, purpose inchange). Le challenge est emis et
   verifie ici meme ; la session GoTrue attendue est scellee
   (AES-256-GCM derive de JWT_SECRET) dans le jeton lui-meme :
   stockage serveur impossible (Deno KV non disponible en Edge).
   =========================================================== */
const JWT_2FA_PURPOSE = "pharma-2fa";
async function derive2faKey(): Promise<CryptoKey> {
  const base = new TextEncoder().encode(
    (Deno.env.get("JWT_SECRET") ?? "") + "|pharma-2fa-blob",
  );
  const raw = await crypto.subtle.digest("SHA-256", base);
  return await crypto.subtle.importKey("raw", raw, "AES-GCM", false, [
    "encrypt",
    "decrypt",
  ]);
}
async function seal2faSession(session: unknown): Promise<string> {
  const key = await derive2faKey();
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv },
    key,
    new TextEncoder().encode(JSON.stringify(session)),
  );
  return `${b64urlFromBytes(iv)}.${b64urlFromBytes(ct)}`;
}
async function unseal2faSession(sealed: string): Promise<any> {
  const [ivp, ctp] = String(sealed).split(".");
  if (!ivp || !ctp) throw new Error("blob invalide");
  const key = await derive2faKey();
  const pt = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: bytesFromB64url(ivp) },
    key,
    bytesFromB64url(ctp),
  );
  return JSON.parse(new TextDecoder().decode(pt));
}

/* Lecture complete d'une table : PostgREST tronque a 1000 lignes
   (max-rows) — on decoupe en pages ordonnees par id. */
async function fetchPaged(
  sb: any,
  table: string,
  select: string,
  apply: (q: any) => any,
  pageSize = 1000,
): Promise<any[]> {
  const cnt = await apply(
    sb.from(table).select("id", { count: "exact", head: true }),
  );
  if (cnt.error) throw new Error(cnt.error.message);
  const nPages = Math.max(1, Math.ceil((cnt.count ?? 0) / pageSize));
  const pages = await Promise.all(
    Array.from({ length: nPages }, (_, i) =>
      apply(sb.from(table).select(select))
        .order("id")
        .range(i * pageSize, (i + 1) * pageSize - 1)),
  );
  const out: any[] = [];
  for (const p of pages) {
    if (p.error) throw new Error(p.error.message);
    out.push(...(p.data ?? []));
  }
  return out;
}
function b64urlFromBytes(buf: ArrayBuffer | Uint8Array): string {
  const b = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function b64urlJson(v: unknown): string {
  return b64urlFromBytes(new TextEncoder().encode(JSON.stringify(v)));
}
function bytesFromB64url(s: string): Uint8Array<ArrayBuffer> {
  const pad = s.replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(pad + "=".repeat((4 - (pad.length % 4)) % 4));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
async function hmacSha256(secret: string, data: Uint8Array<ArrayBuffer>): Promise<Uint8Array<ArrayBuffer>> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret) as BufferSource,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, data);
  return new Uint8Array(sig);
}
async function sign2faChallenge(sub: string, sealedSession: string): Promise<string> {
  const secret = Deno.env.get("JWT_SECRET") ?? "";
  const now = Math.floor(Date.now() / 1000);
  const header = b64urlJson({ alg: "HS256", typ: "JWT" });
  const payload = b64urlJson({
    sub,
    purpose: JWT_2FA_PURPOSE,
    step: "challenge",
    s: sealedSession,
    iat: now,
    exp: now + 600,
  });
  const sig = b64urlFromBytes(
    await hmacSha256(secret, new TextEncoder().encode(`${header}.${payload}`)),
  );
  return `${header}.${payload}.${sig}`;
}
async function verify2faChallenge(token: string): Promise<any | null> {
  try {
    const [h, p, s] = token.split(".");
    if (!h || !p || !s) return null;
    const expect = await hmacSha256(
      Deno.env.get("JWT_SECRET") ?? "",
      new TextEncoder().encode(`${h}.${p}`),
    );
    const got = bytesFromB64url(s);
    if (expect.length !== got.length) return null;
    let diff = 0;
    for (let i = 0; i < expect.length; i++) diff |= expect[i] ^ got[i];
    if (diff !== 0) return null;
    const payload = JSON.parse(new TextDecoder().decode(bytesFromB64url(p)));
    if (payload?.purpose !== JWT_2FA_PURPOSE) return null;
    if (typeof payload.exp === "number" && payload.exp < Date.now() / 1000)
      return null;
    return payload;
  } catch {
    return null;
  }
}
function base32Decode(s: string): Uint8Array<ArrayBuffer> {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  const clean = s.toUpperCase().replace(/[^A-Z2-7]/g, "");
  let bits = 0;
  let value = 0;
  const out: number[] = [];
  for (const ch of clean) {
    value = (value << 5) | alphabet.indexOf(ch);
    bits += 5;
    if (bits >= 8) {
      out.push((value >> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return new Uint8Array(out);
}
/* TOTP RFC6238 : SHA-1, 30 s, 6 chiffres, fenetre +/-1 pas. */
async function totpVerify(code: string, secret: string): Promise<boolean> {
  const digits = 6;
  const stepSec = 30;
  const norm = String(code).replace(/\D/g, "");
  if (norm.length !== digits) return false;
  const key = await crypto.subtle.importKey(
    "raw",
    base32Decode(secret),
    { name: "HMAC", hash: "SHA-1" },
    false,
    ["sign"],
  );
  const counter = Math.floor(Date.now() / 1000 / stepSec);
  for (const c of [counter - 1, counter, counter + 1]) {
    if (c < 0) continue;
    const msg = new Uint8Array(8);
    let v = c;
    for (let i = 7; i >= 0; i--) {
      msg[i] = v & 0xff;
      v = Math.floor(v / 256);
    }
    const mac = new Uint8Array(
      await crypto.subtle.sign("HMAC", key, msg),
    );
    const offset = mac[mac.length - 1] & 0x0f;
    const bin =
      ((mac[offset] & 0x7f) << 24) |
      (mac[offset + 1] << 16) |
      (mac[offset + 2] << 8) |
      mac[offset + 3];
    const otp = bin % 10 ** digits;
    if (String(otp).padStart(digits, "0") === norm) return true;
  }
  return false;
}

/* Session finale (login direct OU 2FA valide) : profil + insertion
   user_sessions (hash SHA-256) + reponse accessToken/refreshToken. */
async function finishLogin(
  sb: any,
  req: Request,
  email: string,
  session: any,
  body: any,
  fallbackPid: string,
): Promise<Response> {
  const normalized = String(email).trim().toLowerCase();

  /* Identité applicative : profil par id Auth (comptes créés par l'API)
     puis par email (comptes legacy ou profils séparés de l'identité Auth).
     Aucune reconstruction synthétique de profil : un compte Auth sans
     profil valide = refus contrôlé (prompt sécurité §3.2). */
  const COLS =
    "id, pharmacy_id, branch_id, role_id, first_name, last_name, email, username, phone, status, is_super_admin, visible_modules, pin_hash, two_factor_enabled";
  const sub = typeof session?.user?.id === "string" ? session.user.id : "";
  let profileById: any = null;
  if (sub && UUID_RE.test(sub)) {
    const byId = await sb
      .from("users")
      .select(COLS)
      .eq("id", sub)
      .maybeSingle();
    if (byId.error)
      console.error("[login] profile-by-id error:", byId.error.message);
    profileById = byId.data ?? null;
  }
  const byEmail = await sb
    .from("users")
    .select(COLS)
    .ilike("email", normalized)
    .maybeSingle();
  if (byEmail.error)
    console.error("[login] profile-by-email error:", byEmail.error.message);

  const decision = decideLoginProfile({
    profileById,
    profileByEmail: byEmail.data ?? null,
    sessionEmail: normalized,
  });
  if (!decision.ok) {
    /* Refus journalisé (code seul — aucune donnée personnelle) :
       aucun privilège, aucune session, aucun jeton renvoyé. */
    console.error(
      `[login] refus profil ${decision.code} (sub=${sub ? "présent" : "absent"})`,
    );
    return json(
      { error: { code: decision.code, message: decision.message } },
      403,
    );
  }

  const userProfile = await enrichProfile(sb, decision.profile);

  /* STATUT DU LOCATAIRE (audit Phase 6) : la suspension d'une
     pharmacie n'etait JAMAIS appliquee — un compte d'un locataire
     suspendue ouvrait toujours une session et gardait acces a toutes
     ses donnees. Refus controle, sans detail. */
  if (userProfile?.pharmacy_id) {
    const { data: phStatus } = await sb
      .from("pharmacies")
      .select("status")
      .eq("id", userProfile.pharmacy_id)
      .maybeSingle();
    if (phStatus && phStatus.status !== "active") {
      console.error(`[login] refus pharmacie (status=${phStatus.status})`);
      return json(
        { error: { code: "PHARMACY_SUSPENDED", message: "Compte suspendu" } },
        403,
      );
    }
  }

  try {
    await clearFailedLogin(sb, userProfile.id);
  } catch (e) {
    console.error("[login] clearFailedLogin:", String(e));
  }

  try {
    const dev = body?.device ?? {};
    const exp = sessionExpiresIso(session?.expires_at);
    await sb.from("user_sessions").insert({
      user_id: userProfile.id,
      pharmacy_id: userProfile.pharmacy_id ?? fallbackPid,
      access_token_hash: await sha256Hex(String(session?.access_token ?? "")),
      refresh_token_hash: await sha256Hex(String(session?.refresh_token ?? "")),
      device_name: dev.name ?? req.headers.get("user-agent")?.slice(0, 120) ?? "App",
      device_type: dev.type ?? "app",
      ip_address:
        (req.headers.get("x-forwarded-for") ?? "").split(",")[0]?.trim() || null,
      user_agent: dev.userAgent ?? req.headers.get("user-agent")?.slice(0, 200) ?? null,
      expires_at: exp,
    });
  } catch (e) {
    console.error("[login] user_sessions insert:", String(e));
  }

  return json({
    data: {
      accessToken: session?.access_token ?? null,
      refreshToken: session?.refresh_token ?? null,
      user: userProfile,
    },
  });
}

const TABLE_MAP: Record<string, string> = {
  "/catalog/medications": "medications",
  "/catalog/categories": "categories",
  "/catalog/laboratories": "laboratories",
  "/catalog/families": "therapeutic_families",
  "/suppliers": "suppliers",
  "/customers": "customers",
  "/employees": "employees",
  "/cameras": "cameras",
  "/branches": "branches",
  "/roles": "roles",
  "/role_permissions": "role_permissions",
  "/permissions": "permissions",
  "/users": "users",
  "/notifications": "notifications",
  "/prescriptions": "prescriptions",
  "/pharmacies": "pharmacies",
  "/purchases/orders": "purchase_orders",
  "/purchases/receptions": "purchase_receptions",
  "/sales": "sales",
  "/sale-items": "sale_items",
  "/sale-returns": "sale_returns",
  "/payments": "payments",
  "/invoices": "invoices",
  "/invoice-items": "invoice_items",
  "/stock/adjustments": "stock_movements",
  "/stock/movements": "stock_movements",
  "/stock/balances": "stock_balances",
  "/stock/lots": "lots",
  "/stock/transfers": "stock_transfers",
  "/accounting/accounts": "accounts",
  "/accounting/journal": "journal_entries",
  "/accounting/expense-categories": "expense_categories",
  "/accounting/expenses": "expenses",
  "/accounting/registers": "cash_registers",
  "/accounting/closings": "closing_periods",
  "/attendance/leaves": "leaves",
  "/attendance/schedules": "schedules",
  "/reference/categories": "reference_categories",
  "/website/settings": "website_settings",
  "/website/blog/posts": "blog_posts",
  "/support/tickets": "support_tickets",
  "/backups": "backups",
  "/user_sessions": "user_sessions",
};

function mapTable(raw: string): string | null {
  const clean = raw.replace(/\/+$/, "");
  return TABLE_MAP[clean] ?? null;
}

/**
 * Frontend (Dart) envoie du camelCase (firstName, categoryId, branchId...) mais
 * le schéma Postgres est en snake_case (first_name, category_id, branch_id).
 * Sans cette conversion, PostgREST renvoie PGRST204 (colonne inconnue) et les
 * CRUD RH / dépenses / commandes échouaient en prod. Les clés déjà en
 * snake_case (sans majuscule) sont laissées intactes.
 */
function toSnakeKeys(obj: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(obj)) {
    const sk = k.includes("-") ? k : k.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`);
    out[sk] = v;
  }
  return out;
}

/** Norme GS1 EAN-13 : valide la clé de contrôle d'un code-barres.
 *  Un numéro AMM dé-spacé (13 chiffres) échoue ce contrôle — ne jamais
 *  l'accepter comme barcode_ean13 (le conserver en amm_number à la place). */
function isValidEan13(ean: unknown): boolean {
  const s = String(ean ?? "");
  if (!/^\d{13}$/.test(s)) return false;
  const digits = s.slice(0, 12).split("").map(Number);
  const sum = digits.reduce((acc, d, i) => acc + d * (i % 2 === 0 ? 1 : 3), 0);
  return (10 - (sum % 10)) % 10 === Number(s[12]);
}

/* ============================================================
   ASSISTANT IA — moteur de calcul déterministe (portage du
   backend Node : modules/ai/math.js). Fonctions pures sur les
   données réelles retournées par les RPC SQL (ai_insights,
   ai_reorder_plan, ai_sales_analysis). Aucune dépendance LLM.
   ============================================================ */
function aiRound2(n: unknown): number {
  return Math.round((Number(n) + Number.EPSILON) * 100) / 100;
}
function aiDailyVelocity(sold30: unknown, sold60: unknown): number {
  const s30 = Math.max(0, Number(sold30) || 0);
  const s60 = Math.max(0, Number(sold60) || 0);
  const prev30 = Math.max(0, s60 - s30);
  return Math.max(0, (0.7 * s30 + 0.3 * prev30) / 30);
}
function aiDaysOfCover(stock: unknown, velocity: number): number | null {
  if (!(velocity > 0)) return null;
  return Math.max(0, Number(stock) || 0) / velocity;
}
function aiSuggestedQty(o: {
  stock: number; velocity: number; daysCoverTarget: number;
  reorderLevel: unknown; onOrder: unknown;
}): number {
  const target = Math.max(0, Number(o.daysCoverTarget) || 0);
  const level = Math.max(0, Number(o.reorderLevel) || 0);
  const ordered = Math.max(0, Number(o.onOrder) || 0);
  const raw = (o.velocity || 0) * target + level - (Number(o.stock) || 0) - ordered;
  return Math.max(0, Math.ceil(raw - 1e-9));
}
function aiStockPriority(o: { stock: number; coverDays: number | null; daysCoverTarget?: number }): string {
  const target = Math.max(1, Number(o.daysCoverTarget ?? 14) || 14);
  if ((Number(o.stock) || 0) <= 0) return "rupture";
  if (o.coverDays == null) return "normale";
  if (o.coverDays < 7) return "critique";
  if (o.coverDays < target) return "haute";
  return "normale";
}
function aiPctChange(current: unknown, previous: unknown): number | null {
  const prev = Number(previous) || 0;
  const cur = Number(current) || 0;
  if (prev === 0) return null;
  return aiRound2(((cur - prev) / prev) * 100);
}
function aiWeekdayForecast(
  series: { date: string; revenue: number }[],
  horizon = 7,
): { items: { date: string; revenue: number }[]; total: number } {
  const rows = (series || [])
    .map((r) => ({ date: String(r.date), revenue: Math.max(0, Number(r.revenue) || 0) }))
    .sort((a, b) => a.date.localeCompare(b.date));
  if (rows.length < 29 || horizon < 1) return { items: [], total: 0 };
  const last14 = rows.slice(-14).reduce((a, r) => a + r.revenue, 0);
  const prev14 = rows.slice(-28, -14).reduce((a, r) => a + r.revenue, 0);
  const trend = prev14 > 0 ? Math.min(1.3, Math.max(0.7, last14 / prev14)) : 1;
  const byWeekday = new Map<number, number[]>();
  for (const row of rows) {
    const dow = new Date(`${row.date}T00:00:00Z`).getUTCDay();
    if (!byWeekday.has(dow)) byWeekday.set(dow, []);
    byWeekday.get(dow)!.push(row.revenue);
  }
  const weights = [4, 3, 2, 1];
  const last = new Date(`${rows[rows.length - 1].date}T00:00:00Z`);
  const items: { date: string; revenue: number }[] = [];
  for (let i = 1; i <= horizon; i++) {
    const day = new Date(last.getTime() + i * 86_400_000);
    const iso = day.toISOString().slice(0, 10);
    const history = (byWeekday.get(day.getUTCDay()) || []).slice(-4).reverse();
    if (history.length === 0) continue;
    let weighted = 0, weightSum = 0;
    history.forEach((value, idx) => {
      const w = weights[idx] ?? 1;
      weighted += value * w;
      weightSum += w;
    });
    items.push({ date: iso, revenue: aiRound2((weighted / weightSum) * trend) });
  }
  return { items, total: aiRound2(items.reduce((a, r) => a + r.revenue, 0)) };
}
const AI_PRIORITY_ORDER: Record<string, number> = { rupture: 0, critique: 1, haute: 2, normale: 3 };
function aiSortReorderItems<T extends { priority: string; days_of_cover: number | null }>(items: T[]): T[] {
  return [...(items || [])].sort((a, b) => {
    const pa = AI_PRIORITY_ORDER[a.priority] ?? 9;
    const pb = AI_PRIORITY_ORDER[b.priority] ?? 9;
    if (pa !== pb) return pa - pb;
    const ca = a.days_of_cover == null ? Number.MAX_SAFE_INTEGER : a.days_of_cover;
    const cb = b.days_of_cover == null ? Number.MAX_SAFE_INTEGER : b.days_of_cover;
    return ca - cb;
  });
}
function aiSummarizeReorder(items: {
  suggested_qty: number; estimated_cost: number | null; supplier_name: string | null;
}[]): {
  total_estimated_cost: number; total_suggested_qty: number;
  by_supplier: { supplier_name: string; items_count: number; total_qty: number; total_cost: number }[];
} {
  const bySupplier = new Map<string, { supplier_name: string; items_count: number; total_qty: number; total_cost: number }>();
  let totalCost = 0, totalQty = 0;
  for (const item of items || []) {
    const qty = Math.max(0, Number(item.suggested_qty) || 0);
    const cost = Number(item.estimated_cost) || 0;
    totalQty += qty;
    totalCost += cost;
    const name = item.supplier_name || "Autres";
    const bucket = bySupplier.get(name) || { supplier_name: name, items_count: 0, total_qty: 0, total_cost: 0 };
    bucket.items_count += 1;
    bucket.total_qty += qty;
    bucket.total_cost = aiRound2(bucket.total_cost + cost);
    bySupplier.set(name, bucket);
  }
  const list = [...bySupplier.values()].sort((a, b) => b.total_cost - a.total_cost);
  return {
    total_estimated_cost: aiRound2(totalCost),
    total_suggested_qty: aiRound2(totalQty),
    by_supplier: list,
  };
}

/** Proxy to PostgREST with pharmacy_id injection & verification. */
async function proxyToTable(
  serviceKey: string,
  supabaseUrl: string,
  req: Request,
  table: string,
  subpath: string,
  pid: string,
) {
  let restPath = `/rest/v1/${table}`;
  const uuidRe = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  if (subpath && uuidRe.test(subpath)) {
    restPath += ``;
  } else if (subpath) {
    restPath += `/${subpath}`;
  }
  const targetUrl = new URL(`${supabaseUrl}${restPath}`);
  if (subpath && uuidRe.test(subpath)) {
    targetUrl.searchParams.set("id", `eq.${subpath}`);
  }
  const url = new URL(req.url);
  const limit = parseInt(url.searchParams.get("limit") ?? "50", 10);
  const page = parseInt(url.searchParams.get("page") ?? "1", 10);
  const reserved = new Set(["select", "order", "limit", "offset", "page", "q", "or", "and", "on_conflict"]);
  const opRe = /^(eq|neq|gt|gte|lt|lte|like|ilike|is|in|cs|cd|sl|sr|nx|ox)\./i;
  let searchQ = "";
  /* Filtre pathologie (carte maladies du POS/catalogue) : la valeur est
     interceptee ici (colonne inexistante sur medications — jamais relaiee
     a PostgREST) et convertie en liste d'ids via medicine_indications
     (table d'indications tracables, jamais de donnee fabriquee). */
  let pathologieFilter = "";
  url.searchParams.forEach((v, k) => {
    if (k === "page") {
      targetUrl.searchParams.set("offset", String((page - 1) * limit));
    } else if (k === "limit") {
      targetUrl.searchParams.set("limit", v);
    } else if (k === "q") {
      searchQ = v;
    } else if (k === "pathologie" && table === "medications") {
      pathologieFilter = v.trim();
    } else if (reserved.has(k)) {
      targetUrl.searchParams.set(k, v);
    } else if (v === "true" || v === "false" || v === "null") {
      targetUrl.searchParams.set(k, `eq.${v}`);
    } else if (opRe.test(v) || k === "id") {
      targetUrl.searchParams.set(k, v);
    } else {
      targetUrl.searchParams.set(k, `eq.${v}`);
    }
  });

  // CRITICAL: Add pharmacy_id filter to ALL GET requests for tenant isolation
  const method = req.method;
  // Tables globales (sans colonne pharmacy_id) : ni GET ni ecriture filtree.
  // Le filtre GET applique a ces tables renvoyait 42703 (colonne inexistante)
  // — fix 2.5.8 : /permissions et /role_permissions redeviennent lisibles.
  const GLOBAL_TABLES = new Set([
    "pharmacies", "permissions", "role_permissions", "app_settings",
    "cities", "countries", "medication_equivalents", "reference_categories",
    "reference_product_provenance", "reference_product_updates",
    "reference_products", "reference_sync_runs", "update_releases",
  ]);
  if (
    method === "GET" &&
    !GLOBAL_TABLES.has(table) &&
    table !== "pharmacies" &&
    table !== "roles"
  ) {
    targetUrl.searchParams.set("pharmacy_id", `eq.${pid}`);
  }
  // Tenant isolation also on UPDATE/DELETE (uuid lookup): jamais d'ecriture
  // cross-tenant par id. Tables globales (sans colonne pharmacy_id) exclues.
  // Une table est isolee si elle porte pharmacy_id (toutes sauf globales,
  // pharmacies et roles qui suivent la logique de GET ci-dessus).
  const HAS_PHARMACY =
    !GLOBAL_TABLES.has(table) && table !== "pharmacies" && table !== "roles";
  if (method !== "GET" && method !== "HEAD" && method !== "POST" && HAS_PHARMACY) {
    // PATCH/DELETE : le filtre pharmacy_id est FORCE (set ecrase tout
    // parametre client) — couvre uuid-subpath ET ?id=eq.<uuid>.
    targetUrl.searchParams.set("pharmacy_id", `eq.${pid}`);
  }
  // Convert `q` to PostgREST or/ilike for medication search
  // (nom, DCI, substance, dosage, forme, presentation, labo, classe, EAN)
  if (searchQ && table === "medications") {
    const pct = `%${searchQ}%`;
    targetUrl.searchParams.set(
      "or",
      `(name.ilike.${pct},dci.ilike.${pct},generic_name.ilike.${pct},barcode_ean13.ilike.${pct},dosage.ilike.${pct},form.ilike.${pct},presentation.ilike.${pct},laboratory_name.ilike.${pct},therapeutic_class.ilike.${pct},substance_active.ilike.${pct})`,
    );
  } else if (searchQ) {
    const pct = `%${searchQ}%`;
    if (table === "customers") {
      targetUrl.searchParams.set(
        "or",
        `(name.ilike.${pct},first_name.ilike.${pct},last_name.ilike.${pct},phone.ilike.${pct},email.ilike.${pct})`
      );
    } else if (table === "suppliers") {
      targetUrl.searchParams.set(
        "or",
        `(name.ilike.${pct},contact_name.ilike.${pct},phone.ilike.${pct})`
      );
    } else if (table === "employees") {
      targetUrl.searchParams.set(
        "or",
        `(first_name.ilike.${pct},last_name.ilike.${pct},email.ilike.${pct})`
      );
    }
  }

  // PATHOLOGIE -> ids Medications (indication traçable, table vide = vide).
  if (pathologieFilter && table === "medications") {
    const scPath = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: indRows } = await scPath
      .from("medicine_indications")
      .select("medication_id")
      .eq("pharmacy_id", pid)
      .ilike("pathologie", `%${pathologieFilter}%`)
      .limit(500);
    const indIds = [
      ...new Set(
        (indRows ?? []).map((r: { medication_id: string }) => r.medication_id),
      ),
    ];
    if (indIds.length === 0) {
      // Aucun produit indexe pour cette pathologie : liste vide explicite
      // (jamais de faux positif incontrole par id nil).
      return json({ data: [], meta: { total: 0 } });
    }
    targetUrl.searchParams.set("id", `in.(${indIds.join(",")})`);
  }

  const headers: Record<string, string> = {
    apikey: serviceKey,
    Authorization: `Bearer ${serviceKey}`,
    "Content-Type": "application/json",
    Prefer: method === "GET" ? "return=representation, count=exact" : "return=representation",
  };

  let body: string | undefined;
  if (method !== "GET" && method !== "HEAD") {
    const raw = await req.text();
    const parsed = toSnakeKeys(JSON.parse(raw || "{}"));
    if (HAS_PHARMACY) {
      // FORCE a la session, jamais le champ client (anti cross-tenant).
      parsed.pharmacy_id = pid;
    }
    /* CAISSE MULTI-EMPLOYES : toute vente est rattachee automatiquement
       a la session de caisse OUVERTE de l'employe (et son user_id). */
    if (table === "sales" && method === "POST") {
      try {
        const userId = await currentUserId(req);
        if (userId && !parsed.user_id) parsed.user_id = userId;
        if (userId && !parsed.cash_session_id) {
          const sc = createClient(supabaseUrl, serviceKey, {
            auth: { persistSession: false, autoRefreshToken: false },
          });
          const { data: openS } = await sc
            .from("cash_sessions")
            .select("id")
            .eq("pharmacy_id", pid)
            .eq("user_id", userId)
            .eq("status", "OUVERTE")
            .order("opened_at", { ascending: false })
            .limit(1)
            .maybeSingle();
          if (openS?.id) parsed.cash_session_id = openS.id;
        }
      } catch (e) {
        console.error("[sales] cash attach:", String(e));
      }
    }
    body = JSON.stringify(parsed);
  }

  const isUuidLookup = !!(subpath && uuidRe.test(subpath));
  if (isUuidLookup) {
    targetUrl.searchParams.set("limit", "1");
  }

  const res = await fetch(targetUrl.toString(), { method, headers, body });
  const text = await res.text();

  // UUID lookup : unwrap [item] → {data: item} (le Flutter attend data dans result.data)
  if (isUuidLookup && method === "GET" && res.status >= 200 && res.status < 300) {
    try {
      const arr = JSON.parse(text);
      if (Array.isArray(arr) && arr.length === 1) {
        return json({ data: arr[0] });
      }
      if (Array.isArray(arr) && arr.length === 0) {
        return json({ error: { code: "NOT_FOUND", message: "Not found" } }, 404);
      }
    } catch (_) { /* fallback to raw */ }
  }

  /* UUID introuvable (ou autre pharmacie) : PostgREST repond 200 + []
     sur PATCH/DELETE/PUT sans correspondance — un faux succes masquerait
     une ecriture ignoree. On repond 404 explicite. */
  if (
    isUuidLookup &&
    (method === "PATCH" || method === "DELETE" || method === "PUT") &&
    res.status >= 200 &&
    res.status < 300
  ) {
    try {
      const arr = JSON.parse(text);
      if (Array.isArray(arr) && arr.length === 0) {
        return json(
          { error: { code: "NOT_FOUND", message: "Not found" } },
          404,
        );
      }
    } catch (_) { /* corps non-JSON : on laisse passer */ }
  }

  // Liste GET : exposer meta.total (Content-Range "0-39/5016") pour que
  // l'app connaisse le vrai total et active "Load more" (sinon total = longueur
  // de page et la pagination se verrouille a la premiere page).
  if (method === "GET" && res.status >= 200 && res.status < 300) {
    const cr = res.headers.get("content-range");
    const totalStr = cr && cr.includes("/") ? cr.split("/")[1] : null;
    if (totalStr && totalStr !== "*") {
      try {
        const arr = JSON.parse(text);
        if (Array.isArray(arr)) {
          return json({ data: arr, meta: { total: parseInt(totalStr, 10) } });
        }
      } catch (_) { /* fallback brut ci-dessous */ }
    }
  }

  return new Response(text, {
    status: res.status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS")
    return new Response(null, { headers: corsHeaders });
  const traceId =
    req.headers.get("x-request-id") ||
    req.headers.get("sb-request-id") ||
    req.headers.get("x-deno-execution-id") ||
    crypto.randomUUID();
  let traceStep = "handler_enter";
  let tracePath = "";
  let traceMethod = req.method || "";
  let traceEnabled = false;
  const sanitizeTrace = (v: unknown): string => {
    let s = typeof v === "string" ? v : String(v ?? "");
    s = s.replace(/Bearer\s+[A-Za-z0-9\-._~+/=]+/gi, "Bearer [REDACTED]");
    s = s.replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "[REDACTED_EMAIL]");
    s = s.replace(/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/g, "[REDACTED_JWT]");
    if (s.length > 1200) s = s.slice(0, 1200) + "…";
    return s;
  };
  const traceLog = (step: string, extra?: Record<string, unknown>) => {
    if (!traceEnabled) return;
    traceStep = step;
    try {
      console.error(
        JSON.stringify({
          scope: "trace_sales",
          reqId: traceId,
          step,
          path: tracePath,
          method: traceMethod,
          ...(extra || {}),
        }),
      );
    } catch (_e) {
      // observabilité uniquement : ne jamais altérer la réponse
    }
  };
  try {
  const url = new URL(req.url);
  const raw = url.pathname.replace(/^\/pharma-api\/?/, "").replace(/^\/+/, "/");
  const path = raw.startsWith("api/v1/") ? raw.slice(7) : raw;
  tracePath = path;
  traceEnabled = path === "sales" && req.method === "GET";
  traceLog("path_parsed");
  let pid: string;
  if (PUBLIC_PATHS.has(path.replace(/^\/+/, ""))) {
    // Routes publiques (login/refresh/health) : accessibles sans JWT.
    pid = publicPharmacyId(req);
  } else {
    traceLog("jwt_start");
    try {
      pid = await pharmacyId(req);
      traceLog("jwt_ok");
    } catch (e) {
      traceLog("jwt_denied");
      return json({ error: { code: "UNAUTHORIZED", message: String(e) } }, 401);
    }
  }
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const anonKey =
    Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY") ?? serviceKey;
  // Client données (service_role, insensible à la session).
  const sb = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  // Client auth isolé pour ne pas polluer le token service des requêtes data.
  const sbAuth = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  /* ===========================================================
     SESSION ACTIVE + RBAC GLOBAL — toute route de donnees
     mappee exige une session active (user_sessions) puis
     module:action (voir ROUTE_MODULE). Super admin bypass.
     Les routes non mappees (auth, health, metier custom) sont
     hors perimetre du controle RBAC mais restent soumises a la
     session active.
     =========================================================== */
  if (!PUBLIC_PATHS.has(path.replace(/^\/+/, ""))) {
    traceLog("session_check_start");
    const _sessionOk = await sessionActive(sb, req);
    if (!_sessionOk) {
      traceLog("session_denied");
      return json(
        {
          error: {
            code: "SESSION_EXPIRED",
            message: "Session absente, expirée ou révoquée — reconnectez-vous",
          },
        },
        401,
      );
    }
    traceLog("session_ok");
    const normPath = path.replace(/^\/+/, "");
    traceLog("lock_check_start");
    const _locked = !LOCK_EXEMPT.has(normPath) && (await sessionLocked(sb, req));
    if (_locked) {
      traceLog("lock_denied");
      return json(
        {
          error: {
            code: "SESSION_LOCKED",
            message: "Session verrouillée — déverrouillez avec votre PIN",
          },
        },
        423,
      );
    }
    traceLog("lock_ok");
    traceLog("rbac_start");
    const rbacDeny = await enforcePathPermission(sb, req, path);
    if (rbacDeny) {
      traceLog("rbac_denied");
      return rbacDeny;
    }
    traceLog("rbac_ok");
  }

  /* ===========================================================
     HEALTH
     =========================================================== */
  if (path === "health") {
    try {
      const { count } = await sb
        .from("pharmacies")
        .select("id", { count: "exact", head: true });
      return json({
        status: "ok",
        database: "connected",
        pharmacies: count,
        version: EDGE_VERSION,
        uptime: Math.round(performance.now() / 1000),
        timestamp: new Date().toISOString(),
      });
    } catch (e) {
      return json({ status: "error", message: String(e) }, 500);
    }
  }

  /* ===========================================================
     AUTH
     =========================================================== */
  if (path === "auth/login" || path === "/auth/login") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const body = await req.json().catch(() => ({}));
    const { email, password } = body as any;
    if (!email || !password)
      return json(
        { error: { code: "VALIDATION", message: "email + password requis" } },
        400,
      );

    /* Verrouillage : 5 echecs => compte bloque 15 min. */
    const { data: preUser } = await sb
      .from("users")
      .select("id, locked_until, two_factor_enabled, status")
      .ilike("email", String(email).trim().toLowerCase())
      .maybeSingle();
    if (preUser?.id && preUser.status === "inactive")
      return json(
        {
          error: {
            code: "ACCOUNT_INACTIVE",
            message: "Compte désactivé — contactez l'administrateur",
          },
        },
        403,
      );
    if (preUser?.id && preUser.locked_until) {
      const until = new Date(preUser.locked_until).getTime();
      if (until > Date.now()) {
        const mins = Math.ceil((until - Date.now()) / 60000);
        return json(
          {
            error: {
              code: "ACCOUNT_LOCKED",
              message: `Compte verrouillé — réessayez dans ${mins} min`,
            },
          },
          423,
        );
      }
    }

    const buildSession = async (session: any) => {
      /* 2FA activee : on cache la session GoTrue en Deno KV et on
         renvoie le challenge — la session n'est creee qu'apres
         verification du code TOTP (portage du backend Node). */
      if (preUser?.two_factor_enabled && preUser?.id) {
        try {
          await clearFailedLogin(sb, preUser.id);
          const challenge = await sign2faChallenge(
            String(preUser.id),
            await seal2faSession(session),
          );
          return json({
            data: { requireTwoFactor: true, twoFactorToken: challenge },
          });
        } catch (e) {
          console.error("[login] 2fa challenge:", String(e));
          return json(
            { error: { code: "TWOFA_UNAVAILABLE", message: "2FA indisponible" } },
            500,
          );
        }
      }
      return await finishLogin(sb, req, String(email), session, body, pid);
    };

    // 1) Connexion directe via Supabase Auth.
    {
      const { data: authData, error: authErr } =
        await sbAuth.auth.signInWithPassword({ email, password });
      if (authData?.session && !authErr) {
        return await buildSession(authData.session);
      }
    }

    // 2) Migration automatique : utilisateur présent dans public.users
    //    mais pas encore dans Supabase Auth. On vérifie le mot de passe
    //    argon2 stocké, puis on provisionne le compte Auth.
    {
      const { data: user } = await sb
        .from("users")
        .select("id, pharmacy_id, email, status, password_hash, role_id, first_name, last_name, is_super_admin")
        .ilike("email", String(email).trim().toLowerCase())
        .maybeSingle();
      if (user && user.status === "active") {
        const ok = await verifyArgon2phc(String(user.password_hash ?? ""), password);
        if (ok) {
          const { error: createErr } = await sb.auth.admin.createUser({
            email: String(email).trim().toLowerCase(),
            password,
            email_confirm: true,
            user_metadata: {
              pharmacy_id: user.pharmacy_id,
              role_id: user.role_id,
            },
          });
          if (createErr) {
            return json(
              { error: { code: "MIGRATION_FAILED", message: createErr.message } },
              500,
            );
          }
          const { data: authData2, error: authErr2 } =
            await sbAuth.auth.signInWithPassword({ email, password });
          if (authData2?.session && !authErr2) {
            return await buildSession(authData2.session);
          }
          return json(
            { error: { code: "MIGRATION_FAILED", message: authErr2?.message ?? "login après migration" } },
            500,
          );
        }
        return json(
          { error: { code: "INVALID_CREDENTIALS", message: "Identifiants invalides" } },
          401,
        );
      }
    }
    // Compteur de tentatives echouees (verrouillage apres 5).
    if (preUser?.id) {
      try {
        await registerFailedLogin(sb, preUser.id);
      } catch (e) {
        console.error("[login] registerFailedLogin:", String(e));
      }
    }
    return json(
      { error: { code: "INVALID_CREDENTIALS", message: "Identifiants invalides" } },
      401,
    );
  }

  /* Verification du code TOTP 2FA : consomme le challenge + le
     stash KV, puis cree la session complete (portage Node). */
  if (path === "auth/verify-2fa" || path === "/auth/verify-2fa") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const body2fa = await req.json().catch(() => ({}) as any);
    const { twoFactorToken, code } = body2fa ?? {};
    if (!twoFactorToken || !code)
      return json(
        { error: { code: "VALIDATION", message: "twoFactorToken + code requis" } },
        400,
      );
    const payload = await verify2faChallenge(String(twoFactorToken));
    if (!payload?.sub)
      return json(
        { error: { code: "TWOFA_TOKEN_INVALID", message: "Jeton 2FA invalide ou expiré" } },
        401,
      );
    const { data: user2fa } = await sb
      .from("users")
      .select("id, email, pharmacy_id, two_factor_enabled, two_factor_secret")
      .eq("id", String(payload.sub))
      .maybeSingle();
    if (!user2fa?.two_factor_enabled || !user2fa.two_factor_secret)
      return json(
        { error: { code: "TWOFA_NOT_CONFIGURED", message: "2FA non configurée" } },
        401,
      );
    if (!(await totpVerify(String(code), user2fa.two_factor_secret)))
      return json(
        { error: { code: "TWOFA_CODE_INVALID", message: "Code 2FA incorrect" } },
        401,
      );
    if (!payload?.s)
      return json(
        { error: { code: "TWOFA_SESSION_MISSING", message: "Challenge incomplet" } },
        401,
      );
    let session2fa: any;
    try {
      session2fa = await unseal2faSession(String(payload.s));
    } catch {
      return json(
        { error: { code: "TWOFA_TOKEN_INVALID", message: "Jeton 2FA invalide ou expiré" } },
        401,
      );
    }
    try {
      await clearFailedLogin(sb, user2fa.id);
    } catch (e) {
      console.error("[verify-2fa] clearFailedLogin:", String(e));
    }
    return await finishLogin(
      sb,
      req,
      user2fa.email,
      session2fa,
      body2fa ?? {},
      user2fa.pharmacy_id ?? pid,
    );
  }

  if (path === "auth/signup" || path === "/auth/signup") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    // SÉCURITÉ : signup n'est pas anonyme — il crée un compte dans
    // public.users. Exige users:create (sauf super admin) et force le
    // pharmacy_id du demandeur (fix escalade : pharmacy_id arbitraire).
    const signupAuth = await hasPermission(sb, req, "users:create");
    if (!signupAuth.allowed)
      return json({ error: { code: "FORBIDDEN" } }, 403);
    const body = await req.json().catch(() => ({}));
    const { email, password, first_name, last_name, pharmacy_id: pId } =
      body as any;
    if (!email || !password)
      return json({ error: { code: "VALIDATION" } }, 400);
    const { data: caller } = await sb
      .from("users")
      .select("pharmacy_id, is_super_admin")
      .eq("id", signupAuth.userId)
      .maybeSingle();
    // Pharmacy_id : celui du demandeur, sauf super admin qui peut
    // spécifier une autre pharmacie.
    const effectivePharmacyId =
      caller?.is_super_admin && pId ? pId : caller?.pharmacy_id;
    if (!effectivePharmacyId)
      return json({ error: { code: "VALIDATION", message: "pharmacy_id manquant" } }, 400);
    const { data, error } = await sbAuth.auth.signUp({ email, password });
    if (error)
      return json(
        { error: { code: "SIGNUP_FAILED", message: error.message } },
        400,
      );
    await sb.from("users").insert({
      email,
      first_name: first_name ?? "New",
      last_name: last_name ?? "User",
      pharmacy_id: effectivePharmacyId,
      password_hash: "supabase-auth",
    });
    return json({ data });
  }

  /* -----------------------------------------------
     AUTH / PROVISION — provisionne un compte Supabase
     Auth pour un utilisateur DÉJÀ présent dans
     public.users (migration). Idempotent.
     ----------------------------------------------- */
  if (path === "auth/provision" || path === "/auth/provision") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    // SÉCURITÉ : provision crée un compte Supabase Auth pour un email
    // donné. Exige users:edit (fix prise de compte : n'importe quel
    // utilisateur connecté pouvait provisionner un compte pour tout
    // email présent dans public.users).
    const provAuth = await hasPermission(sb, req, "users:edit");
    if (!provAuth.allowed)
      return json({ error: { code: "FORBIDDEN" } }, 403);
    const body = await req.json().catch(() => ({}));
    const { email, password } = body as any;
    if (!email || !password)
      return json({ error: { code: "VALIDATION" } }, 400);
    const normalized = String(email).trim().toLowerCase();
    const { data: u } = await sb
      .from("users")
      .select("id, pharmacy_id, role_id, first_name, last_name, email")
      .ilike("email", normalized)
      .maybeSingle();
    if (!u) {
      return json(
        { error: { code: "NOT_FOUND", message: "Utilisateur absent de public.users" } },
        404,
      );
    }
    const { data: existing } = await sb.auth.admin.listUsers({
      page: 1,
      perPage: 1000,
    });
    if (existing?.users?.some((x: any) => x.email?.toLowerCase() === normalized)) {
      return json({ data: { message: "Compte déjà provisionné" } });
    }
    const { data: created, error: createErr } = await sb.auth.admin.createUser({
      email: normalized,
      password,
      email_confirm: true,
      user_metadata: {
        pharmacy_id: u.pharmacy_id,
        role_id: u.role_id,
      },
    });
    if (createErr && !String(createErr.message).includes("already been registered")) {
      return json(
        { error: { code: "PROVISION_FAILED", message: createErr.message } },
        400,
      );
    }
    await sb.from("users").update({ password_hash: "supabase-auth" }).eq("id", u.id);
    return json({ data: { message: "Compte provisionné", userId: created?.user?.id } });
  }

  /* ===========================================================
     AUTH / ME — profil courant + permissions (navigation dynamique,
     dashboards par role). Accessible a tout utilisateur connecte.
     =========================================================== */
  if (path === "auth/me" || path === "/auth/me") {
    if (req.method !== "GET")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const uid = await currentUserId(req);
    if (!uid)
      return json(
        { error: { code: "UNAUTHORIZED", message: "Session requise" } },
        401,
      );
    const { data: profile, error } = await sb
      .from("users")
      .select(
        "id, pharmacy_id, branch_id, role_id, first_name, last_name, email, username, phone, is_super_admin, status, visible_modules, two_factor_enabled, pin_hash",
      )
      .eq("id", uid)
      .maybeSingle();
    if (error)
      return json(
        { error: { code: "QUERY_FAILED", message: error.message } },
        500,
      );
    if (!profile)
      return json(
        { error: { code: "NOT_FOUND", message: "Utilisateur introuvable" } },
        404,
      );
    return json({ data: await enrichProfile(sb, profile) });
  }

  /* ===========================================================
     USERS — gestion des comptes employes (RBAC users:*).
     Aucun mot de passe en clair : compte via Auth Supabase.
     =========================================================== */
  if (path === "users" || path === "/users") {
    if (req.method === "GET") {
      const { data, error } = await sb
        .from("users")
      .select(
        "id, first_name, last_name, email, phone, role_id, status, is_super_admin, last_login_at, created_at, visible_modules, pin_hash, roles(name)",
      )
        .eq("pharmacy_id", pid)
        .order("created_at", { ascending: false })
        .limit(200);
      if (error)
        return json(
          { error: { code: "QUERY_FAILED", message: error.message } },
          500,
        );
      /* Enrichit avec l'employe rattache (employees.user_id -> users.id).
         pin_hash n'est jamais renvoyé : seul l'état has_pin l'est. */
      let rows = data ?? [];
      rows = rows.map((u: any) => {
        const { pin_hash, ...safe } = u;
        return { ...safe, has_pin: !!pin_hash };
      });
      try {
        const { data: emps } = await sb
          .from("employees")
          .select("id, user_id, first_name, last_name")
          .eq("pharmacy_id", pid)
          .not("user_id", "is", null);
        const byUser = new Map(
          (emps ?? []).map((e: any) => [e.user_id, e]),
        );
        rows = rows.map((u: any) => {
          const e: any = byUser.get(u.id);
          return {
            ...u,
            employee_id: e?.id ?? null,
            employee_name: e
              ? `${e.first_name ?? ""} ${e.last_name ?? ""}`.trim()
              : null,
          };
        });
      } catch (e) {
        console.error("[users] employee enrich:", String(e));
      }
      return json({ data: rows });
    }
    if (req.method === "POST") {
      const body = await req.json().catch(() => ({}));
      const { email, password, first_name, last_name, role_id, employee_id } =
        body ?? {};
      /* Modules visibles (optionnel) : liste de cles string ou null. */
      const rawVm = (body as any)?.visible_modules;
      let visibleModules: string[] | null = null;
      if (rawVm !== undefined && rawVm !== null) {
        if (!Array.isArray(rawVm) || rawVm.some((m: any) => typeof m !== "string"))
          return json(
            { error: { code: "VALIDATION", message: "visible_modules invalide" } },
            400,
          );
        visibleModules = rawVm as string[];
      }
      if (!email || !password || !role_id)
        return json(
          {
            error: {
              code: "VALIDATION",
              message: "email + password + role_id requis",
            },
          },
          400,
        );
      const normalized = String(email).trim().toLowerCase();
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalized))
        return json(
          { error: { code: "VALIDATION", message: "email invalide" } },
          400,
        );
      if (String(password).length < 8)
        return json(
          {
            error: {
              code: "VALIDATION",
              message: "mot de passe 8 caracteres minimum",
            },
          },
          400,
        );
      const { data: role } = await sb
        .from("roles")
        .select("id")
        .eq("id", String(role_id))
        .maybeSingle();
      if (!role)
        return json(
          { error: { code: "VALIDATION", message: "role inconnu" } },
          400,
        );
      /* Association a un employe existant (optionnelle) : l'employe
         doit appartenir a la meme pharmacie. */
      if (employee_id != null && String(employee_id) !== "") {
        const { data: emp } = await sb
          .from("employees")
          .select("id, user_id")
          .eq("id", String(employee_id))
          .eq("pharmacy_id", pid)
          .maybeSingle();
        if (!emp)
          return json(
            { error: { code: "VALIDATION", message: "employe inconnu" } },
            400,
          );
        if (emp.user_id)
          return json(
            {
              error: {
                code: "CONFLICT",
                message: "employe deja rattache a un autre compte",
              },
            },
            409,
          );
      }
      const { data: dup } = await sb
        .from("users")
        .select("id")
        .ilike("email", normalized)
        .maybeSingle();
      if (dup)
        return json(
          { error: { code: "CONFLICT", message: "email deja utilise" } },
          409,
        );
      const { data: created, error: createErr } =
        await sb.auth.admin.createUser({
          email: normalized,
          password,
          email_confirm: true,
          user_metadata: { pharmacy_id: pid, role_id },
        });
      if (createErr && !String(createErr.message).includes("already been registered"))
        return json(
          { error: { code: "CREATE_FAILED", message: createErr.message } },
          400,
        );
      const authId = (created as { user?: { id?: string }; id?: string })?.user?.id ??
        (created as { id?: string })?.id;
      if (!authId)
        return json(
          { error: { code: "CREATE_FAILED", message: "id utilisateur absent" } },
          500,
        );
      const { error: insErr } = await sb.from("users").insert({
        id: authId,
        email: normalized,
        first_name: first_name ?? "",
        last_name: last_name ?? "",
        pharmacy_id: pid,
        role_id: String(role_id),
        password_hash: "supabase-auth",
        status: "active",
        ...(visibleModules !== null ? { visible_modules: visibleModules } : {}),
      });
      if (insErr) {
        if (authId)
          await sb.auth.admin.deleteUser(authId).catch(() => {});
        return json(
          { error: { code: "CREATE_FAILED", message: insErr.message } },
          400,
        );
      }
      /* Lier l'employe choisi a ce compte (employees.user_id). */
      if (employee_id != null && String(employee_id) !== "") {
        const { error: linkErr } = await sb
          .from("employees")
          .update({ user_id: authId })
          .eq("id", String(employee_id))
          .eq("pharmacy_id", pid);
        if (linkErr)
          console.error("[users] employee link:", linkErr.message);
      }
      return json({ data: { id: authId, email: normalized } }, 201);
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  const userMatch = path.match(/^users\/([0-9a-f-]{36})$/i);
  if (userMatch) {
    const targetId = userMatch[1];
    const { data: target } = await sb
      .from("users")
      .select("id, pharmacy_id")
      .eq("id", targetId)
      .maybeSingle();
    if (!target || target.pharmacy_id !== pid)
      return json(
        { error: { code: "NOT_FOUND", message: "Utilisateur introuvable" } },
        404,
      );
    if (req.method === "PUT") {
      const body = await req.json().catch(() => ({}));
      const { first_name, last_name, role_id, status, employee_id, branch_id } =
        body ?? {};
      /* Modules visibles : null = tout visible, [] = rien, [...] = liste. */
      const rawVmPut = (body as any)?.visible_modules;
      let visibleModulesPut: string[] | null | undefined;
      if (rawVmPut !== undefined) {
        if (rawVmPut !== null) {
          if (!Array.isArray(rawVmPut) || rawVmPut.some((m: any) => typeof m !== "string"))
            return json(
              { error: { code: "VALIDATION", message: "visible_modules invalide" } },
              400,
            );
          visibleModulesPut = rawVmPut as string[];
        } else {
          visibleModulesPut = null;
        }
      }
      const patch: any = {};
      if (first_name !== undefined)
        patch.first_name = String(first_name).trim() || null;
      if (last_name !== undefined)
        patch.last_name = String(last_name).trim() || null;
      if (role_id !== undefined) {
        const { data: role } = await sb
          .from("roles")
          .select("id")
          .eq("id", String(role_id))
          .maybeSingle();
        if (!role)
          return json(
            { error: { code: "VALIDATION", message: "role inconnu" } },
            400,
          );
        patch.role_id = String(role_id);
      }
      if (status !== undefined) {
        if (!["active", "inactive", "locked"].includes(String(status)))
          return json(
            { error: { code: "VALIDATION", message: "statut invalide" } },
            400,
          );
        patch.status = String(status);
      }
      /* Association employe <-> utilisateur :
         employee_id = uuid  -> lie (et delie l'ancien employe du compte)
         employee_id = null  -> delie tout employe de ce compte
         absent              -> inchange. */
      if (employee_id !== undefined) {
        if (employee_id != null && String(employee_id) !== "") {
          const { data: emp } = await sb
            .from("employees")
            .select("id, user_id")
            .eq("id", String(employee_id))
            .eq("pharmacy_id", pid)
            .maybeSingle();
          if (!emp)
            return json(
              { error: { code: "VALIDATION", message: "employe inconnu" } },
              400,
            );
          if (emp.user_id && emp.user_id !== targetId)
            return json(
              {
                error: {
                  code: "CONFLICT",
                  message: "employe deja rattache a un autre compte",
                },
              },
              409,
            );
        }
      }
      if (visibleModulesPut !== undefined)
        patch.visible_modules = visibleModulesPut;
      if (employee_id !== undefined) {
        // Delie d'abord tout employe rattache a ce compte (relation 1-1).
        await sb
          .from("employees")
          .update({ user_id: null })
          .eq("user_id", targetId)
          .eq("pharmacy_id", pid);
        if (employee_id != null && String(employee_id) !== "") {
          const { error: linkErr } = await sb
            .from("employees")
            .update({ user_id: targetId })
            .eq("id", String(employee_id))
            .eq("pharmacy_id", pid);
          if (linkErr)
            return json(
              { error: { code: "UPDATE_FAILED", message: linkErr.message } },
              400,
            );
        }
        patch.employee_id = employee_id ?? null;
      }
      /* Branche du compte : null = aucune (le POS prend la premiere
         branche disponible), uuid = doit exister dans branches de la
         pharmacie (FK stock_balances.branch_id). */
      if (branch_id !== undefined) {
        const bid = branch_id === null ? null : String(branch_id);
        if (bid !== null) {
          if (!UUID_RE.test(bid))
            return json(
              { error: { code: "VALIDATION", message: "branche invalide" } },
              400,
            );
          const { data: br } = await sb
            .from("branches")
            .select("id")
            .eq("id", bid)
            .eq("pharmacy_id", pid)
            .maybeSingle();
          if (!br)
            return json(
              { error: { code: "VALIDATION", message: "branche inconnue" } },
              400,
            );
        }
        patch.branch_id = bid;
      }
      if (Object.keys(patch).length === 0 && employee_id === undefined)
        return json(
          {
            error: {
              code: "VALIDATION",
              message: "aucun champ a mettre a jour",
            },
          },
          400,
        );
      if (Object.keys(patch).length > 0) {
        const { error: upErr } = await sb
          .from("users")
          .update(patch)
          .eq("id", targetId);
        if (upErr)
          return json(
            { error: { code: "UPDATE_FAILED", message: upErr.message } },
            400,
          );
        /* Désactivation/verrouillage (fix 2.5.8) : révocation IMMÉDIATE de
           toutes les sessions actives du compte — un compte passé inactive
           ne conserve aucun accès (l'ancien access/refresh token est rejeté
           par le gate user_sessions dès la prochaine requête). */
        if (patch.status !== undefined && patch.status !== "active") {
          try {
            await sb
              .from("user_sessions")
              .update({ revoked_at: new Date().toISOString() })
              .eq("user_id", targetId)
              .is("revoked_at", null);
          } catch (e) {
            console.error("[users] revoke sessions (PUT):", String(e));
          }
        }
      }
      return json({ data: { id: targetId, ...patch } });
    }
    if (req.method === "DELETE") {
      const { error: delErr } = await sb
        .from("users")
        .update({ status: "inactive" })
        .eq("id", targetId);
      if (delErr)
        return json(
          { error: { code: "DELETE_FAILED", message: delErr.message } },
          400,
        );
      /* Suppression douce (fix 2.5.8) : même révocation que PUT status. */
      try {
        await sb
          .from("user_sessions")
          .update({ revoked_at: new Date().toISOString() })
          .eq("user_id", targetId)
          .is("revoked_at", null);
      } catch (e) {
        console.error("[users] revoke sessions (DELETE):", String(e));
      }
      return json({ data: { id: targetId, status: "inactive" } });
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  if (path === "auth/refresh" || path === "/auth/refresh") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const body = await req.json().catch(() => ({}));
    const { refresh_token, refreshToken } = body as any;
    const rt = refresh_token ?? refreshToken;
    if (!rt)
      return json({ error: { code: "VALIDATION" } }, 400);
    const { data, error } = await sbAuth.auth.refreshSession({ refresh_token: rt });
    if (error)
      return json({ error: { code: "REFRESH_FAILED", message: error.message } }, 401);
    /* REFUS CONTRÔLÉ (fix 2.5.8) : le profil applicatif est vérifié AVANT
       toute rotation. Pas de profil ou compte non actif => la session est
       révoquée immédiatement : un compte désactivé/supprimé ne peut plus
       prolonger son accès par refresh (aucun retour en arrière possible :
       la branche d'insertion de session ci-dessous n'est jamais atteinte). */
    const email = data.session?.user?.email ?? "";
    const { data: profile } = await sb
      .from("users")
      .select(
        "id, pharmacy_id, branch_id, role_id, first_name, last_name, email, username, phone, is_super_admin, status",
      )
      .ilike("email", email)
      .maybeSingle();
    if (!profile || profile.status !== "active") {
      try {
        await sb
          .from("user_sessions")
          .update({ revoked_at: new Date().toISOString() })
          .eq("refresh_token_hash", await sha256Hex(String(rt)))
          .is("revoked_at", null);
      } catch (e) {
        console.error("[refresh] revoke refused:", String(e));
      }
      if (!profile)
        return json(
          {
            error: {
              code: "PROFILE_MISSING",
              message: "Profil applicatif introuvable — accès refusé",
            },
          },
          401,
        );
      return json(
        {
          error: {
            code: "ACCOUNT_INACTIVE",
            message: "Compte désactivé — contactez l'administrateur",
          },
        },
        403,
      );
    }
    /* Rotation de session : les hashes suivent les nouveaux tokens
       (sinon le controle de session rejetterait le client apres refresh). */
    try {
      const newAccess = await sha256Hex(String(data.session?.access_token ?? ""));
      const newRefresh = await sha256Hex(String(data.session?.refresh_token ?? ""));
      const { data: rotated } = await sb
        .from("user_sessions")
        .update({
          access_token_hash: newAccess,
          refresh_token_hash: newRefresh,
          expires_at: sessionExpiresIso(data.session?.expires_at),
          last_used_at: new Date().toISOString(),
        })
        .eq("refresh_token_hash", await sha256Hex(String(rt)))
        .is("revoked_at", null)
        .select("id");
      if (!rotated?.length) {
        // Session non tracee (login anterieur) : on la trace maintenant.
        await sb.from("user_sessions").insert({
          user_id: profile.id,
          pharmacy_id: profile.pharmacy_id ?? pid,
          access_token_hash: newAccess,
          refresh_token_hash: newRefresh,
          device_name: req.headers.get("user-agent")?.slice(0, 120) ?? "App",
          device_type: "refresh",
          expires_at: sessionExpiresIso(data.session?.expires_at),
        });
      }
    } catch (e) {
      console.error("[refresh] session rotate:", String(e));
    }
    const user = await enrichProfile(sb, profile);
    return json({
      data: {
        accessToken: data.session?.access_token,
        refreshToken: data.session?.refresh_token,
        user,
      },
    });
  }

  /* -----------------------------------------------
     PIN — code de verrouillage / deverrouillage en
     session active (un "login PIN" pur est impossible :
     les tokens proviennent de Supabase Auth qui exige
     le mot de passe). PIN : 4-6 chiffres, argon2id.
     ----------------------------------------------- */
  if ((path === "auth/pin" || path === "/auth/pin") && req.method === "PUT") {
    const body = await req.json().catch(() => ({}));
    const pin = String((body as any)?.pin ?? "");
    const userId = await currentUserId(req);
    if (!userId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    if (await sessionLocked(sb, req)) {
      const { data: row } = await sb
        .from("users").select("pin_hash").eq("id", userId).maybeSingle();
      if (row?.pin_hash)
        return json(
          { error: { code: "SESSION_LOCKED", message: "Session verrouillée — déverrouillez avec votre PIN" } },
          423,
        );
    }
    if (!/^\d{4,6}$/.test(pin))
      return json(
        { error: { code: "VALIDATION", message: "PIN : 4 à 6 chiffres" } },
        400,
      );
    try {
      const wasm = await import("https://esm.sh/hash-wasm@4.9.0");
      const salt = crypto.getRandomValues(new Uint8Array(16));
      const encoded = await wasm.argon2id({
        password: pin,
        salt,
        parallelism: 1,
        iterations: 2,
        memorySize: 19456,
        hashLength: 32,
        outputType: "encoded",
      });
      await sb.from("users").update({ pin_hash: encoded }).eq("id", userId);
      return json({ data: { message: "PIN enregistré" } });
    } catch (e) {
      return json(
        { error: { code: "PIN_SET_FAILED", message: String(e) } },
        500,
      );
    }
  }

  if ((path === "auth/pin/verify" || path === "/auth/pin/verify") && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const pin = String((body as any)?.pin ?? "");
    const userId = await currentUserId(req);
    if (!userId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    const { data: u } = await sb
      .from("users")
      .select("pin_hash, locked_until")
      .eq("id", userId)
      .maybeSingle();
    if (!u?.pin_hash)
      return json(
        { error: { code: "PIN_NOT_SET", message: "Aucun PIN enregistré" } },
        400,
      );
    if (u.locked_until && new Date(u.locked_until).getTime() > Date.now())
      return json(
        { error: { code: "ACCOUNT_LOCKED", message: "Compte verrouillé" } },
        423,
      );
    const ok = await verifyArgon2phc(String(u.pin_hash), pin);
    if (!ok) {
      try {
        await registerFailedLogin(sb, userId);
      } catch (e) {
        console.error("[pin] registerFailedLogin:", String(e));
      }
      return json(
        { error: { code: "PIN_INVALID", message: "PIN incorrect" } },
        401,
      );
    }
    try {
      await clearFailedLogin(sb, userId);
    } catch (e) {
      console.error("[pin] clearFailedLogin:", String(e));
    }
    // Deblocage serveur : retire locked_at sur la session courante.
    await updateCurrentSession(sb, req, { locked_at: null });
    return json({ data: { valid: true } });
  }

  /* ===========================================================
     AUTH — switch-user : changement d'employe sur la caisse
     partagee (une seule machine, un employe apres l'autre).
     L'appelant est DEJA connecte (session A active, exempt du
     verrou). La cible s'identifie par IDENTIFIANT (e-mail ou
     username) + PIN propre — jamais par mot de passe partage.
     Le PIN argon2 de la cible est verifie avec le MESME compteur
     d'echecs/lockout que le login. La session de la cible est creee
     par Supabase Auth (generateLink + verifyOtp : le mot de passe
     n'est ni connu ni modifie). La session A n'est PAS revoquee
     (sessions independantes preservees), l'operation est auditee.
     =========================================================== */
  if (path === "auth/switch-user" && req.method === "POST") {
    const callerId = await currentUserId(req);
    if (!callerId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    const body = await req.json().catch(() => ({}));
    const ident = String((body as any)?.identifier ?? "").trim().toLowerCase();
    const pin = String((body as any)?.pin ?? "");
    if (!ident || !pin)
      return json(
        { error: { code: "VALIDATION", message: "identifiant + PIN requis" } },
        400,
      );

    const { data: target } = await sb
      .from("users")
      .select(
        "id, email, username, pharmacy_id, status, pin_hash, locked_until, two_factor_enabled",
      )
      .or(`email.ilike.${ident},username.ilike.${ident}`)
      .maybeSingle();
    // Reponse identique que login pour un identifiant inconnu (pas d'enumeration).
    const invalid = () =>
      json(
        { error: { code: "INVALID_CREDENTIALS", message: "Identifiants invalides" } },
        401,
      );
    if (!target || !target.id) return invalid();
    if (target.pharmacy_id && pid && target.pharmacy_id !== pid)
      return invalid();
    if (target.status === "inactive")
      return json(
        {
          error: {
            code: "ACCOUNT_INACTIVE",
            message: "Compte désactivé — contactez l'administrateur",
          },
        },
        403,
      );
    if (target.locked_until && new Date(target.locked_until).getTime() > Date.now()) {
      const mins = Math.ceil(
        (new Date(target.locked_until).getTime() - Date.now()) / 60000,
      );
      return json(
        {
          error: {
            code: "ACCOUNT_LOCKED",
            message: `Compte verrouillé — réessayez dans ${mins} min`,
          },
        },
        423,
      );
    }
    if (!target.pin_hash)
      return json(
        { error: { code: "PIN_NOT_SET", message: "Aucun PIN enregistré" } },
        400,
      );
    if (target.two_factor_enabled)
      return json(
        {
          error: {
            code: "TWOFA_REQUIRED",
            message: "Compte à double facteur — connexion par mot de passe requise",
          },
        },
        403,
      );

    const ok = await verifyArgon2phc(String(target.pin_hash), pin);
    if (!ok) {
      try {
        await registerFailedLogin(sb, target.id);
      } catch (e) {
        console.error("[switch-user] registerFailedLogin:", String(e));
      }
      return invalid();
    }
    try {
      await clearFailedLogin(sb, target.id);
    } catch (e) {
      console.error("[switch-user] clearFailedLogin:", String(e));
    }

    const email = String(target.email ?? "").trim().toLowerCase();
    if (!email)
      return json(
        { error: { code: "VALIDATION", message: "Compte sans e-mail" } },
        400,
      );

    // Session Supabase Auth pour la cible (magic link = echange de session,
    // le lien lui-meme n'est jamais affiche ni utilise).
    const { data: linkData, error: linkErr } = await sb.auth.admin.generateLink({
      type: "magiclink",
      email,
    });
    const hashedToken = (linkData as any)?.properties?.hashed_token;
    if (linkErr || !hashedToken)
      return json(
        {
          error: {
            code: "SESSION_FAILED",
            message: linkErr?.message ?? "création de session impossible",
          },
        },
        500,
      );
    const { data: otpData, error: otpErr } = await sbAuth.auth.verifyOtp({
      token_hash: String(hashedToken),
      type: "magiclink",
    });
    if (otpErr || !otpData?.session)
      return json(
        {
          error: {
            code: "SESSION_FAILED",
            message: otpErr?.message ?? "session invalide",
          },
        },
        500,
      );

    try {
      await _logAction(sb, pid, {
        action: "user_switched",
        module: "auth",
        entity: "users",
        entityId: String(target.id),
        performedBy: callerId,
        oldValues: { from_user_id: callerId },
        newValues: { to_user_id: target.id, method: "pin" },
        req,
      });
    } catch (e) {
      console.error("[switch-user] audit:", String(e));
    }

    return await finishLogin(sb, req, email, otpData.session, body, pid);
  }

  /* ===========================================================
     AUTH — lock : verrouillage d'ecran apres inactivite.
     Le verrou est maintenant SERVEUR : locked_at est pose sur la
     session, ce qui rejette toutes les routes sauf pin/verify,
     lock et logout (423 SESSION_LOCKED) tant qu'il est actif.
     L'evenement est trace en audit ; un echec d'ecriture est
     signale (audit_failed) sans empecher le verrouillage.
     =========================================================== */
  if ((path === "auth/lock" || path === "/auth/lock") && req.method === "POST") {
    const userId = await currentUserId(req);
    if (!userId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    const lockHash = await bearerHash(req);
    if (lockHash) {
      try {
        await sb
          .from("user_sessions")
          .update({
            last_used_at: new Date().toISOString(),
            locked_at: new Date().toISOString(),
          })
          .eq("access_token_hash", lockHash);
      } catch (e) {
        console.error("[auth/lock] session touch:", String(e));
      }
    }
    let auditFailed = false;
    try {
      await _logAction(sb, pid, {
        action: "session_locked",
        module: "auth",
        entity: "user_sessions",
        entityId: userId,
        performedBy: userId,
        newValues: { reason: "inactivity_lock" },
        req,
      });
    } catch (e) {
      auditFailed = true;
      console.error("[auth/lock] audit:", String(e));
    }
    return json({ data: { locked: true, audit_failed: auditFailed } });
  }

  /* Sessions de l'utilisateur courant (actives, sans jetons). */
  if ((path === "auth/sessions" || path === "/auth/sessions") && req.method === "GET") {
    const userId = await currentUserId(req);
    if (!userId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    const { data } = await sb
      .from("user_sessions")
      .select("id, device_name, device_type, ip_address, created_at, last_used_at, expires_at")
      .eq("user_id", userId)
      .is("revoked_at", null)
      .gt("expires_at", new Date().toISOString())
      .order("last_used_at", { ascending: false });
    return json({ data: data ?? [] });
  }

  const sessPath = path.replace(/^\/+/, "");
  if (sessPath.startsWith("auth/sessions/") && req.method === "DELETE") {
    const id = sessPath.split("/")[2] ?? "";
    const userId = await currentUserId(req);
    if (!userId)
      return json({ error: { code: "UNAUTHORIZED" } }, 401);
    const { data: row } = await sb
      .from("user_sessions")
      .select("id, user_id")
      .eq("id", id)
      .maybeSingle();
    if (!row)
      return json(
        { error: { code: "NOT_FOUND", message: "Session introuvable" } },
        404,
      );
    const { allowed: canManage } = await hasPermission(sb, req, "users:edit");
    if (row.user_id !== userId && !canManage)
      return json({ error: { code: "FORBIDDEN" } }, 403);
    await sb
      .from("user_sessions")
      .update({ revoked_at: new Date().toISOString() })
      .eq("id", id);
    return json({ data: { message: "Session révoquée" } });
  }

  /* Deconnexion : revoque la session courante (le client purge ses tokens). */
  if ((path === "auth/logout" || path === "/auth/logout") && req.method === "POST") {
    const h = await bearerHash(req);
    if (h) {
      await sb
        .from("user_sessions")
        .update({ revoked_at: new Date().toISOString() })
        .eq("access_token_hash", h);
    }
    return json({ data: { message: "Session révoquée" } });
  }

  if (path === "auth/change-password" || path === "/auth/change-password") {
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const body = await req.json().catch(() => ({}));
    const { currentPassword, newPassword } = body as any;
    const userId = await authSubId(req);
    if (!userId)
      return json(
        { error: { code: "UNAUTHORIZED", message: "Session requise" } },
        401,
      );
    /* Les tables applicatives (user_sessions, audit_logs.user_id) sont
       référencées par l'id PROFIL (public.users.id), pas par le sub Auth :
       tous les autres cheminements du fichier utilisent currentUserId(req). */
    const profileId = await currentUserId(req);
    const np = String(newPassword ?? "");
    if (np.length < 8)
      return json(
        {
          error: {
            code: "VALIDATION",
            message: "newPassword requis (min. 8 caractères)",
          },
        },
        400,
      );
    /* Mot de passe ACTUEL exigé puis vérifié auprès de Supabase Auth :
       un jeton volé ne suffit plus pour faire pivoter le secret
       (prompt §2/§9 — le front envoie déjà ce champ). */
    const cur = String(currentPassword ?? "");
    if (!cur)
      return json(
        {
          error: {
            code: "VALIDATION",
            message: "currentPassword requis",
          },
        },
        400,
      );
    const { data: gu, error: gerr } = await sb.auth.admin.getUserById(userId);
    if (gerr || !gu?.user?.email)
      return json(
        { error: { code: "NOT_FOUND", message: "Compte Auth introuvable" } },
        404,
      );
    const { error: verr } = await sbAuth.auth.signInWithPassword({
      email: gu.user.email,
      password: cur,
    });
    if (verr)
      return json(
        {
          error: {
            code: "INVALID_PASSWORD",
            message: "Mot de passe actuel incorrect",
          },
        },
        401,
      );
    const { error } = await sb.auth.admin.updateUserById(userId, {
      password: np,
    });
    if (error)
      return json({ error: { code: "UPDATE_FAILED", message: error.message } }, 400);
    /* Rotation : sessions applicatives (revoked_at) ET sessions de
       rafraîchissement (auth.sessions) révoquées — reconnexion exigée. */
    try {
      await sb
        .from("user_sessions")
        .update({ revoked_at: new Date().toISOString() })
        .eq("user_id", profileId ?? userId)
        .is("revoked_at", null);
    } catch (e) {
      console.error("[change-password] revoke user_sessions:", String(e));
    }
    try {
      const gout = await fetch(
        `${supabaseUrl}/auth/v1/admin/users/${userId}/sessions`,
        {
          method: "DELETE",
          headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` },
        },
      );
      if (!gout.ok)
        console.error("[change-password] deleteSessions HTTP", gout.status);
    } catch (e) {
      console.error("[change-password] deleteSessions:", String(e));
    }
    try {
      await _logAction(sb, pid, {
        action: "user_password_changed",
        module: "auth",
        entity: "users",
        entityId: profileId ?? userId,
        performedBy: profileId ?? userId,
        req,
      });
    } catch (e) {
      return json(
        { error: { code: "AUDIT_FAILED", message: String((e as any)?.message ?? e) } },
        500,
      );
    }
    return json({
      data: { message: "Mot de passe mis à jour — reconnectez-vous" },
    });
  }

  /* ===========================================================
     MEDICATIONS — gestion complète avec audit log
     =========================================================== */
  if (path === "medications" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const { name, dci, laboratory, dosage, form, price_sale, quantity, status } =
      body as any;
    if (!name)
      return json(
        { error: { code: "VALIDATION", message: "nom du médicament requis" } },
        400,
      );
    const dciNorm = String(dci ?? "").trim();
    const priceSale = price_sale != null ? Number(price_sale) : 0;
    const qty = quantity != null ? Number(quantity) : 0;
    if (!Number.isFinite(priceSale) || priceSale < 0 ||
        !Number.isFinite(qty) || qty < 0)
      return json(
        { error: { code: "VALIDATION", message: "prix ou quantité invalide" } },
        400,
      );
    /* Vérifier qu'on ne crée pas un doublon pour cette pharmacie.
       Un DCI vide/absent n'est PAS un doublon (sinon on ne pourrait
       créer plus d'un médicament sans DCI : 409 à tort). */
    if (dciNorm) {
      const { data: existing } = await sb
        .from("medications")
        .select("id")
        .eq("dci", dciNorm)
        .eq("pharmacy_id", pid)
        .maybeSingle();
      if (existing)
        return json(
          { error: { code: "CONFLICT", message: "Ce médicament existe déjŕ pour cette pharmacie" } },
          409,
        );
    }
    const { data: newMed, error: createErr } = await sb
      .from("medications")
      .insert({
        name: String(name).trim(),
        dci: dciNorm || null,
        laboratory: String(laboratory ?? "").trim(),
        dosage: String(dosage ?? "").trim(),
        form: String(form ?? "").trim(),
        price_sale: priceSale,
        current_stock: qty,
        status: status ?? "available",
        pharmacy_id: pid,
      })
      .select()
      .single();
    if (createErr)
      return json(
        { error: { code: "CREATE_FAILED", message: createErr.message } },
        400,
      );
    /* Journaliser la création */
    const uid = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: 'medication_create',
        module: 'medications',
        entity: 'medications',
        entityId: String(newMed.id),
        performedBy: uid,
        newValues: {
          new_stock: Number(quantity ?? 0),
          name: String(name).trim(),
        },
        req,
      });
    } catch (e) {
      return json(
        { error: { code: 'AUDIT_FAILED', message: String((e as any)?.message ?? e) } },
        500,
      );
    }
    return json({ data: newMed }, 201);
  }

  const medMatch = path.match(/^medications\/([0-9a-f-]{36})$/i);
  if (medMatch && req.method === "PUT") {
    const paramId = medMatch[1];
    const body = await req.json().catch(() => ({}));
    const { name, dci, laboratory, dosage, form, price_sale, quantity, status } =
      body as any;
    if (!paramId)
      return json(
        { error: { code: "VALIDATION", message: "identifiant requis" } },
        400,
      );
    /* Vérifier la propriété de la pharmacie */
    const { data: med } = await sb
      .from("medications")
      .select("*")
      .eq("id", paramId)
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!med)
      return json(
        { error: { code: "NOT_FOUND", message: "Médicament introuvable ou autre pharmacie" } },
        404,
      );
    /* Construire les champs à mettre à jour */
    const patch: any = {};
    if (name !== undefined) patch.name = String(name).trim();
    if (dci !== undefined) patch.dci = String(dci ?? "").trim() || null;
    if (laboratory !== undefined) patch.laboratory = String(laboratory ?? "").trim();
    if (dosage !== undefined) patch.dosage = String(dosage ?? "").trim();
    if (form !== undefined) patch.form = String(form ?? "").trim();
    if (price_sale !== undefined) {
      const n = Number(price_sale);
      if (!Number.isFinite(n) || n < 0)
        return json(
          { error: { code: "VALIDATION", message: "prix de vente invalide" } },
          400,
        );
      patch.price_sale = n;
    }
    if (quantity !== undefined) {
      const n = Number(quantity);
      if (!Number.isFinite(n) || n < 0)
        return json(
          { error: { code: "VALIDATION", message: "quantité invalide" } },
          400,
        );
      patch.current_stock = n;
    }
    if (status !== undefined) patch.status = String(status);
    if (Object.keys(patch).length === 0)
      return json(
        { error: { code: "VALIDATION", message: "aucun champ à mettre à jour" } },
        400,
      );
    /* Doublon DCI : interdire de basculer un médicament sur la DCI
       d'un autre médicament de la même pharmacie. */
    if (patch.dci) {
      const { data: dup } = await sb
        .from("medications")
        .select("id")
        .eq("dci", patch.dci)
        .eq("pharmacy_id", pid)
        .neq("id", paramId)
        .maybeSingle();
      if (dup)
        return json(
          { error: { code: "CONFLICT", message: "Ce médicament existe déjŕ pour cette pharmacie" } },
          409,
        );
    }
    const { data: updated, error: updateErr } = await sb
      .from("medications")
      .update(patch)
      .eq("id", paramId)
      .select()
      .single();
    if (updateErr)
      return json(
        { error: { code: "UPDATE_FAILED", message: updateErr.message } },
        400,
      );
    /* Journaliser la modification */
    const uid = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: 'medication_update',
        module: 'medications',
        entity: 'medications',
        entityId: String(paramId),
        performedBy: uid,
        oldValues: {
          name: med.name,
          dci: med.dci,
          laboratory: med.laboratory,
          dosage: med.dosage,
          form: med.form,
          price_sale: med.price_sale,
          status: med.status,
        },
        newValues: patch,
        req,
      });
    } catch (e) {
      return json(
        { error: { code: 'AUDIT_FAILED', message: String((e as any)?.message ?? e) } },
        500,
      );
    }
    return json({ data: updated });
  }

  if (path === "__diag" || path === "/__diag") {
    // DIAG INTERNE — super admin vérifié CÔTÉ SERVEUR uniquement (colonne
    // is_super_admin + compte actif). Avant : gate settings:edit, alors que
    // le commentaire promettait « super admin » — tout titulaire de
    // settings:edit (ex. Pharmacien Administrateur) voyait ventes/paiements/
    // mouvements de stock + schéma, sans filtre pharmacie (prompt §5).
    const diagAuth = await requireSuperAdmin(sb, req);
    if (!diagAuth.allowed) return json({ error: { code: "FORBIDDEN" } }, 403);
    try {
      const r1 = await sb
        .from("users")
        .select("id, email")
        .ilike("email", "admin@pharma.ma")
        .limit(5);
      const r2 = await sb
        .from("users")
        .select("id, email, role_id")
        .eq("email", "admin@pharma.ma")
        .limit(5);
      const r3 = await sb
        .from("roles")
        .select("id, name")
        .limit(3);
      const [saleItems, payments, moves] = await Promise.all([
        sb.from("sale_items").select("id, sale_id, medication_id, quantity").limit(5),
        sb.from("payments").select("id, sale_id, method, amount").limit(5),
        sb.from("stock_movements").select("id, movement_type, reference_id, quantity").limit(5).order("created_at", { ascending: false }),
      ]);
      let schemaInfo: any = {};
      try {
        const sres = await fetch(
          `${supabaseUrl}/rest/v1/?apikey=${serviceKey}`,
          { headers: { Accept: "application/openapi+json", apikey: serviceKey, Authorization: `Bearer ${serviceKey}` } },
        );
        const sjson: any = await sres.json();
        const defs: any = sjson?.definitions ?? {};
        const salesDef = defs?.sales;
        if (salesDef) {
          const sc = salesDef.properties ?? {};
          schemaInfo.sales_properties = Object.fromEntries(
            Object.entries(sc).map(([k, v]: any) => [k, (v as any)?.enum ?? (v as any)?.type ?? "?"]),
          );
          schemaInfo.sales_required = salesDef.required ?? [];
        }
        const prodDef = defs?.sale_items;
        schemaInfo.sale_items_def = prodDef
          ? Object.fromEntries(
              Object.entries(prodDef.properties ?? {}).map(([k, v]: any) => [k, (v as any)?.type ?? "?"]),
            )
          : null;
        schemaInfo.sale_items_required = prodDef?.required ?? [];
        const payDef = defs?.payments;
        schemaInfo.payments_def = payDef
          ? Object.fromEntries(
              Object.entries(payDef.properties ?? {}).map(([k, v]: any) => [k, (v as any)?.type ?? "?"]),
            )
          : null;
        schemaInfo.all_def_keys = Object.keys(defs).slice(0, 80);
      } catch (e: any) {
        schemaInfo.openapi_error = String(e);
      }
      return json({
        diag: {
          ilike: { data: r1.data, error: r1.error?.message ?? null },
          eq: { data: r2.data, error: r2.error?.message ?? null },
          roles: { data: r3.data, error: r3.error?.message ?? null },
          sanity: {
            sale_items: { count: saleItems.data?.length, err: saleItems.error?.message ?? null, sample: saleItems.data?.map((x: any) => ({ sale: x.sale_id, med: x.medication_id, qty: x.quantity })) },
            payments: { count: payments.data?.length, err: payments.error?.message ?? null, sample: payments.data?.map((x: any) => ({ sale: x.sale_id, method: x.method, amount: x.amount })) },
            stock_movements: { count: moves.data?.length, err: moves.error?.message ?? null, sample: moves.data?.map((x: any) => ({ type: x.movement_type, ref: x.reference_id, qty: x.quantity })) },
          },
          schema: schemaInfo,
        },
      });
    } catch (e) {
      return json({ diag: { throw: String(e) } }, 500);
    }
  }

  /* ===========================================================
     DASHBOARD
     =========================================================== */
  if (path === "dashboard/overview" || path === "/dashboard/overview") {
    try {
      const now = new Date();
      const params = new URL(req.url).searchParams;
      const offsetMinRaw = Number(params.get("offsetMin") ?? "0");
      const offsetMin = Number.isFinite(offsetMinRaw)
        ? Math.min(840, Math.max(-720, Math.trunc(offsetMinRaw)))
        : 0;
      /* Heure locale de la pharmacie : now + offsetMin minutes.
         Ainsi startOfDay correspond au minuit LOCAL de la pharmacie,
         identique à la logique de /sales/day. */
      const localNow = new Date(now.getTime() + offsetMin * 60000);
      const startOfDay = new Date(
        Date.UTC(
          localNow.getUTCFullYear(),
          localNow.getUTCMonth(),
          localNow.getUTCDate()
        )
      );
      const startYesterday = new Date(startOfDay);
      startYesterday.setDate(startYesterday.getDate() - 1);
      const startOfMonth = new Date(
        Date.UTC(
          localNow.getUTCFullYear(),
          localNow.getUTCMonth(),
          1
        )
      );
      const startLastMonth = new Date(
        Date.UTC(
          localNow.getUTCFullYear(),
          localNow.getUTCMonth() - 1,
          1
        )
      );
      const iso = (d: Date) => d.toISOString();

      const [
        medsTotal, medsAvailable, medsPara,
        prescMonth, prescPending,
        custTotal, custActive,
        suppTotal, suppActive,
        catCount, labCount,
        balances, lotsAll,
        salesRows, purchasesPending,
        attPresent, camsTotal, camsOnline, camsRec,
        aiRequests, aiSuccess, refRun,
        medsPaged, empTotal,
      ] = await Promise.all([
        sb.from("medications").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
        sb.from("medications").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("status", "available"),
        sb.from("medications").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("status", "available").eq("is_parapharmacie", true),
        sb.from("prescriptions").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).gte("created_at", iso(new Date(now.getTime() - 30 * 86400000))),
        sb.from("prescriptions").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).in("status", ["received", "processing"]),
        sb.from("customers").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
        sb.from("customers").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("status", "active"),
        sb.from("suppliers").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
        sb.from("suppliers").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("status", "active"),
        sb.from("categories").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
        sb.from("laboratories").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
        fetchPaged(sb, "stock_balances", "medication_id, lot_id, quantity, reserved_quantity",
          (q) => q.eq("pharmacy_id", pid)),
        fetchPaged(sb, "lots", "id, expiry_date, cost_price",
          (q) => q.eq("pharmacy_id", pid)),
        fetchPaged(sb, "sales", "id, total, cost_total, created_at, branch_id",
          (q) => q.eq("pharmacy_id", pid).eq("status", "completed").gte("created_at", iso(startLastMonth))),
        sb.from("purchase_orders").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).in("status", ["draft", "sent", "confirmed"]),
        sb.from("attendance").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("date", iso(startOfDay).slice(0, 10)).is("clock_out", null),
        sb.from("cameras").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("is_enabled", true),
        sb.from("cameras").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("is_enabled", true).eq("status", "online"),
        sb.from("cameras").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("is_enabled", true).eq("status", "recording"),
        sb.from("audit_logs").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("module", "ai").gte("created_at", iso(new Date(now.getTime() - 7 * 86400000))),
        sb.from("audit_logs").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid).eq("module", "ai").in("action", ["chat", "insights"]).gte("created_at", iso(new Date(now.getTime() - 7 * 86400000))),
        sb.from("reference_sync_runs").select("status, source, finished_at, started_at, new_count, modified_count, price_changed_count").order("started_at", { ascending: false }).limit(1).maybeSingle(),
        fetchPaged(sb, "medications", "id, reorder_level, price_sale, status, is_parapharmacie, name, dosage",
          (q) => q.eq("pharmacy_id", pid)),
        sb.from("employees").select("id", { count: "exact", head: true }).eq("pharmacy_id", pid),
      ]);

      /* Ventes par periode (comparatifs reels consommes par le frontend). */
      const sales = salesRows as any[];
      const inRange = (s: any, from: Date, to?: Date) => {
        const t = new Date(s.created_at).getTime();
        return t >= from.getTime() && (!to || t < to.getTime());
      };
      const sumOf = (rows: any[]) => rows.reduce((s, r) => s + Number(r.total ?? 0), 0);
      const profitOf = (rows: any[]) =>
        rows.reduce((s, r) => s + Number(r.total ?? 0) - Number(r.cost_total ?? 0), 0);
      const yesterdayRows = sales.filter((s) => inRange(s, startYesterday, startOfDay));
      const todayRows = sales.filter((s) => inRange(s, startOfDay));
      const monthRows = sales.filter((s) => inRange(s, startOfMonth));
      const lastMonthRows = sales.filter((s) => inRange(s, startLastMonth, startOfMonth));

      /* Alertes stock — SEULEMENT les produits RÉELLEMENT stockés.
         FIX : l'ancien code comptait tout médicament sans stock_balances
         (stockOf=0 ≤ reorder_level=0 → vrai) → 4971 "stock bas" pour un
         catalogue de 5000+ références jamais reçues. Désormais :
         - lowStock = produits AVEC une ligne stock_balances dont la
           quantité est ≤ au seuil de réappro.
         - productsInStock = nombre de produits avec stock > 0. */
      const medRows = (medsPaged as any[]).filter((m) => m.status === "available");
      const balRows = balances as any[];
      const stockOf = (medId: string) =>
        balRows.filter((b) => b.medication_id === medId)
          .reduce((s, b) => s + Number(b.quantity ?? 0), 0);
      // Produits ayant AU MOINS une ligne stock_balances (réellement stockés)
      const stockedIds = new Set(balRows.map((b) => b.medication_id));
      const lowStock = medRows.filter(
        (m) => stockedIds.has(m.id) && stockOf(m.id) <= Number(m.reorder_level ?? 0),
      ).length;
      // Nombre de produits avec stock réel > 0
      const productsInStock = new Set(
        balRows.filter((b) => Number(b.quantity ?? 0) > 0).map((b) => b.medication_id)
      ).size;
      const todayStr = iso(startOfDay).slice(0, 10);
      const plus90 = new Date(startOfDay.getTime() + 90 * 86400000);
      const lotById = new Map(lotsAll.map((l: any) => [l.id, l]));
      const qtyByLot = new Map<string, number>();
      for (const b of balRows) {
        if (!b.lot_id) continue;
        qtyByLot.set(b.lot_id, (qtyByLot.get(b.lot_id) ?? 0) + Number(b.quantity ?? 0));
      }
      let expiring = 0;
      let expired = 0;
      for (const [lotId, qty] of qtyByLot) {
        if (qty <= 0) continue;
        const lot = lotById.get(lotId);
        if (!lot?.expiry_date) continue;
        const exp = String(lot.expiry_date).slice(0, 10);
        if (exp < todayStr) expired++;
        else if (exp <= String(plus90.toISOString()).slice(0, 10)) expiring++;
      }

      /* Valeur / cout du stock (price_sale + cout du lot). */
      const medPrice = new Map(
        (medsPaged as any[]).map((m: any) => [m.id, Number(m.price_sale ?? 0)]),
      );
      let stockValue = 0;
      let stockCost = 0;
      let stockUnits = 0;
      for (const b of balRows) {
        const q = Number(b.quantity ?? 0);
        stockValue += q * (medPrice.get(b.medication_id) ?? 0);
        stockCost += q * Number(lotById.get(b.lot_id)?.cost_price ?? 0);
        stockUnits += q;
      }

      /* Parapharmacie : CA sur sale_items (30 j) — filtrage via les
         ventes car sale_items n'a pas de created_at. */
      const paraIds = new Set(
        (medsPaged as any[])
          .filter((m) => m.status === "available" && m.is_parapharmacie)
          .map((m) => m.id),
      );
      const ids30 = sales
        .filter((s) => inRange(s, new Date(now.getTime() - 30 * 86400000)))
        .map((s) => s.id);
      const ids30Set = new Set(ids30);
      const paraItems: any[] = ids30.length
        ? await fetchPaged(sb, "sale_items", "line_total, medication_id, sale_id",
          (q) => q.eq("pharmacy_id", pid).in("sale_id", ids30))
        : [];
      let paraRevenue = 0;
      for (const it of paraItems) {
        if (paraIds.has(it.medication_id) && ids30Set.has(it.sale_id))
          paraRevenue += Number(it.line_total ?? 0);
      }

      /* Top produits 30 j (contrat Node : 5). */
      const recentSaleIds = ids30Set;
      const items30: any[] = ids30.length
        ? await fetchPaged(sb, "sale_items", "medication_id, quantity, line_total, sale_id",
          (q) => q.eq("pharmacy_id", pid).in("sale_id", ids30))
        : [];
      const medNames = new Map(
        (medsPaged as any[]).map((m: any) => [m.id, m]),
      );
      const topMap = new Map<string, { qty: number; rev: number }>();
      for (const it of items30) {
        if (!recentSaleIds.has(it.sale_id)) continue;
        const cur = topMap.get(it.medication_id) ?? { qty: 0, rev: 0 };
        cur.qty += Number(it.quantity ?? 0);
        cur.rev += Number(it.line_total ?? 0);
        topMap.set(it.medication_id, cur);
      }
      const top_products = [...topMap.entries()]
        .map(([id, v]) => ({
          medication_id: id,
          name: medNames.get(id)?.name ?? null,
          dosage: medNames.get(id)?.dosage ?? null,
          qty_sold: v.qty,
          revenue: Number(v.rev.toFixed(2)),
        }))
        .sort((a, b) => b.qty_sold - a.qty_sold)
        .slice(0, 5);

      /* Courbe 30 j (jauges mv_daily_sales absente : agregation JS). */
      const trendMap = new Map<string, { n: number; t: number; p: number }>();
      for (const s of sales) {
        if (!inRange(s, new Date(now.getTime() - 30 * 86400000))) continue;
        const day = String(s.created_at).slice(0, 10);
        const cur = trendMap.get(day) ?? { n: 0, t: 0, p: 0 };
        cur.n += 1;
        cur.t += Number(s.total ?? 0);
        cur.p += Number(s.total ?? 0) - Number(s.cost_total ?? 0);
        trendMap.set(day, cur);
      }
      const sales_trend = [...trendMap.entries()]
        .map(([day, v]) => ({ sale_date: day, nb_sales: v.n, total: Number(v.t.toFixed(2)), profit: Number(v.p.toFixed(2)) }))
        .sort((a, b) => a.sale_date.localeCompare(b.sale_date));

      const revenueToday = sumOf(todayRows);
      const revenueYesterday = sumOf(yesterdayRows);
      const revenueMonth = sumOf(monthRows);
      const revenueLastMonth = sumOf(lastMonthRows);
      const profitMonth = profitOf(monthRows);
      const profitLastMonth = profitOf(lastMonthRows);

      return json({
        data: {
          revenue: {
            revenue_today: revenueToday,
            revenue_yesterday: revenueYesterday,
            revenue_month: revenueMonth,
            revenue_last_month: revenueLastMonth,
            profit_month: profitMonth,
            profit_last_month: profitLastMonth,
            revenue_week: sumOf(
              sales.filter((s) => inRange(s, new Date(now.getTime() - 7 * 86400000))),
            ),
            sales_today: todayRows.length,
            sales_month: monthRows.length,
          },
          alerts: {
            low_stock: lowStock,
            expiring,
            expired,
            pending_orders: purchasesPending.count ?? 0,
            products_in_stock: productsInStock,
          },
          counts: {
            medications: {
              total: medsTotal.count ?? 0,
              available: medsAvailable.count ?? 0,
              parapharmacy: medsPara.count ?? 0,
            },
            prescriptions: {
              month: prescMonth.count ?? 0,
              pending: prescPending.count ?? 0,
            },
            customers: { total: custTotal.count ?? 0, active: custActive.count ?? 0 },
            suppliers: { total: suppTotal.count ?? 0, active: suppActive.count ?? 0 },
          },
          stock: {
            stock_value: Number(stockValue.toFixed(2)),
            stock_cost: Number(stockCost.toFixed(2)),
            stock_units: stockUnits,
          },
          top_products,
          sales_trend,
          goals: { month_target: 0, achieved: revenueMonth },
          pharma_plus: {
            parapharmacy: {
              products: medsPara.count ?? 0,
              revenue_month: Number(paraRevenue.toFixed(2)),
            },
            cameras: {
              total: camsTotal.count ?? 0,
              online: camsOnline.count ?? 0,
              recording: camsRec.count ?? 0,
            },
            pharma_ai: {
              requests_7d: aiRequests.count ?? 0,
              success_7d: aiSuccess.count ?? 0,
            },
            reference: { total: labCount.count ?? 0, last_sync: refRun.data ?? null },
          },
          employees_present: empTotal.count ?? 0,
          categories: catCount.count ?? 0,
        },
      });
    } catch (e) {
      return json({ error: { code: "DASHBOARD_ERROR", message: String(e) } }, 500);
    }
  }

  /* ===========================================================
     AI — CHAT, INSIGHTS, REORDER-PLAN, SALES-ANALYSIS
     =========================================================== */
  if (path === "ai/chat" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const text = (body as any).message ?? (body as any).query ?? "";
    const lower = text.toLowerCase();
    const fmt = (n: unknown) =>
      `${Number(n ?? 0).toLocaleString("fr-FR", { maximumFractionDigits: 2 })} MAD`;
    const detectPeriod = (l: string) => {
      if (/(aujourd|today|du jour)/.test(l)) return 1;
      if (/(semaine|week|7)/.test(l)) return 7;
      if (/(mois|month|30)/.test(l)) return 30;
      if (/(trimestre|quarter|90)/.test(l)) return 90;
      return 30;
    };
    const days = detectPeriod(lower);

    // Helper: list products
    const chatCatalog = async () => {
      const { data } = await sb.from("medications").select("name, price_sale").eq("pharmacy_id", pid).eq("status", "available").order("name").limit(25);
      if (!data?.length) return { reply: "Votre catalogue est vide.", intent: "catalog", data: [] };
      const lines = data.map((r: any) => `• ${r.name} — ${fmt(r.price_sale)}`);
      return { reply: `Catalogue (${data.length} ref) :\n${lines.join("\n")}`, intent: "catalog", data };
    };

    // Product stock lookup
    const matchProduct = async (q: string) => {
      const n = q.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
      const stop = new Set(["combien","avoir","est","sont","il","en","de","du","des","les","dans","niveau","stock","rupture"]);
      const tokens = n.split(/[^a-z0-9]/).filter((t: string) => t.length >= 4 && !stop.has(t));
      if (!tokens.length) return null;
      const { data } = await sb.from("medications").select("id, name").eq("pharmacy_id", pid).eq("status", "available").limit(200);
      if (!data?.length) return null;
      let best: any = null, bestScore = 0;
      for (const r of data) {
        const norm = String(r.name).toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
        if (n.includes(norm)) { if (norm.length > bestScore) { best = r; bestScore = norm.length; } continue; }
        const nameTokens = new Set(norm.split(/[^a-z0-9]/).filter((t: string) => t.length >= 4));
        let score = 0;
        for (const t of nameTokens) if (tokens.includes(t)) score++;
        if (score > bestScore) { best = r; bestScore = score; }
      }
      if (!best) return null;
      const { data: found } = await sb.from("medications").select("name, reorder_level").eq("pharmacy_id", pid).ilike("name", best.name).limit(1);
      const { data: sbData } = await sb.from("stock_balances").select("quantity").eq("pharmacy_id", pid).eq("medication_id", best.id);
      const stock = (sbData ?? []).reduce((s: number, r: any) => s + Number(r.quantity ?? 0), 0);
      const r = found?.[0] ?? best;
      return { reply: `• ${r.name} : ${stock} u. en stock (seuil ${Number(r.reorder_level ?? 0)} u.)`, intent: "stock", data: { ...r, stock } };
    };

    let result: any;
    if (/(bonjour|salut|hello|salam|bonsoir)/.test(lower)) {
      result = { reply: "Bonjour ! Je suis l'assistant PHARMA+. Comment puis-je vous aider ?", intent: "greeting" };
    } else if (/(aide|help|que peux)/.test(lower)) {
      result = { reply: "Je peux analyser vos ventes et votre stock. Essayez : « CA du mois », « plan de réassort », « ruptures de stock », « liste des médicaments », « stock [nom] », « prix [nom] ».", intent: "help" };
    } else if (/(liste.*(médicament|produit|catalogue)|catalogue|tous les médicaments)/i.test(lower)) {
      result = await chatCatalog();
    } else if (/(rupture|stock|inventaire|épuisé)/.test(lower)) {
      const named = await matchProduct(text);
      if (named) { result = named; } else {
        const { data } = await sb.from("stock_balances").select("quantity").eq("pharmacy_id", pid);
        const { data: meds2 } = await sb.from("medications").select("id, reorder_level").eq("pharmacy_id", pid).eq("status", "available");
        let low = 0, out = 0;
        for (const m of (meds2 ?? [])) {
          const stock = (data ?? []).filter((s: any) => s.medication_id === m.id).reduce((a: number, r: any) => a + Number(r.quantity ?? 0), 0);
          if (stock <= 0) out++;
          else if (stock <= Number(m.reorder_level ?? 0)) low++;
        }
        result = { reply: `${low} référence(s) sous seuil, dont ${out} en rupture. Tapez « plan de réassort » pour la liste.`, intent: "stock" };
      }
    } else if (/(réassort|reorder|commander|approvisionn)/.test(lower)) {
      const { data } = await sb.from("medications").select("id, name, reorder_level").eq("pharmacy_id", pid).eq("status", "available");
      const items: any[] = [];
      for (const m of (data ?? [])) {
        const { data: sbData } = await sb.from("stock_balances").select("quantity").eq("pharmacy_id", pid).eq("medication_id", m.id);
        const stock = (sbData ?? []).reduce((a: number, r: any) => a + Number(r.quantity ?? 0), 0);
        if (stock <= Number(m.reorder_level ?? 0)) items.push({ ...m, stock, suggested_qty: Math.max(0, Number(m.reorder_level ?? 0) * 2 - stock) });
      }
      if (!items.length) return json({ data: { reply: "Aucun produit sous seuil. Stock bien tenu !", intent: "reorder" } });
      const top = items.slice(0, 5).map((i: any) => `• ${i.name} : commander ~${i.suggested_qty} u.`);
      const more = items.length > 5 ? `\n… et ${items.length - 5} autre(s).` : "";
      result = { reply: `${items.length} produit(s) à commander :\n${top.join("\n")}${more}`, intent: "reorder", data: { items } };
    } else if (/(prix de|prix du|quel est le prix|combien coûte|combien coute)/.test(lower)) {
      const term = text.replace(/^(quel est|donne moi|donnez moi)?\s*(le\s+)?prix\s+(de|du|des|d')\s*/i, "").replace(/\?/g, "").trim().slice(0, 60);
      if (!term) { result = { reply: "Quel produit recherchez-vous ?", intent: "price" }; }
      else {
        const { data } = await sb.from("medications").select("name, price_sale").eq("pharmacy_id", pid).eq("status", "available").ilike("name", `%${term}%`).limit(3);
        if (!data?.length) { result = { reply: `Aucun produit pour « ${term} ».`, intent: "price" }; }
        else { const lines = data.map((r: any) => `• ${r.name} : ${fmt(r.price_sale)}`); result = { reply: lines.join("\n"), intent: "price", data }; }
      }
    } else if (/(vente|ca\b|chiffre|revenue|panier)/.test(lower)) {
      const d = new Date(); d.setDate(d.getDate() - days);
      const { data } = await sb.from("sales").select("total").eq("pharmacy_id", pid).eq("status", "completed").gte("created_at", d.toISOString());
      const revenue = (data ?? []).reduce((s: number, r: any) => s + Number(r.total ?? 0), 0);
      const nb = data?.length ?? 0;
      const label = days === 1 ? "aujourd'hui" : `${days} derniers jours`;
      const basket = nb > 0 ? ` Panier moyen : ${fmt(revenue / nb)}.` : "";
      result = { reply: `CA ${label} : ${fmt(revenue)} (${nb} vente(s)).${basket}`, intent: "revenue" };
    } else if (/(marge|profit|bénéfice)/.test(lower)) {
      const d = new Date(); d.setDate(d.getDate() - days);
      const { data } = await sb.from("sales").select("total, cost_total").eq("pharmacy_id", pid).eq("status", "completed").gte("created_at", d.toISOString());
      const revenue = (data ?? []).reduce((s: number, r: any) => s + Number(r.total ?? 0), 0);
      const profit = (data ?? []).reduce((s: number, r: any) => s + Number(r.total ?? 0) - Number(r.cost_total ?? 0), 0);
      const pct = revenue > 0 ? ` soit ${Math.round((profit / revenue) * 100)}%` : "";
      result = { reply: `Sur ${days} jours : CA ${fmt(revenue)}, marge ${fmt(profit)}${pct}.`, intent: "margin" };
    } else if (/(top|meilleur|star)/.test(lower)) {
      const { data: items } = await sb.from("sales").select("id").eq("pharmacy_id", pid).eq("status", "completed").gte("created_at", new Date(Date.now() - 30 * 86400000).toISOString());
      result = { reply: `Top produits (30j) : ${items?.length ?? 0} ventes enregistrées.`, intent: "top_products" };
    } else if (/(périm|perim|expir)/.test(lower)) {
      const { data: lots } = await sb.from("lots").select("expiry_date, quantity").eq("pharmacy_id", pid);
      const now2 = new Date();
      const soon = (lots ?? []).filter((l: any) => { const d = new Date(l.expiry_date); return d > now2 && d < new Date(now2.getTime() + 60 * 86400000); });
      result = { reply: `${soon.length} lot(s) expirent dans les 60 prochains jours.`, intent: "expiry" };
    } else if (/(pointe|heure|pic)/.test(lower)) {
      result = { reply: "Analyse des heures de pointe : fonctionnalité en cours de développement.", intent: "peak_hours" };
    } else if (/(débiteur|debiteur|créance|impayé)/.test(lower)) {
      const { data } = await sb.from("customers").select("credit_balance").eq("pharmacy_id", pid);
      const debtors = (data ?? []).filter((c: any) => Number(c.credit_balance ?? 0) > 0);
      const total = debtors.reduce((s: number, c: any) => s + Number(c.credit_balance ?? 0), 0);
      result = { reply: `${debtors.length} client(s) débiteur(s), total ${fmt(total)}.`, intent: "debtors" };
    } else if (/(merci|shokran|thanks)/.test(lower)) {
      result = { reply: "Avec plaisir ! N'hésitez pas pour d'autres questions.", intent: "thanks" };
    } else {
      result = { reply: `Je n'ai pas compris. Essayez : « CA du mois », « plan de réassort », « ruptures de stock », « liste des médicaments ».`, intent: "help" };
    }
    return json({ data: result });
  }

  if (path === "ai/insights" && req.method === "GET") {
    const { data, error } = await sb.rpc("ai_insights", { p_pharmacy: pid });
    if (error) return json({ error: { code: "AI_ERROR", message: error.message } }, 500);
    const d = (data ?? {}) as Record<string, any>;
    return json({
      data: {
        generated_at: new Date().toISOString(),
        reorder_soon: d.reorder_soon ?? [],
        expiring_within_60d: d.expiring_within_60d ?? [],
        no_sales_30d: d.no_sales_30d ?? [],
        top_sellers_30d: d.top_sellers_30d ?? [],
        low_margin_30d: d.low_margin_30d ?? [],
        expired_units: Number(d.expired_units ?? 0),
      },
    });
  }
  if (path === "ai/reorder-plan" && req.method === "GET") {
    const urlAi = new URL(req.url);
    const branchId = urlAi.searchParams.get("branch_id") || null;
    const daysCover = Math.max(1, Number(urlAi.searchParams.get("days_cover") ?? 14) || 14);
    const { data, error } = await sb.rpc("ai_reorder_plan", {
      p_pharmacy: pid, p_branch: branchId, p_days_cover: daysCover,
    });
    if (error) return json({ error: { code: "AI_ERROR", message: error.message } }, 500);
    const rows = (data ?? []) as Record<string, any>[];
    const items = aiSortReorderItems(rows.map((r) => {
      const stock = Number(r.stock ?? 0);
      const velocity = aiDailyVelocity(r.sold_30d, r.sold_60d);
      const cover = aiDaysOfCover(stock, velocity);
      const qty = aiSuggestedQty({
        stock, velocity, daysCoverTarget: daysCover, reorderLevel: r.reorder_level, onOrder: r.on_order,
      });
      const unitCost = Number(r.last_cost ?? r.lot_cost ?? 0) || null;
      return {
        medication_id: r.id,
        name: r.name,
        dci: r.dci,
        barcode: r.barcode_ean13,
        stock,
        reorder_level: Number(r.reorder_level ?? 0),
        sold_30d: Number(r.sold_30d ?? 0),
        daily_velocity: aiRound2(velocity * 1000) / 1000,
        days_of_cover: cover == null ? null : aiRound2(cover),
        on_order: Number(r.on_order ?? 0),
        suggested_qty: qty,
        unit_cost: unitCost == null ? null : aiRound2(unitCost),
        estimated_cost: unitCost == null ? null : aiRound2(unitCost * qty),
        supplier_name: r.supplier_name ?? null,
        priority: aiStockPriority({ stock, coverDays: cover, daysCoverTarget: daysCover }),
      };
    }));
    return json({
      data: {
        generated_at: new Date().toISOString(),
        days_cover_target: daysCover,
        branch_id: branchId,
        items,
        ...aiSummarizeReorder(items),
      },
    });
  }
  if (path === "ai/sales-analysis" && req.method === "GET") {
    const urlSa = new URL(req.url);
    const branchId = urlSa.searchParams.get("branch_id") || null;
    const days = Math.min(365, Math.max(1, Number(urlSa.searchParams.get("days") ?? 30) || 30));
    const { data, error } = await sb.rpc("ai_sales_analysis", {
      p_pharmacy: pid, p_branch: branchId, p_days: days,
    });
    if (error) return json({ error: { code: "AI_ERROR", message: error.message } }, 500);
    const d = (data ?? {}) as Record<string, any>;
    const series = ((d.series ?? []) as Record<string, any>[]).map((r) => ({
      date: new Date(r.day).toISOString().slice(0, 10),
      revenue: Number(r.revenue ?? 0),
      nb_sales: Number(r.nb_sales ?? 0),
      profit: Number(r.profit ?? 0),
    }));
    const cmp = (d.compare ?? {}) as Record<string, any>;
    const revenue = Number(cmp.revenue ?? 0);
    const revenuePrev = Number(cmp.revenue_prev ?? 0);
    const nbSales = Number(cmp.nb_sales ?? 0);
    const nbSalesPrev = Number(cmp.nb_sales_prev ?? 0);
    const profit = Number(cmp.profit ?? 0);
    const cost = Number(cmp.cost ?? 0);
    const forecast = aiWeekdayForecast(series, 7);
    const revenueByDow = ((d.weekdays ?? []) as Record<string, any>[]).map((r) => ({
      dow: Number(r.dow),
      avg_daily_revenue: aiRound2(Number(r.revenue ?? 0) / Math.max(1, days / 7)),
      nb_sales: Number(r.nb_sales ?? 0),
    }));
    return json({
      data: {
        generated_at: new Date().toISOString(),
        window_days: days,
        branch_id: branchId,
        series,
        summary: {
          revenue: aiRound2(revenue),
          revenue_prev: aiRound2(revenuePrev),
          revenue_change_pct: aiPctChange(revenue, revenuePrev),
          nb_sales: nbSales,
          nb_sales_prev: nbSalesPrev,
          sales_change_pct: aiPctChange(nbSales, nbSalesPrev),
          avg_basket: nbSales > 0 ? aiRound2(revenue / nbSales) : 0,
          avg_basket_prev: nbSalesPrev > 0 ? aiRound2(revenuePrev / nbSalesPrev) : 0,
          profit: aiRound2(profit),
          margin_pct: revenue > 0 ? aiRound2(((revenue - cost) / revenue) * 100) : null,
        },
        forecast_7d: forecast,
        top_categories: d.categories ?? [],
        top_products: d.products ?? [],
        peak_hours: ((d.hours ?? []) as Record<string, any>[])
          .map((r) => ({ hour: Number(r.hour), revenue: Number(r.revenue ?? 0), nb_sales: Number(r.nb_sales ?? 0) }))
          .sort((a, b) => b.revenue - a.revenue),
        revenue_by_weekday: revenueByDow,
      },
    });
  }

  /* ===========================================================
     AUDIT LOGS — journal d'activité (Tableau de contrôle → Sécurité)
     =========================================================== */
  if (path === "audit" || path === "/audit") {
    const url = new URL(req.url);
    const limit = Math.min(Number(url.searchParams.get("limit") ?? 50) || 50, 200);
    const { data, error } = await sb
      .from("audit_logs")
      .select(
        "id, action, module, entity, entity_id, created_at, user_id, users(first_name, last_name, email)",
      )
      .eq("pharmacy_id", pid)
      .order("created_at", { ascending: false })
      .limit(limit);
    if (error) return json({ error: { code: "AUDIT_FAILED", message: error.message } }, 400);
    const rows = (data ?? []).map((r: any) => {
      const u = Array.isArray(r.users) ? r.users[0] : r.users;
      return {
        id: r.id,
        action: r.action,
        module: r.module,
        entity: r.entity,
        entity_id: r.entity_id,
        created_at: r.created_at,
        first_name: u?.first_name ?? null,
        last_name: u?.last_name ?? null,
        email: u?.email ?? null,
      };
    });
    return json({ data: rows });
  }

  /* ===========================================================
     SUPPLIERS — gestion complète avec audit log
     =========================================================== */
  if (path === "suppliers" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    // Tous les champs du formulaire sont persistés (contact_name, whatsapp,
    // email, address, payment_terms...) — l'ancienne version ne gardait que
    // name/contact/phone/city et perdait silencieusement le reste.
    const {
      name, contact_name, contact, phone, whatsapp, email,
      address, city, website, payment_terms, notes, status,
    } = body as any;
    if (!name)
      return json(
        { error: { code: "VALIDATION", message: "nom du fournisseur requis" } },
        400,
      );
    const { data: existing } = await sb
      .from("suppliers")
      .select("id")
      .eq("name", String(name).trim())
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (existing)
      return json(
        { error: { code: "CONFLICT", message: "Ce fournisseur existe déja pour cette pharmacie" } },
        409,
      );
    const { data: newSupp, error: createErr } = await sb
      .from("suppliers")
      .insert({
        name: String(name).trim(),
        contact_name: String(contact_name ?? contact ?? "").trim() || null,
        phone: String(phone ?? "").trim() || null,
        whatsapp: String(whatsapp ?? "").trim() || null,
        email: String(email ?? "").trim() || null,
        address: String(address ?? "").trim() || null,
        city: String(city ?? "").trim() || null,
        website: String(website ?? "").trim() || null,
        payment_terms: String(payment_terms ?? "").trim() || null,
        notes: String(notes ?? "").trim() || null,
        status: status ?? "active",
        pharmacy_id: pid,
      })
      .select()
      .single();
    if (createErr)
      return json(
        { error: { code: "CREATE_FAILED", message: createErr.message } },
        400,
      );
    const uid = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: "supplier_create",
        module: "suppliers",
        entity: "suppliers",
        entityId: String(newSupp.id),
        performedBy: uid,
        newValues: {
          name: String(name).trim(),
          contact: String(contact_name ?? contact ?? ""),
          phone: String(phone ?? ""),
        },
        req,
      });
    } catch (e) {
      return json(
        { error: { code: "AUDIT_FAILED", message: String((e as any)?.message ?? e) } },
        500,
      );
    }
    return json({ data: newSupp }, 201);
  }

  const supplierMatch = path.match(/^suppliers\/([0-9a-f-]{36})$/i);
  if (supplierMatch && req.method === "PUT") {
    const paramId = supplierMatch[1];
    const body = await req.json().catch(() => ({}));
    const {
      name, contact_name, contact, phone, whatsapp, email,
      address, city, website, payment_terms, notes, status,
    } = body as any;
    const { data: supp } = await sb
      .from("suppliers")
      .select("*")
      .eq("id", paramId)
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!supp)
      return json(
        { error: { code: "NOT_FOUND", message: "Fournisseur introuvable ou autre pharmacie" } },
        404,
      );
    const patch: any = {};
    if (name !== undefined) patch.name = String(name).trim();
    if (contact_name !== undefined || contact !== undefined) {
      patch.contact_name = String(contact_name ?? contact ?? "").trim() || null;
    }
    if (phone !== undefined) patch.phone = String(phone ?? "").trim() || null;
    if (whatsapp !== undefined) patch.whatsapp = String(whatsapp ?? "").trim() || null;
    if (email !== undefined) patch.email = String(email ?? "").trim() || null;
    if (address !== undefined) patch.address = String(address ?? "").trim() || null;
    if (city !== undefined) patch.city = String(city ?? "").trim() || null;
    if (website !== undefined) patch.website = String(website ?? "").trim() || null;
    if (payment_terms !== undefined) patch.payment_terms = String(payment_terms ?? "").trim() || null;
    if (notes !== undefined) patch.notes = String(notes ?? "").trim() || null;
    if (status !== undefined) patch.status = String(status);
    if (Object.keys(patch).length === 0)
      return json(
        { error: { code: "VALIDATION", message: "aucun champ à mettre à jour" } },
        400,
      );
    const { data: updated, error: updateErr } = await sb
      .from("suppliers")
      .update(patch)
      .eq("id", paramId)
      .select()
      .single();
    if (updateErr)
      return json(
        { error: { code: "UPDATE_FAILED", message: updateErr.message } },
        400,
      );
    const uid = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: "supplier_update",
        module: "suppliers",
        entity: "suppliers",
        entityId: String(paramId),
        performedBy: uid,
        oldValues: {
          name: supp.name,
          contact_name: supp.contact_name,
          phone: supp.phone,
          city: supp.city,
          status: supp.status,
        },
        newValues: patch,
        req,
      });
    } catch (e) {
      return json(
        { error: { code: "AUDIT_FAILED", message: String((e as any)?.message ?? e) } },
        500,
      );
    }
    return json({ data: updated });
  }

  /* ===========================================================
     REFERENCE — categories
     =========================================================== */
  if (path === "reference/categories" || path === "/reference/categories") {
    if (req.method !== "GET")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const permCat = await hasPermission(sb, req, "reference:view");
    if (!permCat.allowed)
      return json(
        { error: { code: "FORBIDDEN", message: "Permission reference:view requise" } },
        403,
      );
    // Table GLOBALE (pas de pharmacy_id) : partagée par toutes les pharmacies.
    const { data, error } = await sb
      .from("reference_categories")
      .select("*")
      .order("sort_order", { ascending: true })
      .order("name_fr", { ascending: true });
    if (error)
      return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
    return json({ data: data ?? [] });
  }
  if (path === "reference/sync" && req.method === "POST") {
    return json({ data: { synced: 0, message: "Sync non disponible côté edge" } });
  }
  /* Etat de la derniere synchronisation de la base de reference
     (contrat backend Node : {last_run, total, updated_at}). */
  if (path === "reference/sync/status" && req.method === "GET") {
    const [runR, totalR] = await Promise.all([
      sb
        .from("reference_sync_runs")
        .select(
          "id, source, started_at, finished_at, status, new_count, modified_count, price_changed_count, status_changed_count, removed_count, notes",
        )
        .order("started_at", { ascending: false })
        .limit(1)
        .maybeSingle(),
      sb
        .from("reference_products")
        .select("id", { count: "exact", head: true }),
    ]);
    if (runR.error)
      return json(
        { error: { code: "QUERY_FAILED", message: runR.error.message } },
        500,
      );
    const last = runR.data ?? null;
    return json({
      data: {
        last_run: last,
        total: totalR.count ?? 0,
        updated_at: last?.finished_at ?? null,
      },
    });
  }

  /* ===========================================================
     BRANCHES — alias for pharmacies (branches = pharmacies)
     =========================================================== */
  if (path === "branches") {
    if (req.method === "GET") {
      const { data: real } = await sb
        .from("branches")
        .select("id, name, city, address, phone, slug")
        .eq("pharmacy_id", pid)
        .limit(50);
      const { data: ph } = await sb
        .from("pharmacies")
        .select("id, name, city, address, phone, slug")
        .eq("id", pid)
        .maybeSingle();
      const rows = [...(real ?? [])];
      if (ph && !rows.some((b: any) => b.id === ph.id)) rows.unshift(ph);
      return json({ data: rows });
    }
    if (req.method === "POST") {
      const body = await req.json().catch(() => ({}));
      const row = { ...(body ?? {}), pharmacy_id: pid };
      const { data: existing } = row.id
        ? await sb
            .from("branches")
            .select("id, name")
            .eq("id", row.id)
            .eq("pharmacy_id", pid)
            .maybeSingle()
        : { data: null };
      if (existing) return json({ data: existing });
      const { data, error } = await sb
        .from("branches")
        .insert(row)
        .select("id, name")
        .maybeSingle();
      if (error)
        return json(
          { error: { code: "INSERT_FAILED", message: error.message } },
          400,
        );
      return json({ data }, 201);
    }
    return await proxyToTable(serviceKey, supabaseUrl, req, "branches", "", pid);
  }

  /* ===========================================================
     PHARMACIES ME
     =========================================================== */
  /* Statistiques globales (portage backend : super admin UNIQUEMENT). */
  if (path === "pharmacies/global-stats" && req.method === "GET") {
    const uid = await currentUserId(req);
    const { data: me } = uid
      ? await sb.from("users").select("is_super_admin").eq("id", uid).maybeSingle()
      : { data: null };
    if (!me?.is_super_admin)
      return json(
        { error: { code: "FORBIDDEN", message: "Super administrateur requis" } },
        403,
      );
    const [phTotal, phActive, lic, usersN, salesN, revR] = await Promise.all([
      sb.from("pharmacies").select("id", { count: "exact", head: true }),
      sb.from("pharmacies").select("id", { count: "exact", head: true }).eq("status", "active"),
      sb.from("licenses").select("id", { count: "exact", head: true }).eq("status", "active").gte("expiry_date", new Date().toISOString().slice(0, 10)),
      sb.from("users").select("id", { count: "exact", head: true }),
      sb.from("sales").select("id", { count: "exact", head: true }).eq("status", "completed"),
      sb.from("sales").select("total").eq("status", "completed"),
    ]);
    const revenue = (revR.data ?? []).reduce(
      (s: number, r: any) => s + Number(r.total ?? 0),
      0,
    );
    return json({
      data: {
        pharmacies: { total: phTotal.count ?? 0, active: phActive.count ?? 0 },
        activeLicenses: lic.count ?? 0,
        users: usersN.count ?? 0,
        sales: salesN.count ?? 0,
        revenue: Number(revenue.toFixed(2)),
      },
    });
  }
  if (path === "pharmacies/me") {
    if (req.method === "PUT") {
      const body = (await req.json().catch(() => ({}))) as any;
      /* WHITELIST (audit Phase 6) : le corps du client partait tel quel
         dans UPDATE pharmacies — un utilisateur pouvait ecrire n'importe
         quelle colonne (status = suspension, slug, created_at...).
         Seul le profil éditable par la pharmacie est autorise :
         identite (id, slug), statut et dates restent hors de portee. */
      const ALLOWED = [
        "name", "legal_name", "logo_url", "icon_url", "banner_url",
        "colors", "address", "city", "phone", "whatsapp", "email",
        "website", "currency", "languages", "default_lang", "timezone",
        "settings",
      ];
      const patch: Record<string, unknown> = {};
      for (const k of ALLOWED)
        if (body?.[k] !== undefined) patch[k] = body[k];
      if (Object.keys(patch).length === 0)
        return json({ data: { message: "Aucun champ modifiable" } });
      const { error } = await sb.from("pharmacies").update(patch).eq("id", pid);
      if (error) return json({ error: { code: "UPDATE_FAILED", message: error.message } }, 400);
      return json({ data: { message: "Pharmacie mise à jour" } });
    }
    const { data } = await sb.from("pharmacies").select("*").eq("id", pid).maybeSingle();
    return json({ data });
  }

  /* ===========================================================
     SUPER-ADMIN — creation de pharmacie + compte administrateur.
     Le portail envoyait admin_email/admin_password/license_type :
     colonnes inexistantes sur `pharmacies` (PostgREST rejetait le
     POST brut du proxy generic). Route custom : pharmacie valide
     + provision du compte admin (Supabase Auth + public.users).
     RBAC : settings:create via la grille globale (super admin OK).
     =========================================================== */
  if (path === "pharmacies" && req.method === "POST") {
    /* SUPER ADMIN UNIQUEMENT (audit Phase 6) : ce point cree un
       locataire complet + un compte Supabase Auth administrateur.
       La grille RBAC exigeait settings:create, permission detenue par le
       role « Pharmacien Administrateur » (5 comptes hors super admin) :
       un pharmacien pouvait donc creer un autre locataire et son
       administrateur — escalade multi-tenant. */
    const saCreate = await requireSuperAdmin(sb, req);
    if (!saCreate.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Création de pharmacie réservée au super administrateur",
          },
        },
        403,
      );
    const b = (await req.json().catch(() => ({}))) as any;
    const name = String(b?.name ?? "").trim();
    const slug = String(b?.slug ?? "").trim().toLowerCase();
    if (!name || !slug)
      return json(
        { error: { code: "VALIDATION", message: "name et slug requis" } },
        400,
      );
    const { data: dupPh } = await sb
      .from("pharmacies")
      .select("id")
      .eq("slug", slug)
      .maybeSingle();
    if (dupPh)
      return json(
        { error: { code: "CONFLICT", message: "slug deja utilise" } },
        409,
      );
    const { data: ph, error: phErr } = await sb
      .from("pharmacies")
      .insert({
        name,
        slug,
        city: b?.city ?? null,
        phone: b?.phone ?? null,
        email: String(b?.admin_email ?? b?.email ?? "").trim() || null,
        status: "active",
      })
      .select()
      .single();
    if (phErr)
      return json(
        { error: { code: "CREATE_FAILED", message: phErr.message } },
        400,
      );

    const adminEmail = String(b?.admin_email ?? "").trim().toLowerCase();
    const adminPass = String(b?.admin_password ?? "");
    let adminUserId: string | null = null;
    let authNote: string | null = null;
    if (adminEmail) {
      let authOk = false;
      if (adminPass) {
        const { error: cErr } = await sb.auth.admin.createUser({
          email: adminEmail,
          password: adminPass,
          email_confirm: true,
          user_metadata: { pharmacy_id: ph.id },
        });
        if (!cErr) authOk = true;
        else if (String(cErr.message).includes("already been registered"))
          authOk = true; // compte Auth existant (relance de test/demo)
        else authNote = cErr.message;
      }
      if (authOk || !adminPass) {
        // public.users : profil applicatif (jamais supprime silencieusement
        // si present — on recupere l'id existant).
        const { data: existing } = await sb
          .from("users")
          .select("id")
          .ilike("email", adminEmail)
          .maybeSingle();
        if (existing?.id) {
          adminUserId = existing.id;
          await sb
            .from("users")
            .update({ pharmacy_id: ph.id })
            .eq("id", existing.id);
        } else {
          const { data: role } = await sb
            .from("roles")
            .select("id")
            .eq("name", "Pharmacien Administrateur")
            .maybeSingle();
          const { data: urow, error: uErr } = await sb
            .from("users")
            .insert({
              email: adminEmail,
              first_name: "Admin",
              last_name: name,
              pharmacy_id: ph.id,
              role_id: role?.id ?? null,
              password_hash: "supabase-auth",
            })
            .select("id")
            .maybeSingle();
          if (!uErr) adminUserId = urow?.id ?? null;
          else authNote = authNote ?? uErr.message;
        }
      }
    }

    const uidCreator = await currentUserId(req);
    try {
      await _logAction(sb, String(ph.id), {
        action: "pharmacy_create",
        module: "settings",
        entity: "pharmacies",
        entityId: String(ph.id),
        performedBy: uidCreator,
        newValues: { name, slug, admin_email: adminEmail || null },
        req,
      });
    } catch (e) {
      console.error("[pharmacies] audit:", String(e));
    }
    return json(
      {
        data: {
          ...ph,
          admin_user_id: adminUserId,
          ...(authNote ? { admin_note: authNote } : {}),
        },
      },
      201,
    );
  }

  /* ==== SUPER-ADMIN : statistiques d'une pharmacie (portage Node) ==== */
  const mPhStats = path.match(/^pharmacies\/([0-9a-f-]{36})\/stats$/i);
  if (mPhStats && req.method === "GET") {
    const uid = await currentUserId(req);
    const { data: me } = uid
      ? await sb.from("users").select("is_super_admin").eq("id", uid).maybeSingle()
      : { data: null };
    if (!me?.is_super_admin)
      return json({ error: { code: "FORBIDDEN", message: "Super administrateur requis" } }, 403);
    const target = mPhStats[1];
    const [usersN, salesN, revR, lic] = await Promise.all([
      sb.from("users").select("id", { count: "exact", head: true }).eq("pharmacy_id", target),
      sb.from("sales").select("id", { count: "exact", head: true }).eq("pharmacy_id", target).eq("status", "completed"),
      sb.from("sales").select("total").eq("pharmacy_id", target).eq("status", "completed"),
      sb.from("licenses").select("type, status, expiry_date").eq("pharmacy_id", target).maybeSingle(),
    ]);
    const revenue = (revR.data ?? []).reduce((s: number, r: any) => s + Number(r.total ?? 0), 0);
    return json({
      data: {
        users: usersN.count ?? 0,
        sales: salesN.count ?? 0,
        revenue: Number(revenue.toFixed(2)),
        license: lic.data ?? null,
      },
    });
  }
  /* ==== SUPER-ADMIN : cycle de vie des pharmacies (étape 2 — mission
     Super Admin SaaS). Opérations DISTINCTES, protégées et auditées :
       POST /pharmacies/:id/status  { status: 'active' | 'suspended' }
       POST /pharmacies/:id/archive   (archivage restaurable)
       POST /pharmacies/:id/restore   (restauration d'un compte archivé)
       POST /pharmacies/:id/delete    { confirmText } (suppression
                                       définitive protégée + auditée)
     Voir pharmacyLifecycle (machine à états saas.ts + révocation des
     sessions + audit_logs). L'ancien statut 'deleted' accepté par /status
     est désormais refusé ici : la suppression passe exclusivement par la
     route protégée /delete (double contrôle par saisie du nom/slug). */
  const mPhStatus = path.match(/^pharmacies\/([0-9a-f-]{36})\/status$/i);
  if (mPhStatus && req.method === "POST") {
    const body = (await req.json().catch(() => ({}))) as any;
    return pharmacyLifecycle(sb, req, mPhStatus[1], "status", body ?? {});
  }
  const mPhArchive = path.match(/^pharmacies\/([0-9a-f-]{36})\/archive$/i);
  if (mPhArchive && req.method === "POST") {
    return pharmacyLifecycle(sb, req, mPhArchive[1], "archive", {});
  }
  const mPhRestore = path.match(/^pharmacies\/([0-9a-f-]{36})\/restore$/i);
  if (mPhRestore && req.method === "POST") {
    return pharmacyLifecycle(sb, req, mPhRestore[1], "restore", {});
  }
  const mPhDelete = path.match(/^pharmacies\/([0-9a-f-]{36})\/delete$/i);
  if (mPhDelete && req.method === "POST") {
    const body = (await req.json().catch(() => ({}))) as any;
    return pharmacyLifecycle(sb, req, mPhDelete[1], "delete", body ?? {});
  }

  /* ==== SUPER-ADMIN : historique administratif d'une pharmacie
     (audit_logs, paginé) — fiche complète du module Pharmacies ==== */
  const mPhActivity = path.match(/^pharmacies\/([0-9a-f-]{36})\/activity$/i);
  if (mPhActivity && req.method === "GET") {
    const saAct = await requireSuperAdmin(sb, req);
    if (!saAct.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Accès réservé au super administrateur",
          },
        },
        403,
      );
    const target = mPhActivity[1];
    const qs = new URL(req.url).searchParams;
    const page = Math.max(1, parseInt(qs.get("page") ?? "1", 10) || 1);
    const limit = Math.min(
      100,
      Math.max(1, parseInt(qs.get("limit") ?? "20", 10) || 20),
    );
    const { data, error, count } = await sb
      .from("audit_logs")
      .select(
        "id, action, module, entity, entity_id, old_values, new_values, ip_address, device, created_at, user_id",
        { count: "exact" },
      )
      .eq("pharmacy_id", target)
      .order("created_at", { ascending: false })
      .range((page - 1) * limit, page * limit - 1);
    if (error)
      return json(
        { error: { code: "QUERY_FAILED", message: error.message } },
        500,
      );
    return json({
      data: data ?? [],
      meta: { total: count ?? 0, page, limit },
    });
  }

  /* ==== CAMERAS : démarrer / arrêter un enregistrement ==== */
  const mCam = path.match(/^cameras\/([0-9a-f-]{36})\/recordings\/(start|stop)$/i);
  if (mCam && req.method === "POST") {
    const cameraId = mCam[1];
    const action = mCam[2];
    // Table cameras : la colonne est `status` ('recording' | 'online' | ...).
    const { data: cam, error: cErr } = await sb.from("cameras")
      .update({ status: action === "start" ? "recording" : "online", updated_at: new Date().toISOString() })
      .eq("id", cameraId).eq("pharmacy_id", pid).select().maybeSingle();
    if (cErr) return json({ error: { message: cErr.message } }, 400);
    if (!cam) return json({ error: { code: "NOT_FOUND", message: "Caméra introuvable" } }, 404);
    return json({ data: cam });
  }

  /* ===========================================================
     STOCK ALERTS
     =========================================================== */
  if (path === "stock/alerts") {
    const { data: meds } = await sb.from("medications").select("id, name, reorder_level, min_stock").eq("pharmacy_id", pid).eq("status", "available");
    const { data: balances } = await sb.from("stock_balances").select("medication_id, quantity").eq("pharmacy_id", pid);
    const alerts = (meds ?? [])
      .map((m: any) => {
        const stock = (balances ?? []).filter((b: any) => b.medication_id === m.id).reduce((s: number, r: any) => s + Number(r.quantity ?? 0), 0);
        return { ...m, current_stock: stock, is_low: stock <= Number(m.reorder_level ?? 0), is_out: stock <= 0 };
      })
      .filter((a: any) => a.is_low);
    return json({ data: alerts });
  }

  /* stock/write-off est traite avec stock/adjustments (contrat unique). */

  /* ===========================================================
     STOCK — ADJUSTMENTS & WRITE-OFF (contrat unique)

     Frontend : POST { branchId, items:[{medication_id,
                  new_quantity}] }            vers /stock/adjustments
                  { branchId, items:[{medication_id, quantity,
                  reason, expired}] }        vers /stock/write-off
     Base     : stock_movements.branch_id NOT NULL ; movement_type
                limite a la CHECK (pas de entry/exit/correction).
     Traitement : RPC public.fn_stock_adjust (migration
                20261009130000) — atomique, idempotent, perimetre
                par la branche. Repli par article si la RPC n'est
                pas encore appliquee (codes 42883 / "does not
                exist").
     =========================================================== */
  if (
    (path === "stock/adjustments" || path === "stock/write-off") &&
    req.method === "POST"
  ) {
    const isWriteOff = path === "stock/write-off";
    const body = (await req.json().catch(() => ({}))) as Record<string, any>;
    const rawBranch = body?.branchId ?? body?.branch_id ?? null;
    const branchId = UUID_RE.test(String(rawBranch ?? ""))
      ? String(rawBranch)
      : null;
    if (!branchId)
      return json(
        { error: { code: "VALIDATION", message: "branchId requis (uuid)" } },
        400,
      );

    const inputItems: any[] =
      Array.isArray(body?.items) && body.items.length ? body.items : [body];
    if (inputItems.length > 200)
      return json(
        { error: { code: "VALIDATION", message: "items: 200 lignes maximum" } },
        400,
      );

    const userId = await currentUserId(req);
    const reason =
      String(
        isWriteOff
          ? inputItems.map((i: any) => i?.reason).find((r: any) => r) ?? ""
          : body?.reason ?? "",
      ).trim() || null;

    const LEGACY_INCOMING = new Set(["entry", "inventory_in"]);
    const LEGACY_TYPES = new Set([
      "entry",
      "exit",
      "correction",
      "inventory_in",
      "inventory_out",
    ]);

    /* --- Normalisation : items[{medication_id, new_quantity|quantity}] --- */
    const normalized: any[] = [];
    for (const raw of inputItems) {
      const medId = String(raw?.medication_id ?? "");
      if (!UUID_RE.test(medId))
        return json(
          {
            error: {
              code: "VALIDATION",
              message: "medication_id requis et doit etre un UUID",
            },
          },
          400,
        );
      const lotId = UUID_RE.test(String(raw?.lot_id ?? ""))
        ? String(raw?.lot_id)
        : null;

      if (isWriteOff) {
        const q = Number(raw?.quantity);
        if (!Number.isFinite(q) || q <= 0)
          return json(
            {
              error: {
                code: "VALIDATION",
                message: "quantity doit etre un nombre strictement positif",
              },
            },
            400,
          );
        normalized.push({
          medication_id: medId,
          quantity: q,
          expired: !!raw?.expired,
          lot_id: lotId,
        });
      } else if (raw?.new_quantity !== undefined && raw?.new_quantity !== null) {
        const t = Number(raw.new_quantity);
        if (!Number.isFinite(t) || t < 0)
          return json(
            {
              error: {
                code: "VALIDATION",
                message: "new_quantity doit etre un nombre positif",
              },
            },
            400,
          );
        normalized.push({ medication_id: medId, new_quantity: t, lot_id: lotId });
      } else {
        /* Corps legacy : quantite signee + movement_type ; on le
           convertit en cible (delta applique par la base). */
        const q = Number(raw?.quantity);
        if (!Number.isFinite(q) || q === 0)
          return json(
            {
              error: {
                code: "VALIDATION",
                message: "quantity doit etre un nombre non nul",
              },
            },
            400,
          );
        const legacyType = String(raw?.movement_type ?? "correction");
        if (!LEGACY_TYPES.has(legacyType))
          return json(
            {
              error: {
                code: "VALIDATION",
                message:
                  "movement_type invalide. Types acceptes: " +
                  [...LEGACY_TYPES].join(", ") +
                  " (entry/exit/correction sont convertis en inventory_in/out)",
              },
            },
            400,
          );
        const delta = LEGACY_INCOMING.has(legacyType)
          ? Math.abs(q)
          : -Math.abs(q);
        const { data: bals } = await sb
          .from("stock_balances")
          .select("quantity")
          .eq("pharmacy_id", pid)
          .eq("branch_id", branchId)
          .eq("medication_id", medId)
          .is("lot_id", null);
        const current = (bals ?? []).reduce(
          (s: number, b: any) => s + Number(b.quantity ?? 0),
          0,
        );
        normalized.push({
          medication_id: medId,
          new_quantity: Math.max(0, current + delta),
          lot_id: lotId,
        });
      }
    }

    /* --- Codes Postgres -> reponses HTTP --- */
    const mapStockErr = (e: any) => {
      const msg = String(e?.message ?? e ?? "");
      const code = String(e?.code ?? "");
      if (code === "42501" || /pharmacy scope violation/i.test(msg))
        return json(
          {
            error: {
              code: "SCOPE_DENIED",
              message: "Vous ne pouvez pas modifier cette branche",
            },
          },
          403,
        );
      if (code === "P0002" || /introuvable/i.test(msg))
        return json({ error: { code: "NOT_FOUND", message: msg } }, 404);
      if (code === "22023" || /requis|invalide/i.test(msg))
        return json({ error: { code: "VALIDATION", message: msg } }, 400);
      if (/Stock insuffisant|stock negatif/i.test(msg))
        return json({ error: { code: "STOCK_NEGATIVE", message: msg } }, 409);
      return json({ error: { code: "ADJUSTMENT_FAILED", message: msg } }, 400);
    };

    const idempotencyKey = crypto.randomUUID();

    /* --- Voie principale : RPC atomique + idempotente --- */
    const { data: rpcData, error: rpcErr } = await sb.rpc("fn_stock_adjust", {
      p_branch_id: branchId,
      p_items: normalized,
      p_reason: reason,
      p_idempotency_key: idempotencyKey,
      p_user_id: userId,
    });

    const rpcMissing =
      !!rpcErr &&
      (String(rpcErr.code) === "42883" ||
        /fn_stock_adjust[\s\S]{0,80}(does not exist|inexistante)/i.test(
          String(rpcErr.message ?? ""),
        ));

    if (rpcErr && !rpcMissing) return mapStockErr(rpcErr);

    let result: any;

    if (rpcMissing) {
      /* Repli : la migration n'est pas encore appliquee. Meme
         contrat, un mouvement par article (non atomique). */
      const movements: any[] = [];
      let skipped = 0;
      for (const it of normalized) {
        const { data: med } = await sb
          .from("medications")
          .select("id")
          .eq("id", it.medication_id)
          .eq("pharmacy_id", pid)
          .maybeSingle();
        if (!med)
          return json(
            {
              error: {
                code: "NOT_FOUND",
                message: `Medicament ${it.medication_id} introuvable ou autre pharmacie`,
              },
            },
            404,
          );
        let delta: number;
        let mType: string;
        if (it.quantity !== undefined) {
          delta = -Math.abs(it.quantity);
          mType = it.expired ? "expiry_loss" : "write_off";
        } else {
          const { data: bals } = await sb
            .from("stock_balances")
            .select("quantity")
            .eq("pharmacy_id", pid)
            .eq("branch_id", branchId)
            .eq("medication_id", it.medication_id)
            .is("lot_id", null);
          const current = (bals ?? []).reduce(
            (s: number, b: any) => s + Number(b.quantity ?? 0),
            0,
          );
          delta = Number(it.new_quantity) - current;
          if (delta === 0) {
            skipped++;
            continue;
          }
          mType = delta > 0 ? "inventory_in" : "inventory_out";
        }
        const { data: mv, error: movErr } = await sb
          .from("stock_movements")
          .insert({
            pharmacy_id: pid,
            branch_id: branchId,
            medication_id: it.medication_id,
            lot_id: it.lot_id,
            movement_type: mType,
            quantity: delta,
            unit_cost: 0,
            reference_type: "stock_adjust",
            reference_id: null,
            notes: reason,
            user_id: userId,
          })
          .select()
          .single();
        if (movErr) return mapStockErr(movErr);
        movements.push(mv);
      }
      result = {
        applied: movements.length,
        skipped,
        duplicate: false,
        branch_id: branchId,
        movements,
      };
    } else {
      result = rpcData;
    }

    try {
      await _logAction(sb, pid, {
        action: isWriteOff ? "stock_write_off" : "stock_adjustment",
        module: "stock",
        entity: "stock_movements",
        entityId: String(result?.movements?.[0]?.id ?? branchId),
        performedBy: userId,
        newValues: {
          branch_id: branchId,
          mode: isWriteOff ? "write_off" : "adjustment",
          applied: result?.applied ?? 0,
          skipped: result?.skipped ?? 0,
          duplicate: !!result?.duplicate,
          movements: result?.movements ?? [],
          reason,
        },
        req,
      });
    } catch (e) {
      return json(
        {
          error: {
            code: "AUDIT_FAILED",
            message: String((e as any)?.message ?? e),
          },
        },
        500,
      );
    }

    return json({ data: result }, 201);
  }

  /* ===========================================================
     USERS — reset-password
     =========================================================== */
  /* USERS — POST /users/:id/reset-password (admin réinitialise le mot de
     passe d'un autre utilisateur). Nécessite users:edit. newPassword EST
     requis (min. 8 caractères) : aucun mot de passe défaut n'est appliqué.
     Action auditable (user_password_reset). */
    if (/^users\/[^/]+\/reset-password$/.test(path) && req.method === "POST") {
    const perm = await hasPermission(sb, req, "users:edit");
    if (!perm.allowed) return json({ error: { code: "FORBIDDEN", message: "Permission users:edit requise" } }, 403);
    const targetUserId = path.split("/")[1];
    if (!UUID_RE.test(targetUserId))
      return json({ error: { code: "VALIDATION", message: "id utilisateur invalide" } }, 400);
    const scopeDenied = await assertUserInScope(sb, req, pid, targetUserId);
    if (scopeDenied) return scopeDenied;
    const body = await req.json().catch(() => ({}));
    const newPassword = String((body as any)?.newPassword ?? "");
    if (newPassword.length < 8)
      return json({ error: { code: "VALIDATION", message: "newPassword requis (min. 8 caractères)" } }, 400);
    /* La cible (front : liste Paramètres / Gestion des utilisateurs) est
       l'id PROFIL public.users, or Supabase Auth attend le sub
       auth.users.id : sans resolution, updateUserById repond "User not found"
       (rapporte en production). Resolution par email, meme mapprovisionnement
       que auth/provision — sans elle, aucun reset de compte ancien ne peut
       reussir. */
    const { data: targetProfile, error: tpErr } = await sb
      .from("users")
      .select("id, email")
      .eq("id", targetUserId)
      .maybeSingle();
    if (tpErr)
      return json({ error: { code: "RESET_FAILED", message: tpErr.message } }, 400);
    if (!targetProfile?.email)
      return json({ error: { code: "NOT_FOUND", message: "Utilisateur absent de public.users" } }, 404);
    const targetEmail = String(targetProfile.email).toLowerCase();
    const { data: authList, error: listErr } = await sb.auth.admin.listUsers({
      page: 1,
      perPage: 1000,
    });
    if (listErr)
      return json({ error: { code: "RESET_FAILED", message: listErr.message } }, 400);
    const authId = (authList?.users ?? [])
      .find((x: any) => String(x.email ?? "").toLowerCase() === targetEmail)?.id ?? null;
    if (!authId)
      return json({ error: { code: "NOT_FOUND", message: "Compte Auth introuvable pour cet utilisateur" } }, 404);
    const { error } = await sb.auth.admin.updateUserById(authId, { password: newPassword });
    if (error) return json({ error: { code: "RESET_FAILED", message: error.message } }, 400);
    /* Rotation : sessions applicatives (id profil) ET sessions Auth de la
       cible revoquees — la nouvelle valeur s'impose des la reconnexion. */
    try {
      await sb
        .from("user_sessions")
        .update({ revoked_at: new Date().toISOString() })
        .eq("user_id", targetUserId)
        .is("revoked_at", null);
    } catch (e) {
      console.error("[reset-password] revoke user_sessions:", String(e));
    }
    try {
      const gout = await fetch(
        `${supabaseUrl}/auth/v1/admin/users/${authId}/sessions`,
        {
          method: "DELETE",
          headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` },
        },
      );
      if (!gout.ok)
        console.error("[reset-password] deleteSessions HTTP", gout.status);
    } catch (e) {
      console.error("[reset-password] deleteSessions:", String(e));
    }
    const callerId = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: "user_password_reset",
        module: "auth",
        entity: "users",
        entityId: targetUserId,
        performedBy: callerId,
        req,
      });
    } catch (e) {
      return json({ error: { code: "AUDIT_FAILED", message: String(e) } }, 500);
    }
    return json({ data: { message: "Mot de passe réinitialisé" } });
  }

  /* ===========================================================
     USERS — PUT /users/:id/pin (admin définit le PIN d'un autre
     utilisateur). Nécessite users:edit. PIN 4-6 chiffres argon2id.
     =========================================================== */
  if (/^users\/[^/]+\/pin$/.test(path) && req.method === "PUT") {
    const perm = await hasPermission(sb, req, "users:edit");
    if (!perm.allowed) return json({ error: { code: "FORBIDDEN", message: "Permission users:edit requise" } }, 403);
    const targetUserId = path.split("/")[1];
    const scopeDeniedPutPin = await assertUserInScope(sb, req, pid, targetUserId);
    if (scopeDeniedPutPin) return scopeDeniedPutPin;
    const body = await req.json().catch(() => ({}));
    const pin = String((body as any)?.pin ?? "");
    if (!/^\d{4,6}$/.test(pin))
      return json({ error: { code: "VALIDATION", message: "PIN : 4 à 6 chiffres" } }, 400);
    try {
      const wasm = await import("https://esm.sh/hash-wasm@4.9.0");
      const salt = crypto.getRandomValues(new Uint8Array(16));
      const encoded = await wasm.argon2id({
        password: pin,
        salt,
        parallelism: 1,
        iterations: 2,
        memorySize: 19456,
        hashLength: 32,
        outputType: "encoded",
      });
      const { error } = await sb.from("users").update({ pin_hash: encoded }).eq("id", targetUserId);
      if (error) return json({ error: { code: "PIN_SET_FAILED", message: error.message } }, 400);
      const callerId = await currentUserId(req);
      try {
        await _logAction(sb, pid, {
          action: "user_pin_set",
          module: "auth",
          entity: "users",
          entityId: targetUserId,
          performedBy: callerId,
          req,
        });
      } catch (e) {
        return json(
          { error: { code: "AUDIT_FAILED", message: String(e) } },
          500,
        );
      }
      return json({ data: { message: "PIN défini pour l'utilisateur" } });
    } catch (e) {
      return json({ error: { code: "PIN_SET_FAILED", message: String(e) } }, 500);
    }
  }

  /* USERS — DELETE /users/:id/pin (désactive le PIN : pin_hash = null).
     users:edit requis. Ne supprime ni le compte ni les historiques. */
  if (/^users\/[^/]+\/pin$/.test(path) && req.method === "DELETE") {
    const perm = await hasPermission(sb, req, "users:edit");
    if (!perm.allowed) return json({ error: { code: "FORBIDDEN", message: "Permission users:edit requise" } }, 403);
    const targetUserId = path.split("/")[1];
    const scopeDeniedDelPin = await assertUserInScope(sb, req, pid, targetUserId);
    if (scopeDeniedDelPin) return scopeDeniedDelPin;
    const { error } = await sb.from("users").update({ pin_hash: null }).eq("id", targetUserId);
    if (error) return json({ error: { code: "PIN_CLEAR_FAILED", message: error.message } }, 400);
    const callerId = await currentUserId(req);
    try {
      await _logAction(sb, pid, {
        action: "user_pin_cleared",
        module: "auth",
        entity: "users",
        entityId: targetUserId,
        performedBy: callerId,
        req,
      });
    } catch (e) {
      return json(
        { error: { code: "AUDIT_FAILED", message: String(e) } },
        500,
      );
    }
    return json({ data: { message: "PIN désactivé pour l'utilisateur" } });
  }

  /* ===========================================================
     BACKUPS — artefact réel (pg_dump chiffré AES-256-GCM).
     POST /backups/:id/artifact — téléversement binaire (worker)
       backend/scripts/backup_worker.mjs : pg_dump → SHA-256 →
       chiffrement → cet endpoint (bucket Storage `backups`).
     GET  /backups/:id/artifact — téléchargement (vérification,
       restauration manuelle après déschiffrement local).
     Le body binaire porte les octets chiffrés ; le SHA-256 (avant
     chiffrement) voyage en en-tête x-checksum.
     =========================================================== */
  const bkMatch = path.match(/^\/?backups\/([0-9a-f-]{36})\/artifact$/i);
  if (bkMatch && (req.method === "POST" || req.method === "GET")) {
    const backupId = bkMatch[1].toLowerCase();
    const action = req.method === "POST" ? "backups:create" : "backups:view";
    const perm = await hasPermission(sb, req, action);
    if (!perm.allowed)
      return json(
        { error: { code: "FORBIDDEN", message: `Permission ${action} requise` } },
        403,
      );
    const pid = await pharmacyId(req);
    const { data: job } = await sb
      .from("backups")
      .select("id, pharmacy_id, status, file_url, checksum")
      .eq("id", backupId)
      .maybeSingle();
    // Cloisonnement pharmacie : ni liste, ni 403 différentiel (pas d'énumération).
    if (!job || job.pharmacy_id !== pid)
      return json(
        { error: { code: "NOT_FOUND", message: "Sauvegarde introuvable" } },
        404,
      );
    const BUCKET = "backups";
    const objPath = `${pid}/${backupId}.dump.enc`;

    if (req.method === "POST") {
      const checksum = String(req.headers.get("x-checksum") ?? "").toLowerCase();
      if (!/^[a-f0-9]{64}$/.test(checksum))
        return json(
          { error: { code: "VALIDATION", message: "x-checksum SHA-256 (64 hex) requis" } },
          400,
        );
      const buf = new Uint8Array(await req.arrayBuffer());
      if (buf.byteLength === 0)
        return json({ error: { code: "VALIDATION", message: "Corps vide" } }, 400);
      if (buf.byteLength > 64 * 1024 * 1024)
        return json({ error: { code: "VALIDATION", message: "Artefact > 64 Mo" } }, 413);
      try {
        await sb.storage.createBucket(BUCKET, { public: false });
      } catch (_) {
        /* bucket déjà présent */
      }
      const up = await sb.storage
        .from(BUCKET)
        .upload(objPath, buf, { contentType: "application/octet-stream", upsert: true });
      if (up.error) {
        await sb
          .from("backups")
          .update({ status: "failed", error: `storage: ${up.error.message}` })
          .eq("id", backupId);
        return json(
          { error: { code: "STORAGE_UPLOAD", message: up.error.message } },
          502,
        );
      }
      const { data: upd, error: rowErr } = await sb
        .from("backups")
        .update({
          status: "completed",
          file_url: `${BUCKET}/${objPath}`,
          checksum,
          size_bytes: buf.byteLength,
          encrypted: true,
          completed_at: new Date().toISOString(),
          error: null,
        })
        .eq("id", backupId)
        .select("id, status, file_url, checksum, size_bytes, completed_at")
        .single();
      if (rowErr)
        return json({ error: { code: "DB", message: rowErr.message } }, 500);
      return json({ data: upd }, 201);
    }

    // GET — téléchargement de l'artefact chiffré.
    if (!job.file_url)
      return json(
        { error: { code: "NOT_READY", message: "Aucun artefact pour cette sauvegarde" } },
        409,
      );
    const dl = await sb.storage
      .from(BUCKET)
      .download(String(job.file_url).replace(/^backups\//, ""));
    if (dl.error || !dl.data)
      return json(
        { error: { code: "STORAGE_DOWNLOAD", message: dl.error?.message ?? "introuvable" } },
        404,
      );
    return new Response(dl.data, {
      status: 200,
      headers: {
        "content-type": "application/octet-stream",
        "content-length": String(dl.data.size),
        "x-checksum": String(job.checksum ?? ""),
        "content-disposition": `attachment; filename="${backupId}.dump.enc"`,
        "access-control-expose-headers": "x-checksum, content-disposition",
      },
    });
  }

  /* ===========================================================
     NOTIFICATIONS — read, read-all
     =========================================================== */
  if (/^notifications\/[^/]+\/read$/.test(path) && req.method === "POST") {
    const nId = path.split("/")[1];
    const { error } = await sb.from("notifications").update({ is_read: true }).eq("id", nId);
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data: { success: true } });
  }
  if (path === "notifications/read-all" && req.method === "POST") {
    await sb.from("notifications").update({ is_read: true }).eq("pharmacy_id", pid).eq("is_read", false);
    return json({ data: { success: true } });
  }

  /* ===========================================================
     EMPLOYEES SUMMARY
     =========================================================== */
  if (path === "employees/summary") {
    const { data } = await sb.from("employees").select("id, status, department").eq("pharmacy_id", pid);
    const total = data?.length ?? 0;
    const active = data?.filter((e: any) => e.status === "active").length ?? 0;
    return json({ data: { total, active, departments: {} } });
  }

  /* ===========================================================
     REPORTS — contrat aligné avec le frontend (agrégations)
     =========================================================== */
  const qp = new URL(req.url).searchParams;
  const rFrom = qp.get("from");
  const rTo = qp.get("to");
  /* Parsing défensif des dates from/to : une valeur invalide (ex. timestamp
     ISO déjà pourvu d'heure et de fuseau envoyé par le Flutter) ne doit
     JAMAIS lever RangeError: Invalid time value. Si invalide, la variable
     reste undefined et l'endpoint appelant (reports/*) gérera l'absence
     plutôt que de faire planter toute requête passe par le middleware. */
  let rFromIso: string | undefined;
  let rToIso: string | undefined;
  if (rFrom) {
    const d = new Date(rFrom.includes("T") ? rFrom : rFrom + "T00:00:00");
    if (!isNaN(d.getTime())) rFromIso = d.toISOString();
  } else {
    rFromIso = new Date(Date.now() - 30 * 86400000).toISOString();
  }
  if (rTo) {
    const d = new Date(rTo.includes("T") ? rTo : rTo + "T23:59:59");
    if (!isNaN(d.getTime())) rToIso = d.toISOString();
  } else {
    rToIso = new Date().toISOString();
  }

  if (path === "reports/sales" && req.method === "GET") {
    const { data: sales } = await sb.from("sales")
      .select("id, total, cost_total, created_at")
      .eq("pharmacy_id", pid).eq("status", "completed")
      .gte("created_at", rFromIso).lte("created_at", rToIso);
    // Agrégation par jour
    const byDay = new Map<string, { total: number; count: number; profit: number }>();
    for (const s of (sales ?? []) as any[]) {
      const day = String(s.created_at).slice(0, 10);
      const e = byDay.get(day) ?? { total: 0, count: 0, profit: 0 };
      e.total += Number(s.total ?? 0);
      e.count += 1;
      e.profit += Number(s.total ?? 0) - Number(s.cost_total ?? 0);
      byDay.set(day, e);
    }
    const rows = [...byDay.entries()].sort((a, b) => a[0].localeCompare(b[0]))
      .map(([period, e]) => ({ period, total: e.total, nb_sales: e.count, profit: e.profit }));
    return json({ data: rows });
  }

  if (path === "reports/products" && req.method === "GET") {
    const { data: items } = await sb.from("sale_items")
      .select("medication_id, quantity, unit_price, sale_id")
      .eq("pharmacy_id", pid);
    const { data: salesIn } = await sb.from("sales")
      .select("id").eq("pharmacy_id", pid).eq("status", "completed")
      .gte("created_at", rFromIso).lte("created_at", rToIso);
    const saleIds = new Set((salesIn ?? []).map((s: any) => s.id));
    const soldIds = [...new Set((items ?? [])
      .filter((it: any) => saleIds.has(it.sale_id))
      .map((it: any) => it.medication_id))];
    const medMap = new Map<string, any>();
    if (soldIds.length > 0) {
      const { data: meds } = await sb.from("medications")
        .select("id, name, category_id").in("id", soldIds);
      for (const m of (meds ?? []) as any[]) medMap.set(m.id, m);
    }
    const { data: cats } = await sb.from("categories").select("id, name").eq("pharmacy_id", pid);
    const catMap = new Map((cats ?? []).map((c: any) => [c.id, c.name]));
    const byMed = new Map<string, { qty: number; revenue: number }>();
    for (const it of (items ?? []) as any[]) {
      if (!saleIds.has(it.sale_id)) continue;
      const e = byMed.get(it.medication_id) ?? { qty: 0, revenue: 0 };
      e.qty += Number(it.quantity ?? 0);
      e.revenue += Number(it.quantity ?? 0) * Number(it.unit_price ?? 0);
      byMed.set(it.medication_id, e);
    }
    const rows = [...byMed.entries()]
      .sort((a, b) => b[1].revenue - a[1].revenue)
      .slice(0, 20)
      .map(([medId, e]) => {
        const m: any = medMap.get(medId);
        return {
          name: m?.name ?? "—",
          category_name: m ? (catMap.get(m.category_id) ?? "—") : "—",
          qty_sold: e.qty,
          revenue: e.revenue,
        };
      });
    return json({ data: rows });
  }

  if (path === "reports/stock" && req.method === "GET") {
    const { data: meds } = await sb.from("medications")
      .select("id, price_sale, price_purchase, reorder_level, status").eq("pharmacy_id", pid)
      .eq("status", "available");
    const { data: bal } = await sb.from("stock_balances")
      .select("medication_id, quantity").eq("pharmacy_id", pid);
    const stockOf = new Map<string, number>();
    for (const b of (bal ?? []) as any[]) {
      stockOf.set(b.medication_id, (stockOf.get(b.medication_id) ?? 0) + Number(b.quantity ?? 0));
    }
    let stockValue = 0, stockCost = 0, lowStock = 0, expired = 0, expiring = 0;
    const now = Date.now();
    const soon = now + 90 * 86400000;
    for (const m of (meds ?? []) as any[]) {
      const q = stockOf.get(m.id) ?? 0;
      if (q > 0) {
        stockValue += q * Number(m.price_sale ?? 0);
        stockCost += q * Number(m.price_purchase ?? 0);
        const threshold = Number(m.reorder_level ?? 0) > 0 ? Number(m.reorder_level) : 10;
        if (q < threshold) lowStock++;
      }
    }
    // Péremptions via stock_balances → lots → expiry_date
    const { data: balLots } = await sb.from("stock_balances")
      .select("medication_id, lot_id, quantity").eq("pharmacy_id", pid).not("lot_id", "is", null);
    const lotIds = [...new Set((balLots ?? []).map((b: any) => b.lot_id))];
    let expRows: any[] = [];
    if (lotIds.length > 0) {
      const { data } = await sb.from("lots").select("id, expiry_date").in("id", lotIds);
      expRows = data ?? [];
    }
    const expMap = new Map(expRows.map((l: any) => [l.id, l.expiry_date]));
    for (const b of (balLots ?? []) as any[]) {
      const exp = expMap.get(b.lot_id);
      if (!exp) continue;
      const t = new Date(exp).getTime();
      if (t < now) expired++;
      else if (t < soon) expiring++;
    }
    return json({
      data: {
        value: {
          stock_value: Math.round(stockValue * 100) / 100,
          stock_cost: Math.round(stockCost * 100) / 100,
          nb_products: stockOf.size,
        },
        low_stock: lowStock,
        expiring,
        expired,
      },
    });
  }

  if (path === "reports/employees" && req.method === "GET") {
    const { data: sales } = await sb.from("sales")
      .select("id, total, cost_total, user_id")
      .eq("pharmacy_id", pid).eq("status", "completed")
      .gte("created_at", rFromIso).lte("created_at", rToIso);
    const userIds = [...new Set((sales ?? []).map((s: any) => s.user_id).filter(Boolean))];
    const userMap = new Map<string, any>();
    if (userIds.length > 0) {
      const { data: users } = await sb.from("users")
        .select("id, first_name, last_name").in("id", userIds);
      for (const u of (users ?? []) as any[]) userMap.set(u.id, u);
    }
    const byUser = new Map<string, { count: number; revenue: number; profit: number }>();
    for (const s of (sales ?? []) as any[]) {
      if (!s.user_id) continue;
      const e = byUser.get(s.user_id) ?? { count: 0, revenue: 0, profit: 0 };
      e.count += 1;
      e.revenue += Number(s.total ?? 0);
      e.profit += Number(s.total ?? 0) - Number(s.cost_total ?? 0);
      byUser.set(s.user_id, e);
    }
    const rows = [...byUser.entries()].map(([uid, e]) => {
      const u: any = userMap.get(uid);
      return {
        first_name: u?.first_name ?? "",
        last_name: u?.last_name ?? "",
        nb_sales: e.count,
        revenue: e.revenue,
        profit: e.profit,
      };
    }).sort((a, b) => b.revenue - a.revenue);
    return json({ data: rows });
  }

  if (path === "reports/financial" && req.method === "GET") {
    const { data: sales } = await sb.from("sales")
      .select("id, total, cost_total, created_at")
      .eq("pharmacy_id", pid).eq("status", "completed")
      .gte("created_at", rFromIso).lte("created_at", rToIso);
    const { data: expenses } = await sb.from("accounting_entries")
      .select("id, amount, entry_type").eq("pharmacy_id", pid)
      .gte("created_at", rFromIso).lte("created_at", rToIso)
      .in("entry_type", ["expense", "withdrawal"]);
    const totalSales = (sales ?? []).reduce((s: number, r: any) => s + Number(r.total ?? 0), 0);
    const totalCost = (sales ?? []).reduce((s: number, r: any) => s + Number(r.cost_total ?? 0), 0);
    const totalExpenses = (expenses ?? []).reduce((s: number, r: any) => s + Number(r.amount ?? 0), 0);
    return json({
      data: {
        revenue: { revenue: totalSales },
        expenses: totalExpenses,
        net_profit: totalSales - totalCost - totalExpenses,
        receivables: 0,
        payables: 0,
        total_sales: totalSales,
        total_cost: totalCost,
        sales_count: (sales ?? []).length,
      },
    });
  }

  /* ===========================================================
     ACCOUNTING — registers, expenses, journal
     =========================================================== */
  if (path === "accounting/registers" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const b = toSnakeKeys(body as Record<string, unknown>) as any;
    const uid = await currentUserId(req);
    // branch_id NOT NULL + user_id : le frontend envoie branchId/openingBalance.
    const { data, error } = await sb.from("cash_registers").insert({
      branch_id: b.branch_id,
      opening_balance: Number(b.opening_balance ?? 0),
      user_id: uid ?? null,
      status: "open",
      pharmacy_id: pid,
    }).select().single();
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data });
  }
  // Ouverture (GET) : renvoie la caisse OUVERTE de la branche, sinon null.
  if (/^accounting\/registers\/([0-9a-f-]{36})\/open$/i.test(path) && req.method === "GET") {
    const branchId = path.split("/")[2];
    const { data } = await sb.from("cash_registers")
      .select("*")
      .eq("pharmacy_id", pid)
      .eq("branch_id", branchId)
      .eq("status", "open")
      .order("opened_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    return json({ data: data ?? null });
  }
  if (/^accounting\/registers\/[^/]+\/movements$/.test(path) && req.method === "POST") {
    const regId = path.split("/")[2];
    const body = await req.json().catch(() => ({}));
    const b = toSnakeKeys(body as Record<string, unknown>) as any;
    const uid = await currentUserId(req);
    const { data, error } = await sb.from("cash_register_movements").insert({
      register_id: regId,
      movement_type: b.movement_type,
      amount: Number(b.amount ?? 0),
      reason: b.reason ?? null,
      created_by: uid ?? null,
      pharmacy_id: pid,
    }).select().single();
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data });
  }
  if (/^accounting\/registers\/[^/]+\/close$/.test(path) && req.method === "POST") {
    const regId = path.split("/")[2];
    const { error } = await sb.from("cash_registers").update({ status: "closed", closed_at: new Date().toISOString() }).eq("id", regId);
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data: { message: "Caisse fermée" } });
  }

  /* ===========================================================
     ATTENDANCE — portage du backend Node (routes + service)
     =========================================================== */
  const auditAttendance = async (
    action: string,
    entity: string,
    entityId: string | null,
    extra: Record<string, unknown> = {},
  ) => {
    /* Meme contrat d'ecriture que les autres journaux : une erreur
       d'audit n'est pas avalee (elle remonte au lieu de disparaitre). */
    const nested = (extra as any).new_values ?? null;
    const newValues = nested ?? (Object.keys(extra).length ? extra : null);
    await _logAction(sb, pid, {
      action,
      module: "attendance",
      entity,
      entityId,
      performedBy: await currentUserId(req),
      newValues: (newValues as Record<string, any>) ?? null,
      req,
    });
  };

  if ((path === "attendance" || path === "/attendance") && req.method === "GET") {
    const limit = Math.min(Number(url.searchParams.get("limit") ?? 100), 200);
    const { data, error } = await sb
      .from("attendance")
      .select("*, employees(first_name, last_name, position)")
      .eq("pharmacy_id", pid)
      .order("date", { ascending: false })
      .order("id", { ascending: false })
      .limit(limit);
    if (error)
      return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
    const items = (data ?? []).map((a: any) => {
      const emp = a.employees ?? {};
      const br = a.branches ?? {};
      const { employees, branches, ...rest } = a;
      return {
        ...rest,
        first_name: emp.first_name ?? null,
        last_name: emp.last_name ?? null,
        position: emp.position ?? null,
        branch_name: br.name ?? null,
      };
    });
    return json({ data: items });
  }

  /* Synthese mensuelle par employe (contrat : {month, rows}). */
  if (path === "attendance/summary") {
    const month =
      url.searchParams.get("month") ?? new Date().toISOString().slice(0, 7);
    const monthStart = `${month}-01`;
    const dNext = new Date(monthStart + "T00:00:00Z");
    dNext.setUTCMonth(dNext.getUTCMonth() + 1);
    const monthNext = dNext.toISOString().slice(0, 10);
    const [empR, attR, leaveR] = await Promise.all([
      sb.from("employees")
        .select("id, first_name, last_name")
        .eq("pharmacy_id", pid),
      sb.from("attendance")
        .select("employee_id, status, hours_worked, late_minutes, overtime_minutes")
        .eq("pharmacy_id", pid)
        .gte("date", monthStart)
        .lt("date", monthNext),
      sb.from("leaves")
        .select("employee_id, status, start_date")
        .eq("pharmacy_id", pid)
        .gte("start_date", monthStart)
        .lt("start_date", monthNext),
    ]);
    const emps = empR.data ?? [];
    const atts = attR.data ?? [];
    const leaves = leaveR.data ?? [];
    const rows = emps.map((e: any) => {
      const mine = atts.filter((a: any) => a.employee_id === e.id);
      return {
        employee_id: e.id,
        first_name: e.first_name,
        last_name: e.last_name,
        working_days: mine.length,
        total_hours: Number(
          mine.reduce((s: number, a: any) => s + Number(a.hours_worked ?? 0), 0).toFixed(2),
        ),
        late_days: mine.filter((a: any) => a.status === "late").length,
        total_late_minutes: mine.reduce(
          (s: number, a: any) => s + Number(a.late_minutes ?? 0),
          0,
        ),
        total_overtime_minutes: mine.reduce(
          (s: number, a: any) => s + Number(a.overtime_minutes ?? 0),
          0,
        ),
        absences: mine.filter((a: any) => a.status === "absent").length,
        leave_days: leaves.filter(
          (l: any) =>
            l.employee_id === e.id &&
            (l.status === "approved" || l.status === "pending"),
        ).length,
      };
    });
    return json({ data: { month, rows } });
  }

  /* Pointage d'entree : cree la ligne du jour si absente. */
  if (
    (path === "attendance/clock-in" || path === "/attendance/clock-in") &&
    req.method === "POST"
  ) {
    const body = await req.json().catch(() => ({}) as any);
    const employeeId = body?.employeeId ?? body?.userId;
    if (!employeeId)
      return json(
        { error: { code: "VALIDATION", message: "employeeId requis" } },
        400,
      );
    const { data: emp } = await sb
      .from("employees")
      .select("id, branch_id")
      .eq("id", employeeId)
      .eq("pharmacy_id", pid)
      .eq("status", "active")
      .maybeSingle();
    if (!emp)
      return json(
        { error: { code: "EMPLOYEE_NOT_FOUND", message: "Employé actif introuvable" } },
        404,
      );
    const today = new Date().toISOString().slice(0, 10);
    const at = body?.at ?? new Date().toISOString();
    const method = body?.method ?? "manual";
    const { data: existing } = await sb
      .from("attendance")
      .select("id, clock_in")
      .eq("pharmacy_id", pid)
      .eq("employee_id", employeeId)
      .eq("date", today)
      .maybeSingle();
    if (existing?.clock_in) {
      return json({
        data: { ...existing, already_clocked_in: true },
      });
    }
    let record: any;
    if (existing) {
      const { data: upd, error: uErr } = await sb
        .from("attendance")
        .update({ clock_in: at, method })
        .eq("id", existing.id)
        .select("*")
        .single();
      if (uErr)
        return json({ error: { code: "CLOCKIN_FAILED", message: uErr.message } }, 400);
      record = upd;
    } else {
      const { data: ins, error: iErr } = await sb
        .from("attendance")
        .insert({
          pharmacy_id: pid,
          branch_id: body?.branchId ?? emp.branch_id ?? null,
          employee_id: employeeId,
          date: today,
          clock_in: at,
          method,
          status: "present",
        })
        .select("*")
        .single();
      if (iErr)
        return json({ error: { code: "CLOCKIN_FAILED", message: iErr.message } }, 400);
      record = ins;
    }
    await auditAttendance("clock_in", "attendance", record?.id ?? null);
    return json({ data: record });
  }

  /* Pointage de sortie : heures travaillees, retards (vs 9h00),
     heures supplementaires (>8h) — portage exact du service Node. */
  if (
    (path === "attendance/clock-out" || path === "/attendance/clock-out") &&
    req.method === "POST"
  ) {
    const body = await req.json().catch(() => ({}) as any);
    const employeeId = body?.employeeId ?? body?.userId;
    if (!employeeId)
      return json(
        { error: { code: "VALIDATION", message: "employeeId requis" } },
        400,
      );
    const today = new Date().toISOString().slice(0, 10);
    const { data: row } = await sb
      .from("attendance")
      .select("id, clock_in, late_minutes")
      .eq("pharmacy_id", pid)
      .eq("employee_id", employeeId)
      .eq("date", today)
      .maybeSingle();
    if (!row?.clock_in)
      return json(
        { error: { code: "NO_CLOCK_IN", message: "Aucun pointage d’entrée aujourd’hui" } },
        404,
      );
    const out = body?.at ? new Date(body.at) : new Date();
    const inMs = new Date(row.clock_in).getTime();
    const workedMs = Math.max(0, out.getTime() - inMs);
    const hoursWorked = Number((workedMs / 3600000).toFixed(2));
    const d = new Date(row.clock_in);
    const ref = new Date(d);
    ref.setHours(9, 0, 0, 0);
    const lateMinutes = d > ref ? Math.round((d.getTime() - ref.getTime()) / 60000) : 0;
    const overtimeMinutes = hoursWorked > 8 ? Math.round((hoursWorked - 8) * 60) : 0;
    const { data: updated, error: cErr } = await sb
      .from("attendance")
      .update({
        clock_out: out.toISOString(),
        hours_worked: hoursWorked,
        late_minutes: Math.max(Number(row.late_minutes ?? 0), lateMinutes),
        overtime_minutes: overtimeMinutes,
        status: hoursWorked >= 7 ? "present" : "half_day",
      })
      .eq("id", row.id)
      .select("*")
      .single();
    if (cErr)
      return json({ error: { code: "CLOCKOUT_FAILED", message: cErr.message } }, 400);
    await auditAttendance("clock_out", "attendance", row.id);
    return json({ data: updated });
  }

  if (
    (path === "attendance/leaves" || path === "/attendance/leaves") &&
    req.method === "GET"
  ) {
    const { data, error } = await sb
      .from("leaves")
      .select("*, employees(first_name, last_name, position)")
      .eq("pharmacy_id", pid)
      .order("start_date", { ascending: false })
      .limit(Math.min(Number(url.searchParams.get("limit") ?? 100), 200));
    if (error)
      return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
    const items = (data ?? []).map((l: any) => {
      const emp = l.employees ?? {};
      const { employees, ...rest } = l;
      return {
        ...rest,
        first_name: emp.first_name ?? null,
        last_name: emp.last_name ?? null,
        position: emp.position ?? null,
      };
    });
    return json({ data: items });
  }

  if (
    (path === "attendance/leaves" || path === "/attendance/leaves") &&
    req.method === "POST"
  ) {
    const body = await req.json().catch(() => ({}));
    const employeeId = (body as any).employeeId;
    const leaveType = (body as any).leaveType;
    const startDate = (body as any).startDate;
    const endDate = (body as any).endDate;
    if (
      !employeeId ||
      !["annual", "sick", "maternity", "unpaid", "other"].includes(String(leaveType)) ||
      !startDate ||
      !endDate
    ) {
      return json(
        { error: { code: "VALIDATION", message: "employeeId, leaveType, startDate, endDate requis" } },
        400,
      );
    }
    const days = Math.max(
      1,
      Math.round(
        (new Date(String(endDate)).getTime() - new Date(String(startDate)).getTime()) /
          86400000,
      ) + 1,
    );
    const { data: leave, error: lErr } = await sb
      .from("leaves")
      .insert({
        pharmacy_id: pid,
        employee_id: employeeId,
        leave_type: leaveType,
        start_date: startDate,
        end_date: endDate,
        days,
        reason: (body as any).reason ?? null,
        approved_by: await currentUserId(req),
      })
      .select("*")
      .single();
    if (lErr)
      return json({ error: { code: "LEAVE_FAILED", message: lErr.message } }, 400);
    await auditAttendance("create", "leave", leave?.id ?? null, {
      new_values: { leaveType, startDate, endDate },
    });
    return json({ data: leave });
  }

  const decideMatch = path.match(/^\/?attendance\/leaves\/([^/]+)\/decide$/);
  if (decideMatch && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const decision = String((body as any).decision ?? "");
    if (!["approved", "rejected", "cancelled"].includes(decision))
      return json({ error: { code: "VALIDATION", message: "decision invalide" } }, 400);
    const { data: updated, error: dErr } = await sb
      .from("leaves")
      .update({ status: decision, approved_by: await currentUserId(req) })
      .eq("id", decideMatch[1])
      .eq("pharmacy_id", pid)
      .select("*")
      .maybeSingle();
    if (dErr)
      return json({ error: { code: "DECIDE_FAILED", message: dErr.message } }, 400);
    if (!updated)
      return json({ error: { code: "NOT_FOUND", message: "Demande de congé introuvable" } }, 404);
    await auditAttendance(decision, "leave", updated.id, {
      new_values: { decision },
    });
    return json({ data: updated });
  }

  /* ===========================================================
     PRESCRIPTIONS — create (avec lignes), fiche (avec items),
     changement de statut, dispense.
     Le proxy generique ne sait pas ecrire prescription_items ni
     joindre les items : flux traite ici explicitement.
     =========================================================== */
  if (path === "prescriptions" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const items: any[] = Array.isArray(body.items) ? body.items : [];
    const patientName = String(body.patientName ?? body.patient_name ?? "").trim();
    if (!patientName)
      return json(
        { error: { code: "VALIDATION", message: "nom du patient requis" } },
        400,
      );
    if (items.length === 0)
      return json(
        { error: { code: "VALIDATION", message: "au moins une ligne requise" } },
        400,
      );
    const source = ({ camera: "camera", pdf: "pdf", manual: "manual", client_web: "client_web" }[
      String(body.source ?? "manual")
    ] ?? "manual") as string;
    const uidP = await currentUserId(req);
    const { data: presc, error: prescErr } = await sb
      .from("prescriptions")
      .insert({
        pharmacy_id: pid,
        patient_name: patientName,
        doctor_name: String(body.doctorName ?? body.doctor_name ?? "").trim() || null,
        notes: String(body.notes ?? "").trim() || null,
        source,
        status: "received",
        created_by: uidP,
      })
      .select()
      .single();
    if (prescErr)
      return json(
        { error: { code: "CREATE_FAILED", message: prescErr.message } },
        400,
      );
    for (const it of items) {
      const { error: itemErr } = await sb.from("prescription_items").insert({
        pharmacy_id: pid,
        prescription_id: presc.id,
        medication_id: it.medicationId ?? it.medication_id ?? null,
        dosage: it.dosage ?? null,
        frequency: it.frequency ?? null,
        duration: it.duration ?? null,
        quantity: Number(it.quantity ?? 0),
      });
      if (itemErr) {
        try {
          await sb.from("prescriptions").delete().eq("id", presc.id);
        } catch (_) {
          /* best-effort cleanup */
        }
        return json(
          { error: { code: "CREATE_FAILED", message: itemErr.message } },
          400,
        );
      }
    }
    const { data: lines } = await sb
      .from("prescription_items")
      .select("*")
      .eq("prescription_id", presc.id);
    return json({ data: { ...presc, items: lines ?? [] } }, 201);
  }
  const prescItemMatch = path.match(/^prescriptions\/([0-9a-f-]{36})$/i);
  if (prescItemMatch && req.method === "GET") {
    const prescId = prescItemMatch[1];
    const { data: presc } = await sb
      .from("prescriptions")
      .select("*")
      .eq("id", prescId)
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!presc)
      return json(
        { error: { code: "NOT_FOUND", message: "Ordonnance introuvable" } },
        404,
      );
    const { data: lines } = await sb
      .from("prescription_items")
      .select("*")
      .eq("prescription_id", prescId)
      .order("created_at", { ascending: true });
    return json({ data: { ...presc, items: lines ?? [] } });
  }
  const prescStatusMatch = path.match(/^prescriptions\/([0-9a-f-]{36})\/status$/i);
  if (prescStatusMatch && req.method === "POST") {
    const prescId = prescStatusMatch[1];
    const body = await req.json().catch(() => ({}));
    const status = String(body.status ?? "");
    if (!["received", "processing", "filled", "rejected", "archived"].includes(status))
      return json(
        { error: { code: "VALIDATION", message: "statut invalide" } },
        400,
      );
    /* Regle metier : 'filled' exige au moins une ligne — une ordonnance
       vide ne peut pas etre delivree (protection contre les dossiers
       incomplets herites et les creations partielles). */
    if (status === "filled") {
      const { count: itemCount } = await sb
        .from("prescription_items")
        .select("id", { count: "exact", head: true })
        .eq("prescription_id", prescId)
        .eq("pharmacy_id", pid);
      if ((itemCount ?? 0) < 1)
        return json(
          {
            error: {
              code: "NO_ITEMS",
              message: "Ordonnance sans ligne : delivrance impossible",
            },
          },
          409,
        );
    }
    const { data: updated, error } = await sb
      .from("prescriptions")
      .update({ status })
      .eq("id", prescId)
      .eq("pharmacy_id", pid)
      .select()
      .maybeSingle();
    if (error) return json({ error: { code: "UPDATE_FAILED", message: error.message } }, 400);
    if (!updated)
      return json(
        { error: { code: "NOT_FOUND", message: "Ordonnance introuvable" } },
        404,
      );
    return json({ data: updated });
  }
  if (/^prescriptions\/[^/]+\/dispense$/.test(path) && req.method === "POST") {
    const prescId = path.split("/")[2];
    /* L'ecriture 'filled' est validee par le contrat API (liste stricte
       received/processing/filled/rejected/archived). Delivrance refusee
       si l'ordonnance n'a aucune ligne. */
    const { count: dispItems } = await sb
      .from("prescription_items")
      .select("id", { count: "exact", head: true })
      .eq("prescription_id", prescId)
      .eq("pharmacy_id", pid);
    if ((dispItems ?? 0) < 1)
      return json(
        {
          error: {
            code: "NO_ITEMS",
            message: "Ordonnance sans ligne : delivrance impossible",
          },
        },
        409,
      );
    const { data: updated, error } = await sb
      .from("prescriptions")
      .update({ status: "filled", filled_at: new Date().toISOString() })
      .eq("id", prescId)
      .eq("pharmacy_id", pid)
      .select()
      .maybeSingle();
    if (error) return json({ error: { message: error.message } }, 400);
    if (!updated)
      return json(
        { error: { code: "NOT_FOUND", message: "Ordonnance introuvable" } },
        404,
      );
    await sb
      .from("prescription_items")
      .update({ is_dispensed: true })
      .eq("prescription_id", prescId)
      .eq("pharmacy_id", pid);
    return json({ data: { message: "Prescription dispensée" } });
  }

  /* ===========================================================
     WEBSITE
     =========================================================== */
  if (path === "website/settings") {
    if (req.method === "PUT") {
      const body = await req.json().catch(() => ({}));
      // camelCase (heroTitle) -> snake_case (hero_title) + contrôle d'erreur :
      // l'ancienne version envoyait le body brut et IGNORAIT l'erreur
      // PostgREST → « enregistré » affiché alors que rien n'était sauvé.
      const patch = toSnakeKeys(body as Record<string, unknown>);
      const { data: existing } = await sb.from("website_settings")
        .select("id").eq("pharmacy_id", pid).limit(1).maybeSingle();
      let err: any;
      if (existing) {
        ({ error: err } = await sb.from("website_settings")
          .update(patch).eq("id", existing.id).select().single());
      } else {
        ({ error: err } = await sb.from("website_settings")
          .insert({ ...patch, pharmacy_id: pid }).select().single());
      }
      if (err) return json({ error: { message: err.message } }, 400);
      return json({ data: { message: "Paramètres mis à jour" } });
    }
    const { data } = await sb.from("website_settings").select("*")
      .eq("pharmacy_id", pid).limit(1).maybeSingle();
    return json({ data: data ?? {} });
  }
  if (path === "website/blog/posts" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const { data, error } = await sb.from("blog_posts").insert({ ...body, pharmacy_id: pid }).select().single();
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data });
  }

  /* ===========================================================
     POS — POST /sales : vente transactionnelle complète
     (sale + sale_items + décrément stock + stock_movements + payments)
     =========================================================== */
  // GET /sales — ventes du jour (filtre par date from/to, pagination)
  if (path === "sales" && req.method === "GET") {
    try {
      traceLog("sales_handler_enter");
      const userId = await currentUserId(req);
      if (!userId) {
        traceLog("sales_no_user");
        return json({ error: { code: "FORBIDDEN", message: "Non authentifié" } }, 403);
      }
      traceLog("sales_user_ok");
      const { data: u } = await sb
        .from("users")
        .select("pharmacy_id")
        .eq("id", userId)
        .maybeSingle();
      const pharmacyId = u?.pharmacy_id;
      if (!pharmacyId) {
        traceLog("sales_no_pharmacy");
        return json({ error: { code: "FORBIDDEN", message: "Pharmacie requise" } }, 403);
      }
      traceLog("sales_pharmacy_ok");
      const { searchParams } = new URL(req.url);
      const from = searchParams.get("from");
      const to = searchParams.get("to");
      const limit = Number(searchParams.get("limit") ?? "100");
      const page = Number(searchParams.get("page") ?? "1");
      const offset = (page - 1) * limit;
      traceLog("sales_query_start", { hasFrom: !!from, hasTo: !!to });
      let query = sb
        .from("sales")
        .select("id, total, created_at, status, branch_id", { count: "exact" })
        .eq("pharmacy_id", pharmacyId)
        .eq("status", "completed");
      if (from) query = query.gte("created_at", from);
      if (to) query = query.lt("created_at", to);
      query = query.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
      const { data, error, count } = await query;
      if (error) {
        traceLog("sales_query_error", { dbCode: error.code ?? null });
        return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
      }
      traceLog("sales_query_ok", { count: count ?? 0, rows: Array.isArray(data) ? data.length : 0 });
      traceLog("sales_response_ok");
      return json({ data, meta: { total: count ?? 0, page, limit } });
    } catch (e) {
      traceLog("sales_handler_exception", {
        errName: e instanceof Error ? e.name : "UnknownError",
      });
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  /* =========================================================
     VENTES DU JOUR — Module analytics read-only
     Sources : tables existantes (sales, sale_items, sale_returns,
     customers, medications). Aucune écriture, aucune migration.
     RBAC : la route est couverte par le préfixe "sales" de
     ROUTE_MODULE → GET = sales:view (déjà appliqué par middleware).
     GET sales/day?from=&to=&offsetMin= → KPIs 8 + graphes
     GET sales/day/transactions?page=&limit=&status=&search=
     Dates : jamais de toISOString() sur les données ; comparaisons
     en millisecondes via Date.parse validé. Aucune date inventée.
     ========================================================= */
  if ((path === "sales/day" || path === "sales/day/transactions") &&
      req.method === "GET") {
    try {
      const params = new URL(req.url).searchParams;
      const fromRaw = params.get("from") ?? "";
      const toRaw = params.get("to") ?? "";
      const fromMs = Date.parse(fromRaw);
      const toMs = Date.parse(toRaw);
      if (
        !fromRaw || !toRaw ||
        !Number.isFinite(fromMs) || !Number.isFinite(toMs) ||
        toMs <= fromMs
      ) {
        return json(
          { error: { code: "VALIDATION", message: "from/to requis (ISO valides, to > from)" } },
          400,
        );
      }
      const offsetMinRaw = Number(params.get("offsetMin") ?? "0");
      const offsetMin = Number.isFinite(offsetMinRaw)
        ? Math.min(840, Math.max(-720, Math.trunc(offsetMinRaw)))
        : 0;
      const n = (v: unknown): number => {
        if (v == null) return 0;
        const x = typeof v === "number" ? v : Number(v);
        return Number.isFinite(x) ? x : 0;
      };
      const chunk = <T>(arr: T[], size: number): T[][] => {
        const out: T[][] = [];
        for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
        return out;
      };

      /* --- GET sales/day : analyse de la période --- */
      if (path === "sales/day") {
        const salesRows = await fetchPaged(
          sb,
          "sales",
          "id, number, status, sale_type, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, payments, customer_id, created_at",
          (q) => q.eq("pharmacy_id", pid).gte("created_at", fromRaw).lt("created_at", toRaw),
        );
        const completed = (salesRows as any[]).filter((r) => r?.status === "completed");
        const voided = (salesRows as any[]).filter(
          (r) => r?.status === "voided" || r?.status === "cancelled",
        );
        const returned = (salesRows as any[]).filter(
          (r) => r?.status === "returned" || r?.status === "refunded",
        );

        let grossRevenue = 0, netRevenue = 0, discountsTotal = 0, taxTotal = 0,
          costTotal = 0, paidAmount = 0, outstanding = 0;
        for (const s of completed) {
          const total = n(s.total);
          const disc = n(s.discount_total);
          // Règle TTC : CA brut = total TTC ; CA HT = total − TVA incluse
          // recalculée (la TVA n'est plus ajoutée au-delà du total).
          grossRevenue += total;
          netRevenue += total - n(s.tax_total);
          discountsTotal += disc;
          taxTotal += n(s.tax_total);
          costTotal += n(s.cost_total);
          const paid = n(s.paid_amount);
          const change = n(s.change_amount);
          paidAmount += Math.max(0, paid - change);
          const rest = total - paid + change;
          if (rest > 0) outstanding += rest;
        }
        const averageBasket = completed.length ? grossRevenue / completed.length : 0;

        // Répartition paiements : détail JSONB si présent, sinon
        // payment_method × montant payé réel (paid − change). Le détail
        // JSONB peut contenir plusieurs entrées par vente (paiements mixtes).
        const paySum = new Map<string, number>();
        const payCount = new Map<string, number>();
        const addPay = (method: string, amount: number, count: number) => {
          const key = method || "inconnu";
          paySum.set(key, (paySum.get(key) ?? 0) + amount);
          payCount.set(key, (payCount.get(key) ?? 0) + count);
        };
        for (const s of completed) {
          const pays: any[] = Array.isArray(s.payments) ? s.payments : [];
          if (pays.length) {
            for (const pay of pays) addPay(String(pay?.method ?? ""), n(pay?.amount), 1);
          } else {
            const netPaid = Math.max(0, n(s.paid_amount) - n(s.change_amount));
            if (netPaid > 0) addPay(String(s.payment_method ?? ""), netPaid, 1);
          }
        }
        const paymentBreakdown = [...paySum.entries()]
          .map(([method, amount]) => ({ method, amount, count: payCount.get(method) ?? 0 }))
          .sort((a, b) => b.amount - a.amount);

        // Ventes par heure (heure locale : offset minutes fourni par le
        // client). Les heures sans vente sont à 0 (réel, pas inventé).
        const hourAgg = new Map<number, { revenue: number; count: number }>();
        for (const s of completed) {
          const t = Date.parse(String(s.created_at ?? ""));
          if (!Number.isFinite(t)) continue;
          const hour = ((Math.floor((Math.floor(t / 60000) + offsetMin) / 60) % 24) + 24) % 24;
          const b = hourAgg.get(hour) ?? { revenue: 0, count: 0 };
          b.revenue += n(s.total);
          b.count += 1;
          hourAgg.set(hour, b);
        }
        const hourly: any[] = [];
        if (hourAgg.size) {
          for (let h = 0; h < 24; h++) {
            const b = hourAgg.get(h) ?? { revenue: 0, count: 0 };
            hourly.push({
              hour: h,
              label: `${String(h).padStart(2, "0")}:00`,
              revenue: Number(b.revenue.toFixed(2)),
              count: b.count,
            });
          }
        }

        // Top produits : lignes réelles des ventes terminées (sale_items),
        // noms réels (medications). Bounded par la fenêtre chargée.
        // Trois classements indépendants : quantité, CA, bénéfice brut.
        const completedIds = completed.map((s) => s.id);
        const topProductsQty: any[] = [];
        const topProductsRev: any[] = [];
        const topProductsProfit: any[] = [];
        try {
          const itemAgg = new Map<string, {
            qty: number; rev: number; profit: number; sales: number;
          }>();
          for (const chunkIds of chunk(completedIds, 100)) {
            const { data: items, error } = await sb
              .from("sale_items")
              .select("medication_id, quantity, line_total, cost_price, sale_id")
              .in("sale_id", chunkIds);
            if (error || !Array.isArray(items)) break;
            for (const it of items as any[]) {
              if (!it?.medication_id) continue;
              const qty = n(it.quantity);
              const rev = n(it.line_total);
              // Bénéfice brut de la ligne : line_total − (quantity × coût unitaire).
              // cost_price peut être absent ou 0 → bénéfice non calculable pour
              // cette ligne (non exclu, juste pas de bénéfice sur cette ligne).
              const unitCost = n(it.cost_price);
              const lineProfit = rev - qty * unitCost;
              const cur = itemAgg.get(it.medication_id) ?? {
                qty: 0, rev: 0, profit: 0, sales: 0,
              };
              cur.qty += qty;
              cur.rev += rev;
              cur.profit += lineProfit;
              cur.sales += 1;
              itemAgg.set(it.medication_id, cur);
            }
          }
          if (itemAgg.size) {
            const medNames = new Map<string, { name: string; dosage: string | null }>();
            for (const mchunk of chunk([...itemAgg.keys()], 100)) {
              const { data: meds } = await sb
                .from("medications")
                .select("id, name, dosage")
                .in("id", mchunk);
              for (const m of meds ?? []) {
                medNames.set(m.id, { name: String(m.name ?? ""), dosage: m.dosage ?? null });
              }
            }
            const build = (sortBy: 'qty' | 'rev' | 'profit') => {
              return [...itemAgg.entries()]
                .map(([id, v]) => ({ id, ...v }))
                .sort((a, b) => b[sortBy] - a[sortBy])
                .slice(0, 10);
            };
            const toItem = (r: any, sortBy: 'qty' | 'rev' | 'profit') => {
              const nameInfo = medNames.get(r.id);
              const revenue = Number(r.rev.toFixed(2));
              const profit = Number(r.profit.toFixed(2));
              const marginPct = revenue > 0 ? (profit / revenue) * 100 : 0;
              return {
                medication_id: r.id,
                name: nameInfo?.name ?? "",
                dosage: nameInfo?.dosage ?? null,
                quantity: Number(r.qty.toFixed(3)),
                revenue,
                profit,
                marginPct: Number(marginPct.toFixed(2)),
                sales: r.sales,
                sortBy,
              };
            };
            for (const r of build('qty')) {
              topProductsQty.push(toItem(r, 'qty'));
            }
            for (const r of build('rev')) {
              topProductsRev.push(toItem(r, 'rev'));
            }
            for (const r of build('profit')) {
              topProductsProfit.push(toItem(r, 'profit'));
            }
          }
        } catch (_e) {
          /* Top produits indisponible → tableaux vides, jamais de données fictives */
        }

        // Remboursements réels (sale_returns liées aux ventes de la période).
        let refundedAmount: number | null = null;
        try {
          let sum = 0;
          for (const chunkIds of chunk(completedIds, 100)) {
            const { data: rets, error } = await sb
              .from("sale_returns")
              .select("total_refund")
              .in("sale_id", chunkIds);
            if (error) break;
            for (const r of rets ?? []) sum += n((r as any).total_refund);
          }
          refundedAmount = Number(sum.toFixed(2));
        } catch (_e) {
          refundedAmount = null; // Non disponible
        }

        return json({
          data: {
            period: { from: fromRaw, to: toRaw, offset_min: offsetMin },
            kpis: {
              gross_revenue: Number(grossRevenue.toFixed(2)),
              net_revenue: Number(netRevenue.toFixed(2)),
              tax_total: Number(taxTotal.toFixed(2)),
              discounts_total: Number(discountsTotal.toFixed(2)),
              sales_count: completed.length,
              average_basket: Number(averageBasket.toFixed(2)),
              cancelled_count: voided.length,
              returned_count: returned.length,
              paid_amount: Number(paidAmount.toFixed(2)),
              outstanding_amount: Number(outstanding.toFixed(2)),
              refunded_amount: refundedAmount,
              cost_total: Number(costTotal.toFixed(2)),
              total_rows: salesRows.length,
            },
            hourly,
            payment_breakdown: paymentBreakdown,
            top_products_by_qty: topProductsQty,
            top_products_by_rev: topProductsRev,
            top_products_by_profit: topProductsProfit,
          },
          meta: { total: completed.length, page: 1, limit: completed.length },
        });
      }

      /* --- GET sales/day/transactions : liste paginée --- */
      {
        const limitRaw = Number(params.get("limit") ?? "50");
        const limit = Number.isFinite(limitRaw)
          ? Math.min(200, Math.max(1, Math.trunc(limitRaw)))
          : 50;
        const pageRaw = Number(params.get("page") ?? "1");
        const page = Number.isFinite(pageRaw) && pageRaw >= 1 ? Math.trunc(pageRaw) : 1;
        const offset = (page - 1) * limit;
        const statusFilter = params.get("status") ?? "";
        const searchRaw = (params.get("search") ?? "").trim().slice(0, 40);
        const search = searchRaw.replace(/[%_\\]/g, "");

        let q = sb
          .from("sales")
          .select(
            "id, number, created_at, status, sale_type, subtotal, discount_total, tax_total, total, paid_amount, change_amount, payment_method, customer_id, user_id",
            { count: "exact" },
          )
          .eq("pharmacy_id", pid)
          .gte("created_at", fromRaw)
          .lt("created_at", toRaw);
        if (statusFilter === "completed") q = q.eq("status", "completed");
        else if (statusFilter === "problems") q = q.in("status", ["voided", "cancelled", "returned", "refunded", "pending"]);
        if (search) q = q.ilike("number", `%${search}%`);
        const { data, error, count } = await q
          .order("created_at", { ascending: false })
          .range(offset, offset + limit - 1);
        if (error) {
          return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
        }
        const rows = (data ?? []) as any[];

        // Enrichissement (items_count, customer) — best-effort : en cas
        // d'échec, la liste reste valide et le champ reste absent.
        try {
          const saleIds = rows.map((r) => r.id);
          if (saleIds.length) {
            await Promise.all([
              (async () => {
                const cnt = new Map<string, number>();
                for (const chunkIds of chunk(saleIds, 100)) {
                  const { data: items } = await sb
                    .from("sale_items")
                    .select("sale_id, quantity")
                    .in("sale_id", chunkIds);
                  for (const it of items ?? []) {
                    cnt.set((it as any).sale_id, (cnt.get((it as any).sale_id) ?? 0) + n((it as any).quantity));
                  }
                }
                for (const r of rows) {
                  if (cnt.has(r.id)) r._items_count = cnt.get(r.id);
                }
              })(),
              (async () => {
                const cids = [...new Set(rows.map((r) => r.customer_id).filter(Boolean))];
                if (!cids.length) return;
                const map = new Map<string, string>();
                for (const cchunk of chunk(cids, 100)) {
                  const { data: cs } = await (sb as any)
                    .from("customers")
                    .select("id, name")
                    .in("id", cchunk);
                  for (const c of cs ?? []) map.set(c.id, String(c.name ?? ""));
                }
                for (const r of rows) {
                  if (r.customer_id && map.has(r.customer_id)) r._customer = map.get(r.customer_id);
                }
              })(),
              (async () => {
                const uids = [...new Set(rows.map((r) => r.user_id).filter(Boolean))];
                if (!uids.length) return;
                const map = new Map<string, string>();
                for (const uchunk of chunk(uids, 100)) {
                  const { data: us } = await (sb as any)
                    .from("users")
                    .select("id, name")
                    .in("id", uchunk);
                  for (const u of us ?? []) map.set(u.id, String(u.name ?? ""));
                }
                for (const r of rows) {
                  if (r.user_id && map.has(r.user_id)) r._user = map.get(r.user_id);
                }
              })(),
            ]);
          }
        } catch (_e) {
          /* enrichissement indisponible → champs absents, jamais inventés */
        }

        return json({
          data: rows.map((r) => {
            const cpy: any = { ...r };
            delete cpy.customer_id;
            delete cpy.user_id;
            return cpy;
          }),
          meta: { total: count ?? 0, page, limit },
        });
      }
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  if (path === "sales" && req.method === "POST") {
    try {
      const body = await req.json().catch(() => ({}));
      const branchId = body.branchId ?? body.branch_id;
      const rawSaleType: string = body.saleType ?? body.sale_type ?? "pos";
      // Aligne sur le CHECK de 007_sales.sql : sale_type IN
      // ('pos','credit','online','reservation'). 'cash' n'est PAS une valeur
      // autorisée (c'est un moyen de paiement, pas un type de vente) : on le
      // mappe sur 'pos' pour éviter une violation de contrainte lors de
      // l'INSERT. Sans ce mapping, un client envoyant saleType:'cash' voyait
      // sa vente refusée par la base.
      const saleType = ({ pos: "pos", cash: "pos", credit: "credit", online: "online", reservation: "reservation" } as Record<string, string>)[rawSaleType] ?? "pos";
      const items: any[] = Array.isArray(body.items) ? body.items : [];
      const payments: any[] = Array.isArray(body.payments) ? body.payments : [];
      const customerId = body.customerId ?? body.customer_id ?? body.client_id ?? null;
      const notes = body.notes ?? null;

      /* Remise globale (panier) : le frontend Flutter envoie
         discount_percent (0-100) ou discount_amount (>=0). La règle métier
         (pos_models.dart) : globalDiscount = subtotal * percent/100 si
         percent>0, sinon amount ; total = subtotal + tvaTotal - globalDiscount.
         Validation stricte : rejet de valeurs négatives, non numériques ou
         excessives (>100% pour percent, > subtotal+tva pour amount). */
      const rawGlobalDiscPct = Number(body.discount_percent ?? body.global_discount_percent ?? 0);
      const rawGlobalDiscAmt = Number(body.discount_amount ?? body.global_discount_amount ?? 0);
      if (!Number.isFinite(rawGlobalDiscPct) || rawGlobalDiscPct < 0 || rawGlobalDiscPct > 100) {
        return json(
          { error: { code: "VALIDATION", message: "discount_percent invalide (0-100 attendu)" } },
          400,
        );
      }
      if (!Number.isFinite(rawGlobalDiscAmt) || rawGlobalDiscAmt < 0) {
        return json(
          { error: { code: "VALIDATION", message: "discount_amount invalide (>=0 attendu)" } },
          400,
        );
      }
      if (!branchId) {
        return json({ error: { code: "VALIDATION", message: "branchId requis" } }, 400);
      }
      if (items.length === 0) {
        return json({ error: { code: "VALIDATION", message: "Aucun article dans la vente" } }, 400);
      }

      // Utilisateur connecté (sub du JWT) → user_id de public.users.
      const userId = await currentUserId(req);
      if (!userId) {
        return json(
          { error: { code: "UNAUTHORIZED", message: "Identité absente du JWT" } },
          401,
        );
      }

      // Coordonnées médicaments (coût, TVA) — aucune donnée inventée.
      const medIds = [...new Set(items.map((i: any) => i.medication_id))];
      const { data: meds } = await sb
        .from("medications")
        .select("id, name, price_purchase, price_sale, tva_rate, is_parapharmacie")
        .eq("pharmacy_id", pid)
        .in("id", medIds);
      const medMap = new Map((meds ?? []).map((m: any) => [m.id, m]));

      // Taux TVA par défaut de la pharmacie (Paramètres → Fiscalité) :
      // appliqué uniquement quand le produit n'a pas de taux propre.
      const { data: pharmacyRow } = await sb
        .from("pharmacies")
        .select("settings")
        .eq("id", pid)
        .maybeSingle();
      const tvaDefaults = (pharmacyRow?.settings as any)?.tva ?? {};
      /* FIX POS (13/10) : 0 est une TVA VALIDE (médicaments génériques),
         jamais un « manquant ». L'ancien `Number(fallback ?? 20) || 20`
         retournait 20 pour tva_rate=0 (0 || 20 = 20) → total serveur +20 %
         vs total affiché par le client (TVA 0) → paiement incohérent.
         Règle : tva_rate du médicament si numérique >= 0, sinon défaut
         pharmacie (settings.tva), sinon 0. */
      const defaultTvaFor = (med: any): number => {
        const t = Number(med?.tva_rate);
        if (Number.isFinite(t) && t >= 0) return t;
        const isPara = med?.is_parapharmacie === true;
        const fallback = Number(
          isPara ? tvaDefaults.parapharmacie : tvaDefaults.medication,
        );
        return Number.isFinite(fallback) && fallback >= 0 ? fallback : 0;
      };

      // Lots disponibles par médicament (FIFO : péremption la plus proche),
      // via les balances de stock de la succursale.
      const { data: stockRows } = await sb
        .from("stock_balances")
        .select("medication_id, lot_id, quantity, lots!inner(expiry_date)")
        .eq("pharmacy_id", pid)
        .eq("branch_id", branchId)
        .gt("quantity", 0)
        .in("medication_id", medIds);
      const lotByMed = new Map<string, string | null>();
      /* lots!inner(expiry_date) : PostgREST renvoie un objet (many-to-one)
         ou un tableau selon direction FK — accessor tolérant, typé sans any. */
      const lotExpOf = (l: unknown): string | null => {
        if (Array.isArray(l)) return (l[0] as { expiry_date?: string })?.expiry_date ?? null;
        return (l as { expiry_date?: string })?.expiry_date ?? null;
      };
      for (const s of stockRows ?? []) {
        const cur = lotByMed.get(s.medication_id);
        if (!cur && Number(s.quantity) > 0) {
          lotByMed.set(s.medication_id, s.lot_id);
        } else if (cur && lotExpOf(s.lots)) {
          const curExp = lotExpOf((stockRows ?? []).find((x: { lot_id?: string }) => x.lot_id === cur)?.lots);
          const nextExp = lotExpOf(s.lots);
          if (!curExp || (nextExp && new Date(nextExp) < new Date(curExp))) {
            lotByMed.set(s.medication_id, s.lot_id);
          }
        }
      }

      let subtotal = 0, discountTotal = 0, taxTotal = 0, costTotal = 0, lineCount = 0;
      // Règle TTC : helpers financiers locaux (identiques à calculations.dart).
      const round2 = (v: number): number => Math.round(v * 100) / 100;
      const includedVat = (ttc: number, ratePct: number): number => {
        if (ttc <= 0 || ratePct <= 0) return 0;
        return round2(ttc - ttc / (1 + ratePct / 100));
      };
      const vatLines: Array<{ netTtc: number; tvaRate: number }> = [];
      const rows: any[] = [];
      for (const it of items) {
        const med = medMap.get(it.medication_id);
        if (!med) {
          return json(
            { error: { code: "INVALID_ITEM", message: `Médicament ${it.medication_id} introuvable` } },
            400,
          );
        }
        const qty = Number(it.quantity ?? 0);
        const unitPrice = Number(it.unit_price ?? med.price_sale ?? 0);
        const discountPct = Number(it.discount ?? 0);
        if (qty <= 0) continue;
        // RÈGLE VALIDÉE 19/11/2026 : PPV = prix TTC. La remise s'applique au
        // TTC, puis la TVA est extraite de la base taxable après remise, au
        // taux propre du produit. Aucune TVA ajoutée, aucun taux unique.
        const grossTtc = unitPrice * qty;
        const discountAmt = grossTtc * (Math.min(100, Math.max(0, discountPct)) / 100);
        const netTtc = round2(grossTtc - discountAmt);
        const tvaRate = defaultTvaFor(med);
        const cost = Number(med.price_purchase ?? 0) * qty;
        subtotal += netTtc;
        discountTotal += discountAmt;
        costTotal += cost;
        lineCount += qty;
        vatLines.push({ netTtc, tvaRate });
        rows.push({
          medication_id: med.id,
          lot_id: lotByMed.get(med.id) ?? null,
          quantity: qty,
          unit_price: unitPrice,
          cost_price: Number(med.price_purchase ?? 0),
          tva_rate: tvaRate,
          discount: discountPct,
          line_total: netTtc,
        });
      }
      if (rows.length === 0) {
        return json({ error: { code: "VALIDATION", message: "Aucun article valide" } }, 400);
      }
      // Remise globale : assise sur le TTC net après remises de ligne,
      // plafonnée au TTC (jamais subtotal + TVA).
      let globalDiscount = 0;
      if (rawGlobalDiscPct > 0) {
        globalDiscount = subtotal * (rawGlobalDiscPct / 100);
      } else if (rawGlobalDiscAmt > 0) {
        globalDiscount = rawGlobalDiscAmt;
      }
      globalDiscount = round2(Math.min(globalDiscount, subtotal));
      const netAfterGlobal = round2(subtotal - globalDiscount);
      // TVA incluse recalculée APRÈS remise globale, répartie au prorata
      // de chaque ligne, avec le taux de cette ligne.
      if (netAfterGlobal > 0 && subtotal > 0) {
        for (const l of vatLines) {
          if (l.netTtc <= 0) continue;
          const share = (l.netTtc / subtotal) * netAfterGlobal;
          taxTotal += includedVat(share, l.tvaRate);
        }
        taxTotal = round2(taxTotal);
      }
      // Le montant à payer est le TTC net : c'est aussi le montant encaissé.
      const total = netAfterGlobal;
      const discountTotalAll = round2(discountTotal + globalDiscount);
      const paidAmount =
        payments.reduce((s: number, p: any) => s + Number(p.amount ?? 0), 0);
      const changeAmount = Math.max(0, paidAmount - total);
      const paymentMethod = payments[0]?.method ?? "cash";
      /* Validation du paiement (fix 15/10) : une vente comptée (pos, cash,
         online) ne peut être acceptée pour moins que son total TTC — avant
         ce contrôle un sous-paiement silencieux passait (35 encaissés pour
         42 dus, le reste en « monnaie » nulle). Les ventes à crédit (solde
         facturé) et les réservations (acompte) sont exemptées à dessein.
         Tolérance d'arrondi identique au client Flutter (+0.009). */
      for (const p of payments) {
        const amt = Number(p.amount ?? 0);
        if (!Number.isFinite(amt) || amt < 0) {
          return json(
            { error: { code: "VALIDATION", message: "Montant de paiement invalide (>= 0 attendu)" } },
            400,
          );
        }
      }
      if (
        ["pos", "cash", "online"].includes(saleType) &&
        paidAmount + 0.009 < total
      ) {
        return json(
          {
            error: {
              code: "PAYMENT_INSUFFISANT",
              message: `Montant encaissé (${paidAmount.toFixed(2)}) inférieur au total TTC (${total.toFixed(2)})`,
            },
          },
          400,
        );
      }

      // Numéro de vente séquentiel atomique par pharmacie (FN next_number,
      // INSERT .. ON CONFLICT DO UPDATE : sans collision concurrente).
      // Echec = refus explicite de la vente, jamais de repli timestamp
      // (la numerotation doit rester sequentielle et auditable).
      const { data: numberData, error: numErr } = await sb.rpc("fn_next_number", {
        p_pharmacy: pid,
        p_prefix: "POS",
      });
      const number = (numberData as unknown as string | null) ?? null;
      if (numErr || !number) {
        console.error("[sales] next_number:", numErr?.message ?? "null");
        return json(
          {
            error: {
              code: "NUMBERING_FAILED",
              message: "Numerotation des ventes indisponible — vente annulee",
            },
          },
          500,
        );
      }

      // Idempotence hors-ligne : le client fournit un identifiant unique de
      // vente. Si elle existe déjà (rejeu réseau), on renvoie la vente
      // existante SANS recréer (jamais de double transaction).
      const clientSaleId: string | null =
        (body.clientSaleId ?? body.client_sale_id ?? null) || null;
      if (clientSaleId) {
        const { data: existingSale } = await sb
          .from("sales")
          .select("id, number, total")
          .eq("pharmacy_id", pid)
          .eq("client_sale_id", clientSaleId)
          .maybeSingle();
        if (existingSale) {
          return json({
            data: {
              id: existingSale.id,
              number: existingSale.number,
              total: existingSale.total,
              lineCount,
              duplicate: true,
            },
          });
        }
      }

      // Session de caisse ouverte sur cette succursale : chaque vente est
      // automatiquement rattachée à la session courante (journal de caisse).
      const { data: openSession } = await sb
        .from("cash_sessions")
        .select("id")
        .eq("pharmacy_id", pid)
        .eq("branch_id", branchId)
        .eq("status", "OUVERTE")
        .order("opened_at", { ascending: false })
        .limit(1)
        .maybeSingle();

      // 1) Vente
      const { data: sale, error: saleErr } = await sb
        .from("sales")
        .insert({
          pharmacy_id: pid,
          branch_id: branchId,
          user_id: userId,
          customer_id: customerId,
          number,
          sale_type: saleType,
          status: "completed",
          subtotal: Number(subtotal.toFixed(2)),
          discount_total: Number(discountTotalAll.toFixed(2)),
          tax_total: Number(taxTotal.toFixed(2)),
          total: Number(total.toFixed(2)),
          cost_total: Number(costTotal.toFixed(2)),
          paid_amount: Number(paidAmount.toFixed(2)),
          change_amount: Number(changeAmount.toFixed(2)),
          payment_method: paymentMethod,
          cash_session_id: openSession?.id ?? null,
          client_sale_id: clientSaleId,
          notes,
        })
        .select()
        .single();
      if (saleErr) {
        console.error("[sales] insert error:", saleErr.message);
        return json({ error: { code: "SALE_FAILED", message: saleErr.message } }, 400);
      }

      // 2) Lignes + décrément stock (déclenché par le trigger fn_apply_stock_movement
      //    à l'insertion du stock_movement de type 'sale').
      //    PostgREST n'offre pas de transaction : en cas d'échec on
      //    COMPENSE par des mouvements inverses (ledger honest) puis on
      //    supprime la vente — jamais de vente facturée sans mouvement.
      const applied: Array<{ medication_id: string; lot_id: string | null; quantity: number; unit_cost: unknown }> = [];
      const compensateSale = async (reason: string, code: string, httpStatus: number) => {
        for (const m of applied) {
          await sb.from("stock_movements").insert({
            pharmacy_id: pid,
            branch_id: branchId,
            medication_id: m.medication_id,
            lot_id: m.lot_id,
            movement_type: "inventory_in",
            quantity: Math.abs(Number(m.quantity)),
            unit_cost: m.unit_cost,
            reference_type: "sale_compensation",
            reference_id: sale.id,
            user_id: userId,
            notes: `Compensation ${number} : ${reason}`,
          });
        }
        await sb.from("sale_items").delete().eq("sale_id", sale.id);
        await sb.from("sales").delete().eq("id", sale.id);
        return json({ error: { code, message: reason } }, httpStatus);
      };
      for (const r of rows) {
        const { error: itemErr } = await sb.from("sale_items").insert({
          pharmacy_id: pid,
          sale_id: sale.id,
          ...r,
          unit_cost: Number(r.cost_price ?? 0),
          discount_percent: Number(r.discount ?? 0),
          tax_rate: Number(r.tva_rate ?? 0),
          line_total: Number(r.line_total ?? 0),
        });
        if (itemErr) {
          console.error("[sales] sale_items error:", itemErr.message);
          return await compensateSale(
            `Échec de la ligne article : ${itemErr.message}`,
            "SALE_FAILED",
            400,
          );
        }
        const { error: mvErr } = await sb.from("stock_movements").insert({
          pharmacy_id: pid,
          branch_id: branchId,
          medication_id: r.medication_id,
          lot_id: r.lot_id,
          movement_type: "sale",
          quantity: Number(r.quantity) * -1,
          unit_cost: r.cost_price,
          reference_type: "sale",
          reference_id: sale.id,
          user_id: userId,
          notes: `Vente ${number}`,
        });
        if (mvErr) {
          // Le trigger a refusé (solde anti-negatif ou type invalide) :
          // AUCUN stock n'a bougé pour cette ligne (AFTER INSERT annulé).
          console.error("[sales] stock_movements error:", mvErr.message);
          return await compensateSale(
            `Stock insuffisant ou mouvement refusé : ${mvErr.message}`,
            "STOCK_INSUFFISANT",
            409,
          );
        }
        applied.push({
          medication_id: r.medication_id,
          lot_id: r.lot_id ?? null,
          quantity: Number(r.quantity) * -1,
          unit_cost: r.cost_price,
        });
      }

      /* Contrôle de cohérence TVA : compare le total Edge (calculé avec le
         vraie tva_rate de chaque médicament) à la somme des line_total
         générés par la base. Migration appliquée (15/10) : DEFAULT 20 supprimé
         + trigger trg_sale_item_tax_from_product — l'écart doit être nul ; un
         écart résiduel signalerait une régression et reste loggé. */
      try {
        const { data: liRows } = await sb
          .from("sale_items")
          .select("line_total")
          .eq("sale_id", sale.id);
        const dbLineSum = (liRows ?? []).reduce(
          (s: number, r: any) => s + Number(r.line_total ?? 0),
          0,
        );
        const edgeLineSum = subtotal + taxTotal;
        if (Math.abs(dbLineSum - edgeLineSum) > 0.011) {
          console.warn(
            `[sales] TVA_DIVERGENCE sale=${sale.id} edge=${edgeLineSum.toFixed(2)} db=${dbLineSum.toFixed(2)} — divergence inattendue (trigger trg_sale_item_tax_from_product actif)`,
          );
        }
      } catch (_) {
        /* contrôle best-effort : ne bloque jamais la vente */
      }

      // 3) Paiements
      for (const p of payments) {
        const { error: payErr } = await sb.from("payments").insert({
          pharmacy_id: pid,
          sale_id: sale.id,
          customer_id: customerId,
          method: p.method ?? "cash",
          amount: Number(p.amount ?? 0),
          status: "completed",
          received_by: userId,
          reference: p.reference ?? null,
          card_type: p.cardType ?? p.card_type ?? null,
        });
        if (payErr) {
          console.error("[sales] payments error:", payErr.message);
          return await compensateSale(
            `Échec du paiement : ${payErr.message}`,
            "PAYMENT_FAILED",
            400,
          );
        }
      }

      /* Facture (contrat Express _createInvoice) : vente crédit OU
         demande explicite generateInvoice sur un paiement. Insertion
         best-effort APRES commit de la vente (PostgREST sans
         transaction) : un échec facture est loggé mais ne remet jamais
         en cause la vente déjà committée — les stocks sont déjà sortis. */
      const wantsInvoice =
        saleType === "credit" ||
        payments.some((p: any) => p?.generateInvoice || p?.generate_invoice);
      if (wantsInvoice) {
        try {
          const { data: facNumber, error: facErr } = await sb.rpc(
            "fn_next_number",
            { p_pharmacy: pid, p_prefix: "FAC" },
          );
          if (facErr || !facNumber) {
            console.error("[sales] FAC numbering:", facErr?.message ?? "null");
          } else {
            const dueD = new Date();
            dueD.setDate(dueD.getDate() + 30);
            const { error: invErr } = await sb.from("invoices").insert({
              pharmacy_id: pid,
              branch_id: branchId,
              sale_id: sale.id,
              customer_id: customerId,
              number: facNumber as unknown as string,
              type: "invoice",
              issue_date: new Date().toISOString().slice(0, 10),
              due_date: dueD.toISOString().slice(0, 10),
              subtotal: Number(subtotal.toFixed(2)),
              tax_total: Number(taxTotal.toFixed(2)),
              total: Number(total.toFixed(2)),
              paid_amount: Number(paidAmount.toFixed(2)),
              status: paidAmount >= total ? "paid" : "unpaid",
              created_by: userId,
            });
            if (invErr) console.error("[sales] invoice create:", invErr.message);
          }
        } catch (eInv) {
          console.error("[sales] invoice exception:", String(eInv));
        }
      }

      return json({
        data: {
          id: sale.id,
          number: sale.number,
          total: sale.total,
          lineCount,
        },
      });
    } catch (e) {
      console.error("[sales] exception:", String(e));
      return json({ error: { code: "SALE_ERROR", message: String(e) } }, 500);
    }
  }

  /* ==== CREATION COMMANDE (POST /purchases/orders) ====
     Le proxy générique échouait (PGRST204 : branchId/supplierId camelCase)
     et ne persistait jamais les items[]. Route transactionnelle complète. */
  if (path === "purchases/orders" && req.method === "POST") {
    const body = await req.json().catch(() => ({})) as any;
    const branchId = body.branchId ?? body.branch_id;
    const supplierId = body.supplierId ?? body.supplier_id;
    const expectedDate = body.expectedDate ?? body.expected_date ?? null;
    const items: any[] = Array.isArray(body.items) ? body.items : [];
    if (!branchId || !supplierId || !items.length)
      return json(
        { error: { code: "VALIDATION", message: "branchId, supplierId et items requis" } },
        400,
      );
    const userId = await currentUserId(req);
    // Numéro de commande séquentiel par pharmacie.
    const { data: last } = await sb
      .from("purchase_orders").select("number")
      .eq("pharmacy_id", pid).order("created_at", { ascending: false }).limit(1).maybeSingle();
    const seq = last?.number ? (parseInt(String(last.number).replace(/\D/g, ""), 10) || 0) + 1 : 1;
    const number = `CMD-${String(seq).padStart(5, "0")}`;
    let subtotal = 0, taxTotal = 0;
    for (const it of items) {
      const qty = Number(it.quantity ?? it.quantity_ordered ?? 0);
      const cost = Number(it.unit_cost ?? 0);
      const tva = Number(it.tva_rate ?? it.tax_rate ?? 0);
      const disc = Number(it.discount ?? 0);
      const line = qty * cost * (1 - disc / 100);
      subtotal += line;
      taxTotal += line * (tva / 100);
    }
    const total = subtotal + taxTotal;
    const { data: order, error: oErr } = await sb.from("purchase_orders").insert({
      branch_id: branchId, supplier_id: supplierId, number,
      status: "draft", expected_date: expectedDate,
      subtotal, tax_total: taxTotal, total,
      notes: body.notes ?? null, created_by: userId ?? null, pharmacy_id: pid,
    }).select().single();
    if (oErr) return json({ error: { code: "CREATE_FAILED", message: oErr.message } }, 400);
    // Lignes de commande (purchase_order_items).
    const rows = items.map((it) => ({
      pharmacy_id: pid, order_id: order.id, purchase_order_id: order.id,
      medication_id: it.medication_id,
      quantity_ordered: Number(it.quantity ?? it.quantity_ordered ?? 0),
      unit_cost: Number(it.unit_cost ?? 0),
      tva_rate: Number(it.tva_rate ?? it.tax_rate ?? 0),
      tax_rate: Number(it.tax_rate ?? it.tva_rate ?? 0),
      discount: Number(it.discount ?? 0),
    }));
    const { error: iErr } = await sb.from("purchase_order_items").insert(rows);
    if (iErr) return json({ error: { code: "ITEMS_FAILED", message: iErr.message } }, 400);
    return json({ data: order }, 201);
  }

  /* ==== PAIEMENT FOURNISSEUR (POST /suppliers/:id/payments) ==== */
  const mSupPay = path.match(/^suppliers\/([0-9a-f-]{36})\/payments$/i);
  if (mSupPay && req.method === "POST") {
    const supplierId = mSupPay[1];
    const body = await req.json().catch(() => ({})) as any;
    const amount = Number(body.amount ?? 0);
    if (!(amount > 0))
      return json({ error: { code: "VALIDATION", message: "montant > 0 requis" } }, 400);
    const userId = await currentUserId(req);
    const { data, error } = await sb.from("supplier_payments").insert({
      supplier_id: supplierId, amount,
      payment_date: body.payment_date ?? new Date().toISOString().slice(0, 10),
      method: body.method ?? "cash", reference: body.reference ?? null,
      notes: body.notes ?? null, created_by: userId ?? null, pharmacy_id: pid,
    }).select().single();
    if (error) return json({ error: { message: error.message } }, 400);
    return json({ data }, 201);
  }

  /* ==== PORTAGE BACKEND NODE — PURCHASES/RECEIVE (1/3) ==== */
  let mm: RegExpMatchArray | null;
  mm = path.match(/^purchases\/orders\/([0-9a-f-]{36})\/receive$/i);
  if (mm && req.method === "POST") {
    const orderId = mm[1];
    const body = await req.json().catch(() => ({}) as any);
    const items: any[] = Array.isArray(body.items) ? body.items : [];
    const branchId = body.branchId ?? body.branch_id;
    if (!branchId || !items.length)
      return json(
        { error: { code: "VALIDATION", message: "branchId + items requis" } },
        400,
      );
    const { data: order } = await sb
      .from("purchase_orders")
      .select("*")
      .eq("id", orderId)
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!order)
      return json(
        { error: { code: "NOT_FOUND", message: "Commande introuvable" } },
        404,
      );
    if (order.status === "cancelled")
      return json(
        { error: { code: "CANCELLED", message: "Commande annulée" } },
        409,
      );

    // Utilisateur connecté (sub du JWT) → public.users (même pattern que /sales).
    const userIdR = await currentUserId(req);

    /* Nom reel du parametre : p_pharmacy (pas p_pharmacy_id). Le compteur
       est atomique par pharmacie+annee (INSERT .. ON CONFLICT DO UPDATE) :
       pas de collision en cas d'appels simultanes, peristant, derive de la
       session serveur (jamais d'une valeur client). Echec = erreur
       explicite, JAMAIS de repli timestamp (numerotation non sequentielle). */
    const { data: numData, error: numErr } = await sb.rpc("fn_next_number", {
      p_pharmacy: pid,
      p_prefix: "RCP",
    });
    const number = (numData as unknown as string | null) ?? null;
    if (numErr || !number) {
      console.error("[receive] next_number:", numErr?.message ?? "null");
      return json(
        {
          error: {
            code: "NUMBERING_FAILED",
            message: "Numerotation des receptions indisponible — reception annulee",
          },
        },
        500,
      );
    }

    const { data: reception, error: recErr } = await sb
      .from("purchase_receptions")
      .insert({
        pharmacy_id: pid,
        order_id: orderId,
        branch_id: branchId,
        number,
        notes: body.notes ?? null,
        received_by: userIdR,
      })
      .select()
      .single();
    if (recErr)
      return json(
        { error: { code: "RECEPTION_FAILED", message: recErr.message } },
        400,
      );

    const medIds = [...new Set(items.map((i: any) => i.medication_id))];
    const { data: oiRows } = await sb
      .from("purchase_order_items")
      .select("*")
      .eq("purchase_order_id", orderId)
      .in("medication_id", medIds);

    for (const it of items) {
      let oi = (oiRows ?? []).find(
        (o: any) => o.medication_id === it.medication_id,
      );
      if (!oi) {
        // PRODUIT SUPPLÉMENTAIRE (non prévu) : ligne d'ordre créée
        // commandé = reçu, pour garder la traçabilité complète.
        const { data: created, error: oiErr } = await sb
          .from("purchase_order_items")
          .insert({
            purchase_order_id: orderId,
            pharmacy_id: pid,
            medication_id: it.medication_id,
            quantity_ordered: Number(it.quantity),
            quantity_received: 0,
            unit_cost: Number(it.cost_price ?? 0),
            tax_rate: Number(it.tva_rate ?? 0),
            discount_percent: 0,
          })
          .select()
          .single();
        if (oiErr)
          return json(
            { error: { code: "EXTRA_ITEM_FAILED", message: oiErr.message } },
            400,
          );
        oi = created;
      }
      const already = Number(oi.quantity_received ?? 0);
      if (already + Number(it.quantity) > Number(oi.quantity_ordered)) {
        return json(
          {
            error: {
              code: "OVER_RECEIPT",
              message: `Réception trop importante pour ${it.medication_id} (déjà reçu : ${already})`,
            },
          },
          409,
        );
      }

      // Lot existant ou création.
      const lotNumber = String(it.lot_number ?? "").trim();
      let lotId: string | null = null;
      if (lotNumber) {
        const { data: existingLot } = await sb
          .from("lots")
          .select("id")
          .eq("pharmacy_id", pid)
          .eq("medication_id", it.medication_id)
          .ilike("lot_number", lotNumber)
          .maybeSingle();
        if (existingLot) {
          lotId = existingLot.id;
        } else {
          const { data: newLot, error: lotErr } = await sb
            .from("lots")
            .insert({
              pharmacy_id: pid,
              medication_id: it.medication_id,
              supplier_id: order.supplier_id,
              lot_number: lotNumber,
              expiry_date: it.expiry_date ?? null,
              cost_price: Number(it.cost_price ?? oi.unit_cost ?? 0),
            })
            .select("id")
            .single();
          if (lotErr)
            return json(
              { error: { code: "LOT_FAILED", message: lotErr.message } },
              400,
            );
          lotId = newLot.id;
        }
      }

      const { error: riErr } = await sb
        .from("purchase_reception_items")
        .insert({
          pharmacy_id: pid,
          reception_id: reception.id,
          order_item_id: oi.id,
          medication_id: it.medication_id,
          lot_id: lotId,
          quantity: Number(it.quantity),
          expiry_date: it.expiry_date ?? null,
          cost_price: Number(it.cost_price ?? oi.unit_cost ?? 0),
        });
      if (riErr)
        return json(
          { error: { code: "RECEPTION_ITEM_FAILED", message: riErr.message } },
          400,
        );

      await sb
        .from("purchase_order_items")
        .update({ quantity_received: already + Number(it.quantity) })
        .eq("id", oi.id);

      // Mouvement de stock RÉEL (le trigger met à jour stock_balances).
      await sb.from("stock_movements").insert({
        pharmacy_id: pid,
        branch_id: branchId,
        medication_id: it.medication_id,
        lot_id: lotId,
        movement_type: "purchase_receipt",
        quantity: Number(it.quantity),
        unit_cost: Number(it.cost_price ?? oi.unit_cost ?? 0),
        reference_type: "purchase_reception",
        reference_id: reception.id,
        user_id: userIdR,
        notes: `Réception ${number}`,
      });
    }

    // Statut de la commande : received / partial.
    const { data: allItems } = await sb
      .from("purchase_order_items")
      .select("quantity_ordered, quantity_received")
      .eq("purchase_order_id", orderId);
    const fully = (allItems ?? []).every(
      (o: any) => Number(o.quantity_received) >= Number(o.quantity_ordered),
    );
    const anyRec = (allItems ?? []).some(
      (o: any) => Number(o.quantity_received) > 0,
    );
    const newStatus = fully ? "received" : anyRec ? "partial" : order.status;
    await sb
      .from("purchase_orders")
      .update({ status: newStatus, received_date: new Date().toISOString() })
      .eq("id", orderId);
    return json({
      data: { id: reception.id, number, order_status: newStatus },
    });
  }

  /* ==== STATUT COMMANDE (POST /purchases/orders/:id/status) ==== */
  const mPoStatus = path.match(/^purchases\/orders\/([0-9a-f-]{36})\/status$/i);
  if (mPoStatus && req.method === "POST") {
    const orderId = mPoStatus[1];
    const poBody = await req.json().catch(() => ({})) as any;
    const status = poBody.status;
    const allowed = ["draft", "sent", "confirmed", "partial", "received", "returned", "cancelled"];
    if (!allowed.includes(status))
      return json({ error: { code: "VALIDATION", message: `statut invalide: ${status}` } }, 400);
    const { data: upd, error } = await sb.from("purchase_orders")
      .update({ status, updated_at: new Date().toISOString() })
      .eq("id", orderId).eq("pharmacy_id", pid).select().maybeSingle();
    if (error) return json({ error: { message: error.message } }, 400);
    if (!upd) return json({ error: { code: "NOT_FOUND", message: "Commande introuvable" } }, 404);
    return json({ data: upd });
  }

  /* ==== PORTAGE — DÉTAIL COMMANDE (avec items) ==== */
  mm = path.match(/^purchases\/orders\/([0-9a-f-]{36})$/i);
  if (mm && req.method === "GET") {
    const { data: order } = await sb
      .from("purchase_orders")
      .select(
        "*, suppliers(name), branches(name), users(first_name, last_name)",
      )
      .eq("id", mm[1])
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!order)
      return json(
        { error: { code: "NOT_FOUND", message: "Commande introuvable" } },
        404,
      );
    const { data: items } = await sb
      .from("purchase_order_items")
      .select("*, medications(name)")
      .eq("purchase_order_id", mm[1]);
    const { data: receptions } = await sb
      .from("purchase_receptions")
      .select("id, number, received_at")
      .eq("order_id", mm[1]);
    const o: any = order;
    return json({
      data: {
        ...o,
        supplier_name: o.suppliers?.name ?? null,
        branch_name: o.branches?.name ?? null,
        created_by_name: o.users
          ? `${o.users.first_name ?? ""} ${o.users.last_name ?? ""}`.trim()
          : null,
        items: (items ?? []).map((i: any) => ({
          ...i,
          medication_name: i.medications?.name ?? null,
        })),
        receptions: receptions ?? [],
      },
    });
  }

  /* ==== PORTAGE — AUDIT STOCK (sessions) ==== */
  if (path === "inventory/sessions" && req.method === "GET") {
    const { data } = await sb
      .from("inventory_sessions")
      .select("*, branches(name)")
      .eq("pharmacy_id", pid)
      .order("started_at", { ascending: false })
      .limit(50);
    return json({ data: data ?? [] });
  }

  if (path === "inventory/sessions" && req.method === "POST") {
    const bodyI = await req.json().catch(() => ({}) as any);
    const branchIdI = bodyI.branchId ?? bodyI.branch_id;
    if (!branchIdI)
      return json(
        { error: { code: "VALIDATION", message: "branchId requis" } },
        400,
      );
    const userIdI = await currentUserId(req);
    const { data: session, error: sErr } = await sb
      .from("inventory_sessions")
      .insert({
        pharmacy_id: pid,
        branch_id: branchIdI,
        started_by: userIdI,
        notes: bodyI.notes ?? null,
      })
      .select()
      .single();
    if (sErr)
      return json(
        { error: { code: "SESSION_FAILED", message: sErr.message } },
        400,
      );
    if (bodyI.withItems !== false) {
      // Instantané du stock SYSTÈME (comptage initial = quantité système).
      const { data: balances } = await sb
        .from("stock_balances")
        .select("medication_id, lot_id, quantity")
        .eq("pharmacy_id", pid)
        .eq("branch_id", branchIdI)
        .gt("quantity", 0);
      const rows = (balances ?? []).map((b: any) => ({
        pharmacy_id: pid,
        session_id: session.id,
        medication_id: b.medication_id,
        lot_id: b.lot_id,
        system_qty: Number(b.quantity),
        counted_qty: Number(b.quantity),
      }));
      if (rows.length) await sb.from("inventory_items").insert(rows);
    }
    return json({ data: { id: session.id } });
  }

  mm = path.match(/^inventory\/sessions\/([0-9a-f-]{36})$/i);
  if (mm && req.method === "GET") {
    const { data: session } = await sb
      .from("inventory_sessions")
      .select("*, branches(name)")
      .eq("id", mm[1])
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!session)
      return json(
        { error: { code: "NOT_FOUND", message: "Session introuvable" } },
        404,
      );
    const { data: items } = await sb
      .from("inventory_items")
      .select(
        "*, medications(name, barcode_ean13, price_sale), lots(lot_number, expiry_date, cost_price)",
      )
      .eq("session_id", mm[1]);
    return json({
      data: {
        ...(session as any),
        branch_name: (session as any).branches?.name ?? null,
        items: (items ?? []).map((it: any) => {
          const gap = Number(it.counted_qty) - Number(it.system_qty);
          const cost = Number(it.lots?.cost_price ?? 0);
          return {
            ...it,
            medication_name: it.medications?.name ?? null,
            lot_number: it.lots?.lot_number ?? null,
            expiry_date: it.lots?.expiry_date ?? null,
            gap,
            gap_value: gap * cost,
          };
        }),
      },
    });
  }

  mm = path.match(/^inventory\/sessions\/([0-9a-f-]{36})\/count$/i);
  if (mm && req.method === "POST") {
    const bodyCnt = await req.json().catch(() => ({}) as any);
    const { error } = await sb
      .from("inventory_items")
      .update({ counted_qty: Number(bodyCnt.countedQty ?? 0) })
      .eq("id", bodyCnt.itemId)
      .eq("pharmacy_id", pid)
      .eq("is_adjusted", false);
    if (error)
      return json(
        { error: { code: "COUNT_FAILED", message: error.message } },
        400,
      );
    return json({ data: { id: bodyCnt.itemId } });
  }

  mm = path.match(/^inventory\/sessions\/([0-9a-f-]{36})\/close$/i);
  if (mm && req.method === "POST") {
    // Validation pharmacien : permission inventory:approve exigée
    // (super admin ou profil sans rôle → autorisé, comme le backend Node).
    const { allowed: allowedC, userId: userIdC } = await hasPermission(
      sb,
      req,
      "inventory:approve",
    );
    if (!allowedC)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Permission inventory:approve requise (pharmacien).",
          },
        },
        403,
      );

    const { data: sessionC } = await sb
      .from("inventory_sessions")
      .select("*")
      .eq("id", mm[1])
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!sessionC)
      return json(
        { error: { code: "NOT_FOUND", message: "Session introuvable" } },
        404,
      );
    if (sessionC.status !== "open")
      return json(
        { error: { code: "CLOSED", message: "Session déjà clôturée" } },
        409,
      );
    const { data: gaps } = await sb
      .from("inventory_items")
      .select("*, lots(cost_price)")
      .eq("session_id", mm[1])
      .eq("is_adjusted", false);
    let corrections = 0;
    for (const it of gaps ?? []) {
      const diff = Number(it.counted_qty) - Number(it.system_qty);
      if (diff === 0) continue;
      await sb.from("stock_movements").insert({
        pharmacy_id: pid,
        branch_id: sessionC.branch_id,
        medication_id: it.medication_id,
        lot_id: it.lot_id,
        movement_type: diff > 0 ? "inventory_in" : "inventory_out",
        quantity: Math.abs(diff),
        unit_cost: Number(it.lots?.cost_price ?? 0),
        reference_type: "inventory_session",
        reference_id: sessionC.id,
        user_id: userIdC,
        notes: "Correction inventaire validée",
      });
      await sb
        .from("inventory_items")
        .update({ is_adjusted: true })
        .eq("id", it.id);
      corrections++;
    }
    const bodyC = await req.json().catch(() => ({}) as any);
    await sb
      .from("inventory_sessions")
      .update({
        status: "closed",
        closed_by: userIdC,
        closed_at: new Date().toISOString(),
        notes: bodyC.notes ?? sessionC.notes,
      })
      .eq("id", sessionC.id);
    return json({ data: { corrections } });
  }

  /* ===========================================================
     CAISSE — sessions (ouverture / journal / fermeture / écart)
     =========================================================== */
  if (path === "cash-sessions/open" && req.method === "GET") {
    const branchQ = (url.searchParams.get("branchId") ?? "").toLowerCase();
    let q = sb
      .from("cash_sessions")
      .select("*, branches(name), users!cash_sessions_user_id_fkey(first_name, last_name)")
      .eq("pharmacy_id", pid)
      .eq("status", "OUVERTE")
      .order("opened_at", { ascending: false })
      .limit(1);
    if (branchQ) q = q.eq("branch_id", branchQ);
    const { data: sess, error: sessErr } = await q.maybeSingle();
    if (sessErr) {
      return json({ error: { code: "SESSION_FETCH_FAILED", message: sessErr.message } }, 500);
    }
    if (!sess) return json({ data: null });
    const { data: salesRows } = await sb
      .from("sales")
      .select("id, total, payment_method")
      .eq("cash_session_id", sess.id);
    const saleIds = (salesRows ?? []).map((s: any) => s.id);
    let payRows: any[] = [];
    if (saleIds.length) {
      const { data: pr } = await sb
        .from("payments")
        .select("method, card_type, amount")
        .in("sale_id", saleIds);
      payRows = pr ?? [];
    }
    const { data: events } = await sb
      .from("cash_session_events")
      .select("event_type, amount, method, note, created_at")
      .eq("session_id", sess.id)
      .order("created_at", { ascending: false })
      .limit(100);
    const sum = (arr: any[], f: (x: any) => boolean) =>
      arr.filter(f).reduce((s: number, x: any) => s + Number(x.amount ?? 0), 0);
    const cashSales = sum(payRows, (p) => p.method === "cash");
    const visa = sum(payRows, (p) => p.method === "card" && (p.card_type ?? "").toLowerCase() === "visa");
    const mastercard = sum(payRows, (p) => p.method === "card" && (p.card_type ?? "").toLowerCase() === "mastercard");
    const other = sum(payRows, (p) => p.method !== "cash" && p.method !== "card");
    const entries = sum(events ?? [], (e) => e.event_type === "entry");
    const exits = sum(events ?? [], (e) => e.event_type === "exit");
    const refunds = sum(events ?? [], (e) => e.event_type === "refund");
    const expected =
      Number(sess.initial_cash ?? 0) + cashSales + entries - exits - refunds;
    return json({
      data: {
        session: sess,
        salesCount: (salesRows ?? []).length,
        salesTotal: (salesRows ?? []).reduce((s: number, x: any) => s + Number(x.total ?? 0), 0),
        cashSales: Number(cashSales.toFixed(2)),
        cardVisa: Number(visa.toFixed(2)),
        cardMastercard: Number(mastercard.toFixed(2)),
        otherPayments: Number(other.toFixed(2)),
        entries: Number(entries.toFixed(2)),
        exits: Number(exits.toFixed(2)),
        refunds: Number(refunds.toFixed(2)),
        expectedCash: Number(expected.toFixed(2)),
        events: events ?? [],
      },
    });
  }

  if (path === "cash-sessions" && req.method === "POST") {
    const bodyCS = await req.json().catch(() => ({}) as any);
    const branchCS = bodyCS.branchId ?? bodyCS.branch_id;
    if (!branchCS)
      return json({ error: { code: "VALIDATION", message: "branchId requis" } }, 400);
    const userIdCS = await currentUserId(req);
    // Une seule session OUVERTE par succursale : pas de double ouverture.
    const { data: alreadyCS } = await sb
      .from("cash_sessions")
      .select("id")
      .eq("pharmacy_id", pid)
      .eq("branch_id", branchCS)
      .eq("status", "OUVERTE")
      .limit(1)
      .maybeSingle();
    if (alreadyCS) {
      return json(
        { error: { code: "SESSION_ALREADY_OPEN", message: "Une caisse est déjà ouverte", sessionId: alreadyCS.id } },
        409,
      );
    }
    const { data: numCS } = await sb.rpc("fn_next_number", {
      p_pharmacy: pid,
      p_prefix: "CAISSE",
    });
    const { data: sess, error: eCS } = await sb
      .from("cash_sessions")
      .insert({
        pharmacy_id: pid,
        branch_id: branchCS,
        user_id: userIdCS,
        number: numCS ?? `CAISSE-${Date.now()}`,
        initial_cash: Number(bodyCS.initialCash ?? 0),
        notes: bodyCS.notes ?? null,
      })
      .select()
      .single();
    if (eCS) return json({ error: { code: "SESSION_FAILED", message: eCS.message } }, 400);
    await sb.from("audit_logs").insert({
      pharmacy_id: pid,
      user_id: userIdCS,
      action: "cash_session_open",
      module: "cash",
      entity: "cash_sessions",
      entity_id: sess.id,
      new_values: { initial_cash: Number(bodyCS.initialCash ?? 0) },
    });
    return json({ data: sess });
  }

  mm = path.match(/^cash-sessions\/([0-9a-f-]{36})\/events$/i);
  if (mm && req.method === "POST") {
    const bodyE = await req.json().catch(() => ({}) as any);
    const type = String(bodyE.eventType ?? bodyE.event_type ?? "");
    if (!["entry", "exit", "refund", "correction"].includes(type))
      return json(
        { error: { code: "VALIDATION", message: "Type d'événement invalide" } },
        400,
      );
    const userIdE = await currentUserId(req);
    const { data: ev, error: evErr } = await sb
      .from("cash_session_events")
      .insert({
        pharmacy_id: pid,
        session_id: mm[1],
        event_type: type,
        amount: Number(bodyE.amount ?? 0),
        method: bodyE.method ?? "cash",
        note: bodyE.note ?? null,
        user_id: userIdE,
      })
      .select()
      .single();
    if (evErr) return json({ error: { code: "EVENT_FAILED", message: evErr.message } }, 400);
    return json({ data: ev });
  }

  mm = path.match(/^cash-sessions\/([0-9a-f-]{36})\/close$/i);
  if (mm && req.method === "POST") {
    const bodyX = await req.json().catch(() => ({}) as any);
    const counted = Number(bodyX.countedCash ?? bodyX.counted_cash ?? 0);
    const userIdX = await currentUserId(req);
    const { data: sessX } = await sb
      .from("cash_sessions")
      .select("*")
      .eq("id", mm[1])
      .eq("pharmacy_id", pid)
      .maybeSingle();
    if (!sessX) return json({ error: { code: "NOT_FOUND", message: "Session introuvable" } }, 404);
    if (sessX.status !== "OUVERTE")
      return json({ error: { code: "CLOSED", message: "Caisse déjà fermée" } }, 409);

    const { data: salesRows } = await sb
      .from("sales")
      .select("id, total, payment_method")
      .eq("cash_session_id", sessX.id);
    const saleIds = (salesRows ?? []).map((s: any) => s.id);
    let payRows: any[] = [];
    if (saleIds.length) {
      const { data: pr } = await sb
        .from("payments")
        .select("method, card_type, amount")
        .in("sale_id", saleIds);
      payRows = pr ?? [];
    }
    const { data: eventsX } = await sb
      .from("cash_session_events")
      .select("event_type, amount")
      .eq("session_id", sessX.id);
    const sumX = (arr: any[], f: (x: any) => boolean) =>
      arr.filter(f).reduce((s: number, x: any) => s + Number(x.amount ?? 0), 0);
    const cashSales = sumX(payRows, (p) => p.method === "cash");
    const visa = sumX(payRows, (p) => p.method === "card" && (p.card_type ?? "").toLowerCase() === "visa");
    const mastercard = sumX(payRows, (p) => p.method === "card" && (p.card_type ?? "").toLowerCase() === "mastercard");
    const other = sumX(payRows, (p) => p.method !== "cash" && p.method !== "card");
    const entriesX = sumX(eventsX ?? [], (e) => e.event_type === "entry");
    const exitsX = sumX(eventsX ?? [], (e) => e.event_type === "exit");
    const refundsX = sumX(eventsX ?? [], (e) => e.event_type === "refund");
    const expected =
      Number(sessX.initial_cash ?? 0) + cashSales + entriesX - exitsX - refundsX;
    const diff = Number((counted - expected).toFixed(2));

    const { data: closed, error: cErr } = await sb
      .from("cash_sessions")
      .update({
        status: "FERMEE",
        closed_at: new Date().toISOString(),
        closed_by: userIdX,
        expected_cash: Number(expected.toFixed(2)),
        counted_cash: Number(counted.toFixed(2)),
        difference: diff,
        totals_cash: Number(cashSales.toFixed(2)),
        totals_card_visa: Number(visa.toFixed(2)),
        totals_card_mastercard: Number(mastercard.toFixed(2)),
        totals_other: Number(other.toFixed(2)),
        notes: bodyX.notes ?? sessX.notes,
      })
      .eq("id", sessX.id)
      .select()
      .single();
    if (cErr) return json({ error: { code: "CLOSE_FAILED", message: cErr.message } }, 400);

    // Historique : audit caisse attendu vs compté (table existante).
    await sb.from("cash_audits").insert({
      pharmacy_id: pid,
      branch_id: sessX.branch_id,
      expected_cash: Number(expected.toFixed(2)),
      counted_cash: Number(counted.toFixed(2)),
      difference: diff,
      sales_total: (salesRows ?? []).reduce((s: number, x: any) => s + Number(x.total ?? 0), 0),
      payments_cash: Number(cashSales.toFixed(2)),
      payments_card: Number((visa + mastercard).toFixed(2)),
      payments_other: Number(other.toFixed(2)),
      notes: `Fermeture caisse ${sessX.number ?? ""}`.trim(),
      user_id: userIdX,
      cash_session_id: sessX.id,
    });
    await sb.from("audit_logs").insert({
      pharmacy_id: pid,
      user_id: userIdX,
      action: "cash_session_close",
      module: "cash",
      entity: "cash_sessions",
      entity_id: sessX.id,
      old_values: { status: "OUVERTE" },
      new_values: { status: "FERMEE", expected, counted, difference: diff },
    });
    return json({ data: closed });
  }

  /* ===========================================================
     MAINTENANCE — réinitialisations contrôlées (Paramètres)
     Niveau "full" volontairement NON automatisé : intervention
     manuelle exigée pour ne jamais détruire par erreur.
     =========================================================== */
  if (path === "maintenance/reset" && req.method === "POST") {
    const bodyM = await req.json().catch(() => ({}) as any);
    const level = String(bodyM.level ?? "");
    const confirmation = String(bodyM.confirmation ?? "");
    if (confirmation !== "REINITIALISER")
      return json(
        { error: { code: "VALIDATION", message: "Confirmation invalide (tapez REINITIALISER)" } },
        400,
      );
    const { allowed: allowedM, userId: userIdM } = await hasPermission(
      sb,
      req,
      "settings:edit",
    );
    if (!allowedM)
      return json(
        { error: { code: "FORBIDDEN", message: "Permission settings:edit requise" } },
        403,
      );

    if (level === "test_sales") {
      // Supprime UNIQUEMENT les ventes marquées 'VENTE-TEST' en notes.
      const { data: testSales } = await sb
        .from("sales")
        .select("id")
        .eq("pharmacy_id", pid)
        .ilike("notes", "VENTE-TEST%");
      const ids = (testSales ?? []).map((s: any) => s.id);
      if (ids.length) {
        await sb.from("stock_movements").delete().in("reference_id", ids);
        await sb.from("payments").delete().in("sale_id", ids);
        await sb.from("sales").delete().in("id", ids);
      }
      await sb.from("audit_logs").insert({
        pharmacy_id: pid,
        user_id: userIdM,
        action: "maintenance_reset_test_sales",
        module: "maintenance",
        entity: "sales",
        new_values: { deleted: ids.length },
      });
      return json({ data: { level, deletedSales: ids.length } });
    }
    if (level === "stock_zero") {
      // Quantités de stock à zéro SANS supprimer les références.
      const { data: upd, error: uErr } = await sb
        .from("stock_balances")
        .update({ quantity: 0 })
        .eq("pharmacy_id", pid)
        .select("id");
      await sb.from("audit_logs").insert({
        pharmacy_id: pid,
        user_id: userIdM,
        action: "maintenance_reset_stock",
        module: "maintenance",
        entity: "stock_balances",
        new_values: { zeroed: upd?.length ?? 0 },
      });
      if (uErr) return json({ error: { code: "RESET_FAILED", message: uErr.message } }, 400);
      return json({ data: { level, zeroed: upd?.length ?? 0 } });
    }
    return json(
      {
        error: {
          code: "VALIDATION",
          message:
            "Niveau non supporté. Réinitialisation complète : intervention manuelle requise (protection volontaire).",
        },
      },
      400,
    );
  }

  /* ==== PORTAGE — AUDIT CAISSE ==== */
  if (path === "inventory/cash-expected" && req.method === "GET") {
    const urlE = new URL(req.url);
    const day =
      urlE.searchParams.get("date") ?? new Date().toISOString().slice(0, 10);
    const { data: sales } = await sb
      .from("sales")
      .select("id, total")
      .eq("pharmacy_id", pid)
      .eq("status", "completed")
      .gte("sale_date", `${day}T00:00:00`)
      .lte("sale_date", `${day}T23:59:59`);
    const ids = (sales ?? []).map((s: any) => s.id);
    const agg = {
      salesTotal: 0,
      paymentsCash: 0,
      paymentsCard: 0,
      paymentsOther: 0,
    };
    agg.salesTotal = (sales ?? []).reduce(
      (t: number, s: any) => t + Number(s.total ?? 0),
      0,
    );
    if (ids.length) {
      const { data: pays } = await sb
        .from("payments")
        .select("method, amount")
        .in("sale_id", ids);
      for (const p of pays ?? []) {
        const a = Number(p.amount ?? 0);
        if (p.method === "cash") agg.paymentsCash += a;
        else if (p.method === "card") agg.paymentsCard += a;
        else agg.paymentsOther += a;
      }
    }
    return json({ data: { date: day, ...agg } });
  }

  if (path === "inventory/cash-audits" && req.method === "GET") {
    const { data, error } = await sb
      .from("cash_audits")
      .select("*, branches(name), users(first_name, last_name)")
      .eq("pharmacy_id", pid)
      .order("created_at", { ascending: false })
      .limit(50);
    if (error) {
      return json(
        {
          error: {
            code: "CASH_AUDITS_TABLE_MISSING",
            message:
              "Table cash_audits absente : exécutez database/schema/940_cash_audits.sql dans le SQL Editor Supabase.",
          },
        },
        400,
      );
    }
    return json({ data: data ?? [] });
  }

  /* ==========================================================/
     REFERENCE — produits (table GLOBALE : pas de pharmacy_id)
     =========================================================== */
  if (path === "reference/products" || path === "/reference/products") {
    if (req.method !== "GET")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const permProd = await hasPermission(sb, req, "reference:view");
    if (!permProd.allowed)
      return json(
        { error: { code: "FORBIDDEN", message: "Permission reference:view requise" } },
        403,
      );
    const urlP = new URL(req.url);
    const rawQ = (urlP.searchParams.get("q") ?? "").trim();
    const qP = rawQ.replace(/[,()%\\]/g, " ").trim();
    const catP = (urlP.searchParams.get("category") ?? "").trim();
    const pageP = Math.max(1, Number(urlP.searchParams.get("page") ?? 1) || 1);
    const limitP = Math.min(200, Math.max(1, Number(urlP.searchParams.get("limit") ?? 30) || 30));
    let qb = sb.from("reference_products").select("*", { count: "exact" });
    if (qP) {
      qb = qb.or(
        `name.ilike.%${qP}%,dci.ilike.%${qP}%,barcode_ean13.eq.${qP}`,
      );
    }
    if (catP) qb = qb.eq("category_code", catP);
    const offsetP = (pageP - 1) * limitP;
    const { data, error, count: totalP } = await qb
      .order("name", { ascending: true })
      .range(offsetP, offsetP + limitP - 1);
    if (error)
      return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
    return json({
      data: data ?? [],
      meta: { page: pageP, limit: limitP, total: totalP ?? 0 },
    });
  }

  /* Détail + import d'un produit de référence dans la pharmacie */
  const refProductMatch = path.match(/^\/?reference\/products\/([^/?]+)(\/import)?$/i);
  if (refProductMatch) {
    const refId = refProductMatch[1];
    const isImport = Boolean(refProductMatch[2]);

    if (req.method === "GET" && !isImport) {
      const { data, error } = await sb
        .from("reference_products")
        .select("*")
        .eq("id", refId)
        .maybeSingle();
      if (error)
        return json({ error: { code: "QUERY_FAILED", message: error.message } }, 500);
      if (!data)
        return json(
          { error: { code: "NOT_FOUND", message: "Produit de référence introuvable" } },
          404,
        );
      return json({ data });
    }

    if (req.method === "POST" && isImport) {
      const permImport = await hasPermission(sb, req, "reference:create");
      if (!permImport.allowed)
        return json(
          { error: { code: "FORBIDDEN", message: "Permission reference:create requise" } },
          403,
        );

      const { data: refProd, error: refErr } = await sb
        .from("reference_products")
        .select("*")
        .eq("id", refId)
        .maybeSingle();
      if (refErr)
        return json({ error: { code: "QUERY_FAILED", message: refErr.message } }, 500);
      if (!refProd)
        return json(
          { error: { code: "NOT_FOUND", message: "Produit de référence introuvable" } },
          404,
        );

      const { data: dup } = await sb
        .from("medications")
        .select("id")
        .eq("pharmacy_id", pid)
        .eq("barcode_ean13", refProd.barcode_ean13 ?? "")
        .maybeSingle();
      if (dup)
        return json(
          {
            error: {
              code: "CONFLICT",
              message: `Ce produit existe déjà dans votre catalogue (${refProd.name})`,
            },
          },
          409,
        );

      const pricePur = Number(refProd.pfht ?? 0);
      const priceSel = refProd.ppv != null ? Number(refProd.ppv) : pricePur * 1.3;
      const margin = pricePur > 0
        ? Math.round(((priceSel - pricePur) / pricePur) * 100 * 100) / 100
        : 0;

      /* Garde EAN-13 : un « barcode » qui échoue le checksum GS1 est un
         numéro AMM dé-spacé, pas un code-barres. On le stocke en amm_number
         et on laisse barcode_ean13 à null (aucun faux EAN en base). */
      const rawBarcode = refProd.barcode_ean13 ?? null;
      const eanOk = rawBarcode != null && isValidEan13(rawBarcode);
      const barcodeEan13 = eanOk ? rawBarcode : null;
      const ammNumber = refProd.amm_number ?? (eanOk ? null : rawBarcode);

      const { data: created, error: insErr } = await sb
        .from("medications")
        .insert({
          pharmacy_id: pid,
          name: refProd.name,
          dci: refProd.dci ?? null,
          generic_name: refProd.substance_active ?? null,
          dosage: refProd.dosage ?? null,
          form: refProd.form ?? null,
          presentation: refProd.presentation ?? null,
          barcode_ean13: barcodeEan13,
          amm_number: ammNumber,
          price_purchase: pricePur,
          price_sale: priceSel,
          tva_rate: refProd.tva_rate ?? 0,
          margin,
          prescription_required: false,
          reorder_level: 10,
          min_stock: 5,
          status: "available",
          is_public: false,
        })
        .select("id")
        .single();
      if (insErr)
        return json({ error: { code: "IMPORT_FAILED", message: insErr.message } }, 400);

      // Laboratoire : réutiliser ou créer (clé pharmacie + nom).
      let labId: string | null = null;
      if (refProd.laboratory) {
        const { data: existingLab } = await sb
          .from("laboratories")
          .select("id")
          .eq("pharmacy_id", pid)
          .eq("name", refProd.laboratory)
          .maybeSingle();
        if (existingLab) {
          labId = existingLab.id;
        } else {
          const { data: newLab } = await sb
            .from("laboratories")
            .insert({ pharmacy_id: pid, name: refProd.laboratory })
            .select("id")
            .single();
          labId = newLab?.id ?? null;
        }
        if (labId) {
          await sb.from("medications").update({ laboratory_id: labId }).eq("id", created.id);
        }
      }

      await sb.from("audit_logs").insert({
        pharmacy_id: pid,
        user_id: permImport.userId,
        action: "create",
        module: "reference",
        entity: "medication",
        entity_id: created.id,
        new_values: {
          name: refProd.name,
          barcode: refProd.barcode_ean13 ?? null,
          importedFrom: refProd.source ?? null,
        },
      });

      return json(
        { data: { id: created.id, name: refProd.name, barcode: refProd.barcode_ean13 ?? null } },
        201,
      );
    }

    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  /* ==========================================================/
     SYNC — tirage delta du catalogue (hors-ligne)
     =========================================================== */
  if (path === "sync/pull/medications" || path === "/sync/pull/medications") {
    if (req.method !== "GET")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const urlS = new URL(req.url);
    const sinceS = Math.max(0, Number(urlS.searchParams.get("sinceRevision") ?? 0) || 0);
    const limitS = Math.min(2000, Math.max(1, Number(urlS.searchParams.get("limit") ?? 500) || 500));
    const { data: rowsS, error: errS } = await sb
      .from("medications")
      .select("id, name, barcode_ean13, price_sale, tva_rate, status, revision")
      .eq("pharmacy_id", pid)
      .gt("revision", sinceS)
      .order("revision", { ascending: true })
      .limit(limitS);
    if (errS)
      return json({ error: { code: "QUERY_FAILED", message: errS.message } }, 500);
    const { data: maxS } = await sb
      .from("medications")
      .select("revision")
      .eq("pharmacy_id", pid)
      .order("revision", { ascending: false })
      .limit(1);
    const maxRevision = Number(maxS?.[0]?.revision ?? sinceS);
    return json({
      data: {
        entity: "medications",
        sinceRevision: sinceS,
        maxRevision,
        hasMore: (rowsS ?? []).length === limitS,
        rows: rowsS ?? [],
      },
    });
  }

  if (path === "inventory/cash-audits" && req.method === "POST") {
    const bodyK = await req.json().catch(() => ({}) as any);
    const branchIdK = bodyK.branchId ?? bodyK.branch_id;
    if (!branchIdK)
      return json(
        { error: { code: "VALIDATION", message: "branchId requis" } },
        400,
      );
    const userIdK = await currentUserId(req);
    const expectedCash = Number(bodyK.expectedCash ?? 0);
    const countedCash = Number(bodyK.countedCash ?? 0);
    const difference = countedCash - expectedCash;
    const { error } = await sb.from("cash_audits").insert({
      pharmacy_id: pid,
      branch_id: branchIdK,
      expected_cash: expectedCash,
      counted_cash: countedCash,
      difference,
      sales_total: Number(bodyK.salesTotal ?? 0),
      payments_cash: Number(bodyK.paymentsCash ?? 0),
      payments_card: Number(bodyK.paymentsCard ?? 0),
      payments_other: Number(bodyK.paymentsOther ?? 0),
      notes: bodyK.notes ?? null,
      user_id: userIdK,
    });
    if (error) {
      return json(
        {
          error: {
            code: "CASH_AUDITS_TABLE_MISSING",
            message:
              "Table cash_audits absente : exécutez database/schema/940_cash_audits.sql dans le SQL Editor Supabase.",
          },
        },
        400,
      );
    }
    return json({ data: { difference } });
  }

  /* ===========================================================
     PUBLIC WEBSITE — blog post by slug
     =========================================================== */
  if (/^blog\/[^/]+$/.test(path) && req.method === "GET") {
    const slug = path.split("/")[1];
    const { data } = await sb.from("blog_posts").select("*").eq("slug", slug).maybeSingle();
    return json({ data });
  }

  /* ===========================================================
     BARCODE LOOKUP — médicaments par code-barres EAN-13
     =========================================================== */
  if (path === "catalog/medications/barcode" || path.startsWith("catalog/medications/barcode/")) {
    const barcode = path.replace("/catalog/medications/barcode", "").replace("/catalog/medications/barcode/", "").trim();
    if (!barcode) return json({ data: [] });
    const { data, error } = await sb.from("medications").select(`id, name, price_sale, tva_rate, barcode_ean13, generic_name`).eq("pharmacy_id", pid).eq("barcode_ean13", barcode).single();
    if (error || !data) return json({ data: [] });
    return json({ data });
  }

  /* ===========================================================
     RETOURS / AVOIRS - POST /sales/returns
     Portage reel de salesService.returnSale via la fonction
     PostgreSQL atomique fn_sale_return : sale_returns +
     sale_return_items + reintegration du stock + avoir + credit.
     =========================================================== */
  if (path === "sales/returns" && req.method === "POST") {
    const { allowed: allowedR, userId: userIdRet } = await hasPermission(sb, req, "sales:create");
    if (!allowedR)
      return json({ error: { code: "FORBIDDEN", message: "Permission sales:create requise" } }, 403);
    const bodyR = await req.json().catch(() => ({}) as any);
    const saleId = bodyR.saleId ?? bodyR.sale_id ?? null;
    const branchIdR = bodyR.branchId ?? bodyR.branch_id ?? null;
    const reasonR = bodyR.reason ?? null;
    const returnTypeR = bodyR.returnType ?? bodyR.return_type ?? "refund";
    const itemsR: any[] = Array.isArray(bodyR.items) ? bodyR.items : [];
    const uuidOk = (v: unknown) =>
      typeof v === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
    if (!uuidOk(saleId))
      return json({ error: { code: "VALIDATION", message: "saleId invalide" } }, 400);
    if (!uuidOk(branchIdR))
      return json({ error: { code: "VALIDATION", message: "branchId invalide" } }, 400);
    if (reasonR !== null && reasonR !== undefined && (typeof reasonR !== "string" || reasonR.length > 500))
      return json({ error: { code: "VALIDATION", message: "reason invalide" } }, 400);
    if (!["refund", "exchange", "credit"].includes(returnTypeR))
      return json({ error: { code: "VALIDATION", message: "returnType invalide" } }, 400);
    if (itemsR.length < 1 || itemsR.length > 200)
      return json({ error: { code: "VALIDATION", message: "items invalide (1 a 200 articles)" } }, 400);
    for (const it of itemsR) {
      const q = Number(it?.quantity);
      if (!uuidOk(it?.medication_id) || !Number.isFinite(q) || q <= 0)
        return json({ error: { code: "VALIDATION", message: "Article invalide (medication_id, quantity > 0)" } }, 400);
    }
    const { data: retData, error: retErr } = await sb.rpc("fn_sale_return", {
      p_pharmacy: pid,
      p_sale_id: saleId,
      p_branch_id: branchIdR,
      p_reason: typeof reasonR === "string" ? reasonR : null,
      p_return_type: returnTypeR,
      p_items: itemsR.map((it) => ({ medication_id: it.medication_id, quantity: Number(it.quantity) })),
      p_user_id: userIdRet,
    });
    if (retErr) {
      const hint = ((retErr as any).hint ?? "") as string;
      const msg = retErr.message ?? "Retour impossible";
      const hintCode: Record<string, [number, string]> = {
        SALE_NOT_FOUND: [404, "NOT_FOUND"],
        ITEM_NOT_FOUND: [404, "NOT_FOUND"],
        ALREADY_RETURNED: [409, "ALREADY_RETURNED"],
        INVALID_RETURN_QTY: [409, "INVALID_RETURN_QTY"],
        DUPLICATE_ITEM: [409, "DUPLICATE_ITEM"],
        VALIDATION: [400, "VALIDATION"],
      };
      const mapped = hintCode[hint];
      if (mapped) return json({ error: { code: mapped[1], message: msg } }, mapped[0]);
      console.error("[returns] fn_sale_return:", retErr.message);
      return json({ error: { code: "RETURN_FAILED", message: msg } }, 400);
    }
    return json({ data: retData }, 201);
  }

  /* ===========================================================
     STOCK PAR LOTS — GET /catalog/medications/ids=...
     Retourne les quantites reelles pour une liste d'ids
     (colonne Stock/Disponibilite du catalogue, batch).
     =========================================================== */
  if (path === "catalog/medications/stock" && req.method === "GET") {
    const rawIds = new URL(req.url).searchParams.get("ids") ?? "";
    const ids = rawIds
      .split(",")
      .map((s) => s.trim())
      .filter((s) =>
        /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s)
      )
      .slice(0, 1000);
    if (ids.length === 0) return json({ data: [] });
    const { data, error } = await sb.rpc("medication_stock_map", {
      p_pharmacy: pid,
      p_ids: ids,
    });
    if (error) {
      return json({ error: { code: "STOCK_MAP_FAILED", message: error.message } }, 400);
    }
    // Enrichir avec nom, prix, dosage, forme, laboratoire
    const stockRows = data ?? [];
    /* Produits sans AUCUNE ligne stock_balances : la RPC ne les retourne
       pas, le front ne definissait alors jamais la cle de stock et
       affichait « Stock non vérifiable » au lieu du dialogue « Stock zéro »
       (dialogue prevu, pos_page.dart). On complete avec quantity 0. */
    const seenIds = new Set<string>(
      stockRows.map((r: any) => String(r.medication_id)),
    );
    for (const id of ids) {
      if (!seenIds.has(id)) stockRows.push({ medication_id: id, quantity: 0 });
    }
    const { data: meds } = await sb
      .from("medications")
      .select("id, name, price_sale, dosage, form, laboratory_name")
      .eq("pharmacy_id", pid)
      .in("id", ids);
    const medMap = new Map<string, any>();
    for (const m of meds ?? []) medMap.set(m.id, m);
    const enriched = stockRows.map((r: any) => ({
      ...r,
      ...(medMap.get(r.medication_id) ?? {}),
    }));
    return json({ data: enriched });
  }

  /* ===========================================================
     POS FACETS — formes / laboratoires reels avec comptage
     (cartes du POS rattachees a des donnees reelles)
     =========================================================== */
  if (path === "catalog/medications/facets" && req.method === "GET") {
    const [formsR, labsR, indR, dosR, stR] = await Promise.all([
      sb.rpc("catalog_pos_facets", { p_pharmacy: pid }),
      sb.rpc("catalog_pos_facets_labs", { p_pharmacy: pid }),
      sb.rpc("catalog_pos_indications_count", { p_pharmacy: pid }),
      sb.rpc("catalog_pos_facets_dosages", { p_pharmacy: pid }),
      sb.rpc("catalog_pos_facets_statuses", { p_pharmacy: pid }),
    ]);
    if (formsR.error) {
      return json(
        { error: { code: "FACETS_UNAVAILABLE", message: formsR.error.message } },
        400,
      );
    }
    return json({
      data: {
        forms: (formsR.data ?? []).map((r: any) => ({
          label: String(r.label),
          value: String(r.value),
          total: Number(r.total ?? 0),
        })),
        laboratories: (labsR.data ?? []).map((r: any) => ({
          label: String(r.label),
          value: String(r.value),
          total: Number(r.total ?? 0),
        })),
        dosages: (dosR.data ?? []).map((r: any) => ({
          label: String(r.label),
          total: Number(r.total ?? 0),
        })),
        statuses: (stR.data ?? []).map((r: any) => ({
          label: String(r.label),
          total: Number(r.total ?? 0),
        })),
        indications_total: Number(indR.data ?? 0),
      },
    });
  }

  /* PATHOLOGIES DU CATALOGUE — GET /catalog/medications/pathologies
     Liste les valeurs de pathologie tracees dans medicine_indications
     (avec comptage). Table vide -> liste vide (carte Pathologie reste
     en mode « donnees non disponibles » côté app). Aucune donnee
     fabriquee : seules les lignes existantes sont exposees. */
  if (path === "catalog/medications/pathologies" && req.method === "GET") {
    const scPath = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: pathRows, error: pathErr } = await scPath
      .from("medicine_indications")
      .select("pathologie")
      .eq("pharmacy_id", pid)
      .not("pathologie", "is", null)
      .limit(5000);
    if (pathErr) {
      return json(
        { error: { code: "PATHOLOGIES_UNAVAILABLE", message: pathErr.message } },
        400,
      );
    }
    const counts = new Map<string, number>();
    for (const r of pathRows ?? []) {
      const p = String(r.pathologie ?? "").trim();
      if (!p) continue;
      counts.set(p, (counts.get(p) ?? 0) + 1);
    }
    const list = [...counts.entries()]
      .map(([pathologie, count]) => ({ pathologie, count }))
      .sort((a, b) => b.count - a.count || a.pathologie.localeCompare(b.pathologie));
    return json({ data: list });
  }

  /* ===========================================================
     IDS EN STOCK — GET /catalog/medications/stock-ids
     (filtre Disponibilite : liste courte des ids avec stock > 0)
     =========================================================== */
  if (path === "catalog/medications/stock-ids" && req.method === "GET") {
    const { data, error } = await sb.rpc("catalog_stock_ids", {
      p_pharmacy: pid,
    });
    if (error) {
      return json({ error: { code: "STOCK_IDS_FAILED", message: error.message } }, 400);
    }
    return json({
      data: (data ?? []).map((r: any) => String(r.medication_id)),
      meta: { total: (data ?? []).length },
    });
  }

  /* ===========================================================
     FICHE MEDICAMENT COMPLETE — GET /catalog/medications/:id/details
     medication + laboratoire + stock + provenance source +
     reference liee + indications (table vide = "non renseigne")
     =========================================================== */
  if (
    /^catalog\/medications\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/details$/i.test(path) &&
    req.method === "GET"
  ) {
    const medId = path.split("/")[2];
    const { data: med, error: medErr } = await sb
      .from("medications")
      .select("*")
      .eq("pharmacy_id", pid)
      .eq("id", medId)
      .maybeSingle();
    if (medErr || !med) {
      return json({ error: { code: "NOT_FOUND", message: "Médicament introuvable" } }, 404);
    }
    const [stockR, provR, indR] = await Promise.all([
      sb.from("stock_balances")
        .select("quantity, reserved_quantity, location, branch_id")
        .eq("pharmacy_id", pid)
        .eq("medication_id", medId),
      sb.from("reference_product_provenance")
        .select(
          "reference_id, source, source_url, source_file, date_source, date_import, nom_original, labo_source_original, statut_source",
        )
        .eq("medicament_id", medId)
        .maybeSingle(),
      sb.from("medicine_indications")
        .select("*")
        .eq("pharmacy_id", pid)
        .eq("medication_id", medId),
    ]);
    let laboratory: { id?: string; name?: string } | null = null;
    if (med.laboratory_id) {
      const { data: lab } = await sb
        .from("laboratories")
        .select("id, name")
        .eq("id", med.laboratory_id)
        .maybeSingle();
      laboratory = lab ?? null;
    }
    let reference: Record<string, unknown> | null = null;
    const refId = provR.data?.reference_id;
    if (refId) {
      const { data: ref } = await sb
        .from("reference_products")
        .select(
          "id, name, dci, substance_active, therapeutic_class, amm_number, code_produit, barcode_ean13, qr_code, ppv, ph, pfht, ppc, tva_rate, rcp_url, notice_url, commercial_status, source_updated_at",
        )
        .eq("id", refId)
        .maybeSingle();
      reference = ref ?? null;
    }
    const qty = (stockR.data ?? []).reduce(
      (s, r) => s + Number(r.quantity ?? 0),
      0,
    );
    const medOut: Record<string, unknown> = { ...med };
    medOut.laboratory_name = med.laboratory_name ?? laboratory?.name ?? null;
    return json({
      data: {
        medication: medOut,
        laboratory,
        stock: { quantity: qty, lines: stockR.data ?? [] },
        provenance: provR.data ?? null,
        reference,
        indications: indR.data ?? [],
      },
    });
  }

  /* ===========================================================
     PAIEMENT FACTURE — POST /payments (contrat Express
     recordPayment). Si le corps porte un invoiceId, on applique
     le solde facture (paid_amount + statut) EN PLUS de l'insertion
     du paiement et du débit du crédit client. Sans invoiceId, on
     retombe sur le proxy générique (paiement de vente classique).
     =========================================================== */
  if (path === "payments" && req.method === "POST") {
    const bodyP = await req.clone().json().catch(() => ({}) as any);
    const invoiceIdP = bodyP.invoiceId ?? bodyP.invoice_id ?? null;
    if (invoiceIdP) {
      const uuidOkP =
        typeof invoiceIdP === "string" &&
        /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(invoiceIdP);
      const amountP = Number(bodyP.amount ?? 0);
      const userIdP = await currentUserId(req);
      if (!uuidOkP)
        return json({ error: { code: "VALIDATION", message: "invoiceId invalide" } }, 400);
      if (!Number.isFinite(amountP) || amountP <= 0)
        return json({ error: { code: "VALIDATION", message: "amount invalide" } }, 400);
      const { data: invP, error: invPErr } = await sb
        .from("invoices")
        .select("id, total, paid_amount, status, customer_id")
        .eq("pharmacy_id", pid)
        .eq("id", invoiceIdP)
        .maybeSingle();
      if (invPErr)
        return json({ error: { code: "PAYMENT_FAILED", message: invPErr.message } }, 400);
      if (!invP)
        return json({ error: { code: "NOT_FOUND", message: "Facture introuvable" } }, 404);
      const { data: payP, error: payPErr } = await sb
        .from("payments")
        .insert({
          pharmacy_id: pid,
          sale_id: bodyP.saleId ?? bodyP.sale_id ?? null,
          customer_id: bodyP.customerId ?? bodyP.customer_id ?? invP.customer_id,
          method: bodyP.method ?? "cash",
          amount: amountP,
          status: "completed",
          received_by: userIdP,
          reference: bodyP.reference ?? null,
          card_type: bodyP.cardType ?? bodyP.card_type ?? null,
        })
        .select()
        .single();
      if (payPErr)
        return json({ error: { code: "PAYMENT_FAILED", message: payPErr.message } }, 400);
      const newPaid = Number(invP.paid_amount) + amountP;
      const newStatus =
        newPaid >= Number(invP.total) ? "paid" : newPaid > 0 ? "partial" : invP.status;
      const { error: invUpdErr } = await sb
        .from("invoices")
        .update({ paid_amount: newPaid, status: newStatus })
        .eq("id", invoiceIdP)
        .eq("pharmacy_id", pid);
      if (invUpdErr)
        return json({ error: { code: "PAYMENT_FAILED", message: invUpdErr.message } }, 400);
      const custP = bodyP.customerId ?? bodyP.customer_id ?? invP.customer_id;
      if (custP) {
        const { data: custRow } = await sb
          .from("customers")
          .select("credit_balance")
          .eq("id", custP)
          .eq("pharmacy_id", pid)
          .maybeSingle();
        if (custRow) {
          await sb
            .from("customers")
            .update({
              credit_balance: Math.max(0, Number(custRow.credit_balance ?? 0) - amountP),
            })
            .eq("id", custP)
            .eq("pharmacy_id", pid);
        }
      }
      await sb.from("audit_logs").insert({
        pharmacy_id: pid,
        user_id: userIdP,
        action: "payment",
        module: "sales",
        entity: "invoice",
        entity_id: invoiceIdP,
        new_values: {
          method: bodyP.method ?? "cash",
          amount: amountP,
          reference: bodyP.reference ?? null,
        },
      });
      return json({
        data: {
          id: payP.id,
          amount: amountP,
          method: bodyP.method ?? "cash",
          invoice: { id: invoiceIdP, paid_amount: newPaid, status: newStatus },
        },
      });
    }
    /* Pas de facture liée : chute naturelle sur le proxy générique
       plus bas (paiement de vente classique, contrat inchangé). */
  }

  /* ===========================================================
     FACTURES — la table invoices existe en production (schéma
     007_sales.sql : UNIQUE(pharmacy_id,number), CHECK type/status,
     RLS activé). La création n'est JAMAIS manuelle : vente crédit
     (POST /sales → en-tête FAC) ou avoir (POST /sales/returns →
     fn_sale_return). Lecture seule ici, contrat Express
     listInvoices / getSale.
     =========================================================== */
  const invUuidOk = (v: unknown) =>
    typeof v === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);

  if (path === "invoices" && req.method === "GET") {
    const urlI = new URL(req.url);
    const pageI = Math.max(1, parseInt(urlI.searchParams.get("page") ?? "1", 10) || 1);
    const limitI = Math.min(
      200,
      Math.max(1, parseInt(urlI.searchParams.get("limit") ?? "20", 10) || 20),
    );
    const customerI = urlI.searchParams.get("customerId") ??
      urlI.searchParams.get("customer_id") ?? null;
    const statusI = urlI.searchParams.get("status") ?? null;
    const fromI = urlI.searchParams.get("from") ?? null;
    const toI = urlI.searchParams.get("to") ?? null;
    if (customerI && !invUuidOk(customerI))
      return json({ error: { code: "VALIDATION", message: "customerId invalide" } }, 400);
    if (statusI && !["unpaid", "partial", "paid", "cancelled"].includes(statusI))
      return json({ error: { code: "VALIDATION", message: "status invalide" } }, 400);
    let qI = sb
      .from("invoices")
      .select("*, customers(name), branches(name)", { count: "exact" })
      .eq("pharmacy_id", pid)
      .order("issue_date", { ascending: false })
      .range((pageI - 1) * limitI, pageI * limitI - 1);
    if (customerI) qI = qI.eq("customer_id", customerI);
    if (statusI) qI = qI.eq("status", statusI);
    if (fromI) qI = qI.gte("issue_date", fromI);
    if (toI) qI = qI.lte("issue_date", toI);
    const { data: listI, error: listIErr, count: countI } = await qI;
    if (listIErr)
      return json({ error: { code: "INVOICES_FETCH_FAILED", message: listIErr.message } }, 400);
    return json({
      data: listI ?? [],
      meta: { page: pageI, limit: limitI, total: countI ?? (listI ?? []).length },
    });
  }

  mm = path.match(/^invoices\/([0-9a-f-]{36})$/i);
  if (mm && req.method === "GET") {
    const { data: oneI, error: oneIErr } = await sb
      .from("invoices")
      .select("*, customers(name), branches(name), invoice_items(*)")
      .eq("pharmacy_id", pid)
      .eq("id", mm[1])
      .maybeSingle();
    if (oneIErr)
      return json({ error: { code: "INVOICE_FETCH_FAILED", message: oneIErr.message } }, 400);
    if (!oneI)
      return json({ error: { code: "NOT_FOUND", message: "Facture introuvable" } }, 404);
    return json({ data: oneI });
  }

  // GET /invoices/:id/export — export structuré « e-facture » (art. 145-III CGI :
  // numérotation continue, désignation, quantités, prix, TVA, total). Format
  // JSON versionné « pharma-facture-v1 », prêt pour le transport DGI ; le canal
  // d'échange sera activé à la publication du décret 145-IX (inexistant au BORM
  // au 13/10/2026 — voir RAPPORT §17-16). Lecture seule, isolation pharmacie.
  mm = path.match(/^invoices\/([0-9a-f-]{36})\/export$/i);
  if (mm && req.method === "GET") {
    const { data: invX, error: invXErr } = await sb
      .from("invoices")
      .select("*, customers(name, first_name, last_name), branches(name), invoice_items(*)")
      .eq("pharmacy_id", pid)
      .eq("id", mm[1])
      .maybeSingle();
    if (invXErr)
      return json({ error: { code: "INVOICE_EXPORT_FAILED", message: invXErr.message } }, 400);
    if (!invX)
      return json({ error: { code: "NOT_FOUND", message: "Facture introuvable" } }, 404);
    const { data: phX } = await sb
      .from("pharmacies")
      .select("name, legal_name, address, city, phone, email, settings")
      .eq("id", pid)
      .maybeSingle();
    const stX = (phX?.settings ?? {}) as Record<string, unknown>;
    const legalX = (stX["legal"] ?? stX["anam"] ?? {}) as Record<string, unknown>;
    const custX = (invX.customers ?? null) as Record<string, unknown> | null;
    const itemsX = (invX.invoice_items ?? []) as Array<Record<string, unknown>>;
    return json({
      data: {
        format: "pharma-facture-v1",
        generated_at: new Date().toISOString(),
        dgi_channel: "attente-decret-145-IX",
        seller: {
          name: phX?.legal_name ?? phX?.name ?? null,
          address: phX?.address ?? null,
          city: phX?.city ?? null,
          phone: phX?.phone ?? null,
          email: phX?.email ?? null,
          ice: legalX["ice"] ?? null,
          rc: legalX["rc"] ?? null,
          if: legalX["if"] ?? null,
          patente: legalX["patente"] ?? null,
          anam_number: legalX["anam_number"] ?? null,
        },
        buyer: custX
          ? {
            name: custX["name"] ??
              [custX["first_name"], custX["last_name"]].filter(Boolean).join(" "),
          }
          : null,
        invoice: {
          number: invX.number,
          type: invX.type,
          issue_date: invX.issue_date,
          issued_at: invX.issued_at,
          due_date: invX.due_date,
          status: invX.status,
          currency: phX && "currency" in (phX as Record<string, unknown>)
            ? (phX as Record<string, unknown>)["currency"]
            : "MAD",
        },
        lines: itemsX.map((it) => ({
          designation: it.description ?? null,
          medication_id: it.medication_id ?? null,
          quantity: Number(it.quantity ?? 0),
          unit_price: Number(it.unit_price ?? 0),
          tva_rate: Number(it.tva_rate ?? 0),
          line_total: Number(it.line_total ?? 0),
        })),
        totals: {
          subtotal_ht: Number(invX.subtotal ?? 0),
          tax_total: Number(invX.tax_total ?? 0),
          total_ttc: Number(invX.total ?? 0),
          paid_amount: Number(invX.paid_amount ?? 0),
          due_amount: Number(invX.total ?? 0) - Number(invX.paid_amount ?? 0),
        },
      },
    });
  }

  if (path === "invoice-items" && req.method === "GET") {
    const urlII = new URL(req.url);
    const invoiceII = urlII.searchParams.get("invoice_id") ??
      urlII.searchParams.get("invoiceId") ?? null;
    if (invoiceII && !invUuidOk(invoiceII))
      return json({ error: { code: "VALIDATION", message: "invoice_id invalide" } }, 400);
    let qII = sb
      .from("invoice_items")
      .select("*")
      .eq("pharmacy_id", pid)
      .order("id", { ascending: true })
      .limit(500);
    if (invoiceII) qII = qII.eq("invoice_id", invoiceII);
    const { data: itemsII, error: itemsIIErr } = await qII;
    if (itemsIIErr)
      return json(
        { error: { code: "INVOICE_ITEMS_FETCH_FAILED", message: itemsIIErr.message } },
        400,
      );
    return json({ data: itemsII ?? [] });
  }

  if (
    (path === "invoices" ||
      path.startsWith("invoices/") ||
      path === "invoice-items" ||
      path.startsWith("invoice-items/")) &&
    req.method !== "GET"
  ) {
    return json(
      {
        error: {
          code: "METHOD_NOT_ALLOWED",
          message:
            "Écriture manuelle interdite : les factures sont créées par POST /sales " +
            "(vente crédit ou paiement generateInvoice) et les avoirs par " +
            "POST /sales/returns (fn_sale_return).",
        },
      },
      405,
    );
  }

  /* ===========================================================
     ALIAS : GET /medications (repli de secours du catalogue + page médecin).
     L'ancienne version renvoyait 404 → le repli PGRST125 tombait lui aussi
     en 404. On sert la même table que /catalog/medications.
     =========================================================== */
  if (path === "medications" && req.method === "GET") {
    return await proxyToTable(serviceKey, supabaseUrl, req, "medications", "", pid);
  }

  /* ===========================================================
     GENERIC TABLE PROXY — catalog, suppliers, customers,
     employees, cameras, roles, users, notifications,
     prescriptions, purchases, sales, accounting, attendance, etc.
     =========================================================== */
  const genericMatch = path.match(
    /^(catalog\/medications|catalog\/categories|catalog\/laboratories|catalog\/families|suppliers|customers|employees|cameras|branches|roles|role_permissions|permissions|users|notifications|prescriptions|pharmacies|purchases\/orders|purchases\/receptions|sales|sale-items|sale-returns|payments|invoices|invoice-items|stock\/adjustments|stock\/balances|stock\/movements|stock\/lots|stock\/transfers|accounting\/accounts|accounting\/journal|accounting\/expense-categories|accounting\/expenses|accounting\/registers|accounting\/closings|attendance\/leaves|attendance\/schedules|reference\/categories|website\/settings|website\/blog\/posts|support\/tickets|backups|user_sessions)(?:\/(.+))?$/,
  );
  if (genericMatch) {
    const [, basePath, sub] = genericMatch;
    const table = TABLE_MAP[`/${basePath}`];
    if (table) {
      /* ANTI-ESCALADE : roles / role_permissions / permissions sont
         mappes sur le module « users » (ROUTE_MODULE), donc un simple
         detenteur de users:edit|create|delete pouvait ecrire directement
         dans role_permissions via ce proxy (service-role = sans RLS) et
         s'attribuer toutes les permissions — dans sa pharmacie OU dans
         une autre. L'UI ne modifie jamais ces tables (uniquement GET
         /roles) : l'ecriture est donc reservee au super administrateur. */
      if (
        req.method !== "GET" &&
        ["roles", "role_permissions", "permissions"].includes(basePath)
      ) {
        const sa = await requireSuperAdmin(sb, req);
        if (!sa.allowed)
          return json(
            {
              error: {
                code: "FORBIDDEN",
                message:
                  "Gestion des rôles et permissions réservée au super administrateur",
              },
            },
            403,
          );
      }
      /* LOCATAIRE — table `pharmacies` (audit Phase 6) : cette table ne
         porte PAS de colonne pharmacy_id, donc le filtre automatique du
         proxy ne s'applique jamais — un simple GET /pharmacies
         renvoyait la liste de TOUTES les pharmacies a n'importe quel
         utilisateur authentique (fuite multi-locataire). L'UI n'emploie
         que GET /pharmacies/me (route custom) et le portail super
         admin : l'acces direct a la table est reserve au super
         administrateur, toute methode confondue. */
      if (basePath === "pharmacies") {
        const saPh = await requireSuperAdmin(sb, req);
        if (!saPh.allowed)
          return json(
            {
              error: {
                code: "FORBIDDEN",
                message: "Accès aux pharmacies réservé au super administrateur",
              },
            },
            403,
          );
      }
      /* Integrite ledger : la suppression brute d'une vente, de ses
         lignes ou de ses mouvements laisserait un stock decremente
         sans vente (le trigger ne se declenche pas sur DELETE).
         Le parcours officiel est POST /sales/returns (mouvement inverse). */
      if (
        req.method === "DELETE" &&
        ["sales", "sale_items", "stock_movements"].includes(table)
      ) {
        return json(
          {
            error: {
              code: "METHOD_NOT_ALLOWED",
              message:
                "Suppression interdite sur les tables de ledger — utilisez POST /sales/returns",
            },
          },
          405,
        );
      }
      return await proxyToTable(serviceKey, supabaseUrl, req, table, sub ?? "", pid);
    }
  }

/* ===========================================================
     SUPERADMIN — CRM Commercial & Gestion Société
     =========================================================== */
  // Guard: superadmin only
  const superadminPaths = [
    "superadmin/stats",
    "superadmin/pharmacies",
    "superadmin/prospects",
    "superadmin/invoices",
    "superadmin/tickets",
    "superadmin/roles",
    "superadmin/activity",
    "superadmin/alerts",
    "superadmin/subscription-trend",
    "superadmin/revenue-trend",
    "superadmin/top-pharmacies",
    "superadmin/recent-payments",
    "superadmin/monitoring",
  ];
  // Also accept dashboard- prefixed paths (frontend compatibility)
  const isSuperadminPath = superadminPaths.some(
    (p) => path === p || path.startsWith(p + "/"),
  );
  const isSuperadminPathDashboard = superadminPaths.some(
    (p) => path === `superadmin/dashboard-${p.split("/").pop()}` || path.startsWith(`superadmin/dashboard-${p.split("/").pop()}/`),
  );
  if (isSuperadminPath || isSuperadminPathDashboard) {
    const sa = await requireSuperAdmin(sb, req);
    if (!sa.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Accès réservé au super administrateur",
          },
        },
        403,
      );
  }

  // Superadmin stats (accepte superadmin/stats ET superadmin/dashboard-stats)
  const statsPath = path === "superadmin/stats" || path === "superadmin/dashboard-stats";
  if (statsPath && req.method === "GET") {
    try {
      const today = new Date().toISOString().slice(0, 10);
      const [
        pharmacies,
        users,
        sales,
        revenue,
        activeLicenses,
        expiredLicenses,
        prospects,
        tickets,
      ] = await Promise.all([
        /* Colonnes reelles de pharmacies : id, status (license_type n'existe
           pas sur pharmacies — il provenait de l'ancien schema). */
        sb.from("pharmacies").select("id, status"),
        sb.from("users").select("id", { count: "exact" }).eq("status", "active"),
        sb.from("sales").select("id", { count: "exact" }).eq("status", "completed"),
        sb.from("sales").select("total").eq("status", "completed"),
        sb.from("licenses").select("id", { count: "exact" })
          .eq("status", "active").gte("expiry_date", today),
        sb.from("licenses").select("id", { count: "exact" })
          .lt("expiry_date", today).in("status", ["active", "expired"]),
        sb.from("prospects").select("id", { count: "exact" }),
        sb.from("tickets").select("id", { count: "exact" }),
      ]);

      const phRows = pharmacies.data ?? [];
      const countStatus = (s: string) =>
        phRows.filter((p: any) => p.status === s).length;
      const phTotal = pharmacies.count ?? phRows.length;
      const rev = (revenue.data ?? []).reduce(
        (sum: number, s: any) => sum + Number(s.total ?? 0),
        0,
      );

      return json({
        data: {
          pharmacies: {
            total: phTotal,
            active: countStatus("active"),
            trial: countStatus("trial"),
            suspended: countStatus("suspended"),
            archived: countStatus("archived"),
            deleted: countStatus("deleted"),
          },
          users: users.count ?? 0,
          sales: sales.count ?? 0,
          revenue: Number(rev.toFixed(2)),
          activeLicenses: activeLicenses.count ?? 0,
          expiredLicenses: expiredLicenses.count ?? 0,
          prospects: prospects.count ?? 0,
          tickets: tickets.count ?? 0,
        },
      });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  /* Monitoring technique reel (super admin uniquement) : latence PostgREST
     mesuree, version Edge, fraicheur des compteurs. Aucune valeur inventee. */
  if (path === "superadmin/monitoring" && req.method === "GET") {
    const startedAt = performance.now();
    try {
      const [ph, usr, sal, lic] = await Promise.all([
        sb.from("pharmacies").select("id", { count: "exact", head: true }),
        sb.from("users").select("id", { count: "exact", head: true }),
        sb.from("sales").select("id", { count: "exact", head: true }),
        sb.from("licenses").select("id", { count: "exact", head: true }),
      ]);
      const latency = Math.round((performance.now() - startedAt) * 100) / 100;
      const dbOk = !ph.error && !usr.error && !sal.error && !lic.error;
      return json({
        data: {
          status: dbOk ? "ok" : "degraded",
          version: EDGE_VERSION,
          server_time: new Date().toISOString(),
          db_latency_ms: latency,
          counts: {
            pharmacies: ph.count ?? 0,
            users: usr.count ?? 0,
            sales: sal.count ?? 0,
            licenses: lic.count ?? 0,
          },
          services: [
            {
              name: "Edge pharma-api",
              status: "online",
              response_time: `${latency} ms`,
            },
            {
              name: "PostgreSQL (PostgREST)",
              status: dbOk ? "online" : "offline",
              response_time: `${latency} ms`,
            },
          ],
        },
      });
    } catch (e) {
      return json({ error: { code: "MONITORING_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-activity
  if (path === "superadmin/dashboard-activity" && req.method === "GET") {
    try {
      const [activeUsers, totalSales, recentSales] = await Promise.all([
        sb.from("users").select("id", { count: "exact" }).eq("status", "active"),
        sb.from("sales").select("id", { count: "exact" }),
        sb
          .from("sales")
          .select("id, total, pharmacy_id, created_at")
          .order("created_at", { ascending: false })
          .limit(30),
      ]);
      const recentRows = recentSales.data ?? [];
      const pids = Array.from(
        new Set(recentRows.map((s: any) => s.pharmacy_id).filter(Boolean)),
      );
      let pharmacyNames = new Map<string, string>();
      if (pids.length > 0) {
        const phRes = await sb
          .from("pharmacies")
          .select("id, name")
          .in("id", pids);
        pharmacyNames = new Map(
          (phRes.data ?? []).map((p: any) => [p.id, p.name]),
        );
      }
      const salesList = recentRows.map((s: any) => ({
        id: s.id,
        type: "sale",
        subject: `Vente #${String(s.id).slice(0, 8)}`,
        total: s.total ?? 0,
        pharmacy_id: s.pharmacy_id,
        pharmacy_name: pharmacyNames.get(s.pharmacy_id) ?? null,
        created_at: s.created_at,
      }));
      return json({
        data: {
          activeUsers: activeUsers.count ?? 0,
          totalSales: totalSales.count ?? 0,
          recentSales: salesList,
        },
      });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-alerts (donnees reelles : licences + pharmacies + stock)
  if (path === "superadmin/dashboard-alerts" && req.method === "GET") {
    try {
      const today = new Date().toISOString().slice(0, 10);
      const in30 = new Date(Date.now() + 30 * 86400000)
        .toISOString().slice(0, 10);
      const [licenses, suspended, lowStock] = await Promise.all([
        sb.from("licenses").select("id, type, status, expiry_date, pharmacy_id"),
        sb.from("pharmacies").select("id, name, status").eq("status", "suspended"),
        sb
          .from("stock_balances")
          .select("quantity, medication_id")
          .lte("quantity", 0),
      ]);
      const licRows = licenses.data ?? [];
      const expired = licRows.filter((l: any) =>
        (l.status === "expired" || l.status === "active") &&
        typeof l.expiry_date === "string" && l.expiry_date < today
      );
      const expiringSoon = licRows.filter((l: any) =>
        l.status === "active" && typeof l.expiry_date === "string" &&
        l.expiry_date >= today && l.expiry_date <= in30
      );
      return json({
        data: {
          expiredLicenses: expired.length,
          expiringSoon: expiringSoon.length,
          suspendedPharmacies: suspended.data?.length ?? 0,
          lowStockItems: lowStock.data?.length ?? 0,
        },
      });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-subscription-trend
  if (path === "superadmin/dashboard-subscription-trend" && req.method === "GET") {
    try {
      const qMonths = parseInt(
        new URL(req.url).searchParams.get("months") ?? "6",
        10,
      );
      const months = Math.min(24, Math.max(1, Number.isFinite(qMonths) ? qMonths : 6));
      const licenses = await sb
        .from("licenses")
        .select("type, activation_date, status, pharmacy_id");
      const data = licenses.data ?? [];
      const trend = [];
      const now = new Date();
      for (let i = months - 1; i >= 0; i--) {
        const start = new Date(
          now.getFullYear(),
          now.getMonth() - i,
          1,
        );
        const end = new Date(
          now.getFullYear(),
          now.getMonth() - i + 1,
          0,
        );
        const count = data.filter((l: any) => {
          const d = new Date(l.activation_date);
          return d >= start && d <= end;
        }).length;
        trend.push({
          month: start.toISOString().slice(0, 7),
          new_subscriptions: count,
        });
      }
      return json({ data: { trend } });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-revenue-trend
  if (path === "superadmin/dashboard-revenue-trend" && req.method === "GET") {
    try {
      const qMonths = parseInt(
        new URL(req.url).searchParams.get("months") ?? "6",
        10,
      );
      const months = Math.min(24, Math.max(1, Number.isFinite(qMonths) ? qMonths : 6));
      const sales = await sb
        .from("sales")
        .select("total, created_at")
        .eq("status", "completed");
      const data = sales.data ?? [];
      const trend = [];
      const now = new Date();
      for (let i = months - 1; i >= 0; i--) {
        const start = new Date(
          now.getFullYear(),
          now.getMonth() - i,
          1,
        );
        const end = new Date(
          now.getFullYear(),
          now.getMonth() - i + 1,
          0,
        );
        const monthSales = data.filter((s: any) => {
          const d = new Date(s.created_at);
          return d >= start && d <= end;
        });
        const total = monthSales.reduce(
          (sum: number, s: any) => sum + (s.total ?? 0),
          0,
        );
        trend.push({
          month: start.toISOString().slice(0, 7),
          revenue: total,
        });
      }
      return json({ data: { trend } });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-top-pharmacies
  if (path === "superadmin/dashboard-top-pharmacies" && req.method === "GET") {
    try {
      const qLimit = parseInt(
        new URL(req.url).searchParams.get("limit") ?? "8",
        10,
      );
      const limit = Math.min(50, Math.max(1, Number.isFinite(qLimit) ? qLimit : 8));
      const sales = await sb
        .from("sales")
        .select("total, pharmacy_id, created_at")
        .eq("status", "completed");
      const data = sales.data ?? [];
      const pharmacyRevenue = new Map<string, { name: string; total: number }>();
      for (const s of data) {
        const pid = s.pharmacy_id;
        if (!pid) continue;
        if (!pharmacyRevenue.has(pid)) {
          pharmacyRevenue.set(pid, { name: pid, total: 0 });
        }
        pharmacyRevenue.get(pid)!.total += Number(s.total ?? 0);
      }
      // Enrich with pharmacy names + city
      const pharmacyIds = Array.from(pharmacyRevenue.keys());
      let pharmacyInfo = new Map<string, any>();
      if (pharmacyIds.length > 0) {
        const phRes = await sb
          .from("pharmacies")
          .select("id, name, city")
          .in("id", pharmacyIds);
        pharmacyInfo = new Map(
          (phRes.data ?? []).map((p: any) => [p.id, p]),
        );
      }
      const top = Array.from(pharmacyRevenue.entries())
        .map(([id, info]) => ({
          pharmacy_id: id,
          pharmacy_name: pharmacyInfo.get(id)?.name ?? id,
          name: pharmacyInfo.get(id)?.name ?? id,
          city: pharmacyInfo.get(id)?.city ?? null,
          revenue: Number(info.total.toFixed(2)),
          total_revenue: Number(info.total.toFixed(2)),
        }))
        .sort((a, b) => b.revenue - a.revenue)
        .slice(0, limit);
      return json({ data: { top_pharmacies: top } });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin dashboard-recent-payments
  if (path === "superadmin/dashboard-recent-payments" && req.method === "GET") {
    try {
      const qLimit = parseInt(
        new URL(req.url).searchParams.get("limit") ?? "10",
        10,
      );
      const limit = Math.min(50, Math.max(1, Number.isFinite(qLimit) ? qLimit : 10));
      const sales = await sb
        .from("sales")
        .select("id, total, payment_method, created_at, pharmacy_id")
        .eq("status", "completed")
        .order("created_at", { ascending: false })
        .limit(limit);
      const rows = sales.data ?? [];
      const pids = Array.from(
        new Set(rows.map((s: any) => s.pharmacy_id).filter(Boolean)),
      );
      let names = new Map<string, string>();
      if (pids.length > 0) {
        const phRes = await sb
          .from("pharmacies")
          .select("id, name")
          .in("id", pids);
        names = new Map((phRes.data ?? []).map((p: any) => [p.id, p.name]));
      }
      const payments = rows.map((s: any) => ({
        id: s.id,
        type: "sale",
        total: s.total ?? 0,
        amount: s.total ?? 0,
        method: s.payment_method ?? "cash",
        created_at: s.created_at,
        pharmacy_id: s.pharmacy_id,
        pharmacy_name: names.get(s.pharmacy_id) ?? null,
      }));
      return json({ data: { recent_payments: payments } });
    } catch (e) {
      return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
    }
  }

  // Superadmin pharmacies
  if (path === "superadmin/pharmacies") {
    if (req.method === "GET") {
      try {
        /* FIX (partie D) : license_type / license_expiry n'existent pas
           sur la table pharmacies (source vérifiée) — le utilisé précédent
           échouait côté PostgREST (colonne inconnue) et renvoyait une
           liste vide / erreur : c'est la cause signalée « pharmacie de
           test absente de la liste ». Le statut d'abonnement provient de
           la table licenses (dernière licence par pharmacie). */
        const { data, error } = await sb
          .from("pharmacies")
          .select(
            "id, name, slug, city, email, phone, status, created_at",
          )
          .order("created_at", { ascending: false })
          .limit(200);
        if (error)
          return json(
            { error: { code: "QUERY_FAILED", message: error.message } },
            500,
          );

        // Enrich with license + counts
        const pharmacyIds = (data ?? []).map((p: any) => p.id);
        const [usersCount, branchesCount, licenses] = await Promise.all([
          sb
            .from("users")
            .select("pharmacy_id", { count: "exact" })
            .in("pharmacy_id", pharmacyIds),
          sb
            .from("branches")
            .select("pharmacy_id", { count: "exact" })
            .in("pharmacy_id", pharmacyIds),
          sb
            .from("licenses")
            .select("pharmacy_id, type, status, expiry_date")
            .order("activation_date", { ascending: false }),
        ]);

        const usersMap = new Map<string, number>();
        const branchesMap = new Map<string, number>();
        // Dernière licence par pharmacie (ordre activation décroissant).
        const licMap = new Map<string, any>();
        (licenses.data ?? []).forEach((l: any) => {
          if (!licMap.has(l.pharmacy_id)) licMap.set(l.pharmacy_id, l);
        });
        (usersCount.data ?? []).forEach((u: any) => {
          usersMap.set(u.pharmacy_id, (usersMap.get(u.pharmacy_id) ?? 0) + 1);
        });
        (branchesCount.data ?? []).forEach((b: any) => {
          branchesMap.set(b.pharmacy_id, (branchesMap.get(b.pharmacy_id) ?? 0) + 1);
        });

        const enriched = (data ?? []).map((p: any) => ({
          ...p,
          license_type: licMap.get(p.id)?.type ?? null,
          license_expiry: licMap.get(p.id)?.expiry_date ?? null,
          nb_users: usersMap.get(p.id) ?? 0,
          nb_branches: branchesMap.get(p.id) ?? 0,
        }));

        return json({ data: enriched });
      } catch (e) {
        return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
      }
    }

    if (req.method === "POST") {
      try {
        const body = await req.json().catch(() => ({}));
        /* FIX (partie D) : la table pharmacies n'a PAS de colonne
           license_type — l'insert précédent échouait (CREATE_FAILED).
           La licence est attribuée via la table licenses (fonctionnalité
           « Attribution d'abonnement », partie H) — création directe
           sans faux enregistrement. */
        const { name, slug, city, email, phone, address } = body ?? {};
        if (!name || !slug)
          return json(
            {
              error: { code: "VALIDATION", message: "name + slug requis" },
            },
            400,
          );
        const normalizedSlug = String(slug).trim().toLowerCase();
        const { data: dup } = await sb
          .from("pharmacies")
          .select("id")
          .eq("slug", normalizedSlug)
          .maybeSingle();
        if (dup)
          return json(
            { error: { code: "CONFLICT", message: "slug déjà utilisé" } },
            409,
          );
        const { data, error } = await sb.from("pharmacies").insert({
          name,
          slug: normalizedSlug,
          city,
          email,
          phone,
          address,
          status: "active",
        }).select().single();
        if (error)
          return json(
            { error: { code: "CREATE_FAILED", message: error.message } },
            500,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "CREATE_FAILED", message: String(e) } }, 500);
      }
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  // Superadmin prospects
  if (path === "superadmin/prospects") {
    if (req.method === "GET") {
      try {
        const { data, error } = await sb
          .from("prospects")
          .select("*")
          .order("created_at", { ascending: false })
          .limit(200);
        if (error)
          return json(
            { error: { code: "QUERY_FAILED", message: error.message } },
            500,
          );
        return json({ data: data ?? [] });
      } catch (e) {
        return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
      }
    }
    if (req.method === "POST") {
      try {
        const body = await req.json().catch(() => ({}));
        const { name, company, email, phone, estimated_value } = body ?? {};
        if (!name)
          return json(
            { error: { code: "VALIDATION", message: "name requis" } },
            400,
          );
        const { data, error } = await sb.from("prospects").insert({
          name,
          company,
          email,
          phone,
          estimated_value: estimated_value ?? 0,
          status: "new",
        }).select().single();
        if (error)
          return json(
            { error: { code: "CREATE_FAILED", message: error.message } },
            500,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "CREATE_FAILED", message: String(e) } }, 500);
      }
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  // Superadmin invoices
  if (path === "superadmin/invoices") {
    if (req.method === "GET") {
      try {
        const { data, error } = await sb
          .from("invoices")
          .select("*, pharmacies(name)")
          .order("created_at", { ascending: false })
          .limit(200);
        if (error)
          return json(
            { error: { code: "QUERY_FAILED", message: error.message } },
            500,
          );
        /* FIX (partie D) : mapping compat carte CRM — la carte lit
           pharmacy_name / amount ; les colonnes réelles sont
           pharmacies.name (embed) et total. */
        return json({
          data: (data ?? []).map((r: any) => ({
            ...r,
            pharmacy_name: r.pharmacies?.name ?? null,
            amount: r.total,
          })),
        });
      } catch (e) {
        return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
      }
    }
    if (req.method === "POST") {
      try {
        const body = await req.json().catch(() => ({}));
        const { number, pharmacy_id, amount, status } = body ?? {};
        if (!number || !pharmacy_id || amount === undefined || amount === null)
          return json(
            {
              error: {
                code: "VALIDATION",
                message: "number + pharmacy_id + amount requis",
              },
            },
            400,
          );
        /* FIX (partie D) : la table invoices n'a PAS de colonne "amount"
           (subtotal/tax_total/total) et branch_id est NOT NULL — l'insert
           précédent échouait systématiquement (création facture).
           Colonnes réelles : on écrit total + la première agence de la
           pharmacie. Aucune donnée fictive : le montant saisi est celui
           enregistré. */
        let branchId: string | undefined = body?.branch_id;
        if (!branchId) {
          const { data: branch } = await sb
            .from("branches")
            .select("id")
            .eq("pharmacy_id", pharmacy_id)
            .order("is_main", { ascending: false })
            .limit(1)
            .maybeSingle();
          branchId = branch?.id;
        }
        if (!branchId)
          return json(
            {
              error: {
                code: "VALIDATION",
                message:
                  "Aucune agence pour cette pharmacie (branch_id requis)",
              },
            },
            400,
          );
        const { data, error } = await sb.from("invoices").insert({
          number,
          pharmacy_id,
          branch_id: branchId,
          subtotal: amount,
          tax_total: 0,
          total: amount,
          status: status ?? "unpaid",
        }).select().single();
        if (error)
          return json(
            { error: { code: "CREATE_FAILED", message: error.message } },
            500,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "CREATE_FAILED", message: String(e) } }, 500);
      }
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  // Superadmin tickets
  if (path === "superadmin/tickets") {
    if (req.method === "GET") {
      try {
        const { data, error } = await sb
          .from("tickets")
          .select("*, pharmacies(name)")
          .order("created_at", { ascending: false })
          .limit(200);
        if (error)
          return json(
            { error: { code: "QUERY_FAILED", message: error.message } },
            500,
          );
        /* FIX (partie D) : mapping compat carte CRM (pharmacy_name). */
        return json({
          data: (data ?? []).map((r: any) => ({
            ...r,
            pharmacy_name: r.pharmacies?.name ?? null,
          })),
        });
      } catch (e) {
        return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
      }
    }
    if (req.method === "POST") {
      try {
        const body = await req.json().catch(() => ({}));
        const { subject, description, pharmacy_id, priority } = body ?? {};
        if (!subject || !pharmacy_id)
          return json(
            {
              error: {
                code: "VALIDATION",
                message: "subject + pharmacy_id requis",
              },
            },
            400,
          );
        const { data, error } = await sb.from("tickets").insert({
          subject,
          description,
          pharmacy_id,
          priority: priority ?? "medium",
          status: "open",
        }).select().single();
        if (error)
          return json(
            { error: { code: "CREATE_FAILED", message: error.message } },
            500,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "CREATE_FAILED", message: String(e) } }, 500);
      }
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  // Superadmin roles
  if (path === "superadmin/roles" || path.startsWith("superadmin/roles/")) {
    const roleId = path.replace("superadmin/roles/", "");
    const isSingle = roleId && roleId !== "superadmin/roles";

    // Check superadmin for all role operations
    const saRole = await requireSuperAdmin(sb, req);
    if (!saRole.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Gestion des rôles réservée au super administrateur",
          },
        },
        403,
      );

    if (req.method === "GET") {
      if (isSingle) {
        // Get single role with permissions
        try {
          const { data, error } = await sb
            .from("roles")
            .select("*, role_permissions(permission_code)")
            .eq("id", roleId)
            .maybeSingle();
          if (error)
            return json(
              { error: { code: "QUERY_FAILED", message: error.message } },
              500,
            );
          if (!data)
            return json(
              { error: { code: "NOT_FOUND", message: "Rôle introuvable" } },
              404,
            );
          /* FIX (partie D) : mapping permissions (role_permissions
             réelles : role_id + permission_code "module:action"). */
          const permMap2: Record<string, string[]> = {};
          (data.role_permissions ?? []).forEach((p: any) => {
            const code = String(p.permission_code ?? "");
            const sep = code.indexOf(":");
            if (sep > 0) {
              const mod = code.slice(0, sep);
              const act = code.slice(sep + 1);
              (permMap2[mod] ??= []).push(act);
            } else if (code) {
              (permMap2[code] ??= []).push(code);
            }
          });
          return json({ data: { ...data, permissions: permMap2 } });
        } catch (e) {
          return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
        }
      } else {
        // List all roles
        try {
          const { data, error } = await sb
            .from("roles")
            .select("*, role_permissions(permission_code)")
            .order("name");
          if (error)
            return json(
              { error: { code: "QUERY_FAILED", message: error.message } },
              500,
            );
          /* FIX (partie D) : la table role_permissions a les colonnes
             réelles (role_id, permission_code) — format "module:action".
             Mapping compat carte + matrice : permissions = Map<module,
             actions[]>. description n'existe pas sur la table roles. */
          return json({
            data: (data ?? []).map((r: any) => {
              const permMap: Record<string, string[]> = {};
              (r.role_permissions ?? []).forEach((p: any) => {
                const code = String(p.permission_code ?? "");
                const sep = code.indexOf(":");
                if (sep > 0) {
                  const mod = code.slice(0, sep);
                  const act = code.slice(sep + 1);
                  (permMap[mod] ??= []).push(act);
                } else if (code) {
                  (permMap[code] ??= []).push(code);
                }
              });
              return { ...r, permissions: permMap };
            }),
          });
        } catch (e) {
          return json({ error: { code: "QUERY_FAILED", message: String(e) } }, 500);
        }
      }
    }

    if (req.method === "POST") {
      try {
        const body = await req.json().catch(() => ({}));
        /* FIX (partie D) : la table roles n'a PAS de colonne description
           (colonnes réelles : pharmacy_id, name, code, is_system) —
           l'insert précédent échouait universellement (action « Créer
           » du module Rôles non fonctionnelle). */
        const { name, code } = body ?? {};
        if (!name || !code)
          return json(
            { error: { code: "VALIDATION", message: "name + code requis" } },
            400,
          );
        const normalizedCode = String(code).trim().toLowerCase();
        const { data: dup } = await sb
          .from("roles")
          .select("id")
          .eq("code", normalizedCode)
          .maybeSingle();
        if (dup)
          return json(
            { error: { code: "CONFLICT", message: "code déjà utilisé" } },
            409,
          );
        const { data, error } = await sb.from("roles").insert({
          name,
          code: normalizedCode,
          is_system: false,
        }).select().single();
        if (error)
          return json(
            { error: { code: "CREATE_FAILED", message: error.message } },
            500,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "CREATE_FAILED", message: String(e) } }, 500);
      }
    }

    if (isSingle && (req.method === "PUT" || req.method === "PATCH")) {
      try {
        const body = await req.json().catch(() => ({}));
        /* FIX (partie D) : pas de colonne description sur la table roles —
           on ne met à jour que name / code. */
        const { name, code } = body ?? {};
        const updateData: any = {};
        if (name) updateData.name = name;
        if (code) updateData.code = String(code).trim().toLowerCase();
        const { data, error } = await sb
          .from("roles")
          .update(updateData)
          .eq("id", roleId)
          .select()
          .maybeSingle();
        if (error)
          return json(
            { error: { code: "UPDATE_FAILED", message: error.message } },
            500,
          );
        if (!data)
          return json(
            { error: { code: "NOT_FOUND", message: "Rôle introuvable" } },
            404,
          );
        return json({ data });
      } catch (e) {
        return json({ error: { code: "UPDATE_FAILED", message: String(e) } }, 500);
      }
    }

    if (isSingle && req.method === "DELETE") {
      try {
        const { error } = await sb.from("roles").delete().eq("id", roleId);
        if (error)
          return json(
            { error: { code: "DELETE_FAILED", message: error.message } },
            500,
          );
        return json({ data: { message: "Rôle supprimé" } });
      } catch (e) {
        return json({ error: { code: "DELETE_FAILED", message: String(e) } }, 500);
      }
    }

    // Permissions management
    if (isSingle && path === `superadmin/roles/${roleId}/permissions` && req.method === "PUT") {
      try {
        const body = await req.json().catch(() => ({}));
        const permissions = body?.permissions; // Map<module, string[]>
        if (!permissions || typeof permissions !== "object")
          return json(
            { error: { code: "VALIDATION", message: "permissions requis" } },
            500,
          );
        /* FIX (partie D) : la table role_permissions a les colonnes
           réelles (role_id, permission_code) — PAS de colonnes module /
           action. L'insert précédent échouait universellement (édition
           des permissions non fonctionnelle). Format canonique du code :
           "module:action" (identique aux permissions des utilisateurs). */
        await sb.from("role_permissions").delete().eq("role_id", roleId);
        const permsToInsert = Object.entries(permissions).flatMap(([module, actions]) =>
          (actions as string[]).map((action) => ({
            role_id: roleId,
            permission_code: `${module}:${action}`,
          }))
        );
        if (permsToInsert.length > 0) {
          const { error } = await sb.from("role_permissions").insert(permsToInsert);
          if (error)
            return json(
              { error: { code: "UPDATE_FAILED", message: error.message } },
              500,
            );
        }
        return json({ data: { message: "Permissions mises à jour" } });
      } catch (e) {
        return json({ error: { code: "UPDATE_FAILED", message: String(e) } }, 500);
      }
    }

    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  /* ===========================================================
     WHATSAPP / CHATBOT — routes non configurées
     Aucun fournisseur WhatsApp n'est configuré. Ces routes retournent
     une erreur honnête "Non configuré" sans simuler d'envoi.
     =========================================================== */
  const whatsappPaths = [
    "whatsapp/conversations",
    "whatsapp/send",
    "chatbot/message",
    "chatbot/transfer",
  ];
  const isWhatsappPath = whatsappPaths.some(
    (p) => path === p || path.startsWith(p + "/"),
  );
  if (isWhatsappPath) {
    return json(
      {
        error: {
          code: "NOT_CONFIGURED",
          message:
            "WhatsApp n'est pas configuré. Aucun fournisseur ni route backend n'est déployé.",
        },
      },
      503,
    );
  }

  /* ===========================================================
     LICENCES — gestion des abonnements (Super Admin uniquement)
     Table 'licenses' : lecture/écriture avec gestion d'erreur si
     la table n'existe pas encore.

     SECURITE (fix anomalie A02-P1, 2026-12-23, mission Super Admin
     SaaS) : ces routes n'etaient protegeees par AUCUN controle — tout
     utilisateur authentifie d'une pharmacie pouvait lire, creer,
     changer le statut ou renouveler les licences de TOUS les tenants.
     Desormais reservees au super administrateur (verification DB :
     profil actif + is_super_admin), comme les autres routes
     superadminPaths.
     =========================================================== */
  if (path === "licenses" || path === "/licenses") {
    const saLic = await requireSuperAdmin(sb, req);
    if (!saLic.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Accès réservé au super administrateur",
          },
        },
        403,
      );
    if (req.method === "GET") {
      try {
        const { data, error } = await sb
          .from("licenses")
          .select("*")
          .order("created_at", { ascending: false });
        if (error) throw error;
        return json({ data });
      } catch (e) {
        return json(
          { error: { code: "QUERY_FAILED", message: String(e) } },
          500,
        );
      }
    }
    if (req.method === "POST") {
      try {
        const body = (await req.json().catch(() => ({}))) as any;
        const pharmacyId = String(
          body?.pharmacy_id ?? body?.pharmacyId ?? "",
        ).trim();
        if (!pharmacyId) {
          return json(
            { error: { code: "VALIDATION", message: "pharmacy_id requis" } },
            400,
          );
        }
        const allowedTypes = [
          "trial",
          "standard",
          "professional",
          "enterprise",
          "silver",
          "gold",
        ];
        const type = String(body?.type ?? "trial").trim().toLowerCase();
        if (!allowedTypes.includes(type)) {
          return json(
            { error: { code: "VALIDATION", message: "Type de licence invalide" } },
            400,
          );
        }
        const billingCycle =
          String(body?.billing_cycle ?? "monthly") === "annual"
            ? "annual"
            : "monthly";
        const rawDays = Number(body?.duration_days ?? (billingCycle === "annual" ? 365 : 30));
        const days =
          Number.isInteger(rawDays) && rawDays > 0 && rawDays <= 3660
            ? rawDays
            : billingCycle === "annual"
              ? 365
              : 30;
        const rawExpiry =
          typeof body?.expiry_date === "string"
            ? body.expiry_date.trim().slice(0, 10)
            : "";
        const expiryDate = /^\d{4}-\d{2}-\d{2}$/.test(rawExpiry)
          ? rawExpiry
          : computeRenewalExpiry(null, days);
        const allowedStatuses = ["active", "suspended", "expired", "cancelled"];
        const status = allowedStatuses.includes(String(body?.status ?? "active"))
          ? String(body.status ?? "active")
          : "active";
        const row: Record<string, unknown> = {
          pharmacy_id: pharmacyId,
          type,
          status,
          billing_cycle: billingCycle,
          expiry_date: expiryDate,
          modules:
            body?.modules && typeof body.modules === "object" ? body.modules : {},
        };
        const maxUsers = Number(body?.max_users);
        if (Number.isInteger(maxUsers) && maxUsers > 0) row.max_users = maxUsers;
        const maxBranches = Number(body?.max_branches);
        if (Number.isInteger(maxBranches) && maxBranches > 0) {
          row.max_branches = maxBranches;
        }
        const { data, error } = await sb
          .from("licenses")
          .insert(row)
          .select()
          .single();
        if (error) throw error;
        await _logAction(sb, pharmacyId, {
          action: "license_create",
          module: "licenses",
          entityId: data?.id ?? null,
          entity: "license",
          performedBy: saLic.userId,
          newValues: { type, billing_cycle: billingCycle, expiry_date: expiryDate },
          req,
        });
        return json({ data }, 201);
      } catch (e) {
        return json(
          { error: { code: "INSERT_FAILED", message: String(e) } },
          500,
        );
      }
    }
    return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
  }

  if (path.startsWith("licenses/") && path.endsWith("/status")) {
    // POST /licenses/{id}/status — changement de statut d'une licence
    // (Super Admin uniquement — fix sécurité A02-P1 ; audité dans audit_logs)
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const saLicStatus = await requireSuperAdmin(sb, req);
    if (!saLicStatus.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Accès réservé au super administrateur",
          },
        },
        403,
      );
    const parts = path.split("/");
    const licenseId = parts[parts.length - 2];
    try {
      const body = await req.json().catch(() => ({}));
      const { data: prev } = await sb
        .from("licenses")
        .select("id, pharmacy_id, status")
        .eq("id", licenseId)
        .maybeSingle();
      const { data, error } = await sb
        .from("licenses")
        .update({ status: body.status })
        .eq("id", licenseId)
        .select()
        .single();
      if (error) throw error;
      await _logAction(
        sb,
        data?.pharmacy_id ?? prev?.pharmacy_id ?? null,
        {
          action: "license_status_change",
          module: "licenses",
          entityId: licenseId,
          entity: "license",
          performedBy: saLicStatus.userId,
          oldValues: prev ? { status: prev.status } : null,
          newValues: { status: body.status },
          req,
        },
      );
      return json({ data });
    } catch (e) {
      return json(
        { error: { code: "UPDATE_FAILED", message: String(e) } },
        500,
      );
    }
  }

  if (path.startsWith("licenses/") && path.endsWith("/renew")) {
    // POST /licenses/{id}/renew — renouvellement d'une licence
    // (Super Admin uniquement — fix sécurité A02-P1 ; audité dans audit_logs.
    //  L'extension réelle de expiry_date selon le plan est livrée à l'étape 10
    //  de la mission Super Admin SaaS — calculs de dates dans saas.ts.)
    if (req.method !== "POST")
      return json({ error: { code: "METHOD_NOT_ALLOWED" } }, 405);
    const saLicRenew = await requireSuperAdmin(sb, req);
    if (!saLicRenew.allowed)
      return json(
        {
          error: {
            code: "FORBIDDEN",
            message: "Accès réservé au super administrateur",
          },
        },
        403,
      );
    const parts = path.split("/");
    const licenseId = parts[parts.length - 2];
    try {
      const body = (await req.json().catch(() => ({}))) as any;
      const days = Number(body?.days ?? 30);
      if (!Number.isInteger(days) || days <= 0 || days > 3660) {
        return json(
          {
            error: {
              code: "VALIDATION",
              message: "Durée de renouvellement invalide (1 à 3660 jours)",
            },
          },
          400,
        );
      }
      const { data: prevRenew } = await sb
        .from("licenses")
        .select("id, pharmacy_id, status, expiry_date")
        .eq("id", licenseId)
        .maybeSingle();
      if (!prevRenew) {
        return json(
          { error: { code: "NOT_FOUND", message: "Licence introuvable" } },
          404,
        );
      }
      const renewedAt = new Date().toISOString();
      const currentExpiry =
        typeof prevRenew.expiry_date === "string"
          ? prevRenew.expiry_date.slice(0, 10)
          : null;
      const newExpiry = computeRenewalExpiry(currentExpiry, days);
      const { data, error } = await sb
        .from("licenses")
        .update({
          status: "active",
          renewed_at: renewedAt,
          expiry_date: newExpiry,
        })
        .eq("id", licenseId)
        .select()
        .single();
      if (error) throw error;
      await _logAction(
        sb,
        data?.pharmacy_id ?? prevRenew?.pharmacy_id ?? null,
        {
          action: "license_renew",
          module: "licenses",
          entityId: licenseId,
          entity: "license",
          performedBy: saLicRenew.userId,
          oldValues: prevRenew
            ? { status: prevRenew.status, expiry_date: prevRenew.expiry_date }
            : null,
          newValues: {
            status: "active",
            renewed_at: renewedAt,
            expiry_date: newExpiry,
            days,
          },
          req,
        },
      );
      return json({ data });
    } catch (e) {
      return json(
        { error: { code: "UPDATE_FAILED", message: String(e) } },
        500,
      );
    }
  }

  /* ===========================================================
     ROOT
     =========================================================== */
  if (path === "/" || path === "") {
    return json({
      name: "PHARMA+ Edge API (Supabase)",
      version: EDGE_VERSION,
      health: "/health",
      auth: "/auth/login",
    });
  }

  /* ===========================================================
     404
     =========================================================== */
  return json(
    { error: { code: "NOT_FOUND", message: `Route ${path} non trouvée` } },
    404,
  );
  } catch (e) {
    if (traceEnabled) {
      const errName = e instanceof Error ? e.name : "UnknownError";
      const errMsg = sanitizeTrace(e instanceof Error ? e.message : String(e));
      const stack = e instanceof Error && e.stack ? sanitizeTrace(e.stack) : "";
      const stackHead = stack ? stack.split("\n").slice(0, 12).join("\n") : "";
      console.error(
        JSON.stringify({
          scope: "trace_sales",
          reqId: traceId,
          step: traceStep,
          path: tracePath,
          method: traceMethod,
          errName,
          errMsg,
          stackHead,
        }),
      );
    } else {
      console.error("[Edge] exception non interceptée:", String(e));
    }
    return json({ error: { code: "INTERNAL_ERROR", message: String(e) } }, 500);
  }
});
