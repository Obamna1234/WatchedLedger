// Regression (owner's A55 screenshot, 2026-12-03): "Not listed? Save and
// fill in the details yourself" sat under the phone's navigation buttons.
// These screens are drawn on phones of different sizes, with a tall
// navigation bar and large text, and no fixed button may sit under the bar.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:watchedledger/core/app_scope.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/net/network_status.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/data/covers/cover_cache.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/lookup/lookup_service.dart';
import 'package:watchedledger/data/models.dart';
import 'package:watchedledger/features/home/home_page.dart';
import 'package:watchedledger/features/import/import_page.dart';
import 'package:watchedledger/features/lookup/lookup_sheet.dart';

import 'add_flow_test.dart' show fakeServices, finish, pumpABit, settle;

/// (logical width, height, navigation bar height, text size)
const _phones = [
  (360.0, 740.0, 48.0, 1.0), // small phone, three-button navigation
  (384.0, 832.0, 48.0, 1.3), // Galaxy A55 size, buttons, larger text
  (412.0, 915.0, 24.0, 1.0), // gesture navigation bar
  (320.0, 600.0, 48.0, 1.6), // very small screen, very large text
];

Future<void> _phone(WidgetTester tester, (double, double, double, double) p) async {
  const ratio = 3.0;
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = Size(p.$1 * ratio, p.$2 * ratio);
  tester.view.padding = FakeViewPadding(bottom: p.$3 * ratio, top: 24 * ratio);
  tester.view.viewPadding =
      FakeViewPadding(bottom: p.$3 * ratio, top: 24 * ratio);
  tester.platformDispatcher.textScaleFactorTestValue = p.$4;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Every button that isn't inside a scrolling list must end above the bar.
void _expectClearOfNavBar(WidgetTester tester, String where,
    {bool needsButtons = true}) {
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  final bar = tester.view.viewPadding.bottom / tester.view.devicePixelRatio;
  final buttons = find.byWidgetPredicate(
      (w) => w is ButtonStyleButton || w is IconButton);
  var checked = 0;
  for (final e in buttons.hitTestable().evaluate()) {
    final inList = find
        .ancestor(of: find.byElementPredicate((x) => x == e),
            matching: find.byType(Scrollable))
        .evaluate()
        .isNotEmpty;
    if (inList) continue;
    final rect = tester.getRect(find.byElementPredicate((x) => x == e));
    expect(rect.bottom, lessThanOrEqualTo(size.height - bar + 0.5),
        reason: '$where: a button ($rect) is under the navigation bar');
    checked++;
  }
  if (needsButtons) {
    expect(checked, greaterThan(0), reason: '$where: no buttons were checked');
  }
}

Future<AppDatabase> _pump(WidgetTester tester, Widget home) async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final settings = SettingsController(db);
  final net = NetClient(
      isOffline: () => settings.offlineMode, inner: MockClient(fakeServices));
  await tester.pumpWidget(AppScope(
    db: db,
    settings: settings,
    net: net,
    lookup: LookupService(net),
    covers: CoverCache(net, Directory.systemTemp),
    network: NetworkStatus(),
    child: MaterialApp(home: home),
  ));
  await settle(tester, db.readSettings());
  return db;
}

void main() {
  for (final p in _phones) {
    final name = '${p.$1.toInt()}x${p.$2.toInt()}, bar ${p.$3.toInt()}, '
        'text ${p.$4}';

    testWidgets('"Did you mean…?" buttons stay above the bar ($name)',
        (tester) async {
      await _phone(tester, p);
      await _pump(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showLookupSheet(context,
                    category: MediaCategory.series,
                    query: 'zzqx nothing here',
                    initial: const LookupResult([], ['TVmaze'])),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await pumpABit(tester);
      expect(find.textContaining('Not listed?'), findsOneWidget);
      _expectClearOfNavBar(tester, 'lookup sheet');
      await finish(tester);
    });

    testWidgets('Import screen buttons stay above the bar ($name)',
        (tester) async {
      await _phone(tester, p);
      await _pump(tester, const ImportPage());
      await pumpABit(tester);
      // Its buttons scroll with the page, so only fixed ones are checked.
      _expectClearOfNavBar(tester, 'import', needsButtons: false);
      await finish(tester);
    });
  }

  // Regression (owner's screenshot, 2026-12-03): the Add button covered the
  // "3 selected" bar's buttons.
  testWidgets('the Add button hides while titles are selected', (tester) async {
    await _phone(tester, _phones[1]);
    final db = await _pump(tester, const HomePage());
    await settle(
        tester,
        db.addItem(
            category: MediaCategory.movie,
            status: ListStatus.todo,
            title: 'Heat'));
    await pumpABit(tester);
    final add = find.widgetWithText(FloatingActionButton, 'Add');
    expect(add, findsOneWidget);

    await tester.longPress(find.text('Heat'));
    await pumpABit(tester);
    expect(find.text('1 selected'), findsOneWidget);
    expect(add, findsNothing);
    _expectClearOfNavBar(tester, 'selection bar');

    await tester.tap(find.byTooltip('Cancel'));
    await pumpABit(tester);
    expect(add, findsOneWidget);
    await finish(tester);
  });
}
