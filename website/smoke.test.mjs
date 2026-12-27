import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cp, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { runInNewContext } from "node:vm";

const root = fileURLToPath(new URL(".", import.meta.url));

test("the built 404 explains the missing page and has working recovery links", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "metriowl-site-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await cp(join(root, "build.mjs"), join(dir, "build.mjs"));
  await cp(join(root, "src"), join(dir, "src"), { recursive: true });
  execFileSync(process.execPath, ["build.mjs"], { cwd: dir, stdio: "pipe" });

  const html = await readFile(join(dir, "public", "404.html"), "utf8");
  assert.match(html, /<h1>404 .*Page not found<\/h1>/);
  assert.match(html, /lang="de">Diese Seite wurde nicht gefunden/);
  assert.match(html, /name="robots" content="noindex"/);
  assert.doesNotMatch(html, /lang-redirect\.js|rel="canonical"/);

  for (const lang of ["en", "de"]) {
    assert.ok(html.includes(`href="/${lang}/" hreflang="${lang}"`));
    const landing = await readFile(join(dir, "public", lang, "index.html"), "utf8");
    assert.ok(landing.includes(`<html lang="${lang}">`));
  }
});

test("reveal effects activate only when the observer is running and motion is allowed", async () => {
  const script = await readFile(join(root, "src", "site.js"), "utf8");

  for (const [hasObserver, reducedMotion, enabled] of [[false, false, false], [true, true, false], [true, false, true]]) {
    const rootClass = new Set();
    const itemClass = new Set();
    const item = { classList: itemClass };
    let update;
    let target;
    let unobserved;
    class Observer {
      constructor(callback) { update = callback; }
      observe(item) { target = item; }
      unobserve(item) { unobserved = item; }
    }

    runInNewContext(script, {
      document: {
        documentElement: { classList: rootClass },
        querySelector: () => null,
        querySelectorAll: (selector) => selector === ".reveal" ? [item] : [],
      },
      window: {
        matchMedia: () => ({ matches: reducedMotion }),
        ...(hasObserver ? { IntersectionObserver: Observer } : {}),
      },
      IntersectionObserver: Observer,
    });

    assert.equal(rootClass.has("reveal-enabled"), enabled);
    if (enabled) {
      assert.equal(target, item);
      update([{ isIntersecting: true, target: item }]);
      assert.equal(unobserved, item);
      assert.ok(itemClass.has("in"));
    } else {
      assert.equal(target, undefined);
    }
  }
});
