import '../../cart/models/cart_item.dart';
import '../../catalog/cubit/catalog_cubit.dart';

/// Prices a custom bouquet from the live catalog.
///
/// A custom bouquet is not a catalog row: it is a list of flowers plus their
/// quantities. The price stored on a cart line is therefore only a *snapshot*
/// (an inspiration bouquet keeps the prices that were current when it was
/// curated, and the cart itself survives on the device across price updates).
/// `create_order` always reprices the composition from `public.products` and
/// rejects the order with `price changed while you were shopping` when the
/// submitted snapshot differs, so every order line must be priced from the
/// same catalog the server reads.
class CustomBouquetPricing {
  const CustomBouquetPricing._();

  /// Current catalog price of a flower, or null when the product is not in the
  /// loaded catalog (deleted product, or the catalog has not loaded yet).
  static int? flowerPrice(String? productId) {
    if (productId == null || productId.isEmpty) return null;
    for (final flower in CatalogCubit.instance.flowers) {
      if (flower.id == productId) return flower.price;
    }
    return null;
  }

  /// Current catalog price of any product — a flower or a ready bouquet — or
  /// null when it is not in the loaded catalog (removed product, or the
  /// catalog has not loaded yet).
  static int? productPrice(String? productId) {
    if (productId == null || productId.isEmpty) return null;
    for (final flower in CatalogCubit.instance.flowers) {
      if (flower.id == productId) return flower.price;
    }
    for (final bouquet in CatalogCubit.instance.bouquets) {
      if (bouquet.id == productId) return bouquet.price;
    }
    return null;
  }

  /// The catalog price for [productId], falling back to [fallback] when the
  /// product cannot be resolved locally.
  static int priceOrFallback(String? productId, int fallback) =>
      flowerPrice(productId) ?? fallback;

  /// Total price of a custom bouquet composition, or null when at least one
  /// component cannot be resolved from the live catalog.
  static int? total(Iterable<CartItemComponent> components) {
    var total = 0;
    var resolved = false;
    for (final component in components) {
      final price = flowerPrice(component.productId);
      if (price == null) return null;
      total += price * component.quantity;
      resolved = true;
    }
    return resolved ? total : null;
  }

  /// The same composition with every component priced from the live catalog.
  /// Components that cannot be resolved keep their stored snapshot price; the
  /// server still rejects them, but the rest of the cart stays consistent.
  static List<CartItemComponent> atCatalogPrices(
    Iterable<CartItemComponent> components,
  ) => [
    for (final component in components)
      CartItemComponent(
        name: component.name,
        quantity: component.quantity,
        unitPrice: priceOrFallback(component.productId, component.unitPrice),
        productId: component.productId,
        imagePath: component.imagePath,
      ),
  ];
}
