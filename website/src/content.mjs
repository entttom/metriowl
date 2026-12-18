// All site copy lives here (DE + EN). build.mjs renders it into /de/ and /en/.
// Keep claims to what the product does (see README.md and PORTING.md).

export const site = {
  name: "MetriOwl",
  origin: "https://metriowl.com",
  appUrl: "https://app.metriowl.com",
  // Primary call to action. Point this at a contact form or demo URL once there is one.
  ctaHref: "https://app.metriowl.com",
  // Public demo (demo mode of the app, own sandbox per visitor). Needs its own instance with
  // METRIOWL_DEMO_MODE=1; keep demoLive false until that host answers, then flip it to true.
  demoUrl: "https://demo.metriowl.com/demo?utm_source=website",
  demoLive: true,
  // Source code and the published self-hosting image.
  githubUrl: "https://github.com/entttom/metriowl",
  dockerHubUrl: "https://hub.docker.com/r/entttom/metriowl",
  year: 2026,
  // Store pages of the mobile apps (com.metriowl.app). Keep null until the listing is live: /connect then shows
  // "coming soon" instead of a link.
  appStoreUrl: null,
  playStoreUrl: null,
  // Universal Links (iOS) and App Links (Android) for https://metriowl.com/connect#<instance address>.
  // build.mjs writes /.well-known/apple-app-site-association only when appleTeamId is set (10 characters from the
  // Apple Developer account) and /.well-known/assetlinks.json only when androidSha256 lists at least one signing
  // certificate fingerprint (SHA-256, "AB:CD:…" from Play Console > App integrity). Both are public values.
  mobile: {
    bundleId: "com.metriowl.app",
    androidPackage: "com.metriowl.app",
    appleTeamId: "RG7FE682S2",
    // Play App Signing key (Play Console > App integrity), not the upload key.
    androidSha256: ["56:9E:47:92:A4:34:99:B0:80:94:EB:36:C3:33:C3:19:82:1F:2D:30:37:C5:2B:E3:29:BE:1F:89:F2:1C:36:4C"],
  },
};

// Inline 24px stroke icons (Lucide style).
export const icons = {
  inbox:
    '<path d="M22 12h-6l-2 3h-4l-2-3H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/>',
  sparkles:
    '<path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"/><path d="M19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15z"/>',
  shield: '<path d="M12 3l8 3v6c0 4.5-3.2 8-8 9-4.8-1-8-4.5-8-9V6l8-3z"/><path d="m9 12 2 2 4-4"/>',
  message: '<path d="M21 15a2 2 0 0 1-2 2H8l-5 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>',
  chart: '<path d="M3 3v18h18"/><path d="m7 15 4-4 3 3 5-6"/>',
  alert:
    '<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/><path d="M12 9v4M12 17h.01"/>',
  bell: '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.9 1.9 0 0 0 3.4 0"/>',
  code: '<path d="m16 18 6-6-6-6M8 6l-6 6 6 6"/>',
  lock: '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>',
  layers: '<path d="m12 3 9 5-9 5-9-5 9-5z"/><path d="m3 13 9 5 9-5"/>',
  key: '<circle cx="8" cy="15" r="4"/><path d="m11 12 9-9M16 7l3 3"/>',
  database:
    '<ellipse cx="12" cy="5" rx="8" ry="3"/><path d="M4 5v6c0 1.7 3.6 3 8 3s8-1.3 8-3V5"/><path d="M4 11v6c0 1.7 3.6 3 8 3s8-1.3 8-3v-6"/>',
  server:
    '<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.5h.01M7 16.5h.01"/>',
  wallet: '<path d="M3 7a2 2 0 0 1 2-2h13v4"/><path d="M3 7v11a2 2 0 0 0 2 2h15V9H5a2 2 0 0 1-2-2z"/><path d="M16 14h.01"/>',
  activity: '<path d="M22 12h-4l-3 9L9 3l-3 9H2"/>',
  tag: '<path d="M20.6 13.4 13.4 20.6a2 2 0 0 1-2.8 0L3 13V3h10l7.6 7.6a2 2 0 0 1 0 2.8z"/><path d="M7.5 7.5h.01"/>',
  lifebuoy:
    '<circle cx="12" cy="12" r="10"/><circle cx="12" cy="12" r="4"/><path d="m4.93 4.93 4.24 4.24M14.83 9.17l4.24-4.24M14.83 14.83l4.24 4.24M9.17 14.83l-4.24 4.24"/>',
  plug: '<path d="M12 22v-5"/><path d="M9 8V2"/><path d="M15 8V2"/><path d="M18 8v5a4 4 0 0 1-4 4h-4a4 4 0 0 1-4-4V8Z"/>',
  globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
  phone: '<rect x="6" y="2" width="12" height="20" rx="2.5"/><path d="M11 18h2"/>',
  copy: '<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
};

export const copy = {
  de: {
    lang: "de",
    locale: "de_AT",
    path: "/de/",
    title: "MetriOwl – App-Reviews in Antworten, Entscheidungen und Roadmap verwandeln",
    description:
      "MetriOwl ist der selbst gehostete Arbeitsbereich für App-Store- und Google-Play-Reviews sowie Kundenfeedback: KI-Entwürfe, Freigaben, Qualitätsprüfung, Verkäufe, Nutzungsanalyse und Erkenntnisse für das Produktteam.",
    nav: {
      features: "Funktionen",
      screens: "Ansichten",
      security: "Sicherheit",
      faq: "FAQ",
      demo: "Demo",
      signIn: "Anmelden",
      skip: "Zum Inhalt springen",
      menuLabel: "Hauptnavigation",
      langLabel: "Sprache wechseln",
      themeLabel: "Darstellung wechseln",
    },
    hero: {
      eyebrow: "Für App-Teams mit Verantwortung",
      title: "App-Reviews in Antworten, Entscheidungen und Roadmap verwandeln.",
      lead:
        "MetriOwl bündelt App-Store- und Google-Play-Reviews sowie Kundenfeedback in einem selbst gehosteten Arbeitsbereich. Die KI schreibt Entwürfe, Ihr Team gibt frei, und die Erkenntnisse landen direkt beim Produkt.",
      primary: "Anmelden",
      secondary: "Ansichten ansehen",
      demoPrimary: "Live-Demo starten",
      note: "Selbst gehostet · Mehrmandantenfähig · Deutsch und Englisch",
      alt: "MetriOwl Arbeitsbereich mit Review-Liste und Entwurf",
    },
    works: {
      label: "Verbindet sich mit",
      items: ["Apple App Store", "Google Play", "Slack", "Microsoft Teams", "Telegram", "GitHub", "OpenAI", "REST API und MCP"],
    },
    features: {
      eyebrow: "Funktionen",
      title: "Alles, was zwischen Review und Antwort liegt.",
      lead: "Vom Eingang über Entwurf und Freigabe bis zur Auswertung: ein Arbeitsbereich statt vieler Tabs.",
      items: [
        {
          icon: "inbox",
          title: "Ein Posteingang für alle Stores",
          text: "Reviews aus App Store und Google Play an einem Ort: gespeicherte Ansichten, Sammelaktionen, Zuweisungen und ein Inbox-Zero-Modus. Apps lädt MetriOwl direkt aus App Store Connect und der Play Console, Android- und iOS-App werden zu einem Produkt.",
        },
        {
          icon: "sparkles",
          title: "KI-Entwürfe in Ihrer Markenstimme",
          text: "Antwortentwürfe in der Sprache der Rezensenten, mit Markenregeln, Begründung und Lerneffekt aus freigegebenen Antworten.",
        },
        {
          icon: "shield",
          title: "Qualitätsprüfung und Freigaben",
          text: "Regeln legen fest, was freigegeben werden muss. Eine Qualitätsprüfung bewertet jeden Entwurf, bevor er veröffentlicht wird.",
        },
        {
          icon: "message",
          title: "Kundenfeedback über die Stores hinaus",
          text: "Feedback sammeln, sortieren und in Feature-Wünsche und Rückfragen überführen, damit nichts im Postfach versandet.",
        },
        {
          icon: "chart",
          title: "Erkenntnisse und Trends",
          text: "Trenderkennung, Wissensgraph und ein Analyst, dem Sie Fragen zu Ihren Reviews stellen. Belege lassen sich per Link teilen.",
        },
        {
          icon: "alert",
          title: "Incidents und Schweregrade",
          text: "Häufende Probleme werden zu Incidents gebündelt, nach Schweregrad und SLA priorisiert. Missbrauch und Spam werden erkannt.",
        },
        {
          icon: "bell",
          title: "Benachrichtigungen und Übergaben",
          text: "Slack, Microsoft Teams, Telegram, E-Mail und Push. Berichte kommen gebündelt, bei Push und Telegram gibt es eine Mengenbremse, einzelne Apps lassen sich stummschalten. Übergabelinks bringen Support-Fälle ohne Account zum richtigen Menschen.",
        },
        {
          icon: "code",
          title: "API und MCP",
          text: "REST-API unter /api/v1 und ein MCP-Endpunkt. KI-Apps wie Claude oder ChatGPT verbinden sich mit einer normalen Anmeldung (OAuth 2.1) und arbeiten mit den Rechten der angemeldeten Person.",
        },
        {
          icon: "wallet",
          title: "Verkäufe und Umsatz",
          text: "Downloads, Installationen, In-App-Käufe, Abos und Erlöse aus App Store und Google Play nebeneinander. Eigene Dashboards mit anpassbaren Diagrammen (z. B. Einnahmen pro Tag und App), Umrechnung in eine Währung, Monatsziel mit Prognose, Auffälligkeiten und Berichte.",
        },
        {
          icon: "activity",
          title: "Nutzungsanalyse",
          text: "Aktive Installationen, Sitzungen, Feature Adoption und Retention aus Ihren eigenen Apps, empfangen von den Aptabase-SDKs. Ohne Analytics-Dienst, ohne IP-Adressen.",
        },
        {
          icon: "tag",
          title: "ASO-Light",
          text: "Store-Einträge gegen die Store-Regeln prüfen, KI-Vorschläge und Keyword-Ideen aus Reviews erhalten. Nichts wird automatisch veröffentlicht.",
        },
        {
          icon: "lifebuoy",
          title: "In-App-Support",
          text: "Ein Chat „Hilfe & Feedback“ in Ihren iOS-, macOS- und Android-Apps mit dem quelloffenen MetriOwl SDK. Ihr Team antwortet aus einem Postfach mit Vorlagen, KI-Entwurf und Übersetzung, dazu Ankündigungen und Push an Ihre Nutzer.",
        },
      ],
    },
    flow: {
      eyebrow: "So arbeitet das Team",
      title: "Vom ersten Stern bis zur Erkenntnis.",
      steps: [
        { title: "Anbinden", text: "App Store Connect und Google Play verbinden. Neue Reviews kommen automatisch an." },
        { title: "Verstehen", text: "Übersetzung, Einordnung, Labels und Schweregrad sind schon da, wenn jemand die Review öffnet." },
        { title: "Antworten", text: "Entwurf prüfen, Qualitätsprüfung bestehen, freigeben, veröffentlichen." },
        { title: "Lernen", text: "Trends, Incidents, Feature-Wünsche, Verkäufe und Nutzung zeigen, was das Produkt als Nächstes braucht." },
      ],
    },
    screens: {
      eyebrow: "Ansichten",
      title: "So sieht der Arbeitsalltag aus.",
      lead: "Echte Oberfläche mit Demodaten, im hellen und im dunklen Design.",
    },
    security: {
      eyebrow: "Sicherheit und Betrieb",
      title: "Ihre Daten bleiben bei Ihnen.",
      lead: "MetriOwl läuft auf Ihrem Server. Sie entscheiden, was die KI zu sehen bekommt und was sie kosten darf.",
      items: [
        { icon: "layers", title: "Getrennte Mandanten", text: "Jeder Mandant hat ein eigenes PostgreSQL-Schema. Richtlinien prüfen jeden Zugriff." },
        { icon: "key", title: "Moderne Anmeldung", text: "Passkeys, TOTP und OIDC. Passwörter mit Argon2id, sensible Aktionen mit erneuter Bestätigung." },
        { icon: "lock", title: "Verschlüsselte Geheimnisse", text: "Zugangsdaten werden mit Ihrem Hauptschlüssel verschlüsselt. Backups sind verschlüsselt und werden wöchentlich zur Probe wiederhergestellt." },
        { icon: "wallet", title: "KI mit Datenschutz und Budget", text: "Datenschutzeinstellungen legen fest, was an den KI-Anbieter geht. Verbrauch und Kosten sind sichtbar und begrenzbar." },
        { icon: "server", title: "Ein Container plus Datenbank", text: "Elixir und Phoenix mit PostgreSQL 17. Der Start gelingt mit einem einzigen Docker-Compose-Befehl." },
        { icon: "globe", title: "Schutz nach außen", text: "Ausgehende Anfragen laufen über eine zentrale Schicht mit Schutz vor SSRF." },
      ],
    },
    faq: {
      eyebrow: "FAQ",
      title: "Häufige Fragen",
      items: [
        {
          q: "Welche Stores werden unterstützt?",
          a: "Der Apple App Store über App Store Connect und Google Play. Reviews aller Sprachen werden übersetzt und eingeordnet.",
        },
        {
          q: "Antwortet die KI ohne menschliche Kontrolle?",
          a: "Nur so weit, wie Sie es erlauben. Entwürfe durchlaufen die Qualitätsprüfung und die Freigaberegeln, die Sie selbst festlegen.",
        },
        {
          q: "Wo liegen die Daten?",
          a: "In Ihrer eigenen PostgreSQL-Datenbank auf Ihrem Server. An den KI-Anbieter, den Sie konfigurieren, geht nur das, was Ihre Datenschutzeinstellungen zulassen.",
        },
        {
          q: "Gibt es MetriOwl als App für Smartphone und Tablet?",
          a: "Noch nicht. Der Server ist darauf vorbereitet: Geräte melden sich wie KI-Apps mit einer normalen Anmeldung im Browser an, arbeiten nie mit Verwalten-Rechten und lassen sich pro Arbeitsbereich abschalten. Push-Nachrichten an Geräte sind Ende-zu-Ende verschlüsselt; der Vermittlungsdienst dazwischen speichert nichts und kann sie nicht lesen.",
        },
        {
          q: "Wie startet man?",
          a: "Mit Docker Compose: eine App und PostgreSQL 17. Das fertige Image für amd64 und arm64 liegt auf Docker Hub und in der GitHub Container Registry. Beim ersten Aufruf legt der Einrichtungsassistent den ersten Administrator an, danach lassen sich Mandanten und Apps hinzufügen.",
        },
        {
          q: "Unter welcher Lizenz steht MetriOwl?",
          a: "Unter der Elastic License 2.0. Sie dürfen MetriOwl im eigenen Unternehmen oder privat frei nutzen, anpassen und selbst betreiben, auch kommerziell. Nicht erlaubt ist, es Dritten als gehosteten oder verwalteten Dienst (SaaS) anzubieten. Für andere Vereinbarungen sprechen Sie uns an.",
        },
        {
          q: "Lassen sich Verkäufe und Nutzung meiner Apps auswerten?",
          a: "Ja. Verkäufe und Umsatz kommen aus App Store Connect und der Google Play Console, die Nutzung Ihrer Apps empfängt MetriOwl selbst über die offiziellen Aptabase-SDKs für Swift und Kotlin. Dabei werden weder IP-Adressen noch User-Agents oder Werbe-IDs gespeichert.",
        },
        {
          q: "Kann ich KI-Apps wie Claude oder ChatGPT anbinden?",
          a: "Ja, über den MCP-Endpunkt. Ein Admin schaltet das für den Arbeitsbereich ein, danach verbindet sich jede Person mit ihrem eigenen Konto per Anmeldung. Die App arbeitet immer nur mit den Rechten dieser Person.",
        },
        {
          q: "Kann ich Nutzern direkt in meiner App helfen?",
          a: "Ja. Mit dem MetriOwl SDK für Swift und Kotlin (Open Source, MIT) bekommt Ihre App einen fertigen Chat für Probleme, Fehler, Ideen und Fragen, auf Wunsch mit Fotos und Diagnosedaten. Nutzerkonten braucht es nicht. Ihr Team antwortet im Support-Postfach von MetriOwl, einmalige Ankündigungen und Push-Nachrichten gehen an die Nutzer Ihrer App.",
        },
        {
          q: "Gibt es die Oberfläche auch auf Englisch?",
          a: "Ja. Die gesamte Oberfläche gibt es auf Deutsch und Englisch, jeweils im hellen und dunklen Design.",
        },
      ],
    },
    demo: {
      eyebrow: "Live-Demo",
      title: "Selbst ausprobieren, ohne Anmeldung.",
      lead:
        "Mit einem Klick bekommen Sie einen eigenen Arbeitsbereich mit Beispieldaten: drei Apps, rund 200 Reviews, Entwürfe, Freigaben, Incidents und Auswertungen, dazu Verkäufe, Nutzungsanalyse und Store-Einträge. Niemand sonst sieht, was Sie dort tun.",
      items: [
        { icon: "key", title: "Keine Registrierung", text: "Keine E-Mail-Adresse, keine Cookies außer der Sitzung. Als Admin, Editor oder Viewer ansehen." },
        { icon: "sparkles", title: "Simulierte Demo-KI", text: "Entwürfe, Übersetzungen und Prüfungen kommen aus einer Demo-KI. Es wird kein KI-Anbieter aufgerufen und nichts kostet Geld." },
        { icon: "shield", title: "Nichts verlässt die Demo", text: "Stores, E-Mail, Push, Telegram und Webhooks werden nicht kontaktiert." },
        { icon: "database", title: "Wird wieder gelöscht", text: "Ihre Demo verschwindet nach 24 Stunden oder nach ein paar Stunden ohne Aktivität. Zurücksetzen geht jederzeit." },
      ],
      button: "Eigene Demo starten",
    },
    cta: {
      title: "Bereit, Reviews in Fortschritt zu verwandeln?",
      text: "Melden Sie sich an oder sehen Sie sich die Ansichten an.",
      button: "Anmelden",
      selfHost: "Selbst betreiben:",
      github: "Quellcode auf GitHub",
      docker: "Image auf Docker Hub",
    },
    footer: {
      tagline: "Selbst gehosteter Arbeitsbereich für App-Reviews und Kundenfeedback.",
      product: "Produkt",
      rights: "Lizenz: Elastic License 2.0.",
    },
  },

  en: {
    lang: "en",
    locale: "en_US",
    path: "/en/",
    title: "MetriOwl – Turn app reviews into replies, decisions and roadmap",
    description:
      "MetriOwl is the self-hosted workspace for App Store and Google Play reviews and customer feedback: AI drafts, approvals, a quality gate, sales, product analytics and insights for your product team.",
    nav: {
      features: "Features",
      screens: "Screens",
      security: "Security",
      faq: "FAQ",
      demo: "Demo",
      signIn: "Sign in",
      skip: "Skip to content",
      menuLabel: "Main navigation",
      langLabel: "Switch language",
      themeLabel: "Toggle appearance",
    },
    hero: {
      eyebrow: "For app teams that answer to users",
      title: "Turn app reviews into replies, decisions and roadmap.",
      lead:
        "MetriOwl brings App Store and Google Play reviews and customer feedback into one self-hosted workspace. AI writes the drafts, your team approves them, and the insights land straight with product.",
      primary: "Sign in",
      secondary: "See the screens",
      demoPrimary: "Start the live demo",
      note: "Self-hosted · Multi-tenant · German and English",
      alt: "MetriOwl workspace showing the review list and a draft",
    },
    works: {
      label: "Connects with",
      items: ["Apple App Store", "Google Play", "Slack", "Microsoft Teams", "Telegram", "GitHub", "OpenAI", "REST API and MCP"],
    },
    features: {
      eyebrow: "Features",
      title: "Everything between a review and a reply.",
      lead: "From intake through draft and approval to analysis: one workspace instead of many tabs.",
      items: [
        {
          icon: "inbox",
          title: "One inbox for every store",
          text: "Reviews from the App Store and Google Play in one place: saved views, bulk actions, assignments and an Inbox Zero mode. Apps load straight from App Store Connect and the Play Console, and an Android and iOS app become one product.",
        },
        {
          icon: "sparkles",
          title: "AI drafts in your brand voice",
          text: "Reply drafts in the reviewer's language, with brand rules, an explanation, and learning from the replies you approve.",
        },
        {
          icon: "shield",
          title: "Quality gate and approvals",
          text: "Rules decide what needs sign-off. A quality check scores every draft before it is published.",
        },
        {
          icon: "message",
          title: "Customer feedback beyond the stores",
          text: "Collect and triage feedback, and turn it into feature requests and follow-ups so nothing gets lost in an inbox.",
        },
        {
          icon: "chart",
          title: "Insights and trends",
          text: "Trend detection, a knowledge graph and an analyst you can ask questions about your reviews. Evidence can be shared by link.",
        },
        {
          icon: "alert",
          title: "Incidents and severity",
          text: "Recurring problems are grouped into incidents and prioritised by severity and SLA. Abuse and spam are detected.",
        },
        {
          icon: "bell",
          title: "Notifications and hand-offs",
          text: "Slack, Microsoft Teams, Telegram, email and push. Reports arrive as one digest, push and Telegram have a rate limit, and single apps can be muted. Hand-off links get support cases to the right person without an account.",
        },
        {
          icon: "code",
          title: "API and MCP",
          text: "A REST API at /api/v1 and an MCP endpoint. AI apps such as Claude or ChatGPT connect with a normal sign-in (OAuth 2.1) and work with the permissions of the person who signed in.",
        },
        {
          icon: "wallet",
          title: "Sales and revenue",
          text: "Downloads, installs, in-app purchases, subscriptions and proceeds from the App Store and Google Play side by side. Your own dashboards with configurable charts (for example earnings per day by app), conversion into one currency, a monthly goal with forecast, insights and reports.",
        },
        {
          icon: "activity",
          title: "Product analytics",
          text: "Active installations, sessions, feature adoption and retention from your own apps, received from the Aptabase SDKs. No analytics service, no IP addresses.",
        },
        {
          icon: "tag",
          title: "ASO-Light",
          text: "Check store listings against the store rules and get AI suggestions and keyword ideas from reviews. Nothing is published automatically.",
        },
        {
          icon: "lifebuoy",
          title: "In-app support",
          text: "A “Help & Feedback” chat in your iOS, macOS and Android apps with the open-source MetriOwl SDK. Your team answers from one inbox with templates, AI drafts and translation, plus announcements and push to your users.",
        },
      ],
    },
    flow: {
      eyebrow: "How the team works",
      title: "From the first star to the insight.",
      steps: [
        { title: "Connect", text: "Link App Store Connect and Google Play. New reviews arrive automatically." },
        { title: "Understand", text: "Translation, classification, labels and severity are ready when someone opens the review." },
        { title: "Reply", text: "Check the draft, pass the quality gate, approve, publish." },
        { title: "Learn", text: "Trends, incidents, feature requests, sales and usage show what the product needs next." },
      ],
    },
    screens: {
      eyebrow: "Screens",
      title: "What a working day looks like.",
      lead: "The real interface with demo data, in light and dark mode.",
    },
    security: {
      eyebrow: "Security and operations",
      title: "Your data stays with you.",
      lead: "MetriOwl runs on your own server. You decide what the AI gets to see and what it may cost.",
      items: [
        { icon: "layers", title: "Separated tenants", text: "Every tenant has its own PostgreSQL schema. Policies check every access." },
        { icon: "key", title: "Modern sign-in", text: "Passkeys, TOTP and OIDC. Passwords hashed with Argon2id, sensitive actions need a fresh confirmation." },
        { icon: "lock", title: "Encrypted secrets", text: "Credentials are encrypted with your own master key. Backups are encrypted and restored as a weekly drill." },
        { icon: "wallet", title: "AI with privacy and budget", text: "Privacy settings define what goes to the AI provider. Usage and cost are visible and can be capped." },
        { icon: "server", title: "One container plus a database", text: "Elixir and Phoenix with PostgreSQL 17. A single Docker Compose command gets you started." },
        { icon: "globe", title: "Protected outbound traffic", text: "Outgoing requests go through one central layer with protection against SSRF." },
      ],
    },
    faq: {
      eyebrow: "FAQ",
      title: "Frequently asked questions",
      items: [
        {
          q: "Which stores are supported?",
          a: "The Apple App Store through App Store Connect, and Google Play. Reviews in any language are translated and classified.",
        },
        {
          q: "Does the AI reply without human review?",
          a: "Only as far as you allow it. Drafts go through the quality gate and the approval rules you define yourself.",
        },
        {
          q: "Where is the data stored?",
          a: "In your own PostgreSQL database on your own server. Only what your privacy settings allow is sent to the AI provider you configure.",
        },
        {
          q: "Is there a MetriOwl app for phones and tablets?",
          a: "Not yet. The server is prepared for it: devices sign in like AI apps with a normal sign-in in the browser, never get manage permissions and can be switched off per workspace. Push notifications to devices are end-to-end encrypted; the relay in between stores nothing and cannot read them.",
        },
        {
          q: "How do I get started?",
          a: "With Docker Compose: one app and PostgreSQL 17. The ready-made image for amd64 and arm64 is on Docker Hub and the GitHub Container Registry. On first visit the setup wizard creates the first administrator, after which you can add tenants and apps.",
        },
        {
          q: "Which license does MetriOwl use?",
          a: "The Elastic License 2.0. You may use, modify and self-host MetriOwl freely inside your own company or for yourself, including commercially. You may not offer it to third parties as a hosted or managed service (SaaS). For any other arrangement, get in touch.",
        },
        {
          q: "Can I analyse sales and usage of my apps?",
          a: "Yes. Sales and revenue come from App Store Connect and the Google Play Console, and MetriOwl receives the usage of your apps itself through the official Aptabase SDKs for Swift and Kotlin. No IP addresses, user agents or advertising IDs are stored.",
        },
        {
          q: "Can I connect AI apps such as Claude or ChatGPT?",
          a: "Yes, through the MCP endpoint. An admin switches it on for the workspace, then each person connects with their own account by signing in. The app only ever works with that person's permissions.",
        },
        {
          q: "Can I help users right inside my app?",
          a: "Yes. With the MetriOwl SDK for Swift and Kotlin (open source, MIT) your app gets a ready-made chat for problems, bugs, ideas and questions, with photos and diagnostic data if the user agrees. No user accounts are needed. Your team answers in MetriOwl's support inbox, and one-time announcements and push notifications reach your app's users.",
        },
        {
          q: "Is the interface available in English?",
          a: "Yes. The whole interface comes in German and English, each in light and dark mode.",
        },
      ],
    },
    demo: {
      eyebrow: "Live demo",
      title: "Try it yourself, no sign-up.",
      lead:
        "One click gives you your own workspace with sample data: three apps, around 200 reviews, drafts, approvals, incidents and analytics, plus sales, product analytics and store listings. Nobody else sees what you do there.",
      items: [
        { icon: "key", title: "No registration", text: "No email address, no cookies besides the session. View it as admin, editor or viewer." },
        { icon: "sparkles", title: "Simulated demo AI", text: "Drafts, translations and checks come from a demo AI. No AI provider is called and nothing costs money." },
        { icon: "shield", title: "Nothing leaves the demo", text: "Stores, email, push, Telegram and webhooks are never contacted." },
        { icon: "database", title: "Deleted again", text: "Your demo disappears after 24 hours, or a few hours without activity. You can reset it at any time." },
      ],
      button: "Start your own demo",
    },
    cta: {
      title: "Ready to turn reviews into progress?",
      text: "Sign in or take a look at the screens.",
      button: "Sign in",
      selfHost: "Run it yourself:",
      github: "Source code on GitHub",
      docker: "Image on Docker Hub",
    },
    footer: {
      tagline: "Self-hosted workspace for app reviews and customer feedback.",
      product: "Product",
      rights: "License: Elastic License 2.0.",
    },
  },
};

// ---------------------------------------------------------------------------
// Legal pages (Impressum / privacy). They are only rendered when `legal` is complete (see build.mjs).
// ---------------------------------------------------------------------------

export const legal = {
  name: "Dr. Thomas Entner",
  street: "Georgistraße",
  houseNumber: "", // deliberately left out
  allowNoHouseNumber: true,
  zip: "1210",
  city: "Wien",
  country: { de: "Österreich", en: "Austria" },
  email: "metriowl@entner.org",
  // Optional extra lines for the Impressum, e.g. "UID-Nr.: ATU…" or the professional chamber.
  extra: { de: [], en: [] },
  updated: { de: "18. Dezember 2026", en: "18 December 2026" },
};

export const legalCopy = {
  de: {
    imprint: {
      slug: "impressum",
      title: "Impressum",
      back: "Zur Startseite",
      blocks: [
        { h: "Angaben gemäß § 5 ECG und § 25 MedienG", p: ["Medieninhaber und Herausgeber:"] },
        { h: "Kontakt", p: [] },
        {
          h: "Grundlegende Richtung",
          p: ["Information über das Produkt MetriOwl, einen selbst gehosteten Arbeitsbereich für App-Reviews und Kundenfeedback."],
        },
        {
          h: "Haftung für Inhalte und Links",
          p: [
            "Die Inhalte dieser Seite wurden mit Sorgfalt erstellt. Für Richtigkeit, Vollständigkeit und Aktualität kann keine Gewähr übernommen werden. Für Inhalte externer Seiten, auf die verwiesen wird, sind ausschließlich deren Betreiber verantwortlich.",
          ],
        },
      ],
    },
    privacy: {
      slug: "datenschutz",
      title: "Datenschutzerklärung",
      back: "Zur Startseite",
      blocks: [
        { h: "Verantwortlicher", p: [] },
        {
          h: "Hosting",
          p: [
            "Diese Website wird bei Cloudflare, Inc. (101 Townsend St, San Francisco, CA 94107, USA) über Cloudflare Pages ausgeliefert. Beim Aufruf verarbeitet Cloudflare technisch notwendige Verbindungsdaten wie IP-Adresse, Datum und Uhrzeit, aufgerufene Adresse und Browser-Angaben, um die Seite auszuliefern und vor Missbrauch zu schützen.",
            "Rechtsgrundlage ist Art. 6 Abs. 1 lit. f DSGVO (berechtigtes Interesse an einem sicheren und effizienten Betrieb). Eine Übermittlung in die USA stützt sich auf das EU-US Data Privacy Framework beziehungsweise auf Standardvertragsklauseln.",
          ],
        },
        {
          h: "Keine Cookies, kein Tracking",
          p: ["Diese Website setzt keine Cookies und verwendet keine Analyse-, Werbe- oder Tracking-Dienste. Es werden keine externen Schriften, Skripte oder Bilder nachgeladen."],
        },
        {
          h: "Lokaler Speicher im Browser",
          p: [
            "Wenn Sie Sprache oder Hell/Dunkel-Darstellung umschalten, wird diese Auswahl im lokalen Speicher Ihres Browsers abgelegt, damit sie beim nächsten Besuch erhalten bleibt. Die Daten verlassen Ihr Gerät nicht und sind technisch erforderlich, um Ihre Auswahl umzusetzen (§ 165 Abs. 3 TKG 2021).",
          ],
        },
        {
          h: "Verweis auf die Anwendung",
          p: ["Links führen zur Anwendung unter app.metriowl.com. Für die dortige Verarbeitung von Daten gelten die Hinweise der jeweiligen Betreiber der Instanz."],
        },
        {
          h: "MetriOwl-Apps für iOS und Android",
          p: [
            "Die Apps „MetriOwl“ im App Store und bei Google Play verbinden sich mit einer MetriOwl-Instanz, die Sie oder Ihr Team betreiben, oder mit unserer Demo-Instanz demo.metriowl.com. Reviews, Nachrichten, Zahlen und Konten liegen auf dieser Instanz. Für die Verarbeitung dort ist der Betreiber der Instanz verantwortlich; die App zeigt diese Daten nur an und sendet Ihre Eingaben direkt an die Instanz, nicht an uns.",
            "Für die folgenden Funktionen der Apps sind wir verantwortlich.",
          ],
        },
        {
          h: "Daten auf dem Gerät",
          p: [
            "Anmeldedaten und Schlüssel speichert die App im geschützten Speicher des Systems (Schlüsselbund bzw. Android Keystore); sie gelangen nicht in Sicherungen des Geräts. Damit die App ohne Netz und in Widgets Inhalte zeigen kann, hält sie einen Zwischenspeicher auf dem Gerät. Beim Abmelden oder Entfernen der Instanz löscht die App Anmeldedaten und Zwischenspeicher. Den QR-Code zum Verbinden liest die App nur auf dem Gerät aus. Kamera und Fotos nutzt sie nur, wenn Sie selbst ein Bild aufnehmen oder auswählen, um es über Ihre Instanz zu senden.",
          ],
        },
        {
          h: "Mitteilungen und Push-Relay",
          p: [
            "Für Mitteilungen auf dem Sperrbildschirm betreiben wir das Push-Relay push.metriowl.com. Die Instanz verschlüsselt jede Mitteilung für Ihr Gerät, bevor sie das Relay erreicht; das Relay und die Anbieter können den Inhalt nicht lesen. Während einer Anfrage verarbeitet das Relay das Geräte-Token, Plattform, App-Kennung und die IP-Adresse der Instanz bzw. der App. Es speichert nichts davon; es protokolliert je Anfrage nur Zeitpunkt, Plattform, Art, Größe und Ergebnis.",
            "Zugestellt werden Mitteilungen über den Apple Push Notification Service (Apple Inc., USA) bzw. Firebase Cloud Messaging (Google LLC, USA). Diese Anbieter erhalten das Geräte-Token und die verschlüsselte Mitteilung. Mitteilungen lassen sich jederzeit in den Einstellungen des Systems oder der App abschalten.",
            "Rechtsgrundlage ist Art. 6 Abs. 1 lit. b DSGVO (Bereitstellung der von Ihnen gewählten Funktion). Eine Übermittlung in die USA stützt sich auf das EU-US Data Privacy Framework beziehungsweise auf Standardvertragsklauseln.",
          ],
        },
        {
          h: "Nutzungsanalyse der Apps",
          p: [
            "Die Apps melden ihre eigene Nutzung an unsere MetriOwl-Instanz, damit wir sie verbessern können: Ereignisse wie „App geöffnet“, „Antwort gesendet“ oder „Widget hinzugefügt“, dazu App-Version, Betriebssystem, Gerätetyp und Sprache. Nie gemeldet werden Inhalte, Namen von Apps, Personen oder Arbeitsbereichen, die Adresse Ihrer Instanz oder Kennungen des Geräts oder der Werbung. Höchstens enthalten die Meldungen eine zufällige Kennung dieser Installation, die mit dem Löschen der App verschwindet. Ihre IP-Adresse wird nicht gespeichert; aus ihr werden höchstens das Land und ein täglich wechselnder, nicht umkehrbarer Wert gebildet, um Sitzungen eines Tages zu zählen. Die Meldungen gehen nicht über die Instanz Ihres Teams.",
            "Die Nutzungsanalyse ist standardmäßig an und lässt sich in den Einstellungen der App jederzeit abschalten. Rechtsgrundlage ist Art. 6 Abs. 1 lit. f DSGVO (berechtigtes Interesse an einer fehlerfreien und verbesserten App).",
          ],
        },
        {
          h: "Hilfe und Feedback in den Apps",
          p: [
            "Unter „Hilfe und Feedback“ können Sie uns schreiben. Ihre Nachrichten, angehängte Bilder und unsere Antworten liegen auf unserer MetriOwl-Instanz, nicht bei Ihrem Team. Nur wenn Sie zustimmen, senden Sie Diagnosedaten mit: App-Version, Plattform, Betriebssystem sowie letzte Ereignisse und Fehler der App, nie Inhalte Ihres Arbeitsbereichs oder Zugangsdaten. Wir verwenden diese Daten nur, um Ihre Anfrage zu beantworten, und löschen sie auf Wunsch.",
            "Rechtsgrundlage ist Art. 6 Abs. 1 lit. b DSGVO (Bearbeitung Ihrer Anfrage), für Diagnosedaten Ihre Einwilligung nach Art. 6 Abs. 1 lit. a DSGVO, die Sie jederzeit widerrufen können.",
          ],
        },
        {
          h: "Ihre Rechte",
          p: [
            "Sie haben das Recht auf Auskunft, Berichtigung, Löschung, Einschränkung der Verarbeitung, Datenübertragbarkeit und Widerspruch. Wenden Sie sich dafür an die oben genannte Kontaktadresse.",
            "Sie können sich außerdem bei der Datenschutzbehörde beschweren: Österreichische Datenschutzbehörde, Barichgasse 40–42, 1030 Wien, dsb.gv.at.",
          ],
        },
      ],
    },
    labels: { responsible: "Verantwortlich", email: "E-Mail", updated: "Stand" },
  },
  en: {
    imprint: {
      slug: "imprint",
      title: "Legal notice",
      back: "Back to home",
      blocks: [
        { h: "Information pursuant to § 5 ECG and § 25 MedienG (Austria)", p: ["Media owner and publisher:"] },
        { h: "Contact", p: [] },
        {
          h: "Editorial focus",
          p: ["Information about MetriOwl, a self-hosted workspace for app reviews and customer feedback."],
        },
        {
          h: "Liability for content and links",
          p: [
            "The content of this site is prepared with care. No guarantee can be given for accuracy, completeness or timeliness. The operators of external sites that are linked to are solely responsible for their content.",
          ],
        },
      ],
    },
    privacy: {
      slug: "privacy",
      title: "Privacy policy",
      back: "Back to home",
      blocks: [
        { h: "Controller", p: [] },
        {
          h: "Hosting",
          p: [
            "This website is delivered by Cloudflare, Inc. (101 Townsend St, San Francisco, CA 94107, USA) through Cloudflare Pages. When you visit, Cloudflare processes technically necessary connection data such as IP address, date and time, requested address and browser details in order to deliver the page and protect it against abuse.",
            "The legal basis is Art. 6(1)(f) GDPR (legitimate interest in secure and efficient operation). Transfers to the USA rely on the EU-US Data Privacy Framework or on standard contractual clauses.",
          ],
        },
        {
          h: "No cookies, no tracking",
          p: ["This website sets no cookies and uses no analytics, advertising or tracking services. No external fonts, scripts or images are loaded."],
        },
        {
          h: "Local storage in your browser",
          p: [
            "If you switch the language or the light/dark appearance, your choice is stored in your browser's local storage so that it is kept on your next visit. The data does not leave your device and is technically necessary to apply your choice (§ 165(3) TKG 2021).",
          ],
        },
        {
          h: "Link to the application",
          p: ["Links lead to the application at app.metriowl.com. Processing there is governed by the notices of the respective instance operator."],
        },
        {
          h: "MetriOwl apps for iOS and Android",
          p: [
            "The “MetriOwl” apps on the App Store and Google Play connect to a MetriOwl instance run by you or your team, or to our demo instance demo.metriowl.com. Reviews, messages, figures and accounts are kept on that instance. The operator of the instance is responsible for processing there; the app only displays this data and sends your input directly to the instance, not to us.",
            "We are responsible for the following features of the apps.",
          ],
        },
        {
          h: "Data on the device",
          p: [
            "The app stores sign-in data and keys in the system's protected storage (Keychain or Android Keystore); they are excluded from device backups. So that the app can show content offline and in widgets, it keeps a cache on the device. Signing out or removing the instance deletes sign-in data and the cache. The QR code for connecting is read on the device only. The app uses the camera and photos only when you take or pick a picture yourself to send it through your instance.",
          ],
        },
        {
          h: "Notifications and push relay",
          p: [
            "For notifications on the lock screen we operate the push relay push.metriowl.com. The instance encrypts each notification for your device before it reaches the relay; neither the relay nor the providers can read the content. While handling a request, the relay processes the device token, platform, app identifier and the IP address of the instance or the app. It stores none of this; for each request it only logs time, platform, kind, size and result.",
            "Notifications are delivered through the Apple Push Notification service (Apple Inc., USA) or Firebase Cloud Messaging (Google LLC, USA). These providers receive the device token and the encrypted notification. You can turn notifications off at any time in the system or app settings.",
            "The legal basis is Art. 6(1)(b) GDPR (providing the feature you chose). Transfers to the USA rely on the EU-US Data Privacy Framework or on standard contractual clauses.",
          ],
        },
        {
          h: "Usage analytics in the apps",
          p: [
            "The apps report their own usage to our MetriOwl instance so that we can improve them: events such as “app opened”, “reply sent” or “widget added”, plus app version, operating system, device type and language. They never report content, names of apps, people or workspaces, the address of your instance or device or advertising identifiers. At most the reports carry a random identifier of this installation, which disappears when you delete the app. Your IP address is not stored; at most it is used to derive the country and a value that changes daily and cannot be reversed, in order to count sessions per day. The reports do not pass through your team's instance.",
            "Usage analytics are on by default and can be turned off at any time in the app's settings. The legal basis is Art. 6(1)(f) GDPR (legitimate interest in a working and improving app).",
          ],
        },
        {
          h: "Help and feedback in the apps",
          p: [
            "Under “Help & feedback” you can write to us. Your messages, attached pictures and our replies are kept on our MetriOwl instance, not with your team. Only if you agree do you also send diagnostic data: app version, platform, operating system and the app's recent events and errors, never content of your workspace or credentials. We use this data only to answer your request and delete it on request.",
            "The legal basis is Art. 6(1)(b) GDPR (handling your request); for diagnostic data it is your consent under Art. 6(1)(a) GDPR, which you can withdraw at any time.",
          ],
        },
        {
          h: "Your rights",
          p: [
            "You have the right of access, rectification, erasure, restriction of processing, data portability and objection. Please use the contact address above.",
            "You can also lodge a complaint with the supervisory authority: Österreichische Datenschutzbehörde, Barichgasse 40–42, 1030 Vienna, dsb.gv.at.",
          ],
        },
      ],
    },
    labels: { responsible: "Responsible", email: "Email", updated: "Last updated" },
  },
};

// Page /connect: target of the QR code on "Connect mobile app" in an instance
// (https://metriowl.com/connect#<instance address>). With the app installed, Universal Links / App Links open the
// app instead; this page is only seen without the app.
export const connectCopy = {
  de: {
    slug: "verbinden",
    title: "MetriOwl-App verbinden",
    eyebrow: "Mobile App",
    lead:
      "Dieser Link verbindet die MetriOwl-App mit Ihrer MetriOwl-Instanz. Ist die App installiert, öffnet sie sich direkt. Sie sehen diese Seite, weil die App auf diesem Gerät noch fehlt.",
    steps: [
      { title: "App installieren", text: "Laden Sie MetriOwl aus dem App Store oder von Google Play." },
      {
        title: "Instanz verbinden",
        text: "Scannen Sie den QR-Code danach noch einmal, oder öffnen Sie die App und tippen Sie die Adresse von oben ein.",
      },
      { title: "Anmelden", text: "Die App öffnet die Anmeldung Ihrer Instanz im Browser. Dort bestätigen Sie das Gerät." },
    ],
    storesTitle: "App laden",
    appStore: "Im App Store laden",
    playStore: "Bei Google Play laden",
    appStoreSoon: "Bald im App Store",
    playStoreSoon: "Bald bei Google Play",
    addressTitle: "Adresse Ihrer Instanz",
    copy: "Kopieren",
    copied: "Kopiert",
    copyFailed: "Kopieren nicht möglich. Bitte markieren Sie die Adresse und kopieren Sie sie selbst.",
    invalid:
      "Dieser Link enthält keine gültige Adresse einer Instanz. Öffnen Sie die App und tippen Sie die Adresse Ihrer MetriOwl-Instanz ein, zum Beispiel https://app.example.com.",
    noscript:
      "Ohne JavaScript kann diese Seite die Adresse nicht anzeigen. Sie finden sie in MetriOwl unter „Mobile App verbinden“.",
    privacy:
      "Die Adresse steht im Link hinter dem Zeichen #. Ihr Browser sendet diesen Teil nie an metriowl.com, diese Seite liest ihn nur auf Ihrem Gerät.",
    back: "Zur Startseite",
    choose: "Sprache wählen",
  },
  en: {
    slug: "connect",
    title: "Connect the MetriOwl app",
    eyebrow: "Mobile app",
    lead:
      "This link connects the MetriOwl app to your MetriOwl instance. If the app is installed, it opens right away. You are seeing this page because the app is not on this device yet.",
    steps: [
      { title: "Install the app", text: "Get MetriOwl from the App Store or Google Play." },
      {
        title: "Connect your instance",
        text: "Then scan the QR code again, or open the app and type in the address shown above.",
      },
      { title: "Sign in", text: "The app opens your instance's sign-in page in the browser, where you confirm the device." },
    ],
    storesTitle: "Get the app",
    appStore: "Download on the App Store",
    playStore: "Get it on Google Play",
    appStoreSoon: "Coming soon to the App Store",
    playStoreSoon: "Coming soon to Google Play",
    addressTitle: "Your instance address",
    copy: "Copy",
    copied: "Copied",
    copyFailed: "Could not copy. Please select the address and copy it yourself.",
    invalid:
      "This link does not contain a valid instance address. Open the app and type in the address of your MetriOwl instance, for example https://app.example.com.",
    noscript:
      "Without JavaScript this page cannot show the address. You can find it in MetriOwl under “Connect mobile app”.",
    privacy:
      "The address is the part of the link after the # sign. Your browser never sends that part to metriowl.com; this page only reads it on your device.",
    back: "Back to home",
    choose: "Choose language",
  },
};
