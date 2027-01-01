import 'package:path/path.dart' as p;

/// Authority of the `FileProvider` declared in `AndroidManifest.xml`.
const fileProviderAuthority = 'dev.prometheanforge.aion_launcher.files';

/// The `content://` link for [path]. Android refuses to send a `file://` link
/// to another app. Returns null outside the folders listed in
/// `res/xml/aion_file_paths.xml`.
String? contentUriFor(String path, {required String cacheDir}) {
  for (final (name, root) in [
    ('storage', '/storage'),
    ('extracted', p.posix.join(cacheDir, 'extracted')),
  ]) {
    if (p.posix.isWithin(root, path)) {
      return Uri(
        scheme: 'content',
        host: fileProviderAuthority,
        pathSegments: [
          name,
          ...p.posix.split(p.posix.relative(path, from: root)),
        ],
      ).toString();
    }
  }
  return null;
}
