import FaberRust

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
      const plan = \#(String(cString: faber_dom_plan_v1()));
      const keyFor = el => {
        const parts = [];
        for (let n = el; n && parts.length < plan.depth; n = n.parentElement) {
          if (n.id) { parts.unshift("#" + n.id.slice(0, plan.id)); break; }
          if (n.dataset && n.dataset.testid) {
            parts.unshift("test:" + n.dataset.testid.slice(0, plan.id)); break;
          }
          let i = 1;
          for (let p = n.previousElementSibling; p; p = p.previousElementSibling)
            if (p.tagName === n.tagName) i++;
          parts.unshift(n.localName + ":" + i);
        }
        return parts.join(">").slice(0, plan.key);
      };
      const nodes = document.querySelectorAll(plan.nodes);
      for (let i = 0; i < Math.min(plan.scan, nodes.length) && elements.length < plan.limit; i++) {
        const el = nodes[i], r = el.getBoundingClientRect();
        const view = r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < height && r.left < width;
        if (!view) continue;
        const style = getComputedStyle(el);
        const visible = style.visibility === "visible" && style.opacity !== "0";
        const editable = !!el.closest(plan.private) || !!el.querySelector(plan.private);
        const label = el.getAttribute("aria-label") || el.getAttribute("alt");
        const nested = !label && el.childElementCount > 0 && !el.matches(plan.label);
        const link = el.matches(plan.link);
        let url;
        if (link) {
          try { url = new URL(el.href, location.href); } catch {}
        }
        const safe = !!url && /^https?:$/.test(url.protocol) && !url.username && !url.password && url.href.length <= plan.href;
        const mode = plan.projection[+view | visible<<1 | editable<<2 | nested<<3 | link<<4 | safe<<5];
        if (!mode) continue;
        const tag = el.localName;
        const text = mode === 2 || mode === 4 ?
          (label || el.innerText || "").replace(/\s+/g, " ").trim().slice(0, plan.text) : "";
        const styles = Object.fromEntries(plan.props.map(k => [k, String(style[k]).slice(0, plan.style)]));
        const clipped = (["hidden","clip"].includes(style.overflowX) && el.scrollWidth > el.clientWidth + 1) ||
                        (["hidden","clip"].includes(style.overflowY) && el.scrollHeight > el.clientHeight + 1) ||
                        r.right > width + 1 || r.left < -1;
        const item = {key:keyFor(el),tag,text,x:r.x,y:r.y,width:r.width,height:r.height,styles,clipped};
        if (mode >= 3) item.href = url.href;
        elements.push(item);
      }
      return {url:location.href,width,height,scroll,elements};
    })()
    """#
}
