import 'package:buzz/shared/hosted/builderlab_build.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const relays = 'communities.example.org';

  test('distribution, origin and relays are configured together', () {
    final none = BuilderlabBuild.parse(distribution: '', url: '', relays: '');
    expect(none.distribution, isNull);
    expect(none.origin, isNull);
    expect(none.relayDomains, isEmpty);

    final public = BuilderlabBuild.parse(
      distribution: 'public',
      url: 'https://id.example.org/',
      relays: ' Buzz.Example.org ,other.example.org.',
    );
    expect(public.distribution, BuilderlabDistribution.public);
    expect(public.origin, Uri.parse('https://id.example.org'));
    expect(public.relayDomains, ['buzz.example.org', 'other.example.org']);

    final internal = BuilderlabBuild.parse(
      distribution: 'internal',
      url: 'https://id.example.org',
      relays: 'Buzz.Example.org.',
    );
    expect(internal.distribution, BuilderlabDistribution.internal);
    expect(internal.relayDomains, ['buzz.example.org']);

    for (final (distribution, url, relays) in [
      ('public', 'https://id.example.org', ''),
      ('public', '', relays),
      ('', 'https://id.example.org', relays),
      ('enterprise', 'https://id.example.org', relays),
      ('public', 'http://id.example.org', relays),
      ('public', 'https://id.example.org/api', relays),
      ('public', 'https://id.example.org:8443', relays),
      ('public', 'https://id.example.org?x=1', relays),
      ('public', 'https://id.example.org', 'wss://$relays'),
      ('public', 'https://id.example.org', '*.example.org'),
      ('public', 'https://id.example.org', 'localhost'),
      ('internal', 'https://id.example.org', 'buzz.example.org,b.example.org'),
      ('internal', 'https://app.builderlab.xyz', 'buzz.example.org'),
    ]) {
      expect(
        () => BuilderlabBuild.parse(
          distribution: distribution,
          url: url,
          relays: relays,
        ),
        throwsStateError,
        reason: '$distribution $url $relays',
      );
    }
    expect(
      () => BuilderlabBuild.parse(
        distribution: '',
        url: '',
        relays: '',
        retired: ['BUZZ_ORGANIZATION_URL'],
      ),
      throwsStateError,
    );
  });

  test('relays match configured domains and subdomains, never suffixes', () {
    bool matches(String url) =>
        BuilderlabBuild.matchesRelay(Uri.parse(url), [relays]);
    for (final url in [
      'wss://$relays',
      'wss://team.$relays',
      'wss://TEAM.${relays.toUpperCase()}',
      'https://team.$relays/',
      'wss://team.$relays:443',
    ]) {
      expect(matches(url), isTrue, reason: url);
    }
    for (final url in [
      'wss://team.$relays.attacker.test',
      'wss://team.$relays.',
      'wss://not$relays',
      'wss://team.$relays:8443',
      'ws://team.$relays',
      'wss://user@team.$relays',
      'wss://team.$relays/path',
      'wss://team.$relays?account=other',
      'wss://team.$relays#fragment',
    ]) {
      expect(matches(url), isFalse, reason: url);
    }
  });

  test('BUZZ_KEY_EXPORT defaults on and turns off only with false', () {
    for (final (value, expected) in [
      ('', true),
      ('true', true),
      ('false', false),
    ]) {
      for (final distribution in ['', 'internal']) {
        final config = BuilderlabBuild.parse(
          distribution: distribution,
          url: distribution.isEmpty ? '' : 'https://id.example.org',
          relays: distribution.isEmpty ? '' : 'buzz.example.org',
          keyExport: value,
        );
        expect(config.keyExport, expected, reason: '$distribution "$value"');
      }
    }
    for (final value in ['off', '0', 'False', ' false', 'server']) {
      expect(
        () => BuilderlabBuild.parse(
          distribution: '',
          url: '',
          relays: '',
          keyExport: value,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'BUZZ_KEY_EXPORT must be true or false',
          ),
        ),
        reason: value,
      );
    }
  });

  test('BUZZ_PRIVATE_SIGN_IN defaults off and turns on only with true', () {
    for (final (value, expected) in [
      ('', false),
      ('false', false),
      ('true', true),
    ]) {
      for (final distribution in ['', 'internal']) {
        final config = BuilderlabBuild.parse(
          distribution: distribution,
          url: distribution.isEmpty ? '' : 'https://id.example.org',
          relays: distribution.isEmpty ? '' : 'buzz.example.org',
          privateSignIn: value,
        );
        expect(
          config.privateSignIn,
          expected,
          reason: '$distribution "$value"',
        );
      }
    }
    for (final value in ['on', '1', 'True', ' true']) {
      expect(
        () => BuilderlabBuild.parse(
          distribution: '',
          url: '',
          relays: '',
          privateSignIn: value,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'BUZZ_PRIVATE_SIGN_IN must be true or false',
          ),
        ),
        reason: value,
      );
    }
  });

  test('BUZZ_REMOTE_AGENTS defaults on and turns off only with false', () {
    for (final (value, expected) in [
      ('', true),
      ('true', true),
      ('false', false),
    ]) {
      for (final distribution in ['', 'public']) {
        final config = BuilderlabBuild.parse(
          distribution: distribution,
          url: distribution.isEmpty ? '' : 'https://id.example.org',
          relays: distribution.isEmpty ? '' : relays,
          remoteAgents: value,
        );
        expect(config.remoteAgents, expected, reason: '$distribution "$value"');
      }
    }
    for (final value in ['off', '0', 'False', ' false', 'no']) {
      expect(
        () => BuilderlabBuild.parse(
          distribution: '',
          url: '',
          relays: '',
          remoteAgents: value,
        ),
        throwsStateError,
        reason: value,
      );
    }
  });
}
