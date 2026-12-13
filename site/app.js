/* Supernova — сайт. Без cookie, localStorage и сторонних скриптов: язык хранится только в адресе (?lang=). */
(function () {
  'use strict';
  var doc = document.documentElement;
  doc.classList.add('js');
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  var LEGAL = 'https://github.com/rossofrost98-lgtm/syswell/blob/main/docs/legal/';

  /* ---------- Переводы (русский берётся из самой страницы) ---------- */
  var T = {
    en: {
      title: 'Supernova — fixes Windows 10 and 11 problems by itself',
      desc: 'Supernova finds and fixes Windows 10 and 11 problems: one-minute check, a score out of 100, step-by-step wizards, everything can be undone. Free, no ads, no data collection.',
      skip: 'Skip to content', brandAria: 'Supernova, back to top', navAria: 'Sections', langAria: 'Site language',
      navFeatures: 'Features', navTour: 'Tour', navSafe: 'Safety', navFaq: 'FAQ', navDownload: 'Download',
      heroEyebrow: 'For Windows 10 and 11 · free',
      heroLead: 'A helper that finds and fixes Windows problems by itself. In plain words, no command line.',
      ctaDownload: 'Download free', ctaOther: 'Other options', heroMeta: 'Windows 10 · 11 · English, Русский, Қазақша',
      altHero: 'Supernova home screen: “Everything works great”, a score ring showing 97 out of 100, CPU, memory, disk and network status, tool tiles and recent actions.',
      statsAria: 'Supernova at a glance',
      stat1: 'seconds for a check', stat2: 'points — a clear PC score', stat3: 'interface languages', stat4: 'data sent to the developer',
      ringAria: 'Example score: 97 out of 100', of100: 'out of 100',
      scoreEyebrow: 'The main idea', scoreTitle: 'One big green button',
      scoreText: 'Press “Check computer” and Supernova does the rest. In a minute you get a score out of 100 and a short list of what is worth fixing. The check itself changes nothing.',
      scoreLi1: 'A “Fix” button next to every problem', scoreLi2: 'Everything in plain words, no jargon', scoreLi3: 'Simple mode: big buttons and only safe actions',
      featEyebrow: 'Features', featTitle: 'Everything it takes to get Windows working again',
      f1t: 'One-minute check', f1p: 'Disks, memory, network, updates, drivers, startup and laptop battery — one button and a clear result.',
      f2t: 'Step-by-step wizards', f2p: 'PC is slow, no internet, can’t print, Windows won’t update, blue screen — the wizard finds the cause.',
      f3t: 'Everything can be undone', f3p: 'A restore point and registry backups before any change. “Undo today’s changes” with one button.',
      f4t: 'Live log', f4p: 'See what the program is doing right now. Copy the log or send it to the developer.',
      f5t: 'No internet? Let’s fix it', f5p: 'DNS, network reset, a disabled adapter, a network driver without internet — from a USB stick or a backup.',
      f6t: 'Network maintenance', f6p: 'For technicians: check and repair many school or office PCs at once, PC fleet view, Telegram reports.',
      f7t: 'Supernova Recovery', f7p: 'When Windows won’t boot: startup repair and network reinstall.',
      f8t: 'Three languages', f8p: 'Russian, Kazakh and English. Switch the language in the app header.',
      tourEyebrow: 'Tour', tourTitle: '“Glass” design and a nebula',
      t1t: 'Simple mode', t1p: 'Big buttons and only safe actions. For everyone who doesn’t want to dig into settings.',
      t2t: 'Pro mode', t2p: 'All tools and detailed checks: hardware, disks, services, winget, BitLocker, registry. “Simple | Pro” switch in the header.',
      t3t: 'Troubleshooting wizards', t3p: 'Pick what’s wrong — the wizard checks the cause and suggests a fix. Every step is explained.',
      t4t: 'Tools by meaning and colour', t4p: 'Network, protection, backups, maintenance, devices — each group has its colour. Search with Ctrl + K.',
      t5t: 'Network PC maintenance', t5p: 'Find a classroom’s computers, service them all at once, install apps and get a report.',
      t6t: 'When Windows won’t boot', t6p: 'Supernova Recovery on a USB stick: Windows recovery menu and network boot.',
      altSimple: 'Supernova Simple mode: home screen with a big green “Check computer” button and a score of 97.',
      altPro: 'Pro mode: system information and a grid of tools — quick diagnostics, maintenance, security, startup, internet speed.',
      altWizards: '“Troubleshooting wizards” window: PC is slow, no internet, can’t print, Windows won’t update, Start doesn’t work, low disk space, blue screen.',
      altTools: '“Tools” page: groups for diagnostics, Windows repair, disks, printers, network, apps and an error reference.',
      altNet: '“Network maintenance” page: list of computers, administrator login and password, action checkboxes and a start button.',
      altRecovery: '“Recovery” window: startup repair and network boot to reinstall Windows.',
      themesEyebrow: 'Dark and light theme', themesTitle: 'Whatever suits you', cmpLabel: 'Compare dark and light theme',
      altLight: 'Supernova light theme: translucent glass cards on a light background.',
      themesNote: 'Drag the slider or press the ← → arrows. Left: dark theme with the live “Nebula” background; right: light theme.',
      safeEyebrow: 'Safe and honest', safeTitle: 'Your computer, your data',
      safeLi1: 'Supernova doesn’t collect your data or send it to the developer. Everything stays on the computer unless you send a report yourself.',
      safeLi2: 'A restore point before changes. Any fix can be rolled back.',
      safeLi3: 'Updates install only when signed with the developer’s key.',
      safeLi4: 'No ads, no paid “boosters”, no pre-ticked checkboxes.',
      safeLi5: 'This site sets no cookies and uses no counters or trackers.',
      altSafe: '“Undo changes” window: create a restore point or undo changes and return the PC to its earlier state.',
      dlEyebrow: 'Download', dlTitle: 'Free. Pick what suits you',
      dl1: 'Install on the PC: shortcuts and uninstall from “Apps”. Recommended.',
      dl2: 'Run without installing, e.g. from a USB stick.',
      dl3: 'Portable for a USB stick: settings stay next to the program, nothing is left on the computer.',
      dlGo: 'Download →',
      smartscreen: 'If Windows shows a blue “Windows protected your PC” window (SmartScreen), click “More info”, then “Run anyway”. Windows greets every new program without a paid code-signing certificate this way; you only need to do it once.',
      dlAgree: 'By downloading the program you accept the', eula2: 'End User License Agreement',
      faqTitle: 'FAQ',
      q1: 'Is it free?', a1: 'Yes, completely. No ads, trials or paid features.',
      q2: 'Can it break Windows?', a2: 'The check changes nothing. Before fixes Supernova creates a restore point and backups, and “Undo today’s changes” brings everything back with one button.',
      q3: 'Why does the antivirus or SmartScreen warn me?', a3: 'The program has no paid code-signing certificate yet, so Windows is careful with any new program. The code is open on GitHub for anyone to read.',
      q4: 'Which Windows versions are supported?', a4: 'Windows 10 and Windows 11. Some fixes need administrator rights — the program asks for them itself.',
      q5: 'How do I update?', a5: 'Supernova checks for updates on start and installs only versions signed with the developer’s key. After an update the “What’s new” window shows the changes.',
      q6: 'What does the program know about me?', a6: 'Nothing is sent to the developer. An error report is sent only if you press “Report a problem” yourself; the screenshot in it is off by default. Details are in the Privacy Policy.',
      footBy: 'Author: Albert Krasnov', footAria: 'Documents and links',
      eula: 'End User License Agreement', privacy: 'Privacy Policy', thirdParty: 'Third-party licenses', contact: 'Contact the author',
      footNote: 'This site uses no cookies, counters or trackers. Windows is a trademark of Microsoft; Supernova is not affiliated with Microsoft.',
      shaLabel: 'SHA-256 of Supernova.exe'
    },
    kk: {
      title: 'Supernova — Windows 10 және 11 қателерін өзі түзететін көмекші',
      desc: 'Supernova Windows 10 және 11 қателерін өзі табады және түзетеді: бір минуттық тексеру, 100 ұпайлық баға, қадамдық шеберлер, бәрін қайтаруға болады. Тегін, жарнамасыз, деректер жинамайды.',
      skip: 'Мазмұнға өту', brandAria: 'Supernova, бет басына', navAria: 'Бөлімдер', langAria: 'Сайт тілі',
      navFeatures: 'Мүмкіндіктер', navTour: 'Көрінісі', navSafe: 'Қауіпсіздік', navFaq: 'Сұрақтар', navDownload: 'Жүктеу',
      heroEyebrow: 'Windows 10 және 11 үшін · тегін',
      heroLead: 'Windows қателерін өзі табатын және түзететін көмекші. Түсінікті тілмен, командалық жолсыз.',
      ctaDownload: 'Тегін жүктеу', ctaOther: 'Басқа нұсқалар', heroMeta: 'Windows 10 · 11 · Қазақша, Русский, English',
      altHero: 'Supernova басты экраны: «Бәрі жақсы жұмыс істейді», 100-ден 97 бағасы бар сақина, процессор, жад, диск және желі күйі, құралдар мен соңғы әрекеттер.',
      statsAria: 'Supernova туралы қысқаша',
      stat1: 'секунд тексеруге', stat2: 'ұпай — компьютердің түсінікті бағасы', stat3: 'интерфейс тілі', stat4: 'дерек әзірлеушіге жіберіледі',
      ringAria: 'Баға мысалы: 100-ден 97', of100: '100-ден',
      scoreEyebrow: 'Басты идея', scoreTitle: 'Бір үлкен жасыл батырма',
      scoreText: '«Компьютерді тексеру» батырмасын басыңыз, қалғанын Supernova өзі жасайды. Бір минуттан кейін 100 ұпайлық бағаны және нені түзету керегінің қысқа тізімін көресіз. Тексерудің өзі ештеңені өзгертпейді.',
      scoreLi1: 'Әр мәселенің жанында «Түзету» батырмасы', scoreLi2: 'Бәрі қарапайым сөзбен, терминсіз', scoreLi3: 'Қарапайым режим: үлкен батырмалар және тек қауіпсіз әрекеттер',
      featEyebrow: 'Мүмкіндіктер', featTitle: 'Windows қайтадан жұмыс істеуі үшін керектің бәрі',
      f1t: 'Бір минуттық тексеру', f1p: 'Дискілер, жад, желі, жаңартулар, драйверлер, автожүктеу және ноутбук батареясы — бір батырма және түсінікті нәтиже.',
      f2t: 'Қадамдық шеберлер', f2p: 'Компьютер баяу, интернет жоқ, басып шығармайды, Windows жаңармайды, көк экран — шебер себебін өзі іздейді.',
      f3t: 'Бәрін қайтаруға болады', f3p: 'Өзгерістер алдында қалпына келтіру нүктесі және тізілім көшірмелері. «Бүгінгі өзгерістерді болдырмау» бір батырмамен.',
      f4t: 'Тірі журнал', f4p: 'Бағдарлама дәл қазір не істеп жатқаны көрінеді. Журналды көшіруге немесе әзірлеушіге жіберуге болады.',
      f5t: 'Интернет жоқ па? Түзетеміз', f5p: 'DNS, желіні қалпына келтіру, өшірілген адаптер, интернетсіз желі драйвері — флешкадан немесе көшірмеден.',
      f6t: 'Желі арқылы қызмет көрсету', f6p: 'Шеберлерге: мектеп немесе кеңсе компьютерлерін бірден тексеру және жөндеу, «ДК паркі», Telegram-дағы есептер.',
      f7t: 'Supernova Recovery', f7p: 'Windows жүктелмегенде: жүктеу кезіндегі қалпына келтіру және желі арқылы қайта орнату.',
      f8t: 'Үш тіл', f8p: 'Орыс, қазақ және ағылшын тілдері. Тіл бағдарлама тақырыбында ауыстырылады.',
      tourEyebrow: 'Көрінісі', tourTitle: '«Шыны» дизайн және тұмандық',
      t1t: 'Қарапайым режим', t1p: 'Үлкен батырмалар және тек қауіпсіз әрекеттер. Баптауларды түсінгісі келмейтіндердің бәріне.',
      t2t: 'Pro режимі', t2p: 'Барлық құралдар мен толық тексерулер: жабдық, дискілер, қызметтер, winget, BitLocker, тізілім. «Қарапайым | Pro» ауыстырғышы тақырыпта.',
      t3t: 'Мәселе шешу шеберлері', t3p: 'Не дұрыс емес екенін таңдаңыз — шебер себебін тексеріп, түзетуді ұсынады. Әр қадам түсіндірілген.',
      t4t: 'Мағынасы мен түсі бойынша құралдар', t4p: 'Желі, қорғау, көшірмелер, қызмет көрсету, құрылғылар — әр топтың өз түсі бар. Ctrl + K арқылы іздеу.',
      t5t: 'Желі арқылы ДК-ге қызмет көрсету', t5p: 'Кабинет компьютерлерін табу, бәріне бірден қызмет көрсету, бағдарламалар орнату және есеп алу.',
      t6t: 'Windows жүктелмегенде', t6p: 'Флешкадағы Supernova Recovery: Windows қалпына келтіру мәзірі және желілік жүктеу.',
      altSimple: 'Supernova қарапайым режимі: үлкен жасыл «Компьютерді тексеру» батырмасы және 97 бағасы бар басты экран.',
      altPro: 'Pro режимі: жүйе туралы мәліметтер және құралдар торы — жылдам диагностика, қызмет көрсету, қауіпсіздік, автожүктеу, интернет жылдамдығы.',
      altWizards: '«Шеберлер: мәселелерді шешу» терезесі: ДК баяу, интернет жоқ, басып шығармайды, Windows жаңармайды, «Бастау» жұмыс істемейді, орын аз, көк экран.',
      altTools: '«Құралдар» беті: диагностика, Windows түзету, дискілер, принтерлер, желі, бағдарламалар топтары және қателер анықтамалығы.',
      altNet: '«Желілік қызмет көрсету» беті: компьютерлер тізімі, әкімші логині мен құпиясөзі, әрекет белгілері және іске қосу батырмасы.',
      altRecovery: '«Қалпына келтіру» терезесі: жүктеу кезіндегі қалпына келтіру және Windows-ты қайта орнатуға арналған желілік жүктеу.',
      themesEyebrow: 'Қараңғы және ашық тақырып', themesTitle: 'Өзіңізге ыңғайлысын таңдаңыз', cmpLabel: 'Қараңғы және ашық тақырыпты салыстыру',
      altLight: 'Supernova ашық тақырыбы: ашық фондағы мөлдір шыны карточкалар.',
      themesNote: 'Сырғытпаны жылжытыңыз немесе ← → көрсеткілерін басыңыз. Сол жақта «Тұмандық» тірі фоны бар қараңғы тақырып, оң жақта ашық тақырып.',
      safeEyebrow: 'Қауіпсіз және адал', safeTitle: 'Сіздің компьютеріңіз — сіздің деректеріңіз',
      safeLi1: 'Supernova деректеріңізді жинамайды және әзірлеушіге жібермейді. Есепті өзіңіз жібермейінше, бәрі компьютерде қалады.',
      safeLi2: 'Өзгерістер алдында қалпына келтіру нүктесі. Кез келген түзетуді кері қайтаруға болады.',
      safeLi3: 'Жаңартулар әзірлеуші кілтімен қол қойылған жағдайда ғана орнатылады.',
      safeLi4: 'Жарнамасыз, ақылы «үдеткішсіз», алдын ала белгіленген құсбелгісіз.',
      safeLi5: 'Бұл сайт cookie орнатпайды, санауыштар мен трекерлерді пайдаланбайды.',
      altSafe: '«Өзгерістерді болдырмау» терезесі: қалпына келтіру нүктесін жасау немесе өзгерістерді болдырмай, ДК-ні бұрынғы күйіне қайтару.',
      dlEyebrow: 'Жүктеу', dlTitle: 'Тегін. Ыңғайлысын таңдаңыз',
      dl1: 'ДК-ге орнату: белгішелер және «Қолданбалар» арқылы жою. Ұсынамыз.',
      dl2: 'Орнатусыз іске қосу, мысалы флешкадан.',
      dl3: 'Флешкаға арналған Portable: баптаулар бағдарламаның жанында сақталады, компьютерде ештеңе қалмайды.',
      dlGo: 'Жүктеу →',
      smartscreen: 'Windows «Windows компьютеріңізді қорғады» деген көк терезені (SmartScreen) көрсетсе, «Толығырақ» (Подробнее), содан кейін «Бәрібір іске қосу» (Выполнить в любом случае) батырмасын басыңыз. Windows ақылы код қолтаңбасы жоқ кез келген жаңа бағдарламаны осылай қарсы алады, мұны бір рет жасау жеткілікті.',
      dlAgree: 'Бағдарламаны жүктей отырып, сіз', eula2: 'Пайдаланушы келісімін қабылдайсыз',
      faqTitle: 'Жиі қойылатын сұрақтар',
      q1: 'Бұл тегін бе?', a1: 'Иә, толығымен. Жарнамасыз, сынақ кезеңсіз және ақылы функцияларсыз.',
      q2: 'Бағдарлама Windows-ты бұзбай ма?', a2: 'Тексеру ештеңені өзгертпейді. Түзету алдында Supernova қалпына келтіру нүктесі мен көшірмелер жасайды, ал «Бүгінгі өзгерістерді болдырмау» бәрін бір батырмамен қайтарады.',
      q3: 'Неге антивирус немесе SmartScreen ескертеді?', a3: 'Бағдарламада әзірге ақылы код қолтаңбасы жоқ, сондықтан Windows кез келген жаңа бағдарламаға сақ қарайды. Код GitHub-та ашық, оны кез келген адам қарай алады.',
      q4: 'Windows-тың қай нұсқалары қолдау көрсетіледі?', a4: 'Windows 10 және Windows 11. Кейбір түзетулерге әкімші құқықтары керек — бағдарлама оны өзі сұрайды.',
      q5: 'Қалай жаңартамын?', a5: 'Supernova іске қосылғанда жаңартуларды өзі тексереді және тек әзірлеуші кілтімен қол қойылған нұсқаларды орнатады. Жаңартудан кейін «Не жаңа» терезесі өзгерістерді көрсетеді.',
      q6: 'Бағдарлама мен туралы не біледі?', a6: 'Әзірлеушіге ештеңе жіберілмейді. Қате туралы есеп «Мәселе туралы хабарлау» батырмасын өзіңіз бассаңыз ғана жіберіледі; ондағы скриншот әдепкіде өшірулі. Толығырақ — Құпиялылық саясатында.',
      footBy: 'Авторы: Альберт Краснов', footAria: 'Құжаттар мен сілтемелер',
      eula: 'Пайдаланушы келісімі', privacy: 'Құпиялылық саясаты', thirdParty: 'Үшінші тарап құрамдастарының лицензиялары', contact: 'Авторға жазу',
      footNote: 'Сайт cookie, санауыштар мен трекерлерді пайдаланбайды. Windows — Microsoft сауда белгісі; Supernova Microsoft-пен байланысты емес.',
      shaLabel: 'Supernova.exe SHA-256'
    }
  };

  /* Исходный русский текст запоминаем, чтобы вернуть его при переключении обратно. */
  var RU = { title: document.title, desc: (document.querySelector('meta[name=description]') || {}).content, shaLabel: 'SHA-256 файла Supernova.exe' };
  var q = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  q('[data-i18n]').forEach(function (el) { RU[el.getAttribute('data-i18n')] = el.textContent; });
  q('[data-i18n-alt]').forEach(function (el) { RU[el.getAttribute('data-i18n-alt')] = el.getAttribute('alt'); });
  q('[data-i18n-aria]').forEach(function (el) { RU[el.getAttribute('data-i18n-aria')] = el.getAttribute('aria-label'); });

  var lang = 'ru';
  var tr = function (k) { return (T[lang] && T[lang][k]) || RU[k] || ''; };

  function setLang(l, push) {
    lang = T[l] ? l : 'ru';
    doc.lang = lang;
    document.title = tr('title');
    var md = document.querySelector('meta[name=description]'); if (md) md.content = tr('desc');
    q('[data-i18n]').forEach(function (el) { el.textContent = tr(el.getAttribute('data-i18n')); });
    q('[data-i18n-alt]').forEach(function (el) { el.setAttribute('alt', tr(el.getAttribute('data-i18n-alt'))); });
    q('[data-i18n-aria]').forEach(function (el) { el.setAttribute('aria-label', tr(el.getAttribute('data-i18n-aria'))); });
    q('.lang button').forEach(function (b) { b.setAttribute('aria-pressed', String(b.getAttribute('data-lang') === lang)); });
    // Скриншоты: английский интерфейс для EN, русский для RU и KZ.
    var shotLang = lang === 'en' ? 'en' : 'ru';
    q('[data-src-key]').forEach(function (img) { img.src = 'img/' + img.getAttribute('data-src-key') + '-' + shotLang + '.webp'; });
    // Документы: английская версия для EN, русская для RU и KZ.
    q('[data-legal]').forEach(function (a) { a.href = LEGAL + a.getAttribute('data-legal') + (lang === 'en' ? '.en.md' : '.ru.md'); });
    renderSha();
    if (push) {
      var u = new URL(location.href); u.searchParams.set('lang', lang);
      try { history.replaceState(null, '', u.pathname + u.search + u.hash); } catch (e) { /* в песочнице адрес не меняется */ }
    }
  }

  var fromUrl = new URLSearchParams(location.search).get('lang');
  var nav = (navigator.language || 'ru').toLowerCase();
  var initial = fromUrl || (nav.indexOf('kk') === 0 ? 'kk' : (/^(ru|uk|be)/.test(nav) ? 'ru' : 'en'));
  q('.lang button').forEach(function (b) { b.addEventListener('click', function () { setLang(b.getAttribute('data-lang'), true); }); });

  /* ---------- Версия и контрольная сумма из release/version.json ---------- */
  var sha = '';
  function renderSha() {
    var el = document.getElementById('sha');
    if (el) el.textContent = sha ? tr('shaLabel') + ': ' + sha : '';
  }
  if (window.fetch) {
    fetch('https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json', { cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer' })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j) return;
        if (j.version) document.getElementById('ver').textContent = j.version;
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

  setLang(initial, false);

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
