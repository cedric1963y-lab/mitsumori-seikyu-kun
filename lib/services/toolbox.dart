/// Other apps from the same developer, shown quietly in 設定 as 職人の道具箱.
/// One line each plus a link to the App Store. No prices, no pop-ups.
class SisterApp {
  const SisterApp({required this.id, required this.name, required this.blurb});

  /// App Store numeric id.
  final int id;
  final String name;

  /// One-line description, no prices.
  final String blurb;

  String get storeUrl => 'https://apps.apple.com/jp/app/id$id';
}

abstract final class SisterApps {
  static const dezura = SisterApp(
    id: 6820335056,
    name: '出面・日当くん',
    blurb: '職人の出面・人工と日当の集計はこちら',
  );

  static const kyuyo = SisterApp(
    id: 6832420784,
    name: '給与明細・賃金台帳メーカー',
    blurb: '従業員の給与明細・賃金台帳はこちら',
  );

  /// 出面 first: the app most 見積 users also need.
  static const all = [dezura, kyuyo];
}
