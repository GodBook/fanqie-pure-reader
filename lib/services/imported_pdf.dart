part of 'imported_book_store.dart';

List<Chapter> _pdfChapters(String id, int count) => List.generate(
  count,
  (i) => Chapter(itemId: '$id:page:$i', title: '第 ${i + 1} 页', volumeName: ''),
);

// PDFium returns a byte count including the UTF-16 terminator. Read metadata
// on its worker, while the document handle is borrowed and before rendering.
(String, String) _pdfMetadata(int handle) {
  final api = native.getPdfium(modulePath: Pdfrx.pdfiumModulePath);
  final doc = native.FPDF_DOCUMENT.fromAddress(handle);
  String field(String tag) => using((arena) {
    final name = tag.toNativeUtf8(allocator: arena).cast<ffi.Char>();
    final length = api.FPDF_GetMetaText(doc, name, ffi.nullptr, 0);
    if (length < 4 || length > 4096 || length.isOdd) return '';
    final buffer = arena<ffi.Uint16>(length ~/ 2);
    if (api.FPDF_GetMetaText(doc, name, buffer.cast(), length) != length) {
      return '';
    }
    return String.fromCharCodes(
      buffer.asTypedList(length ~/ 2 - 1),
    ).replaceAll(RegExp(r'[\x00-\x1f]+'), ' ').trim();
  });
  return (field('Title'), field('Author'));
}

Future<Uint8List?> _pdfCover(PdfPage page) async {
  final scale = 640 / max(page.width, page.height);
  final bitmap = await page.render(
    fullWidth: max(1.0, page.width * scale),
    fullHeight: max(1.0, page.height * scale),
    backgroundColor: 0xffffffff,
  );
  if (bitmap == null) return null;
  try {
    final image = await bitmap.createImage();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      return png?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    bitmap.dispose();
  }
}

extension _ImportPdf on ImportedBookStore {
  Future<ImportedBook> _importPdf(File source, String name) async {
    final size = await source.length();
    if (size == 0 || size > 512 * 1024 * 1024) {
      throw const FormatException('PDF 为空或超过 512 MB');
    }
    final path = source.path;
    final hash = await Isolate.run(
      () async => (await sha256.bind(File(path).openRead()).first).toString(),
    );
    final identities = await _readIdentities();
    final id = identities[hash] ?? _newId();
    final previous = await book(id);
    if (previous != null &&
        previous.isPdf &&
        await File(previous.pdfPath).exists()) {
      return previous;
    }
    if (previous != null) {
      throw const FormatException('本地副本不完整，请在本地小说中删除该副本后重新导入');
    }
    await prepareLocalPdf();
    late PdfDocument doc;
    try {
      doc = await PdfDocument.openFile(path);
    } catch (_) {
      throw const FormatException('无法打开 PDF，请确认文件完整且没有密码保护');
    }
    var title = _fileTitle(name);
    var author = '';
    Uint8List? cover;
    late int count;
    try {
      count = doc.pages.length;
      if (count < 1 || count > _maxImportedChapters) {
        throw const FormatException('PDF 页数应在 1 至 20000 页之间');
      }
      try {
        final fields = await doc.useNativeDocumentHandle(_pdfMetadata);
        if (fields.$1.isNotEmpty && fields.$1.toLowerCase() != 'untitled') {
          title = fields.$1;
        }
        author = fields.$2;
      } catch (_) {
        /* Metadata is optional. */
      }
      try {
        cover = await _pdfCover(doc.pages.first);
      } catch (_) {
        /* Use the title cover. */
      }
    } finally {
      await doc.dispose();
    }
    final root = await _root();
    final staging = await root.createTemp('.pdf_');
    final target = '${root.path}${Platform.pathSeparator}$id';
    try {
      await source.rename('${staging.path}/document.pdf');
      if (cover != null) {
        await File(
          '${staging.path}/cover.png',
        ).writeAsBytes(cover, flush: true);
      }
      final record = ImportedBook._(
        id: id,
        title: title,
        author: author,
        format: 'pdf',
        addedAt: DateTime.now(),
        directory: target,
        coverFile: cover == null ? null : 'cover.png',
        chapters: _pdfChapters(id, count),
        chapterFiles: const [],
      );
      await File(
        '${staging.path}/book.json',
      ).writeAsString(jsonEncode(record._toManifest()), flush: true);
      identities[hash] = id;
      await _writeIdentities(identities);
      await staging.rename(target);
      _chapterManifests.remove(id);
      return record;
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    }
  }
}

Future<void>? _pdfSetup;
Future<void> prepareLocalPdf() =>
    _pdfSetup ??= _initLocalPdf().catchError((Object error, StackTrace stack) {
      _pdfSetup = null;
      Error.throwWithStackTrace(error, stack);
    });

final localPdfFonts = PdfFontManager(resolvers: [_SystemChineseFonts()]);

class _SystemChineseFonts extends PdfFontResolver {
  static String? sans;
  static String? serif;
  static const song = [
    'STSong-Light',
    'STSong',
    'SimSun',
    'NSimSun',
    '宋体',
    'MingLiU',
    'PMingLiU',
    'FangSong',
    'KaiTi',
    'Songti',
  ];
  static const hei = [
    'Heiti',
    'STHeiti',
    'SimHei',
    '黑体',
    'MicrosoftYaHei',
    'Microsoft YaHei',
    '微软雅黑',
    'NotoSansCJKsc-Regular',
  ];
  @override
  PdfFontResolution? resolve(
    PdfFontQuery query,
    PdfFontResolveContext context,
  ) {
    if (query.charset != PdfFontCharset.gb2312 &&
        query.charset != PdfFontCharset.chineseBig5 &&
        !RegExp(
          r'[\u3400-\u9fff]|song|hei|mingliu|cjk|yahei',
          caseSensitive: false,
        ).hasMatch(query.face)) {
      return null;
    }
    final file =
        RegExp(
          'song|mingliu|serif|宋',
          caseSensitive: false,
        ).hasMatch(query.face)
        ? serif
        : sans;
    return file == null
        ? null
        : PdfFontResolution.localFontFile(fontFilePath: file);
  }
}

Future<void> _initLocalPdf() async {
  await pdfrxFlutterInitialize();
  if (!Platform.isAndroid) return;
  // PDFium resolves non-embedded fonts by face name. Register Android files
  // before opening either the thumbnail or the reader. No network font lookup.
  const paths = [
    '/system/fonts/NotoSansCJK-Regular.ttc',
    '/system/fonts/NotoSansSC-Regular.otf',
    '/system/fonts/DroidSansFallback.ttf',
    '/system/fonts/NotoSerifCJK-Regular.ttc',
  ];
  final available = <String>[];
  for (final path in paths) {
    if (await File(path).exists()) available.add(path);
  }
  if (available.isEmpty) return;
  _SystemChineseFonts.sans = available.first;
  _SystemChineseFonts.serif = available.last;
  await localPdfFonts.prepare();
  for (final face in [
    ..._SystemChineseFonts.hei,
    ..._SystemChineseFonts.song,
  ]) {
    await PdfrxEntryFunctions.instance.addFontFile(
      face: face,
      filePath: _SystemChineseFonts.song.contains(face)
          ? available.last
          : available.first,
    );
  }
}
