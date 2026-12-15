import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { runInNewContext } from "node:vm";

// Build in a disposable copy. No publishing or editing the developer's website/public.
function build(t, settings = {}) {
  const root = mkdtempSync(join(tmpdir(), "metriowl-web-"));
  t.after(() => rmSync(root, { force: true, recursive: true }));
  for (const name of ["src", "build.mjs"]) cpSync(new URL(name, import.meta.url), join(root, name), { recursive: true });
  execFileSync(process.execPath, ["build.mjs"], { cwd: root, env: settings, stdio: "pipe" });
  const dir = join(root, "public");
  return { read: (path) => readFileSync(join(dir, path), "utf8"), exists: (path) => existsSync(join(dir, path)) };
}

test("unreleased apps never link to imaginary store listings or a dummy signing certificate", (t) => {
  const { read, exists } = build(t);
  assert.equal(exists(".well-known/assetlinks.json"), false);
  for (const page of ["de/verbinden", "en/connect", "en", "de"]) {
    const html = read(page + "/index.html");
    assert.equal(html.match(/class="store store-soon"/g)?.length, 2);
    assert.doesNotMatch(html, /href="https:\/\/(?:apps\.apple|play\.google)\.com/);
  }
  for (const lang of ["de", "en"]) {
    assert.ok(read(lang + "/index.html").includes('src="/mobile-' + lang + '.svg"'));
    assert.match(read("mobile-" + lang + ".svg"), /<title/);
  }
  for (const page of ["de/datenschutz", "en/privacy"]) {
    const html = read(page + "/index.html");
    assert.match(html, /APNs/);
    assert.match(html, /FCM/);
    assert.match(html, /Nutzungsanalyse|Usage analytics/);
  }
});

test("store links and both associations use the public release configuration", (t) => {
  const fingerprint = Array(32).fill("AB").join(":");
  const { read } = build(t, {
    METRIOWL_IOS_APP_ID: "123456789",
    METRIOWL_GOOGLE_PLAY_LIVE: "1",
    METRIOWL_ANDROID_SHA256: fingerprint.toLowerCase(),
  });
  const apple = JSON.parse(read(".well-known/apple-app-site-association")).applinks.details[0];
  assert.deepEqual(apple.appIDs, ["RG7FE682S2.com.metriowl.app"]);
  assert.deepEqual(apple.components, [{ "/": "/connect" }, { "/": "/connect/" }]);
  const [android] = JSON.parse(read(".well-known/assetlinks.json"));
  assert.deepEqual(android.relation, ["delegate_permission/common.handle_all_urls"]);
  assert.equal(android.target.package_name, "com.metriowl.app");
  assert.deepEqual(android.target.sha256_cert_fingerprints, [fingerprint]);
  assert.match(read("_headers"), /connect-src 'none'/);
  for (const page of ["de/verbinden", "en/connect"]) {
    const html = read(page + "/index.html");
    assert.ok(html.includes('href="https://apps.apple.com/app/id123456789"'));
    assert.ok(html.includes('href="https://play.google.com/store/apps/details?id=com.metriowl.app"'));
    assert.match(html, /content="no-referrer"/);
  }
});

test("bad listing metadata fails the build", (t) => {
  assert.throws(() => build(t, { METRIOWL_IOS_APP_ID: "123?bad" }), /METRIOWL_IOS_APP_ID/);
  assert.throws(() => build(t, { METRIOWL_ANDROID_SHA256: "00:11" }), /SHA-256/);
  assert.throws(() => build(t, { METRIOWL_GOOGLE_PLAY_LIVE: "1" }), /METRIOWL_ANDROID_SHA256/);
});

const script = readFileSync(new URL("./src/connect.js", import.meta.url), "utf8");
test("language redirect preserves the fragment without adding a query or writing instance data", () => {
  let target;
  const hash = "#https://private.example:8443/work";
  const documentElement = {
    hasAttribute: () => true,
    getAttribute: (name) => name === "data-connect-de" ? "/de/verbinden/" : "/en/connect/",
  };
  runInNewContext(script, {
    document: { documentElement },
    localStorage: { getItem: () => "de" },
    location: { hash, replace: (value) => { target = value; } },
  });
  assert.equal(target, "/de/verbinden/" + hash);
});

test("connect renders only the HTTPS address as text and clears malformed or credentialed fragments", () => {
  const address = "https://private.example:8443/work";
  const location = { hash: "#" + encodeURIComponent(address + "/") };
  const fields = { ok: {}, address: {}, invalid: {}, status: {} };
  const document = {
    documentElement: { hasAttribute: () => false },
    querySelector: (selector) => fields[selector.slice(14, -1)],
    querySelectorAll: () => [],
  };
  let render;
  runInNewContext(script, {
    location, URL, document,
    window: { addEventListener: (name, callback) => { if (name === "hashchange") render = callback; } },
  });
  assert.equal(fields.address.textContent, address);
  for (const bad of ["", "http://example.org", "https://a@b.org", address + "?k=x", address + "#x", "<script>"]) {
    location.hash = "#" + bad;
    render();
    assert.equal(fields.ok.hidden, true);
    assert.equal(fields.address.textContent, "");
  }
});
