import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/models.dart';
import '../plan/entitlement.dart';

/// On-device JSON files. No account and no network.
class Repository {
  Repository(this.root);

  final Directory root;

  static const _encoder = JsonEncoder.withIndent('  ');

  String get exportDirectory => p.join(root.path, 'exports');

  /// 現場写真 (JPEG), referenced by name from [Doc.photos].
  String get photoDirectory => p.join(root.path, 'photos');

  Future<void> init() async {
    await root.create(recursive: true);
    await Directory(exportDirectory).create(recursive: true);
    await Directory(photoDirectory).create(recursive: true);
  }

  File _photoFile(String name) => File(p.join(photoDirectory, p.basename(name)));

  Future<void> savePhoto(String name, Uint8List bytes) async {
    await Directory(photoDirectory).create(recursive: true);
    await _photoFile(name).writeAsBytes(bytes, flush: true);
  }

  Future<Uint8List?> loadPhoto(String name) async {
    final file = _photoFile(name);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  Future<void> deletePhoto(String name) async {
    final file = _photoFile(name);
    if (await file.exists()) await file.delete();
  }

  static const backupFormat = 'mitsumori-seikyu-backup';

  /// Customers, items, documents, settings, 印影 and 現場写真 as one JSON
  /// object for iCloud Drive. The subscription is not included: it follows
  /// the Apple ID (購入を復元).
  Future<Map<String, dynamic>> backupJson({
    required DateTime createdAt,
    required String appVersion,
  }) async {
    final photos = <String, String>{};
    final dir = Directory(photoDirectory);
    if (await dir.exists()) {
      await for (final entry in dir.list()) {
        if (entry is File && !entry.path.endsWith('.tmp')) {
          photos[p.basename(entry.path)] = base64Encode(
            await entry.readAsBytes(),
          );
        }
      }
    }
    final seal = await loadSeal();
    return {
      'format': backupFormat,
      'version': 1,
      'appVersion': appVersion,
      'createdAt': createdAt.millisecondsSinceEpoch,
      'customers': (await _readObject('customers.json'))?['customers'] ?? [],
      'items': (await _readObject('items.json'))?['items'] ?? [],
      'documents': (await _readObject('documents.json'))?['documents'] ?? [],
      'settings': await loadSettings(),
      if (seal != null) 'seal': base64Encode(seal),
      'photos': photos,
    };
  }

  /// Replaces every saved file with the backup. Validates and decodes
  /// everything first, so a broken file changes nothing.
  Future<BackupSummary> restoreBackup(Object? json) async {
    final summary = BackupSummary.parse(json);
    final data = json as Map;
    final photos = <String, Uint8List>{
      for (final e in (data['photos'] as Map? ?? const {}).entries)
        if (e.key is String && e.value is String)
          p.basename(e.key as String): base64Decode(e.value as String),
    };
    final seal = data['seal'] is String
        ? base64Decode(data['seal'] as String)
        : null;
    await _atomicWrite(
      'customers.json',
      _encoder.convert({'version': 1, 'customers': data['customers']}),
    );
    await _atomicWrite(
      'items.json',
      _encoder.convert({'version': 1, 'items': data['items']}),
    );
    await _atomicWrite(
      'documents.json',
      _encoder.convert({'version': 1, 'documents': data['documents']}),
    );
    await saveSettings(Map<String, dynamic>.from(data['settings'] as Map));
    await saveSeal(seal);
    final dir = Directory(photoDirectory);
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    for (final e in photos.entries) {
      await savePhoto(e.key, e.value);
    }
    return summary;
  }

  Future<List<Customer>> loadCustomers() =>
      _loadList('customers.json', 'customers', Customer.fromJson);

  Future<void> saveCustomers(List<Customer> customers) => _saveList(
    'customers.json',
    'customers',
    [for (final c in customers) c.toJson()],
  );

  Future<List<Item>> loadItems() =>
      _loadList('items.json', 'items', Item.fromJson);

  Future<void> saveItems(List<Item> items) =>
      _saveList('items.json', 'items', [for (final i in items) i.toJson()]);

  Future<List<Doc>> loadDocuments() =>
      _loadList('documents.json', 'documents', Doc.fromJson);

  Future<void> saveDocuments(List<Doc> documents) => _saveList(
    'documents.json',
    'documents',
    [for (final d in documents) d.toJson()],
  );

  /// 印影 / ロゴ as PNG, or null.
  Future<Uint8List?> loadSeal() async {
    final file = File(p.join(root.path, 'seal.png'));
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  Future<void> saveSeal(Uint8List? png) async {
    final file = File(p.join(root.path, 'seal.png'));
    if (png == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(png, flush: true);
    await temporary.rename(file.path);
  }

  Future<Map<String, dynamic>> loadSettings() async {
    return await _readObject('settings.json') ?? {'version': 1};
  }

  Future<void> saveSettings(Map<String, dynamic> settings) {
    return _atomicWrite(
      'settings.json',
      _encoder.convert({...settings, 'version': 1}),
    );
  }

  Future<Entitlement> loadEntitlement() async {
    return Entitlement.fromJson(await _readObject('entitlement.json'));
  }

  Future<void> saveEntitlement(Entitlement entitlement) {
    return _atomicWrite(
      'entitlement.json',
      _encoder.convert(entitlement.toJson()),
    );
  }

  /// Writes an export file and returns its path. Old exports are replaced.
  Future<String> writeExport(String fileName, Uint8List bytes) async {
    final safe = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File(p.join(exportDirectory, safe));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<List<T>> _loadList<T>(
    String name,
    String key,
    T Function(Map<String, dynamic> json) parse,
  ) async {
    final json = await _readObject(name);
    if (json == null) return [];
    final list = json[key];
    if (list is! List) return [];
    return [
      for (final item in list)
        if (item is Map<String, dynamic>)
          parse(item)
        else if (item is Map)
          parse(Map<String, dynamic>.from(item)),
    ];
  }

  Future<void> _saveList(
    String name,
    String key,
    List<Map<String, dynamic>> items,
  ) {
    return _atomicWrite(name, _encoder.convert({'version': 1, key: items}));
  }

  Future<Map<String, dynamic>?> _readObject(String name) async {
    final file = File(p.join(root.path, name));
    if (!await file.exists()) return null;
    final text = await file.readAsString();
    if (text.trim().isEmpty) return null;
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('保存データの形式が不正です。');
    }
    final json = Map<String, dynamic>.from(decoded);
    final version = json['version'];
    if (version != 1) {
      throw FormatException('未対応の保存データです（version: $version）。');
    }
    return json;
  }

  Future<void> _atomicWrite(String name, String contents) async {
    final target = File(p.join(root.path, name));
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(target.path);
  }
}

/// What a backup file holds, shown before restoring.
class BackupSummary {
  const BackupSummary({
    required this.customers,
    required this.items,
    required this.documents,
    required this.photos,
    required this.createdAt,
  });

  final int customers;
  final int items;
  final int documents;
  final int photos;
  final DateTime? createdAt;

  /// Throws [FormatException] when [json] is not a backup of this app.
  static BackupSummary parse(Object? json) {
    if (json is! Map || json['format'] != Repository.backupFormat) {
      throw const FormatException('このアプリのバックアップファイルではありません。');
    }
    if (json['version'] != 1) {
      throw const FormatException('このバージョンでは読み込めないバックアップです。');
    }
    final customers = json['customers'];
    final items = json['items'];
    final documents = json['documents'];
    final settings = json['settings'];
    final photos = json['photos'] ?? const {};
    if (customers is! List ||
        items is! List ||
        documents is! List ||
        settings is! Map ||
        photos is! Map) {
      throw const FormatException('バックアップファイルが壊れています。');
    }
    final created = json['createdAt'];
    return BackupSummary(
      customers: customers.length,
      items: items.length,
      documents: documents.length,
      photos: photos.length,
      createdAt: created is int
          ? DateTime.fromMillisecondsSinceEpoch(created)
          : null,
    );
  }
}
