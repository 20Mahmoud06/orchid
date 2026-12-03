import 'dart:async';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_actions.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/pending_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ionicons/ionicons.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../checkout/cubit/checkout_cubit.dart';
import '../../../order/cubit/orders_cubit.dart';
import '../../cubit/paymob_payment_cubit.dart';
import '../../cubit/paymob_payment_state.dart';
import '../../data/paymob_checkout_launcher.dart';
import '../../data/wallet_payment_tab.dart';
import '../../models/paymob_payment.dart';

/// Web card-payment status page. It polls the backend and never trusts the
/// Paymob browser redirect. Wide screens use a two-column-style centered card;
/// narrow screens keep the Orchid mobile presentation.
class PaymentPendingScreen extends StatefulWidget {
  const PaymentPendingScreen({
    super.key,
    required this.args,
    this.cubit,
    this.ownerIsActive,
  });

  final PaymentPendingArgs args;
  final PaymobPaymentCubit? cubit;
  final bool Function()? ownerIsActive;

  @override
  State<PaymentPendingScreen> createState() => _PaymentPendingScreenState();
}

class _PaymentPendingScreenState extends State<PaymentPendingScreen>
    with WidgetsBindingObserver {
  late final PaymobPaymentCubit _boundCubit;
  late final String? _screenOwnerId;
  bool _ownsBoundCubit = false;
  bool _ownerChanged = false;
  StreamSubscription<AuthState>? _authSubscription;
  PaymobPaymentCubit get _cubit => _boundCubit;

  Timer? _pollTimer;
  DateTime? _pollDeadline;
  bool _checking = false;
  bool _starting = false;
  bool _navigated = false;
  bool _timedOut = false;
  bool _missingConfirmedOrderCode = false;
  WalletPaymentTab? _walletPaymentTab;

  /// A wallet session is ready but the hosted page has not been opened yet.
  /// On web it must be opened from a tap (see [hostedCheckoutNeedsUserGesture]).
  bool _awaitingWalletLaunch = false;

  bool get _isWallet => widget.args.paymentMethod == 'wallet';

  String get _paymentTitle => _isWallet ? 'Wallet Payment' : 'Card Payment';

  @override
  void initState() {
    super.initState();
    _walletPaymentTab = widget.args.walletPaymentTab;
    WidgetsBinding.instance.addObserver(this);
    _screenOwnerId =
        widget.args.ownerId ?? Supabase.instance.client.auth.currentUser?.id;
    if (widget.ownerIsActive == null) {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange
          .listen((event) {
            if (event.session?.user.id == _screenOwnerId) return;
            _ownerChanged = true;
            _stopPolling();
            if (mounted) setState(() {});
          });
    }
    if (widget.cubit != null) {
      _boundCubit = widget.cubit!;
    } else {
      _ownsBoundCubit = true;
      _boundCubit = PaymobPaymentCubit(
        ownerId: _screenOwnerId ?? '__signed_out__',
        scopedOrderId: widget.args.orderId,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _walletPaymentTab?.close();
    _walletPaymentTab = null;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_authSubscription?.cancel());
    if (_ownsBoundCubit) {
      unawaited(_boundCubit.close());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Fires when the customer returns to the Orchid tab/window.
    if (state == AppLifecycleState.resumed) {
      _checkNow();
    }
  }

  /// Checks the server before starting anything. This covers a page reload,
  /// browser return and the Resume Payment action in order history: an
  /// already-paid order goes to confirmation, and a quarantined Paymob outcome
  /// never opens a second chargeable checkout.
  Future<void> _bootstrap() async {
    if (_starting || _navigated) return;
    if (!_checkoutOwnerStillActive) return;
    setState(() {
      _starting = true;
      _timedOut = false;
    });

    await _cubit.refresh(widget.args.orderId);
    if (!mounted || _navigated || !_checkoutOwnerStillActive) return;

    final snapshot = _cubit.state.snapshot;
    setState(() => _starting = false);

    final startsNewAttempt =
        snapshot != null &&
        !widget.args.recoveredOrder &&
        ((_isWallet &&
                !snapshot.isUnknown &&
                snapshot.isPending &&
                snapshot.latestAttemptProvider != 'paymob') ||
            (widget.args.autoStart &&
                (snapshot.isUnknown ||
                    snapshot.isTerminalUnpaid ||
                    snapshot.canSwitchPaymentMethod)));
    if (!startsNewAttempt) _closeWalletPaymentTab();
    if (snapshot != null && !startsNewAttempt) await _acknowledgeReceipt();
    if (!mounted || !_checkoutOwnerStillActive) return;

    if (snapshot == null) {
      _stopPolling();
      return;
    }

    if (_cubit.state.phase == PaymobPaymentPhase.confirmed || snapshot.isPaid) {
      _goToConfirmation();
      return;
    }

    if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
        snapshot.isQuarantined ||
        snapshot.needsReview) {
      _beginPolling();
      return;
    }

    if (snapshot.isCanceled || snapshot.orderStatus == 'CANCELED') {
      _stopPolling();
      return;
    }

    // Existing active session: reuse attached session and begin polling without recreating.
    // Historical Paymob wallet attempts must remain status-only and not be treated as newly supported sessions.
    if (snapshot.isPending) {
      final isLegacyPaymobWallet =
          _isWallet && snapshot.latestAttemptProvider == 'paymob';

      // Kashier's checkout URL contains a short-lived provider session and is
      // deliberately never exposed to the browser, so a reloaded status page
      // cannot attach it locally. Ask the backend for it instead:
      // `begin_kashier_attempt` returns the live session, or verifies and
      // abandons an expired one before creating a fresh one. Without this the
      // page only polled and the wallet gateway never opened again.
      if (_isWallet && !isLegacyPaymobWallet && !widget.args.recoveredOrder) {
        await _start();
        return;
      }

      if (!isLegacyPaymobWallet &&
          snapshot.latestAttemptCheckoutUrl != null &&
          snapshot.latestAttemptCheckoutUrl!.isNotEmpty) {
        _cubit.attachExistingCheckout(
          PaymentCheckout(
            attemptId: '',
            orderId: widget.args.orderId,
            checkoutUrl: snapshot.latestAttemptCheckoutUrl!,
            amountCents: snapshot.amountCents ?? 0,
            currency: snapshot.currency ?? 'EGP',
            reused: true,
          ),
        );
      }
      _beginPolling();
      return;
    }

    // Only start a new checkout automatically when explicitly launched from
    // checkout or payment method selection (autoStart == true).
    if (widget.args.autoStart &&
        (snapshot.isUnknown ||
            snapshot.isTerminalUnpaid ||
            snapshot.canSwitchPaymentMethod)) {
      await _start();
      return;
    }

    _stopPolling();
  }

  Future<void> _start() async {
    if (_starting || _navigated || !_checkoutOwnerStillActive) {
      _closeWalletPaymentTab();
      return;
    }
    if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
        _cubit.state.snapshot?.isQuarantined == true ||
        _cubit.state.snapshot?.needsReview == true) {
      _closeWalletPaymentTab();
      return;
    }
    setState(() {
      _starting = true;
      _timedOut = false;
    });

    final checkout = await _cubit.start(
      widget.args.orderId,
      paymentMethod: widget.args.paymentMethod,
      walletPhone: widget.args.walletPhone,
    );
    if (!mounted || !_checkoutOwnerStillActive) {
      _walletPaymentTab?.close();
      _walletPaymentTab = null;
      return;
    }
    setState(() => _starting = false);
    if (checkout == null) {
      _closeWalletPaymentTab();
      return;
    }
    await _acknowledgeReceipt();
    if (!mounted || !_checkoutOwnerStillActive) {
      _closeWalletPaymentTab();
      return;
    }

    // The Wallet tab is opened synchronously from the customer's confirmation
    // click. Navigate that same tab only after Kashier supplies its trusted
    // checkout URL. Resumed flows without a prepared tab keep the explicit
    // Open Wallet fallback for browsers that block popups.
    if (_isWallet && hostedCheckoutNeedsUserGesture) {
      final tab = _walletPaymentTab;
      if (tab != null &&
          isTrustedKashierCheckoutUrl(checkout.checkoutUrl) &&
          tab.navigateTo(checkout.checkoutUrl)) {
        _walletPaymentTab = null;
        _beginPolling();
        return;
      }
      _closeWalletPaymentTab();
      setState(() => _awaitingWalletLaunch = true);
      return;
    }

    final opened = await _launch(checkout.checkoutUrl);
    if (!mounted) return;
    if (opened) {
      _beginPolling();
    }
  }

  void _closeWalletPaymentTab() {
    _walletPaymentTab?.close();
    _walletPaymentTab = null;
  }

  bool get _checkoutOwnerStillActive {
    if (_ownerChanged) return false;
    final injectedOwnerCheck = widget.ownerIsActive;
    if (injectedOwnerCheck != null) return injectedOwnerCheck();
    final ownerId = _screenOwnerId;
    return ownerId == null
        ? widget.cubit != null
        : Supabase.instance.client.auth.currentUser?.id == ownerId;
  }

  Future<void> _acknowledgeReceipt() async {
    final ownerId = _screenOwnerId;
    if (ownerId == null) return;
    await CheckoutCubit.instance.acknowledgeReceiptForOrder(
      ownerId: ownerId,
      orderId: widget.args.orderId,
    );
  }

  Future<bool> _launch(String checkoutUrl) async {
    final opened = await launchPaymobCheckout(checkoutUrl);
    if (!mounted || !_checkoutOwnerStillActive) return false;
    if (!opened) {
      _cubit.markLaunchFailed();
    } else if (_awaitingWalletLaunch) {
      setState(() => _awaitingWalletLaunch = false);
    }
    return opened;
  }

  Future<void> _reopen() async {
    if (!_checkoutOwnerStillActive) return;
    final checkout = _cubit.state.checkout;
    if (checkout == null) {
      if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
          _cubit.state.snapshot?.isQuarantined == true ||
          _cubit.state.snapshot?.needsReview == true) {
        return;
      }
      await _start();
      return;
    }
    final opened = await _launch(checkout.checkoutUrl);
    if (!mounted) return;
    if (opened) {
      _beginPolling();
    }
  }

  void _beginPolling() {
    _pollTimer?.cancel();
    _pollDeadline = DateTime.now().add(const Duration(minutes: 5));
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _checkNow());
    _checkNow();
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _checkNow() async {
    if (_checking || _navigated || _starting || !_checkoutOwnerStillActive)
      return;
    _checking = true;
    try {
      await _cubit.refresh(widget.args.orderId);
    } finally {
      _checking = false;
    }
    if (!mounted || !_checkoutOwnerStillActive) return;

    final phase = _cubit.state.phase;
    if (phase == PaymobPaymentPhase.confirmed ||
        phase == PaymobPaymentPhase.failed) {
      _stopPolling();
      return;
    }

    final deadline = _pollDeadline;
    if (deadline != null &&
        DateTime.now().isAfter(deadline) &&
        phase == PaymobPaymentPhase.awaiting) {
      _stopPolling();
      if (!_timedOut) setState(() => _timedOut = true);
    }
  }

  void _goToConfirmation([PaymobPaymentState? state]) {
    if (!mounted || _navigated || !_checkoutOwnerStillActive) return;

    final targetState = state ?? _cubit.state;
    final snapshot = targetState.snapshot;
    final orderCode = snapshot?.orderCode?.trim();

    if (orderCode == null || orderCode.isEmpty) {
      // Do not navigate with a missing or empty order code.
      // Retain the existing pending/confirmed state safely and stop polling.
      _stopPolling();
      if (!_missingConfirmedOrderCode) {
        setState(() => _missingConfirmedOrderCode = true);
      }
      return;
    }

    _navigated = true;
    _stopPolling();

    final orderId = snapshot?.orderId ?? widget.args.orderId;
    CheckoutCubit.instance.restoreConfirmedOrder(
      orderId: orderId,
      orderCode: orderCode,
      ownerId: _screenOwnerId,
    );

    unawaited(OrdersCubit.instance.load(force: true));

    Navigator.of(context).pushNamedAndRemoveUntil(
      AppRoutes.confirm,
      (_) => false,
      arguments: orderCode,
    );
  }

  void _leave() {
    if (!mounted || !_checkoutOwnerStillActive) return;
    _navigated = true;
    _stopPolling();
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.mainNav, (_) => false);
  }

  void _handleBack() {
    if (!mounted || !_checkoutOwnerStillActive) return;
    if (widget.args.returnToPaymentSelection &&
        !_missingConfirmedOrderCode &&
        Navigator.of(context).canPop()) {
      _navigated = true;
      _stopPolling();
      Navigator.of(context).pop();
      return;
    }
    _leave();
  }

  void _goToOrderHistory() {
    if (!mounted || !_checkoutOwnerStillActive) return;
    _navigated = true;
    _stopPolling();
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.orderHistory, (_) => false);
  }

  Future<void> _retryFetchDetails() async {
    if (_checking || _navigated || _starting || !_checkoutOwnerStillActive)
      return;
    setState(() => _checking = true);
    try {
      await _cubit.refresh(widget.args.orderId, force: true);
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
    if (!mounted || _navigated || !_checkoutOwnerStillActive) return;
    final code = _cubit.state.snapshot?.orderCode?.trim();
    if (code != null && code.isNotEmpty) {
      _goToConfirmation(_cubit.state);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checkoutOwnerStillActive) {
      return const Scaffold(
        body: Center(
          child: Text('Account changed. Sign in again to continue.'),
        ),
      );
    }
    return BlocConsumer<PaymobPaymentCubit, PaymobPaymentState>(
      bloc: _cubit,
      listenWhen: (previous, current) => previous.phase != current.phase,
      listener: (context, state) {
        if (!_checkoutOwnerStillActive) return;
        if (state.isConfirmed) {
          _goToConfirmation(state);
        } else if (state.isFailed) {
          _stopPolling();
        }
      },
      builder: (context, state) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _handleBack();
          },
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 768;
              return Scaffold(
                backgroundColor: AppColors.background,
                body: SafeArea(
                  child: wide ? _buildWeb(state) : _buildMobile(state),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildMobile(PaymobPaymentState state) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
      child: Column(
        children: [
          CustomAppBar.orchid(title: _paymentTitle, onBackPressed: _handleBack),
          SizedBox(height: 20.h),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  SizedBox(height: 12.h),
                  _buildContent(state, wide: false),
                  SizedBox(height: 20.h),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeb(PaymobPaymentState state) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(40, 30, 40, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: _handleBack,
                    icon: const Icon(Ionicons.arrow_back_outline),
                  ),
                  const SizedBox(width: 8),
                  CustomText(
                    text: _paymentTitle,
                    fontFamily: AppFonts.goudyOldStyle,
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    textColor: AppColors.black,
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    child: _buildContent(state, wide: true),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent(PaymobPaymentState state, {required bool wide}) {
    if (_missingConfirmedOrderCode) {
      return _buildMissingOrderCodeRecovery(state, wide: wide);
    }
    return Column(
      children: [
        PendingPanel(
          state: state,
          orderCode: widget.args.displayCode,
          starting: _starting,
          timedOut: _timedOut,
          wide: wide,
          walletReadyToLaunch: _awaitingWalletLaunch,
        ),
        SizedBox(height: wide ? 26 : 26.h),
        PaymentPendingActions(
          state: state,
          wide: wide,
          starting: _starting,
          walletReadyToLaunch: _awaitingWalletLaunch,
          onCheckNow: _checkNow,
          onStart: _start,
          onReopen: _reopen,
          onLeave: _leave,
        ),
      ],
    );
  }

  Widget _buildMissingOrderCodeRecovery(
    PaymobPaymentState state, {
    required bool wide,
  }) {
    final amount = state.snapshot?.amountCents ?? state.checkout?.amountCents;

    final actionButtons = <Widget>[
      CustomButton(
        label: _checking ? 'CHECKING...' : 'RETRY DETAILS',
        isLoading: _checking,
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 16 : 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: wide ? 50 : 52.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 16.r),
        boxShadow: const [],
        onPressed: _checking ? null : _retryFetchDetails,
      ),
      CustomButton(
        label: 'VIEW MY ORDERS',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 15 : 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: wide ? 50 : 48.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 14.r),
        boxShadow: const [],
        onPressed: _goToOrderHistory,
      ),
      CustomButton(
        label: 'BACK TO HOME',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 15 : 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: wide ? 50 : 48.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 14.r),
        boxShadow: const [],
        onPressed: _leave,
      ),
    ];

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: wide ? 40 : 22.w,
            vertical: wide ? 40 : 28.h,
          ),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(wide ? 20 : 20.r),
            border: Border.all(color: AppColors.incrementButton, width: 1),
          ),
          child: Column(
            children: [
              Container(
                width: wide ? 64 : 64.r,
                height: wide ? 64 : 64.r,
                decoration: const BoxDecoration(
                  color: AppColors.textFieldPink,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Ionicons.checkmark_circle_outline,
                  size: wide ? 32 : 32.r,
                  color: AppColors.black,
                ),
              ),
              SizedBox(height: wide ? 18 : 18.h),
              CustomText(
                text: 'Payment Confirmed',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: wide ? 24 : 22.sp,
                fontWeight: FontWeight.w700,
                textColor: AppColors.black,
                textAlign: TextAlign.center,
              ),
              if (amount != null && amount > 0) ...[
                SizedBox(height: wide ? 6 : 6.h),
                CustomText(
                  text: 'EGP ${(amount / 100).toStringAsFixed(2)}',
                  fontFamily: AppFonts.inriaSerif,
                  fontSize: wide ? 14 : 14.sp,
                  textColor: AppColors.textPrimary,
                  textAlign: TextAlign.center,
                ),
              ],
              SizedBox(height: wide ? 14 : 14.h),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: wide ? 600 : double.infinity,
                ),
                child: CustomText(
                  text:
                      'Your payment was confirmed successfully, but the order '
                      'confirmation details could not be loaded yet. You can retry '
                      'fetching the order details, or view your orders in Order History.',
                  fontFamily: AppFonts.inriaSerif,
                  fontSize: wide ? 15 : 14.sp,
                  height: 1.5,
                  textColor: AppColors.textPrimary,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: wide ? 26 : 26.h),
        if (wide)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 14,
            runSpacing: 12,
            children: [
              for (final button in actionButtons)
                SizedBox(width: 220, child: button),
            ],
          )
        else
          Column(
            children: [
              for (var index = 0; index < actionButtons.length; index++) ...[
                if (index > 0) const SizedBox(height: 12),
                actionButtons[index],
              ],
            ],
          ),
      ],
    );
  }
}
