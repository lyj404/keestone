import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';

import 'app_update_http_client.dart';

const _repositoryPath = '/lyj404/keestone';
const _releaseApi =
    'https://api.github.com/repos$_repositoryPath/releases/latest';
const _releaseTag = String.fromEnvironment('KEESTONE_RELEASE_TAG');
const _androidChannel = MethodChannel('com.keestone.keestone/update');

final installedVersionProvider = FutureProvider((ref) async {
  final yaml = await rootBundle.loadString('pubspec.yaml');
  final value = RegExp(
    r'^version:\s*(\S+)',
    multiLine: true,
  ).firstMatch(yaml)?.group(1);
  if (value == null) throw const FormatException('Missing app version');
  final bundled = Version.parse(value);
  final version = _releaseTag.isEmpty
      ? Version.parse(value.split('+').first)
      : Version.parse(_releaseTag.substring(1));
  return (version: version, build: bundled.build.join('.'));
});

final appUpdateServiceProvider = Provider((ref) {
  final service = AppUpdateService();
  ref.onDispose(service.dispose);
  return service;
});

final windowsInstallerOpenedProvider = StateProvider<int>((ref) => 0);

bool get supportsAppUpdates =>
    Platform.isWindows ||
    Platform.isLinux ||
    Platform.isMacOS ||
    Platform.isAndroid;

final appUpdateProvider = FutureProvider((ref) async {
  final service = ref.watch(appUpdateServiceProvider);
  final installed = await ref.watch(installedVersionProvider.future);
  return service.check(installed.version);
}, retry: (_, _) => null);

class AppUpdate {
  const AppUpdate(this.tag, {this.installer});

  final String tag;
  final String? installer;

  String get version => tag.substring(1);
  Uri get releasePage =>
      Uri.https('github.com', '$_repositoryPath/releases/tag/$tag');
  String assetUrl(String name) =>
      'https://github.com$_repositoryPath/releases/download/$tag/$name';
}

enum InstallResult { launched, cancelled, permissionRequired }

class AppUpdateService {
  AppUpdateService({Dio? http}) : _injectedHttp = http;

  final Dio? _injectedHttp;
  final _activeClients = <Dio>{};
  bool _busy = false;

  void dispose() {
    _injectedHttp?.close(force: true);
    for (final client in _activeClients) {
      client.close(force: true);
    }
    _activeClients.clear();
  }

  // A fresh session lets retries pick up changes to the platform proxy.
  Future<T> _withHttp<T>(Future<T> Function(Dio) request) async {
    final injected = _injectedHttp;
    if (injected != null) return request(injected);

    final client = createAppUpdateHttpClient();
    _activeClients.add(client);
    try {
      return await request(client);
    } finally {
      if (_activeClients.remove(client)) client.close(force: true);
    }
  }

  Future<AppUpdate?> check(Version installed) async {
    final response = await _withHttp(
      (client) => client.get<Map<String, dynamic>>(
        _releaseApi,
        options: Options(headers: {'Accept': 'application/vnd.github+json'}),
      ),
    );
    final data = response.data!;
    final tag = data['tag_name'] as String;
    if (!RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag) ||
        data['draft'] == true ||
        data['prerelease'] == true) {
      throw const FormatException('Invalid stable release');
    }
    final local = Version(
      installed.major,
      installed.minor,
      installed.patch,
      pre: installed.preRelease.join('.'),
    );
    if (Version.parse(tag.substring(1)) <= local) return null;

    final suffix = await _installerSuffix();
    if (suffix == null) return AppUpdate(tag);
    final name = 'KeeStone-$tag-$suffix';
    final assets = (data['assets'] as List).whereType<Map>();
    final canDownload =
        assets.any((asset) => asset['name'] == name) &&
        assets.any((asset) => asset['name'] == 'SHA256SUMS');
    return AppUpdate(tag, installer: canDownload ? name : null);
  }

  Future<String?> _installerSuffix() async {
    if (Platform.isWindows) {
      final directory = File(Platform.resolvedExecutable).parent;
      if (!await File('${directory.path}/keestone-installed').exists()) {
        return null;
      }
    }
    return switch (Abi.current()) {
      Abi.windowsX64 => 'windows-x64-setup.exe',
      Abi.windowsArm64 => 'windows-arm64-setup.exe',
      Abi.androidArm64 when _releaseTag.isNotEmpty => 'android-arm64-v8a.apk',
      Abi.androidArm when _releaseTag.isNotEmpty => 'android-armeabi-v7a.apk',
      Abi.androidX64 when _releaseTag.isNotEmpty => 'android-x86_64.apk',
      _ => null,
    };
  }

  Future<InstallResult> install(
    AppUpdate update, {
    required ProgressCallback onProgress,
    required Future<bool> Function() confirmInstall,
  }) async {
    if (_busy) throw StateError('An update is in progress');
    final name = update.installer;
    if (name == null) throw StateError('No matching update installer');
    _busy = true;
    try {
      final (file, expected) = await _withHttp(
        (client) => _download(client, update, name, onProgress),
      );
      if (!await confirmInstall()) return InstallResult.cancelled;
      if (!await _matches(file, expected)) {
        throw const FormatException('Update checksum did not match');
      }
      if (Platform.isAndroid) {
        final granted = await _androidChannel.invokeMethod<bool>(
          'installApk',
          file.path,
        );
        if (granted != true) return InstallResult.permissionRequired;
      } else {
        await Process.start(file.path, [], mode: ProcessStartMode.detached);
      }
      return InstallResult.launched;
    } finally {
      _busy = false;
    }
  }

  Future<(File, String)> _download(
    Dio client,
    AppUpdate update,
    String name,
    ProgressCallback onProgress,
  ) async {
    final manifest = await client.get<String>(
      update.assetUrl('SHA256SUMS'),
      options: Options(responseType: ResponseType.plain),
    );
    final expected = _checksum(manifest.data!, name);
    final cache = await getTemporaryDirectory();
    final directory = await Directory('${cache.path}/keestone-update').create();
    final file = File('${directory.path}/$name');
    if (await _matches(file, expected)) return (file, expected);

    final staging = await directory.createTemp('.download-');
    final part = File('${staging.path}/$name.part');
    try {
      await client.download(
        update.assetUrl(name),
        part.path,
        onReceiveProgress: onProgress,
      );
      if (!await _matches(part, expected)) {
        throw const FormatException('Update checksum did not match');
      }
      await part.rename(file.path);
    } finally {
      if (await part.exists()) await part.delete();
      await staging.delete();
    }
    return (file, expected);
  }

  String _checksum(String manifest, String name) {
    final pattern = RegExp(r'^([a-fA-F0-9]{64}) [ *](.+)$');
    final matches = manifest
        .split('\n')
        .map((line) => pattern.firstMatch(line.trimRight()))
        .where((match) => match?.group(2) == name)
        .toList();
    if (matches.length != 1) {
      throw const FormatException('Missing or ambiguous update checksum');
    }
    return matches.single!.group(1)!.toLowerCase();
  }

  Future<bool> _matches(File file, String expected) async =>
      await file.exists() &&
      (await sha256.bind(file.openRead()).single).toString() == expected;
}
