import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../errors.dart';
import '../format.dart';
import '../logic/sales_summary.dart';
import '../services/share_service.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// 取引先別・月別の売上と未入金 (premium). Counts 請求書 only, 税込.
class SalesReportScreen extends StatefulWidget {
  const SalesReportScreen({super.key});

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  int? _year;
  var _byCustomer = false;

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final years = salesYears(controller.documents, controller.now);
    final year = _year ?? years.first;
    final rows = _byCustomer
        ? customerSales(controller.documents, year)
        : monthlySales(controller.documents, year);
    final total = sumRows(
      _byCustomer ? rows : monthlySales(controller.documents, year),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('売上・未入金の集計'),
        actions: [
          Builder(
            builder: (buttonContext) => IconButton(
              key: const Key('share-sales-csv'),
              tooltip: 'CSVで書き出す',
              icon: const Icon(Icons.ios_share),
              onPressed: () => guard(context, () async {
                final origin = shareOriginOf(buttonContext);
                if (!controller.premium) {
                  throw const LimitReached(LimitKind.report);
                }
                final path = await controller.exportSalesSummary(year);
                await shareFile(
                  path: path,
                  fileName: path.split('/').last,
                  mimeType: 'text/csv',
                  subject: '売上集計 $year年',
                  origin: origin,
                );
              }),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
        children: [
          Row(
            children: [
              IconButton(
                key: const Key('year-prev'),
                onPressed: years.indexOf(year) < years.length - 1
                    ? () => setState(
                        () => _year = years[years.indexOf(year) + 1],
                      )
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  '$year年（1月〜12月）',
                  key: const Key('report-year'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                key: const Key('year-next'),
                onPressed: years.indexOf(year) > 0
                    ? () => setState(
                        () => _year = years[years.indexOf(year) - 1],
                      )
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Panel(
            child: Column(
              children: [
                _Line('売上（税込）', formatYen(total.total), strong: true),
                const SizedBox(height: 4),
                _Line('入金済', formatYen(total.paid)),
                const SizedBox(height: 4),
                _Line(
                  '未入金',
                  formatYen(total.unpaid),
                  color: total.unpaid > 0 ? AppColors.danger : null,
                ),
                const SizedBox(height: 4),
                _Line('請求書', '${total.count}件'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              key: const Key('report-mode'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('月別')),
                ButtonSegment(value: true, label: Text('取引先別')),
              ],
              selected: {_byCustomer},
              onSelectionChanged: (v) => setState(() => _byCustomer = v.first),
            ),
          ),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            const Panel(
              child: Text(
                'この年の請求書はまだありません。',
                style: TextStyle(color: AppColors.muted),
              ),
            )
          else
            Panel(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _RowTile(row: rows[i]),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 10),
          const Text(
            '請求書の発行日で集計しています（税込）。見積書・納品書・領収書は数えません。「入金済」にした請求書が入金済に入ります。',
            style: TextStyle(color: AppColors.muted, fontSize: 12.5, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value, {this.strong = false, this.color});

  final String label;
  final String value;
  final bool strong;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontWeight: strong ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: strong ? 20 : 15,
            fontWeight: FontWeight.w800,
            color: color ?? AppColors.slate,
          ),
        ),
      ],
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.row});

  final SalesRow row;

  @override
  Widget build(BuildContext context) {
    final empty = row.count == 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: empty ? AppColors.muted : null,
                  ),
                ),
              ),
              Text(
                empty ? '—' : formatYen(row.total),
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15.5,
                  color: empty ? AppColors.muted : AppColors.slate,
                ),
              ),
            ],
          ),
          if (!empty) ...[
            const SizedBox(height: 2),
            Text(
              '${row.count}件・入金済 ${formatYen(row.paid)}・未入金 ${formatYen(row.unpaid)}',
              style: TextStyle(
                fontSize: 12.5,
                color: row.unpaid > 0 ? AppColors.danger : AppColors.muted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
