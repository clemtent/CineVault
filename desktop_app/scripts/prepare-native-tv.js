'use strict';
const fs = require('node:fs');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const root = path.resolve(__dirname, '../..'), folder = path.join(root, 'desktop_app/native-tv');
const curated = ['static_next', 'static'].map(dir => path.join(root, dir, 'data/livetv-curated.json')).find(file => fs.existsSync(file));
const source = JSON.parse(fs.readFileSync(curated, 'utf8'));
// Production SSO hosts observed in each broadcaster's public configuration, 2026-10-15.
// API/media/CDN endpoints and the bundles' dev/QA/staging environments are not navigation targets.
const authHosts = {
  'crave.ca': ['account.bellmedia.ca', 'account.bond.entpay.bellmedia.ca'],
  'gem.cbc.ca': ['login.cbc.radio-canada.ca', 'rcmnb2cprod.b2clogin.com'],
  'ici.tou.tv': ['login.cbc.radio-canada.ca', 'rcmnb2cprod.b2clogin.com', 'mon-compte.radio-canada.ca'],
};
const canonicalHost = url => url.hostname.toLowerCase().replace(/^www\./, '');
function publicTarget(value) {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && !url.username && !url.password ? url : null;
  } catch { return null; }
}
const channels = Object.create(null);
for (const channel of source.channels) {
  if (typeof channel.id !== 'string' || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(channel.id)) continue;
  const site = publicTarget(channel.official_url), target = publicTarget(channel.embed_url || channel.official_url);
  if (!site || !target) continue;
  const exactHosts = authHosts[canonicalHost(site)] || [];
  const hosts = [...new Set([canonicalHost(target), canonicalHost(site), ...exactHosts])];
  channels[channel.id] = {name: channel.name, url: target.href, hosts, exactHosts};
}
fs.writeFileSync(path.join(folder, 'channels.json'), JSON.stringify(channels, null, 2));
const compiler = path.join(process.env.WINDIR || 'C:\\Windows', 'Microsoft.NET/Framework64/v4.0.30319/csc.exe');
const args = ['/nologo', '/target:exe', '/platform:x64', '/out:' + path.join(folder, 'CineVaultTvHost.exe'),
  '/reference:System.Windows.Forms.dll', '/reference:System.Drawing.dll', '/reference:System.Web.Extensions.dll',
  '/reference:' + path.join(folder, 'Microsoft.Web.WebView2.Core.dll'), path.join(folder, 'CineVaultTvHost.cs')];
const result = spawnSync(compiler, args, {encoding: 'utf8', windowsHide: true});
if (result.status !== 0) throw new Error(String(result.error || '') + '\n' + result.stdout + '\n' + result.stderr);
console.log('Native embedded TV host built; ' + Object.keys(channels).length + ' official targets.');
