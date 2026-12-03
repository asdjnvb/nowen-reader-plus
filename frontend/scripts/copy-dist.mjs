// Copy frontend build output to web/dist/ for Go embedding
import { readdirSync, statSync, copyFileSync, rmSync, mkdirSync, existsSync, renameSync } from "fs";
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

// Copy into a staging directory first. Windows occasionally reports EIO when
// an antivirus scanner or a running server holds a handle inside the folder;
// copying directly onto web/dist used to leave it empty, which then broke the
// go:embed build in a very confusing way. The staging copy keeps the old dist
// intact until the new one is complete.
const staging = resolve(__dirname, `../../web/.dist-stage-${process.pid}`);
const backup = resolve(__dirname, `../../web/.dist-old-${process.pid}`);
if (existsSync(staging)) rmSync(staging, { recursive: true, force: true });
mkdirSync(staging, { recursive: true });

function sleepSync(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

// Node's cpSync() directory copy fails with EIO in this Windows environment
// even though copyFileSync() works, so walk the tree explicitly.
function copyDir(from, to) {
  mkdirSync(to, { recursive: true });
  for (const entry of readdirSync(from)) {
    const source = resolve(from, entry);
    const target = resolve(to, entry);
    if (statSync(source).isDirectory()) {
      copyDir(source, target);
    } else {
      copyFileSync(source, target);
    }
  }
}

let copied = false;
for (let attempt = 1; attempt <= 4 && !copied; attempt += 1) {
  try {
    copyDir(src, staging);
    copied = true;
  } catch (error) {
    console.warn(`⚠️  copy attempt ${attempt} failed (${error.code || error.message})`);
    if (attempt === 4) {
      rmSync(staging, { recursive: true, force: true });
      console.error("❌ Could not stage the frontend build. web/dist was left untouched.");
      throw error;
    }
    sleepSync(400 * attempt);
  }
}

// Swap: keep a backup so a failed rename can be rolled back.
if (existsSync(dest)) renameSync(dest, backup);
try {
  renameSync(staging, dest);
} catch (error) {
  if (existsSync(backup)) renameSync(backup, dest);
  rmSync(staging, { recursive: true, force: true });
  throw error;
}
if (existsSync(backup)) rmSync(backup, { recursive: true, force: true });

console.log("✅ Frontend build copied to web/dist/");
