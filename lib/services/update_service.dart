import 'dart:io';

import 'package:dio/dio.dart';

const String kAppVersion = '2.2.23';
const String kGithubRepo = '88888x88888x88888-ops/mailwing';
const String kAppsCatalogRepo = 'https://github.com/88888x88888x88888-ops/apps-catalog';
const String kAppsCatalogWeb = 'https://88888x88888x88888-ops.github.io/apps-catalog/';

class AppUpdateInfo {
  final bool available;
  final String currentVersion;
  final String latestVersion;
  final String downloadUrl;
  final String releaseUrl;
  final String? error;

  const AppUpdateInfo({
    required this.available,
    required this.currentVersion,
    required this.latestVersion,
    required this.downloadUrl,
    required this.releaseUrl,
    this.error,
  });
}

class AppUpdateService {
  final Dio _dio;

  AppUpdateService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
                headers: const {
                  'Accept': 'application/vnd.github+json',
                  'User-Agent': 'MailWing/$kAppVersion',
                },
              ),
            );

  static bool isNewerVersion(String candidate, String current) {
    List<int> parse(String v) => v
        .trim()
        .replaceFirst(RegExp(r'^[vV]'), '')
        .split('+')
        .first
        .split('-')
        .first
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();

    final a = parse(candidate);
    final b = parse(current);
    final len = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av != bv) return av > bv;
    }
    return false;
  }

  Future<AppUpdateInfo> checkForUpdate() async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://api.github.com/repos/$kGithubRepo/releases/latest',
      );
      final data = resp.data ?? const <String, dynamic>{};
      final rawTag = (data['tag_name'] as String?)?.trim() ?? kAppVersion;
      final latest = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
      final htmlUrl = (data['html_url'] as String?) ??
          'https://github.com/$kGithubRepo/releases/latest';

      var dlUrl = htmlUrl;
      final assets = data['assets'];
      if (assets is List) {
        final preferSuffix = Platform.isAndroid ? '.apk' : '.zip';
        for (final item in assets) {
          if (item is Map<String, dynamic>) {
            final name = ((item['name'] as String?) ?? '').toLowerCase();
            final url = item['browser_download_url'] as String?;
            if (name.endsWith(preferSuffix) && url != null && url.isNotEmpty) {
              dlUrl = url;
              break;
            }
          }
        }
      }

      return AppUpdateInfo(
        available: isNewerVersion(latest, kAppVersion),
        currentVersion: kAppVersion,
        latestVersion: latest,
        downloadUrl: dlUrl,
        releaseUrl: htmlUrl,
      );
    } catch (e) {
      return AppUpdateInfo(
        available: false,
        currentVersion: kAppVersion,
        latestVersion: kAppVersion,
        downloadUrl: 'https://github.com/$kGithubRepo/releases',
        releaseUrl: 'https://github.com/$kGithubRepo/releases',
        error: e.toString(),
      );
    }
  }
}
