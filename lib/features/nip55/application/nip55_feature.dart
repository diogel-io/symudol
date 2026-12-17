import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether NIP-55 exists on this platform: Android apps call Symudol through
/// intents. Elsewhere its screens and approvals are hidden (#48, #49).
final nip55SupportedProvider = Provider<bool>(
  (ref) => defaultTargetPlatform == TargetPlatform.android,
);
