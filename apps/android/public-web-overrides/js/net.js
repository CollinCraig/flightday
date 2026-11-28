/* Network helper. Inside the Android app every remote request goes through the
 * native same-origin proxy (/net/json, /net/img): disk cache with TTL, stale
 * copies when offline or rate-limited, and images downscaled before decode.
 * In a plain browser it falls back to direct fetch + a small in-page cache. */
(function () {
  'use strict';
  const OW = window.OW;
  const native = !OW.demo?.active && location.hostname === 'appassets.androidplatform.net';
  const mem = new Map(), failures = new Map(), pending = new Map(), logged = new Set();
  // Public diagnostics omit queries, credentials and fragments. One line per endpoint per page.
  const endpoint = url => { try { const u = new URL(url, location.href); return u.origin + u.pathname; } catch (_) { return 'feed'; } };
  const fallback = (hit, now, error) => { if (hit) return {data:hit.d, stale:true, ageSec:(now-hit.t)/1000}; throw error; };

  function lsGet(key) { try { return JSON.parse(localStorage.getItem(key)); } catch (e) { return null; } }
  function lsSet(key, v) { try { localStorage.setItem(key, JSON.stringify(v)); } catch (e) { /* quota */ } }

  OW.net = {
    native,

    /** Returns {data, stale, ageSec}. Throws when there is neither a response nor a cached copy. */
    async json(url, ttlSec) {
      ttlSec = ttlSec || 900;
      if (native) {
        const r = await fetch('/net/json?ttl=' + ttlSec + '&u=' + encodeURIComponent(url), { cache: 'no-store' });
        if (!r.ok) throw new Error('feed ' + r.status);
        const data = await r.json();
        return { data, stale: r.headers.get('X-OW-Cache') === 'stale', ageSec: +(r.headers.get('X-OW-Age') || 0) };
      }
      const key = 'ow.net.' + OW.hash(url);
      const hit = mem.get(key) || lsGet(key);
      const now = Date.now();
      if (hit && now - hit.t < ttlSec * 1000) return { data: hit.d, stale: false, ageSec: (now - hit.t) / 1000 };
      const route = endpoint(url), failed = failures.get(route) || lsGet('ow.net.failure.' + route);
      if (failed) failed.error = new Error('feed unavailable');
      if (failed && now < failed.until) return fallback(hit, now, failed.error);
      if (pending.has(key)) return pending.get(key);
      const task = (async () => {
        const ctl = new AbortController();
        let timer, retryAfter = 0;
        try {
          // Race as well as abort: even a stalled response body has a finite deadline.
          const expired = new Promise((_, reject) => { timer = setTimeout(() => { ctl.abort(); reject(new Error('feed timeout')); }, 15000); });
          const data = await Promise.race([(async () => {
            const r = await fetch(url, { signal: ctl.signal });
            if (!r.ok) {
              const value = r.headers?.get('Retry-After');
              retryAfter = value ? Math.max(0, /^\d+(?:\.\d+)?$/.test(value) ? Number(value)*1000 : Date.parse(value)-Date.now()) : 0;
              throw new Error('feed ' + r.status);
            }
            return r.json();
          })(), expired]);
          failures.delete(route);
          try { localStorage.removeItem('ow.net.failure.' + route); } catch (_) {}
          const rec = { t: Date.now(), d: data };
          mem.set(key, rec);
          lsSet(key, rec);
          return { data, stale: false, ageSec: 0 };
        } catch (error) {
          const attempts = (failed?.attempts || 0) + 1;
          failures.set(route, {attempts, error, until:Date.now()+Math.max(Number.isFinite(retryAfter)?retryAfter:0, Math.min(1800000, 60000*2**Math.min(attempts-1,5)))});
          lsSet('ow.net.failure.' + route, {...failures.get(route), error:undefined});
          if (!logged.has(route)) { logged.add(route); console.info('Feed unavailable: ' + route); }
          return fallback(hit, Date.now(), error);
        } finally { clearTimeout(timer); }
      })();
      pending.set(key, task);
      try { return await task; } finally { pending.delete(key); }
    },

    /** URL for a remote image, w pixels wide (cached + downscaled natively). */
    img(url, w) {
      if (!url) return '';
      if (/^(data:|blob:|img\/|\.\/|\/)/.test(url)) return url;
      return native ? '/net/img?w=' + (w || 1920) + '&u=' + encodeURIComponent(url) : url;
    },

    /** Loads an image element. Resolves with the element, rejects on error/timeout. */
    load(src, timeoutMs) {
      return new Promise((resolve, reject) => {
        const im = new Image();
        // Display-only images do not require CORS permission.
        const timer = setTimeout(() => { im.src = ''; reject(new Error('image timeout')); }, timeoutMs || 45000);
        im.onload = () => { clearTimeout(timer); resolve(im); };
        im.onerror = () => { clearTimeout(timer); reject(new Error('image failed')); };
        im.decoding = 'async';
        im.src = src;
      });
    },
  };
})();
