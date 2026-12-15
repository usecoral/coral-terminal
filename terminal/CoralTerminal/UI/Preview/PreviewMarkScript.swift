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
      // Edit text on the page (phase 5, Figma LP14): the last element picked, a short guard after a pick so its second
      // click starts editing instead of reaching the page, and the edits drawn over their elements. The page's own
      // DOM only gets its element hidden (visibility) while an edit covers it; the words are typed in Coral's overlay.
      let lastEl = null, guardUntil = 0, nextEdit = 0;
      const edits = new Map();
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
          .edit{position:fixed;outline:2px solid ${CORAL};outline-offset:4px;border-radius:2px;background:transparent;pointer-events:auto;white-space:pre-wrap;overflow:visible;cursor:text;caret-color:${CORAL}}
          .edit:not([contenteditable=plaintext-only]){outline-style:dashed;pointer-events:none}
          .etag{position:fixed;background:${CORAL};color:#fff;font:500 11px -apple-system,system-ui,sans-serif;padding:3px 7px;border-radius:5px;white-space:nowrap;pointer-events:none}
        </style><div id="layer"></div><div id="box"></div><div id="tag"></div><div id="drag"></div><div id="pins"></div><div id="edits"></div>`;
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
        // Only while Mark is on: the short guard after a pick (for a double-click) draws no outline.
        if (!marking) return;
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
      function press(ev) {
        ev.preventDefault(); ev.stopPropagation();
        // The second click of a double-click on what was just picked: edit its text.
        if (!marking) { if (Date.now() < guardUntil && lastEl) { guardUntil = 0; $('layer').style.display = 'none'; edit(lastEl); } return; }
        down = { x: ev.clientX, y: ev.clientY }; dragging = false;
      }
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
        lastEl = el;
        pick({ kind: 'element', x: r.left, y: r.top, w: r.width, h: r.height, tag: el.tagName.toLowerCase(), role: roleOf(el), text: textOf(el), selector: selectorOf(el), source: sourceOf(el) });
      }
      function pick(m) {
        m.sx = window.scrollX; m.sy = window.scrollY; m.vw = window.innerWidth; m.vh = window.innerHeight;
        stop(); post(m);
        // An element's pick keeps the layer a moment: a second click lands on Coral, not on the page's button.
        if (m.kind === 'element' && root) {
          guardUntil = Date.now() + 400; $('layer').style.display = 'block'; $('layer').style.background = 'transparent';
          setTimeout(() => { if (!marking && root) { $('layer').style.display = 'none'; show(null); } if (root) $('layer').style.background = ''; }, 420);
        }
      }
      function texty(el) { return el && el.nodeType === 1 && !/^(INPUT|TEXTAREA|SELECT|IMG|SVG|VIDEO|CANVAS|IFRAME)$/i.test(el.tagName) && (el.innerText || '').trim().length > 0; }
      function place(e) {
        const r = e.el.getBoundingClientRect();
        Object.assign(e.box.style, { left: r.left + 'px', top: r.top + 'px', width: Math.max(r.width, 40) + 'px', minHeight: r.height + 'px' });
        if (e.tag) Object.assign(e.tag.style, { left: Math.max(4, r.left - 4) + 'px', top: Math.max(4, r.top - 30) + 'px' });
      }
      function edit(el) {
        ensure();
        if (!texty(el)) { post({ kind: 'editNone' }); return; }
        for (const e of edits.values()) if (e.el === el) { e.box.contentEditable = 'plaintext-only'; e.box.focus(); return; }
        const cs = getComputedStyle(el), id = ++nextEdit, old = el.innerText;
        const box = document.createElement('div'); box.className = 'edit'; box.contentEditable = 'plaintext-only'; box.spellcheck = false;
        for (const p of ['fontFamily', 'fontSize', 'fontWeight', 'fontStyle', 'lineHeight', 'letterSpacing', 'color', 'textAlign', 'textTransform', 'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft', 'boxSizing'])
          box.style[p] = cs[p];
        const bg = (n) => { for (let e = n; e && e.nodeType === 1; e = e.parentElement) { const c = getComputedStyle(e).backgroundColor; if (c && c !== 'transparent' && !/rgba\(.*, 0\)$/.test(c)) return c; } return '#fff'; };
        box.style.backgroundColor = bg(el);
        box.textContent = old;
        const tag = document.createElement('div'); tag.className = 'etag'; tag.textContent = 'Editing · ↵ done · esc undo';
        $('edits').append(box, tag);
        const e = { id, el, box, tag, old, visibility: el.style.visibility };
        edits.set(id, e); el.style.visibility = 'hidden'; place(e);
        box.addEventListener('keydown', (ev) => {
          ev.stopPropagation();
          if (ev.key === 'Enter' && !ev.shiftKey) { ev.preventDefault(); done(id, true); }
          else if (ev.key === 'Escape') { ev.preventDefault(); done(id, false); }
        }, true);
        box.addEventListener('blur', () => { if (edits.has(id) && box.contentEditable === 'plaintext-only') done(id, true); });
        post({ kind: 'editStart', id });
        box.focus();
        const range = document.createRange(); range.selectNodeContents(box);
        const sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(range);
      }
      function done(id, keep) {
        const e = edits.get(id); if (!e) return;
        const now = e.box.innerText.replace(/\n$/, '');
        if (!keep || now.trim() === e.old.trim()) { unedit(id); post({ kind: 'editCancel', id }); return; }
        e.box.contentEditable = 'false'; e.tag.remove(); e.tag = null;
        post({ kind: 'textEdit', id, old: e.old.slice(0, 2000), new: now.slice(0, 2000) });
      }
      function unedit(id) {
        const e = edits.get(id); if (!e) return;
        e.box.remove(); if (e.tag) e.tag.remove(); e.el.style.visibility = e.visibility; edits.delete(id);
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
      function later() { if ((!pins.length && !edits.size) || frame) return; frame = requestAnimationFrame(() => { frame = 0; drawPins(); for (const e of edits.values()) place(e); }); }
      function drawPins() {
        if (!root) return;
        const box = $('pins'); box.innerHTML = '';
        if (hidden) return;
        for (const p of pins) {
          let x = p.x - window.scrollX, y = p.y - window.scrollY;
          // An element's pin follows it; once sent, a pin whose element is gone goes too.
          if (p.sel) {
            let el = null; try { el = document.querySelector(p.sel); } catch (e) {}
            if (el) { const r = el.getBoundingClientRect(); x = r.left; y = r.top; }
            else if (p.state !== 'draft') continue;
          }
          if (p.state === 'draft') {
            const a = document.createElement('div'); a.className = 'area';
            Object.assign(a.style, { left: (x - 4) + 'px', top: (y - 4) + 'px', width: (p.w + 8) + 'px', height: (p.h + 8) + 'px' });
            box.appendChild(a);
          }
          const b = document.createElement('div'); b.className = 'pin';
          b.textContent = (p.state === 'done' ? '✓ ' : '') + p.n;
          // A draft's pin opens its ask again (after Mark more, or once it was closed).
          if (p.state === 'draft') {
            Object.assign(b.style, { pointerEvents: 'auto', cursor: 'pointer' });
            b.title = 'Open mark ' + p.n;
            const n = p.n;
            b.addEventListener('mousedown', ev => { ev.preventDefault(); ev.stopPropagation(); }, true);
            b.addEventListener('click', ev => { ev.preventDefault(); ev.stopPropagation(); stop(); post({ kind: 'pin', n }); }, true);
          }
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
        edit() { if (lastEl) edit(lastEl); else post({ kind: 'editNone' }); },
        unedit(id) { unedit(id); },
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
