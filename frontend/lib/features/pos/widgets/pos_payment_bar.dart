// MR-POS-01 — Bandeau de paiement tactile (maquette 1).
//
// Le bandeau ne calcule RIEN : il déclenche les callbacks de la caisse
// (moteur commercial unique). Le mode « Chèque » reste visible mais verrouillé
// car la base n'autorise pas ce moyen de paiement (payments.method) ; un appui
// explique la limite sans créer de vente fictive. Le mode « Crédit » est
// réellement pris en charge (saleType:'credit', solde dû, sans encaissement).
import 'package:flutter/material.dart';

import '../../../core/utils/format.dart';
import 'pos_theme.dart';

class PosPaymentBar extends StatelessWidget {
  final double total;
  final String paymentMode; // cash | card | credit
  final double received;
  final double due;
  final double change;
  final bool cashSufficient;
  final ValueChanged<String> onMode;
  final VoidCallback onChequeUnavailable;
  final ValueChanged<String> onKey;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final VoidCallback onReceivedTap;
  final VoidCallback onCheckout;
  final VoidCallback? onDisabledCheckout;
  final bool canCheckout;
  final bool checkout;
  final bool compact;

  const PosPaymentBar({
    super.key,
    required this.total,
    required this.paymentMode,
    required this.received,
    required this.due,
    required this.change,
    required this.cashSufficient,
    required this.onMode,
    required this.onChequeUnavailable,
    required this.onKey,
    required this.onBackspace,
    required this.onClear,
    required this.onReceivedTap,
    required this.onCheckout,
    required this.canCheckout,
    required this.checkout,
    this.onDisabledCheckout,
    this.compact = false,
  });

  bool get _cardSelected =>
      paymentMode == 'visa' || paymentMode == 'mastercard';
  bool get _creditSelected => paymentMode == 'credit';

  @override
  Widget build(BuildContext context) {
    if (compact) return _compact();
    // Largeur du panneau droit ≈ 420 px : les 4 modes, le pavé et l'action
    // ne peuvent PAS tenir sur une seule ligne sans écraser les cibles
    // tactiles. On empile donc 2 rangées (modes puis pavé + encaissement).
    return Container(
      height: 288,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF072115), Color(0xFF04140C)],
        ),
        border: Border(top: BorderSide(color: PosPalette.borderGold)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Moyen de paiement', style: PosPalette.label),
          const SizedBox(height: 4),
          SizedBox(
            height: 54,
            child: Row(
              children: [
                Expanded(
                  child: _ModeButton(
                    key: const ValueKey('pos-pay-cash'),
                    icon: Icons.payments_rounded,
                    label: 'Espèces',
                    hotkey: '(F1)',
                    color: PosPalette.greenDeep,
                    selected: paymentMode == 'cash',
                    onTap: () => onMode('cash'),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: _ModeButton(
                    key: const ValueKey('pos-pay-card'),
                    icon: Icons.credit_card_rounded,
                    label: 'Carte Bancaire',
                    hotkey: '(F2)',
                    color: PosPalette.blue,
                    selected: _cardSelected,
                    onTap: () => onMode('card'),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: _ModeButton(
                    key: const ValueKey('pos-pay-cheque'),
                    icon: Icons.receipt_long_rounded,
                    label: 'Chèque',
                    hotkey: '(F3)',
                    color: PosPalette.violet,
                    selected: false,
                    locked: true,
                    onTap: onChequeUnavailable,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: _ModeButton(
                    key: const ValueKey('pos-pay-credit'),
                    icon: Icons.account_balance_wallet_rounded,
                    label: 'Crédit',
                    hotkey: '(F4)',
                    color: PosPalette.orange,
                    selected: _creditSelected,
                    onTap: () => onMode('credit'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 214, child: _keypad()),
                const SizedBox(width: 10),
                Expanded(child: _checkoutButton()),
              ],
            ),
          ),
          const SizedBox(height: 6),
          _receivedLine(),
        ],
      ),
    );
  }

  Widget _receivedLine() {
    final String label;
    final String value;
    final Color color;
    if (paymentMode == 'cash') {
      final ok = cashSufficient;
      label = received > 0
          ? (ok ? 'Monnaie à rendre' : 'Reste à payer')
          : 'Montant reçu — toucher pour saisir';
      value = received > 0
          ? Fmt.money(ok ? change : due)
          : '0';
      color = received > 0
          ? (ok ? PosPalette.green : PosPalette.orange)
          : PosPalette.muted;
    } else if (paymentMode == 'credit') {
      label = 'Vente à crédit — facture générée (client requis)';
      value = Fmt.money(total);
      color = PosPalette.orange;
    } else {
      label = 'Paiement carte — montant exact';
      value = Fmt.money(total);
      color = PosPalette.goldLight;
    }
    return Semantics(
      button: true,
      label: '$label $value',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onReceivedTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: PosPalette.background.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: PosPalette.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: PosPalette.muted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                      color: color,
                      fontSize: 14,
                      fontWeight: FontWeight.w900),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _keypad() {
    const keys = [
      '7', '8', '9', 'back',
      '4', '5', '6', 'clear',
      '1', '2', '3', '0',
    ];
    return GridView.count(
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 4,
      mainAxisSpacing: 5,
      crossAxisSpacing: 5,
      childAspectRatio: 1.1,
      children: [
        for (final k in keys)
          _KeypadKey(
            value: k,
            onTap: switch (k) {
              'back' => onBackspace,
              'clear' => onClear,
              _ => () => onKey(k),
            },
          ),
      ],
    );
  }

  Widget _checkoutButton() {
    final enabled = canCheckout && !checkout;
    return Semantics(
      button: true,
      enabled: enabled,
      label: 'Encaisser la vente',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('pos-checkout'),
          onTap: checkout
              ? null
              : (enabled ? onCheckout : (onDisabledCheckout ?? () {})),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            decoration: BoxDecoration(
              gradient:
                  enabled ? PosPalette.checkoutGradient : null,
              color: enabled
                  ? null
                  : PosPalette.surfaceAlt.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: enabled ? PosPalette.goldLight : PosPalette.border,
              ),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: PosPalette.gold.withValues(alpha: 0.35),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  checkout
                      ? Icons.hourglass_top_rounded
                      : Icons.print_rounded,
                  size: 30,
                  color: enabled ? PosPalette.panel : PosPalette.mutedSoft,
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    checkout ? 'Enregistrement…' : 'Encaisser la Vente',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: enabled ? PosPalette.panel : PosPalette.mutedSoft,
                      fontSize: 19,
                      fontWeight: FontWeight.w900,
                      height: 1.05,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '(F9) · ${Fmt.money(total)}',
                    style: TextStyle(
                      color: enabled
                          ? PosPalette.panel.withValues(alpha: 0.8)
                          : PosPalette.mutedSoft,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _compact() {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: PosPalette.panel,
        border: Border(top: BorderSide(color: PosPalette.borderGold)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _compactMode(
                  'pos-pay-cash-compact',
                  Icons.payments_rounded,
                  'Espèces',
                  paymentMode == 'cash',
                  () => onMode('cash'),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _compactMode(
                  'pos-pay-card-compact',
                  Icons.credit_card_rounded,
                  'Carte',
                  _cardSelected,
                  () => onMode('card'),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _compactMode(
                  'pos-pay-cheque-compact',
                  Icons.receipt_long_rounded,
                  'Chèque',
                  false,
                  onChequeUnavailable,
                  locked: true,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _compactMode(
                  'pos-pay-credit-compact',
                  Icons.account_balance_wallet_rounded,
                  'Crédit',
                  _creditSelected,
                  () => onMode('credit'),
                ),
              ),
            ],
          ),
          if (paymentMode == 'cash') ...[
            const SizedBox(height: 6),
            _receivedLine(),
          ],
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey('pos-checkout-compact'),
                onTap: checkout
                    ? null
                    : (canCheckout
                        ? onCheckout
                        : (onDisabledCheckout ?? () {})),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: canCheckout
                        ? PosPalette.checkoutGradient
                        : null,
                    color: canCheckout ? null : PosPalette.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: PosPalette.borderGold, width: 1.2),
                  ),
                  child: Center(
                    child: Text(
                      checkout
                          ? 'Enregistrement…'
                          : 'Encaisser la vente · ${Fmt.money(total)}',
                      style: TextStyle(
                        color: canCheckout
                            ? PosPalette.panel
                            : PosPalette.mutedSoft,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _compactMode(
    String key,
    IconData icon,
    String label,
    bool selected,
    VoidCallback onTap, {
    bool locked = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            color: selected
                ? PosPalette.gold.withValues(alpha: 0.18)
                : PosPalette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? PosPalette.gold : PosPalette.border,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 18,
                  color: locked
                      ? PosPalette.mutedSoft
                      : (selected
                          ? PosPalette.goldLight
                          : PosPalette.muted)),
              Text(
                locked ? '$label ⚿' : label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: locked
                      ? PosPalette.mutedSoft
                      : (selected ? PosPalette.goldLight : PosPalette.text),
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String hotkey;
  final Color color;
  final bool selected;
  final bool locked;
  final VoidCallback onTap;
  const _ModeButton({
    super.key,
    required this.icon,
    required this.label,
    required this.hotkey,
    required this.color,
    required this.selected,
    required this.onTap,
    this.locked = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      enabled: !locked,
      label: locked
          ? '$label (non pris en charge) $hotkey'
          : '$label $hotkey',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: locked
                    ? [
                        color.withValues(alpha: 0.18),
                        color.withValues(alpha: 0.28)
                      ]
                    : [
                        color.withValues(alpha: 0.95),
                        color.withValues(alpha: 0.72)
                      ],
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: locked
                    ? PosPalette.border
                    : (selected ? PosPalette.goldLight : Colors.white24),
                width: selected ? 2 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: color.withValues(alpha: 0.45),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                      ),
                    ]
                  : null,
            ),
            child: Opacity(
              opacity: locked ? 0.65 : 1,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: Colors.white),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        height: 1.05,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KeypadKey extends StatelessWidget {
  final String value;
  final VoidCallback onTap;
  const _KeypadKey({required this.value, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final label = switch (value) {
      'back' => '⌫',
      'clear' => 'C',
      _ => value,
    };
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: PosPalette.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: PosPalette.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: value == 'clear' ? PosPalette.orange : PosPalette.text,
              fontSize: value == 'back' ? 20 : 17,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}
