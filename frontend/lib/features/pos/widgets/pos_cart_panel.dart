// MR-POS-01 — Panier unique de la caisse (maquette 1).
//
// Ce panneau est purement présentationnel : il reçoit le panier et les totaux
// du moteur commercial unique (Cart / calculateSaleTotal). Aucun calcul
// financier n'est dupliqué ici.
import 'package:flutter/material.dart';

import '../../../core/utils/calculations.dart';
import '../../../core/utils/format.dart';
import '../pos_models.dart';
import 'pos_product_card.dart';
import 'pos_theme.dart';

class PosCartPanel extends StatelessWidget {
  final List<CartLine> lines;
  final SaleTotals totals;
  final int itemCount;
  final bool isPercentDiscount;
  final double discountInput;
  final String? customerName;
  final bool isCash;
  final double received;
  final double due;
  final double change;
  final bool checkout;
  final Widget? heldSales;
  final VoidCallback onClear;
  final VoidCallback onDiscountPercent;
  final VoidCallback onDiscountAmount;
  final VoidCallback onCustomer;
  final VoidCallback onHold;
  final VoidCallback onReprint;
  final void Function(CartLine line) onMinus;
  final void Function(CartLine line) onPlus;
  final void Function(CartLine line) onRemove;
  final VoidCallback onInfo;
  final bool compact;

  const PosCartPanel({
    super.key,
    required this.lines,
    required this.totals,
    required this.itemCount,
    required this.isPercentDiscount,
    required this.discountInput,
    required this.customerName,
    required this.isCash,
    required this.received,
    required this.due,
    required this.change,
    required this.checkout,
    required this.onClear,
    required this.onDiscountPercent,
    required this.onDiscountAmount,
    required this.onCustomer,
    required this.onHold,
    required this.onReprint,
    required this.onMinus,
    required this.onPlus,
    required this.onRemove,
    required this.onInfo,
    this.compact = false,
    this.heldSales,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: PosPalette.panelDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Container(height: 1, color: PosPalette.border),
          Expanded(
            child: lines.isEmpty
                ? _empty()
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: lines.length,
                    separatorBuilder: (_, __) => Divider(
                      height: 1,
                      color: PosPalette.border.withValues(alpha: 0.6),
                    ),
                    itemBuilder: (context, i) {
                      final line = lines[i];
                      return _CartLineRow(
                        line: line,
                        onMinus: () => onMinus(line),
                        onPlus: () => onPlus(line),
                        onRemove: () => onRemove(line),
                        onInfo: onInfo,
                      );
                    },
                  ),
          ),
          if (heldSales != null) heldSales!,
          Container(height: 1, color: PosPalette.border),
          _totalsBlock(),
          _actions(),
        ],
      ),
    );
  }

  Widget _header() {
    return Container(
      height: compact ? 42 : 50,
      padding: const EdgeInsets.only(left: 14, right: 4),
      decoration: BoxDecoration(
        gradient: PosPalette.goldGradient,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(15)),
      ),
      child: Row(
        children: [
          const Icon(Icons.shopping_cart_rounded,
              size: 20, color: PosPalette.panel),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Panier de vente ($itemCount)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: PosPalette.panel,
                fontSize: 14.5,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          Tooltip(
            message: 'Vider le panier',
            child: IconButton(
              key: const ValueKey('pos-cart-clear'),
              onPressed: lines.isEmpty ? null : onClear,
              icon: const Icon(Icons.delete_outline_rounded, size: 21),
              color: PosPalette.panel,
              disabledColor: PosPalette.panel.withValues(alpha: 0.3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    // Le panneau peut être très court (petit écran, ou juste après une vente
    // quand les totaux occupent l'espace) : l'état vide reste compact et
    // défilable plutôt que de provoquer un débordement.
    return LayoutBuilder(
      builder: (context, c) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: c.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.shopping_cart_outlined,
                      size: 28,
                      color: PosPalette.mutedSoft.withValues(alpha: 0.7)),
                  const SizedBox(height: 4),
                  const Text('Panier vide',
                      style: TextStyle(
                          color: PosPalette.text,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(
                    'Touchez un produit ou scannez son code-barres.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: PosPalette.muted.withValues(alpha: 0.8),
                        fontSize: 10.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _totalsBlock() {
    final discount = totals.discount;
    final tvaRate = lines.isEmpty ? 0 : lines.first.tvaRate.round();
    final discountLabel = isPercentDiscount
        ? 'Remise (${discountInput.toStringAsFixed(discountInput == discountInput.roundToDouble() ? 0 : 2)}%)'
        : 'Remise (${Fmt.money(discountInput)})';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      color: PosPalette.background.withValues(alpha: 0.35),
      child: Column(
        children: [
          _totalRow('Sous-total', Fmt.money(totals.subtotal),
              color: PosPalette.text),
          if (customerName != null)
            _totalRow('Client', customerName!, color: PosPalette.goldLight),
          _totalRow(discountLabel, '- ${Fmt.money(discount)}',
              color: discount > 0 ? PosPalette.danger : PosPalette.muted),
          _totalRow('TVA ($tvaRate%)', Fmt.money(totals.tva),
              color: PosPalette.muted),
          if (isCash && received > 0)
            _totalRow(
              received + 0.009 >= totals.total
                  ? 'Monnaie à rendre'
                  : 'Reste à payer',
              Fmt.money(received + 0.009 >= totals.total ? change : due),
              color: received + 0.009 >= totals.total
                  ? PosPalette.green
                  : PosPalette.orange,
            ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              gradient: PosPalette.goldGradient,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Total TTC',
                    style: TextStyle(
                        color: PosPalette.panel,
                        fontSize: 14,
                        fontWeight: FontWeight.w900)),
                Text(
                  Fmt.money(totals.total),
                  style: const TextStyle(
                      color: PosPalette.panel,
                      fontSize: 21,
                      fontWeight: FontWeight.w900),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _totalRow(String label, String value, {required Color color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: PosPalette.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ),
          Text(value,
              style: TextStyle(
                  color: color, fontSize: 12.5, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }

  Widget _actions() {
    return Padding(
      padding: EdgeInsets.fromLTRB(10, compact ? 4 : 8, 10, compact ? 4 : 10),
      child: Row(
        children: [
          Expanded(
            child: _CartAction(
              key: const ValueKey('pos-action-discount-percent'),
              icon: Icons.percent_rounded,
              label: 'Remise\n%',
              onTap: onDiscountPercent,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _CartAction(
              key: const ValueKey('pos-action-discount-amount'),
              icon: Icons.local_offer_rounded,
              label: 'Remise\nMAD',
              onTap: onDiscountAmount,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _CartAction(
              key: const ValueKey('pos-action-customer'),
              icon: Icons.person_rounded,
              label: 'Client',
              onTap: onCustomer,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _CartAction(
              key: const ValueKey('pos-action-hold'),
              icon: Icons.pause_circle_outline_rounded,
              label: 'Suspendre',
              onTap: lines.isEmpty ? null : onHold,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _CartAction(
              key: const ValueKey('pos-action-reprint'),
              icon: Icons.print_rounded,
              label: 'Ticket',
              onTap: onReprint,
            ),
          ),
        ],
      ),
    );
  }
}

class _CartLineRow extends StatelessWidget {
  final CartLine line;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onRemove;
  final VoidCallback onInfo;
  const _CartLineRow({
    required this.line,
    required this.onMinus,
    required this.onPlus,
    required this.onRemove,
    required this.onInfo,
  });

  @override
  Widget build(BuildContext context) {
    final name = line.medication.name;
    final subtitle = [
      if ((line.medication.dci ?? '').isNotEmpty) line.medication.dci!,
      if ((line.medication.dosage ?? '').isNotEmpty) line.medication.dosage!,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: const Color(0xFFF7F3E4),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
        children: [
          GestureDetector(
            onTap: onInfo,
            child: SizedBox(
              width: 46,
              height: 46,
              child: PosProductVisual(
                name: name,
                photoUrl: line.medication.photoUrl,
                height: 44,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: const Color(0xFF173B27),
                      fontSize: 12,
                      fontWeight: FontWeight.w800),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: const Color(0xFF5B6E60), fontSize: 9.5),
                  ),
                Text(
                  'P.TTC : ${Fmt.money(line.unitPrice)}',
                  style: const TextStyle(
                      color: Color(0xFF5B6E60), fontSize: 9.5),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    _StepBtn(
                      icon: Icons.remove_rounded,
                      label: 'Diminuer ${line.medication.name}',
                      onTap: onMinus,
                    ),
                    SizedBox(
                      width: 30,
                      child: Text(
                        line.quantity.round().toString(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Color(0xFF173B27),
                            fontSize: 13,
                            fontWeight: FontWeight.w900),
                      ),
                    ),
                    _StepBtn(
                      icon: Icons.add_rounded,
                      label: 'Augmenter ${line.medication.name}',
                      onTap: onPlus,
                    ),
                    const Spacer(),
                    Text(
                      Fmt.money(line.total),
                      style: const TextStyle(
                          color: Color(0xFF9C7422),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w900),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Tooltip(
            message: 'Retirer ${line.medication.name}',
            child: IconButton(
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded, size: 18),
              color: PosPalette.danger,
              visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _StepBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _StepBtn({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFFE7E4D8),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFCFCABB)),
            ),
            child: Icon(icon, size: 17, color: const Color(0xFF173B27)),
          ),
        ),
      ),
    );
  }
}

class _CartAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _CartAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label.replaceAll('\n', ' '),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: 50,
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
            decoration: BoxDecoration(
              color: PosPalette.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: PosPalette.border),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 19,
                    color: enabled ? PosPalette.goldLight : PosPalette.mutedSoft),
                const SizedBox(height: 2),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: enabled ? PosPalette.text : PosPalette.mutedSoft,
                    fontSize: 9.5,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
