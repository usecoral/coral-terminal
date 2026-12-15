import WebKit

/// Mark's half inside the page (T5.21 phase 2, Figma LP2 to LP4). It runs in Coral's own content world: the page's
/// scripts can't see its functions or call Coral's message handler, and what it draws sits in a closed shadow root.
/// It outlines the element under the pointer, picks it on a click or an area on a drag, walks the page's elements
/// with the arrow keys, and draws the numbered pins, which follow the page as it scrolls.
enum PreviewMarkScript {
    /// Coral's world in the page.
    @MainActor static let world = WKContentWorld.world(name: "coral-preview")
    /// The message handler's name, in that world only.
    static let handler = "coralMark"

    static let source = #"""
    (() => {
      if (window.__coralMark) return;
      const post = (m) => { try { window.webkit.messageHandlers.coralMark.postMessage(m); } catch (e) {} };
      let host = null, root = null, marking = false, current = null, down = null, dragging = false, pins = [], hidden = false;
      const CORAL = '#FF6B5C', GREEN = '#32D74B';
      function ensure() {
        if (host && host.isConnected) return;
        host = document.createElement('div');
        host.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483647;';
        root = host.attachShadow({ mode: 'closed' });
        root.innerHTML = `<style>
          :host{all:initial} #layer{position:fixed;inset:0;display:none;cursor:crosshair;background:rgba(0,0,0,.06);pointer-events:auto}
          #box{position:fixed;display:none;border:2px solid ${CORAL};background:rgba(255,107,92,.10);border-radius:6px;pointer-events:none}
          #tag{position:fixed;display:none;background:${CORAL};color:#fff;font:500 11px -apple-system,system-ui,sans-serif;padding:3px 7px;border-radius:5px;white-space:nowrap;pointer-events:none}
          #drag{position:fixed;display:none;border:2px dashed ${CORAL};background:rgba(255,107,92,.07);border-radius:6px;pointer-events:none}
          .pin{position:fixed;min-width:18px;height:18px;padding:0 5px;box-sizing:border-box;border-radius:9px;color:#fff;font:600 11px/18px -apple-system,system-ui,sans-serif;text-align:center;pointer-events:none;box-shadow:0 2px 6px rgba(0,0,0,.25)}
          .area{position:fixed;border:2px dashed ${CORAL};border-radius:6px;pointer-events:none}
        </style><div id="layer"></div><div id="box"></div><div id="tag"></div><div id="drag"></div><div id="pins"></div>`;
        (document.documentElement || document.body).appendChild(host);
        const layer = root.getElementById('layer');
        layer.addEventListener('mousemove', move, true);
        layer.addEventListener('mousedown', press, true);
        window.addEventListener('mouseup', release, true);
        window.addEventListener('scroll', later, true);
        window.addEventListener('resize', later);
      }
      const $ = (id) => root.getElementById(id);
      function under(x, y) {
        const layer = $('layer');
        layer.style.pointerEvents = 'none';
        const el = document.elementFromPoint(x, y);
        layer.style.pointerEvents = 'auto';
        return el && el !== host ? el : null;
      }
      function clip(s, n) { s = (s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; }
      function roleOf(el) {
        const r = el.getAttribute('role'); if (r) return r;
        const t = el.tagName.toLowerCase();
        return { a: 'link', button: 'button', input: 'field', textarea: 'field', select: 'menu', img: 'image', nav: 'navigation', h1: 'heading', h2: 'heading', h3: 'heading' }[t] || t;
      }
      function textOf(el) { return clip(el.getAttribute('aria-label') || el.innerText || el.value || el.alt || el.placeholder || '', 80); }
      function selectorOf(el) {
        const parts = [];
        for (let e = el, i = 0; e && e.nodeType === 1 && e !== document.documentElement && i < 4; e = e.parentElement, i++) {
          let s = e.tagName.toLowerCase();
          if (e.id && /^[A-Za-z][\w-]{0,40}$/.test(e.id)) { parts.unshift(s + '#' + e.id); break; }
          const cls = [...e.classList].filter(c => /^[A-Za-z][\w-]{0,30}$/.test(c)).slice(0, 2);
          if (cls.length) s += '.' + cls.join('.');
          const p = e.parentElement;
          if (p) { const same = [...p.children].filter(c => c.tagName === e.tagName); if (same.length > 1) s += `:nth-of-type(${same.indexOf(e) + 1})`; }
          parts.unshift(s);
        }
        return clip(parts.join(' > '), 160);
      }
      function sourceOf(el) {
        for (let e = el, i = 0; e && e.nodeType === 1 && i < 6; e = e.parentElement, i++) {
          const v = e.getAttribute('data-insp-path') || e.getAttribute('data-v-inspector') || e.getAttribute('data-source') || e.getAttribute('data-source-file');
          if (v) return clip(v + (e.getAttribute('data-source-line') ? ':' + e.getAttribute('data-source-line') : ''), 200);
        }
        return '';
      }
      function show(el) {
        current = el;
        const box = $('box'), tag = $('tag');
        if (!el) { box.style.display = tag.style.display = 'none'; return; }
        const r = el.getBoundingClientRect();
        Object.assign(box.style, { display: 'block', left: (r.left - 3) + 'px', top: (r.top - 3) + 'px', width: (r.width + 6) + 'px', height: (r.height + 6) + 'px' });
        const t = textOf(el);
        tag.textContent = roleOf(el) + (t ? ' · ' + clip(t, 32) : '') + '   ' + Math.round(r.width) + ' × ' + Math.round(r.height);
        Object.assign(tag.style, { display: 'block', left: Math.max(4, r.left - 3) + 'px', top: Math.max(4, r.top - 26) + 'px' });
      }
      function move(ev) {
        if (down) {
          const dx = ev.clientX - down.x, dy = ev.clientY - down.y;
          if (!dragging && Math.hypot(dx, dy) > 4) { dragging = true; show(null); }
          if (dragging) {
            const d = $('drag');
            Object.assign(d.style, { display: 'block', left: Math.min(ev.clientX, down.x) + 'px', top: Math.min(ev.clientY, down.y) + 'px', width: Math.abs(dx) + 'px', height: Math.abs(dy) + 'px' });
          }
          return;
        }
        show(under(ev.clientX, ev.clientY));
      }
      function press(ev) { ev.preventDefault(); ev.stopPropagation(); down = { x: ev.clientX, y: ev.clientY }; dragging = false; }
      function release(ev) {
        if (!marking || !down) return;
        ev.preventDefault(); ev.stopPropagation();
        const start = down; down = null;
        if (dragging) {
          dragging = false; $('drag').style.display = 'none';
          const x = Math.min(ev.clientX, start.x), y = Math.min(ev.clientY, start.y), w = Math.abs(ev.clientX - start.x), h = Math.abs(ev.clientY - start.y);
          pick({ kind: 'area', x, y, w, h });
        } else if (current) {
          pickElement(current);
        }
      }
      function pickElement(el) {
        const r = el.getBoundingClientRect();
        document.querySelectorAll('[data-coral-pick]').forEach(e => e.removeAttribute('data-coral-pick'));
        el.setAttribute('data-coral-pick', '');
        pick({ kind: 'element', x: r.left, y: r.top, w: r.width, h: r.height, tag: el.tagName.toLowerCase(), role: roleOf(el), text: textOf(el), selector: selectorOf(el), source: sourceOf(el) });
      }
      function pick(m) {
        m.sx = window.scrollX; m.sy = window.scrollY; m.vw = window.innerWidth; m.vh = window.innerHeight;
        stop(); post(m);
      }
      function key(ev) {
        if (!marking) return;
        const k = ev.key;
        let next = null;
        if (k === 'Escape') { stop(); post({ kind: 'cancel' }); }
        else if (k === 'Enter' && current) { pickElement(current); }
        else if (k === 'ArrowUp') next = current && current.parentElement;
        else if (k === 'ArrowDown') next = current && current.firstElementChild;
        else if (k === 'ArrowLeft') next = current && current.previousElementSibling;
        else if (k === 'ArrowRight') next = current && current.nextElementSibling;
        else return;
        ev.preventDefault(); ev.stopPropagation();
        if (next && next !== document.documentElement) { show(next); next.scrollIntoView({ block: 'nearest' }); }
      }
      function start() {
        ensure(); marking = true; $('layer').style.display = 'block';
        if (!current) show(document.querySelector('main, [role=main], body > *'));
      }
      function stop() { marking = false; down = null; dragging = false; if (root) { $('layer').style.display = 'none'; $('drag').style.display = 'none'; show(null); } }
      let frame = 0;
      function later() { if (!pins.length || frame) return; frame = requestAnimationFrame(() => { frame = 0; drawPins(); }); }
      function drawPins() {
        if (!root) return;
        const box = $('pins'); box.innerHTML = '';
        if (hidden) return;
        for (const p of pins) {
          const x = p.x - window.scrollX, y = p.y - window.scrollY;
          if (p.state === 'draft') {
            const a = document.createElement('div'); a.className = 'area';
            Object.assign(a.style, { left: (x - 4) + 'px', top: (y - 4) + 'px', width: (p.w + 8) + 'px', height: (p.h + 8) + 'px' });
            box.appendChild(a);
          }
          const b = document.createElement('div'); b.className = 'pin';
          b.textContent = (p.state === 'done' ? '✓ ' : '') + p.n;
          b.style.background = p.state === 'done' ? GREEN : CORAL;
          Object.assign(b.style, { left: (x - 10) + 'px', top: (y - 12) + 'px' });
          box.appendChild(b);
        }
      }
      document.addEventListener('keydown', key, true);
      window.__coralMark = {
        start, stop,
        pins(list) { ensure(); pins = Array.isArray(list) ? list : []; drawPins(); },
        hide(h) { hidden = !!h; if (root) { host.style.visibility = h ? 'hidden' : 'visible'; } drawPins(); },
        unflag() { document.querySelectorAll('[data-coral-pick]').forEach(e => e.removeAttribute('data-coral-pick')); },
        // Debug renders only (`-SamplePreviewMark`): a pick by selector, as a click on that element would be.
        pickFor(sel) { const el = document.querySelector(sel); if (el) { ensure(); pickElement(el); } },
      };
    })();
    """#

    /// Read in the page's own world, where a dev build's React keeps where each element was written (React 18 and
    /// older: `_debugSource`). Only the picked element, flagged by Coral's world a moment before.
    static let reactSource = #"""
    const el = document.querySelector('[data-coral-pick]');
    if (!el) return null;
    for (const k of Object.keys(el)) {
      if (!k.startsWith('__reactFiber$')) continue;
      let f = el[k];
      for (let i = 0; f && i < 8; i++, f = f.return) {
        const s = f._debugSource;
        if (s && typeof s.fileName === 'string') return s.fileName + ':' + s.lineNumber;
      }
    }
    return null;
    """#
}
