'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function prepare(channels) {
  const writes = [], compiles = [];
  const filename = path.resolve(__dirname, '../scripts/prepare-native-tv.js');
  const mocks = {
    'node:fs': {
      existsSync: file => /livetv-curated\.json$/.test(file),
      readFileSync: file => { assert.match(file, /livetv-curated\.json$/); return JSON.stringify({channels}); },
      writeFileSync: (file, content) => { writes.push({file, content}); },
    },
    'node:path': path,
    'node:child_process': {spawnSync: (...args) => { compiles.push(args); return {status: 0, stdout: '', stderr: ''}; }},
  };
  vm.runInNewContext(fs.readFileSync(filename, 'utf8'), {
    __dirname: path.dirname(filename), process: {env: {WINDIR: 'C:\\Windows'}},
    require: name => { assert.ok(Object.hasOwn(mocks, name), name); return mocks[name]; }, URL,
    console: {log() {}},
  }, {filename, timeout: 1000});
  assert.equal(writes.length, 1); assert.match(writes[0].file, /native-tv[\\/]channels\.json$/);
  return {channels: JSON.parse(writes[0].content), compiles};
}
const item = (id, official_url, extra = {}) => ({id, name: id, official_url, access: 'official_site', ...extra});

test('builder includes official fallback for direct channels and retains the fixed official embed URL', () => {
  const result = prepare([
    item('tva', 'https://www.tvaplus.ca/tva/en-direct', {access: 'direct'}),
    item('telequebec', 'https://telequebec.tv/regarder/en-direct/telequebec', {
      embed_url: 'https://players.brightcove.net/6150020952001/R35LpOeJ4_default/index.html?videoId=6391088380112'}),
  ]);
  assert.equal(result.channels.tva.url, 'https://www.tvaplus.ca/tva/en-direct');
  assert.equal(result.channels.telequebec.url, 'https://players.brightcove.net/6150020952001/R35LpOeJ4_default/index.html?videoId=6391088380112');
  assert.equal(result.compiles.length, 1); assert.equal(result.compiles[0][2].windowsHide, true);
});
test('Bell authentication hosts are exact per provider, without API or broad third-party wildcards', () => {
  const {channels} = prepare([item('noovo', 'https://www.crave.ca/fr/noovo?id=274'), item('lcp', 'https://lcp.fr/direct')]);
  for (const host of ['account.bellmedia.ca', 'account.bond.entpay.bellmedia.ca']) assert.ok(channels.noovo.hosts.includes(host), host);
  assert.deepEqual(channels.noovo.exactHosts, ['account.bellmedia.ca', 'account.bond.entpay.bellmedia.ca']);
  for (const host of channels.noovo.hosts) {
    assert.doesNotMatch(host, /\*/); assert.notEqual(host, 'bellmedia.ca'); assert.notEqual(host, 'playback.rte-api.bellmedia.ca');
  }
  assert.ok(!channels.lcp.hosts.includes('account.bellmedia.ca'));
});
test('CBC and ICI receive production SSO authorities without QA/dev environments', () => {
  const {channels} = prepare([item('cbc-montreal', 'https://gem.cbc.ca/channel/cbc-quebec'), item('ici-jeunesse', 'https://ici.tou.tv/chaine/jeunesse')]);
  for (const id of ['cbc-montreal', 'ici-jeunesse']) {
    for (const host of ['login.cbc.radio-canada.ca', 'rcmnb2cprod.b2clogin.com']) assert.ok(channels[id].hosts.includes(host), id + ': ' + host);
    for (const host of ['login.cbc.radio-canada.ca', 'rcmnb2cprod.b2clogin.com']) assert.ok(channels[id].exactHosts.includes(host), id + ': exact ' + host);
    for (const host of channels[id].hosts) assert.doesNotMatch(host, /(?:^|[.-])(?:dev\d*|aq\d*|qa|staging|beta)(?:[.-]|$)|\*/);
    assert.ok(!channels[id].hosts.includes('b2clogin.com'));
  }
  assert.ok(channels['ici-jeunesse'].hosts.includes('mon-compte.radio-canada.ca'));
});
test('non-HTTPS and credential-bearing targets are never compiled into executable destinations', () => {
  const {channels} = prepare([
    item('good', 'https://telequebec.tv/'), item('javascript', 'javascript:alert(1)'),
    item('plain-http', 'http://telequebec.tv/'), item('credentials', 'https://user:secret@telequebec.tv/'),
  ]);
  assert.deepEqual(Object.keys(channels), ['good']);
});
