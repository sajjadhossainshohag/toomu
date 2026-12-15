/// The page a TV's web browser opens for TV Link (see tv_server.dart): one self-contained HTML file (inline
/// CSS and JavaScript, nothing from the internet) with a full-screen HTML5 player.
///
/// Written for old smart-TV browsers too (Samsung Tizen, LG webOS, Android TV browsers, older Chromium and
/// WebKit): the script is ES5 only (no arrow functions, let/const, classes, template strings or optional
/// chaining), the link to the phone is a WebSocket with XHR polling when that fails, and everything works with
/// a TV remote (arrows, OK, Back, media keys), a mouse and keyboard, or touch. Sizes follow the screen's
/// height, so a 1080p or 4K TV, a laptop and a phone all get a fitting size; TVs keep a 5% overscan margin.
abstract final class TvPage {
  static String html(String token) => _html.replaceFirst('__TOOMU_TOKEN__', token);

  static const _html = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#000000">
<title>Toomu TV Link</title>
<style>
html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; color: #fff; overflow: hidden;
  font-family: Roboto, "Segoe UI", "Samsung One", "LG Smart", Helvetica, Arial, sans-serif;
  -webkit-user-select: none; user-select: none; -webkit-tap-highlight-color: transparent; }
html { font-size: 16px; }
@media (min-width: 800px) and (min-height: 560px) { html { font-size: 2.9vh; } }
body.nocursor, body.nocursor * { cursor: none; }
#v { position: fixed; left: 0; top: 0; width: 100%; height: 100%; background: #000; object-fit: contain; }
#v::cue { font-size: 1.15em; background: rgba(0, 0, 0, 0.65); color: #fff; }
.ui { position: fixed; left: 0; top: 0; right: 0; bottom: 0; opacity: 1;
  -webkit-transition: opacity .25s; transition: opacity .25s; }
.ui.off { opacity: 0; }
.ui.off * { pointer-events: none; }
.shade-top, .shade-bottom { position: absolute; left: 0; right: 0; }
.shade-top { top: 0; height: 30%;
  background: -webkit-linear-gradient(top, rgba(0,0,0,.8), rgba(0,0,0,0));
  background: linear-gradient(to bottom, rgba(0,0,0,.8), rgba(0,0,0,0)); }
.shade-bottom { bottom: 0; height: 45%;
  background: -webkit-linear-gradient(bottom, rgba(0,0,0,.85), rgba(0,0,0,0));
  background: linear-gradient(to top, rgba(0,0,0,.85), rgba(0,0,0,0)); }
/* 3% of the screen kept clear; 5% on TV-sized screens (overscan). */
.top { position: absolute; left: 3%; right: 3%; top: 3%; }
.bottom { position: absolute; left: 3%; right: 3%; bottom: 3%; }
@media (min-width: 1200px) and (min-height: 650px) {
  .top { left: 5%; right: 5%; top: 5%; }
  .bottom { left: 5%; right: 5%; bottom: 5%; }
}
.brand { font-size: .8rem; letter-spacing: .08em; text-transform: uppercase; color: rgba(255,255,255,.65); }
.dot { display: inline-block; width: .55rem; height: .55rem; border-radius: 50%; background: #3ddc84;
  margin-right: .4rem; vertical-align: middle; }
.dot.lost { background: #ff5252; }
.title { font-size: 1.6rem; font-weight: 700; line-height: 1.25; margin-top: .3rem; max-height: 2.5em; overflow: hidden; }
.chapter { font-size: 1.05rem; color: rgba(255,255,255,.8); margin-top: .3rem; }
.note { display: none; font-size: .95rem; color: #ffd166; margin-top: .5rem; max-width: 46rem; }
.barwrap { position: relative; padding: .9rem 0; cursor: pointer; outline: none; border-radius: .4rem; }
.bar { position: relative; height: .45rem; background: rgba(255,255,255,.28); border-radius: .25rem; }
.buf, .fill { position: absolute; left: 0; top: 0; bottom: 0; width: 0; border-radius: .25rem; }
.buf { background: rgba(255,255,255,.4); }
.fill { background: #ff3d5a; }
.mark { position: absolute; top: 0; bottom: 0; width: .25rem; margin-left: -.125rem; background: rgba(0,0,0,.75); }
.knob { position: absolute; top: 50%; left: 0; width: 1.1rem; height: 1.1rem; margin: -.55rem 0 0 -.55rem;
  border-radius: 50%; background: #ff3d5a; -webkit-transform: scale(0); transform: scale(0);
  -webkit-transition: -webkit-transform .15s; transition: transform .15s; }
.barwrap:hover .knob, .barwrap.f .knob, .barwrap:focus .knob { -webkit-transform: scale(1); transform: scale(1); }
.barwrap.f .bar, .barwrap:focus .bar { height: .7rem; }
.barwrap.f .knob, .barwrap:focus .knob { width: 1.5rem; height: 1.5rem; margin: -.75rem 0 0 -.75rem;
  box-shadow: 0 0 0 .25rem rgba(255,255,255,.9); }
.preview { display: none; position: absolute; bottom: 2.2rem; left: 0; padding: .3rem .6rem; border-radius: .4rem;
  background: rgba(0,0,0,.85); font-size: 1rem; white-space: nowrap; -webkit-transform: translateX(-50%); transform: translateX(-50%); }
.times { position: relative; height: 1.6rem; font-size: 1.05rem; color: rgba(255,255,255,.9); }
.times .r { position: absolute; right: 0; top: 0; }
.row { text-align: center; white-space: nowrap; margin-top: .5rem; }
.hint { height: 1.4rem; text-align: center; font-size: .95rem; color: rgba(255,255,255,.75); margin-top: .4rem; }
.btn { display: inline-block; vertical-align: middle; width: 3.3rem; height: 3.3rem; margin: 0 .35rem; padding: 0;
  border: 0; border-radius: 50%; background: rgba(255,255,255,.14); color: #fff; outline: none; cursor: pointer;
  -webkit-transition: -webkit-transform .12s, background .12s; transition: transform .12s, background .12s; }
.btn svg { display: block; width: 58%; height: 58%; margin: 0 auto; fill: currentColor; }
.btn.big { width: 4.4rem; height: 4.4rem; background: rgba(255,255,255,.22); }
.btn.on { color: #ff3d5a; }
.btn:hover { background: rgba(255,255,255,.3); }
.btn.f, .btn:focus { background: #fff; color: #000; -webkit-transform: scale(1.14); transform: scale(1.14);
  box-shadow: 0 0 0 .22rem #ff3d5a; }
.btn.hide { display: none; }
.gap { display: inline-block; width: 1.6rem; }
@media (max-width: 560px) {
  .btn { width: 2.6rem; height: 2.6rem; margin: 0 .12rem; }
  .btn.big { width: 3.4rem; height: 3.4rem; }
  .btn.vol, .gap { display: none; }
  .title { font-size: 1.2rem; }
}
.msg { display: none; position: fixed; left: 50%; top: 50%; width: 80%; max-width: 40rem; padding: 2rem 2rem 1.6rem;
  -webkit-transform: translate(-50%, -50%); transform: translate(-50%, -50%); box-sizing: border-box;
  text-align: center; background: rgba(22, 22, 28, .94); border-radius: 1.2rem; }
.msg h1 { font-size: 1.7rem; margin: .4rem 0 .6rem; }
.msg p { font-size: 1.1rem; line-height: 1.45; color: rgba(255,255,255,.8); margin: 0; }
.msg .wide { width: auto; height: auto; border-radius: 2rem; padding: .7rem 2.2rem; margin-top: 1.3rem; font-size: 1.15rem;
  font-weight: 700; background: #ff3d5a; color: #fff; }
.msg .wide.f, .msg .wide:focus { background: #fff; color: #000; }
.spin { display: none; position: fixed; left: 50%; top: 50%; width: 3.5rem; height: 3.5rem; margin: -1.75rem 0 0 -1.75rem;
  border: .35rem solid rgba(255,255,255,.25); border-top-color: #fff; border-radius: 50%; box-sizing: border-box;
  -webkit-animation: turn 0.9s linear infinite; animation: turn 0.9s linear infinite; }
@-webkit-keyframes turn { to { -webkit-transform: rotate(360deg); } }
@keyframes turn { to { transform: rotate(360deg); } }
.osd { display: none; position: fixed; left: 50%; top: 18%; padding: .6rem 1.4rem; border-radius: 2rem;
  -webkit-transform: translateX(-50%); transform: translateX(-50%); background: rgba(0,0,0,.75);
  font-size: 1.3rem; font-weight: 700; white-space: nowrap; }
</style>
</head>
<body>
<video id="v" preload="auto" playsinline webkit-playsinline x-webkit-airplay="allow"></video>
<div id="ui" class="ui">
  <div class="shade-top"></div>
  <div class="shade-bottom"></div>
  <div class="top">
    <div class="brand"><span id="dot" class="dot lost"></span>Toomu TV Link</div>
    <div id="title" class="title"></div>
    <div id="chapter" class="chapter"></div>
    <div id="note" class="note"></div>
  </div>
  <div class="bottom">
    <div id="barwrap" class="barwrap" tabindex="0" role="slider" aria-label="Position">
      <div id="bar" class="bar"><div id="buf" class="buf"></div><div id="fill" class="fill"></div><div id="marks"></div><div id="knob" class="knob"></div></div>
      <div id="preview" class="preview"></div>
    </div>
    <div class="times"><span id="cur">0:00</span><span id="dur" class="r">0:00</span></div>
    <div id="row" class="row">
      <button id="bPrevCh" class="btn hide" aria-label="Previous chapter"></button>
      <button id="bBack" class="btn" aria-label="Back 10 seconds"></button>
      <button id="bPlay" class="btn big" aria-label="Play"></button>
      <button id="bFwd" class="btn" aria-label="Forward 10 seconds"></button>
      <button id="bNextCh" class="btn hide" aria-label="Next chapter"></button>
      <span class="gap"></span>
      <button id="bSubs" class="btn hide" aria-label="Subtitles"></button>
      <button id="bVolDown" class="btn vol" aria-label="Volume down"></button>
      <button id="bVolUp" class="btn vol" aria-label="Volume up"></button>
      <button id="bFull" class="btn" aria-label="Full screen"></button>
    </div>
    <div id="hint" class="hint"></div>
  </div>
</div>
<div id="spin" class="spin"></div>
<div id="osd" class="osd"></div>
<div id="msg" class="msg">
  <div class="brand">Toomu TV Link</div>
  <h1 id="msgTitle">Connecting to the phone</h1>
  <p id="msgText">Keep Toomu open on the phone, on the same Wi-Fi as this TV.</p>
  <button id="msgBtn" class="btn wide" style="display:none"></button>
</div>
<script>
(function () {
  'use strict';
  var TOKEN = '__TOOMU_TOKEN__';
  var v = document.getElementById('v');
  function $(id) { return document.getElementById(id); }

  // ------------------------------------------------------------ helpers
  function hasClass(el, c) { return (' ' + el.className + ' ').indexOf(' ' + c + ' ') >= 0; }
  function addClass(el, c) { if (!hasClass(el, c)) el.className = (el.className ? el.className + ' ' : '') + c; }
  function removeClass(el, c) {
    el.className = (' ' + el.className + ' ').replace(' ' + c + ' ', ' ').replace(/^\s+|\s+$/g, '');
  }
  function setClass(el, c, on) { if (on) addClass(el, c); else removeClass(el, c); }
  function now() { return new Date().getTime(); }
  function on(el, name, f) { el.addEventListener(name, f, false); }
  function pad(n) { return n < 10 ? '0' + n : '' + n; }
  function fmt(s) {
    if (!isFinite(s) || s < 0) s = 0;
    s = Math.floor(s);
    var h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60, sec = s % 60;
    return h > 0 ? h + ':' + pad(m) + ':' + pad(sec) : m + ':' + pad(sec);
  }
  function duration() { var d = v.duration; return isFinite(d) && d > 0 ? d : (media && media.dur ? media.dur / 1000 : 0); }

  var ICONS = {
    play: '<path d="M8 5v14l11-7z"/>',
    pause: '<path d="M6 5h4v14H6zM14 5h4v14h-4z"/>',
    back: '<path d="M12 5V1L7 6l5 5V7a6 6 0 1 1-6 6H4a8 8 0 1 0 8-8z"/><text x="12.2" y="16.3" font-size="6.6" font-weight="700" text-anchor="middle" font-family="Arial,sans-serif">10</text>',
    fwd: '<path transform="translate(24,0) scale(-1,1)" d="M12 5V1L7 6l5 5V7a6 6 0 1 1-6 6H4a8 8 0 1 0 8-8z"/><text x="11.8" y="16.3" font-size="6.6" font-weight="700" text-anchor="middle" font-family="Arial,sans-serif">10</text>',
    prevCh: '<path d="M6 6h2v12H6zM9.5 12l8.5 6V6z"/>',
    nextCh: '<path d="M6 18l8.5-6L6 6v12zM16 6v12h2V6h-2z"/>',
    subs: '<path d="M20 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2zM4 12h4v2H4v-2zm10 6H4v-2h10v2zm6 0h-4v-2h4v2zm0-4H10v-2h10v2z"/>',
    volDown: '<path d="M18.5 12A4.5 4.5 0 0 0 16 7.97v8.05A4.5 4.5 0 0 0 18.5 12zM5 9v6h4l5 5V4L9 9H5z"/>',
    volUp: '<path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 7.97v8.05A4.5 4.5 0 0 0 16.5 12zM14 3.23v2.06a7 7 0 0 1 0 13.42v2.06a9 9 0 0 0 0-17.54z"/>',
    full: '<path d="M7 14H5v5h5v-2H7v-3zm-2-4h2V7h3V5H5v5zm12 7h-3v2h5v-5h-2v3zM14 5v2h3v3h2V5h-5z"/>'
  };
  function icon(el, name) {
    if (el.getAttribute('data-icon') === name) return;
    el.setAttribute('data-icon', name);
    el.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + ICONS[name] + '</svg>';
  }
  icon($('bPrevCh'), 'prevCh'); icon($('bBack'), 'back'); icon($('bPlay'), 'play'); icon($('bFwd'), 'fwd');
  icon($('bNextCh'), 'nextCh'); icon($('bSubs'), 'subs'); icon($('bVolDown'), 'volDown'); icon($('bVolUp'), 'volUp');
  icon($('bFull'), 'full');

  // ------------------------------------------------------------ state
  var media = null;          // what the phone sent: src, title, subs, chapters, note, dur
  var chapters = [];
  var subIndex = -1;         // the subtitle track showing (-1: none)
  var wantSubs = true;
  var pendingSeek = -1;      // where to go once the video has loaded (seconds)
  var ready = false;         // the video knows its length and sits where the phone asked
  var buffering = false;
  var failed = false;
  var linked = false, everLinked = false, ended = false, denied = false;
  var needPress = false;     // the browser wants a press before playing sound

  // ------------------------------------------------------------ messages on screen
  var msgAction = null;
  function showMsg(title, text, button, action) {
    $('msgTitle').textContent = title;
    $('msgText').textContent = text || '';
    var b = $('msgBtn');
    msgAction = action || null;
    if (button) { b.textContent = button; b.style.display = 'inline-block'; } else { b.style.display = 'none'; }
    $('msg').style.display = 'block';
    if (button) focus(b);
  }
  function hideMsg() {
    $('msg').style.display = 'none';
    msgAction = null;
    // The remote's OK goes to the controls again, not to the hidden button.
    if (focused === $('msgBtn')) focus($('bPlay'));
  }
  function msgShown() { return $('msg').style.display === 'block'; }
  on($('msgBtn'), 'click', function () { var a = msgAction; hideMsg(); if (a) a(); });

  var osdTimer = null;
  function osd(text) {
    var o = $('osd');
    o.textContent = text;
    o.style.display = 'block';
    clearTimeout(osdTimer);
    osdTimer = setTimeout(function () { o.style.display = 'none'; }, 1300);
  }
  function spinner(show) { $('spin').style.display = show ? 'block' : 'none'; }

  // ------------------------------------------------------------ link to the phone
  var ws = null, wsOpen = false, wsFails = 0, polling = false, outbox = [];
  var cid = 'tv' + Math.floor(Math.random() * 1e9).toString(36) + now().toString(36);

  function send(m) {
    if (wsOpen && ws) {
      try { ws.send(JSON.stringify(m)); return; } catch (e) { /* falls through to polling, if on */ }
    }
    if (!polling) return;
    if (m.t === 'status') {
      for (var i = outbox.length - 1; i >= 0; i--) { if (outbox[i].t === 'status') outbox.splice(i, 1); }
    }
    outbox.push(m);
    if (outbox.length > 40) outbox.shift();
  }

  function setLinked(yes) {
    linked = yes;
    setClass($('dot'), 'lost', !yes);
    if (ended) return;
    if (yes) {
      everLinked = true;
      if (!media) showMsg('Connected', 'Waiting for the phone to send the video.');
      else if (msgShown() && !failed && !needPress) hideMsg();
    } else if (!ended && !denied) {
      showMsg(everLinked ? 'Lost the phone' : 'Connecting to the phone',
        'Keep Toomu open on the phone, on the same Wi-Fi as this TV. Trying again.');
    }
  }

  function connect() {
    if (denied || polling) return;
    if (!window.WebSocket) { startPolling(); return; }
    var opened = false, sock;
    try { sock = new WebSocket('ws://' + location.host + '/toomu/tv'); } catch (e) { startPolling(); return; }
    ws = sock;
    var giveUp = setTimeout(function () { if (!opened) { try { sock.close(); } catch (e) { /* closing anyway */ } } }, 6000);
    sock.onopen = function () {
      opened = true; wsOpen = true; wsFails = 0; clearTimeout(giveUp);
      sock.send(JSON.stringify({ t: 'hello', k: TOKEN }));
    };
    sock.onmessage = function (e) {
      var m;
      try { m = JSON.parse(e.data); } catch (x) { return; }
      handle(m);
    };
    sock.onerror = function () { /* onclose follows */ };
    sock.onclose = function () {
      clearTimeout(giveUp);
      if (ws === sock) { ws = null; wsOpen = false; }
      if (denied) return;
      setLinked(false);
      wsFails++;
      // Never opened, twice: this browser or network blocks WebSockets. Asking every second works anywhere.
      if (!opened && wsFails >= 2) { startPolling(); return; }
      // After the phone ended TV Link this keeps knocking, slowly: when it starts again, the page reloads itself.
      setTimeout(connect, ended ? 5000 : Math.min(1000 * wsFails, 5000));
    };
  }

  function startPolling() {
    if (polling) return;
    polling = true;
    outbox.unshift({ t: 'hello' });
    poll();
  }

  function poll() {
    if (denied) return;
    var x = new XMLHttpRequest();
    var msgs = outbox;
    outbox = [];
    var done = false;
    function finish(ok) {
      if (done) return;
      done = true;
      setTimeout(poll, ended ? 5000 : ok ? 1000 : 2500);
    }
    x.open('POST', '/toomu/tv/poll', true);
    x.setRequestHeader('Content-Type', 'text/plain');
    x.onreadystatechange = function () {
      if (x.readyState !== 4) return;
      var r = null;
      try { r = JSON.parse(x.responseText); } catch (e) { r = null; }
      if (r && r.msgs) { for (var i = 0; i < r.msgs.length; i++) handle(r.msgs[i]); }
      if (x.status === 200 && r) {
        if (!linked && !ended) setLinked(true);
        // The phone forgot this TV (it stopped asking for a while): say hello again.
        if (!r.joined) outbox.unshift({ t: 'hello' });
        finish(true);
      } else {
        if (x.status !== 403) setLinked(false);
        outbox = msgs.concat(outbox);
        finish(false);
      }
    };
    setTimeout(function () { if (!done) { try { x.abort(); } catch (e) { /* gone */ } } }, 10000);
    x.send(JSON.stringify({ k: TOKEN, id: cid, msgs: msgs }));
  }

  var lastCommand = 0;     // the number of the phone's last command, sent back with each report
  function handle(m) {
    if (!m || !m.t) return;
    if (typeof m.n === 'number') lastCommand = m.n;
    switch (m.t) {
      case 'welcome': if (!ended) setLinked(true); break;
      case 'load': load(m); break;
      case 'play': play(); break;
      case 'pause': v.pause(); showUi(); break;
      case 'seek': seekTo(m.pos / 1000, true); break;
      case 'subs': wantSubs = !!m.on; applySubs(wantSubs ? Math.max(0, subIndex) : -1); break;
      case 'volume': setVolume(m.v); break;
      case 'mute': v.muted = !!m.on; osd(v.muted ? 'Sound off' : 'Sound on'); report(); break;
      case 'end': finishLink(); break;
      case 'denied': outdated(); break;
    }
  }

  function finishLink() {
    ended = true;
    media = null;
    ready = false;
    try { v.pause(); } catch (e) { /* nothing playing */ }
    spinner(false);
    setLinked(false);
    showMsg('TV Link ended', 'The video carries on on the phone. Start Play on TV there again and this page follows.');
    if (ws) { try { ws.close(); } catch (e) { /* closing anyway */ } }
  }

  function outdated() {
    denied = true;
    // The phone started a new TV Link: its page has a new key. Reload to get it (not over and over).
    var before = /again=(\d+)/.exec(location.search);
    if (!before || now() - parseInt(before[1], 10) > 30000) {
      showMsg('Updating', 'Getting the newest page from the phone.');
      setTimeout(function () { location.replace('/?again=' + now()); }, 1200);
    } else {
      showMsg('This page is out of date', 'Open the address shown on the phone again.');
    }
  }

  // ------------------------------------------------------------ the video
  function load(m) {
    var md = m.media;
    if (!md || !md.src) return;
    var same = media && media.src === md.src;
    media = md;
    ended = false;
    $('title').textContent = md.title || '';
    var note = $('note');
    note.textContent = md.note || '';
    note.style.display = md.note ? 'block' : 'none';
    chapters = md.chapters || [];
    wantSubs = m.subsOn !== false;
    setClass($('bPrevCh'), 'hide', chapters.length < 2);
    setClass($('bNextCh'), 'hide', chapters.length < 2);
    setClass($('bSubs'), 'hide', !md.subs || md.subs.length === 0);
    var at = (m.at || 0) / 1000;
    if (!same) {
      failed = false;
      ready = false;
      retries = 0;
      pendingSeek = at;
      while (v.firstChild) v.removeChild(v.firstChild);
      var subs = md.subs || [];
      for (var i = 0; i < subs.length; i++) {
        var t = document.createElement('track');
        t.kind = 'subtitles';
        t.label = subs[i].label || ('Subtitles ' + (i + 1));
        t.srclang = subs[i].lang || 'und';
        t.src = subs[i].src;
        on(t, 'load', liftCues);
        v.appendChild(t);
      }
      v.src = md.src;
      try { v.load(); } catch (e) { /* the src is enough */ }
      spinner(true);
      drawMarks();
    } else if (Math.abs(v.currentTime - at) > 3) {
      seekTo(at, false);
    }
    applySubs(wantSubs ? Math.max(0, subIndex) : -1);
    if (linked) hideMsg();
    if (m.play) play(); else v.pause();
    showUi();
    focus($('bPlay'));
  }

  function play() {
    if (!media) return;
    if (v.ended) v.currentTime = 0;
    var p;
    try { p = v.play(); } catch (e) { p = null; }
    if (p && typeof p.then === 'function') {
      p.then(function () {
        if (needPress) { needPress = false; hideMsg(); }
      }, function (err) {
        // Browsers start sound only after a press on the page (a laptop's Chrome, some TVs).
        if (err && err.name === 'NotAllowedError') {
          needPress = true;
          showMsg('Ready to play', 'Press OK on the remote (or click) to start.', 'Play', function () { needPress = false; play(); });
          report();
        }
      });
    }
  }
  function togglePlay() { if (v.paused || v.ended) play(); else v.pause(); showUi(); }

  function seekTo(s, fromPhone) {
    var d = duration();
    if (s < 0) s = 0;
    if (d > 0 && s > d - 0.5) s = Math.max(0, d - 0.5);
    if (!ready) { pendingSeek = s; return; }
    try { v.currentTime = s; } catch (e) { pendingSeek = s; }
    if (!fromPhone) report();
    showUi();
  }

  function applySubs(i) {
    var tt = v.textTracks;
    subIndex = tt && i < tt.length ? i : -1;
    if (tt) {
      for (var k = 0; k < tt.length; k++) { tt[k].mode = k === subIndex ? 'showing' : 'disabled'; }
    }
    setClass($('bSubs'), 'on', subIndex >= 0);
    liftCues();
  }

  // While the controls show, subtitles move up above them.
  function liftCues() {
    var tt = v.textTracks;
    if (!tt || subIndex < 0 || subIndex >= tt.length || !tt[subIndex].cues) return;
    var cues = tt[subIndex].cues;
    for (var i = 0; i < cues.length; i++) {
      try { cues[i].line = uiShown ? -6 : 'auto'; } catch (e) { /* an older browser keeps them where they are */ }
    }
  }

  function cycleSubs() {
    var n = v.textTracks ? v.textTracks.length : 0;
    if (!n) return;
    var next = subIndex + 1 >= n ? -1 : subIndex + 1;
    wantSubs = next >= 0;
    applySubs(next);
    osd(next < 0 ? 'Subtitles off' : 'Subtitles: ' + (v.textTracks[next].label || 'on'));
    report();
  }

  function setVolume(x) {
    x = Math.max(0, Math.min(1, Math.round(x * 100) / 100));
    v.volume = x;
    if (x > 0) v.muted = false;
    osd('Volume ' + Math.round(x * 100) + '%');
    report();
  }

  function chapterAt(s) {
    var at = -1;
    for (var i = 0; i < chapters.length; i++) { if (chapters[i].s / 1000 <= s + 0.25) at = i; else break; }
    return at;
  }
  function nextChapter() {
    var i = chapterAt(v.currentTime);
    if (i + 1 < chapters.length) { seekTo(chapters[i + 1].s / 1000, false); osd(chapters[i + 1].title); }
  }
  function previousChapter() {
    var t = v.currentTime, i = chapterAt(t);
    if (i < 0) { seekTo(0, false); return; }
    // A few seconds into a chapter, back goes to its start; right at its start, to the one before.
    var to = t - chapters[i].s / 1000 > 3 || i === 0 ? i : i - 1;
    seekTo(chapters[to].s / 1000, false);
    osd(chapters[to].title);
  }

  function drawMarks() {
    var box = $('marks'), d = duration(), html = '';
    if (d > 0) {
      for (var i = 1; i < chapters.length; i++) {
        html += '<div class="mark" style="left:' + (chapters[i].s / 10 / d) + '%"></div>';
      }
    }
    box.innerHTML = html;
  }

  var retries = 0;
  function errorText() {
    var e = v.error;
    var code = e ? e.code : 0;
    if (code === 2 && retries < 3) return null; // network: tried again below
    if (code === 2) return 'The video stopped coming from the phone. Check that both are on the same Wi-Fi.';
    return 'This browser can\'t play this video' + (media && media.note ? ': ' + media.note : '. ') +
      (media && media.note ? '' : 'MP4 videos (H.264) play almost everywhere; try another video or the TV\'s other browser.');
  }

  on(v, 'error', function () {
    if (!media || !v.error) return;
    var text = errorText();
    if (text === null) {
      retries++;
      var at = v.currentTime || pendingSeek;
      setTimeout(function () {
        pendingSeek = at; ready = false;
        v.src = media.src;
        try { v.load(); } catch (e) { /* the src is enough */ }
        play();
      }, 1500 * retries);
      return;
    }
    failed = true;
    spinner(false);
    showMsg('Can\'t play this here', text);
    send({ t: 'error', code: v.error.code, msg: text });
  });

  on(v, 'loadedmetadata', function () {
    ready = true;
    if (pendingSeek > 0.5) { try { v.currentTime = pendingSeek; } catch (e) { /* stays at 0 */ } }
    pendingSeek = -1;
    applySubs(wantSubs ? Math.max(0, subIndex) : -1);
    drawMarks();
    report();
  });
  on(v, 'waiting', function () { buffering = true; spinner(true); report(); });
  on(v, 'seeking', function () { spinner(true); });
  on(v, 'playing', function () { buffering = false; spinner(false); failed = false; if (needPress) { needPress = false; hideMsg(); } report(); hideSoon(); });
  on(v, 'canplay', function () { buffering = false; if (!v.seeking) spinner(false); });
  on(v, 'seeked', function () { spinner(false); report(); });
  on(v, 'pause', function () { spinner(false); report(); showUi(); });
  on(v, 'play', function () { report(); hideSoon(); });
  on(v, 'ended', function () { report(); showUi(); focus($('bPlay')); });
  on(v, 'volumechange', function () { report(); });

  function report() {
    // Nothing until the video sits where the phone asked: a "paused at 0:00" while loading would mislead it.
    if (!media || (!ready && !needPress)) return;
    send({
      t: 'status',
      pos: Math.round((pendingSeek >= 0 ? pendingSeek : v.currentTime || 0) * 1000),
      dur: Math.round(duration() * 1000),
      playing: !v.paused && !v.ended,
      buffering: buffering,
      ended: !!v.ended,
      vol: v.volume,
      muted: !!v.muted,
      subs: subIndex >= 0,
      press: needPress,
      n: lastCommand
    });
  }
  setInterval(report, 1000);

  // ------------------------------------------------------------ controls on screen
  var uiShown = true, hideTimer = null;
  function showUi() {
    if (!uiShown) {
      uiShown = true;
      removeClass($('ui'), 'off');
      removeClass(document.body, 'nocursor');
      liftCues();
    }
    hideSoon();
  }
  function hideUi() {
    if (v.paused || !media || dragging) return;
    uiShown = false;
    addClass($('ui'), 'off');
    addClass(document.body, 'nocursor');
    clearPreview();
    liftCues();
  }
  function hideSoon() {
    clearTimeout(hideTimer);
    hideTimer = setTimeout(hideUi, 4000);
  }

  function update() {
    var d = duration(), t = previewAt >= 0 ? previewAt : (pendingSeek >= 0 ? pendingSeek : v.currentTime || 0);
    var pct = d > 0 ? Math.min(100, t / d * 100) : 0;
    $('fill').style.width = pct + '%';
    $('knob').style.left = pct + '%';
    try {
      var b = v.buffered;
      $('buf').style.width = (d > 0 && b && b.length ? Math.min(100, b.end(b.length - 1) / d * 100) : 0) + '%';
    } catch (e) { /* no buffer info */ }
    $('cur').textContent = fmt(t);
    $('dur').textContent = fmt(d);
    var c = chapterAt(t);
    $('chapter').textContent = c >= 0 && chapters.length > 1 ? chapters[c].title : '';
    icon($('bPlay'), v.paused || v.ended ? 'play' : 'pause');
    $('bPlay').setAttribute('aria-label', v.paused || v.ended ? 'Play' : 'Pause');
    if (focused === $('bPlay')) $('hint').textContent = $('bPlay').getAttribute('aria-label');
  }
  setInterval(update, 250);

  // Seeking from the remote: presses add up (faster while held) and the video jumps once they stop.
  var previewAt = -1, previewTimer = null, held = 0;
  function nudge(dir) {
    if (!media) return;
    held++;
    var step = held > 12 ? 60 : held > 4 ? 30 : 10;
    var from = previewAt >= 0 ? previewAt : v.currentTime || 0;
    var d = duration();
    previewAt = Math.max(0, d > 0 ? Math.min(d - 1, from + dir * step) : from + dir * step);
    var p = $('preview');
    p.textContent = fmt(previewAt);
    p.style.left = (d > 0 ? previewAt / d * 100 : 0) + '%';
    p.style.display = 'block';
    showUi();
    update();
    clearTimeout(previewTimer);
    previewTimer = setTimeout(commitPreview, 550);
  }
  function commitPreview() {
    if (previewAt >= 0) seekTo(previewAt, false);
    clearPreview();
  }
  function clearPreview() {
    clearTimeout(previewTimer);
    previewAt = -1;
    $('preview').style.display = 'none';
  }

  // ------------------------------------------------------------ remote and keyboard focus
  var focused = null;
  function visibleButtons() {
    var out = [], all = $('row').getElementsByTagName('button');
    for (var i = 0; i < all.length; i++) {
      if (!hasClass(all[i], 'hide') && all[i].offsetWidth > 0) out.push(all[i]);
    }
    return out;
  }
  function focus(el) {
    if (focused && focused !== el) removeClass(focused, 'f');
    focused = el;
    addClass(el, 'f');
    try { el.focus(); } catch (e) { /* the ring shows anyway */ }
    $('hint').textContent = el.getAttribute('aria-label') && el.id !== 'msgBtn' && el.id !== 'barwrap' ? el.getAttribute('aria-label') : '';
  }
  function moveInRow(dir) {
    var list = visibleButtons(), i = -1;
    for (var k = 0; k < list.length; k++) { if (list[k] === focused) i = k; }
    if (i < 0) { focus($('bPlay')); return; }
    var j = Math.max(0, Math.min(list.length - 1, i + dir));
    focus(list[j]);
  }

  var ACTIONS = {
    bPrevCh: previousChapter,
    bBack: function () { nudge(-1); held = 0; },
    bPlay: togglePlay,
    bFwd: function () { nudge(1); held = 0; },
    bNextCh: nextChapter,
    bSubs: cycleSubs,
    bVolDown: function () { setVolume(v.volume - 0.1); },
    bVolUp: function () { setVolume(v.volume + 0.1); },
    bFull: toggleFullscreen
  };
  var ids = ['bPrevCh', 'bBack', 'bPlay', 'bFwd', 'bNextCh', 'bSubs', 'bVolDown', 'bVolUp', 'bFull'];
  for (var n = 0; n < ids.length; n++) {
    (function (id) {
      on($(id), 'click', function (e) { e.preventDefault(); focus($(id)); ACTIONS[id](); showUi(); });
      on($(id), 'focus', function () { if (focused !== $(id)) focus($(id)); });
    })(ids[n]);
  }

  // Key codes: PCs and Android TV browsers, LG webOS, Samsung Tizen (and older Samsung, Hisense VIDAA).
  var BACK = [8, 27, 461, 10009, 166];
  var PLAY_PAUSE = [179, 10252, 463, 85];
  var PLAY = [415, 250];
  var PAUSE = [19];
  var STOP = [413, 178];
  var FFWD = [417, 228, 90];
  var REW = [412, 227, 89];
  var NEXT = [176, 425, 10233, 427];
  var PREV = [177, 424, 10232, 428];
  function is(list, k) { for (var i = 0; i < list.length; i++) { if (list[i] === k) return true; } return false; }

  function onKey(e) {
    // A laptop's shortcuts (Ctrl+F find, Ctrl+C copy, Ctrl+plus zoom…) stay the browser's.
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    var k = e.keyCode || e.which || 0, key = e.key || '';
    // 85, 89 and 90 are Android's own media key codes, which some TV browsers pass on; on a keyboard they are
    // the letters U, Y and Z, which do nothing here.
    if ((k === 85 || k === 89 || k === 90) && key.length === 1) return;
    var handled = true;
    if (msgShown() && $('msgBtn').style.display !== 'none') {
      if (k === 13 || k === 32 || is(PLAY_PAUSE, k) || is(PLAY, k)) { $('msgBtn').click(); e.preventDefault(); }
      return;
    }
    if (key === 'MediaPlayPause' || is(PLAY_PAUSE, k)) togglePlay();
    else if (key === 'MediaPlay' || is(PLAY, k)) { play(); showUi(); }
    else if (key === 'MediaPause' || is(PAUSE, k)) { v.pause(); showUi(); }
    else if (key === 'MediaStop' || is(STOP, k)) { v.pause(); showUi(); }
    else if (key === 'MediaFastForward' || is(FFWD, k)) nudge(1);
    else if (key === 'MediaRewind' || is(REW, k)) nudge(-1);
    else if (key === 'MediaTrackNext' || is(NEXT, k) || k === 34) { nextChapter(); showUi(); }
    else if (key === 'MediaTrackPrevious' || is(PREV, k) || k === 33) { previousChapter(); showUi(); }
    else if (k === 403 || k === 67) cycleSubs();            // red button, C
    else if (k === 70) toggleFullscreen();                   // F
    else if (k === 77) { v.muted = !v.muted; osd(v.muted ? 'Sound off' : 'Sound on'); } // M
    else if (k === 74) nudge(-1);                            // J
    else if (k === 76) nudge(1);                             // L
    else if (k === 75 || (k === 32 && (!focused || focused === $('barwrap') || !uiShown))) togglePlay(); // K, space
    else if (k === 187 || k === 107 || k === 61) setVolume(v.volume + 0.1);   // +
    else if (k === 189 || k === 109 || k === 173) setVolume(v.volume - 0.1);  // -
    else if (k === 13 || k === 32) {
      if (!uiShown) togglePlay();
      else if (focused === $('barwrap')) { if (previewAt >= 0) commitPreview(); else togglePlay(); }
      else if (focused) focused.click();
      else togglePlay();
    } else if (k >= 37 && k <= 40) {
      arrow(k);
    } else if (key === 'GoBack' || key === 'BrowserBack' || is(BACK, k)) {
      if (uiShown && media && !v.paused) hideUi();
      else if (fullscreenElement()) toggleFullscreen();
      else handled = false; // leave: the browser goes back, or the TV closes it
    } else {
      handled = false;
    }
    if (handled) { e.preventDefault(); if (e.stopPropagation) e.stopPropagation(); }
  }

  function arrow(k) {
    var left = k === 37, right = k === 39, up = k === 38, down = k === 40;
    if (!uiShown) {
      // Controls hidden: left and right seek right away (as YouTube on TVs); up and down bring the controls.
      if (left || right) { focus($('barwrap')); nudge(right ? 1 : -1); } else { showUi(); focus($('bPlay')); }
      return;
    }
    showUi();
    if (focused === $('barwrap')) {
      if (left || right) nudge(right ? 1 : -1);
      else if (down) focus($('bPlay'));
      return;
    }
    if (left || right) moveInRow(right ? 1 : -1);
    else if (up) focus($('barwrap'));
  }

  on(document, 'keydown', onKey);
  on(document, 'keyup', function (e) {
    var k = e.keyCode || e.which || 0;
    if (k === 37 || k === 39 || is(FFWD, k) || is(REW, k) || k === 74 || k === 76) held = 0;
    if (k === 32 || k === 13) e.preventDefault();
  });

  // Media keys on a laptop's keyboard (and some TV remotes) reach the page through Media Session.
  try {
    if (navigator.mediaSession && navigator.mediaSession.setActionHandler) {
      var ms = navigator.mediaSession;
      ms.setActionHandler('play', function () { play(); showUi(); });
      ms.setActionHandler('pause', function () { v.pause(); showUi(); });
      ms.setActionHandler('seekbackward', function () { nudge(-1); held = 0; });
      ms.setActionHandler('seekforward', function () { nudge(1); held = 0; });
      ms.setActionHandler('previoustrack', previousChapter);
      ms.setActionHandler('nexttrack', nextChapter);
    }
  } catch (e) { /* not on this browser */ }

  // ------------------------------------------------------------ mouse and touch
  var lastTouch = 0, dragging = false;
  on(document, 'mousemove', function () { if (now() - lastTouch > 800) showUi(); });
  on(document, 'touchstart', function () { lastTouch = now(); });
  // The controls' layer covers the video: a click on its empty parts is a click on the video.
  function onVideo(t) {
    return t === $('ui') || hasClass(t, 'shade-top') || hasClass(t, 'shade-bottom') || hasClass(t, 'top') || hasClass(t, 'bottom');
  }
  on($('ui'), 'click', function (e) {
    if (!onVideo(e.target || e.srcElement) || !media) return;
    // A tap on a phone brings the controls back first (and hides them again); a click on a laptop plays or pauses.
    if (now() - lastTouch < 800) {
      if (!uiShown) showUi(); else if (v.paused) play(); else hideUi();
    } else {
      togglePlay();
    }
  });
  on($('ui'), 'dblclick', function (e) { if (onVideo(e.target || e.srcElement)) toggleFullscreen(); });

  function barFraction(x) {
    var r = $('bar').getBoundingClientRect();
    return r.width > 0 ? Math.max(0, Math.min(1, (x - r.left) / r.width)) : 0;
  }
  function pointX(e) {
    var t = e.touches && e.touches.length ? e.touches[0] : e.changedTouches && e.changedTouches.length ? e.changedTouches[0] : e;
    return t.clientX;
  }
  function dragTo(e) {
    var d = duration();
    if (!d) return;
    previewAt = barFraction(pointX(e)) * d;
    var p = $('preview');
    p.textContent = fmt(previewAt);
    p.style.left = previewAt / d * 100 + '%';
    p.style.display = 'block';
    update();
  }
  function dragStart(e) { if (!media) return; dragging = true; clearTimeout(previewTimer); dragTo(e); showUi(); e.preventDefault(); }
  function dragMove(e) { if (dragging) { dragTo(e); e.preventDefault(); } }
  function dragEnd() { if (!dragging) return; dragging = false; commitPreview(); hideSoon(); }
  on($('barwrap'), 'mousedown', dragStart);
  on(document, 'mousemove', dragMove);
  on(document, 'mouseup', dragEnd);
  on($('barwrap'), 'touchstart', dragStart);
  on(document, 'touchmove', dragMove);
  on(document, 'touchend', dragEnd);
  on($('barwrap'), 'focus', function () { if (focused !== $('barwrap')) focus($('barwrap')); });

  // ------------------------------------------------------------ full screen
  function fullscreenElement() {
    return document.fullscreenElement || document.webkitFullscreenElement || document.mozFullScreenElement || document.msFullscreenElement || null;
  }
  function toggleFullscreen() {
    var d = document.documentElement;
    try {
      if (fullscreenElement()) {
        var exit = document.exitFullscreen || document.webkitExitFullscreen || document.mozCancelFullScreen || document.msExitFullscreen;
        if (exit) exit.call(document);
      } else {
        var enter = d.requestFullscreen || d.webkitRequestFullscreen || d.mozRequestFullScreen || d.msRequestFullscreen;
        if (enter) enter.call(d);
        else if (v.webkitEnterFullscreen) v.webkitEnterFullscreen();
      }
    } catch (e) { /* the browser said no */ }
  }
  var d0 = document.documentElement;
  if (!(d0.requestFullscreen || d0.webkitRequestFullscreen || d0.mozRequestFullScreen || d0.msRequestFullscreen || v.webkitEnterFullscreen)) {
    addClass($('bFull'), 'hide');
  }

  // ------------------------------------------------------------ start
  showMsg('Connecting to the phone', 'Keep Toomu open on the phone, on the same Wi-Fi as this TV.');
  focus($('bPlay'));
  update();
  connect();
})();
</script>
</body>
</html>
''';
}
