/* Read-only audio meter for lyric motion. The real audio output is never rerouted. */
(function (global) {
  'use strict';
  let current = null;
  const quiet = Object.freeze({available:false,intensity:0,activity:0,attack:0,brightness:0});
  const clamp = value => Math.max(0,Math.min(1,value));
  function stop() {
    const item = current; current = null;
    if (!item) return;
    item.stream?.removeEventListener('addtrack', item.wire);
    item.stream?.removeEventListener('removetrack', item.wire);
    try { item.source?.disconnect(); } catch (_) {}
    try { item.stream?.getTracks().forEach(track => track.stop()); } catch (_) {}
    try { item.context?.close()?.catch(() => {}); } catch (_) {}
  }
  async function start(audio) {
    if (!audio) return false;
    if (current?.audio === audio) {
      try { await current.context.resume(); } catch (_) {}
      return current?.context.state === 'running';
    }
    stop();
    const capture = audio.captureStream || audio.mozCaptureStream;
    const AudioContext = global.AudioContext || global.webkitAudioContext;
    if (!capture || !AudioContext) return false;
    const item = { audio, context: null, stream: null, source: null, analyser: null,
      level: 0, average: .035, vocalLevel: 0, vocalAverage: .035, stamp: 0, wiredTrack: null,
      mediaTime:null, intensity:0, activity:0, attack:0, brightness:0, delivery:quiet };
    current = item;
    try {
      item.context = new AudioContext();
      await item.context.resume();
      if (current !== item) { item.context.close().catch(() => {}); return false; }
      if (item.context.state !== 'running') { stop(); return false; }
      item.analyser = item.context.createAnalyser();
      item.analyser.fftSize = 1024;
      item.analyser.smoothingTimeConstant = .5;
      item.bytes = new Uint8Array(item.analyser.frequencyBinCount);
      item.wave = new Float32Array(item.analyser.fftSize);
      item.previous = new Float32Array(item.analyser.frequencyBinCount);
      item.stream = capture.call(audio);
      item.wire = () => {
        if (current !== item) return;
        const track = item.stream.getAudioTracks().find(track => track.readyState === 'live');
        if (track === item.wiredTrack) return;
        try { item.source?.disconnect(); } catch (_) {}
        item.source = null; item.wiredTrack = track || null;
        if (track) {
          // A captured stream is only tapped for analysis. Never connect it to
          // destination: doing so would double the music and alter its volume.
          item.source = item.context.createMediaStreamSource(new MediaStream([track]));
          item.source.connect(item.analyser);
        }
      };
      item.stream.addEventListener('addtrack', item.wire);
      item.stream.addEventListener('removetrack', item.wire);
      item.wire();
      return true;
    } catch (_) {
      if (current === item) stop();
      else try { item.context?.close()?.catch(() => {}); } catch (_) {}
      return false;
    }
  }
  function sample(audio) {
    const item = current;
    if (!item || item.audio !== audio || audio.paused || audio.ended || item.context.state !== 'running') return 0;
    const now = performance.now();
    if (now - item.stamp < 24) return item.level;
    const elapsed = item.stamp ? Math.min(.1, (now - item.stamp) / 1000) : .024;
    item.stamp = now;
    try {
      item.wire();
      if (!item.source) return 0;
      // Un saut ne transporte pas l'énergie du refrain vers un passage calme.
      const jumped = item.mediaTime != null && Math.abs(audio.currentTime-item.mediaTime-elapsed*(audio.playbackRate||1)) > .35;
      item.mediaTime = audio.currentTime;
      if (jumped) {item.level=0;item.vocalLevel=0;item.intensity=0;item.activity=0;item.attack=0;item.previous.fill(0);}
      item.analyser.getByteFrequencyData(item.bytes);
      let energy = 0;
      for (let i = 1; i < 18; i++) energy += (item.bytes[i] / 255) ** 2;
      energy = Math.sqrt(energy / 17);
      item.average += (energy - item.average) * (1 - Math.exp(-elapsed / 1.4));
      const target = Math.min(1, Math.max(0, (energy - item.average * .65) / Math.max(.16, item.average)));
      const rate = target > item.level ? .035 : .24;
      item.level += (target - item.level) * (1 - Math.exp(-elapsed / rate));
      // This is the energy of a frequency band, not isolated vocals or a word
      // detector. It only drives a gentle whole-line effect on untimed words.
      const binHz = item.context.sampleRate / item.analyser.fftSize;
      const first = Math.max(1, Math.ceil(300 / binHz));
      const last = Math.min(item.bytes.length - 1, Math.floor(3400 / binHz));
      let midEnergy = 0, bins = 0;
      for (let i = first; i <= last; i++) { midEnergy += (item.bytes[i] / 255) ** 2; bins++; }
      midEnergy = bins ? Math.sqrt(midEnergy / bins) : 0;
      item.vocalAverage += (midEnergy - item.vocalAverage) * (1 - Math.exp(-elapsed / 1.2));
      const midTarget = Math.min(1, Math.max(0, (midEnergy - item.vocalAverage * .5) / Math.max(.18, item.vocalAverage)));
      const midRate = midTarget > item.vocalLevel ? .028 : .18;
      item.vocalLevel += (midTarget - item.vocalLevel) * (1 - Math.exp(-elapsed / midRate));
      // Mesures du MIX : dynamique et attaques, jamais une émotion ou une voix
      // isolée. Les repères de paroles restent la seule horloge des mots.
      item.analyser.getFloatTimeDomainData(item.wave);
      let power=0,flux=0,body=0,bright=0;
      for (const value of item.wave) power+=value*value;
      const rms=Math.sqrt(power/item.wave.length), loudness=clamp((20*Math.log10(Math.max(.00001,rms))+48)/36);
      for(let i=first;i<=Math.min(item.bytes.length-1,Math.floor(6500/binHz));i++){
        const value=item.bytes[i]/255;
        body+=value;flux+=Math.max(0,value-item.previous[i]);
        if(i*binHz>=1800)bright+=value;
        item.previous[i]=value;
      }
      const activity=clamp((20*Math.log10(Math.max(.00001,rms))+62)/20);
      const drive=clamp(loudness*.82+clamp(midEnergy)*.18);
      item.intensity+=(drive-item.intensity)*(1-Math.exp(-elapsed/(drive>item.intensity ? .085 : .32)));
      item.activity+=(activity-item.activity)*(1-Math.exp(-elapsed/(activity>item.activity ? .035 : .14)));
      item.attack+=(clamp(flux/Math.max(1,body)*4)-item.attack)*(1-Math.exp(-elapsed/.075));
      item.brightness+=(clamp(bright/Math.max(.001,body))-item.brightness)*(1-Math.exp(-elapsed/.18));
      item.delivery=Object.freeze({available:true,intensity:item.intensity,activity:item.activity,attack:item.attack,brightness:item.brightness});
      return item.level;
    } catch (_) { return 0; }
  }
  function sampleVocal(audio) {
    sample(audio);
    const item = current;
    return item?.audio === audio && item.source && !audio.paused && !audio.ended && item.context.state === 'running' ? item.vocalLevel : 0;
  }
  function samplePerformance(audio) {
    sample(audio);
    const item=current;
    return item?.audio===audio && item.source && !audio.paused && !audio.ended && item.context.state==='running' ? item.delivery : quiet;
  }
  global.CvMusicPulse = { start, sample, sampleVocal, samplePerformance, stop };
  global.addEventListener('pagehide', stop);
})(window);
