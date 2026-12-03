import 'package:ORCHID/features/profile/view/screens/contact_us_screen.dart';
import 'package:ORCHID/features/profile/view/widgets/contact_section_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

void main() {
  setUp(() async => TestHarness.boot());
  tearDown(TestHarness.tearDown);

  testWidgets('Contact Us shows only the three requested contact rows', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        builder: (context, child) => MaterialApp(home: child),
        child: const ContactUsScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Call Us'), findsNothing);
    expect(find.text('+20 110 080 1388'), findsNothing);
    expect(find.text('Chat With Us'), findsOneWidget);
    expect(find.text('@Orchid'), findsOneWidget);
    expect(find.text('E-mail'), findsOneWidget);
    expect(find.text('orchidflowershop@gmail.com'), findsOneWidget);
    expect(find.text('Our Location'), findsOneWidget);
    expect(find.text('Egypt, Ismailia'), findsOneWidget);
    expect(find.byType(ContactSectionTile), findsNWidgets(3));
    expect(
      find.ancestor(of: find.text('@Orchid'), matching: find.byType(InkWell)),
      findsNothing,
    );
    expect(
      tester.getTopLeft(find.text('Chat With Us')).dy,
      lessThan(tester.getTopLeft(find.text('E-mail')).dy),
    );
    expect(
      tester.getTopLeft(find.text('E-mail')).dy,
      lessThan(tester.getTopLeft(find.text('Our Location')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('@Orchid is static and cannot trigger navigation', (
    tester,
  ) async {
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        builder: (context, child) => MaterialApp(home: child),
        child: const ContactUsScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('@Orchid'));
    await tester.tap(find.text('@Orchid'));
    await tester.pump();
    expect(find.text('@Orchid'), findsOneWidget);
    expect(find.byType(Navigator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
