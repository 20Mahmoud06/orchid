import '../../../core/router/app_routes.dart';

/// Interprets the browser URL a payment provider redirects the customer back
/// to, and turns it into the in-app payment-result route.
///
/// Kashier rejects a `merchantRedirect` that carries a URL fragment, so the
/// Orchid order id cannot ride in the Flutter Web hash route. It is sent as a
/// plain query value (`?order_id=<id>`) on the web origin instead, and Kashier
/// appends its own parameters to that URL (`paymentStatus`, `signature`,
/// `merchantOrderId`, `orderReference`, `transactionId`).
///
/// Some of Kashier's documented redirect URLs join those parameters with a
/// second `?` rather than `&`, which folds everything after our value into it,
/// so a value is truncated at the first `?` before it is validated.
///
/// Nothing here is payment proof: the result screen re-reads the authoritative
/// state from Supabase and the webhook does the actual settlement.
abstract class PaymentReturnLink {
  /// Query parameter carrying the Orchid order (or payment attempt) id.
  static const String orderIdParameter = 'order_id';

  /// Provider-owned parameters. Any of them means the browser just came back
  /// from the hosted payment page.
  static const List<String> _providerParameters = [
    'merchant_order_id',
    'paymentStatus',
    'signature',
    'merchantOrderId',
    'orderReference',
    'transactionId',
  ];

  static final RegExp _uuid = RegExp(
    r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
  );

  static final RegExp _safeIdentifier = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// True when [uri] carries a parameter only a payment redirect would add.
  static bool isPaymentReturn(Uri uri) {
    final parameters = _allParameters(uri);
    if (parameters.containsKey(orderIdParameter)) return true;
    return _providerParameters.any(parameters.containsKey);
  }

  /// The order reference carried by [uri], or `null` when there is none.
  static String? orderReferenceFrom(Uri uri) {
    final parameters = _allParameters(uri);
    const keys = [
      orderIdParameter,
      'merchant_order_id',
      'merchantOrderId',
      'orderReference',
    ];
    for (final key in keys) {
      final value = _normalise(parameters[key]);
      if (value != null) return value;
    }
    return null;
  }

  /// The named route to open for [uri], or `null` to keep normal startup
  /// routing. Only a signed-in customer can read their order state.
  static String? routeFor(Uri uri, {required bool signedIn}) {
    if (!signedIn || !isPaymentReturn(uri)) return null;
    final reference = orderReferenceFrom(uri);
    if (reference == null) return null;
    return '${AppRoutes.paymentResult}?$orderIdParameter=$reference';
  }

  static Map<String, String> _allParameters(Uri uri) {
    final parameters = <String, String>{...uri.queryParameters};
    if (uri.fragment.isNotEmpty) {
      final fragment = Uri.tryParse(uri.fragment);
      if (fragment != null) parameters.addAll(fragment.queryParameters);
    }
    return parameters;
  }

  static String? _normalise(String? raw) {
    if (raw == null) return null;
    var value = raw;
    final extraQuery = value.indexOf('?');
    if (extraQuery >= 0) value = value.substring(0, extraQuery);
    value = value.trim();
    if (value.isEmpty) return null;

    final uuid = _uuid.firstMatch(value);
    if (uuid != null) return uuid.group(0);
    if (!_safeIdentifier.hasMatch(value)) return null;
    return value;
  }
}
