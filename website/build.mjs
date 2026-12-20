// Static site generator for metriowl.com (no dependencies).
//   node website/build.mjs   ->   website/public  (deploy this folder to Cloudflare Pages)
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { connectCopy, copy, icons, legal, legalCopy, site } from "./src/content.mjs";

const root = path.dirname(fileURLToPath(import.meta.url));
const out = path.join(root, "public");
const screensSrc = path.join(root, "assets", "screens");

const esc = (s) =>
  String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

const icon = (name, cls = "icon") =>
  `<svg class="${cls}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${icons[name]}</svg>`;

async function loadManifest() {
  const file = path.join(screensSrc, "manifest.json");
  if (!existsSync(file)) {
    console.warn("! assets/screens/manifest.json not found: building without screenshots");
    return [];
  }
  const data = JSON.parse(await readFile(file, "utf8"));
  const list = Array.isArray(data) ? data : data.screens || data.views || [];
  return list.map((e) => ({ ...e, name: path.basename(e.file) }));
}

const shotPath = (lang, theme, entry) => `/assets/screens/${lang}/${theme}/${entry.name}`;

function picture(lang, entry, { eager = false, alt }) {
  const loading = eager ? 'fetchpriority="high"' : 'loading="lazy"';
  const img = (theme) =>
    `<img class="shot shot-${theme}" src="${shotPath(lang, theme, entry)}" width="1440" height="900" alt="${esc(alt)}" ${loading} decoding="async">`;
  return `${img("light")}${img("dark")}`;
}

function frame(inner, label = "") {
  return `<div class="frame"><div class="frame-bar" aria-hidden="true"><i></i><i></i><i></i><span>${esc(label)}</span></div><div class="frame-body">${inner}</div></div>`;
}

const logo = `<svg class="logo" viewBox="0 0 512 512" aria-hidden="true"><rect width="512" height="512" rx="112" fill="#4361ee"/><path d="M112 100h288c34.2 0 62 27.8 62 62v160c0 34.2-27.8 62-62 62H252l-84 64c-13.2 10.1-32 .7-32-16v-48h-24c-34.2 0-62-27.8-62-62V162c0-34.2 27.8-62 62-62Z" fill="#fff"/><path d="m174 198 58 58-58 58M254 198l58 58-58 58" fill="none" stroke="#4361ee" stroke-width="34" stroke-linecap="round" stroke-linejoin="round"/></svg>`;

const themeIcons = `<svg class="icon icon-sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg><svg class="icon icon-moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg>`;


const legalComplete = Boolean(legal.email && (legal.houseNumber || legal.allowNoHouseNumber));

function addressLines(lang) {
  return [legal.name, `${legal.street} ${legal.houseNumber}`.trim(), `${legal.zip} ${legal.city}`, legal.country[lang]];
}

function legalPage(lang, kind) {
  const t = copy[lang];
  const other = lang === "de" ? "en" : "de";
  const lc = legalCopy[lang];
  const c = lc[kind];
  const oc = legalCopy[other][kind];
  const address = `<address>${addressLines(lang).map(esc).join("<br>")}</address>`;
  const mail = `<p>${esc(lc.labels.email)}: <a href="mailto:${esc(legal.email)}">${esc(legal.email)}</a></p>`;
  const extra = legal.extra[lang].map((l) => `<p>${esc(l)}</p>`).join("");

  const blocks = c.blocks
    .map((b, i) => {
      let body = b.p.map((x) => `<p>${esc(x)}</p>`).join("");
      if (kind === "imprint" && i === 0) body += address + extra;
      if (kind === "imprint" && i === 1) body += mail;
      if (kind === "privacy" && i === 0) body += address + mail;
      return `<section><h2>${esc(b.h)}</h2>${body}</section>`;
    })
    .join("");

  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(c.title)} – ${site.name}</title>
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<link rel="canonical" href="${site.origin}/${lang}/${c.slug}/">
<link rel="alternate" hreflang="${other}" href="${site.origin}/${other}/${oc.slug}/">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<script src="/theme-init.js"></script>
<link rel="stylesheet" href="/style.css">
</head>
<body>
<header class="header">
  <div class="container header-in">
    <a class="brand" href="${t.path}" aria-label="${site.name}">${logo}<span>${site.name}</span></a>
    <div class="tools">
      <a class="lang" href="/${other}/${oc.slug}/" hreflang="${other}" lang="${other}" aria-label="${esc(t.nav.langLabel)}">${other.toUpperCase()}</a>
      <button class="iconbtn" type="button" data-theme-toggle aria-label="${esc(t.nav.themeLabel)}">${themeIcons}</button>
    </div>
  </div>
</header>
<main class="legal">
  <div class="container narrow">
    <p><a href="${t.path}">← ${esc(c.back)}</a></p>
    <h1>${esc(c.title)}</h1>
    ${blocks}
    <p class="legal-date">${esc(lc.labels.updated)}: ${esc(legal.updated[lang])}</p>
  </div>
</main>
<footer class="footer">
  <div class="container footer-end footer-solo"><span>© ${site.year} ${site.name}</span><span class="footer-links"><a href="/${lang}/${lc.imprint.slug}/">${esc(lc.imprint.title)}</a><a href="/${lang}/${lc.privacy.slug}/">${esc(lc.privacy.title)}</a></span></div>
</footer>
<script src="/site.js" defer></script>
</body>
</html>
`;
}

// ---------- /connect (QR code target for the mobile apps) ----------

// Shown in the source of every /connect page. The instance address lives only in the URL fragment.
const hashNote = `<!--
  Privacy: the instance address is the part of the URL after "#". Browsers never send the fragment to the server
  (not in the request, not in redirects, not in the Referer header), so metriowl.com never sees it. /connect.js reads
  it from location.hash on this device only and shows it as text. There is no query string, no fetch, no analytics
  and no logging on this page.
-->`;

const connectPath = (lang) => `/${lang}/${connectCopy[lang].slug}/`;

function storeLink(url, label, soonLabel) {
  if (url) return `<a class="store" href="${esc(url)}" rel="noopener noreferrer">${icon("phone", "icon store-icon")}<span>${esc(label)}</span></a>`;
  return `<span class="store store-soon">${icon("phone", "icon store-icon")}<span>${esc(soonLabel)}</span></span>`;
}

function connectPage(lang) {
  const t = copy[lang];
  const c = connectCopy[lang];
  const other = lang === "de" ? "en" : "de";
  const lc = legalCopy[lang];
  const steps = c.steps
    .map((s, i) => `<li class="step"><span class="step-n">${i + 1}</span><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></li>`)
    .join("");

  return `<!doctype html>
${hashNote}
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(c.title)} – ${site.name}</title>
<meta name="robots" content="noindex">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="light dark">
<link rel="canonical" href="${site.origin}${connectPath(lang)}">
<link rel="alternate" hreflang="${other}" href="${site.origin}${connectPath(other)}">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<script src="/theme-init.js"></script>
<link rel="stylesheet" href="/style.css">
</head>
<body>
<header class="header">
  <div class="container header-in">
    <a class="brand" href="${t.path}" aria-label="${site.name}">${logo}<span>${site.name}</span></a>
    <div class="tools">
      <a class="lang" href="${connectPath(other)}" hreflang="${other}" lang="${other}" data-keep-hash aria-label="${esc(t.nav.langLabel)}">${other.toUpperCase()}</a>
      <button class="iconbtn" type="button" data-theme-toggle aria-label="${esc(t.nav.themeLabel)}">${themeIcons}</button>
    </div>
  </div>
</header>
<main class="connect">
  <div class="container narrow">
    <p class="eyebrow">${esc(c.eyebrow)}</p>
    <h1>${esc(c.title)}</h1>
    <p class="lead lead-sm">${esc(c.lead)}</p>

    <section class="connect-box" aria-labelledby="connect-address-title">
      <h2 id="connect-address-title">${esc(c.addressTitle)}</h2>
      <div class="connect-address" data-connect-ok hidden>
        <code class="connect-url" data-connect-address></code>
        <button class="btn btn-ghost btn-sm" type="button" data-connect-copy data-copied="${esc(c.copied)}" data-failed="${esc(c.copyFailed)}">${icon("copy")}<span>${esc(c.copy)}</span></button>
      </div>
      <p class="connect-status" data-connect-status role="status" aria-live="polite"></p>
      <p class="connect-invalid" data-connect-invalid hidden>${esc(c.invalid)}</p>
      <noscript><p class="connect-invalid">${esc(c.noscript)}</p></noscript>
      <p class="connect-privacy">${icon("lock", "icon connect-privacy-icon")}<span>${esc(c.privacy)}</span></p>
    </section>

    <h2 class="connect-h2">${esc(c.storesTitle)}</h2>
    <div class="stores">
      ${storeLink(site.appStoreUrl, c.appStore, c.appStoreSoon)}
      ${storeLink(site.playStoreUrl, c.playStore, c.playStoreSoon)}
    </div>

    <ol class="steps connect-steps">${steps}</ol>
  </div>
</main>
<footer class="footer">
  <div class="container footer-end footer-solo"><span>© ${site.year} ${site.name}</span><span class="footer-links">${legalComplete ? `<a href="/${lang}/${lc.imprint.slug}/">${esc(lc.imprint.title)}</a><a href="/${lang}/${lc.privacy.slug}/">${esc(lc.privacy.title)}</a>` : ""}<a href="${t.path}">${esc(c.back)}</a></span></div>
</footer>
<script src="/site.js" defer></script>
<script src="/connect.js" defer></script>
</body>
</html>
`;
}

// /connect/ itself: picks the language like the site root and forwards to /de/verbinden/ or /en/connect/,
// keeping the fragment on the client. Without JavaScript it shows both choices.
function connectRootPage() {
  return `<!doctype html>
${hashNote}
<html lang="en" data-connect-root data-connect-de="${connectPath("de")}" data-connect-en="${connectPath("en")}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(connectCopy.en.title)} – ${site.name}</title>
<meta name="robots" content="noindex">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="light dark">
<link rel="alternate" hreflang="de" href="${site.origin}${connectPath("de")}">
<link rel="alternate" hreflang="en" href="${site.origin}${connectPath("en")}">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<script src="/theme-init.js"></script>
<script src="/connect.js"></script>
<link rel="stylesheet" href="/style.css">
</head>
<body class="choose">
<main class="choose-box">
  ${logo}
  <h1>${esc(connectCopy.en.title)}</h1>
  <p lang="de">${esc(connectCopy.de.title)}</p>
  <div class="actions actions-center">
    <a class="btn btn-primary" href="${connectPath("en")}" hreflang="en" data-keep-hash>English</a>
    <a class="btn btn-ghost" href="${connectPath("de")}" hreflang="de" lang="de" data-keep-hash>Deutsch</a>
  </div>
</main>
</body>
</html>
`;
}

// Association files for Universal Links / App Links. Only written when the values are configured.
function associationFiles() {
  const files = [];
  const m = site.mobile || {};

  if (m.appleTeamId) {
    if (!/^[A-Z0-9]{10}$/.test(m.appleTeamId)) throw new Error(`site.mobile.appleTeamId must be 10 characters A-Z/0-9`);
    const aasa = {
      applinks: {
        details: [
          {
            appIDs: [`${m.appleTeamId}.${m.bundleId}`],
            components: [{ "/": "/connect*", comment: "QR code from an instance: https://metriowl.com/connect#<address>" }],
          },
        ],
      },
    };
    files.push({ name: "apple-app-site-association", body: JSON.stringify(aasa, null, 2) + "\n" });
  } else {
    console.warn("! site.mobile.appleTeamId not set: /.well-known/apple-app-site-association not built");
  }

  const prints = (m.androidSha256 || []).map((f) => String(f).trim().toUpperCase());
  if (prints.length) {
    for (const f of prints) {
      if (!/^([0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(f)) throw new Error(`site.mobile.androidSha256: not a SHA-256 fingerprint: ${f}`);
    }
    const links = [
      {
        relation: ["delegate_permission/common.handle_all_urls"],
        target: { namespace: "android_app", package_name: m.androidPackage, sha256_cert_fingerprints: prints },
      },
    ];
    files.push({ name: "assetlinks.json", body: JSON.stringify(links, null, 2) + "\n" });
  } else {
    console.warn("! site.mobile.androidSha256 empty: /.well-known/assetlinks.json not built");
  }
  return files;
}

function page(lang, manifest) {
  const t = copy[lang];
  const other = lang === "de" ? "en" : "de";
  const byId = new Map(manifest.map((e) => [e.id, e]));
  const hero = byId.get("dashboard") || manifest[0];
  // incident-detail is left out on purpose: its German UI still shows an untranslated English hint.
  const rows = ["reviews", "review-detail", "approvals", "analytics", "incidents", "feature-requests", "analyst", "sales", "sales-insights", "support-inbox", "support-conversation", "announcements", "sdk-support", "usage", "aso"]
    .map((id) => byId.get(id))
    .filter(Boolean);
  const titleKey = lang === "de" ? "titleDe" : "titleEn";
  const descKey = lang === "de" ? "descriptionDe" : "descriptionEn";
  const ogImage = hero ? `${site.origin}${shotPath(lang, "light", hero)}` : "";

  const jsonLd = {
    "@context": "https://schema.org",
    "@type": "SoftwareApplication",
    name: site.name,
    applicationCategory: "BusinessApplication",
    operatingSystem: "Web",
    description: t.description,
    url: site.origin + t.path,
    inLanguage: lang,
  };

  const featureCards = t.features.items
    .map(
      (f) =>
        `<li class="card reveal">${icon(f.icon, "icon card-icon")}<h3>${esc(f.title)}</h3><p>${esc(f.text)}</p></li>`,
    )
    .join("");

  const showcase = rows
    .map(
      (e, i) =>
        `<article class="row reveal${i % 2 ? " row-flip" : ""}"><div class="row-text"><span class="row-n">${String(i + 1).padStart(2, "0")}</span><h3>${esc(e[titleKey])}</h3><p>${esc(e[descKey])}</p></div><div class="row-shot">${frame(picture(lang, e, { alt: e[titleKey] }))}</div></article>`,
    )
    .join("");

  const steps = t.flow.steps
    .map((s, i) => `<li class="step reveal"><span class="step-n">${i + 1}</span><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></li>`)
    .join("");

  const secItems = t.security.items
    .map((s) => `<li class="sec reveal">${icon(s.icon, "icon sec-icon")}<div><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></div></li>`)
    .join("");

  const faq = t.faq.items
    .map((f) => `<details class="qa"><summary>${esc(f.q)}</summary><p>${esc(f.a)}</p></details>`)
    .join("");

  const demoOn = Boolean(site.demoLive && site.demoUrl);
  const primaryHref = demoOn ? site.demoUrl : site.ctaHref;
  const demoItems = demoOn
    ? t.demo.items
        .map((s) => `<li class="sec reveal">${icon(s.icon, "icon sec-icon")}<div><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></div></li>`)
        .join("")
    : "";

  const works = t.works.items.map((w) => `<li>${esc(w)}</li>`).join("");

  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(t.title)}</title>
<meta name="description" content="${esc(t.description)}">
<meta name="color-scheme" content="light dark">
<link rel="canonical" href="${site.origin}${t.path}">
<link rel="alternate" hreflang="de" href="${site.origin}/de/">
<link rel="alternate" hreflang="en" href="${site.origin}/en/">
<link rel="alternate" hreflang="x-default" href="${site.origin}/">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<meta property="og:type" content="website">
<meta property="og:site_name" content="${site.name}">
<meta property="og:title" content="${esc(t.title)}">
<meta property="og:description" content="${esc(t.description)}">
<meta property="og:url" content="${site.origin}${t.path}">
<meta property="og:locale" content="${t.locale}">
${ogImage ? `<meta property="og:image" content="${ogImage}">\n<meta name="twitter:card" content="summary_large_image">` : ""}
<script src="/theme-init.js"></script>
<link rel="stylesheet" href="/style.css">
<script type="application/ld+json">${JSON.stringify(jsonLd)}</script>
</head>
<body>
<a class="skip" href="#main">${esc(t.nav.skip)}</a>
<header class="header">
  <div class="container header-in">
    <a class="brand" href="${t.path}" aria-label="${site.name}">${logo}<span>${site.name}</span></a>
    <nav class="nav" aria-label="${esc(t.nav.menuLabel)}">
      <a href="#features">${esc(t.nav.features)}</a>
      <a href="#screens">${esc(t.nav.screens)}</a>
      ${demoOn ? `<a href="#demo">${esc(t.nav.demo)}</a>\n      ` : ""}<a href="#security">${esc(t.nav.security)}</a>
      <a href="#faq">${esc(t.nav.faq)}</a>
    </nav>
    <div class="tools">
      <a class="lang" href="/${other}/" hreflang="${other}" lang="${other}" aria-label="${esc(t.nav.langLabel)}">${other.toUpperCase()}</a>
      <button class="iconbtn" type="button" data-theme-toggle aria-label="${esc(t.nav.themeLabel)}">${themeIcons}</button>
      ${demoOn ? `<a class="btn btn-ghost btn-sm nav-signin" href="${site.ctaHref}">${esc(t.nav.signIn)}</a><a class="btn btn-primary btn-sm" href="${site.demoUrl}">${esc(t.nav.demo)}</a>` : `<a class="btn btn-primary btn-sm" href="${site.ctaHref}">${esc(t.nav.signIn)}</a>`}
    </div>
  </div>
</header>
<main id="main">
  <section class="hero">
    <div class="container">
      <p class="eyebrow">${esc(t.hero.eyebrow)}</p>
      <h1>${esc(t.hero.title)}</h1>
      <p class="lead">${esc(t.hero.lead)}</p>
      <div class="actions">
        <a class="btn btn-primary" href="${primaryHref}">${esc(demoOn ? t.hero.demoPrimary : t.hero.primary)}</a>
        <a class="btn btn-ghost" href="#screens">${esc(t.hero.secondary)}</a>
      </div>
      <p class="note">${esc(t.hero.note)}</p>
      ${hero ? `<div class="hero-shot">${frame(picture(lang, hero, { eager: true, alt: t.hero.alt }), "app.metriowl.com")}</div>` : ""}
    </div>
  </section>

  <section class="works" aria-label="${esc(t.works.label)}">
    <div class="container">
      <p class="works-label">${esc(t.works.label)}</p>
      <ul class="chips">${works}</ul>
    </div>
  </section>

  <section class="section" id="features">
    <div class="container">
      <p class="eyebrow">${esc(t.features.eyebrow)}</p>
      <h2>${esc(t.features.title)}</h2>
      <p class="lead lead-sm">${esc(t.features.lead)}</p>
      <ul class="cards">${featureCards}</ul>
    </div>
  </section>

  <section class="section section-alt">
    <div class="container">
      <p class="eyebrow">${esc(t.flow.eyebrow)}</p>
      <h2>${esc(t.flow.title)}</h2>
      <ol class="steps">${steps}</ol>
    </div>
  </section>

  ${
    rows.length
      ? `<section class="section" id="screens">
    <div class="container">
      <p class="eyebrow">${esc(t.screens.eyebrow)}</p>
      <h2>${esc(t.screens.title)}</h2>
      <p class="lead lead-sm">${esc(t.screens.lead)}</p>
      <div class="rows">${showcase}</div>
    </div>
  </section>`
      : '<span id="screens"></span>'
  }

  ${
    demoOn
      ? `<section class="section section-alt" id="demo">
    <div class="container">
      <p class="eyebrow">${esc(t.demo.eyebrow)}</p>
      <h2>${esc(t.demo.title)}</h2>
      <p class="lead lead-sm">${esc(t.demo.lead)}</p>
      <ul class="secgrid secgrid-2">${demoItems}</ul>
      <div class="actions demo-actions"><a class="btn btn-primary" href="${site.demoUrl}">${esc(t.demo.button)}</a></div>
    </div>
  </section>`
      : ""
  }

  <section class="section${demoOn ? "" : " section-alt"}" id="security">
    <div class="container">
      <p class="eyebrow">${esc(t.security.eyebrow)}</p>
      <h2>${esc(t.security.title)}</h2>
      <p class="lead lead-sm">${esc(t.security.lead)}</p>
      <ul class="secgrid">${secItems}</ul>
    </div>
  </section>

  <section class="section${demoOn ? " section-alt" : ""}" id="faq">
    <div class="container narrow">
      <p class="eyebrow">${esc(t.faq.eyebrow)}</p>
      <h2>${esc(t.faq.title)}</h2>
      <div class="faq">${faq}</div>
    </div>
  </section>

  <section class="cta">
    <div class="container cta-in">
      <h2>${esc(t.cta.title)}</h2>
      <p>${esc(t.cta.text)}</p>
      <div class="actions actions-center">
        <a class="btn btn-primary" href="${primaryHref}">${esc(demoOn ? t.demo.button : t.cta.button)}</a>
        ${demoOn ? `<a class="btn btn-ghost" href="${site.ctaHref}">${esc(t.nav.signIn)}</a>` : `<a class="btn btn-ghost" href="#screens">${esc(t.hero.secondary)}</a>`}
      </div>
      <p class="note">${esc(t.cta.selfHost)} <a href="${site.githubUrl}">${esc(t.cta.github)}</a> · <a href="${site.dockerHubUrl}">${esc(t.cta.docker)}</a></p>
    </div>
  </section>
</main>
<footer class="footer">
  <div class="container footer-in">
    <div class="footer-brand">${logo}<div><strong>${site.name}</strong><p>${esc(t.footer.tagline)}</p></div></div>
    <nav class="footer-nav" aria-label="${esc(t.footer.product)}">
      <a href="#features">${esc(t.nav.features)}</a>
      <a href="#security">${esc(t.nav.security)}</a>
      <a href="#faq">${esc(t.nav.faq)}</a>
      <a href="${site.appUrl}">${esc(t.nav.signIn)}</a>
      <a href="${site.githubUrl}">GitHub</a>
      <a href="${site.dockerHubUrl}">Docker Hub</a>
    </nav>
  </div>
  <div class="container footer-end"><span>© ${site.year} ${site.name}. ${esc(t.footer.rights)}</span><span class="footer-links">${legalComplete ? `<a href="/${lang}/${legalCopy[lang].imprint.slug}/">${esc(legalCopy[lang].imprint.title)}</a><a href="/${lang}/${legalCopy[lang].privacy.slug}/">${esc(legalCopy[lang].privacy.title)}</a>` : ""}<a href="/${other}/" hreflang="${other}" lang="${other}">${other === "de" ? "Deutsch" : "English"}</a></span></div>
</footer>
<script src="/site.js" defer></script>
</body>
</html>
`;
}

function rootPage() {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MetriOwl</title>
<meta name="description" content="${esc(copy.en.description)}">
<meta name="color-scheme" content="light dark">
<link rel="canonical" href="${site.origin}/">
<link rel="alternate" hreflang="de" href="${site.origin}/de/">
<link rel="alternate" hreflang="en" href="${site.origin}/en/">
<link rel="alternate" hreflang="x-default" href="${site.origin}/">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<script src="/theme-init.js"></script>
<script src="/lang-redirect.js"></script>
<link rel="stylesheet" href="/style.css">
</head>
<body class="choose">
<main class="choose-box">
  ${logo}
  <h1>MetriOwl</h1>
  <p>${esc(copy.en.hero.title)}</p>
  <p lang="de">${esc(copy.de.hero.title)}</p>
  <div class="actions actions-center">
    <a class="btn btn-primary" href="/en/" hreflang="en">English</a>
    <a class="btn btn-ghost" href="/de/" hreflang="de" lang="de">Deutsch</a>
  </div>
</main>
</body>
</html>
`;
}

function notFoundPage() {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>404 – MetriOwl</title>
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<script src="/theme-init.js"></script>
<link rel="stylesheet" href="/style.css">
</head>
<body class="choose">
<main class="choose-box">
  ${logo}
  <h1>404 – Page not found</h1>
  <p lang="de">Diese Seite wurde nicht gefunden.</p>
  <div class="actions actions-center">
    <a class="btn btn-primary" href="/en/" hreflang="en">English home page</a>
    <a class="btn btn-ghost" href="/de/" hreflang="de" lang="de">Deutsche Startseite</a>
  </div>
</main>
<script src="/site.js" defer></script>
</body>
</html>
`;
}

async function main() {
  await rm(out, { recursive: true, force: true });
  await mkdir(path.join(out, "de"), { recursive: true });
  await mkdir(path.join(out, "en"), { recursive: true });

  for (const f of ["style.css", "site.js", "connect.js", "theme-init.js", "lang-redirect.js", "favicon.svg"]) {
    await cp(path.join(root, "src", f), path.join(out, f));
  }
  if (existsSync(screensSrc)) await cp(screensSrc, path.join(out, "assets", "screens"), { recursive: true });

  const manifest = await loadManifest();
  await writeFile(path.join(out, "de", "index.html"), page("de", manifest));
  await writeFile(path.join(out, "en", "index.html"), page("en", manifest));
  await writeFile(path.join(out, "index.html"), rootPage());

  if (legalComplete) {
    for (const lang of ["de", "en"]) {
      for (const kind of ["imprint", "privacy"]) {
        const dir = path.join(out, lang, legalCopy[lang][kind].slug);
        await mkdir(dir, { recursive: true });
        await writeFile(path.join(dir, "index.html"), legalPage(lang, kind));
      }
    }
  } else {
    console.warn("! legal data incomplete (house number): Impressum and privacy pages not built");
  }

  await mkdir(path.join(out, "connect"), { recursive: true });
  await writeFile(path.join(out, "connect", "index.html"), connectRootPage());
  for (const lang of ["de", "en"]) {
    const dir = path.join(out, lang, connectCopy[lang].slug);
    await mkdir(dir, { recursive: true });
    await writeFile(path.join(dir, "index.html"), connectPage(lang));
  }

  const wellKnown = associationFiles();
  if (wellKnown.length) {
    await mkdir(path.join(out, ".well-known"), { recursive: true });
    for (const f of wellKnown) await writeFile(path.join(out, ".well-known", f.name), f.body);
  }
  // Cloudflare Pages serves files without an extension as application/octet-stream; Apple needs JSON.
  const wellKnownHeaders = wellKnown
    .map((f) => `\n/.well-known/${f.name}\n  Content-Type: application/json\n  Cache-Control: public, max-age=3600\n`)
    .join("");

  await writeFile(path.join(out, "404.html"), notFoundPage());
  await writeFile(path.join(out, "robots.txt"), `User-agent: *\nAllow: /\nSitemap: ${site.origin}/sitemap.xml\n`);
  const urls = ["/", "/de/", "/en/"].map((p) => `  <url><loc>${site.origin}${p}</loc></url>`).join("\n");
  await writeFile(
    path.join(out, "sitemap.xml"),
    `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls}\n</urlset>\n`,
  );
  await writeFile(
    path.join(out, "_headers"),
    `/*
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=(), interest-cohort=()
  Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; base-uri 'self'; form-action 'none'; frame-ancestors 'none'
  Strict-Transport-Security: max-age=31536000

/assets/*
  Cache-Control: public, max-age=86400

/style.css
  Cache-Control: public, max-age=3600

/site.js
  Cache-Control: public, max-age=3600

/connect.js
  Cache-Control: public, max-age=3600
${wellKnownHeaders}`,
  );
  console.log(`built ${manifest.length} screens -> ${path.relative(process.cwd(), out)}`);
}

await main();
