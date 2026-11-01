(function () {
  var root = document.documentElement;

  // Theme toggle: stored choice wins, otherwise the system setting. Same data-theme model as the app.
  var btn = document.querySelector("[data-theme-toggle]");
  function effective() {
    var t = root.getAttribute("data-theme");
    if (t === "light" || t === "dark") return t;
    return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  }
  if (btn) {
    btn.addEventListener("click", function () {
      var next = effective() === "dark" ? "light" : "dark";
      root.setAttribute("data-theme", next);
      try {
        localStorage.setItem("rr-theme", next);
      } catch (e) {}
    });
  }

  // Remember the language the visitor picked.
  document.querySelectorAll("a[hreflang]").forEach(function (a) {
    a.addEventListener("click", function () {
      try {
        localStorage.setItem("rr-lang", a.getAttribute("hreflang"));
      } catch (e) {}
    });
  });

  // Reveal on scroll (skipped for reduced motion and without IntersectionObserver).
  var items = document.querySelectorAll(".reveal");
  var reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  if (!("IntersectionObserver" in window) || reduce) {
    items.forEach(function (el) {
      el.classList.add("in");
    });
    return;
  }
  var io = new IntersectionObserver(
    function (entries) {
      entries.forEach(function (e) {
        if (e.isIntersecting) {
          e.target.classList.add("in");
          io.unobserve(e.target);
        }
      });
    },
    { rootMargin: "0px 0px -8% 0px", threshold: 0.08 },
  );
  items.forEach(function (el) {
    io.observe(el);
  });
})();
