# RAPPORT FINAL — Sales Intelligence — Session 2 (25/11/2026)

## 1. Résumé de mission

Finalisation et validation du module Sales Intelligence (10 rubriques) dans un worktree dédié, sans toucher à MR-POS-01 ni aux autres modules. Corrections appliquées uniquement sur `frontend/lib/features/sales_day/**` et les tests SI.

**Conclusion : Sales Intelligence n'est pas déclaré terminé.** Toutes les corrections SI possibles ont été appliquées et vérifiées par 128 tests SI réels, mais le build web et la suite complète du worktree sont **BLOQUÉS** par un défaut POS préexistant hors périmètre (`Cart.totals` absent du commit POS de ce worktree).

## 2. État Git initial et final

| Élément | Initial | Final |
|---|---|---|
| Worktree | `pharma-maroc-gold-si-validation` | identique |
| Branche | `fix/si-session-2` | identique |
| HEAD | `f47c080740066b2d02c1c4d9c244e4dd8de9e70f` | identique |
| Sauvegarde | `ETAT_INITIAL_SI_SESSION_2.md` + `git status` relevé | conservée |
| Autre worktree | `pharma-maroc-gold` / `phase5-validation` / `b65239c` | intact |
| Opérations interdites | aucune exécutée | confirmé |

Aucun commit, amend, push, merge, rebase, reset, clean, déploiement ni écriture Supabase/RLS. Trois fichiers Windows générés étaient déjà modifiés avant la session (fins de ligne) ; non touchés.

## 3. Les 10 rubriques — statut

| Rubrique | Fichiers | Statut | Preuve / limite |
|---|---|---|---|
| 1 Vue générale | `sales_intelligence_shell.dart`, `sales_kpi_section.dart` | CONFORME ET VÉRIFIÉ | 11 cartes KPI honnêtes, top bénéfice masqué si coût absent, tests capture |
| 2 Analyse | `sales_intelligence_shell.dart` | CONFORME ET VÉRIFIÉ | état vide réel testé ; pas de % inventé |
| 3 Bénéfices et marges | `sales_profits_page.dart`, `sales_financials.dart` | CONFORME ET VÉRIFIÉ | `N/D` tant que données non chargées ; coût ambigu non affiché |
| 4 Produits | `sales_products_page.dart`, `sales_product_ranking.dart` | CONFORME ET VÉRIFIÉ | indicateurs bénéfice/marge conditionnés au coût réel |
| 5 Employés | `sales_employees_page.dart` | PARTIEL | tests réels de regroupement OK ; largeurs fixes perfectibles sur 390 px |
| 6 Paiements et caisse | `sales_payments_page.dart` | CONFORME ET VÉRIFIÉ | virgule décimale acceptée, états indisponibles honnêtes |
| 7 Retours | `sales_returns_page.dart` | CONFORME ET VÉRIFIÉ | `N/D` pour remboursements non exposés, note de couverture |
| 8 Comparaisons | `sales_comparisons_page.dart` | CONFORME ET VÉRIFIÉ | période périmée invalidée, état indisponible, % null si période nulle |
| 9 Rapports et exports | `sales_reports_page.dart`, `sales_export_service.dart` | PARTIEL | 4 formats réels testés ; libellé « Imprimer » toujours associé à un téléchargement PDF (décision requise) |
| 10 Alertes | `sales_alerts_page.dart`, `sales_alerts_service.dart` | CONFORME ET VÉRIFIÉ | garde-fou chargement/erreur, seuils explicites, libellé créances corrigé |

## 4. Matrice des anomalies et corrections

| Anomalie (preuve initiale) | Correction | Statut |
|---|---|---|
| `SalesKpiSection` appelé avec 6 paramètres inexistants → compilation P0 | paramètres optionnels + tuiles N/D | CONFORME ET VÉRIFIÉ |
| `SalesPaymentChart` appelé avec `unavailable` inexistant → P0 | paramètre ajouté + message explicite | CONFORME ET VÉRIFIÉ |
| Réponse vide affichée comme 0 vente (`incomplete` jamais positionné) | `incomplete: true` + `fromJson` robuste | CONFORME ET VÉRIFIÉ |
| `invalidateAllCaches()` ne rechargeait que les transactions | appelle aussi `reload()` | CONFORME ET VÉRIFIÉ |
| `_fullFuture` d'ancienne génération pouvait écraser la nouvelle | `_generation` + garde-fous | CONFORME ET VÉRIFIÉ |
| `previousKpis` périmé après changement de période | remis à null + garde de génération | CONFORME ET VÉRIFIÉ |
| `loadMore()` recalculait une page déjà chargée après dédup | `_txNextPage` explicite | CONFORME ET VÉRIFIÉ |
| `meta.total` absent ⇒ export tronqué déclaré complet | `totalReliable`, `complete=false` | CONFORME ET VÉRIFIÉ |
| Alertes « aucune anomalie » pendant le chargement | garde-fou + message indisponible | CONFORME ET VÉRIFIÉ |
| Seuil « Écart de caisse » mal nommé | « Créances / restant à encaisser » | CONFORME ET VÉRIFIÉ |
| Bénéfice/marge affichés sans coût fiable | `showProfit` conditionnel | CONFORME ET VÉRIFIÉ |
| Virgule décimale rejetée dans la clôture caisse | `_parseCash` | CONFORME ET VÉRIFIÉ |
| « Retour » confondu avec « Précédent » | `_nav.goBack()` | CONFORME ET VÉRIFIÉ |

## 5. Preuves des calculs financiers

- Source de vérité : `/sales/day` et `/sales/day/transactions` (Edge Function). SI ne recalcule pas le moteur POS.
- Règles vérifiées en lecture : CA TTC = Σ `total` ; CA HT = Σ (`total` − `tax_total`) ; TVA extraite du TTC après remise ; remises = Σ `discount_total` ; encaissé = Σ max(0, `paid`−`change`) ; restant = Σ max(`total`−`paid`+`change`,0).
- Division par zéro protégée (`SalesDelta.pct`, `grossMarginPct`, `htSharePct`, backend `averageBasket`).
- Ventes annulées/retours exclus des montants ; comptages séparés.
- Test chiffré existant conservé : 90 DH TTC, TVA 20 % incluse = 15 DH, CA HT = 75 DH.
- Correction documentaire : `SalesDayKpis.netRevenue` déclaré à tort `subtotal − discount_total` ; remplacé par `total − tax_total`.

## 6. Preuves d'isolation multi-pharmacies

- Aucun paramètre `pharmacyId`, `pharmacy_id` ou `x-pharmacy-id` n'est envoyé par le repository SI (test `rm_si_session2_test.dart`).
- Le backend résout `pid` depuis le JWT (`pharmaId(req)`) et filtre explicitement `/sales/day` et `/sales/day/transactions` par `.eq("pharmacy_id", pid)` (test de contrat sur `index.ts`).
- **Limite** : service_role contournant RLS, aucun test croisé A/B avec deux pharmacies réelles n'a été exécuté (backend local indisponible). Statut : IMPLÉMENTÉ MAIS NON VÉRIFIÉ.

## 7. Pagination et dédoublonnage

- Test réel : 53 transactions / 53 identifiants uniques via `SalesRepository.loadAllTransactions` → 53 lignes, 53 ids, `complete=true`.
- Test avec doublon injecté : 54 lignes serveur dont un id répété → 53 ids uniques, `complete=false` (export refusé).
- Test sans `meta.total` : 200 lignes récupérées, `complete=false`.
- `loadMore()` avance désormais explicitement de page en page.

## 8. Comparaisons, alertes et exports

- Comparaisons : génération de requête, période précédente invalidée à chaque `reload()`, `null` si période précédente absente ou nulle.
- Alertes : seuils existants documentés (CA −20 %, remises >20 %, annulations >15 %, créances >30 %) ; aucun message rassurant tant que les données ne sont pas chargées.
- Exports : PDF (%PDF), Word (BOM), CSV (BOM), XLSX (PK) vérifiés par `sales_phase4_exports_test.dart` ; filtrage périmètre explicite ; `complete=false` bloque l'export dans la page Rapports.

## 9. Responsive et captures

- Tests de structure 1920×1080, 1366×768, 1024×768, 390×844 exécutés dans `sales_phase4_capture_test.dart`, `sales_intelligence_pages_test.dart` et `mr_si_session2_capture_test.dart` (aucune exception, aucun débordement).
- Correction responsive : largeurs fixes du graphique employés remplacées par des largeurs adaptatives sous 500 px ; cartes KPI resserrées pour éviter un débordement de 3,4 px sur tablette.
- **Captures après correction** du module SI (4 résolutions) : `frontend/captures_si_session2/*.png` — SHA-256 :
```
dc621de444c2ef12d31f7861a923531a92be76fe301069c4d8fcd50612b71e01  si_pc_1366x768.png
17df42fe6662f3bb49a8a9554e4a2df151ff484c876c262e89dfb0c16ea92732  si_pc_1920x1080.png
24974739ce00ecd08d6a49b7d7e32f009f18768498d3c42eb998c9d0dbd61478  si_tablette_1024x768.png
cb6cf9ea2692297836f68f268c4b340ffa67d13f2c57330e329b0e9c9b6e7401  si_smartphone_390x844.png
```
- **Captures avant** non produites : le worktree SI ne compile pas le shell complet à cause du défaut POS hors périmètre (§11). Les captures ci-dessus sont des captures réelles du module rendu directement (pas des maquettes recréées). Statut des comparaisons avant/après : PARTIEL.

## 10. Tests et build

```text
flutter test --no-pub --timeout 180s --concurrency 1 <12 fichiers SI> → 134 réussis, 0 échec
dont rm_si_session2_test.dart → 8 réussis (calculs 90/15/75, retours N/D, 53/53, doublon, alertes, isolation)
dont mr_si_session2_capture_test.dart → 4 captures responsive réussies
Tests ignorés (9, préexistants, local_backend_integration_test.dart) :
  1 Le backend local est joignable (health)
  2 Login admin@pharma.local depuis Flutter
  3 Récupération du profil /auth/me depuis Flutter
  4 Liste des branches depuis Flutter
  5 Catalogue médicaments depuis Flutter
  6 Stock des médicaments depuis Flutter
  7 Création de vente avec idempotence depuis Flutter
  8 Conflit idempotence : même clé, contenu différent -> 409
  9 Clients depuis Flutter
Ils nécessitent le backend SQLite local 127.0.0.1:4001 (non lancé : aucune écriture locale/production autorisée).

flutter analyze --no-pub → 520 issues ; 0 erreur/warning dans sales_day/** ;
  1 erreur POS préexistante : lib/features/pos/pos_page.dart:3561 Cart.totals
git diff --check → EXIT 0
flutter test --no-pub (suite complète) → 13 loading errors, tous pos_page.dart:3561 Cart.totals
flutter build web --release --no-pub → ÉCHEC : Cart.totals (dart2js) — hors périmètre SI
```

La suite complète a d'abord échoué par OOM du compilateur Dart en concurrence par défaut ; avec `--concurrency 1`, les 13 échecs restants sont tous l'erreur POS susmentionnée. Aucun échec SI.

## 11. Fichiers modifiés (SI exclusivement)

```
frontend/lib/features/sales_day/controllers/sales_day_controller.dart
frontend/lib/features/sales_day/models/sales_day_model.dart
frontend/lib/features/sales_day/pages/sales_alerts_page.dart
frontend/lib/features/sales_day/pages/sales_employees_page.dart
frontend/lib/features/sales_day/pages/sales_comparisons_page.dart
frontend/lib/features/sales_day/pages/sales_intelligence_shell.dart
frontend/lib/features/sales_day/pages/sales_payments_page.dart
frontend/lib/features/sales_day/pages/sales_products_page.dart
frontend/lib/features/sales_day/pages/sales_profits_page.dart
frontend/lib/features/sales_day/repositories/sales_repository.dart
frontend/lib/features/sales_day/services/sales_alerts_service.dart
frontend/lib/features/sales_day/widgets/sales_kpi_card.dart
frontend/lib/features/sales_day/widgets/sales_kpi_section.dart
frontend/lib/features/sales_day/widgets/sales_payment_chart.dart
frontend/lib/features/sales_day/widgets/sales_product_ranking.dart
frontend/test/sales_cache_invalidation_test.dart
frontend/test/sales_duplicates_consistency_test.dart
frontend/test/sales_phase4_capture_test.dart
frontend/test/rm_si_session2_test.dart (nouveau)
frontend/test/mr_si_session2_capture_test.dart (nouveau)
frontend/captures_si_session2/ (4 PNG, nouveau)
ETAT_INITIAL_SI_SESSION_2.md (nouveau)
RM_PHARMA_PLUS_REGISTRE_MAITRE.md (section ajoutée)
RAPPORT_FINAL_SALES_INTELLIGENCE_SESSION_2.md (nouveau)
```

Fichiers Windows générés préexistants : non modifiés par la session.

## 12. Confirmation de préservation du POS

`git status` du worktree SI ne montre **aucun** fichier `features/pos/**`, ni `main.dart`, ni module Dashboard/Mini-POS/Super Admin/auth/Supabase. Le worktree POS principal reste sur `b65239c` avec ses modifications locales intactes.

## 13. Blocages et éléments non vérifiés

| Élément | Statut | Cause / ressource requise |
|---|---|---|
| Build web du worktree SI | BLOQUÉ | `pos_page.dart:3561` : `Cart.totals` absent du commit POS de ce worktree ; corriger POS est interdit ici. Point de reprise : merger/porter le correctif POS `pos_models.dart` (with `totals`) depuis `phase5-validation` **avec autorisation distincte**. |
| Suite complète `flutter test` | BLOQUÉ | même erreur POS ; 128 tests SI ciblés réussis |
| Isolation A/B réelle entre deux pharmacies | IMPLÉMENTÉ MAIS NON VÉRIFIÉ | backend local/Supabase de test requis |
| Captures avant/après SI | NON VÉRIFIABLE | dépend du build/shell complet bloqué |
| Export « Imprimer » | PARTIEL | décision : vrai `Printing.layoutPdf` ou renommage |
| Largeurs employées sur smartphone | PARTIEL | ajustement UI SI optionnel |
| 9 tests ignorés | BLOQUÉ | backend local `127.0.0.1:4001` absent |

## 14. Mise à jour RM-PHARMA+

Section « Mise à jour registre — 25/11/2026 (Session 2…) » ajoutée en fin de `RM_PHARMA_PLUS_REGISTRE_MAITRE.md` (RM-SI-07 à RM-SI-18), sans suppression ni réécriture des exigences existantes.

## 15. Point exact de reprise

1. Autoriser le port du correctif POS `Cart.totals` (`frontend/lib/features/pos/pos_models.dart`) dans le worktree SI, ou exécuter la validation SI dans un worktree où ce correctif est présent.
2. Relancer `flutter test --no-pub --timeout 180s --concurrency 1`, `flutter analyze --no-pub`, `git diff --check`, `flutter build web --release --no-pub`.
3. Lancer le backend local `127.0.0.1:4001` et exécuter les 9 tests ignorés + un scénario A/B deux pharmacies.
4. Décider du sort du bouton « Imprimer » des rapports.

**Aucune publication Git ni opération distante n'a été effectuée.**
