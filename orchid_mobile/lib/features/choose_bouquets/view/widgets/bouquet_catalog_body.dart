import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../shared/widgets/catalog_error_view.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/selected_item_highlight.dart';
import '../../../bouquet/cubit/bouquet_cubit.dart';
import '../../../bouquet/cubit/bouquet_state.dart';
import '../../../catalog/cubit/catalog_cubit.dart';
import '../../../favorites/cubit/favorites_cubit.dart';
import '../../../favorites/cubit/favorites_state.dart';
import '../../models/bouquet_item.dart';
import 'bouquet_grid_card.dart';

/// Loading / error / empty / bouquet grid for the choose bouquets screen.
class BouquetCatalogBody extends StatelessWidget {
  final String searchQuery;

  /// Optional selected id: the grid scrolls to it and briefly highlights it.
  final String? highlightId;
  final int categoryIndex;
  final List<String> categories;
  final CatalogCubit catalog;
  final ValueChanged<String> onFavoriteToggle;
  final ValueChanged<String> onIncrement;
  final ValueChanged<String> onDecrement;

  const BouquetCatalogBody({
    super.key,
    required this.searchQuery,
    this.highlightId,
    required this.categoryIndex,
    required this.categories,
    required this.catalog,
    required this.onFavoriteToggle,
    required this.onIncrement,
    required this.onDecrement,
  });

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<BouquetCubit, BouquetState>(
      bloc: BouquetCubit.instance,
      builder: (context, bouquetState) {
        return BlocBuilder<FavoritesCubit, FavoritesState>(
          bloc: FavoritesCubit.instance,
          builder: (context, favoritesState) {
            if (!catalog.isLoaded && catalog.error == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (catalog.error != null && !catalog.isLoaded) {
              return CatalogErrorView(
                message:
                    'Could not load bouquets.\nCheck your connection and try again.',
                onRetry: () => catalog.load(force: true),
              );
            }

            final query = searchQuery.toLowerCase();
            final selectedCategory = categories[categoryIndex].toLowerCase();
            final filteredBouquets = catalog.bouquets.where((bouquet) {
              final matchesCategory =
                  categoryIndex == 0 ||
                  bouquet.category.toLowerCase() == selectedCategory;
              final matchesSearch =
                  query.isEmpty || bouquet.name.toLowerCase().contains(query);
              return matchesCategory && matchesSearch;
            }).toList();

            if (filteredBouquets.isEmpty) {
              return Center(
                child: CustomText(
                  text: query.isEmpty
                      ? 'No bouquets in this category yet'
                      : 'No bouquets found with this name',
                  textAlign: TextAlign.center,
                  fontSize: 14.sp,
                  textColor: AppColors.black,
                ),
              );
            }

            return ScrollToItemGrid<BouquetItem>(
              items: filteredBouquets,
              idOf: (bouquet) => bouquet.id,
              highlightId: highlightId,
              // 3. Increased bottom padding to clear the overhanging bottom cards
              padding: EdgeInsets.only(bottom: 100.h),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 10.w,
                mainAxisSpacing: 14.h,
                // 4. Changed from 0.72 to 0.68 to make cards taller!
                childAspectRatio: 0.68,
              ),
              itemBuilder: (context, bouquet, highlighted) =>
                  SelectedItemHighlight(
                active: highlighted,
                borderRadius: 10,
                child: BouquetGridCard(
                  bouquet: bouquet,
                  isFavorite: FavoritesCubit.instance.isBouquetFavorite(
                    bouquet.id,
                  ),
                  quantity: BouquetCubit.instance.getQuantity(bouquet.id),
                  onFavoriteToggle: () => onFavoriteToggle(bouquet.id),
                  onIncrement: () => onIncrement(bouquet.id),
                  onDecrement: () => onDecrement(bouquet.id),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
