import 'package:symudol/features/vault/data/install_marker.dart';

/// An in-memory [InstallMarker] that records how it was used.
class FakeInstallMarker implements InstallMarker {
  FakeInstallMarker({this.present = false});

  bool present;
  int reads = 0;
  bool throwOnRead = false;

  @override
  Future<bool> exists() async {
    reads++;
    if (throwOnRead) throw StateError('Simulated marker read error');
    return present;
  }

  @override
  Future<void> create() async => present = true;
}
