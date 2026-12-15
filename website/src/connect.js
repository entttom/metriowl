// /connect: target of the QR code on an instance's "Connect mobile app" page
// (https://metriowl.com/connect#<instance address>).
//
// Privacy: the instance address only ever lives in the URL fragment (location.hash). Browsers never send the
// fragment to the server, and this script never does either: no fetch, no beacon, no query string, no storage,
// no console output. It only reads the hash and shows it as text.
(function () {
  var root = document.documentElement;

  function rawHash() {
    var h = location.hash || "";
    return h.charAt(0) === "#" ? h.slice(1) : h;
  }

  // Language chooser at /connect/: forward to the language page and keep the fragment on the client.
  if (root.hasAttribute("data-connect-root")) {
    var lang = "en";
    try {
      var saved = localStorage.getItem("mo-lang");
      if (saved === "de" || saved === "en") lang = saved;
      else if (/^de\b/i.test(navigator.language || "")) lang = "de";
    } catch (e) {
      if (/^de\b/i.test(navigator.language || "")) lang = "de";
    }
    var target = root.getAttribute("data-connect-" + lang);
    if (target) location.replace(target + location.hash);
    return;
  }

  // Accepts "https://host[:port][/path]" as written in the link or percent-encoded once.
  function parseAddress(raw) {
    if (!raw) return null;
    var text = raw;
    if (!/^https:\/\//i.test(text)) {
      try {
        text = decodeURIComponent(text);
      } catch (e) {
        return null;
      }
    }
    text = text.trim();
    if (text.length > 2048 || /[\s<>"'`\\]/.test(text) || !/^https:\/\//i.test(text)) return null;
    var url;
    try {
      url = new URL(text);
    } catch (e) {
      return null;
    }
    if (url.protocol !== "https:" || !url.hostname || url.username || url.password || url.search || url.hash) return null;
    // A host needs a dot (app.example.com) or is an IP literal; rules out "https://foo".
    if (url.hostname.indexOf(".") === -1 && url.hostname.charAt(0) !== "[") return null;
    var path = url.pathname === "/" ? "" : url.pathname.replace(/\/+$/, "");
    return url.origin + path;
  }

  function init() {
    var ok = document.querySelector("[data-connect-ok]");
    var out = document.querySelector("[data-connect-address]");
    var invalid = document.querySelector("[data-connect-invalid]");
    var status = document.querySelector("[data-connect-status]");
    var btn = document.querySelector("[data-connect-copy]");

    // Language switch keeps the fragment (client-side only).
    document.querySelectorAll("a[data-keep-hash]").forEach(function (a) {
      a.addEventListener("click", function () {
        a.setAttribute("href", a.getAttribute("href").split("#")[0] + location.hash);
      });
    });

    function render() {
      var address = parseAddress(rawHash());
      if (status) status.textContent = "";
      if (address) {
        out.textContent = address;
        ok.hidden = false;
        invalid.hidden = true;
      } else {
        out.textContent = "";
        ok.hidden = true;
        invalid.hidden = false;
      }
    }

    function selectAddress() {
      var range = document.createRange();
      range.selectNodeContents(out);
      var sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
    }

    function copied(success) {
      status.textContent = success ? btn.getAttribute("data-copied") : btn.getAttribute("data-failed");
      if (!success) selectAddress();
    }

    if (btn) {
      btn.addEventListener("click", function () {
        var text = out.textContent;
        if (!text) return;
        var legacy = function () {
          selectAddress();
          var done = false;
          try {
            done = document.execCommand("copy");
          } catch (e) {}
          copied(done);
        };
        if (navigator.clipboard && window.isSecureContext) {
          navigator.clipboard.writeText(text).then(function () {
            copied(true);
          }, legacy);
        } else {
          legacy();
        }
      });
    }

    render();
    window.addEventListener("hashchange", render);
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init);
  else init();
})();
