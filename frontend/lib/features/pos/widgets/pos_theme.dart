// MR-POS-01 — Palette dédiée au Point de vente (vert profond / or).
//
// La maquette 1 impose un fond vert forêt, des panneaux vert sombre et des
// actions or/champagne. Ces tokens sont volontairement LOCAUX au POS : le
// thème global (dashboard, autres modules) n'est pas modifié.
import 'package:flutter/material.dart';

class PosPalette {
  PosPalette._();

  static const Color background = Color(0xFF04140C);
  static const Color backgroundDeep = Color(0xFF020C07);
  static const Color panel = Color(0xFF072115);
  static const Color panel2 = Color(0xFF0A2A1B);
  static const Color surface = Color(0xFF0D3120);
  static const Color surfaceAlt = Color(0xFF103A26);
  static const Color border = Color(0xFF24553A);
  static const Color borderGold = Color(0x66D9B45A);

  static const Color gold = Color(0xFFD9B45A);
  static const Color goldLight = Color(0xFFF3DDA6);
  static const Color goldDeep = Color(0xFF9C7422);

  static const Color text = Color(0xFFF4F8F4);
  static const Color muted = Color(0xFFA9C0B2);
  static const Color mutedSoft = Color(0xFF7F9A8A);

  static const Color green = Color(0xFF37C978);
  static const Color greenDeep = Color(0xFF1E7A4A);
  static const Color danger = Color(0xFFE4534C);
  static const Color orange = Color(0xFFE07A18);
  static const Color blue = Color(0xFF1C63C8);
  static const Color violet = Color(0xFF7B2FBE);

  static const LinearGradient pageGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF062015), Color(0xFF04140C), Color(0xFF020B06)],
  );

  static const LinearGradient headerGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0A3220), Color(0xFF062015)],
  );

  static const LinearGradient goldGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF7E3AE), Color(0xFFE4C377), Color(0xFFC79A38)],
  );

  static const LinearGradient panelGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF0B2C1C), Color(0xFF072115)],
  );

  static const LinearGradient checkoutGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF8E4AE), Color(0xFFD9B45A), Color(0xFFB78A2C)],
  );

  static BoxDecoration panelDecoration({
    double radius = 16,
    bool goldBorder = true,
    Color? color,
  }) =>
      BoxDecoration(
        gradient: panelGradient,
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: goldBorder ? borderGold : border,
          width: goldBorder ? 1.2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      );

  /// Texte lisible quelle que soit la taille (évite l'écrasement Material).
  static const TextStyle label = TextStyle(
    color: muted,
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.4,
  );
}
