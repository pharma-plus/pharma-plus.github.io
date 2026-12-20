// MR-POS-01 — Visuel produit et carte tactile (maquette 1).
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/utils/format.dart';
import 'pos_theme.dart';

/// Illustration de boîte produit, générée localement quand le catalogue ne
/// fournit pas de photo (`photo_url`). Aucune image de marque n'est inventée :
/// le nom réel du produit est affiché, la teinte est décorative.
class PosProductVisual extends StatelessWidget {
  final String name;
  final String? photoUrl;
  final double height;
  const PosProductVisual({
    super.key,
    required this.name,
    this.photoUrl,
    this.height = 86,
  });

  static const _palettes = <List<Color>>[
    [Color(0xFFE9C25A), Color(0xFF9A6A12)], // or / Doliprane
    [Color(0xFF4FA3E3), Color(0xFF14457C)], // bleu / Efferalgan
    [Color(0xFFE2554F), Color(0xFF8B1712)], // rouge / Actifed
    [Color(0xFF7C5CBF), Color(0xFF3B246E)], // violet / Fervex
    [Color(0xFFE2863F), Color(0xFF8A4310)], // orange / Vitamine C
    [Color(0xFF4CB58A), Color(0xFF175B3D)], // vert
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final effective = constraints.maxHeight.isFinite &&
                constraints.maxHeight < height
            ? constraints.maxHeight
            : height;
        final url = (photoUrl ?? '').trim();
        if (url.startsWith('http://') || url.startsWith('https://')) {
          return SizedBox(
            height: effective,
            child: Image.network(
              url,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.low,
              errorBuilder: (_, __, ___) => _packshot(effective),
            ),
          );
        }
        return _packshot(effective);
      },
    );
  }

  Widget _packshot(double availableHeight) {
    final hash = name.codeUnits.fold<int>(0, (s, c) => s + c * 7);
    final palette = _palettes[hash % _palettes.length];
    final accent = palette[0];
    final deep = palette[1];
    return SizedBox(
      height: availableHeight,
      child: LayoutBuilder(
        builder: (context, c) {
          final w = math.min(c.maxWidth, availableHeight * 1.42);
          final h = availableHeight * 0.9;
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              // ombre de sol
              Positioned(
                bottom: availableHeight * 0.02,
                child: Container(
                  width: w * 0.7,
                  height: 10,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(99),
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(alpha: 0.25),
                        blurRadius: 18,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                ),
              ),
              Transform.rotate(
                angle: -0.045,
                child: Container(
                  width: w,
                  height: h,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Colors.white, const Color(0xFFEDEDED)],
                    ),
                    borderRadius: BorderRadius.circular(5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 8,
                        offset: const Offset(2, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        fit: FlexFit.loose,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(colors: [accent, deep]),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Flexible(
                        fit: FlexFit.loose,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: w * 0.05, vertical: 2),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: deep,
                                    fontSize: h * 0.17,
                                    fontWeight: FontWeight.w900,
                                    height: 1.02,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Container(
                                  width: w * 0.42,
                                  height: 2,
                                  color: accent.withValues(alpha: 0.8),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Flexible(
                        fit: FlexFit.loose,
                        child: Container(
                          margin: EdgeInsets.symmetric(horizontal: w * 0.04),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // reflet
              Positioned(
                left: w * 0.14,
                top: h * 0.12,
                child: Transform.rotate(
                  angle: -0.045,
                  child: Container(
                    width: w * 0.34,
                    height: 6,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Carte produit tactile : un tap sur la carte ajoute au panier.
/// La cible « + » fait 48×48 et la fiche rapide 44×44.
class PosProductCard extends StatefulWidget {
  final String id;
  final String name;
  final String? subtitle;
  final double price;
  final double? stock;
  final String? photoUrl;
  final bool enabled;
  final VoidCallback onAdd;
  final VoidCallback? onInfo;
  const PosProductCard({
    super.key,
    required this.id,
    required this.name,
    required this.price,
    required this.onAdd,
    this.subtitle,
    this.stock,
    this.photoUrl,
    this.enabled = true,
    this.onInfo,
  });

  @override
  State<PosProductCard> createState() => _PosProductCardState();
}

class _PosProductCardState extends State<PosProductCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final stock = widget.stock;
    final disabled = !widget.enabled || (stock != null && stock <= 0);
    return Semantics(
      button: !disabled,
      label: '${widget.name} — ${Fmt.money(widget.price)} MAD',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          key: ValueKey('pos-product-${widget.id}'),
          onTap: disabled ? null : widget.onAdd,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: _hover
                    ? [PosPalette.surfaceAlt, PosPalette.panel2]
                    : [PosPalette.surface, PosPalette.panel],
              ),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _hover
                    ? PosPalette.gold.withValues(alpha: 0.75)
                    : PosPalette.border,
                width: _hover ? 1.5 : 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Opacity(
              opacity: disabled ? 0.45 : 1,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: PosPalette.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (widget.onInfo != null)
                          _MiniTap(
                            key: ValueKey('pos-info-${widget.id}'),
                            tooltip: 'Fiche rapide',
                            onTap: widget.onInfo!,
                            child: const Icon(Icons.info_outline_rounded,
                                size: 17, color: PosPalette.gold),
                          ),
                      ],
                    ),
                    if ((widget.subtitle ?? '').isNotEmpty)
                      Text(
                        widget.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: PosPalette.mutedSoft,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    Expanded(
                      child: Center(
                        child: PosProductVisual(
                          name: widget.name,
                          photoUrl: widget.photoUrl,
                          height: 78,
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                Fmt.money(widget.price),
                                style: const TextStyle(
                                  color: PosPalette.text,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  height: 1.05,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                stock == null
                                    ? 'Stock : non renseigné'
                                    : 'Stock : ${stock.round()}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: stock == null
                                      ? PosPalette.mutedSoft
                                      : (stock <= 0
                                          ? PosPalette.danger
                                          : PosPalette.green),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _AddButton(
                          key: ValueKey('pos-add-${widget.id}'),
                          onTap: disabled ? null : widget.onAdd,
                          label: 'Ajouter ${widget.name} au panier',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AddButton extends StatelessWidget {
  final VoidCallback? onTap;
  final String label;
  const _AddButton({super.key, required this.onTap, required this.label});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: onTap == null ? 'Stock indisponible' : 'Ajouter au panier',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            customBorder: const CircleBorder(),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: onTap == null ? null : PosPalette.goldGradient,
                color: onTap == null
                    ? PosPalette.surfaceAlt.withValues(alpha: 0.6)
                    : null,
                border: Border.all(
                  color: onTap == null
                      ? PosPalette.border
                      : PosPalette.goldLight.withValues(alpha: 0.8),
                ),
                boxShadow: onTap == null
                    ? null
                    : [
                        BoxShadow(
                          color: PosPalette.gold.withValues(alpha: 0.35),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
              ),
              child: Icon(
                Icons.add_rounded,
                size: 26,
                color: onTap == null ? PosPalette.mutedSoft : PosPalette.panel,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniTap extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final String tooltip;
  const _MiniTap({
    super.key,
    required this.child,
    required this.onTap,
    required this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(width: 44, height: 44, child: Center(child: child)),
        ),
      ),
    );
  }
}
