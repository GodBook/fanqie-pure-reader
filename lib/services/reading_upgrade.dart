import 'dart:convert';

import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_key_provider.dart';

// Delete only legacy question settings, their referenced credential and index.
// A failed secure-store operation keeps the reference for the next launch.
Future<void> cleanRetiredReadingData({
  SecureKeyStorage storage = const FlutterSecureKeyStorage(),
}) async {
  const key = 'novel_ai_settings_v1';
  const box = 'novel_ai_read_scope_v1';
  try {
    if (await Hive.boxExists(box)) await Hive.deleteBoxFromDisk(box);
  } catch (_) {}
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null) return;
    Object? settings;
    try {
      settings = jsonDecode(raw);
    } on FormatException {
      await prefs.remove(key);
      return;
    }
    final ref = settings is Map ? settings['credentialRef'] : null;
    if (ref is String &&
        RegExp(r'^novel_ai_key_v1_[0-9a-f]{32}$').hasMatch(ref)) {
      await storage.delete(ref);
    }
    await prefs.remove(key);
  } catch (_) {}
}
