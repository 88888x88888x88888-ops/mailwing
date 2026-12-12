import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

class PortableStorageLayout {
  final Directory userDataDir;
  final Directory sharedAssetsDir;
  final bool isPortable;

  const PortableStorageLayout({
    required this.userDataDir,
    required this.sharedAssetsDir,
    required this.isPortable,
  });
}

class PlatformBridge {
  static const _channel = MethodChannel('ru.dimsotis.mailwing/platform');

  static PortableStorageLayout? _cachedWindowsLayout;
  static Future<PortableStorageLayout>? _windowsInitFuture;

  /// Sanitizes a Windows username or email account name for safe directory usage.
  static String sanitizeFolderSegment(String raw, {String fallback = 'default'}) {
    var clean = raw
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'^[._]+|[._]+$'), '');
    if (clean.isEmpty) return fallback;
    final upper = clean.toUpperCase();
    const reserved = {
      'CON',
      'PRN',
      'AUX',
      'NUL',
      'COM1',
      'COM2',
      'COM3',
      'COM4',
      'COM5',
      'COM6',
      'COM7',
      'COM8',
      'COM9',
      'LPT1',
      'LPT2',
      'LPT3',
      'LPT4',
      'LPT5',
      'LPT6',
      'LPT7',
      'LPT8',
      'LPT9',
    };
    if (reserved.contains(upper)) {
      clean = 'u_$clean';
    }
    if (clean.length > 64) {
      clean = clean.substring(0, 64);
    }
    return clean;
  }

  static bool _isDirWritableSync(Directory dir) {
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final probe = File(
        p.join(dir.path, '.mailwing_write_probe_$pid.tmp'),
      );
      probe.writeAsStringSync('ok', flush: true);
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Directory? _legacyWindowsAppDataDir() {
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      return Directory(p.join(appData, 'MailWing'));
    }
    final profile = Platform.environment['USERPROFILE'];
    if (profile != null && profile.isNotEmpty) {
      return Directory(p.join(profile, '.mailwing'));
    }
    return null;
  }

  /// Resolves portable Windows storage layout (`<exeDir>\users\<username>` +
  /// shared `<exeDir>\models` and `<exeDir>\gpu_packs`) with automatic one-time
  /// migration from legacy `%APPDATA%\MailWing`.
  ///
  /// Exposed with optional overrides so unit tests can verify single-user,
  /// multi-user, and legacy migration behavior deterministically.
  static Future<PortableStorageLayout> resolveWindowsStorageLayout({
    Directory? exeDirOverride,
    String? usernameOverride,
    Directory? legacyDirOverride,
  }) async {
    final isCustomTestCall = exeDirOverride != null ||
        usernameOverride != null ||
        legacyDirOverride != null;
    if (!isCustomTestCall && _cachedWindowsLayout != null) {
      return _cachedWindowsLayout!;
    }
    if (!isCustomTestCall && _windowsInitFuture != null) {
      return _windowsInitFuture!;
    }

    Future<PortableStorageLayout> compute() async {
      final rawUser = usernameOverride ??
          Platform.environment['USERNAME'] ??
          Platform.environment['USER'] ??
          'default';
      final userFolder = sanitizeFolderSegment(rawUser);

      // Never write into Flutter SDK bin folder during `flutter test`
      final inFlutterTest =
          !isCustomTestCall && Platform.environment.containsKey('FLUTTER_TEST');
      final exeDir = exeDirOverride ??
          (inFlutterTest
              ? Directory(p.join(Directory.systemTemp.path, 'mailwing_test_app'))
              : File(Platform.resolvedExecutable).parent);
      final legacyDir = legacyDirOverride ??
          (inFlutterTest ? null : _legacyWindowsAppDataDir());

      final writablePortable = _isDirWritableSync(exeDir);
      final Directory baseDir;
      final bool isPortable;
      if (writablePortable) {
        baseDir = exeDir;
        isPortable = true;
      } else if (legacyDir != null) {
        baseDir = legacyDir;
        isPortable = false;
      } else {
        baseDir = Directory.systemTemp;
        isPortable = false;
      }

      final userDataDir = Directory(p.join(baseDir.path, 'users', userFolder));
      if (!await userDataDir.exists()) {
        await userDataDir.create(recursive: true);
      }

      final layout = PortableStorageLayout(
        userDataDir: userDataDir,
        sharedAssetsDir: baseDir,
        isPortable: isPortable,
      );

      if (legacyDir != null &&
          await legacyDir.exists() &&
          p.canonicalize(legacyDir.path) != p.canonicalize(userDataDir.path)) {
        await _migrateLegacyWindowsData(
          legacyDir: legacyDir,
          layout: layout,
        );
      }

      return layout;
    }

    if (isCustomTestCall) {
      return compute();
    }
    _windowsInitFuture = compute().then((layout) {
      _cachedWindowsLayout = layout;
      return layout;
    });
    return _windowsInitFuture!;
  }

  static String _rewriteLegacyAttachmentPaths(
    String rawJson,
    String oldAttPath,
    String newAttPath,
  ) {
    final oldAttJsonPrefix = jsonEncode(oldAttPath);
    final newAttJsonPrefix = jsonEncode(newAttPath);
    if (oldAttJsonPrefix.length > 2 && newAttJsonPrefix.length > 2) {
      final oldEscaped =
          oldAttJsonPrefix.substring(1, oldAttJsonPrefix.length - 1);
      final newEscaped =
          newAttJsonPrefix.substring(1, newAttJsonPrefix.length - 1);
      return rawJson.replaceAll(oldEscaped, newEscaped);
    }
    return rawJson;
  }

  static Future<void> _migrateLegacyWindowsData({
    required Directory legacyDir,
    required PortableStorageLayout layout,
  }) async {
    try {
      // 1. Migrate user mail store + backup + attachments if user's portable store doesn't exist yet
      final newStore = File(p.join(layout.userDataDir.path, 'mailwing_store.json'));
      final oldStore = File(p.join(legacyDir.path, 'mailwing_store.json'));
      final oldBak = File(p.join(legacyDir.path, 'mailwing_store.json.bak'));
      final newBak =
          File(p.join(layout.userDataDir.path, 'mailwing_store.json.bak'));

      final hasLegacyStore = await oldStore.exists();
      final hasLegacyBak = await oldBak.exists();
      if (!await newStore.exists() && (hasLegacyStore || hasLegacyBak)) {
        final oldAttDir = Directory(p.join(legacyDir.path, 'attachments'));
        final newAttDir = Directory(p.join(layout.userDataDir.path, 'attachments'));
        if (await oldAttDir.exists()) {
          await _copyDirectoryTreeIfMissing(oldAttDir, newAttDir);
        }

        if (hasLegacyStore) {
          final rewritten = _rewriteLegacyAttachmentPaths(
            await oldStore.readAsString(),
            oldAttDir.path,
            newAttDir.path,
          );
          final tmpStore = File('${newStore.path}.migrate.tmp');
          await tmpStore.writeAsString(rewritten, flush: true);
          await tmpStore.rename(newStore.path);
        }

        if (hasLegacyBak && !await newBak.exists()) {
          final rewrittenBak = _rewriteLegacyAttachmentPaths(
            await oldBak.readAsString(),
            oldAttDir.path,
            newAttDir.path,
          );
          final tmpBak = File('${newBak.path}.migrate.tmp');
          await tmpBak.writeAsString(rewrittenBak, flush: true);
          await tmpBak.rename(newBak.path);
        }
      }

      // 2. Migrate shared GGUF models and GPU packs into program folder (if missing)
      if (p.canonicalize(legacyDir.path) !=
          p.canonicalize(layout.sharedAssetsDir.path)) {
        for (final sub in const ['models', 'gpu_packs']) {
          final srcDir = Directory(p.join(legacyDir.path, sub));
          final dstDir = Directory(p.join(layout.sharedAssetsDir.path, sub));
          if (await srcDir.exists()) {
            await _copyDirectoryTreeIfMissing(srcDir, dstDir);
          }
        }
      }
    } catch (_) {
      // Never block app startup if legacy migration hits a locked file
    }
  }

  static Future<void> _copyDirectoryTreeIfMissing(
    Directory src,
    Directory dst,
  ) async {
    if (!await dst.exists()) {
      await dst.create(recursive: true);
    }
    await for (final entity in src.list(recursive: false, followLinks: false)) {
      final name = p.basename(entity.path);
      if (name.endsWith('.tmp') || name.endsWith('.part')) continue;
      if (entity is Directory) {
        await _copyDirectoryTreeIfMissing(
          entity,
          Directory(p.join(dst.path, name)),
        );
      } else if (entity is File) {
        final target = File(p.join(dst.path, name));
        if (await target.exists()) continue;
        final tmp = File('${target.path}.copy.tmp');
        try {
          await entity.copy(tmp.path);
          await tmp.rename(target.path);
        } catch (_) {
          if (await tmp.exists()) {
            try {
              await tmp.delete();
            } catch (_) {}
          }
        }
      }
    }
  }

  /// Resolves the per-user mail storage directory (`mailwing_store.json`,
  /// `.bak`, `attachments/`):
  /// - Windows: `<program_dir>\users\<windows_username>\` (falls back to
  ///   `%APPDATA%\MailWing\users\<username>\` only if program dir is read-only).
  /// - Android: app private `filesDir`.
  static Future<Directory> resolveAppDataDir() async {
    if (Platform.isAndroid) {
      try {
        final path = await _channel.invokeMethod<String>('getFilesDir');
        if (path != null && path.isNotEmpty) {
          return Directory(path);
        }
      } catch (_) {}
      return Directory.systemTemp;
    }
    if (Platform.isWindows) {
      final layout = await resolveWindowsStorageLayout();
      return layout.userDataDir;
    }
    return Directory.systemTemp;
  }

  /// Resolves the directory storing shared AI `models/` and `gpu_packs/`:
  /// - Windows: `<program_dir>\` (shared across users so 1 GB GGUF models
  ///   and GPU DLLs are stored once inside the program folder).
  /// - Android: app private `filesDir`.
  static Future<Directory> resolveSharedAssetsDir() async {
    if (Platform.isWindows) {
      final layout = await resolveWindowsStorageLayout();
      return layout.sharedAssetsDir;
    }
    return resolveAppDataDir();
  }

  /// Resolves a stored attachment path (relative to `userDataDir`, absolute, or
  /// relocated after moving a portable MailWing folder to another drive/path).
  /// Enforces `p.isWithin` to block directory-traversal (`..`) escapes.
  static Future<File?> resolveAttachmentFile(
    String? storedPath, {
    Directory? userDataDirOverride,
  }) async {
    if (storedPath == null || storedPath.trim().isEmpty) return null;
    final raw = storedPath.trim();
    final userDir = userDataDirOverride ?? await resolveAppDataDir();
    final normalizedUserDir = p.normalize(userDir.path);

    if (!p.isAbsolute(raw)) {
      final candidate = p.normalize(p.join(normalizedUserDir, raw));
      if (!p.isWithin(normalizedUserDir, candidate)) return null;
      final file = File(candidate);
      return await file.exists() ? file : null;
    }

    final direct = File(raw);
    if (await direct.exists()) return direct;

    // Portable relocation fallback: re-anchor suffix after `/attachments/`
    final markerMatch =
        RegExp(r'[\\/]attachments[\\/](.+)$', caseSensitive: false)
            .firstMatch(raw);
    if (markerMatch != null) {
      final relSuffix = markerMatch.group(1)!;
      final normalizedAttBase = p.normalize(p.join(normalizedUserDir, 'attachments'));
      final candidate = p.normalize(p.join(normalizedAttBase, relSuffix));
      if (p.isWithin(normalizedAttBase, candidate)) {
        final relocated = File(candidate);
        if (await relocated.exists()) return relocated;
      }
    }
    return null;
  }

  /// Encrypts sensitive secrets using Windows DPAPI or Android Keystore AES-GCM.
  /// Never silently downgrades to plaintext on native encryption errors;
  /// only allows the `mem:` fallback on `MissingPluginException` in headless tests.
  static Future<String> protectSecret(String plaintext) async {
    if (plaintext.isEmpty) return '';
    if (Platform.isWindows || Platform.isAndroid) {
      try {
        final enc = await _channel.invokeMethod<String>(
          'protectSecret',
          {'value': plaintext},
        );
        if (enc == null || enc.isEmpty) {
          throw StateError('Native secret encryption returned empty payload');
        }
        return enc;
      } on MissingPluginException {
        return 'mem:${base64Encode(utf8.encode(plaintext))}';
      }
    }
    return 'mem:${base64Encode(utf8.encode(plaintext))}';
  }

  static Future<String> unprotectSecret(String token) async {
    if (token.isEmpty) return '';
    if (token.startsWith('dpapi:') || token.startsWith('aks:')) {
      try {
        final plain = await _channel.invokeMethod<String>(
          'unprotectSecret',
          {'value': token},
        );
        return plain ?? '';
      } catch (_) {
        return '';
      }
    }
    if (token.startsWith('mem:')) {
      try {
        return utf8.decode(base64Decode(token.substring(4)));
      } catch (_) {
        return '';
      }
    }
    // Fail closed for unrecognized unprefixed secret tokens
    return '';
  }

  static Future<bool> openExternalUrl(String url) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'https' &&
            uri.scheme != 'http' &&
            uri.scheme != 'mailto')) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('openUrl', {'url': trimmed});
      return ok ?? true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> pickAttachmentPath() async {
    try {
      final picked = await _channel.invokeMethod<String>('pickAttachment');
      if (picked == null || picked.trim().isEmpty) return null;
      return picked;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> saveAttachmentPath(
    String suggestedName, {
    String? sourcePath,
    String mimeType = 'application/octet-stream',
  }) async {
    final safeSuggested =
        suggestedName.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    final name = safeSuggested.isEmpty ? 'attachment.bin' : safeSuggested;

    if (Platform.isWindows) {
      try {
        final saved = await _channel.invokeMethod<String>(
          'saveAttachment',
          {'suggestedName': name},
        );
        if (saved == null || saved.trim().isEmpty) return null;
        return saved;
      } catch (_) {
        return null;
      }
    }
    if (Platform.isAndroid && sourcePath != null && sourcePath.isNotEmpty) {
      try {
        final saved = await _channel.invokeMethod<String>(
          'saveAttachment',
          {
            'suggestedName': name,
            'sourcePath': sourcePath,
            'mimeType': mimeType,
          },
        );
        if (saved == null || saved.trim().isEmpty) return null;
        return saved;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static Future<bool> getAutostart() async {
    if (!Platform.isWindows) return false;
    try {
      return (await _channel.invokeMethod<bool>('getAutostart')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setAutostart(bool enabled) async {
    if (!Platform.isWindows) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'setAutostart',
            {'enabled': enabled},
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> windowStartDrag() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('windowStartDrag');
    } catch (_) {}
  }

  static Future<void> windowMinimize() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('windowMinimize');
    } catch (_) {}
  }

  static Future<void> windowToggleMaximize() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('windowToggleMaximize');
    } catch (_) {}
  }

  static Future<void> windowClose() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('windowClose');
    } catch (_) {}
  }

  static Future<void> setWindowDarkMode(bool isDark) async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod('setWindowDarkMode', {'isDark': isDark});
    } catch (_) {}
  }

  static Future<void> notifyAppReady() async {
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('notifyAppReady');
    } catch (_) {}
  }
}
