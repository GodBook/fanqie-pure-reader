import 'dart:convert';
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/novel_backup_service.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:pdfrx/pdfrx.dart';

String _fixture() {
  const stream = 'BT /F1 16 Tf 10 100 Td (harbor) Tj ET';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${stream.length} >>\nstream\n$stream\nendstream',
    '<< /Title (Sea Letter) /Author (Test Author) >>',
  ];
  final data = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final object in objects) {
    offsets.add(data.length);
    data.writeln('${offsets.length} 0 obj\n$object\nendobj');
  }
  final xref = data.length;
  data.writeln('xref\n0 8\n0000000000 65535 f ');
  for (final n in offsets) {
    data.writeln('${n.toString().padLeft(10, '0')} 00000 n ');
  }
  data.writeln(
    'trailer\n<< /Size 8 /Root 1 0 R /Info 7 0 R >>\nstartxref\n$xref\n%%EOF',
  );
  return data.toString();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => Directory.systemTemp.path,
  );
  late Directory root;
  late ImportedBookStore store;
  late File file;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('novel-pdf-');
    store = ImportedBookStore(rootDirectoryProvider: () async => root);
    file = File('${root.path}/picked.pdf');
    PlatformChannels.invoke = (channel, method, args) async => {
      'name': 'sample.PDF',
      'pdfPath': file.path,
    };
  });
  tearDown(() async {
    PlatformChannels.invoke = null;
    await root.delete(recursive: true);
  });
  test('PDF 文档信息、首页、私有文件、页码身份及重复导入', () async {
    Future<ImportedBook> pick() async {
      await file.writeAsBytes(ascii.encode(_fixture()));
      return (await store.pickAndImport())!;
    }

    final book = await pick();
    expect(book.title, 'Sea Letter');
    expect(book.author, 'Test Author');
    expect(book.extent, '2 页');
    expect(book.chapters.last.itemId, '${book.id}:page:1');
    expect(await File(book.coverPath!).length(), greaterThan(50));
    final doc = await PdfDocument.openFile(book.pdfPath);
    try {
      expect((await doc.pages.first.loadText())?.fullText, contains('harbor'));
    } finally {
      await doc.dispose();
    }
    expect((await pick()).id, book.id);
    expect((await store.books()).single.extent, '2 页');
    await store.deleteBook(book.id);
    expect(await File(book.pdfPath).exists(), false);
    expect((await pick()).id, book.id);
  });
  test('PDF 原文件另行导入后备份恢复页码和书签，备份不含正文', () async {
    SharedPreferences.setMockInitialValues({});
    Hive.init(root.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    addTearDown(Hive.close);
    await file.writeAsBytes(ascii.encode(_fixture()));
    final book = (await store.pickAndImport())!;
    final mark = ReaderBookmark(
      bookId: book.id,
      chapterId: book.chapters.last.itemId,
      title: '第 2 页',
      text: '第 2 页',
      sourceOffset: 0,
      createdAt: 99,
    );
    await ReaderBookmarkStore.instance.add(mark);
    await ShelfStore.instance.add(book.toMediaItem());
    await LibraryStore.instance.addHistory({
      'id': book.id,
      'bookId': book.id,
      'kind': 'book',
      'title': book.title,
      'episode': 1,
      'chapterCount': 2,
      'chapterId': mark.chapterId,
      'progress': 1.0,
      'time': 100,
    });
    final backup = (await NovelBackupService(
      localBookStore: store,
    ).capture()).encode();
    expect(utf8.decode(backup), isNot(contains('harbor')));
    await ReaderBookmarkStore.instance.remove(mark.key);
    await ShelfStore.instance.removeKeys([
      ShelfStore.keyOf(book.toMediaItem()),
    ]);
    await LibraryStore.instance.removeHistoryEntry(book.id, 'book');
    final other = ImportedBookStore(
      rootDirectoryProvider: () async => Directory('${root.path}/new'),
    );
    await file.writeAsBytes(ascii.encode(_fixture()));
    final next = (await other.pickAndImport())!;
    expect(next.id, isNot(book.id));
    await NovelBackupService(
      localBookStore: other,
    ).restore(NovelBackup.decode(backup));
    expect(
      (await ReaderBookmarkStore.instance.loadBook(next.id)).single.chapterId,
      next.chapters.last.itemId,
    );
    expect((await LibraryStore.instance.historyEntry(next.id))?['episode'], 1);
    expect(ShelfStore.instance.containsItem(next.toMediaItem()), isTrue);
  });

  test('损坏和空白 PDF 不入库并清理临时文件', () async {
    for (final text in ['', '%PDF-1.4 bad']) {
      await file.writeAsString(text);
      await expectLater(store.pickAndImport(), throwsFormatException);
      expect(await file.exists(), isFalse);
      expect(await store.books(), isEmpty);
    }
  });
}
