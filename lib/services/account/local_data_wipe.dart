import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show
        CookieManager,
        InAppWebViewController,
        WebStorageManager,
        WebsiteDataType;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:ibiti_guardian/utils/guardian_logger.dart';

// ─── Local data wipe ─────────────────────────────────────────────────────────
//
// "Delete account" erases everything the app keeps on this device. Where the
// app keeps data (test/services/account/local_data_wipe_test.dart checks the
// code for new places, so this list cannot silently fall behind):
//   • FlutterSecureStorage — vault metadata and PIN, exchange API keys, dApp
//     permissions, EPK pause, AI control. Two Android modes are in use
//     (encrypted and default); both are cleared.
//   • SharedPreferences (legacy API) — settings, address book, AI memory,
//     tx registry, watchlists, caches.
//   • SQLite — market_memory.db in the app support folder.
//   • Files — voice/TTS temp files; the archived IBITI folder.
//   • Privy session — signed out through the vault.
//   • dApp browser — cookies, site storage, cache.
//   • Scheduled notifications (API-key reminders).
// On Android/iOS the app's own folders (temp, support, documents, cache) are
// emptied completely. On desktop those can be shared system folders (the temp
// folder is the user's), so only the app's own files are deleted there.
// ─────────────────────────────────────────────────────────────────────────────

const _log = GuardianLogger('LocalDataWipe');

/// One thing to erase. [run] throws when it could not.
class WipeStep {
  const WipeStep(this.name, this.run);
  final String name;
  final Future<void> Function() run;
}

/// Files the wipe deletes.
class WipeFiles {
  const WipeFiles({
    this.wholeDirs = const [],
    this.files = const [],
    this.databases = const [],
  });

  /// App-private folders: everything inside is deleted, the folder stays.
  final List<Directory> wholeDirs;

  /// Files or folders the app itself writes (also in shared folders).
  final List<String> files;

  /// SQLite databases: closed and deleted through sqflite first.
  final List<String> databases;
}

class LocalDataWipeResult {
  const LocalDataWipeResult(
      {this.failed = const [], this.leftovers = const []});

  /// Steps that threw.
  final List<String> failed;

  /// What the check after the wipe still found.
  final List<String> leftovers;

  bool get clean => failed.isEmpty && leftovers.isEmpty;

  @override
  String toString() =>
      'LocalDataWipeResult(failed: $failed, leftovers: $leftovers)';
}

class LocalDataWipe {
  LocalDataWipe({
    required this.signOut,
    required this.files,
    this.secureStorages = appSecureStorages,
    this.platformSteps = const [],
    Future<SharedPreferences> Function()? prefs,
    Future<void> Function(String path)? deleteDatabase,
    this.signOutTimeout = const Duration(seconds: 20),
  })  : _prefs = prefs ?? SharedPreferences.getInstance,
        _deleteDatabase = deleteDatabase ?? sqflite.deleteDatabase;

  /// The two modes the app's FlutterSecureStorage instances use. On Android
  /// both live in the same preferences file; clearing through each mode
  /// removes the entries written in that mode.
  static const appSecureStorages = <FlutterSecureStorage>[
    FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true)),
    FlutterSecureStorage(),
  ];

  /// SQLite files the app opens (MarketMemoryService._dbFile).
  static const databaseNames = <String>['market_memory.db'];

  /// Files the app writes into the temp folder (TtsService,
  /// MicRecorderService).
  static const tempFileNames = <String>[
    'guardian_tts.wav',
    'guardian_tts_chunk.wav',
    'guardian_voice_turn.m4a',
  ];

  /// Folders the app keeps in the support folder (the archived IBITI
  /// database, removed by MarketMemoryService once imported).
  static const supportDirNames = <String>['jarvis'];

  /// Privy sign-out (and the vault's own keys).
  final Future<void> Function() signOut;
  final WipeFiles files;
  final List<FlutterSecureStorage> secureStorages;

  /// Plugin stores: notifications, dApp browser data.
  final List<WipeStep> platformSteps;
  final Duration signOutTimeout;
  final Future<SharedPreferences> Function() _prefs;
  final Future<void> Function(String path) _deleteDatabase;

  /// The real device: its folders, notifications and dApp browser.
  static Future<LocalDataWipe> device(
      {required Future<void> Function() signOut}) async {
    return LocalDataWipe(
      signOut: signOut,
      files: await deviceFiles(),
      platformSteps: devicePlatformSteps(),
    );
  }

  static bool get _appPrivateFolders => Platform.isAndroid || Platform.isIOS;

  static Future<WipeFiles> deviceFiles() async {
    final support = await getApplicationSupportDirectory();
    final temp = await getTemporaryDirectory();
    final databases = [
      for (final name in databaseNames) p.join(support.path, name),
    ];
    final known = <String>[
      for (final db in databases) ...[
        db,
        '$db-journal',
        '$db-wal',
        '$db-shm',
      ],
      for (final name in supportDirNames) p.join(support.path, name),
      for (final name in tempFileNames) p.join(temp.path, name),
    ];
    if (!_appPrivateFolders) {
      return WipeFiles(files: known, databases: databases);
    }
    final dirs = <String, Directory>{
      temp.path: temp,
      support.path: support,
    };
    for (final get in [
      getApplicationDocumentsDirectory,
      getApplicationCacheDirectory,
    ]) {
      try {
        final dir = await get();
        dirs[dir.path] = dir;
      } catch (e) {
        _log.w('Folder not available', e);
      }
    }
    return WipeFiles(
        wholeDirs: dirs.values.toList(), files: known, databases: databases);
  }

  /// Notifications and the dApp browser exist only on the phone builds.
  static List<WipeStep> devicePlatformSteps() => [
        if (_appPrivateFolders) ...[
          WipeStep('notifications',
              () => FlutterLocalNotificationsPlugin().cancelAll()),
          WipeStep('webCookies', () async {
            await CookieManager.instance().deleteAllCookies();
          }),
          WipeStep('webStorage', () async {
            if (Platform.isIOS) {
              await WebStorageManager.instance().removeDataModifiedSince(
                  dataTypes: WebsiteDataType.ALL,
                  date: DateTime.fromMillisecondsSinceEpoch(0));
            } else {
              await WebStorageManager.instance().deleteAllData();
            }
          }),
          WipeStep('webCache', () => InAppWebViewController.clearAllCache()),
        ],
      ];

  /// Signs out, erases every store, checks, and erases once more if the
  /// check still finds something (a background service may have written
  /// in between).
  Future<LocalDataWipeResult> wipe() async {
    final failed = <String>{};
    Future<void> run(WipeStep step) async {
      try {
        await step.run();
      } catch (e) {
        _log.e('Wipe step failed: ${step.name}', e);
        failed.add(step.name);
      }
    }

    // A sign-out that hangs (no network) must not stop the local wipe.
    await run(WipeStep('signOut', () => signOut().timeout(signOutTimeout)));
    for (final step in platformSteps) {
      await run(step);
    }
    for (final step in _storeSteps()) {
      await run(step);
    }

    var leftovers = await check();
    if (leftovers.isNotEmpty) {
      _log.w('Left after the wipe: $leftovers — wiping again');
      for (final step in _storeSteps()) {
        await run(step);
      }
      leftovers = await check();
    }
    final result =
        LocalDataWipeResult(failed: failed.toList(), leftovers: leftovers);
    _log.i('Wipe done: ${result.clean ? 'clean' : result}');
    return result;
  }

  /// Erases the stores again without signing out (for writes that happen
  /// after [wipe], e.g. while the app goes to the background).
  Future<void> wipeStoresAgain() async {
    for (final step in _storeSteps()) {
      try {
        await step.run();
      } catch (e) {
        _log.w('Repeat wipe step failed: ${step.name}', e);
      }
    }
  }

  List<WipeStep> _storeSteps() => [
        for (var i = 0; i < secureStorages.length; i++)
          WipeStep('secureStorage$i', () => secureStorages[i].deleteAll()),
        WipeStep('preferences', () async {
          final prefs = await _prefs();
          if (!await prefs.clear()) throw StateError('clear returned false');
        }),
        for (final db in files.databases)
          WipeStep('database ${p.basename(db)}', () => _deleteDatabase(db)),
        WipeStep('files', _deleteFiles),
      ];

  Future<void> _deleteFiles() async {
    Object? firstError;
    Future<void> delete(FileSystemEntity entity) async {
      try {
        if (await entity.exists()) await entity.delete(recursive: true);
      } catch (e) {
        firstError ??= e;
      }
    }

    for (final dir in files.wholeDirs) {
      if (!await dir.exists()) continue;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          await delete(entity);
        }
      } catch (e) {
        firstError ??= e;
      }
    }
    for (final path in files.files) {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      await delete(type == FileSystemEntityType.directory
          ? Directory(path)
          : File(path));
    }
    if (firstError != null) throw firstError!;
  }

  /// What is still there. Whole folders are not re-listed: the engine and
  /// plugins put caches there at any time; their deletion errors are
  /// reported by the wipe itself.
  @visibleForTesting
  Future<List<String>> check() async {
    final left = <String>[];
    for (var i = 0; i < secureStorages.length; i++) {
      try {
        final all = await secureStorages[i].readAll();
        if (all.isNotEmpty) left.add('secureStorage$i: ${all.length}');
      } catch (e) {
        left.add('secureStorage$i: unreadable');
      }
    }
    try {
      final prefs = await _prefs();
      await prefs.reload();
      final keys = prefs.getKeys();
      if (keys.isNotEmpty) left.add('preferences: ${keys.length}');
    } catch (e) {
      left.add('preferences: unreadable');
    }
    for (final path in {...files.databases, ...files.files}) {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        left.add(p.basename(path));
      }
    }
    return left;
  }
}
