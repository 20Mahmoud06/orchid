import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/existing_order_payment_args.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/app_keys.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../shared/widgets/app_snack_bar.dart';
import '../../cubit/orders_cubit.dart';
import '../../models/customer_order.dart';
import '../widgets/order_history_dialogs.dart';
import '../widgets/order_history_mobile_view.dart';
import '../widgets/web/web_order_history_view.dart';

/// Live history of the signed-in customer's orders.
///
/// The mobile and desktop layouts live in separate widget files; this screen
/// owns the tab state, the order actions and the cancel confirmations.
class OrderHistoryScreen extends StatefulWidget {
  final VoidCallback? onBackPressed;
  final PaymobPaymentRepository? paymentRepository;

  const OrderHistoryScreen({
    super.key,
    this.onBackPressed,
    this.paymentRepository,
  });

  @override
  State<OrderHistoryScreen> createState() => _OrderHistoryScreenState();
}

class _OrderHistoryScreenState extends State<OrderHistoryScreen> {
  int _selectedTabIndex = 0;
  bool _resumingPayment = false;
  late final String? _ownerId;
  bool get _ownerStillActive => _ownerId == null
      ? widget.paymentRepository != null
      : Supabase.instance.client.auth.currentUser?.id == _ownerId;

  PaymobPaymentRepository get _paymentRepository =>
      widget.paymentRepository ?? const PaymobPaymentRepository();

  @override
  void initState() {
    super.initState();
    _ownerId = Supabase.instance.client.auth.currentUser?.id;
    // Always refresh on open so a freshly placed order shows up without a hot
    // reload.
    OrdersCubit.instance.load(force: true);
  }

  /// Asks for confirmation, then cancels the order (status CANCELED) if active,
  /// or removes it from history if completed.
  Future<void> _confirmCancelOrder(CustomerOrder order) async {
    final isCompleted = order.status.toUpperCase() == 'COMPLETED';
    final confirmed = await showCancelOrderDialog(
      context,
      isCompleted: isCompleted,
    );

    if (confirmed != true || !mounted) return;
    try {
      if (isCompleted) {
        await OrdersCubit.instance.deleteOrder(order);
      } else {
        await OrdersCubit.instance.cancelOrder(order);
      }
    } catch (_) {
      if (!mounted) return;
      final messenger = scaffoldMessengerKey.currentState;
      if (messenger == null) return;
      showAppSnackBarWith(
        messenger,
        isCompleted
            ? 'Could not remove this order'
            : 'Could not cancel this order',
        isError: true,
      );
    }
  }

  void _openDetails(CustomerOrder order) {
    if (!_ownerStillActive) return;
    Navigator.pushNamed(context, AppRoutes.orderDetails, arguments: order);
  }

  /// Reopens payment for an unpaid order.
  ///
  /// Checks the authoritative backend attempt state first:
  /// - If no attempt exists or all previous attempts are terminal and unpaid,
  ///   opens payment method selection in existing-order mode.
  /// - If an attempt is active/pending, paid, quarantined, or needs review,
  ///   routes to `PaymentPendingScreen` to preserve safe resume/recovery.
  Future<void> _resumePayment(CustomerOrder order) async {
    if (_resumingPayment || !_ownerStillActive) return;
    _resumingPayment = true;
    final messenger = scaffoldMessengerKey.currentState;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final snapshot = await _paymentRepository.fetchStatus(order.id);
      if (!mounted || !_ownerStillActive) return;
      Navigator.of(context).pop(); // dismiss loading dialog

      final resolvedCode = (snapshot.orderCode?.trim().isNotEmpty == true)
          ? snapshot.orderCode!.trim()
          : order.orderCode;

      final canSelectMethod = snapshot.canSwitchPaymentMethod;

      if (canSelectMethod) {
        Navigator.pushNamed(
          context,
          AppRoutes.payment,
          arguments: ExistingOrderPaymentArgs(
            orderId: order.id,
            orderCode: resolvedCode,
            ownerId: _ownerId,
            initialMethod: order.paymentMethod,
            totalAmount: order.total,
          ),
        );
        return;
      }

      Navigator.pushNamed(
        context,
        AppRoutes.paymentPending,
        arguments: PaymentPendingArgs(
          orderId: order.id,
          orderCode: resolvedCode,
          paymentMethod: order.paymentMethod,
          autoStart: false,
          ownerId: _ownerId,
        ),
      );
    } catch (error) {
      if (mounted && _ownerStillActive) Navigator.of(context).pop();
      if (!_ownerStillActive) return;
      if (messenger != null) {
        showAppSnackBarWith(messenger, error.toString(), isError: true);
      }
    } finally {
      _resumingPayment = false;
    }
  }

  Future<void> _confirmCancelAll() async {
    final confirmed = await showCancelAllOrdersDialog(context);

    if (confirmed == true && mounted) {
      try {
        await OrdersCubit.instance.cancelAll();
      } catch (_) {
        if (!mounted) return;
        final messenger = scaffoldMessengerKey.currentState;
        if (messenger == null) return;
        showAppSnackBarWith(
          messenger,
          'Could not cancel your orders',
          isError: true,
        );
      }
    }
  }

  void _selectTab(int index) {
    setState(() => _selectedTabIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Desktop-first web presentation (>= 768px). Narrow viewports keep the
        // untouched Orchid mobile layout.
        if (constraints.maxWidth >= 768) {
          return OrderHistoryWebView(
            selectedTabIndex: _selectedTabIndex,
            onTabSelected: _selectTab,
            onCancelAll: _confirmCancelAll,
            onOpenDetails: _openDetails,
            onCancelOrder: _confirmCancelOrder,
            onResumePayment: _resumePayment,
          );
        }
        return OrderHistoryMobileView(
          selectedTabIndex: _selectedTabIndex,
          onTabSelected: _selectTab,
          onBackPressed: widget.onBackPressed,
          onCancelAll: _confirmCancelAll,
          onOpenDetails: _openDetails,
          onCancelOrder: _confirmCancelOrder,
          onResumePayment: _resumePayment,
        );
      },
    );
  }
}
