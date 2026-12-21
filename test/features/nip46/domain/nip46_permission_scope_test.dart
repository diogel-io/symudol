import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/domain/nip46_permission_scope.dart';

/// Sign scopes name their kind from the event-kind registry (#192).
void main() {
  test('a kind in the registry is named', () {
    expect(
      const Nip46SignEventScope(0).label,
      'Sign: Metadata/profile (kind 0)',
    );
    expect(const Nip46SignEventScope(1).label, 'Sign: Text note (kind 1)');
    expect(const Nip46SignEventScope(3).label, 'Sign: Contact list (kind 3)');
    expect(
      const Nip46SignEventScope(1111).label,
      'Sign: Comment / NIP-22 (kind 1111)',
    );
  });

  test('a kind not in the registry keeps its number', () {
    expect(const Nip46SignEventScope(40000).label, 'Sign kind 40000');
  });

  test('signing any kind is unchanged', () {
    expect(const Nip46SignEventScope().label, 'Sign any event kind');
  });
}
