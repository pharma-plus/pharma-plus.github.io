/// ========================================================================
/// PHARMA+ — SUPER ADMIN : WHATSAPP
/// Page honnête : aucun fournisseur WhatsApp n'est configuré. Les routes
/// Edge /whatsapp/* répondent 503 NOT_CONFIGURED. Aucune donnée simulée.
/// ========================================================================
import 'package:flutter/material.dart';

import 'sa_theme.dart';

class WhatsAppManagementPage extends StatelessWidget {
  const WhatsAppManagementPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Canal WhatsApp',
            style: TextStyle(
              color: SaColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          const Text(
            'Intégration messagerie de la plateforme',
            style: TextStyle(color: SaColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          SaCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SaIconBadge(
                      icon: Icons.chat_bubble_outline,
                      color: SaColors.warning,
                      size: 40,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'WhatsApp — non configuré',
                        style: TextStyle(
                          color: SaColors.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    SaPill(
                      label: '503 NOT_CONFIGURED',
                      color: SaColors.warning,
                      dense: true,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text(
                  'Les routes Edge /whatsapp/conversations et /whatsapp/send '
                  'existent mais répondent « WhatsApp n’est pas configuré. '
                  'Aucun fournisseur ni route backend n’est déployé. »\n\n'
                  'Cette page n’affiche aucune conversation fictive, n’envoie '
                  'aucun message et ne stocke aucun jeton.',
                  style: TextStyle(
                    color: SaColors.textSoft,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(color: SaColors.border, height: 1),
                const SizedBox(height: 14),
                const SaSectionHeader(
                  title: 'Pour activer le canal',
                  subtitle: 'Prérequis techniques avant toute mise en service',
                ),
                const SizedBox(height: 10),
                const _Step(
                  n: '1',
                  text:
                      'Choisir et configurer un fournisseur WhatsApp Business (identifiants et webhook).',
                ),
                const _Step(
                  n: '2',
                  text:
                      'Renseigner les secrets côté Supabase Edge et implémenter les handlers /whatsapp/*.',
                ),
                const _Step(
                  n: '3',
                  text:
                      'Remplacer cette page par la gestion réelle (conversations, modèles, statuts d’envoi).',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final String n;
  final String text;
  const _Step({required this.n, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: SaColors.gold.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              n,
              style: const TextStyle(
                color: SaColors.goldSoft,
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: SaColors.textSoft,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
