/// A process-local guard for one checkout submission.
///
/// The lock is released in the caller's `finally` block, so a failed or
/// completed submission never prevents the customer from placing a later order.
class CheckoutSubmissionGuard {
  bool _inProgress = false;

  bool tryAcquire() {
    if (_inProgress) return false;
    _inProgress = true;
    return true;
  }

  void release() => _inProgress = false;
}
