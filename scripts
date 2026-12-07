// Copies the barcode, database and font files into www so the app works offline.
const fs = require("fs");
const path = require("path");
const copy = (from, to) => { fs.mkdirSync(path.dirname(to), { recursive: true }); fs.copyFileSync(from, to); };
copy("node_modules/@zxing/library/umd/index.min.js", "www/zxing.min.js");
copy("node_modules/@supabase/supabase-js/dist/umd/supabase.js", "www/supabase.js");
try {
  const base = "node_modules/@fontsource-variable/figtree/files";
  const f = fs.readdirSync(base).find((n) => /latin-wght-normal\.woff2$/.test(n));
  if (f) copy(path.join(base, f), "www/fonts/figtree.woff2");
  else console.log("Figtree font file not found, using the system font");
} catch (e) {
  console.log("Figtree font not installed, using the system font");
}
