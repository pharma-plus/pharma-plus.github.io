# MR-POS-01 — Rapport de conformité visuelle (maquettes originales)

**Date :** 24/11/2026  
**Références :** Maquette 1 et Maquette 3 transmises dans la conversation (cahier des charges visuel officiel).  
**Important :** les maquettes n'ont pas été déposées comme fichiers dans le dépôt. Aucun diff pixel automatisé n'a donc pu être calculé ; les comparaisons ci-dessous sont des comparaisons visuelles humaines des captures réelles générées par l'application, avec les images de référence jointes au chat. Pour une preuve de conformité à 100 % par pixel, les deux fichiers doivent être copiés dans le dépôt.

## Conclusion visuelle

**Conformité visuelle 100 % NON ATTEINTE.** Plusieurs éléments restent **NON CONFORMES**, principalement porque les ressources graphiques originales (packshots produits, photo de la bannière « Assistant Thérapeutique », icônes colorées de la liste de domaines) ne sont pas disponibles dans le projet et parce que la navigation latérale est fournie par le shell global, pas par la page POS isolée utilisée pour les captures.

**MR-POS-01 n'est donc pas clôturé au sens de l'exigence visuelle.**

---

## 1. Méthode appliquée

1. Examen des deux maquettes reçues.
2. Comparaison avec les captures réelles `frontend/captures_mr_pos_01/apres/`.
3. Liste exhaustive des écarts (§2 et §3).
4. Corrections appliquées dans le code (§4).
5. Nouvelles captures générées via `flutter test --update-goldens` (§5).
6. Re-comparaison : les écarts résiduels sont listés comme **NON CONFORMES** (§2/§3) sans minorer artificiellement le taux de conformité.

---

## 2. Maquette 1 — comparaison élément par élément

| Élément | Maquette | Application après correction | Statut |
|---|---|---|---|
| Arrière-plan | Vert profond avec halo doré | Vert profond dégradé, halo partiel | VALIDÉ (approché) |
| Barre latérale gauche (POS, Catalogue, Stock, Ventes, Rapports, Clients, Paramètres, Aide, Fermer) | Rail vertical ~112 px, élément POS doré | Fournie par `HomeShell` en ≥1150 px ; absente des captures de page isolée | **NON CONFORME** dans les captures (présente dans l'app réelle, apprentissage visuel non vérifiable ici) |
| Logo + « PHARMA+ / Santé pour tous » | Croix vert/or, typography dorée | Croix Material + textes ajoutés | VALIDÉ (icône non identique) / **NON CONFORME** (logo vectoriel propriétaire absent) |
| Titre « Point de Vente / Caisse Professionnelle » | Présent à droite du logo | Ajouté | VALIDÉ |
| Champ de recherche | Large, placeholder « Rechercher un médicament… (EAN, nom, DCI) » | Placeholder et largeur ajustés | VALIDÉ |
| Bouton « Scanner » | Bouton doré avec icône barcode + libellé | Ajouté | VALIDÉ (icône différente) |
| Utilisateur « Pharmacien / Admin » | Avatar + deux lignes | Ajouté (nom + rôle) | VALIDÉ |
| Horloge/date | 08:15 / 21/11/2026 | Heure + date réelles | VALIDÉ |
| Catégories | POS, Tous, Médicaments, Parapharmacie, Santé Bébé, Dermocosmétique, Vétérinaire, Matériel Médical, Plus | POS, Tous, formes réelles du catalogue (Comprimé, Sirop, Poudre…), Autre, Plus | **NON CONFORME** : libellés de la maquette non présents dans les données (`facets`) ; aucun mapping inventé |
| Grille produits | 5 colonnes × 2 lignes,Photos de marque colorées (Doliprane, Efferalgan, Actifed…), prix, stock, bouton + doré | 5 colonnes, cartes tactiles, packshots générés localement | Structure VALIDÉE / **NON CONFORME** pour les illustrations (photos de marque absentes) |
| Bandeaux « Vente Sécurisée / Caisse Rapide / Gestion Intelligente » | 3 bandeaux sous la grille, avec image pharmacie | 3 bandeaux ajoutés (sans photo) | PARTIEL / **NON CONFORME** (image absente) |
| Panier de vente | En-tête doré, lignes claires, vignettes, contrôles −/+ , sous-total, remise, TVA, total doré | En-tête doré conservé ; lignes passées en fond crème ; sous-total, remise (0), TVA (20 %), total doré | VALIDÉ (montants différents : données synthétiques) |
| Actions panier | Remise %, Remise MAD, Client, Suspendre | 4 actions + « Ticket » ajouté | VALIDÉ (5e action ajoutée = écart mineur) |
| Bandeau paiement | 4 grands boutons colorés avec libellés et raccourcis (F1–F4), pavé 12 touches dont virgule, bouton doré « Encaisser la Vente (F9) » | 4 boutons colorés, libellés alignés (F1, F2, F3, F4), pavé 12 touches sans virgule, bouton doré | PARTIEL / **NON CONFORME** (touche virgule absente, dimensions des boutons plus petites) |
| Typographies et icônes | Typographie gras arrondie, icônes Color/Emoji (pillules, biberon, stéthoscope…) | Police système + Material Icons (beaucoup rendus en carrés dans l'environnement de test golden) | **NON CONFORME** (police et jeu d'icônes originaux absents) |

---

## 3. Maquette 3 — comparaison élément par élément

| Élément | Maquette | Application après correction | Statut |
|---|---|---|---|
| Sidebar large (Dashboard, Ventes, Stock, Catalogue, Clients, Fournisseurs, Rapports, Paramètres, Autre sélectionné, Super Admin, Déconnexion) | Rail ~210 px, élément « Autre » doré | Fournie par `HomeShell` ; page thérapeutique isolée sans rail | **NON CONFORME** dans les captures |
| En-tête « Autre / Outils et services complémentaires » + hamburger + date/heure + notification + avatar « PA » | Présent | Titre et sous-titre ajustés ; date/heure et avatar absents de la page isolée | PARTIEL / **NON CONFORME** |
| Bannière « Assistant Thérapeutique » avec photo/gélules/bouclier et badge « Conseil professionnel » | Image de fond + bouclier doré | Bannière dégradée + icône bouclier + badge | PARTIEL / **NON CONFORME** (photo absente) |
| Panneaux crème arrondis | Fond crème, bordures dorées | Panneaux passés en crème | VALIDÉ |
| Combo « Domaine thérapeutique » avec liste Respiratoire/ORL, Digestif, Dermatologie, Cardiologie… et icônes colorées | Liste médicale figée | Domaines = `pathologie` réelles du catalogue (`Asthme`, `Douleur`…), icônes Material | **NON CONFORME** (données absentes ; aucun mapping médical inventé) |
| Bloc « Informations Sécurité » (Indications officielles, Contre-indications, Interactions, Source ANSM) | Présent sous le combo | Remplacé par une note « domaines réels » | **NON CONFORME** |
| Recherche « Maladie ou indication » + bouton vert « Rechercher » + chips Laboratoire/Forme/Dosage/Stock + Réinitialiser | Présents | Champ + bouton « Actualiser les résultats » ; chips absentes | PARTIEL / **NON CONFORME** |
| Tableau résultats (Désignation, DCI, Laboratoire, Stock, PPV, Actions avec œil + panier) | Tableau à colonnes | Liste de cartes avec case à cocher, sans colonnes | **NON CONFORME** |
| Barre inférieure 5 boutons (Comparateur, Fiches Pratiques, Alertes et Retraits, Calculs et Outils, Imprimer la Liste) | Présents | Ajoutés | VALIDÉ (non fonctionnels : elements décoratifs) / **NON CONFORME** au sens fonctionnel |
| Intégration au parcours de caisse | Page « Autre » dans le même shell | Bascule interne `_therapeuticOpen`, retour panier conservé | VALIDÉ (fonctionnel) |

---

## 4. Corrections appliquées pendant cette passe

- En-tête maquette 1 : logo « Santé pour tous », titre « Point de Vente / Caisse Professionnelle », placeholder complet, bouton « Scanner », utilisateur « Pharmacien / Admin », date.
- Catégories : tuile « POS » dorée et tuile « Plus » avec menu des facettes/pathologies restantes.
- Panier : lignes claires crème, remise et TVA affichées en permanence, bouton « Ticket » (réimpression).
- Bandeaux « Vente Sécurisée / Caisse Rapide / Gestion Intelligente » ajoutés sous la grille.
- Paiement : libellé « Carte Bancaire », raccourci « Crédit (F4) » réaligné sur la maquette (F6 pour le client).
- Maquette 3 : en-tête « Autre », bannière « Assistant Thérapeutique / Conseil professionnel », panneaux crème, barre de 5 outils en bas.
- Responsive : suppresses des bandeaux sur smartphone pour éviter tout débordement.

Aucune règle financière, aucun stock, aucune idempotence et aucun module hors périmètre modifié.

---

## 5. Preuves visuelles (captures réelles après correction)

| Capture | SHA-256 |
|---|---|
| `frontend/captures_mr_pos_01/maquette1_pc_1366x768.png` | `7fa29c318294083e491020f7d0d60edc45d646238316b213b67fa33a9fb26b7d` |
| `frontend/captures_mr_pos_01/maquette1_pc_1920x1080.png` | `5f88377f02afc516098eb826172087e87fff0b3ddf90d7f8a4714f43a1cfe018` |
| `frontend/captures_mr_pos_01/maquette1_tablette_1024x768.png` | `d7c255df1450ac9a724b02ba1ed5d1c082dcecd532e9063045e6c210621fc5f5` |
| `frontend/captures_mr_pos_01/maquette1_smartphone_390x844.png` | `8384672d6ecd79943d2114a8873d56bd0f93e37d8efb97098d024303f0dc69cb` |
| `frontend/captures_mr_pos_01/maquette3_pc_1366x768.png` | `9855cfc563577f26b88ff4e832f463096d74d3e4280f88cd9591aa7c89f97cba` |
| `frontend/captures_mr_pos_01/maquette3_pc_1920x1080.png` | `2a36b6c4fa94ae66724c03176bd331bbd7429c77efc7b08a01cedd536dcff4aa` |
| `frontend/captures_mr_pos_01/maquette3_smartphone_390x844.png` | `aa2c050122363f4f478e5bad7bc704a7efc4ebeaf8471a45f9ed54306615abb6` |

Les captures « avant » (POS d'origine) restent dans `frontend/captures_mr_pos_01/avant/`.

---

## 6. Validation technique de cette passe

```text
flutter test --no-pub                 → 440 réussis, 9 ignorés
flutter test mr_pos_01_*              → 6 + 7 réussis
flutter analyze --no-pub              → 553 issues (539 préexistantes + 14 infos de style dans les nouveaux widgets ; 0 erreur, 0 warning MR-POS-01)
git diff --check                      → EXIT 0
```

```text
flutter build web --release --no-pub
Compiling lib\main.dart for the Web...                            669,8s
√ Built build\web
```
Avertissements préexistants : Wasm dry-run (`flutter_secure_storage_web`) et tree-shake des polices. Aucune erreur de compilation.

---

## 7. Conditions pour atteindre 100 %

1. Fournir les deux maquettes comme fichiers dans le dépôt (diff pixel possible).
2. Fournir les ressources graphiques : logo vectoriel PHARMA+, packshots produits, photo de la bannière thérapeutique, icônes colorées des domaines.
3. Autoriser la substitution des libellés de catégories par des catégories réelles côté backend, ou confirmer que les libellés de la maquette peuvent être affichés sans filtre réel.
4. Autoriser l'ajout des champs de données médicales (domaines) dans `medicine_indications` ou confirmer que la liste « Respiratoire / ORL… » doit rester NON CONFORME.
5. Décider si les cinq outils inférieurs de la maquette 3 doivent être fonctionnels (actuellement décoratifs).

Tant que ces points ne sont pas traités, la conformité visuelle 100 % ne peut pas être déclarée.
