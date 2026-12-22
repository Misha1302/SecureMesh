import { apiOrigin } from "./account.js";

const byId = (id) => document.getElementById(id);
const slugPattern = /^[a-z0-9_]{3,32}$/;
const responseLimit = 512 * 1024;

const status = byId("channels-status");
const catalog = byId("catalog");
const channel = byId("channel");
const errorPanel = byId("error-panel");
const errorText = byId("error-text");
const catalogList = byId("catalog-list");
const catalogEmpty = byId("catalog-empty");
const catalogMore = byId("catalog-more");
const catalogForm = byId("catalog-search");
const catalogQuery = byId("catalog-query");
const channelSlug = byId("channel-slug");
const channelTitle = byId("channel-title");
const channelPosts = byId("channel-posts");
const channelEmpty = byId("channel-empty");
const channelMore = byId("channel-more");
const channelPinned = byId("channel-pinned");

let currentSlug = null;
let nextBefore = null;
let loadTicket = 0;
let catalogTicket = 0;

function setStatus(text) {
  status.textContent = text;
}

function setError(text) {
  catalog.hidden = true;
  channel.hidden = true;
  errorPanel.hidden = false;
  errorText.textContent = text;
}

function clearError() {
  errorPanel.hidden = true;
  errorText.textContent = "";
}

function normalizeSlug(input) {
  const value = String(input ?? "").trim().toLowerCase();
  return slugPattern.test(value) ? value : null;
}

function parseRoute() {
  if (!location.hash || location.hash === "#") return { slug: null };
  // The skip link targets "#main" on this same document; another in-page
  // fragment is not a channel route either and leaves the current view intact.
  if (!location.hash.startsWith("#/c/")) return { slug: null, ignore: true };
  const slug = normalizeSlug(location.hash.slice(4));
  return slug ? { slug } : { slug: null, invalid: true };
}

async function readJson(path) {
  const url = new URL(path, apiOrigin);
  if (url.origin !== apiOrigin || !/^\/v1\/public-channels\/public(?:\/|$)/.test(url.pathname)) {
    throw Object.assign(new Error("Некорректный адрес запроса."), { kind: "bad" });
  }
  let response;
  try {
    response = await fetch(url.href, {
      method: "GET",
      headers: { Accept: "application/json" },
      redirect: "error",
      credentials: "omit",
      cache: "no-store",
      referrerPolicy: "no-referrer",
      mode: "cors",
    });
  } catch {
    throw Object.assign(new Error("Нет связи с сервером. Проверьте подключение и попробуйте снова."), {
      kind: "network",
    });
  }
  if (!response.ok) {
    let code = "";
    try {
      const body = await response.json();
      if (typeof body?.code === "string") code = body.code;
    } catch {
      /* the status code still describes the failure */
    }
    const error = new Error(code || "SERVER_REQUEST_FAILED");
    error.kind = "http";
    error.status = response.status;
    error.code = code;
    throw error;
  }
  const text = await response.text();
  if (text.length > responseLimit) {
    throw Object.assign(new Error("Ответ сервера слишком большой."), { kind: "bad" });
  }
  try {
    return JSON.parse(text);
  } catch {
    throw Object.assign(new Error("Сервер вернул неожиданный ответ."), { kind: "bad" });
  }
}

function describeError(error, { missing = "Канал не найден или закрыт." } = {}) {
  if (error?.kind === "http") {
    if (error.code === "CHANNEL_NOT_FOUND" || error.status === 404) return missing;
    if (error.code === "INVALID_CHANNEL_FILTER" || error.code === "INVALID_CHANNEL_CURSOR" || error.status === 400) {
      return "Некорректный адрес канала. Используйте буквы a–z, цифры и подчёркивание.";
    }
  }
  return error?.message || "Не удалось загрузить данные.";
}

function formatDate(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  return date.toLocaleString("ru", { dateStyle: "medium", timeStyle: "short" });
}

function formatReactions(reactions) {
  if (!reactions || typeof reactions !== "object") return "";
  const labels = [
    ["like", "👍"],
    ["heart", "❤️"],
    ["smile", "😊"],
  ];
  const parts = labels
    .map(([key, symbol]) => [symbol, Number(reactions[key] ?? 0)])
    .filter(([, count]) => Number.isFinite(count) && count > 0)
    .map(([symbol, count]) => `${symbol} ${count}`);
  return parts.join(" · ");
}

function postNode(post, { pinned = false } = {}) {
  const item = document.createElement(pinned ? "div" : "li");
  item.className = pinned ? "post post-pinned" : "post";
  if (pinned) {
    const badge = document.createElement("p");
    badge.className = "post-badge";
    badge.textContent = "Закреплено";
    item.append(badge);
  }
  const body = document.createElement("p");
  body.className = "post-body";
  body.textContent = typeof post?.body === "string" ? post.body : "";
  item.append(body);
  const meta = document.createElement("p");
  meta.className = "post-meta";
  const parts = [];
  const published = formatDate(post?.publishedAt);
  if (published) parts.push(published);
  if (post?.editedAt) parts.push("изменено");
  if (typeof post?.seq === "number") parts.push(`№ ${post.seq}`);
  meta.textContent = parts.join(" · ");
  item.append(meta);
  const reactions = document.createElement("p");
  reactions.className = "post-meta";
  reactions.textContent = formatReactions(post?.reactions);
  if (reactions.textContent) item.append(reactions);
  return item;
}

async function loadCatalog({ append = false, after = null, quiet = false } = {}) {
  const ticket = ++catalogTicket;
  clearError();
  channel.hidden = true;
  catalog.hidden = false;
  if (!append) {
    catalogList.replaceChildren();
    catalogEmpty.hidden = true;
    catalogMore.hidden = true;
  }
  const query = catalogQuery.value.trim().toLowerCase();
  const params = new URLSearchParams();
  if (query) params.set("q", query);
  if (after) params.set("after", after);
  const suffix = params.toString() ? `?${params}` : "";
  if (!quiet) setStatus("Загрузка каталога…");
  try {
    const page = await readJson(`/v1/public-channels/public${suffix}`);
    if (ticket !== catalogTicket) return;
    const items = Array.isArray(page?.items) ? page.items : [];
    for (const entry of items) {
      if (typeof entry?.slug !== "string" || typeof entry?.id !== "string") continue;
      const item = document.createElement("li");
      const link = document.createElement("a");
      link.href = `#/c/${entry.slug}`;
      link.dataset.slug = entry.slug;
      const title = document.createElement("span");
      title.className = "catalog-title";
      title.textContent = typeof entry.title === "string" ? entry.title : entry.slug;
      const handle = document.createElement("span");
      handle.className = "catalog-handle";
      handle.textContent = `@${entry.slug}`;
      link.append(title, handle);
      item.append(link);
      catalogList.append(item);
    }
    if (!catalogList.children.length) catalogEmpty.hidden = false;
    const next = typeof page?.next === "string" ? page.next : null;
    catalogMore.hidden = next === null;
    if (next !== null) {
      catalogMore.replaceChildren();
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = "Ещё каналы";
      button.addEventListener("click", () => loadCatalog({ append: true, after: next }));
      catalogMore.append(button);
    }
    setStatus(append ? "" : items.length ? "" : "Открытых каналов не найдено.");
  } catch (error) {
    if (ticket !== catalogTicket) return;
    setStatus("");
    setError(describeError(error, { missing: "Не удалось загрузить каталог." }));
  }
}

async function loadChannel(slug, { append = false } = {}) {
  const ticket = ++loadTicket;
  clearError();
  catalog.hidden = true;
  channel.hidden = false;
  if (!append) {
    currentSlug = slug;
    nextBefore = null;
    channelPosts.replaceChildren();
    channelEmpty.hidden = true;
    channelMore.hidden = true;
    channelPinned.hidden = true;
    channelPinned.replaceChildren();
    channelSlug.textContent = `@${slug}`;
    channelTitle.textContent = "Загрузка…";
    setStatus("Загрузка канала…");
  }
  try {
    const metadata = await readJson(`/v1/public-channels/public/${slug}`);
    if (ticket !== loadTicket) return;
    channelTitle.textContent = typeof metadata?.title === "string" ? metadata.title : slug;
    const params = new URLSearchParams();
    if (append && nextBefore !== null) params.set("before", String(nextBefore));
    const suffix = params.toString() ? `?${params}` : "";
    const page = await readJson(`/v1/public-channels/public/${slug}/posts${suffix}`);
    if (ticket !== loadTicket) return;
    if (!append) {
      if (page?.pinned && typeof page.pinned.body === "string") {
        channelPinned.replaceChildren(postNode(page.pinned, { pinned: true }));
        channelPinned.hidden = false;
      }
    }
    const items = Array.isArray(page?.items) ? page.items : [];
    for (const post of items) channelPosts.append(postNode(post));
    if (!channelPosts.children.length) channelEmpty.hidden = false;
    nextBefore = typeof page?.next === "number" ? page.next : null;
    channelMore.hidden = nextBefore === null;
    if (nextBefore !== null) {
      channelMore.textContent = "Более ранние публикации";
      channelMore.onclick = () => loadChannel(slug, { append: true });
    }
    setStatus("");
  } catch (error) {
    if (ticket !== loadTicket) return;
    if (append) {
      setStatus(describeError(error));
      return;
    }
    setError(describeError(error));
  }
}

function route({ force = false, initial = false } = {}) {
  const parsed = parseRoute();
  if (parsed.ignore) {
    // Focus movement inside the document (for example the skip link) must not
    // reload the current view. Keep the channel address in the URL so a reload
    // or a copied link still opens the same channel.
    if (!initial) {
      if (currentSlug !== null) {
        history.replaceState(null, "", `${location.pathname}#/c/${currentSlug}`);
      }
      return;
    }
    currentSlug = null;
    loadCatalog();
    return;
  }
  if (parsed.invalid) {
    currentSlug = null;
    setStatus("");
    setError("Некорректный адрес канала. Используйте буквы a–z, цифры и подчёркивание.");
    return;
  }
  if (parsed.slug) {
    if (force || parsed.slug !== currentSlug || channel.hidden) loadChannel(parsed.slug);
    return;
  }
  currentSlug = null;
  loadCatalog();
}

catalogForm.addEventListener("submit", (event) => {
  event.preventDefault();
  if (location.hash) {
    history.replaceState(null, "", location.pathname);
  }
  loadCatalog();
});

window.addEventListener("hashchange", () => route({ force: false }));
route({ initial: true });
