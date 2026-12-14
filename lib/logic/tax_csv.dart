import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

import '../models/models.dart';
import 'sales_summary.dart';
import 'totals.dart';

/// 確定申告用の年間売上CSV.
enum TaxCsvFormat {
  freee('freee', 'freee（取引のインポート）'),
  yayoi('yayoi', '弥生会計（仕訳日記帳のインポート）');

  const TaxCsvFormat(this.key, this.label);

  final String key;
  final String label;
}

String _cell(Object? value) {
  final text = value?.toString() ?? '';
  if (text.contains(RegExp(r'[",\n\r]'))) {
    return '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _date(DateTime d) => '${d.year}/${_two(d.month)}/${_two(d.day)}';

String _memo(Doc d) {
  final title = d.title.trim();
  return title.isEmpty ? d.number : '${d.number} $title';
}

String _freeeTax(TaxRate rate) => switch (rate) {
  TaxRate.ten => '課税売上10%',
  TaxRate.eight => '課税売上8%（軽）',
  TaxRate.exempt => '非課売上',
};

String _yayoiTax(TaxRate rate) => switch (rate) {
  TaxRate.ten => '課税売上込10%',
  TaxRate.eight => '課税売上込軽減8%',
  TaxRate.exempt => '非課売上',
};

const freeeHeader = [
  '収支区分',
  '管理番号',
  '発生日',
  '決済期日',
  '取引先',
  '勘定科目',
  '税区分',
  '金額',
  '税計算区分',
  '税額',
  '備考',
  '品目',
  '部門',
  'メモタグ（複数指定可、カンマ区切り）',
  '決済日',
  '決済口座',
  '決済金額',
];

/// freee 取引のインポート: one 収入 取引 per 請求書 (売上高, 税込・内税), one
/// 明細 row per tax rate. 決済 is left empty so freee books it as 未決済
/// (売掛金). UTF-8 with BOM.
String freeeCsv(List<Doc> documents, int year) {
  final buffer = StringBuffer('\uFEFF');
  buffer.write('${freeeHeader.map(_cell).join(',')}\r\n');
  for (final d in invoicesInYear(documents, year)) {
    final totals = computeTotals(d.lines);
    var first = true;
    for (final b in totals.buckets) {
      final amount = b.base + b.tax;
      if (amount == 0) continue;
      final row = <Object?>[
        first ? '収入' : '',
        first ? d.number : '',
        first ? _date(d.issued) : '',
        first && d.due != null ? _date(d.due!) : '',
        first ? d.customerName : '',
        '売上高',
        _freeeTax(b.rate),
        amount,
        '内税',
        b.tax,
        _memo(d),
        '',
        '',
        '',
        '',
        '',
        '',
      ];
      buffer.write('${row.map(_cell).join(',')}\r\n');
      first = false;
    }
  }
  return buffer.toString();
}

/// 弥生会計 仕訳日記帳 (弥生インポート形式, 25列, 見出しなし): 売掛金 / 売上高
/// (税込) per 請求書 and tax rate, dated on the 発行日.
String yayoiCsv(List<Doc> documents, int year) {
  final buffer = StringBuffer();
  for (final d in invoicesInYear(documents, year)) {
    final totals = computeTotals(d.lines);
    for (final b in totals.buckets) {
      final amount = b.base + b.tax;
      if (amount == 0) continue;
      var memo = '${d.customerName} ${_memo(d)}'.trim();
      if (memo.length > 32) memo = memo.substring(0, 32);
      final row = <Object?>[
        '2000',
        '',
        '',
        _date(d.issued),
        '売掛金',
        '',
        '',
        '対象外',
        amount,
        0,
        '売上高',
        '',
        '',
        _yayoiTax(b.rate),
        amount,
        b.tax,
        memo,
        '',
        '',
        0,
        '',
        '',
        0,
        0,
        'no',
      ];
      buffer.write('${row.map(_cell).join(',')}\r\n');
    }
  }
  return buffer.toString();
}

/// Shift_JIS for 弥生. Characters Shift_JIS cannot hold become '?'.
Uint8List shiftJisBytes(String text) {
  final out = <int>[];
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    try {
      final bytes = shiftJis.encode(char);
      // The encoder does not throw for characters it cannot map, so check
      // that the bytes read back as the same character.
      if (shiftJis.decode(bytes) == char) {
        out.addAll(bytes);
      } else {
        out.add(0x3F);
      }
    } catch (_) {
      out.add(0x3F);
    }
  }
  return Uint8List.fromList(out);
}

Uint8List taxCsvBytes(List<Doc> documents, int year, TaxCsvFormat format) {
  switch (format) {
    case TaxCsvFormat.freee:
      return Uint8List.fromList(utf8.encode(freeeCsv(documents, year)));
    case TaxCsvFormat.yayoi:
      return shiftJisBytes(yayoiCsv(documents, year));
  }
}
