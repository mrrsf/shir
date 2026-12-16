// Shir lab: YouTube backend running inside a hidden WKWebView.
// All network goes through Swift (window.webkit.messageHandlers.net) so there are no CORS limits.
import { Innertube, UniversalCache, Platform, Constants, YT, Utils } from 'youtubei.js/web';
import { SabrStream } from 'googlevideo/sabr-stream';
import { buildSabrFormat, EnabledTrackTypes, Logger, LogLevel } from 'googlevideo/utils';
import { BotGuardClient, parseChallengeData } from 'bgutils-js/botguard';
import { WebPoMinter, createColdStartToken } from 'bgutils-js/webpo';
import { buildURL, GOOG_API_KEY, parseLooseJSON } from 'bgutils-js/utils';

const post = (type, data) => window.webkit.messageHandlers.shir.postMessage({ type, ...data });
const errText = (e) => (e && (e.name + ': ' + e.message + (e.cause ? ' | cause: ' + (e.cause.message || e.cause) : '') + ' | ' + String(e.stack || '').split('\n').slice(0, 3).join(' < '))) || String(e);
const log = (...a) => post('log', { text: a.map(x => x instanceof Error ? errText(x) : typeof x === 'object' ? (()=>{ try { return JSON.stringify(x).slice(0, 300); } catch { return String(x); } })() : String(x)).join(' ').slice(0, 400) });
for (const k of ['log', 'info', 'warn', 'error', 'debug']) { const o = console[k]; console[k] = (...a) => { try { log('[' + k + ']', ...a); } catch {} o && o.apply(console, a); }; }
try { Logger.getInstance().setLogLevels(LogLevel.ALL); } catch (e) {}

const b64 = (u8) => { let s = ''; for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000)); return btoa(s); };
const unb64 = (s) => { const b = atob(s); const u = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) u[i] = b.charCodeAt(i); return u; };

async function netFetch(input, init = {}) {
  try { return await netFetch2(input, init); } catch (e) { log('netFetch failed: ' + errText(e) + ' input=' + (typeof input) + ' ' + (input && input.constructor && input.constructor.name) + ' bodyType=' + (init && init.body && init.body.constructor && init.body.constructor.name)); throw e; }
}
async function netFetch2(input, init = {}) {
  const req = input instanceof Request ? input : new Request(input, init);
  const url = typeof input === 'string' ? input : (input instanceof URL ? input.toString() : req.url);
  const headers = {}; new Headers(init.headers || req.headers).forEach((v, k) => { headers[k] = v; });
  let body = init.body ?? (req.method !== 'GET' && req.method !== 'HEAD' ? await req.arrayBuffer() : undefined);
  if (typeof body === 'string') body = new TextEncoder().encode(body);
  else if (body instanceof ArrayBuffer) body = new Uint8Array(body);
  else if (body && ArrayBuffer.isView(body)) body = new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  const t0 = Date.now(); const gv = url.includes('googlevideo');
  if (gv) log('sabr req ' + (body ? body.length : 0) + 'B');
  const r = await window.webkit.messageHandlers.net.postMessage({ url, method: init.method || req.method || 'GET', headers, body: body ? b64(body) : null });
  if (gv && r.body.length < 800) log('sabr small body hex ' + Array.from(unb64(r.body)).map(b => b.toString(16).padStart(2, '0')).join(''));
  if (gv) log('sabr resp ' + r.status + ' ' + Math.round(r.body.length * 3 / 4) + 'B ' + (Date.now() - t0) + 'ms');
  if (r.status >= 400) log('net ' + r.status + ' ' + url.slice(0, 80));
  return new Response(r.status === 204 || r.status === 304 ? null : unb64(r.body), { status: r.status, headers: r.headers });
}

Platform.shim.eval = async (data) => new Function(data.output)();

let yt, minter, coldToken;
// Same flow as the Kotlin Shir (PageBoundPoTokenMinter): a real watch page gives the visitor ID
// and the BotGuard challenge, so tokens and Innertube all share one identity.
let pageVisitor;
async function loadWatchPage() {
  const html = await (await netFetch('https://www.youtube.com/watch?v=jNQXAC9IVRw&app=desktop', { headers: { accept: 'text/html', cookie: 'SOCS=CAI' } })).text();
  const cfg = JSON.parse(html.match(/ytcfg\.set\(({.+?})\);/s)[1]);
  pageVisitor = cfg.VISITOR_DATA || cfg.INNERTUBE_CONTEXT?.client?.visitorData;
  const at = html.match(/window\.ytAtN\(\s*({[\s\S]*?})\s*\)/);
  return { cfg, challenge: at ? parseLooseJSON(at[1]).R?.bgChallenge : null };
}
async function initBotguard(page) {
  const ch = page.challenge;
  if (!ch) throw new Error('no attestation challenge on watch page');
  window.yt = globalThis.yt = { config_: page.cfg };
  const url = ch.interpreterUrl.privateDoNotAccessOrElseTrustedResourceUrlWrappedValue;
  const js = await (await netFetch(url.startsWith('//') ? 'https:' + url : url)).text();
  const s = document.createElement('script'); s.textContent = js; document.head.appendChild(s);
  const bg = await BotGuardClient.create({ globalObject: globalThis, globalName: ch.globalName, program: ch.program });
  const sig = []; const snap = await bg.snapshot({ webPoSignalOutput: sig });
  const h = { 'content-type': 'application/json+protobuf', 'x-goog-api-key': GOOG_API_KEY, 'x-user-agent': 'grpc-web-javascript/0.1' };
  const it = await (await netFetch(buildURL('GenerateIT', true), { method: 'POST', headers: h, body: JSON.stringify(['O43z0dpjhgX20SCx4KAo', snap]) })).json();
  if (!it[0]) throw new Error('no integrity token');
  minter = await WebPoMinter.create({ integrityToken: it[0] }, sig);
  log('botguard ready (page-bound)');
}

async function init() {
  const page = await loadWatchPage();
  log('visitor ' + (pageVisitor ? pageVisitor.slice(0, 12) + '…' : 'none'));
  yt = await Innertube.create({ cache: new UniversalCache(false), fetch: netFetch, client_type: 'WEB', visitor_data: pageVisitor });
  log('innertube ready');
  initBotguard(page).catch(e => log('botguard failed: ' + errText(e)));
}

async function search(q) {
  const r = await yt.music.search(q, { type: 'song' });
  const items = (r.songs?.contents || []).slice(0, 25).map(s => ({
    id: s.id, title: s.title || '', artist: (s.artists || []).map(a => a.name).join(', '),
    thumb: s.thumbnails?.[0]?.url || ''
  })).filter(x => x.id);
  post('results', { items });
}

async function playerRequest(videoId, reloadCtx) {
  const pc = { contentPlaybackContext: { signatureTimestamp: yt.session.player?.signature_timestamp } };
  if (reloadCtx) pc.reloadPlaybackContext = reloadCtx;
  const args = { videoId, contentCheckOk: true, racyCheckOk: true, client: 'WEB', playbackContext: pc };
  const visitor = yt.session.context.client.visitorData;
  if (minter && visitor) { args.serviceIntegrityDimensions = { poToken: await minter.mintAsWebsafeString(visitor) }; log('player po token for visitor'); }
  const raw = await yt.actions.execute('/player', args);
  return new YT.VideoInfo([raw], yt.actions, Utils.generateRandomString(16));
}

let current;
async function play(videoId) {
  if (current && current._vid === videoId) { log('already loading'); return; }
  if (current) { try { await current.abort(); } catch {} }
  for (let i = 0; i < 40 && !minter; i++) await new Promise(r => setTimeout(r, 250));
  const info = await playerRequest(videoId);
  if (info.playability_status?.status !== 'OK') throw new Error('not playable: ' + info.playability_status?.reason);
  const sd = info.streaming_data;
  const url = await yt.session.player.decipher(sd.server_abr_streaming_url);
  const ustreamer = info.player_config?.media_common_config?.media_ustreamer_request_config?.video_playback_ustreamer_config;
  coldToken = createColdStartToken(videoId);
  let token;
  const urlb64 = (t) => unb64(t.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((t.length + 3) % 4));
  const mint = async () => { if (!token && minter) token = await minter.mint(videoId); log('po token ' + (token ? token.length + 'B' : 'cold')); return token || urlb64(coldToken); };
  const stream = new SabrStream({
    videoId, formats: sd.adaptive_formats.map(buildSabrFormat), serverAbrStreamingUrl: url, videoPlaybackUstreamerConfig: ustreamer,
    clientInfo: { clientName: parseInt(Constants.CLIENT_NAME_IDS[yt.session.context.client.clientName]), clientVersion: yt.session.context.client.clientVersion },
    fetchFunction: netFetch,
    callbacks: {
      onMintPoToken: mint,
      onReloadPlayerResponse: async (ctx) => {
        const r = await playerRequest(videoId, ctx);
        return { serverAbrStreamingUrl: await yt.session.player.decipher(r.streaming_data.server_abr_streaming_url),
                 videoPlaybackUstreamerConfig: r.player_config.media_common_config.media_ustreamer_request_config.video_playback_ustreamer_config };
      }
    }
  });
  current = stream; stream._vid = videoId;
  log('mint ' + (minter ? 'ready' : 'cold'));
  try { stream.on && stream.on('error', (e) => log('sabr error event: ' + errText(e))); } catch {}
  const { audioStream, selectedFormats } = stream.start({ enabledTrackTypes: EnabledTrackTypes.AUDIO_ONLY, audioPreferences: { container: 'mp4' } });
  const f = selectedFormats.audioFormat;
  post('start', { videoId, mime: f.mimeType, length: Number(f.contentLength || 0), title: info.basic_info.title, artist: info.basic_info.author });
  const reader = audioStream.getReader(); let got = 0;
  for (;;) { const { done, value } = await reader.read(); if (done) break; got += value.length; if ((got >> 18) !== ((got - value.length) >> 18)) log('audio ' + (got >> 10) + ' KB'); post('chunk', { videoId, data: b64(value) }); }
  post('done', { videoId, bytes: got });
}

const wrap = (fn) => (...a) => fn(...a).catch(e => post('error', { text: errText(e) }));
window.shir = { init: wrap(init), search: wrap(search), play: wrap(play) };
post('loaded', {});
