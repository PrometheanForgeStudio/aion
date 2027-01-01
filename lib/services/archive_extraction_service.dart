import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Extracts zipped ROMs into a managed cache folder before launch.
/// Only `.zip` is supported (the `archive` package has no 7z decoder).
class ArchiveExtractionService {
  static const supported = {'.zip'};
  static const unsupported = {'.7z', '.rar'};

  bool needsExtraction(String path, List<String> systemExtensions) {
    final ext = p.extension(path).toLowerCase();
    return (supported.contains(ext) || unsupported.contains(ext)) &&
        !systemExtensions.contains(ext);
  }

  /// Returns the extracted image path (first file whose extension is in [wanted]).
  Future<String> extract(String zipPath, List<String> wanted) async {
    final ext = p.extension(zipPath).toLowerCase();
    if (unsupported.contains(ext)) {
      throw UnsupportedError(
        '$ext archives are not supported; extract manually or use a .zip.',
      );
    }
    final cache = await getApplicationCacheDirectory();
    // The folder is per zip path, not per name: two systems can each have a
    // Game.zip.
    final key = sha1.convert(utf8.encode(zipPath)).toString().substring(0, 10);
    final outDir = Directory(
      p.join(
        cache.path,
        'extracted',
        '${p.basenameWithoutExtension(zipPath)}-$key',
      ),
    );

    // Extract again when the zip was replaced or an extraction was cut short.
    final stat = await File(zipPath).stat();
    final signature = '${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    final marker = File(p.join(outDir.path, '.done'));
    if (!await marker.exists() || await marker.readAsString() != signature) {
      if (await outDir.exists()) await outDir.delete(recursive: true);
      await outDir.create(recursive: true);
      await extractFileToDisk(zipPath, outDir.path);
      await marker.writeAsString(signature);
    }

    final images = [
      await for (final e in outDir.list(recursive: true))
        if (e is File && wanted.contains(p.extension(e.path).toLowerCase()))
          e.path,
    ]..sort();
    // A playlist or cue sheet before the tracks it names.
    for (final first in const ['.m3u', '.cue', '.gdi']) {
      for (final image in images) {
        if (p.extension(image).toLowerCase() == first) return image;
      }
    }
    if (images.isNotEmpty) return images.first;
    throw StateError(
      'No supported image (${wanted.join(', ')}) found inside ${p.basename(zipPath)}.',
    );
  }

  Future<void> clearCache() async {
    final cache = await getApplicationCacheDirectory();
    final dir = Directory(p.join(cache.path, 'extracted'));
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
