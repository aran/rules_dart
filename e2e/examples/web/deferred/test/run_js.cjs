// Runs a dart2js program in Node as a page would: `node run_js.cjs <entry.js>`.
//
// The program loads each deferred part by URL relative to its own script,
// `document.currentScript.src`, and hands the URL to `dartDeferredLibraryLoader`
// when a page defines one. This one reads the file at that URL and runs it, so
// a part that is not beside the entry file, under the name the entry file
// asks for, fails the load.
const fs = require('node:fs');
const path = require('node:path');
const url = require('node:url');
const vm = require('node:vm');

const entry = path.resolve(process.argv[2]);
globalThis.self = globalThis;
globalThis.document = {
  currentScript: {src: url.pathToFileURL(entry).href, getAttribute: () => null},
};
globalThis.dartDeferredLibraryLoader = (uri, loaded, failed) => {
  try {
    const file = url.fileURLToPath(uri);
    vm.runInThisContext(fs.readFileSync(file, 'utf8'), {filename: file});
    loaded();
  } catch (e) {
    failed(e);
  }
};
process.on('unhandledRejection', (e) => {
  console.error(e);
  process.exit(1);
});
vm.runInThisContext(fs.readFileSync(entry, 'utf8'), {filename: entry});
