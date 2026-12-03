import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/shared/widgets/owned_loading_dialog.dart';

void main() {
  testWidgets('dismiss removes only the loading route it created', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    OwnedLoadingDialog? loading;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => loading = OwnedLoadingDialog.show(context),
              child: const Text('show loading'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('show loading'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('unrelated route')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    loading!.dismiss();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('unrelated route'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
