{{flutter_js}}
{{flutter_build_config}}

// Which browsers may run the faster WebAssembly build. Flutter allows only
// Chromium by default. Safari and Firefox are allowed too, but only from the
// versions Flutter supports wasm on (Safari 26.2, Firefox 147): older ones
// can pass the loader's feature check and then not work, with no way back to
// the JavaScript build. Anything not recognised gets the JavaScript build.
function wasmAllowed() {
  var ua = navigator.userAgent;
  function atLeast(match, major, minor) {
    if (!match) return false;
    var a = parseInt(match[1], 10), b = parseInt(match[2] || '0', 10);
    return a > major || (a === major && b >= minor);
  }
  // Every iOS browser is WebKit; Safari says "Version/26.2", the others
  // only give the system version ("OS 26_2").
  var webkit = atLeast(/Version\/(\d+)(?:\.(\d+))?.*Safari/.exec(ua), 26, 2) ||
      atLeast(/(?:iPhone|iPad|iPod).* OS (\d+)_(\d+)/.exec(ua), 26, 2);
  var gecko = atLeast(/Firefox\/(\d+)(?:\.(\d+))?/.exec(ua), 147, 0);
  return { blink: true, webkit: webkit, gecko: gecko, unknown: false };
}

_flutter.loader.load({
  config: { wasmAllowList: wasmAllowed() },
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  }
});
