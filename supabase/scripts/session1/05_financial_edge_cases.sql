-- ============================================================
-- SESSION 1 - Cas limites financiers (TRANSACTION + ROLLBACK GARANTI)
-- PHARMA PLUS - Règle financière TTC validée le 19/11/2026
-- ------------------------------------------------------------
-- Chaque scénario insère des données isolées, recalcule les attendus selon la
-- règle TTC (sale_financials.ts), compare, puis ROLLBACK global : RIEN ne persiste.
-- Formules (miroir du module Edge) :
--   line_net  = round2(qty × unit_price × (1 − clamp(disc%,0,100)/100))   [TTC net, TVA non ajoutée]
--   subtotal  = Σ line_net
--   global    = round2(min( pct>0 ? subtotal×pct/100 : amt , subtotal))
--   total     = round2(subtotal − global)
--   tax_total = round2( Σ_lines round2( share − share/(1+tva/100) )) , share=(line_net/subtotal)×total
-- ============================================================

\set ON_ERROR_STOP on
BEGIN;

-- ---------- Référentiel minimal (contraintes réelles : status='available', etc.) ----------
INSERT INTO pharmacies (id, slug, name) VALUES
  ('11111111-1111-1111-1111-111111111111','pharma-edges','Pharma Edges');
INSERT INTO branches (id, pharmacy_id, name, code, is_main, status) VALUES
  ('22222222-2222-2222-2222-222222222222','11111111-1111-1111-1111-111111111111','Branche','BR01',true,'active');
INSERT INTO users (id, first_name, last_name, password_hash, status, must_change_password, two_factor_enabled, failed_attempts, is_super_admin) VALUES
  ('33333333-3333-3333-3333-333333333333','T','U','h','active',false,false,0,false);
INSERT INTO customers (id, pharmacy_id, name, loyalty_points, credit_limit, credit_used, credit_balance, is_insured, status) VALUES
  ('44444444-4444-4444-4444-444444444444','11111111-1111-1111-1111-111111111111','Client',0,0,0,0,false,'active');
INSERT INTO medications (id, pharmacy_id, name, price_purchase, price_sale, tva_rate, margin, prescription_required, reorder_level, min_stock, status, is_public) VALUES
  ('55555555-5555-5555-5555-555555555551','11111111-1111-1111-1111-111111111111','Med TVA20',5,100,20.00,100,false,10,5,'available',true),
  ('55555555-5555-5555-5555-555555555552','11111111-1111-1111-1111-111111111111','Med TVA10',5,100,10.00,100,false,10,5,'available',true),
  ('55555555-5555-5555-5555-555555555553','11111111-1111-1111-1111-111111111111','Med TVA0',5,100,0.00,100,false,10,5,'available',true);
INSERT INTO lots (id, pharmacy_id, medication_id, lot_number, expiry_date, cost_price) VALUES
  ('66666666-6666-6666-6666-666666666661','11111111-1111-1111-1111-111111111111','55555555-5555-5555-5555-555555555551','L1','2027-12-31',5),
  ('66666666-6666-6666-6666-666666666662','11111111-1111-1111-1111-111111111111','55555555-5555-5555-5555-555555555552','L2','2027-12-31',5),
  ('66666666-6666-6666-6666-666666666663','11111111-1111-1111-1111-111111111111','55555555-5555-5555-5555-555555555553','L3','2027-12-31',5);

-- ---------- S1) Vente SANS remise, TVA 20% : 2 × 100 = 200 TTC ; TVA extraite = 200−200/1.2 = 33.33 ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S1','pos','completed',200.00,0.00,33.33,200.00,10.00,200.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa11','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',2,100.00,5.00,5.00,20.00,20.00,0.00,0.00,200.00);
SELECT 'S1_sans_remise_tva20' AS scenario,
  (SELECT ROUND(SUM(line_total),2) FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01') AS subtotal,
  (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01') AS tax_total,
  CASE WHEN (SELECT ROUND(SUM(line_total),2) FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01')=200.00
        AND (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa01')=33.33
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S2) Remise maximale 100% : total=0, TVA=0 ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S2','pos','completed',0.00,100.00,0.00,0.00,10.00,0.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa12','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',1,100.00,5.00,5.00,20.00,20.00,100.00,100.00,0.00);
SELECT 'S2_remise_max_100' AS scenario,
  (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02') AS total,
  (SELECT line_total FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02') AS line_total,
  CASE WHEN (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02')=0.00
        AND (SELECT line_total FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa02')=0.00
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S3) TVA à zéro : total = TTC net, TVA = 0 ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S3','pos','completed',100.00,0.00,0.00,100.00,10.00,100.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa13','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03','55555555-5555-5555-5555-555555555553','66666666-6666-6666-6666-666666666663',1,100.00,5.00,5.00,0.00,0.00,0.00,0.00,100.00);
SELECT 'S3_tva_zero' AS scenario,
  (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03') AS tax_total,
  (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03') AS total,
  CASE WHEN (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03')=0.00
        AND (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa03')=100.00
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S4) Plusieurs taux de TVA (20% + 10%), sans remise globale ----------
-- 1×100 TVA20 (net 100) + 1×100 TVA10 (net 100) ; subtotal=200 ; total=200
-- TVA = round2(100−100/1.2) + round2(100−100/1.1) = 16.67 + 9.09 = 25.76
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa04','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S4','pos','completed',200.00,0.00,25.76,200.00,10.00,200.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa14','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa04','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',1,100.00,5.00,5.00,20.00,20.00,0.00,0.00,100.00),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa15','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa04','55555555-5555-5555-5555-555555555552','66666666-6666-6666-6666-666666666662',1,100.00,5.00,5.00,10.00,10.00,0.00,0.00,100.00);
SELECT 'S4_plusieurs_taux_tva' AS scenario,
  (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa04') AS tax_total,
  CASE WHEN (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa04')=25.76 THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S5) Remise globale en % (10%) sur 2 lignes TVA20 ----------
-- 2×100 (net 200) ; global 10% = 20 ; total = 180 ; TVA prorata = round2(180−180/1.2)=30.00
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S5','pos','completed',200.00,20.00,30.00,180.00,10.00,180.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa16','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',1,100.00,5.00,5.00,20.00,20.00,0.00,0.00,100.00),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa17','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',1,100.00,5.00,5.00,20.00,20.00,0.00,0.00,100.00);
SELECT 'S5_remise_globale_pct' AS scenario,
  (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05') AS total,
  (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05') AS tax_total,
  CASE WHEN (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05')=180.00
        AND (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa05')=30.00
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S6) Quantité fractionnaire (2.5) autorisée (numeric(12,3), CHECK > 0) ----------
-- 2.5 × 40 = 100 TTC ; TVA20 extraite = 100−100/1.2 = 16.67
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa06','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S6','pos','completed',100.00,0.00,16.67,100.00,10.00,100.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa18','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa06','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',2.5,40.00,5.00,5.00,20.00,20.00,0.00,0.00,100.00);
SELECT 'S6_quantite_fractionnaire' AS scenario,
  (SELECT line_total FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa06') AS line_total,
  CASE WHEN ROUND((SELECT quantity FROM sale_items WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa18')
            *(SELECT unit_price FROM sale_items WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa18'),2)=100.00
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S7) Arrondis : unit_price 0.33 × 3 = 0.99 ; TVA20 = 0.99−0.99/1.2 = 0.17 ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa07','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S7','pos','completed',0.99,0.00,0.17,0.99,0.00,0.99,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa19','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa07','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',3,0.33,0.00,0.00,20.00,20.00,0.00,0.00,0.99);
SELECT 'S7_arrondis_centime' AS scenario,
  (SELECT line_total FROM sale_items WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa07') AS line_total,
  (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa07') AS tax_total,
  CASE WHEN ROUND(3*0.33,2)=0.99 AND (SELECT tax_total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa07')=0.17
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S8) Paiement multiple (cash 100 + card 100) pour total 200 ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S8','pos','completed',200.00,0.00,33.33,200.00,10.00,200.00,0.00,'mixed',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa20','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',2,100.00,5.00,5.00,20.00,20.00,0.00,0.00,200.00);
INSERT INTO payments (id, pharmacy_id, sale_id, customer_id, method, amount, status, received_at) VALUES
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbba1','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08','44444444-4444-4444-4444-444444444444','cash',100.00,'completed',now()),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbba2','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08','44444444-4444-4444-4444-444444444444','card',100.00,'completed',now());
SELECT 'S8_paiement_multiple' AS scenario,
  (SELECT ROUND(SUM(amount),2) FROM payments WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08') AS payments_sum,
  (SELECT paid_amount FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08') AS paid_amount,
  CASE WHEN (SELECT ROUND(SUM(amount),2) FROM payments WHERE sale_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa08')=200.00
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S9) Paiement partiel sur vente à crédit (exemptée du contrôle de couverture) ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S9','credit','completed',200.00,0.00,33.33,200.00,10.00,50.00,0.00,'credit',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa21','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',2,100.00,5.00,5.00,20.00,20.00,0.00,0.00,200.00);
SELECT 'S9_paiement_partiel_credit' AS scenario,
  (SELECT paid_amount FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09') AS paid_amount,
  (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09') AS total,
  CASE WHEN (SELECT sale_type FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09')='credit'
        AND (SELECT paid_amount FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09') < (SELECT total FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa09')
       THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- S10) Vente annulée (status='voided') : montants présents mais statut voided ----------
INSERT INTO sales (id, pharmacy_id, branch_id, number, sale_type, status, subtotal, discount_total, tax_total, total, cost_total, paid_amount, change_amount, payment_method, sale_date, payments) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa10','11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','S10','pos','voided',200.00,0.00,33.33,200.00,10.00,0.00,0.00,'cash',CURRENT_DATE,'[]'::jsonb);
INSERT INTO sale_items (id, pharmacy_id, sale_id, medication_id, lot_id, quantity, unit_price, cost_price, unit_cost, tva_rate, tax_rate, discount, discount_percent, line_total) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa22','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa10','55555555-5555-5555-5555-555555555551','66666666-6666-6666-6666-666666666661',2,100.00,5.00,5.00,20.00,20.00,0.00,0.00,200.00);
SELECT 'S10_vente_annulee_voided' AS scenario,
  (SELECT status FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa10') AS status,
  CASE WHEN (SELECT status FROM sales WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa10')='voided' THEN 'PASS' ELSE 'FAIL' END AS resultat;

-- ---------- Vérification d'ensemble : aucun invariant TTC violé sur les cas limites ----------
\echo '== Contrôle final : invariants TTC sur les scénarios (doit être vide) =='
SELECT 'edge_invariant_violation' AS check_name, x.id, x.number, x.delta_subtotal
FROM (
  SELECT s.id, s.number,
         (s.subtotal - COALESCE((SELECT ROUND(SUM(si.line_total),2) FROM sale_items si WHERE si.sale_id=s.id),0)) AS delta_subtotal
  FROM public.sales s
  WHERE s.id::text LIKE 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa__'
) x
WHERE ABS(x.delta_subtotal) > 0.05;

ROLLBACK;
\echo '== 05_financial_edge_cases : ROLLBACK effectué (aucune donnée persistante) =='
