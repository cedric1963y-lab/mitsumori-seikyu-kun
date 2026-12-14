import '../format.dart';
import '../models/models.dart';
import 'totals.dart';

/// One row of the 売上・未入金 summary (税込).
class SalesRow {
  SalesRow(this.label);

  final String label;
  int count = 0;
  int total = 0;
  int paid = 0;

  int get unpaid => total - paid;

  void add(Doc doc) {
    final amount = computeTotals(doc.lines).total;
    count++;
    total += amount;
    if (doc.status == DocStatus.paid) paid += amount;
  }
}

/// 請求書 issued in [year], oldest first. 見積書・納品書・領収書 are left out
/// so the same work is never counted twice.
List<Doc> invoicesInYear(List<Doc> documents, int year) {
  return [
    for (final d in documents)
      if (d.isInvoice && d.issued.year == year) d,
  ]..sort((a, b) {
    final c = a.issueDate.compareTo(b.issueDate);
    return c != 0 ? c : a.number.compareTo(b.number);
  });
}

/// 1月〜12月, always 12 rows.
List<SalesRow> monthlySales(List<Doc> documents, int year) {
  final rows = [for (var m = 1; m <= 12; m++) SalesRow('$m月')];
  for (final d in invoicesInYear(documents, year)) {
    rows[d.issued.month - 1].add(d);
  }
  return rows;
}

/// One row per 取引先, largest 売上 first.
List<SalesRow> customerSales(List<Doc> documents, int year) {
  final rows = <String, SalesRow>{};
  for (final d in invoicesInYear(documents, year)) {
    final name = collapseWhitespace(d.customerName);
    final key = name.isEmpty ? '（取引先なし）' : name;
    rows.putIfAbsent(key, () => SalesRow(key)).add(d);
  }
  return rows.values.toList()..sort((a, b) {
    final c = b.total.compareTo(a.total);
    return c != 0 ? c : a.label.compareTo(b.label);
  });
}

SalesRow sumRows(Iterable<SalesRow> rows, {String label = '合計'}) {
  final sum = SalesRow(label);
  for (final r in rows) {
    sum.count += r.count;
    sum.total += r.total;
    sum.paid += r.paid;
  }
  return sum;
}

/// Years that have a 請求書, plus this year, newest first.
List<int> salesYears(List<Doc> documents, DateTime now) {
  final years = {
    now.year,
    for (final d in documents)
      if (d.isInvoice) d.issued.year,
  }.toList()..sort((a, b) => b.compareTo(a));
  return years;
}

String _cell(Object? value) {
  final text = value?.toString() ?? '';
  if (text.contains(RegExp(r'[",\n\r]'))) {
    return '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

/// 月別 and 取引先別 summary as CSV for Excel (UTF-8 with BOM).
String salesSummaryCsv(List<Doc> documents, int year) {
  final buffer = StringBuffer('\uFEFF');
  void row(List<Object?> cells) =>
      buffer.write('${cells.map(_cell).join(',')}\r\n');
  row(['区分', '名前', '請求書の件数', '売上（税込）', '入金済', '未入金']);
  final months = monthlySales(documents, year);
  for (final r in months) {
    row(['月別', '$year年${r.label}', r.count, r.total, r.paid, r.unpaid]);
  }
  final total = sumRows(months);
  row(['月別', '$year年 合計', total.count, total.total, total.paid, total.unpaid]);
  for (final r in customerSales(documents, year)) {
    row(['取引先別', r.label, r.count, r.total, r.paid, r.unpaid]);
  }
  return buffer.toString();
}
