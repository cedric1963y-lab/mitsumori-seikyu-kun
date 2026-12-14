import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mitsumori_seikyu/errors.dart';
import 'package:mitsumori_seikyu/logic/sales_summary.dart';
import 'package:mitsumori_seikyu/logic/tax_csv.dart';
import 'package:mitsumori_seikyu/models/models.dart';
import 'package:mitsumori_seikyu/plan/limits.dart';

import 'support/harness.dart';

Uint8List _jpeg() => Uint8List.fromList(
  img.encodeJpg(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 120, 40))),
);

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('v110_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('納品書・領収書 are premium; old kinds keep working', () async {
    final c = await openController(dir);
    expect(() => c.newDraft(DocKind.receipt), throwsA(isA<LimitReached>()));
    expect(() => c.newDraft(DocKind.delivery), throwsA(isA<LimitReached>()));
    expect(c.newDraft(DocKind.estimate).kind, DocKind.estimate);
    final est = await seedEstimate(c);
    expect(
      () => c.createFromDocument(est.id, DocKind.delivery),
      throwsA(isA<LimitReached>()),
    );
    expect(DocKind.fromKey('receipt'), DocKind.receipt);
    expect(DocKind.fromKey('nonsense'), DocKind.estimate);
  });

  test('領収書 from a paid 請求書 copies lines and uses the 入金日', () async {
    final c = await openController(dir, premium: true);
    final est = await seedEstimate(c);
    final inv = await c.convertToInvoice(est.id);
    await c.setStatus(inv.id, DocStatus.paid);
    final receipt = await c.createFromDocument(inv.id, DocKind.receipt);
    expect(receipt.kind, DocKind.receipt);
    expect(receipt.number, startsWith('RC-2026-'));
    expect(receipt.lines.length, inv.lines.length);
    expect(receipt.sourceId, inv.id);
    expect(receipt.dueDate, isNull);
    expect(c.totalsFor(receipt).total, c.totalsFor(inv).total);
    expect(c.derivedFrom(inv.id).map((d) => d.id), [receipt.id]);
    // The 請求書 is unchanged and still counted once in 売上.
    expect(c.documentById(inv.id)!.status, DocStatus.paid);
    final delivery = await c.createFromDocument(est.id, DocKind.delivery);
    expect(delivery.number, startsWith('DN-2026-'));
    final months = monthlySales(c.documents, 2026);
    expect(months[9].count, 1);
    expect(months[9].total, c.totalsFor(inv).total);
    // Survives a reload.
    final again = await openController(dir, premium: true);
    expect(again.documentById(receipt.id)!.kind, DocKind.receipt);
    for (final d in [receipt, delivery]) {
      final pdf = await again.pdfBytesFor(again.documentById(d.id)!);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    }
  });

  test('売上集計: 月別・取引先別・未入金', () async {
    final c = await openController(dir, premium: true);
    final a = await c.addCustomer(name: 'A工務店');
    final b = await c.addCustomer(name: 'B建設');
    Future<Doc> invoice(Customer cust, String day, int price) {
      final draft = c.newDraft(DocKind.invoice).copyWith(
        customerId: cust.id,
        issueDate: day,
        clearDueDate: true,
        lines: [
          DocLine(
            name: '作業',
            quantity: 1,
            unit: '式',
            unitPrice: price,
            taxRate: TaxRate.ten,
          ),
        ],
      );
      return c.saveDocument(draft);
    }

    final i1 = await invoice(a, '2026-09-10', 10000);
    await invoice(a, '2026-10-01', 20000);
    await invoice(b, '2026-10-05', 5000);
    await invoice(b, '2025-12-20', 1000);
    await c.setStatus(i1.id, DocStatus.paid);
    final months = monthlySales(c.documents, 2026);
    expect(months.length, 12);
    expect(months[8].total, 11000);
    expect(months[8].paid, 11000);
    expect(months[9].total, 27500);
    expect(months[9].unpaid, 27500);
    final customers = customerSales(c.documents, 2026);
    expect(customers.first.label, 'A工務店');
    expect(customers.first.total, 33000);
    expect(customers.first.unpaid, 22000);
    expect(customers.last.total, 5500);
    expect(salesYears(c.documents, c.now), [2026, 2025]);
    final path = await c.exportSalesSummary(2026);
    final csv = await File(path).readAsString();
    expect(csv, contains('月別,2026年10月,2,27500,0,27500'));
    expect(csv, contains('取引先別,A工務店,2,33000,11000,22000'));
  });

  test('freee・弥生 CSV', () async {
    final c = await openController(dir, premium: true);
    final cust = await c.addCustomer(name: '山田工務店');
    final draft = c.newDraft(DocKind.invoice).copyWith(
      customerId: cust.id,
      title: '外壁塗装',
      issueDate: '2026-10-08',
      lines: const [
        DocLine(name: '塗装', quantity: 1, unit: '式', unitPrice: 100000, taxRate: TaxRate.ten),
        DocLine(name: '弁当', quantity: 2, unit: '個', unitPrice: 500, taxRate: TaxRate.eight),
      ],
    );
    final inv = await c.saveDocument(draft);
    await c.saveDocument(
      c.newDraft(DocKind.estimate).copyWith(
        customerId: cust.id,
        lines: const [
          DocLine(name: '見積だけ', quantity: 1, unit: '式', unitPrice: 999, taxRate: TaxRate.ten),
        ],
      ),
    );
    final freee = freeeCsv(c.documents, 2026);
    final lines = freee.split('\r\n')..removeLast();
    expect(lines.first, startsWith('\uFEFF収支区分,管理番号,発生日'));
    expect(lines.length, 3);
    expect(lines[1], startsWith('収入,${inv.number},2026/10/08,'));
    expect(lines[1], contains(',山田工務店,売上高,課税売上10%,110000,内税,10000,'));
    expect(lines[2], startsWith(',,,,,売上高,課税売上8%（軽）,1080,内税,80,'));
    expect(freee, isNot(contains('見積だけ')));

    final yayoi = yayoiCsv(c.documents, 2026).trim().split('\r\n');
    expect(yayoi.length, 2);
    final cols = yayoi.first.split(',');
    expect(cols.length, 25);
    expect(cols[0], '2000');
    expect(cols[3], '2026/10/08');
    expect(cols[4], '売掛金');
    expect(cols[8], '110000');
    expect(cols[10], '売上高');
    expect(cols[13], '課税売上込10%');
    expect(cols[15], '10000');
    expect(yayoi[1].split(',')[13], '課税売上込軽減8%');

    final bytes = taxCsvBytes(c.documents, 2026, TaxCsvFormat.yayoi);
    // Shift_JIS: 売掛金 = 94 84 8A 7C 8B E0
    expect(bytes.sublist(18, 24), [0x94, 0x84, 0x8A, 0x7C, 0x8B, 0xE0]);
    expect(shiftJisBytes('m²'), [0x6D, 0x3F]);
    final path = await c.exportTaxCsv(2026, TaxCsvFormat.freee);
    expect(path, endsWith('年間売上_freee_2026.csv'));

    final free = await openController(await dir.createTemp('free'));
    expect(
      () => free.exportTaxCsv(2026, TaxCsvFormat.freee),
      throwsA(isA<LimitReached>()),
    );
  });

  test('現場写真: premium, max per document, printed after the document', () async {
    final free = await openController(await dir.createTemp('free'));
    final freeDoc = await seedEstimate(free);
    expect(
      () => free.addPhotos(freeDoc.id, [_jpeg()]),
      throwsA(isA<LimitReached>()),
    );

    final c = await openController(dir, premium: true);
    final est = await seedEstimate(c);
    final added = await c.addPhotos(est.id, List.generate(8, (_) => _jpeg()));
    expect(added, PlanLimits.maxPhotosPerDocument);
    final doc = c.documentById(est.id)!;
    expect(doc.photos.length, PlanLimits.maxPhotosPerDocument);
    expect(() => c.addPhotos(est.id, [_jpeg()]), throwsA(isA<InvalidInput>()));
    final withPhotos = await c.pdfBytesFor(doc);
    final without = await c.pdfBytesFor(doc.copyWith(photos: const []));
    expect(withPhotos.length, greaterThan(without.length));

    // A 納品書 shares the photo files; deleting the 見積書 keeps them.
    final delivery = await c.createFromDocument(est.id, DocKind.delivery);
    expect(delivery.photos, doc.photos);
    await c.deleteDocument(est.id);
    expect(await c.photoBytes(doc.photos.first), isNotNull);
    await c.removePhoto(delivery.id, doc.photos.first);
    expect(await c.photoBytes(doc.photos.first), isNull);
    expect(c.documentById(delivery.id)!.photos.length, 5);
  });

  test('バックアップ → 別のiPhoneで復元 (restore is free)', () async {
    final c = await openController(dir, premium: true);
    final est = await seedEstimate(c);
    await c.addPhotos(est.id, [_jpeg()]);
    await c.saveProfile(const BusinessProfile(name: '鈴木塗装'));
    final path = await c.exportBackup();
    final text = await File(path).readAsString();
    final summary = c.inspectBackup(text);
    expect(summary.documents, 1);
    expect(summary.customers, 1);
    expect(summary.photos, 1);
    expect(jsonDecode(text), isNot(contains('entitlement')));

    final other = await dir.createTemp('new_iphone');
    final fresh = await openController(other);
    expect(fresh.premium, isFalse);
    await fresh.restoreBackup(text);
    expect(fresh.documents.length, 1);
    expect(fresh.customers.single.name, '山田工務店');
    expect(fresh.profile.name, '鈴木塗装');
    final photo = fresh.documents.single.photos.single;
    expect(await fresh.photoBytes(photo), isNotNull);
    expect(fresh.premium, isFalse);

    expect(() => fresh.inspectBackup('{"a":1}'), throwsA(isA<InvalidInput>()));
    expect(() => fresh.inspectBackup('not json'), throwsA(isA<Object>()));
    expect(() => fresh.exportBackup(), throwsA(isA<LimitReached>()));
  });
}
