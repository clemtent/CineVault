/* Les effets de la musique ne retardent pas la première affiche du catalogue. */
window.CvMusicVisuals = (() => {
  const pending = new WeakMap();
  let ready = false, loading;
  function loadAsset(marker) {
    if (pending.has(marker)) return pending.get(marker);
    const source = marker.content.firstElementChild;
    const script = source.tagName === "SCRIPT";
    const asset = document.createElement(script ? "script" : "link");
    if (script) asset.async = false;
    for (const attr of source.attributes) asset.setAttribute(attr.name, attr.value);
    const job = new Promise((resolve, reject) => {
      asset.onload = resolve;
      asset.onerror = () => {
        asset.remove();
        pending.delete(marker);
        reject(new Error("Effet musical indisponible"));
      };
      marker.before(asset);
    });
    pending.set(marker, job);
    return job;
  }
  function load() {
    if (!loading) loading = Promise.all(Array.from(document.querySelectorAll("template[data-music-visual]"), loadAsset))
      .then(() => { ready = true; return true; })
      .catch(() => { loading = null; return false; });
    return loading;
  }
  function loadFluid() {
    return Promise.all(Array.from(document.querySelectorAll('template[data-music-visual="fluid"]'), loadAsset))
      .then(() => !!window.CvMusicFluid, () => false);
  }
  return {load, loadFluid, get ready() { return ready; }};
})();
