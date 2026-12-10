// 타임랩스: 운동하는 동안 일정 간격으로 장면을 모았다가, 끝나면 빠르게 이어 붙여 짧은 영상으로 만듦
// 개수 세기는 카메라 원본 화면으로 따로 하므로, 여기서 장면을 듬성듬성 모아도 정확도와 상관없음
(function (root) {
  const FPS = 30;

  // 장면 고르기: 처음엔 every(ms)마다 한 장. 최대 장수를 넘으면 하나 걸러 버리고 간격을 두 배로 → 영상 길이가 늘 maxFrames/FPS 초 이하
  function picker(opt) {
    const o = Object.assign({ every: 200, maxFrames: 450 }, opt || {});
    const p = { every: o.every, maxFrames: o.maxFrames, frames: [], last: -Infinity };
    p.due = t => t - p.last >= p.every;
    p.add = (t, frame) => {
      p.last = t; p.frames.push(frame);
      if (p.frames.length > p.maxFrames) { p.frames = p.frames.filter((_, i) => i % 2 === 0); p.every *= 2; }
    };
    // 몇 배속인지 (장면 간격 ÷ 영상 한 장 시간)
    p.speed = () => Math.max(1, Math.round(p.every / (1000 / FPS)));
    p.seconds = () => p.frames.length / FPS;
    return p;
  }

  // frames(그림 Blob 목록)를 FPS로 이어 붙여 영상 Blob을 만듦. label(장면, 몇 번째) 로 글씨를 덧그릴 수 있음
  async function build(frames, o) {
    o = o || {};
    if (!frames.length) throw new Error('모은 장면이 없어요');
    const first = await createImageBitmap(frames[0]);
    const cv = document.createElement('canvas'); cv.width = first.width; cv.height = first.height;
    const g = cv.getContext('2d');
    if (!g || !cv.captureStream || !window.MediaRecorder) throw new Error('이 브라우저는 타임랩스를 만들 수 없어요');
    const type = ['video/mp4', 'video/webm;codecs=vp8', 'video/webm'].find(t => MediaRecorder.isTypeSupported && MediaRecorder.isTypeSupported(t));
    if (!type) throw new Error('이 브라우저는 타임랩스를 만들 수 없어요');
    const stream = cv.captureStream(FPS);
    const rec = new MediaRecorder(stream, { mimeType: type, videoBitsPerSecond: 2000000 });
    const chunks = [];
    rec.ondataavailable = e => { if (e.data && e.data.size) chunks.push(e.data); };
    const done = new Promise(r => { rec.onstop = r; });
    const paint = (bmp, i) => { g.drawImage(bmp, 0, 0, cv.width, cv.height); if (o.label) o.label(g, cv, i); };
    paint(first, 0);
    rec.start(500);
    const t0 = performance.now();
    for (let i = 0; i < frames.length; i++) {
      const bmp = i === 0 ? first : await createImageBitmap(frames[i]);
      paint(bmp, i); if (bmp.close) bmp.close();
      if (o.progress) o.progress((i + 1) / frames.length);
      const wait = t0 + (i + 1) * (1000 / FPS) - performance.now();
      await new Promise(r => setTimeout(r, Math.max(0, wait)));
    }
    await new Promise(r => setTimeout(r, 200));
    rec.stop(); await done;
    for (const tr of stream.getTracks()) tr.stop();
    return { blob: new Blob(chunks, { type: type.split(';')[0] }), mime: type.split(';')[0] };
  }

  const api = { picker, build, FPS };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.Timelapse = api;
})(typeof window !== 'undefined' ? window : globalThis);
