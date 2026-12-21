// Runs a dart2wasm program in Node as a page would:
// `node run_wasm.mjs <entry.mjs>`.
//
// The loader asks the page for each deferred module by the file name the
// compiler gave it; this page fetches it from beside the loader, as one served
// from the same directory would, so a module that is not there fails the load.
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';

const loaderFile = path.resolve(process.argv[2]);
const dir = path.dirname(loaderFile);
const loader = await import(url.pathToFileURL(loaderFile).href);
const app = await loader.compile(
  fs.readFileSync(path.join(dir, path.basename(loaderFile, '.mjs') + '.wasm')),
);
const instance = await app.instantiate({}, {
  loadDeferredModules: async (names, load) => {
    for (const name of names) {
      await load(name, fs.readFileSync(path.join(dir, name)));
    }
  },
});
instance.invokeMain();
