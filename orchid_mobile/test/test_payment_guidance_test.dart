import 'package:ORCHID/shared/widgets/test_payment_guidance.dart';
import 'package:ORCHID/features/order/view/widgets/order_history_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('card guidance shows test details and copies unspaced number', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tester.pumpWidget(
      _app(const TestPaymentGuidance(kind: TestPaymentKind.card)),
    );
    expect(find.text('TEST MODE'), findsOneWidget);
    expect(find.text('TEST CARD DETAILS'), findsOneWidget);
    expect(find.text('5123 4500 0000 0008'), findsOneWidget);
    expect(
      find.text('Expiry  01/39     CVV  123     Name  TEST ACCOUNT'),
      findsOneWidget,
    );
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, '5123450000000008');
    expect(find.text('Copied to clipboard'), findsOneWidget);
  });

  testWidgets('wallet guidance shows and copies the exact test number', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tester.pumpWidget(
      _app(const TestPaymentGuidance(kind: TestPaymentKind.wallet)),
    );
    expect(find.text('TEST WALLET NUMBER'), findsOneWidget);
    expect(
      find.text('Use this test number on the Kashier payment page.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, '01001001001');
    expect(find.text('Copied to clipboard'), findsOneWidget);
  });

  testWidgets('completed-order history dialog uses the concise Remove label', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showCancelOrderDialog(context, isCompleted: true),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Are you sure you want to remove this order from your history?',
      ),
      findsOneWidget,
    );
    expect(find.text('KEEP'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    expect(find.text('REMOVE FROM HISTORY'), findsNothing);
  });
}

Widget _app(Widget child) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (context, _) => MaterialApp(home: Scaffold(body: child)),
);
