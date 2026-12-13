/* ab-pow.worker.js — L2 PoW 求解 Worker（20261207a）
 * 独立文件以满足 CSP script-src 'self'（blob: worker 会被拦）。
 * 内置同步 SHA-256（crypto.subtle 每次 await 太慢，批量枚举需同步实现）。
 * 消息：{ salt, bits } → 返回 { nonce, ms }
 */
'use strict';
(function () {
  var K = new Uint32Array([
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]);

  function sha256Bytes(bytes) {           // bytes: Uint8Array → Uint8Array(32)
    var len = bytes.length;
    var bitLenHi = Math.floor(len / 0x20000000), bitLenLo = (len << 3) >>> 0;
    var withOne = len + 1;
    var padded = ((len + 9 + 63) & ~63);   // len + 0x80 + 8字节长度，向上取整到 64
    var m = new Uint8Array(padded);
    m.set(bytes); m[len] = 0x80;
    var dv = new DataView(m.buffer);
    dv.setUint32(padded - 8, bitLenHi); dv.setUint32(padded - 4, bitLenLo);
    var H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
    var w = new Uint32Array(64);
    var i;
    for (var off = 0; off < padded; off += 64) {
      for (i = 0; i < 16; i++) w[i] = dv.getUint32(off + i * 4);
      for (i = 16; i < 64; i++) {
        var x = w[i - 15], y = w[i - 2];
        var s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3);
        var s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
      }
      var a = H[0], b = H[1], cc = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
      for (i = 0; i < 64; i++) {
        var S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
        var ch = (e & f) ^ (~e & g);
        var t1 = (h + S1 + ch + K[i] + w[i]) >>> 0;
        var S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
        var maj = (a & b) ^ (a & cc) ^ (b & cc);
        var t2 = (S0 + maj) >>> 0;
        h = g; g = f; f = e; e = (d + t1) >>> 0;
        d = cc; cc = b; b = a; a = (t1 + t2) >>> 0;
      }
      H[0] = (H[0] + a) >>> 0; H[1] = (H[1] + b) >>> 0; H[2] = (H[2] + cc) >>> 0; H[3] = (H[3] + d) >>> 0;
      H[4] = (H[4] + e) >>> 0; H[5] = (H[5] + f) >>> 0; H[6] = (H[6] + g) >>> 0; H[7] = (H[7] + h) >>> 0;
    }
    var out = new Uint8Array(32), odv = new DataView(out.buffer);
    for (i = 0; i < 8; i++) odv.setUint32(i * 4, H[i]);
    return out;
  }

  function leadingZeroBits(h) {
    var n = 0;
    for (var i = 0; i < h.length; i++) {
      var b = h[i];
      if (b === 0) { n += 8; continue; }
      for (var bit = 7; bit >= 0; bit--) { if (b & (1 << bit)) return n; n++; }
    }
    return n;
  }

  self.onmessage = function (e) {
    var salt = String(e.data.salt), bits = e.data.bits | 0;
    var start = Date.now();
    var enc = new TextEncoder();
    var sb = enc.encode(salt);
    var buf = new Uint8Array(sb.length + 4);
    buf.set(sb);
    var dv = new DataView(buf.buffer);
    var nonce = 0;
    while (true) {
      dv.setUint32(sb.length, nonce >>> 0);
      var h = sha256Bytes(buf);
      if (leadingZeroBits(h) >= bits) {
        self.postMessage({ ok: true, nonce: nonce >>> 0, ms: Date.now() - start });
        return;
      }
      nonce = (nonce + 1) >>> 0;
      if (nonce === 0) { self.postMessage({ ok: false, msg: 'exhausted' }); return; }
    }
  };
})();
