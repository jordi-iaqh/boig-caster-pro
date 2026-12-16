// Micrófono virtual para el emisor de VDO.Ninja: reproduce el retorno (Master menos el invitado).
(() => {
  const parentOrigin = location.ancestorOrigins?.[0];
  if (!parentOrigin || new URL(parentOrigin).hostname !== '127.0.0.1') return;
  const ctx = new AudioContext({sampleRate: 48000, latencyHint: 'interactive'});
  const dest = ctx.createMediaStreamDestination();
  dest.channelCount = 2;
  const proc = ctx.createScriptProcessor(1024, 1, 2);
  const cap = 48000, L = new Float32Array(cap), R = new Float32Array(cap);
  let rd = 0, wr = 0, fill = 0, primed = false;
  // Imagen del Programa (si la mesa la envía) como cámara virtual.
  const canvas = document.createElement('canvas'); canvas.width = 960; canvas.height = 540;
  const g2d = canvas.getContext('2d'); g2d.fillStyle = '#000'; g2d.fillRect(0, 0, 960, 540);
  const videoTrack = canvas.captureStream(15).getVideoTracks()[0];
  window.boigReturn = {get fill() { return fill; }, get state() { return ctx.state; }, received: 0, frames: 0};
  window.addEventListener('message', e => {
    if (e.origin !== parentOrigin || e.source !== parent) return;
    if (e.data?.kind === 'boig-frame') {
      const bmp = e.data.bmp; g2d.drawImage(bmp, 0, 0, 960, 540); bmp.close(); window.boigReturn.frames++; return;
    }
    if (e.data?.kind !== 'boig-pcm') return;
    const f = new Float32Array(e.data.pcm), n = f.length >> 1;
    window.boigReturn.received += n;
    for (let i = 0; i < n; i++) {
      L[wr] = f[2 * i]; R[wr] = f[2 * i + 1]; wr = (wr + 1) % cap;
      if (fill < cap) fill++; else rd = (rd + 1) % cap;
    }
    if (fill > 14400) { const drop = fill - 4800; rd = (rd + drop) % cap; fill -= drop; }
    if (ctx.state !== 'running') ctx.resume().catch(() => {});
  });
  proc.onaudioprocess = ev => {
    const a = ev.outputBuffer.getChannelData(0), b = ev.outputBuffer.getChannelData(1);
    if (!primed && fill >= 3840) primed = true;
    for (let i = 0; i < a.length; i++) {
      if (primed && fill > 0) { a[i] = L[rd]; b[i] = R[rd]; rd = (rd + 1) % cap; fill--; }
      else { a[i] = b[i] = 0; primed = false; }
    }
  };
  proc.connect(dest);
  const silent = ctx.createGain(); silent.gain.value = 0; proc.connect(silent); silent.connect(ctx.destination);
  const track = dest.stream.getAudioTracks()[0];
  const md = navigator.mediaDevices;
  md.getUserMedia = async c => {
    if (ctx.state !== 'running') await ctx.resume().catch(() => {});
    const s = new MediaStream();
    if (c && c.audio) s.addTrack(track.clone());
    if (c && c.video) s.addTrack(videoTrack.clone());
    return s;
  };
  md.enumerateDevices = async () => [
    {deviceId: 'boig-return', groupId: 'boig', kind: 'audioinput', label: 'Boig Caster · retorno', toJSON() { return this; }},
    {deviceId: 'boig-program', groupId: 'boig', kind: 'videoinput', label: 'Boig Caster · programa', toJSON() { return this; }}];
  // Empieza a emitir en cuanto la página está lista.
  const go = setInterval(() => {
    if (window.session?.seeding) { clearInterval(go); return; }
    const b = document.getElementById('gowebcam');
    if (b && !b.disabled) b.click();
  }, 700);
})();
