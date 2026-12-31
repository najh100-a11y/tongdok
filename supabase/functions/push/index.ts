// push: 새 나눔과 질문 알림(웹 푸시, 무료 표준 방식)
//
// - GET              : 앱이 구독할 때 쓰는 공개 서버 키(applicationServerKey)를 돌려준다.
// - POST {post_id}   : 나눔이나 질문이 올라오면 DB 트리거(pg_net)가 부른다. 글 번호만 받고, 갓 올라온 글인지와
//                      이미 보냈는지, 누구에게 보낼지는 DB 함수(push_post_targets)가 다시 확인한다.
//                      알림을 켠 교인 가운데 그 종류를 받기로 한 기기에만 보내고, 글쓴이 자신은 뺀다.
// - POST {notice_id} : 교회가 시각을 정해 둔 알림. 때가 됐는지, 이미 보냈는지는 DB 함수(push_notice_targets)가 확인한다.
// - POST {test:true} : 로그인한 교인이 자기 기기로 시험 알림을 보낸다(Authorization 헤더 필요).
//
// 서버 키(VAPID)는 처음 쓸 때 이 함수가 만들어 private 스키마에 한 번만 저장한다.
// 구독 주소와 키는 로그에 남기지 않는다.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import * as webpush from "jsr:@negrel/webpush@0.5.0";

const SITE = "https://najh100-a11y.github.io/tongdok/";
const ALG = { name: "ECDSA", namedCurve: "P-256" };

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "apikey, authorization, content-type, x-client-info",
  "Access-Control-Max-Age": "86400",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

function serviceKey(): string {
  const k = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (k) return k;
  try {
    const all = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    return all.default ?? Object.values(all)[0] ?? "";
  } catch {
    return "";
  }
}

const db = createClient(Deno.env.get("SUPABASE_URL")!, serviceKey(), {
  auth: { persistSession: false, autoRefreshToken: false },
});

function b64url(buf: ArrayBuffer): string {
  let s = "";
  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

type Server = { app: webpush.ApplicationServer; publicKey: string };
let serverP: Promise<Server> | null = null;

async function loadServer(): Promise<Server> {
  const got = await db.rpc("push_keys_get");
  if (got.error) throw new Error("keys_get");
  let keys = got.data;
  if (!keys) {
    const pair = await crypto.subtle.generateKey(ALG, true, ["sign", "verify"]) as CryptoKeyPair;
    const pub = await crypto.subtle.exportKey("jwk", pair.publicKey);
    const priv = await crypto.subtle.exportKey("jwk", pair.privateKey);
    const init = await db.rpc("push_keys_init", { p_keys: { publicKey: pub, privateKey: priv } });
    if (init.error || !init.data) throw new Error("keys_init");
    keys = init.data;
  }
  const publicKey = await crypto.subtle.importKey("jwk", keys.publicKey, ALG, true, ["verify"]);
  const privateKey = await crypto.subtle.importKey("jwk", keys.privateKey, ALG, true, ["sign"]);
  const raw = await crypto.subtle.exportKey("raw", publicKey);
  const app = await webpush.ApplicationServer.new({ contactInformation: SITE, vapidKeys: { publicKey, privateKey } });
  return { app, publicKey: b64url(raw) };
}

function server(): Promise<Server> {
  if (!serverP) serverP = loadServer().catch((e) => { serverP = null; throw e; });
  return serverP;
}

type Sub = { endpoint: string; keys: { p256dh: string; auth: string } };
type Payload = { title: string; body: string; url: string; tag: string };

async function send(subs: Sub[], payload: Payload, ttl = 86400) {
  const { app } = await server();
  let sent = 0, gone = 0, failed = 0;
  await Promise.all(subs.map(async (s) => {
    try {
      await app.subscribe(s).pushTextMessage(JSON.stringify(payload), { ttl });
      sent++;
    } catch (e) {
      if (e instanceof webpush.PushMessageError && e.isGone()) {
        gone++;
        await db.rpc("push_drop_sub", { p_endpoint: s.endpoint });
      } else {
        failed++;
        console.error("push failed:", e instanceof webpush.PushMessageError ? e.response.status : String(e).slice(0, 160));
      }
    }
  }));
  return { sent, gone, failed };
}

// 글에 붙은 구절 위치(LUK.15.20-22)를 '누가복음 15:20~22'로 보여 준다.
const BOOK: Record<string, string> = {"GEN": "창세기", "EXO": "출애굽기", "LEV": "레위기", "NUM": "민수기", "DEU": "신명기", "JOS": "여호수아", "JDG": "사사기", "RUT": "룻기", "1SA": "사무엘상", "2SA": "사무엘하", "1KI": "열왕기상", "2KI": "열왕기하", "1CH": "역대상", "2CH": "역대하", "EZR": "에스라", "NEH": "느헤미야", "EST": "에스더", "JOB": "욥기", "PSA": "시편", "PRO": "잠언", "ECC": "전도서", "SNG": "아가", "ISA": "이사야", "JER": "예레미야", "LAM": "예레미야애가", "EZK": "에스겔", "DAN": "다니엘", "HOS": "호세아", "JOL": "요엘", "AMO": "아모스", "OBA": "오바댜", "JON": "요나", "MIC": "미가", "NAM": "나훔", "HAB": "하박국", "ZEP": "스바냐", "HAG": "학개", "ZEC": "스가랴", "MAL": "말라기", "MAT": "마태복음", "MRK": "마가복음", "LUK": "누가복음", "JHN": "요한복음", "ACT": "사도행전", "ROM": "로마서", "1CO": "고린도전서", "2CO": "고린도후서", "GAL": "갈라디아서", "EPH": "에베소서", "PHP": "빌립보서", "COL": "골로새서", "1TH": "데살로니가전서", "2TH": "데살로니가후서", "1TI": "디모데전서", "2TI": "디모데후서", "TIT": "디도서", "PHM": "빌레몬서", "HEB": "히브리서", "JAS": "야고보서", "1PE": "베드로전서", "2PE": "베드로후서", "1JN": "요한일서", "2JN": "요한이서", "3JN": "요한삼서", "JUD": "유다서", "REV": "요한계시록"};

function verseLabel(v: string | null): string {
  const m = /^([1-3A-Z][A-Z0-9]{2})\.(\d+)\.(\d+)(?:-(\d+))?$/.exec(v ?? "");
  if (!m || !BOOK[m[1]]) return "";
  return `${BOOK[m[1]]} ${m[2]}:${m[3]}${m[4] ? "~" + m[4] : ""}`;
}

function dayLabel(day: string): string {
  const [, m, d] = day.split("-");
  return `${Number(m)}월 ${Number(d)}일`;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  try {
    if (req.method === "GET") {
      const { publicKey } = await server();
      return json({ publicKey });
    }
    if (req.method !== "POST") return json({ error: "method" }, 405);
    const input = await req.json().catch(() => ({}));

    if (input && input.test === true) {
      const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const u = token ? await db.auth.getUser(token) : null;
      const uid = u && !u.error ? u.data.user?.id : null;
      if (!uid) return json({ ok: false, error: "auth" }, 401);
      const r = await db.rpc("push_subs_of_member", { p_user: uid });
      if (r.error) return json({ ok: false, error: "db" }, 500);
      const subs = (r.data ?? []) as Sub[];
      if (!subs.length) return json({ ok: false, error: "no_subs" });
      const res = await send(subs, {
        title: "알림 시험",
        body: "이 기기로 새 나눔과 질문 알림이 옵니다.",
        url: "./",
        tag: "tongdok-test",
      });
      return json({ ok: res.sent > 0, ...res });
    }

    if (input && input.notice_id !== undefined) {
      const id = Number(input.notice_id);
      if (!Number.isInteger(id) || id <= 0) return json({ ok: false, error: "input" }, 400);
      const r = await db.rpc("push_notice_targets", { p_notice: id });
      if (r.error) return json({ ok: false, error: "db" }, 500);
      if (!r.data) return json({ ok: true, skipped: true });
      const { notice, subs } = r.data as { notice: { id: number; title: string; body: string; url: string }; subs: Sub[] };
      if (!subs.length) return json({ ok: true, sent: 0 });
      // 휴대폰이 꺼져 있으면 12시간까지만 기다린다. 다음 날 뒤늦게 뜨지 않게 한다.
      const res = await send(subs, { title: notice.title, body: notice.body, url: notice.url, tag: `n-${notice.id}` }, 43200);
      return json({ ok: true, ...res });
    }

    const postId = Number(input?.post_id);
    if (!Number.isInteger(postId) || postId <= 0) return json({ ok: false, error: "input" }, 400);
    const r = await db.rpc("push_post_targets", { p_post: postId });
    if (r.error) return json({ ok: false, error: "db" }, 500);
    if (!r.data) return json({ ok: true, skipped: true });
    const { post, subs } = r.data as {
      post: { id: number; day: string; kind: string; body: string; verse: string | null; name: string };
      subs: Sub[];
    };
    if (!subs.length) return json({ ok: true, sent: 0 });
    const text = post.body.replace(/\s+/g, " ").trim();
    const short = text.length > 80 ? text.slice(0, 80) + "…" : text;
    const where = verseLabel(post.verse) || `${dayLabel(post.day)} 본문`;
    const res = await send(subs, {
      title: post.kind === "share" ? `${post.name} 님의 나눔` : `${post.name} 님의 질문`,
      body: `${where} · ${short}`,
      url: `./?q=${post.id}#d-${post.day.slice(5, 7)}${post.day.slice(8, 10)}`,
      tag: `p-${post.id}`,
    });
    return json({ ok: true, ...res });
  } catch (e) {
    console.error("push error:", String(e).slice(0, 200));
    return json({ ok: false, error: "server" }, 500);
  }
});
