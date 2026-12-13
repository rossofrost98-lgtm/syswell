/* Supernova — сайт. Без cookie, localStorage и сторонних скриптов: язык хранится только в адресе (?lang=). */
(function () {
  'use strict';
  var doc = document.documentElement;
  doc.classList.add('js');
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  var LEGAL = 'https://github.com/rossofrost98-lgtm/syswell/blob/main/docs/legal/';

  var q = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var lang = doc.lang || 'ru';
  var SHA_LABEL = { ru: 'SHA-256 файла Supernova.exe', en: 'SHA-256 of Supernova.exe', kk: 'Supernova.exe SHA-256' };

  /* ---------- Почта: собираем адрес скриптом, чтобы его не собирали спам-боты ---------- */
  q('.js-mail').forEach(function (a) {
    var m = a.getAttribute('data-u') + '@' + a.getAttribute('data-d');
    a.href = 'mailto:' + m; a.textContent = m;
  });

  /* ---------- Справочник кодов: фильтр по вводу и ?q= из адреса ---------- */
  var eq = document.getElementById('errq');
  if (eq) {
    var items = q('.errlist li[data-s]'), groups = q('.errgroup'), cnt = document.getElementById('errcount');
    var norm = function (v) { return v.toLowerCase().replace(/\s+/g, ' ').trim(); };
    var filt = function () {
      var v = norm(eq.value), n = 0;
      items.forEach(function (li) { var ok = !v || li.getAttribute('data-s').indexOf(v) >= 0 || li.getAttribute('data-s').replace(/^0x0*/, '0x').indexOf(v.replace(/^0x0*/, '0x')) >= 0; li.hidden = !ok; if (ok) n++; });
      groups.forEach(function (g) { g.hidden = !q('li[data-s]:not([hidden])', g).length; });
      if (cnt) cnt.textContent = v ? ('Найдено: ' + n) : '';
    };
    var q0 = new URLSearchParams(location.search).get('q');
    if (q0) eq.value = q0;
    eq.addEventListener('input', filt); filt();
  }

  /* ---------- Версия и контрольная сумма из release/version.json ---------- */
  var sha = '';
  function renderSha() {
    var el = document.getElementById('sha');
    if (el) el.textContent = sha ? (SHA_LABEL[lang] || SHA_LABEL.ru) + ': ' + sha : '';
  }
  if (window.fetch) {
    fetch('https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json', { cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer' })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j) return;
        var ve = document.getElementById('ver'); if (j.version && ve) ve.textContent = j.version;
        if (j.sha256 && /^[0-9a-f]{64}$/i.test(j.sha256)) { sha = j.sha256; renderSha(); }
      })
      .catch(function () { /* без сети остаётся версия, вписанная в страницу */ });
  }

  /* ---------- Шапка при прокрутке ---------- */
  var navEl = document.querySelector('.nav');
  var onScroll = function () { navEl.classList.toggle('is-scrolled', window.scrollY > 10); };
  window.addEventListener('scroll', onScroll, { passive: true }); onScroll();

  /* ---------- Тур: на телефоне картинка под каждым шагом ---------- */
  q('.step').forEach(function (s) {
    var src = document.querySelector('.tour-img[data-key="' + s.getAttribute('data-shot') + '"]');
    if (!src) return;
    var c = src.cloneNode(true);
    c.className = 'shot tour-mobile-shot';
    s.appendChild(c);
  });


  /* ---------- Появление при прокрутке, счётчики, кольцо ---------- */
  function countUp(el) {
    var to = +el.getAttribute('data-count'), t0 = null, dur = 1400;
    if (reduce || to === 0) { el.textContent = to; return; }
    var step = function (t) {
      if (!t0) t0 = t;
      var p = Math.min(1, (t - t0) / dur), e = 1 - Math.pow(1 - p, 3);
      el.textContent = Math.round(to * e);
      if (p < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
  function ring() {
    var fg = document.querySelector('.ring-fg'), num = document.getElementById('ringNum');
    if (!fg) return;
    var C = 2 * Math.PI * 84, val = 97;
    fg.style.strokeDashoffset = String(C * (1 - val / 100));
    if (reduce) { num.textContent = val; return; }
    var t0 = null, step = function (t) {
      if (!t0) t0 = t;
      var p = Math.min(1, (t - t0) / 2000), e = 1 - Math.pow(1 - p, 3);
      num.textContent = Math.round(val * e);
      if (p < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }

  if ('IntersectionObserver' in window) {
    var io = new IntersectionObserver(function (es) {
      es.forEach(function (e) {
        if (!e.isIntersecting) return;
        var el = e.target;
        el.classList.add('is-in');
        q('[data-count]', el).forEach(countUp);
        if (el.classList.contains('ring-box')) ring();
        io.unobserve(el);
      });
    }, { threshold: 0.15, rootMargin: '0px 0px -40px 0px' });
    q('.reveal').forEach(function (el, i) {
      el.style.transitionDelay = ((i % 4) * 70) + 'ms';
      io.observe(el);
    });

    // Тур: какой шаг в середине экрана — тот скриншот и показываем.
    var imgs = q('.tour-img');
    var so = new IntersectionObserver(function (es) {
      es.forEach(function (e) {
        if (!e.isIntersecting) return;
        q('.step').forEach(function (s) { s.classList.toggle('is-on', s === e.target); });
        var k = e.target.getAttribute('data-shot');
        imgs.forEach(function (im) { im.classList.toggle('is-on', im.getAttribute('data-key') === k); });
      });
    }, { rootMargin: '-45% 0px -45% 0px' });
    q('.step').forEach(function (s) { so.observe(s); });
  } else {
    q('.reveal').forEach(function (el) { el.classList.add('is-in'); });
    q('[data-count]').forEach(countUp); ring();
  }

  /* ---------- Сравнение тем ---------- */
  var cmp = document.getElementById('cmp'), box = document.querySelector('.compare');
  if (cmp && box) {
    var upd = function () { box.style.setProperty('--pos', cmp.value + '%'); cmp.setAttribute('aria-valuetext', cmp.value + '%'); };
    cmp.addEventListener('input', upd); upd();
  }

  /* ---------- Лёгкий наклон скриншота за мышью ---------- */
  var tilt = document.querySelector('[data-tilt]');
  if (tilt && !reduce && window.matchMedia('(hover: hover) and (min-width: 1025px)').matches) {
    var img = tilt.querySelector('.shot');
    tilt.addEventListener('mousemove', function (ev) {
      var r = tilt.getBoundingClientRect();
      var x = (ev.clientX - r.left) / r.width - 0.5, y = (ev.clientY - r.top) / r.height - 0.5;
      img.style.transform = 'rotateY(' + (-6 + x * 10) + 'deg) rotateX(' + (3 - y * 8) + 'deg)';
    });
    tilt.addEventListener('mouseleave', function () { img.style.transform = ''; });
  }

  /* ---------- Звёзды, как на фоне «Туманность» ---------- */
  var cv = document.querySelector('.stars');
  if (cv && cv.getContext) {
    var ctx = cv.getContext('2d'), stars = [], dpr = Math.min(window.devicePixelRatio || 1, 2), W, H, raf;
    var size = function () {
      W = cv.clientWidth; H = cv.clientHeight; cv.width = W * dpr; cv.height = H * dpr; ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      var n = Math.round(W * H / 9000); stars = [];
      for (var i = 0; i < n; i++) stars.push({ x: Math.random() * W, y: Math.random() * H, r: Math.random() * 1.2 + 0.2, p: Math.random() * 6.28, s: 0.4 + Math.random() * 1.2 });
    };
    var draw = function (t) {
      ctx.clearRect(0, 0, W, H);
      for (var i = 0; i < stars.length; i++) {
        var s = stars[i], a = reduce ? 0.6 : 0.35 + 0.35 * Math.sin(s.p + t / 1000 * s.s);
        ctx.globalAlpha = a; ctx.fillStyle = i % 9 === 0 ? '#7DFFC4' : '#E6EFEA';
        ctx.beginPath(); ctx.arc(s.x, s.y, s.r, 0, 6.283); ctx.fill();
      }
      if (!reduce) raf = requestAnimationFrame(draw);
    };
    size(); draw(0);
    window.addEventListener('resize', function () { cancelAnimationFrame(raf); size(); draw(performance.now()); });
    document.addEventListener('visibilitychange', function () {
      cancelAnimationFrame(raf);
      if (!document.hidden && !reduce) raf = requestAnimationFrame(draw);
    });
  }
})();
