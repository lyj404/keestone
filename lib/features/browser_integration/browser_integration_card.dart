import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/clipboard_utils.dart';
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
      builder: (context) => AlertDialog(
        title: Text(l10n.browserIntegrationPair),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.browserIntegrationPairInstructions),
            const SizedBox(height: 12),
            SelectableText(code),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              copyToClipboardWithAutoClear(
                code,
                timeout: const Duration(minutes: 2),
              );
              Navigator.of(context).pop();
            },
            child: Text(l10n.browserIntegrationCopyCode),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(browserIntegrationProvider);
    final controller = ref.read(browserIntegrationProvider.notifier);
    final unlocked = ref.watch(databaseProvider).asData?.value != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.browserIntegrationTitle),
          subtitle: Text(l10n.browserIntegrationDescription),
          value: state.enabled,
          onChanged: _busy || !state.endpointAvailable
              ? null
              : (enabled) => _change(() => controller.setEnabled(enabled)),
        ),
        if (!state.endpointAvailable) Text(l10n.browserIntegrationUnavailable),
        if (state.enabled) ...[
          Text(l10n.browserIntegrationPairings(state.pairingCount)),
          if (!unlocked) Text(l10n.browserIntegrationUnlockToPair),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy || !unlocked || !state.endpointAvailable
                    ? null
                    : () => _showPairingCode(controller),
                child: Text(l10n.browserIntegrationPair),
              ),
              TextButton(
                onPressed: _busy || state.pairingCount == 0
                    ? null
                    : () => _change(controller.revokePairings),
                child: Text(l10n.browserIntegrationRevoke),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
