/// Utilities for normalizing Egyptian mobile numbers and detecting
/// wallet provider prefixes.
///
/// Egyptian mobile numbers have 11 digits:
/// * 010xxxxxxxx -> Vodafone
/// * 011xxxxxxxx -> e& (formerly Etisalat)
/// * 012xxxxxxxx -> Orange
/// * 015xxxxxxxx -> WE
///
/// Due to mobile number portability in Egypt, prefix detection serves as an
/// intelligent default suggestion, but the customer must always be allowed
/// to manually select their current provider.
class EgyptianPhoneUtils {
  const EgyptianPhoneUtils._();

  /// Known Egyptian mobile network prefixes and their default wallet providers.
  static const Map<String, String> prefixToProvider = {
    '010': 'Vodafone Cash',
    '011': 'e& money',
    '012': 'Orange Cash',
    '015': 'WE Pay',
  };

  /// Normalizes an Egyptian phone number from common input formats:
  /// * `01xxxxxxxxx` (11 digits)
  /// * `+201xxxxxxxxx` (13 characters) -> `01xxxxxxxxx`
  /// * `00201xxxxxxxxx` (14 characters) -> `01xxxxxxxxx`
  /// * `201xxxxxxxxx` (12 characters) -> `01xxxxxxxxx`
  ///
  /// Strips whitespace, hyphens, and parentheses. Returns `null` if the
  /// number does not match an 11-digit Egyptian mobile number.
  static String? normalize(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // Remove any formatting characters (spaces, hyphens, parentheses, dots).
    var digits = trimmed.replaceAll(RegExp(r'[\s\-\(\)\.]'), '');

    // Handle international prefixes.
    if (digits.startsWith('+20')) {
      digits = digits.substring(3);
      if (digits.startsWith('1')) {
        digits = '0$digits';
      }
    } else if (digits.startsWith('0020')) {
      digits = digits.substring(4);
      if (digits.startsWith('1')) {
        digits = '0$digits';
      }
    } else if (digits.startsWith('20') && digits.length == 12 && digits.startsWith('201')) {
      digits = '0${digits.substring(2)}';
    }

    // Must be exactly 11 digits and start with 010, 011, 012, or 015.
    if (digits.length != 11) return null;
    if (!RegExp(r'^01[0125]\d{8}$').hasMatch(digits)) return null;

    return digits;
  }

  /// Returns true if [raw] can be normalized to a valid Egyptian mobile number.
  static bool isValid(String? raw) => normalize(raw) != null;

  /// Returns the suggested wallet provider name based on the phone number's
  /// network prefix, or `null` if the prefix is unrecognized.
  static String? suggestProvider(String? raw) {
    final normalized = normalize(raw);
    if (normalized != null && normalized.length >= 3) {
      final prefix = normalized.substring(0, 3);
      return prefixToProvider[prefix];
    }

    // Also support partial prefix detection while typing (e.g. typing "010...").
    if (raw != null) {
      final clean = raw.replaceAll(RegExp(r'\D'), '');
      if (clean.startsWith('01') && clean.length >= 3) {
        final prefix = clean.substring(0, 3);
        return prefixToProvider[prefix];
      } else if (clean.startsWith('201') && clean.length >= 4) {
        final prefix = '0${clean.substring(2, 4)}';
        return prefixToProvider[prefix];
      }
    }

    return null;
  }

  /// Formats an 11-digit Egyptian number for display: `010 1234 5678`.
  static String formatDisplay(String raw) {
    final normalized = normalize(raw) ?? raw.replaceAll(RegExp(r'\D'), '');
    if (normalized.length == 11) {
      return '${normalized.substring(0, 3)} ${normalized.substring(3, 7)} ${normalized.substring(7, 11)}';
    }
    return raw;
  }
}
