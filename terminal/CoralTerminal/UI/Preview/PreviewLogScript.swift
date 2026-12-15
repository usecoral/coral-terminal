import Foundation
import WebKit

/// The Network and Console drawer's half inside the page (T5.21 phase 3, Figma S3). Two scripts:
///
/// - `capture` runs in the page's own world from the start, since only there can it wrap `fetch`, XHR and `console`.
///   It takes Authorization, Cookie and other secret headers out before anything leaves the page, cuts every field
///   short, sends at most `rate` entries a second, and hands each entry on as a DOM event with a string detail.
/// - `relay` runs in Coral's world: it hears those events, batches them and posts them to Coral's handler, which the
///   page can't reach. The page can still fire the event itself, so everything that arrives is the page's own,
///   untrusted text (`PreviewLogParse`).
enum PreviewLogScript {
    /// The message handler's name, in Coral's world only.
    static let handler = "coralLog"
    /// One entry's JSON at most (the capture keeps under 15 000 characters), a batch's entries, and what Coral's side
    /// passes on a second in all: a page firing the event itself can't keep Coral's main thread parsing.
    static let entryMax = 64 * 1024
    static let relayCharsMax = 16_000
    static let secondCharsMax = 400_000
    static let batchMax = 300
    static let rate = 200

    static func capture(event: String) -> String {
        captureSource.replacingOccurrences(of: "__EVENT__", with: event)
    }

    static func relay(event: String) -> String {
        relaySource
            .replacingOccurrences(of: "__EVENT__", with: event)
            .replacingOccurrences(of: "__RELAY_CHARS__", with: String(relayCharsMax))
            .replacingOccurrences(of: "__SECOND_CHARS__", with: String(secondCharsMax))
            .replacingOccurrences(of: "__BATCH_MAX__", with: String(batchMax))
            .replacingOccurrences(of: "__RATE__", with: String(rate))
    }

    private static let relaySource = #"""
    (() => {
      if (window.__coralLogRelay) return;
      window.__coralLogRelay = true;
      let queue = [], timer = null, second = 0, count = 0, chars = 0;
      const flush = () => {
        timer = null;
        const list = queue; queue = [];
        if (list.length) { try { window.webkit.messageHandlers.coralLog.postMessage(list); } catch (e) {} }
      };
      document.addEventListener('__EVENT__', (e) => {
        const d = e.detail;
        if (typeof d !== 'string' || d.length > __RELAY_CHARS__) return;
        // The page can fire this event itself, past the capture's own limit: Coral's side keeps one too.
        const t = Date.now();
        if (t - second > 1000) { second = t; count = 0; chars = 0; }
        if (++count > __RATE__ || (chars += d.length) > __SECOND_CHARS__) return;
        if (queue.length < __BATCH_MAX__) queue.push(d);
        if (!timer) timer = setTimeout(flush, 250);
      }, true);
    })();
    """#

    private static let captureSource = #"""
    (() => {
      const EV = '__EVENT__';
      const W = window, D = document, P = performance;
      const Ev = W.CustomEvent, dispatch = D.dispatchEvent.bind(D), stringify = JSON.stringify, now = P.now.bind(P);
      const SECRET = /^(authorization|proxy-authorization|cookie|set-cookie|x-api-key|api-key|apikey|x-auth-token|x-access-token|x-csrf-token|x-xsrf-token|x-amz-security-token)$|token|secret|session|-key$/i;
      let windowStart = 0, sent = 0, busy = false;
      const cut = (s, n) => { s = s == null ? '' : String(s); return s.length > n ? s.slice(0, n) + '…' : s; };
      const send = (o) => {
        const t = now();
        if (t - windowStart > 1000) { windowStart = t; sent = 0; }
        if (++sent > __RATE__) return;
        try {
          // Never cut the JSON itself: a big entry gives up its longest texts first, and only then is it dropped.
          let s = stringify(o);
          if (s.length > 15000) { o.res = cut(o.res, 800); o.body = cut(o.body, 400); o.stack = cut(o.stack, 800); o.text = cut(o.text, 800); s = stringify(o); }
          if (s.length <= 15000) dispatch(new Ev(EV, { detail: s }));
        } catch (e) {}
      };
      const absolute = (u) => { try { return new URL(String(u), location.href).href; } catch (e) { return cut(u, 2000); } };
      const headersOf = (h) => {
        const out = [], removed = [];
        try {
          const add = (k, v) => { if (SECRET.test(k)) removed.push(String(k).toLowerCase()); else if (out.length < 30) out.push([cut(k, 60), cut(v, 300)]); };
          if (h instanceof Headers) h.forEach((v, k) => add(k, v));
          else if (Array.isArray(h)) h.forEach((p) => add(p[0], p[1]));
          else if (h) Object.keys(h).forEach((k) => add(k, h[k]));
        } catch (e) {}
        return { out, removed };
      };
      // A text body as text; anything else (FormData, a Blob) by its kind only, in bodyKind.
      const kindOf = (b) => (b == null || typeof b === 'string' || b instanceof URLSearchParams) ? '' : cut((b.constructor && b.constructor.name) || 'body', 40);
      const bodyOf = (b) => {
        if (b == null) return '';
        if (typeof b === 'string') return cut(b, 2000);
        if (b instanceof URLSearchParams) return cut(b.toString(), 2000);
        return null;
      };

      // fetch
      const ofetch = W.fetch;
      if (ofetch) {
        W.fetch = function (input, init) {
          const start = now();
          let method = 'GET', url = '', h = { out: [], removed: [] }, body = '', bodyKind = '';
          try {
            const req = input instanceof Request ? input : null;
            method = String((init && init.method) || (req && req.method) || 'GET').toUpperCase();
            url = absolute(req ? req.url : input);
            h = headersOf((init && init.headers) || (req && req.headers));
            body = bodyOf(init && init.body);
            bodyKind = kindOf(init && init.body);
          } catch (e) {}
          const p = ofetch.apply(this, arguments);
          try {
            p.then((res) => {
              const e = { t: 'net', kind: 'fetch', method, url, status: res.status, ms: now() - start, req: h.out, removed: h.removed, body, bodyKind, type: cut(res.headers.get('content-type'), 100) };
              if (res.status >= 400) {
                res.clone().text().then((text) => { e.res = cut(text, 4000); send(e); }, () => send(e));
              } else send(e);
            }, (err) => {
              send({ t: 'net', kind: 'fetch', method, url, status: 0, ms: now() - start, error: cut((err && err.message) || 'Failed', 300), req: h.out, removed: h.removed, body, bodyKind });
            });
          } catch (e) {}
          return p;
        };
      }

      // XMLHttpRequest
      const X = W.XMLHttpRequest && W.XMLHttpRequest.prototype;
      if (X) {
        const open = X.open, setHeader = X.setRequestHeader, xsend = X.send, meta = new WeakMap(), heard = new WeakSet();
        X.open = function (m, u) {
          try { meta.set(this, { method: String(m || 'GET').toUpperCase(), url: absolute(u), req: [], removed: [] }); } catch (e) {}
          return open.apply(this, arguments);
        };
        X.setRequestHeader = function (k, v) {
          try {
            const m = meta.get(this);
            if (m) { if (SECRET.test(k)) m.removed.push(String(k).toLowerCase()); else if (m.req.length < 30) m.req.push([cut(k, 60), cut(v, 300)]); }
          } catch (e) {}
          return setHeader.apply(this, arguments);
        };
        X.send = function (b) {
          try {
            const m = meta.get(this);
            if (m) {
              m.body = bodyOf(b);
              m.bodyKind = kindOf(b);
              m.start = now();
              // One listener per XHR, reading the request it is on now: a reused XHR reports each request once.
              if (!heard.has(this)) { heard.add(this); this.addEventListener('loadend', () => {
                const m = meta.get(this);
                if (!m || m.done) return;
                m.done = true;
                const e = { t: 'net', kind: 'xhr', method: m.method, url: m.url, status: this.status, ms: now() - m.start, req: m.req, removed: m.removed, body: m.body, bodyKind: m.bodyKind };
                try { e.type = cut(this.getResponseHeader('content-type'), 100); } catch (x) {}
                if (this.status === 0) e.error = 'No answer';
                if (this.status >= 400 && (this.responseType === '' || this.responseType === 'text')) { try { e.res = cut(this.responseText, 4000); } catch (x) {} }
                send(e);
              }); }
            }
          } catch (e) {}
          return xsend.apply(this, arguments);
        };
      }

      // Files the page loaded, and the page itself.
      try {
        new PerformanceObserver((list) => {
          for (const r of list.getEntries()) {
            if (r.initiatorType === 'fetch' || r.initiatorType === 'xmlhttprequest' || r.initiatorType === 'beacon') continue;
            const status = r.responseStatus;
            send({ t: 'net', kind: r.entryType === 'navigation' ? 'document' : cut(r.initiatorType, 16), method: 'GET', url: cut(r.name, 2000), status: status || undefined, ms: r.duration });
          }
        }).observe({ entryTypes: ['navigation', 'resource'] });
      } catch (e) {}

      // console
      const fmt = (v, depth) => {
        if (typeof v === 'string') return v;
        if (v instanceof Error) return (v.name || 'Error') + ': ' + v.message;
        if (v === null || typeof v !== 'object') return String(v);
        if (depth > 1) return Array.isArray(v) ? '[…]' : '{…}';
        try {
          if (Array.isArray(v)) return '[' + v.slice(0, 20).map((x) => fmt(x, depth + 1)).join(', ') + (v.length > 20 ? ', …' : '') + ']';
          if (v instanceof Node) return '<' + (v.nodeName || 'node').toLowerCase() + '>';
          const keys = Object.keys(v);
          // Own data properties only: a getter is the page's code, and reading the log must never run it.
          const shown = (k) => { const d = Object.getOwnPropertyDescriptor(v, k); return d && 'value' in d ? fmt(d.value, depth + 1) : '(getter)'; };
          return '{' + keys.slice(0, 20).map((k) => k + ': ' + shown(k)).join(', ') + (keys.length > 20 ? ', …' : '') + '}';
        } catch (e) { return '{…}'; }
      };
      const whereFrom = (stack) => {
        const lines = String(stack || '').split('\n');
        for (const l of lines) { const m = l.match(/(https?:\/\/[^\s)]+):(\d+):(\d+)/); if (m) return m[1].replace(location.origin, '') + ':' + m[2] + ':' + m[3]; }
        return '';
      };
      const C = W.console;
      for (const level of ['error', 'warn', 'log', 'info', 'debug']) {
        const o = C[level];
        if (typeof o !== 'function') continue;
        C[level] = function (...a) {
          if (!busy) {
            busy = true;
            try {
              const err = a.find((x) => x instanceof Error);
              const e = { t: 'con', level, text: cut(a.map((x) => fmt(x, 0)).join(' '), 2000) };
              if (err) { e.stack = cut(err.stack, 3000); e.at = whereFrom(err.stack); }
              else if (level === 'error' || level === 'warn') e.at = whereFrom(new Error().stack.split('\n').slice(2).join('\n'));
              send(e);
            } catch (x) {}
            busy = false;
          }
          return o.apply(this, a);
        };
      }
      W.addEventListener('error', (ev) => {
        if (!(ev instanceof ErrorEvent)) return;
        const at = ev.filename ? String(ev.filename).replace(location.origin, '') + ':' + ev.lineno + ':' + ev.colno : '';
        send({ t: 'con', level: 'error', text: cut('Uncaught ' + (ev.message || 'error'), 2000), at, stack: cut(ev.error && ev.error.stack, 3000) });
      }, true);
      W.addEventListener('unhandledrejection', (ev) => {
        const r = ev.reason;
        send({ t: 'con', level: 'error', text: cut('Unhandled rejection: ' + fmt(r, 0), 2000), stack: cut(r && r.stack, 3000), at: whereFrom(r && r.stack) });
      });
    })();
    """#.replacingOccurrences(of: "__RATE__", with: String(rate))
}
