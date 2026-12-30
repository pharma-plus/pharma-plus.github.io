import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/l10n/strings.dart';
import '../../core/services/ai_engine.dart';
import '../../core/services/api_client.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/colors.dart';
import '../../core/theme/design_tokens.dart';
import '../shell/shell_nav.dart';

/// Normalise une réponse JSON d'API en `Map` sans jamais lever d'exception.
/// Une réponse inattendue (liste, chaîne, null) ne doit pas casser l'écran.
Map<String, dynamic>? normalizeAiMap(dynamic data) {
  if (data is Map<String, dynamic>) return data;
  if (data is Map) {
    // Les clés JSON sont des chaînes, mais une réponse mal formée peut
    // contenir des clés non-String : on ne lève jamais, on convertit.
    return <String, dynamic>{
      for (final entry in data.entries) '${entry.key}': entry.value,
    };
  }
  return null;
}

/// Normalise la réponse de `/ai/reorder-plan`.
/// Contrat accepté : `{ "items": [...], "total_suggested_qty": n }`
/// ou directement la liste des lignes à réapprovisionner.
Map<String, dynamic>? normalizeReorderPlan(dynamic data) {
  final asMap = normalizeAiMap(data);
  if (asMap != null) return asMap;
  if (data is List) return <String, dynamic>{'items': data};
  return null;
}

/// Page IA — Centre intelligent PHARMA+
class AIPageV2 extends StatefulWidget {
  const AIPageV2({super.key, this.aiContextOverride});

  /// Contexte IA explicite (tests, ouverture ciblée). En production, le
  /// contexte est construit depuis la session authentifiée.
  final AIContext? aiContextOverride;

  @override
  State<AIPageV2> createState() => _AIPageV2State();
}

class _AIPageV2State extends State<AIPageV2> {
  late final PharmaAIAssistant _assistant;
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final _messages = <AIMessage>[];
  bool _sending = false;
  AIContext? _context;

  // Centre de contrôle : insights et réapprovisionnement
  Map<String, dynamic>? _insights;
  Map<String, dynamic>? _reorderPlan;
  bool _loadingInsights = true;
  String? _insightsError;

  static const _quickPrompts = <String>[
    'Quels produits dois-je commander ?',
    'Quelles sont les ruptures de stock ?',
    'Analyse mes ventes du mois',
    'Quels produits périment bientôt ?',
  ];

  @override
  void initState() {
    super.initState();
    // Enregistre les modules IA (opération idempotente) : sans cela,
    // l'assistant répond « Module IA introuvable » si l'initialisation
    // globale n'a pas été appelée au démarrage.
    initializeAIEngine();
    final auth = AuthStore.instance;
    _context = widget.aiContextOverride ??
        AIContext(
          pharmacyId: auth.user?.pharmacyId ?? '',
          userId: auth.user?.id ?? '',
          permissions: auth.permissions.toList(),
          locale: auth.locale,
        );
    _assistant = PharmaAIAssistant(_context!);
    _loadInsights();
  }

  Future<void> _loadInsights() async {
    setState(() {
      _loadingInsights = true;
      _insightsError = null;
    });
    try {
      final results = await Future.wait([
        ApiClient.instance.get('/ai/insights'),
        ApiClient.instance.get('/ai/reorder-plan'),
      ]);
      if (!mounted) return;
      setState(() {
        _insights = results[0].success ? normalizeAiMap(results[0].data) : null;
        _reorderPlan =
            results[1].success ? normalizeReorderPlan(results[1].data) : null;
        _loadingInsights = false;
        if (!results[0].success && !results[1].success) {
          _insightsError =
              'Impossible de charger les insights. Vérifiez votre connexion.';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingInsights = false;
          _insightsError = 'Erreur de chargement des insights.';
        });
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _controller.text).trim();
    if (text.isEmpty || _sending) return;

    setState(() {
      _messages.add(AIMessage(role: 'user', content: text));
      _sending = true;
      _controller.clear();
    });
    _scrollToBottom();

    String reply;
    try {
      final response = await _assistant.ask(text);
      reply = response.text;
    } catch (_) {
      reply = 'Une erreur est survenue lors de l\'analyse. Réessayez.';
    }

    if (!mounted) return;
    setState(() {
      _messages.add(AIMessage(role: 'assistant', content: reply));
      _sending = false;
    });
    _scrollToBottom();
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    final tokens = context.tokens;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: Text(
          S.t('pharmaAi', locale),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh, color: tokens.goldText),
            onPressed: _loadingInsights ? null : _loadInsights,
            tooltip: 'Actualiser les insights',
          ),
          IconButton(
            icon: Icon(Icons.delete_sweep_outlined, color: tokens.goldText),
            onPressed: _messages.isEmpty
                ? null
                : () => setState(() => _messages.clear()),
            tooltip: 'Effacer la conversation',
          ),
        ],
      ),
      body: Column(children: [
        // Centre de contrôle : insights et alertes
        _buildInsightsArea(tokens),
        Divider(height: 1, color: tokens.borderLight),
        // Conversation
        Expanded(child: _buildConversation(tokens)),
        _buildComposer(context, locale, tokens),
      ]),
    );
  }

  Widget _buildInsightsArea(PharmaTokensHelper tokens) {
    if (_loadingInsights) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
                strokeWidth: 2, color: tokens.goldText),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Analyse des données en cours…',
              style: tokens.bodySmall.copyWith(color: tokens.textSecondary),
            ),
          ),
        ]),
      );
    }
    if (_insightsError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.dangerText.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: tokens.dangerText.withValues(alpha: 0.35)),
          ),
          child: Row(children: [
            Icon(Icons.cloud_off_rounded, color: tokens.dangerText, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _insightsError!,
                style: tokens.bodySmall.copyWith(color: tokens.dangerText),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _loadInsights,
              style: TextButton.styleFrom(
                foregroundColor: tokens.dangerText,
                minimumSize: const Size(44, 44),
              ),
              child: const Text('Réessayer'),
            ),
          ]),
        ),
      );
    }
    return _buildInsightsPanel(tokens);
  }

  Widget _buildConversation(PharmaTokensHelper tokens) {
    if (_messages.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.auto_awesome_outlined,
                size: 40, color: tokens.goldText),
            const SizedBox(height: 8),
            Text(
              'Assistant PHARMA+',
              textAlign: TextAlign.center,
              style: tokens.titleMedium.copyWith(color: tokens.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'Posez une question sur votre stock, vos ventes ou vos '
              'réapprovisionnements. Les réponses sont calculées sur vos '
              'données réelles.',
              textAlign: TextAlign.center,
              style: tokens.bodySmall.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final prompt in _quickPrompts)
                  ActionChip(
                    label: Text(prompt),
                    onPressed: _sending ? null : () => _send(prompt),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.all(12),
      itemCount: _messages.length + (_sending ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _messages.length) {
          return Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: tokens.goldText),
                ),
                const SizedBox(width: 8),
                Text('Analyse en cours…',
                    style: tokens.bodySmall
                        .copyWith(color: tokens.textSecondary)),
              ]),
            ),
          );
        }
        final m = _messages[index];
        final isUser = m.role == 'user';
        return Align(
          alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.86,
            ),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: isUser ? tokens.brandGold : tokens.bgSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isUser
                      ? tokens.brandGold
                      : tokens.textSecondary.withValues(alpha: 0.25),
                ),
              ),
              child: SelectableText(
                m.content,
                style: tokens.bodyMedium.copyWith(
                  color: isUser ? AppColors.graphite : tokens.textPrimary,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildComposer(
      BuildContext context, String locale, PharmaTokensHelper tokens) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _controller,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(
                hintText: S.t('aiAssistant', locale),
                isDense: true,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Envoyer',
            style: IconButton.styleFrom(
              minimumSize: const Size(44, 44),
              backgroundColor: tokens.brandGold,
              foregroundColor: AppColors.graphite,
            ),
            onPressed: _sending ? null : _send,
            icon: _sending
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send),
          ),
        ]),
      ),
    );
  }

  Widget _buildInsightsPanel(PharmaTokensHelper tokens) {
    final insights = _insights;
    final reorder = _reorderPlan;
    // Tolérant : seules les lignes réellement structurées sont comptées.
    final rawItems = reorder?['items'];
    final items = rawItems is List
        ? rawItems.whereType<Map>().toList(growable: false)
        : const <Map>[];
    final urgentCount = items
        .where((i) => const {'rupture', 'critique', 'haute'}
            .contains('${i['priority'] ?? ''}'))
        .length;
    final expiring = (insights?['expiring_within_60d'] as List?)?.length ?? 0;
    final noSales = (insights?['no_sales_30d'] as List?)?.length ?? 0;
    final suggested = reorder?['total_suggested_qty'];
    final suggestedLabel = suggested is num
        ? (suggested == suggested.roundToDouble()
            ? suggested.round().toString()
            : suggested.toStringAsFixed(1))
        : '${suggested ?? 0}';

    final cards = <(IconData, String, String, Color)>[
      (
        Icons.warning_amber_rounded,
        'Ruptures / sous seuil',
        '${items.length}',
        items.isEmpty ? tokens.successText : tokens.warningText
      ),
      (
        Icons.priority_high,
        'Urgents',
        '$urgentCount',
        urgentCount == 0 ? tokens.successText : tokens.dangerText
      ),
      (
        Icons.local_shipping_outlined,
        'Réappro. suggérés',
        suggestedLabel,
        tokens.goldText
      ),
      (
        Icons.event_busy_outlined,
        'Périm. < 60j',
        '$expiring',
        expiring == 0 ? tokens.successText : tokens.warningText
      ),
      (
        Icons.trending_down,
        'Sans vente 30j',
        '$noSales',
        tokens.textSecondary
      ),
    ];

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final columns = width >= 760
          ? 5
          : width >= 520
              ? 3
              : 2;
      const spacing = 8.0;
      final horizontal = width < 24 ? width : 24.0;
      final available = width - horizontal;
      final cardWidth =
          ((available - spacing * (columns - 1)) / columns).floorToDouble();

      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 196),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final (icon, label, value, color) in cards)
                SizedBox(
                  width: cardWidth.clamp(96, 220).toDouble(),
                  child: _insightCard(
                    tokens: tokens,
                    icon: icon,
                    label: label,
                    value: value,
                    color: color,
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  Widget _insightCard({
    required PharmaTokensHelper tokens,
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: tokens.titleMedium.copyWith(
                      fontWeight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  label,
                  style: tokens.bodySmall.copyWith(
                    fontSize: 12,
                    color: tokens.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
