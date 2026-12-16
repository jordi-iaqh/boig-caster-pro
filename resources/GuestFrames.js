// The VDO.Ninja embedded viewer supplies decoded frames and retains ownership of its remote track.
(() => {
  const parentOrigin = location.ancestorOrigins?.[0];
  if (!parentOrigin || new URL(parentOrigin).hostname !== '127.0.0.1' || !window.MediaStreamTrackProcessor) return;
  let current, reader;
  async function connect(track) {
    if (track === current) return;
    current = track;
    if (reader) await reader.cancel();
    const clone = track.clone();
    const input = new MediaStreamTrackProcessor({track: clone, maxBufferSize: 8}).readable.getReader();
    reader = input;
    let canvas, ctx;
    try {
      while (current === track) {
        const {value: frame, done} = await input.read();
        if (done) break;
        try {
          const width = frame.displayWidth, height = frame.displayHeight;
          if (!width || !height || width > 3840 || height > 2160) continue;
          if (!canvas || canvas.width !== width || canvas.height !== height) {
            canvas = new OffscreenCanvas(width, height);
            ctx = canvas.getContext('2d', {alpha: false, willReadFrequently: true, colorSpace: 'srgb'});
          }
          ctx.drawImage(frame, 0, 0, width, height);
          const pixels = ctx.getImageData(0, 0, width, height).data.buffer;
          parent.postMessage({kind: 'boig-frame', width, height, pts: frame.timestamp, pixels}, parentOrigin, [pixels]);
        } finally { frame.close(); }
      }
    } finally { clone.stop(); input.releaseLock(); if (current === track) current = null; }
  }
  setInterval(() => {
    for (const pc of Object.values(window.session?.rpcs || {})) {
      const track = pc.getReceivers().find(r => r.track?.kind === 'video' && r.track.readyState === 'live')?.track;
      if (track) { connect(track).catch(() => {}); break; }
    }
  }, 250);
})();
