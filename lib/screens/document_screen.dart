import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../app_scope.dart';
import '../errors.dart';
import '../format.dart';
import '../models/models.dart';
import '../plan/limits.dart';
import '../services/review_ask.dart';
import '../services/seal_picker.dart';
import '../services/share_service.dart';
import '../state/app_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/invoice_merge.dart';
import 'editor_screen.dart';
import '../widgets/help_button.dart';

/// One document: A4 PDF preview, share, status, edit, 見積→請求.
class DocumentScreen extends StatefulWidget {
  const DocumentScreen({required this.documentId, super.key});

  final String documentId;

  @override
  State<DocumentScreen> createState() => _DocumentScreenState();
}

class _DocumentScreenState extends State<DocumentScreen> {
  String? _previewKey;
  Future<Uint8List?>? _preview;

  String _signature(AppController controller, Doc doc) {
    return jsonEncode([
      doc.toJson(),
      controller.profile.toJson(),
      controller.premium,
      controller.seal?.length ?? 0,
    ]);
  }

  Future<Uint8List?> _render(AppController controller, Doc doc) async {
    try {
      final pdf = await controller.pdfBytesFor(doc);
      await for (final page in Printing.raster(
        pdf,
        pages: const [0],
        dpi: 170,
      )) {
        return await page.toPng();
      }
    } catch (_) {
      // Sharing still works without the preview.
    }
    return null;
  }

  Future<void> _share(BuildContext buttonContext, Doc doc) async {
    final controller = AppScope.of(context);
    final origin = shareOriginOf(buttonContext);
    final ok = await guard(context, () async {
      final path = await controller.exportPdf(doc);
      await shareFile(
        path: path,
        fileName: controller.fileNameFor(doc, 'pdf'),
        mimeType: 'application/pdf',
        subject: '${doc.kind.label} ${doc.number}',
        origin: origin,
      );
    });
    if (!ok || !mounted) return;
    const ReviewAsk().pdfShared();
    final current = controller.documentById(doc.id);
    if (current != null && current.status == DocStatus.unsent) {
      showSnack(
        context,
        '送ったら「送付済」にしておきましょう。',
        action: SnackBarAction(
          label: '送付済にする',
          onPressed: () => controller.setStatus(doc.id, DocStatus.sent),
        ),
      );
    }
  }

  Future<void> _convert(Doc doc) async {
    final controller = AppScope.of(context);
    final open = controller.openInvoicesLike(doc, month: controller.now);
    Doc? target;
    if (open.isNotEmpty) {
      final choice = await askAddToExisting(
        context,
        controller,
        open,
        customerName: '${doc.customerName} ${doc.honorific}'.trim(),
      );
      if (choice == null || !mounted) return;
      target = choice.invoice;
    }
    Doc? invoice;
    await guard(context, () async {
      invoice = target == null
          ? await controller.convertToInvoice(doc.id)
          : await controller.addEstimateToInvoice(doc.id, target.id);
    });
    if (invoice == null || !mounted) return;
    showSnack(
      context,
      target == null
          ? '請求書 ${invoice!.number} を作りました。'
          : '${invoice!.number} に明細を追加しました。',
      atTop: true,
    );
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => DocumentScreen(documentId: invoice!.id),
      ),
    );
  }

  void _addLines(Doc doc) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditorScreen(initial: doc, addLine: true),
      ),
    );
  }

  Future<void> _combine(Doc doc, int after) async {
    final controller = AppScope.of(context);
    final ok = await confirmAction(
      context,
      title: '行をまとめますか？',
      body:
          '現場・住所、品目、施工内容、単価がすべて同じ行を1行にして、日付を並べて書きます（${doc.lines.length}行→$after行）。金額は変わりません。現場が違う行はそのままです。',
      confirmLabel: 'まとめる',
      destructive: false,
    );
    if (!ok || !mounted) return;
    final done = await guard(context, () async {
      await controller.combineSameSiteLines(doc.id);
    });
    if (done && mounted) showSnack(context, '行をまとめました。');
  }

  Future<void> _merge(Doc doc) async {
    final controller = AppScope.of(context);
    final candidates = controller.mergeCandidates(doc.id);
    if (candidates.isEmpty) return;
    final picked = await pickInvoicesToMerge(
      context,
      controller,
      doc,
      candidates,
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final numbers = [
      for (final d in candidates)
        if (picked.contains(d.id)) d.number,
    ].join('・');
    final ok = await confirmAction(
      context,
      title: '請求書をまとめますか？',
      body: '$numbers の明細を ${doc.number} に移して、$numbers は削除します。明細は消えません。',
      confirmLabel: 'まとめる',
      destructive: false,
    );
    if (!ok || !mounted) return;
    Doc? merged;
    await guard(context, () async {
      merged = await controller.mergeInvoices(doc.id, picked);
    });
    if (merged == null || !mounted) return;
    showSnack(
      context,
      '${merged!.number} にまとめました（明細${merged!.lines.length}行）。',
    );
  }

  Future<void> _createFrom(Doc doc, DocKind kind) async {
    final controller = AppScope.of(context);
    Doc? created;
    await guard(context, () async {
      created = await controller.createFromDocument(doc.id, kind);
    });
    if (created == null || !mounted) return;
    showSnack(context, '${kind.label} ${created!.number} を作りました。', atTop: true);
    _open(created!.id);
  }

  Future<void> _addPhotos(Doc doc) async {
    final controller = AppScope.of(context);
    await guard(context, () async {
      if (!controller.premium) throw const LimitReached(LimitKind.photos);
      final room = PlanLimits.maxPhotosPerDocument - doc.photos.length;
      if (room <= 0) {
        throw const InvalidInput(
          '写真は1つの書類に${PlanLimits.maxPhotosPerDocument}枚までです。',
        );
      }
      final images = await const SealPicker().pickPhotos(room);
      if (images.isEmpty) return;
      final added = await controller.addPhotos(doc.id, images);
      if (mounted && added > 0) {
        showSnack(context, '写真を$added枚添付しました。PDFの最後のページに入ります。');
      }
    });
  }

  Future<void> _removePhoto(Doc doc, String name) async {
    final controller = AppScope.of(context);
    final ok = await confirmAction(
      context,
      title: '写真を外しますか？',
      body: 'この書類から写真を外します。',
      confirmLabel: '外す',
    );
    if (!ok || !mounted) return;
    await guard(context, () => controller.removePhoto(doc.id, name));
  }

  void _open(String id) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DocumentScreen(documentId: id)),
    );
  }

  Future<void> _delete(Doc doc) async {
    final controller = AppScope.of(context);
    final ok = await confirmAction(
      context,
      title: '${doc.kind.label}を削除しますか？',
      body: '${doc.number}（${doc.customerName}）を削除します。元に戻せません。',
      confirmLabel: '削除',
    );
    if (!ok || !mounted) return;
    final navigator = Navigator.of(context);
    final done = await guard(context, () => controller.deleteDocument(doc.id));
    if (done) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final doc = controller.documentById(widget.documentId);
    if (doc == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('この書類は削除されました。')),
      );
    }
    final key = _signature(controller, doc);
    if (key != _previewKey) {
      _previewKey = key;
      _preview = _render(controller, doc);
    }
    final totals = controller.totalsFor(doc);
    final estimate = doc.kind == DocKind.estimate;
    final converted = doc.convertedId == null
        ? null
        : controller.documentById(doc.convertedId!);
    final source = doc.sourceId == null
        ? null
        : controller.documentById(doc.sourceId!);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(doc.kind.label),
            Text(
              doc.number,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFFC9D2D8),
              ),
            ),
          ],
        ),
        actions: [
          const HelpButton(key: Key('help-document'), text: HelpTexts.document),
          IconButton(
            key: const Key('edit-document'),
            tooltip: '編集',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => EditorScreen(initial: doc),
              ),
            ),
            icon: const Icon(Icons.edit_outlined),
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'delete') _delete(doc);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'delete', child: Text('削除')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
        children: [
          Panel(
            padding: const EdgeInsets.all(6),
            child: AspectRatio(
              aspectRatio: 210 / 297,
              child: FutureBuilder<Uint8List?>(
                future: _preview,
                builder: (context, snapshot) {
                  final png = snapshot.data;
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (png == null) {
                    return const Center(
                      child: Text(
                        'プレビューを表示できませんでした',
                        style: TextStyle(color: AppColors.muted),
                      ),
                    );
                  }
                  return Image.memory(
                    png,
                    key: const Key('pdf-preview'),
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${doc.customerName} ${doc.honorific}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                formatYen(totals.total),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.slate,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Builder(
            builder: (buttonContext) => FilledButton.icon(
              key: const Key('share-pdf'),
              onPressed: () => _share(buttonContext, doc),
              icon: const Icon(Icons.ios_share),
              label: const Text('PDFを送る（LINE・メールなど）'),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: const Key('add-lines'),
            onPressed: () => _addLines(doc),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.orange,
              minimumSize: const Size.fromHeight(56),
              textStyle: const TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            icon: const Icon(Icons.add_circle_outline),
            label: Text('この${doc.kind.label}に日付・現場の行を追加'),
          ),
          if (controller.combinedLineCount(doc.id) case final n?) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('combine-lines'),
              onPressed: () => _combine(doc, n),
              icon: const Icon(Icons.compress),
              label: Text('同じ現場・品目の行を1行にまとめる（${doc.lines.length}行→$n行）'),
            ),
          ],
          if (doc.isUnpaid &&
              controller.mergeCandidates(doc.id).isNotEmpty) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('merge-invoices'),
              onPressed: () => _merge(doc),
              icon: const Icon(Icons.call_merge),
              label: Text(
                '同じ取引先の請求書をまとめる（${controller.mergeCandidates(doc.id).length}件）',
              ),
            ),
          ],
          if (estimate) ...[
            const SizedBox(height: 10),
            if (converted != null)
              OutlinedButton.icon(
                key: const Key('open-invoice'),
                onPressed: () => _open(converted.id),
                icon: const Icon(Icons.receipt_long_outlined),
                label: Text('請求書 ${converted.number} を開く'),
              )
            else
              FilledButton.icon(
                key: const Key('convert-invoice'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.orange,
                ),
                onPressed: () => _convert(doc),
                icon: const Icon(Icons.receipt_long),
                label: const Text('この見積書から請求書を作る'),
              ),
          ],
          if (source != null)
            TextButton(
              onPressed: () => _open(source.id),
              child: Text('元の${source.kind.label} ${source.number} を開く'),
            ),
          if (!doc.kind.premiumOnly) ...[
            const SectionTitle('この書類から作る'),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('make-delivery'),
                    onPressed: () => _createFrom(doc, DocKind.delivery),
                    icon: Icon(
                      controller.premium
                          ? Icons.local_shipping_outlined
                          : Icons.lock_outline,
                    ),
                    label: const Text('納品書'),
                  ),
                ),
                if (doc.isInvoice) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('make-receipt'),
                      onPressed: () => _createFrom(doc, DocKind.receipt),
                      icon: Icon(
                        controller.premium
                            ? Icons.receipt_outlined
                            : Icons.lock_outline,
                      ),
                      label: const Text('領収書'),
                    ),
                  ),
                ],
              ],
            ),
            for (final d in controller.derivedFrom(doc.id))
              TextButton(
                onPressed: () => _open(d.id),
                child: Text('${d.kind.label} ${d.number} を開く'),
              ),
          ],
          SectionTitle(
            '現場写真',
            trailing: Text(
              '${doc.photos.length}/${PlanLimits.maxPhotosPerDocument}枚',
              style: const TextStyle(color: AppColors.muted),
            ),
          ),
          if (doc.photos.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final name in doc.photos)
                    _PhotoThumb(
                      key: Key('photo-\$name'),
                      name: name,
                      onRemove: () => _removePhoto(doc, name),
                    ),
                ],
              ),
            ),
          OutlinedButton.icon(
            key: const Key('add-photos'),
            onPressed: doc.photos.length >= PlanLimits.maxPhotosPerDocument
                ? null
                : () => _addPhotos(doc),
            icon: Icon(
              controller.premium
                  ? Icons.add_photo_alternate_outlined
                  : Icons.lock_outline,
            ),
            label: const Text('写真を添付（PDFの最後に入ります）'),
          ),
          const SectionTitle('状態'),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<DocStatus>(
              key: const Key('status'),
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(
                  value: DocStatus.unsent,
                  label: Text('未送付'),
                ),
                const ButtonSegment(value: DocStatus.sent, label: Text('送付済')),
                if (doc.isInvoice)
                  const ButtonSegment(
                    value: DocStatus.paid,
                    label: Text('入金済'),
                  ),
              ],
              selected: {doc.status},
              onSelectionChanged: (value) => guard(
                context,
                () => controller.setStatus(doc.id, value.first),
              ),
            ),
          ),
          if (doc.status == DocStatus.paid && doc.paidDate != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text(
                '入金日 ${formatDate(parseDayKey(doc.paidDate!))}',
                style: const TextStyle(color: AppColors.muted),
              ),
            ),
          if (!controller.premium) ...[
            const SizedBox(height: 14),
            Panel(
              color: AppColors.greySoft,
              child: InkWell(
                onTap: () => openPremium(context),
                child: const Text(
                  '無料プランのPDFには、下に小さく「${PlanLimits.freeFooter}」と入ります。プレミアムなら表示なし・印影/ロゴも入れられます。',
                  style: TextStyle(fontSize: 13, height: 1.45),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PhotoThumb extends StatelessWidget {
  const _PhotoThumb({required this.name, required this.onRemove, super.key});

  final String name;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    return SizedBox(
      width: 96,
      height: 96,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: FutureBuilder<Uint8List?>(
                future: controller.photoBytes(name),
                builder: (context, snapshot) {
                  final bytes = snapshot.data;
                  if (bytes == null) {
                    return Container(color: AppColors.greySoft);
                  }
                  return Image.memory(bytes, fit: BoxFit.cover);
                },
              ),
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onRemove,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close, size: 18, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
