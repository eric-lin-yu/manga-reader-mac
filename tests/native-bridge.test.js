// Run with: node tests/native-bridge.test.js
// No browser dependencies: verifies the native adapter's core contract.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const script = fs.readFileSync('MangaReaderMac/Resources/native-bridge.js', 'utf8');
const messages = [];
const formListeners = new Map();
const sessionBooks = new Map();
const mockedWindow = {
    webkit: { messageHandlers: { reader: { postMessage: value => messages.push(value) } } },
    changeMangaAuthor(id, name) { sessionBooks.get(id).meta.author = name; },
    changeMangaCategory(id, category) { sessionBooks.get(id).meta.category = category; },
    deleteManga(id) { sessionBooks.delete(id); }
};
const document = {
    querySelectorAll() { return []; },
    getElementById(id) {
        if (id === 'editBookForm') return { addEventListener(type, callback) { formListeners.set(type, callback); } };
        return null;
    }
};
const context = {
    window: mockedWindow, document, sessionBooks,
    URL: { createObjectURL: () => 'blob:test', revokeObjectURL: () => {} },
    db: null, shelfMetaCache: [], customAuthors: [],
    loadBookshelfData() {}, renderBookshelf() {},
    linkLocalFolder() {}, linkAuthorLibrary() {}, loadMangaFromDB() {},
    closeModal() {}, openBookshelf() {},
    async renameAuthorGroup() {}, async manageSeriesGroup() {},
    console, queueMicrotask, Map, Set, String, Array, Error, TypeError
};
vm.runInNewContext(script, context);

assert.equal(mockedWindow.NativeBridge.version, '0.2.2');
context.linkLocalFolder();
assert.equal(messages.at(-1).action, 'chooseAuthorFolder');
context.linkAuthorLibrary();
assert.equal(messages.at(-1).action, 'chooseLibraryRoot');

const page = 'manga://page/abc/0';
assert.equal(context.URL.createObjectURL(page), page);
assert.equal(context.URL.createObjectURL({}), 'blob:test');
mockedWindow.NativeBridge.setCatalog([{
    id:'abc', title:'第01集', author:'空之', series:'地海戰記',
    pages:[page, 'manga://page/abc/1']
}]);
assert.equal(sessionBooks.get('abc').meta.cover, page);
assert.equal(sessionBooks.get('abc').pages.length, 2);
assert.equal(context.shelfMetaCache.length, 1);

mockedWindow.changeMangaAuthor('abc', '新作者');
assert.equal(messages.at(-1).changes.author, '新作者');
mockedWindow.deleteManga('abc');
assert.equal(messages.at(-1).changes.hidden, true);
assert.equal(sessionBooks.has('abc'), false);
console.log('native-bridge contract tests passed');
