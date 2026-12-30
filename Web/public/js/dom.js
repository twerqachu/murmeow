export const isRussian = /^(ru|be|uk|kk)\b/i.test(navigator.language || "");
export const locale = isRussian ? "ru" : "en";
export const t = (en, ru) => (isRussian ? ru : en);
document.documentElement.lang = locale;

const PROPERTIES = ["checked", "disabled", "value", "hidden", "required", "readOnly", "spellcheck"];
/** Words go in as text and never as HTML. */
export function el(tag, attributes = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attributes)) {
    if (v == null) continue;
    if (k.startsWith("on")) e.addEventListener(k.slice(2), v); else if (PROPERTIES.includes(k)) e[k] = v; else e.setAttribute(k, v);
  }
  e.append(...children.flat(9).filter((c) => c != null && c !== false));
  return e;
}

const PATHS = {
  feed: "M3 10v4M6.6 7v10M10.2 3v18M13.8 8v8M17.4 5.5v13M21 10v4",
  books: "M4 4h4v16H4zM8 7h4v13H8zM13 5l3.8-1 4.2 15-3.8 1zM4 16h4M8 16h4",
  person: "M12 4a4 4 0 1 1 0 8 4 4 0 0 1 0-8zM4.5 20.5c0-4 3.4-6 7.500-6s7.500 2 7.500 6z",
  plus: "M12 4v16M4 12h16", back: "M15 4l-8 8 8 8", next: "M9 5l7 7-7 7", close: "M5 5l14 14M19 5L5 19", more: "M5 12h.01M12 12h.01M19 12h.01",
  note: "M4 4h16v16H4zM4 8h16M7.500 12h9M7.500 15.500h6", folder: "M3 6.500V18a1.500 1.500 0 0 0 1.500 1.500h15A1.500 1.500 0 0 0 21 18V8a1.500 1.500 0 0 0-1.500-1.500H12L10 4.500H4.500A1.500 1.500 0 0 0 3 6zM3 9.500h18",
  lock: "M6 11h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8 11V7.500a4 4 0 0 1 8 0V11", unlock: "M6 11h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8 11V6.500a4 4 0 0 1 7.700-1.500",
  pin: "M9 3h6l-.8 7 3.300 3.500H6.500L9.800 10zM12 13.500V21", edit: "M4 20l1-4.500L16 4.500l3.500 3.500L8.500 19zM13.500 7l3.500 3.500", trash: "M4 6.500h16M9 6.500V4h6v2.500M6 6.500L7 20.500h10l1-14M10 10v7M14 10v7",
  search: "M10.500 4a6.500 6.500 0 1 1 0 13 6.500 6.500 0 0 1 0-13zM15.300 15.300L21 21", link: "M10 14a4 4 0 0 0 5.700 0l3.500-3.500a4 4 0 0 0-5.700-5.700L12 6.300M14 10a4 4 0 0 0-5.700 0l-3.500 3.500a4 4 0 0 0 5.700 5.700l1.500-1.500",
  photo: "M3 5h18v14H3zM3 16l5-5 4.500 4.500L16 12l5 5M15.500 8.500h.01", circle: "M4 4h16v16H4z", check: "M4 4h16v16H4zM8 12l3 3 5.500-6.500", list: "M8.500 6H21M8.500 12H21M8.500 18H21M4 6h.01M4 12h.01M4 18h.01", number: "M10 6h11M10 12h11M10 18h11M4 4.500L5.500 4v5M4 14h3l-3 4h3",
  mark: "M5 20h14M7 16l1-4 8-8 3.500 3.500-8 8z", quote: "M4 5v14M9 7h12M9 12h12M9 17h8", callout: "M4 4h16v12h-9l-4 4v-4H4zM12 7v4M12 13.300h.01", table: "M3 5h18v14H3zM3 10h18M3 14.500h18M10 5v14", code: "M8 6l-5 6 5 6M16 6l5 6-5 6", calendar: "M4 6h16v14H4zM4 10.500h16M8 3.500V7M16 3.500V7", rule: "M4 12h16",
  undo: "M8 5L4 9l4 4M4 9h10a5 5 0 0 1 0 10H8", deeper: "M4 5h16M11 10h9M11 14h9M4 19h16M4 9l3.500 3L4 15", outer: "M4 5h16M11 10h9M11 14h9M4 19h16M7.500 9L4 12l3.500 3",
  copy: "M8 8h12v12H8zM16 8V4H4v12h4", out: "M14 4H5v16h9M10 12h11M17 8l4 4-4 4", key: "M8 11a4 4 0 1 1 0 8 4 4 0 0 1 0-8zM11 12.200L20 4M16.500 7.200l3 3", pencil: "M4 20l1-4.500L16 4.500l3.500 3.500L8.500 19z",
};
export function icon(name, size = 22) {
  const ns = "http://www.w3.org/2000/svg", s = document.createElementNS(ns, "svg"), p = document.createElementNS(ns, "path");
  for (const [k, v] of Object.entries({ viewBox: "0 0 24 24", width: size, height: size, fill: "none", stroke: "currentColor", "stroke-width": name === "more" ? 3 : 1.5, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" })) s.setAttribute(k, v);
  p.setAttribute("d", PATHS[name]);
  s.append(p);
  return s;
}
