import 'dart:math';

import 'package:flutter/foundation.dart';

import '../domain/nip46_connection_token.dart';

class Nip46TokenCodec {
  const Nip46TokenCodec._();

  /// The most relays a nostrconnect:// URI may name (#31).
  static const maxNostrconnectRelays = 8;

  static Nip46BunkerToken generateBunkerToken({
    required String remoteSignerPubkey,
    required List<String> relays,
    Uint8List Function(int)? randomBytes,
  }) {
    if (relays.isEmpty) {
      throw const Nip46TokenParseException(
        'At least one relay is required for a bunker token',
      );
    }
    final secret = _hexSecret(randomBytes ?? _secureRandomBytes, 32);
    return Nip46BunkerToken(
      remoteSignerPubkey: remoteSignerPubkey,
      relays: List.unmodifiable(relays),
      secret: secret,
    );
  }

  /// The host of Symudol's pairing Universal Link (#55).
  static final universalLinkHost = Uri.parse('https://diogel.io/').host;

  /// The URL scheme a client detects Symudol by and opens it with (#190).
  static const appScheme = 'symudol';

  /// Turns a pairing link from another app into a nostrconnect:// URI (#55).
  ///
  /// A `nostrconnect:` link is returned as it is. The Universal Link
  /// `https://diogel.io/connect/<client-pubkey>#<params>` becomes
  /// `nostrconnect://<client-pubkey>?<params>`. Its parameters are in the
  /// fragment, which a browser never sends, so diogel.io never receives the
  /// client's secret. `symudol://connect?uri=<encoded nostrconnect URI>`
  /// becomes the URI it carries (#190). Anything else, including a Universal
  /// Link with a query string, is refused. [parseNostrconnect] checks the
  /// result.
  static String linkToNostrconnect(String link) {
    final lower = link.toLowerCase();
    if (lower.startsWith('nostrconnect:')) return link;
    if (lower.startsWith('$appScheme:')) return _appLinkToNostrconnect(link);

    const invalid = Nip46TokenParseException('Not a pairing link');
    final Uri uri;
    try {
      uri = Uri.parse(link);
    } on FormatException {
      throw invalid;
    }
    if (!link.contains('://')) throw invalid;
    final hash = link.indexOf('#');
    // The authority and path as written: Uri normalises both, dropping a
    // default port such as :443 and decoding %61 to a, where iOS does not
    // (#55).
    final rest = link.substring(link.indexOf('://') + 3);
    final end = rest.indexOf(RegExp('[?#]'));
    final beforeQuery = end < 0 ? rest : rest.substring(0, end);
    final slash = beforeQuery.indexOf('/');
    final authority = slash < 0 ? beforeQuery : beforeQuery.substring(0, slash);
    final segments = slash < 0
        ? const <String>[]
        : beforeQuery.substring(slash + 1).split('/');
    if (uri.scheme != 'https' ||
        authority.toLowerCase() != universalLinkHost ||
        uri.hasQuery ||
        segments.length != 2 ||
        segments.first != 'connect' ||
        segments.last.isEmpty ||
        // An encoded pubkey would decode differently on each side.
        segments.last.contains('%') ||
        hash < 0 ||
        hash == link.length - 1) {
      throw invalid;
    }
    return 'nostrconnect://${segments.last}?${link.substring(hash + 1)}';
  }

  /// `symudol://connect?uri=<encoded nostrconnect URI>`, the form Clave's
  /// `clave://connect?uri=` uses (#190). Only that host, with no port, user,
  /// path or fragment, and `uri` as its one parameter, given once.
  static String _appLinkToNostrconnect(String link) {
    const invalid = Nip46TokenParseException('Not a pairing link');
    final Uri uri;
    try {
      uri = Uri.parse(link);
    } on FormatException {
      throw invalid;
    }
    if (uri.scheme != appScheme ||
        !link.contains('://') ||
        uri.host != 'connect' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasFragment) {
      throw invalid;
    }
    final Map<String, List<String>> params;
    try {
      params = uri.queryParametersAll;
    } on ArgumentError {
      throw invalid;
    } on FormatException {
      throw invalid;
    }
    final values = params['uri'];
    if (params.length != 1 || values == null || values.length != 1) {
      throw invalid;
    }
    final carried = values.single;
    if (!carried.toLowerCase().startsWith('nostrconnect://')) throw invalid;
    return carried;
  }

  /// Parses a client's nostrconnect:// URI. Its relays must be `wss://`, or
  /// `ws://` too when [allowInsecureRelays] (debug and profile builds, for
  /// local test relays), and at most [maxNostrconnectRelays]: the URI can come
  /// from a link any page opens (#31).
  static Nip46NostrconnectToken parseNostrconnect(
    String uri, {
    bool allowInsecureRelays = !kReleaseMode,
  }) {
    final parsed = _parseUri(uri, 'nostrconnect');
    final clientPubkey = parsed.host;
    _validateHex64(clientPubkey, 'nostrconnect client pubkey');

    final queryParams = parsed.queryParametersAll;
    final relays = _extractRelays(queryParams).toSet().toList();
    if (relays.isEmpty) {
      throw const Nip46TokenParseException(
        'nostrconnect:// token must include at least one relay',
      );
    }
    if (relays.length > maxNostrconnectRelays) {
      throw const Nip46TokenParseException(
        'nostrconnect:// token names too many relays',
      );
    }
    for (final relay in relays) {
      final relayUri = Uri.tryParse(relay);
      final scheme = relayUri?.scheme;
      final allowed =
          scheme == 'wss' || (allowInsecureRelays && scheme == 'ws');
      if (relayUri == null || !allowed || relayUri.host.isEmpty) {
        throw const Nip46TokenParseException(
          'nostrconnect:// relays must be wss:// URLs',
        );
      }
    }

    final secret = _requireParam(queryParams, 'secret', 'nostrconnect');
    final perms = _optionalParam(queryParams, 'perms');
    final name = _optionalParam(queryParams, 'name');
    final url = _optionalParam(queryParams, 'url');
    final image = _optionalParam(queryParams, 'image');

    return Nip46NostrconnectToken(
      clientPubkey: clientPubkey,
      relays: relays,
      secret: secret,
      perms: perms,
      name: name,
      url: url,
      image: image,
    );
  }

  static Nip46BunkerToken parseBunker(String uri) {
    final parsed = _parseUri(uri, 'bunker');
    final remoteSignerPubkey = parsed.host;
    _validateHex64(remoteSignerPubkey, 'bunker remote signer pubkey');

    final queryParams = parsed.queryParametersAll;
    final relays = _extractRelays(queryParams);
    if (relays.isEmpty) {
      throw const Nip46TokenParseException(
        'bunker:// token must include at least one relay',
      );
    }

    final secret = _requireParam(queryParams, 'secret', 'bunker');

    return Nip46BunkerToken(
      remoteSignerPubkey: remoteSignerPubkey,
      relays: relays,
      secret: secret,
    );
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  static Uri _parseUri(String uri, String expectedScheme) {
    Uri parsed;
    try {
      parsed = Uri.parse(uri);
    } catch (_) {
      throw Nip46TokenParseException('Invalid URI: $uri');
    }
    if (parsed.scheme != expectedScheme) {
      throw Nip46TokenParseException(
        'Expected $expectedScheme:// URI, got ${parsed.scheme}://',
      );
    }
    return parsed;
  }

  static List<String> _extractRelays(Map<String, List<String>> params) {
    final raw = params['relay'] ?? [];
    return raw.map((r) => r.trim()).where((r) => r.isNotEmpty).toList();
  }

  static String _requireParam(
    Map<String, List<String>> params,
    String key,
    String context,
  ) {
    final values = params[key] ?? [];
    final v = values.firstOrNull?.trim() ?? '';
    if (v.isEmpty) {
      throw Nip46TokenParseException(
        '$context token is missing required parameter: $key',
      );
    }
    return v;
  }

  static String? _optionalParam(Map<String, List<String>> params, String key) {
    final v = (params[key] ?? []).firstOrNull?.trim() ?? '';
    return v.isEmpty ? null : v;
  }

  static void _validateHex64(String value, String label) {
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value)) {
      throw Nip46TokenParseException('Invalid $label: $value');
    }
  }

  static String _hexSecret(Uint8List Function(int) randomBytes, int length) {
    final bytes = randomBytes(length);
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Uint8List _secureRandomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)),
    );
  }
}
