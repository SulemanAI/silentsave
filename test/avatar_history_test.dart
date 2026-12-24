import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:silentsave/models/avatar_history_item.dart';
import 'package:silentsave/screens/chat_info_screen.dart';
import 'package:silentsave/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('silentsave_avatar_hist_');
    await databaseFactory.setDatabasesPath(tempDir.path);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          return tempDir.path;
        });
  });

  tearDownAll(() async {
    try {
      await DatabaseHelper.instance.close();
    } catch (_) {}
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  File createDummyImage(String name) {
    final file = File(p.join(tempDir.path, name));
    // Valid 1x1 transparent PNG bytes
    file.writeAsBytesSync(const <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
      0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ]);
    return file;
  }

  group('DatabaseHelper avatar_history (30-day retention)', () {
    setUp(() async {
      final db = await DatabaseHelper.instance.database;
      await db.delete('avatar_history');
    });

    test('deduplicates consecutive identical hashes and allows reverting', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final f1 = createDummyImage('dp_a.png');
      final f2 = createDummyImage('dp_b.png');
      final f3 = createDummyImage('dp_a_again.png');

      final id1 = await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Alice',
        app: 'com.whatsapp',
        filePath: f1.path,
        imageHash: 'hash_a',
        capturedAtMs: now - 3000,
      );
      expect(id1, greaterThan(0));

      final dupId = await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Alice',
        app: 'com.whatsapp',
        filePath: f1.path,
        imageHash: 'hash_a',
        capturedAtMs: now - 2000,
      );
      expect(dupId, -1);

      final id2 = await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Alice',
        app: 'com.whatsapp',
        filePath: f2.path,
        imageHash: 'hash_b',
        capturedAtMs: now - 1000,
      );
      expect(id2, greaterThan(0));

      // Reverting back to hash_a after hash_b is recorded as a new change
      final id3 = await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Alice',
        app: 'com.whatsapp',
        filePath: f3.path,
        imageHash: 'hash_a',
        capturedAtMs: now,
      );
      expect(id3, greaterThan(0));

      final items = await DatabaseHelper.instance.getAvatarHistory(
        'Alice',
        'WhatsApp',
      );
      expect(items.length, 3);
      expect(items.first.id, id3);
      expect(items.last.id, id1);
    });

    test('strictly excludes and prunes snapshots older than 30 days', () async {
      final now = DateTime(2026, 12, 24, 12, 0);
      final oldFile = createDummyImage('dp_old_31d.png');
      final recentFile = createDummyImage('dp_recent_29d.png');
      final todayFile = createDummyImage('dp_today.png');

      await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Bob',
        app: 'com.whatsapp',
        filePath: oldFile.path,
        imageHash: 'hash_old',
        capturedAtMs: now.subtract(const Duration(days: 31)).millisecondsSinceEpoch,
      );
      await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Bob',
        app: 'com.whatsapp',
        filePath: recentFile.path,
        imageHash: 'hash_recent',
        capturedAtMs: now.subtract(const Duration(days: 29)).millisecondsSinceEpoch,
      );
      await DatabaseHelper.instance.insertAvatarHistory(
        sender: 'Bob',
        app: 'com.whatsapp',
        filePath: todayFile.path,
        imageHash: 'hash_today',
        capturedAtMs: now.millisecondsSinceEpoch,
      );

      final visible = await DatabaseHelper.instance.getAvatarHistory(
        'Bob',
        'com.whatsapp',
        now: now,
      );
      expect(visible.length, 2);
      expect(visible.map((e) => e.imageHash).toList(), ['hash_today', 'hash_recent']);

      final pruned = await DatabaseHelper.instance.pruneExpiredAvatarHistory(
        now: now,
      );
      expect(pruned, 1);
      expect(oldFile.existsSync(), isFalse);
      expect(recentFile.existsSync(), isTrue);
      expect(todayFile.existsSync(), isTrue);
    });
  });

  group('ChatInfoScreen Profile Picture History widget', () {
    testWidgets(
      'renders 30-day DP history at 360x800 with 1.25x text scale without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.now();
        final f1 = createDummyImage('widget_dp_1.png');
        final f2 = createDummyImage('widget_dp_2.png');
        final fOld = createDummyImage('widget_dp_old.png');

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 800),
                textScaler: TextScaler.linear(1.25),
              ),
              child: ChatInfoScreen(
                sender: 'Alice',
                app: 'WhatsApp',
                avatarPath: f1.path,
                avatarHistoryOverride: [
                  AvatarHistoryItem(
                    id: 1,
                    sender: 'Alice',
                    app: 'com.whatsapp',
                    filePath: f1.path,
                    imageHash: 'h1',
                    capturedAtMs: now.millisecondsSinceEpoch,
                  ),
                  AvatarHistoryItem(
                    id: 2,
                    sender: 'Alice',
                    app: 'com.whatsapp',
                    filePath: f2.path,
                    imageHash: 'h2',
                    capturedAtMs: now
                        .subtract(const Duration(days: 5))
                        .millisecondsSinceEpoch,
                  ),
                  AvatarHistoryItem(
                    id: 3,
                    sender: 'Alice',
                    app: 'com.whatsapp',
                    filePath: fOld.path,
                    imageHash: 'h3',
                    capturedAtMs: now
                        .subtract(const Duration(days: 35))
                        .millisecondsSinceEpoch,
                  ),
                ],
              ),
            ),
          ),
        );

        for (int i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          if (find.text('Profile Picture History').evaluate().isNotEmpty) {
            break;
          }
        }

        expect(find.text('Profile Picture History'), findsOneWidget);
        expect(find.text('Last 30 days • 2'), findsOneWidget);
        expect(find.text('Current'), findsOneWidget);
        expect(find.text('5d ago'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
