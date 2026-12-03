import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/bouquet/cubit/bouquet_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/choose_bouquets/models/bouquet_item.dart';
import 'package:ORCHID/features/choose_bouquets/view/screens/choose_bouquets_screen.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:ORCHID/features/choose_flowers/view/screens/choose_flowers_screen.dart';
import 'package:ORCHID/features/home/view/screens/home_screen.dart';
import 'package:ORCHID/features/home/view/widgets/popular_item_card.dart';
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

FlowerItem flower(String id, String name) => FlowerItem(
      id: id,
      name: name,
      price: 50,
      category: 'roses',
      imagePath: 'assets/images/rose.png',
    );

BouquetItem bouquet(String id, String name) => BouquetItem(
      id: id,
      name: name,
      price: 400,
      category: 'romance',
      imagePath: 'assets/images/bouquet.png',
    );

void seedCatalog({bool large = false}) {
  final flowers = large
      ? <FlowerItem>[
          flower('first-rose', 'Rose'),
          for (var i = 0; i < 10; i++) flower('flower-$i', 'Filler $i'),
          flower('target-rose', 'Rose'),
        ]
      : <FlowerItem>[
          flower('flower-rose-id', 'Rose'),
          flower('flower-lily-id', 'Lily'),
        ];
  final bouquets = large
      ? <BouquetItem>[
          bouquet('first-romance', 'Red Romance'),
          for (var i = 0; i < 10; i++) bouquet('bouquet-$i', 'Filler $i'),
          bouquet('target-romance', 'Red Romance'),
        ]
      : <BouquetItem>[
          bouquet('bouquet-romance-id', 'Red Romance'),
        ];

  CatalogCubit.instance.seed(
    CatalogLoaded(
      flowers: flowers,
      bouquets: bouquets,
      popularFlowers: <FlowerItem>[flowers.first],
      popularBouquets: <BouquetItem>[bouquets.first],
      flowerCategories: const ['All flowers', 'roses'],
      bouquetCategories: const ['All bouquets', 'romance'],
    ),
  );
}

void main() {
  setUp(() async {
    await TestHarness.boot();
    BouquetCubit.instance.clear();
  });

  tearDown(() {
    BouquetCubit.instance.clear();
    TestHarness.tearDown();
  });

  group('id helpers', () {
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
    }) async {
      TestHarness.useDesignSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScrollToItemGrid<_Item>(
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

      final rect = tester.getRect(find.byKey(const ValueKey('target-rose')));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(812));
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
      TestHarness.useDesignSize(tester);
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

    testWidgets('no highlight id keeps ordinary listing behaviour', (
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
      TestHarness.useDesignSize(tester);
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
    Future<List<RouteSettings>> pumpHome(WidgetTester tester) async {
      TestHarness.useDesignSize(tester);
      final pushed = <RouteSettings>[];
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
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
      seedCatalog();
      final pushed = await pumpHome(tester);

      await tester.ensureVisible(
        find.widgetWithText(PopularItemCard, 'Rose'),
      );
      await tester.tap(find.widgetWithText(PopularItemCard, 'Rose'));
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.name, AppRoutes.chooseFlowers);
      expect(pushed.last.arguments, 'flower-rose-id');
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a Home bouquet passes that bouquet id', (tester) async {
      seedCatalog();
      final pushed = await pumpHome(tester);

      await tester.ensureVisible(
        find.widgetWithText(PopularItemCard, 'Red Romance'),
      );
      await tester.tap(find.widgetWithText(PopularItemCard, 'Red Romance'));
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.name, AppRoutes.chooseBouquets);
      expect(pushed.last.arguments, 'bouquet-romance-id');
      expect(tester.takeException(), isNull);
    });

    testWidgets('see all still opens the listing with no selected id', (
      tester,
    ) async {
      seedCatalog();
      final pushed = await pumpHome(tester);

      await tester.ensureVisible(find.text('see all').first);
      await tester.tap(find.text('see all').first);
      await tester.pump();

      expect(pushed, isNotEmpty);
      expect(pushed.last.arguments, isNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('listing screens', () {
    Future<void> pumpPage(WidgetTester tester, Widget child) async {
      TestHarness.useDesignSize(tester);
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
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

    AnimatedContainer containerOf(WidgetTester tester, String id) {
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

    List<double> lifts(WidgetTester tester) => tester
        .widgetList<AnimatedContainer>(
          find.descendant(
            of: find.byType(SelectedItemHighlight),
            matching: find.byType(AnimatedContainer),
          ),
        )
        .map((container) => container.transform!.getTranslation().y)
        .toList();

    testWidgets('flowers screen scrolls to the exact matching id', (
      tester,
    ) async {
      seedCatalog(large: true);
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
      final rect = tester.getRect(find.byKey(const ValueKey('target-rose')));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(812));
      expect(tester.takeException(), isNull);
    });

    testWidgets('bouquets screen scrolls to the exact matching id', (
      tester,
    ) async {
      seedCatalog(large: true);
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

    testWidgets('the selected card gets a neutral shadow, not a tinted layer', (
      tester,
    ) async {
      seedCatalog(large: true);
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
      );

      final container = containerOf(tester, 'target-rose');
      expect(
        container.transform!.getTranslation().y,
        -SelectedItemHighlight.liftOffset,
      );
      expect(container.duration, SelectedItemHighlight.animationDuration);

      final decoration = container.decoration! as BoxDecoration;
      // No coloured surface sits over the card.
      expect(decoration.color, isNull);
      final shadow = decoration.boxShadow!.single;
      expect(shadow.color, Colors.black.withValues(
        alpha: SelectedItemHighlight.shadowOpacity,
      ));
      expect(shadow.blurRadius, SelectedItemHighlight.shadowBlurRadius);
      expect(shadow.offset, SelectedItemHighlight.shadowOffset);

      // The card keeps its own white surface and original content.
      final whiteSurfaces = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byKey(const ValueKey('target-rose')),
              matching: find.byType(Container),
            ),
          )
          .map((container) => container.decoration)
          .whereType<BoxDecoration>()
          .where((decoration) => decoration.color == AppColors.white);
      expect(whiteSurfaces, isNotEmpty);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('target-rose')),
          matching: find.text('Rose'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the effect settles back to the resting card', (tester) async {
      seedCatalog(large: true);
      await pumpPage(
        tester,
        const ChooseBouquetScreen(highlightId: 'target-romance'),
      );

      await tester.pump(ScrollToItemGrid.highlightDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      final rest = containerOf(tester, 'target-romance');
      expect(rest.transform!.getTranslation().y, 0);
      expect((rest.decoration! as BoxDecoration).boxShadow!.single.color.a, 0);
      expect(highlightOf(tester, 'target-romance').active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('only the matching card lifts and nothing is resized', (
      tester,
    ) async {
      seedCatalog(large: true);
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'target-rose'),
      );

      final sizeDuringHighlight =
          tester.getSize(find.byKey(const ValueKey('target-rose')));
      final offsets = lifts(tester);
      expect(offsets.length, greaterThan(1));
      expect(
        offsets.where((y) => y == -SelectedItemHighlight.liftOffset),
        hasLength(1),
      );

      await tester.pump(ScrollToItemGrid.highlightDuration);
      await tester.pump(SelectedItemHighlight.animationDuration);

      expect(
        tester.getSize(find.byKey(const ValueKey('target-rose'))),
        sizeDuringHighlight,
      );
      expect(lifts(tester).where((y) => y != 0), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a missing target id does not crash the listing', (
      tester,
    ) async {
      seedCatalog(large: true);
      await pumpPage(
        tester,
        const ChooseFlowersScreen(highlightId: 'no-such-flower'),
      );

      expect(highlightOf(tester, 'first-rose').active, isFalse);
      expect(find.text('choose flowers'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a listing opened without a target id is unchanged', (
      tester,
    ) async {
      seedCatalog(large: true);
      await pumpPage(tester, const ChooseFlowersScreen());

      expect(
        tester
            .widgetList<SelectedItemHighlight>(find.byType(SelectedItemHighlight))
            .where((highlight) => highlight.active),
        isEmpty,
      );
      expect(lifts(tester).where((y) => y != 0), isEmpty);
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
