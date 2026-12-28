import 'package:buzz/features/age_gate/age_restriction_page.dart';
import 'package:buzz/shared/brand/app_name.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Also runs with a distributor's `--dart-define=BUZZ_APP_NAME=…`.
void main() {
  testWidgets('shows the 18+ restriction without a bypass', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AgeRestrictionPage()));

    expect(find.text('$appName is for people 18 and older'), findsOneWidget);
    expect(
      find.text(
        "You must be 18 or older to use $appName under $appName's Terms.",
      ),
      findsOneWidget,
    );
    if (appName != 'Buzz') {
      expect(find.textContaining('Buzz'), findsNothing);
    }
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
  });
}
