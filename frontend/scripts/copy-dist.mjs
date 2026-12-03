// Copy frontend build output to web/dist/ for Go embedding
import { cpSync, rmSync, mkdirSync, existsSync } from "fs";
import { resolve, dirname } from "path";
import { fileURLToPath } from "url";

const __dirname = dirname(fileURLToPath(import.meta.url));
const src = resolve(__dirname, "../dist");
const dest = resolve(__dirname, "../../web/dist");

if (!existsSync(src)) {
  console.error("❌ Build output not found at", src);
  console.error("   Run 'npm run build' first.");
  process.exit(1);
}

// Clean destination
if (existsSync(dest)) {
  rmSync(dest, { recursive: true, force: true });
}
mkdirSync(dest, { recursive: true });

// Copy. Windows occasionally reports EIO here when an antivirus scanner or a
// still-running dev server holds a handle inside the folder; a short pause and
// a retry clears it. Without the retry the destination is left empty and the
// Go build fails on the go:embed pattern, which is a very confusing failure.
function sleepSync(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

let copied = false;
for (let attempt = 1; attempt <= 4 && !copied; attempt += 1) {
  try {
    cpSync(src, dest, { recursive: true });
    copied = true;
  } catch (error) {
    console.warn(`⚠️  copy attempt ${attempt} failed (${error.code || error.message})`);
    if (attempt === 4) {
      console.error("❌ Could not copy the build into web/dist. Stop the running server and retry.");
      throw error;
    }
    sleepSync(400 * attempt);
  }
}

console.log("✅ Frontend build copied to web/dist/");
