import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

/// Photos removed on the frame whose file Android will not let the app move
/// (files copied on from a computer belong to another app). They stay on disk
/// but never show again. A different photo later saved under the same name
/// has another size, so it shows normally (28 Dec 2026).
class HiddenPhotos {
  static const _key = 'hidden_photos';
  static final Map<String, int> _hidden = {};

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _hidden.clear();
    for (final s in prefs.getStringList(_key) ?? const <String>[]) {
      final i = s.lastIndexOf('|');
      if (i > 0) _hidden[s.substring(0, i)] = int.tryParse(s.substring(i + 1)) ?? -1;
    }
  }

  static Future<void> add(File f) async {
    _hidden[f.path] = await f.length();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, [for (final e in _hidden.entries) '${e.key}|${e.value}']);
  }

  static bool contains(File f) {
    final size = _hidden[f.path];
    if (size == null) return false;
    try {
      return f.lengthSync() == size;
    } catch (_) {
      return true;
    }
  }
}
