/* ── Globe 3D « Cinéma mondial » (Three.js + three-globe, texture réaliste) ── */
(function () {
  // Centroïdes (lat, lng) des principaux pays producteurs de cinéma (ISO 3166-1 alpha-2).
  const CENTROIDS = {
    US: [39.8, -98.6], FR: [46.2, 2.2], GB: [54.0, -2.0], JP: [36.2, 138.3],
    KR: [36.5, 127.8], IN: [21.0, 78.0], DE: [51.2, 10.4], IT: [42.8, 12.6],
    ES: [40.0, -4.0], CN: [35.9, 104.2], CA: [56.1, -106.3], AU: [-25.3, 133.8],
    BR: [-14.2, -51.9], MX: [23.6, -102.6], RU: [61.5, 105.3], SE: [60.1, 18.6],
    DK: [56.3, 9.5], BE: [50.5, 4.5], NL: [52.1, 5.3], AR: [-38.4, -63.6],
    HK: [22.3, 114.2], IR: [32.4, 53.7], NO: [60.5, 8.5], PL: [51.9, 19.1],
    TR: [38.9, 35.2], TH: [15.9, 100.9], IE: [53.4, -8.2], NZ: [-40.9, 174.9],
    PT: [39.4, -8.2], GR: [39.1, 21.8], CH: [46.8, 8.2], AT: [47.5, 14.6],
    FI: [61.9, 25.7], CZ: [49.8, 15.5], HU: [47.2, 19.5], RO: [45.9, 24.97],
    ZA: [-30.6, 22.9], EG: [26.8, 30.8], MA: [31.8, -7.1], NG: [9.1, 8.7],
    CO: [4.6, -74.3], CL: [-35.7, -71.5], PE: [-9.2, -75.0], CU: [21.5, -77.8],
    PH: [12.9, 121.8], ID: [-0.8, 113.9], MY: [4.2, 101.98], VN: [14.06, 108.3],
    TW: [23.7, 121.0], SG: [1.35, 103.8], IL: [31.0, 34.85], LB: [33.9, 35.9],
    UA: [48.4, 31.2], BG: [42.7, 25.5], HR: [45.1, 15.2], RS: [44.0, 21.0],
    IS: [64.96, -19.0], LU: [49.8, 6.1], EE: [58.6, 25.0], LT: [55.2, 23.9],
    SK: [48.7, 19.7], SI: [46.15, 14.99], GE: [42.3, 43.4], AM: [40.1, 45.0],
    DZ: [28.0, 1.7], TN: [33.9, 9.6], SN: [14.5, -14.5], KE: [-0.0, 37.9],
    PK: [30.4, 69.3], BD: [23.7, 90.4], LK: [7.9, 80.8], NP: [28.4, 84.1],
    UY: [-32.5, -55.8], VE: [6.4, -66.6], BO: [-16.3, -63.6], EC: [-1.8, -78.2],
  };

  let _loading = null;
  function loadScript(src) {
    return new Promise((res, rej) => {
      const s = document.createElement("script");
      s.src = src; s.onload = res; s.onerror = rej;
      document.head.appendChild(s);
    });
  }
  function ensureLibs() {
    if (window.THREE && window.ThreeGlobe) return Promise.resolve();
    if (_loading) return _loading;
    _loading = (async () => {
      await loadScript("/static/lib/globe/three.min.js");
      await loadScript("/static/lib/globe/three-globe.min.js");
    })();
    return _loading;
  }

  // Construit le globe dans `mount` (div). Retourne une fonction de nettoyage.
  function buildGlobe(mount, countries) {
    const THREE = window.THREE;
    const W = mount.clientWidth, H = mount.clientHeight;

    const pts = (countries || []).map(c => {
      const ll = CENTROIDS[(c.code || "").toUpperCase()];
      if (!ll) return null;
      return { lat: ll[0], lng: ll[1], name: c.name, count: c.count || 1 };
    }).filter(Boolean);
    const maxC = pts.reduce((m, p) => Math.max(m, p.count), 1);

    const Globe = new window.ThreeGlobe()
      .globeImageUrl("/static/lib/globe/earth-blue-marble.jpg")
      .bumpImageUrl("/static/lib/globe/earth-topology.png")
      .showAtmosphere(true)
      .atmosphereColor("#5ab0ff")
      .atmosphereAltitude(0.16)
      .pointsData(pts)
      .pointLat("lat").pointLng("lng")
      .pointColor(() => "#ffce4d")
      .pointAltitude(d => 0.04 + (d.count / maxC) * 0.22)
      .pointRadius(0.55)
      .ringsData(pts)
      .ringColor(() => (t) => `rgba(255,206,77,${1 - t})`)
      .ringMaxRadius(d => 2 + (d.count / maxC) * 3)
      .ringPropagationSpeed(1.6)
      .ringRepeatPeriod(1400);

    const scene = new THREE.Scene();
    scene.add(Globe);
    scene.add(new THREE.AmbientLight(0xbbccff, 1.1));
    const dir = new THREE.DirectionalLight(0xffffff, 1.2);
    dir.position.set(1, 1, 1); scene.add(dir);

    const camera = new THREE.PerspectiveCamera(50, W / H, 0.1, 2000);
    camera.position.z = 320;

    const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true });
    renderer.setSize(W, H);
    renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    mount.appendChild(renderer.domElement);

    // Étoiles en fond.
    const starGeo = new THREE.BufferGeometry();
    const starPos = [];
    for (let i = 0; i < 1200; i++) {
      const r = 700 + Math.random() * 500, th = Math.random() * Math.PI * 2, ph = Math.acos(2 * Math.random() - 1);
      starPos.push(r * Math.sin(ph) * Math.cos(th), r * Math.sin(ph) * Math.sin(th), r * Math.cos(ph));
    }
    starGeo.setAttribute("position", new THREE.Float32BufferAttribute(starPos, 3));
    scene.add(new THREE.Points(starGeo, new THREE.PointsMaterial({ color: 0xffffff, size: 1.4, sizeAttenuation: false })));

    // Contrôle souris/tactile : glisser pour tourner, molette pour zoomer.
    let autoRot = true, rotY = 0, rotX = -0.35, dist = 320;
    let drag = false, px = 0, py = 0;
    const el = renderer.domElement;
    const down = (x, y) => { drag = true; autoRot = false; px = x; py = y; };
    const move = (x, y) => { if (!drag) return; rotY += (x - px) * 0.005; rotX += (y - py) * 0.005; rotX = Math.max(-1.3, Math.min(1.3, rotX)); px = x; py = y; };
    const up = () => { drag = false; setTimeout(() => { if (!drag) autoRot = true; }, 2500); };
    el.addEventListener("mousedown", e => down(e.clientX, e.clientY));
    window.addEventListener("mousemove", e => move(e.clientX, e.clientY));
    window.addEventListener("mouseup", up);
    el.addEventListener("touchstart", e => down(e.touches[0].clientX, e.touches[0].clientY), { passive: true });
    el.addEventListener("touchmove", e => move(e.touches[0].clientX, e.touches[0].clientY), { passive: true });
    el.addEventListener("touchend", up);
    el.addEventListener("wheel", e => { dist = Math.max(180, Math.min(520, dist + e.deltaY * 0.4)); e.preventDefault(); }, { passive: false });

    let raf;
    const clock = new THREE.Clock();
    function animate() {
      raf = requestAnimationFrame(animate);
      if (autoRot) rotY += 0.0016;
      camera.position.x = dist * Math.sin(rotY) * Math.cos(rotX);
      camera.position.z = dist * Math.cos(rotY) * Math.cos(rotX);
      camera.position.y = dist * Math.sin(rotX);
      camera.lookAt(0, 0, 0);
      if (Globe.tickTime) Globe.tickTime(clock.getElapsedTime() * 1000);
      renderer.render(scene, camera);
    }
    animate();

    const onResize = () => {
      const w = mount.clientWidth, h = mount.clientHeight;
      camera.aspect = w / h; camera.updateProjectionMatrix(); renderer.setSize(w, h);
    };
    window.addEventListener("resize", onResize);

    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("resize", onResize);
      window.removeEventListener("mousemove", move);
      window.removeEventListener("mouseup", up);
      renderer.dispose();
      if (el.parentNode) el.parentNode.removeChild(el);
    };
  }

  // API publique : ouvre la modale du globe.
  window.openWorldGlobe = async function (countries, films) {
    const explored = countries || [];
    const ov = document.createElement("div");
    ov.id = "globe-modal"; ov.className = "globe-overlay";
    ov.innerHTML =
      `<div class="globe-stage"><div class="globe-mount" id="globe-mount"></div>
        <button class="globe-close" aria-label="Fermer">&times;</button>
        <div class="globe-hud">
          <div class="globe-hud-num">${explored.length}</div>
          <div class="globe-hud-lbl">pays explorés</div>
          <div class="globe-hud-sub">${trn(films || 0, "{n} film à travers le monde", "{n} films à travers le monde")}</div>
        </div>
        <div class="globe-loading" id="globe-loading">🌍 Chargement du globe…</div>
      </div>`;
    document.body.appendChild(ov);
    let cleanup = null;
    const close = () => { if (cleanup) cleanup(); ov.remove(); };
    ov.addEventListener("click", e => { if (e.target === ov) close(); });
    ov.querySelector(".globe-close").addEventListener("click", close);
    try {
      await ensureLibs();
      const mount = document.getElementById("globe-mount");
      const loadEl = document.getElementById("globe-loading");
      if (loadEl) loadEl.remove();
      cleanup = buildGlobe(mount, explored);
    } catch (e) {
      const loadEl = document.getElementById("globe-loading");
      if (loadEl) loadEl.textContent = "Globe indisponible (connexion requise).";
    }
  };
})();
