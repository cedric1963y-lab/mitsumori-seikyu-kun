import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mitsumori_seikyu/app_scope.dart';
import 'package:mitsumori_seikyu/plan/limits.dart';
import 'package:mitsumori_seikyu/screens/document_screen.dart';
import 'package:mitsumori_seikyu/screens/premium_screen.dart';
import 'package:mitsumori_seikyu/state/app_controller.dart';
import 'package:mitsumori_seikyu/theme.dart';
import 'package:mitsumori_seikyu/widgets/common.dart';

import '../test/support/harness.dart';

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
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mitsumori_v109_sim_');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  testWidgets('paywall fallback yearly price is ¥1,000 before products load', (
    tester,
  ) async {
    final controller = await openController(directory);
    expect(controller.storeProducts, isEmpty);
    expect(PlanLimits.yearlyPriceLabel, '¥1,000');
    await tester.pumpWidget(host(controller, const PremiumScreen()));
    await frames(tester);
    expect(find.text('¥1,000'), findsOneWidget);
    expect(find.text('¥1,200'), findsNothing);
    expect(find.text('¥100'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('after converting to an invoice, the toast does not cover 行を追加', (
    tester,
  ) async {
    late String invoiceId;
    late String invoiceNumber;
    final controller = await openController(directory);
    final estimate = await seedEstimate(controller);
    final invoice = await controller.convertToInvoice(estimate.id);
    invoiceId = invoice.id;
    invoiceNumber = invoice.number;

    await tester.pumpWidget(
      host(controller, DocumentScreen(documentId: invoiceId)),
    );
    await frames(tester);
    expect(find.byKey(const Key('add-lines')), findsOneWidget);
    showSnack(
      tester.element(find.byType(DocumentScreen)),
      '請求書 $invoiceNumber を作りました。',
      atTop: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('を作りました'), findsOneWidget);
    final snack = tester.getRect(find.textContaining('を作りました'));
    final button = tester.getRect(find.byKey(const Key('add-lines')));
    expect(snack.overlaps(button), isFalse);
    expect(snack.bottom, lessThanOrEqualTo(button.top));
    controller.dispose();
  });
}
