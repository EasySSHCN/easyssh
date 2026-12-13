/* ab-captcha.js — L2/L3 客户端编排器（20261207a）
 * 流程：preinit(页面加载) → ensureTicket(提交时)：
 *   init(种子) → 上报 L1 信号 → 服务端按风险分决定：
 *     静默 / PoW(Worker 求解) / 滑条轨迹挑战 / 拒绝
 *   → 发放一次性 HMAC 票据 → login.js 以 X-AB-Ticket 头携带。
 * 与旧 slider-captcha.js 的区别：缺口目标不再由前端生成和判定，
 * 高风险挑战改为“拖到底+轨迹服务端校验”，防 DOM 泄题与一键绕过。
 * CSP：script-src 'self' 兼容；样式走 style-src 'unsafe-inline'（站点已允许）。
 */
'use strict';
window.ABCaptcha = (function () {
  var sid = null, seed = null, sidAt = 0, solving = false, worker = null;

  /* ---------- 基础请求 ---------- */
  function post(path, body) {
    return fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'fetch' },
      body: JSON.stringify(body || {})
    }).then(function (r) { return r.json(); });
  }

  function preinit() {
    if (sid && Date.now() - sidAt < 8 * 60 * 1000) return Promise.resolve();
    return post('/ab/api/init', {}).then(function (j) {
      if (j && j.ok) { sid = j.sid; seed = j.seed; sidAt = Date.now(); }
    }).catch(function () {});
  }

  /* ---------- PoW ---------- */
  function solvePow(salt, bits) {
    return new Promise(function (resolve, reject) {
      try {
        if (!worker) worker = new Worker('/ab-pow.worker.js');
        var onmsg = function (e) {
          worker.removeEventListener('message', onmsg);
          if (e.data && e.data.ok) resolve(e.data.nonce);
          else reject(new Error(e.data && e.data.msg || 'pow-failed'));
        };
        worker.addEventListener('message', onmsg);
        worker.postMessage({ salt: salt, bits: bits });
      } catch (ex) { reject(ex); }
    });
  }

  /* ---------- 高风险：拖底滑条（轨迹交服务端判） ---------- */
  function showSlide(minFrac) {
    return new Promise(function (resolve, reject) {
      var W = 320, H = 46;
      var ov = document.createElement('div');
      ov.className = 'ab-ov';
      ov.innerHTML =
        '<div class="ab-mask"></div>' +
        '<div class="ab-dlg" role="dialog" aria-label="安全验证">' +
        '<div class="ab-head"><span>安全验证</span></div>' +
        '<div class="ab-track" style="width:' + W + 'px;height:' + H + 'px">' +
        '<span class="ab-track-txt">按住滑块拖到最右</span>' +
        '<button class="ab-knob" type="button" aria-label="滑块">&#10148;</button>' +
        '</div></div>';
      var css = document.createElement('style');
      css.textContent =
        '.ab-ov{position:fixed;inset:0;z-index:99999}' +
        '.ab-mask{position:absolute;inset:0;background:rgba(0,0,0,.45)}' +
        '.ab-dlg{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);background:#fff;border-radius:10px;box-shadow:0 12px 40px rgba(0,0,0,.35);padding:12px 16px 16px;font-family:system-ui,"Microsoft YaHei",sans-serif}' +
        '.ab-head{font-size:15px;color:#333;padding:2px 0 10px}' +
        '.ab-track{position:relative;background:#eef1f6;border-radius:8px;overflow:hidden;user-select:none;touch-action:none}' +
        '.ab-track-txt{position:absolute;inset:0;text-align:center;line-height:' + H + 'px;font-size:13px;color:#9aa3b2;pointer-events:none}' +
        '.ab-track.ab-ok{background:#e3f6e5}.ab-track.ab-ok .ab-track-txt{color:#4caf50}' +
        '.ab-knob{position:absolute;top:0;left:0;width:44px;height:' + H + 'px;border:none;border-radius:8px;background:#2f6fe4;color:#fff;font-size:15px;cursor:grab}' +
        '.ab-knob:active{cursor:grabbing}' +
        '.ab-track.ab-shake{animation:abShake .35s}' +
        '@keyframes abShake{0%,100%{transform:translateX(0)}25%{transform:translateX(-7px)}75%{transform:translateX(7px)}}';
      document.head.appendChild(css);
      document.body.appendChild(ov);
      var track = ov.querySelector('.ab-track');
      var knob = ov.querySelector('.ab-knob');
      var path = [];
      var t0p = 0;
      knob.addEventListener('pointerdown', function (ev) {
        ev.preventDefault();
        try { knob.setPointerCapture(ev.pointerId); } catch (e) { /* 捕获被拒时由 window 监听兜底 */ }
        var startX = ev.clientX;
        var max = W - 44;
        t0p = performance.now();
        path = [0, 0, Math.round(ev.clientY)];   // [t, x, y] 起点三元组
        var move = function (e) {
          var dx = Math.max(0, Math.min(max, e.clientX - startX));
          knob.style.left = dx + 'px';
          var t = Math.round(performance.now() - t0p);
          if (path.length >= 3 && t <= path[path.length - 3]) return;  // 同毫秒去重，保时间戳严格递增
          path.push(t, Math.round(dx), Math.round(e.clientY));
        };
        var up = function () {
          window.removeEventListener('pointermove', move);
          window.removeEventListener('pointerup', up);
          window.removeEventListener('pointercancel', up);
          var style = knob.style.left || '0px';
          var dx = parseInt(style, 10) || 0;
          if (dx >= max * minFrac) {
            track.classList.add('ab-ok');
            track.querySelector('.ab-track-txt').textContent = '校验中…';
            resolve({ dur: Math.round(performance.now() - t0p), path: path });
          } else {
            track.classList.add('ab-shake');
            setTimeout(function () {
              document.head.removeChild(css);
              document.body.removeChild(ov);
              reject(new Error('slide-short'));
            }, 420);
          }
        };
        /* 绑 window：无论 setPointerCapture 是否成功都能收到后续指针事件 */
        window.addEventListener('pointermove', move);
        window.addEventListener('pointerup', up);
        window.addEventListener('pointercancel', up);
      });
    });
  }

  function toast(msg) {
    var t = document.createElement('div');
    t.className = 'ab-toast';
    t.textContent = msg;
    t.style.cssText = 'position:fixed;left:50%;top:14%;transform:translateX(-50%);z-index:99999;background:rgba(23,32,54,.92);color:#fff;padding:8px 14px;border-radius:6px;font-size:13px';
    document.body.appendChild(t);
    return { remove: function () { if (t.parentNode) t.parentNode.removeChild(t); } };
  }

  /* ---------- 主流程 ---------- */
  function ensureTicket(action) {
    action = action || 'login';
    if (solving) return Promise.reject(new Error('busy'));
    solving = true;
    var myToast = null;

    function verify(payload) {
      return post('/ab/api/verify', payload);
    }

    function finish(j) {
      solving = false;
      if (myToast) myToast.remove();
      if (j && j.ok) return Promise.resolve(j.ticket);
      var err = new Error(j && j.msg || 'captcha-failed');
      err.need = j && j.need; err.retryAfter = j && j.retryAfter;
      return Promise.reject(err);
    }

    function verifyFirst() {
      return verify({ sid: sid, seed: seed, action: action, sig: window.ABSensor.collect() }).then(function (j) {
        if (j && !j.ok && j.msg === 'bad-session') {
          /* 20261209a：出票即删 sid（一会话一票），重试时旧会话必 bad-session——
             重建会话后重试一次，避免"失败一次后 8 分钟内无法再登录" */
          sid = null; seed = null;
          return preinit().then(function () {
            if (!sid) throw new Error('init-failed');
            return verify({ sid: sid, seed: seed, action: action, sig: window.ABSensor.collect() });
          });
        }
        return j;
      });
    }

    return preinit().then(function () {
      if (!sid) throw new Error('init-failed');
      ABSensor.reset();                          // 本轮信号只算本轮交互
      return verifyFirst();
    }).then(function round(j) {
      if (j.ok) return finish(j);
      if (j.need === 'pow') {
        myToast = toast('安全校验中…');
        return solvePow(j.chal.salt, j.chal.bits).then(function (nonce) {
          return verify({ sid: sid, seed: seed, action: action, sig: window.ABSensor.collect(), pow: j.chal, nonce: nonce });
        }).then(round);
      }
      if (j.need === 'slide') {
        return showSlide(j.slide.minFrac || 0.9).then(function (sl) {
          return verify({ sid: sid, seed: seed, action: action, sig: window.ABSensor.collect(), slide: { tid: j.slide.tid, dur: sl.dur, path: sl.path } });
        }).then(round);
      }
      return finish(j);                          // deny 等
    }).catch(function (e) {
      solving = false;
      if (myToast) myToast.remove();
      throw e;
    });
  }

  return { ensureTicket: ensureTicket, preinit: preinit };
})();
ABCaptcha.preinit();
