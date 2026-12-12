import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:fllama_cpp/fllama_cpp.dart';
import 'package:path/path.dart' as p;

import 'platform_bridge.dart';

class GpuAccelerationStatus {
  final bool supported;
  final bool active;
  final bool hasCuda;
  final bool hasVulkan;
  final bool downloading;
  final double progress;
  final String backendName;
  final String deviceName;
  final String? error;

  const GpuAccelerationStatus({
    this.supported = false,
    this.active = false,
    this.hasCuda = false,
    this.hasVulkan = false,
    this.downloading = false,
    this.progress = 0.0,
    this.backendName = 'CPU',
    this.deviceName = '',
    this.error,
  });

  GpuAccelerationStatus copyWith({
    bool? supported,
    bool? active,
    bool? hasCuda,
    bool? hasVulkan,
    bool? downloading,
    double? progress,
    String? backendName,
    String? deviceName,
    String? error,
    bool clearError = false,
  }) {
    return GpuAccelerationStatus(
      supported: supported ?? this.supported,
      active: active ?? this.active,
      hasCuda: hasCuda ?? this.hasCuda,
      hasVulkan: hasVulkan ?? this.hasVulkan,
      downloading: downloading ?? this.downloading,
      progress: progress ?? this.progress,
      backendName: backendName ?? this.backendName,
      deviceName: deviceName ?? this.deviceName,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

enum ModelDownloadStage { idle, downloading, verifying, completed, error }

class ModelDownloadProgress {
  final String modelId;
  final ModelDownloadStage stage;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final String? error;

  const ModelDownloadProgress({
    required this.modelId,
    required this.stage,
    required this.progress,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });
}

class LocalModelSpec {
  final String id;
  final String tier;
  final String nameRu;
  final String nameEn;
  final String descRu;
  final String descEn;
  final String version;
  final int minRamMb;
  final int sizeBytes;
  final String sha256;
  final String filename;
  final String url;
  final int contextSize;
  final int maxTokens;

  const LocalModelSpec({
    required this.id,
    required this.tier,
    required this.nameRu,
    required this.nameEn,
    required this.descRu,
    required this.descEn,
    required this.version,
    required this.minRamMb,
    required this.sizeBytes,
    required this.sha256,
    required this.filename,
    required this.url,
    this.contextSize = 2048,
    this.maxTokens = 512,
  });

  String name(bool isRu) => isRu ? nameRu : nameEn;
  String description(bool isRu) => isRu ? descRu : descEn;

  String get sizeLabel {
    final mb = sizeBytes / (1024 * 1024);
    if (mb >= 1000) {
      return '${(mb / 1024).toStringAsFixed(2)} GB';
    }
    return '${mb.round()} MB';
  }
}

/// Manages 100% offline GGUF models on Windows & Android (Gemma 3 1B Q4_K_M &
/// Qwen 3 1.7B Q4_K_M with Range resume and streaming SHA-256 verification).
class LocalModelManager {
  final Dio _dio;

  LocalModelManager({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(minutes: 15),
                followRedirects: true,
                maxRedirects: 10,
                headers: const {'User-Agent': 'MailWing/2.2.20'},
              ),
            );

  static const List<LocalModelSpec> catalog = [
    LocalModelSpec(
      id: 'gemma3-1b-q4',
      tier: 'light',
      nameRu: 'Gemma 3 1B (Лёгкая · 769 МБ)',
      nameEn: 'Gemma 3 1B (Light · 769 MB)',
      descRu:
          'Быстрая оффлайн-модель для Windows и смартфонов с 4+ ГБ ОЗУ. Мгновенно суммирует письма и пишет черновики.',
      descEn:
          'Fast on-device model for Windows and phones with 4+ GB RAM. Rapid summaries and email drafts.',
      version: '1.0',
      minRamMb: 3500,
      sizeBytes: 806058272,
      sha256:
          '8270790f3ab69fdfe860b7b64008d9a19986d8df7e407bb018184caa08798ebd',
      filename: 'gemma-3-1b-it-Q4_K_M.gguf',
      url:
          'https://huggingface.co/unsloth/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf?download=true',
    ),
    LocalModelSpec(
      id: 'qwen3-1.7b-q4',
      tier: 'optimal',
      nameRu: 'Qwen 3 1.7B (Оптимальная · 1.03 ГБ)',
      nameEn: 'Qwen 3 1.7B (Optimal · 1.03 GB)',
      descRu:
          'Высокое качество русского и английского языка для ПК и смартфонов с 6–8+ ГБ ОЗУ (режим /no_think).',
      descEn:
          'Rich Russian & English quality for desktop and 6–8+ GB RAM phones (/no_think fast mode).',
      version: '1.0',
      minRamMb: 6000,
      sizeBytes: 1107409472,
      sha256:
          'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897',
      filename: 'Qwen3-1.7B-Q4_K_M.gguf',
      url:
          'https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf?download=true',
    ),
  ];

  static LocalModelSpec findById(String id) {
    for (final m in catalog) {
      if (m.id == id) return m;
    }
    return catalog.first;
  }

  Future<Directory> _modelsDir() async {
    final sharedDir = await PlatformBridge.resolveSharedAssetsDir();
    final dir = Directory(p.join(sharedDir.path, 'models'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> getModelFile(LocalModelSpec spec) async {
    final dir = await _modelsDir();
    return File(p.join(dir.path, '${spec.id}_v${spec.version}.gguf'));
  }

  Future<bool> isModelInstalled(LocalModelSpec spec) async {
    final file = await getModelFile(spec);
    if (!await file.exists()) return false;
    final length = await file.length();
    if (spec.sizeBytes > 0) {
      return length == spec.sizeBytes;
    }
    return length > 0;
  }

  Future<Set<String>> getInstalledModelIds() async {
    final out = <String>{};
    for (final m in catalog) {
      if (await isModelInstalled(m)) {
        out.add(m.id);
      }
    }
    return out;
  }

  Future<void> deleteModel(LocalModelSpec spec) async {
    final file = await getModelFile(spec);
    if (await file.exists()) {
      await file.delete();
    }
    final dir = await _modelsDir();
    final partFile = File(p.join(dir.path, '${spec.filename}.part'));
    if (await partFile.exists()) {
      await partFile.delete();
    }
  }

  Future<Directory> _gpuPackDir(String pack) async {
    final sharedDir = await PlatformBridge.resolveSharedAssetsDir();
    final dir = Directory(p.join(sharedDir.path, 'gpu_packs', pack));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Probes Windows GPU backends and loads an already-installed GPU pack
  /// (Vulkan or CUDA) without network I/O when [downloadIfMissing] is false.
  /// When [downloadIfMissing] is true, downloads & verifies the requested
  /// pack (defaulting to Vulkan, which is ~13 MB and supports NVIDIA/AMD/Intel).
  Future<GpuAccelerationStatus> ensureWindowsGpuBackend({
    String preferredPack = 'vulkan',
    bool downloadIfMissing = false,
    void Function(double progress)? onProgress,
  }) async {
    if (!Platform.isWindows) {
      return const GpuAccelerationStatus();
    }
    try {
      final hasVulkan = await fllamaHasVulkanGpu();
      final hasCuda = await fllamaHasCudaGpu();
      if (!hasVulkan && !hasCuda) {
        return const GpuAccelerationStatus(
          supported: false,
          active: false,
          backendName: 'CPU',
        );
      }

      // 1. Check if a GPU backend is already loaded in this process
      final alreadyLoaded = await fllamaLoadedBackendFiles();
      final activeExisting = _detectActiveBackendName(alreadyLoaded);
      if (activeExisting != null &&
          (preferredPack != 'cuda' || activeExisting == 'CUDA')) {
        final devName = await _firstGpuName();
        return GpuAccelerationStatus(
          supported: true,
          active: true,
          hasCuda: hasCuda,
          hasVulkan: hasVulkan,
          backendName: activeExisting,
          deviceName: devName,
        );
      }

      // 2. Try loading already-downloaded pack on disk (preferring requested pack,
      //    falling back to cuda/vulkan if installed on disk)
      final allPackFiles = fllamaGpuPackFiles();
      final tryOrder = <String>[
        if (preferredPack == 'cuda' && hasCuda) 'cuda',
        if (hasVulkan) 'vulkan',
        if (preferredPack != 'cuda' && hasCuda) 'cuda',
      ];

      for (final pack in tryOrder) {
        final files = allPackFiles.where((f) => f.pack == pack).toList();
        if (files.isEmpty) continue;
        final dir = await _gpuPackDir(pack);
        var allPresent = true;
        for (final f in files) {
          if (!await File(p.join(dir.path, f.name)).exists()) {
            allPresent = false;
            break;
          }
        }
        if (allPresent) {
          final err = await fllamaLoadGpuPack(pack, dir.path);
          if (err == null) {
            final devName = await _firstGpuName();
            return GpuAccelerationStatus(
              supported: true,
              active: true,
              hasCuda: hasCuda,
              hasVulkan: hasVulkan,
              backendName: pack == 'cuda' ? 'CUDA' : 'Vulkan',
              deviceName: devName,
            );
          }
        }
      }

      if (!downloadIfMissing) {
        return GpuAccelerationStatus(
          supported: true,
          active: false,
          hasCuda: hasCuda,
          hasVulkan: hasVulkan,
          backendName: 'CPU',
        );
      }

      // 3. Download & gunzip the chosen pack
      final targetPack = (preferredPack == 'cuda' && hasCuda)
          ? 'cuda'
          : (hasVulkan ? 'vulkan' : 'cuda');
      final files = allPackFiles.where((f) => f.pack == targetPack).toList();
      if (files.isEmpty) {
        return GpuAccelerationStatus(
          supported: false,
          active: false,
          hasCuda: hasCuda,
          hasVulkan: hasVulkan,
          backendName: 'CPU',
        );
      }
      final dir = await _gpuPackDir(targetPack);
      for (var i = 0; i < files.length; i++) {
        final f = files[i];
        final dest = File(p.join(dir.path, f.name));
        if (await dest.exists()) {
          final ok = await verifySha256(dest, f.sha256);
          if (ok) {
            onProgress?.call((i + 1) / files.length);
            continue;
          }
          await dest.delete();
        }
        final resp = await _dio.get<List<int>>(
          f.url,
          options: Options(responseType: ResponseType.bytes),
          onReceiveProgress: (received, total) {
            if (total > 0) {
              final frac = (i + (received / total).clamp(0.0, 1.0)) / files.length;
              onProgress?.call(frac.clamp(0.0, 0.96));
            }
          },
        );
        final gzBytes = resp.data;
        if (gzBytes == null || gzBytes.isEmpty) {
          throw Exception('Empty GPU pack download: ${f.name}');
        }
        final rawBytes = await Isolate.run(() => gzip.decode(gzBytes));
        final tmp = File(p.join(dir.path, '${f.name}.tmp'));
        await tmp.writeAsBytes(rawBytes, flush: true);
        final valid = await verifySha256(tmp, f.sha256);
        if (!valid) {
          if (await tmp.exists()) await tmp.delete();
          throw Exception('SHA-256 mismatch for GPU pack ${f.name}');
        }
        if (await dest.exists()) await dest.delete();
        await tmp.rename(dest.path);
      }

      final loadErr = await fllamaLoadGpuPack(targetPack, dir.path);
      if (loadErr != null) {
        return GpuAccelerationStatus(
          supported: true,
          active: false,
          hasCuda: hasCuda,
          hasVulkan: hasVulkan,
          backendName: 'CPU',
          error: loadErr,
        );
      }
      onProgress?.call(1.0);
      final devName = await _firstGpuName();
      return GpuAccelerationStatus(
        supported: true,
        active: true,
        hasCuda: hasCuda,
        hasVulkan: hasVulkan,
        backendName: targetPack == 'cuda' ? 'CUDA' : 'Vulkan',
        deviceName: devName,
      );
    } catch (e) {
      return GpuAccelerationStatus(
        supported: false,
        active: false,
        backendName: 'CPU',
        error: e.toString(),
      );
    }
  }

  static String? _detectActiveBackendName(List<String> loadedFiles) {
    for (final name in loadedFiles) {
      final low = name.toLowerCase();
      if (low.contains('cuda')) return 'CUDA';
      if (low.contains('vulkan')) return 'Vulkan';
    }
    return null;
  }

  Future<String> _firstGpuName() async {
    try {
      final gpus = await fllamaGpuMemoryInfoGetAll();
      if (gpus.isEmpty) return '';
      final g = gpus.first;
      final gb = g.totalBytes > 0
          ? ' (${(g.totalBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB)'
          : '';
      final title = g.description.trim().isNotEmpty ? g.description.trim() : g.name;
      return '$title$gb';
    } catch (_) {
      return '';
    }
  }

  /// Downloads GGUF model with HTTP Range resume and chunked SHA-256 verification.
  Future<File> downloadAndInstall(
    LocalModelSpec spec, {
    CancelToken? cancelToken,
    void Function(ModelDownloadProgress progress)? onProgress,
  }) async {
    final dir = await _modelsDir();
    final finalFile = await getModelFile(spec);

    if (await isModelInstalled(spec)) {
      onProgress?.call(ModelDownloadProgress(
        modelId: spec.id,
        stage: ModelDownloadStage.completed,
        progress: 1.0,
        downloadedBytes: spec.sizeBytes,
        totalBytes: spec.sizeBytes,
      ));
      return finalFile;
    }

    final partFile = File(p.join(dir.path, '${spec.filename}.part'));
    var existingBytes = await partFile.exists() ? await partFile.length() : 0;

    if (existingBytes < spec.sizeBytes) {
      final response = await _dio.get<ResponseBody>(
        spec.url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: existingBytes > 0 ? {'Range': 'bytes=$existingBytes-'} : null,
        ),
      );

      final isResuming = existingBytes > 0 && response.statusCode == 206;
      final sink = partFile.openWrite(
        mode: isResuming ? FileMode.append : FileMode.write,
      );
      if (!isResuming) existingBytes = 0;

      var received = existingBytes;
      try {
        await for (final chunk in response.data!.stream) {
          if (cancelToken?.isCancelled ?? false) {
            throw DioException(
              requestOptions: RequestOptions(path: spec.url),
              type: DioExceptionType.cancel,
            );
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(ModelDownloadProgress(
            modelId: spec.id,
            stage: ModelDownloadStage.downloading,
            progress: spec.sizeBytes > 0
                ? (received / spec.sizeBytes).clamp(0.0, 1.0)
                : 0.0,
            downloadedBytes: received,
            totalBytes: spec.sizeBytes,
          ));
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
    }

    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await partFile.rename(finalFile.path);

    onProgress?.call(ModelDownloadProgress(
      modelId: spec.id,
      stage: ModelDownloadStage.verifying,
      progress: 0.0,
      downloadedBytes: 0,
      totalBytes: spec.sizeBytes,
    ));

    final valid = await verifySha256(
      finalFile,
      spec.sha256,
      onProgress: (processed, total) {
        onProgress?.call(ModelDownloadProgress(
          modelId: spec.id,
          stage: ModelDownloadStage.verifying,
          progress: total > 0 ? (processed / total).clamp(0.0, 1.0) : 1.0,
          downloadedBytes: processed,
          totalBytes: total,
        ));
      },
    );

    if (!valid) {
      if (await finalFile.exists()) await finalFile.delete();
      throw Exception('SHA-256 verification failed for ${spec.filename}');
    }

    onProgress?.call(ModelDownloadProgress(
      modelId: spec.id,
      stage: ModelDownloadStage.completed,
      progress: 1.0,
      downloadedBytes: spec.sizeBytes,
      totalBytes: spec.sizeBytes,
    ));
    return finalFile;
  }

  static Future<bool> verifySha256(
    File file,
    String expectedSha256, {
    void Function(int processed, int total)? onProgress,
  }) async {
    if (expectedSha256.trim().isEmpty) return true;
    final total = await file.length();
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);

    var processed = 0;
    var lastPct = -1;
    await for (final chunk in file.openRead()) {
      input.add(chunk);
      processed += chunk.length;
      if (onProgress != null && total > 0) {
        final pct = ((processed * 100) ~/ total).clamp(0, 100);
        if (pct != lastPct) {
          lastPct = pct;
          onProgress(processed, total);
          await Future<void>.delayed(Duration.zero);
        }
      }
    }
    input.close();
    final digest = sink.value;
    if (digest == null) return false;
    return digest.toString().toLowerCase() == expectedSha256.trim().toLowerCase();
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
