/// ========================================================================
/// PHARMA+ — SUPER ADMIN : CHATBOT IA
/// Page honnête : les routes /chatbot/message et /chatbot/transfer répondent
/// 503 NOT_CONFIGURED. Aucune conversation ni réponse simulée.
/// ========================================================================
import 'package:flutter/material.dart';

import 'sa_theme.dart';

class ChatbotManagementPage extends StatelessWidget {
  const ChatbotManagementPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Assistant chatbot',
            style: TextStyle(
              color: SaColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          const Text(
            'Réponses automatiques et transfert humain',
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
                      icon: Icons.smart_toy_outlined,
                      color: SaColors.info,
                      size: 40,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Chatbot — non configuré',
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
                  'Les routes Edge /chatbot/message et /chatbot/transfer '
                  'existent mais répondent « WhatsApp n’est pas configuré. '
                  'Aucun fournisseur ni route backend n’est déployé. »\n\n'
                  'Aucun échange n’est simulé : la messagerie sera disponible '
                  'quand le fournisseur WhatsApp et le moteur de réponses '
                  'seront configurés côté serveur.',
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
                  title: 'Périmètre prévu une fois activé',
                  subtitle: 'Sans engagement tant que le backend n’est pas livré',
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: const [
                    SaPill(
                      label: 'Réponses automatiques',
                      color: SaColors.emerald,
                      icon: Icons.auto_awesome_outlined,
                      dense: true,
                    ),
                    SaPill(
                      label: 'Transfert vers opérateur',
                      color: SaColors.gold,
                      icon: Icons.support_agent_outlined,
                      dense: true,
                    ),
                    SaPill(
                      label: 'Historique conversations',
                      color: SaColors.info,
                      icon: Icons.history,
                      dense: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
