import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/imported_book_store.dart';
import '../services/library_store.dart';
import '../services/reader_bookmark_store.dart';
import '../services/reader_history.dart';

class NovelPdfReader extends StatefulWidget {
  const NovelPdfReader({
    super.key,
    required this.book,
    required this.initialPage,
    required this.preferences,
  });
  final ImportedBook book;
  final int initialPage;
  final SharedPreferences preferences;
  @override
  State<NovelPdfReader> createState() => _PdfReaderState();
}

typedef _Entry = ({String title, int page, int depth});

class _PdfReaderState extends State<NovelPdfReader> {
  static const _nightKey = 'pdf_night';
  static const _horizontalKey = 'pdf_horizontal';
  final _controller = PdfViewerController();
  late final _search = PdfTextSearchSession(_controller);
  final _bookmarkStore = ReaderBookmarkStore.instance;
  final _history = ReaderHistory(LibraryStore.instance);
  final _query = TextEditingController();
  late int _page = widget.initialPage;
  int get _count => widget.book.chapters.length;
  late bool _horizontal = widget.preferences.getBool(_horizontalKey) ?? false;
  bool? _night;
  bool _visible = true, _searching = false, _ready = false, _saving = false;
  List<_Entry> _outline = [];
  Map<int, ReaderBookmark> _marks = {};
  ReaderBookmark? get _mark => _marks[_page];

  @override
  void initState() {
    super.initState();
    _night = widget.preferences.getBool(_nightKey);
    _loadMarks();
  }

  Future<void> _loadMarks() async {
    try {
      final records = await _bookmarkStore.loadBook(widget.book.id);
      if (!mounted) return;
      final byId = {for (final r in records) r.chapterId: r};
      setState(
        () => _marks = {
          for (var i = 0; i < _count; i++)
            i + 1: ?byId[widget.book.chapters[i].itemId],
        },
      );
    } catch (_) {
      _message('书签暂时无法读取');
    }
  }

  Future<void> _toggleMark() async {
    if (_saving) return;
    _saving = true;
    final mark = _mark;
    try {
      if (mark != null) {
        await _bookmarkStore.remove(mark.key);
      } else {
        final chapter = widget.book.chapters[_page - 1];
        await _bookmarkStore.add(
          ReaderBookmark(
            bookId: widget.book.id,
            chapterId: chapter.itemId,
            title: chapter.title,
            text: chapter.title,
            sourceOffset: 0,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
      await _loadMarks();
      _message(mark == null ? '已添加书签' : '已移除书签');
    } catch (_) {
      _message('书签保存失败，请重试');
    } finally {
      _saving = false;
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(text), duration: const Duration(seconds: 1)),
        );
    }
  }

  void _save() {
    final book = widget.book;
    unawaited(
      _history.save({
        'id': book.id,
        'bookId': book.id,
        'title': book.title,
        'kind': 'book',
        'cover': book.coverPath ?? '',
        'author': book.author,
        'chapterId': book.chapters[_page - 1].itemId,
        'episode': _page - 1,
        'chapterCount': _count,
        'progress': _page / _count,
        'position': 0.0,
        'maxScroll': 0.0,
        'textOffset': 0,
        'time': DateTime.now().millisecondsSinceEpoch,
      }, createHistory: true),
    );
  }

  Future<void> _onReady(PdfDocument doc, PdfViewerController viewer) async {
    if (!mounted) return;
    setState(() => _ready = true);
    _save();
    try {
      final outline = await doc.loadOutline();
      final entries = <_Entry>[];
      void add(List<PdfOutlineNode> nodes, int depth) {
        if (depth > 32) return;
        for (final node in nodes) {
          final page = node.dest?.pageNumber;
          if (page != null && page >= 1 && page <= _count) {
            entries.add((title: node.title, page: page, depth: depth));
          }
          add(node.children, depth + 1);
        }
      }

      add(outline, 0);
      if (mounted) setState(() => _outline = entries);
    } catch (_) {
      /* A missing or invalid outline falls back to page numbers. */
    }
  }

  void _changed(int? page) {
    if (!mounted ||
        !_ready ||
        page == null ||
        page == _page ||
        page < 1 ||
        page > _count) {
      return;
    }
    setState(() => _page = page);
    _save();
  }

  void _jump(int page) {
    if (!_controller.isReady || page < 1 || page > _count) return;
    unawaited(
      _controller.goToPage(
        pageNumber: page,
        duration: Duration.zero,
        anchor: _horizontal ? PdfPageAnchor.center : PdfPageAnchor.top,
      ),
    );
  }

  Future<void> _directory() async {
    final marks = _marks.keys.toList()..sort();
    final result = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .72,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              TabBar(
                tabs: [
                  const Tab(text: '目录'),
                  Tab(text: '书签 ${marks.length}'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    ListView.builder(
                      itemCount: _outline.isEmpty ? _count : _outline.length,
                      itemBuilder: (_, i) {
                        final entry = _outline.isEmpty
                            ? (title: '第 ${i + 1} 页', page: i + 1, depth: 0)
                            : _outline[i];
                        return ListTile(
                          selected: entry.page == _page,
                          contentPadding: EdgeInsets.only(
                            left: 20 + entry.depth.clamp(0, 4) * 14.0,
                            right: 20,
                          ),
                          title: Text(entry.title),
                          trailing: _outline.isEmpty
                              ? null
                              : Text('${entry.page}'),
                          onTap: () => Navigator.pop(sheet, entry.page),
                        );
                      },
                    ),
                    marks.isEmpty
                        ? const Center(child: Text('点右上角书签图标，保存当前页'))
                        : ListView.builder(
                            itemCount: marks.length,
                            itemBuilder: (_, i) => ListTile(
                              leading: const Icon(Icons.bookmark),
                              title: Text('第 ${marks[i]} 页'),
                              selected: marks[i] == _page,
                              onTap: () => Navigator.pop(sheet, marks[i]),
                            ),
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && result != null) _jump(result);
  }

  Future<void> _pageDialog() async {
    var value = '';
    final result = await showDialog<int>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          final page = int.tryParse(value) ?? 0;
          final ok = page >= 1 && page <= _count;
          return AlertDialog(
            scrollable: true,
            title: const Text('跳转到页码'),
            content: TextField(
              autofocus: true,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                hintText: '1 – $_count',
                errorText: value.isNotEmpty && !ok ? '请输入有效页码' : null,
              ),
              onSubmitted: (_) {
                if (ok) Navigator.pop(dialog, page);
              },
              onChanged: (v) => update(() => value = v),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: ok ? () => Navigator.pop(dialog, page) : null,
                child: const Text('跳转'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && result != null) _jump(result);
  }

  void _closeSearch() {
    final index = _search.currentIndex;
    final page = index != null && index < _search.matches.length
        ? _search.matches[index].pageNumber
        : null;
    _search.resetTextSearch();
    _query.clear();
    setState(() => _searching = false);
    if (page != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jump(page);
      });
    }
  }

  Widget _searchBar() => Material(
    child: SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: _search,
        builder: (context, _) {
          final count = _search.matches.length;
          final status = _search.searchError != null
              ? '搜索未完成'
              : _search.isSearching
              ? '搜索中…'
              : count > 0
              ? '${(_search.currentIndex ?? 0) + 1} / $count'
              : _search.pattern == null
              ? ''
              : '无匹配文字';
          return Row(
            children: [
              IconButton(
                tooltip: '退出搜索',
                onPressed: _closeSearch,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: TextField(
                  controller: _query,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: '搜索全文',
                    border: InputBorder.none,
                  ),
                  onChanged: (v) => _search.startTextSearch(v.trim()),
                  onSubmitted: (v) => _search.startTextSearch(
                    v.trim(),
                    searchImmediately: true,
                  ),
                ),
              ),
              if (status.isNotEmpty)
                Flexible(
                  child: Text(
                    status,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              IconButton(
                tooltip: '上一处',
                onPressed: count > 0 ? _search.goToPrevMatch : null,
                icon: const Icon(Icons.keyboard_arrow_up),
              ),
              IconButton(
                tooltip: '下一处',
                onPressed: count > 0 ? _search.goToNextMatch : null,
                icon: const Icon(Icons.keyboard_arrow_down),
              ),
            ],
          );
        },
      ),
    ),
  );

  @override
  void dispose() {
    _search.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final night = _night ?? Theme.of(context).brightness == Brightness.dark;
    final background = night
        ? const Color(0xff141719)
        : const Color(0xffe4e3df);
    final theme = Theme.of(context);
    return Theme(
      data: theme.brightness == (night ? Brightness.dark : Brightness.light)
          ? theme
          : ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: theme.colorScheme.primary,
                brightness: night ? Brightness.dark : Brightness.light,
              ),
            ),
      child: PopScope(
        canPop: !_searching,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _searching) _closeSearch();
        },
        child: Scaffold(
          backgroundColor: background,
          appBar: !_visible
              ? null
              : _searching
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(56),
                  child: _searchBar(),
                )
              : AppBar(
                  title: Text(
                    widget.book.title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  actions: [
                    IconButton(
                      tooltip: '搜索全文',
                      onPressed: _ready
                          ? () => setState(() => _searching = true)
                          : null,
                      icon: const Icon(Icons.search),
                    ),
                    IconButton(
                      tooltip: _mark == null ? '添加书签' : '移除书签',
                      onPressed: _ready ? _toggleMark : null,
                      icon: Icon(
                        _mark == null ? Icons.bookmark_outline : Icons.bookmark,
                      ),
                    ),
                  ],
                ),
          body: SafeArea(
            child: PdfViewer.file(
              widget.book.pdfPath,
              fontManager: localPdfFonts,
              controller: _controller,
              initialPageNumber: widget.initialPage,
              params: PdfViewerParams(
                backgroundColor: background,
                layoutStrategy: SequentialPagesLayout(
                  scrollDirection: _horizontal
                      ? Axis.horizontal
                      : Axis.vertical,
                  fitMode: _horizontal ? PdfFitMode.fit : PdfFitMode.fill,
                  margin: 4,
                  spacing: 6,
                ),
                paging: _horizontal ? const PdfPaging() : null,
                pageAnchor: _horizontal
                    ? PdfPageAnchor.center
                    : PdfPageAnchor.top,
                pageImageColorFilter: night
                    ? const ColorFilter.matrix([
                        -.86,
                        0,
                        0,
                        0,
                        240,
                        0,
                        -.86,
                        0,
                        0,
                        239,
                        0,
                        0,
                        -.84,
                        0,
                        237,
                        0,
                        0,
                        0,
                        1,
                        0,
                      ])
                    : null,
                pagePaintCallbacks: [_search.pageTextMatchPaintCallback],
                onViewerReady: _onReady,
                onPageChanged: _changed,
                onGeneralTap: (context, controller, details) {
                  if (details.type != PdfViewerGeneralTapType.tap) return false;
                  if (_searching) {
                    FocusManager.instance.primaryFocus?.unfocus();
                  } else {
                    setState(() => _visible = !_visible);
                  }
                  return true;
                },
                errorBannerBuilder: (_, _, _, _) =>
                    const Center(child: Text('PDF 无法打开，请检查原文件后重新导入')),
              ),
            ),
          ),
          bottomNavigationBar: !_visible || _searching
              ? null
              : Material(
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '目录与书签',
                            onPressed: _ready ? _directory : null,
                            icon: const Icon(Icons.format_list_bulleted),
                          ),
                          IconButton(
                            tooltip: '上一页',
                            onPressed: _page > 1
                                ? () => _jump(_page - 1)
                                : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          Expanded(
                            child: TextButton(
                              onPressed: _ready ? _pageDialog : null,
                              child: FittedBox(child: Text('$_page / $_count')),
                            ),
                          ),
                          IconButton(
                            tooltip: '下一页',
                            onPressed: _page < _count
                                ? () => _jump(_page + 1)
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                          IconButton(
                            tooltip: _horizontal ? '纵向滚动' : '横向翻页',
                            onPressed: !_ready
                                ? null
                                : () {
                                    final page = _page;
                                    setState(() => _horizontal = !_horizontal);
                                    unawaited(
                                      widget.preferences.setBool(
                                        _horizontalKey,
                                        _horizontal,
                                      ),
                                    );
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) _jump(page);
                                        });
                                    _message(_horizontal ? '横向翻页' : '纵向滚动');
                                  },
                            icon: Icon(
                              _horizontal ? Icons.swap_vert : Icons.swap_horiz,
                            ),
                          ),
                          IconButton(
                            tooltip: night ? '日间模式' : '夜间模式',
                            onPressed: () {
                              setState(() => _night = !night);
                              unawaited(
                                widget.preferences.setBool(_nightKey, !night),
                              );
                            },
                            icon: Icon(
                              night
                                  ? Icons.light_mode_outlined
                                  : Icons.dark_mode_outlined,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
