import 'package:material_ui/material_ui.dart';

import '../../../core/utils/clipboard_utils.dart';
import '../../../core/widgets/toast.dart';
import '../../../l10n/app_localizations.dart';

String formatTotpCode(String code) =>
    code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

class TotpNextCode extends StatelessWidget {
  final String code;

  const TotpNextCode({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    if (code.isEmpty) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return TextButton(
      onPressed: () {
        copyToClipboardWithAutoClear(code);
        showToast(context, l10n.copiedNextTotp);
      },
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurfaceVariant,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      child: Tooltip(
        message: l10n.copyNextTotp,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.nextTotpCode, style: theme.textTheme.labelSmall),
            Text(
              formatTotpCode(code),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
