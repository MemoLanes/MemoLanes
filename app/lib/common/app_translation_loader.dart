import 'dart:convert';
import 'dart:ui';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:memolanes/common/mmkv_util.dart';

Locale get preferredAppLocale =>
    resolveAppLocale(MMKVUtil.getStringOpt(MMKVKey.localePreference));

Locale resolveAppLocale(String? preference) {
  final deviceLocale = WidgetsBinding.instance.platformDispatcher.locale;
  return switch (preference) {
    'zh-CN' => const Locale('zh', 'CN'),
    'en-US' => const Locale('en', 'US'),
    _ =>
      deviceLocale.languageCode == 'zh'
          ? const Locale('zh', 'CN')
          : const Locale('en', 'US'),
  };
}

class AppTranslationLoader extends AssetLoader {
  const AppTranslationLoader();

  static const _geoDir = 'assets/geo';
  static const uiPath = 'assets/translations';

  static Future<Map<String, dynamic>> loadUi(
    Locale locale, {
    String path = uiPath,
  }) => rootBundle.loadStructuredData<Map<String, dynamic>>(
    '$path/${locale.toLanguageTag()}.json',
    (text) async => jsonDecode(text) as Map<String, dynamic>,
  );

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async {
    final tag = locale.toLanguageTag();
    final ui = await loadUi(locale, path: path);
    final region = await _loadJson('$_geoDir/region_names.$tag.json');
    return {...ui, ...region};
  }

  Future<Map<String, dynamic>> _loadJson(String assetPath) async =>
      jsonDecode(await rootBundle.loadString(assetPath))
          as Map<String, dynamic>;
}
