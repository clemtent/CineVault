'use strict';

const assert = require('node:assert/strict');
const { createHash, generateKeyPairSync, sign } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { readSignedRelease } = require('../release-format');
const { WindowsUpdates, matchesFile, storeInstaller } = require('../updates');

const {privateKey, publicKey} = generateKeyPairSync('rsa', {modulusLength: 3072});
const body = 'verified installer';
const sha256 = createHash('sha256').update(body).digest('hex');
const release = version => ({schema: 1, channel: 'windows', version, build: 0,
  filename: 'CineVault-Windows-Installation-' + version + '.exe', sha256, bytes: Buffer.byteLength(body)});
const signEntry = entry => {
  const payload = Buffer.from(JSON.stringify(entry));
  return JSON.stringify({payload: payload.toString('base64'), signature: sign('sha256', payload, privateKey).toString('base64')});
};

function temp(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'cinevault-update-'));
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  return directory;
}

test('verifies exact signed bytes and refuses other release channels or filenames', () => {
  const entry = release('1.0.13');
  const envelope = signEntry(entry);
  assert.deepEqual(readSignedRelease(envelope, publicKey, 'windows'), entry);
  assert.throws(() => readSignedRelease(envelope, publicKey, 'android'), /invalides/);
  assert.throws(() => readSignedRelease(signEntry({...entry, filename: '../arbitrary.exe'}), publicKey, 'windows'), /invalides/);
  const changed = JSON.parse(envelope);
  changed.payload = Buffer.from(JSON.stringify({...entry, bytes: 1})).toString('base64');
  assert.throws(() => readSignedRelease(JSON.stringify(changed), publicKey, 'windows'), /non authentifié/);
});

test('rejects replay of an earlier valid release and replacement of a known version', async t => {
  const folder = temp(t);
  let response = signEntry(release('1.0.14'));
  const updater = new WindowsUpdates({folder, version: '1.0.12', fetcher: async (url, options) => {
    assert.equal(url, 'http://local.test/api/releases/windows');
    assert.equal(options.redirect, 'error');
    assert.equal(options.credentials, 'omit');
    return new Response(response);
  }});
  updater.publicKey = publicKey;
  await updater.check('http://local.test');
  response = signEntry(release('1.0.13'));
  await assert.rejects(updater.check('http://local.test'), /Retour de version/);
  response = signEntry({...release('1.0.14'), sha256: '0'.repeat(64)});
  await assert.rejects(updater.check('http://local.test'), /Retour de version/);
  assert.equal(JSON.parse(fs.readFileSync(path.join(folder, 'latest.json'))).payload,
    JSON.parse(signEntry(release('1.0.14'))).payload);
});

test('does not stage a file if its checksum or length differs from the signed release', async t => {
  const folder = temp(t);
  const entry = release('1.0.13');
  const file = path.join(folder, entry.filename);
  await assert.rejects(storeInstaller(new Response('x'.repeat(entry.bytes)), file, entry), /non authentifié/);
  await assert.rejects(storeInstaller(new Response('x', {headers: {'Content-Length': '1'}}), file, entry), /Taille/);
  await assert.rejects(storeInstaller(new Response(body + body), file, entry), /volumineux/);
  assert.deepEqual(fs.readdirSync(folder), []);
  await storeInstaller(new Response(body), file, entry);
  assert.equal(await matchesFile(file, entry), true);
  fs.writeFileSync(file, body.replace('v', 'w'));
  assert.equal(await matchesFile(file, entry), false);
});

test('checks for releases during playback but waits for playback to stop before downloading', async t => {
  const folder = temp(t);
  const entry = release('1.0.13');
  const requests = [];
  let playing = true;
  const updater = new WindowsUpdates({folder, version: '1.0.12', log: (_label, error) => assert.fail(error),
    origin: () => 'http://local.test', busy: () => playing, idle: () => false,
    fetcher: async url => { requests.push(url); return new Response(url.endsWith('/windows') ? signEntry(entry) : body); }
  });
  updater.publicKey = publicKey;
  await updater.run();
  assert.deepEqual(requests, ['http://local.test/api/releases/windows']);
  assert.equal(fs.existsSync(path.join(folder, entry.filename)), false);
  playing = false;
  await updater.run();
  assert.equal(requests[1], 'http://local.test/api/releases/windows/files/' + entry.filename);
  assert.equal(await matchesFile(path.join(folder, entry.filename), entry), true);
});

test('a verified release creates one Windows alert and keeps its unread badge across app restarts', async t => {
  const folder = temp(t);
  const entry = release('1.0.15');
  const changes = [];
  const alerts = [];
  const configuration = {
    folder, version: '1.0.14', log: (_label, error) => assert.fail(error),
    origin: () => 'http://local.test', busy: () => true, idle: () => false,
    fetcher: async url => {
      assert(url.endsWith('/windows'), 'never fetch the installer during playback');
      return new Response(signEntry(entry));
    },
    onChange: notice => changes.push(notice), announce: notice => alerts.push(notice)
  };
  const updater = new WindowsUpdates(configuration);
  updater.publicKey = publicKey;
  await updater.run();
  assert.deepEqual(changes.map(notice => notice.phase), ['available', 'waiting-playback']);
  assert.equal(alerts.length, 1);
  assert.equal(updater.noticeState().read, false);
  await updater.markRead('1.0.14');
  assert.equal(updater.noticeState().read, false);
  await updater.markRead(entry.version);
  assert.equal(updater.noticeState().read, true);

  const restarted = new WindowsUpdates(configuration);
  restarted.publicKey = publicKey;
  await restarted.run();
  assert.equal(alerts.length, 1);
  assert.deepEqual(restarted.noticeState(), updater.noticeState());
  const installed = new WindowsUpdates({ ...configuration, version: entry.version });
  installed.publicKey = publicKey;
  await installed.run();
  assert.equal(installed.noticeState().phase, 'installed');
  assert.equal(alerts.length, 1);
});

test('starting playback after opening the idle installer helper cancels it without quitting', async t => {
  const folder = temp(t);
  const entry = release('1.0.15');
  let playing = false;
  let startDuringLaunch = true;
  let launches = 0;
  let cancellations = 0;
  let quits = 0;
  const updater = new WindowsUpdates({
    folder, version: '1.0.14', log: (_label, error) => assert.fail(error),
    origin: () => 'http://local.test', busy: () => playing, idle: () => true,
    fetcher: async url => new Response(url.endsWith('/windows') ? signEntry(entry) : body),
    launchInstaller: async file => {
      assert(await matchesFile(file, entry));
      launches++;
      if (startDuringLaunch) {
        playing = true;
        updater.suspendDownload();
      }
      return () => { cancellations++; };
    },
    quit: () => { quits++; }
  });
  updater.publicKey = publicKey;
  await updater.run();
  assert.deepEqual({launches, cancellations, quits}, {launches: 1, cancellations: 1, quits: 0});
  assert.equal(fs.existsSync(path.join(folder, 'attempt.json')), false);
  assert.equal(updater.noticeState().phase, 'waiting-playback');
  startDuringLaunch = false;
  playing = false;
  await updater.run();
  assert.deepEqual({launches, cancellations, quits}, {launches: 2, cancellations: 1, quits: 1});
  assert.equal(updater.noticeState().phase, 'installing');
  await updater.noticeWrite;
});

test('starting music aborts a partial download and keeps the signed metadata for the next idle period', async t => {
  const folder = temp(t);
  const entry = release('1.0.15');
  let startedDownload;
  let interrupted = false;
  let playing = false;
  const download = new Promise(resolve => { startedDownload = resolve; });
  const updater = new WindowsUpdates({
    folder, version: '1.0.14', log: (_label, error) => assert.fail(error),
    origin: () => 'http://local.test', busy: () => playing, idle: () => false,
    fetcher: async (url, { signal }) => {
      if (url.endsWith('/windows')) return new Response(signEntry(entry));
      if (interrupted) return new Response(body);
      signal.addEventListener('abort', () => { interrupted = true; }, { once: true });
      const stream = new ReadableStream({
        start(controller) {
          controller.enqueue(Buffer.from(body.slice(0, 4)));
          startedDownload();
        }
      });
      return new Response(stream);
    }
  });
  updater.publicKey = publicKey;
  const pending = updater.run();
  await download;
  playing = true;
  updater.suspendDownload();
  await pending;
  assert(interrupted);
  assert.equal(updater.noticeState().phase, 'waiting-playback');
  assert(!fs.existsSync(path.join(folder, entry.filename)));
  assert(!fs.readdirSync(folder).some(name => name.endsWith('.partial')));
  playing = false;
  await updater.run();
  assert(await matchesFile(path.join(folder, entry.filename), entry));
  assert.equal(updater.noticeState().phase, 'waiting-idle');
  await updater.noticeWrite;
});
