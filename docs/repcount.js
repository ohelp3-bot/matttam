// 카메라 개수 세기: 몸 33개 점(MediaPipe Pose)으로 관절 각도를 재서 "굽혔다 → 폈다"를 1개로 셈
// 화면·서버와 상관없는 순수 계산이라 따로 테스트할 수 있음
(function (root) {
  // 점 번호 (MediaPipe Pose): 어깨 11/12, 팔꿈치 13/14, 손목 15/16, 엉덩이 23/24, 무릎 25/26, 발목 27/28
  const SIDES = {
    push: [[11, 13, 15, 23, 27], [12, 14, 16, 24, 28]],   // 어깨, 팔꿈치, 손목, 엉덩이, 발목
    squat: [[23, 25, 27, 11], [24, 26, 28, 12]]          // 엉덩이, 무릎, 발목, 어깨
  };
  const RULES = {
    push: { down: 100, up: 150, minGap: 400 },   // 팔꿈치 각도
    squat: { down: 105, up: 155, minGap: 500 }   // 무릎 각도
  };
  const VIS = 0.5;

  // w,h: 화면 크기 (점 좌표는 0~1 비율이라 실제 비율로 바꿔야 각도가 맞음)
  function angle(a, b, c, w, h) {
    const v1x = (a.x - b.x) * w, v1y = (a.y - b.y) * h, v2x = (c.x - b.x) * w, v2y = (c.y - b.y) * h;
    const d = Math.hypot(v1x, v1y) * Math.hypot(v2x, v2y);
    if (!d) return NaN;
    return Math.acos(Math.max(-1, Math.min(1, (v1x * v2x + v1y * v2y) / d))) * 180 / Math.PI;
  }
  const vis = p => (p && (p.visibility ?? 1)) || 0;

  function create(kind) {
    if (!RULES[kind]) throw new Error('카메라로 셀 수 없는 종목이에요');
    const R = RULES[kind];
    const s = { kind, count: 0, phase: 'up', angle: NaN, lastRep: -1e9, sawUp: false, ok: false, hint: '' };

    // pts: 33개 점 배열 (없으면 null), t: 밀리초, w/h: 화면 크기
    s.update = function (pts, t, w = 1, h = 1) {
      if (!pts || pts.length < 29) { s.ok = false; s.hint = '몸이 안 보여요. 휴대폰을 2~3m 떨어뜨려 세워 주세요'; return s; }
      // 더 잘 보이는 쪽 몸(왼쪽/오른쪽)을 고름
      const pick = SIDES[kind].map(ix => ix.map(i => pts[i]))
        .map(ps => ({ ps, v: Math.min(...ps.slice(0, 3).map(vis)) }))
        .sort((a, b) => b.v - a.v)[0];
      if (pick.v < VIS) { s.ok = false; s.hint = kind === 'push' ? '팔이 잘 보이게 옆으로 엎드려 주세요' : '다리가 잘 보이게 옆으로 서 주세요'; return s; }
      const [a, b, c, d, e] = pick.ps;
      if (kind === 'push') {
        // 엎드린 자세인지: 어깨→발목(안 보이면 엉덩이) 선이 수평에 가까워야 함 (서서 팔만 굽히는 건 안 셈)
        const end = vis(e) >= VIS ? e : d;
        const tilt = Math.abs(Math.atan2((end.y - a.y) * h, (end.x - a.x) * w) * 180 / Math.PI);
        const flat = Math.min(tilt, 180 - tilt);
        if (vis(end) < VIS || flat > 40) { s.ok = false; s.hint = '엎드린 자세가 보이면 세기 시작해요'; return s; }
      } else {
        // 서 있는 방향인지: 어깨가 엉덩이보다 위에 있어야 함
        if (vis(d) >= VIS && d.y > a.y) { s.ok = false; s.hint = '서서 해 주세요'; return s; }
      }
      const raw = angle(a, b, c, w, h);
      if (!isFinite(raw)) { s.ok = false; return s; }
      s.angle = isFinite(s.angle) ? s.angle * 0.5 + raw * 0.5 : raw;   // 떨림 줄이기
      s.ok = true; s.hint = '';
      if (s.angle >= R.up) {
        if (s.phase === 'down' && s.sawUp && t - s.lastRep >= R.minGap) { s.count++; s.lastRep = t; }
        s.phase = 'up'; s.sawUp = true;
      } else if (s.angle <= R.down && s.sawUp) {
        s.phase = 'down';
      }
      return s;
    };
    return s;
  }

  const api = { create, angle, RULES, KINDS: Object.keys(RULES) };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.RepCount = api;
})(typeof window !== 'undefined' ? window : globalThis);
