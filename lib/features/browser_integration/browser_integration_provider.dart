import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../core/utils/password_generator.dart';
import '../../core/utils/secure_storage_helper.dart';
import '../database/providers/database_provider.dart';
import '../totp/data/totp_service.dart';
import 'browser_origin.dart';
import 'browser_socket.dart';

const _pairingDuration = Duration(minutes: 2);
const _maxPairings = 8;
const _maxCandidates = 50;
final _tokenPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

final browserIntegrationProvider =
    NotifierProvider<BrowserIntegration, BrowserIntegrationState>(
      BrowserIntegration.new,
    );

class BrowserIntegrationState {
  final bool enabled;
  final int pairingCount;
  final bool endpointAvailable;

  const BrowserIntegrationState({
    required this.enabled,
    required this.pairingCount,
    required this.endpointAvailable,
  });
}

class BrowserIntegration extends Notifier<BrowserIntegrationState> {
  static const _storageKey = 'browser_integration_v1';
  static const _storage = SecureStorageHelper();
  static const _channel = MethodChannel('keestone/browser_integration');
  final _random = Random.secure();
  final _totp = TotpService();
  final _pairingClock = Stopwatch();
  final _verifiers = <String>{};
  late final String _processId = _token();
  BrowserSocket? _server;
  bool _enabled = false;
  bool _saving = false;
  String? _pairingCode;
  String? _pairingSession;
  int _vaultGeneration = 0;

  @override
  BrowserIntegrationState build() {
    ref.listen(databaseProvider, (previous, next) {
      if (!identical(previous?.asData?.value, next.asData?.value)) {
        _vaultGeneration++;
        _clearCode();
      }
    });
    ref.onDispose(() => unawaited(close()));
    return _snapshot;
  }

  late final Future<void> _initialization = _start();

  Future<void> initialize() => _initialization;

  Future<void> close() async {
    final server = _server;
    _server = null;
    await server?.close();
  }

  Future<void> _start() async {
    final saved = await _storage.read(key: _storageKey);
    if (saved != null) {
      try {
        final decoded = jsonDecode(saved);
        if (decoded is List && decoded.every((item) => item is String)) {
          _enabled = true;
          _verifiers.addAll(decoded.cast<String>().take(_maxPairings));
        }
      } on FormatException {
        // Invalid settings leave integration disabled.
      }
    }
    if (!ref.mounted) return;
    try {
      final path = await _channel.invokeMethod<String>('prepareEndpoint');
      if (path != null && ref.mounted) {
        final server = await BrowserSocket.start(
          path,
          _handle,
          encryptedLoopback: Platform.isWindows || Platform.isMacOS,
        );
        if (ref.mounted) {
          _server = server;
        } else {
          await server.close();
        }
      }
    } catch (_) {
      // Report transport availability in settings without disclosing paths.
    }
    if (ref.mounted) state = _snapshot;
  }

  BrowserIntegrationState get _snapshot => BrowserIntegrationState(
    enabled: _enabled,
    pairingCount: _verifiers.length,
    endpointAvailable: _server != null,
  );

  String? get _vaultSession {
    final database = ref.read(databaseProvider).asData?.value;
    final service = ref.read(databaseServiceProvider);
    if (database == null || !identical(database, service.db)) return null;
    return '$_processId.$_vaultGeneration';
  }

  Future<void> setEnabled(bool enabled) async {
    await initialize();
    if (!ref.mounted || enabled == _enabled) return;
    await _save(enabled, const {});
  }

  Future<void> revokePairings() async {
    await initialize();
    if (!ref.mounted || !_enabled) return;
    await _save(true, const {});
  }

  String? createPairingCode() {
    final session = _vaultSession;
    if (!_enabled || _server == null || _saving || session == null) {
      return null;
    }
    _pairingSession = session;
    _pairingClock.reset();
    _pairingClock.start();
    return _pairingCode = _token();
  }

  Future<void> _save(bool enabled, Set<String> verifiers) async {
    if (_saving) throw StateError('Browser settings are busy');
    _saving = true;
    _clearCode();
    try {
      await _storage.write(
        key: _storageKey,
        value: jsonEncode(enabled ? verifiers.toList() : false),
        allowDeleteOnRetry: false,
      );
      _enabled = enabled;
      _verifiers
        ..clear()
        ..addAll(verifiers);
      if (ref.mounted) state = _snapshot;
    } finally {
      _saving = false;
    }
  }

  void _clearCode() {
    _pairingClock.stop();
    _pairingCode = null;
    _pairingSession = null;
  }

  String _token() => base64Url
      .encode(List.generate(32, (_) => _random.nextInt(256)))
      .replaceAll('=', '');

  String _digest(String token) =>
      base64Url.encode(const DartSha256().hashSync(utf8.encode(token)).bytes);

  Future<Map<String, Object?>> _handle(Map<String, Object?> request) async {
    if (!ref.mounted) return _error('desktopUnavailable');
    if (request['version'] != 1) return _error('unsupportedVersion');
    final method = request['method'];
    if (!_enabled) return _error('disabled');
    if (_saving) return _error('busy');
    if (method == 'pair') return _pair(request['code']);
    final token = request['token'];
    if (token is! String ||
        !_tokenPattern.hasMatch(token) ||
        !_verifiers.contains(_digest(token))) {
      return _error('unpaired');
    }
    final session = _vaultSession;
    if (method == 'status') {
      return {'status': session == null ? 'locked' : 'ready'};
    }
    if (method == 'generatePassword') return _generate(request);
    if (session == null) return _error('locked');

    if (method != 'listAccounts' &&
        method != 'getLogin' &&
        method != 'getTotp') {
      return _error('invalidRequest');
    }
    final rawOrigin = request['origin'];
    final origin = rawOrigin is String ? browserOrigin(rawOrigin) : null;
    if (origin == null || origin != rawOrigin) return _error('unsupportedSite');

    final database = ref.read(databaseServiceProvider);
    final matches = database.allEntries.where(
      (entry) =>
          !database.isInRecycleBin(entry) &&
          matchesBrowserOrigin(_field(entry, 'URL'), origin),
    );
    if (method == 'listAccounts') {
      final accounts = matches.take(_maxCandidates + 1).toList();
      return {
        'session': session,
        'truncated': accounts.length > _maxCandidates,
        'accounts': accounts
            .take(_maxCandidates)
            .map(
              (entry) => {
                'id': entry.uuid.string,
                'title': _label(_field(entry, 'Title')),
                'username': _label(_field(entry, 'UserName')),
                'hasTotp': _totp.hasTotp(entry),
              },
            )
            .toList(),
      };
    }

    if (request['session'] != session) return _error('staleSession');
    final id = request['id'];
    if (id is! String || id.isEmpty || id.length > 128) {
      return _error('invalidRequest');
    }
    final entry = matches.where((entry) => entry.uuid.string == id).firstOrNull;
    if (entry == null) return _error('entryUnavailable');
    if (method == 'getLogin') {
      final password = _field(entry, 'Password');
      if (password.isEmpty) return _error('entryUnavailable');
      return {'username': _field(entry, 'UserName'), 'password': password};
    }
    final config = _totp.loadFromEntry(entry);
    if (config == null) return _error('entryUnavailable');
    final now = DateTime.now();
    final periodMs = config.period * 1000;
    final millis = now.millisecondsSinceEpoch;
    return {
      'code': _totp.generateCode(config, at: now),
      'expiresAt': millis - millis % periodMs + periodMs,
    };
  }

  Future<Map<String, Object?>> _pair(Object? code) async {
    final session = _vaultSession;
    final expected = _pairingCode;
    if (session == null) return _error('locked');
    if (expected == null ||
        _pairingSession != session ||
        _pairingClock.elapsed >= _pairingDuration ||
        code is! String ||
        !_tokenPattern.hasMatch(code) ||
        _digest(code) != _digest(expected)) {
      return _error('invalidPairingCode');
    }
    _clearCode();
    if (_verifiers.length >= _maxPairings) return _error('pairingLimit');
    final token = _token();
    await _save(true, {..._verifiers, _digest(token)});
    return {'token': token};
  }

  Map<String, Object?> _generate(Map<String, Object?> input) {
    final length = input['length'];
    final uppercase = input['uppercase'];
    final lowercase = input['lowercase'];
    final digits = input['digits'];
    final symbols = input['symbols'];
    if (length is! int ||
        length < 8 ||
        length > 128 ||
        uppercase is! bool ||
        lowercase is! bool ||
        digits is! bool ||
        symbols is! bool ||
        !(uppercase || lowercase || digits || symbols)) {
      return _error('invalidGeneratorOptions');
    }
    return {
      'password': PasswordGenerator.generate(
        length: length,
        useUppercase: uppercase,
        useLowercase: lowercase,
        useDigits: digits,
        useSymbols: symbols,
        useHyphen: false,
        useUnderscore: false,
        useParentheses: false,
      ),
    };
  }

  String _field(KdbxEntry entry, String name) => entry.fields[name]?.text ?? '';

  String _label(String value) => String.fromCharCodes(value.runes.take(256));

  Map<String, Object?> _error(String code) => {'error': code};
}
