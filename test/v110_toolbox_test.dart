import 'package:flutter_test/flutter_test.dart';
import 'package:mitsumori_seikyu/services/toolbox.dart';

void main() {
  test('職人の道具箱 links 出面・日当くん first and never this app', () {
    expect(SisterApps.all.first, SisterApps.dezura);
    expect(
      SisterApps.dezura.storeUrl,
      'https://apps.apple.com/jp/app/id6820335056',
    );
    expect(
      SisterApps.kyuyo.storeUrl,
      'https://apps.apple.com/jp/app/id6832420784',
    );
    expect(SisterApps.all.any((a) => a.id == 6820367399), isFalse);
    for (final a in SisterApps.all) {
      expect(a.blurb.contains('¥') || a.blurb.contains('円'), isFalse);
    }
  });
}
