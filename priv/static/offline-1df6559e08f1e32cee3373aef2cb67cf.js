// Script for offline.html (kept external so the page works under a CSP without 'unsafe-inline').
(function () {
  var cookie = document.cookie.match(/(?:^|; )reviewrelay_locale=([^;]+)/);
  var pref = cookie ? decodeURIComponent(cookie[1]) : (navigator.languages && navigator.languages[0]) || navigator.language || "en";
  var lang = String(pref).toLowerCase().indexOf("de") === 0 ? "de" : "en";
  document.documentElement.lang = lang;
  document.title = "ReviewRelay – Offline";
  function reload() { location.reload(); }
  window.addEventListener("online", reload);
  document.addEventListener("DOMContentLoaded", function () {
    var retry = document.getElementById("retry");
    if (retry) retry.addEventListener("click", function (event) { event.preventDefault(); reload(); });
  });
})();
