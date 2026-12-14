#!/usr/bin/env node
// GameAlgo 远程兑换码与调试权限（身份 + 状态双重核验）管理工具，不进游戏包。
// 本机明文台账（含 note 备注）存在 .gamealgo/redeem-ledger.json（.gamealgo/.gitignore 已全忽略）；
// 发布时自动剥离 note 并把私发码转为 SHA-256 哈希，生成 .gamealgo/redeem.json 推上 GameAlgo 服务器。
"use strict";

const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { spawnSync } = require("child_process");

const ROOT = process.cwd();
const GA_DIR = path.join(ROOT, ".gamealgo");
const LEDGER_PATH = path.join(GA_DIR, "redeem-ledger.json");
const OUT_PATH = path.join(GA_DIR, "redeem.json");
const REMOTE_NAME = "redeem.json";
const MAX_BYTES = 512000;
const ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789";

function die(msg) {
 console.error("[redeem] " + msg);
 process.exit(1);
}

function nowIso8() {
 const d = new Date(Date.now() + 8 * 3600 * 1000);
 return d.toISOString().replace(/\.\d{3}Z$/, "+08:00");
}

function sha256(str) {
 return crypto.createHash("sha256").update(str, "utf8").digest("hex");
}

function genCode(len = 13) {
 let out = "";
 for (let i = 0; i < len; i++) out += ALPHABET[crypto.randomInt(ALPHABET.length)];
 return out;
}

function normalizeCode(c) {
 return String(c || "").replace(/\s+/g, "").toLowerCase();
}

function normalizeUid(u) {
 return String(u || "").trim();
}

function parseUids(v) {
 if (v == null || v === "" || v === "none" || v === "-") return null;
 const list = String(v).split(/[,，\s]+/).map(normalizeUid).filter(Boolean);
 const uniq = [...new Set(list)];
 if (uniq.length === 0) return null;
 return uniq.length === 1 ? uniq[0] : uniq;
}

function parseExpire(v) {
 if (v == null || v === "" || v === "none" || v === "-" || v === "forever") return null;
 const s = String(v).trim();
 if (!/^\d{4}-\d{2}-\d{2}([T\s]\d{2}:\d{2}:\d{2})?$/.test(s)) {
  die("过期时间格式应为 YYYY-MM-DD 或 YYYY-MM-DD HH:MM:SS（长期传 none 或省略）：" + s);
 }
 return s;
}

function parseFlagsSpec(v, base = { panel: true }) {
 if (v == null || v === "") return base;
 const out = { ...(base || {}) };
 for (const part of String(v).split(/[,，\s]+/).map(s => s.trim()).filter(Boolean)) {
  const m = part.match(/^([a-zA-Z0-9_]+)\s*[:=]\s*(true|false|1|0|on|off)$/i);
  if (!m) die("flags 格式不对：" + part + "（示例：panel=true,skipAds=false）");
  out[m[1]] = /^(true|1|on)$/i.test(m[2]);
 }
 return out;
}

// 解析 "神火种:10,深渊星铁:5" 或 "神火种:-2"（支持可选品质 :q6）
function parseItems(str) {
 if (!str) die("缺少 --items，例如 --items \"钻石:100,强化石:5\" 或 \"神火种:-2\"");
 const parts = String(str).split(/[,，、;；]+/).map(s => s.trim()).filter(Boolean);
 const items = [];
 for (const p of parts) {
  const m = p.match(/^(.+?)\s*[:：=×xX*]\s*(-?\d+)(?:\s*[:：]\s*q?(\d+))?$/);
  if (!m) die("奖品项格式不对：" + p + "（示例：神火种:10 或 神火种:-2）");
  const name = m[1].trim();
  const number = parseInt(m[2], 10);
  if (!name || !Number.isFinite(number) || number === 0) die("奖品名不能为空且数量不能为 0：" + p);
  const it = { name, number };
  if (m[3]) it.q = parseInt(m[3], 10);
  items.push(it);
 }
 if (items.length === 0) die("至少需要一个奖品项");
 return items;
}

function formatItems(items) {
 return (items || []).map(it => {
  const n = it.number >= 0 ? "×" + it.number : String(it.number);
  return it.name + " " + n + (it.q ? "(Q" + it.q + ")" : "");
 }).join("、");
}

function loadLedger() {
 if (!fs.existsSync(LEDGER_PATH)) {
  return {
   version: 1,
   fileName: REMOTE_NAME,
   salt: "sumeru-redeem-v1:",
   redeem: { enabled: true },
   debug: { enabled: true, users: {} },
   entries: [],
  };
 }
 const data = JSON.parse(fs.readFileSync(LEDGER_PATH, "utf8"));
 data.version = data.version || 1;
 data.fileName = data.fileName || REMOTE_NAME;
 data.salt = typeof data.salt === "string" ? data.salt : "sumeru-redeem-v1:";
 data.redeem = data.redeem && typeof data.redeem === "object" ? data.redeem : { enabled: true };
 if (typeof data.redeem.enabled !== "boolean") data.redeem.enabled = true;
 data.debug = data.debug && typeof data.debug === "object" ? data.debug : { enabled: true, users: {} };
 if (typeof data.debug.enabled !== "boolean") data.debug.enabled = true;
 if (!data.debug.users || typeof data.debug.users !== "object") data.debug.users = {};
 // 兼容旧版扁平 admins / disabledAdmins 自动迁移进 debug.users
 if (Array.isArray(data.admins)) {
  for (const raw of data.admins) {
   const uid = normalizeUid(raw);
   if (uid && !data.debug.users[uid]) data.debug.users[uid] = { enabled: true, flags: { panel: true }, note: "" };
  }
  delete data.admins;
 }
 if (Array.isArray(data.disabledAdmins)) {
  for (const raw of data.disabledAdmins) {
   const uid = normalizeUid(raw);
   if (uid) data.debug.users[uid] = { ...(data.debug.users[uid] || { flags: { panel: true }, note: "" }), enabled: false };
  }
  delete data.disabledAdmins;
 }
 data.entries = Array.isArray(data.entries) ? data.entries : [];
 return data;
}

function saveLedger(ledger) {
 fs.mkdirSync(GA_DIR, { recursive: true });
 fs.writeFileSync(LEDGER_PATH, JSON.stringify(ledger, null, 2) + "\n", "utf8");
}

// 构造发布到 GameAlgo 的线上 JSON：剥离所有 note，私发码仅写 SHA-256 哈希。
function buildRemote(ledger) {
 const users = {};
 for (const [rawUid, rule] of Object.entries(ledger.debug.users || {})) {
  const uid = normalizeUid(rawUid);
  if (!uid || !rule) continue;
  const pub = { enabled: rule.enabled !== false };
  if (rule.flags && Object.keys(rule.flags).length > 0) pub.flags = rule.flags;
  if (rule.expire) pub.expire = rule.expire;
  users[uid] = pub;
 }
 const out = {
  version: ledger.version || 1,
  salt: ledger.salt || "sumeru-redeem-v1:",
  redeem: { enabled: ledger.redeem.enabled !== false },
  debug: { enabled: ledger.debug.enabled !== false, users },
  codes: {},
  hashes: {},
 };
 for (const e of ledger.entries || []) {
  const code = normalizeCode(e.code);
  if (!code) continue;
  const payload = { id: e.id || code, items: e.items };
  if (e.expire) payload.expire = e.expire;
  if (e.uid) payload.uid = e.uid;
  if (e.disabled) payload.enabled = false;
  if (e.kind === "private") {
   out.hashes[sha256(out.salt + code)] = payload;
  } else {
   out.codes[code] = payload;
  }
 }
 return out;
}

function runGameAlgo(args) {
 const res = process.platform === "win32"
  ? spawnSync("cmd.exe", ["/c", "gamealgo.cmd", ...args], { cwd: ROOT, encoding: "utf8" })
  : spawnSync("gamealgo", args, { cwd: ROOT, encoding: "utf8" });
 if (res.error) die("执行 gamealgo 失败：" + res.error.message);
 if (res.status !== 0) {
  die("gamealgo " + args.join(" ") + " 失败（退出码 " + res.status + "）：\n" + (res.stderr || res.stdout || "").trim());
 }
 return (res.stdout || "").trim();
}

function publishLedger(ledger) {
 const remote = buildRemote(ledger);
 const jsonText = JSON.stringify(remote, null, 2) + "\n";
 const bytes = Buffer.byteLength(jsonText, "utf8");
 if (bytes > MAX_BYTES) die("redeem.json 体积 " + bytes + " 字节超过上限 " + MAX_BYTES + " 字节");
 fs.mkdirSync(GA_DIR, { recursive: true });
 fs.writeFileSync(OUT_PATH, jsonText, "utf8");
 const pubOut = runGameAlgo(["config", "publish", OUT_PATH, "--name", ledger.fileName || REMOTE_NAME, "--json"]);
 const listOut = runGameAlgo(["config", "list", "--json"]);
 const userList = Object.values(remote.debug.users);
 const userOn = userList.filter(u => u.enabled !== false).length;
 console.log(`[redeem] 已发布 ${ledger.fileName || REMOTE_NAME}（${bytes} 字节，兑换总闸:${remote.redeem.enabled ? "开" : "关"}，调试总闸:${remote.debug.enabled ? "开" : "关"}，公开码 ${Object.keys(remote.codes).length}，私发哈希码 ${Object.keys(remote.hashes).length}，调试账号 ${userOn}/${userList.length}）`);
 if (pubOut) console.log(pubOut);
 try {
  const parsed = JSON.parse(listOut);
  const hit = (parsed.files || []).find(f => f.name === (ledger.fileName || REMOTE_NAME));
  if (hit) console.log("[redeem] 服务端回读确认：name=" + hit.name + " version=" + (hit.version || hit.versionId || "ok"));
 } catch (_) { /* ignore non-json */ }
}

function parseFlags(argv) {
 const pos = [];
 const flags = {};
 for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a.startsWith("--")) {
   const eq = a.indexOf("=");
   if (eq > 0) {
    flags[a.slice(2, eq)] = a.slice(eq + 1);
   } else if (i + 1 < argv.length && !argv[i + 1].startsWith("--")) {
    flags[a.slice(2)] = argv[++i];
   } else {
    flags[a.slice(2)] = true;
   }
  } else {
   pos.push(a);
  }
 }
 return { pos, flags };
}

function findEntry(ledger, target) {
 const q = normalizeCode(target);
 const raw = String(target || "").trim();
 return ledger.entries.find(e => e.id === raw || normalizeCode(e.id) === q || normalizeCode(e.code) === q);
}

function showAdmins(ledger) {
 console.log("\n=== 调试权限（身份 + 状态双重核验） ===");
 console.log("  全局总闸 debug.enabled: " + (ledger.debug.enabled ? "[开]" : "[关]（全服熔断）"));
 const keys = Object.keys(ledger.debug.users || {});
 if (keys.length === 0) {
  console.log("  （无远程调试账号）");
  return;
 }
 for (const uid of keys) {
  const u = ledger.debug.users[uid];
  const st = u.enabled !== false ? "[开]" : "[关]";
  const fl = u.flags ? " flags:" + Object.entries(u.flags).map(([k, v]) => `${k}=${v}`).join(",") : "";
  const exp = u.expire ? " 截止:" + u.expire : "";
  const note = u.note ? " 备注:" + u.note : "";
  console.log(`  ${st} ${uid}${fl}${exp}${note}`);
 }
}

function printHelp() {
 console.log(`用法：node dev/sumeru/gamealgo/redeem.js <命令> [选项]

命令：
  add       新增公开码（--code）或私发哈希码（--private [--count N]）
            选项：--items "神火种:10,深渊星铁:5"（支持负数如 "神火种:-2"）
                  --expire YYYY-MM-DD（不填为长期码）  --uid 123456[,789]（限定账号）
                  --id 自定义活动ID  --note "仅本机台账可见"  --publish（立即推线上）
  edit      修改已有码（<码或id> --items / --expire <日期|none> / --uid <id|none> / --note / --publish）
  disable   停用码（<码或id> [--publish]）
  enable    恢复码（<码或id> [--publish]）
  del       删除码（<码或id> [--publish]）
  global    远程兑换总闸：global on|off [--publish]
  admin     调试权限（身份 + 状态双重核验）：
            admin global on|off [--publish]
            admin add <uid> [--on|--off] [--expire YYYY-MM-DD] [--flags panel=true] [--note "..."] [--publish]
            admin on|off <uid> [--publish]    （保留身份记录，仅切换开关）
            admin del <uid> [--publish]
            admin list
  list      列出台账里的长期码、短期码、私发码、总闸与调试账号
  publish   剥离 note、生成哈希版 .gamealgo/redeem.json 并推上 GameAlgo
  pull      拉取 GameAlgo 当前线上 redeem.json`);
}

function main() {
 const args = process.argv.slice(2);
 const cmd = args[0];
 if (!cmd || cmd === "-h" || cmd === "--help" || cmd === "help") return printHelp();

 const { pos, flags } = parseFlags(args.slice(1));
 const ledger = loadLedger();

 if (cmd === "list") {
  console.log("=== 远程兑换总闸 redeem.enabled: " + (ledger.redeem.enabled ? "[开]" : "[关]") + " ===");
  const pubLong = [], pubShort = [], priv = [];
  for (const e of ledger.entries) {
   if (e.kind === "private") priv.push(e);
   else if (e.expire) pubShort.push(e);
   else pubLong.push(e);
  }
  const show = (title, list) => {
   console.log("\n=== " + title + "（" + list.length + "） ===");
   if (list.length === 0) console.log("  （无）");
   for (const e of list) {
    const st = e.disabled ? "[停用]" : "[生效]";
    const exp = e.expire ? " 截止:" + e.expire : " 长期";
    const uid = e.uid ? " 限号:" + (Array.isArray(e.uid) ? e.uid.join(",") : e.uid) : "";
    const note = e.note ? " 备注:" + e.note : "";
    console.log(`  ${st} ${e.code} (id=${e.id}) → ${formatItems(e.items)}${exp}${uid}${note}`);
   }
  };
  show("公开长期码", pubLong);
  show("公开短期码", pubShort);
  show("私发哈希码（线上仅存 SHA-256）", priv);
  showAdmins(ledger);
  return;
 }

 if (cmd === "global") {
  const mode = pos[0];
  if (mode !== "on" && mode !== "off") die("用法：global on|off [--publish]");
  ledger.redeem.enabled = mode === "on";
  saveLedger(ledger);
  console.log("[redeem] 远程兑换总闸已设为：" + (ledger.redeem.enabled ? "开" : "关"));
  if (flags.publish) publishLedger(ledger);
  return;
 }

 if (cmd === "add") {
  const isPrivate = flags.private === true || (!flags.code && flags.count);
  const items = parseItems(flags.items);
  const expire = parseExpire(flags.expire);
  const uid = parseUids(flags.uid);
  const note = typeof flags.note === "string" ? flags.note : "";
  const count = isPrivate ? Math.max(1, parseInt(flags.count || "1", 10) || 1) : 1;
  const created = [];
  for (let i = 0; i < count; i++) {
   const code = isPrivate ? (flags.code && count === 1 ? normalizeCode(flags.code) : genCode(13)) : normalizeCode(flags.code);
   if (!code) die("公开码必须传 --code，私发码传 --private");
   if (ledger.entries.some(e => normalizeCode(e.code) === code)) die("兑换码已存在：" + code);
   const baseId = typeof flags.id === "string" && flags.id ? flags.id : (isPrivate ? "priv_" + nowIso8().slice(0, 10).replace(/-/g, "") + "_" + code.slice(0, 5) : code);
   const id = count > 1 ? baseId + "_" + (i + 1) : baseId;
   const entry = { id, kind: isPrivate ? "private" : "public", code, items, expire, uid, disabled: false, note, createdAt: nowIso8() };
   ledger.entries.push(entry);
   created.push(entry);
  }
  saveLedger(ledger);
  console.log("[redeem] 新增 " + created.length + " 条" + (isPrivate ? "私发哈希码" : "公开码") + "：");
  for (const e of created) {
   console.log(`  ${e.code}  (id=${e.id}) → ${formatItems(e.items)}${e.expire ? "  截止:" + e.expire : "  长期"}${e.uid ? "  限号:" + (Array.isArray(e.uid) ? e.uid.join(",") : e.uid) : ""}`);
  }
  if (flags.publish) publishLedger(ledger);
  else console.log("[redeem] 尚未推送线上，确认后执行：node dev/sumeru/gamealgo/redeem.js publish");
  return;
 }

 if (cmd === "edit") {
  const target = pos[0];
  if (!target) die("用法：edit <码或id> [--items ...] [--expire <日期|none>] [--uid <id|none>] [--note ...]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  if (flags.items) e.items = parseItems(flags.items);
  if (flags.expire !== undefined) e.expire = parseExpire(flags.expire);
  if (flags.uid !== undefined) e.uid = parseUids(flags.uid);
  if (typeof flags.note === "string") e.note = flags.note;
  saveLedger(ledger);
  console.log(`[redeem] 已修改 ${e.code} (id=${e.id}) → ${formatItems(e.items)}${e.expire ? " 截止:" + e.expire : " 长期"}`);
  if (flags.publish) publishLedger(ledger);
  return;
 }

 if (cmd === "disable" || cmd === "enable") {
  const target = pos[0];
  if (!target) die("用法：" + cmd + " <码或id> [--publish]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  e.disabled = cmd === "disable";
  saveLedger(ledger);
  console.log(`[redeem] 已${e.disabled ? "停用" : "启用"} ${e.code} (id=${e.id})`);
  if (flags.publish) publishLedger(ledger);
  return;
 }

 if (cmd === "del" || cmd === "delete" || cmd === "rm") {
  const target = pos[0];
  if (!target) die("用法：del <码或id> [--publish]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  ledger.entries = ledger.entries.filter(x => x !== e);
  saveLedger(ledger);
  console.log(`[redeem] 已删除 ${e.code} (id=${e.id})`);
  if (flags.publish) publishLedger(ledger);
  return;
 }

 if (cmd === "admin") {
  const sub = pos[0];
  if (sub === "list" || !sub) return showAdmins(ledger);
  if (sub === "global") {
   const mode = pos[1];
   if (mode !== "on" && mode !== "off") die("用法：admin global on|off [--publish]");
   ledger.debug.enabled = mode === "on";
   saveLedger(ledger);
   console.log("[redeem] 调试全局总闸已设为：" + (ledger.debug.enabled ? "开" : "关"));
   if (flags.publish) publishLedger(ledger);
   return;
  }
  const uid = normalizeUid(pos[1]);
  if (!uid) die("用法：admin add|on|off|del <TapTap用户ID> [--publish]");
  if (sub === "add") {
   const prev = ledger.debug.users[uid] || { enabled: true, flags: { panel: true }, note: "" };
   const enabled = flags.off === true ? false : (flags.on === true ? true : prev.enabled !== false);
   const next = {
    enabled,
    flags: parseFlagsSpec(flags.flags, prev.flags || { panel: true }),
    expire: flags.expire !== undefined ? parseExpire(flags.expire) : (prev.expire || null),
    note: typeof flags.note === "string" ? flags.note : (prev.note || ""),
   };
   if (!next.expire) delete next.expire;
   ledger.debug.users[uid] = next;
   console.log(`[redeem] 已配置调试账号 ${uid}：状态=${next.enabled ? "开" : "关"}${next.expire ? " 截止:" + next.expire : ""}`);
  } else if (sub === "on" || sub === "enable") {
   const prev = ledger.debug.users[uid] || { flags: { panel: true }, note: "" };
   ledger.debug.users[uid] = { ...prev, enabled: true };
   console.log(`[redeem] 已开启调试账号 ${uid}（保留原配置）`);
  } else if (sub === "off" || sub === "disable") {
   const prev = ledger.debug.users[uid] || { flags: { panel: true }, note: "" };
   ledger.debug.users[uid] = { ...prev, enabled: false };
   console.log(`[redeem] 已关闭调试账号 ${uid}（保留身份记录，可随时 on 恢复）`);
  } else if (sub === "del" || sub === "rm") {
   delete ledger.debug.users[uid];
   console.log("[redeem] 已删除远程调试账号记录：" + uid);
  } else {
   die("未知 admin 子命令：" + sub);
  }
  saveLedger(ledger);
  if (flags.publish) publishLedger(ledger);
  return;
 }

 if (cmd === "publish") {
  saveLedger(ledger);
  publishLedger(ledger);
  return;
 }

 if (cmd === "pull") {
  const tmpDir = path.join(GA_DIR, "pull-tmp");
  fs.mkdirSync(tmpDir, { recursive: true });
  runGameAlgo(["config", "pull", ledger.fileName || REMOTE_NAME, "--out", tmpDir, "--json"]);
  const pulled = path.join(tmpDir, ledger.fileName || REMOTE_NAME);
  if (fs.existsSync(pulled)) {
   console.log(fs.readFileSync(pulled, "utf8"));
  } else {
   console.log("[redeem] 线上暂未找到 " + (ledger.fileName || REMOTE_NAME));
  }
  return;
 }

 die("未知命令：" + cmd + "（跑 --help 查看用法）");
}

main();
