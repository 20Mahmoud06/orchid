import 'package:ORCHID/core/constants/app_assets.dart';
import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/choose_bouquets/models/bouquet_item.dart';
import 'package:ORCHID/features/choose_bouquets/view/screens/choose_bouquets_screen.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:ORCHID/features/choose_flowers/view/screens/choose_flowers_screen.dart';
import 'package:ORCHID/features/home/view/screens/home_screen.dart';
import 'package:ORCHID/features/home/view/widgets/popular_item_card.dart';
import 'package:ORCHID/features/home/view/widgets/web/web_popular_product_card.dart';
import 'package:ORCHID/shared/widgets/selected_item_highlight.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

class _Item {
  const _Item(this.id, this.name);
  final String id;
  final String name;
}

void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(TestHarness.tearDown);

  group('highlightIdFromArguments / indexOfItemId', () {
    test('reads a non-empty string id and ignores other argument shapes', () {
      expect(highlightIdFromArguments('flower-1'), 'flower-1');
      expect(highlightIdFromArguments(''), isNull);
      expect(highlightIdFromArguments(null), isNull);
      expect(highlightIdFromArguments({'id': 'flower-1'}), isNull);
      expect(highlightIdFromArguments(12), isNull);
    });

    test('matches by product id, never by name or list index', () {
      const items = [
        _Item('id-late', 'Rose'),
        _Item('id-early', 'Rose'),
        _Item('id-other', 'Lily'),
      ];
      expect(indexOfItemId(items, (item) => item.id, 'id-early'), 1);
      expect(indexOfItemId(items, (item) => item.id, 'Rose'), -1);
      expect(indexOfItemId(items, (item) => item.id, 'missing'), -1);
    });
  });

  group('ScrollToItemGrid', () {
    Future<void> pumpGrid(
      WidgetTester tester, {
      required List<_Item> items,
      String? highlightId,
      Key? key,
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(800, 500);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScrollToItemGrid<_Item>(
              key: key,
              items: items,
              idOf: (item) => item.id,
              highlightId: highlightId,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 1,
                mainAxisExtent: 220,
              ),
              itemBuilder: (context, item, highlighted) =>
                  SelectedItemHighlight(
                    active: highlighted,
                    child: SizedBox(
                      height: 220,
                      child: Text(item.name, key: ValueKey('label-${item.id}')),
                    ),
                  ),
            ),
          ),
        ),
      );
    }

    SelectedItemHighlight highlightOf(WidgetTester tester, String id) {
      return tester.widget<SelectedItemHighlight>(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byType(SelectedItemHighlight),
        ),
      );
    }

    testWidgets('scrolls to the matching id and ignores a duplicate name', (
      tester,
    ) async {
      final items = [
        const _Item('first-rose', 'Rose'),
        for (var i = 0; i < 8; i++) _Item('filler-$i', 'Filler $i'),
        const _Item('target-rose', 'Rose'),
      ];
      await pumpGrid(tester, items: items, highlightId: 'target-rose');
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      expect(highlightOf(tester, 'target-rose').active, isTrue);
      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((highlight) => highlight.active),
        hasLength(1),
      );

      final targetRect = tester.getRect(find.byKey(const ValueKey('target-rose')));
      expect(targetRect.top, lessThan(500));
      expect(targetRect.bottom, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('clears the highlight after about one second', (tester) async {
      await pumpGrid(
        tester,
        items: const [_Item('keep', 'Rose')],
        highlightId: 'keep',
      );
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);
      expect(highlightOf(tester, 'keep').active, isTrue);

      await tester.pump(ScrollToItemGrid.highlightDuration);
      expect(highlightOf(tester, 'keep').active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('waits until the target id is present in the loaded list', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(800, 500);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      await tester.pumpWidget(
        const _UpdatingGridHost(
          initialItems: [_Item('other', 'Lily')],
          loadedItems: [_Item('other', 'Lily'), _Item('late-id', 'Rose')],
          highlightId: 'late-id',
        ),
      );
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      expect(find.byKey(const ValueKey('late-id')), findsNothing);

      tester.state<_UpdatingGridHostState>(find.byType(_UpdatingGridHost)).load();
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      expect(highlightOf(tester, 'late-id').active, isTrue);
    });

    testWidgets('missing target ids leave the list in its normal state', (
      tester,
    ) async {
      await pumpGrid(
        tester,
        items: const [_Item('a', 'Rose'), _Item('b', 'Lily')],
        highlightId: 'does-not-exist',
      );
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      expect(highlightOf(tester, 'a').active, isFalse);
      expect(highlightOf(tester, 'b').active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no highlight id preserves ordinary listing behaviour', (
      tester,
    ) async {
      await pumpGrid(
        tester,
        items: const [_Item('a', 'Rose'), _Item('b', 'Lily')],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(highlightOf(tester, 'a').active, isFalse);
      expect(highlightOf(tester, 'b').active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new highlight id replaces stale highlight state', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(800, 500);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      await tester.pumpWidget(
        const _UpdatingGridHost(
          initialItems: [_Item('a', 'Rose'), _Item('b', 'Lily')],
          loadedItems: [_Item('a', 'Rose'), _Item('b', 'Lily')],
          highlightId: 'a',
          nextHighlightId: 'b',
        ),
      );
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);
      expect(highlightOf(tester, 'a').active, isTrue);

      tester
          .state<_UpdatingGridHostState>(find.byType(_UpdatingGridHost))
          .retarget();
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      expect(highlightOf(tester, 'a').active, isFalse);
      expect(highlightOf(tester, 'b').active, isTrue);
    });
  });

  group('Home tap passes product ids', () {
    void seedCatalog() {
      CatalogCubit.instance.seed(
        const CatalogLoaded(
          flowers: [
            FlowerItem(
              id: 'flower-rose-id',
              name: 'Rose',
              price: 50,
              category: 'roses',
              imagePath: AppAssets.circleFlower,
            ),
            FlowerItem(
              id: 'flower-lily-id',
              name: 'Lily',
              price: 40,
              category: 'lilies',
              imagePath: AppAssets.circleFlower,
            ),
          ],
          bouquets: [
            BouquetItem(
              id: 'bouquet-romance-id',
              name: 'Red Romance',
              price: 400,
              category: 'romance',
              imagePath: AppAssets.circleFlower,
            ),
          ],
          popularFlowers: [
            FlowerItem(
              id: 'flower-rose-id',
              name: 'Rose',
              price: 50,
              category: 'roses',
              imagePath: AppAssets.circleFlower,
            ),
          ],
          popularBouquets: [
            BouquetItem(
              id: 'bouquet-romance-id',
              name: 'Red Romance',
              price: 400,
              category: 'romance',
              imagePath: AppAssets.circleFlower,
            ),
          ],
          flowerCategories: ['All flowers', 'roses', 'lilies'],
          bouquetCategories: ['All bouquets', 'romance'],
        ),
      );
    }

    Future<List<RouteSettings>> pumpHome(
      WidgetTester tester,
      Size size,
    ) async {
      seedCatalog();
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      final pushed = <RouteSettings>[];
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (context, child) => MaterialApp(
            theme: ThemeData(fontFamily: 'Inria Serif'),
            home: child,
            onGenerateRoute: (settings) {
              pushed.add(settings);
              return MaterialPageRoute<void>(
                settings: settings,
                builder: (_) => Scaffold(
                  body: Text('opened ${settings.name}'),
                ),
              );
            },
          ),
          child: const HomeScreen(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      return pushed;
    }

    testWidgets('tapping a Home flower passes that flower id', (tester) async {
      final pushed = await pumpHome(tester, const Size(1440, 900));
      await tester.ensureVisible(
        find.widgetWithText(WebPopularProductCard, 'Rose'),
      );
      await tester.tap(find.widgetWithText(WebPopularProductCard, 'Rose'));
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.name, AppRoutes.chooseFlowers);
      expect(pushed.last.arguments, 'flower-rose-id');
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a Home bouquet passes that bouquet id', (tester) async {
      final pushed = await pumpHome(tester, const Size(1440, 900));
      await tester.ensureVisible(
        find.widgetWithText(WebPopularProductCard, 'Red Romance'),
      );
      await tester.tap(
        find.widgetWithText(WebPopularProductCard, 'Red Romance'),
      );
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.name, AppRoutes.chooseBouquets);
      expect(pushed.last.arguments, 'bouquet-romance-id');
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a mobile Home flower still passes the flower id', (
      tester,
    ) async {
      final pushed = await pumpHome(tester, const Size(375, 812));
      await tester.ensureVisible(find.widgetWithText(PopularItemCard, 'Rose'));
      await tester.tap(find.widgetWithText(PopularItemCard, 'Rose'));
      await tester.pump();

      expect(pushed.last.name, AppRoutes.chooseFlowers);
      expect(pushed.last.arguments, 'flower-rose-id');
      expect(tester.takeException(), isNull);
    });

    testWidgets('View all still opens the listing with no selected id', (
      tester,
    ) async {
      final pushed = await pumpHome(tester, const Size(1440, 900));
      await tester.ensureVisible(find.text('View all').first);
      await tester.tap(find.text('View all').first);
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.arguments, isNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('listing pages', () {
    FlowerItem flower(String id, String name) => FlowerItem(
      id: id,
      name: name,
      price: 50,
      category: 'roses',
      imagePath: AppAssets.circleFlower,
    );

    BouquetItem bouquet(String id, String name) => BouquetItem(
      id: id,
      name: name,
      price: 400,
      category: 'romance',
      imagePath: AppAssets.circleFlower,
    );

    void seedLargeCatalog() {
      CatalogCubit.instance.seed(
        CatalogLoaded(
          flowers: [
            flower('first-rose', 'Rose'),
            for (var i = 0; i < 10; i++) flower('flower-$i', 'Filler $i'),
            flower('target-rose', 'Rose'),
          ],
          bouquets: [
            bouquet('first-romance', 'Red Romance'),
            for (var i = 0; i < 10; i++) bouquet('bouquet-$i', 'Filler $i'),
            bouquet('target-romance', 'Red Romance'),
          ],
          popularFlowers: const [],
          popularBouquets: const [],
          flowerCategories: const ['All flowers', 'roses'],
          bouquetCategories: const ['All bouquets', 'romance'],
        ),
      );
    }

    Future<void> pumpPage(
      WidgetTester tester,
      Widget child, {
      Size size = const Size(1440, 900),
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (context, child) => MaterialApp(
            theme: ThemeData(fontFamily: 'Inria Serif'),
            home: child,
          ),
          child: child,
        ),
      );
      await tester.pump();
      await tester.pump(ScrollToItemGrid.scrollDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);
    }

    SelectedItemHighlight highlightOf(WidgetTester tester, String id) {
      return tester.widget<SelectedItemHighlight>(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byType(SelectedItemHighlight),
        ),
      );
    }

    testWidgets('flowers page scrolls to the matching id, not the name', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
      );

      expect(highlightOf(tester, 'target-rose').active, isTrue);
      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((highlight) => highlight.active),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('bouquets page scrolls to the matching id', (tester) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseBouquetScreen(highlightId: 'target-romance'),
      );

      expect(highlightOf(tester, 'target-romance').active, isTrue);
      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((highlight) => highlight.active),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('flowers page without a target id stays unhighlighted', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(tester, const ChooseFlowersScreen());
      expect(highlightOf(tester, 'first-rose').active, isFalse);
      expect(highlightOf(tester, 'target-rose').active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('missing flower ids do not crash the listing', (tester) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'no-such-flower'),
      );
      expect(highlightOf(tester, 'first-rose').active, isFalse);
      expect(find.text('choose flowers'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('missing bouquet ids do not crash the listing', (tester) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseBouquetScreen(highlightId: 'no-such-bouquet'),
      );
      expect(highlightOf(tester, 'first-romance').active, isFalse);
      expect(find.text('choose bouquets'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    AnimatedContainer liftOf(WidgetTester tester, String id) {
      return tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.descendant(
            of: find.byKey(ValueKey(id)),
            matching: find.byType(SelectedItemHighlight),
          ),
          matching: find.byType(AnimatedContainer),
        ),
      );
    }

    testWidgets('selected card lifts with a soft shadow and no tint', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
      );

      final lift = liftOf(tester, 'target-rose');
      expect(
        lift.transform!.getTranslation().y,
        -SelectedItemHighlight.liftOffset,
      );

      // No coloured surface sits over the card: the lift and shadow are the
      // only visual change, shadow drawn behind the unchanged card.
      final decoration = lift.decoration! as BoxDecoration;
      expect(decoration.color, isNull);
      final shadow = decoration.boxShadow!.single;
      expect(shadow.blurRadius, 14);
      expect(shadow.offset, const Offset(0, 4));
      expect(shadow.color.a, closeTo(0.08, 0.001));

      // Only the selected card is lifted; every other card keeps its rest
      // position and shadow.
      final liftOffsets = tester
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: find.byType(SelectedItemHighlight),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .map((container) => container.transform!.getTranslation().y)
          .toList();
      expect(liftOffsets.length, greaterThan(1));
      expect(liftOffsets.where((y) => y != 0), hasLength(1));
      expect(tester.takeException(), isNull);
    });

    Future<void> settleMobileHighlight(WidgetTester tester) async {
      await tester.pump(ScrollToItemGrid.highlightDuration);
      await tester.pump(SelectedItemHighlight.mobileAnimationDuration);
    }

    testWidgets('mobile flowers page focuses only the matching flower id', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
        size: const Size(375, 812),
      );

      final highlight = highlightOf(tester, 'target-rose');
      expect(highlight.active, isTrue);
      expect(highlight.mobile, isTrue);
      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((match) => match.active),
        hasLength(1),
      );

      final container = liftOf(tester, 'target-rose');
      expect(container.duration, SelectedItemHighlight.mobileAnimationDuration);
      expect(
        container.transform!.getTranslation().y,
        -SelectedItemHighlight.mobileLiftOffset,
      );

      // Neutral shadow only: nothing tinted is painted over the card.
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, isNull);
      final shadow = decoration.boxShadow!.single;
      expect(
        shadow.color.a,
        closeTo(SelectedItemHighlight.mobileShadowOpacity, 0.001),
      );
      expect(shadow.blurRadius, SelectedItemHighlight.mobileBlurRadius);
      expect(shadow.offset, SelectedItemHighlight.mobileShadowOffset);

      // The card keeps its own white surface and original colours.
      final cardSurfaces = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byKey(const ValueKey('target-rose')),
              matching: find.byType(Container),
            ),
          )
          .map((container) => container.decoration)
          .whereType<BoxDecoration>()
          .where((cardDecoration) => cardDecoration.color == AppColors.white);
      expect(cardSurfaces, isNotEmpty);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('target-rose')),
          matching: find.text('Rose'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile bouquets page focuses only the matching bouquet id', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseBouquetScreen(highlightId: 'target-romance'),
        size: const Size(375, 812),
      );

      final highlight = highlightOf(tester, 'target-romance');
      expect(highlight.active, isTrue);
      expect(highlight.mobile, isTrue);
      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((match) => match.active),
        hasLength(1),
      );
      expect(
        liftOf(tester, 'target-romance').transform!.getTranslation().y,
        -SelectedItemHighlight.mobileLiftOffset,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile highlight settles back to the resting card', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
        size: const Size(375, 812),
      );

      await settleMobileHighlight(tester);

      final rest = liftOf(tester, 'target-rose');
      expect(rest.transform!.getTranslation().y, 0);
      expect((rest.decoration! as BoxDecoration).boxShadow!.single.color.a, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile highlight keeps card size and neighbours still', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
        size: const Size(375, 812),
      );

      final sizeDuringHighlight = tester.getSize(
        find.byKey(const ValueKey('target-rose')),
      );
      final lifts = tester
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: find.byType(SelectedItemHighlight),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .map((container) => container.transform!.getTranslation().y)
          .toList();
      expect(lifts.length, greaterThan(1));
      expect(lifts.where((y) => y != 0), hasLength(1));

      await settleMobileHighlight(tester);
      expect(
        tester.getSize(find.byKey(const ValueKey('target-rose'))),
        sizeDuringHighlight,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile listing without a target id stays unhighlighted', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseFlowersScreen(),
        size: const Size(375, 812),
      );

      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((match) => match.active),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('bouquet card lifts, then settles back after the highlight', (
      tester,
    ) async {
      seedLargeCatalog();
      await pumpPage(
        tester,
        const ChooseBouquetScreen(highlightId: 'target-romance'),
      );

      expect(
        liftOf(tester, 'target-romance').transform!.getTranslation().y,
        -SelectedItemHighlight.liftOffset,
      );

      await tester.pump(ScrollToItemGrid.highlightDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      final lift = liftOf(tester, 'target-romance');
      expect(lift.transform!.getTranslation().y, 0);
      final decoration = lift.decoration! as BoxDecoration;
      expect(decoration.boxShadow!.single.color.a, 0);
      expect(tester.takeException(), isNull);
    });
  });
}

class _UpdatingGridHost extends StatefulWidget {
  final List<_Item> initialItems;
  final List<_Item> loadedItems;
  final String highlightId;
  final String? nextHighlightId;

  const _UpdatingGridHost({
    required this.initialItems,
    required this.loadedItems,
    required this.highlightId,
    this.nextHighlightId,
  });

  @override
  State<_UpdatingGridHost> createState() => _UpdatingGridHostState();
}

class _UpdatingGridHostState extends State<_UpdatingGridHost> {
  late List<_Item> items = widget.initialItems;
  late String highlightId = widget.highlightId;

  void load() => setState(() => items = widget.loadedItems);

  void retarget() => setState(() {
    highlightId = widget.nextHighlightId ?? highlightId;
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: ScrollToItemGrid<_Item>(
          items: items,
          idOf: (item) => item.id,
          highlightId: highlightId,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 1,
            mainAxisExtent: 220,
          ),
          itemBuilder: (context, item, highlighted) => SelectedItemHighlight(
            active: highlighted,
            child: SizedBox(
              height: 220,
              child: Text(item.name, key: ValueKey('label-${item.id}')),
            ),
          ),
        ),
      ),
    );
  }
}
