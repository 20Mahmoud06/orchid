/// VM-only coordination used by Flutter unit tests. Browser builds select the
/// Web Locks implementation and never rely on this isolate-local guard.
class CheckoutIntentCoordinationException implements Exception {
  const CheckoutIntentCoordinationException([this.cause]);

  final Object? cause;
}

final Set<String> _activeUsers = <String>{};

Future<T> runCheckoutIntentExclusive<T>(
  String userId,
  Future<T> Function() action,
) async {
  if (!_activeUsers.add(userId)) {
    throw const CheckoutIntentCoordinationException();
  }
  try {
    return await action();
  } finally {
    _activeUsers.remove(userId);
  }
}
