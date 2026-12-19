/// Both drivers use identical viewport-relative CSS coordinates. This read-only
/// projection never reads form values, cookies, local storage or document HTML.
public enum ParityDOM {
    public static let measure = #"""
    (() => {
      const width = innerWidth, height = innerHeight;
      const root = document.scrollingElement || document.documentElement;
      const range = Math.max(0, root.scrollHeight - height);
      const scroll = range ? Math.max(0, Math.min(1, scrollY / range)) : 0;
      const elements = [];
      const props = ["fontSize", "lineHeight", "display", "color", "backgroundColor",
                     "overflow", "whiteSpace", "visibility", "position"];
      const keyFor = el => {
        const parts = [];
        for (let n = el; n && parts.length < 8; n = n.parentElement) {
          if (n.id) { parts.unshift("#" + n.id.slice(0, 96)); break; }
          if (n.dataset && n.dataset.testid) {
            parts.unshift("test:" + n.dataset.testid.slice(0, 96)); break;
          }
          let i = 1;
          for (let p = n.previousElementSibling; p; p = p.previousElementSibling)
            if (p.tagName === n.tagName) i++;
          parts.unshift(n.localName + ":" + i);
        }
        return parts.join(">").slice(0, 256);
      };
      const nodes = document.querySelectorAll("a[href],button,input,select,textarea,label,[role],[id],[data-testid],img,video,h1,h2,h3,p,li,summary,article,nav,main,section,header,footer,div,span");
      for (let i = 0; i < Math.min(5000, nodes.length) && elements.length < 150; i++) {
        const el = nodes[i], r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0 || r.bottom <= 0 || r.right <= 0 || r.top >= height || r.left >= width) continue;
        const style = getComputedStyle(el);
        if (style.visibility !== "visible" || style.opacity === "0") continue;
        const tag = el.localName;
        const text = el.matches("input,textarea,select,[contenteditable]") || el.closest("[contenteditable]") ? "" :
          (el.getAttribute("aria-label") || el.getAttribute("alt") ||
           (el.childElementCount > 0 && !el.matches("a,button,label,h1,h2,h3,p") ? "" : el.innerText) || "")
           .replace(/\s+/g, " ").trim().slice(0, 100);
        const styles = Object.fromEntries(props.map(k => [k, String(style[k]).slice(0, 80)]));
        const clipped = (["hidden","clip"].includes(style.overflowX) && el.scrollWidth > el.clientWidth + 1) ||
                        (["hidden","clip"].includes(style.overflowY) && el.scrollHeight > el.clientHeight + 1) ||
                        r.right > width + 1 || r.left < -1;
        const item = {key:keyFor(el),tag,text,x:r.x,y:r.y,width:r.width,height:r.height,styles,clipped};
        if (el.matches("a[href]") && !el.hasAttribute("download")) {
          try {
            const u = new URL(el.href, location.href);
            if (/^https?:$/.test(u.protocol) && !u.username && !u.password && u.href.length <= 2048) item.href = u.href;
          } catch {}
        }
        elements.push(item);
      }
      return {url:location.href,width,height,scroll,elements};
    })()
    """#
}
