import '../../permissions/domain/permission_decision.dart';
import '../../permissions/domain/permission_scope.dart';

/// A grant's certificate when the caller's could not be read: matches no
/// caller. The Kotlin `Nip55PermissionMirror.UNRESOLVED_CERTIFICATE` is the
/// same value (REQ-NIP55-010, #17).
const nip55UnresolvedCertificate = 'unresolved';

class Nip55PermissionGrant {
  final String id;
  final String identityPubkey;
  final String? packageName;
  final String? certificateSha256;
  final PermissionScope scope;
  final PermissionDecision decision;
  final DateTime createdAt;
  final DateTime? lastUsedAt;
  final DateTime? expiresAt;
  final String? userLabel;

  const Nip55PermissionGrant({
    required this.id,
    required this.identityPubkey,
    this.packageName,
    this.certificateSha256,
    required this.scope,
    required this.decision,
    required this.createdAt,
    this.lastUsedAt,
    this.expiresAt,
    this.userLabel,
  });

  /// Whether this grant may be kept as a remembered decision.
  ///
  /// A broad allow (signing any event kind) never is: every such signature is
  /// reviewed. The Android ContentProvider matched it against every kind and
  /// signed in the background without a screen, while this app's own policy
  /// sent it to review (diogel-io/symudol#5). A broad reject is kept: refusing
  /// everything for an app is safe.
  bool get isRememberable =>
      !(decision == PermissionDecision.allow && scope.isBroad);

  /// Whether the grant is tied to the caller's signing certificate. One that
  /// isn't, from before certificates were recorded or with a certificate that
  /// could not be read, matches no caller (#84, #17).
  bool get hasCertificate =>
      certificateSha256 != null &&
      certificateSha256 != nip55UnresolvedCertificate;

  bool get isExpired {
    final expiry = expiresAt;
    return expiry != null && !expiry.isAfter(DateTime.now());
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'identityPubkey': identityPubkey,
      'packageName': packageName,
      'certificateSha256': certificateSha256,
      'scope': scope.toJson(),
      'decision': decision.name,
      'createdAt': createdAt.toIso8601String(),
      'lastUsedAt': lastUsedAt?.toIso8601String(),
      'expiresAt': expiresAt?.toIso8601String(),
      'userLabel': userLabel,
    };
  }

  Nip55PermissionGrant copyWith({DateTime? lastUsedAt, DateTime? expiresAt}) {
    return Nip55PermissionGrant(
      id: id,
      identityPubkey: identityPubkey,
      packageName: packageName,
      certificateSha256: certificateSha256,
      scope: scope,
      decision: decision,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      expiresAt: expiresAt ?? this.expiresAt,
      userLabel: userLabel,
    );
  }

  factory Nip55PermissionGrant.fromJson(Map<String, Object?> json) {
    return Nip55PermissionGrant(
      id: json['id'] as String,
      identityPubkey: json['identityPubkey'] as String,
      packageName: json['packageName'] as String?,
      // A missing key is a grant from before certificates were recorded, and a
      // null means the certificate could not be read. Neither matches any
      // caller (#84, #17).
      certificateSha256: json.containsKey('certificateSha256')
          ? json['certificateSha256'] as String? ?? nip55UnresolvedCertificate
          : null,
      scope: PermissionScope.fromJson(
        (json['scope'] as Map).cast<String, Object?>(),
      ),
      decision: PermissionDecision.values.byName(
        json['decision'] as String,
      ),
      createdAt: DateTime.parse(json['createdAt'] as String),
      lastUsedAt: json['lastUsedAt'] != null
          ? DateTime.parse(json['lastUsedAt'] as String)
          : null,
      expiresAt: json['expiresAt'] != null
          ? DateTime.parse(json['expiresAt'] as String)
          : null,
      userLabel: json['userLabel'] as String?,
    );
  }
}
