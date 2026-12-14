# Procédure — test d'isolation A/B réel Sales Intelligence (STAGING)

## Prérequis (à fournir par l'exploitant, jamais de secrets dans le dépôt)

- Edge Function `pharma-api` déployée sur STAGING `fsonhwzqkxbpltbwkgvz`.
- Deux pharmacies synthétiques distinctes A et B avec UUID.
- Deux comptes de test (JWT) rattachés respectivement à A et B.
- Ventes synthétiques distinctes sur une période commune (ex. 2026-11-01 → 2026-12-01).

## Vérification de la cible avant exécution

```powershell
curl.exe -sS -m 20 -w "HTTP=%{http_code}\n" `
  https://fsonhwzqkxbpltbwkgvz.supabase.co/functions/v1/pharma-api/api/v1/health
```

La réponse doit venir de STAGING. Toute cible `lwepnnecnrqdzadesyqo` (production) interdit l'exécution.

## Exécution du test réel

```powershell
cd frontend
flutter test --no-pub --timeout 180s `
  --dart-define=SI_STAGING_URL=https://fsonhwzqkxbpltbwkgvz.supabase.co/functions/v1/pharma-api/api/v1 `
  --dart-define=SI_TOKEN_A=<JWT_COMPTE_A> `
  --dart-define=SI_TOKEN_B=<JWT_COMPTE_B> `
  --dart-define=SI_PHARMACY_A_ID=<UUID_A> `
  --dart-define=SI_PHARMACY_B_ID=<UUID_B> `
  test/si_staging_isolation_test.dart
```

Sans ces variables, le test est **skippé** avec un motif explicite : aucun test simulé ne prétend valider l'isolation.

## Scénarios couverts

1. A lit `/sales/day/transactions` : toutes les lignes portent `pharmacy_id = A`.
2. B lit la même route : toutes les lignes portent `pharmacy_id = B`.
3. Les identifiants de transactions des deux jeux sont disjoints.
4. A tente d'imposer `pharmacyId`/`pharmacy_id = B` : le serveur l'ignore et renvoie les données de A.

## Extension nécessaire pour la clôture 100 %

Le test fourni couvre la route transactions. Pour une clôture complète, étendre la même matrice aux dix rubriques : `/sales/day` (KPI, paiements, top produits, alertes), exports, comparaisons, pagination multi-pages, retours et employés. Ajouter les 9 tests `local_backend_integration_test.dart` exécutés contre un backend autorisé exposant les mêmes contrats.
