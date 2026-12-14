import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../errors.dart';
import '../format.dart';
import '../models/models.dart';
import '../plan/limits.dart';
import '../logic/sales_summary.dart';
import '../logic/tax_csv.dart';
import '../services/backup_files.dart';
import '../services/links.dart';
import '../services/share_service.dart';
import '../services/toolbox.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'profile_screen.dart';
import '../widgets/help_button.dart';
import 'guide_screen.dart';
import 'sales_report_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final expires = controller.entitlement.expiresAt;
    final plan = controller.premium && expires != null
        ? 'プレミアム（${PlanLimits.planName(controller.entitlement.productId)}）・${formatJapaneseDate(expires)}まで'
        : controller.premium
        ? 'プレミアム'
        : '無料・取引先 ${controller.customers.length}/${PlanLimits.freeCustomerLimit}・品目 ${controller.items.length}/${PlanLimits.freeItemLimit}・今月の作成 ${controller.documentsCreatedThisMonth}/${PlanLimits.freeDocumentsPerMonth}';
    final profile = controller.profile;

    return Scaffold(
      appBar: AppBar(
        title: const Text('設定'),
        actions: const [
          HelpButton(key: Key('help-settings'), text: HelpTexts.settings),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 32),
        children: [
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  key: const Key('plan-tile'),
                  leading: const Icon(
                    Icons.workspace_premium_outlined,
                    color: AppColors.orange,
                  ),
                  title: const Text(
                    'プラン',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(plan),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => openPremium(context),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('restore-settings'),
                  leading: const Icon(Icons.restore, color: AppColors.slate),
                  title: const Text(
                    '購入を復元',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: const Text('以前の契約をこのiPhoneに復元します'),
                  onTap: () async {
                    await controller.restorePremium();
                    if (!context.mounted) return;
                    if (controller.premium) {
                      showSnack(context, 'プレミアムが有効になりました。');
                    } else if (controller.purchaseError != null) {
                      showSnack(context, controller.purchaseError!);
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            padding: EdgeInsets.zero,
            child: ListTile(
              key: const Key('profile-tile'),
              leading: const Icon(Icons.badge_outlined, color: AppColors.slate),
              title: const Text(
                '自社情報（屋号・住所・振込先・登録番号）',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text(
                profile.isEmpty
                    ? '未設定'
                    : [
                        profile.name,
                        if (profile.registrationNumber.isNotEmpty)
                          '登録番号 ${profile.registrationNumber}',
                      ].join('\n'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ProfileScreen()),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            padding: EdgeInsets.zero,
            child: ListTile(
              key: const Key('line-label-tile'),
              leading: const Icon(
                Icons.view_column_outlined,
                color: AppColors.slate,
              ),
              title: const Text(
                '明細の見出し',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text('${controller.lineLabel.label}（見積書・請求書の明細の列名）'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _pickLineLabel(context),
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            padding: EdgeInsets.zero,
            child: Builder(
              builder: (tileContext) => ListTile(
                key: const Key('export-csv'),
                leading: Icon(
                  controller.premium
                      ? Icons.table_view_outlined
                      : Icons.lock_outline,
                  color: AppColors.slate,
                ),
                title: const Text(
                  '書類の一覧をCSVで書き出す',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: const Text('Excelや会計ソフトに取り込めます（プレミアム）'),
                onTap: () => guard(context, () async {
                  final origin = shareOriginOf(tileContext);
                  if (!controller.premium) {
                    throw const LimitReached(LimitKind.csv);
                  }
                  final path = await controller.exportCsv();
                  await shareFile(
                    path: path,
                    fileName: path.split('/').last,
                    mimeType: 'text/csv',
                    subject: '見積・請求一覧',
                    origin: origin,
                  );
                }),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            key: const Key('premium-tools'),
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  key: const Key('open-sales-report'),
                  leading: Icon(
                    controller.premium
                        ? Icons.bar_chart_outlined
                        : Icons.lock_outline,
                    color: AppColors.slate,
                  ),
                  title: const Text(
                    '売上・未入金の集計',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: const Text('取引先別・月別（プレミアム）'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => guard(context, () async {
                    if (!controller.premium) {
                      throw const LimitReached(LimitKind.report);
                    }
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SalesReportScreen(),
                      ),
                    );
                  }),
                ),
                const Divider(height: 1),
                Builder(
                  builder: (tileContext) => ListTile(
                    key: const Key('export-tax-csv'),
                    leading: Icon(
                      controller.premium
                          ? Icons.request_page_outlined
                          : Icons.lock_outline,
                      color: AppColors.slate,
                    ),
                    title: const Text(
                      '確定申告用の年間売上CSV',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    subtitle: const Text('freee・弥生会計に取り込める形式（プレミアム）'),
                    onTap: () => _exportTaxCsv(context, tileContext),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('backup-icloud'),
                  leading: Icon(
                    controller.premium
                        ? Icons.cloud_upload_outlined
                        : Icons.lock_outline,
                    color: AppColors.slate,
                  ),
                  title: const Text(
                    'iCloud Driveにバックアップ',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: const Text('機種変更のときの引き継ぎに（プレミアム）'),
                  onTap: () => _backup(context),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('restore-backup'),
                  leading: const Icon(
                    Icons.cloud_download_outlined,
                    color: AppColors.slate,
                  ),
                  title: const Text(
                    'バックアップから復元',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: const Text('新しいiPhoneでバックアップファイルを選びます'),
                  onTap: () => _restore(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            key: const Key('toolbox-panel'),
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(14, 14, 14, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '職人の道具箱',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      SizedBox(height: 4),
                      Text(
                        '同じ現場仕事のためのアプリです。',
                        style: TextStyle(color: AppColors.muted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                for (final app in SisterApps.all) ...[
                  const Divider(height: 1),
                  _StoreAppTile(app: app),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            padding: EdgeInsets.zero,
            child: ListTile(
              key: const Key('open-guide'),
              leading: const Icon(
                Icons.menu_book_outlined,
                color: AppColors.orange,
              ),
              title: const Text(
                '使い方ガイドをもう一度見る',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  fullscreenDialog: true,
                  builder: (_) => const GuideScreen(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Panel(
            child: _Block(
              title: '使い方',
              body: '1.「設定」で自社情報（屋号・住所・振込先・登録番号）を登録\n2.「取引先・品目」で宛先と、よく使う作業・材料の単価を登録\n3.「書類」の「新規作成」で見積書を作り、「品目から追加」で数量を入れる\n4. PDFを確認して、LINEやメールで送る\n5. 受注したら「この見積書から請求書を作る」で1タップ、入金されたら「入金済」に',
            ),
          ),
          const SizedBox(height: 10),
          const Panel(
            child: _Block(
              title: '消費税の計算',
              body: '単価は税抜で入力します。消費税は書類ごと・税率ごとに合計してから1回だけ計算し、1円未満は切り捨てます（インボイス制度の端数処理）。登録番号を入れると、書類に印字されます。',
            ),
          ),
          const SizedBox(height: 10),
          const Panel(
            child: _Block(
              title: 'データの保存場所',
              body: '書類・取引先・品目・自社情報はこのiPhoneの中だけに保存されます。アカウントは不要で、運営のサーバーには送りません。\n\niPhoneのバックアップをオンにしている場合、Appleのバックアップに含まれることがあります。アプリを削除すると、データも消えます。\n\n「iCloud Driveにバックアップ」を使うと、選んだ場所（iCloud Driveなど）に1つのファイルとして保存されます。新しいiPhoneでは「バックアップから復元」でそのファイルを選んでください。',
            ),
          ),
          const SizedBox(height: 10),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _LinkTile(label: '利用規約（Apple標準EULA）', url: AppLinks.appleEula),
                const Divider(height: 1),
                _LinkTile(label: 'プライバシーポリシー', url: AppLinks.privacy),
                const Divider(height: 1),
                _LinkTile(label: 'サポート', url: AppLinks.support),
                const Divider(height: 1),
                _LinkTile(
                  label: 'サブスクリプションの管理',
                  url: AppLinks.manageSubscriptions,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Panel(
            child: _Block(
              title: 'バージョン',
              body: '${AppInfo.name} ${AppInfo.version}',
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({required this.label, required this.url});

  final String label;
  final String url;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(label),
      trailing: const Icon(Icons.open_in_new, size: 20),
      onTap: () async {
        final ok = await openExternal(url);
        if (!ok && context.mounted) showSnack(context, 'ページを開けませんでした。');
      },
    );
  }
}

class _StoreAppTile extends StatelessWidget {
  const _StoreAppTile({required this.app});

  final SisterApp app;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: Key('toolbox-${app.id}'),
      title: Text(app.name),
      subtitle: Text(app.blurb),
      trailing: const Icon(Icons.open_in_new, size: 20),
      onTap: () async {
        final ok = await openExternal(app.storeUrl);
        if (!ok && context.mounted) showSnack(context, 'ページを開けませんでした。');
      },
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(body, style: const TextStyle(height: 1.5)),
      ],
    );
  }
}

Future<void> _pickLineLabel(BuildContext context) async {
  final controller = AppScope.of(context);
  final picked = await showModalBottomSheet<LineLabel>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 4),
            child: Text(
              '明細の見出し',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              '入力画面とPDFの明細の列名が変わります。',
              style: TextStyle(color: AppColors.muted),
            ),
          ),
          for (final option in LineLabel.values)
            ListTile(
              key: Key('line-label-${option.key}'),
              title: Text(
                option.label,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: option == LineLabel.item
                  ? const Text('PDFでは「品目・内容」（これまでどおり）')
                  : null,
              trailing: option == controller.lineLabel
                  ? const Icon(Icons.check, color: AppColors.orange)
                  : null,
              onTap: () => Navigator.pop(sheetContext, option),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  await guard(context, () => controller.setLineLabel(picked));
}


Future<void> _exportTaxCsv(BuildContext context, BuildContext tileContext) async {
  final controller = AppScope.of(context);
  if (!controller.premium) {
    await openPremium(context, reason: LimitKind.taxCsv);
    return;
  }
  final origin = shareOriginOf(tileContext);
  final years = salesYears(controller.documents, controller.now);
  var year = years.first;
  final picked = await showModalBottomSheet<(int, TaxCsvFormat)>(
    context: context,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '確定申告用の年間売上CSV',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              const Text(
                'その年（1月〜12月）の請求書を、売上（売掛金／売上高・税込）として書き出します。',
                style: TextStyle(color: AppColors.muted, height: 1.4),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  for (final y in years)
                    ChoiceChip(
                      key: Key('tax-year-$y'),
                      label: Text('$y年'),
                      selected: y == year,
                      onSelected: (_) => setSheet(() => year = y),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              for (final format in TaxCsvFormat.values) ...[
                OutlinedButton(
                  key: Key('tax-format-${format.key}'),
                  onPressed: () => Navigator.pop(sheetContext, (year, format)),
                  child: Text(format.label),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  await guard(context, () async {
    final path = await controller.exportTaxCsv(picked.$1, picked.$2);
    await shareFile(
      path: path,
      fileName: path.split('/').last,
      mimeType: 'text/csv',
      subject: '年間売上 ${picked.$1}年',
      origin: origin,
    );
  });
}

Future<void> _backup(BuildContext context) async {
  final controller = AppScope.of(context);
  var saved = false;
  await guard(context, () async {
    if (!controller.premium) throw const LimitReached(LimitKind.backup);
    final path = await controller.exportBackup();
    saved = await const BackupFiles().save(path);
  });
  if (saved && context.mounted) {
    showSnack(context, 'バックアップを保存しました。新しいiPhoneでは「バックアップから復元」で選んでください。');
  }
}

Future<void> _restore(BuildContext context) async {
  final controller = AppScope.of(context);
  String? text;
  try {
    text = await const BackupFiles().open();
  } catch (_) {
    if (context.mounted) showSnack(context, 'ファイルを読み込めませんでした。');
    return;
  }
  if (text == null || !context.mounted) return;
  final source = text;
  var ok = false;
  await guard(context, () async {
    final summary = controller.inspectBackup(source);
    final when = summary.createdAt == null
        ? ''
        : '（${formatJapaneseDate(summary.createdAt!)}作成）';
    ok = await confirmAction(
      context,
      title: 'バックアップから復元しますか？',
      body:
          'このiPhoneのデータを、バックアップ$whenの取引先${summary.customers}件・品目${summary.items}件・書類${summary.documents}件に置き換えます。今のデータは消えます。',
      confirmLabel: '復元する',
    );
  });
  if (!ok || !context.mounted) return;
  final done = await guard(context, () async {
    await controller.restoreBackup(source);
  });
  if (done && context.mounted) showSnack(context, '復元しました。');
}
