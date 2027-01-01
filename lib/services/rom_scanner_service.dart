import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../database/app_database.dart';
import '../models/config_models.dart';
import 'disc_sets.dart';
import 'library_media_service.dart';
import 'rom_stager.dart';

class ScanReport {
  final int totalFound;
  final int m3uPlaylistsCreated;
  final Map<String, int> countsBySystem;
  final List<String> errors;

  const ScanReport({
    required this.totalFound,
    required this.m3uPlaylistsCreated,
    required this.countsBySystem,
    required this.errors,
  });
}

class RomScannerService {
  static final RegExp _tagStripRegex = RegExp(r'\s*[\(\[][^\)\]]*[\)\]]');
  static final RegExp _multiSpaceRegex = RegExp(r'\s{2,}');
  static final RegExp _discTagRegex = RegExp(
    r'[\(\[]\s*(?:disc|disk|cd)\s*(\d+)\s*(?:of\s*\d+)?\s*[\)\]]',
    caseSensitive: false,
  );

  Future<bool> requestStoragePermissions() async {
    if (!Platform.isAndroid) return true;
    if (await Permission.manageExternalStorage.isGranted) return true;
    if ((await Permission.manageExternalStorage.request()).isGranted)
      return true;
    return (await Permission.storage.request()).isGranted;
  }

  static String sanitizeTitle(String filename) {
    final baseName = p.basenameWithoutExtension(filename);
    final withoutTags = baseName.replaceAll(_tagStripRegex, '');
    return withoutTags.replaceAll(_multiSpaceRegex, ' ').trim();
  }

  Future<ScanReport> scanDirectory({
    required String rootRomDirectory,
    required List<SystemConfig> systems,
    required AppDatabase database,
  }) async {
    final rootDir = Directory(rootRomDirectory);
    if (!await rootDir.exists()) {
      return ScanReport(
        totalFound: 0,
        m3uPlaylistsCreated: 0,
        countsBySystem: const {},
        errors: ['Root ROM directory does not exist: $rootRomDirectory'],
      );
    }

    final entriesToUpsert = <GamesCompanion>[];
    final validPaths = <String>{};
    final countsBySystem = <String, int>{};
    final errors = <String>[];
    var m3uCreated = 0;
    // Folders that could not be read: nothing known under them is deleted.
    final unreadable = <String>{};

    final subDirs = <String, Directory>{};
    await for (final entity in rootDir.list(followLinks: false)) {
      if (entity is Directory) {
        subDirs[p.basename(entity.path).toLowerCase()] = entity;
      }
    }

    for (final system in systems) {
      var systemCount = 0;
      final matchedDirs = system.folderNames
          .map((alias) => subDirs[alias.toLowerCase()])
          .whereType<Directory>()
          .toList();

      for (final sysDir in matchedDirs) {
        final singleDiscFiles = <File>[];
        final multiDiscGroups = <String, List<(int, File)>>{};

        // Folder by folder, so that one unreadable folder doesn't hide the
        // rest of the system.
        final pending = [sysDir];
        var partial = false;
        while (pending.isNotEmpty) {
          final dir = pending.removeLast();
          final List<FileSystemEntity> entities;
          try {
            entities = await dir.list(followLinks: false).toList();
          } on FileSystemException catch (e) {
            errors.add('Error scanning ${dir.path}: $e');
            unreadable.add(dir.path);
            partial = true;
            continue;
          }
          for (final entity in entities) {
            if (entity is Directory) pending.add(entity);
            if (entity is! File) continue;
            final fileName = p.basename(entity.path);
            if (fileName.startsWith('.')) continue;
            final ext = p.extension(fileName).toLowerCase();
            if (ext == '.m3u') continue; // rebuilt from disc files
            if (!system.supportedExtensions.contains(ext) && ext != '.zip') {
              continue;
            }

            final discMatch = _discTagRegex.firstMatch(fileName);
            if (discMatch != null) {
              final discNum = int.tryParse(discMatch.group(1) ?? '1') ?? 1;
              multiDiscGroups
                  .putIfAbsent(sanitizeTitle(fileName), () => [])
                  .add((discNum, entity));
            } else {
              singleDiscFiles.add(entity);
            }
          }
        }

        for (final MapEntry(key: title, value: files)
            in multiDiscGroups.entries) {
          final titleList = File(p.join(sysDir.path, '$title.m3u'));
          final existed = await titleList.exists();
          // With a folder unread, some discs may be missing from the list:
          // leave an existing playlist as it is.
          if (partial && existed) {
            // Keep every entry these discs have, listed on their own or not.
            validPaths.add(titleList.path);
            validPaths.addAll(files.map((d) => d.$2.path));
            continue;
          }
          // The data files that a cue sheet of this title already stands for.
          final covered = <String>{
            for (final (_, f) in files)
              if (DiscSets.isDescriptor(f))
                for (final data in await RomStager.filesOf(f.path)) data.path,
          };
          final sets = DiscSets.plan(
            title,
            files,
            covered: covered,
            previousFirst: existed ? await _firstDisc(titleList) : null,
          );
          singleDiscFiles.addAll(sets.singles);
          final successor = sets.successor;
          if (successor != null) {
            await database.moveGame(titleList.path, successor.path);
          }

          for (final (:name, :discs) in sets.playlists) {
            final m3uFile = File(p.join(sysDir.path, '$name.m3u'));
            final lines = discs
                .map((d) => p.relative(d.path, from: sysDir.path))
                .join('\n');
            try {
              await m3uFile.writeAsString('$lines\n');
            } catch (e) {
              errors.add('Could not write ${m3uFile.path}: $e');
              // Keep whatever entries these discs already have.
              validPaths.add(m3uFile.path);
              validPaths.addAll(discs.map((d) => d.path));
              continue;
            }
            // The scraper names covers after the playlist; ES-style art uses
            // the first disc's name.
            final coverPath =
                await _findLocalCoverArt(sysDir.path, name) ??
                await _findLocalCoverArt(
                  sysDir.path,
                  p.basenameWithoutExtension(discs.first.path),
                );
            validPaths.add(m3uFile.path);
            systemCount++;
            m3uCreated++;
            entriesToUpsert.add(
              GamesCompanion(
                systemId: Value(system.id),
                title: Value(sanitizeTitle('$name.m3u')),
                filePath: Value(m3uFile.path),
                coverPath: Value(coverPath),
              ),
            );
          }
        }

        for (final romFile in singleDiscFiles) {
          final rawBase = p.basenameWithoutExtension(romFile.path);
          final cleanTitle = sanitizeTitle(romFile.path);
          final coverPath = await _findLocalCoverArt(sysDir.path, rawBase);
          validPaths.add(romFile.path);
          systemCount++;
          entriesToUpsert.add(
            GamesCompanion(
              systemId: Value(system.id),
              title: Value(cleanTitle.isEmpty ? rawBase : cleanTitle),
              filePath: Value(romFile.path),
              coverPath: Value(coverPath),
            ),
          );
        }
      }
      countsBySystem[system.id] = systemCount;
    }

    await database.upsertScannedGames(entriesToUpsert);
    await database.deleteMissingGames(
      validPaths,
      scannedSystemIds: {for (final s in systems) s.id},
      unreadableDirs: unreadable,
    );
    try {
      await LibraryMediaService().restoreMetadata(
        root: rootRomDirectory,
        database: database,
      );
    } catch (e) {
      errors.add('Could not restore saved metadata: $e');
    }

    return ScanReport(
      totalFound: entriesToUpsert.length,
      m3uPlaylistsCreated: m3uCreated,
      countsBySystem: countsBySystem,
      errors: errors,
    );
  }

  static Future<String?> _firstDisc(File playlist) async {
    try {
      for (final line in await playlist.readAsLines()) {
        if (line.trim().isNotEmpty && !line.startsWith('#')) {
          return p.normalize(p.join(playlist.parent.path, line.trim()));
        }
      }
    } on FileSystemException {
      // Unreadable or not text: treat it as new.
    }
    return null;
  }

  Future<String?> _findLocalCoverArt(
    String systemDirPath,
    String rawBaseName,
  ) async {
    const coverFolders = ['media/covers', 'covers', 'images', 'boxart'];
    const imageExts = ['.png', '.jpg', '.jpeg', '.webp'];
    for (final folder in coverFolders) {
      for (final ext in imageExts) {
        final candidate = File(
          p.join(systemDirPath, folder, '$rawBaseName$ext'),
        );
        if (await candidate.exists()) return candidate.path;
      }
    }
    return null;
  }
}
