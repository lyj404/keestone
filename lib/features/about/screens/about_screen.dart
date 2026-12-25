import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/external_url_service.dart';
import '../../../core/widgets/button_label.dart';
import '../../../l10n/app_localizations.dart';
import '../../database/providers/database_provider.dart';
import '../app_update_service.dart';

class AboutScreen extends ConsumerStatefulWidget {
  final bool embedded;

  const AboutScreen({super.key, this.embedded = false});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  static const String _appName = 'KeeStone';
  static const String _githubUrl = 'https://github.com/lyj404/keestone';
  static const String _issuesUrl = 'https://github.com/lyj404/keestone/issues';
  static const String _licenseUrl =
      'https://github.com/lyj404/keestone/blob/main/LICENSE';
  bool _installing = false;
  bool _downloadVerified = false;
  double? _progress;

  Future<void> _install(AppUpdate update) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _installing = true;
      _downloadVerified = false;
      _progress = null;
    });
    try {
      final result = await ref
          .read(appUpdateServiceProvider)
          .install(
            update,
            onProgress: (received, total) {
              if (mounted && total > 0) {
                setState(() => _progress = (received / total).clamp(0.0, 1.0));
              }
            },
            confirmInstall: () async {
              if (!mounted) return false;
              setState(() => _downloadVerified = true);
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  scrollable: true,
                  title: Text(l10n.installAppUpdate),
                  content: Text(
                    Platform.isWindows
                        ? l10n.installWindowsAppUpdateBody
                        : l10n.installAppUpdateBody,
                  ),
                  actions: [
                    SizedBox(
                      width: 320,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(true),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                            ),
                            child: Text(
                              l10n.installAppUpdate,
                              textAlign: TextAlign.center,
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(false),
                            child: Text(l10n.cancel),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
              if (!mounted || confirmed != true) return false;
              if (ref.read(isDirtyProvider)) {
                _showMessage(l10n.saveBeforeAppUpdate);
                return false;
              }
              return true;
            },
          );
      if (mounted && result == InstallResult.permissionRequired) {
        _showMessage(l10n.appUpdatePermissionRequired);
      }
      if (mounted && Platform.isWindows && result == InstallResult.launched) {
        ref.read(windowsInstallerOpenedProvider.notifier).state++;
      }
    } catch (_) {
      if (mounted) _showMessage(l10n.appUpdateFailed);
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUrl(BuildContext context, String url) async {
    final l10n = AppLocalizations.of(context)!;
    final opened = await ExternalUrlService.openUrl(Uri.tryParse(url) ?? Uri());
    if (!opened) {
      await Clipboard.setData(ClipboardData(text: url));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${l10n.linkCopied}: $url'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Widget _buildUpdateCard(
    BuildContext context,
    AsyncValue<AppUpdate?> updateState,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final update = updateState.isLoading || updateState.hasError
        ? null
        : updateState.value;
    final (icon, title) = switch (updateState) {
      _ when updateState.isLoading => (null, l10n.checkingAppUpdate),
      _ when updateState.hasError => (
        Icons.info_outline_rounded,
        l10n.appUpdateCheckFailed,
      ),
      _ when update != null => (
        Icons.system_update_rounded,
        l10n.appUpdateAvailableVersion(update.version),
      ),
      _ => (Icons.check_circle_outline_rounded, l10n.alreadyLatest),
    };

    return Card(
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Center(
                    child: icon == null
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            icon,
                            color: colors.onPrimaryContainer,
                            size: 20,
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(title, style: theme.textTheme.titleMedium),
                  ),
                ),
              ],
            ),
            if (_installing) ...[
              const SizedBox(height: 16),
              _buildDownloadStatus(context),
            ] else if (update != null && update.installer != null) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _install(update),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 10,
                  children: [
                    const Icon(Icons.download_rounded, size: 18),
                    Flexible(child: ButtonLabel(l10n.downloadAppUpdate)),
                  ],
                ),
              ),
            ],
            if (update != null) ...[
              const SizedBox(height: 4),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () =>
                      _openUrl(context, update.releasePage.toString()),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: ButtonLabel(l10n.appUpdateReleasePage),
                ),
              ),
            ],
            const SizedBox(height: 4),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: updateState.isLoading || _installing
                    ? null
                    : () => ref.invalidate(appUpdateProvider),
                child: ButtonLabel(l10n.checkAppUpdate),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadStatus(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final progress = _progress;
    final verifying = progress == 1.0 && !_downloadVerified;
    final label = _downloadVerified
        ? l10n.appUpdateReadyToInstall
        : verifying
        ? l10n.verifyingAppUpdate
        : l10n.downloadingAppUpdate;
    final percent = progress == null || verifying || _downloadVerified
        ? null
        : NumberFormat.percentPattern(l10n.localeName).format(progress);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(label, style: theme.textTheme.bodyMedium),
              ),
            ),
            if (percent != null) ...[
              const SizedBox(width: 8),
              Text(percent, style: theme.textTheme.labelLarge),
            ],
          ],
        ),
        if (!_downloadVerified) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: verifying ? null : progress,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
            color: theme.colorScheme.primary,
            backgroundColor: theme.colorScheme.outlineVariant,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final installed = ref.watch(installedVersionProvider).value;
    final updateState = supportsAppUpdates
        ? ref.watch(appUpdateProvider)
        : null;

    final body = LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        final identity = _buildIdentity(
          context,
          wide: wide,
          version: installed?.version.toString(),
          build: installed?.build,
        );
        final description = _buildDescription(context, wide: wide);
        final updateCard = updateState == null
            ? null
            : _buildUpdateCard(context, updateState);
        final links = _buildLinks(context);

        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: wide ? 32 : 24,
            vertical: 24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 960 : 480),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 2,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 24,
                            children: [identity, description],
                          ),
                        ),
                        const SizedBox(width: 32),
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 16,
                            children: [?updateCard, links],
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 24,
                      children: [identity, ?updateCard, description, links],
                    ),
            ),
          ),
        );
      },
    );
    return widget.embedded
        ? body
        : Scaffold(
            resizeToAvoidBottomInset: false,
            appBar: AppBar(title: Text(l10n.about)),
            body: body,
          );
  }

  Widget _buildIdentity(
    BuildContext context, {
    required bool wide,
    required String? version,
    required String? build,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final logo = Image.asset(
      'assets/icons/app_icon.png',
      width: 72,
      height: 72,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    );
    final details = Column(
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      spacing: 4,
      children: [
        Text(
          _appName,
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        if (version != null)
          Text(
            '${l10n.version}: $version',
            style: theme.textTheme.bodyLarge?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        if (build != null)
          Text(
            '${l10n.build}: $build',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );

    return wide
        ? Row(
            spacing: 16,
            children: [
              logo,
              Expanded(child: details),
            ],
          )
        : Column(spacing: 16, children: [logo, details]);
  }

  Widget _buildDescription(BuildContext context, {required bool wide}) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final alignment = wide ? TextAlign.start : TextAlign.center;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(
          l10n.appSubtitle,
          textAlign: alignment,
          style: theme.textTheme.titleMedium,
        ),
        Text(
          l10n.aboutDescription,
          textAlign: alignment,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildLinks(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _InfoTile(
            icon: Icons.code_rounded,
            title: l10n.sourceCode,
            subtitle: 'GitHub',
            onTap: () => _openUrl(context, _githubUrl),
          ),
          const Divider(height: 1),
          _InfoTile(
            icon: Icons.bug_report_rounded,
            title: l10n.reportIssue,
            subtitle: l10n.reportIssueDescription,
            onTap: () => _openUrl(context, _issuesUrl),
          ),
          const Divider(height: 1),
          _InfoTile(
            icon: Icons.favorite_rounded,
            title: l10n.licenses,
            subtitle: 'Apache License 2.0',
            onTap: () => _openUrl(context, _licenseUrl),
          ),
        ],
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _InfoTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}
