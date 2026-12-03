import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'checkout_intent_coordination_stub.dart';

Future<T> runCheckoutIntentExclusive<T>(
  String userId,
  Future<T> Function() action,
) async {
  T? result;
  Object? failure;
  StackTrace? failureStack;
  Future<JSAny?> perform(JSAny? lockValue) async {
    final lock = lockValue == null ? null : lockValue as web.Lock;
    if (lock == null) {
      failure = const CheckoutIntentCoordinationException();
      return null;
    }
    try {
      result = await action();
    } catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    }
    return null;
  }
  JSPromise<JSAny?> callbackFunction(JSAny? lockValue) =>
      perform(lockValue).toJS;
  final callback = callbackFunction.toJS;

  try {
    await web.window.navigator.locks
        .request(
          'orchid-checkout-intent-$userId',
          web.LockOptions(mode: 'exclusive', ifAvailable: true),
          callback,
        )
        .toDart;
  } catch (error, stackTrace) {
    if (failure == null) {
      Error.throwWithStackTrace(
        CheckoutIntentCoordinationException(error),
        stackTrace,
      );
    }
  }
  if (failure != null) {
    Error.throwWithStackTrace(failure!, failureStack ?? StackTrace.current);
  }
  return result as T;
}
