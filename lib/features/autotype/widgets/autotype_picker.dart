import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/theme_seed.dart';

const _pickerChannel = MethodChannel('keestone/autotype_picker');

Future<void> runAutoTypePicker() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final session = ValueNotifier<Widget?>(null);

  Future<void> drawHiddenFrame() {
    // The desktop lifecycle may suspend normal frames while the host is hidden.
    binding.scheduleForcedFrame();
    return binding.endOfFrame;
  }

  _pickerChannel.setMethodCallHandler((call) async {
    switch ((call.method, call.arguments)) {
      case ('present', [final int id, final Map<Object?, Object?> data]):
        session.value = _buildPickerSession(id, data);
        await drawHiddenFrame();
        await _pickerChannel.invokeMethod<void>('presented', id);
      case ('clear', final int id):
        session.value = null;
        await drawHiddenFrame();
        await _pickerChannel.invokeMethod<void>('cleared', id);
      default:
        throw MissingPluginException();
    }
  });

  runApp(
    ValueListenableBuilder<Widget?>(
      valueListenable: session,
      builder: (context, picker, _) =>
          picker ?? const ColoredBox(color: Color(0x00000000)),
    ),
  );
  await drawHiddenFrame();
  await _pickerChannel.invokeMethod<void>('ready');
}

Widget _buildPickerSession(int id, Map<Object?, Object?> data) {
  if (data case {
    'seed': final String seedName,
    'fontLanguage': final String fontLanguage,
    'locale': final String language,
    'dark': final bool dark,
    'title': final String title,
    'search': final String search,
    'noResults': final String noResults,
    'cancel': final String cancel,
    'hotkey': final String hotkey,
    'entries': final List<Object?> entries,
  }) {
    final seed = ThemeSeed.values.byName(seedName);
    final fontLocale = Locale(fontLanguage);
    final locale = Locale(language);
    return MaterialApp(
      key: ValueKey(id),
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AppTheme.light(locale: fontLocale, seed: seed),
      darkTheme: AppTheme.dark(locale: fontLocale, seed: seed),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: AutoTypePicker(
        title: title,
        searchLabel: search,
        noResultsLabel: noResults,
        cancelLabel: cancel,
        hotkey: hotkey,
        entries: [
          for (final row in entries)
            switch (row) {
              [String title, String username] => (
                title: title,
                username: username,
              ),
              _ => throw const FormatException('Invalid AutoType entry'),
            },
        ],
        onFinish: (index) =>
            _pickerChannel.invokeMethod<void>('finish', [id, index]),
        onDragStart: () => _pickerChannel.invokeMethod<void>('drag', id),
      ),
    );
  }
  throw const FormatException('Invalid AutoType picker data');
}

class AutoTypePicker extends StatefulWidget {
  const AutoTypePicker({
    super.key,
    required this.title,
    required this.searchLabel,
    required this.noResultsLabel,
    required this.cancelLabel,
    required this.hotkey,
    required this.entries,
    required this.onFinish,
    this.onDragStart,
  });

  final String title;
  final String searchLabel;
  final String noResultsLabel;
  final String cancelLabel;
  final String hotkey;
  final List<({String title, String username})> entries;
  final ValueChanged<int?> onFinish;
  final VoidCallback? onDragStart;

  @override
  State<AutoTypePicker> createState() => _AutoTypePickerState();
}

class _AutoTypePickerState extends State<AutoTypePicker> {
  static const double _rowHeight = 60;

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _resultsFocus = FocusNode();
  final _scroll = ScrollController();
  late List<int> _visible = List.generate(widget.entries.length, (i) => i);
  int _selected = 0;
  LogicalKeyboardKey? _pendingKey;
  bool _finished = false;

  bool get _composing {
    final range = _search.value.composing;
    return range.isValid && !range.isCollapsed;
  }

  @override
  void initState() {
    super.initState();
    _search.addListener(_clearPendingDuringComposition);
  }

  void _clearPendingDuringComposition() {
    if (_composing) _pendingKey = null;
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _resultsFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final query = value.trim().toLowerCase();
    setState(() {
      _visible = [
        for (final (index, entry) in widget.entries.indexed)
          if (entry.title.toLowerCase().contains(query) ||
              entry.username.toLowerCase().contains(query))
            index,
      ];
      _selected = 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _finish(int? index) {
    if (_finished) return;
    _finished = true;
    widget.onFinish(index);
  }

  void _moveSelection(int delta) {
    if (_visible.isEmpty) return;
    final next = (_selected + delta).clamp(0, _visible.length - 1);
    if (next == _selected) return;
    setState(() => _selected = next);
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final top = next * _rowHeight;
    final bottom = top + _rowHeight - position.viewportDimension;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > position.pixels) {
      _scroll.jumpTo(bottom.clamp(0.0, position.maxScrollExtent));
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final cancel = key == LogicalKeyboardKey.escape;
    final searchingOrBrowsing = _searchFocus.hasFocus || _resultsFocus.hasFocus;
    final confirm =
        searchingOrBrowsing &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter);
    if (_composing || event.synthesized) return KeyEventResult.ignored;
    if (confirm || cancel) {
      if (event is KeyDownEvent) _pendingKey = key;
      if (event is KeyUpEvent && _pendingKey == key) {
        _pendingKey = null;
        if (cancel) {
          _finish(null);
        } else if (_visible.isNotEmpty) {
          _finish(_visible[_selected]);
        }
      }
      return KeyEventResult.handled;
    }
    if (searchingOrBrowsing &&
        (key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown)) {
      if (event is KeyDownEvent || event is KeyRepeatEvent) {
        _moveSelection(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleKey,
      child: Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ClayLayout.space16,
                ClayLayout.space4,
                6,
                ClayLayout.space24,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (event) {
                        if (event.buttons == kPrimaryButton) {
                          widget.onDragStart?.call();
                        }
                      },
                      child: SizedBox(
                        height: ClayLayout.space24,
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            widget.title,
                            style: theme.textTheme.titleSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(ClayLayout.space24),
                      minimumSize: const Size.square(ClayLayout.space24),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => _finish(null),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  ClayLayout.space16,
                  0,
                  ClayLayout.space16,
                  ClayLayout.space16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      autofocus: true,
                      onChanged: _filter,
                      decoration: InputDecoration(
                        hintText: widget.searchLabel,
                        prefixIcon: const Icon(Icons.search_rounded),
                      ),
                    ),
                    const SizedBox(height: ClayLayout.space12),
                    Expanded(
                      child: Focus(
                        focusNode: _resultsFocus,
                        canRequestFocus: _visible.isNotEmpty,
                        child: _visible.isEmpty
                            ? Center(
                                child: Text(
                                  widget.noResultsLabel,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              )
                            : Scrollbar(
                                controller: _scroll,
                                child: ListView.builder(
                                  controller: _scroll,
                                  itemExtent: _rowHeight,
                                  itemCount: _visible.length,
                                  itemBuilder: (context, row) {
                                    final index = _visible[row];
                                    final entry = widget.entries[index];
                                    return Padding(
                                      padding: const EdgeInsets.only(
                                        right: ClayLayout.space8,
                                        bottom: ClayLayout.space4,
                                      ),
                                      child: ExcludeFocus(
                                        child: ListTile(
                                          dense: true,
                                          selected: row == _selected,
                                          selectedTileColor:
                                              colors.primaryContainer,
                                          selectedColor:
                                              colors.onPrimaryContainer,
                                          title: Text(
                                            entry.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: entry.username.isEmpty
                                              ? null
                                              : Text(
                                                  entry.username,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                          onTap: () => _finish(index),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: ClayLayout.space12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.hotkey,
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                        OutlinedButton(
                          onPressed: () => _finish(null),
                          child: Text(widget.cancelLabel),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
