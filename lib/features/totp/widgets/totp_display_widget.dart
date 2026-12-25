import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/clipboard_utils.dart';
import '../../../core/widgets/toast.dart';
import '../../../l10n/app_localizations.dart';
import '../data/totp_service.dart';
import '../data/totp_ticker.dart';
import 'totp_next_code.dart';

class TotpDisplayWidget extends ConsumerStatefulWidget {
  final KdbxEntry entry;
  const TotpDisplayWidget({super.key, required this.entry});

  @override
  ConsumerState<TotpDisplayWidget> createState() => _TotpDisplayWidgetState();
}

class _TotpDisplayWidgetState extends ConsumerState<TotpDisplayWidget> {
  final _totpService = TotpService();
  TotpConfig? _config;
  String _code = '';
  String _nextCode = '';
  int _remaining = 0;
  int? _window;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void didUpdateWidget(covariant TotpDisplayWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Save mutates the same KdbxEntry instance in place, so identity is not a
    // reliable change signal. Always re-read TOTP fields from the entry.
    _reload();
  }

  @override
  void dispose() {
    TotpTicker.instance.removeListener(_onTick);
    super.dispose();
  }

  void _reload() {
    TotpTicker.instance.removeListener(_onTick);
    _loadConfig();
  }

  void _loadConfig() {
    try {
      _config = _totpService.loadFromEntry(widget.entry);
    } catch (_) {
      _config = null;
    }
    if (_config != null) {
      _updateCode(force: true);
      TotpTicker.instance.addListener(_onTick);
    } else if (_code.isNotEmpty || _remaining != 0) {
      if (mounted) {
        setState(() {
          _code = '';
          _nextCode = '';
          _remaining = 0;
        });
      }
    }
  }

  void _onTick() {
    _updateCode();
  }

  void _updateCode({bool force = false}) {
    final config = _config;
    if (config == null) return;
    final now = DateTime.now();
    final newRemaining = _totpService.remainingSeconds(config, at: now);
    final window = _totpService.timeWindow(config, now);
    var codes = (current: _code, next: _nextCode);
    if (force || window != _window) {
      try {
        codes = _totpService.generateCodePair(config, at: now);
      } catch (_) {
        codes = (current: '', next: '');
      }
    }
    _window = window;
    if (mounted &&
        (codes.current != _code ||
            codes.next != _nextCode ||
            newRemaining != _remaining)) {
      setState(() {
        _code = codes.current;
        _nextCode = codes.next;
        _remaining = newRemaining;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_config == null) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final brightness = Theme.of(context).brightness;
    final isLow = _remaining <= 5;
    final progress = _remaining / _config!.period;

    final codeDisplay = formatTotpCode(_code);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: ClayDecoration.card(brightness: brightness),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.timer_outlined,
                size: 18,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text(
                'TOTP',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontSize: 11,
                  letterSpacing: 0.3,
                ),
              ),
              const Spacer(),
              SizedBox(
                width: 30,
                height: 30,
                child: IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  tooltip: l10n.copy,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    copyToClipboardWithAutoClear(_code);
                    showToast(context, l10n.copiedField('TOTP'));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      codeDisplay,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: isLow
                            ? colorScheme.error
                            : colorScheme.onSurface,
                        letterSpacing: 4,
                      ),
                    ),
                    TotpNextCode(code: _nextCode),
                  ],
                ),
              ),
              SizedBox(
                width: 40,
                height: 40,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(
                      value: progress,
                      strokeWidth: 3,
                      backgroundColor: colorScheme.outlineVariant.withValues(
                        alpha: 0.2,
                      ),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        isLow ? colorScheme.error : colorScheme.primary,
                      ),
                    ),
                    Text(
                      '$_remaining',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: isLow
                            ? colorScheme.error
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
