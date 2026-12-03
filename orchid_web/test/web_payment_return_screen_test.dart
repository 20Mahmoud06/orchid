import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/auth/view/widgets/web/auth_brand_header.dart';
import 'package:ORCHID/features/payment/data/web_tab_close.dart';
import 'package:ORCHID/features/payment/view/screens/web_payment_return_screen.dart';
import 'package:ORCHID/shared/widgets/web_home_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

void main() {
  setUp(() async {
    await TestHarness.boot();
    WebHomeRouteObserver.instance.reset();
  });

  tearDown(() {
    webTabCloseOverride = null;
    WebHomeRouteObserver.instance.reset();
    TestHarness.tearDown();
  });

  group('WebPaymentReturnScreen', () {
    testWidgets(
      '1 & 2. displays exact copy and reuses AuthBrandHeader from Login',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: WebPaymentReturnScreen()),
        );
        await tester.pump();

        expect(find.byType(AuthBrandHeader), findsOneWidget);
        expect(find.text('Payment submitted'), findsOneWidget);
        expect(find.text('Your payment process has finished.'), findsOneWidget);
        expect(
          find.text(
            'You can close this tab and return to Orchid. Your order status will be updated automatically.',
          ),
          findsOneWidget,
        );
        expect(find.text('This tab will close in 5 seconds...'), findsOneWidget);
        expect(find.text('Close Tab'), findsOneWidget);
      },
    );

    testWidgets(
      '3. countdown starts at 5 seconds and triggers single close attempt without redirecting',
      (tester) async {
        var closeCalls = 0;
        webTabCloseOverride = () {
          closeCalls++;
          return true;
        };

        await tester.pumpWidget(
          MaterialApp(
            onGenerateRoute: AppRouter.generateRoute,
            home: const WebPaymentReturnScreen(),
          ),
        );
        await tester.pump();

        expect(find.text('This tab will close in 5 seconds...'), findsOneWidget);
        expect(closeCalls, 0);

        await tester.pump(const Duration(seconds: 1));
        expect(find.text('This tab will close in 4 seconds...'), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        expect(find.text('This tab will close in 1 seconds...'), findsOneWidget);
        expect(closeCalls, 0);

        await tester.pump(const Duration(seconds: 1));
        expect(closeCalls, 1);
        expect(find.text('Closing tab...'), findsOneWidget);
        expect(find.byType(WebPaymentReturnScreen), findsOneWidget);

        // No repeated close attempts after countdown finishes.
        await tester.pump(const Duration(seconds: 3));
        expect(closeCalls, 1);
      },
    );

    testWidgets(
      '4. manual Close Tab fallback calls closeCurrentBrowserTab and explains manual close when blocked',
      (tester) async {
        var closeCalls = 0;
        webTabCloseOverride = () {
          closeCalls++;
          return false;
        };

        await tester.pumpWidget(
          const MaterialApp(home: WebPaymentReturnScreen()),
        );
        await tester.pump();

        await tester.tap(find.text('Close Tab'));
        await tester.pump();

        expect(closeCalls, 1);
        expect(
          find.text(
            'Your browser blocked automatic closing. Please close this tab manually.',
          ),
          findsOneWidget,
        );
        expect(find.text('Close Tab'), findsOneWidget);
      },
    );

    testWidgets(
      '5, 6 & 7. Paymob and Kashier return URLs route to WebPaymentReturnScreen without trusting query params',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('ANCHOR'))),
        );
        final context = tester.element(find.text('ANCHOR'));

        final paymobRoute = AppRouter.generateRoute(
          const RouteSettings(
            name: '/#/payment-return?order_id=ord-1&success=true&txn_response_code=APPROVED',
          ),
        ) as MaterialPageRoute;
        expect(paymobRoute.builder(context), isA<WebPaymentReturnScreen>());

        final kashierRoute = AppRouter.generateRoute(
          const RouteSettings(
            name: '/#/payment-return?order_id=ord-2&paymentStatus=SUCCESS&signature=abc',
          ),
        ) as MaterialPageRoute;
        expect(kashierRoute.builder(context), isA<WebPaymentReturnScreen>());
      },
    );

    testWidgets(
      'hides floating WebHomeButton on paymentReturn route',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [WebHomeRouteObserver.instance],
            onGenerateRoute: AppRouter.generateRoute,
            initialRoute: '${AppRoutes.paymentReturn}?order_id=ord-1&success=true',
            builder: (_, child) => WebHomeButtonLayer(child: child!),
          ),
        );
        await tester.pump();

        expect(find.byType(WebPaymentReturnScreen), findsOneWidget);
        expect(find.byType(WebHomeButton), findsNothing);
      },
    );
  });
}
