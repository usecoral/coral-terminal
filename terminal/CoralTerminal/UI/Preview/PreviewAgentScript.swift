import Foundation

/// The agent's hands in the preview (T5.21, Figma LP12), in Coral's own content world like Mark's script: the page's
/// scripts can't see it or call it. `look` lists the page as short lines with ids; `click`, `type` and `scroll` act
/// by those ids inside the page (DOM events, never real mouse or keys on the Mac), and ring what they touched with the
/// agent's name for a moment. Every word from the page is cut to one short line.
enum PreviewAgentScript {
    static let source = #"""
    (() => {
      if (window.__coralAgent) return;
      const CORAL = '#FF6B5C';
      const byId = new Map(), ids = new WeakMap();
      let next = 0, host = null, root = null;
      const clip = (s, n) => { s = String(s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
      const q = (s) => '"' + clip(s, 80).replace(/"/g, "'") + '"';
      function idOf(el) { let id = ids.get(el); if (!id) { id = 'e' + (++next); ids.set(el, id); byId.set(id, new WeakRef(el)); } return id; }
      function find(ref) { const r = byId.get(ref); const el = r && r.deref(); return el && el.isConnected ? el : null; }
      function shown(el) {
        if (el.checkVisibility && !el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
        const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0;
      }
      // Only the words a person sees: text in a hidden popover or menu inside the element never joins its name.
      function seen(el) {
        let out = '';
        const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        for (let n = walk.nextNode(); n; n = walk.nextNode()) {
          const p = n.parentElement;
          if (p && p !== el && p.checkVisibility && !p.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) continue;
          out += n.nodeValue + ' ';
          if (out.length > 400) break;
        }
        return out;
      }
      function label(el) {
        const by = el.getAttribute('aria-labelledby');
        if (by) { const t = by.split(/\s+/).map(i => document.getElementById(i)).filter(Boolean).map(e => seen(e)).join(' '); if (t.trim()) return t; }
        if (el.getAttribute('aria-label')) return el.getAttribute('aria-label');
        if (el.labels && el.labels.length) return seen(el.labels[0]);
        return seen(el).trim() || el.value || el.placeholder || el.alt || el.title || el.name || '';
      }
      // Reads wait until the page stops changing (a hot reload landing), 300 ms quiet, at most 1.5 s.
      function quiet() {
        return new Promise(done => {
          let timer = setTimeout(finish, 300);
          const stop = setTimeout(finish, 1500);
          const watch = new MutationObserver(() => { clearTimeout(timer); timer = setTimeout(finish, 300); });
          watch.observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true });
          function finish() { watch.disconnect(); clearTimeout(timer); clearTimeout(stop); done(); }
        });
      }
      function kind(el) {
        const t = el.tagName.toLowerCase(), r = el.getAttribute('role');
        if (/^h[1-6]$/.test(t)) return t;
        if (t === 'a' && el.hasAttribute('href')) return 'link';
        if (t === 'button' || r === 'button') return 'button';
        if (t === 'select') return 'menu';
        if (t === 'textarea' || el.isContentEditable && el === el.closest('[contenteditable]')) return 'field';
        if (t === 'input') {
          const ty = (el.type || 'text').toLowerCase();
          if (ty === 'hidden') return null;
          if (ty === 'checkbox' || ty === 'radio') return ty;
          if (ty === 'submit' || ty === 'button' || ty === 'reset') return 'button';
          return 'field';
        }
        if (r && /^(link|tab|checkbox|radio|switch|menuitem|option|combobox|textbox|searchbox)$/.test(r)) return r === 'textbox' || r === 'searchbox' ? 'field' : r;
        if (t === 'img' && el.alt) return 'image';
        if ((t === 'p' || t === 'li' || t === 'label' || t === 'td' || t === 'th' || t === 'dt' || t === 'dd' || t === 'figcaption') && clip(el.innerText, 2)) return 'text';
        return null;
      }
      function line(el, k) {
        const id = idOf(el);
        let s = id + ' ' + k + ' ' + q(label(el));
        if (k === 'field') {
          const v = el.isContentEditable ? el.innerText : el.value;
          const ty = el.type && el.type !== 'text' ? ' ' + el.type : '';
          s += ty === ' password' ? ' (password)' : ' = ' + q(v) + ty;
        }
        if (k === 'checkbox' || k === 'radio' || k === 'switch') s += el.checked || el.getAttribute('aria-checked') === 'true' ? ' [x]' : ' [ ]';
        if (k === 'link') { try { const u = new URL(el.href, location.href); s += ' → ' + clip(u.origin === location.origin ? u.pathname + u.search : u.href, 80); } catch (e) {} }
        if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' (off)';
        return s;
      }
      // The word on the cursor: what the agent does now (Reading, Clicking, Typing, Scrolling, Opening a page).
      function tell(word) { present(); const l = root.getElementById('lbl'); if (l) l.textContent = clip(word, 24); return 'ok'; }
      async function look(from, max) {
        tell('Reading');
        await quiet();
        const out = [];
        let skipping = !!from, more = 0, last = null;
        const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_ELEMENT);
        for (let el = walker.currentNode; el; el = walker.nextNode()) {
          if (el.nodeType !== 1) continue;
          const k = kind(el);
          if (!k || !shown(el)) continue;
          // Text inside something already listed (a button's label) says nothing new.
          if (k === 'text' && el.closest('a,button,[role=button],label')) continue;
          const id = idOf(el);
          if (skipping) { if (id === from) skipping = false; continue; }
          if (out.length >= max) { more++; continue; }
          out.push(line(el, k)); last = id;
        }
        const top = 'page ' + clip(location.host + location.pathname + location.search, 120) + ' · ' + q(document.title) + ' · '
          + innerWidth + '×' + innerHeight + ' · scrolled ' + Math.round(scrollY) + ' of ' + Math.round(document.documentElement.scrollHeight);
        if (more) out.push('more: ' + more + ' (look from ' + last + ')');
        if (!out.length) out.push(from ? 'nothing after ' + from : 'nothing listed on this page');
        return [top].concat(out);
      }
      function ensure() {
        if (host && host.isConnected) return;
        host = document.createElement('div');
        host.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483647;';
        root = host.attachShadow({ mode: 'closed' });
        root.innerHTML = `<style>
          .ring{position:fixed;border:2px solid ${CORAL};background:rgba(255,107,92,.08);border-radius:8px;transition:opacity .3s}
          .who{position:fixed;background:${CORAL};color:#fff;font:600 11px -apple-system,system-ui,sans-serif;padding:2px 7px;border-radius:5px;white-space:nowrap}
          #cursor{position:fixed;left:0;top:0;opacity:0;transition:transform .38s cubic-bezier(.3,.7,.2,1),opacity .25s}
          #cursor svg{display:block;width:22px;height:26px;filter:drop-shadow(0 2px 3px rgba(0,0,0,.35))}
          #lbl{position:absolute;left:16px;top:24px;background:${CORAL};color:#fff;font:600 12px -apple-system,system-ui,sans-serif;padding:3px 9px;border-radius:8px;white-space:nowrap;box-shadow:0 2px 8px rgba(0,0,0,.18)}
          #lbl:empty{display:none}
          #cursor.flip #lbl{left:auto;right:4px}
        </style><div id="cursor"><svg viewBox="0 0 22 26"><path d="M2 2 L2 21 L7 16.5 L10.5 24 L14 22.5 L10.5 15 L17 15 Z" fill="${CORAL}" stroke="white" stroke-width="2" stroke-linejoin="round"/></svg><span id="lbl"></span></div>`;
        (document.documentElement || document.body).appendChild(host);
      }
      // A brief ring on what it acts on; no name tag (the pill names the agent), so nothing on the page is covered.
      function flash(el, who, quiet) {
        ensure();
        const r = el.getBoundingClientRect();
        const ring = document.createElement('div'); ring.className = 'ring';
        Object.assign(ring.style, { left: (r.left - 5) + 'px', top: (r.top - 5) + 'px', width: (r.width + 10) + 'px', height: (r.height + 10) + 'px' });
        root.append(ring);
        if (!quiet) ring.animate([{ transform: 'scale(1.06)', opacity: .4 }, { transform: 'scale(1)', opacity: 1 }], { duration: 220, easing: 'ease-out' });
        setTimeout(() => { ring.style.opacity = '0'; }, 1100);
        setTimeout(() => { ring.remove(); }, 1500);
      }
      // The agent's cursor glides to what it acts on (quiet: it jumps), so the person sees where it works.
      let cursorAt = null;
      function glide(el, quiet) {
        ensure();
        const c = root.getElementById('cursor'), r = el.getBoundingClientRect();
        const x = Math.round(r.left + Math.min(r.width * 0.6, r.width - 4)), y = Math.round(r.top + r.height * 0.55);
        c.classList.toggle('flip', x > innerWidth - 170);
        if (!cursorAt || quiet) { c.style.transition = 'opacity .25s'; c.style.transform = `translate(${x}px,${y}px)`; void c.offsetWidth; c.style.transition = ''; }
        c.style.opacity = '1';
        const far = !cursorAt || Math.hypot(x - cursorAt.x, y - cursorAt.y) > 2;
        c.style.transform = `translate(${x}px,${y}px)`;
        cursorAt = { x, y };
        return new Promise(done => setTimeout(done, quiet || !far ? 30 : 420));
      }
      // From the agent's first action the cursor shows, in the page's middle until it acts on something.
      function present() {
        ensure();
        if (cursorAt) return;
        const c = root.getElementById('cursor'), x = Math.round(innerWidth / 2), y = Math.round(innerHeight / 2);
        c.style.transition = 'opacity .25s'; c.style.transform = `translate(${x}px,${y}px)`; void c.offsetWidth; c.style.transition = '';
        c.style.opacity = '1'; cursorAt = { x, y };
      }
      const settled = () => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
      function rest() { if (root) { const c = root.getElementById('cursor'); if (c) c.style.opacity = '0'; } cursorAt = null; }
      function target(ref, text) {
        if (ref) return find(ref);
        const want = clip(text, 200).toLowerCase();
        const all = [...document.querySelectorAll('a,button,input,select,textarea,summary,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[onclick]')].filter(shown);
        return all.find(e => clip(label(e), 200).toLowerCase() === want) || all.find(e => clip(label(e), 200).toLowerCase().includes(want)) || null;
      }
      function say(el) { const k = kind(el) || el.tagName.toLowerCase(); return idOf(el) + ' ' + k + ' ' + q(label(el)); }
      async function click(ref, text, who, quiet) {
        const el = target(ref, text);
        if (!el) return ref ? 'no ' + ref + ' on the page now; look again' : 'nothing on the page says ' + q(text);
        tell('Clicking');
        el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
        await settled();
        await glide(el, quiet);
        flash(el, who, quiet);
        const opts = { bubbles: true, cancelable: true, composed: true, view: window };
        el.dispatchEvent(new PointerEvent('pointerdown', opts)); el.dispatchEvent(new MouseEvent('mousedown', opts));
        el.dispatchEvent(new PointerEvent('pointerup', opts)); el.dispatchEvent(new MouseEvent('mouseup', opts));
        if (el.focus) el.focus({ preventScroll: true });
        el.click();
        return 'clicked ' + say(el);
      }
      async function type(ref, text, enter, who, quiet) {
        const el = find(ref);
        if (!el) return 'no ' + ref + ' on the page now; look again';
        tell('Typing');
        el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
        await settled();
        await glide(el, quiet);
        flash(el, who, quiet);
        el.focus({ preventScroll: true });
        if (el.isContentEditable) {
          document.getSelection().selectAllChildren(el);
          document.execCommand('insertText', false, text);
        } else if ('value' in el) {
          const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
          const set = Object.getOwnPropertyDescriptor(proto, 'value').set;
          set.call(el, text);
          el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        } else {
          return ref + ' takes no typing';
        }
        if (enter) {
          const k = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
          const go = el.dispatchEvent(new KeyboardEvent('keydown', k));
          el.dispatchEvent(new KeyboardEvent('keypress', k)); el.dispatchEvent(new KeyboardEvent('keyup', k));
          if (go && el.form && el.tagName !== 'TEXTAREA') { try { el.form.requestSubmit(); } catch (e) { el.form.submit(); } }
        }
        return 'typed into ' + say(el) + (enter ? ', then Return' : '');
      }
      // Instant, whatever the page's own scroll-behavior, so the position read after is where it landed.
      async function scroll(ref, by, quiet) {
        tell('Scrolling');
        if (ref) {
          const el = find(ref); if (!el) return 'no ' + ref + ' on the page now; look again';
          el.scrollIntoView({ block: 'center', behavior: 'instant' });
          await settled();
          await glide(el, quiet);
        } else {
          window.scrollBy({ top: by, behavior: 'instant' });
          await settled();
        }
        return 'scrolled ' + Math.round(scrollY) + ' of ' + Math.round(document.documentElement.scrollHeight);
      }
      window.__coralAgent = { look, click, type, scroll, rest, tell };
    })();
    """#
}
