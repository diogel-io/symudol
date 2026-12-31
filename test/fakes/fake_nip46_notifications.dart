import 'dart:async';

import 'package:symudol/features/nip46/application/nip46_notification_handler.dart';

class FakeNip46Notifications implements Nip46Notifications {
  final _opened = StreamController<void>.broadcast();
  bool _tapped = false;
  int clears = 0;

  /// Taps one. With [running] false, the tap is what started Symudol.
  void tap({bool running = true}) {
    _tapped = true;
    if (running) _opened.add(null);
  }

  @override
  Stream<void> get opened => _opened.stream;

  @override
  Future<bool> takeOpened() async {
    final tapped = _tapped;
    _tapped = false;
    return tapped;
  }

  @override
  Future<void> clear() async => clears++;
}
