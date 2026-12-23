'use strict';

const { verify } = require('node:crypto');

const MAX_MANIFEST = 8192;
const MAX_RELEASE = 512 * 1024 * 1024;
const VERSION = /^(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]{0,3})){2}$/;
const FILENAMES = {
  windows: version => `CineVault-Windows-Installation-${version}.exe`,
  android: (version, build) => `CineVault-Android-${version}-${build}.apk`
};

function compareVersions(left, right) {
  const a = left.split('.').map(Number);
  const b = right.split('.').map(Number);
  return a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
}

function validEntry(entry, channel) {
  return Object.hasOwn(FILENAMES, channel) && entry && entry.schema === 1 && entry.channel === channel
    && typeof entry.version === 'string' && VERSION.test(entry.version)
    && Number.isSafeInteger(entry.build) && (channel === 'windows' ? entry.build === 0 : entry.build > 0 && entry.build <= 2100000000)
    && typeof entry.sha256 === 'string' && /^[a-f0-9]{64}$/.test(entry.sha256)
    && Number.isSafeInteger(entry.bytes) && entry.bytes > 0 && entry.bytes <= MAX_RELEASE
    && entry.filename === FILENAMES[channel](entry.version, entry.build);
}

function readSignedRelease(raw, key, channel) {
  if (raw.length > MAX_MANIFEST) throw new Error('Manifeste trop volumineux');
  const envelope = JSON.parse(raw);
  if (typeof envelope.payload !== 'string' || typeof envelope.signature !== 'string') throw new Error('Manifeste incomplet');
  const payload = Buffer.from(envelope.payload, 'base64');
  const signature = Buffer.from(envelope.signature, 'base64');
  if (payload.toString('base64') !== envelope.payload || signature.toString('base64') !== envelope.signature
      || signature.length !== 384 || !verify('sha256', payload, key, signature)) {
    throw new Error('Manifeste non authentifié');
  }
  const entry = JSON.parse(payload);
  if (!validEntry(entry, channel)) throw new Error('Données de version invalides');
  return entry;
}

module.exports = { MAX_MANIFEST, MAX_RELEASE, FILENAMES, VERSION, compareVersions, validEntry, readSignedRelease };
