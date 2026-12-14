// "Delete account" erases everything the app keeps on the phone.
//
//   • every store is cleared: both secure-storage modes, SharedPreferences,
//     SQLite, app folders, known files; Privy sign-out comes first;
//   • a failing step does not stop the others and is reported;
//   • something written back during the wipe is erased by a second pass;
//   • a sign-out that hangs (no network) does not block the local wipe;
//   • desktop: only the app's own files, never the shared temp folder;
//   • census: every place lib/ stores data is one the wipe knows. A new
//     store makes this test fail until LocalDataWipe covers it.
//
// Run: flutter test test/services/account/local_data_wipe_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/account/local_data_wipe.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Secure storage whose deleteAll does nothing the first [skips] times.
class _StubbornStorage extends FlutterSecureStorage {
  _StubbornStorage(this.skips);
  int skips;

  @override
  Future<void> deleteAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (skips > 0) {
      skips--;
      return;
    }
    return super.deleteAll();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory temp;
  late Directory support;
  late List<String> calls;
  late List<String> deletedDbs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({
      'vault_evm_address': '0xabc',
      'vault_pin_hash': 'hash',
      'cex_mexc_api_key': 'key',
      'guardian_dapp_permissions_v1': '{}',
    });
    SharedPreferences.setMockInitialValues({
      'address_book_v1': '[]',
      'user_memory': 'likes BNB',
      'hasSelectedLanguage': true,
    });
    root = await Directory.systemTemp.createTemp('wipe_test_');
    temp = await Directory(p.join(root.path, 'cache')).create();
    support = await Directory(p.join(root.path, 'files')).create();
    await File(p.join(temp.path, 'guardian_tts.wav')).writeAsString('x');
    await Directory(p.join(temp.path, 'WebView', 'Cache'))
        .create(recursive: true);
    await File(p.join(support.path, 'market_memory.db')).writeAsString('db');
    await Directory(p.join(support.path, 'jarvis')).create();
    await File(p.join(support.path, 'jarvis', 'ibiti_memory.db'))
        .writeAsString('old');
    calls = [];
    deletedDbs = [];
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  WipeFiles phoneFiles() => WipeFiles(
        wholeDirs: [temp, support],
        files: [
          p.join(support.path, 'market_memory.db'),
          p.join(support.path, 'jarvis'),
          p.join(temp.path, 'guardian_tts.wav'),
        ],
        databases: [p.join(support.path, 'market_memory.db')],
      );

  LocalDataWipe wipeWith({
    WipeFiles? files,
    List<FlutterSecureStorage>? storages,
    List<WipeStep> platformSteps = const [],
    Future<void> Function()? signOut,
    Duration signOutTimeout = const Duration(seconds: 5),
  }) =>
      LocalDataWipe(
        signOut: signOut ??
            () async {
              calls.add('signOut');
            },
        files: files ?? phoneFiles(),
        secureStorages: storages ?? LocalDataWipe.appSecureStorages,
        platformSteps: platformSteps,
        deleteDatabase: (path) async {
          calls.add('database');
          deletedDbs.add(path);
          // sqflite closes the open handle and deletes the file.
          final f = File(path);
          if (await f.exists()) await f.delete();
        },
        signOutTimeout: signOutTimeout,
      );

  test('every store is cleared and the check finds nothing', () async {
    final result = await wipeWith(platformSteps: [
      WipeStep('notifications', () async => calls.add('notifications')),
      WipeStep('webCookies', () async => calls.add('webCookies')),
    ]).wipe();

    expect(result.clean, isTrue, reason: '$result');
    expect(calls.first, 'signOut', reason: 'Privy sign-out comes first');
    expect(calls, containsAll(['notifications', 'webCookies', 'database']));

    for (final storage in LocalDataWipe.appSecureStorages) {
      expect(await storage.readAll(), isEmpty);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
    expect(deletedDbs, [p.join(support.path, 'market_memory.db')]);
    // App folders are emptied but stay.
    expect(await temp.exists(), isTrue);
    expect(await support.exists(), isTrue);
    expect(temp.listSync(), isEmpty);
    expect(support.listSync(), isEmpty);
  });

  test('both secure-storage modes are cleared', () {
    final modes = LocalDataWipe.appSecureStorages
        .map((s) => s.aOptions.toMap()['encryptedSharedPreferences'])
        .toSet();
    expect(modes, {'true', 'false'});
  });

  test('a failing step is reported and does not stop the others', () async {
    final result = await wipeWith(platformSteps: [
      WipeStep('webStorage', () async => throw Exception('no WebView')),
    ]).wipe();

    expect(result.clean, isFalse);
    expect(result.failed, ['webStorage']);
    expect(result.leftovers, isEmpty, reason: 'everything else was erased');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
    expect(support.listSync(), isEmpty);
  });

  test('something left after the first pass is erased by a second pass',
      () async {
    final result = await wipeWith(
      storages: [_StubbornStorage(1)],
    ).wipe();

    expect(result.clean, isTrue, reason: '$result');
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  test('what cannot be erased is reported as left over', () async {
    final result = await wipeWith(
      storages: [_StubbornStorage(99)],
    ).wipe();

    expect(result.clean, isFalse);
    expect(result.leftovers, ['secureStorage0: 4']);
  });

  test('a sign-out that hangs does not block the local wipe', () async {
    final result = await wipeWith(
      signOut: () => Completer<void>().future, // never answers
      signOutTimeout: const Duration(milliseconds: 50),
    ).wipe();

    expect(result.failed, ['signOut']);
    expect(result.leftovers, isEmpty);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  test('desktop: only the app files, the shared temp folder is kept', () async {
    final someoneElses = File(p.join(temp.path, 'other_app.tmp'));
    await someoneElses.writeAsString('keep me');

    final result = await wipeWith(
      files: WipeFiles(
        files: [
          p.join(support.path, 'market_memory.db'),
          p.join(support.path, 'jarvis'),
          p.join(temp.path, 'guardian_tts.wav'),
        ],
        databases: [p.join(support.path, 'market_memory.db')],
      ),
    ).wipe();

    expect(result.clean, isTrue, reason: '$result');
    expect(await someoneElses.exists(), isTrue);
    expect(await File(p.join(temp.path, 'guardian_tts.wav')).exists(), isFalse);
    expect(await Directory(p.join(support.path, 'jarvis')).exists(), isFalse);
  });

  test('wipeStoresAgain erases what was written after the wipe', () async {
    final wipe = wipeWith();
    await wipe.wipe();
    // A background service writes after the wipe.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('price_cache', '{}');
    await const FlutterSecureStorage().write(key: 'late', value: 'x');

    await wipe.wipeStoresAgain();

    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  // ── Census: every place lib/ stores data is one the wipe covers ─────────
  group('storage census of lib/', () {
    final sources = <String, String>{
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart')))
        f.path.replaceAll('\\', '/'): f.readAsStringSync(),
    };

    Map<String, String> withMatch(Pattern pattern) => {
          for (final e in sources.entries)
            if (e.value.contains(pattern)) e.key: e.value,
        };

    test('secure storage: only the two modes the wipe clears', () {
      final ctor =
          RegExp(r'FlutterSecureStorage\(([^;]*?)\)\s*[;,)]', dotAll: true);
      final found = <String>[];
      for (final e in withMatch('FlutterSecureStorage(').entries) {
        expect(ctor.allMatches(e.value).length,
            'FlutterSecureStorage('.allMatches(e.value).length,
            reason: '${e.key}: a constructor this check cannot read');
        for (final m in ctor.allMatches(e.value)) {
          final args = m.group(1)!;
          found.add(e.key);
          final plain = args.trim().isEmpty;
          final encrypted = args.contains('encryptedSharedPreferences: true') &&
              !args.contains('sharedPreferencesName') &&
              !args.contains('preferencesKeyPrefix') &&
              !args.contains('iOptions') &&
              !args.contains('groupId') &&
              !args.contains('accountName');
          expect(plain || encrypted, isTrue,
              reason: '${e.key}: FlutterSecureStorage($args) is a storage '
                  'the wipe does not clear — add it to '
                  'LocalDataWipe.appSecureStorages');
        }
      }
      expect(found, isNotEmpty);
    });

    test('preferences: only the legacy API that clear() empties', () {
      for (final api in [
        'SharedPreferencesAsync',
        'SharedPreferencesWithCache',
        'SharedPreferences.setPrefix',
      ]) {
        expect(withMatch(api).keys, isEmpty,
            reason: '$api keeps data clear() does not remove');
      }
    });

    test('databases: every SQLite file is in LocalDataWipe.databaseNames', () {
      final files = withMatch('openDatabase(');
      expect(files.keys, ['lib/services/market/market_memory_service.dart'],
          reason: 'a new database: add its file to databaseNames');
      final name = RegExp(r"_dbFile = '([^']+)'")
          .firstMatch(files.values.single)!
          .group(1);
      expect(LocalDataWipe.databaseNames, contains(name));
    });

    test('files: every app file is known to the wipe', () {
      final dirs = RegExp(r'get(ApplicationDocuments|Temporary|'
          r'ApplicationSupport|ApplicationCache|External\w*|Downloads|'
          r'Library)Directory\(');
      final users = sources.entries
          .where((e) => dirs.hasMatch(e.value))
          .map((e) => e.key)
          .where((path) => path != 'lib/services/account/local_data_wipe.dart')
          .toSet();
      expect(
          users,
          {
            'lib/services/market/market_memory_service.dart',
            'lib/services/voice/mic_recorder_service.dart',
            'lib/services/voice/tts_service.dart',
          },
          reason: 'a new file location: add it to LocalDataWipe');

      final written = RegExp(r"(guardian_[a-z_]+\.(?:wav|m4a|mp3|aac))");
      final names = <String>{
        for (final path in users)
          ...written.allMatches(sources[path]!).map((m) => m.group(1)!),
      };
      expect(names, isNotEmpty);
      expect(LocalDataWipe.tempFileNames.toSet(), containsAll(names));
      expect(sources['lib/services/market/market_memory_service.dart'],
          contains("'jarvis'"));
      expect(LocalDataWipe.supportDirNames, contains('jarvis'));
    });

    test('no other storage packages', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final pkg in [
        'hive',
        'isar',
        'objectbox',
        'get_storage',
        'drift',
        'sembast',
        'realm',
        'flutter_cache_manager',
        'cached_network_image',
      ]) {
        expect(RegExp('^\\s+$pkg:', multiLine: true).hasMatch(pubspec), isFalse,
            reason: '$pkg stores data the wipe does not know about');
      }
    });
  });
}
