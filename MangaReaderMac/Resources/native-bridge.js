/* MangaReaderMac v0.2.2 — Web 1.5.8 adapter.
 * Injected in WKContentWorld.page at document end. The reader.html file itself
 * stays unmodified, so UI-only HTML upgrades do not overwrite this bridge.
 * Important: this adapter depends on the Web UI names listed in README.md.
 */
(() => {
    'use strict';

    const send = (action, payload = {}) =>
        window.webkit?.messageHandlers?.reader?.postMessage({ action, ...payload });
    const nativeBookIDs = new Set();

    function ensureWebContract() {
        const available = {
            sessionBooks: typeof sessionBooks !== 'undefined',
            loadBookshelfData: typeof loadBookshelfData === 'function',
            renderBookshelf: typeof renderBookshelf === 'function',
            linkLocalFolder: typeof linkLocalFolder === 'function',
            linkAuthorLibrary: typeof linkAuthorLibrary === 'function',
            loadMangaFromDB: typeof loadMangaFromDB === 'function'
        };
        const missing = Object.keys(available).filter(name => !available[name]);
        if (missing.length) throw new Error(`Web UI 不相容，缺少：${missing.join(', ')}`);
    }

    function notifyMetadata(meta) {
        if (!meta || !nativeBookIDs.has(meta.id)) return;
        send('saveMetadata', { id:meta.id, changes: {
            title:meta.title, author:meta.author, series:meta.series,
            category:meta.category, episode:meta.episode ?? null
        }});
    }

    function persistAllNativeMetadata() {
        for (const id of nativeBookIDs) {
            if (sessionBooks.has(id)) notifyMetadata(sessionBooks.get(id).meta);
        }
    }

    try {
        ensureWebContract();

        // The upstream web reader calls createObjectURL(blob). Native pages
        // are already safe manga:// URLs; pass those through without fetching
        // every full-size page into JS memory.
        const createObjectURL = URL.createObjectURL.bind(URL);
        const revokeObjectURL = URL.revokeObjectURL.bind(URL);
        URL.createObjectURL = function(value) {
            if (typeof value === 'string' && value.startsWith('manga://page/')) return value;
            return createObjectURL(value);
        };
        URL.revokeObjectURL = function(value) {
            if (typeof value === 'string' && value.startsWith('manga://page/')) return;
            return revokeObjectURL(value);
        };

        const originalLoadBookshelf = loadBookshelfData;
        loadBookshelfData = function() {
            if (!db) {
                shelfMetaCache = [...sessionBooks.values()].map(book => book.meta);
                renderBookshelf();
                return;
            }
            return originalLoadBookshelf();
        };

        linkLocalFolder = async function() {
            closeModal('importModal');
            send('chooseAuthorFolder');
        };
        linkAuthorLibrary = async function() {
            closeModal('importModal');
            send('chooseLibraryRoot');
        };

        const originalRenameAuthor = renameAuthorGroup;
        renameAuthorGroup = async function(...args) {
            await originalRenameAuthor(...args);
            persistAllNativeMetadata();
        };

        const originalManageSeries = manageSeriesGroup;
        manageSeriesGroup = async function(...args) {
            await originalManageSeries(...args);
            persistAllNativeMetadata();
        };

        const originalChangeAuthor = window.changeMangaAuthor;
        window.changeMangaAuthor = function(id, ...args) {
            const result = originalChangeAuthor(id, ...args);
            if (sessionBooks.has(id)) notifyMetadata(sessionBooks.get(id).meta);
            return result;
        };
        const originalChangeCategory = window.changeMangaCategory;
        window.changeMangaCategory = function(id, ...args) {
            const result = originalChangeCategory(id, ...args);
            if (sessionBooks.has(id)) notifyMetadata(sessionBooks.get(id).meta);
            return result;
        };

        // The web form modifies sessionBooks synchronously on submit.
        // Observe the committed values without changing its validation flow.
        document.getElementById('editBookForm')?.addEventListener('submit', () => {
            queueMicrotask(persistAllNativeMetadata);
        });

        const originalDelete = window.deleteManga;
        window.deleteManga = function(id, ...args) {
            const wasNative = nativeBookIDs.has(id) && sessionBooks.has(id);
            const result = originalDelete(id, ...args);
            if (wasNative && !sessionBooks.has(id)) {
                send('saveMetadata', { id, changes:{ hidden:true } });
            }
            return result;
        };

        // The web version supports File System Access and browser DB import.
        // Native builds read from NSOpenPanel instead of duplicating image data.
        document.querySelectorAll('#importModal label.import-choice').forEach(el => {
            el.style.display = 'none';
        });
        document.querySelectorAll('#importModal .import-note').forEach(el => {
            el.style.display = 'none';
        });
        const nativeImportButtons = document.querySelectorAll('#importModal button.import-choice');
        if (nativeImportButtons[0]) nativeImportButtons[0].textContent = '📁 選取作者資料夾（預設）';
        if (nativeImportButtons[1]) nativeImportButtons[1].textContent = '📚 選取多作者收藏根目錄';

        const exportButton = document.getElementById('exportLibraryButton');
        const restoreButton = document.getElementById('restoreLibraryButton');
        const backupNote = document.getElementById('exportLibraryStatus');
        const description = document.getElementById('exportLibraryDescription');

        function backupStatus(status, busy) {
            if (backupNote) backupNote.textContent = status;
            if (exportButton) exportButton.disabled = busy;
            if (restoreButton) restoreButton.disabled = busy;
        }

        if (description) description.textContent = '備份收藏資料夾的原始檔，以及漫畫名稱、排序、標籤和隱藏紀錄。請選擇另一顆硬碟或其他備份位置。';
        if (exportButton) {
            exportButton.textContent = '匯出完整備份';
            exportButton.onclick = () => {
                backupStatus('等待選擇備份位置…', true);
                send('exportBackup', { shelf: {
                    authors: customAuthors, tags: customTags, groups: savedSeriesGroups,
                    order: Object.fromEntries(shelfSeriesOrder),
                    collapsedAuthors: [...collapsedAuthors], collapsedSeries: [...collapsedSeries]
                }});
            };
        }
        if (restoreButton) {
            restoreButton.hidden = false;
            restoreButton.onclick = () => {
                if (!confirm('還原會切換到備份中的漫畫，並以備份裡的作者、群組、標籤和排序取代目前書櫃設定。要繼續嗎？')) return;
                backupStatus('等待選擇備份資料夾…', true);
                send('restoreBackup');
            };
        }

        const stringList = values => Array.isArray(values) ? values.filter(value => typeof value === 'string') : [];
        const namedLists = values => Object.entries(values || {}).filter(([, list]) => Array.isArray(list))
            .map(([name, list]) => [name, stringList(list)]);

        function restoreShelf(shelf) {
            customAuthors = stringList(shelf.authors);
            customTags = [...new Set(['未分類', ...stringList(shelf.tags)])];
            for (const name of Object.keys(savedSeriesGroups)) delete savedSeriesGroups[name];
            for (const [name, groups] of namedLists(shelf.groups)) {
                Object.defineProperty(savedSeriesGroups, name, {value: groups, configurable:true, writable:true, enumerable:true});
            }
            shelfSeriesOrder.clear();
            for (const [name, order] of namedLists(shelf.order)) shelfSeriesOrder.set(name, order);
            collapsedAuthors = new Set(stringList(shelf.collapsedAuthors));
            collapsedSeries = new Set(stringList(shelf.collapsedSeries));
            saveCustomAuthors();
            saveCustomTags();
            saveShelfSeriesOrder();
            localStorage.setItem('manga_series_groups', JSON.stringify(savedSeriesGroups));
            localStorage.setItem('manga_collapsed_authors', JSON.stringify([...collapsedAuthors]));
            localStorage.setItem('manga_collapsed_series', JSON.stringify([...collapsedSeries]));
            clearShelfFilters();
        }

        function sourceStatus(status) {
            const note = document.getElementById('nativeLibrarySourceStatus');
            if (note) note.textContent = status;
        }

        window.NativeBridge = {
            isNative: true,
            version: '0.2.2',
            setSources(sources) {
                const section = document.getElementById('nativeLibrarySources');
                const list = document.getElementById('nativeLibrarySourceList');
                if (!section || !list) return;
                section.hidden = false;
                list.replaceChildren();
                if (!sources.length) {
                    const empty = document.createElement('li');
                    empty.textContent = '尚未連結漫畫資料夾';
                    list.appendChild(empty);
                }
                for (const source of sources) {
                    const item = document.createElement('li');
                    const path = document.createElement('div');
                    path.textContent = source.connected ? source.path : `${source.path}（尚未連線）`;
                    const controls = document.createElement('div');
                    controls.className = 'library-source-controls';
                    const mode = document.createElement('select');
                    mode.setAttribute('aria-label', `${source.path} 的掃描方式`);
                    for (const [value, title] of [['authorFolder', '單一作者資料夾'], ['libraryRoot', '多作者收藏根目錄']]) {
                        const option = document.createElement('option');
                        option.value = value;
                        option.textContent = title;
                        mode.appendChild(option);
                    }
                    mode.value = source.mode;
                    mode.disabled = !source.connected;
                    const apply = document.createElement('button');
                    apply.type = 'button';
                    apply.className = 'btn';
                    apply.textContent = '套用';
                    apply.disabled = true;
                    mode.addEventListener('change', () => { apply.disabled = mode.value === source.mode; });
                    apply.addEventListener('click', () => {
                        sourceStatus('正在更新掃描方式…');
                        send('changeSourceMode', {path: source.path, mode: mode.value});
                    });
                    const refresh = document.createElement('button');
                    refresh.type = 'button';
                    refresh.className = 'btn btn-secondary';
                    refresh.textContent = '更新';
                    refresh.setAttribute('aria-label', `更新「${source.path}」`);
                    refresh.addEventListener('click', () => {
                        sourceStatus('正在掃描來源…');
                        send('refreshSource', {path: source.path});
                    });
                    const unlink = document.createElement('button');
                    unlink.type = 'button';
                    unlink.className = 'btn btn-danger';
                    unlink.textContent = '解除連結';
                    unlink.addEventListener('click', () => {
                        if (confirm(`解除「${source.path}」的書櫃連結？硬碟上的檔案和先前儲存的漫畫資訊會保留。`)) {
                            send('unlinkSource', {path: source.path});
                        }
                    });
                    controls.append(refresh, mode, apply, unlink);
                    item.append(path, controls);
                    list.appendChild(item);
                }
            },
            sourceStatus,
            backupStatus,
            restoreShelf,
            setCatalog(volumes) {
                if (!Array.isArray(volumes)) throw new TypeError('setCatalog 預期漫畫陣列');
                for (const id of nativeBookIDs) sessionBooks.delete(id);
                nativeBookIDs.clear();
                for (const book of volumes) {
                    if (typeof book.id !== 'string' || !Array.isArray(book.pages) || !book.pages.length || book.hidden) continue;
                    const meta = {
                        id:book.id, source:'native', title:book.title,
                        author:book.author || '未分類', series:book.series || '未分組',
                        category:book.category || '未分類', episode:book.episode ?? null,
                        totalPages:book.pages.length, cover:book.pages[0],
                        updatedAt:'Mac 本機漫畫資料夾'
                    };
                    sessionBooks.set(book.id, {meta, pages:book.pages});
                    nativeBookIDs.add(book.id);
                    if (meta.author && !customAuthors.includes(meta.author)) customAuthors.push(meta.author);
                }
                shelfMetaCache = [];
                loadBookshelfData();
                if (nativeBookIDs.size) openBookshelf();
                console.info(`[MangaReaderMac] Native bridge ready: ${nativeBookIDs.size} books`);
            }
        };
        console.info('[MangaReaderMac] Native bridge v0.2.2 injected');
    } catch (error) {
        console.error('[MangaReaderMac] Native bridge initialization failed', error);
        window.NativeBridge = {
            isNative: true,
            version: '0.2.2',
            setCatalog() { throw new Error(`Native Bridge 初始化失敗：${error.message}`); }
        };
    }
})();
