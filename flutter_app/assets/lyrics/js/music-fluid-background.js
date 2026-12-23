/* CineVault's independent artwork fluid. No external shader, renderer or runtime dependency. */
(function (global) {
  'use strict';
  const clamp = (n, low, high) => Math.max(low, Math.min(high, n));
  const VERTEX = `attribute vec2 a_position;varying vec2 v_uv;void main(){v_uv=a_position*.5+.5;gl_Position=vec4(a_position,0.,1.);}`;
  const FRAGMENT = `
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D u_image;
uniform float u_time;
uniform float u_level;
uniform float u_view_aspect;
uniform float u_image_aspect;
varying vec2 v_uv;
vec2 flow(vec2 p){
  float t=u_time*.38;
  vec2 q=p-.5;
  q+=vec2(sin(q.y*5.2+t)+cos(q.x*3.9-t*.71),cos(q.x*4.8-t*.83)+sin(q.y*3.4+t*.64))*(.135+u_level*.025);
  q+=vec2(sin(q.x*2.6+q.y*3.8-t*.56),cos(q.y*2.9-q.x*3.5+t*.63))*.075;
  q+=vec2(sin(t*.43),cos(t*.37))*.065;
  float a=sin(t*.57)*.29;
  q=mat2(cos(a),-sin(a),sin(a),cos(a))*q;
  return q*.89+.5;
}
void main(){
  vec2 fit=u_view_aspect>u_image_aspect?vec2(1.,u_image_aspect/u_view_aspect):vec2(u_view_aspect/u_image_aspect,1.);
  vec2 uv=(flow(v_uv)-.5)*fit+.5;
  vec3 colour=vec3(0.);float total=0.;
  for(int x=-2;x<=2;x++)for(int y=-2;y<=2;y++){
    vec2 cell=vec2(float(x),float(y));
    float weight=exp(-dot(cell,cell)*.44);
    vec2 sampleUV=clamp(uv+cell*(.052+u_level*.004),vec2(.001),vec2(.999));
    colour+=texture2D(u_image,sampleUV).rgb*weight;total+=weight;
  }
  colour/=total;
  float luminance=dot(colour,vec3(.2126,.7152,.0722));
  colour=max(vec3(0.),mix(vec3(luminance),colour,1.55));
  colour=pow(colour,vec3(.9))*(.92+u_level*.045);
  float glow=exp(-dot(v_uv-vec2(.34,.38),v_uv-vec2(.34,.38))*3.2);
  colour+=texture2D(u_image,vec2(.28,.38)).rgb*glow*.065;
  float grain=fract(sin(dot(gl_FragCoord.xy,vec2(12.9898,78.233)))*43758.5453)-.5;
  gl_FragColor=vec4(clamp(colour+grain/255.,0.,1.),1.);
}`;
  function mount(container, options = {}) {
    if (!container || typeof container.appendChild !== 'function') throw new TypeError('A background container is required');
    const doc = container.ownerDocument, win = doc.defaultView || global;
    const maxSize = clamp(Number(options.maxSize) || 384, 128, 512), interval = 1000 / 24;
    const motion = win.matchMedia?.('(prefers-reduced-motion: reduce)');
    let respectSystemMotion = options.respectSystemMotion !== false;
    let reduced = !!options.reducedMotion || (respectSystemMotion && !!motion?.matches), explicitReduced = !!options.reducedMotion;
    let destroyed = false, lost = false, ready = false, visible = true, dirty = false, available = true, shown = false;
    let gl = null, program = null, buffer = null, texture = null, uniforms = null;
    let scratch = null, imageAspect = 1, viewWidth = 0, viewHeight = 0, coverKey = '', sequence = 0, coverPromise = null, cancelLoad = null;
    let frame = null, frameClock = null, drawClock = null, flowTime = 0, level = 0, draws = 0, uploads = 0, reason = '';
    const removers = [];
    if (!doc.getElementById('cv-music-fluid-style')) {
      const style = doc.createElement('style'); style.id = 'cv-music-fluid-style'; style.textContent = CSS; (doc.head || doc.documentElement).appendChild(style);
    }
    const canvas = doc.createElement('canvas'); canvas.className = 'cv-fluid-canvas'; canvas.setAttribute('aria-hidden', 'true'); container.appendChild(canvas);
    const on = (target, type, fn, opts) => { target.addEventListener(type, fn, opts); removers.push(() => target.removeEventListener(type, fn, opts)); };
    const playing = () => { try { return !!options.getPlaying?.(); } catch (_) { return false; } };
    const active = () => { try { return options.getActive ? !!options.getActive() : true; } catch (_) { return false; } };
    const canShow = () => !destroyed && !lost && available && active() && visible && doc.visibilityState !== 'hidden' && !win.closed && viewWidth > 0 && viewHeight > 0;
    function markReady(next) { ready = next; canvas.hidden = !next; container.classList.toggle('cv-fluid-ready', next); }
    function stopFrame() { if (frame != null) win.cancelAnimationFrame(frame); frame = null; frameClock = null; drawClock = null; }
    function fail(message) { reason = message; markReady(false); stopFrame(); }
    function shader(type, text) {
      const value = gl.createShader(type); if (!value) throw new Error('shader');
      gl.shaderSource(value, text); gl.compileShader(value);
      if (!gl.getShaderParameter(value, gl.COMPILE_STATUS)) { gl.deleteShader(value); throw new Error('shader'); }
      return value;
    }
    function release() {
      if (!gl) return;
      try { if (texture) gl.deleteTexture(texture); if (buffer) gl.deleteBuffer(buffer); if (program) gl.deleteProgram(program); } catch (_) {}
      texture = null; buffer = null; program = null; uniforms = null;
    }
    function init() {
      try {
        if (!gl) gl = canvas.getContext('webgl', { alpha: false, antialias: false, depth: false, stencil: false, premultipliedAlpha: false, preserveDrawingBuffer: false, powerPreference: 'low-power' });
        if (!gl) { available = false; fail('unsupported'); return false; }
        const vertex = shader(gl.VERTEX_SHADER, VERTEX), fragment = shader(gl.FRAGMENT_SHADER, FRAGMENT);
        program = gl.createProgram(); gl.attachShader(program, vertex); gl.attachShader(program, fragment); gl.linkProgram(program); gl.deleteShader(vertex); gl.deleteShader(fragment);
        if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error('link');
        gl.useProgram(program); buffer = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,1,-1,-1,1,1,1]), gl.STATIC_DRAW);
        const position = gl.getAttribLocation(program, 'a_position'); gl.enableVertexAttribArray(position); gl.vertexAttribPointer(position, 2, gl.FLOAT, false, 0, 0);
        uniforms = {}; for (const name of ['u_image','u_time','u_level','u_view_aspect','u_image_aspect']) uniforms[name] = gl.getUniformLocation(program, name);
        gl.uniform1i(uniforms.u_image, 0); reason = ''; return true;
      } catch (_) { available = false; release(); fail('initialization'); return false; }
    }
    function resize() {
      if (destroyed) return;
      const width = container.clientWidth, height = container.clientHeight;
      if (!(width > 0 && height > 0)) { viewWidth = 0; viewHeight = 0; stopFrame(); return; }
      viewWidth = width; viewHeight = height;
      const scale = Math.min(1, maxSize / Math.max(width, height)), w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
      if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; dirty = true; }
      update();
    }
    function upload() {
      if (!gl || !program || !scratch || lost) return false;
      let next = null;
      try {
        next = gl.createTexture(); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, next);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, scratch);
        if (gl.getError() !== gl.NO_ERROR) throw new Error('upload');
        if (texture) gl.deleteTexture(texture); texture = next; uploads++; dirty = true; return true;
      } catch (_) { try { if (next) gl.deleteTexture(next); } catch (_) {} fail('texture'); return false; }
    }
    function draw() {
      if (!canShow() || !texture || !program) return false;
      try {
        let sample = 0; try { sample = Number(options.getLevel?.()) || 0; } catch (_) {}
        level = reduced || !playing() ? 0 : level + (clamp(sample, 0, 1) - level) * .18;
        gl.viewport(0, 0, canvas.width, canvas.height); gl.useProgram(program); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.uniform1f(uniforms.u_time, flowTime); gl.uniform1f(uniforms.u_level, level);
        gl.uniform1f(uniforms.u_view_aspect, viewWidth / viewHeight); gl.uniform1f(uniforms.u_image_aspect, imageAspect);
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
        if (gl.isContextLost() || !ready && gl.getError() !== gl.NO_ERROR) { available = false; fail('draw'); return false; }
        draws++; dirty = false; if (!ready) markReady(true); return true;
      } catch (_) { available = false; fail('draw'); return false; }
    }
    function schedule() { if (frame == null && canShow() && texture && playing() && !reduced) frame = win.requestAnimationFrame(tick); }
    function tick(now) {
      frame = null;
      if (!canShow() || !texture || !playing() || reduced) { frameClock = null; drawClock = null; return; }
      if (frameClock != null) flowTime += clamp((now - frameClock) / 1000, 0, .12);
      frameClock = now;
      if (drawClock == null || now - drawClock >= interval) {
        const elapsed = drawClock == null ? 0 : now - drawClock; drawClock = now - elapsed % interval;
        draw();
      }
      schedule();
    }
    function update() {
      if (destroyed) return;
      if (!canShow()) { shown = false; stopFrame(); return; }
      if (!shown) { shown = true; dirty = true; }
      if (dirty && texture) draw();
      if (playing() && !reduced) schedule(); else stopFrame();
    }
    function safeURL(value) {
      if (typeof value !== 'string' || !value || value.length > 8000000) return '';
      try {
        const base = /^https?:/.test(doc.baseURI || '') ? doc.baseURI : global.location.href;
        const url = new URL(value, base), origin = global.location.origin;
        if ((url.protocol === 'http:' || url.protocol === 'https:' || url.protocol === 'blob:') && url.origin === origin) return url.href;
        if (url.protocol === 'data:' && /^data:image\/(png|jpe?g|webp|svg\+xml)[;,]/i.test(value)) return value;
      } catch (_) {}
      return '';
    }
    function waitImage(image, owned) {
      if (image.complete && image.naturalWidth > 0) return Promise.resolve(image);
      return new Promise(resolve => {
        let timer = null, finished = false;
        const finish = value => { if (finished) return; finished = true; win.clearTimeout(timer); image.removeEventListener('load', loaded); image.removeEventListener('error', errored); if (cancelLoad === cancel) cancelLoad = null; resolve(value); };
        const loaded = () => finish(image.naturalWidth > 0 ? image : null), errored = () => finish(null);
        const cancel = () => { finish(null); if (owned) try { image.src = ''; } catch (_) {} };
        cancelLoad = cancel; image.addEventListener('load', loaded); image.addEventListener('error', errored); timer = win.setTimeout(errored, 10000);
      });
    }
    function setCover(value) {
      if (destroyed || !available) return Promise.resolve(false);
      const isImage = value && typeof value === 'object' && String(value.tagName).toLowerCase() === 'img';
      const url = safeURL(isImage ? value.currentSrc || value.src : value);
      if (url && url === coverKey && (coverPromise || scratch)) return coverPromise || Promise.resolve(!!texture);
      const request = ++sequence; coverKey = url; cancelLoad?.(); coverPromise = null; markReady(false); stopFrame();
      if (texture && gl) { gl.deleteTexture(texture); texture = null; }
      scratch = null; dirty = false;
      if (!url) { reason = 'cover'; return Promise.resolve(false); }
      let image;
      try { image = isImage ? value : new win.Image(); if (!isImage) image.src = url; } catch (_) { reason = 'cover'; return Promise.resolve(false); }
      const task = waitImage(image, !isImage).then(decoded => {
        if (!decoded || destroyed || request !== sequence) return false;
        try {
          const w = decoded.naturalWidth, h = decoded.naturalHeight;
          if (!(w > 0 && h > 0)) return false;
          imageAspect = w / h; const scale = Math.min(1, maxSize / Math.max(w, h));
          scratch = doc.createElement('canvas'); scratch.width = Math.max(1, Math.round(w * scale)); scratch.height = Math.max(1, Math.round(h * scale));
          const context = scratch.getContext('2d'); if (!context) throw new Error('decode');
          // Soften once before upload: overlapping samples then stay smooth even on flat, high-contrast logos.
          const softness = Math.max(6, Math.round(Math.max(scratch.width, scratch.height) * .045)), overscan = softness * 3;
          context.filter = 'blur(' + softness + 'px)';
          context.drawImage(decoded, -overscan, -overscan, scratch.width + overscan * 2, scratch.height + overscan * 2);
          if (lost) return false;
          const done = upload(); update(); return done;
        } catch (_) { scratch = null; fail('cover'); return false; }
      }).finally(() => { if (coverPromise === task) coverPromise = null; });
      coverPromise = task; return task;
    }
    function setReducedMotion(value, followSystem = respectSystemMotion) { const respect = followSystem !== false, next = !!value || (respect && !!motion?.matches); if (explicitReduced === !!value && reduced === next && respectSystemMotion === respect) return; explicitReduced = !!value; respectSystemMotion = respect; reduced = next; dirty = true; update(); }
    on(canvas, 'webglcontextlost', event => {
      event.preventDefault(); lost = true; markReady(false); stopFrame();
      // Loss invalidates the old resource epoch. Deleting these after restoration would target foreign objects.
      program = null; buffer = null; texture = null; uniforms = null;
    });
    on(canvas, 'webglcontextrestored', () => { if (destroyed) return; lost = false; available = true; release(); if (init() && scratch) { upload(); update(); } });
    on(doc, 'visibilitychange', update); on(win, 'pagehide', () => api.destroy());
    if (motion?.addEventListener) on(motion, 'change', () => { reduced = explicitReduced || (respectSystemMotion && motion.matches); dirty = true; update(); });
    let resizeObserver = null, intersection = null;
    if (typeof win.ResizeObserver === 'function') { resizeObserver = new win.ResizeObserver(resize); resizeObserver.observe(container); }
    else on(win, 'resize', resize);
    if (typeof win.IntersectionObserver === 'function') { intersection = new win.IntersectionObserver(entries => { visible = entries[entries.length - 1].isIntersecting; update(); }); intersection.observe(container); }
    init(); resize();
    const api = Object.freeze({
      setCover, update, setReducedMotion,
      getState: () => ({ ready, available, lost, reduced, respectSystemMotion, phase: flowTime, draws, uploads, pendingFrame: frame != null, width: canvas.width, height: canvas.height, reason }),
      destroy() {
        if (destroyed) return; destroyed = true; ++sequence; cancelLoad?.(); cancelLoad = null; stopFrame(); markReady(false);
        resizeObserver?.disconnect(); intersection?.disconnect(); removers.splice(0).forEach(remove => remove()); release();
        try { gl?.getExtension('WEBGL_lose_context')?.loseContext(); } catch (_) {}
        gl = null; if (scratch) { scratch.width = 1; scratch.height = 1; } scratch = null; canvas.remove();
      },
    });
    return api;
  }
  const CSS = String.raw`/* The CSS artwork remains the fallback until a decoded texture has really drawn. */
.cv-fluid-canvas{position:absolute;inset:0;width:100%;height:100%;border-radius:0;pointer-events:none;opacity:0;transition:opacity .65s ease}
.cv-fluid-ready>.cv-fluid-canvas{opacity:1}
#fs-modal .fs-bg.cv-fluid-ready::before,#fs-modal .fs-bg.cv-fluid-ready::after,.pip-root[data-theme] .pip-bg.cv-fluid-ready::before,.pip-root[data-theme] .pip-bg.cv-fluid-ready::after{opacity:0;animation:none;will-change:auto}
/* The texture is already softened once; the legacy artwork blur erased its motion behind the reading veil. */
#fs-modal .fs-bg.cv-fluid-ready{animation:none;transform:none;filter:brightness(.82);will-change:auto}
#fs-modal .fs-bg.cv-fluid-ready~.fs-veil{background:linear-gradient(160deg,color-mix(in srgb,var(--cv-bg) 50%,transparent),color-mix(in srgb,var(--cv-bg) 46%,transparent) 38%,color-mix(in srgb,var(--cv-bg) 78%,transparent))}
.pip-root[data-theme] .pip-bg.cv-fluid-ready{opacity:.92}
@media(prefers-reduced-motion:reduce){.cv-fluid-canvas{transition:none}}
.pip-reduce-motion .cv-fluid-canvas,html.cv-reduce-motion .cv-fluid-canvas,body.no-animations .cv-fluid-canvas{transition:none}
`;
  global.CvMusicFluid = Object.freeze({ mount, css: () => CSS });
})(window);
