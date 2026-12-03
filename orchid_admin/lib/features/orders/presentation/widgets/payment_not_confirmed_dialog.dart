import 'package:flutter/material.dart';

import '../../../../core/theme/app_text_styles.dart';

/// Copy for the refusal raised when an Admin tries to accept or fulfill an
/// online order whose payment is not settled and verified.
const String paymentNotConfirmedTitle = 'Payment Not Confirmed';
const String paymentNotConfirmedBody =
    "This order cannot be accepted until the customer's online payment has "
    'been successfully confirmed.';

/// True for the database refusal raised by
/// `enforce_admin_fulfillment_eligibility` (SQLSTATE 42501) and for the
/// repository's own pre-check, so both surface the same friendly dialog
/// instead of a generic error snackbar.
bool isPaymentNotConfirmedError(Object? error) {
  if (error == null) return false;
  return error
      .toString()
      .toLowerCase()
      .contains('online payment is not settled and verified');
}

/// Explains why an unverified online order cannot be processed yet.
///
/// Cancel/COD flows are unaffected: this is only shown for the eligibility
/// refusal, never for generic failures.
Future<void> showPaymentNotConfirmedDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text(paymentNotConfirmedTitle),
      content: Text(
        paymentNotConfirmedBody,
        style: AppTextStyles.bodySecondary,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
