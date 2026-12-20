// MR-POS-01 — Bandeau de catégories tactile (maquette 1).
import 'package:flutter/material.dart';

import 'pos_theme.dart';

class PosCategory {
  final String label;
  final String? value;
  final IconData icon;
  final int? count;
  final bool isOther;
  final bool isPlus;
  final String? keyName;

  const PosCategory({
    required this.label,
    required this.icon,
    this.value,
    this.count,
    this.isOther = false,
    this.isPlus = false,
    this.keyName,
  });
}

/// Icône associée à une famille/forme réelle du catalogue. Le libellé vient
/// toujours des données (`facets`), jamais d'une catégorie inventée.
IconData posCategoryIcon(String label) {
  final s = label.toLowerCase();
  if (s == 'tous' || s == 'tout') return Icons.shopping_cart_rounded;
  if (s.contains('autre')) return Icons.grid_view_rounded;
  if (s.contains('comprim') || s.contains('gélul') || s.contains('gelul')) {
    return Icons.medication_rounded;
  }
  if (s.contains('sirop') || s.contains('suspension') || s.contains('solution')) {
    return Icons.local_drink_rounded;
  }
  if (s.contains('pommade') || s.contains('crème') || s.contains('creme')) {
    return Icons.spa_rounded;
  }
  if (s.contains('aérosol') ||
      s.contains('aerosol') ||
      s.contains('inhal') ||
      s.contains('spray')) {
    return Icons.air_rounded;
  }
  if (s.contains('poudre') || s.contains('sachet')) {
    return Icons.grain_rounded;
  }
  if (s.contains('collyre') ||
      s.contains('ophtalm') ||
      s.contains('goutte')) {
    return Icons.remove_red_eye_rounded;
  }
  if (s.contains('inject') || s.contains('ampoule')) {
    return Icons.vaccines_rounded;
  }
  if (s.contains('suppositoire')) return Icons.bolt_rounded;
  if (s.contains('dispositif') || s.contains('matériel')) {
    return Icons.medical_services_rounded;
  }
  return Icons.inventory_2_rounded;
}

class PosCategoryBar extends StatelessWidget {
  final List<PosCategory> categories;
  final String? activeValue;
  final ValueChanged<PosCategory> onSelected;
  final bool compact;

  const PosCategoryBar({
    super.key,
    required this.categories,
    required this.activeValue,
    required this.onSelected,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final height = compact ? 78.0 : 84.0;
    if (compact) {
      return SizedBox(
        height: height,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 2),
          itemCount: categories.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, i) => SizedBox(
            width: 96,
            child: _tile(categories[i], height),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final n = categories.length;
        final gap = 10.0;
        final tileWidth = ((c.maxWidth - gap * (n - 1)) / n).clamp(84.0, 170.0);
        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: n,
            separatorBuilder: (_, __) => SizedBox(width: gap),
            itemBuilder: (context, i) =>
                SizedBox(width: tileWidth, child: _tile(categories[i], height)),
          ),
        );
      },
    );
  }

  Widget _tile(PosCategory cat, double height) {
    final active = !cat.isOther && !cat.isPlus && cat.value == activeValue;
    return _CategoryTile(
      key: cat.keyName == null ? null : ValueKey<String>(cat.keyName!),
      category: cat,
      active: active,
      height: height,
      onTap: () => onSelected(cat),
    );
  }
}

class _CategoryTile extends StatefulWidget {
  final PosCategory category;
  final bool active;
  final double height;
  final VoidCallback onTap;
  const _CategoryTile({
    super.key,
    required this.category,
    required this.active,
    required this.height,
    required this.onTap,
  });

  @override
  State<_CategoryTile> createState() => _CategoryTileState();
}

class _CategoryTileState extends State<_CategoryTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cat = widget.category;
    final active = widget.active;
    return Semantics(
      button: true,
      selected: active,
      label: cat.label,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: widget.height,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              decoration: BoxDecoration(
                gradient: active
                    ? PosPalette.goldGradient
                    : LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: _hover
                            ? [PosPalette.surfaceAlt, PosPalette.panel]
                            : [PosPalette.surface, PosPalette.panel2],
                      ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: active
                      ? PosPalette.goldLight
                      : (cat.isOther
                          ? PosPalette.borderGold
                          : PosPalette.border),
                  width: active ? 1.5 : 1,
                ),
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: PosPalette.gold.withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 5),
                        ),
                      ]
                    : null,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    cat.icon,
                    size: 26,
                    color: active ? PosPalette.panel : PosPalette.goldLight,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    cat.label,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? PosPalette.panel : PosPalette.text,
                      fontSize: 11,
                      height: 1.05,
                      fontWeight: active ? FontWeight.w900 : FontWeight.w700,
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
