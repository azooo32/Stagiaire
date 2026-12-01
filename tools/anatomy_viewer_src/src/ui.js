// In-viewer controls (toolbar, info card, quiz banner, steps bar).
// Flutter draws the window chrome (close / floating / fullscreen) itself.

const ICON = {
  views: '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z M12 12l8-4.5 M12 12v9 M12 12L4 7.5" />',
  labels: '<path d="M4 6h10l4 6-4 6H4z" /><circle cx="8" cy="12" r="1.4" />',
  lang: '<path d="M4 5h9 M8.5 3v2 M6 5c.5 3 3 6 6 7.5 M11 5c-.6 3.5-3 6.5-6.5 8 M13 20l4-9 4 9 M14.5 17h5" />',
  clip: '<path d="M12 2v20 M5 6l7 6-7 6z" />',
  xray: '<circle cx="12" cy="12" r="8" stroke-dasharray="3 2.4" /><circle cx="12" cy="12" r="3" />',
  quiz: '<circle cx="12" cy="12" r="9" /><path d="M9.5 9.5a2.5 2.5 0 1 1 3.4 2.3c-.6.3-.9.8-.9 1.4v.6 M12 16.8v.2" />',
  reset: '<path d="M4 12a8 8 0 1 0 2.4-5.7 M4 4v4h4" />',
  prev: '<path d="M15 5l-7 7 7 7" />',
  next: '<path d="M9 5l7 7-7 7" />',
  close: '<path d="M6 6l12 12 M18 6L6 18" />',
  flip: '<path d="M7 7h10l-3-3 M17 17H7l3 3" />',
  layers: '<path d="M12 3l9 5-9 5-9-5z M3 13l9 5 9-5" />',
};

function icon(name) {
  return `<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${ICON[name]}</svg>`;
}

const T = {
  ar: {
    views: 'المناظر', labels: 'التسميات', lang: 'اللغة', clip: 'قص', xray: 'شفافية', quiz: 'اختبار', reset: 'إعادة',
    anterior: 'أمامي', posterior: 'خلفي', medial: 'إنسي', lateral: 'وحشي', superior: 'علوي', inferior: 'سفلي',
    sagittal: 'سهمي', coronal: 'جبهي', transverse: 'أفقي', off: 'إيقاف', where: 'أين', correct: 'صحيح', wrong: 'خطأ',
    result: 'النتيجة', again: 'إعادة الاختبار', stop: 'إنهاء', step: 'خطوة', tapHint: 'اضغط على المكان في النموذج',
    originOf: 'منشأ', insertionOf: 'مرتكز',
    layers: 'الطبقات', bones: 'العظام', muscles: 'العضلات', arteries: 'الشرايين', veins: 'الأوردة', nerves: 'الأعصاب', ligaments: 'الأربطة',
  },
  en: {
    views: 'Views', labels: 'Labels', lang: 'Language', clip: 'Cut', xray: 'X-ray', quiz: 'Quiz', reset: 'Reset',
    anterior: 'Anterior', posterior: 'Posterior', medial: 'Medial', lateral: 'Lateral', superior: 'Superior', inferior: 'Inferior',
    sagittal: 'Sagittal', coronal: 'Coronal', transverse: 'Transverse', off: 'Off', where: 'Where is', correct: 'Correct', wrong: 'Wrong',
    result: 'Score', again: 'Try again', stop: 'Stop', step: 'Step', tapHint: 'Tap the spot on the model',
    originOf: 'Origin of', insertionOf: 'Insertion of',
    layers: 'Layers', bones: 'Bones', muscles: 'Muscles', arteries: 'Arteries', veins: 'Veins', nerves: 'Nerves', ligaments: 'Ligaments',
  },
};
T.la = T.en;

const LANG_BADGE = { ar: 'ع', en: 'EN', la: 'LA' };

export function createUI({ root, lang, actions }) {
  let L = lang || 'en';
  let mode = 'inline';
  let compact = false;
  let state = null;
  const t = (k) => (T[L] || T.en)[k] || k;
  const nameIn = (n) => (n && (n[L] || n.en || n.la || n.ar)) || '';

  root.innerHTML = `
    <div class="steps" hidden>
      <button class="ib" data-a="prev">${icon('prev')}</button>
      <div class="steps-title"></div>
      <button class="ib" data-a="next">${icon('next')}</button>
    </div>
    <div class="quiz" hidden>
      <div class="quiz-q"></div>
      <div class="quiz-s"></div>
      <button class="ib small" data-a="quiz-stop">${icon('close')}</button>
    </div>
    <div class="info" hidden>
      <button class="ib small info-x" data-a="info-close">${icon('close')}</button>
      <div class="info-ar"></div>
      <div class="info-sub"></div>
      <div class="info-en"></div>
      <div class="info-def"></div>
    </div>
    <div class="pop views-pop" hidden></div>
    <div class="pop clip-pop" hidden>
      <div class="seg"></div>
      <input type="range" min="-100" max="100" value="0" class="clip-range" />
      <div class="row"><button class="ib small" data-a="clip-flip">${icon('flip')}</button><button class="chip" data-a="clip-off"></button></div>
    </div>
    <div class="pop layers-pop" hidden></div>
    <div class="bar">
      <button class="tb" data-a="views" data-k="full float">${icon('views')}<span></span></button>
      <button class="tb" data-a="layers" data-k="full float" hidden>${icon('layers')}<span></span></button>
      <button class="tb" data-a="labels" data-k="full float inline">${icon('labels')}<span></span></button>
      <button class="tb lang" data-a="lang" data-k="full">${icon('lang')}<span></span><b class="badge"></b></button>
      <button class="tb" data-a="clip" data-k="full">${icon('clip')}<span></span></button>
      <button class="tb" data-a="xray" data-k="full">${icon('xray')}<span></span></button>
      <button class="tb" data-a="quiz" data-k="full float">${icon('quiz')}<span></span></button>
      <button class="tb" data-a="reset" data-k="full float inline">${icon('reset')}<span></span></button>
    </div>`;

  const $ = (s) => root.querySelector(s);
  const bar = $('.bar');
  const viewsPop = $('.views-pop');
  const clipPop = $('.clip-pop');
  const info = $('.info');
  const quiz = $('.quiz');
  const steps = $('.steps');
  const layersPop = $('.layers-pop');
  let clipState = null;
  let layerState = [];

  function closePops(except) {
    if (except !== viewsPop) viewsPop.hidden = true;
    if (except !== clipPop) clipPop.hidden = true;
    if (except !== layersPop) layersPop.hidden = true;
  }

  function renderLayers() {
    layersPop.innerHTML = layerState.map((l) => `
      <div class="lrow" data-layer="${l.id}">
        <button class="chip${l.on ? ' on' : ''}" data-ltoggle="${l.id}">${t(l.id)}</button>
        <input type="range" min="10" max="100" value="${Math.round((l.opacity ?? 1) * 100)}" data-lop="${l.id}" />
      </div>`).join('');
  }

  function renderTexts() {
    for (const b of bar.querySelectorAll('.tb')) b.querySelector('span').textContent = t(b.dataset.a);
    $('.lang .badge').textContent = LANG_BADGE[L] || 'ع';
    viewsPop.innerHTML = ['anterior', 'posterior', 'medial', 'lateral', 'superior', 'inferior']
      .map((v) => `<button class="chip" data-view="${v}">${t(v)}</button>`).join('');
    $('.seg').innerHTML = ['sagittal', 'coronal', 'transverse']
      .map((a) => `<button class="chip" data-axis="${a}">${t(a)}</button>`).join('');
    $('[data-a="clip-off"]').textContent = t('off');
    root.dir = L === 'ar' ? 'rtl' : 'ltr';
    syncClip(clipState);
    renderLayers();
  }

  root.addEventListener('pointerdown', (e) => e.stopPropagation());
  root.addEventListener('click', (e) => {
    const vb = e.target.closest('[data-view]');
    if (vb) { actions.view(vb.dataset.view); closePops(); return; }
    const ab = e.target.closest('[data-axis]');
    if (ab) {
      const off = clipState ? clipState.offset : 0;
      actions.clip({ axis: ab.dataset.axis, offset: off, flip: clipState ? clipState.flip : false });
      return;
    }
    const lt = e.target.closest('[data-ltoggle]');
    if (lt) {
      const l = layerState.find((x) => x.id === lt.dataset.ltoggle);
      if (l) actions.layer(l.id, { visible: !l.on });
      return;
    }
    const b = e.target.closest('[data-a]');
    if (!b) return;
    switch (b.dataset.a) {
      case 'views': viewsPop.hidden = !viewsPop.hidden; closePops(viewsPop); break;
      case 'layers': layersPop.hidden = !layersPop.hidden; closePops(layersPop); break;
      case 'clip':
        clipPop.hidden = !clipPop.hidden; closePops(clipPop);
        if (!clipPop.hidden && !clipState) actions.clip({ axis: 'sagittal', offset: 0, flip: false });
        break;
      case 'clip-flip': if (clipState) actions.clip({ ...clipState, flip: !clipState.flip }); break;
      case 'clip-off': actions.clip(null); clipPop.hidden = true; break;
      case 'labels': actions.labels(); break;
      case 'lang': actions.lang(); break;
      case 'xray': actions.xray(); break;
      case 'quiz': closePops(); actions.quiz(); break;
      case 'quiz-stop': actions.quiz(); break;
      case 'reset': closePops(); actions.reset(); break;
      case 'prev': actions.step(-1); break;
      case 'next': actions.step(1); break;
      case 'info-close': actions.closeInfo(); break;
      default: break;
    }
  });
  layersPop.addEventListener('input', (e) => {
    const id = e.target.dataset && e.target.dataset.lop;
    if (id) actions.layer(id, { opacity: (+e.target.value) / 100 });
  });
  $('.clip-range').addEventListener('input', (e) => {
    if (!clipState) return;
    actions.clip({ ...clipState, offset: (+e.target.value) / 100 });
  });

  function applyVisibility() {
    const key = compact && mode !== 'full' ? 'inline' : (mode === 'full' ? 'full' : mode === 'floating' ? 'float' : 'inline');
    for (const b of bar.querySelectorAll('.tb')) b.hidden = !b.dataset.k.split(' ').includes(key) || (b.dataset.a === 'layers' && layerState.length < 2);
    if (key === 'inline') layersPop.hidden = true;
    root.classList.toggle('m-inline', key === 'inline');
    root.classList.toggle('m-full', key === 'full');
    if (key !== 'full') clipPop.hidden = true;
    const hasSteps = state && state.config && Array.isArray(state.config.steps) && state.config.steps.length > 0;
    steps.hidden = !hasSteps || key === 'inline';
  }

  function syncClip(c) {
    clipState = c;
    for (const b of root.querySelectorAll('[data-axis]')) b.classList.toggle('on', !!c && c.axis === b.dataset.axis);
    const r = $('.clip-range');
    if (c) r.value = Math.round((c.offset || 0) * 100);
    bar.querySelector('[data-a="clip"]').classList.toggle('on', !!c);
  }

  renderTexts();

  return {
    setMode(m) { mode = m; applyVisibility(); },
    setHostToolbar(on) { root.classList.toggle('host', !!on); if (on) closePops(); },
    setCompact(c) { compact = c; applyVisibility(); },
    setLang(l) { L = l; renderTexts(); if (state && state.quiz) this.showQuiz(state.quiz, L); },
    onModelLoaded(s) {
      state = s;
      info.hidden = true;
      quiz.hidden = true;
      closePops();
      applyVisibility();
      syncLabelsBtn(s.labelsVisible);
      if (!steps.hidden) this.syncSteps(-1, s.config.steps, L);
    },
    showInfo({ name, def, sub, subColor }) {
      const n = name || {};
      const main = nameIn(n);
      $('.info-ar').textContent = main;
      $('.info-ar').dir = L === 'ar' ? 'rtl' : 'ltr';
      const subEl = $('.info-sub');
      subEl.textContent = sub || '';
      subEl.hidden = !sub;
      subEl.style.color = subColor || '';
      // Second line: the Latin term (or English under Arabic).
      const second = L === 'ar' ? [n.en, n.la].filter(Boolean).join(' · ') : (n.la && n.la !== main ? n.la : '');
      $('.info-en').textContent = second;
      $('.info-en').hidden = !second;
      const d = def || {};
      const text = (L === 'ar' ? d.ar : d.en) || d.en || '';
      $('.info-def').textContent = text;
      $('.info-def').dir = L === 'ar' && d.ar ? 'rtl' : 'ltr';
      $('.info-def').hidden = !text || (compact && mode === 'inline');
      // Colour bar = the colour of the bone part / attachment on the model.
      info.style.borderInlineStart = subColor ? `4px solid ${subColor}` : '';
      info.hidden = false;
    },
    hideInfo() { info.hidden = true; },
    syncClip,
    syncLayers(list) {
      const had = layerState.length;
      layerState = list || [];
      // Keep the slider being dragged: only redraw when the rows change.
      const rows = layersPop.querySelectorAll('.lrow');
      if (rows.length !== layerState.length || had !== layerState.length) renderLayers();
      else {
        for (const l of layerState) {
          const c = layersPop.querySelector(`[data-ltoggle="${l.id}"]`);
          if (c) c.classList.toggle('on', l.on);
        }
      }
      applyVisibility();
    },
    syncXray(on) { bar.querySelector('[data-a="xray"]').classList.toggle('on', on); },
    syncLabels(on) { syncLabelsBtn(on); },
    showQuiz(q, lang) {
      const item = q.items[q.index];
      const name = nameIn(item.name);
      if (item.att) {
        const kind = item.att === 'origin' ? t('originOf') : t('insertionOf');
        $('.quiz-q').textContent = `${kind} ${name}?`;
      } else {
        $('.quiz-q').textContent = lang === 'ar' ? `${t('where')}: ${name}؟` : `${t('where')} ${name}?`;
      }
      $('.quiz-s').textContent = `${q.score} / ${q.items.length}`;
      quiz.classList.remove('ok', 'bad', 'done');
      quiz.hidden = false;
      info.hidden = true;
      bar.querySelector('[data-a="quiz"]').classList.add('on');
    },
    quizFeedback(correct, item, picked) {
      quiz.classList.toggle('ok', correct);
      quiz.classList.toggle('bad', !correct);
      $('.quiz-q').textContent = correct ? `${t('correct')} ✓` : `${t('wrong')} — ${nameIn(item.name)}`;
    },
    quizDone(score, total) {
      quiz.classList.remove('ok', 'bad');
      quiz.classList.add('done');
      $('.quiz-q').textContent = `${t('result')}: ${score} / ${total}`;
      $('.quiz-s').textContent = '';
    },
    hideQuiz() { quiz.hidden = true; bar.querySelector('[data-a="quiz"]').classList.remove('on'); },
    syncSteps(i, list, lang) {
      if (!list || !list.length) { steps.hidden = true; return; }
      const st = i >= 0 ? list[i] : null;
      const title = st && st.title ? (st.title[lang] || st.title.en || st.title.ar) : `${t('step')} 1`;
      $('.steps-title').textContent = `${title}  (${Math.max(1, i + 1)}/${list.length})`;
    },
  };

  function syncLabelsBtn(on) { bar.querySelector('[data-a="labels"]').classList.toggle('on', !!on); }
}
