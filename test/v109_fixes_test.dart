import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mitsumori_seikyu/app_scope.dart';
import 'package:mitsumori_seikyu/plan/limits.dart';
import 'package:mitsumori_seikyu/screens/document_screen.dart';
import 'package:mitsumori_seikyu/screens/premium_screen.dart';
import 'package:mitsumori_seikyu/state/app_controller.dart';
import 'package:mitsumori_seikyu/theme.dart';
import 'package:mitsumori_seikyu/widgets/common.dart';

import 'support/harness.dart';

void phoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1179, 2556);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<void> frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget host(AppController controller, Widget child) {
  return AppScope(
    controller: controller,
    child: MaterialApp(theme: buildTheme(), home: child),
  );
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mitsumori_v109_');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('yearly fallback is ¥2,000 (1.1.0: new subscribers)', () {
    expect(PlanLimits.yearlyPriceYen, 2000);
    expect(PlanLimits.yearlyPriceLabel, '¥2,000');
    expect(PlanLimits.monthlyPriceYen, 200);
    expect(PlanLimits.monthlyPriceLabel, '¥200');
    expect(PlanLimits.priceLabelFor(PlanLimits.yearlyProductId), '¥2,000');
  });

  testWidgets('paywall fallback yearly price is ¥2,000 before products load', (
    tester,
  ) async {
    phoneSize(tester);
    final controller = await tester.runAsync(() => openController(directory));
    expect(controller!.storeProducts, isEmpty);
    await tester.pumpWidget(host(controller, const PremiumScreen()));
    await frames(tester);
    expect(find.text('¥200'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('buy-yearly')), 200);
    expect(find.text('¥2,000'), findsOneWidget);
    expect(find.text('¥1,000'), findsNothing);
    controller.dispose();
  });

  testWidgets('after converting to an invoice, the toast does not cover 行を追加', (
    tester,
  ) async {
    phoneSize(tester);
    late String invoiceId;
    late String invoiceNumber;
    final controller = await tester.runAsync(() async {
      final c = await openController(directory);
      final estimate = await seedEstimate(c);
      final invoice = await c.convertToInvoice(estimate.id);
      invoiceId = invoice.id;
      invoiceNumber = invoice.number;
      return c;
    });
    await tester.pumpWidget(
      host(controller!, DocumentScreen(documentId: invoiceId)),
    );
    await frames(tester);

    expect(find.byKey(const Key('add-lines')), findsOneWidget);
    showSnack(
      tester.element(find.byType(DocumentScreen)),
      '請求書 $invoiceNumber を作りました。',
      atTop: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('を作りました'), findsOneWidget);
    final snack = tester.getRect(find.textContaining('を作りました'));
    final button = tester.getRect(find.byKey(const Key('add-lines')));
    expect(
      snack.overlaps(button),
      isFalse,
      reason: 'toast $snack overlapped add-lines $button',
    );
    expect(snack.bottom, lessThanOrEqualTo(button.top));
    controller.dispose();
  });
}
