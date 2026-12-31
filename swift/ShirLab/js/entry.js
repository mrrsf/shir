// Shir lab: YouTube backend running inside a hidden WKWebView.
// All network goes through Swift (window.webkit.messageHandlers.net) so there are no CORS limits.
import { Innertube, UniversalCache, Platform, Constants, YT, Utils, Parser } from 'youtubei.js/web';
import { SabrStream } from 'googlevideo/sabr-stream';
import { buildSabrFormat, EnabledTrackTypes, Logger, LogLevel } from 'googlevideo/utils';
import { BotGuardClient, parseChallengeData } from 'bgutils-js/botguard';
import { WebPoMinter, createColdStartToken } from 'bgutils-js/webpo';
import { buildURL, GOOG_API_KEY, parseLooseJSON } from 'bgutils-js/utils';

const post = (type, data) => window.webkit.messageHandlers.shir.postMessage({ type, ...data });
const errText = (e) => (e && (e.name + ': ' + e.message + (e.cause ? ' | cause: ' + (e.cause.message || e.cause) : '') + ' | ' + String(e.stack || '').split('\n').slice(0, 3).join(' < '))) || String(e);
const log = (...a) => post('log', { text: a.map(x => x instanceof Error ? errText(x) : typeof x === 'object' ? (()=>{ try { return JSON.stringify(x).slice(0, 300); } catch { return String(x); } })() : String(x)).join(' ').slice(0, 400) });
for (const k of ['log', 'info', 'warn', 'error', 'debug']) { const o = console[k]; console[k] = (...a) => { try { log('[' + k + ']', ...a); } catch {} o && o.apply(console, a); }; }
try { Logger.getInstance().setLogLevels(LogLevel.ERROR, LogLevel.WARN); } catch (e) {}
Parser.setParserErrorHandler((e) => {
  if (e.error_type === 'class_not_found') {
    const words = [...(e.key_info || [])].map(([k, v]) => v?.text ? k + '="' + v.text + '"' : k).join(', ');
    log('new YouTube item: ' + e.classname + ' (' + words.slice(0, 200) + ')');
  } else log('parser ' + e.error_type + ': ' + e.classname + ' ' + (e.error?.message || ''));
});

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

let yt, minter, coldToken, visitorPo;
// Same flow as the Kotlin Shir (PageBoundPoTokenMinter): a real watch page gives the visitor ID
// and the BotGuard challenge, so tokens and Innertube all share one identity.
let pageVisitor;
async function loadWatchPage() {
  const html = await (await netFetch('https://www.youtube.com/watch?v=jNQXAC9IVRw&app=desktop', { headers: { accept: 'text/html', cookie: 'SOCS=CAI' } })).text();
  const found = html.match(/ytcfg\.set\(({.+?})\);/s);
  if (!found) throw new Error('YouTube sent an incomplete page (' + html.length + ' characters)');
  const cfg = JSON.parse(found[1]);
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

// YouTube sometimes answers with half a page or not at all, mostly on a patchy signal. Then it's asked again, quickly at first:
// everything that plays or loads is waiting for this.
async function init() {
  for (let n = 0; ; n++) {
    try { return await start(); } catch (e) {
      log('engine start ' + (n + 1) + ' failed: ' + errText(e));
      await new Promise(r => setTimeout(r, [400, 1000, 2000, 4000][n] ?? 6000));
    }
  }
}
async function start() {
  const page = await loadWatchPage();
  log('visitor ' + (pageVisitor ? pageVisitor.slice(0, 12) + '…' : 'none'));
  yt = await Innertube.create({ cache: new UniversalCache(false), fetch: netFetch, client_type: 'WEB', visitor_data: pageVisitor, retrieve_innertube_config: false });
  log('innertube ready');
  initBotguard(page).catch(e => log('botguard failed: ' + errText(e)));
}

// ---- Data mapping (youtubei.js nodes -> plain objects for Swift) ----
const thumbOf = (x) => { const t = x?.thumbnail?.contents || x?.thumbnails || x?.thumbnail || []; const a = Array.isArray(t) ? t : []; return (a[a.length - 1] || a[0])?.url || ''; };
// YouTube sometimes leaves the artist list empty and only writes "Artist • Album • 4:14" in the second text line
// (e.g. small labels like Baer Hatorah); then take the artist from that line so the kosher filter can see it.
const artistsOf = (x) => {
  const pick = [x?.artists, x?.authors, x?.author ? [x.author] : null].find(a => Array.isArray(a) && a.length) || [];
  // "N/A" is YouTube's placeholder (album tracks): treat it as no artist so the album's artist is used instead.
  let out = pick.map(a => ({ name: a.name || String(a), id: a.channel_id || a.id || '' })).filter(a => a.name && !/^(n\/a|unknown)$/i.test(a.name.trim()));
  if (!out.length && Array.isArray(x?.flex_columns) && x.flex_columns.length > 1) {
    const line = x.flex_columns[1]?.title?.toString?.() || '';
    const first = line.split(' • ')[0].trim();
    const kinds = /^(song|video|single|album|ep|artist|playlist|episode|podcast)$/i;
    const name = kinds.test(first) ? (line.split(' • ')[1] || '').trim() : first;
    if (name && !/^\d+:\d+$/.test(name)) out = name.split(/\s*(?:,|&)\s*/).filter(n => n && !/^(n\/a|unknown)$/i.test(n)).map(n => ({ name: n, id: '' }));
  }
  return out;
};
// EKEV (Gavriel Reichmann) put this one out under his earlier name, "Gavriel", which other people use too: it's his.
const EKEV = 'UCVlfqjN9vvYNKUFGF8AnaTw', HIS = { 'YPYjUs99I-U': [{ name: 'EKEV', id: EKEV }] };
const songOf = (x) => {
  const id = x?.id || x?.video_id || x?.endpoint?.payload?.videoId; if (!id || id.length !== 11) return null;
  return { id, title: x.title?.toString?.() || x.title || '', artists: HIS[id] || artistsOf(x), album: x.album ? { id: x.album.id || '', name: x.album.name || '' } : null,
           thumb: thumbOf(x), duration: x.duration?.seconds || 0, videoType: x.item_type === 'video' ? 'video' : 'song',
           plays: (x.views?.toString?.() || x.views || '').replace(/ (plays|views)$/, '') || null };
};
const albumOf = (x) => { const id = x?.id || x?.endpoint?.payload?.browseId; if (!id || !String(id).startsWith('MPRE')) return null;
  // In search results the line under the title ("Single • Gelf & Yosef Gestetner • 2023") is a column of its own.
  const line = x.subtitle || x.flex_columns?.[1]?.title, sub = line?.toString?.() || '';
  const all = (line?.runs || []).filter(r => String(r.endpoint?.payload?.browseId || '').startsWith('UC')).map(r => ({ name: r.text, id: r.endpoint.payload.browseId }));
  const kind = x.item_type === 'single' || /^Single\b/.test(sub) ? 'Single' : x.item_type === 'ep' || /^EP\b/.test(sub) ? 'EP' : 'Album';
  return { id, title: x.title?.toString?.() || x.title || '', artists: all.length > 1 ? all : artistsOf(x), year: x.year || sub.match(/\b(19|20)\d\d\b/)?.[0] || '', thumb: thumbOf(x), kind }; };
const artistOf = (x) => { const id = x?.id || x?.endpoint?.payload?.browseId; if (!id || !String(id).startsWith('UC')) return null;
  return { id, name: x.name || x.title?.toString?.() || '', thumb: thumbOf(x) }; };
function collect(node, out, seen = new Set()) {
  if (!node || typeof node !== 'object' || seen.has(node)) return; seen.add(node);
  if (Array.isArray(node)) { node.forEach(n => collect(n, out, seen)); return; }
  const t = node.type || '';
  if (t === 'MusicCardShelf') {   // the big "top result" card
    const bid = node.on_tap?.payload?.browseId || node.endpoint?.payload?.browseId || node.title?.endpoint?.payload?.browseId || node.title?.runs?.[0]?.endpoint?.payload?.browseId || '';
    const name = node.title?.toString?.() || '';
    if (String(bid).startsWith('UC') && name) out.artists.unshift({ id: bid, name, thumb: thumbOf(node) });
    else if (String(bid).startsWith('MPRE') && name) out.albums.unshift({ id: bid, title: name, artists: artistsOf(node), year: '', thumb: thumbOf(node), kind: (node.subtitle?.toString?.() || '').match(/^(Single|EP|Album)\b/)?.[1] || null });
  }
  if (t === 'MusicResponsiveListItem' || t === 'MusicTwoRowItem' || t === 'MusicMultiRowListItem') {
    const kind = node.item_type;
    if (kind === 'song' || kind === 'video') { const s = songOf(node); if (s) out.songs.push(s); }
    else if (kind === 'album' || kind === 'single' || kind === 'ep') { const a = albumOf(node); if (a) out.albums.push(a); }
    else if (kind === 'artist') { const a = artistOf(node); if (a) out.artists.push(a); }
    return;
  }
  for (const k of ['contents', 'sections', 'items', 'content', 'header', 'results']) if (node[k]) collect(node[k], out, seen);
}
const dedupe = (a) => { const m = new Map(); a.forEach(x => { if (x && !m.has(x.id)) m.set(x.id, x); }); return [...m.values()]; };
const bag = () => ({ songs: [], albums: [], artists: [] });
const clean = (o) => ({ songs: dedupe(o.songs), albums: dedupe(o.albums), artists: dedupe(o.artists) });

async function search(q, type) {
  const r = await yt.music.search(q, type ? { type } : undefined);
  const o = bag(); collect(r.contents || r, o);
  if (type === 'song' && r.songs) collect(r.songs, o);
  // RSF has no artist page, and YouTube's results for the name are other people: put his song first.
  if (/^\s*rsf\s*$/i.test(q) && (!type || type === 'song')) {
    try { const m = bag(); collect((await yt.music.search('Kaveh El Hashem RSF', { type: 'song' })).contents, m); o.songs.unshift(...m.songs.filter(s => s.id === 'rAqbkJHu1zQ')); } catch {}
  }
  return clean(o);
}
// As-you-type: YouTube's completions plus the artists/songs/albums it would show, in one small request (~0.15 s).
async function suggest(q) {
  const r = await yt.music.getSearchSuggestions(q);
  const o = bag(), texts = [];
  for (const sec of r || []) for (const c of sec.contents || []) {
    if (c.type === 'SearchSuggestion' || c.type === 'HistorySuggestion') { const t = c.suggestion?.toString?.(); if (t) texts.push(t); }
    else collect(c, o);
  }
  // Some videos come with only "Video • 24K views": that isn't an artist.
  o.songs = o.songs.filter(s => s.artists.length && !s.artists.every(a => /\d\S* (views|plays)$/i.test(a.name)));
  return { texts, ...clean(o) };
}
// Artist page in two steps so it opens fast: the page itself straight away (one request), then the full song list and
// the credit check of the music videos in the background (artistMore).
// Every album, EP and single of an artist, newest first. The artist page itself only holds the first 10 of each.
async function discography(id) {
  let r = await yt.actions.execute('/browse', { browseId: 'MPAD' + id, client: 'YTMUSIC', parse: true });
  const out = [];
  for (let n = 0; r && n < 10; n++) {
    const memo = r.contents_memo || r.on_response_received_actions_memo || r.continuation_contents_memo;
    out.push(...(memo?.get('MusicTwoRowItem') || []).map(albumOf).filter(Boolean));
    const next = memo?.get('ContinuationItem')?.[0];
    r = next?.endpoint ? await next.endpoint.call(yt.actions, { client: 'YTMUSIC', parse: true }).catch(() => null) : null;
  }
  return dedupe(out);
}
const within = (p, ms) => Promise.race([p.catch(() => null), new Promise(r => setTimeout(() => r(null), ms))]);
// The full list first (it is in order of date), then anything only the page has (joint releases kept under the other singer), slotted in by year.
const allAlbums = (full, page) => dedupe([...(full || []), ...page]).sort((x, y) => (+y.year || 0) - (+x.year || 0));
async function artist(id) {
  // Asked for together, so the page doesn't open later; if the full list is slow, artistMore brings it.
  const [a, full] = await Promise.all([yt.music.getArtist(id), within(discography(id), 2500)]);
  artistCache.set(id, a);
  const o = bag(); collect(a.sections, o);
  const h = a.header;
  const popular = [], videos = [];
  for (const sec of a.sections || []) {
    const t = (sec.header?.title?.toString?.() || sec.title?.toString?.() || '').toLowerCase();
    const b = bag(); collect(sec.contents || [], b);
    if (/^(top )?songs$/.test(t)) popular.push(...b.songs);
    else if (/video/.test(t)) videos.push(...b.songs.map(v => ({ ...v, videoType: 'video' })));
  }
  const c = clean(o);
  const vid = new Set(videos.map(v => v.id));
  const pop = dedupe([...popular, ...c.songs.filter(x => x.videoType === 'song')]).filter(x => !vid.has(x.id));
  return { name: h?.title?.toString?.() || '', thumb: thumbOf(h), songs: pop, albums: allAlbums(full, c.albums), fullAlbums: !!full, artists: c.artists, videos: [],
           pendingVideos: dedupe(videos), about: h?.description?.toString?.() || '',
           monthly: h?.monthly_listener_count?.toString?.() || h?.subscription_button?.subscriber_count?.toString?.() || '' };
}
const artistCache = new Map();
async function artistMore(id, name, pendingVideos, needAlbums) {
  const a = artistCache.get(id) || await yt.music.getArtist(id);
  const [all, videos, albums] = await Promise.all([
    (async () => { try { const x = await a.getAllSongs?.(); if (!x) return []; const o = bag(); collect(x.contents || x, o);
      // YouTube gives 100 at a time.
      let next = (x.contents || []).find(i => i.type === 'ContinuationItem');
      for (let n = 0; next?.endpoint && n < 9; n++) {
        const r = await next.endpoint.call(yt.actions, { client: 'YTMUSIC', parse: true }).catch(() => null);
        const memo = r?.on_response_received_actions_memo || r?.contents_memo;
        collect([...(memo?.get('MusicResponsiveListItem') || [])], o);
        next = memo?.get('ContinuationItem')?.[0];
      }
      return clean(o).songs.filter(s => s.videoType === 'song'); } catch { return []; } })(),
    fullCredits(pendingVideos || [], name),
    needAlbums ? discography(id).catch(() => []) : [],
  ]);
  if (id === EKEV) try { all.push(...(await upNext('YPYjUs99I-U')).filter(t => t.id === 'YPYjUs99I-U')); } catch {}
  return { songs: all, videos, albums };
}
// Artist-page video shelves only show the main artist. Look each video up so duets (e.g. with a female singer)
// carry every credited artist and the kosher filter can judge them properly. Unverifiable videos are dropped.
async function fullCredits(videos, artistName) {
  const out = new Array(videos.length);
  let next = 0;
  const work = async () => {
    while (next < videos.length) {
      const i = next++, v = videos[i];
      try {
        const r = await yt.music.search(cleanT(v.title) + ' ' + artistName, { type: 'video' });
        const o = bag(); collect(r.contents || r, o);
        const hit = o.songs.find(x => x.id === v.id);
        out[i] = hit && hit.artists?.length ? { ...v, artists: hit.artists } : (hit ? v : { ...v, unverified: true });
      } catch { out[i] = { ...v, unverified: true }; }
    }
  };
  await Promise.all([work(), work(), work(), work()]);
  return out.filter(v => v && !v.unverified);
}
// The album (or single) a song belongs to: browse ID, or null.
async function songAlbum(videoId) {
  try { const u = await yt.music.getUpNext(videoId); const f = (u.contents || []).find(x => x.video_id === videoId) || u.contents?.[0]; return f?.album?.id || null; } catch { return null; }
}
async function album(id) {
  const a = await yt.music.getAlbum(id);
  const h = a.header; const st = h?.strapline_text_one;
  // Small labels (e.g. Baer Hatorah) have the artist in the strapline as plain text with no channel link:
  // then use that text, otherwise the album has no artist and the kosher filter hides every song on it.
  const linked = (st?.runs || []).filter(r => r.endpoint).map(r => ({ name: r.text, channel_id: r.endpoint?.payload?.browseId }));
  const plain = (st?.toString?.() || '').split(/\s*(?:,| • )\s*/).filter(n => n && !/^various artists$/i.test(n)).map(name => ({ name }));
  const art = artistsOf(st ? { artists: linked.length ? linked : plain } : h);
  const songs = (a.contents || []).map(songOf).filter(Boolean).map(s => ({ ...s, artists: s.artists.length ? s.artists : art, thumb: s.thumb || thumbOf(h), album: { id, name: h?.title?.toString?.() || '' } }));
  const kind = (h?.subtitle?.toString?.() || '').match(/^(Single|EP|Album)\b/i)?.[1];
  return { title: h?.title?.toString?.() || '', kind: kind ? (/^ep$/i.test(kind) ? 'EP' : /^s/i.test(kind) ? 'Single' : 'Album') : null, artists: art, year: h?.subtitle?.toString?.().match(/\d{4}/)?.[0] || '', thumb: thumbOf(h), songs };
}
// The exact day an album came out ("2026-08-09"), or null. YouTube Music only gives the year; the label's own date is
// written under some of the songs ("Released on: …"), and Apple's catalogue has the rest. Only a date in the same year
// as YouTube's is used, and an Apple album only when it is clearly the same one.
async function releaseDate(title, artists, year, ids) {
  if (!year) return null;
  const good = (d) => /^\d{4}-\d\d-\d\d$/.test(d || '') && d.startsWith(year) && d.slice(5) !== '01-01';
  const apple = (async () => {
    const heb = (x) => /[\u05d0-\u05ea]/.test(x), bare = (x) => lnorm((x || '').replace(/\s*-\s*(single|ep)$/i, ''));
    const want = bare(title), who = artists.map(lnorm).filter(Boolean);
    for (const country of ['US', 'IL', 'GB']) {
      const u = new URL('https://itunes.apple.com/search');
      for (const [k, v] of Object.entries({ term: `${title} ${artists[0] || ''}`.trim(), entity: 'album', limit: '25', country })) u.searchParams.set(k, v);
      const list = (await getJson(u.toString()))?.results || [];
      const hit = list.filter(x => good((x.releaseDate || '').slice(0, 10))).filter(x => {
        const t = bare(x.collectionName), a = lnorm(x.artistName), n = x.trackCount === ids.length;
        const sameT = t === want, sameA = !!a && who.some(w => (' ' + a + ' ').includes(' ' + w + ' ') || (' ' + w + ' ').includes(' ' + a + ' '));
        if (sameT && sameA) return true;
        // One of the two written in the other alphabet: the other one, the year and the number of songs must all agree.
        if (sameT) return n && ids.length >= 4 && who.length > 0 && who.every(w => heb(w) !== heb(a));
        return sameA && n && ids.length >= 4 && heb(t) !== heb(want);
      });
      const days = [...new Set((hit.filter(x => x.trackCount === ids.length).length ? hit.filter(x => x.trackCount === ids.length) : hit).map(x => x.releaseDate.slice(0, 10)))];
      if (days.length) return days.length === 1 ? days[0] : null;
    }
    return null;
  })().catch(() => null);
  const label = Promise.all([...new Set([ids[0], ids[ids.length >> 1], ids[ids.length - 1]])].filter(Boolean).map(async (id) => {
    try { const i = await yt.getBasicInfo(id, { client: 'ANDROID_VR' }); return (i.basic_info?.short_description || '').match(/Released on: (\d{4}-\d\d-\d\d)/)?.[1] || null; } catch { return null; }
  })).then(l => l.filter(good).sort().pop() || null);
  return (await label) || (await apple);
}
// One entry of YouTube Music's queue. `kind`: studio recordings are "ATV"; everything else is somebody's video.
const queueKind = (x) => { const c = x?.endpoint?.payload?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType || ''; return c ? (c.endsWith('ATV') ? 'song' : 'video') : /ytimg\.com\/vi/.test(thumbOf(x)) ? 'video' : 'song'; };
const queueTrack = (x) => x?.video_id ? { id: x.video_id, title: x.title?.toString?.() || '', artists: HIS[x.video_id] || artistsOf(x), thumb: thumbOf(x), duration: x.duration?.seconds || 0,
  album: String(x.album?.id || '').startsWith('MPRE') ? { id: x.album.id, name: x.album.name || '' } : null, videoType: queueKind(x) } : null;
// YouTube pairs a song with its music video; of a pair, the song.
const queuePair = (x) => (x?.primary ? [x.primary, ...(x.counterpart || [])] : [x]).map(queueTrack).filter(Boolean);
const queueSong = (x) => { const p = queuePair(x); return p.find(t => t.videoType === 'song') || p[0] || null; };
// What plays by itself after a song: studio songs only, never music videos (the song you asked about always comes back).
async function upNext(videoId) {
  const u = await yt.music.getUpNext(videoId, true);
  return (u.contents || []).map(x => queuePair(x).find(t => t.id === videoId) || queueSong(x)).filter(t => t && (t.id === videoId || t.videoType === 'song'));
}
// ---- Lyrics: several sources, best first ----
const cleanT = (t) => (t || '').replace(/\s*[\(\[][^\)\]]*(official|video|audio|lyric|live|remaster|version|clip|hd|4k|feat\.?|ft\.?)[^\)\]]*[\)\]]/gi, '').replace(/\s*-\s*.*$/, '').trim();
async function lrclibGet(title, artist, dur) {
  const u = new URL('https://lrclib.net/api/get');
  u.searchParams.set('track_name', cleanT(title)); u.searchParams.set('artist_name', artist);
  if (dur) u.searchParams.set('duration', String(Math.round(dur)));
  const r = await netFetch(u.toString(), { headers: { 'User-Agent': 'Shir (personal kosher music app)' } });
  if (!r.ok) return null; const j = await r.json();
  return j && (j.syncedLyrics || j.plainLyrics) ? { source: 'LRCLib', synced: j.syncedLyrics || null, plain: j.plainLyrics || null } : null;
}
// Text match helpers for lyrics: a search result is only used when it is clearly the same song.
const lnorm = (x) => (x || '').toLowerCase().normalize('NFKD').replace(/[\u0591-\u05C7]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
// Whole words only: "tai" isn't in "taio cruz", nor "eternal" in "eternally".
const within1 = (a, b) => !!a && !!b && ((' ' + a + ' ').includes(' ' + b + ' ') || (' ' + b + ' ').includes(' ' + a + ' '));
const noBrackets = (t) => lnorm(cleanT(t).replace(/\s*[\(\[][^\)\]]*[\)\]]/g, ''));
function sameSong(gotTitle, gotArtist, gotDur, title, artist, dur) {
  // Without a singer to compare there's nothing to tell two songs of one name apart: TAI's "Eternal" got a stranger's filthy
  // "Eternal …" of the same length, because this used to be skipped when the singer wasn't known.
  const names = (artist || '').split(/\s*(?:,|&| x | and )\s*/i).map(lnorm).filter(Boolean), ga = lnorm(gotArtist);
  if (!names.length || !ga) return false;
  const theirs = (gotArtist || '').split(/\s*(?:,|&|\/|\bfeat\.?|\bft\.?| x | and | with )\s*/i).map(lnorm).filter(Boolean);
  // One word inside a longer name proves nothing ("TAI" isn't Chibana Tai): then only the very same title and length will do.
  const sure = names.some(n => ga === n || theirs.includes(n) || theirs.some(x => within1(x, n) && (x.length < n.length ? x : n).includes(' ')));
  if (!sure && !names.some(n => within1(ga, n))) return false;
  if (crudeName.test(gotTitle + ' ' + gotArtist)) return false;
  const t1 = lnorm(cleanT(gotTitle)), t2 = lnorm(cleanT(title));
  if (!t1 || !t2) return false;
  const off = dur && gotDur ? Math.abs(gotDur - dur) : null;
  if (!sure) return noBrackets(gotTitle) === noBrackets(title) && off !== null && off <= 1.5;
  if (t1 === t2 || (noBrackets(gotTitle) && noBrackets(gotTitle) === noBrackets(title))) return off === null || off <= 6;
  return within1(t1, t2) && off !== null && off <= 2;      // one title inside the other: only at the same length
}
async function lrclibSearch(title, artist, dur) {
  const u = new URL('https://lrclib.net/api/search'); u.searchParams.set('q', cleanT(title) + ' ' + artist);
  const r = await netFetch(u.toString(), { headers: { 'User-Agent': 'Shir (personal kosher music app)' } });
  if (!r.ok) return null; const list = await r.json(); if (!Array.isArray(list) || !list.length) return null;
  // Only results whose title AND artist match (and length, when known); never "the closest thing".
  const ok = list.filter(x => sameSong(x.trackName, x.artistName, x.duration, title, artist, dur) && (x.syncedLyrics || x.plainLyrics));
  ok.sort((a, b) => (b.syncedLyrics ? 1 : 0) - (a.syncedLyrics ? 1 : 0) || (dur ? Math.abs(a.duration - dur) - Math.abs(b.duration - dur) : 0));
  const best = ok[0];
  return best ? { source: 'LRCLib search', synced: best.syncedLyrics || null, plain: best.plainLyrics || null } : null;
}
async function ytLyrics(videoId) {
  try { const l = await yt.music.getLyrics(videoId); const t = l?.description?.toString?.(); return t ? { source: 'YouTube Music', synced: null, plain: t } : null; } catch { return null; }
}
const UA = { 'User-Agent': 'Shir (personal kosher music app)' };
const getJson = async (u, h = UA) => { const r = await netFetch(u, { headers: h }); if (!r.ok) return null; try { return await r.json(); } catch { return null; } };
const msToLrc = (ms) => { const m = Math.floor(ms / 60000), s = (ms % 60000) / 1000; return `[${String(m).padStart(2, '0')}:${s.toFixed(2).padStart(5, '0')}]`; };
const ttmlTime = (t) => { if (!t) return 0; if (/^[\d.]+s$/.test(t)) return parseFloat(t) * 1000; const p = t.split(':').map(Number); return (p.length === 3 ? p[0] * 3600 + p[1] * 60 + p[2] : p.length === 2 ? p[0] * 60 + p[1] : p[0]) * 1000; };
const ttmlToLrc = (x) => { const out = []; for (const m of x.matchAll(/<p\b[^>]*\bbegin="([^"]+)"[^>]*>([\s\S]*?)<\/p>/g)) { const txt = m[2].replace(/<span[^>]*ttm:role="x-bg"[^>]*>[\s\S]*?<\/span>/g, ' ').replace(/<[^>]+>/g, '').replace(/&amp;/g, '&').replace(/&apos;|&#39;/g, "'").replace(/&quot;/g, '"').replace(/\s+/g, ' ').trim(); if (txt) out.push(msToLrc(ttmlTime(m[1])) + txt); } return out.join('\n'); };
// Musixmatch is done in Swift (Musixmatch.swift): it needs the user's own login token and signed requests.
const providers = {
  'LRCLib': async (id, t, a, d) => lrclibGet(t, a, d),
  'LRCLib search': async (id, t, a, d) => lrclibSearch(t, a, d),
  'YouTube Music': async (id) => ytLyrics(id),
  // SimpMusic is gone: people attach lyrics to a video ID there with nothing to check them by. It gave Apiryoin another
  // song's words, and a Shmili Landau song a secular one with swearing.
  'KuGou': async (id, t, a, d) => {
    const u = new URL('https://lyrics.kugou.com/search'); for (const [k, v] of [['ver', 1], ['man', 'yes'], ['client', 'pc'], ['keyword', `${a} - ${cleanT(t)}`]]) u.searchParams.set(k, v);
    if (d) u.searchParams.set('duration', String(Math.round(d * 1000)));
    const j = await getJson(u.toString()); const c = (j?.candidates || []).find(c => sameSong(c.song, c.singer, (c.duration || 0) / 1000, t, a, d)); if (!c) return null;
    const dl = new URL('https://lyrics.kugou.com/download'); for (const [k, v] of [['fmt', 'lrc'], ['charset', 'utf8'], ['client', 'pc'], ['ver', 1], ['id', c.id], ['accesskey', c.accesskey]]) dl.searchParams.set(k, v);
    const r = await getJson(dl.toString()); if (!r?.content) return null;
    const lrc = new TextDecoder().decode(unb64(r.content)).split('\n').filter(l => /^\[\d/.test(l) && !/^\[00:00\.00\].* - /.test(l) && !/作词|作曲|编曲|Lyrics by|Composed by/.test(l)).join('\n');
    return lrc.trim() ? { source: 'KuGou', synced: lrc, plain: null } : null;
  },
  'Limusic': async (id) => {
    const j = await getJson(`https://lyrics.limusic.app/v1/lyrics/${id}`); const lines = j?.lines; if (!Array.isArray(lines) || !lines.length) return null;
    const timed = lines.every(l => l.time_ms != null);
    return timed ? { source: 'Limusic', synced: lines.map(l => msToLrc(l.time_ms) + l.text).join('\n'), plain: null } : { source: 'Limusic', synced: null, plain: lines.map(l => l.text).join('\n') };
  },
  'BetterLyrics': async (id, t, a, d) => {
    const u = new URL('https://lyrics-api.boidu.dev/getLyrics'); u.searchParams.set('s', cleanT(t)); u.searchParams.set('a', a); if (d) u.searchParams.set('d', String(Math.round(d)));
    const j = await getJson(u.toString()); if (!j?.ttml) return null; const lrc = ttmlToLrc(j.ttml);
    return lrc ? { source: 'BetterLyrics', synced: lrc, plain: null } : null;
  },
  // lrc.red (since Dec 2026): /search.json?q= gives hits with an ISRC, the lyrics are /s/<ISRC>.lrc.
  'lrc.red': async (id, t, a, d) => {
    // "Apiryoin (אפריון)" finds nothing there, "Apiryoin" does: also try the title without its brackets, then without the artist.
    const bare = cleanT(t).replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '').trim();
    let ok = [];
    for (const q of [...new Set([`${cleanT(t)} ${a}`, `${bare} ${a}`, bare])].filter(q => q.trim().length >= 3)) {
      const j = await getJson('https://lrc.red/search.json?q=' + encodeURIComponent(q));
      ok = (j?.hits || []).filter(x => x?.isrc && sameSong(x.title, x.artist, x.duration, t, a, d));
      if (ok.length) break;
    }
    if (d) ok.sort((x, y) => Math.abs((x.duration || 0) - d) - Math.abs((y.duration || 0) - d));
    const best = ok[0]; if (!best) return null;
    const r = await netFetch(`https://lrc.red/s/${encodeURIComponent(best.isrc)}.lrc`, { headers: UA }); if (!r.ok) return null;
    const lines = (await r.text()).split('\n');
    const timed = lines.filter(l => /^\[\d+:\d/.test(l));
    if (timed.length) return { source: 'lrc.red', synced: timed.join('\n'), plain: null };
    const plain = lines.filter(l => !/^\[[a-z]+:[^\]]*\]\s*$/i.test(l)).join('\n').trim();
    return plain ? { source: 'lrc.red', synced: null, plain } : null;
  },
};
// Lyrics with crude words are never shown, also when they're masked ("sh*t", "f**k", "b!tch"): any word with a star
// inside it counts. One such word drops the whole text, as it means it's the wrong song.
const crude = /\b(?:mother)?f(?:[u\*@#]+ck|[\*@#]+k)\w*|\bsh[i1!\*@#]+t(?:s|ty|ting|head|show)?\b|\bb[i1!\*@#]+tch\w*|\bn[i1!\*@#]+gg(?:a|as|az|er|ers)\b|\p{L}\*+\p{L}|\b(?:pussy|dicks?|cocks?|thots?|hoes?|whores?|sluts?|assholes?|bastards?|goddamn|sexy|sex|porn\w*|boobs?|booty|twerk\w*|weed|cocaine|xanax|glocks?|te quiero|mamacita|prostitut\w*|strippers?|orgasm\w*|lingerie|panties|nipples?)\b|(?<!\p{L})(?:סקס|סקסי|סקסית|שרמוטה|זונה|בן זונה|כוסית|כוס אמק)(?!\p{L})/iu;
const crudeName = crude;
// Other versions to pick from by hand in the lyrics menu (a cover that sings only part of the song, a live take…):
// every lrc.red and LRCLib entry with the same title, whoever sings it. The lyrics themselves come with lyricsOption().
async function lyricsOptions(title, artist, dur) {
  if (!lnorm(artist)) return [];
  const bare = cleanT(title).replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '').trim();
  const want = lnorm(bare), me = lnorm(artist || '');
  if (want.length < 2) return [];
  const sameTitle = (t) => { const g = lnorm(cleanT(t || '').replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '')); return !!g && g === want; };
  const out = [], seen = new Set();
  const add = (o) => { const k = o.source + '|' + o.id; if (!seen.has(k)) { seen.add(k); out.push(o); } };
  await Promise.all([
    (async () => {
      for (const q of [...new Set([`${bare} ${artist || ''}`.trim(), bare])]) {
        const j = await getJson('https://lrc.red/search.json?q=' + encodeURIComponent(q)).catch(() => null);
        for (const h of j?.hits || []) if (h?.isrc && sameTitle(h.title)) add({ source: 'lrc.red', id: h.isrc, title: h.title, artist: h.artist || '', duration: h.duration || 0 });
      }
    })(),
    (async () => {
      const j = await getJson('https://lrclib.net/api/search?q=' + encodeURIComponent(bare)).catch(() => null);
      for (const x of Array.isArray(j) ? j : []) if (x?.id && sameTitle(x.trackName) && (x.syncedLyrics || x.plainLyrics))
        add({ source: 'LRCLib', id: String(x.id), title: x.trackName, artist: x.artistName || '', duration: x.duration || 0, synced: !!x.syncedLyrics });
    })(),
  ]);
  const near = (o) => (me && lnorm(o.artist).includes(me) ? 0 : 1000) + (dur && o.duration ? Math.abs(o.duration - dur) : 500);
  return out.sort((a, b) => near(a) - near(b)).slice(0, 15);
}
async function lyricsOption(source, id) {
  let r = null;
  if (source === 'lrc.red') {
    const res = await netFetch(`https://lrc.red/s/${encodeURIComponent(id)}.lrc`, { headers: UA });
    if (res.ok) {
      const lines = (await res.text()).split('\n'), timed = lines.filter(l => /^\[\d+:\d/.test(l));
      const plain = lines.filter(l => !/^\[[a-z]+:[^\]]*\]\s*$/i.test(l)).join('\n').trim();
      r = timed.length ? { source, synced: timed.join('\n'), plain: null } : plain ? { source, synced: null, plain } : null;
    }
  } else if (source === 'LRCLib') {
    const j = await getJson('https://lrclib.net/api/get/' + encodeURIComponent(id));
    if (j && (j.syncedLyrics || j.plainLyrics)) r = { source, synced: j.syncedLyrics || null, plain: j.plainLyrics || null };
  }
  return r && !crude.test((r.synced || '') + ' ' + (r.plain || '')) ? r : null;
}

// Better Lyrics' own lyrics server, the one its browser extension uses. It hands out a token after Cloudflare's
// Turnstile check, which runs invisibly in a hidden frame here (if Cloudflare wants a click, there's no token and no
// lyrics: nothing is solved for it). Every song it hasn't seen costs Better Lyrics a lookup, so it's only asked
// when no other source has synced lyrics.
const BL_API = 'https://lyrics.api.dacubeking.com/';
let blJwt = null, blJwtFor = 0;
function blChallenge() {
  return new Promise((ok, bad) => {
    const f = document.createElement('iframe');
    f.src = BL_API + 'challenge'; f.style.cssText = 'position:fixed;right:0;bottom:0;width:1px;height:1px;border:0;opacity:0';
    let timer;
    const done = () => { clearTimeout(timer); window.removeEventListener('message', on); f.remove(); };
    const on = (e) => {
      if (e.source !== f.contentWindow || !e.data) return;
      if (e.data.type === 'turnstile-token') { done(); ok(e.data.token); }
      else if (e.data.type === 'turnstile-error' || e.data.type === 'turnstile-timeout') { done(); bad(new Error('check ' + e.data.type + ' ' + (e.data.error || ''))); }
      else if (e.data.type === 'turnstile-expired') f.contentWindow.postMessage({ type: 'reset-turnstile' }, '*');
    };
    window.addEventListener('message', on);
    document.body.appendChild(f);
    timer = setTimeout(() => { done(); bad(new Error('check gave no answer in 25 s')); }, 25000);
  });
}
async function blToken(fresh) {
  if (!fresh && blJwt && Date.now() < blJwtFor) return blJwt;
  const t = await blChallenge();
  const r = await netFetch(BL_API + 'verify-turnstile', { method: 'POST', headers: { 'Content-Type': 'application/json', Origin: 'https://music.youtube.com' }, body: JSON.stringify({ token: t }) });
  const jwt = r.ok ? (await r.json()).jwt : null;
  if (!jwt) throw new Error('no token (HTTP ' + r.status + ')');
  let exp = 0; try { exp = JSON.parse(atob(jwt.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))).exp * 1000; } catch {}
  blJwt = jwt; blJwtFor = (exp || Date.now() + 30 * 60 * 1000) - 60 * 1000;
  return jwt;
}
async function betterLyricsServer(videoId, title, artist, dur, retried) {
  const jwt = await blToken(retried);
  const d = new URLSearchParams();
  d.append('videoId', videoId); if (title) d.append('song', title); if (artist) d.append('artist', artist);
  if (dur) d.append('duration', String(Math.round(dur))); d.append('alwaysFetchMetadata', 'false'); d.append('token', jwt);
  const r = await netFetch(BL_API + 'v2/lyrics', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Origin: 'https://music.youtube.com' }, body: d.toString() });
  if (r.status === 403 && !retried) return betterLyricsServer(videoId, title, artist, dur, true);
  if (!r.ok) { log('better lyrics server: HTTP ' + r.status); return null; }
  const found = [];
  for (const block of (await r.text()).split(/\r?\n\r?\n/)) {
    const ev = (block.match(/^event:\s*(.*)$/m) || [])[1];
    const data = block.split(/\r?\n/).filter(l => l.startsWith('data:')).map(l => l.slice(5).trim()).join('');
    if (ev !== 'provider' || !data) continue;
    let p; try { p = JSON.parse(data); } catch { continue; }
    let x = p?.results?.lyrics; if (typeof x !== 'string' || !x) continue;
    if (x.trim().startsWith('{')) { try { const j = JSON.parse(x); x = j.ttml || j.lyrics || j.lrc || ''; } catch {} }
    const lrc = x.includes('<tt') ? ttmlToLrc(x) : x.split('\n').filter(l => /^\[\d+:\d/.test(l)).join('\n');
    if (lrc) found.push({ provider: p.provider, lrc });
  }
  log('better lyrics server: ' + (found.map(f => f.provider + ' ' + f.lrc.split('\n').length + ' lines').join(', ') || 'nothing'));
  return found.length ? { source: 'Better Lyrics (extension)', synced: found.sort((a, b) => b.lrc.length - a.lrc.length)[0].lrc, plain: null } : null;
}

// The words as the artist wrote them under their own video on YouTube (many Jewish songs have them nowhere else).
function wordsIn(text) {
  const lines = (text || '').split(/\r?\n/).map(l => l.replace(/[\u200B-\u200F\u202A-\u202E\uFEFF]/g, '').trim());
  const marker = /^[^\p{L}]*(?:(?:full |song |the )?lyrics|words|מילים(?: לשיר)?|מילות השיר|המילים|לשיר)[^\p{L}]*(?:(?:full )?lyrics|מילים|מילות השיר)?[^\p{L}]*$/iu;
  // A credit, a link, an advert: the words have ended.
  const over = /https?:|www\.|[@#©℗]|^[^\p{L}]*(?:spotify|itunes|apple music|instagram|facebook|youtube|subscribe|follow (?:us|zusha|on)|booking|for bookings|contact|credits?|all rights|copyright|published by|video by|directed by|produced by|composed by|lyrics by|music by|arranged by|mixed by|mastered by)(?!\p{L})|^[\p{L} ,&/'’.]{2,45}\s*:\s*\p{L}[\p{L}'’.]+ \p{L}|^(?:לחן|מילים|מילים ולחן|עיבוד|הפקה|הפקה מוזיקלית|מיקס|מאסטרינג|הקלטה|קולות|גיטר\p{L}*|תופים|פסנתר|בימוי|צילום|עריכה|ניהול|יח.?צ|להזמנ\p{L}*|הזמנות|קרדיטים)(?!\p{L})/iu;
  const credit = /^\p{Lu}[\p{L} ,&/]{2,45}\s[-–]\s\p{Lu}[\p{L}.]+ \p{Lu}/u;
  const idle = (l) => !/\p{L}/u.test(l) || /:$/.test(l);          // rules, bullets, the next heading
  const tidy = (b) => { while (b.length && idle(b[0])) b.shift(); while (b.length && idle(b.at(-1))) b.pop(); return b; };
  const good = (b, least) => { const w = b.filter(Boolean); return w.length >= least && w.reduce((n, l) => n + l.length, 0) / w.length <= 60; };
  for (let i = 0; i < lines.length; i++) {
    if (!marker.test(lines[i])) continue;
    const b = [];
    for (const l of lines.slice(i + 1)) { if (over.test(l) || credit.test(l) || l.length > 160) break; b.push(l); }
    if (good(tidy(b), 6)) return b.join('\n');
  }
  // No heading: a long run of short lines with nothing else in it is a song.
  let best = [], b = [];
  for (const l of [...lines, 'http://end']) {
    if (over.test(l) || credit.test(l) || l.length > 80 || /:\s*\S/.test(l) || /\d{1,2}:\d\d/.test(l)) { if (b.filter(Boolean).length > best.filter(Boolean).length) best = b; b = []; } else b.push(l);
  }
  return good(tidy(best), 14) && best.filter(l => l && !/\p{L}+\s+\p{L}+/u.test(l)).length < best.length * 0.3 ? best.join('\n') : null;
}
async function descriptionLyrics(videoId, title, artist, dur) {
  const base = lnorm(cleanT(title).replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '').replace(/\s+-\s+.*$/, '')), me = lnorm(artist);
  if (base.length < 3 || me.length < 2) return null;
  const has = (a, b) => (' ' + a + ' ').includes(' ' + b + ' ');
  const other = /\b(remix|cover|karaoke|instrumental|reaction|acapella|a capella|slowed|sped up|lesson|tutorial|medley)\b|קאבר|קריוקי|רמיקס|מחרוזת/i;
  const r = await yt.search(cleanT(title) + ' ' + artist, { type: 'video' });
  const list = (r.videos || []).map(v => ({ id: v.video_id || v.id, title: v.title?.text || String(v.title || ''), by: v.author?.name || '', secs: Number(v.duration?.seconds || 0) }))
    .filter(v => v.id && has(lnorm(v.title), base) && (has(lnorm(v.by), me) || has(lnorm(v.title), me)) && !(other.test(v.title) && !other.test(title)) && isLive(v.title) === isLive(title)
      && (!dur || !v.secs || Math.abs(v.secs - dur) <= Math.max(45, dur * 0.35)))
    .sort((a, b) => (has(lnorm(b.by), me) ? 1 : 0) - (has(lnorm(a.by), me) ? 1 : 0));       // the artist's own channel first
  for (const id of [...new Set([videoId, ...list.slice(0, 3).map(v => v.id)].filter(Boolean))]) {
    try {
      const i = await yt.getBasicInfo(id, { client: 'ANDROID_VR' }), w = wordsIn(i.basic_info?.short_description);
      if (w) { log('lyrics: found under the video ' + id); return { source: 'YouTube description', synced: null, plain: w }; }
    } catch {}
  }
  return null;
}

async function lyrics(videoId, title, artist, dur) {
  // Some lists (a singer's own page) don't name the singer. Every source but those that go by the song's id needs him.
  if (!lnorm(artist) && videoId) {
    try { artist = (await within(upNext(videoId), 6000))?.find(t => t.id === videoId)?.artists?.[0]?.name || ''; } catch { artist = ''; }
    log('lyrics: singer of ' + videoId + (artist ? ' is ' + artist : ' not known'));
  }
  const names = Object.keys(providers).filter(n => lnorm(artist) || n === 'YouTube Music' || n === 'Limusic');
  const res = (await Promise.all(names.map(n => Promise.race([providers[n](videoId, title, artist, dur).catch(() => null), new Promise(r => setTimeout(() => r(null), 9000))])))).filter(Boolean);
  if (videoId && lnorm(artist) && !res.some(x => x.synced)) {
    const under = Promise.race([descriptionLyrics(videoId, title, artist, dur).catch(e => { log('video description: ' + errText(e)); return null; }), new Promise(r => setTimeout(() => r(null), 15000))]);
    const b = await Promise.race([betterLyricsServer(videoId, title, artist, dur).catch(e => { log('better lyrics server: ' + errText(e)); return null; }), new Promise(r => setTimeout(() => r(null), 40000))]);
    if (b) res.push(b);
    const u = await under; if (u) res.push(u);
  }
  // Safety net for a kosher app: lyrics with crude words are never shown (a wrong match from any source).
  const clean = res.filter(x => !crude.test((x.synced || '') + ' ' + (x.plain || '')));
  if (clean.length < res.length) log('lyrics: dropped ' + (res.length - clean.length) + ' result(s) with crude words');
  clean.sort((a, b) => (b.synced ? 1 : 0) - (a.synced ? 1 : 0));
  return clean;
}

async function playerRequest(videoId, reloadCtx) {
  const pc = { contentPlaybackContext: { signatureTimestamp: yt.session.player?.signature_timestamp } };
  if (reloadCtx) pc.reloadPlaybackContext = reloadCtx;
  const args = { videoId, contentCheckOk: true, racyCheckOk: true, client: 'WEB', playbackContext: pc };
  const visitor = yt.session.context.client.visitorData;
  // The visitor token is the same for every song: mint it once.
  if (minter && visitor) { visitorPo ||= minter.mintAsWebsafeString(visitor).catch(e => { visitorPo = null; throw e; }); args.serviceIntegrityDimensions = { poToken: await visitorPo }; }
  const raw = await yt.actions.execute('/player', args);
  return new YT.VideoInfo([raw], yt.actions, Utils.generateRandomString(16));
}

// Downloads one song's audio (AAC) and streams it to Swift as 'chunk' messages tagged with a job id.
const jobs = new Map();
// Player responses fetched ahead of a tap (valid for a while), so playback only has to fetch audio.
const prepared = new Map();
// Same as the original app (InnerTubeX VISIONOS_0_1): with the watch page's visitor ID this client returns
// a plain, complete audio link that needs no token and has no forced wait.
const VISION_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15';
const VISION_CLIENTS = [
  { host: 'music.youtube.com', ver: '0.1', ua: VISION_UA, client: { clientName: 'VISIONOS', clientVersion: '0.1', deviceMake: 'Apple', deviceModel: 'RealityDevice14,1', osName: 'VISION_OS', osVersion: '1.3', platform: 'MOBILE' } },
  { host: 'music.youtube.com', ver: '1.02', ua: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15', client: { clientName: 'VISIONOS', clientVersion: '1.02', deviceMake: 'Apple', deviceModel: 'RealityDevice17,1', osName: 'visionOS', osVersion: '26.5.23O471' } },
  { host: 'www.youtube.com', ver: '0.1', ua: VISION_UA, client: { clientName: 'VISIONOS', clientVersion: '0.1', deviceMake: 'Apple', deviceModel: 'RealityDevice14,1', osName: 'VISION_OS', osVersion: '1.3', platform: 'MOBILE' } },
];
let visionPref = 0;
async function visionLink(videoId) {
  if (!pageVisitor) return null;
  let vis = pageVisitor; try { vis = decodeURIComponent(pageVisitor); } catch {}
  for (let n = 0; n < VISION_CLIENTS.length; n++) {
    const i = (visionPref + n) % VISION_CLIENTS.length, c = VISION_CLIENTS[i];
    try {
      const body = { videoId, context: { client: { ...c.client, hl: 'en', gl: 'US', visitorData: vis } }, contentCheckOk: true, racyCheckOk: true };
      const r = await netFetch(`https://${c.host}/youtubei/v1/player?prettyPrint=false`, { method: 'POST', body: JSON.stringify(body),
        headers: { 'Content-Type': 'application/json', 'User-Agent': c.ua, 'X-YouTube-Client-Name': '101', 'X-YouTube-Client-Version': c.ver, 'X-Goog-Visitor-Id': vis } });
      const txt = await r.text(); let j = {}; try { j = JSON.parse(txt); } catch {}
      if (j.playabilityStatus?.status !== 'OK') { log('vision ' + i + ' ' + videoId + ': ' + (j.playabilityStatus?.status || r.status) + ' ' + (j.playabilityStatus?.reason || j.error?.message || '').slice(0, 80)); continue; }
      const f = (j.streamingData?.adaptiveFormats || []).filter(x => (x.mimeType || '').startsWith('audio/mp4') && x.url).sort((a, b) => (b.bitrate || 0) - (a.bitrate || 0))[0];
      if (!f) continue;
      visionPref = i;
      return { url: f.url, length: Number(f.contentLength || 0), durationMs: Number(f.approxDurationMs || 0) };
    } catch (e) { log('vision failed: ' + errText(e)); }
  }
  return null;
}
// A music video tapped by the user: find the studio "song" version of the same track (like YouTube Music's audio toggle).
const normT = (t) => cleanT(t).toLowerCase().replace(/[^\p{L}\p{N} ]/gu, ' ').replace(/\s+/g, ' ').trim();
// A live recording is a different song: its studio version must never play in its place (and the other way round).
const isLive = (t) => /\blive\b|לייב|בהופעה|הופעה חיה/i.test(t || '');
// One singer's names in English and Hebrew (and common other spellings), so a music video credited one way finds its
// studio song credited another. Only used to pair a video with its song: the kosher filter still judges every song.
const ARTIST_NAMES = [
  ['Ishay Ribo', 'Ishai Ribo', 'ישי ריבו'], ['Avraham Fried', 'אברהם פריד'], ['Mordechai Ben David', 'MBD', 'מרדכי בן דוד'],
  ['Yaakov Shwekey', 'Yaakov Shweky', 'יעקב שוואקי'], ['Hanan Ben Ari', 'Chanan Ben Ari', 'חנן בן ארי'], ['Akiva', 'עקיבא'],
  ['Motty Steinmetz', 'Motti Steinmetz', 'מוטי שטיינמץ'], ['Benny Friedman', 'בני פרידמן'], ['Eitan Katz', 'איתן כץ'],
  ['Shlomo Carlebach', 'שלמה קרליבך'], ['Yonatan Razel', 'יונתן רזאל'], ['Shulem Lemmer', 'שלום למר'], ['Gad Elbaz', 'גד אלבז'],
  ['Lipa Schmeltzer', 'ליפא שמעלצער', 'ליפא שמלצר'], ['Itzik Dadya', 'איציק דדיה'], ['Yishai Lapidot', 'ישי לפידות'],
  ['Uri Davidi', 'אורי דוידי'], ['Mordechai Shapiro', 'מרדכי שפירא'], ['Yehuda Green', 'יהודה גרין'], ['Yossi Green', 'יוסי גרין'],
  ['Shloime Gertner', 'Shlomie Gertner', 'שלומי גרטנר'], ['Nissim Black', 'ניסים בלאק'], ['Simcha Leiner', 'שמחה ליינר'],
  ['Baruch Levine', 'ברוך לוין'], ['Dudi Kalish', 'דודי קאליש'], ['Eli Herzlich', 'אלי הרצליך'], ['Beri Weber', 'בערי וובר'],
  ['Avremi Roth', 'אברימי רוט'], ['Ari Hill', 'ארי היל'], ['Haim Israel', 'Chaim Israel', 'חיים ישראל'], ['Yoni Z', 'יוני זי'],
  ['Moshe Klein', 'משה קליין'], ['Shmueli Ungar', 'שמילי אונגר'], ['Avraham Rosenblum', 'אברהם רוזנבלום'], ['Abie Rotenberg', 'אבי רוטנברג'],
  ['Yaakov Young', 'יעקב יאנג'], ['Joey Newcomb', "ג'ואי ניוקומב"], ['Yehuda Glantz', 'יהודה גלנץ'], ['Aharon Razel', 'אהרן רזאל'],
  ['Shlomo Katz', 'שלמה כ"ץ', 'שלמה כץ'], ['Pini Einhorn', 'פיני איינהורן'], ['Meir Banai', 'מאיר בנאי'], ['Itzik Eshel', 'איציק אשל'],
];
const nameKey = (n) => (n || '').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
const NAME_GROUP = new Map(); ARTIST_NAMES.forEach((g, i) => g.forEach(n => NAME_GROUP.set(nameKey(n), i)));
// The parts of a credit: "ישי ריבו - Ishay Ribo" → both names.
const nameParts = (n) => (n || '').split(/\s+[-–|\/]\s+/).map(x => x.trim()).filter(Boolean);
const sameName = (x, y) => {
  const xs = nameParts(x).map(nameKey), ys = nameParts(y).map(nameKey);
  if (xs.some(k => k && ys.includes(k))) return true;
  const gx = new Set(xs.map(k => NAME_GROUP.get(k)).filter(g => g !== undefined));
  return ys.some(k => gx.has(NAME_GROUP.get(k)));
};
async function songVersion(videoId, title, artist, artistId) {
  const live = isLive(title);
  // YouTube's own pairing first: exact.
  try {
    const u = await yt.music.getUpNext(videoId, false);
    for (const x of u.contents || []) { const p = queuePair(x); if (p.some(t => t.id === videoId)) { const s = p.find(t => t.videoType === 'song'); if (s && isLive(s.title) === live) return s; } }
  } catch {}
  try {
    const r = await yt.music.search(cleanT(title) + ' ' + artist, { type: 'song' });
    const o = bag(); collect(r.contents || r, o);
    const want = normT(title), a = (artist || '').toLowerCase();
    // Never a piano / karaoke / relaxation copy credited to the same singer (e.g. the "Key Notes" piano albums).
    const noVoc = /\b(instrumentals?|karaoke|piano|minus one|playback|backing tracks?|music box|lullab\w*|relax\w*|sleep music|meditation|no vocals|without vocals|key notes)\b|ללא מילים|בלי מילים|כלי נגינה|פסנתר|קריוקי/i;
    const sung = (s) => !noVoc.test((s.title || '') + ' ' + ((s.album && (s.album.name || s.album)) || '')) || noVoc.test(title || '');
    // The same artist under another spelling counts too: "Ishay Ribo" is also "ישי ריבו - Ishay Ribo", and
    // "Yaakov Shwekey" is also "יעקב שוואקי" (ARTIST_NAMES).
    const sameArtist = (x) => (artistId && x.id === artistId) || sameName(x.name, artist);
    const mine = o.songs.filter(s => s.id !== videoId && s.videoType === 'song' && isLive(s.title) === live && sung(s) && (s.artists || []).some(sameArtist));
    const near = (t) => want.length >= 4 && t.length >= 4 && ((' ' + t + ' ').includes(' ' + want + ' ') || (' ' + want + ' ').includes(' ' + t + ' '));
    return mine.find(s => normT(s.title) === want) || mine.find(s => near(normT(s.title))) || null;
  } catch { return null; }
}
// A song's credits (performed / written / produced by), from YouTube Music's "View song credits" dialog.
async function credits(videoId) {
  try {
    const r = await yt.actions.execute('/browse', { browseId: 'MPTC' + videoId, client: 'YTMUSIC', parse: false });
    const secs = r.data?.onResponseReceivedActions?.[0]?.openPopupAction?.popup?.dismissableDialogRenderer?.sections || [];
    const txt = (x) => (x?.runs || []).map(r => r.text).join('');
    return secs.map(s => s.dismissableDialogContentSectionRenderer).filter(Boolean)
      .map(s => ({ title: txt(s.title), names: txt(s.subtitle).split('\n').map(x => x.trim()).filter(Boolean) }))
      .filter(s => s.title && s.names.length);
  } catch (e) { log('credits failed: ' + errText(e)); return []; }
}
// The music video of a song (the other way round from songVersion): YouTube's own song/video pairing, else a search.
async function videoVersion(songId, title, artist, artistId, dur) {
  // A music video runs about as long as its song (a little longer for an intro or outro): anything else is another
  // performance or a medley, even if YouTube pairs them.
  const fits = (v) => !dur || !v.duration || (v.duration >= dur - 15 && v.duration <= dur + Math.max(45, dur * 0.35));
  try {
    const u = await yt.music.getUpNext(songId, false);
    for (const x of u.contents || []) { const p = queuePair(x); if (p.some(t => t.id === songId)) { const v = p.find(t => t.id !== songId && t.videoType === 'video'); if (v && fits(v)) return { track: v, paired: true }; if (v) log('video for ' + songId + ': paired ' + v.id + ' is ' + v.duration + 's, song ' + dur + 's: skipped'); } }
  } catch {}
  try {
    const r = await yt.music.search(cleanT(title) + ' ' + artist, { type: 'video' });
    const o = bag(); collect(r.contents || r, o);
    const a = (artist || '').toLowerCase();
    // Video titles look like "Vurka - Avrum Mordche Schwartz | ווארקא …" and the channel's name can differ from the artist's.
    const flat = (t) => (t || '').toLowerCase().replace(/[^\p{L}\p{N} ]/gu, ' ').replace(/\s+/g, ' ').trim();
    const base = flat((title || '').replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '').replace(/\s+-\s+.*$/, ''));
    const first = a.split(/\s+/)[0] || '';
    const other = /\b(remix|cover|karaoke|instrumental|reaction|live|acapella|a capella|slowed|sped up|lesson|tutorial)\b|רמיקס|קאבר|קריוקי|לייב|הופעה/;
    if (base.length < 3) return null;
    const hit = o.songs.find(v => {
      if (v.id === songId || v.videoType !== 'video' || !fits(v)) return false;
      const vt = flat(v.title);
      if (!(' ' + vt + ' ').includes(' ' + base + ' ')) return false;
      if (other.test(vt) && !other.test(flat(title))) return false;
      return (v.artists || []).some(x => (artistId && x.id === artistId) || flat(x.name) === flat(a) || (first.length >= 3 && flat(x.name).split(' ')[0] === first))
        || (a.length >= 3 && vt.includes(flat(a)));
    });
    // Found by its title, not paired by YouTube: the app asks the kosher filter about whoever uploaded it.
    return hit ? { track: hit, paired: false } : null;
  } catch { return null; }
}
// A song released as a single that is also on a full album (YouTube sometimes only has the album's copy as a video):
// that album, so the song shows the album's cover like Spotify does. null if there's none.
async function fullAlbum(songId, title, artist, artistId) {
  const flat = (t) => (t || '').toLowerCase().replace(/[^\p{L}\p{N} ]/gu, ' ').replace(/\s+/g, ' ').trim();
  const strip = (t) => flat((t || '').replace(/\s*[\(\[][^\)\]]*[\)\]]/g, '').replace(/\s+-\s+.*$/, ''));
  const base = strip(title), a = flat(artist);
  if (base.length < 3) return null;
  // A live album isn't the album of the studio song (its cover showed up on "אמן על הילדים"), nor the other way round.
  const live = isLive(title);
  try {
    const r = await yt.music.search(cleanT(title) + ' ' + artist, { type: 'album' });
    const o = bag(); collect(r.contents || r, o);
    const cands = o.albums.filter(al => !/single/i.test(al.kind || '') && strip(al.title) !== base && isLive(al.title) === live &&
      (al.artists || []).some(x => (artistId && x.id === artistId) || flat(x.name) === a)).slice(0, 3);
    for (const al of cands) {
      const page = await album(al.id);
      if ((page.songs || []).some(s => strip(s.title) === base && isLive(s.title) === live)) return { id: al.id, name: page.title || al.title, thumb: page.thumb || al.thumb };
    }
  } catch (e) { log('fullAlbum failed: ' + errText(e)); }
  return null;
}
// A music video to watch: YouTube's own streaming link (picture and sound together, quality adapts to the connection).
async function videoLink(videoId) {
  for (let i = 0; i < 60 && !pageVisitor; i++) await new Promise(r => setTimeout(r, 250));
  let vis = pageVisitor || ''; try { vis = decodeURIComponent(vis); } catch {}
  for (const c of VISION_CLIENTS) {
    try {
      const r = await netFetch(`https://${c.host}/youtubei/v1/player?prettyPrint=false`, { method: 'POST',
        body: JSON.stringify({ videoId, context: { client: { ...c.client, hl: 'en', gl: 'US', visitorData: vis } }, contentCheckOk: true, racyCheckOk: true }),
        headers: { 'Content-Type': 'application/json', 'User-Agent': c.ua, 'X-YouTube-Client-Name': '101', 'X-YouTube-Client-Version': c.ver, 'X-Goog-Visitor-Id': vis } });
      const j = await r.json();
      if (j.playabilityStatus?.status === 'OK' && j.streamingData?.hlsManifestUrl) return { url: j.streamingData.hlsManifestUrl, duration: Number(j.videoDetails?.lengthSeconds || 0) };
      log('video ' + videoId + ': ' + (j.playabilityStatus?.status || r.status) + ' ' + (j.playabilityStatus?.reason || 'no stream').slice(0, 80));
    } catch (e) { log('video link failed: ' + errText(e)); }
  }
  return null;
}
// The exact length of a video/song in seconds (from YouTube's own details), 0 if unknown.
async function trueLength(videoId) {
  for (const client of ['WEB_REMIX', 'ANDROID_VR', 'WEB']) {
    try { const i = await yt.getBasicInfo(videoId, { client }); const d = Number(i.basic_info?.duration || 0); if (d > 0) return d; } catch {}
  }
  return 0;
}
async function previewLink(videoId) {
  try {
    const info = await yt.getBasicInfo(videoId, { client: 'ANDROID_VR' });
    const f = (info.streaming_data?.adaptive_formats || []).filter(x => (x.mime_type || '').startsWith('audio/mp4')).sort((a, b) => (b.bitrate || 0) - (a.bitrate || 0))[0];
    return f?.url ? { url: f.url, length: Number(f.content_length || 0), durationMs: Number(f.approx_duration_ms || 0) } : null;
  } catch (e) { log('preview link failed: ' + errText(e)); return null; }
}
async function prepare(ids) {
  for (let i = 0; i < 60 && !minter; i++) await new Promise(r => setTimeout(r, 250));
  for (const id of ids.slice(0, 6)) {
    const p = prepared.get(id);
    if (p && Date.now() - p.at < 30 * 60 * 1000) continue;
    const entry = { at: Date.now(), info: playerRequest(id), token: minter.mint(id).catch(() => null), vision: visionLink(id) };
    entry.info.catch(() => prepared.delete(id));
    prepared.set(id, entry);
    await entry.info.catch(() => {});
  }
  if (prepared.size > 60) [...prepared.keys()].slice(0, prepared.size - 60).forEach(k => prepared.delete(k));
  return true;
}
async function fetchAudio(job, videoId, sabrOnly) {
  for (let i = 0; i < 60 && !minter; i++) await new Promise(r => setTimeout(r, 250));
  const tA = Date.now(); const pre = prepared.get(videoId); prepared.delete(videoId);
  if (!sabrOnly) {
    const v = await ((pre && Date.now() - pre.at < 4 * 3600 * 1000 && pre.vision) || visionLink(videoId));
    if (v && v.length > 0) { log('timing ' + videoId + ': vision link ' + (Date.now() - tA) + 'ms' + (pre ? ' (prepared)' : '')); post('direct', { job, videoId, ...v }); return; }
  }
  // Mint the stream token while the player request is in flight.
  const tokenP = (pre?.token) || (minter ? minter.mint(videoId).catch(() => null) : Promise.resolve(null));
  const info = (pre && Date.now() - pre.at < 30 * 60 * 1000 ? await pre.info.catch(() => null) : null) || await playerRequest(videoId);
  if (info.playability_status?.status !== 'OK') throw new Error('not playable: ' + info.playability_status?.reason);
  const sd = info.streaming_data;
  const url = await yt.session.player.decipher(sd.server_abr_streaming_url);
  log('timing ' + videoId + ': player info ' + (Date.now() - tA) + 'ms' + (pre ? ' (prepared)' : ''));
  const ustreamer = info.player_config?.media_common_config?.media_ustreamer_request_config?.video_playback_ustreamer_config;
  const cold = createColdStartToken(videoId);
  const urlb64 = (t) => unb64(t.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((t.length + 3) % 4));
  // Have the token ready for the very first request; without it YouTube answers "attestation pending" and makes us wait ~5 s.
  let token = await tokenP, tokenLogged = 0;
  log('timing ' + videoId + ': token ready ' + (Date.now() - tA) + 'ms');
  const u8b64 = (u) => { let b = ''; for (let i = 0; i < u.length; i++) b += String.fromCharCode(u[i]); return btoa(b); };
  const stream = new SabrStream({
    poToken: token ? u8b64(token) : undefined,
    videoId, formats: sd.adaptive_formats.map(buildSabrFormat), serverAbrStreamingUrl: url, videoPlaybackUstreamerConfig: ustreamer,
    clientInfo: { clientName: parseInt(Constants.CLIENT_NAME_IDS[yt.session.context.client.clientName]), clientVersion: yt.session.context.client.clientVersion },
    fetchFunction: netFetch,
    callbacks: {
      onMintPoToken: async () => { if (!token) token = await tokenP; if (!token && minter) token = await minter.mint(videoId); if (!tokenLogged) { tokenLogged = 1; log('timing ' + videoId + ': token ' + (Date.now() - tA) + 'ms'); } return token || urlb64(cold); },
      onReloadPlayerResponse: async (ctx) => {
        const r = await playerRequest(videoId, ctx);
        return { serverAbrStreamingUrl: await yt.session.player.decipher(r.streaming_data.server_abr_streaming_url),
                 videoPlaybackUstreamerConfig: r.player_config.media_common_config.media_ustreamer_request_config.video_playback_ustreamer_config };
      }
    }
  });
  jobs.set(job, stream);
  const { audioStream, selectedFormats } = stream.start({ enabledTrackTypes: EnabledTrackTypes.AUDIO_ONLY, audioPreferences: { container: 'mp4' } });
  post('start', { job, videoId, length: Number(selectedFormats.audioFormat.contentLength || 0), durationMs: Number(selectedFormats.audioFormat.approxDurationMs || 0) || Number(info.basic_info?.duration || 0) * 1000 });
  const reader = audioStream.getReader(); let got = 0;
  for (;;) { const { done, value } = await reader.read(); if (done) break; if (!got) log('timing ' + videoId + ': first audio ' + (Date.now() - tA) + 'ms'); got += value.length; post('chunk', { job, data: b64(value) }); }
  jobs.delete(job);
  post('done', { job, bytes: got });
}
async function cancel(job) { const s = jobs.get(job); jobs.delete(job); if (s) try { await s.abort(); } catch {} }

const errText2 = errText;
window.shir = {
  init: (...a) => init(...a).catch(e => post('error', { text: errText2(e) })),
  ready: () => !!yt,
  search, suggest, artist, album, releaseDate, upNext, prepare, lyrics, songVersion, videoVersion, credits, fullAlbum, lyricsOptions, lyricsOption, videoLink, trueLength, songAlbum, artistMore,
  fetchAudio: (job, id, sabrOnly) => fetchAudio(job, id, sabrOnly).catch(e => { jobs.delete(job); post('failed', { job, text: errText2(e) }); }),
  cancel
};
post('loaded', {});
