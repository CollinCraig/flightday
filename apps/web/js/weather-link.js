/* AccuWeather is an outbound destination only. Weather selection is independent of this outbound action. */
(function () {
  const OW = window.OW;
  OW.weatherLink = {
    url() {
      const lat = OW.config.get('home.lat'), lon = OW.config.get('home.lon');
      const located = typeof lat === 'number' && Number.isFinite(lat) && Math.abs(lat) <= 90 &&
        typeof lon === 'number' && Number.isFinite(lon) && Math.abs(lon) <= 180;
      return 'https://www.accuweather.com/' + (located ? 'en/search-locations?query=' + encodeURIComponent(lat + ',' + lon) : '');
    },
    button(id) {
      if (OW.demo?.active) return '';
      return '<button type="button" class="btn weather-accu" data-focus data-fid="' + OW.esc(id) + '" data-act="weather.accuweather">Open in AccuWeather</button>';
    },
    open() {
      if (OW.demo?.active) return false;
      const url = this.url(), native = window.OmarchyNative;
      try {
        if (native) return typeof native.openAccuWeather === 'function' && native.openAccuWeather(url) === true;
        window.open(url, '_blank', 'noopener,noreferrer');
        return true;
      } catch (_) { return false; }
    },
  };
})();
