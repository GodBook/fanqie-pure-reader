import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/reading_upgrade.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('升级只删除退役配置关联的密钥与检索索引，保留阅读存储', () async {
    final root = await Directory.systemTemp.createTemp('reading-upgrade-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    const key = 'novel_ai_key_v1_0123456789abcdef0123456789abcdef';
    const box = 'novel_ai_read_scope_v1';
    const prefsKey = 'novel_ai_settings_v1';
    final storage = InMemorySecureKeyStorage();
    await storage.write(key, 'fixture');
    await storage.write(SecureKeyProvider.hiveBoxKeyName, 'reading');
    await (await Hive.openBox(box)).close();
    await (await Hive.openBox('books')).close();
    SharedPreferences.setMockInitialValues({
      prefsKey: jsonEncode({'credentialRef': key}),
      'theme': 'dark',
    });
    final prefs = await SharedPreferences.getInstance();
    await cleanRetiredReadingData(storage: storage);
    expect(await storage.read(key), isNull);
    expect(prefs.containsKey(prefsKey), isFalse);
    expect(await Hive.boxExists(box), isFalse);
    expect(await Hive.boxExists('books'), isTrue);
    expect(prefs.getString('theme'), 'dark');
    await prefs.setString(
      prefsKey,
      jsonEncode({'credentialRef': SecureKeyProvider.hiveBoxKeyName}),
    );
    await cleanRetiredReadingData(storage: storage);
    expect(await storage.read(SecureKeyProvider.hiveBoxKeyName), 'reading');
  });
}
