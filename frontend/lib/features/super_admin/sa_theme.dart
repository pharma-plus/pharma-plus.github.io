/// ========================================================================
/// PHARMA+ — SUPER ADMIN : THÈME & COMPOSANTS PARTAGÉS
/// Graphite brossé · émeraude · champagne
/// ========================================================================
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class SaColors {
  SaColors._();
  static const bg = Color(0xFF11161A);
  static const sidebar = Color(0xFF151B20);
  static const surface = Color(0xFF1B2228);
  static const surfaceHi = Color(0xFF222B32);
  static const border = Color(0xFF2C363F);
  static const gold = Color(0xFFC6A76B);
  static const goldSoft = Color(0xFFE8D5B5);
  static const emerald = Color(0xFF5FBF95);
  static const emeraldSoft = Color(0xFFA9DCC4);
  static const danger = Color(0xFFE0695B);
  static const warning = Color(0xFFE2A54A);
  static const info = Color(0xFF6FA8DC);
  static const text = Color(0xFFF3F5F4);
  static const textSoft = Color(0xFFC3CCD2);
  static const textMuted = Color(0xFF87949D);
}

/// Navigation interne du portail : permet aux pages de demander un changement
/// de section (ex. « Voir toutes les pharmacies »).
class SuperAdminNavScope extends InheritedWidget {
  final String current;
  final void Function(String id) go;
  const SuperAdminNavScope({
    super.key,
    required this.current,
    required this.go,
    required super.child,
  });

  static SuperAdminNavScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SuperAdminNavScope>();

  static void navigate(BuildContext context, String id) {
    maybeOf(context)?.go(id);
  }

  @override
  bool updateShouldNotify(SuperAdminNavScope oldWidget) =>
      current != oldWidget.current || go != oldWidget.go;
}

ThemeData buildSuperAdminTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: SaColors.bg,
    colorScheme: base.colorScheme.copyWith(
      primary: SaColors.emerald,
      secondary: SaColors.gold,
      surface: SaColors.surface,
      error: SaColors.danger,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: SaColors.text,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
    ),
    dividerColor: SaColors.border,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: SaColors.surfaceHi,
      labelStyle: const TextStyle(color: SaColors.textSoft, fontSize: 13),
      hintStyle: const TextStyle(color: SaColors.textMuted, fontSize: 13),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SaColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SaColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SaColors.emerald, width: 1.4),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SaColors.danger),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: SaColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: SaColors.border),
      ),
      titleTextStyle: const TextStyle(
        color: SaColors.text,
        fontSize: 18,
        fontWeight: FontWeight.w800,
      ),
      contentTextStyle: const TextStyle(color: SaColors.textSoft, fontSize: 13),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: SaColors.surfaceHi,
      contentTextStyle: const TextStyle(color: SaColors.text),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: SaColors.emerald,
      selectionColor: Color(0x555FBF95),
    ),
  );
}

class SaCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;
  final bool highlight;
  const SaCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.onTap,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final content = Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: highlight
              ? [const Color(0xFF21332D), const Color(0xFF1B2429)]
              : [SaColors.surface, const Color(0xFF171D22)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: highlight
              ? SaColors.emerald.withValues(alpha: 0.35)
              : SaColors.border,
        ),
      ),
      child: child,
    );
    final wrapped = margin != null
        ? Padding(padding: margin!, child: content)
        : content;
    if (onTap == null) return wrapped;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: wrapped,
      ),
    );
  }
}

class SaPill extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  final bool dense;
  const SaPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 8 : 10,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: dense ? 11 : 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: dense ? 10 : 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

class SaSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  const SaSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 4,
          height: 22,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [SaColors.goldSoft, SaColors.gold],
            ),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: SaColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    subtitle!,
                    style: const TextStyle(
                      color: SaColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

class SaIconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const SaIconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 38,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Icon(icon, color: color, size: size * 0.5),
    );
  }
}

class SaKpiCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color accent;
  final String? caption;
  final VoidCallback? onTap;
  const SaKpiCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.caption,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SaCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.textSoft,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              SaIconBadge(icon: icon, color: accent, size: 30),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: SaColors.text,
              fontSize: 22,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
            ),
          ),
          if (caption != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                caption!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: SaColors.textMuted,
                  fontSize: 10,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class SaEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  const SaEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SaIconBadge(icon: icon, color: SaColors.gold, size: 52),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SaColors.text,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: SaColors.textMuted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class SaErrorView extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const SaErrorView({super.key, required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) {
    return SaEmptyState(
      icon: Icons.cloud_off_outlined,
      title: 'Impossible de charger les données',
      message: message,
      action: onRetry == null
          ? null
          : OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Réessayer'),
            ),
    );
  }
}

class SaLoading extends StatelessWidget {
  final String label;
  const SaLoading({super.key, this.label = 'Chargement…'});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(
            strokeWidth: 2.4,
            color: SaColors.emerald,
          ),
          const SizedBox(height: 12),
          Text(
            label,
            style: const TextStyle(color: SaColors.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class SaPrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool loading;
  final bool danger;
  const SaPrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.loading = false,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = danger ? SaColors.danger : SaColors.emerald;
    return FilledButton.icon(
      onPressed: loading ? null : onPressed,
      icon: loading
          ? const SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            )
          : Icon(icon ?? Icons.check, size: 17),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: danger ? Colors.white : const Color(0xFF0E1A15),
        disabledBackgroundColor: color.withValues(alpha: 0.4),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
      ),
    );
  }
}

class SaSecondaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;
  final bool dense;
  const SaSecondaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.color,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = color ?? SaColors.textSoft;
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon ?? Icons.chevron_right, size: dense ? 14 : 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: c,
        side: BorderSide(color: c.withValues(alpha: 0.35)),
        padding: EdgeInsets.symmetric(
          horizontal: dense ? 10 : 14,
          vertical: dense ? 8 : 12,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: dense ? 11 : 12.5,
        ),
      ),
    );
  }
}

Future<bool> saConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirmer',
  bool danger = false,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Annuler'),
        ),
        SaPrimaryButton(
          label: confirmLabel,
          danger: danger,
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return res == true;
}

Future<String?> saPrompt(
  BuildContext context, {
  required String title,
  required String message,
  required String label,
  required String confirmLabel,
  bool danger = false,
}) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message),
          const SizedBox(height: 14),
          TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(labelText: label),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Annuler'),
        ),
        SaPrimaryButton(
          label: confirmLabel,
          danger: danger,
          onPressed: () => Navigator.pop(ctx, controller.text),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
}

String saMoney(dynamic v, {bool withCurrency = true}) {
  final n = v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
  final f = NumberFormat('#,##0.##', 'fr_FR').format(n);
  return withCurrency ? '$f MAD' : f;
}

String saNumber(dynamic v) {
  final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
  return NumberFormat.decimalPattern('fr_FR').format(n);
}

String saDate(dynamic d, {bool withTime = true}) {
  if (d == null) return '—';
  final dt = DateTime.tryParse(d.toString());
  if (dt == null) return d.toString();
  final local = dt.toLocal();
  return DateFormat(withTime ? 'dd/MM/yyyy HH:mm' : 'dd/MM/yyyy', 'fr_FR')
      .format(local);
}

String saPharmacyStatusLabel(String? status) {
  switch (status) {
    case 'active':
      return 'Active';
    case 'trial':
      return 'Essai';
    case 'suspended':
      return 'Suspendue';
    case 'archived':
      return 'Archivée';
    case 'deleted':
      return 'Supprimée';
    default:
      return status ?? 'Inconnu';
  }
}

Color saPharmacyStatusColor(String? status) {
  switch (status) {
    case 'active':
      return SaColors.emerald;
    case 'trial':
      return SaColors.info;
    case 'suspended':
      return SaColors.warning;
    case 'archived':
      return SaColors.textMuted;
    case 'deleted':
      return SaColors.danger;
    default:
      return SaColors.textMuted;
  }
}
