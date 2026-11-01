(function () {
  var lang = "en";
  try {
    var saved = localStorage.getItem("rr-lang");
    if (saved === "de" || saved === "en") lang = saved;
    else if (/^de\b/i.test(navigator.language || "")) lang = "de";
  } catch (e) {
    if (/^de\b/i.test(navigator.language || "")) lang = "de";
  }
  if (location.pathname === "/" || location.pathname === "/index.html") location.replace("/" + lang + "/" + location.hash);
})();
