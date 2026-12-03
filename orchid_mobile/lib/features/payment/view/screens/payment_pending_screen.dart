import 'dart:async';
import 'package:ORCHID/features/payment/widgets/status_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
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
import '../../models/paymob_payment.dart';

/// Arguments for the online-payment status screen.
class PaymentPendingArgs {
  const PaymentPendingArgs({
    required this.orderId,
    required this.orderCode,
    this.walletPhone,
    this.paymentMethod,
    required this.autoStart,
    this.recoveredOrder = false,
    this.returnToPaymentSelection = false,
    this.ownerId,
  });

  final String orderId;
  final String orderCode;
  final String? walletPhone;
  final String? paymentMethod;

  /// When true this screen may create a brand new chargeable checkout for a
  /// fresh or safely terminal-unpaid order. Status-only visits (Order History →
  /// Pay Now on an unresolved attempt) must pass false so merely opening the
  /// screen can never start a charge.
  ///
  /// This is deliberately required rather than defaulted: every navigation has
  /// to state its intent, so a new call site cannot inherit "start charging"
  /// or "never charge" by accident.
  final bool autoStart;

  /// A locally recovered create_order response is status-only. It must not
  /// automatically create another provider attempt.
  final bool recoveredOrder;

  /// When the screen was opened from payment-method selection, Back returns to
  /// that selection instead of leaving the checkout flow entirely.
  final bool returnToPaymentSelection;
  final String? ownerId;

  String get displayCode => orderCode.isEmpty ? '' : '#$orderCode';
}

/// Shown after the payment checkout page is launched. It polls the backend
/// (never the browser redirect) and only navigates to the confirmation screen
/// once the webhook has marked the order paid.
class PaymentPendingScreen extends StatefulWidget {
  const PaymentPendingScreen({
    super.key,
    required this.args,
    this.cubit,
    this.ownerIsActive,
  });

  final PaymentPendingArgs args;

  /// Injected in tests; production uses the shared cubit.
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

  String get _paymentTitle =>
      widget.args.paymentMethod == 'wallet' ? 'Wallet Payment' : 'Card Payment';

  @override
  void initState() {
    super.initState();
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
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_authSubscription?.cancel());
    if (_ownsBoundCubit) {
      unawaited(_boundCubit.close());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Mobile returns from the in-app browser; web returns from the Paymob tab.
    if (state == AppLifecycleState.resumed) {
      _checkNow();
    }
  }

  /// Checks the server before starting anything. This covers a reload, a
  /// cold app start, a return from the Paymob page and the Resume Payment
  /// action in order history: an already-paid order goes to confirmation, and
  /// a quarantined Paymob outcome never opens a second chargeable checkout.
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
        widget.args.autoStart &&
        _cubit.state.phase != PaymobPaymentPhase.confirmed &&
        (snapshot.isUnknown ||
            snapshot.isTerminalUnpaid ||
            snapshot.canSwitchPaymentMethod);
    if (!startsNewAttempt) await _acknowledgeReceipt();
    if (!mounted || !_checkoutOwnerStillActive) return;

    // Only create a new chargeable session when the flow explicitly asked for
    // it (checkout or payment-method selection). Checking this before the
    // status branches lets a safely retryable failed order open a fresh
    // session, while an unknown or already-settled state reached from Order
    // History stays status-only. Every predicate below already excludes a paid
    // order, a review/quarantined outcome and an in-flight attempt.
    if (startsNewAttempt) {
      await _start();
      return;
    }

    if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
        _cubit.state.phase == PaymobPaymentPhase.confirmed ||
        _cubit.state.phase == PaymobPaymentPhase.failed ||
        snapshot == null) {
      if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
          snapshot?.isQuarantined == true ||
          snapshot?.needsReview == true) {
        _beginPolling();
      } else {
        _stopPolling();
      }
      return;
    }

    if (snapshot.isPaid ||
        snapshot.isFailed ||
        snapshot.isCanceled ||
        snapshot.needsReview ||
        snapshot.isQuarantined ||
        snapshot.isTerminalUnpaid ||
        snapshot.orderStatus == 'CANCELED') {
      if (snapshot.isQuarantined || snapshot.needsReview) {
        _beginPolling();
      } else {
        _stopPolling();
      }
      return;
    }

    // Existing active session: reuse attached session and begin polling without recreating.
    // Historical Paymob wallet attempts must remain status-only and not be treated as newly supported sessions.
    if (snapshot.isPending) {
      final isLegacyPaymobWallet =
          widget.args.paymentMethod == 'wallet' &&
          snapshot.latestAttemptProvider == 'paymob';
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

    // Nothing to start and no active attempt: stay status-only.
    _stopPolling();
  }

  Future<void> _start() async {
    if (_starting || _navigated || !_checkoutOwnerStillActive) return;
    if (_cubit.state.phase == PaymobPaymentPhase.needsReview ||
        _cubit.state.snapshot?.isQuarantined == true ||
        _cubit.state.snapshot?.needsReview == true) {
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
    if (!mounted || !_checkoutOwnerStillActive) return;
    setState(() => _starting = false);
    if (checkout == null) return;
    await _acknowledgeReceipt();
    if (!mounted || !_checkoutOwnerStillActive) return;

    await _launch(checkout.checkoutUrl);
    if (!mounted) return;
    _beginPolling();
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

  Future<void> _launch(String checkoutUrl) async {
    final opened = await launchPaymobCheckout(checkoutUrl);
    if (!mounted || !_checkoutOwnerStillActive) return;
    if (!opened) {
      _cubit.markLaunchFailed();
    }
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
    await _launch(checkout.checkoutUrl);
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

  void _goToConfirmation() {
    if (!mounted || _navigated || !_checkoutOwnerStillActive) return;
    _navigated = true;
    _stopPolling();
    unawaited(OrdersCubit.instance.load(force: true));
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.confirm, (_) => false);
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
        Navigator.of(context).canPop()) {
      _navigated = true;
      _stopPolling();
      Navigator.of(context).pop();
      return;
    }
    _leave();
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
          _goToConfirmation();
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
          child: Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
                child: Column(
                  children: [
                    CustomAppBar.orchid(
                      title: _paymentTitle,
                      onBackPressed: _handleBack,
                    ),
                    SizedBox(height: 20.h),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            SizedBox(height: 12.h),
                            StatusCard(
                              state: state,
                              orderCode: widget.args.displayCode,
                              starting: _starting,
                              timedOut: _timedOut,
                            ),
                            SizedBox(height: 26.h),
                            ..._buildActions(state),
                            SizedBox(height: 20.h),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildActions(PaymobPaymentState state) {
    if (state.phase == PaymobPaymentPhase.creating || _starting) {
      return const [];
    }

    final quarantined = state.snapshot?.isQuarantined == true;
    final reviewing =
        state.snapshot?.needsReview == true ||
        state.phase == PaymobPaymentPhase.needsReview;
    final terminal = state.snapshot?.isTerminalUnpaid == true;
    if (quarantined || reviewing) {
      return [
        CustomButton(
          label: 'CHECK AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: _checkNow,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _leave,
        ),
      ];
    }
    if (terminal) {
      return [
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _leave,
        ),
      ];
    }

    if (state.phase == PaymobPaymentPhase.error ||
        state.phase == PaymobPaymentPhase.failed) {
      return [
        CustomButton(
          label: 'TRY AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: _start,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _leave,
        ),
      ];
    }

    return [
      CustomButton(
        label: 'CHECK AGAIN',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: 52.h,
        borderRadius: BorderRadius.circular(16.r),
        boxShadow: const [],
        onPressed: _checkNow,
      ),
      SizedBox(height: 12.h),
      CustomButton(
        label: 'REOPEN PAYMENT PAGE',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: 48.h,
        borderRadius: BorderRadius.circular(14.r),
        boxShadow: const [],
        onPressed: _reopen,
      ),
      SizedBox(height: 12.h),
      TextButton(
        onPressed: _leave,
        child: CustomText(
          text: 'Back to home',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          textColor: AppColors.textPrimary,
        ),
      ),
    ];
  }
}
