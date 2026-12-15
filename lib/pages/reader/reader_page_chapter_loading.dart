part of '../reader_page.dart';

/// Chapter text loading, caching and text replacement.
extension _ReaderPageChapterLoading on _ReaderPageState {
  TextReplacementStore get _replacementStore =>
      widget.replacementStore ?? TextReplacementStore.instance;

  Future<TextReplacementResult> _replaceContent(
    ChapterContent content,
    String title,
  ) async {
    _replacementCancellation?.cancel();
    final cancellation = _replacementCancellation =
        TextReplacementCancellation();
    await _replacementStore.load();
    return (widget.replacementEngine ?? TextReplacementEngine.instance)
        .transform(
          source: content,
          chapterTitle: title,
          snapshot: _replacementStore.snapshot,
          cancellation: cancellation,
        );
  }

  Chapter get _chapter => widget.chapters[_index];

  ChapterCache get _diskCache =>
      widget.chapterCache ?? ChapterCacheStore.instance;
  CachedBook get _cachedBook => CachedBook(
    id: widget.bookId,
    title: widget.title,
    cover: widget.cover,
    author: widget.shelfItem?.author ?? '',
    chapters: widget.chapters,
  );

  Future<void> _load({
    bool startAtEnd = false,
    ReaderChapterTurn? chapterTurn,
  }) async {
    if (widget.chapters.isEmpty) return;
    _cancelVideoOpen();
    _locationHighlightTimer?.cancel();
    _locationHighlight = null;
    _progressPreviewActive = false;
    _pendingChapterPreview = null;
    _chapterPreviewFraction = null;
    final generation = ++_loadGeneration;
    _replacementCancellation?.cancel();
    ++_replacementGeneration;
    final chapter = _chapter;
    _startVersionRefresh(chapter);
    _ideasRetryTimer?.cancel();
    if (widget.novelOnly) unawaited(_loadIdeas(chapter, generation));
    _saveTimer?.cancel();
    _setState(() {
      _loading = true;
      _ideasFailed = false;
      final rememberedIdeas = _ideasCache[_ideasKey(chapter)];
      _ideas =
          !_unverifiedChapterVersions.containsKey(chapter.itemId) &&
              rememberedIdeas?.version == chapter.version
          ? rememberedIdeas!.ideas
          : ChapterIdeas.empty;
      ++_ideasRevision;
      _progressReady = false;
      _error = null;
      _content = '';
      _replacement = null;
      _chapterContent = ChapterContent(blocks: const []);
      _chapterLayout = null;
      _layoutMode = null;
      _textOffset = 0;
      _pageIndex = 0;
      _needsRestore = true;
      _requestedStartAtEnd = startAtEnd;
      _sessionActive = false;
      _chapterTurnRequest = chapterTurn;
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);

    try {
      final loaded = await _chapterText(chapter);
      await _preferencesFuture;
      if (!mounted || generation != _loadGeneration) return;
      Map<String, dynamic>? saved;
      try {
        saved = await _history.load(widget.bookId);
        if (saved?['kind'] != null && saved?['kind'] != 'book') saved = null;
      } catch (_) {
        // History storage must not prevent an available chapter from opening.
      }
      if (!mounted || generation != _loadGeneration) return;
      // Cache updates may arrive while preferences/history are being read.
      final text = _chapterCache[chapter.itemId] ?? loaded.text;
      final content = ChapterContent.fromCacheText(text);
      if (content.withoutLeadingTitle(chapter.title).isEmpty) {
        throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
      }
      final replacement = await _replaceContent(content, chapter.title);
      if (!mounted || generation != _loadGeneration) return;
      if (_chapterCache[chapter.itemId] != null &&
          _chapterCache[chapter.itemId] != text) {
        await _load(startAtEnd: startAtEnd, chapterTurn: chapterTurn);
        return;
      }
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final cachedIdeas = _ideasCache[cacheKey];
      final cachedUnderlines = _underlineCache[cacheKey];
      final ideas =
          cachedIdeas?.version == chapter.version &&
              !_unverifiedChapterVersions.containsKey(chapter.itemId)
          ? cachedIdeas!.ideas
          : ChapterIdeas.empty;
      final underlines = cachedUnderlines?.version == chapter.version
          ? cachedUnderlines
          : null;
      ReaderChapterLayout? preparedLayout;
      final bubblesVisible = _preferences.showParagraphBubbles;
      final preparedIdeasRevision = _ideasRevision;
      final viewport = _viewportKey.currentContext?.findRenderObject();
      if (widget.novelOnly &&
          viewport is RenderBox &&
          viewport.hasSize &&
          !viewport.size.isEmpty) {
        preparedLayout = await ReaderChapterLayout.prepare(
          title: chapter.title,
          content: content,
          replacement: replacement,
          spec: _readerLayoutSpec(viewport.size),
          paragraphBubbles: bubblesVisible ? ideas.bubbleCounts : const {},
          paragraphBubbleVariants: bubblesVisible
              ? ideas.bubbleVariants
              : const {},
          underlinedParagraphs: underlines?.ids ?? const {},
          bubbleBuilder: bubblesVisible
              ? (paraIndex, count, variant) => _buildParagraphBubble(
                  paraIndex,
                  count,
                  variant,
                  sourceChapter: chapter,
                  sourceIdeas: ideas,
                )
              : null,
          cancelled: () => !mounted || generation != _loadGeneration,
        );
        if (!mounted || generation != _loadGeneration) return;
        if (_chapterCache[chapter.itemId] != null &&
            _chapterCache[chapter.itemId] != text) {
          await _load(startAtEnd: startAtEnd, chapterTurn: chapterTurn);
          return;
        }
      }
      _setState(() {
        _replacement = replacement;
        _content = text;
        _contentSourceChapter =
            _unverifiedChapterSources[chapter.itemId] ?? chapter;
        _chapterContent = content;
        _savedPosition = saved;
        _loading = false;
        _keepChapterEndAnchor = startAtEnd;
        // Reuse the last known decorations when the same chapter version is
        // opened again. This keeps the first layout identical to the final one;
        // refetching below may still update them if the data changed.
        // An index can finish while the cooperative layout yields. Publish its
        // latest value, not the earlier snapshot used to prepare the text.
        final latest = _ideasCache[cacheKey];
        _ideas =
            !_unverifiedChapterVersions.containsKey(chapter.itemId) &&
                latest?.version == chapter.version
            ? latest!.ideas
            : ideas;
        _underlines = underlines?.ids ?? const {};
        _rangeUnderlines = underlines?.ranges ?? const [];
        if (cachedIdeas != null) ++_ideasRevision;
        if (underlines != null) ++_underlineRevision;
        if (preparedLayout != null) {
          _chapterLayout = preparedLayout;
          _layoutIdeasRevision = _sameChapterIdeas(_ideas, ideas)
              ? _ideasRevision
              : preparedIdeasRevision - 1;
          _layoutUnderlineRevision = _underlineRevision;
          _layoutBubblesVisible = bubblesVisible;
        }
        _selection = null;
        _selectionBarOpen = false;
      });
      // 墨水屏切章刷一次：弹窗/翻页之外的残影来源。首章打开不闪
      // （_lastEinkRefreshChapterId 在 initState 已记为首章）。
      if (einkModeNotifier.value &&
          _lastEinkRefreshChapterId != chapter.itemId) {
        _lastEinkRefreshChapterId = chapter.itemId;
        unawaited(EinkRefreshService.instance.requestRefresh());
      }
      if (replacement.error != null) {
        _showMessage('本章替换失败，已显示原文：${replacement.error}');
      }
      if (!widget.novelOnly) unawaited(_loadIdeas(chapter, generation));
      unawaited(_prefetchAround(_index));
      unawaited(_loadUnderlines());
      if (!loaded.fetched && content.needsRefresh()) {
        unawaited(_refreshCachedChapter(chapter));
      }
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      _setState(() {
        _error = widget.novelOnly ? userErrorText(e) : '$e';
        _loading = false;
        _chapterTurnRequest = null;
      });
    }
  }

  Future<_LoadedChapter> _chapterText(Chapter chapter) async {
    final id = chapter.itemId;
    final cached = _chapterCache.remove(id);
    if (cached != null) {
      _chapterCache[id] = cached;
      return (text: cached, fetched: false);
    }
    final pending = _chapterRequests[id];
    if (pending != null) return pending;

    final request = _loadChapterText(chapter);
    _chapterRequests[id] = request;
    try {
      return await request;
    } finally {
      if (identical(_chapterRequests[id], request)) {
        _chapterRequests.remove(id);
      }
    }
  }

  Future<String> _fetchChapter(Chapter chapter) async {
    final loader = widget.chapterLoader;
    if (_isImportedBook && loader == null) {
      throw const ApiException('本地书籍文件不可用，请从原文件重新导入');
    }
    if (widget.novelOnly &&
        widget.localOnly &&
        !_offlineOnlineEnabled &&
        loader == null) {
      throw const ApiException('本章尚未下载，请联网下载后再读');
    }
    final ChapterContent content;
    if (loader == null) {
      await widget.ensureOnline?.call();
      final request = _chapterRequestHandles.start(chapter.itemId);
      try {
        content = await ApiClient.instance.withCancellation(
          request,
          () => ApiClient.instance.chapterContent(chapter.itemId),
        );
      } finally {
        _chapterRequestHandles.finish(chapter.itemId, request);
      }
    } else {
      final text = await loader(chapter);
      content = ChapterContent.isStructuredCache(text)
          ? ChapterContent.fromCacheText(text)
          : ChapterContent.fromPlainText(text, illustrationsChecked: true);
    }
    if (content.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
    }
    return content.toCacheText();
  }

  void _startVersionRefresh(Chapter chapter) {
    final id = chapter.itemId;
    if (_isImportedBook ||
        widget.localOnly ||
        _unverifiedChapterVersions[id] != chapter.version ||
        _attemptedVersionRefreshes[id] == chapter.version) {
      return;
    }
    _attemptedVersionRefreshes[id] = chapter.version;
    final revision = _chapterCacheRevisions[id] ?? 0;
    unawaited(() async {
      try {
        final text = await _fetchChapter(
          chapter,
        ).timeout(const Duration(seconds: 8));
        bool current() =>
            mounted &&
            _unverifiedChapterVersions[id] == chapter.version &&
            widget.chapters.any(
              (entry) => entry.itemId == id && entry.version == chapter.version,
            );
        if (!current() || revision != (_chapterCacheRevisions[id] ?? 0)) return;
        // Prevent a previously started cache read from publishing older text.
        _chapterCacheRevisions[id] = revision + 1;
        await _onChapterContentAvailable(chapter, text);
        if (!current() || _chapterCache[id] != text) return;
        final active = _chapter.itemId == id;
        if (active && !_loading && _content != text) return;
        _unverifiedChapterSources.remove(id);
        _unverifiedChapterVersions.remove(id);
        if (active) {
          _setState(() {
            _contentSourceChapter = chapter;
            _ideas = ChapterIdeas.empty;
            ++_ideasRevision;
          });
          unawaited(_loadIdeas(chapter, _loadGeneration));
        }
        unawaited(
          _saveFetchedNovelChapter(
            chapter,
            text,
            _chapterCacheRevisions[id] ?? 0,
          ),
        );
        final joined = _joinedKey.currentState;
        if (joined != null) unawaited(joined.refreshChapters());
      } catch (_) {
        // Keep the previous readable body; don't attach the new comment index.
      }
    }());
  }

  Future<void> _refreshCachedChapter(Chapter chapter) async {
    if (_isImportedBook || widget.localOnly) return;
    final pending = _chapterRefreshes[chapter.itemId];
    if (pending != null) return pending;
    final request = _upgradeChapter(chapter);
    _chapterRefreshes[chapter.itemId] = request;
    try {
      await request;
    } finally {
      if (identical(_chapterRefreshes[chapter.itemId], request)) {
        _chapterRefreshes.remove(chapter.itemId);
      }
    }
  }

  Future<void> _upgradeChapter(Chapter chapter) async {
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    try {
      final text = await _fetchChapter(chapter);
      if (!mounted ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        return;
      }
      final content = ChapterContent.fromCacheText(text);
      // This request only refreshes an existing cache, even if its memory
      // entry was evicted while fetching. Partial content cannot improve it.
      if (!content.illustrationsChecked) return;
      var catalogReady = true;
      try {
        await _ensureCatalog();
      } catch (_) {
        catalogReady = false;
      }
      if (!mounted ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        return;
      }
      final update = _onChapterContentAvailable(chapter, text);
      // The callback publishes its raw cache revision synchronously before
      // awaiting conversion. A newer batch may supersede it during that await.
      final publishedRevision = _chapterCacheRevisions[chapter.itemId] ?? 0;
      await update;
      if (!catalogReady ||
          !mounted ||
          publishedRevision != (_chapterCacheRevisions[chapter.itemId] ?? 0) ||
          _chapterCache[chapter.itemId] != text) {
        return;
      }
      try {
        await _diskCache.write(
          bookId: widget.bookId,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: text,
        );
      } catch (_) {
        // A disk failure does not hide newly fetched illustrations.
      }
    } catch (_) {
      // Legacy text remains immediately readable, including while offline.
    }
  }

  void _rememberChapter(String id, String text) {
    _chapterCache.remove(id);
    _chapterCache[id] = text;
    while (_chapterCache.length > 5) {
      _chapterCache.remove(
        _chapterCache.keys.firstWhere((id) => id != _chapter.itemId),
      );
    }
  }

  // Note: 批量补图与预取共享缓存版本，迟到旧结果不能覆盖新图文；见
  // .agents/notes/implemented/bug-fix/2026-09-10-reader-illustrations.md
  Future<void> _onChapterContentAvailable(Chapter chapter, String text) async {
    // A cache hit must not invalidate an in-flight signature refresh.
    if (!mounted || _chapterCache[chapter.itemId] == text) return;
    final fetched = ChapterContent.fromCacheText(text);
    final cached = _chapterCache[chapter.itemId];
    final previous = cached == null
        ? null
        : ChapterContent.fromCacheText(cached);
    final content = fetched.preferCompleteCache(previous);
    if (!identical(content, fetched)) return;
    _chapterCacheRevisions.update(
      chapter.itemId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    _rememberChapter(chapter.itemId, text);
    // The same chapter may have been left and reopened while this one
    // deduplicated refresh was pending. Its identity still makes it current.
    if (_loading || chapter.itemId != _chapter.itemId || text == _content) {
      return;
    }
    final generation = ++_replacementGeneration;
    final loadGeneration = _loadGeneration;
    final replacement = await _replaceContent(content, chapter.title);
    if (!mounted ||
        generation != _replacementGeneration ||
        loadGeneration != _loadGeneration ||
        chapter.itemId != _chapter.itemId ||
        _chapterCache[chapter.itemId] != text) {
      return;
    }
    final hasImages = _chapterContent.hasImages;
    final restoring = _needsRestore;
    final offset = hasImages
        ? _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? _textOffset
        : _chapterLayout?.legacyOffsetForText(_textOffset) ?? _textOffset;
    _setState(() {
      if (restoring) {
        // A fast refresh may finish before the old cache's first layout.
        // Preserve the history/start-at-end request until it is restored.
        if (!hasImages && _savedPosition?['positionVersion'] == 2) {
          _savedPosition = {...?_savedPosition, 'positionVersion': 1};
        }
      } else {
        _savedPosition = {
          'chapterId': chapter.itemId,
          'positionVersion': hasImages ? 2 : 1,
          'textOffset': offset,
        };
        _requestedStartAtEnd = false;
      }
      _content = text;
      _chapterContent = content;
      _replacement = replacement;
      _selection = null;
      _chapterLayout = null;
      _layoutMode = null;
      _needsRestore = true;
      _progressReady = false;
    });
  }

  Future<void> _ensureCatalog({List<Chapter>? expectedPrevious}) {
    if (_isImportedBook) return Future<void>.value();
    final pending = _catalogFuture;
    if (pending != null) return pending;
    final proposed = _cachedBook;
    final chapters = widget.chapters;
    late Future<void> operation;
    operation =
        () async {
          final cache = _diskCache;
          if (widget.novelOnly &&
              expectedPrevious != null &&
              cache is ConditionalChapterCatalogueReplacement) {
            await (cache as ConditionalChapterCatalogueReplacement)
                .replaceCatalogueIfUnchanged(
                  proposed,
                  expectedChapters: expectedPrevious,
                  isCurrent: () =>
                      mounted && identical(widget.chapters, chapters),
                );
          } else if (widget.novelOnly &&
              expectedPrevious == null &&
              cache is ConditionalChapterCatalogue) {
            // A shelf snapshot can be older than a follow check that committed
            // while the reader was opening. Initial display must not replace it.
            await (cache as ConditionalChapterCatalogue)
                .preserveOrCreateCatalogue(proposed);
          } else {
            await cache.saveBook(proposed);
          }
        }().catchError((Object error) {
          if (identical(_catalogFuture, operation)) _catalogFuture = null;
          throw error;
        });
    return _catalogFuture = operation;
  }

  Future<_LoadedChapter> _loadChapterText(Chapter chapter) async {
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    bool superseded() =>
        revision != (_chapterCacheRevisions[chapter.itemId] ?? 0);
    String? text;
    if (!_isImportedBook &&
        (!widget.localOnly ||
            (widget.novelOnly && widget.chapterLoader == null))) {
      try {
        final cached = await _diskCache.read(
          bookId: widget.bookId,
          chapterId: chapter.itemId,
        );
        if (cached != null &&
            cached.trim().isNotEmpty &&
            !ChapterContent.fromCacheText(
              cached,
            ).withoutLeadingTitle(chapter.title).isEmpty) {
          text = cached;
        }
      } catch (_) {
        // A storage failure must not prevent online reading.
      }
    }
    if (superseded()) return _latestChapterText(chapter);
    final fetched = text == null;
    if (fetched) {
      try {
        text = await _fetchChapter(chapter);
      } catch (_) {
        if (superseded()) return _latestChapterText(chapter);
        rethrow;
      }
      if (superseded()) return _latestChapterText(chapter);
      if (widget.novelOnly) {
        // Display fetched text without waiting for the encrypted disk queue.
        // The captured revision still prevents stale background writes.
        if (mounted) {
          _rememberChapter(chapter.itemId, text);
          if (!_isImportedBook) {
            unawaited(_saveFetchedNovelChapter(chapter, text, revision));
          }
        }
        return (text: text, fetched: true);
      }
      var chapterSuperseded = false;
      if (mounted && !_isImportedBook && !widget.localOnly) {
        try {
          await _ensureCatalog();
          if (superseded()) {
            chapterSuperseded = true;
          } else if (mounted) {
            await _diskCache.write(
              bookId: widget.bookId,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: text,
            );
          }
        } catch (_) {
          // Cache management reports storage errors; keep the fetched text usable.
        }
      }
      if (chapterSuperseded) return _latestChapterText(chapter);
    }
    if (superseded()) return _latestChapterText(chapter);
    if (mounted) _rememberChapter(chapter.itemId, text);
    return (text: text, fetched: fetched);
  }

  Future<void> _saveFetchedNovelChapter(
    Chapter chapter,
    String text,
    int revision,
  ) async {
    if (_isImportedBook) return;
    try {
      await _ensureCatalog();
      if (revision != (_chapterCacheRevisions[chapter.itemId] ?? 0) ||
          _chapterCache[chapter.itemId] != text) {
        return;
      }
      await _diskCache.write(
        bookId: widget.bookId,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: text,
      );
    } catch (_) {
      // A download reports persistence errors; reading fetched text can proceed.
    }
  }

  Future<_LoadedChapter> _latestChapterText(Chapter chapter) async {
    final cached = _chapterCache[chapter.itemId];
    return cached == null
        ? _loadChapterText(chapter)
        : (text: cached, fetched: false);
  }

  Future<void> _prefetchAround(int index) async {
    final nearby = <Chapter>[
      if (index > 0) widget.chapters[index - 1],
      if (index + 1 < widget.chapters.length) widget.chapters[index + 1],
    ];
    await Future.wait(
      nearby.map((chapter) async {
        try {
          await _chapterText(chapter);
        } catch (_) {
          // Prefetch is opportunistic; the foreground load still reports a
          // useful error and offers retry if this chapter is opened later.
        }
      }),
    );
  }
}
