import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/clipboard_utils.dart';
import '../../core/widgets/button_label.dart';
import '../../core/widgets/section_card.dart';
import '../../l10n/app_localizations.dart';
import '../database/providers/database_provider.dart';
import 'browser_integration_provider.dart';

class BrowserIntegrationCard extends ConsumerStatefulWidget {
  const BrowserIntegrationCard({super.key});

  @override
  ConsumerState<BrowserIntegrationCard> createState() =>
      _BrowserIntegrationCardState();
}

class _BrowserIntegrationCardState
    extends ConsumerState<BrowserIntegrationCard> {
  bool _busy = false;

  Future<void> _change(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.browserIntegrationSaveFailed)),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showPairingCode(BrowserIntegration controller) {
    final code = controller.createPairingCode();
    if (code == null) return;
    final l10n = AppLocalizations.of(context)!;
    showDialog<void>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          title: Text(l10n.browserIntegrationPair),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.browserIntegrationPairInstructions),
              const SizedBox(height: ClayLayout.space16),
              Container(
                padding: const EdgeInsets.all(ClayLayout.space12),
                decoration: ClayDecoration.input(
                  brightness: theme.brightness,
                  colorScheme: theme.colorScheme,
                ),
                child: SelectableText(
                  code,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: ButtonLabel(l10n.cancel),
            ),
            FilledButton.icon(
              onPressed: () {
                copyToClipboardWithAutoClear(
                  code,
                  timeout: const Duration(minutes: 2),
                );
                Navigator.of(context).pop();
              },
              style: _actionStyle,
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: ButtonLabel(l10n.browserIntegrationCopyCode),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final state = ref.watch(browserIntegrationProvider);
    final controller = ref.read(browserIntegrationProvider.notifier);
    final unlocked = ref.watch(databaseProvider).asData?.value != null;
    return SectionCard(
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: ClayDecoration.iconContainer(
                brightness: theme.brightness,
              ),
              child: Icon(
                Icons.language_rounded,
                size: 20,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(width: ClayLayout.space12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.browserIntegrationTitle,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: ClayLayout.space4),
                  Text(
                    l10n.browserIntegrationDescription,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: ClayLayout.space8),
            Semantics(
              label: l10n.browserIntegrationTitle,
              child: Switch.adaptive(
                value: state.enabled,
                onChanged: _busy || !state.endpointAvailable
                    ? null
                    : (enabled) =>
                          _change(() => controller.setEnabled(enabled)),
              ),
            ),
          ],
        ),
        if (state.enabled || !state.endpointAvailable) ...[
          const SizedBox(height: ClayLayout.space12),
          const Divider(),
          const SizedBox(height: ClayLayout.space12),
        ],
        if (!state.endpointAvailable)
          _IntegrationStatus(
            icon: Icons.info_outline_rounded,
            label: l10n.browserIntegrationUnavailable,
          ),
        if (state.enabled) ...[
          if (!state.endpointAvailable)
            const SizedBox(height: ClayLayout.space8),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: ClayLayout.space16,
              runSpacing: ClayLayout.space12,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _IntegrationStatus(
                      icon: Icons.link_rounded,
                      label: l10n.browserIntegrationPairings(
                        state.pairingCount,
                      ),
                    ),
                    if (!unlocked && state.endpointAvailable) ...[
                      const SizedBox(height: ClayLayout.space4),
                      _IntegrationStatus(
                        icon: Icons.lock_outline_rounded,
                        label: l10n.browserIntegrationUnlockToPair,
                      ),
                    ],
                  ],
                ),
                Wrap(
                  spacing: ClayLayout.space8,
                  runSpacing: ClayLayout.space4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy || !unlocked || !state.endpointAvailable
                          ? null
                          : () => _showPairingCode(controller),
                      style: _actionStyle,
                      icon: const Icon(Icons.key_rounded, size: 16),
                      label: ButtonLabel(l10n.browserIntegrationPair),
                    ),
                    TextButton(
                      onPressed: _busy || state.pairingCount == 0
                          ? null
                          : () => _change(controller.revokePairings),
                      style: TextButton.styleFrom(
                        foregroundColor: theme.colorScheme.onSurfaceVariant,
                      ),
                      child: ButtonLabel(l10n.browserIntegrationRevoke),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

final _actionStyle = FilledButton.styleFrom(
  minimumSize: const Size(0, 40),
  padding: const EdgeInsets.symmetric(
    horizontal: ClayLayout.space12,
    vertical: ClayLayout.space8,
  ),
);

class _IntegrationStatus extends StatelessWidget {
  const _IntegrationStatus({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: ClayLayout.space8),
        Flexible(child: Text(label, style: theme.textTheme.bodySmall)),
      ],
    );
  }
}
