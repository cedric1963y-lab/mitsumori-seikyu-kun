import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/repository.dart';
import '../errors.dart';
import '../format.dart';
import '../ids.dart';
import '../logic/combine_lines.dart';
import '../logic/csv.dart';
import '../logic/sales_summary.dart';
import '../logic/tax_csv.dart';
import '../logic/totals.dart';
import '../models/models.dart';
import '../plan/entitlement.dart';
import '../plan/trial_tip.dart';
import '../plan/limits.dart';
import '../services/pdf_document.dart';
import '../services/purchase_gateway.dart';

enum PurchasePhase { idle, pending, error }

enum DocFilter { all, estimates, invoices }

class AppController extends ChangeNotifier {
  AppController({
    required this.repository,
    required this.purchases,
    Future<ByteData> Function()? loadFont,
    Future<ByteData> Function()? loadBoldFont,
    DateTime Function()? now,
    this.demoPremium = false,
  }) : _loadFont = loadFont ?? _loadBundledFont,
       _loadBoldFont = loadBoldFont ?? _loadBundledBoldFont,
       _now = now ?? DateTime.now;

  final Repository repository;
  final PurchaseGateway purchases;
  final Future<ByteData> Function() _loadFont;
  final Future<ByteData> Function() _loadBoldFont;
  final DateTime Function() _now;

  /// Debug builds only: shows the premium state for store screenshots.
  final bool demoPremium;

  BusinessProfile profile = const BusinessProfile();

  /// 明細の見出し (設定). [LineLabel.item] keeps the original wording.
  LineLabel lineLabel = LineLabel.item;

  /// True once the first-launch guide was shown (or skipped).
  bool guideSeen = false;
  List<Customer> customers = [];
  List<Item> items = [];
  List<Doc> documents = [];
  Uint8List? seal;
  Entitlement entitlement = const Entitlement();
  PurchasePhase purchasePhase = PurchasePhase.idle;
  String? purchaseError;
  List<StoreProduct> storeProducts = [];

  /// Last number used per `PREFIX-YEAR`, for example `{'INV-2026': 12}`.
  Map<String, int> _counters = {};

  /// New documents created per month (`YYYY-MM`). Deleting a document does
  /// not give the free allowance back.
  Map<String, int> _created = {};
  ByteData? _font;
  ByteData? _boldFont;

  DateTime get now => _now();

  bool get premium => demoPremium || entitlement.isActiveAt(_now());

  bool get canAddCustomer =>
      PlanLimits.canAddCustomer(premium: premium, count: customers.length);

  bool get canAddItem =>
      PlanLimits.canAddItem(premium: premium, count: items.length);

  String get _monthKey => dayKey(_now()).substring(0, 7);

  int get documentsCreatedThisMonth => _created[_monthKey] ?? 0;

  /// Free documents left this month, or null on premium.
  int? get freeDocumentsLeft => premium
      ? null
      : (PlanLimits.freeDocumentsPerMonth - documentsCreatedThisMonth).clamp(
          0,
          PlanLimits.freeDocumentsPerMonth,
        );

  bool get canCreateDocument => PlanLimits.canCreateDocument(
    premium: premium,
    createdThisMonth: documentsCreatedThisMonth,
  );

  String priceFor(String productId) {
    for (final product in storeProducts) {
      if (product.id == productId) return product.priceLabel;
    }
    return PlanLimits.priceLabelFor(productId);
  }

  /// `1週間` when the App Store offers this Apple ID the free trial.
  /// Before StoreKit prices load, the Japan fallback also includes the trial.
  String? trialFor(String productId) {
    for (final product in storeProducts) {
      if (product.id == productId) return product.trialLabel;
    }
    if (storeProducts.isEmpty) return PlanLimits.freeTrialLabel;
    return null;
  }

  Future<void> load() async {
    await _loadData();
    try {
      await purchases.start(_onPurchase);
      await _applyStoreSubscriptions();
    } catch (_) {
      // Documents still work when StoreKit cannot start.
    }
    notifyListeners();
  }

  Future<void> _loadData() async {
    await repository.init();
    customers = await repository.loadCustomers();
    items = await repository.loadItems();
    documents = await repository.loadDocuments();
    seal = await repository.loadSeal();
    entitlement = await repository.loadEntitlement();
    final settings = await repository.loadSettings();
    profile = BusinessProfile.fromJson(settings['profile']);
    lineLabel = LineLabel.fromKey(settings['lineLabel']);
    guideSeen = settings['guideSeen'] == true;
    trialTipShown = settings['trialTipShown'] == true;
    _counters = _intMap(settings['counters']);
    _created = _intMap(settings['created']);
  }

  static Map<String, int> _intMap(Object? raw) {
    if (raw is! Map) return {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is int)
          entry.key as String: entry.value as int,
    };
  }

  Future<void> _applyStoreSubscriptions() async {
    final found = await purchases.currentSubscriptions();
    if (found == null) return;
    final active = activeSubscription(found, _now());
    entitlement = active == null
        ? const Entitlement()
        : Entitlement(
            productId: active.productId,
            expiresAt: active.expiresAt,
            purchasedAt: active.purchasedAt,
          );
    await repository.saveEntitlement(entitlement);
  }

  Future<void> _saveSettings() {
    return repository.saveSettings({
      'profile': profile.toJson(),
      'counters': _counters,
      'created': _created,
      if (lineLabel != LineLabel.item) 'lineLabel': lineLabel.key,
      if (guideSeen) 'guideSeen': true,
      if (trialTipShown) 'trialTipShown': true,
    });
  }

  Future<void> markGuideSeen() async {
    if (guideSeen) return;
    guideSeen = true;
    try {
      await _saveSettings();
    } catch (_) {
      // The guide is only a convenience; never block the app on it.
    }
  }

  /// The one-time tip for people in the free trial was already shown.
  bool trialTipShown = false;

  bool get shouldShowTrialTip => TrialTip.shouldShow(
    entitlement: entitlement,
    now: _now(),
    alreadyShown: trialTipShown,
  );

  Future<void> markTrialTipShown() async {
    if (trialTipShown) return;
    trialTipShown = true;
    try {
      await _saveSettings();
    } catch (_) {
      // A missed save at worst shows the tip once more; never block the app.
    }
  }

  Future<void> setLineLabel(LineLabel label) async {
    lineLabel = label;
    await _saveSettings();
    notifyListeners();
  }

  // ---------------------------------------------------------------- profile

  Future<void> saveProfile(BusinessProfile draft) async {
    final number = normalizeRegistrationNumber(draft.registrationNumber);
    if (number == null) {
      throw const InvalidInput('登録番号は「T」と13桁の数字で入力してください（例: T1234567890123）。');
    }
    profile = BusinessProfile(
      name: _requiredLine(draft.name, '屋号または氏名', 40),
      postalCode: _optionalLine(draft.postalCode, 10),
      address: _optionalText(draft.address, 80, maxLines: 2),
      phone: _optionalLine(draft.phone, 20),
      email: _optionalLine(draft.email, 60),
      bank: _optionalText(draft.bank, 120, maxLines: 3),
      registrationNumber: number,
      representative: _optionalLine(draft.representative, 30),
    );
    await _saveSettings();
    notifyListeners();
  }

  /// 印影 / ロゴ is a premium feature. [png] is already downscaled.
  Future<void> setSeal(Uint8List png) async {
    if (!premium) throw const LimitReached(LimitKind.seal);
    if (png.isEmpty) throw const InvalidInput('画像を読み込めませんでした。');
    await repository.saveSeal(png);
    seal = png;
    notifyListeners();
  }

  Future<void> removeSeal() async {
    await repository.saveSeal(null);
    seal = null;
    notifyListeners();
  }

  // -------------------------------------------------------------- customers

  Customer? customerById(String id) {
    for (final c in customers) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<Customer> addCustomer({
    required String name,
    String honorific = '御中',
    String address = '',
  }) async {
    if (!canAddCustomer) throw const LimitReached(LimitKind.customers);
    final customer = Customer(
      id: createId(),
      name: _requiredLine(name, '取引先名', 40),
      honorific: honorific == '様' ? '様' : '御中',
      address: _optionalText(address, 80, maxLines: 2),
      createdAt: _now(),
    );
    customers = [...customers, customer];
    await repository.saveCustomers(customers);
    notifyListeners();
    return customer;
  }

  Future<void> updateCustomer({
    required String id,
    required String name,
    String honorific = '御中',
    String address = '',
  }) async {
    final index = customers.indexWhere((c) => c.id == id);
    if (index < 0) throw const InvalidInput('取引先が見つかりません。');
    customers = [...customers]
      ..[index] = customers[index].copyWith(
        name: _requiredLine(name, '取引先名', 40),
        honorific: honorific == '様' ? '様' : '御中',
        address: _optionalText(address, 80, maxLines: 2),
      );
    await repository.saveCustomers(customers);
    notifyListeners();
  }

  /// Documents keep their own copy of the customer name and stay.
  Future<void> deleteCustomer(String id) async {
    customers = customers.where((c) => c.id != id).toList();
    await repository.saveCustomers(customers);
    notifyListeners();
  }

  int documentCountForCustomer(String id) =>
      documents.where((d) => d.customerId == id).length;

  // ------------------------------------------------------------------ items

  Future<Item> addItem({
    required String name,
    required String unit,
    required int unitPrice,
    TaxRate taxRate = TaxRate.ten,
  }) async {
    if (!canAddItem) throw const LimitReached(LimitKind.items);
    final item = Item(
      id: createId(),
      name: _requiredLine(name, '品目名', 40),
      unit: _requiredLine(unit, '単位', 6),
      unitPrice: _price(unitPrice),
      taxRate: taxRate,
      createdAt: _now(),
    );
    items = [...items, item];
    await repository.saveItems(items);
    notifyListeners();
    return item;
  }

  Future<void> updateItem({
    required String id,
    required String name,
    required String unit,
    required int unitPrice,
    required TaxRate taxRate,
  }) async {
    final index = items.indexWhere((i) => i.id == id);
    if (index < 0) throw const InvalidInput('品目が見つかりません。');
    items = [...items]
      ..[index] = items[index].copyWith(
        name: _requiredLine(name, '品目名', 40),
        unit: _requiredLine(unit, '単位', 6),
        unitPrice: _price(unitPrice),
        taxRate: taxRate,
      );
    await repository.saveItems(items);
    notifyListeners();
  }

  Future<void> deleteItem(String id) async {
    items = items.where((i) => i.id != id).toList();
    await repository.saveItems(items);
    notifyListeners();
  }

  // -------------------------------------------------------------- documents

  Doc? documentById(String id) {
    for (final d in documents) {
      if (d.id == id) return d;
    }
    return null;
  }

  static int _byNewest(Doc a, Doc b) {
    final date = b.issueDate.compareTo(a.issueDate);
    if (date != 0) return date;
    return b.createdAt.compareTo(a.createdAt);
  }

  /// Oldest issue date the free plan lists (start of last month).
  DateTime get _freeHistoryStart =>
      addMonths(firstOfMonth(_now()), 1 - PlanLimits.freeHistoryMonths);

  /// Whether the free plan lists [doc]. Unpaid invoices always show.
  bool isVisible(Doc doc) {
    if (premium || doc.isUnpaid) return true;
    return !doc.issued.isBefore(_freeHistoryStart);
  }

  /// Count of documents the free plan hides as 過去の履歴.
  int get hiddenDocumentCount =>
      premium ? 0 : documents.where((d) => !isVisible(d)).length;

  /// Newest first. [query] (premium) matches number, customer, 件名 and
  /// line names.
  List<Doc> listDocuments({
    DocFilter filter = DocFilter.all,
    String query = '',
  }) {
    final q = collapseWhitespace(query).toLowerCase();
    if (q.isNotEmpty && !premium) throw const LimitReached(LimitKind.history);
    final result = documents.where((d) {
      if (filter == DocFilter.estimates && d.kind != DocKind.estimate) {
        return false;
      }
      if (filter == DocFilter.invoices && d.kind != DocKind.invoice) {
        return false;
      }
      if (!isVisible(d)) return false;
      if (q.isEmpty) return true;
      final haystack = [
        d.number,
        d.customerName,
        d.title,
        d.note,
        for (final l in d.lines) l.name,
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList()..sort(_byNewest);
    return result;
  }

  /// Unpaid invoices, earliest due date first.
  List<Doc> get unpaidInvoices {
    final list = documents.where((d) => d.isUnpaid).toList();
    list.sort((a, b) {
      final da = a.dueDate ?? '9999-12-31';
      final db = b.dueDate ?? '9999-12-31';
      final c = da.compareTo(db);
      return c != 0 ? c : a.issueDate.compareTo(b.issueDate);
    });
    return list;
  }

  int get unpaidTotal =>
      unpaidInvoices.fold(0, (sum, d) => sum + totalsFor(d).total);

  int get overdueCount =>
      unpaidInvoices.where((d) => d.isOverdue(_now())).length;

  /// 請求書 total issued this month.
  int get invoicedThisMonth => documents
      .where((d) => d.isInvoice && isSameMonth(d.issued, _now()))
      .fold(0, (sum, d) => sum + totalsFor(d).total);

  DocTotals totalsFor(Doc doc) => computeTotals(doc.lines);

  /// A blank draft for the editor. Throws when the free allowance is used.
  Doc newDraft(DocKind kind) {
    if (kind.premiumOnly && !premium) {
      throw const LimitReached(LimitKind.documentTypes);
    }
    if (!canCreateDocument) throw const LimitReached(LimitKind.documents);
    final today = dateOnly(_now());
    if (kind.premiumOnly) {
      return Doc(
        id: '',
        kind: kind,
        number: '',
        customerId: '',
        customerName: '',
        honorific: '御中',
        customerAddress: '',
        title: '',
        issueDate: dayKey(today),
        dueDate: kind == DocKind.delivery ? dayKey(today) : null,
        lines: const [],
        note: '',
        status: DocStatus.unsent,
        createdAt: _now(),
      );
    }
    return Doc(
      id: '',
      kind: kind,
      number: '',
      customerId: '',
      customerName: '',
      honorific: '御中',
      customerAddress: '',
      title: '',
      issueDate: dayKey(today),
      dueDate: dayKey(
        kind == DocKind.invoice
            ? endOfNextMonth(today)
            : today.add(const Duration(days: 30)),
      ),
      lines: const [],
      note: '',
      status: DocStatus.unsent,
      createdAt: _now(),
    );
  }

  String _nextNumber(DocKind kind, DateTime issued) {
    final key = '${kind.prefix}-${issued.year}';
    final next = (_counters[key] ?? 0) + 1;
    _counters = {..._counters, key: next};
    return '$key-${next.toString().padLeft(3, '0')}';
  }

  Doc _validated(Doc draft) {
    final customer = customerById(draft.customerId);
    if (customer == null && draft.customerName.isEmpty) {
      throw const InvalidInput('取引先を選んでください。');
    }
    if (draft.lines.isEmpty) {
      throw const InvalidInput('明細を1行以上追加してください。');
    }
    for (final line in draft.lines) {
      _validLine(line);
    }
    final due = draft.due;
    if (due != null && due.isBefore(draft.issued)) {
      throw InvalidInput('${draft.kind.dueLabel}は発行日以降にしてください。');
    }
    return draft.copyWith(
      customerName: customer?.name ?? draft.customerName,
      honorific: customer?.honorific ?? draft.honorific,
      customerAddress: customer?.address ?? draft.customerAddress,
      title: _optionalLine(draft.title, 40),
      note: _optionalText(draft.note, 300, maxLines: 8),
    );
  }

  DocLine _validLine(DocLine line) {
    if (collapseWhitespace(line.name).isEmpty) {
      throw InvalidInput(
        lineLabel == LineLabel.item
            ? '品目名を入力してください。'
            : '${lineLabel.heading}を入力してください。',
      );
    }
    if (line.workDates.length > 62) {
      throw const InvalidInput('施工日は1つの明細に62日までです。');
    }
    if (line.detail.length > 40) {
      throw const InvalidInput('施工内容は40文字以内で入力してください。');
    }
    if (line.site.length > 60) {
      throw const InvalidInput('現場・住所は60文字以内で入力してください。');
    }
    if (line.quantity <= 0 || line.quantity > 100000) {
      throw const InvalidInput('数量は0より大きく、100,000以下で入力してください。');
    }
    _price(line.unitPrice);
    return line;
  }

  /// Saves a new or edited document and returns the stored copy.
  Future<Doc> saveDocument(Doc draft) async {
    final isNew = draft.id.isEmpty;
    if (isNew && !canCreateDocument) {
      throw const LimitReached(LimitKind.documents);
    }
    var doc = _validated(draft);
    if (isNew) {
      doc = Doc(
        id: createId(),
        kind: doc.kind,
        number: _nextNumber(doc.kind, doc.issued),
        customerId: doc.customerId,
        customerName: doc.customerName,
        honorific: doc.honorific,
        customerAddress: doc.customerAddress,
        title: doc.title,
        issueDate: doc.issueDate,
        dueDate: doc.dueDate,
        lines: doc.lines,
        note: doc.note,
        status: DocStatus.unsent,
        createdAt: _now(),
      );
      _created = {..._created, _monthKey: documentsCreatedThisMonth + 1};
      documents = [...documents, doc];
    } else {
      final index = documents.indexWhere((d) => d.id == doc.id);
      if (index < 0) throw const InvalidInput('書類が見つかりません。');
      documents = [...documents]..[index] = doc;
    }
    await repository.saveDocuments(documents);
    if (isNew) await _saveSettings();
    notifyListeners();
    return doc;
  }

  /// One tap 見積書 -> 請求書. Free on every plan and not counted in the
  /// monthly allowance. Returns the new 請求書, or the one made before.
  Future<Doc> convertToInvoice(String estimateId) async {
    final estimate = documentById(estimateId);
    if (estimate == null || estimate.kind != DocKind.estimate) {
      throw const InvalidInput('見積書が見つかりません。');
    }
    final existing = estimate.convertedId == null
        ? null
        : documentById(estimate.convertedId!);
    if (existing != null) return existing;
    final today = dateOnly(_now());
    final invoice = Doc(
      id: createId(),
      kind: DocKind.invoice,
      number: _nextNumber(DocKind.invoice, today),
      customerId: estimate.customerId,
      customerName: estimate.customerName,
      honorific: estimate.honorific,
      customerAddress: estimate.customerAddress,
      title: estimate.title,
      issueDate: dayKey(today),
      dueDate: dayKey(endOfNextMonth(today)),
      lines: estimate.lines,
      note: estimate.note,
      status: DocStatus.unsent,
      createdAt: _now(),
      sourceId: estimate.id,
    );
    documents = [
      for (final d in documents)
        if (d.id == estimate.id)
          d.copyWith(
            convertedId: invoice.id,
            status: d.status == DocStatus.unsent ? DocStatus.sent : d.status,
          )
        else
          d,
      invoice,
    ];
    await repository.saveDocuments(documents);
    await _saveSettings();
    notifyListeners();
    return invoice;
  }

  /// 納品書 / 領収書 made from a 見積書 or 請求書 (premium). Copies the
  /// customer, 件名, lines and 現場写真; the source document is unchanged.
  Future<Doc> createFromDocument(String sourceId, DocKind kind) async {
    if (!premium) throw const LimitReached(LimitKind.documentTypes);
    if (!kind.premiumOnly) throw const InvalidInput('作れない書類です。');
    final source = documentById(sourceId);
    if (source == null) throw const InvalidInput('書類が見つかりません。');
    final today = dateOnly(_now());
    final issued = kind == DocKind.receipt && source.paidDate != null
        ? parseDayKey(source.paidDate!)
        : today;
    final doc = Doc(
      id: createId(),
      kind: kind,
      number: _nextNumber(kind, issued),
      customerId: source.customerId,
      customerName: source.customerName,
      honorific: source.honorific,
      customerAddress: source.customerAddress,
      title: source.title,
      issueDate: dayKey(issued),
      dueDate: kind == DocKind.delivery ? dayKey(today) : null,
      lines: source.lines,
      note: kind == DocKind.receipt ? '' : source.note,
      status: DocStatus.unsent,
      createdAt: _now(),
      sourceId: source.id,
      photos: source.photos,
    );
    documents = [...documents, doc];
    await repository.saveDocuments(documents);
    await _saveSettings();
    notifyListeners();
    return doc;
  }

  /// Documents made from [docId] with [createFromDocument].
  List<Doc> derivedFrom(String docId) => [
    for (final d in documents)
      if (d.sourceId == docId && d.kind.premiumOnly) d,
  ];

  // ------------------------------------------------------------- 現場写真

  /// Adds JPEG photos to a document (premium), up to
  /// [PlanLimits.maxPhotosPerDocument]. Returns how many were added.
  Future<int> addPhotos(String docId, List<Uint8List> images) async {
    if (!premium) throw const LimitReached(LimitKind.photos);
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) throw const InvalidInput('書類が見つかりません。');
    final doc = documents[index];
    final room = PlanLimits.maxPhotosPerDocument - doc.photos.length;
    if (room <= 0) {
      throw const InvalidInput(
        '写真は1つの書類に${PlanLimits.maxPhotosPerDocument}枚までです。',
      );
    }
    final names = <String>[];
    for (final image in images.where((i) => i.isNotEmpty).take(room)) {
      final name = '${createId()}.jpg';
      await repository.savePhoto(name, image);
      names.add(name);
    }
    if (names.isEmpty) return 0;
    documents = [...documents]
      ..[index] = doc.copyWith(photos: [...doc.photos, ...names]);
    await repository.saveDocuments(documents);
    notifyListeners();
    return names.length;
  }

  Future<void> removePhoto(String docId, String name) async {
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) throw const InvalidInput('書類が見つかりません。');
    final doc = documents[index];
    documents = [...documents]
      ..[index] = doc.copyWith(
        photos: [for (final p in doc.photos) if (p != name) p],
      );
    await repository.saveDocuments(documents);
    await _deleteUnusedPhotos([name]);
    notifyListeners();
  }

  Future<Uint8List?> photoBytes(String name) => repository.loadPhoto(name);

  Future<void> _deleteUnusedPhotos(Iterable<String> names) async {
    final used = {for (final d in documents) ...d.photos};
    for (final name in names) {
      if (!used.contains(name)) {
        try {
          await repository.deletePhoto(name);
        } catch (_) {
          // A leftover file is harmless.
        }
      }
    }
  }

  // ------------------------------------------------------- 請求書をまとめる

  bool _sameCustomer(Doc a, Doc b) {
    if (a.customerId.isNotEmpty && b.customerId.isNotEmpty) {
      return a.customerId == b.customerId;
    }
    return collapseWhitespace(a.customerName) ==
        collapseWhitespace(b.customerName);
  }

  /// Other 未入金 請求書 of the same 取引先 that [invoiceId] can absorb.
  /// Oldest first.
  List<Doc> mergeCandidates(String invoiceId) {
    final doc = documentById(invoiceId);
    if (doc == null || !doc.isInvoice) return const [];
    final list =
        [
          for (final d in documents)
            if (d.id != doc.id && d.isUnpaid && _sameCustomer(d, doc)) d,
        ]..sort((a, b) {
          final c = a.issueDate.compareTo(b.issueDate);
          return c != 0 ? c : a.number.compareTo(b.number);
        });
    return list;
  }

  /// An 未送付 請求書 of the same 取引先 issued in the same month as [draft],
  /// which a new 請求書 could be added to instead. Newest first.
  /// [month] defaults to the draft's 発行日 (pass today for 見積書→請求書).
  List<Doc> openInvoicesLike(Doc draft, {DateTime? month}) {
    final issued = month ?? draft.issued;
    final list = [
      for (final d in documents)
        if (d.id != draft.id &&
            d.isInvoice &&
            d.status == DocStatus.unsent &&
            isSameMonth(d.issued, issued) &&
            _sameCustomer(d, draft))
          d,
    ]..sort((a, b) => b.number.compareTo(a.number));
    return list;
  }

  /// Adds [lines] to the end of the 請求書 [invoiceId] and returns it.
  /// Keeps every 件名 (often the 現場) when 請求書 are combined: joined with
  /// 「・」 when it fits the 40-character 件名, otherwise the extra ones go to
  /// 備考 as 「件名：…」.
  Doc _withTitles(Doc doc, Iterable<String> extra) {
    final titles = <String>[];
    for (final t in [doc.title, ...extra]) {
      final v = collapseWhitespace(t);
      if (v.isNotEmpty && !titles.contains(v)) titles.add(v);
    }
    if (titles.length <= 1) {
      return doc.copyWith(title: titles.isEmpty ? '' : titles.first);
    }
    final joined = titles.join('・');
    if (joined.length <= 40) return doc.copyWith(title: joined);
    final keepTitle = doc.title.trim().isNotEmpty
        ? collapseWhitespace(doc.title)
        : titles.first;
    final notes = [
      if (doc.note.trim().isNotEmpty) doc.note.trim(),
      for (final t in titles)
        if (t != keepTitle && !doc.note.contains('件名：$t')) '件名：$t',
    ];
    return doc.copyWith(title: keepTitle, note: notes.join('\n'));
  }

  Future<Doc> addLinesToInvoice(
    String invoiceId,
    List<DocLine> lines, {
    String title = '',
  }) async {
    final index = documents.indexWhere((d) => d.id == invoiceId);
    if (index < 0) throw const InvalidInput('請求書が見つかりません。');
    final target = documents[index];
    if (!target.isInvoice) throw const InvalidInput('請求書が見つかりません。');
    if (lines.isEmpty) throw const InvalidInput('明細を1行以上追加してください。');
    for (final line in lines) {
      _validLine(line);
    }
    final updated = _withTitles(
      target.copyWith(lines: [...target.lines, ...lines]),
      [title],
    );
    documents = [...documents]..[index] = updated;
    await repository.saveDocuments(documents);
    notifyListeners();
    return updated;
  }

  /// 見積書 -> an existing 請求書: its lines are added to [invoiceId] and the
  /// 見積書 links to it, as [convertToInvoice] would.
  Future<Doc> addEstimateToInvoice(String estimateId, String invoiceId) async {
    final estimate = documentById(estimateId);
    if (estimate == null || estimate.kind != DocKind.estimate) {
      throw const InvalidInput('見積書が見つかりません。');
    }
    if (estimate.convertedId != null &&
        documentById(estimate.convertedId!) != null) {
      throw const InvalidInput('この見積書はもう請求書にしてあります。');
    }
    final invoice = await addLinesToInvoice(
      invoiceId,
      estimate.lines,
      title: estimate.title,
    );
    documents = [
      for (final d in documents)
        if (d.id == estimate.id)
          d.copyWith(
            convertedId: invoice.id,
            status: d.status == DocStatus.unsent ? DocStatus.sent : d.status,
          )
        else
          d,
    ];
    await repository.saveDocuments(documents);
    notifyListeners();
    return invoice;
  }

  /// Moves every line of [otherIds] into [keepId] (in issue order), keeps
  /// [keepId]'s number, then removes the others. Links from 見積書 to a
  /// removed 請求書 now point at [keepId]. Nothing is lost: notes that differ
  /// are joined.
  Future<Doc> mergeInvoices(String keepId, List<String> otherIds) async {
    final keep = documentById(keepId);
    if (keep == null || !keep.isInvoice) {
      throw const InvalidInput('請求書が見つかりません。');
    }
    final allowed = {for (final d in mergeCandidates(keepId)) d.id};
    final others = [
      for (final d in mergeCandidates(keepId))
        if (otherIds.contains(d.id)) d,
    ];
    if (others.isEmpty || otherIds.any((id) => !allowed.contains(id))) {
      throw const InvalidInput('まとめる請求書を選んでください。');
    }
    final ordered = [keep, ...others]
      ..sort((a, b) {
        final c = a.issueDate.compareTo(b.issueDate);
        return c != 0 ? c : a.number.compareTo(b.number);
      });
    final lines = [for (final d in ordered) ...d.lines];
    final notes = <String>[];
    for (final d in ordered) {
      final n = d.note.trim();
      if (n.isNotEmpty && !notes.contains(n)) notes.add(n);
    }
    final removed = {for (final d in others) d.id};
    final merged = _withTitles(
      keep.copyWith(lines: lines, note: notes.join('\n')),
      [for (final d in ordered) d.title],
    );
    documents = [
      for (final d in documents)
        if (d.id == keep.id)
          merged
        else if (!removed.contains(d.id))
          (d.convertedId != null && removed.contains(d.convertedId))
              ? d.copyWith(convertedId: keep.id)
              : d,
    ];
    await repository.saveDocuments(documents);
    notifyListeners();
    return merged;
  }

  /// Line count after [combineSameSiteLines], or null when no two lines share
  /// the same 現場・住所 and work.
  int? combinedLineCount(String docId) {
    final doc = documentById(docId);
    if (doc == null) return null;
    final n = combineLines(doc.lines).length;
    return n < doc.lines.length ? n : null;
  }

  /// Joins lines with the same 現場・住所, 品目, 施工内容, 単位, 単価 and 税率
  /// into one line with all their 施工日. Only when the user asks for it.
  Future<Doc> combineSameSiteLines(String docId) async {
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) throw const InvalidInput('書類が見つかりません。');
    final doc = documents[index];
    final updated = doc.copyWith(lines: combineLines(doc.lines));
    documents = [...documents]..[index] = updated;
    await repository.saveDocuments(documents);
    notifyListeners();
    return updated;
  }

  Future<void> setStatus(String id, DocStatus status) async {
    final index = documents.indexWhere((d) => d.id == id);
    if (index < 0) throw const InvalidInput('書類が見つかりません。');
    final doc = documents[index];
    if (status == DocStatus.paid && !doc.isInvoice) {
      throw const InvalidInput('入金済にできるのは請求書だけです。');
    }
    documents = [...documents]
      ..[index] = doc.copyWith(
        status: status,
        paidDate: status == DocStatus.paid ? dayKey(_now()) : null,
        clearPaidDate: status != DocStatus.paid,
      );
    await repository.saveDocuments(documents);
    notifyListeners();
  }

  Future<void> deleteDocument(String id) async {
    final removedPhotos = documentById(id)?.photos ?? const <String>[];
    documents = [
      for (final d in documents)
        if (d.id != id)
          if (d.convertedId == id)
            d.copyWith(clearConvertedId: true)
          else if (d.sourceId == id)
            d.copyWith(clearSourceId: true)
          else
            d,
    ];
    await repository.saveDocuments(documents);
    await _deleteUnusedPhotos(removedPhotos);
    notifyListeners();
  }

  // ---------------------------------------------------------------- outputs

  /// A4 portrait PDF. The free plan adds a small footer and leaves out the
  /// 印影 / ロゴ.
  Future<Uint8List> pdfBytesFor(Doc doc) async {
    final photos = <Uint8List>[];
    if (premium) {
      for (final name in doc.photos) {
        final bytes = await repository.loadPhoto(name);
        if (bytes != null) photos.add(bytes);
      }
    }
    return buildDocumentPdf(
      photos: photos,
      fontData: await _fontData(),
      boldFontData: _boldFont ??= await _loadBoldFont(),
      doc: doc,
      totals: totalsFor(doc),
      profile: profile,
      seal: premium ? seal : null,
      lineHeading: lineLabel.heading,
      footer: premium ? null : PlanLimits.freeFooter,
    );
  }

  String fileNameFor(Doc doc, String extension) => documentFileName(
    kindLabel: doc.kind.label,
    number: doc.number,
    customer: doc.customerName,
    extension: extension,
  );

  Future<String> exportPdf(Doc doc) async {
    final bytes = await pdfBytesFor(doc);
    return repository.writeExport(fileNameFor(doc, 'pdf'), bytes);
  }

  /// Every document as CSV (premium).
  Future<String> exportCsv() async {
    if (!premium) throw const LimitReached(LimitKind.csv);
    final sorted = [...documents]..sort(_byNewest);
    final csv = documentsAsCsv(sorted);
    final stamp = dayKey(_now()).replaceAll('-', '');
    return repository.writeExport(
      '見積請求一覧_$stamp.csv',
      Uint8List.fromList(utf8.encode(csv)),
    );
  }

  /// 月別・取引先別の売上と未入金 as CSV (premium).
  Future<String> exportSalesSummary(int year) async {
    if (!premium) throw const LimitReached(LimitKind.report);
    final csv = salesSummaryCsv(documents, year);
    return repository.writeExport(
      '売上集計_$year.csv',
      Uint8List.fromList(utf8.encode(csv)),
    );
  }

  /// 確定申告用の年間売上CSV for freee or 弥生 (premium).
  Future<String> exportTaxCsv(int year, TaxCsvFormat format) async {
    if (!premium) throw const LimitReached(LimitKind.taxCsv);
    final bytes = taxCsvBytes(documents, year, format);
    return repository.writeExport('年間売上_${format.key}_$year.csv', bytes);
  }

  // ------------------------------------------------------------- バックアップ

  /// Writes a backup file to send to iCloud Drive (premium).
  Future<String> exportBackup() async {
    if (!premium) throw const LimitReached(LimitKind.backup);
    final json = await repository.backupJson(
      createdAt: _now(),
      appVersion: AppInfo.version,
    );
    final stamp = dayKey(_now()).replaceAll('-', '');
    return repository.writeExport(
      '見積請求くん_バックアップ_$stamp.json',
      Uint8List.fromList(utf8.encode(jsonEncode(json))),
    );
  }

  /// Reads a backup file without changing anything.
  BackupSummary inspectBackup(String text) {
    try {
      return BackupSummary.parse(jsonDecode(text));
    } on FormatException catch (e) {
      throw InvalidInput(
        e.message.isEmpty ? 'バックアップファイルを読み込めませんでした。' : e.message,
      );
    }
  }

  /// Replaces all data on this iPhone with the backup. Free on every plan,
  /// so a new iPhone can always take over its data.
  Future<BackupSummary> restoreBackup(String text) async {
    final summary = inspectBackup(text);
    await repository.restoreBackup(jsonDecode(text));
    await _loadData();
    notifyListeners();
    return summary;
  }

  // -------------------------------------------------------------- purchases

  Future<void> refreshProduct() async {
    try {
      storeProducts = await purchases.loadProducts();
    } catch (_) {
      storeProducts = [];
    }
    notifyListeners();
  }

  Future<void> buyPlan(String productId) async {
    if (purchasePhase == PurchasePhase.pending) return;
    if (!PlanLimits.isPremiumProduct(productId)) return;
    if (entitlement.isActiveAt(_now()) && entitlement.productId == productId) {
      return;
    }
    purchasePhase = PurchasePhase.pending;
    purchaseError = null;
    notifyListeners();
    try {
      await purchases.buy(productId);
    } on StoreUnavailable catch (error) {
      purchasePhase = PurchasePhase.error;
      purchaseError = error.message;
      notifyListeners();
    } catch (_) {
      purchasePhase = PurchasePhase.error;
      purchaseError = '購入を開始できませんでした。通信状況を確認してください。';
      notifyListeners();
    }
  }

  Future<void> restorePremium() async {
    if (purchasePhase == PurchasePhase.pending) return;
    purchasePhase = PurchasePhase.pending;
    purchaseError = null;
    notifyListeners();
    final already = premium;
    try {
      await purchases.restore();
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      if (purchasePhase == PurchasePhase.pending && !premium && !already) {
        purchasePhase = PurchasePhase.error;
        purchaseError = '復元できる契約は見つかりませんでした。契約したApple IDでサインインしているか確認してください。';
      } else if (purchasePhase == PurchasePhase.pending) {
        purchasePhase = PurchasePhase.idle;
      }
    } on StoreUnavailable catch (error) {
      purchasePhase = PurchasePhase.error;
      purchaseError = error.message;
    } catch (_) {
      purchasePhase = PurchasePhase.error;
      purchaseError = '復元できませんでした。通信状況を確認してください。';
    }
    notifyListeners();
  }

  Future<void> _onPurchase(PurchaseEvent event) async {
    switch (event.kind) {
      case PurchaseEventKind.unlocked:
        final productId = event.productId;
        final expiresAt = event.expiresAt;
        if (productId == null ||
            expiresAt == null ||
            !PlanLimits.isPremiumProduct(productId) ||
            !expiresAt.isAfter(_now())) {
          purchasePhase = PurchasePhase.error;
          purchaseError = '有効な契約は見つかりませんでした。期限が切れている場合は、月額または年額を開始してください。';
          break;
        }
        entitlement = Entitlement(
          productId: productId,
          expiresAt: expiresAt,
          purchasedAt: _now(),
        );
        purchasePhase = PurchasePhase.idle;
        purchaseError = null;
        try {
          await repository.saveEntitlement(entitlement);
        } catch (_) {
          purchasePhase = PurchasePhase.error;
          purchaseError = '契約は確認できましたが、端末への保存に失敗しました。この画面を開いたまま、もう一度お試しください。';
        }
      case PurchaseEventKind.pending:
        purchasePhase = PurchasePhase.pending;
        purchaseError = null;
      case PurchaseEventKind.canceled:
        if (purchasePhase == PurchasePhase.pending) {
          purchasePhase = PurchasePhase.idle;
        }
      case PurchaseEventKind.error:
        purchasePhase = PurchasePhase.error;
        purchaseError = event.message ?? '購入できませんでした。';
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- helpers

  Future<ByteData> _fontData() async => _font ??= await _loadFont();

  static Future<ByteData> _loadBundledFont() {
    return rootBundle.load('assets/fonts/NotoSansJP-Regular.ttf');
  }

  static Future<ByteData> _loadBundledBoldFont() {
    return rootBundle.load('assets/fonts/NotoSansJP-Bold.ttf');
  }

  String _requiredLine(String input, String label, int max) {
    final text = collapseWhitespace(input.replaceAll('\n', ' '));
    if (text.isEmpty) throw InvalidInput('$labelを入力してください。');
    if (text.length > max) throw InvalidInput('$labelは$max文字までです。');
    return text;
  }

  String _optionalLine(String input, int max) {
    final text = collapseWhitespace(input.replaceAll('\n', ' '));
    if (text.length > max) throw InvalidInput('$max文字までにしてください。');
    return text;
  }

  String _optionalText(String input, int max, {required int maxLines}) {
    final lines = input.split('\n').map(collapseWhitespace).toList();
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    while (lines.isNotEmpty && lines.first.isEmpty) {
      lines.removeAt(0);
    }
    final text = lines.join('\n');
    if (text.length > max) throw InvalidInput('$max文字までにしてください。');
    if (lines.length > maxLines) {
      throw InvalidInput('$maxLines行までにしてください。');
    }
    return text;
  }

  int _price(int value) {
    if (value < -10000000 || value > 100000000) {
      throw const InvalidInput('単価は-10,000,000〜100,000,000円で入力してください。');
    }
    return value;
  }

  @override
  void dispose() {
    purchases.dispose();
    super.dispose();
  }
}
