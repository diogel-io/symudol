import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Records that this installation of Symudol has started before (#51).
///
/// On iOS, Keychain items survive an uninstall but the app's own container
/// does not. A vault found with no marker therefore belongs to an earlier
/// installation.
abstract interface class InstallMarker {
  Future<bool> exists();

  Future<void> create();
}

/// Keeps the marker as an empty file in the app's Application Support
/// directory, which is deleted with the app.
class FileInstallMarker implements InstallMarker {
  static const fileName = 'symudol.installed';

  const FileInstallMarker();

  Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/$fileName');
  }

  @override
  Future<bool> exists() async => (await _file()).exists();

  @override
  Future<void> create() async {
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsBytes(const [], flush: true);
  }
}
