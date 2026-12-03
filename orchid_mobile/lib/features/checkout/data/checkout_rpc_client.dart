import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/supabase_config.dart';

/// Sends a single RPC with an immutable Authorization header. This client has
/// an independent default HTTP client and never consults Supabase auth state.
class CheckoutRpcClient {
  CheckoutRpcClient({PostgrestClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? _createClient;

  final PostgrestClient Function() _clientFactory;

  static PostgrestClient _createClient() => PostgrestClient(
    '${OrchidSupabaseConfig.url}/rest/v1',
    headers: <String, String>{'apikey': OrchidSupabaseConfig.publishableKey},
    schema: 'public',
    retryEnabled: true,
    retryCount: 3,
    retryableStatusCodes: const <int>{503, 520},
  );

  Future<Object?> createOrder({
    required Session session,
    required String expectedOwnerId,
    required Map<String, dynamic> params,
  }) async {
    if (session.user.id != expectedOwnerId || session.accessToken.isEmpty) {
      throw const CheckoutRpcIdentityException();
    }
    final client = _clientFactory();
    // setAuth mutates this request-scoped PostgREST client's private headers.
    // The client is not shared with any later session and has no auth callback.
    client.setAuth(session.accessToken);
    try {
      return await client.rpc('create_order', params: params);
    } finally {
      await client.dispose();
    }
  }
}

class CheckoutRpcIdentityException implements Exception {
  const CheckoutRpcIdentityException();
}
