import 'dart:typed_data';

import 'package:symudol/features/nip46/data/nip46_token_codec.dart';
import 'package:symudol/features/nip46/domain/nip46_connection_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const validPubkey =
      'a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1';

  group('generateBunkerToken', () {
    test('includes pubkey, relays, and hex secret', () {
      final token = Nip46TokenCodec.generateBunkerToken(
        remoteSignerPubkey: validPubkey,
        relays: ['wss://relay.example.com'],
        randomBytes: (n) => Uint8List(n)..fillRange(0, n, 0xab),
      );
      expect(token.remoteSignerPubkey, validPubkey);
      expect(token.relays, ['wss://relay.example.com']);
      expect(token.secret.length, 64); // 32 bytes → 64 hex chars
      expect(RegExp(r'^[0-9a-f]+$').hasMatch(token.secret), isTrue);
    });

    test('toUri includes all relay params', () {
      final token = Nip46TokenCodec.generateBunkerToken(
        remoteSignerPubkey: validPubkey,
        relays: ['wss://r1.example.com', 'wss://r2.example.com'],
        randomBytes: (n) => Uint8List(n)..fillRange(0, n, 0x01),
      );
      final uri = token.toUri();
      expect(uri, startsWith('bunker://$validPubkey?'));
      expect(uri, contains('relay='));
      expect(uri, contains(Uri.encodeComponent('wss://r1.example.com')));
      expect(uri, contains(Uri.encodeComponent('wss://r2.example.com')));
      expect(uri, contains('secret='));
    });

    test('throws when no relays supplied', () {
      expect(
        () => Nip46TokenCodec.generateBunkerToken(
          remoteSignerPubkey: validPubkey,
          relays: [],
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });
  });

  group('parseNostrconnect', () {
    String buildNostrconnect({
      String? pubkey,
      List<String> relays = const ['wss://relay.example.com'],
      String secret = 'mysecret',
      String? perms,
      String? name,
    }) {
      final p = pubkey ?? validPubkey;
      var uri = 'nostrconnect://$p?secret=$secret';
      for (final r in relays) {
        uri += '&relay=${Uri.encodeComponent(r)}';
      }
      if (perms != null) uri += '&perms=${Uri.encodeComponent(perms)}';
      if (name != null) uri += '&name=${Uri.encodeComponent(name)}';
      return uri;
    }

    test('parses the URI rust-nostr clients such as Nodyn show', () {
      // Unescaped JSON metadata and relays, as nostr 0.45 writes them.
      final token = Nip46TokenCodec.parseNostrconnect(
        'nostrconnect://$validPubkey?metadata={"name":"Nodyn"}'
        '&relay=wss://relay.example.com&relay=wss://relay2.example.com'
        '&secret=abc',
      );

      expect(token.clientPubkey, validPubkey);
      expect(token.relays, [
        'wss://relay.example.com',
        'wss://relay2.example.com',
      ]);
      expect(token.secret, 'abc');
    });

    test('parses valid nostrconnect URI', () {
      final token = Nip46TokenCodec.parseNostrconnect(buildNostrconnect());
      expect(token.clientPubkey, validPubkey);
      expect(token.relays, ['wss://relay.example.com']);
      expect(token.secret, 'mysecret');
    });

    test('handles multiple relay params', () {
      final token = Nip46TokenCodec.parseNostrconnect(
        buildNostrconnect(
          relays: ['wss://r1.example.com', 'wss://r2.example.com'],
        ),
      );
      expect(token.relays, hasLength(2));
      expect(token.relays, contains('wss://r1.example.com'));
      expect(token.relays, contains('wss://r2.example.com'));
    });

    test('parses optional metadata', () {
      final token = Nip46TokenCodec.parseNostrconnect(
        buildNostrconnect(perms: 'sign_event', name: 'Test App'),
      );
      expect(token.perms, 'sign_event');
      expect(token.name, 'Test App');
    });

    test('throws on missing secret', () {
      expect(
        () => Nip46TokenCodec.parseNostrconnect(
          'nostrconnect://$validPubkey?relay=${Uri.encodeComponent("wss://r.example.com")}',
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });

    test('throws on missing relay', () {
      expect(
        () => Nip46TokenCodec.parseNostrconnect(
          'nostrconnect://$validPubkey?secret=abc',
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });

    test('throws on invalid client pubkey', () {
      expect(
        () => Nip46TokenCodec.parseNostrconnect(
          'nostrconnect://notahex?secret=abc&relay=${Uri.encodeComponent("wss://r.example.com")}',
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });

    group('relays (#31)', () {
      test('accepts wss://, and ws:// outside release builds', () {
        final token = Nip46TokenCodec.parseNostrconnect(
          buildNostrconnect(relays: ['wss://a.example.com', 'ws://10.0.2.2:10547']),
        );
        expect(token.relays, ['wss://a.example.com', 'ws://10.0.2.2:10547']);
      });

      test('refuses ws:// when insecure relays are not allowed', () {
        expect(
          () => Nip46TokenCodec.parseNostrconnect(
            buildNostrconnect(relays: ['ws://relay.example.com']),
            allowInsecureRelays: false,
          ),
          throwsA(isA<Nip46TokenParseException>()),
        );
      });

      test('refuses relays that are not WebSocket URLs', () {
        for (final relay in [
          'https://relay.example.com',
          'javascript:alert(1)',
          'relay.example.com',
          'wss://',
        ]) {
          expect(
            () => Nip46TokenCodec.parseNostrconnect(
              buildNostrconnect(relays: [relay]),
            ),
            throwsA(isA<Nip46TokenParseException>()),
            reason: relay,
          );
        }
      });

      test('refuses more than the maximum, after dropping repeats', () {
        final many = [
          for (var i = 0; i <= Nip46TokenCodec.maxNostrconnectRelays; i++)
            'wss://r$i.example.com',
        ];
        expect(
          () => Nip46TokenCodec.parseNostrconnect(
            buildNostrconnect(relays: many),
          ),
          throwsA(isA<Nip46TokenParseException>()),
        );

        final repeated = Nip46TokenCodec.parseNostrconnect(
          buildNostrconnect(
            relays: List.filled(20, 'wss://same.example.com'),
          ),
        );
        expect(repeated.relays, ['wss://same.example.com']);
      });
    });

    test('throws on wrong scheme', () {
      expect(
        () => Nip46TokenCodec.parseNostrconnect(
          'bunker://$validPubkey?secret=abc',
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });
  });

  group('parseBunker', () {
    test('parses valid bunker URI', () {
      final uri =
          'bunker://$validPubkey?relay=${Uri.encodeComponent("wss://relay.example.com")}&secret=mysecret';
      final token = Nip46TokenCodec.parseBunker(uri);
      expect(token.remoteSignerPubkey, validPubkey);
      expect(token.relays, ['wss://relay.example.com']);
      expect(token.secret, 'mysecret');
    });

    test('throws on invalid remote signer pubkey', () {
      expect(
        () => Nip46TokenCodec.parseBunker(
          'bunker://notvalid?relay=${Uri.encodeComponent("wss://r.example.com")}&secret=x',
        ),
        throwsA(isA<Nip46TokenParseException>()),
      );
    });
  });

  group('linkToNostrconnect (#55)', () {
    const params = 'relay=wss%3A%2F%2Frelay.example.com&secret=s1&name=Client';

    test(
      'turns the Universal Link into the nostrconnect:// URI it carries',
      () {
        final uri = Nip46TokenCodec.linkToNostrconnect(
          'https://diogel.io/connect/$validPubkey#$params',
        );

        expect(uri, 'nostrconnect://$validPubkey?$params');
        final token = Nip46TokenCodec.parseNostrconnect(uri);
        expect(token.clientPubkey, validPubkey);
        expect(token.relays, ['wss://relay.example.com']);
        expect(token.secret, 's1');
      },
    );

    test('accepts the host in any case, as iOS does', () {
      expect(
        Nip46TokenCodec.linkToNostrconnect(
          'https://DIOGEL.IO/connect/$validPubkey#$params',
        ),
        'nostrconnect://$validPubkey?$params',
      );
    });

    test('returns a nostrconnect: link unchanged', () {
      const link = 'nostrconnect://$validPubkey?$params';
      expect(Nip46TokenCodec.linkToNostrconnect(link), link);
    });

    for (final (name, link) in [
      ('no fragment', 'https://diogel.io/connect/$validPubkey'),
      ('an empty fragment', 'https://diogel.io/connect/$validPubkey#'),
      (
        'a query string, which would reach the website',
        'https://diogel.io/connect/$validPubkey?secret=s1#$params',
      ),
      ('another host', 'https://evil.example/connect/$validPubkey#$params'),
      ('a subdomain', 'https://www.diogel.io/connect/$validPubkey#$params'),
      ('a port', 'https://diogel.io:8443/connect/$validPubkey#$params'),
      (
        'the default port',
        'https://diogel.io:443/connect/$validPubkey#$params',
      ),
      ('a user', 'https://user@diogel.io/connect/$validPubkey#$params'),
      ('an upper-case path', 'https://diogel.io/CONNECT/$validPubkey#$params'),
      (
        'a percent-encoded pubkey',
        'https://diogel.io/connect/%61${validPubkey.substring(1)}#$params',
      ),
      ('http', 'http://diogel.io/connect/$validPubkey#$params'),
      ('another path', 'https://diogel.io/pair/$validPubkey#$params'),
      ('no pubkey', 'https://diogel.io/connect/#$params'),
      ('a longer path', 'https://diogel.io/connect/$validPubkey/x#$params'),
      ('no authority', 'https:diogel.io/connect/$validPubkey#$params'),
      ('a single character', 'x'),
      ('a bunker link', 'bunker://$validPubkey?relay=wss%3A%2F%2Fr&secret=s'),
    ]) {
      test('refuses a link with $name', () {
        expect(
          () => Nip46TokenCodec.linkToNostrconnect(link),
          throwsA(isA<Nip46TokenParseException>()),
        );
      });
    }
  });

  group('linkToNostrconnect, symudol:// (#190)', () {
    const nostrconnect =
        'nostrconnect://$validPubkey?relay=wss%3A%2F%2Frelay.example.com&secret=s1&name=Client';
    final encoded = Uri.encodeComponent(nostrconnect);

    test('turns symudol://connect into the nostrconnect:// URI it carries', () {
      final uri = Nip46TokenCodec.linkToNostrconnect(
        'symudol://connect?uri=$encoded',
      );

      expect(uri, nostrconnect);
      final token = Nip46TokenCodec.parseNostrconnect(uri);
      expect(token.clientPubkey, validPubkey);
      expect(token.relays, ['wss://relay.example.com']);
      expect(token.secret, 's1');
    });

    test('accepts a trailing slash and any case in the scheme and host', () {
      for (final link in [
        'symudol://connect/?uri=$encoded',
        'SYMUDOL://CONNECT?uri=$encoded',
      ]) {
        expect(Nip46TokenCodec.linkToNostrconnect(link), nostrconnect);
      }
    });

    for (final (name, link) in [
      ('no query', 'symudol://connect'),
      ('the bare scheme', 'symudol://'),
      ('another host', 'symudol://pair?uri=$encoded'),
      ('a path', 'symudol://connect/x?uri=$encoded'),
      ('a port', 'symudol://connect:1?uri=$encoded'),
      ('a user', 'symudol://user@connect?uri=$encoded'),
      ('no authority', 'symudol:connect?uri=$encoded'),
      ('a fragment', 'symudol://connect?uri=$encoded#x'),
      ('an empty uri', 'symudol://connect?uri='),
      ('no uri', 'symudol://connect?url=$encoded'),
      ('two uri values', 'symudol://connect?uri=$encoded&uri=$encoded'),
      ('another parameter', 'symudol://connect?uri=$encoded&secret=s1'),
      (
        'an unencoded uri, whose parameters split off',
        'symudol://connect?uri=$nostrconnect',
      ),
      (
        'a bunker uri',
        'symudol://connect?uri=${Uri.encodeComponent('bunker://$validPubkey?relay=wss%3A%2F%2Fr&secret=s')}',
      ),
      (
        'a nested symudol uri',
        'symudol://connect?uri=${Uri.encodeComponent('symudol://connect?uri=$encoded')}',
      ),
      (
        'a Universal Link uri',
        'symudol://connect?uri=${Uri.encodeComponent('https://diogel.io/connect/$validPubkey#secret=s1')}',
      ),
      ('a malformed escape', 'symudol://connect?uri=%zz'),
    ]) {
      test('refuses a link with $name', () {
        expect(
          () => Nip46TokenCodec.linkToNostrconnect(link),
          throwsA(isA<Nip46TokenParseException>()),
        );
      });
    }
  });
}
