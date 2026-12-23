'use strict';

/* Pas d'i18n.js dans un service worker : la langue vient de la notification (champ
   « lang », si le serveur l'envoie), sinon du cookie cv_lang posé par la page
   (cookieStore), sinon de la langue du navigateur. */
const TEXT = {
  fr: { one: 'Une nouvelle notification t’attend.', many: count => `${count} nouvelles notifications t’attendent.` },
  en: { one: 'A new notification is waiting for you.', many: count => `${count} new notifications are waiting for you.` },
};

async function language(data) {
  if (data && (data.lang === 'fr' || data.lang === 'en')) return data.lang;
  try {
    const cookie = self.cookieStore ? await self.cookieStore.get('cv_lang') : null;
    if (cookie && (cookie.value === 'fr' || cookie.value === 'en')) return cookie.value;
  } catch (_) {}
  try { return /^fr/i.test((self.navigator && self.navigator.language) || 'fr') ? 'fr' : 'en'; } catch (_) { return 'fr'; }
}

self.addEventListener('push', event => {
  let count = 1, data = null;
  try { data = event.data?.json() || null; count = Number(data?.count) || 1; } catch (_) {}
  event.waitUntil((async () => {
    const text = TEXT[await language(data)] || TEXT.fr;
    return self.registration.showNotification('CinéVault', {
      body: count === 1 ? text.one : text.many(count),
      tag: 'cinevault-calendar', icon: '/static/cinevault-logo.png',
    });
  })());
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const url = new URL('/?calendar=1#/profil', self.location.origin).href;
    const clients = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    for (const client of clients) {
      if (client.url === url) return client.focus();
    }
    return self.clients.openWindow(url);
  })());
});
