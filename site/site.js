"use strict";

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
    theme = $("#theme"),
    linux = $("#linux");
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
  if (!linux) return;
  if (typeof linux.showModal !== "function") {
    document.documentElement.classList.remove("enhanced");
    return;
  }
  const ua = navigator.userAgent;
  if (/Linux/i.test(ua) && !/Android|CrOS/i.test(ua)) {
    $(".actions").prepend($("#linuxButton"));
    document.documentElement.classList.add("onLinux");
    $("#spec").textContent = "Linux x86-64 · DEB или AppImage · Android 7.0+";
  }
  if (/Android/i.test(ua)) document.documentElement.classList.add("onAndroid");
  $("#linuxButton").onclick = () => linux.showModal();
  $("#qrButton").onclick = () => $("#qr").showModal();
  for (const dialog of document.querySelectorAll("dialog")) {
    dialog.querySelector(".close").onclick = () => dialog.close();
    dialog.addEventListener("click", (e) => {
      const r = dialog.getBoundingClientRect();
      if (
        e.target === dialog &&
        (e.clientX < r.left ||
          e.clientX > r.right ||
          e.clientY < r.top ||
          e.clientY > r.bottom)
      )
        dialog.close();
    });
    dialog.onclose = () => {
      dialog.scrollTop = 0;
      resetCopy();
      dialog.querySelectorAll("details").forEach((el) => (el.open = false));
    };
  }
  function resetCopy() {
    for (const button of document.querySelectorAll(".copyCmd")) {
      button.textContent = "Скопировать команду";
      button.closest("section").querySelector(".feedback").textContent = "";
    }
  }
  for (const button of document.querySelectorAll("[data-method]")) {
    button.onclick = () => {
      resetCopy();
      for (const other of document.querySelectorAll("[data-method]")) {
        other.setAttribute("aria-pressed", String(other === button));
        document.getElementById(other.dataset.method).hidden = button !== other;
      }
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
        text.closest("details").open = true;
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

  // Browser UA strings rarely indicate a Linux distribution. Prefer the
  // portable client outside an explicitly identified Ubuntu 24.04 desktop.
  if (
    document.documentElement.classList.contains("onLinux") &&
    !/Ubuntu[ /]24\.04\b/i.test(ua)
  ) {
    document.querySelector("[data-method=portable]").click();
  }

  // Keep bookmarks to sections of the former landing page useful.
  const destinations = {
    features: "status.html#features",
    product: "status.html#features",
    network: "network.html",
    start: "guide.html#start",
    security: "security.html",
    storage: "security.html#storage",
    chat: "guide.html#chat",
    "server-status": "status.html#server-status",
    demo: "guide.html#demo",
    "linux-build": "status.html#linux-build",
    updates: "status.html#updates",
    faq: "guide.html#faq",
  };
  function followBookmark() {
    const key = location.hash.slice(1);
    if (Object.hasOwn(destinations, key)) location.replace(destinations[key]);
  }
  window.addEventListener("hashchange", followBookmark);
  followBookmark();
});
