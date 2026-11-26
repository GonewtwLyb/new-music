/// 注入到 QuickJS 的 user-api 预载脚本。
///
/// 暴露：
/// - `userApi.httpFetch` / `request`
/// - `userApi.cryptoMd5` / `cryptoAesEncrypt` / `cryptoAesDecrypt` / `cryptoRsaEncrypt`
/// - `userApi.base64Encode` / `base64Decode`
/// - `userApi.onShowMessage`
/// - `utils.crypto` / `utils.buffer`（兼容落雪脚本写法）
///
/// 同步 crypto 全部在 JS 侧实现，避免 Dart 异步桥接破坏脚本的同步调用习惯；
/// 只有 HTTP 与消息提示走 `sendMessage` 异步桥。
const String kUserApiPreloadScript = r'''
'use strict';

(function () {
  if (globalThis.userApi && globalThis.userApi.__md3) return;

  const nativeSend = typeof sendMessage === 'function' ? sendMessage : null;
  let seq = 0;
  const pending = new Map();

  globalThis.__md3BridgeResolve = function (id, ok, payload) {
    const task = pending.get(id);
    if (!task) return;
    pending.delete(id);
    if (ok) task.resolve(payload);
    else task.reject(new Error((payload && payload.error) || 'bridge error'));
  };

  function bridge(type, payload, timeoutMs) {
    if (!nativeSend) return Promise.reject(new Error('JS bridge unavailable'));
    return new Promise((resolve, reject) => {
      const id = ++seq;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error('bridge timeout: ' + type));
      }, timeoutMs || 20000);
      pending.set(id, {
        resolve: function (value) {
          clearTimeout(timer);
          resolve(value);
        },
        reject: function (error) {
          clearTimeout(timer);
          reject(error);
        },
      });
      nativeSend('md3', JSON.stringify({ id: id, type: type, payload: payload }));
    });
  }

  // ==================== UTF-8 / Base64 ====================

  function utf8Bytes(str) {
    str = String(str);
    const bytes = [];
    for (let i = 0; i < str.length; i++) {
      let code = str.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff && i + 1 < str.length) {
        const next = str.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          code = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
          i++;
        }
      }
      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xc0 | (code >> 6), 0x80 | (code & 63));
      } else if (code < 0x10000) {
        bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 63), 0x80 | (code & 63));
      } else {
        bytes.push(
          0xf0 | (code >> 18),
          0x80 | ((code >> 12) & 63),
          0x80 | ((code >> 6) & 63),
          0x80 | (code & 63)
        );
      }
    }
    return new Uint8Array(bytes);
  }

  function bytesToUtf8(bytes) {
    let out = '';
    let i = 0;
    while (i < bytes.length) {
      const b = bytes[i++];
      if (b < 0x80) {
        out += String.fromCharCode(b);
      } else if (b < 0xe0) {
        out += String.fromCharCode(((b & 31) << 6) | (bytes[i++] & 63));
      } else if (b < 0xf0) {
        out += String.fromCharCode(
          ((b & 15) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63)
        );
      } else {
        const code =
          ((b & 7) << 18) |
          ((bytes[i++] & 63) << 12) |
          ((bytes[i++] & 63) << 6) |
          (bytes[i++] & 63);
        const v = code - 0x10000;
        out += String.fromCharCode(0xd800 + (v >> 10), 0xdc00 + (v & 1023));
      }
    }
    return out;
  }

  const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  function bytesToB64(bytes) {
    let out = '';
    for (let i = 0; i < bytes.length; i += 3) {
      const b0 = bytes[i];
      const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
      const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
      out += B64[b0 >> 2];
      out += B64[((b0 & 3) << 4) | (b1 >> 4)];
      out += i + 1 < bytes.length ? B64[((b1 & 15) << 2) | (b2 >> 6)] : '=';
      out += i + 2 < bytes.length ? B64[b2 & 63] : '=';
    }
    return out;
  }

  function b64ToBytes(str) {
    const clean = String(str).replace(/[^A-Za-z0-9+/=]/g, '');
    const out = [];
    for (let i = 0; i < clean.length; i += 4) {
      const c0 = B64.indexOf(clean[i]);
      const c1 = B64.indexOf(clean[i + 1]);
      const c2 = clean[i + 2] === '=' ? -1 : B64.indexOf(clean[i + 2]);
      const c3 = clean[i + 3] === '=' ? -1 : B64.indexOf(clean[i + 3]);
      out.push((c0 << 2) | (c1 >> 4));
      if (c2 >= 0) out.push(((c1 & 15) << 4) | (c2 >> 2));
      if (c3 >= 0) out.push(((c2 & 3) << 6) | c3);
    }
    return new Uint8Array(out);
  }

  function bytesFrom(input) {
    if (input instanceof Uint8Array) return input;
    if (input instanceof ArrayBuffer) return new Uint8Array(input);
    if (Array.isArray(input)) return new Uint8Array(input);
    return utf8Bytes(input == null ? '' : input);
  }

  function bufferFrom(input, encoding) {
    if (typeof input === 'string') {
      const enc = (encoding || '').toLowerCase();
      if (enc === 'base64') return b64ToBytes(input);
      if (enc === 'hex') return new Uint8Array(input.match(/.{1,2}/g).map((x) => parseInt(x, 16)));
      return utf8Bytes(input);
    }
    return bytesFrom(input);
  }

  function bufToString(buf, format) {
    const bytes = bytesFrom(buf);
    const fmt = (format || '').toLowerCase();
    if (fmt === 'base64') return bytesToB64(bytes);
    if (fmt === 'hex') {
      return Array.from(bytes).map((b) => ('0' + b.toString(16)).slice(-2)).join('');
    }
    return bytesToUtf8(bytes);
  }

  // ==================== MD5 ====================

  const MD5_K = new Int32Array(64);
  for (let i = 0; i < 64; i++) {
    MD5_K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) | 0;
  }
  const MD5_S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ];

  function rotl(x, c) {
    return (x << c) | (x >>> (32 - c));
  }

  function hexLE(value) {
    let out = '';
    for (let i = 0; i < 4; i++) {
      const byte = (value >>> (i * 8)) & 0xff;
      out += ('0' + byte.toString(16)).slice(-2);
    }
    return out;
  }

  function md5(input) {
    const msg = utf8Bytes(String(input));
    const total = (((msg.length + 8) >> 6) + 1) * 64;
    const buffer = new Uint8Array(total);
    buffer.set(msg);
    buffer[msg.length] = 0x80;
    const view = new DataView(buffer.buffer);
    const bits = msg.length * 8;
    view.setUint32(total - 8, bits >>> 0, true);
    view.setUint32(total - 4, Math.floor(bits / 0x100000000), true);

    let a0 = 0x67452301;
    let b0 = 0xefcdab89;
    let c0 = 0x98badcfe;
    let d0 = 0x10325476;

    for (let offset = 0; offset < total; offset += 64) {
      const m = new Int32Array(16);
      for (let i = 0; i < 16; i++) m[i] = view.getInt32(offset + i * 4, true);

      let a = a0;
      let b = b0;
      let c = c0;
      let d = d0;

      for (let i = 0; i < 64; i++) {
        let f;
        let g;
        if (i < 16) {
          f = (b & c) | (~b & d);
          g = i;
        } else if (i < 32) {
          f = (d & b) | (~d & c);
          g = (5 * i + 1) % 16;
        } else if (i < 48) {
          f = b ^ c ^ d;
          g = (3 * i + 5) % 16;
        } else {
          f = c ^ (b | ~d);
          g = (7 * i) % 16;
        }
        const tmp = d;
        d = c;
        c = b;
        b = (b + rotl((a + f + MD5_K[i] + m[g]) | 0, MD5_S[i])) | 0;
        a = tmp;
      }

      a0 = (a0 + a) | 0;
      b0 = (b0 + b) | 0;
      c0 = (c0 + c) | 0;
      d0 = (d0 + d) | 0;
    }

    return hexLE(a0) + hexLE(b0) + hexLE(c0) + hexLE(d0);
  }

  // ==================== AES ====================

  function gmul(a, b) {
    let p = 0;
    for (let i = 0; i < 8; i++) {
      if (b & 1) p ^= a;
      const hi = a & 0x80;
      a = (a << 1) & 0xff;
      if (hi) a ^= 0x1b;
      b >>= 1;
    }
    return p & 0xff;
  }

  const SBOX = new Uint8Array(256);
  const ISBOX = new Uint8Array(256);
  (function initSbox() {
    for (let i = 0; i < 256; i++) {
      let inv = 0;
      if (i !== 0) {
        for (let j = 1; j < 256; j++) {
          if (gmul(i, j) === 1) {
            inv = j;
            break;
          }
        }
      }
      let s = inv;
      for (let k = 1; k <= 4; k++) {
        s ^= ((inv << k) | (inv >>> (8 - k))) & 0xff;
      }
      SBOX[i] = s ^ 0x63;
    }
    for (let i = 0; i < 256; i++) ISBOX[SBOX[i]] = i;
  })();

  function expandKey(key) {
    const nk = key.length >> 2;
    const nr = nk + 6;
    const w = new Uint8Array(16 * (nr + 1));
    w.set(key);
    let rcon = 1;
    for (let i = nk; i < 4 * (nr + 1); i++) {
      let t0 = w[(i - 1) * 4];
      let t1 = w[(i - 1) * 4 + 1];
      let t2 = w[(i - 1) * 4 + 2];
      let t3 = w[(i - 1) * 4 + 3];
      if (i % nk === 0) {
        const tmp = t0;
        t0 = SBOX[t1] ^ rcon;
        t1 = SBOX[t2];
        t2 = SBOX[t3];
        t3 = SBOX[tmp];
        rcon = gmul(rcon, 2);
      } else if (nk > 6 && i % nk === 4) {
        t0 = SBOX[t0];
        t1 = SBOX[t1];
        t2 = SBOX[t2];
        t3 = SBOX[t3];
      }
      w[i * 4] = w[(i - nk) * 4] ^ t0;
      w[i * 4 + 1] = w[(i - nk) * 4 + 1] ^ t1;
      w[i * 4 + 2] = w[(i - nk) * 4 + 2] ^ t2;
      w[i * 4 + 3] = w[(i - nk) * 4 + 3] ^ t3;
    }
    return { w: w, nr: nr };
  }

  function addRoundKey(s, w, round) {
    for (let i = 0; i < 16; i++) s[i] ^= w[round * 16 + i];
  }

  function subBytes(s, inverse) {
    for (let i = 0; i < 16; i++) s[i] = inverse ? ISBOX[s[i]] : SBOX[s[i]];
  }

  function shiftRows(s, inverse) {
    const t = s.slice();
    if (!inverse) {
      s[0] = t[0]; s[1] = t[5]; s[2] = t[10]; s[3] = t[15];
      s[4] = t[4]; s[5] = t[9]; s[6] = t[14]; s[7] = t[3];
      s[8] = t[8]; s[9] = t[13]; s[10] = t[2]; s[11] = t[7];
      s[12] = t[12]; s[13] = t[1]; s[14] = t[6]; s[15] = t[11];
    } else {
      s[0] = t[0]; s[1] = t[13]; s[2] = t[10]; s[3] = t[7];
      s[4] = t[4]; s[5] = t[1]; s[6] = t[14]; s[7] = t[11];
      s[8] = t[8]; s[9] = t[5]; s[10] = t[2]; s[11] = t[15];
      s[12] = t[12]; s[13] = t[9]; s[14] = t[6]; s[15] = t[3];
    }
  }

  function mixColumns(s) {
    for (let c = 0; c < 4; c++) {
      const i = c * 4;
      const a0 = s[i];
      const a1 = s[i + 1];
      const a2 = s[i + 2];
      const a3 = s[i + 3];
      s[i] = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
      s[i + 1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
      s[i + 2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
      s[i + 3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
    }
  }

  function invMixColumns(s) {
    for (let c = 0; c < 4; c++) {
      const i = c * 4;
      const a0 = s[i];
      const a1 = s[i + 1];
      const a2 = s[i + 2];
      const a3 = s[i + 3];
      s[i] = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9);
      s[i + 1] = gmul(a0, 9) ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13);
      s[i + 2] = gmul(a0, 13) ^ gmul(a1, 9) ^ gmul(a2, 14) ^ gmul(a3, 11);
      s[i + 3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9) ^ gmul(a3, 14);
    }
  }

  function aesBlock(input, exp, decrypt) {
    const s = new Uint8Array(input);
    if (!decrypt) {
      addRoundKey(s, exp.w, 0);
      for (let r = 1; r < exp.nr; r++) {
        subBytes(s, false);
        shiftRows(s, false);
        mixColumns(s);
        addRoundKey(s, exp.w, r);
      }
      subBytes(s, false);
      shiftRows(s, false);
      addRoundKey(s, exp.w, exp.nr);
    } else {
      addRoundKey(s, exp.w, exp.nr);
      for (let r = exp.nr - 1; r >= 1; r--) {
        shiftRows(s, true);
        subBytes(s, true);
        addRoundKey(s, exp.w, r);
        invMixColumns(s);
      }
      shiftRows(s, true);
      subBytes(s, true);
      addRoundKey(s, exp.w, 0);
    }
    return s;
  }

  function aesCbc(input, key, iv, decrypt, padding) {
    let data = bytesFrom(input);
    if (!decrypt && padding) {
      const n = 16 - (data.length % 16);
      const padded = new Uint8Array(data.length + n);
      padded.set(data);
      for (let i = 0; i < n; i++) padded[data.length + i] = n;
      data = padded;
    }
    if (data.length % 16 !== 0) throw new Error('AES 数据长度必须是 16 的倍数');
    const exp = expandKey(bytesFrom(key));
    let prev = bytesFrom(iv);
    const out = new Uint8Array(data.length);
    for (let offset = 0; offset < data.length; offset += 16) {
      const block = data.slice(offset, offset + 16);
      if (!decrypt) {
        for (let i = 0; i < 16; i++) block[i] ^= prev[i];
        const encrypted = aesBlock(block, exp, false);
        out.set(encrypted, offset);
        prev = encrypted;
      } else {
        const decrypted = aesBlock(block, exp, true);
        for (let i = 0; i < 16; i++) out[offset + i] = decrypted[i] ^ prev[i];
        prev = block;
      }
    }
    if (decrypt && padding) {
      const n = out[out.length - 1];
      if (n < 1 || n > 16) throw new Error('AES 填充无效');
      return out.slice(0, out.length - n);
    }
    return out;
  }

  function aesEcb(input, key, decrypt, padding) {
    let data = bytesFrom(input);
    if (!decrypt && padding) {
      const n = 16 - (data.length % 16);
      const padded = new Uint8Array(data.length + n);
      padded.set(data);
      for (let i = 0; i < n; i++) padded[data.length + i] = n;
      data = padded;
    }
    if (data.length % 16 !== 0) throw new Error('AES 数据长度必须是 16 的倍数');
    const exp = expandKey(bytesFrom(key));
    const out = new Uint8Array(data.length);
    for (let offset = 0; offset < data.length; offset += 16) {
      out.set(aesBlock(data.slice(offset, offset + 16), exp, decrypt), offset);
    }
    if (decrypt && padding) {
      const n = out[out.length - 1];
      if (n < 1 || n > 16) throw new Error('AES 填充无效');
      return out.slice(0, out.length - n);
    }
    return out;
  }

  function cryptoAesEncrypt(input, mode, key, iv) {
    const m = String(mode || 'aes-128-cbc').toLowerCase();
    const useCbc = m.indexOf('cbc') >= 0;
    const padding = useCbc || m.indexOf('pkcs7') >= 0;
    return useCbc
      ? aesCbc(input, key, iv || new Uint8Array(16), false, padding)
      : aesEcb(input, key, false, padding);
  }

  function cryptoAesDecrypt(input, mode, key, iv) {
    const m = String(mode || 'aes-128-cbc').toLowerCase();
    const useCbc = m.indexOf('cbc') >= 0;
    const padding = useCbc || m.indexOf('pkcs7') >= 0;
    return useCbc
      ? aesCbc(input, key, iv || new Uint8Array(16), true, padding)
      : aesEcb(input, key, true, padding);
  }

  // ==================== RSA (PKCS#1 v1.5) ====================

  function pemToDer(key) {
    if (typeof key !== 'string') return bytesFrom(key);
    const b64 = key
      .replace(/-----BEGIN [^-]+-----/g, '')
      .replace(/-----END [^-]+-----/g, '')
      .replace(/\s+/g, '');
    return b64ToBytes(b64);
  }

  function derRead(buf, pos) {
    const tag = buf[pos++];
    let len = buf[pos++];
    if (len & 0x80) {
      const n = len & 0x7f;
      len = 0;
      for (let i = 0; i < n; i++) len = (len << 8) | buf[pos++];
    }
    return { tag: tag, start: pos, end: pos + len };
  }

  function bigFromBytes(bytes) {
    let value = 0n;
    for (let i = 0; i < bytes.length; i++) {
      value = (value << 8n) | BigInt(bytes[i]);
    }
    return value;
  }

  function bigToBytes(value, length) {
    const out = new Uint8Array(length);
    let v = value;
    for (let i = length - 1; i >= 0; i--) {
      out[i] = Number(v & 255n);
      v >>= 8n;
    }
    if (v > 0n) throw new Error('RSA 结果超出密钥长度');
    return out;
  }

  function modPow(base, exp, mod) {
    let result = 1n;
    let b = base % mod;
    let e = exp;
    while (e > 0n) {
      if (e & 1n) result = (result * b) % mod;
      b = (b * b) % mod;
      e >>= 1n;
    }
    return result;
  }

  function parseRsaPublicKey(der) {
    const top = derRead(der, 0);
    let p = top.start;
    const first = derRead(der, p);
    if (first.tag === 0x02) {
      const nInt = first;
      const eInt = derRead(der, nInt.end);
      return {
        n: bigFromBytes(der.slice(nInt.start, nInt.end)),
        e: bigFromBytes(der.slice(eInt.start, eInt.end))
      };
    }
    p = first.end;
    const bit = derRead(der, p);
    const seq = derRead(der, bit.start + 1);
    let r = seq.start;
    const nInt = derRead(der, r);
    r = nInt.end;
    const eInt = derRead(der, r);
    return {
      n: bigFromBytes(der.slice(nInt.start, nInt.end)),
      e: bigFromBytes(der.slice(eInt.start, eInt.end))
    };
  }

  function randomBytes(size) {
    const out = new Uint8Array(size);
    for (let i = 0; i < size; i++) out[i] = Math.floor(Math.random() * 256);
    return out;
  }

  function rsaEncrypt(input, key, noPadding) {
    const der = pemToDer(key);
    const pub = parseRsaPublicKey(der);
    const k = Math.ceil(pub.n.toString(16).length / 2);
    const msg = bytesFrom(input);
    let em;
    if (noPadding) {
      if (msg.length > k) throw new Error('RSA 数据过长');
      em = new Uint8Array(k);
      em.set(msg, k - msg.length);
    } else {
      if (msg.length > k - 11) throw new Error('RSA 数据过长');
      em = new Uint8Array(k);
      em[0] = 0;
      em[1] = 2;
      const padLen = k - msg.length - 3;
      const pad = randomBytes(padLen);
      for (let i = 0; i < padLen; i++) {
        em[2 + i] = pad[i] === 0 ? 1 : pad[i];
      }
      em[2 + padLen] = 0;
      em.set(msg, k - msg.length);
    }
    const c = modPow(bigFromBytes(em), pub.e, pub.n);
    return bigToBytes(c, k);
  }

  // ==================== HTTP ====================

  function makeResponse(res) {
    const bytes = res.bodyBase64 ? b64ToBytes(res.bodyBase64) : new Uint8Array(0);
    const text = bytesToUtf8(bytes);
    const body = res.binary ? bytes : text;
    return {
      statusCode: res.status || 0,
      statusMessage: res.statusMessage || '',
      headers: res.headers || {},
      bytes: bytes,
      body: body,
      raw: res.bodyBase64 || '',
      text: function () {
        return text;
      },
      json: function () {
        return JSON.parse(text);
      },
      arrayBuffer: function () {
        return bytes.buffer;
      }
    };
  }

  async function httpFetch(url, options) {
    const opts = options || {};
    let body = opts.body;
    let headers = opts.headers || {};
    if (body == null && opts.form && typeof opts.form === 'object') {
      body = Object.keys(opts.form)
        .map(function (key) {
          return encodeURIComponent(key) + '=' + encodeURIComponent(opts.form[key]);
        })
        .join('&');
      if (!headers['content-type'] && !headers['Content-Type']) {
        headers = { ...headers, 'content-type': 'application/x-www-form-urlencoded' };
      }
    }
    if (!nativeSend) {
      const res = await fetch(url, { ...opts, body: body, headers: headers });
      const buffer = await res.arrayBuffer();
      const bytes = new Uint8Array(buffer);
      const responseHeaders = {};
      if (res.headers && res.headers.forEach) {
        res.headers.forEach(function (value, key) {
          responseHeaders[key] = value;
        });
      }
      return makeResponse({
        status: res.status,
        statusMessage: res.statusText,
        headers: responseHeaders,
        bodyBase64: bytesToB64(bytes),
        binary: opts.binary === true
      });
    }
    const timeout = typeof opts.timeout === 'number' ? opts.timeout : 20000;
    const res = await bridge(
      'http',
      {
        url: url,
        method: opts.method || 'GET',
        headers: headers,
        body: body == null ? null : String(body),
        binary: opts.binary === true,
        timeout: timeout
      },
      timeout + 3000
    );
    return makeResponse(res);
  }

  function request(url, options, callback) {
    const task = httpFetch(url, options);
    if (typeof callback === 'function') {
      task.then(
        function (res) {
          callback(null, res, res.body);
        },
        function (error) {
          callback(error, null, null);
        }
      );
      return { abort: function () {} };
    }
    return task;
  }

  function onShowMessage(message) {
    return bridge('showMessage', { message: String(message) }, 5000);
  }

  // ==================== 对外 API ====================

  const utils = {
    crypto: {
      md5: md5,
      aesEncrypt: cryptoAesEncrypt,
      aesDecrypt: cryptoAesDecrypt,
      rsaEncrypt: function (buffer, key) {
        return rsaEncrypt(buffer, key, true);
      },
      randomBytes: randomBytes
    },
    buffer: {
      from: bufferFrom,
      bufToString: bufToString
    },
    str2b64: function (str) {
      return bytesToB64(utf8Bytes(str));
    },
    b642buf: function (str) {
      return b64ToBytes(str);
    }
  };

  const userApi = {
    __md3: true,
    httpFetch: httpFetch,
    request: request,
    cryptoMd5: md5,
    cryptoAesEncrypt: cryptoAesEncrypt,
    cryptoAesDecrypt: cryptoAesDecrypt,
    cryptoRsaEncrypt: rsaEncrypt,
    base64Encode: function (data) {
      return bytesToB64(bytesFrom(data));
    },
    base64Decode: function (text) {
      return b64ToBytes(text);
    },
    onShowMessage: onShowMessage,
    utils: utils,
    env: { version: '1.0.0', platform: 'md3music' },
    version: '1.0.0'
  };

  globalThis.userApi = userApi;

  const handlers = {};
  globalThis.lx = {
    ...userApi,
    EVENT_NAMES: { request: 'request', inited: 'inited' },
    on: function (name, handler) {
      handlers[name] = handler;
    },
    send: function (name, data) {
      if (name === 'inited') globalThis.__md3Inited = data;
      if (typeof handlers[name] === 'function') {
        try {
          handlers[name](data);
        } catch (e) {}
      }
      return Promise.resolve(true);
    }
  };

  globalThis.__md3Invoke = async function (name, args) {
    let fn = null;
    let holder = globalThis;
    try {
      if (typeof source !== 'undefined' && source && typeof source[name] === 'function') {
        holder = source;
        fn = source[name];
      }
    } catch (e) {}
    if (!fn && typeof globalThis[name] === 'function') fn = globalThis[name];
    if (!fn && globalThis.userApi && typeof globalThis.userApi[name] === 'function') {
      fn = globalThis.userApi[name];
    }
    if (typeof fn !== 'function') throw new Error('脚本未实现 ' + name);
    return await fn.apply(holder, args || []);
  };

  globalThis.__md3Probe = function () {
    const out = { name: null, functions: [], qualities: [] };
    const add = function (name) {
      if (out.functions.indexOf(name) < 0) out.functions.push(name);
    };
    try {
      if (typeof source !== 'undefined' && source) {
        out.name = source.name || null;
        out.qualities = source.qualitys || source.qualities || [];
        for (const key of Object.keys(source)) {
          if (typeof source[key] === 'function') add(key);
        }
      }
    } catch (e) {}
    const names = [
      'search', 'getMusicUrl', 'musicUrl', 'getMusicLyric', 'lyric',
      'getCover', 'pic', 'getRank', 'getRankList', 'getRecommend',
      'getDailyRecommend', 'getPlaylist', 'getFeatured', 'getFeaturedPlaylists'
    ];
    for (const name of names) {
      if (typeof globalThis[name] === 'function') add(name);
    }
    return out;
  };
})();
''';
