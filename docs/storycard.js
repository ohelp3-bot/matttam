// 인스타 스토리 공유 카드 (1080×1920 그림). 화면·서버와 상관없이 그림만 그려서 따로 확인할 수 있음
(function (root) {
  const W = 1080, H = 1920, BG = '#0b0d12', FIRE = '#ff5a1f', INK = '#f2f4f8', MUTE = '#8a90a2', CARD = '#151821', LINE = '#262a36';
  const NUM = '"Space Grotesk", "Noto Sans KR", sans-serif', KR = '"Noto Sans KR", sans-serif';

  function rrect(g, x, y, w, h, r) {
    g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r);
    g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath();
  }
  // 글자가 칸보다 길면 글씨를 줄여서 맞춤
  function fit(g, text, font, size, max) {
    let s = size; g.font = font.replace('{s}', s);
    while (g.measureText(text).width > max && s > 20) { s -= 4; g.font = font.replace('{s}', s); }
    return s;
  }

  // d: { amount, unit, exercise, cam, streak, spread, nickname, site }, img: 불러온 사진(없으면 null)
  function draw(canvas, d, img) {
    canvas.width = W; canvas.height = H;
    const g = canvas.getContext('2d');
    if (!g) throw new Error('이 브라우저에서는 카드를 만들 수 없어요');
    g.fillStyle = BG; g.fillRect(0, 0, W, H);

    // 위: 로고 + 카메라 표시
    g.textBaseline = 'alphabetic';
    g.fillStyle = INK; g.font = `900 72px ${KR}`; g.fillText('맞땀', 80, 170);
    const lw = g.measureText('맞땀').width;
    g.fillStyle = FIRE; g.beginPath(); g.arc(80 + lw + 18, 160, 11, 0, Math.PI * 2); g.fill();
    if (d.cam) {
      g.font = `700 38px ${KR}`; const t = '카메라가 셈', tw = g.measureText(t).width;
      rrect(g, W - 80 - tw - 64, 112, tw + 64, 76, 38); g.fillStyle = FIRE; g.fill();
      g.fillStyle = BG; g.fillText(t, W - 80 - tw - 32, 164);
    }

    // 가운데: 사진 (있으면) 또는 빈 무대
    const px = 80, py = 250, pw = W - 160, ph = 760;
    g.save(); rrect(g, px, py, pw, ph, 56); g.clip();
    g.fillStyle = CARD; g.fillRect(px, py, pw, ph);
    if (img && img.width) {
      const k = Math.max(pw / img.width, ph / img.height), iw = img.width * k, ih = img.height * k;
      g.drawImage(img, px + (pw - iw) / 2, py + (ph - ih) / 2, iw, ih);
      const grd = g.createLinearGradient(0, py + ph * 0.45, 0, py + ph);
      grd.addColorStop(0, 'rgba(11,13,18,0)'); grd.addColorStop(1, 'rgba(11,13,18,0.85)');
      g.fillStyle = grd; g.fillRect(px, py, pw, ph);
    } else {
      // 사진이 없으면 땀방울 모양
      g.fillStyle = FIRE; g.beginPath();
      const cx = W / 2, cy = py + ph / 2 - 20;
      g.moveTo(cx, cy - 170); g.bezierCurveTo(cx + 150, cy + 10, cx + 130, cy + 170, cx, cy + 170);
      g.bezierCurveTo(cx - 130, cy + 170, cx - 150, cy + 10, cx, cy - 170); g.fill();
    }
    g.restore();
    g.strokeStyle = LINE; g.lineWidth = 3; rrect(g, px, py, pw, ph, 56); g.stroke();

    // 큰 숫자 + 단위
    const amt = String(d.amount);
    const ns = fit(g, amt, `700 {s}px ${NUM}`, 300, pw - 180);
    g.fillStyle = INK; g.font = `700 ${ns}px ${NUM}`; g.fillText(amt, 70, 1290);
    const aw = g.measureText(amt).width;
    g.font = `900 72px ${KR}`; g.fillText(d.unit, 70 + aw + 16, 1290);
    fit(g, d.exercise, `900 {s}px ${KR}`, 76, W - 160);
    g.fillText(d.exercise, 80, 1390);

    // 두 칸: 연속 / 따라 한 사람
    const bw = (W - 160 - 30) / 2, by = 1450, bh = 200;
    [[`연속`, d.streak ? `${d.streak}` : '1', '일째', FIRE], [`따라 한 사람`, `${d.spread || 0}`, '명', INK]].forEach(([lab, v, u, c], i) => {
      const bx = 80 + i * (bw + 30);
      rrect(g, bx, by, bw, bh, 40); g.fillStyle = CARD; g.fill(); g.strokeStyle = LINE; g.lineWidth = 3; g.stroke();
      g.fillStyle = MUTE; g.font = `500 36px ${KR}`; g.fillText(lab, bx + 40, by + 66);
      g.fillStyle = c; g.font = `700 96px ${NUM}`; g.fillText(v, bx + 40, by + 166);
      const vw = g.measureText(v).width;
      g.fillStyle = INK; g.font = `700 40px ${KR}`; g.fillText(u, bx + 40 + vw + 10, by + 166);
    });

    // 아래: 철학 + 주소
    g.fillStyle = INK; g.font = `700 46px ${KR}`; g.fillText('같은 땀을 흘린 사람만 응원할 수 있어요', 80, 1764);
    g.fillStyle = MUTE; g.font = `500 36px ${KR}`;
    const by2 = `${d.nickname ? d.nickname + '의 기록 · ' : ''}${d.site || ''}`;
    fit(g, by2, `500 {s}px ${KR}`, 36, W - 160); g.fillText(by2, 80, 1830);
    return canvas;
  }

  const api = { draw, W, H };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.StoryCard = api;
})(typeof window !== 'undefined' ? window : globalThis);
