import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/services/platform_bridge.dart';
import 'package:path/path.dart' as p;

void main() {
  group('PlatformBridge.sanitizeFolderSegment', () {
    test('strips illegal Windows characters and preserves normal names', () {
      expect(PlatformBridge.sanitizeFolderSegment('photo'), 'photo');
      expect(PlatformBridge.sanitizeFolderSegment('Дмитрий Иванов'), 'Дмитрий_Иванов');
      expect(
        PlatformBridge.sanitizeFolderSegment('user:name<test>|*?'),
        'user_name_test',
      );
      expect(
        PlatformBridge.sanitizeFolderSegment('dim.sotis@gmail.com'),
        'dim.sotis@gmail.com',
      );
    });

    test('guards Windows reserved device names and empty inputs', () {
      expect(PlatformBridge.sanitizeFolderSegment('CON'), 'u_CON');
      expect(PlatformBridge.sanitizeFolderSegment('nul'), 'u_nul');
      expect(PlatformBridge.sanitizeFolderSegment('com1'), 'u_com1');
      expect(PlatformBridge.sanitizeFolderSegment('...'), 'default');
      expect(
        PlatformBridge.sanitizeFolderSegment('   ', fallback: 'acc_1'),
        'acc_1',
      );
    });
  });

  group('PlatformBridge portable Windows storage layout & migration', () {
    late Directory tempRoot;
    late Directory fakeExeDir;
    late Directory fakeLegacyDir;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('mailwing_portable_test_');
      fakeExeDir = Directory(p.join(tempRoot.path, 'MailWingApp'));
      fakeLegacyDir = Directory(p.join(tempRoot.path, 'AppData', 'MailWing'));
      await fakeExeDir.create(recursive: true);
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('isolates multiple users in users/<username> while sharing models & gpu_packs', () async {
      final layoutPhoto = await PlatformBridge.resolveWindowsStorageLayout(
        exeDirOverride: fakeExeDir,
        usernameOverride: 'photo',
        legacyDirOverride: fakeLegacyDir,
      );
      final layoutIvan = await PlatformBridge.resolveWindowsStorageLayout(
        exeDirOverride: fakeExeDir,
        usernameOverride: 'ivan',
        legacyDirOverride: fakeLegacyDir,
      );

      expect(layoutPhoto.isPortable, isTrue);
      expect(layoutIvan.isPortable, isTrue);
      expect(
        p.canonicalize(layoutPhoto.userDataDir.path),
        p.canonicalize(p.join(fakeExeDir.path, 'users', 'photo')),
      );
      expect(
        p.canonicalize(layoutIvan.userDataDir.path),
        p.canonicalize(p.join(fakeExeDir.path, 'users', 'ivan')),
      );
      expect(
        p.canonicalize(layoutPhoto.sharedAssetsDir.path),
        p.canonicalize(fakeExeDir.path),
      );
      expect(
        p.canonicalize(layoutIvan.sharedAssetsDir.path),
        p.canonicalize(fakeExeDir.path),
      );
      expect(await layoutPhoto.userDataDir.exists(), isTrue);
      expect(await layoutIvan.userDataDir.exists(), isTrue);
    });

    test('migrates legacy store, backup, attachments, models, and gpu_packs without overwriting existing portable data', () async {
      final legacyAttDir = Directory(p.join(fakeLegacyDir.path, 'attachments'));
      final legacyModelsDir = Directory(p.join(fakeLegacyDir.path, 'models'));
      final legacyGpuDir = Directory(p.join(fakeLegacyDir.path, 'gpu_packs', 'vulkan'));
      await legacyAttDir.create(recursive: true);
      await legacyModelsDir.create(recursive: true);
      await legacyGpuDir.create(recursive: true);

      final legacyAttFile = File(p.join(legacyAttDir.path, 'doc.pdf'));
      await legacyAttFile.writeAsString('PDF-CONTENT');
      await File(p.join(legacyAttDir.path, 'partial.tmp')).writeAsString('SKIP');
      await File(p.join(legacyModelsDir.path, 'qwen3-1.7b-q4_v1.0.gguf'))
          .writeAsString('FAKE-GGUF');
      await File(p.join(legacyGpuDir.path, 'ggml-vulkan.dll'))
          .writeAsString('FAKE-DLL');

      final storePayload = jsonEncode({
        'version': 2,
        'accounts': [],
        'messages': [
          {
            'id': 'm1',
            'attachments': [
              {'id': 'a1', 'filename': 'doc.pdf', 'localPath': legacyAttFile.path},
            ],
          },
        ],
      });
      await File(p.join(fakeLegacyDir.path, 'mailwing_store.json'))
          .writeAsString(storePayload);
      await File(p.join(fakeLegacyDir.path, 'mailwing_store.json.bak'))
          .writeAsString(storePayload);

      final layout = await PlatformBridge.resolveWindowsStorageLayout(
        exeDirOverride: fakeExeDir,
        usernameOverride: 'photo',
        legacyDirOverride: fakeLegacyDir,
      );

      final migratedStore = File(p.join(layout.userDataDir.path, 'mailwing_store.json'));
      final migratedBak = File(p.join(layout.userDataDir.path, 'mailwing_store.json.bak'));
      final migratedAtt = File(p.join(layout.userDataDir.path, 'attachments', 'doc.pdf'));
      final skippedTmp = File(p.join(layout.userDataDir.path, 'attachments', 'partial.tmp'));
      final migratedModel = File(p.join(fakeExeDir.path, 'models', 'qwen3-1.7b-q4_v1.0.gguf'));
      final migratedGpu = File(p.join(fakeExeDir.path, 'gpu_packs', 'vulkan', 'ggml-vulkan.dll'));

      expect(await migratedStore.exists(), isTrue);
      expect(await migratedBak.exists(), isTrue);
      expect(await migratedAtt.exists(), isTrue);
      expect(await skippedTmp.exists(), isFalse);
      expect(await migratedModel.exists(), isTrue);
      expect(await migratedGpu.exists(), isTrue);

      final decodedStore = jsonDecode(await migratedStore.readAsString()) as Map<String, dynamic>;
      final migratedLocalPath =
          (((decodedStore['messages'] as List).first as Map)['attachments'] as List)
              .first['localPath'] as String;
      expect(p.canonicalize(migratedLocalPath), p.canonicalize(migratedAtt.path));

      final decodedBak = jsonDecode(await migratedBak.readAsString()) as Map<String, dynamic>;
      final migratedBakPath =
          (((decodedBak['messages'] as List).first as Map)['attachments'] as List)
              .first['localPath'] as String;
      expect(p.canonicalize(migratedBakPath), p.canonicalize(migratedAtt.path));

      // Modifying portable store must NOT be overwritten on next startup
      await migratedStore.writeAsString('{"version":2,"marker":"keep"}');
      await PlatformBridge.resolveWindowsStorageLayout(
        exeDirOverride: fakeExeDir,
        usernameOverride: 'photo',
        legacyDirOverride: fakeLegacyDir,
      );
      expect(await migratedStore.readAsString(), '{"version":2,"marker":"keep"}');
    });

    test('resolveAttachmentFile handles relative, relocated portable paths, and blocks traversal', () async {
      final userDir = Directory(p.join(fakeExeDir.path, 'users', 'photo'));
      final attFile = File(p.join(userDir.path, 'attachments', 'user@mail.ru', '1_invoice.pdf'));
      await attFile.parent.create(recursive: true);
      await attFile.writeAsString('INVOICE');
      final outsideSecret = File(p.join(fakeExeDir.path, 'users', 'secret.txt'));
      await outsideSecret.writeAsString('SECRET');

      // 1. Portable relative path
      final fromRelative = await PlatformBridge.resolveAttachmentFile(
        p.join('attachments', 'user@mail.ru', '1_invoice.pdf'),
        userDataDirOverride: userDir,
      );
      expect(fromRelative, isNotNull);
      expect(p.canonicalize(fromRelative!.path), p.canonicalize(attFile.path));

      // 2. Relocated absolute path (simulating moving MailWing folder to another drive)
      final fromRelocated = await PlatformBridge.resolveAttachmentFile(
        r'Z:\MovedDrive\OldMailWing\users\photo\attachments\user@mail.ru\1_invoice.pdf',
        userDataDirOverride: userDir,
      );
      expect(fromRelocated, isNotNull);
      expect(p.canonicalize(fromRelocated!.path), p.canonicalize(attFile.path));

      // 3. Path traversal must be rejected
      final traversal1 = await PlatformBridge.resolveAttachmentFile(
        p.join('..', 'secret.txt'),
        userDataDirOverride: userDir,
      );
      final traversal2 = await PlatformBridge.resolveAttachmentFile(
        r'Z:\Old\attachments\..\..\secret.txt',
        userDataDirOverride: userDir,
      );
      expect(traversal1, isNull);
      expect(traversal2, isNull);
    });
  });
}
