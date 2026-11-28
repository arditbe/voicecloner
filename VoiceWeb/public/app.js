// ALTER in the browser. Talks to the local voice engine through serve.py (/api → 127.0.0.1:7863).

const $ = (selector) => document.querySelector(selector);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;

function h(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key === 'dataset') Object.assign(node.dataset, value);
    else if (key.startsWith('on')) node.addEventListener(key.slice(2), value);
    else if (key in node) node[key] = value;
    else node.setAttribute(key, value);
  }
  for (const child of children) if (child != null) node.append(child);
  return node;
}

// ---------------------------------------------------------------- catalog (matches the engine)

const STYLES = [
  { id: 'natural', label: 'Natural', take: 'natural', sample: "Hey, it's me. Just checking in, I hope your day is going great." },
  { id: 'happy', label: 'Happy', take: 'happy', sample: "We actually did it! I can't believe it worked on the very first try!" },
  { id: 'angry', label: 'Angry', take: 'angry', sample: "I've had it. This is the last time I'm cleaning up your mess, do you hear me?" },
  { id: 'sad', label: 'Sad', take: 'sad', sample: 'I waited by the window all night, but you never came home.' },
  { id: 'excited', label: 'Excited', take: 'hype', sample: "Oh my gosh, we're going to the concert tonight! Front row! Let's go!" },
  { id: 'scared', label: 'Scared', take: null, sample: "Did you hear that? Something's moving downstairs. Please tell me you locked the door." },
  { id: 'calm', label: 'Calm', take: null, sample: 'Take a slow breath in, and let it all go. Everything is going to be just fine.' },
  { id: 'surprised', label: 'Surprised', take: null, sample: 'Wait, what? You built this whole thing yourself? No way!' },
  { id: 'sinister', label: 'Sinister', take: null, sample: "Oh, don't worry. I already know exactly where you'll be tonight." },
  { id: 'flirty', label: 'Flirty', take: null, sample: 'So, are you going to keep staring, or are you going to say hi?' },
  { id: 'sarcastic', label: 'Sarcastic', take: null, sample: 'Oh great, another Monday. Exactly what I was hoping for.' },
  { id: 'sing', label: 'Sing', take: 'happy', perform: true, sample: "Under city lights we're dancing slow\nEvery star is shining just for you\nHold me close and never let me go\nTonight the whole wide world is new" },
  { id: 'rap', label: 'Rap', take: 'hype', perform: true, sample: "Woke up early had a vision made a plan\nNow I'm moving through the city with the mic in my hand\nThey said I couldn't do it now they all understand\nEvery single word I say is in demand" },
  { id: 'whisper', label: 'Whisper', take: 'whisper', perform: true, sample: 'Come closer. I have a secret, and nobody else can know.' },
  { id: 'robot', label: 'Robot', take: 'natural', perform: true, sample: 'Greetings, human. I have analyzed your schedule. You need more snacks.' },
];
const VERB = { sing: 'Sing', rap: 'Rap', whisper: 'Whisper' };

const TAKES = [
  { kind: 'natural', label: 'Natural', direction: 'Just talk like you normally do.',
    phrase: "Hey, it's me. I'm recording this so my Mac can learn how I really sound: the way I say my words, how fast I talk, all of it. I'm just going to keep talking normally for a few more seconds, like I'm telling a friend about my day." },
  { kind: 'happy', label: 'Happy', direction: 'Now say it like you just got amazing news.',
    phrase: "No way, are you serious? That's the best thing I've heard all week! I honestly can't stop smiling right now!" },
  { kind: 'angry', label: 'Angry', direction: "Say this one like you're furious.",
    phrase: "Are you kidding me? I told you three times already! Don't touch my stuff, and don't you dare blame this on me!" },
  { kind: 'sad', label: 'Sad', direction: 'Say it like your heart is breaking.',
    phrase: "I really thought it would work out this time... but it didn't. I guess some things just aren't meant to be." },
  { kind: 'whisper', label: 'Whisper', direction: "Whisper it, like it's a secret.", quiet: true,
    phrase: "Come closer... I have to tell you something, but nobody else can know. Promise me you'll keep it quiet." },
  { kind: 'hype', label: 'Hype', direction: "Bring the energy, like you're on stage.",
    phrase: "Let's go! Hands up, turn it all the way up, this is the moment we've been waiting for all night!" },
];
const GREETING = "Hey, it's me. Well, the digital version of me. Pretty wild, right?";

// ---------------------------------------------------------------- state

const state = {
  view: 'boot',
  voices: [],
  voiceId: localStorage.getItem('alter.voice'),
  style: 'natural',
  intensity: 0.8,
  profile: 'quality',
  melody: 'pop',
  singTempo: 0,
  rapTempo: 90,
  harmony: true,
  backing: true,
  reduceNoise: true,
  melodies: [
    { id: 'pop', label: 'Pop', bpm: 100 }, { id: 'ballad', label: 'Ballad', bpm: 72 },
    { id: 'lullaby', label: 'Lullaby', bpm: 84 }, { id: 'soul', label: 'Soul', bpm: 80 },
    { id: 'anthem', label: 'Anthem', bpm: 116 },
  ],
  clips: [],
  generating: false,
  speakCtl: null,
  setup: null,
};

const styleOf = (id) => STYLES.find((s) => s.id === id) || STYLES[0];
const currentVoice = () => state.voices.find((v) => v.id === state.voiceId);

// ---------------------------------------------------------------- engine API

async function api(path, { method = 'GET', json, body, headers = {}, signal } = {}) {
  const init = { method, headers: { ...headers }, signal };
  if (json !== undefined) {
    init.body = JSON.stringify(json);
    init.headers['Content-Type'] = 'application/json';
  } else if (body !== undefined) {
    init.body = body;
  }
  const res = await fetch('/api' + path, init);
  if (!res.ok) {
    let detail = `The voice engine answered with error ${res.status}.`;
    try {
      const data = await res.json();
      if (typeof data.detail === 'string') detail = data.detail;
      else if (Array.isArray(data.detail)) detail = data.detail.map((d) => d.msg).join(' ');
    } catch { /* not JSON */ }
    const error = new Error(detail);
    error.status = res.status;
    throw error;
  }
  return res;
}

/** /speak streams frames: uint32 json length, json, uint32 pcm length, float32 PCM (22.05 kHz mono). */
async function* frames(response) {
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = new Uint8Array(0);
  for (;;) {
    const { value, done } = await reader.read();
    if (value) {
      const merged = new Uint8Array(buffer.length + value.length);
      merged.set(buffer);
      merged.set(value, buffer.length);
      buffer = merged;
    }
    for (;;) {
      if (buffer.length < 4) break;
      const view = new DataView(buffer.buffer, buffer.byteOffset, buffer.byteLength);
      const jsonLength = view.getUint32(0, true);
      if (buffer.length < 8 + jsonLength) break;
      const pcmLength = view.getUint32(4 + jsonLength, true);
      const total = 8 + jsonLength + pcmLength;
      if (buffer.length < total) break;
      const meta = JSON.parse(decoder.decode(buffer.subarray(4, 4 + jsonLength)));
      const pcm = pcmLength ? new Float32Array(buffer.slice(8 + jsonLength, total).buffer) : null;
      buffer = buffer.slice(total);
      yield { meta, pcm };
    }
    if (done) break;
  }
}

function encodeWav(samples, rate) {
  const data = new ArrayBuffer(44 + samples.length * 2);
  const v = new DataView(data);
  const text = (offset, s) => { for (let i = 0; i < s.length; i++) v.setUint8(offset + i, s.charCodeAt(i)); };
  text(0, 'RIFF'); v.setUint32(4, 36 + samples.length * 2, true); text(8, 'WAVE');
  text(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
  v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
  text(36, 'data'); v.setUint32(40, samples.length * 2, true);
  for (let i = 0, o = 44; i < samples.length; i++, o += 2) {
    const s = Math.max(-1, Math.min(1, samples[i]));
    v.setInt16(o, s < 0 ? s * 32768 : s * 32767, true);
  }
  return new Blob([data], { type: 'audio/wav' });
}

// ---------------------------------------------------------------- audio

const RECORDER = `
class AlterRecorder extends AudioWorkletProcessor {
  constructor() { super(); this.block = new Float32Array(2048); this.n = 0; }
  process(inputs) {
    const channel = inputs[0] && inputs[0][0];
    if (channel) {
      for (let i = 0; i < channel.length; i++) {
        this.block[this.n++] = channel[i];
        if (this.n === this.block.length) { this.port.postMessage(this.block); this.block = new Float32Array(2048); this.n = 0; }
      }
    }
    return true;
  }
}
registerProcessor('alter-recorder', AlterRecorder);`;

const audio = {
  ctx: null,
  out: null,
  outAnalyser: null,
  inAnalyser: null,
  stream: null,
  source: null,
  recorder: null,
  sink: null,
  micOn: false,
  capturing: false,
  chunks: [],
  micDb: -100,
  micLevel: 0,
  outLevel: 0,
  scratch: new Float32Array(2048),
  deviceId: localStorage.getItem('alter.mic') || '',

  async context() {
    if (!this.ctx) {
      this.ctx = new AudioContext({ latencyHint: 'interactive' });
      this.out = this.ctx.createGain();
      this.outAnalyser = this.ctx.createAnalyser();
      this.outAnalyser.fftSize = 2048;
      this.outAnalyser.smoothingTimeConstant = 0.55;
      this.out.connect(this.outAnalyser);
      this.outAnalyser.connect(this.ctx.destination);
      // Previews of real recordings (not the alter) get their own route, so they draw in white.
      this.src = this.ctx.createGain();
      this.srcAnalyser = this.ctx.createAnalyser();
      this.srcAnalyser.fftSize = 2048;
      this.srcAnalyser.smoothingTimeConstant = 0.55;
      this.src.connect(this.srcAnalyser);
      this.srcAnalyser.connect(this.ctx.destination);
      const url = URL.createObjectURL(new Blob([RECORDER], { type: 'text/javascript' }));
      await this.ctx.audioWorklet.addModule(url);
    }
    if (this.ctx.state === 'suspended') await this.ctx.resume().catch(() => {});
    return this.ctx;
  },

  /** Opens the mic with the browser's voice processing off: it would make the clone sound processed. */
  async openMic() {
    await this.context();
    if (this.micOn) return;
    const constraints = { audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, channelCount: 1 } };
    if (this.deviceId) constraints.audio.deviceId = { exact: this.deviceId };
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia(constraints);
    } catch (error) {
      if (this.deviceId && (error.name === 'OverconstrainedError' || error.name === 'NotFoundError')) {
        this.deviceId = '';
        return this.openMic();
      }
      throw error;
    }
    this.stream = stream;
    this.source = this.ctx.createMediaStreamSource(stream);
    this.inAnalyser = this.ctx.createAnalyser();
    this.inAnalyser.fftSize = 2048;
    this.inAnalyser.smoothingTimeConstant = 0.5;
    this.recorder = new AudioWorkletNode(this.ctx, 'alter-recorder');
    this.recorder.port.onmessage = (event) => { if (this.capturing) this.chunks.push(event.data); };
    this.sink = this.ctx.createGain();
    this.sink.gain.value = 0;
    this.source.connect(this.inAnalyser);
    this.source.connect(this.recorder);
    this.recorder.connect(this.sink);
    this.sink.connect(this.ctx.destination);
    this.micOn = true;
    const settings = stream.getAudioTracks()[0]?.getSettings() || {};
    if (settings.deviceId) this.deviceId = settings.deviceId;
  },

  closeMic() {
    if (!this.micOn) return;
    this.stream?.getTracks().forEach((t) => t.stop());
    for (const node of [this.source, this.inAnalyser, this.recorder, this.sink]) node?.disconnect();
    this.stream = this.source = this.inAnalyser = this.recorder = this.sink = null;
    this.micOn = false;
    this.capturing = false;
    this.chunks = [];
    this.micDb = -100;
    this.micLevel = 0;
  },

  startCapture() { this.chunks = []; this.capturing = true; },

  stopCapture() {
    this.capturing = false;
    const total = this.chunks.reduce((n, c) => n + c.length, 0);
    const out = new Float32Array(total);
    let offset = 0;
    for (const chunk of this.chunks) { out.set(chunk, offset); offset += chunk.length; }
    this.chunks = [];
    return out;
  },

  rmsDb(analyser) {
    analyser.getFloatTimeDomainData(this.scratch);
    let sum = 0;
    for (let i = 0; i < this.scratch.length; i++) sum += this.scratch[i] * this.scratch[i];
    return 20 * Math.log10(Math.max(Math.sqrt(sum / this.scratch.length), 1e-7));
  },

  measure() {
    if (this.micOn && this.inAnalyser) {
      this.micDb = this.rmsDb(this.inAnalyser);
      const target = Math.max(0, Math.min(1, (this.micDb + 58) / 44));
      this.micLevel += (target - this.micLevel) * (target > this.micLevel ? 0.6 : 0.15);
    }
    if (this.outAnalyser) {
      const analyser = player.route === 'you' ? this.srcAnalyser : this.outAnalyser;
      const target = player.playing ? Math.max(0, Math.min(1, (this.rmsDb(analyser) + 50) / 40)) : 0;
      this.outLevel += (target - this.outLevel) * (target > this.outLevel ? 0.6 : 0.15);
    }
  },
};

/** Schedules streamed chunks back to back through the output analyser. */
const player = {
  sources: new Set(),
  next: 0,
  open: false,
  clip: null,
  route: 'alter',
  onIdle: () => {},

  get playing() { return this.sources.size > 0; },

  begin(route = 'alter') { this.stop(); this.open = true; this.route = route; },

  enqueue(samples, rate) {
    const ctx = audio.ctx;
    const buffer = ctx.createBuffer(1, samples.length, rate);
    buffer.copyToChannel(samples, 0);
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(this.route === 'you' ? audio.src : audio.out);
    const at = Math.max(ctx.currentTime + 0.05, this.next);
    source.start(at);
    this.next = at + buffer.duration;
    this.sources.add(source);
    source.onended = () => { this.sources.delete(source); this.check(); };
  },

  end() { this.open = false; this.check(); },

  check() {
    if (!this.open && this.sources.size === 0) {
      this.next = 0;
      this.clip = null;
      this.onIdle();
    }
  },

  stop() {
    this.open = false;
    for (const source of this.sources) {
      source.onended = null;
      try { source.stop(); } catch { /* already stopped */ }
    }
    this.sources.clear();
    this.next = 0;
    this.clip = null;
  },
};

// ---------------------------------------------------------------- the voice landscape

/**
 * The live spectrum of whoever is talking, laid down as ridgelines that recede into the
 * distance: your voice in white, your alter's in yellow. Each new row is drawn in front and
 * hides the rows behind it, so the voice builds a landscape you can watch scroll away.
 */
const terrain = {
  canvas: $('#terrain'),
  g: null,
  dpr: 1,
  W: 0,
  H: 0,
  ROWS: 58,
  BINS: 128,
  rows: [],
  frame: 0,
  front: 0.62,
  targetFront: 0.62,
  spectrum: null,
  map: null,
  mapKey: '',
  xs: null,
  ys: null,
  colors: { field: '#1c26cf', ink: '246,247,255', alter: '238,255,92' },

  init() {
    this.g = this.canvas.getContext('2d');
    this.xs = new Float32Array(this.BINS);
    this.ys = new Float32Array(this.BINS);
    for (let i = 0; i < this.ROWS; i++) this.rows.push({ v: this.idle(i * 0.05), kind: 'idle' });
    this.resize();
    addEventListener('resize', () => { this.resize(); this.relayout(); imp.items.forEach((item) => drawWave(item)); });
  },

  resize() {
    this.dpr = Math.min(2, devicePixelRatio || 1);
    this.W = this.canvas.width = Math.round(innerWidth * this.dpr);
    this.H = this.canvas.height = Math.round(innerHeight * this.dpr);
  },

  /** Keep the front ridge just above whatever the current screen shows. */
  relayout() {
    const content = document.querySelector('.view.on .content');
    if (!content) return;
    const top = content.getBoundingClientRect().top;
    this.targetFront = Math.max(0.28, Math.min(0.86, (top - 34) / innerHeight));
  },

  fromAnalyser(analyser) {
    const n = analyser.frequencyBinCount;
    const rate = audio.ctx.sampleRate;
    if (!this.spectrum || this.spectrum.length !== n) this.spectrum = new Float32Array(n);
    const key = n + ':' + rate;
    if (this.mapKey !== key) {
      this.map = [];
      for (let b = 0; b < this.BINS; b++) {
        const f0 = 70 * Math.pow(110, b / this.BINS);
        const f1 = 70 * Math.pow(110, (b + 1) / this.BINS);
        const k0 = Math.min(n - 1, Math.floor((f0 / (rate / 2)) * n));
        const k1 = Math.min(n - 1, Math.max(k0, Math.floor((f1 / (rate / 2)) * n)));
        this.map.push([k0, k1]);
      }
      this.mapKey = key;
    }
    analyser.getFloatFrequencyData(this.spectrum);
    const out = new Float32Array(this.BINS);
    for (let b = 0; b < this.BINS; b++) {
      let peak = -200;
      for (let k = this.map[b][0]; k <= this.map[b][1]; k++) peak = Math.max(peak, this.spectrum[k]);
      const v = Math.max(0, Math.min(1, (peak + 96) / 66));
      out[b] = Math.pow(v, 1.8);
    }
    for (let b = 1; b < this.BINS - 1; b++) out[b] = out[b] * 0.5 + (out[b - 1] + out[b + 1]) * 0.25;
    return out;
  },

  idle(t) {
    const out = new Float32Array(this.BINS);
    for (let b = 0; b < this.BINS; b++) {
      const u = b / (this.BINS - 1);
      out[b] = 0.025 + 0.06 * (0.5 + 0.5 * Math.sin(u * 9.5 + t * 0.6)) * (0.5 + 0.5 * Math.sin(u * 3.6 - t * 0.37 + 1.3));
    }
    return out;
  },

  thinking(t) {
    const out = this.idle(t);
    const c1 = 0.5 + 0.36 * Math.sin(t * 2.2);
    const c2 = 0.5 + 0.28 * Math.sin(t * 3.4 + 1.1);
    for (let b = 0; b < this.BINS; b++) {
      const u = b / (this.BINS - 1);
      out[b] += 0.5 * Math.exp(-((u - c1) ** 2) / 0.0022) + 0.28 * Math.exp(-((u - c2) ** 2) / 0.0009);
    }
    return out;
  },

  step(t) {
    this.frame++;
    if (this.frame % 2 === 0) {
      let kind = 'idle';
      let values;
      if (player.playing && player.route === 'you' && audio.outLevel > 0.015) {
        kind = 'you';
        values = this.fromAnalyser(audio.srcAnalyser);
      } else if (player.playing && audio.outLevel > 0.015) {
        kind = 'alter';
        values = this.fromAnalyser(audio.outAnalyser);
      } else if (state.generating) {
        kind = 'think';
        values = this.thinking(reduceMotion ? 0 : t);
      } else if (audio.micOn && audio.inAnalyser) {
        kind = 'you';
        values = this.fromAnalyser(audio.inAnalyser);
        const calm = this.idle(reduceMotion ? 0 : t);
        for (let b = 0; b < this.BINS; b++) values[b] = Math.max(values[b], calm[b] * 0.6);
      } else {
        values = this.idle(reduceMotion ? 0 : t);
      }
      const previous = this.rows[0];
      if (previous && previous.kind === kind) {
        for (let b = 0; b < this.BINS; b++) values[b] = values[b] * 0.72 + previous.v[b] * 0.28;
      }
      this.rows.unshift({ v: values, kind });
      if (this.rows.length > this.ROWS) this.rows.length = this.ROWS;
    }
    if (this.frame % 12 === 0) this.relayout();
    this.draw();
  },

  draw() {
    const { g, W, H, xs, ys } = this;
    this.front += (this.targetFront - this.front) * 0.08;
    g.fillStyle = this.colors.field;
    g.fillRect(0, 0, W, H);
    const horizon = Math.min(H * 0.2, 96 * this.dpr + H * 0.06);
    const front = H * this.front;
    if (front - horizon < 40 * this.dpr) return;
    const sMin = 1 / (1 + 2.8);
    for (let i = this.rows.length - 1; i >= 0; i--) {
      const row = this.rows[i];
      const d = i / (this.ROWS - 1);
      const s = 1 / (1 + 2.8 * d);
      const baseline = horizon + (front - horizon) * ((s - sMin) / (1 - sMin));
      const width = W * (0.44 + 0.8 * s);
      const x0 = (W - width) / 2;
      const amp = (front - horizon) * 0.7 * s;
      for (let b = 0; b < this.BINS; b++) {
        const u = b / (this.BINS - 1);
        const envelope = 0.12 + 0.88 * Math.pow(Math.sin(Math.PI * u), 0.7);
        xs[b] = x0 + u * width;
        ys[b] = baseline - row.v[b] * amp * envelope;
      }
      // Hide what's behind this ridge.
      g.beginPath();
      g.moveTo(xs[0], ys[0]);
      for (let b = 1; b < this.BINS; b++) g.lineTo(xs[b], ys[b]);
      g.lineTo(xs[this.BINS - 1], H);
      g.lineTo(xs[0], H);
      g.closePath();
      g.fillStyle = this.colors.field;
      g.fill();
      // Then draw the ridge itself.
      const fade = 0.14 + 0.86 * Math.pow(1 - d, 1.25);
      let rgb = this.colors.ink;
      let alpha = fade;
      if (row.kind === 'alter') rgb = this.colors.alter;
      else if (row.kind === 'think') { rgb = this.colors.alter; alpha *= 0.75; }
      else if (row.kind === 'idle') alpha *= 0.5;
      g.beginPath();
      g.moveTo(xs[0], ys[0]);
      for (let b = 1; b < this.BINS; b++) g.lineTo(xs[b], ys[b]);
      g.strokeStyle = `rgba(${rgb},${alpha.toFixed(3)})`;
      g.lineWidth = this.dpr * (0.7 + 1.6 * s);
      g.lineJoin = 'round';
      if (i < 2 && row.kind !== 'idle') {
        g.shadowColor = `rgba(${rgb},0.8)`;
        g.shadowBlur = 14 * this.dpr;
      }
      g.stroke();
      g.shadowBlur = 0;
    }
  },
};

// ---------------------------------------------------------------- views

const VIEWS = ['boot', 'name', 'setup', 'import', 'done', 'studio'];

function show(view) {
  state.view = view;
  document.body.dataset.view = view;
  for (const id of VIEWS) $('#' + id).classList.toggle('on', id === view);
  const studio = view === 'studio';
  $('#voiceSwitch').hidden = !studio || !currentVoice();
  $('#clipsToggle').hidden = !studio;
  if (!studio) { closeMenu(); closeClips(); }
  requestAnimationFrame(() => terrain.relayout());
}

function setEngine(kind, text) {
  const chip = $('#engine');
  chip.dataset.state = kind;
  chip.querySelector('span').textContent = text;
}

// ---------------------------------------------------------------- boot

async function boot() {
  show('boot');
  setEngine('starting', 'Starting');
  const started = performance.now();
  let failingSince = 0;
  for (;;) {
    try {
      const res = await fetch('/api/health');
      if (!res.ok) throw new Error('not up');
      const health = await res.json();
      failingSince = 0;
      if (health.error) return bootError(health.error);
      $('#bootStage').textContent = health.ready ? 'Ready.' : `${health.stage}…`;
      if (health.ready) {
        if (Array.isArray(health.melodies) && health.melodies.length) state.melodies = health.melodies;
        break;
      }
    } catch {
      failingSince ||= performance.now();
      $('#bootStage').textContent = 'Starting the voice engine…';
      if (performance.now() - failingSince > 240000) {
        return bootError("The voice engine didn't start. Its log is at ~/Library/Logs/VoiceCloner/engine.log.");
      }
    }
    await sleep(700);
  }
  setEngine('ready', 'Engine ready');
  await Promise.all([loadVoices(), loadClips()]);
  const wait = 2700 - (performance.now() - started);
  if (wait > 0) await sleep(wait);
  if (state.voices.some((v) => v.ready)) enterStudio(); else enterName();
  setInterval(watchEngine, 5000);
}

function bootError(message) {
  setEngine('offline', 'Engine offline');
  $('#bootStage').textContent = '';
  $('#bootErrorText').textContent = message;
  $('#bootError').hidden = false;
}

async function watchEngine() {
  try {
    const res = await fetch('/api/health');
    const health = res.ok ? await res.json() : null;
    if (health?.ready) setEngine('ready', 'Engine ready');
    else setEngine(health ? 'starting' : 'offline', health ? 'Starting' : 'Engine offline');
  } catch {
    setEngine('offline', 'Engine offline');
  }
}

// ---------------------------------------------------------------- voices

async function loadVoices() {
  try {
    const data = await (await api('/voices')).json();
    state.voices = data.voices.filter((v) => Object.keys(v.takes).length);
  } catch { /* keep what we have */ }
  if (!currentVoice()) state.voiceId = state.voices.find((v) => v.ready)?.id || state.voices[0]?.id || null;
  renderVoiceSwitch();
}

function upsertVoice(voice) {
  const i = state.voices.findIndex((v) => v.id === voice.id);
  if (i >= 0) state.voices[i] = voice; else state.voices.unshift(voice);
  renderVoiceSwitch();
}

function selectVoice(id) {
  state.voiceId = id;
  localStorage.setItem('alter.voice', id);
  renderVoiceSwitch();
  renderDeliveries();
}

function dots(voice) {
  const box = h('span', { className: 'dots', 'aria-hidden': 'true' });
  for (const take of TAKES) box.append(h('i', { className: voice.takes[take.kind] ? 'on' : '' }));
  return box;
}

function renderVoiceSwitch() {
  const voice = currentVoice();
  $('#voiceSwitch').hidden = state.view !== 'studio' || !voice;
  if (!voice) return;
  $('#voiceName').textContent = voice.name;
  $('#voiceDots').replaceWith(Object.assign(dots(voice), { id: 'voiceDots' }));
  $('#voiceSwitch').setAttribute('aria-label', `${voice.name}, ${Object.keys(voice.takes).length} of 6 takes. Change voice`);
}

// ---------------------------------------------------------------- microphone

function micError(error) {
  if (error?.name === 'NotAllowedError') return 'ALTER needs the microphone. Allow it for this page in the address bar, then try again.';
  if (error?.name === 'NotFoundError') return 'No microphone found. Plug one in and try again.';
  return error?.message || 'The microphone could not be opened.';
}

async function fillMics() {
  let devices = [];
  try { devices = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'audioinput'); } catch { return; }
  for (const select of [$('#micSelect'), $('#micSelect2')]) {
    select.replaceChildren(...devices.map((d, i) => h('option', { value: d.deviceId, textContent: d.label || `Microphone ${i + 1}` })));
    select.value = audio.deviceId || devices[0]?.deviceId || '';
  }
  const label = devices.find((d) => d.deviceId === audio.deviceId)?.label || '';
  const bluetooth = /airpods|bluetooth|beats|headset|buds/i.test(label);
  $('#micHint').textContent = bluetooth
    ? 'Bluetooth headsets record in call quality. The Mac’s own microphone gives a clearer voice.'
    : 'Say something. The landscape is listening.';
}

async function switchMic(deviceId) {
  audio.deviceId = deviceId;
  localStorage.setItem('alter.mic', deviceId);
  audio.closeMic();
  try {
    await audio.openMic();
    await fillMics();
    if (state.setup && ['listening', 'recording', 'rejected'].includes(state.setup.phase)) state.setup.listen();
  } catch (error) {
    showNameError(micError(error));
  }
}

// ---------------------------------------------------------------- new voice

function enterName() {
  stopSpeaking(true);
  show('name');
  $('#nameInput').value = '';
  $('#nameBack').hidden = !state.voices.some((v) => v.ready);
  $('#nameError').hidden = true;
  $('#nameInput').focus();
  audio.openMic().then(fillMics).catch((error) => showNameError(micError(error)));
}

function showNameError(message) {
  $('#nameError').textContent = message;
  $('#nameError').hidden = false;
}

async function startSetup() {
  const button = $('#startSetup');
  if (button.disabled) return;
  button.disabled = true;
  $('#nameError').hidden = true;
  try {
    await audio.openMic();
    const name = $('#nameInput').value.trim() || 'My voice';
    const voice = await (await api('/voices', { method: 'POST', json: { name } })).json();
    upsertVoice(voice);
    beginSetup(voice, TAKES, false);
  } catch (error) {
    showNameError(error.name ? micError(error) : error.message);
  } finally {
    button.disabled = false;
  }
}

// ---------------------------------------------------------------- hands-free recording

class Setup {
  constructor(voice, steps, single) {
    this.voiceId = voice.id;
    this.voiceName = voice.name;
    this.steps = steps;
    this.single = single;
    this.index = 0;
    this.done = new Set(Object.keys(voice.takes));
    this.phase = 'listening';
    this.heard = 0;
    this.message = '';
    this.warnings = [];
    this.timer = null;
    this.advance = null;
  }

  get step() { return this.steps[Math.min(this.index, this.steps.length - 1)]; }
  get isLast() { return this.index >= this.steps.length - 1; }
  get canSkip() { return this.step.kind !== 'natural' || this.done.has('natural'); }

  set(phase) {
    this.phase = phase;
    document.body.dataset.recording = String(phase === 'recording');
    renderSetup();
  }

  stopTimers() {
    clearInterval(this.timer);
    clearTimeout(this.advance);
    this.timer = null;
    this.advance = null;
  }

  async listen() {
    this.stopTimers();
    this.heard = 0;
    try { await audio.openMic(); } catch (error) { return this.reject(micError(error)); }
    audio.startCapture();
    this.set('listening');
    const opened = performance.now();
    const calibration = [];
    let floor = -60;
    let speechStart = 0;
    let lastLoud = opened;
    this.timer = setInterval(() => {
      const now = performance.now();
      const db = audio.micDb;
      if (now - opened < 350) {
        calibration.push(db);
        calibration.sort((a, b) => a - b);
        floor = Math.min(calibration[calibration.length >> 1], -48);
        return;
      }
      const threshold = this.step.quiet ? Math.max(floor + 7, -58) : Math.max(floor + 12, -48);
      if (db > threshold) {
        lastLoud = now;
        if (!speechStart) { speechStart = now; this.set('recording'); }
      }
      if (speechStart) {
        this.heard = (now - speechStart) / 1000;
        const seconds = $('#setupStatus .secs');
        if (seconds) seconds.textContent = `${this.heard.toFixed(1)} s`;
        const silence = (now - lastLoud) / 1000;
        if ((this.heard > 2.5 && silence > 1.6) || this.heard > 22) this.finish();
      } else if (now - opened > 30000) {
        audio.stopCapture();
        this.reject("I didn't hear anything. Check the microphone below, then try again.");
      }
    }, 50);
  }

  async finish() {
    this.stopTimers();
    const samples = audio.stopCapture();
    const rate = audio.ctx.sampleRate;
    if (samples.length < rate / 2) return this.reject('That was too short. Read the whole line out loud.');
    this.set('checking');
    const kind = this.step.kind;
    try {
      const res = await api(`/voices/${this.voiceId}/takes/${kind}`, {
        method: 'POST', body: encodeWav(samples, Math.round(rate)), headers: { 'Content-Type': 'audio/wav' },
      });
      const result = await res.json();
      upsertVoice(result.voice);
      this.done.add(kind);
      this.warnings = result.warnings || [];
      this.set('accepted');
      if (!this.warnings.length) {
        this.advance = setTimeout(() => {
          if (this.phase === 'accepted' && this.step.kind === kind) this.next();
        }, 1500);
      }
    } catch (error) {
      this.reject(error.message);
    }
  }

  next() {
    this.stopTimers();
    if (this.isLast) {
      audio.stopCapture();
      if (this.single) finishSetup(false);
      else { this.set('finished'); showDone(); }
      return;
    }
    this.index += 1;
    this.listen();
  }

  skip() {
    audio.stopCapture();
    this.next();
  }

  reject(message) {
    this.stopTimers();
    this.message = message;
    this.set('rejected');
  }

  cancel() {
    this.stopTimers();
    audio.stopCapture();
    document.body.dataset.recording = 'false';
  }
}

function beginSetup(voice, steps, single) {
  stopSpeaking(true);
  state.setup?.cancel();
  state.setup = new Setup(voice, steps, single);
  show('setup');
  fillMics();
  state.setup.listen();
}

function renderSetup() {
  const s = state.setup;
  if (!s) return;
  const step = s.step;
  const list = $('#takeSteps');
  list.hidden = s.single;
  list.replaceChildren(...s.steps.map((t, i) => {
    const classes = [];
    if (s.done.has(t.kind)) classes.push('done');
    if (i === s.index) classes.push('now');
    if (i === s.index && s.phase === 'recording') classes.push('live');
    return h('li', { className: classes.join(' '), textContent: t.label, 'aria-current': i === s.index ? 'step' : 'false' });
  }));
  $('#direction').textContent = s.single ? `Replacing the ${step.label.toLowerCase()} take for ${s.voiceName}. ${step.direction}` : step.direction;
  const line = $('#setupLine');
  line.textContent = step.phrase;
  line.classList.toggle('long', step.phrase.length > 150);

  const status = $('#setupStatus');
  const parts = [];
  switch (s.phase) {
    case 'listening':
      parts.push(h('span', { textContent: 'Read it out loud when you’re ready. Recording starts and stops by itself.' }));
      break;
    case 'recording':
      parts.push(h('span', { className: 'rec', textContent: 'Recording' }),
        h('span', { className: 'secs', textContent: `${s.heard.toFixed(1)} s` }),
        h('button', { className: 'ghost small', type: 'button', textContent: 'Done', onclick: () => s.finish() }));
      break;
    case 'checking':
      parts.push(h('span', { textContent: 'Checking the take…' }));
      break;
    case 'accepted':
      if (!s.warnings.length) {
        parts.push(h('span', { className: 'ok', textContent: 'Saved.' }), h('span', { textContent: s.isLast ? '' : 'Next line coming up.' }));
      } else {
        parts.push(h('span', { className: 'warn', textContent: s.warnings.join(' ') }),
          h('button', { className: 'primary', type: 'button', textContent: s.isLast ? 'Keep it and finish' : 'Keep this take', onclick: () => s.next() }),
          h('button', { className: 'ghost', type: 'button', textContent: 'Record again', onclick: () => s.listen() }));
      }
      break;
    case 'rejected':
      parts.push(h('span', { className: 'warn', textContent: s.message }),
        h('button', { className: 'primary', type: 'button', textContent: 'Try again', onclick: () => s.listen() }));
      break;
    default:
      break;
  }
  status.replaceChildren(...parts);
  $('#skipTake').hidden = !s.canSkip || s.single;
  $('#skipTake').disabled = s.phase === 'checking';
  $('#cancelSetup').disabled = s.phase === 'checking';   // the take is uploading into this voice
}

function showDone() {
  const s = state.setup;
  audio.closeMic();
  const missing = s.steps.length - s.done.size;
  $('#doneTitle').textContent = `${s.voiceName} is ready.`;
  $('#doneText').textContent = missing === 0
    ? 'All six takes are in, so every mood uses your own reading.'
    : `${s.done.size} of ${s.steps.length} takes recorded. You can add the other ${missing === 1 ? 'one' : missing} from the voice menu any time.`;
  show('done');
  $('#hearAlter').focus();
}

function finishSetup(greet) {
  const id = state.setup?.voiceId || state.doneVoiceId;
  state.setup = null;
  state.doneVoiceId = null;
  document.body.dataset.recording = 'false';
  if (id) selectVoice(id);
  enterStudio();
  if (greet) {
    pickStyle('natural');
    $('#script').value = GREETING;
    autosize();
    speak();
  }
}

async function cancelSetup() {
  const s = state.setup;
  if (!s) return;
  s.cancel();
  state.setup = null;
  const voice = state.voices.find((v) => v.id === s.voiceId);
  if (!s.single && (!voice || !Object.keys(voice.takes).length)) {
    try { await api(`/voices/${s.voiceId}`, { method: 'DELETE' }); } catch { /* already gone */ }
    state.voices = state.voices.filter((v) => v.id !== s.voiceId);
  }
  if (!currentVoice()) state.voiceId = state.voices[0]?.id || null;
  if (state.voices.some((v) => v.ready)) enterStudio(); else enterName();
}

// ---------------------------------------------------------------- studio

function enterStudio() {
  audio.closeMic();
  show('studio');
  renderDeliveries();
  renderOptions();
  renderVoiceSwitch();
  updateScript();
  updateSpeak();
  $('#script').focus();
}

function renderDeliveries() {
  const voice = currentVoice();
  const box = $('#deliveries');
  const button = (style) => h('button', {
    className: 'delivery', type: 'button', role: 'radio', 'aria-checked': String(style.id === state.style),
    title: style.take && style.take !== 'natural' && voice?.takes[style.take] ? `Uses your own ${style.take} take` : style.label,
    onclick: () => pickStyle(style.id),
  }, style.label, style.take && style.take !== 'natural' && voice?.takes[style.take] ? h('span', { className: 'own' }) : null);
  box.replaceChildren(
    ...STYLES.filter((s) => !s.perform).map(button),
    h('span', { className: 'sep', 'aria-hidden': 'true' }),
    ...STYLES.filter((s) => s.perform).map(button),
  );
}

function pickStyle(id) {
  const script = $('#script');
  if (STYLES.some((s) => s.sample === script.value.trim()) || script.value.trim() === GREETING) script.value = '';
  state.style = id;
  renderDeliveries();
  renderOptions();
  updateScript();
  updateSpeak();
}

function renderOptions() {
  const id = state.style;
  const box = $('#options');
  const items = [];
  const range = (label, min, max, step, value, format, onInput) => {
    const out = h('span', { className: 'value', textContent: format(value) });
    const input = h('input', { type: 'range', min, max, step, value, 'aria-label': label, oninput: (e) => { onInput(Number(e.target.value)); out.textContent = format(Number(e.target.value)); } });
    return h('label', {}, label, input, out);
  };
  const check = (label, value, onChange, title) =>
    h('label', { title: title || '' }, h('input', { type: 'checkbox', checked: value, onchange: (e) => onChange(e.target.checked) }), label);
  const select = (label, options, value, onChange) =>
    h('label', {}, label, h('select', { onchange: (e) => onChange(e.target.value) },
      ...options.map(([v, text]) => h('option', { value: v, textContent: text, selected: v === value }))));

  if (id === 'sing') {
    const melody = state.melodies.find((m) => m.id === state.melody) || state.melodies[0];
    items.push(select('Melody', state.melodies.map((m) => [m.id, m.label]), state.melody, (v) => { state.melody = v; state.singTempo = 0; renderOptions(); }));
    items.push(range('Tempo', 60, 140, 1, state.singTempo || melody.bpm, (v) => `${v}`, (v) => { state.singTempo = v; }));
    items.push(check('Harmony', state.harmony, (v) => { state.harmony = v; }));
    items.push(check('Music', state.backing, (v) => { state.backing = v; }));
  } else if (id === 'rap') {
    items.push(range('Tempo', 70, 130, 1, state.rapTempo, (v) => `${v}`, (v) => { state.rapTempo = v; }));
    items.push(check('Beat', state.backing, (v) => { state.backing = v; }));
  } else if (id !== 'natural') {
    items.push(range('Intensity', 0.2, 1, 0.05, state.intensity, (v) => `${Math.round(v * 100)}%`, (v) => { state.intensity = v; }));
  }
  items.push(select('Quality', [['quality', 'Best'], ['fast', 'Fast'], ['realtime', 'Realtime']], state.profile, (v) => { state.profile = v; }));
  if (id !== 'whisper') items.push(check('Hum filter', state.reduceNoise, (v) => { state.reduceNoise = v; }, 'Removes low background hum from the generated voice'));
  box.replaceChildren(...items);
}

function updateScript() {
  const style = styleOf(state.style);
  $('#script').placeholder = style.sample;
  autosize();
}

function autosize() {
  const area = $('#script');
  area.style.height = 'auto';
  area.style.height = `${area.scrollHeight}px`;
  terrain.relayout();
}

const busy = () => state.generating || player.playing;

function updateSpeak() {
  const button = $('#speak');
  const stop = busy();
  button.classList.toggle('stop', stop);
  $('#speakLabel').textContent = stop ? 'Stop' : VERB[state.style] || 'Speak';
  button.querySelector('kbd').textContent = stop ? 'esc' : '⌘↵';
}

function setStatus(text, error = false) {
  const status = $('#studioStatus');
  status.textContent = text;
  status.classList.toggle('error-text', error);
}

async function speak() {
  if (busy()) { stopSpeaking(); return; }
  const voice = currentVoice();
  if (!voice) { setStatus('Make a voice first. Use New voice in the voice menu.', true); return; }
  const style = styleOf(state.style);
  let text = $('#script').value.trim() || style.sample;
  if (state.style === 'sing' || state.style === 'rap') text = text.replace(/\s*\/\s*/g, '\n');
  await audio.context();
  stopSpeaking(true);
  const controller = new AbortController();
  state.speakCtl = controller;
  state.generating = true;
  updateSpeak();
  setStatus(`Warming up ${voice.name}…`);
  const melody = state.melodies.find((m) => m.id === state.melody);
  const realtimePerformance = (state.style === 'sing' || state.style === 'rap') && state.profile === 'realtime';
  const body = {
    voice_id: voice.id, text, style: state.style, intensity: state.intensity,
    profile: realtimePerformance ? 'fast' : state.profile, seed: null, melody: state.melody,
    bpm: state.style === 'rap' ? Math.round(state.rapTempo) : state.style === 'sing' && state.singTempo && state.singTempo !== melody?.bpm ? Math.round(state.singTempo) : null,
    harmony: state.harmony, backing: state.backing, reduce_noise: state.reduceNoise,
  };
  try {
    const res = await api('/speak', { method: 'POST', json: body, signal: controller.signal });
    player.begin();
    for await (const { meta, pcm } of frames(res)) {
      if (controller.signal.aborted) break;
      if (meta.type === 'status') {
        setStatus(meta.message === 'Speaking' ? 'Your alter is working on it…' : `${meta.message}…`);
      } else if (meta.type === 'chunk' && pcm) {
        player.enqueue(pcm, 22050);
        document.body.dataset.speaking = 'true';
        if (!$('#studioStatus').classList.contains('error-text')) setStatus('Speaking.');
        updateSpeak();
      } else if (meta.type === 'done') {
        setStatus(`Saved to clips. ${meta.status}.`);
        loadClips();
      } else if (meta.type === 'error') {
        setStatus(meta.message, true);
      }
    }
  } catch (error) {
    if (error.name !== 'AbortError') setStatus(error.message, true);
  } finally {
    if (state.speakCtl === controller) {
      state.speakCtl = null;
      state.generating = false;
      player.end();
      updateSpeak();
    }
  }
}

function stopSpeaking(quiet = false) {
  const wasBusy = busy();
  state.speakCtl?.abort();
  state.speakCtl = null;
  state.generating = false;
  player.stop();
  document.body.dataset.speaking = 'false';
  updateSpeak();
  markPlayingClip();
  if (wasBusy && !quiet) setStatus('Stopped.');
}

player.onIdle = () => {
  document.body.dataset.speaking = 'false';
  updateSpeak();
  markPlayingClip();
  if (imp.previewing) stopPreview();
};

// ---------------------------------------------------------------- clips

async function loadClips() {
  try {
    state.clips = (await (await fetch('/clips')).json()).clips || [];
  } catch {
    state.clips = [];
  }
  renderClips();
}

const PLAY = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M3 1.5v9l7.5-4.5z" fill="currentColor"/></svg>';
const STOP = '<svg viewBox="0 0 12 12" aria-hidden="true"><rect x="2" y="2" width="8" height="8" rx="1" fill="currentColor"/></svg>';

function renderClips() {
  $('#clipCount').textContent = state.clips.length ? String(state.clips.length) : '';
  $('#clipsEmpty').hidden = state.clips.length > 0;
  const total = state.clips.length;
  $('#clipList').replaceChildren(...state.clips.map((clip, i) => {
    const play = h('button', { className: 'play', type: 'button', 'aria-label': `Play clip ${total - i}`, onclick: () => toggleClip(clip) });
    play.innerHTML = PLAY;
    return h('li', { className: 'clip', dataset: { name: clip.name } },
      h('span', { className: 'n', textContent: String(total - i) }),
      h('span', { className: 'text', textContent: clip.text.replace(/\n/g, ' / '), title: clip.text }),
      play,
      h('span', { className: 'meta' },
        `${styleOf(clip.style).label}, ${Number(clip.seconds).toFixed(1)} s${clip.voice_name ? `, ${clip.voice_name}` : ''}`,
        h('a', { href: `/clips/${encodeURIComponent(clip.name)}`, download: clip.name, textContent: 'Download' })));
  }));
  markPlayingClip();
}

function markPlayingClip() {
  for (const row of document.querySelectorAll('.clip')) {
    const playing = player.clip === row.dataset.name && player.playing;
    row.classList.toggle('playing', playing);
    row.querySelector('.play').innerHTML = playing ? STOP : PLAY;
  }
}

async function toggleClip(clip) {
  if (player.clip === clip.name && player.playing) { stopSpeaking(true); return; }
  stopSpeaking(true);
  await audio.context();
  try {
    const data = await (await fetch(`/clips/${encodeURIComponent(clip.name)}`)).arrayBuffer();
    const decoded = await audio.ctx.decodeAudioData(data);
    player.begin();
    player.enqueue(decoded.getChannelData(0), decoded.sampleRate);
    player.clip = clip.name;
    player.end();
    document.body.dataset.speaking = 'false';
    markPlayingClip();
    updateSpeak();
  } catch {
    setStatus('That clip could not be played.', true);
  }
}

function openClips() {
  closeMenu();
  $('#clips').classList.add('open');
  $('#clips').setAttribute('aria-hidden', 'false');
  $('#clipsToggle').setAttribute('aria-expanded', 'true');
  loadClips();
}

function closeClips() {
  $('#clips').classList.remove('open');
  $('#clips').setAttribute('aria-hidden', 'true');
  $('#clipsToggle').setAttribute('aria-expanded', 'false');
}

// ---------------------------------------------------------------- voice menu

function openMenu() {
  closeClips();
  renderMenu();
  $('#voiceMenu').hidden = false;
  $('#voiceSwitch').setAttribute('aria-expanded', 'true');
  $('#voiceMenu').scrollTop = 0;
  $('#voiceMenu').querySelector('#voiceList button')?.focus();
}

function closeMenu() {
  $('#voiceMenu').hidden = true;
  $('#voiceSwitch').setAttribute('aria-expanded', 'false');
}

function renderMenu() {
  const voice = currentVoice();
  $('#voiceList').replaceChildren(...state.voices.map((v) => h('button', {
    type: 'button', role: 'menuitemradio', 'aria-checked': String(v.id === state.voiceId),
    onclick: () => { selectVoice(v.id); closeMenu(); },
  }, h('span', { textContent: v.name }), dots(v))));
  if (!voice) { $('#voiceTakes').replaceChildren(); return; }
  $('#voiceTakes').replaceChildren(
    h('div', { className: 'label', textContent: `Takes for ${voice.name}` }),
    ...TAKES.map((take) => h('div', { className: 'take' },
      h('span', { textContent: voice.takes[take.kind] ? `${take.label}, ${voice.takes[take.kind].seconds.toFixed(1)} s` : `${take.label}, not recorded` }),
      h('button', { type: 'button', role: 'menuitem', textContent: voice.takes[take.kind] ? 'Redo' : 'Record',
        onclick: () => { closeMenu(); beginSetup(voice, [take], true); } }))));
}

async function renameVoice() {
  const voice = currentVoice();
  if (!voice) return;
  const section = $('#voiceList');
  const input = h('input', { className: 'big-input', value: voice.name, maxLength: 60, 'aria-label': 'New name' });
  input.style.cssText = 'font-size:22px;margin:4px 0 6px;padding:4px 12px 8px;';
  section.replaceChildren(input);
  input.focus();
  input.select();
  input.addEventListener('keydown', async (event) => {
    if (event.key === 'Escape') { event.stopPropagation(); renderMenu(); }
    if (event.key !== 'Enter') return;
    const name = input.value.trim();
    if (name && name !== voice.name) {
      try { upsertVoice(await (await api(`/voices/${voice.id}`, { method: 'PATCH', json: { name } })).json()); } catch (error) { setStatus(error.message, true); }
    }
    renderMenu();
  });
}

async function deleteVoice() {
  const voice = currentVoice();
  if (!voice || !confirm(`Delete ${voice.name}? Its recorded takes are removed. Clips you already made are kept.`)) return;
  try {
    await api(`/voices/${voice.id}`, { method: 'DELETE' });
    state.voices = state.voices.filter((v) => v.id !== voice.id);
    state.voiceId = state.voices[0]?.id || null;
    closeMenu();
    if (state.voices.length) { renderVoiceSwitch(); renderDeliveries(); } else enterName();
  } catch (error) {
    setStatus(error.message, true);
  }
}

// ---------------------------------------------------------------- clone from recordings

const IMPORT_RATE = 22050;
const IMPORT_SECONDS = 14;
const imp = { items: [], busy: false, previewing: null, previewAt: 0, previewFrom: 0, seq: 0 };

function clock(t) {
  const m = Math.floor(t / 60);
  return `${m}:${(t - m * 60).toFixed(1).padStart(4, '0')}`;
}

/** Any audio or video file to mono 22.05 kHz samples (first 30 minutes). */
async function decodeRecording(file) {
  if (file.size > 700 * 1024 * 1024) throw new Error('That file is larger than 700 MB.');
  const ctx = new OfflineAudioContext(1, 1, IMPORT_RATE);
  let buffer;
  try {
    buffer = await ctx.decodeAudioData(await file.arrayBuffer());
  } catch {
    // Formats the browser can't open (some video codecs, opus in mov…) go through ffmpeg on this Mac.
    const res = await fetch('/decode', { method: 'POST', body: file, headers: { 'X-Filename': encodeURIComponent(file.name) } });
    if (!res.ok) {
      let detail = 'That file has no audio ALTER can read.';
      try { detail = (await res.json()).detail || detail; } catch { /* not JSON */ }
      throw new Error(detail);
    }
    buffer = await ctx.decodeAudioData(await res.arrayBuffer());
  }
  const n = Math.min(buffer.length, IMPORT_RATE * 1800);
  const out = new Float32Array(n);
  for (let c = 0; c < buffer.numberOfChannels; c++) {
    const data = buffer.getChannelData(c);
    for (let i = 0; i < n; i++) out[i] += data[i] / buffer.numberOfChannels;
  }
  return out;
}

/**
 * Finds the 14 seconds with the most talking. Talking rises and falls with every syllable
 * (6–9 dB between frames 40 ms apart); singing over music or a noise bed barely moves (2–3 dB),
 * so each speech frame counts by how talk-like the second around it is. Distortion costs extra.
 */
function analyze(s) {
  const hop = Math.round(IMPORT_RATE * 0.02);
  const n = Math.floor(s.length / hop);
  if (n <= 100) return null;
  const db = new Float64Array(n);
  const clipped = new Uint8Array(n);
  for (let i = 0; i < n; i++) {
    let sum = 0;
    let peak = 0;
    for (let j = i * hop, end = j + hop; j < end; j++) {
      const v = s[j];
      sum += v * v;
      const a = v < 0 ? -v : v;
      if (a > peak) peak = a;
    }
    db[i] = 20 * Math.log10(Math.sqrt(sum / hop) + 1e-9);
    clipped[i] = peak > 0.985 ? 1 : 0;
  }
  const sorted = Float64Array.from(db).sort();
  const noise = Math.max(-90, sorted[Math.floor(n / 10)]);
  const loud = sorted[Math.min(n - 1, Math.floor(n * 0.97))];
  const threshold = Math.max(noise + 9, loud - 32, -62);
  const prefix = new Int32Array(n + 1);
  const clipPrefix = new Int32Array(n + 1);
  const swingPrefix = new Float64Array(n + 1);
  for (let i = 0; i < n; i++) {
    const speech = db[i] > threshold;
    prefix[i + 1] = prefix[i] + (speech ? 1 : 0);
    clipPrefix[i + 1] = clipPrefix[i] + clipped[i];
    swingPrefix[i + 1] = swingPrefix[i] + (speech && i >= 2 ? Math.min(20, Math.abs(db[i] - db[i - 2])) : 0);
  }
  if (prefix[n] < 100) return null;                       // under 2 s of speech
  const talkPrefix = new Float64Array(n + 1);
  for (let i = 0; i < n; i++) {
    let weight = 0;
    if (prefix[i + 1] > prefix[i]) {
      const lo = Math.max(0, i - 25);
      const hi = Math.min(n, i + 25);
      const swing = (swingPrefix[hi] - swingPrefix[lo]) / Math.max(1, prefix[hi] - prefix[lo]);
      const talky = Math.min(1, swing / 6);
      weight = talky * talky;
    }
    talkPrefix[i + 1] = talkPrefix[i] + weight;
  }
  const win = Math.min(n, Math.round(IMPORT_SECONDS / 0.02));
  let best = 0;
  let bestScore = -Infinity;
  for (let a = 0; a <= n - win; a += 5) {
    const score = (talkPrefix[a + win] - talkPrefix[a]) * 4 - (clipPrefix[a + win] - clipPrefix[a]) * 12;
    if (score > bestScore) { bestScore = score; best = a; }
  }
  let a = best;
  while (a < best + win - 1 && talkPrefix[a + 1] - talkPrefix[a] < 0.12) a++;   // start on talking
  a = Math.max(0, a - 8);
  return { start: a * 0.02, length: Math.min(win, n - a) * 0.02, prefix };
}

function peaksOf(s, buckets = 2400) {
  const size = Math.max(1, Math.floor(s.length / buckets));
  const out = new Float32Array(Math.ceil(s.length / size));
  for (let b = 0, i = 0; i < s.length; b++, i += size) {
    let m = 0;
    for (let j = i, end = Math.min(s.length, i + size); j < end; j++) {
      const v = s[j] < 0 ? -s[j] : s[j];
      if (v > m) m = v;
    }
    out[b] = m;
  }
  return out;
}

function enterImport() {
  stopSpeaking(true);
  audio.closeMic();
  show('import');
  $('#importError').hidden = true;
  $('#importBack').textContent = state.voices.some((v) => v.ready) ? 'Back to the studio' : 'Back';
  renderRecordings();
  updateImportButton();
  if (!$('#importName').value) $('#importName').focus();
}

function leaveImport() {
  if (imp.busy) return;
  stopPreview();
  imp.items = [];
  $('#consent').checked = false;
  $('#importName').value = '';
  if (state.voices.some((v) => v.ready)) enterStudio(); else enterName();
}

function showImportError(message) {
  $('#importError').textContent = message;
  $('#importError').hidden = false;
}

function updateImportButton() {
  const button = $('#importGo');
  button.disabled = imp.busy || !$('#consent').checked || !imp.items.some((i) => i.samples && !i.failed);
  button.textContent = imp.busy ? 'Cloning…' : 'Clone this voice';
}

async function addRecordings(files) {
  $('#importError').hidden = true;
  for (const file of files) {
    if (imp.items.length >= TAKES.length) {
      showImportError('Six recordings is the most a voice uses: one for each mood.');
      break;
    }
    const used = new Set(imp.items.map((i) => i.kind));
    const item = {
      id: ++imp.seq, name: file.name, kind: TAKES.find((t) => !used.has(t.kind))?.kind || 'natural',
      samples: null, peaks: null, prefix: null, start: 0, length: 0,
      status: 'Listening through it…', statusKind: '', loading: true, failed: false,
    };
    imp.items.push(item);
    renderRecordings();
    try {
      const samples = await decodeRecording(file);
      const result = analyze(samples);
      if (!result) throw new Error('No clear speech found. Use a recording where one person talks.');
      Object.assign(item, { samples, peaks: peaksOf(samples), prefix: result.prefix, start: result.start, length: result.length, status: '' });
    } catch (error) {
      Object.assign(item, { status: error.message, statusKind: 'bad', failed: true });
    }
    item.loading = false;
    renderRecordings();
    updateImportButton();
  }
}

function setItemStatus(item, text, kind) {
  item.status = text;
  item.statusKind = kind;
  if (item.statusEl) {
    item.statusEl.textContent = text;
    item.statusEl.className = `rec-status ${kind}`;
  }
}

function renderRecordings() {
  $('#recordings').replaceChildren(...imp.items.map(recordingRow));
  for (const item of imp.items) drawWave(item);
  terrain.relayout();
}

function recordingRow(item) {
  const select = h('select', {
    'aria-label': `Mood for ${item.name}`, disabled: imp.busy || item.failed,
    onchange: (e) => { item.kind = e.target.value; $('#importError').hidden = true; },
  }, ...TAKES.map((t) => h('option', { value: t.kind, textContent: t.kind === 'natural' ? 'Natural (the voice)' : t.label, selected: t.kind === item.kind })));
  item.listenEl = h('button', {
    className: 'ghost small', type: 'button', textContent: imp.previewing === item ? 'Stop' : 'Listen',
    disabled: !item.samples, onclick: () => togglePreview(item),
  });
  const remove = h('button', {
    className: 'ghost small', type: 'button', textContent: 'Remove', disabled: imp.busy,
    onclick: () => {
      if (imp.previewing === item) stopPreview();
      imp.items = imp.items.filter((i) => i !== item);
      renderRecordings();
      updateImportButton();
    },
  });
  item.statusEl = h('span', { className: `rec-status ${item.statusKind}`, textContent: item.status });
  item.rangeEl = h('span', { className: 'range' });
  item.shareEl = h('span');
  item.canvas = item.failed ? null : h('canvas', { className: 'wave', tabIndex: 0 });
  if (item.canvas) wireWave(item);
  updateRange(item);
  return h('li', { className: `recording${item.loading ? ' loading' : ''}` },
    h('div', { className: 'rec-head' },
      select,
      h('span', { className: 'file', textContent: item.name, title: item.name }),
      h('span', { className: 'dur', textContent: item.samples ? clock(item.samples.length / IMPORT_RATE) : '' }),
      h('span', { className: 'spacer' }),
      item.statusEl, item.listenEl, remove),
    item.canvas,
    item.samples ? h('div', { className: 'rec-foot' }, item.rangeEl, item.shareEl,
      h('span', { textContent: 'Only one person should talk in the lit part.' })) : null);
}

function updateRange(item) {
  if (!item.samples) return;
  const a = Math.floor(item.start / 0.02);
  const b = Math.min(item.prefix.length - 1, Math.floor((item.start + item.length) / 0.02));
  const share = b > a ? (item.prefix[b] - item.prefix[a]) / (b - a) : 0;
  item.rangeEl.textContent = `${clock(item.start)} – ${clock(item.start + item.length)}`;
  item.shareEl.textContent = `${item.length.toFixed(1)} s, ${Math.round(share * 100)}% talking`;
  item.canvas?.setAttribute('aria-label',
    `${item.name}: using ${clock(item.start)} to ${clock(item.start + item.length)}. Arrow keys move it, Shift moves further, Space listens.`);
}

/** The whole recording, with the stretch ALTER will learn from lit up. */
function drawWave(item, playhead = null) {
  const canvas = item.canvas;
  if (!canvas || !canvas.isConnected) return;
  const dpr = Math.min(2, devicePixelRatio || 1);
  const w = canvas.clientWidth;
  const height = canvas.clientHeight;
  if (!w) return;
  if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(height * dpr)) {
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(height * dpr);
  }
  const g = canvas.getContext('2d');
  g.setTransform(dpr, 0, 0, dpr, 0, 0);
  g.clearRect(0, 0, w, height);
  const mid = height / 2;
  if (!item.peaks) {
    g.fillStyle = 'rgba(246, 247, 255, 0.18)';
    g.fillRect(0, mid - 1, w, 2);
    return;
  }
  const duration = item.samples.length / IMPORT_RATE;
  const a = (item.start / duration) * w;
  const b = ((item.start + item.length) / duration) * w;
  g.fillStyle = 'rgba(238, 255, 92, 0.13)';
  g.fillRect(a, 0, b - a, height);
  let top = 1e-4;
  for (const p of item.peaks) if (p > top) top = p;
  const bars = Math.floor(w / 3);
  for (let x = 0; x < bars; x++) {
    const b0 = Math.floor((x * item.peaks.length) / bars);
    const b1 = Math.max(b0 + 1, Math.floor(((x + 1) * item.peaks.length) / bars));
    let m = 0;
    for (let k = b0; k < b1; k++) m = Math.max(m, item.peaks[k]);
    const px = x * 3 + 1;
    const half = Math.max(1, (m / top) * (mid - 5));
    g.fillStyle = px >= a && px <= b ? '#f6f7ff' : 'rgba(201, 205, 255, 0.34)';
    g.fillRect(px, mid - half, 2, half * 2);
  }
  g.fillStyle = '#eeff5c';
  g.fillRect(a - 1, 0, 2, height);
  g.fillRect(b - 1, 0, 2, height);
  if (playhead != null && playhead >= item.start && playhead <= item.start + item.length) {
    g.fillRect((playhead / duration) * w - 1, 0, 2, height);
  }
}

function wireWave(item) {
  const canvas = item.canvas;
  let grab = null;
  const timeAt = (e) => {
    const r = canvas.getBoundingClientRect();
    return ((e.clientX - r.left) / r.width) * (item.samples.length / IMPORT_RATE);
  };
  canvas.addEventListener('pointerdown', (e) => {
    if (!item.samples || imp.busy) return;
    const t = timeAt(e);
    grab = t >= item.start && t <= item.start + item.length ? t - item.start : item.length / 2;
    moveSelection(item, t - grab);
    canvas.setPointerCapture(e.pointerId);
  });
  canvas.addEventListener('pointermove', (e) => { if (grab != null) moveSelection(item, timeAt(e) - grab); });
  const release = () => {
    if (grab == null) return;
    grab = null;
    if (imp.previewing === item) { stopPreview(); togglePreview(item); }
  };
  canvas.addEventListener('pointerup', release);
  canvas.addEventListener('pointercancel', release);
  canvas.addEventListener('keydown', (e) => {
    if (!item.samples || imp.busy) return;
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      moveSelection(item, item.start + (e.key === 'ArrowLeft' ? -1 : 1) * (e.shiftKey ? 5 : 0.5));
    } else if (e.key === ' ') {
      e.preventDefault();
      togglePreview(item);
    }
  });
}

function moveSelection(item, start) {
  const duration = item.samples.length / IMPORT_RATE;
  item.start = Math.max(0, Math.min(duration - item.length, start));
  updateRange(item);
  drawWave(item);
}

async function togglePreview(item) {
  if (imp.previewing === item) { stopPreview(); return; }
  stopPreview();
  await audio.context();
  const a = Math.floor(item.start * IMPORT_RATE);
  const b = Math.min(item.samples.length, Math.floor((item.start + item.length) * IMPORT_RATE));
  player.begin('you');
  player.enqueue(item.samples.slice(a, b), IMPORT_RATE);
  player.end();
  imp.previewing = item;
  imp.previewAt = audio.ctx.currentTime + 0.05;
  imp.previewFrom = item.start;
  item.listenEl.textContent = 'Stop';
}

function stopPreview() {
  const item = imp.previewing;
  if (!item) return;
  imp.previewing = null;
  if (player.route === 'you') player.stop();
  if (item.listenEl) item.listenEl.textContent = 'Listen';
  drawWave(item);
}

async function cloneFromRecordings() {
  const ready = imp.items.filter((i) => i.samples && !i.failed);
  const kinds = ready.map((i) => i.kind);
  if (!kinds.includes('natural')) {
    return showImportError('Set one recording to Natural. It becomes the voice itself; the others teach it moods.');
  }
  const duplicate = kinds.find((k, i) => kinds.indexOf(k) !== i);
  if (duplicate) {
    return showImportError(`Two recordings are set to ${TAKES.find((t) => t.kind === duplicate).label}. Give each one its own mood.`);
  }
  if (!$('#consent').checked) return showImportError('Confirm you have permission to clone this voice.');
  stopPreview();
  $('#importError').hidden = true;
  imp.busy = true;
  renderRecordings();
  updateImportButton();
  const name = $('#importName').value.trim() || 'Imported voice';
  let voice = null;
  let learned = 0;
  try {
    voice = await (await api('/voices', { method: 'POST', json: { name } })).json();
    const order = [...ready].sort((x, y) => (x.kind === 'natural' ? -1 : y.kind === 'natural' ? 1 : 0));
    for (const item of order) {
      setItemStatus(item, 'Learning…', '');
      const a = Math.floor(item.start * IMPORT_RATE);
      const b = Math.min(item.samples.length, Math.floor((item.start + item.length) * IMPORT_RATE));
      try {
        const res = await api(`/voices/${voice.id}/takes/${item.kind}`, {
          method: 'POST', body: encodeWav(item.samples.subarray(a, b), IMPORT_RATE), headers: { 'Content-Type': 'audio/wav' },
        });
        const result = await res.json();
        voice = result.voice;
        learned += 1;
        setItemStatus(item, result.warnings?.length ? `Learned. ${result.warnings.join(' ')}` : 'Learned', 'ok');
      } catch (error) {
        setItemStatus(item, error.message, 'bad');
        if (item.kind === 'natural') {
          throw new Error(`The Natural recording didn’t work: ${error.message} Move the light to a clearer part and try again.`);
        }
      }
    }
    imp.busy = false;
    upsertVoice(voice);
    showImportDone(voice, learned);
  } catch (error) {
    imp.busy = false;
    if (voice && !Object.keys(voice.takes || {}).length) {
      try { await api(`/voices/${voice.id}`, { method: 'DELETE' }); } catch { /* already gone */ }
    }
    showImportError(error.message);
    renderRecordings();
    updateImportButton();
  }
}

function showImportDone(voice, learned) {
  state.doneVoiceId = voice.id;
  imp.items = [];
  $('#consent').checked = false;
  $('#importName').value = '';
  $('#doneTitle').textContent = `${voice.name} is ready.`;
  $('#doneText').textContent = learned === 1
    ? 'Cloned from one recording. Natural carries the voice; the moods come from the model.'
    : `Cloned from ${learned} recordings, so those moods use the real voice.`;
  show('done');
  $('#hearAlter').focus();
}

// ---------------------------------------------------------------- wiring

function wire() {
  $('#mark').addEventListener('click', (e) => { e.preventDefault(); if (state.voices.some((v) => v.ready) && state.view !== 'setup') enterStudio(); });
  $('#bootRetry').addEventListener('click', () => { $('#bootError').hidden = true; boot(); });
  $('#startSetup').addEventListener('click', startSetup);
  $('#nameInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') startSetup(); });
  $('#nameBack').addEventListener('click', enterStudio);
  $('#skipTake').addEventListener('click', () => state.setup?.skip());
  $('#cancelSetup').addEventListener('click', cancelSetup);
  $('#hearAlter').addEventListener('click', () => finishSetup(true));
  $('#useRecordings').addEventListener('click', () => enterImport());
  $('#newFromRecordings').addEventListener('click', () => { closeMenu(); enterImport(); });
  $('#dropzone').addEventListener('click', () => $('#fileInput').click());
  $('#fileInput').addEventListener('change', (e) => { addRecordings([...e.target.files]); e.target.value = ''; });
  $('#consent').addEventListener('change', updateImportButton);
  $('#importName').addEventListener('input', updateImportButton);
  $('#importGo').addEventListener('click', cloneFromRecordings);
  $('#importBack').addEventListener('click', leaveImport);
  // Dropping a file on the page starts (or adds to) a clone from recordings.
  let dragDepth = 0;
  const hasFiles = (e) => [...(e.dataTransfer?.types || [])].includes('Files');
  document.addEventListener('dragenter', (e) => { if (hasFiles(e)) { dragDepth++; document.body.classList.add('dragging'); } });
  document.addEventListener('dragleave', () => { if (--dragDepth <= 0) { dragDepth = 0; document.body.classList.remove('dragging'); } });
  document.addEventListener('dragover', (e) => { if (hasFiles(e)) e.preventDefault(); });
  document.addEventListener('drop', (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    dragDepth = 0;
    document.body.classList.remove('dragging');
    if (['setup', 'boot'].includes(state.view) || imp.busy) return;
    if (state.view !== 'import') enterImport();
    addRecordings([...e.dataTransfer.files]);
  });
  for (const select of [$('#micSelect'), $('#micSelect2')]) select.addEventListener('change', (e) => switchMic(e.target.value));
  $('#script').addEventListener('input', autosize);
  $('#speak').addEventListener('click', speak);
  $('#voiceSwitch').addEventListener('click', () => ($('#voiceMenu').hidden ? openMenu() : closeMenu()));
  $('#newVoice').addEventListener('click', () => { closeMenu(); enterName(); });
  $('#renameVoice').addEventListener('click', renameVoice);
  $('#deleteVoice').addEventListener('click', deleteVoice);
  $('#clipsToggle').addEventListener('click', () => ($('#clips').classList.contains('open') ? closeClips() : openClips()));
  $('#clipsClose').addEventListener('click', closeClips);

  document.addEventListener('pointerdown', (e) => {
    audio.ctx?.resume();
    if (!$('#voiceMenu').hidden && !e.target.closest('#voiceMenu, #voiceSwitch')) closeMenu();
  });
  document.addEventListener('keydown', (e) => {
    audio.ctx?.resume();
    if (e.key === 'Escape') {
      if (state.view === 'import' && imp.previewing) return stopPreview();
      if (!$('#voiceMenu').hidden) return closeMenu();
      if ($('#clips').classList.contains('open')) return closeClips();
      if (state.view === 'studio' && busy()) return stopSpeaking();
    }
    if (state.view === 'studio' && e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
      e.preventDefault();
      speak();
    }
    if (state.view === 'setup' && e.key === 'Enter' && !e.target.closest('button, select')) {
      const s = state.setup;
      if (!s) return;
      if (s.phase === 'listening' || s.phase === 'recording') s.finish();
      else if (s.phase === 'accepted') s.next();
      else if (s.phase === 'rejected') s.listen();
    }
  });
}

// ---------------------------------------------------------------- the loop

const mark = $('#mark');
let markLevel = 0;

function loop(now) {
  audio.measure();
  const level = Math.max(audio.micOn ? audio.micLevel : 0, audio.outLevel);
  markLevel += (level - markLevel) * (level > markLevel ? 0.45 : 0.1);
  // The wordmark stretches with whoever is talking.
  mark.style.fontVariationSettings = `"wdth" ${(100 + markLevel * 50).toFixed(1)}, "wght" ${(800 + markLevel * 100).toFixed(0)}`;
  if (state.view === 'name') {
    const hint = $('#micHint');
    if (audio.ctx?.state === 'suspended' && audio.micOn) hint.textContent = 'Click anywhere, then say something.';
  }
  if (imp.previewing && audio.ctx) drawWave(imp.previewing, imp.previewFrom + (audio.ctx.currentTime - imp.previewAt));
  terrain.step(now / 1000);
  requestAnimationFrame(loop);
}

if (new URLSearchParams(location.search).has('debug')) window.alterDebug = { audio, state, player, terrain, show, imp, analyze };

terrain.init();
wire();
requestAnimationFrame(loop);
boot();
