import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../../core/constants/app_assets.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../features/catalog/cubit/catalog_cubit.dart';
import '../../../../features/catalog/cubit/catalog_state.dart';
import '../../../../features/favorites/cubit/favorites_cubit.dart';
import '../../../../features/favorites/cubit/favorites_state.dart';
import '../../../../shared/widgets/custom_text.dart';
import 'build_bouquet_banner.dart';
import 'celebration_section.dart';
import 'home_side_menu.dart';
import 'popular_item_card.dart';

/// Mobile layout of the home screen (unchanged presentation), extracted from
/// the screen so the screen only owns initialization and responsive routing.
class HomeMobileView extends StatelessWidget {
  const HomeMobileView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      drawer: const HomeSideMenu(),
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        forceMaterialTransparency: false,
        leading: Builder(
          builder: (context) => IconButton(
            icon: Icon(Icons.menu, color: AppColors.black),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        title: CustomText(
          text: 'ORCHID',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24.sp,
          fontWeight: FontWeight.w500,
          textColor: AppColors.primary,
        ),
        centerTitle: true,
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 18.w, vertical: 10.h),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const CelebrationSection(),
              SizedBox(height: 24.h),

              // Popular Bouquets
              BlocBuilder<CatalogCubit, CatalogState>(
                bloc: CatalogCubit.instance,
                builder: (context, catalogState) {
                  return BlocBuilder<FavoritesCubit, FavoritesState>(
                    bloc: FavoritesCubit.instance,
                    builder: (context, favoritesState) {
                      final bouquets = CatalogCubit.instance.popularBouquets;
                      if (bouquets.isEmpty) return const SizedBox.shrink();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _sectionHeader(
                            title: 'Popular Bouquets',
                            onSeeAll: () {
                              Navigator.pushNamed(
                                context,
                                AppRoutes.chooseBouquets,
                              );
                            },
                          ),
                          SizedBox(height: 12.h),
                          SizedBox(
                            height: 180.h,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                for (final bouquet in bouquets)
                                  PopularItemCard(
                                    imageUrl: bouquet.imagePath,
                                    title: bouquet.name,
                                    price: '${bouquet.price} EGP',
                                    isFavorite: FavoritesCubit.instance
                                        .isBouquetFavorite(bouquet.id),
                                    onToggle: () => FavoritesCubit.instance
                                        .toggleBouquetFavorite(bouquet.id),
                                    onTap: () {
                                      Navigator.pushNamed(
                                        context,
                                        AppRoutes.chooseBouquets,
                                        arguments: bouquet.id,
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
              SizedBox(height: 24.h),

              // Popular Flowers
              BlocBuilder<CatalogCubit, CatalogState>(
                bloc: CatalogCubit.instance,
                builder: (context, catalogState) {
                  return BlocBuilder<FavoritesCubit, FavoritesState>(
                    bloc: FavoritesCubit.instance,
                    builder: (context, favoritesState) {
                      final flowers = CatalogCubit.instance.popularFlowers;
                      if (flowers.isEmpty) return const SizedBox.shrink();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _sectionHeader(
                            title: 'Popular Flowers',
                            onSeeAll: () {
                              Navigator.pushNamed(
                                context,
                                AppRoutes.chooseFlowers,
                              );
                            },
                          ),
                          SizedBox(height: 12.h),
                          SizedBox(
                            height: 180.h,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                for (final flower in flowers)
                                  PopularItemCard(
                                    imageUrl: flower.imagePath,
                                    title: flower.name,
                                    price: '${flower.price} EGP',
                                    isFavorite: FavoritesCubit.instance
                                        .isFlowerFavorite(flower.id),
                                    onToggle: () => FavoritesCubit.instance
                                        .toggleFlowerFavorite(flower.id),
                                    onTap: () {
                                      Navigator.pushNamed(
                                        context,
                                        AppRoutes.chooseFlowers,
                                        arguments: flower.id,
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
              SizedBox(height: 24.h),

              // Build your own bouquet
              BuildBouquetBanner(
                imagePath: AppAssets.buildFlower,
                onTap: () {
                  Navigator.pushNamed(context, AppRoutes.chooseFlowers);
                },
              ),
              SizedBox(height: 24.h),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader({
    required String title,
    required VoidCallback onSeeAll,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        CustomText(
          text: title,
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 20.sp,
          textColor: AppColors.black,
        ),
        GestureDetector(
          onTap: onSeeAll,
          child: CustomText(
            text: 'see all',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 14.sp,
            textColor: AppColors.black,
          ),
        ),
      ],
    );
  }
}
