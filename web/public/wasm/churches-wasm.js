/* Roșiori Map – WebAssembly Engine Bridge for Roșiori Churches (churches_engine.wasm). */
(() => {
  'use strict';

  const WASM_URL = 'wasm/churches_engine.wasm';

  const CATEGORY_FLAGS = {
    all: 0,
    monument: 1,
    parohie: 2,
    ctitorie: 4,
    catedrala: 8,
    arheologic: 16
  };

  const SORT_MODES = {
    smart: 0,
    age: 1,
    hram: 2,
    liturgy: 3
  };

  const encoder = typeof TextEncoder !== 'undefined' ? new TextEncoder() : null;

  function encodeUtf8(str) {
    if (encoder) return encoder.encode(str);
    const arr = [];
    for (let i = 0; i < str.length; i++) {
      const code = str.charCodeAt(i);
      if (code < 0x80) arr.push(code);
      else if (code < 0x800) arr.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
      else arr.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
    }
    return new Uint8Array(arr);
  }

  function parseYmdInt(ymd) {
    if (!ymd || ymd <= 0) return null;
    const y = Math.floor(ymd / 10000);
    const m = Math.floor((ymd % 10000) / 100);
    const d = ymd % 100;
    return `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
  }

  function currentClockParams(now = new Date()) {
    const y = now.getFullYear();
    const m = now.getMonth() + 1;
    const d = now.getDate();
    return {
      ymd: y * 10000 + m * 100 + d,
      weekday: now.getDay(),
      mins: now.getHours() * 60 + now.getMinutes()
    };
  }

  class ChurchesWasmEngine {
    constructor() {
      this.instance = null;
      this.exports = null;
      this.churches = [];
      this.ready = false;
      this.streamingUsed = false;
      this.wasmBytes = 0;
      this.initMs = 0;
      this.lastComputeUs = 0;
      this.error = null;
    }

    _view() {
      return new DataView(this.exports.memory.buffer);
    }

    _u8() {
      return new Uint8Array(this.exports.memory.buffer);
    }

    async loadBinary() {
      if (this.exports) return;
      if (typeof WebAssembly === 'undefined') {
        throw new Error('WebAssembly nu este suportat în acest browser/WebView.');
      }
      const t0 = performance.now();
      let result;
      const resp = await fetch(WASM_URL);
      if (!resp.ok) throw new Error(`Nu s-a putut încărca modulul WASM (${resp.status})`);
      const contentType = (resp.headers.get('Content-Type') || '').toLowerCase();
      const headerSize = Number(resp.headers.get('Content-Length')) || 0;

      if (typeof WebAssembly.instantiateStreaming === 'function' && contentType.includes('application/wasm')) {
        try {
          result = await WebAssembly.instantiateStreaming(resp, {});
          this.streamingUsed = true;
          this.wasmBytes = headerSize;
        } catch {
          const fallbackResp = await fetch(WASM_URL);
          const buf = await fallbackResp.arrayBuffer();
          this.wasmBytes = buf.byteLength;
          result = await WebAssembly.instantiate(buf, {});
          this.streamingUsed = false;
        }
      } else {
        const buf = await resp.arrayBuffer();
        this.wasmBytes = buf.byteLength;
        result = await WebAssembly.instantiate(buf, {});
        this.streamingUsed = false;
      }
      this.instance = result.instance;
      this.exports = result.instance.exports;
      this.initMs = Math.max(0.1, performance.now() - t0);
    }

    async init(churches) {
      try {
        await this.loadBinary();
        this.churches = Array.isArray(churches) ? churches : [];
        this.exports.reset_registry();

        const stagingPtr = this.exports.get_staging_buf_ptr();
        for (let idx = 0; idx < this.churches.length; idx++) {
          const c = this.churches[idx];
          const searchText = [
            c.name,
            c.shortName,
            c.patron,
            c.hramLabel,
            c.address,
            c.neighborhood,
            c.lmiCode,
            c.architecturalStyle,
            c.founder,
            c.description,
            c.history,
            ...(c.highlights || []),
            ...(c.features || [])
          ].filter(Boolean).join(' ');

          const rawBytes = encodeUtf8(searchText);
          const chunk = rawBytes.subarray(0, 2048);
          this._u8().set(chunk, stagingPtr);

          let mask = 0;
          if (c.isMonument || c.lmiCode) mask |= CATEGORY_FLAGS.monument;
          if (c.category === 'parohie' || c.status === 'active') mask |= CATEGORY_FLAGS.parohie;
          if (c.category === 'ctitorie' || (c.foundedYear && c.foundedYear <= 1865)) mask |= CATEGORY_FLAGS.ctitorie;
          if (c.category === 'catedrala' || c.isCathedral) mask |= CATEGORY_FLAGS.catedrala;
          if (c.category === 'arheologic') mask |= CATEGORY_FLAGS.arheologic;

          this.exports.register_church(
            idx,
            Number(c.lat),
            Number(c.lng),
            Number(c.foundedYear || 1900),
            mask,
            Number(c.hramMonth || 0),
            Number(c.hramDay || 0),
            Number(c.movableHramType || 0),
            c.openMinutes != null ? Number(c.openMinutes) : 450,
            c.closeMinutes != null ? Number(c.closeMinutes) : 1140,
            c.liturgyStartMinutes != null ? Number(c.liturgyStartMinutes) : 540,
            c.liturgyEndMinutes != null ? Number(c.liturgyEndMinutes) : 720,
            chunk.length
          );
        }
        this.ready = true;
        this.error = null;
        return this.getDiagnostics();
      } catch (err) {
        this.ready = false;
        this.error = err?.message || String(err);
        throw err;
      }
    }

    filterAndRank({ category = 'all', query = '', userPos = null, sortMode = 'smart', now = new Date() } = {}) {
      if (!this.ready) return [];
      const t0 = performance.now();

      const qBytes = encodeUtf8(String(query || '').trim());
      const qSlice = qBytes.subarray(0, 512);
      const qPtr = this.exports.get_query_buf_ptr();
      this._u8().set(qSlice, qPtr);
      this.exports.commit_query(qSlice.length);

      const catMask = CATEGORY_FLAGS[category] ?? 0;
      const sortId = SORT_MODES[sortMode] ?? 0;
      const hasPos = Array.isArray(userPos) && userPos.length >= 2 ? 1 : 0;
      const uLat = hasPos ? Number(userPos[0]) : 0;
      const uLng = hasPos ? Number(userPos[1]) : 0;
      const clk = currentClockParams(now);

      const count = this.exports.filter_and_rank_churches(
        catMask,
        hasPos,
        uLat,
        uLng,
        sortId,
        clk.ymd,
        clk.weekday,
        clk.mins
      );

      const dv = this._view();
      const base = this.exports.get_results_ptr();
      const out = [];
      for (let i = 0; i < count; i++) {
        const p = base + i * 32;
        const churchIdx = dv.getInt32(p + 8, true);
        const church = this.churches[churchIdx];
        if (!church) continue;
        const dist = dv.getFloat64(p, true);
        out.push({
          church,
          index: churchIdx,
          distanceKm: dist >= 0 ? dist : null,
          daysToHram: dv.getInt32(p + 12, true),
          nextHramIso: parseYmdInt(dv.getInt32(p + 16, true)),
          openStatus: dv.getInt32(p + 20, true), // 2=liturgy, 1=open, 0=closed
          nextServiceMins: dv.getInt32(p + 24, true)
        });
      }
      this.lastComputeUs = Math.max(1, Math.round((performance.now() - t0) * 1000));
      return out;
    }

    planPilgrimage({ startLat, startLng, churchIndices = null } = {}) {
      if (!this.ready) return { stops: [], totalKm: 0, totalMin: 0 };
      const t0 = performance.now();

      let maskLo = 0;
      let maskHi = 0;
      const list = Array.isArray(churchIndices) && churchIndices.length
        ? churchIndices
        : this.churches.map((_, idx) => idx);

      for (const idx of list) {
        if (idx >= 0 && idx < 32) maskLo |= (1 << idx);
        else if (idx >= 32 && idx < 64) maskHi |= (1 << (idx - 32));
      }

      const count = this.exports.plan_pilgrimage_route(
        Number(startLat),
        Number(startLng),
        maskLo | 0,
        maskHi | 0
      );

      const dv = this._view();
      const base = this.exports.get_route_stops_ptr();
      const stops = [];
      for (let i = 0; i < count; i++) {
        const p = base + i * 24;
        const churchIdx = dv.getInt32(p + 16, true);
        stops.push({
          step: i + 1,
          churchIdx,
          church: this.churches[churchIdx],
          legKm: dv.getFloat64(p, true),
          cumKm: dv.getFloat64(p + 8, true),
          walkMin: dv.getInt32(p + 20, true)
        });
      }

      this.lastComputeUs = Math.max(1, Math.round((performance.now() - t0) * 1000));
      return {
        stops,
        totalKm: this.exports.get_route_total_km(),
        totalMin: this.exports.get_route_total_min(),
        computeUs: this.lastComputeUs
      };
    }

    getOrthodoxEaster(year) {
      if (!this.exports) return null;
      return parseYmdInt(this.exports.compute_orthodox_easter_ymd(Number(year)));
    }

    distanceKm(lat1, lng1, lat2, lng2) {
      if (!this.exports) return 0;
      return this.exports.haversine_km(Number(lat1), Number(lng1), Number(lat2), Number(lng2));
    }

    getDiagnostics() {
      return {
        ready: this.ready,
        error: this.error,
        version: this.exports ? this.exports.wasm_version() : 0,
        memoryBytes: this.exports ? this.exports.memory.buffer.byteLength : 0,
        churchCount: this.exports ? this.exports.get_church_count() : 0,
        streamingUsed: this.streamingUsed,
        wasmBytes: this.wasmBytes,
        initMs: Number(this.initMs.toFixed(2)),
        lastComputeUs: this.lastComputeUs,
        engineLabel: 'WebAssembly 1.0 MVP · churches_engine.wasm'
      };
    }
  }

  window.ChurchesWasm = new ChurchesWasmEngine();
})();
