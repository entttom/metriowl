(function () {
  var d = document.documentElement;
  try {
    var t = localStorage.getItem("mo-theme");
    if (t === "light" || t === "dark") d.setAttribute("data-theme", t);
  } catch (e) {}
})();
