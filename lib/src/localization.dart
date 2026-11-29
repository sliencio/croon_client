import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'messages.dart';

const _simplifiedChinese = Locale.fromSubtags(
  languageCode: 'zh',
  scriptCode: 'Hans',
);
const _traditionalChinese = Locale.fromSubtags(
  languageCode: 'zh',
  scriptCode: 'Hant',
);

const croonLocales = [
  Locale('en'),
  _simplifiedChinese,
  _traditionalChinese,
  Locale('es'),
  Locale('hi'),
  Locale('ar'),
  Locale('fr'),
  Locale('pt'),
  Locale('ru'),
  Locale('ja'),
  Locale('de'),
];

const croonLanguageNames = {
  'en': 'English',
  'zh-Hans': '简体中文',
  'zh-Hant': '繁體中文',
  'es': 'Español',
  'hi': 'हिन्दी',
  'ar': 'العربية',
  'fr': 'Français',
  'pt': 'Português',
  'ru': 'Русский',
  'ja': '日本語',
  'de': 'Deutsch',
};

Locale? croonLocaleForTag(String? tag) =>
    croonLocales.where((locale) => locale.toLanguageTag() == tag).firstOrNull;

Locale? _croonUiLocale;

void setCroonUiLocale(Locale? locale) => _croonUiLocale = locale;

Locale resolveCroonLocale(List<Locale>? preferences) {
  for (final preference in preferences ?? const <Locale>[]) {
    if (preference.languageCode == 'zh') {
      final script = preference.scriptCode;
      final traditional =
          script == 'Hant' ||
          (script == null &&
              const {'TW', 'HK', 'MO'}.contains(preference.countryCode));
      return traditional ? _traditionalChinese : _simplifiedChinese;
    }
    for (final supported in croonLocales) {
      if (preference.languageCode == supported.languageCode) return supported;
    }
  }
  return croonLocales.first;
}

Locale get croonLocale =>
    _croonUiLocale ?? resolveCroonLocale(PlatformDispatcher.instance.locales);

typedef CroonTranslator = String Function(String, [List<Object?>]);

extension CroonContextLocalization on BuildContext {
  String croonText(String source, [List<Object?> arguments = const []]) =>
      _translate(Localizations.localeOf(this), source, arguments);
}

String croonText(String source, [List<Object?> arguments = const []]) =>
    _translate(croonLocale, source, arguments);

String _translate(Locale locale, String source, List<Object?> arguments) {
  final language = locale.toLanguageTag();
  final translated = language == 'zh-Hans'
      ? source
      : croonMessages[language]?[source] ??
            croonMessages['en']?[source] ??
            source;
  if (arguments.isEmpty) return translated;
  return translated.replaceAllMapped(_placeholder, (match) {
    final index = int.parse(match[1]!);
    return index < arguments.length ? '${arguments[index]}' : match[0]!;
  });
}

final _placeholder = RegExp(r'\{(\d+)\}');
