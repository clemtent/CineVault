(() => {
  "use strict";

  const sectionLabels = {
    home: "Accueil", movies: "Films", series: "Séries", favorites: "Ma liste",
    music: "Musique", settings: "Paramètres", admin: "Administration", requests: "Demandes",
    musicvideo: "Clips", canaltv: "Canal TV", livetv: "TV en direct",
    youtube: "YouTube", radio: "Radios", profile: "Mon profil",
  };
  const maxTabs = 10;
  window.CvWorkspaceNavigation = true;
  const tabs = [];
  let account = null;
  let active = 0;
  let switching = false;
  let resume = [];
  let choices = [];
  let selection = 0;
  let paletteGeneration = 0;

  const dialog = document.createElement("dialog");
  dialog.className = "cv-workspace";
  dialog.setAttribute("aria-label", "Commandes et onglets");
  dialog.innerHTML = `<div class="cv-workspace__header">
    <input type="search" aria-label="Chercher un titre ou une commande" placeholder="Chercher un titre ou une commande…" autocomplete="off">
    <button type="button" aria-label="Fermer la palette" title="Fermer">×</button>
  </div>
  <div class="cv-workspace__list"></div>
  <footer class="cv-workspace__footer"><span><kbd>↑</kbd> <kbd>↓</kbd> Naviguer</span>
    <span><kbd>Entrée</kbd> Ouvrir</span><span><kbd>Alt</kbd> + <kbd>Entrée</kbd> Nouvel onglet</span></footer>`;
  const input = dialog.querySelector("input");
  const list = dialog.querySelector(".cv-workspace__list");
  document.body.appendChild(dialog);

  const addButton = (parent, label, icon, action) => {
    if (!parent) return;
    const profileShortcut = parent.id === "uqp-shortcuts";
    const button = document.createElement("button");
    button.type = "button";
    button.className = "cv-workspace__launch";
    if (profileShortcut) button.classList.add("uqp-shortcut-btn");
    button.title = label;
    button.setAttribute("aria-label", label);
    button.setAttribute("aria-haspopup", "dialog");
    button.innerHTML = profileShortcut ? icon + "<span>Commandes</span>" : icon;
    button.addEventListener("click", action);
    parent.prepend(button);
  };
  const commandIcon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><rect x="2.5" y="4.5" width="19" height="15" rx="3"/><path d="m7 9 3 3-3 3m6 0h4"/></svg>';
  const tabsIcon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><rect x="3" y="7" width="14" height="13" rx="2"/><path d="M7 4h12a2 2 0 0 1 2 2v10M3 11h14"/></svg>';
  addButton(document.getElementById("uqp-shortcuts") || document.querySelector(".topbar-right"), "Palette de commandes", commandIcon, () => open());
  for (const id of ["detail-close", "series-close"]) {
    addButton(document.getElementById(id)?.parentElement, "Onglets CinéVault", tabsIcon, () => open(tr("onglets")));
  }

  function useAccount() {
    const next = Auth.user?.id;
    if (next === account) return !!Auth.user;
    account = next;
    tabs.splice(0, tabs.length, null);
    active = 0;
    resume = [];
    return !!Auth.user;
  }

  function capture() {
    const movie = document.getElementById("detail-overlay");
    const series = document.getElementById("series-overlay");
    let detail = null;
    if (movie?.classList.contains("visible") && _movieDetailFp) {
      detail = { kind: "film", key: _movieDetailFp, scroll: movie.scrollTop,
        title: document.getElementById("detail-title").textContent };
    } else if (series?.classList.contains("visible") && location.hash.startsWith("#/serie/")) {
      detail = { kind: "serie", key: decodeURIComponent(location.hash.slice(8)), scroll: series.scrollTop,
        title: document.getElementById("series-title").textContent };
    }
    return {
      section: _sectionState(App.view),
      detail,
      title: detail?.title || window.CvLibraries?.label(App.view, sectionLabels[App.view] && tr(sectionLabels[App.view])) ||
        document.getElementById("view-title").textContent,
    };
  }

  async function leaveDetail() {
    if (_movieDetailNav || _seriesDetailNav) {
      await new Promise(resolve => {
        const done = () => {
          clearTimeout(timer);
          window.removeEventListener("popstate", done);
          resolve();
        };
        const timer = setTimeout(done, 500);
        window.addEventListener("popstate", done, { once: true });
        history.back();
      });
    }
    window._navApplying = true;
    try {
      if (document.getElementById("detail-overlay")?.classList.contains("visible")) closeMovieDetail();
      if (document.getElementById("series-overlay")?.classList.contains("visible")) closeSeriesDetail();
    } finally {
      window._navApplying = false;
    }
  }

  async function selectTab(index, destination = null, remove = null) {
    if (switching || !useAccount()) return;
    if (index === tabs.length && tabs.length >= maxTabs) {
      toast("Ferme un onglet avant d’en ouvrir un autre.", "info");
      return;
    }
    switching = true;
    const owner = account;
    try {
      tabs[active] = capture();
      if (index === active && !destination && remove == null) return;
      const next = tabs[index];
      if (index === tabs.length) tabs.push(null);
      if (remove != null) tabs.splice(remove, 1);
      active = remove != null && remove < index ? index - 1 : index;
      await leaveDetail();
      if (!useAccount() || owner !== account) return;
      if (destination) { await destination(); return; }
      const section = next?.section || { view: "home" };
      _restoreSection(section);
      _cvRouteSet(window.cvRouter.hashFor(App.view));
      if (App.view !== section.view) return;
      const detail = next?.detail;
      if (!detail) return;
      const restoreSection = () => _restoreSection(section);
      if (detail.kind === "film") await openMovieDetail(detail.key, restoreSection);
      else await openSeriesDetail(detail.key, restoreSection);
      const overlay = document.getElementById(detail.kind === "film" ? "detail-overlay" : "series-overlay");
      if (overlay?.classList.contains("visible")) overlay.scrollTop = detail.scroll;
    } finally {
      switching = false;
    }
  }

  const normalize = value => String(value || "").normalize("NFD")
    .replace(/\p{Diacritic}/gu, "").toLowerCase();

  function entries() {
    const current = capture();
    const actions = [
      { label: tr("Nouvel onglet"), group: tr("Onglets"), run: () => selectTab(tabs.length) },
      ...(tabs.length > 1 ? [{
        label: tr("Fermer cet onglet"), group: tr("Onglets"),
        run: () => selectTab(active ? active - 1 : 1, null, active),
      }] : []),
    ];
    tabs.forEach((tab, index) => actions.push({
      label: tab && index !== active ? tab.title : current.title,
      group: tr(index === active ? "Onglet actif" : "Onglets"),
      run: () => selectTab(index),
    }));
    if (resume.length) {
      const playable = resume.filter(item => !window.CvLibraries?.denied(item.type === "episode" ? "series" : "movies"));
      actions.push(...playable.slice(0, 4).map(item => ({
        label: tr("Reprendre · {title}", {title: item.show_name || item.title || item.name || tr("Lecture")}),
        group: tr("Continuer à regarder"), run: () => _playInProgressItem(item),
      })));
    }
    if (window.cinevaultDesktop?.openOffline) actions.push({
      label: tr("Téléchargements hors ligne"), group: tr("Commande"),
      run: () => window.cinevaultDesktop.openOffline(),
    });
    for (const view of ["home", "movies", "series", "favorites", "music", "settings", "requests"]) {
      if (window.CvLibraries?.denied(view)) continue;
      actions.push({
        label: tr("Ouvrir {section}", {section: window.CvLibraries?.label(view, tr(sectionLabels[view])) || tr(sectionLabels[view])}), group: tr("Commande"),
        run: () => setView(view), tab: true,
      });
    }
    return actions;
  }

  function render() {
    const query = normalize(input.value.trim());
    const matches = row => query.split(/\s+/).every(word => normalize(row.label + " " + row.group).includes(word));
    choices = entries().filter(matches);
    if (query.length >= 2 && query !== normalize(tr("onglets"))) {
      const movies = (window.CvLibraries?.denied("movies") ? [] : App.movies || []).filter(m => m.file_path).map(movie => ({
        label: movie.title || movie.title_guess || movie.filename,
        group: [tr("Film"), movie.year].filter(Boolean).join(" · "),
        run: () => openMovieDetail(movie.file_path), tab: true,
      }));
      const series = (window.CvLibraries?.denied("series") ? [] : App.series || []).filter(s => s.show_key).map(show => ({
        label: show.name || show.show_name || show.title,
        group: tr("Série"), run: () => openSeriesDetail(show.show_key), tab: true,
      }));
      choices.push(...movies.concat(series).filter(row => row.label && matches(row)).slice(0, 16));
    }
    selection = 0;
    list.replaceChildren();
    if (!choices.length) {
      const empty = document.createElement("p");
      empty.textContent = "Aucun résultat";
      list.appendChild(empty);
    }
    choices.forEach((row, index) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "cv-workspace__result";
      const title = document.createElement("span");
      title.dataset.noTr = "";
      title.textContent = row.label;
      const group = document.createElement("small");
      group.textContent = row.group;
      button.append(title, group);
      button.addEventListener("click", event => run(index, event.altKey));
      list.appendChild(button);
    });
    highlight();
  }

  function highlight(scroll = false) {
    [...list.children].forEach((node, index) => {
      if (node instanceof HTMLButtonElement) node.classList.toggle("is-selected", index === selection);
    });
    if (scroll) list.children[selection]?.scrollIntoView({ block: "nearest" });
  }

  function run(index, newTab = false) {
    const row = choices[index];
    if (!row) return;
    dialog.close();
    const result = newTab && row.tab ? selectTab(tabs.length, row.run) :
      row.tab && capture().detail ? selectTab(active, row.run) : row.run();
    Promise.resolve(result).catch(() => toast("Impossible d’ouvrir cette commande.", "error"));
  }

  function open(query = "") {
    if (!useAccount() || switching || dialog.open || document.querySelector("dialog[open]")) return;
    const generation = ++paletteGeneration;
    input.value = query;
    dialog.showModal();
    render();
    input.focus();
    if (query) input.select();
    API.inProgress().then(items => {
      if (!dialog.open || generation !== paletteGeneration || !useAccount()) return;
      resume = _cleanInProgress(items) || [];
      render();
    }).catch(() => {});
  }

  dialog.querySelector(".cv-workspace__header button").addEventListener("click", () => dialog.close());
  dialog.addEventListener("click", event => { if (event.target === dialog) dialog.close(); });
  input.addEventListener("input", render);
  input.addEventListener("keydown", event => {
    if (event.isComposing || !choices.length) return;
    if (event.key === "Enter") {
      event.preventDefault();
      run(selection, event.altKey);
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      selection = (selection + choices.length + (event.key === "ArrowDown" ? 1 : -1)) % choices.length;
      highlight(true);
    }
  });
  window.addEventListener("keydown", event => {
    const matches = Player.matchesSearchShortcut?.(event) ??
      ((event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "k");
    if (!matches || event.isComposing || !useAccount()) return;
    if (!dialog.open && document.querySelector("dialog[open]")) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (dialog.open) dialog.close();
    else open();
  }, true);
})();
