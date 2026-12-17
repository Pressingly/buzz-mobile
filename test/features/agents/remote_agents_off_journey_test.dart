import 'dart:async';

import 'package:buzz/features/agents/agents_page.dart';
import 'package:buzz/features/agents/create_agent_page.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/deep_link_dispatcher.dart';
import 'package:buzz/main.dart';
import 'package:buzz/shared/deeplink/pending_deep_link_provider.dart';
import 'package:buzz/shared/hosted/builderlab_build.dart';
import 'package:buzz/shared/hosted/hosted_environment.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/hosted/organization_environment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agents_harness.dart';

class _NoChannels extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() async => const [];
}

void main() {
  testWidgets(
    'with remote agents off, Agents lists desktop agents and never calls the registry',
    (tester) async {
      BuilderlabBuild.debugRemoteAgentsOverride = false;
      addTearDown(() => BuilderlabBuild.debugRemoteAgentsOverride = null);
      final organization = OrganizationEnvironment.enabled;
      final h = await AgentsHarness.create(
        relayUrl: organization
            ? 'wss://${OrganizationEnvironment.relayHosts.first}'
            : null,
      );
      final links = StreamController<Uri>();
      PendingDeepLinkNotifier.debugUriStreamOverride = links.stream;
      addTearDown(() async {
        PendingDeepLinkNotifier.debugUriStreamOverride = null;
        await links.close();
      });
      Iterable<String> beekeeper() => h.registry.bodies.keys.where(
        (path) => path.startsWith('/v3/beekeeper/'),
      );
      void expectNoRemoteAgentUi() {
        expect(
          find.byKey(ValueKey(existingDesktopKeys.public)),
          findsOneWidget,
        );
        expect(find.byTooltip('Add agent'), findsNothing);
        expect(find.text('Reconnect to Builderlab'), findsNothing);
        expect(find.text('Remote'), findsNothing);
        expect(find.text('Could not load agents'), findsNothing);
        expect(beekeeper(), isEmpty);
      }

      Future<void> pullToRefresh() async {
        final before = h.controller.refreshes;
        await tester.fling(
          find.byType(CustomScrollView).first,
          const Offset(0, 400),
          1000,
        );
        await tester.pumpAndSettle();
        expect(h.controller.refreshes, greaterThan(before));
      }

      // Built after the override is set, so the root wiring sees it.
      await h.open(
        tester,
        directory: [existingDesktopKeys.public],
        overrides: [
          channelsProvider.overrideWith(_NoChannels.new),
          if (organization)
            organizationAccountProvider.overrideWithValue(h.registry),
          ...buildRootProviderScope(
            prefs: await SharedPreferences.getInstance(),
            child: const SizedBox(),
          ).overrides,
        ],
        home: DeepLinkDispatcher(
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAgents(context),
                child: const Text('Open Agents'),
              ),
            ),
          ),
        ),
      );

      // An agent-creation link is refused by the build, before Agents opens.
      links.add(Uri.parse('buzz://agent/new?card=av_card'));
      await tester.pumpAndSettle();
      expect(
        find.text('Agent creation is unavailable in this build.'),
        findsOneWidget,
      );
      expect(find.byType(CreateAgentPage), findsNothing);
      expect(find.byKey(ValueKey(existingDesktopKeys.public)), findsNothing);
      expect(beekeeper(), isEmpty);

      // Signed in to Builderlab, opening Agents shows only desktop agents.
      await tester.tap(find.text('Open Agents'));
      await tester.pumpAndSettle();
      expectNoRemoteAgentUi();

      // Pulling to refresh runs the refresh, which sends nothing.
      await pullToRefresh();
      expectNoRemoteAgentUi();

      // Signed out, Agents never asks to reconnect for remote agents.
      h.registry.signedIn = false;
      await tester.pumpAndSettle();
      await pullToRefresh();
      expectNoRemoteAgentUi();

      // Back on and signed in, the same harness lists the registry and offers
      // Add agent, so the assertions above can see a request when one is made.
      h.registry.signedIn = true;
      BuilderlabBuild.debugRemoteAgentsOverride = null;
      await h.controller.run(h.controller.refresh);
      await tester.pumpAndSettle();
      expect(beekeeper(), contains('/v3/beekeeper/list-agents'));
      expect(find.byTooltip('Add agent'), findsOneWidget);
    },
    skip: !(HostedEnvironment.enabled || OrganizationEnvironment.enabled),
  );
}
