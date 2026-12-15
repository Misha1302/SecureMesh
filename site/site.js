"use strict";

const bookmark = document.documentElement.dataset.bookmark;
if (bookmark) {
  const aliases = {
    architecture: { media: "architecture-media" },
    guide: {},
    security: { media: "security-media", limits: "security-limits" },
    network: { limits: "network-limits", network: "measurements" },
    status: { downloads: "packages" },
  };
  const id = location.hash.slice(1);
  const known = /^[a-z][a-z0-9-]*$/.test(id) && !["top", "main", "menu"].includes(id);
  const map = aliases[bookmark];
  const anchor = known ? (Object.hasOwn(map, id) ? map[id] : id) : bookmark;
  location.replace("./#" + anchor);
} else {
  initPage();
}

function initPage() {
  const systemTheme = matchMedia("(prefers-color-scheme: dark)");
  function applyTheme(mode) {
    document.documentElement.dataset.theme = mode;
    document.querySelector('[name="theme-color"]').content =
      mode === "dark" ? "#0c191f" : "#f6fbf7";
  }
  let chosenTheme;
  try {
    chosenTheme = localStorage.getItem("securemesh-theme");
  } catch {}
  applyTheme(
    ["dark", "light"].includes(chosenTheme)
      ? chosenTheme
      : systemTheme.matches
        ? "dark"
        : "light",
  );

  document.addEventListener("DOMContentLoaded", () => {
    const $ = (s) => document.querySelector(s);
    const toggle = $("#toggle"),
      theme = $("#theme");
    function reflectTheme() {
      const dark = document.documentElement.dataset.theme === "dark";
      theme.setAttribute("aria-pressed", String(dark));
      theme.title = dark ? "Включить светлую тему" : "Включить тёмную тему";
    }
    reflectTheme();
    theme.onclick = () => {
      chosenTheme =
        document.documentElement.dataset.theme === "dark" ? "light" : "dark";
      applyTheme(chosenTheme);
      reflectTheme();
      try {
        localStorage.setItem("securemesh-theme", chosenTheme);
      } catch {}
    };
    systemTheme.addEventListener("change", (e) => {
      if (!chosenTheme) {
        applyTheme(e.matches ? "dark" : "light");
        reflectTheme();
      }
    });
    function setMenu(active) {
      toggle.setAttribute("aria-expanded", String(active));
    }
    toggle.onclick = () =>
      setMenu(toggle.getAttribute("aria-expanded") !== "true");
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && toggle.getAttribute("aria-expanded") === "true") {
        setMenu(false);
        toggle.focus();
      }
    });
    for (const event of ["click", "focusin"])
      document.addEventListener(event, (e) => {
        if (!e.target.closest("#menu,#toggle")) setMenu(false);
      });
    document.documentElement.classList.add("enhanced");
    function resetCopy() {
      for (const button of document.querySelectorAll(".copyCmd")) {
        button.textContent = "Скопировать команду";
        button.closest("section").querySelector(".feedback").textContent = "";
      }
    }
    const methods = document.querySelectorAll("[data-method]");
    function showMethod(method) {
      resetCopy();
      for (const button of methods) {
        const selected = method === button.dataset.method;
        button.setAttribute("aria-pressed", String(selected));
        document.getElementById(button.dataset.method).hidden = !selected;
      }
    }
    for (const button of methods) {
      button.onclick = () => {
        showMethod(button.dataset.method);
        history.replaceState(null, "", "#" + button.dataset.method);
      };
    }
    for (const button of document.querySelectorAll(".copyCmd")) {
      button.onclick = async () => {
        const text = document.getElementById(button.dataset.source);
        const status = button.closest("section").querySelector(".feedback");
        let done = false;
        try {
          await navigator.clipboard.writeText(text.value);
          done = true;
        } catch {
          text.focus();
          text.select();
          try {
            done = document.execCommand("copy");
          } catch {}
        }
        if (done) {
          button.textContent = "Скопировано ✓";
          status.textContent = "";
        } else {
          status.textContent = "Текст выделен. Скопируйте его вручную.";
        }
      };
    }

    const ua = navigator.userAgent;
    const linux = /Linux/i.test(ua) && !/Android|CrOS/i.test(ua);
    const ubuntu = /Ubuntu[ /]24\.04\b/i.test(ua);
    if (linux) {
      $(".actions").prepend($("#linuxButton"));
      document.documentElement.classList.add("onLinux");
      $("#spec").textContent = "Linux x86-64 · DEB или AppImage · Android 7.0+";
    }
    if (ubuntu) $("#linuxButton").href = "#deb";
    if (/Android/i.test(ua)) document.documentElement.classList.add("onAndroid");
    const preferred = linux ? (ubuntu ? "deb" : "portable") : "android";
    showMethod(preferred);

    const chapters = [...document.querySelectorAll("#menu a")];
    const targets = chapters.map((link) => $(link.hash));
    let marked;
    function track() {
      $("header").classList.toggle("stuck", scrollY > 26);
      const limit = $("header").offsetHeight + Math.max(65, innerHeight * .12 + 3);
      let current = -1;
      for (const section of targets) {
        if (section.getBoundingClientRect().top > limit) break;
        current++;
      }
      if (scrollY + innerHeight >= document.documentElement.scrollHeight - 2)
        current = chapters.length - 1;
      if (marked === current) return;
      chapters[marked]?.removeAttribute("aria-current");
      chapters[current]?.setAttribute("aria-current", "location");
      marked = current;
    }
    const old = { product: "features", top: "downloads" };
    function reveal(hash, behavior = "instant") {
      const id = hash.slice(1);
      let target = document.getElementById(Object.hasOwn(old, id) ? old[id] : id);
      if (!target) return;
      if (target.matches(".method")) {
        showMethod(target.id);
        target = $("#install");
      }
      for (let node = target; node; node = node.parentElement) {
        if (node.tagName === "DETAILS") node.open = true;
      }
      target.scrollIntoView({ behavior });
    }
    // Also handle repeated clicks when the URL is unchanged but a panel was closed.
    document.addEventListener("click", (event) => {
      const a = event.target.closest('a[href^="#"]');
      if (!a || event.defaultPrevented || event.button || event.metaKey ||
          event.ctrlKey || event.shiftKey || event.altKey) return;
      setMenu(false);
      event.preventDefault();
      if (location.hash !== a.hash) history.pushState(null, "", a.hash);
      reveal(a.hash, matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth");
      const target = document.getElementById(a.hash.slice(1));
      if (target) {
        const focus = target.matches("details") ? target.querySelector("summary") : target;
        if (!focus.hasAttribute("tabindex") && focus.tagName !== "SUMMARY") focus.tabIndex = -1;
        focus.focus({ preventScroll: true });
      }
    });
    window.addEventListener("hashchange", () => reveal(location.hash));
    window.addEventListener("scroll", track, { passive: true });
    window.addEventListener("resize", track);
    document.addEventListener("toggle", track, true);
    const initialHash = location.hash;
    if (initialHash) {
      reveal(initialHash);
      // The initial browser fragment jump runs after DOMContentLoaded.
      window.addEventListener("load", () => {
        if (location.hash === initialHash) reveal(initialHash);
      }, { once: true });
    }
    track();

    const connect = $("#connect");
    connect.onclick = () => {
      const up = $("#signal").classList.toggle("connected");
      connect.setAttribute("aria-pressed", String(up));
      connect.textContent = up ? "Повторить" : "Вернуть связь";
      $("#receipt").textContent = up ? "Сервер принял ✓" : "В очереди";
    };
  });
}
