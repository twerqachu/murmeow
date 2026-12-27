export const ru = navigator.language.toLowerCase().startsWith("ru");
export const locale = navigator.language;
/** Both languages next to each other: there are too few words for files. */
export const t = (en, r) => (ru ? r : en);
document.documentElement.lang = ru ? "ru" : "en";

/** Text goes in only as text: what was said in a recording never becomes markup. */
export function el(tag, props = {}, ...inside) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k in e && typeof v !== "string") e[k] = v;
    else e.setAttribute(k, v === true ? "" : v);
  }
  e.append(...inside.flat(Infinity).filter((x) => x != null && x !== false));
  return e;
}
