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
  function failure(route) {
    const memory = failures.get(route), disk = lsGet('ow.net.failure.' + route);
    return disk && (!memory || disk.until > memory.until) ? disk : memory || disk;
  }

  OW.net = {
    native,

    /** Returns {data, stale, ageSec}. Throws when there is neither a response nor a cached copy. */
    async json(url, ttlSec) {
      ttlSec = ttlSec || 900;const host=new URL(url,location.href).hostname;if(new URL(url,location.href).origin===location.origin&&new URL(url,location.href).pathname==='/feeds/launches'||['ll.thespacedevs.com','lldev.thespacedevs.com'].includes(host))ttlSec=Math.max(ttlSec,3600);else if(new URL(url,location.href).origin===location.origin&&new URL(url,location.href).pathname==='/feeds/weather-alerts'||['api.spaceflightnewsapi.net','api.open-meteo.com','api.weather.gov'].includes(host))ttlSec=Math.max(ttlSec,900);
      if (native) {
        const r = await fetch('/net/json?ttl=' + ttlSec + '&u=' + encodeURIComponent(url), { cache: 'no-store' });
        if (!r.ok) throw new Error('feed ' + r.status);
        const data = await r.json();
        return { data, stale: r.headers.get('X-OW-Cache') === 'stale', ageSec: +(r.headers.get('X-OW-Age') || 0) };
      }
      const hostedURL = new URL(url, location.href);
      const hostedLaunch = hostedURL.origin === location.origin && hostedURL.pathname === '/feeds/launches';
      const hostedAlerts = hostedURL.origin === location.origin && hostedURL.pathname === '/feeds/weather-alerts';
      const key = 'ow.net.' + OW.hash(url);
      const memory = mem.get(key), disk = lsGet(key);
      // Another tab may have refreshed the persisted list since this tab loaded.
      const hit = disk && (!memory || (hostedLaunch ? (disk.c || disk.t) > (memory.c || memory.t) : disk.t > memory.t)) ? disk : memory || disk;
      const now = Date.now();
      if (hit && now - (hit.c || hit.t) < ttlSec * 1000) return { data: hit.d, stale: !!hit.s || (hostedLaunch && now - hit.t >= 3600000), ageSec: (now - hit.t) / 1000 };
      const u = new URL(url, location.href), ll = /^(ll|lldev)\.thespacedevs\.com$/.test(u.hostname);
      const route = endpoint(url), quotaKey = ll ? u.origin : null;
      // Launch Library's anonymous quota covers every endpoint on this origin.
      const quota = quotaKey && failure(quotaKey);
      const failed = quota && now < quota.until ? quota : failure(route);
      if (failed) failed.error = new Error('feed unavailable');
      if (failed && now < failed.until) return fallback(hit, now, failed.error);
      if (pending.has(key)) return pending.get(key);
      const task = (async () => {
        const ctl = new AbortController();
        let timer, retryAfter = 0, status, feedAt = 0, feedStale = false;
        try {
          // Race as well as abort: even a stalled response body has a finite deadline.
          const expired = new Promise((_, reject) => { timer = setTimeout(() => { ctl.abort(); reject(new Error('feed timeout')); }, 15000); });
          const data = await Promise.race([(async () => {
            const r = await fetch(url, { signal: ctl.signal });
            if (!r.ok) {
              status = r.status;
              const value = r.headers?.get('Retry-After');
              retryAfter = value ? Math.max(0, /^\d+(?:\.\d+)?$/.test(value) ? Number(value)*1000 : Date.parse(value)-Date.now()) : 0;
              if (ll && status === 429 && !(retryAfter > 0)) {
                // LL sends Retry-After without Access-Control-Expose-Headers. Its
                // CORS-readable DRF body carries the same wait; never log the body.
                retryAfter = 3600000;
                try {
                  const body = await r.json(), wait = /Expected available in (\d+(?:\.\d+)?) seconds/i.exec(body?.detail || '');
                  if (wait && Number.isFinite(+wait[1]) && +wait[1] > 0) retryAfter = Math.ceil(+wait[1] * 1000);
                } catch (_) {}
              }
              throw new Error('feed ' + r.status);
            }
            const body = await r.json();
            if (hostedLaunch) {
              feedAt = Date.parse(r.headers.get('X-Feed-Fetched-At'));
              if (!body || !Array.isArray(body.results) || !Number.isFinite(feedAt) || feedAt <= 0 || feedAt > Date.now() + 60000) throw new Error('Launch snapshot unavailable');
              feedAt = Math.min(feedAt, Date.now());
              feedStale = ['1', 'true'].includes(r.headers.get('X-Feed-Stale'));
            }
            if (hostedAlerts && (!body || !Array.isArray(body.features))) throw new Error('Weather alerts unavailable');
            return body;
          })(), expired]);
          failures.delete(route);
          try { localStorage.removeItem('ow.net.failure.' + route); } catch (_) {}
          const rec = { t: hostedLaunch ? feedAt : Date.now(), c: Date.now(), s: feedStale, d: data };
          mem.set(key, rec);
          lsSet(key, rec);
          return { data, stale: feedStale || (hostedLaunch && Date.now() - rec.t >= 3600000), ageSec: (Date.now() - rec.t) / 1000 };
        } catch (error) {
          const attempts = (failed?.attempts || 0) + 1;
          failures.set(route, {attempts, error, until:Date.now()+Math.max(Number.isFinite(retryAfter)?retryAfter:0, Math.min(1800000, 60000*2**Math.min(attempts-1,5)))});
          lsSet('ow.net.failure.' + route, {...failures.get(route), error:undefined});
          if (quotaKey && status === 429) {
            failures.set(quotaKey, failures.get(route));
            lsSet('ow.net.failure.' + quotaKey, {...failures.get(route), error:undefined});
          }
          if (!logged.has(route)) { logged.add(route); console.info('Feed unavailable: ' + route); }
          return fallback(hit, Date.now(), error);
        } finally { clearTimeout(timer); }
      })();
      pending.set(key, task);
      try { return await task; } finally { pending.delete(key); }
    },

    /** URL for a remote image, w pixels wide (cached + downscaled natively). */
    img(url, w) {
      if (!url) return '';try{const u=new URL(url,location.href);if(u.origin!==location.origin&&!["https://images-assets.nasa.gov","https://apod.nasa.gov","https://science.nasa.gov","https://assets.science.nasa.gov"].includes(u.origin)&&!['data:','blob:'].includes(u.protocol))return '';}catch{return '';}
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
