// 내 캐릭터 그림 (10단계 × 체형 4가지 × 꾸미기). 서버와 상관없이 그림만 만들어서 따로 확인할 수 있음
(function (root) {
  const SKIN = '#f6cba6', SKIN_D = '#e4a87f', INK = '#1d2140', HAIR = '#2b2340', SHADOW = 'rgba(0,0,0,.16)';

  // 단계: 점수 10점마다 한 단계 (0~9)
  const STAGES = [
    { name: '녹초', line: '배가 툭 튀어나오고 축 처졌어요' },
    { name: '지침', line: '숨이 차고 눈 밑이 퀭해요' },
    { name: '무거움', line: '살이 올라서 몸이 무거워요' },
    { name: '꿈틀', line: '조금씩 몸이 깨어나고 있어요' },
    { name: '보통', line: '기본 컨디션이에요' },
    { name: '활기', line: '배가 들어가고 표정이 밝아졌어요' },
    { name: '탄탄', line: '어깨가 펴지고 알통이 생겼어요' },
    { name: '단단', line: '허리에 손 올리고 자신감 뿜뿜' },
    { name: '근육짱', line: '양팔 알통 자랑! 몸이 반짝여요' },
    { name: '불꽃', line: '땀 불꽃이 활활 타올라요' }
  ];
  const stageOf = score => Math.max(0, Math.min(9, Math.floor((Number(score) || 0) / 10)));

  // 체형: 어떤 운동을 많이 했는지로 정해짐
  const BUILDS = {
    balanced: { name: '균형형', line: '골고루 운동해서 고른 몸' },
    power: { name: '상체형', line: '푸시업·풀업으로 어깨와 팔이 굵어요' },
    legs: { name: '하체형', line: '스쿼트로 허벅지가 탄탄해요' },
    endurance: { name: '지구력형', line: '달리기·자전거로 날렵하고 다리가 길어요' }
  };
  const KIND = { push: 'power', pull: 'power', squat: 'legs', run: 'endurance', bike: 'endurance', rope: 'endurance' };
  const KW = [[/플랭크|벤치|딥스|턱걸이|팔굽|덤벨|바벨컬|숄더|버피/, 'power'], [/런지|데드|레그|스텝|점프스쿼트|힙/, 'legs'], [/수영|등산|걷기|걸음|조깅|마라톤|사이클|로잉|계단/, 'endurance']];
  function kindOf(code, name) {
    if (KIND[code]) return KIND[code];
    const n = String(name || code || '');
    for (const [re, k] of KW) if (re.test(n)) return k;
    return null;
  }
  // list: [{exercise, name}] (최근 인증 목록). 한 종류가 절반 넘으면 그 체형, 아니면 균형형
  function buildOf(list) {
    const c = { power: 0, legs: 0, endurance: 0 }; let n = 0;
    for (const x of list || []) { const k = kindOf(x.exercise, x.name); if (k) { c[k]++; n++; } }
    if (n < 3) return 'balanced';
    const top = Object.keys(c).sort((a, b) => c[b] - c[a])[0];
    return c[top] / n > 0.5 ? top : 'balanced';
  }

  // 꾸미기 아이템. need(s) 는 해금 조건 설명, ok(s) 는 해금 여부 (s: { stage, streak, points, crowns, km })
  const ITEMS = {
    head: [
      { id: 'band', name: '빨강 머리띠', need: '기본', ok: () => true },
      { id: 'band_blue', name: '파랑 머리띠', need: '연속 7일', ok: s => s.streak >= 7 },
      { id: 'band_gold', name: '금색 머리띠', need: '연속 30일', ok: s => s.streak >= 30 },
      { id: 'cap', name: '운동 모자', need: '땀 포인트 100', ok: s => s.points >= 100 },
      { id: 'crown', name: '레전드 왕관', need: '땀 레전드', ok: s => s.crowns > 0 }
    ],
    top: [
      { id: 'navy', name: '남색 운동복', need: '기본', ok: () => true },
      { id: 'orange', name: '주황 트레이닝복', need: '캐릭터 5단계(활기)', ok: s => s.stage >= 5 },
      { id: 'tank', name: '검정 민소매', need: '캐릭터 8단계(근육짱)', ok: s => s.stage >= 8 }
    ],
    shoes: [
      { id: 'basic', name: '기본 운동화', need: '기본', ok: () => true },
      { id: 'runner', name: '형광 러닝화', need: '달리기·자전거 50km', ok: s => s.km >= 50 },
      { id: 'gold', name: '금색 운동화', need: '땀 포인트 1000', ok: s => s.points >= 1000 }
    ],
    fx: [
      { id: 'none', name: '없음', need: '기본', ok: () => true },
      { id: 'drops', name: '땀방울', need: '연속 3일', ok: s => s.streak >= 3 },
      { id: 'flame', name: '불꽃 오라', need: '캐릭터 10단계(불꽃)', ok: s => s.stage >= 9 }
    ]
  };
  const DEFAULT = { head: 'band', top: 'navy', shoes: 'basic', fx: 'none' };
  function cleanOutfit(o) {
    const r = { ...DEFAULT };
    for (const k of Object.keys(DEFAULT)) if (o && ITEMS[k].some(i => i.id === o[k])) r[k] = o[k];
    return r;
  }
  // 해금 안 된 아이템은 기본으로 되돌림
  function allowedOutfit(o, s) {
    const r = cleanOutfit(o);
    for (const k of Object.keys(r)) { const it = ITEMS[k].find(i => i.id === r[k]); if (!it.ok(s)) r[k] = DEFAULT[k]; }
    return r;
  }

  const TOPS = { navy: ['#3a55d6', '#2638a8'], orange: ['#ff6a2b', '#d9481a'], tank: ['#24262e', '#121318'] };
  const BANDS = { band: '#ff4d2e', band_blue: '#2f7bff', band_gold: '#f1b81f' };
  const SHOES = { basic: ['#f4f5f8', '#c9cdd8'], runner: ['#c8ff3d', '#8fc21f'], gold: ['#f1c232', '#c8901a'] };
  const lerp = (a, b, t) => a + (b - a) * t;
  const f = n => Math.round(n * 10) / 10;
  let uid = 0;

  // opt: { stage 0~9, build, outfit }
  function svg(opt) {
    const s = Math.max(0, Math.min(9, opt.stage | 0)), t = s / 9;
    const b = BUILDS[opt.build] ? opt.build : 'balanced';
    const o = cleanOutfit(opt.outfit);
    const id = 'c' + (++uid);
    const P = b === 'power', L = b === 'legs', E = b === 'endurance';

    // 몸 치수
    const sag = (1 - t) * 6;                       // 축 처짐
    const belly = Math.pow(Math.max(0, 1 - s / 6), 1.4) * 17; // 뱃살 (6단계부터 없음)
    const shW = 22 + 11 * t + (P ? 5 : 0) - (E ? 3 : 0);
    const shY = 66 + sag * 0.6, hipY = 99, footY = 130 - (E ? 0 : 0);
    const waistW = 14 + 2 * t + belly + (P ? 1 : 0) - (E ? 1.5 : 0);
    const hipW = 15 + belly * 0.45 + (L ? 2 : 0);
    const armT = 7 + 4 * t + (P ? 3 : 0) - (E ? 1 : 0);
    const bicep = Math.max(0, t - 0.45) * 9 + (P ? 2.5 : 0);
    const legT = 9 + 2.2 * t + (L ? 5 : 0) - (E ? 1.5 : 0);
    const legX = 8 + (L ? 1.5 : 0) + belly * 0.15;
    const headY = 41 + sag, headTilt = (1 - t) * 9;
    const [top, topD] = TOPS[o.top];
    const out = `stroke="${INK}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"`;
    let g = '';

    // 바닥 그림자 · 뒤 효과
    g += `<defs><radialGradient id="${id}f" cx="50%" cy="70%" r="60%"><stop offset="0" stop-color="#ffd25a"/><stop offset=".55" stop-color="#ff7a1a"/><stop offset="1" stop-color="#ff4d2e" stop-opacity="0"/></radialGradient>
      <linearGradient id="${id}t" x1="0" x2="1"><stop offset="0" stop-color="${top}"/><stop offset=".75" stop-color="${top}"/><stop offset="1" stop-color="${topD}"/></linearGradient></defs>`;
    if (o.fx === 'flame' || s === 9) {
      g += `<path d="M60 6 C74 22 90 18 86 42 C98 36 100 58 92 72 C96 88 86 104 60 108 C34 104 24 88 28 72 C20 58 22 36 34 42 C30 18 46 22 60 6 Z" fill="url(#${id}f)" opacity=".85"/>`;
    }
    g += `<ellipse cx="60" cy="133" rx="${f(26 + belly * 0.6 + (P ? 4 : 0))}" ry="4.5" fill="${SHADOW}"/>`;

    // 다리 (반바지 아래)
    for (const sx of [-1, 1]) {
      const x0 = 60 + sx * legX, x1 = 60 + sx * (legX + (E ? 0 : 1));
      g += `<path d="M${f(x0)} ${hipY + 2} L${f(x1)} ${footY - 7}" stroke="${INK}" stroke-width="${f(legT + 4)}" stroke-linecap="round"/>`;
      g += `<path d="M${f(x0)} ${hipY + 2} L${f(x1)} ${footY - 7}" stroke="${SKIN}" stroke-width="${f(legT)}" stroke-linecap="round"/>`;
      if (L || s >= 7) g += `<path d="M${f(x0 - sx * legT * 0.15)} ${hipY + 14} q${f(sx * 2.5)} 4 0 8" stroke="${SKIN_D}" stroke-width="1.4" fill="none" stroke-linecap="round"/>`;
      // 운동화
      const [sh, shD] = SHOES[o.shoes];
      g += `<path d="M${f(x1 - sx * 6)} ${footY - 5} q${f(sx * 1)} -6 ${f(sx * 8)} -5 q${f(sx * 7)} 1 ${f(sx * 8)} 6 q0 3 ${f(-sx * 3)} 3 h${f(-sx * 11)} q${f(-sx * 3)} 0 ${f(-sx * 2)} -4 z" fill="${sh}" ${out}/>`;
      g += `<path d="M${f(x1 - sx * 5)} ${footY - 1.5} h${f(sx * 13)}" stroke="${shD}" stroke-width="2" stroke-linecap="round"/>`;
    }

    // 몸통 (윗옷)
    const midY = (shY + hipY) / 2 + 3;
    const torso = `M${f(60 - shW)} ${f(shY)} C${f(60 - shW - 2)} ${f(shY + 12)} ${f(60 - waistW - 4)} ${f(midY - 6)} ${f(60 - waistW)} ${f(midY + 6)}
      C${f(60 - waistW + 1)} ${f(hipY - 6)} ${f(60 - hipW)} ${f(hipY - 3)} ${f(60 - hipW)} ${hipY}
      L${f(60 + hipW)} ${hipY} C${f(60 + hipW)} ${f(hipY - 3)} ${f(60 + waistW - 1)} ${f(hipY - 6)} ${f(60 + waistW)} ${f(midY + 6)}
      C${f(60 + waistW + 4)} ${f(midY - 6)} ${f(60 + shW + 2)} ${f(shY + 12)} ${f(60 + shW)} ${f(shY)}
      Q60 ${f(shY - 7)} ${f(60 - shW)} ${f(shY)} Z`;
    // 반바지
    g += `<path d="M${f(60 - hipW - 1)} ${hipY - 6} L${f(60 - hipW - 3 - (L ? 2 : 0))} ${hipY + 10} L${f(60 - 2)} ${hipY + 10} L60 ${hipY + 4} L${f(60 + 2)} ${hipY + 10} L${f(60 + hipW + 3 + (L ? 2 : 0))} ${hipY + 10} L${f(60 + hipW + 1)} ${hipY - 6} Z" fill="#2a2d3a" ${out}/>`;
    g += `<path d="${torso}" fill="url(#${id}t)" ${out}/>`;
    if (o.top === 'tank') {
      // 민소매: 어깨 살 드러남
      for (const sx of [-1, 1]) g += `<path d="M${f(60 + sx * (shW - 1))} ${f(shY + 1)} Q${f(60 + sx * (shW - 7))} ${f(shY + 6)} ${f(60 + sx * (shW - 9))} ${f(shY + 16)}" stroke="${SKIN}" stroke-width="6" fill="none" stroke-linecap="round"/>`;
      g += `<path d="M${f(60 - 7)} ${f(shY - 2)} Q60 ${f(shY + 8)} ${f(60 + 7)} ${f(shY - 2)}" fill="${SKIN}" ${out}/>`;
    } else {
      g += `<path d="M${f(60 - 7)} ${f(shY - 3)} Q60 ${f(shY + 5)} ${f(60 + 7)} ${f(shY - 3)}" fill="${SKIN}" ${out}/>`;
      g += `<path d="M${f(60 - shW + 4)} ${f(shY + 8)} L${f(60 - shW + 4)} ${f(hipY - 6)} M${f(60 + shW - 4)} ${f(shY + 8)} L${f(60 + shW - 4)} ${f(hipY - 6)}" stroke="rgba(255,255,255,.28)" stroke-width="2" stroke-linecap="round" opacity="${o.top === 'orange' ? 1 : 0}"/>`;
    }
    // 가슴·복근 선 (단단해질수록)
    if (s >= 6 && belly < 1) {
      g += `<path d="M${f(60 - 9)} ${f(shY + 12)} q9 5 9 0 q0 5 9 0" stroke="${topD}" stroke-width="1.6" fill="none" stroke-linecap="round" opacity=".9"/>`;
      if (s >= 8) g += `<path d="M60 ${f(shY + 18)} v${f(hipY - shY - 26)} M${f(60 - 6)} ${f(shY + 24)} h12 M${f(60 - 6)} ${f(shY + 31)} h12" stroke="${topD}" stroke-width="1.4" stroke-linecap="round" opacity=".85"/>`;
    }
    if (belly > 3) g += `<ellipse cx="60" cy="${f(midY + 4)}" rx="${f(waistW * 0.62)}" ry="${f(6 + belly * 0.55)}" fill="#fff" opacity=".14"/>`;
    if (belly > 3) g += `<path d="M${f(60 - waistW * 0.55)} ${f(midY + 9)} Q60 ${f(midY + 9 + belly * 0.35)} ${f(60 + waistW * 0.55)} ${f(midY + 9)}" stroke="${topD}" stroke-width="1.6" fill="none" stroke-linecap="round"/>`;

    // 팔: 0~5 축 늘어짐, 6~7 허리에 손, 8~9 양팔 알통
    for (const sx of [-1, 1]) {
      const ax = 60 + sx * (shW - 2), ay = shY + 4;
      let path, hand, bx, by;
      if (s >= 8) {
        const ex = 60 + sx * (shW + 15 + (P ? 3 : 0)), ey = shY + 2;
        hand = [60 + sx * (shW + 13), shY - 20];
        path = `M${f(ax)} ${f(ay)} L${f(ex)} ${f(ey)} L${f(hand[0])} ${f(hand[1])}`;
        bx = (ax + ex) / 2; by = ey - 3;
      } else if (s >= 6) {
        const ex = 60 + sx * (shW + 12), ey = shY + 18;
        hand = [60 + sx * (waistW + 3), hipY - 10];
        path = `M${f(ax)} ${f(ay)} L${f(ex)} ${f(ey)} L${f(hand[0])} ${f(hand[1])}`;
        bx = (ax + ex) / 2 + sx; by = (ay + ey) / 2;
      } else {
        const spread = 4 + belly * 0.35;
        hand = [60 + sx * (shW + spread), shY + 30 + sag * 0.4];
        path = `M${f(ax)} ${f(ay)} Q${f(60 + sx * (shW + spread + 2))} ${f(shY + 15)} ${f(hand[0])} ${f(hand[1])}`;
        bx = ax + sx * 3; by = ay + 9;
      }
      g += `<path d="${path}" stroke="${INK}" stroke-width="${f(armT + 4)}" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`;
      g += `<path d="${path}" stroke="${SKIN}" stroke-width="${f(armT)}" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`;
      if (bicep > 0.5) g += `<ellipse cx="${f(bx)}" cy="${f(by - (s >= 8 ? bicep * 0.35 : 0))}" rx="${f(armT * 0.55 + bicep * 0.4)}" ry="${f(armT * 0.42 + bicep * 0.45)}" fill="${SKIN}" stroke="${INK}" stroke-width="1.6"/>`;
      // 소매 (민소매가 아니면)
      if (o.top !== 'tank') {
        const tx = s >= 6 ? (s >= 8 ? 60 + sx * (shW + 15) : 60 + sx * (shW + 12)) : 60 + sx * (shW + 5 + belly * 0.35), ty = s >= 8 ? shY + 2 : s >= 6 ? shY + 18 : shY + 16;
        const dl = Math.hypot(tx - ax, ty - ay) || 1, kx = ax + (tx - ax) / dl * 8, ky = ay + (ty - ay) / dl * 8;
        g += `<path d="M${f(ax)} ${f(ay)} L${f(kx)} ${f(ky)}" stroke="${INK}" stroke-width="${f(armT + 6)}" stroke-linecap="round"/><path d="M${f(ax)} ${f(ay)} L${f(kx)} ${f(ky)}" stroke="${top}" stroke-width="${f(armT + 2.5)}" stroke-linecap="round"/>`;
      }
      g += `<circle cx="${f(hand[0])}" cy="${f(hand[1])}" r="${f(armT * 0.55 + 1.5)}" fill="${SKIN}" stroke="${INK}" stroke-width="2"/>`;
      if (s >= 7) g += `<rect x="${f(hand[0] - armT * 0.55 - 1)}" y="${f(hand[1] + (s >= 8 ? 3 : -6) - 2)}" width="${f(armT * 1.1 + 2)}" height="4" rx="2" fill="${BANDS[o.head] || '#ff4d2e'}" stroke="${INK}" stroke-width="1.2" transform="rotate(${s >= 8 ? 0 : sx * 30} ${f(hand[0])} ${f(hand[1])})"/>`;
    }

    // 머리
    const hx = 60, hy = headY;
    let h = '';
    h += `<circle cx="${hx - 21}" cy="${hy + 2}" r="4.5" fill="${SKIN}" stroke="${INK}" stroke-width="2"/><circle cx="${hx + 21}" cy="${hy + 2}" r="4.5" fill="${SKIN}" stroke="${INK}" stroke-width="2"/>`;
    h += `<circle cx="${hx}" cy="${hy}" r="21.5" fill="${SKIN}" stroke="${INK}" stroke-width="2"/>`;
    // 머리카락
    if (o.head !== 'cap') h += `<path d="M${hx - 20} ${hy - 4} C${hx - 22} ${hy - 24} ${hx + 22} ${hy - 26} ${hx + 20} ${hy - 4} C${hx + 12} ${hy - 12} ${hx + 4} ${hy - 9} ${hx - 2} ${hy - 13} C${hx - 8} ${hy - 9} ${hx - 14} ${hy - 11} ${hx - 20} ${hy - 4} Z" fill="${HAIR}"/><path d="M${hx - 3} ${hy - 21} q4 -7 9 -4" stroke="${HAIR}" stroke-width="3" fill="none" stroke-linecap="round"/>`;
    // 모자류
    if (BANDS[o.head]) h += `<path d="M${hx - 21} ${hy - 6} Q${hx} ${hy - 12} ${hx + 21} ${hy - 6} L${hx + 21} ${hy - 0.5} Q${hx} ${hy - 6.5} ${hx - 21} ${hy - 0.5} Z" fill="${BANDS[o.head]}" stroke="${INK}" stroke-width="1.6"/><path d="M${hx + 19} ${hy - 4} l8 -4 l-1 6 z M${hx + 19} ${hy - 2} l9 3 l-6 3 z" fill="${BANDS[o.head]}" stroke="${INK}" stroke-width="1.2" stroke-linejoin="round"/>`;
    if (o.head === 'cap') h += `<path d="M${hx - 21} ${hy - 3} C${hx - 22} ${hy - 27} ${hx + 22} ${hy - 27} ${hx + 21} ${hy - 3} Z" fill="#ff5a1f" stroke="${INK}" stroke-width="2"/><path d="M${hx + 4} ${hy - 4} q16 -3 26 4 q-12 2 -26 1 z" fill="#d9481a" stroke="${INK}" stroke-width="1.8"/><circle cx="${hx}" cy="${hy - 22}" r="2" fill="${INK}"/>`;
    if (o.head === 'crown') h += `<path d="M${hx - 21} ${hy - 6} Q${hx} ${hy - 12} ${hx + 21} ${hy - 6} L${hx + 21} ${hy - 0.5} Q${hx} ${hy - 6.5} ${hx - 21} ${hy - 0.5} Z" fill="#ff4d2e" stroke="${INK}" stroke-width="1.6"/><path d="M${hx - 14} ${hy - 17} l4 -12 l6 8 l4 -11 l4 11 l6 -8 l4 12 q-14 -4 -28 0 z" fill="#f1c232" stroke="${INK}" stroke-width="1.8" stroke-linejoin="round"/><circle cx="${hx}" cy="${hy - 22}" r="1.8" fill="#ff4d2e"/>`;

    // 얼굴 (단계별 표정)
    const ey = hy + 4, lx = hx - 8, rx = hx + 8;
    if (s <= 1) {
      h += `<path d="M${lx - 4} ${ey} h8 M${rx - 4} ${ey} h8" stroke="${INK}" stroke-width="2.4" stroke-linecap="round"/>`;
      h += `<path d="M${lx - 4} ${ey + 4} q4 3 8 0 M${rx - 4} ${ey + 4} q4 3 8 0" stroke="#8a7aa8" stroke-width="1.6" fill="none" opacity=".85"/>`;
      h += `<path d="M${hx - 5} ${ey + 12} q2.5 -3 5 0 q2.5 3 5 0" stroke="${INK}" stroke-width="2" fill="none" stroke-linecap="round"/>`;
    } else if (s <= 3) {
      h += `<path d="M${lx - 4} ${ey + 1} q4 -3.5 8 0 M${rx - 4} ${ey + 1} q4 -3.5 8 0" stroke="${INK}" stroke-width="2.4" fill="none" stroke-linecap="round"/>`;
      h += `<ellipse cx="${hx}" cy="${ey + 11}" rx="3.5" ry="2.6" fill="${INK}"/>`;
    } else if (s <= 5) {
      h += `<circle cx="${lx}" cy="${ey}" r="2.7" fill="${INK}"/><circle cx="${rx}" cy="${ey}" r="2.7" fill="${INK}"/><circle cx="${lx + 0.9}" cy="${ey - 0.9}" r=".9" fill="#fff"/><circle cx="${rx + 0.9}" cy="${ey - 0.9}" r=".9" fill="#fff"/>`;
      h += `<path d="M${hx - 6} ${ey + 9} q6 ${s === 5 ? 6 : 4} 12 0" stroke="${INK}" stroke-width="2" fill="none" stroke-linecap="round"/>`;
    } else {
      h += `<path d="M${lx - 5} ${ey - 6} l8 2.5 M${rx + 5} ${ey - 6} l-8 2.5" stroke="${INK}" stroke-width="2.2" stroke-linecap="round"/>`;
      h += `<circle cx="${lx}" cy="${ey}" r="2.8" fill="${INK}"/><circle cx="${rx}" cy="${ey}" r="2.8" fill="${INK}"/><circle cx="${lx + 1}" cy="${ey - 1}" r="1" fill="#fff"/><circle cx="${rx + 1}" cy="${ey - 1}" r="1" fill="#fff"/>`;
      if (s >= 8) h += `<path d="M${hx - 8} ${ey + 8} q8 10 16 0 z" fill="${INK}"/><path d="M${hx - 4} ${ey + 12} q4 2.5 8 0" stroke="#ff7a7a" stroke-width="2.4" fill="none" stroke-linecap="round"/>`;
      else h += `<path d="M${hx - 7} ${ey + 8} q7 7 14 0" stroke="${INK}" stroke-width="2.2" fill="none" stroke-linecap="round"/>`;
    }
    h += `<ellipse cx="${hx - 13}" cy="${ey + 7}" rx="4" ry="2.6" fill="#ff9c8a" opacity="${s <= 1 ? 0.25 : 0.55}"/><ellipse cx="${hx + 13}" cy="${ey + 7}" rx="4" ry="2.6" fill="#ff9c8a" opacity="${s <= 1 ? 0.25 : 0.55}"/>`;
    g += `<g transform="rotate(${f(headTilt)} ${hx} ${hy + 18})">${h}</g>`;

    // 주변 효과
    if (s <= 1) g += `<text x="88" y="24" font-size="11" font-weight="900" fill="#8a90a2" font-family="sans-serif">z</text><text x="96" y="15" font-size="8" font-weight="900" fill="#8a90a2" font-family="sans-serif">z</text>`;
    if (s <= 3 || o.fx === 'drops') g += `<path d="M${hx + 26} ${hy - 14} q4.5 7 0 10 q-4.5 -3 0 -10 z" fill="#7fc4ff" stroke="${INK}" stroke-width="1.2"/>${o.fx === 'drops' ? `<path d="M${hx - 29} ${hy - 6} q3.5 5.5 0 8 q-3.5 -2.5 0 -8 z" fill="#7fc4ff" stroke="${INK}" stroke-width="1.2"/>` : ''}`;
    if (s >= 8) g += `<path d="M14 40 l2.5 -6 l2.5 6 l-2.5 6 z M101 28 l3 -7 l3 7 l-3 7 z M106 74 l2 -5 l2 5 l-2 5 z" fill="#ffd25a" stroke="${INK}" stroke-width="1"/>`;

    return `<svg aria-hidden="true" viewBox="0 0 120 140" xmlns="http://www.w3.org/2000/svg">${g}</svg>`;
  }

  const api = { svg, STAGES, BUILDS, ITEMS, DEFAULT, stageOf, buildOf, kindOf, cleanOutfit, allowedOutfit };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.Char = api;
})(typeof window !== 'undefined' ? window : globalThis);
