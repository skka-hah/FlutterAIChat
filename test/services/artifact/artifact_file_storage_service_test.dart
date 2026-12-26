import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ArtifactFileStorageService', () {
    test('simultaneous creates in a shared workspace skip occupied names',
        () async {
      final root =
          await Directory.systemTemp.createTemp('artifact-collisions-');
      addTearDown(() => root.delete(recursive: true));
      final files = ArtifactFileStorageService(rootDirectory: root);
      // A real user file can already own the first numbered alternative.
      final occupied = await files.saveArtifactSource(
        groupId: 1,
        artifactId: 'plan-2',
        title: 'Reserved',
        type: ArtifactType.html,
        source: '<div>keep</div>',
      );
      final outputs = await Future.wait([
        for (var i = 0; i < 4; i++)
          ArtifactFileStorageService(rootDirectory: root).saveArtifactSource(
            groupId: i + 1,
            artifactId: 'plan',
            title: 'Plan',
            type: ArtifactType.html,
            source: '<p>version $i</p>',
          ),
      ]);
      expect(outputs.map((s) => s.sourcePath).toSet(), hasLength(4));
      for (final (index, output) in outputs.indexed) {
        expect(output.artifactId, 'plan');
        expect(await files.readArtifactSource(output.sourcePath),
            '<p>version $index</p>');
      }
      expect(await files.readArtifactSource(occupied.sourcePath),
          '<div>keep</div>');
    });

    test('writes and reads a default-workspace artifact file path', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'artifact-storage-',
      );
      final service = ArtifactFileStorageService(rootDirectory: tempDirectory);

      final saved = await service.saveArtifactSource(
        groupId: 7,
        artifactId: 'portfolio-pie',
        title: '投资组合饼图',
        type: ArtifactType.html,
        source: '<div>中文 🏞</div>',
      );

      expect(
        saved.sourcePath,
        '/workspaces/.default/artifacts/portfolio-pie.html',
      );
      final content = await service.readArtifactSource(saved.sourcePath);
      expect(content, '<div>中文 🏞</div>');
      expect(saved.bytes, utf8.encode(content).length);

      await tempDirectory.delete(recursive: true);
    });

    test('writes explicit-workspace artifacts under that workspace root',
        () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'artifact-storage-explicit-',
      );
      final service = ArtifactFileStorageService(
        rootDirectory: tempDirectory,
        workspaceIdResolver: (_) async => 'ws_20260602_a3k9qx',
      );

      final saved = await service.saveArtifactSource(
        groupId: 7,
        artifactId: 'portfolio-pie',
        title: '投资组合饼图',
        type: ArtifactType.html,
        source: '<div>中文 🏞</div>',
      );

      expect(
        saved.sourcePath,
        '/workspaces/ws_20260602_a3k9qx/artifacts/portfolio-pie.html',
      );
      final content = await service.readArtifactSource(saved.sourcePath);
      expect(content, '<div>中文 🏞</div>');
      expect(saved.bytes, utf8.encode(content).length);

      await tempDirectory.delete(recursive: true);
    });
  });
}
