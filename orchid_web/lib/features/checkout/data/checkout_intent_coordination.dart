import 'checkout_intent_coordination_stub.dart'
    if (dart.library.html) 'checkout_intent_coordination_web.dart'
    as platform;

export 'checkout_intent_coordination_stub.dart'
    show CheckoutIntentCoordinationException;

Future<T> runCheckoutIntentExclusive<T>(
  String userId,
  Future<T> Function() action,
) => platform.runCheckoutIntentExclusive(userId, action);
