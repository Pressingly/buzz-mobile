import 'dart:convert';

import 'package:buzz/shared/hosted/browser_auth.dart';
import 'package:buzz/shared/hosted/builderlab_build.dart';
import 'package:buzz/shared/hosted/hosted_environment.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('cold-start callback restores PKCE and intent, consumes once', () async {
    late Uri login;
    final first = BrowserAuth(
      openBrowser: (uri) async {
        login = uri;
        return null;
      },
    );
    await first.start({
      'relay': 'wss://example.communities.buzz.xyz',
      'code': 'invite',
    });
    await first.dispose();
    final restored = BrowserAuth();
    final codes = <BrowserAuthCode>[];
    final failures = <BrowserAuthFailure>[];
    restored.codes.listen(codes.add);
    restored.failures.listen(failures.add);
    final callback = Uri.parse(BrowserAuth.callback).replace(
      queryParameters: {
        'state': login.queryParameters['state']!,
        'code': 'exchange-code',
      },
    );
    // A temporary backend failure must surface retry without losing the invite.
    await restored.receive(
      callback.replace(
        queryParameters: {
          'state': login.queryParameters['state']!,
          'error': 'temporarily_unavailable',
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(codes, isEmpty);
    expect(failures, [BrowserAuthFailure.restartLogin]);
    expect(await restored.retainedIntent(), containsPair('code', 'invite'));
    failures.clear();
    await restored.receive(callback);
    await restored.receive(callback);
    await Future<void>.delayed(Duration.zero);
    expect(codes, hasLength(1));
    expect(failures, isEmpty);
    expect(codes.single.intent['code'], 'invite');
    expect(
      login.queryParameters['code_challenge'],
      base64UrlEncode(
        sha256.convert(ascii.encode(codes.single.verifier)).bytes,
      ).replaceAll('=', ''),
    );
    expect(login.queryParameters['code_challenge_method'], 'S256');
    expect(login.origin, HostedEnvironment.origin.origin);
    expect(login.path, '/auth/native');
    expect(
      login.queryParametersAll.keys,
      unorderedEquals([
        'returnTo',
        'state',
        'code_challenge',
        'code_challenge_method',
      ]),
    );
    expect(login.queryParametersAll.values, everyElement(hasLength(1)));
    final stored = await const FlutterSecureStorage().readAll();
    expect(stored.keys, everyElement(contains(HostedEnvironment.origin.host)));
    expect(login.queryParameters['returnTo'], BrowserAuth.callback);
    expect(await restored.retainedIntent(), codes.single.intent);
    await restored.dispose();
  });

  test(
    'invalid state and destination never consume the valid pending login',
    () async {
      late Uri login;
      final auth = BrowserAuth(
        openBrowser: (uri) async {
          login = uri;
          return null;
        },
      );
      final codes = <BrowserAuthCode>[];
      final failures = <BrowserAuthFailure>[];
      auth.codes.listen(codes.add);
      auth.failures.listen(failures.add);
      await auth.start({'relay': 'wss://example.communities.buzz.xyz'});
      final state = login.queryParameters['state']!;
      for (final invalid in [
        '${BrowserAuth.callback}?code=x',
        '${BrowserAuth.callback}?state=wrong&code=x',
        '${BrowserAuth.callback}?state=$state&state=$state&code=x',
        '${BrowserAuth.callbackScheme}://auth/callback?state=$state&code=x',
        '${BrowserAuth.callback}/?state=$state&code=x',
        '${BrowserAuth.callback}?state=$state&code=x#fragment',
      ]) {
        await auth.receive(Uri.parse(invalid));
      }
      await Future<void>.delayed(Duration.zero);
      expect(codes, isEmpty);
      expect(failures, everyElement(BrowserAuthFailure.restartLogin));
      expect(failures, isEmpty);
      expect(await auth.retainedIntent(), isNotNull);
      await auth.receive(
        Uri.parse('${BrowserAuth.callback}?state=$state&code=good'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(codes.single.code, 'good');
      await auth.dispose();
    },
  );

  test('expiry and cancel preserve destination but prevent exchange', () async {
    var now = DateTime.utc(2026);
    late Uri login;
    final auth = BrowserAuth(
      now: () => now,
      openBrowser: (uri) async {
        login = uri;
        return null;
      },
    );
    final codes = <BrowserAuthCode>[];
    auth.codes.listen(codes.add);
    await auth.start({'relay': 'wss://example.communities.buzz.xyz'});
    now = now.add(const Duration(minutes: 11));
    await auth.receive(
      Uri.parse(
        '${BrowserAuth.callback}?state=${login.queryParameters['state']}&code=x',
      ),
    );
    await auth.cancel();
    now = now.subtract(const Duration(minutes: 11));
    await auth.receive(
      Uri.parse(
        '${BrowserAuth.callback}?state=${login.queryParameters['state']}&code=x',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(codes, isEmpty);
    expect(await auth.retainedIntent(), isNotNull);
    await auth.dispose();
  });
  test('old callback cannot fail a newer pending login', () async {
    final logins = <Uri>[];
    final auth = BrowserAuth(
      openBrowser: (uri) async {
        logins.add(uri);
        return null;
      },
    );
    final failures = <BrowserAuthFailure>[];
    final codes = <BrowserAuthCode>[];
    auth.failures.listen(failures.add);
    auth.codes.listen(codes.add);
    await auth.start({'target': 'old'});
    await auth.start({'target': 'new'});
    await auth.receive(
      Uri.parse(
        '${BrowserAuth.callback}?state=${logins.first.queryParameters['state']}&code=old',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(failures, isEmpty);
    expect(codes, isEmpty);
    await auth.receive(
      Uri.parse(
        '${BrowserAuth.callback}?state=${logins.last.queryParameters['state']}&code=new',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(codes.single.intent['target'], 'new');
    await auth.dispose();
  });

  test('platform sign-in carries the compiled callback scheme', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('buzz/browser_auth');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<List<BrowserAuthFailure>> signIn(BrowserAuth auth) async {
      addTearDown(auth.dispose);
      final failures = <BrowserAuthFailure>[];
      auth.failures.listen(failures.add);
      calls.clear();
      await auth.start({'relay': 'wss://example.communities.buzz.xyz'});
      await Future<void>.delayed(Duration.zero);
      return failures;
    }

    List<MethodCall> starts() =>
        calls.where((call) => call.method == 'start').toList();

    final failures = await signIn(BrowserAuth());
    if (BrowserAuth.isValidCallbackScheme(BrowserAuth.callbackScheme)) {
      final arguments = Map<String, Object?>.from(
        starts().single.arguments as Map,
      );
      expect(arguments['callbackScheme'], BrowserAuth.callbackScheme);
      expect(
        Uri.parse(arguments['url']! as String).queryParameters['returnTo'],
        BrowserAuth.callback,
      );
      expect(failures, isEmpty);

      // Only a private sign-in build keeps the browser's own session out.
      expect(arguments, isNot(contains('ephemeral')));
      BuilderlabBuild.debugPrivateSignInOverride = true;
      addTearDown(() => BuilderlabBuild.debugPrivateSignInOverride = null);
      await signIn(BrowserAuth());
      expect((starts().single.arguments as Map)['ephemeral'], 'true');
    } else {
      expect(starts(), isEmpty);
      expect(failures, [BrowserAuthFailure.unavailable]);
    }
    if (!const bool.hasEnvironment('BUZZ_AUTH_CALLBACK_SCHEME')) {
      expect(BrowserAuth.callback, 'xyz.block.buzz.mobile:/auth/callback');
    }

    // A misconfigured build never opens the browser.
    for (final scheme in ['', 'Com.Example.Chat']) {
      final misconfigured = await signIn(
        BrowserAuth(
          openBrowser: (uri) =>
              BrowserAuth.openPlatformBrowser(uri, scheme: scheme),
        ),
      );
      expect(starts(), isEmpty, reason: scheme);
      expect(misconfigured, [BrowserAuthFailure.unavailable], reason: scheme);
    }
  });

  test('callback scheme validation', () {
    for (final (scheme, valid) in [
      ('xyz.block.buzz.mobile', true),
      ('com.example.app', true),
      ('a+b-c.d', true),
      ('x', true),
      ('', false),
      ('Com.Example.App', false),
      ('1app', false),
      ('com.example:app', false),
      ('com/example', false),
      ('com example', false),
      ('com_example', false),
    ]) {
      expect(BrowserAuth.isValidCallbackScheme(scheme), valid, reason: scheme);
    }
  });
}
