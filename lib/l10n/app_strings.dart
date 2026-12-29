import 'strings.dart';

class AppStrings {
  AppStrings(this.language);
  String language;

  String get(String key) =>
      kStrings[language]?[key] ?? kStrings['en']?[key] ?? key;

  /// Formats {0}, {1}, ... placeholders (old .resx style).
  String f(String key, List<Object?> args) {
    var s = get(key);
    for (var i = 0; i < args.length; i++) {
      s = s.replaceAll('{$i:F0}', _fmtNum(args[i]));
      s = s.replaceAll('{$i}', '${args[i]}');
    }
    return s;
  }

  String _fmtNum(Object? v) {
    if (v is num) return v.round().toString();
    return '$v';
  }

  static const languages = ['en', 'cs', 'sk'];
  static const languageNames = {
    'en': 'English',
    'cs': 'Čeština',
    'sk': 'Slovenčina',
  };
}
