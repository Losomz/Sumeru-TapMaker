#!/usr/bin/env node
// GameAlgo 远程兑换码与调试权限（身份 + 状态双重核验）管理工具，不进游戏包。
// 本机明文台账（含 note 备注）存在 .gamealgo/redeem-ledger.json（自动确保 .gamealgo/.gitignore 有效忽略明文）；
// 发布时自动剥离 note 并把私发码转为 SHA-256 哈希，生成 .gamealgo/redeem.json 推上 GameAlgo 服务器。
"use strict";

const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { spawnSync } = require("child_process");

const ROOT = process.cwd();
const GA_DIR = path.join(ROOT, ".gamealgo");
const GITIGNORE_PATH = path.join(GA_DIR, ".gitignore");
const LEDGER_PATH = path.join(GA_DIR, "redeem-ledger.json");
const OUT_PATH = path.join(GA_DIR, "redeem.json");
const REMOTE_NAME = "redeem.json";
const MAX_BYTES = 512000;
const MAX_CODE_LEN = 40;
const ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789";

const BOOL_FLAGS = new Set(["private", "publish", "on", "off", "force"]);
const ALLOWED_LEDGER_KEYS = new Set([
 "version", "fileName", "salt", "redeem", "debug", "entries",
 "admins", "disabledAdmins", "redeemEnabled",
]);
const ALLOWED_ENTRY_KEYS = new Set([
 "id", "kind", "code", "items", "expire", "uid", "disabled", "note", "createdAt",
]);
const ALLOWED_FLAGS = {
 init: new Set(["force", "file"]),
 list: new Set([]),
 global: new Set(["publish"]),
 add: new Set(["code", "private", "count", "items", "expire", "uid", "id", "note", "publish"]),
 edit: new Set(["items", "expire", "uid", "note", "publish"]),
 disable: new Set(["publish"]),
 enable: new Set(["publish"]),
 del: new Set(["publish"]),
 delete: new Set(["publish"]),
 rm: new Set(["publish"]),
 admin: new Set(["on", "off", "expire", "flags", "note", "publish"]),
 publish: new Set([]),
 pull: new Set([]),
};

function die(msg) {
 console.error("[redeem] " + msg);
 process.exit(1);
}

function isPlainObject(v) {
 return v !== null && typeof v === "object" && !Array.isArray(v);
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

function normalizeUidStrict(u) {
 if (u === null || u === undefined) return "";
 if (typeof u === "number") {
  if (!Number.isFinite(u) || !Number.isInteger(u)) return null;
  return String(u);
 }
 if (typeof u !== "string") return null;
 const s = u.trim();
 if (!s) return "";
 if (/^-?\d+$/.test(s)) return s;
 if (/^-?(?:\d+\.\d*|\d+\.?\d*[eE][+-]?\d+|\.\d+(?:[eE][+-]?\d+)?)$/.test(s)) {
  const n = Number(s);
  if (!Number.isFinite(n) || !Number.isInteger(n)) return null;
  return String(n);
 }
 return s;
}

function daysInMonth(y, m) {
 if (m === 2) return ((y % 4 === 0 && y % 100 !== 0) || y % 400 === 0) ? 29 : 28;
 if (m === 4 || m === 6 || m === 9 || m === 11) return 30;
 return 31;
}

function parseBoolFlag(val, name) {
 if (val === undefined) return false;
 if (val === true) return true;
 if (val === false) return false;
 const s = String(val).trim().toLowerCase();
 if (s === "true" || s === "1" || s === "yes" || s === "on") return true;
 if (s === "false" || s === "0" || s === "no" || s === "off") return false;
 die("布尔参数 --" + name + " 的值无效：" + val + "（仅接受 true/false/1/0/on/off）");
}

function parseUids(v) {
 if (v === undefined) return null;
 if (v === "none" || v === "-") return null;
 if (v === true || v === null || String(v).trim() === "") {
  die("--uid 不能为空（取消限号请传 --uid none）");
 }
 const rawList = String(v).split(/[,，\s]+/).map(s => s.trim()).filter(Boolean);
 if (rawList.length === 0) die("--uid 不能为空（取消限号请传 --uid none）");
 const list = [];
 for (const raw of rawList) {
  const id = normalizeUidStrict(raw);
  if (!id) die("UID 格式无效（必须为整数或合法账号标识，禁止小数）：" + raw);
  list.push(id);
 }
 const uniq = [...new Set(list)];
 return uniq.length === 1 ? uniq[0] : uniq;
}

function validateExpireString(s) {
 if (typeof s !== "string") return false;
 const m = s.trim().match(/^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}):(\d{2}))?$/);
 if (!m) return false;
 const y = parseInt(m[1], 10);
 const mo = parseInt(m[2], 10);
 const d = parseInt(m[3], 10);
 if (y < 1970 || y > 2999 || mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo)) return false;
 if (m[4] !== undefined) {
  const H = parseInt(m[4], 10);
  const M = parseInt(m[5], 10);
  const S = parseInt(m[6], 10);
  if (H > 23 || M > 59 || S > 59) return false;
 }
 return true;
}

function parseExpire(v) {
 if (v === undefined) return null;
 if (v === "none" || v === "-" || v === "forever") return null;
 if (v === true || v === null || String(v).trim() === "") {
  die("--expire 不能为空（长期请传 --expire none 或省略）");
 }
 const s = String(v).trim();
 if (!validateExpireString(s)) {
  die("过期时间不是合法公历日期，应为 YYYY-MM-DD 或 YYYY-MM-DD HH:MM:SS（长期传 none）：" + s);
 }
 return s;
}

function parseFlagsSpec(v, base = { panel: true }) {
 if (v === undefined) return { ...(base || { panel: true }) };
 if (v === true || v === null || String(v).trim() === "") {
  die("--flags 不能为空（示例：--flags panel=true,skipAds=false）");
 }
 const out = { ...(base || {}) };
 const parts = String(v).split(/[,，\s]+/).map(s => s.trim()).filter(Boolean);
 if (parts.length === 0) die("--flags 不能为空");
 for (const part of parts) {
  const m = part.match(/^([a-zA-Z0-9_]+)\s*[:=]\s*(true|false|1|0|on|off)$/i);
  if (!m) die("flags 格式不对：" + part + "（示例：panel=true,skipAds=false）");
  out[m[1]] = /^(true|1|on)$/i.test(m[2]);
 }
 return out;
}

function validateUserFlagsObject(flags, uid) {
 if (flags === undefined) return;
 if (!isPlainObject(flags)) die("台账损坏：调试账号 " + uid + " 的 flags 必须是对象");
 for (const [k, v] of Object.entries(flags)) {
  if (typeof v !== "boolean") {
   die(`台账损坏：调试账号 ${uid} 的 flags.${k} 必须是布尔值，收到 ${typeof v}`);
  }
 }
}

// 解析 "神火种:10,深渊星铁:5" 或 "神火种:-2"（支持可选品质 :q6）
function parseItems(str) {
 if (!str || str === true) die("缺少 --items，例如 --items \"钻石:100,强化石:5\" 或 \"神火种:-2\"");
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

function globMatchesLedger(pat) {
 const clean = pat.replace(/^\/+/, "");
 if (clean === "*" || clean === "**" || clean === "redeem-ledger.json" || clean === "**/redeem-ledger.json") return true;
 // 仅将常见 gitignore 路径通配符转为正则；若包含字符类/转义等复杂语法，交由外层保守判定
 if (/[\[\]\\]/.test(clean)) return null;
 const reSrc = "^" + clean
  .replace(/[.+^${}()|]/g, "\\$&")
  .replace(/\*\*\//g, "(?:.*/)?")
  .replace(/\*\*/g, ".*")
  .replace(/\*/g, "[^/]*")
  .replace(/\?/g, "[^/]") + "$";
 return new RegExp(reSrc).test("redeem-ledger.json");
}

function isLedgerIgnoredBy(content) {
 let ignored = false;
 for (const rawLine of content.split(/\r?\n/)) {
  const line = rawLine.trim();
  if (!line || line.startsWith("#")) continue;
  const neg = line.startsWith("!");
  const pat = neg ? line.slice(1) : line;
  if (!pat) continue;
  const matched = globMatchesLedger(pat);
  if (neg) {
   // 反向规则若命中或无法静态确定是否命中，保守视为取消忽略，由 ensureGaIgnore 末尾补写精确文件名（幂等）
   if (matched === true || matched === null) ignored = false;
  } else {
   if (matched === true) ignored = true;
  }
 }
 return ignored;
}

function ensureGaIgnore() {
 fs.mkdirSync(GA_DIR, { recursive: true });
 if (!fs.existsSync(GITIGNORE_PATH)) {
  fs.writeFileSync(GITIGNORE_PATH, "*\n", "utf8");
  return;
 }
 const content = fs.readFileSync(GITIGNORE_PATH, "utf8");
 if (!isLedgerIgnoredBy(content)) {
  const sep = content.endsWith("\n") || content === "" ? "" : "\n";
  fs.writeFileSync(GITIGNORE_PATH, content + sep + "redeem-ledger.json\n", "utf8");
 }
}

function createEmptyLedger(fileName) {
 return {
  version: 1,
  fileName: fileName || REMOTE_NAME,
  salt: "sumeru-redeem-v1:",
  redeem: { enabled: true },
  debug: { enabled: true, users: {} },
  entries: [],
 };
}

function assertPrivateIdSafe(id, code) {
 if (typeof id !== "string" || !id.trim()) {
  die("私发码缺少独立活动 ID，拒绝导出以免泄露明文码");
 }
 const nid = normalizeCode(id);
 if (nid === code) {
  die("私发码的活动 ID 不能与明文码相同，拒绝导出：" + id);
 }
 if (code.length > 0 && nid.includes(code)) {
  die("私发码的活动 ID 不能包含完整兑换码，拒绝导出：" + id);
 }
 if (code.length >= 5 && nid.includes(code.slice(0, 5))) {
  die("私发码的活动 ID 包含兑换码前 5 位前缀（旧格式泄露风险），拒绝导出：" + id);
 }
}

function genPrivateId(ledger, code) {
 const day = nowIso8().slice(0, 10).replace(/-/g, "");
 const used = new Set();
 for (const e of ledger.entries || []) {
  if (e.id) used.add(normalizeCode(e.id));
  if (e.code) used.add(normalizeCode(e.code));
 }
 const prefixes = ["act_" + day + "_", "k" + day + "_", "r_"];
 for (const pre of prefixes) {
  for (let i = 0; i < 64; i++) {
   const cand = pre + crypto.randomBytes(5).toString("hex");
   const nc = normalizeCode(cand);
   if (used.has(nc)) continue;
   if (code && (nc.includes(code) || (code.length >= 5 && nc.includes(code.slice(0, 5))))) continue;
   return cand;
  }
 }
 // 极端短码（如 1 字符）兜底：剔除与 code 重叠的十六进制字符集生成独立随机 ID
 const safeHex = [..."0123456789abcdef"].filter(ch => !code || !code.includes(ch));
 if (safeHex.length >= 4) {
  for (let i = 0; i < 64; i++) {
   let body = "";
   for (let j = 0; j < 12; j++) body += safeHex[crypto.randomInt(safeHex.length)];
   const cand = "id_" + body;
   const nc = normalizeCode(cand);
   if (!used.has(nc) && (!code || !nc.includes(code))) return cand;
  }
 }
 die("无法生成与明文码完全无关的唯一私发活动 ID");
}

function validateEntriesAndBuild(entries, salt) {
 const seenIds = new Set();
 const seenCodes = new Set();
 const parsedEntries = [];
 for (const e of entries) {
  if (!isPlainObject(e)) die("台账损坏：entries 中包含非对象项");
  if (Object.prototype.hasOwnProperty.call(e, "enabled")) {
   die(`台账损坏：条目 ${e.id || String(e.code || "(未知)")} 使用了线上字段 enabled，本机台账请使用布尔字段 disabled`);
  }
  for (const k of Object.keys(e)) {
   if (!ALLOWED_ENTRY_KEYS.has(k)) {
    die(`台账损坏：条目 ${e.id || String(e.code || "(未知)")} 包含未识别字段 "${k}"`);
   }
  }
  if (e.kind !== "public" && e.kind !== "private") {
   die(`台账损坏：条目 ${e.id || String(e.code || "(未知)")} 的 kind 无效（仅允许 public 或 private）：${String(e.kind)}`);
  }
  if (typeof e.code !== "string") {
   die(`台账损坏：条目 ${e.id || "(未知)"} 的 code 必须是非空字符串（收到 ${typeof e.code}）`);
  }
  const code = normalizeCode(e.code);
  if (!code) die("台账损坏：存在空兑换码条目");
  if (code.length > MAX_CODE_LEN) die("台账损坏：兑换码长度超过上限 " + MAX_CODE_LEN + "：" + code);
  if (seenCodes.has(code)) die("台账存在重复兑换码：" + code);
  seenCodes.add(code);

  let id;
  if (e.kind === "private") {
   assertPrivateIdSafe(e.id, code);
   id = e.id.trim();
  } else {
   id = typeof e.id === "string" && e.id.trim() ? e.id.trim() : code;
  }
  const nid = normalizeCode(id);
  if (seenIds.has(nid)) die("台账存在重复活动 ID（不区分大小写）：" + id);
  seenIds.add(nid);
  parsedEntries.push({ e, code, id, nid });
 }

 for (const item of parsedEntries) {
  for (const other of parsedEntries) {
   if (other === item) continue;
   if (item.code === other.nid) {
    die(`台账存在码与活动 ID 交叉冲突：条目 ${item.id} 的码与条目 ${other.id} 的 ID 相同`);
   }
  }
 }

 const codes = {};
 const hashes = {};
 for (const { e, code, id } of parsedEntries) {
  if (!Array.isArray(e.items) || e.items.length === 0) die("条目 " + id + " 缺少有效奖品项 items");
  for (const it of e.items) {
   if (!isPlainObject(it) || typeof it.name !== "string" || !it.name.trim() || !Number.isInteger(it.number) || it.number === 0) {
    die("条目 " + id + " 包含非法奖品项：" + JSON.stringify(it));
   }
  }
  if (e.expire !== null && e.expire !== undefined) {
   if (!validateExpireString(e.expire)) die("条目 " + id + " 的 expire 非法：" + e.expire);
  }
  if (e.disabled !== undefined && typeof e.disabled !== "boolean") {
   die("条目 " + id + " 的 disabled 必须是布尔值");
  }
  let normUid = undefined;
  if (e.uid !== null && e.uid !== undefined) {
   const arr = Array.isArray(e.uid) ? e.uid : [e.uid];
   if (arr.length === 0) die("条目 " + id + " 的 uid 不能为空数组");
   const normList = [];
   for (const u of arr) {
    const nu = normalizeUidStrict(u);
    if (!nu) die("条目 " + id + " 包含非法 uid：" + u);
    normList.push(nu);
   }
   const uniq = [...new Set(normList)];
   normUid = uniq.length === 1 ? uniq[0] : uniq;
  }

  const payload = { id, items: e.items };
  if (e.expire !== null && e.expire !== undefined) payload.expire = e.expire.trim();
  if (normUid !== undefined) payload.uid = normUid;
  if (e.disabled) payload.enabled = false;
  if (e.kind === "private") {
   hashes[sha256(salt + code)] = payload;
  } else {
   codes[code] = payload;
  }
 }
 return { codes, hashes };
}

function loadLedger(opts = {}) {
 if (!fs.existsSync(LEDGER_PATH)) {
  if (opts.required) {
   die("找不到本机台账 " + LEDGER_PATH + "。为防止空配置误覆盖线上配置，请先确认工作目录正确；新项目请先执行：node dev/sumeru/gamealgo/redeem.js init");
  }
  return null;
 }
 let data;
 try {
  data = JSON.parse(fs.readFileSync(LEDGER_PATH, "utf8"));
 } catch (e) {
  die("台账 JSON 解析失败：" + e.message);
 }
 if (!isPlainObject(data)) die("台账损坏：根节点必须是 JSON 对象");
 if (Object.prototype.hasOwnProperty.call(data, "codes") || Object.prototype.hasOwnProperty.call(data, "hashes")) {
  die("台账格式错误：检测到发布产物字段 codes/hashes，请确认文件不是线上 redeem.json");
 }
 for (const k of Object.keys(data)) {
  if (!ALLOWED_LEDGER_KEYS.has(k)) {
   die("台账损坏：包含未识别顶层字段 \"" + k + "\"（是不是把 entries 拼错了？）");
  }
 }
 const isLegacy = Object.prototype.hasOwnProperty.call(data, "admins")
  || Object.prototype.hasOwnProperty.call(data, "disabledAdmins")
  || Object.prototype.hasOwnProperty.call(data, "redeemEnabled");
 if (!Object.prototype.hasOwnProperty.call(data, "entries")) {
  if (!isLegacy) {
   die("台账残缺：缺少显式 entries 数组，拒绝按空配置继续操作");
  }
  data.entries = [];
 } else if (!Array.isArray(data.entries)) {
  die("台账损坏：entries 必须是数组");
 }

 if (data.version !== undefined && (!Number.isInteger(data.version) || data.version < 1)) {
  die("台账损坏：version 必须是正整数");
 }
 data.version = data.version || 1;
 if (data.fileName !== undefined && (typeof data.fileName !== "string" || !data.fileName.trim())) {
  die("台账损坏：fileName 必须是非空字符串");
 }
 data.fileName = data.fileName || REMOTE_NAME;
 if (data.salt !== undefined && typeof data.salt !== "string") {
  die("台账损坏：salt 必须是字符串");
 }
 data.salt = typeof data.salt === "string" ? data.salt : "sumeru-redeem-v1:";

 if (data.redeemEnabled !== undefined && typeof data.redeemEnabled !== "boolean") {
  die("台账损坏：redeemEnabled 必须是布尔值");
 }
 if (data.redeem !== undefined) {
  if (!isPlainObject(data.redeem)) die("台账损坏：redeem 必须是对象");
  if (data.redeem.enabled !== undefined && typeof data.redeem.enabled !== "boolean") {
   die("台账损坏：redeem.enabled 必须是布尔值");
  }
  data.redeem = { enabled: data.redeem.enabled !== undefined ? data.redeem.enabled : (data.redeemEnabled !== false) };
 } else {
  data.redeem = { enabled: data.redeemEnabled !== false };
 }
 delete data.redeemEnabled;

 if (data.debug !== undefined) {
  if (!isPlainObject(data.debug)) die("台账损坏：debug 必须是对象");
  if (data.debug.enabled !== undefined && typeof data.debug.enabled !== "boolean") {
   die("台账损坏：debug.enabled 必须是布尔值");
  }
  if (data.debug.users !== undefined && !isPlainObject(data.debug.users)) {
   die("台账损坏：debug.users 必须是对象");
  }
  data.debug = { enabled: data.debug.enabled !== false, users: data.debug.users || {} };
 } else {
  data.debug = { enabled: true, users: {} };
 }

 // 先规整已有 users（检测归一化重复冲突，保留显式布尔 false，校验 flags/expire），再迁移旧版扁平 admins / disabledAdmins。
 const normUsers = {};
 for (const [rawUid, rule] of Object.entries(data.debug.users)) {
  const uid = normalizeUidStrict(rawUid);
  if (!uid) die("台账损坏：debug.users 包含非法 UID：" + rawUid);
  if (Object.prototype.hasOwnProperty.call(normUsers, uid)) {
   die("台账损坏：debug.users 存在归一化冲突的重复账号：" + uid);
  }
  if (typeof rule === "boolean") {
   normUsers[uid] = { enabled: rule, flags: { panel: true }, note: "" };
  } else if (isPlainObject(rule)) {
   if (typeof rule.enabled !== "boolean") die("台账损坏：调试账号 " + uid + " 缺少布尔型 enabled");
   validateUserFlagsObject(rule.flags, uid);
   if (rule.expire !== undefined && rule.expire !== null && !validateExpireString(rule.expire)) {
    die("台账损坏：调试账号 " + uid + " 的 expire 非法：" + rule.expire);
   }
   normUsers[uid] = { ...rule, enabled: rule.enabled };
  } else {
   die("台账损坏：调试账号 " + uid + " 规则类型无效");
  }
 }
 data.debug.users = normUsers;

 if (data.admins !== undefined) {
  if (!Array.isArray(data.admins)) die("台账损坏：admins 必须是数组");
  for (const raw of data.admins) {
   const uid = normalizeUidStrict(raw);
   if (!uid) die("台账损坏：admins 包含非法 UID：" + raw);
   if (!Object.prototype.hasOwnProperty.call(data.debug.users, uid)) {
    data.debug.users[uid] = { enabled: true, flags: { panel: true }, note: "" };
   }
  }
  delete data.admins;
 }
 if (data.disabledAdmins !== undefined) {
  if (!Array.isArray(data.disabledAdmins)) die("台账损坏：disabledAdmins 必须是数组");
  for (const raw of data.disabledAdmins) {
   const uid = normalizeUidStrict(raw);
   if (!uid) die("台账损坏：disabledAdmins 包含非法 UID：" + raw);
   data.debug.users[uid] = { ...(data.debug.users[uid] || { flags: { panel: true }, note: "" }), enabled: false };
  }
  delete data.disabledAdmins;
 }

 // 写操作前统一核验现有 entries 完整性，防止带病台账在改开关时被静默写回
 if (opts.validateEntries !== false) {
  validateEntriesAndBuild(data.entries, data.salt);
 }
 return data;
}

function saveLedger(ledger, opts = {}) {
 ensureGaIgnore();
 if (opts.bumpVersion !== false) {
  ledger.version = (Number.isInteger(ledger.version) && ledger.version > 0 ? ledger.version : 0) + 1;
 }
 fs.writeFileSync(LEDGER_PATH, JSON.stringify(ledger, null, 2) + "\n", "utf8");
}

// 构造发布到 GameAlgo 的线上 JSON：剥离所有 note，私发码仅写 SHA-256 哈希，禁止任何明文码/前缀泄露与码/ID 交叉冲突。
function buildRemote(ledger) {
 const users = {};
 for (const [rawUid, rule] of Object.entries(ledger.debug.users || {})) {
  const uid = normalizeUidStrict(rawUid);
  if (!uid) die("台账损坏：debug.users 包含非法 UID：" + rawUid);
  if (Object.prototype.hasOwnProperty.call(users, uid)) {
   die("台账损坏：debug.users 存在归一化冲突的重复账号：" + uid);
  }
  if (!isPlainObject(rule) || typeof rule.enabled !== "boolean") {
   die("台账损坏：调试账号 " + uid + " 规则无效");
  }
  validateUserFlagsObject(rule.flags, uid);
  const pub = { enabled: rule.enabled };
  if (rule.flags && Object.keys(rule.flags).length > 0) pub.flags = rule.flags;
  if (rule.expire !== undefined && rule.expire !== null) {
   if (!validateExpireString(rule.expire)) die("调试账号 " + uid + " 的 expire 非法：" + rule.expire);
   pub.expire = rule.expire.trim();
  }
  users[uid] = pub;
 }
 const salt = ledger.salt || "sumeru-redeem-v1:";
 const { codes, hashes } = validateEntriesAndBuild(ledger.entries || [], salt);
 return {
  version: ledger.version || 1,
  salt,
  redeem: { enabled: ledger.redeem.enabled !== false },
  debug: { enabled: ledger.debug.enabled !== false, users },
  codes,
  hashes,
 };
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
 ensureGaIgnore();
 fs.writeFileSync(OUT_PATH, jsonText, "utf8");
 const digest = sha256(jsonText).slice(0, 12);
 const pubOut = runGameAlgo(["config", "publish", OUT_PATH, "--name", ledger.fileName || REMOTE_NAME, "--json"]);
 const listOut = runGameAlgo(["config", "list", "--json"]);
 const userList = Object.values(remote.debug.users);
 const userOn = userList.filter(u => u.enabled === true).length;
 console.log(`[redeem] 已发布 ${ledger.fileName || REMOTE_NAME}（v${remote.version}，${bytes} 字节，sha256:${digest}，兑换总闸:${remote.redeem.enabled ? "开" : "关"}，调试总闸:${remote.debug.enabled ? "开" : "关"}，公开码 ${Object.keys(remote.codes).length}，私发哈希码 ${Object.keys(remote.hashes).length}，调试账号 ${userOn}/${userList.length}）`);
 if (pubOut) console.log(pubOut);
 try {
  const parsed = JSON.parse(listOut);
  const hit = (parsed.files || []).find(f => f.name === (ledger.fileName || REMOTE_NAME));
  if (hit) console.log("[redeem] 服务端回读确认：name=" + hit.name + " version=" + (hit.version || hit.versionId || "ok"));
 } catch (_) { /* ignore non-json */ }
}

function parseFlags(argv, cmd) {
 const allowed = ALLOWED_FLAGS[cmd] || new Set();
 const pos = [];
 const flags = {};
 for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a.startsWith("--")) {
   const eq = a.indexOf("=");
   const key = eq > 0 ? a.slice(2, eq) : a.slice(2);
   if (!allowed.has(key)) {
    const list = [...allowed].map(k => "--" + k).join(" ");
    die(`命令 ${cmd} 不支持参数 --${key}${list ? "（可用：" + list + "）" : ""}`);
   }
   if (Object.prototype.hasOwnProperty.call(flags, key)) {
    die(`参数重复：--${key}`);
   }
   if (eq > 0) {
    flags[key] = a.slice(eq + 1);
   } else if (BOOL_FLAGS.has(key)) {
    flags[key] = true;
   } else if (i + 1 < argv.length && !argv[i + 1].startsWith("--")) {
    flags[key] = argv[++i];
   } else {
    flags[key] = true;
   }
  } else {
   pos.push(a);
  }
 }
 return { pos, flags };
}

function assertMaxPos(pos, max, hint) {
 if (pos.length > max) {
  const extra = pos.slice(max).join(" ");
  die(`存在多余的位置参数 "${extra}"（布尔参数请使用等号写法如 --publish=false${hint ? "；" + hint : ""}）`);
 }
}

function findEntry(ledger, target) {
 const q = normalizeCode(target);
 const raw = String(target || "").trim();
 if (!raw) return null;
 const matches = ledger.entries.filter(e => e.id === raw || normalizeCode(e.id) === q || normalizeCode(e.code) === q);
 if (matches.length === 0) return null;
 if (matches.length === 1) return matches[0];
 die("目标 \"" + target + "\" 存在歧义，命中多条记录，请先清理冲突或改用唯一标识：" + matches.map(m => `${m.id}(code=${m.code})`).join(", "));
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
  const st = u.enabled === true ? "[开]" : "[关]";
  const fl = u.flags ? " flags:" + Object.entries(u.flags).map(([k, v]) => `${k}=${v}`).join(",") : "";
  const exp = u.expire ? " 截止:" + u.expire : "";
  const note = u.note ? " 备注:" + u.note : "";
  console.log(`  ${st} ${uid}${fl}${exp}${note}`);
 }
}

function printHelp() {
 console.log(`用法：node dev/sumeru/gamealgo/redeem.js <命令> [选项]

命令：
  init      初始化新项目的本机台账 .gamealgo/redeem-ledger.json 与 .gamealgo/.gitignore（[--file redeem.json] [--force]）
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
 if (!ALLOWED_FLAGS[cmd]) die("未知命令：" + cmd + "（跑 --help 查看用法）");

 const { pos, flags } = parseFlags(args.slice(1), cmd);
 const doPublish = parseBoolFlag(flags.publish, "publish");

 if (cmd === "init") {
  assertMaxPos(pos, 0);
  const force = parseBoolFlag(flags.force, "force");
  if (fs.existsSync(LEDGER_PATH) && !force) {
   die("台账已存在：" + LEDGER_PATH + "（如需重置请显式加 --force）");
  }
  if (flags.file === true) die("--file 缺少文件名");
  const fileName = typeof flags.file === "string" && flags.file.trim() ? flags.file.trim() : REMOTE_NAME;
  const ledger = createEmptyLedger(fileName);
  saveLedger(ledger, { bumpVersion: false });
  console.log("[redeem] 已初始化本机台账：" + LEDGER_PATH + "（同时确保 .gamealgo/.gitignore 忽略明文）");
  return;
 }

 if (cmd === "pull") {
  assertMaxPos(pos, 0);
  const ledger = loadLedger({ required: false, validateEntries: false });
  const fileName = (ledger && ledger.fileName) || REMOTE_NAME;
  ensureGaIgnore();
  const tmpDir = path.join(GA_DIR, "pull-tmp");
  fs.mkdirSync(tmpDir, { recursive: true });
  runGameAlgo(["config", "pull", fileName, "--out", tmpDir, "--json"]);
  const pulled = path.join(tmpDir, fileName);
  if (fs.existsSync(pulled)) {
   console.log(fs.readFileSync(pulled, "utf8"));
  } else {
   console.log("[redeem] 线上暂未找到 " + fileName);
  }
  return;
 }

 if (cmd === "list" || (cmd === "admin" && (pos[0] === "list" || !pos[0]))) {
  assertMaxPos(pos, cmd === "admin" ? 1 : 0);
  const ledger = loadLedger({ required: false, validateEntries: false });
  if (!ledger) {
   die("找不到本机台账 " + LEDGER_PATH + "（新项目先执行 init，或先 pull 查看线上配置）");
  }
  if (cmd === "admin") return showAdmins(ledger);
  console.log("=== 远程兑换总闸 redeem.enabled: " + (ledger.redeem.enabled ? "[开]" : "[关]") + "（v" + ledger.version + "） ===");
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
    const uid = e.uid !== null && e.uid !== undefined ? " 限号:" + (Array.isArray(e.uid) ? e.uid.join(",") : e.uid) : "";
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

 // del / edit 允许先加载清理坏条目（仍校验顶层结构），其余修改/发布命令一律先校验全部条目完整性
 const validateEntries = !(cmd === "del" || cmd === "delete" || cmd === "rm" || cmd === "edit");
 const ledger = loadLedger({ required: true, validateEntries });

 if (cmd === "global") {
  assertMaxPos(pos, 1, "用法：global on|off [--publish]");
  const mode = pos[0];
  if (mode !== "on" && mode !== "off") die("用法：global on|off [--publish]");
  ledger.redeem.enabled = mode === "on";
  saveLedger(ledger);
  console.log("[redeem] 远程兑换总闸已设为：" + (ledger.redeem.enabled ? "开" : "关"));
  if (doPublish) publishLedger(ledger);
  return;
 }

 if (cmd === "add") {
  assertMaxPos(pos, 0);
  const privateFlag = parseBoolFlag(flags.private, "private");
  const isPrivate = privateFlag || (!flags.code && flags.count !== undefined);
  const items = parseItems(flags.items);
  const expire = parseExpire(flags.expire);
  const uid = parseUids(flags.uid);
  const note = flags.note === undefined ? "" : (flags.note === true ? die("--note 缺少内容") : String(flags.note));
  let count = 1;
  if (flags.count !== undefined) {
   const cs = String(flags.count).trim();
   if (!/^\d+$/.test(cs)) die("--count 必须是 1 到 500 的正整数：" + flags.count);
   const parsedCount = parseInt(cs, 10);
   if (!Number.isInteger(parsedCount) || parsedCount < 1 || parsedCount > 500) {
    die("--count 必须是 1 到 500 的正整数：" + flags.count);
   }
   if (!isPrivate && parsedCount > 1) die("批量生成 --count 仅支持私发码（请加 --private）");
   if (flags.code !== undefined && parsedCount > 1) die("批量生成 --count > 1 时不能同时指定 --code");
   count = parsedCount;
  }
  if (flags.id !== undefined && (flags.id === true || !String(flags.id).trim())) {
   die("--id 不能为空");
  }
  const created = [];
  for (let i = 0; i < count; i++) {
   const rawCode = isPrivate ? (flags.code && count === 1 ? flags.code : genCode(13)) : flags.code;
   if (rawCode === true || !rawCode) die("公开码必须传 --code，私发码传 --private");
   const code = normalizeCode(rawCode);
   if (!code) die("兑换码不能为空");
   if (code.length > MAX_CODE_LEN) die("兑换码长度不能超过 " + MAX_CODE_LEN + " 个字符：" + code);
   if (ledger.entries.some(e => normalizeCode(e.code) === code || normalizeCode(e.id) === code)) {
    die("兑换码与已有码或活动 ID 冲突：" + code);
   }
   let id;
   if (typeof flags.id === "string" && flags.id.trim()) {
    const baseId = flags.id.trim();
    id = count > 1 ? baseId + "_" + (i + 1) : baseId;
   } else {
    id = isPrivate ? genPrivateId(ledger, code) : code;
   }
   if (isPrivate) assertPrivateIdSafe(id, code);
   const nid = normalizeCode(id);
   if (ledger.entries.some(e => normalizeCode(e.id) === nid || normalizeCode(e.code) === nid)) {
    die("活动 ID 已存在或与已有兑换码冲突（不区分大小写）：" + id);
   }
   const entry = { id, kind: isPrivate ? "private" : "public", code, items, expire, uid, disabled: false, note, createdAt: nowIso8() };
   ledger.entries.push(entry);
   created.push(entry);
  }
  saveLedger(ledger);
  console.log("[redeem] 新增 " + created.length + " 条" + (isPrivate ? "私发哈希码" : "公开码") + "：");
  for (const e of created) {
   console.log(`  ${e.code}  (id=${e.id}) → ${formatItems(e.items)}${e.expire ? "  截止:" + e.expire : "  长期"}${e.uid !== null && e.uid !== undefined ? "  限号:" + (Array.isArray(e.uid) ? e.uid.join(",") : e.uid) : ""}`);
  }
  if (doPublish) publishLedger(ledger);
  else console.log("[redeem] 尚未推送线上，确认后执行：node dev/sumeru/gamealgo/redeem.js publish");
  return;
 }

 if (cmd === "edit") {
  assertMaxPos(pos, 1, "用法：edit <码或id> [--items ...] [--expire <日期|none>] [--uid <id|none>] [--note ...]");
  const target = pos[0];
  if (!target) die("用法：edit <码或id> [--items ...] [--expire <日期|none>] [--uid <id|none>] [--note ...]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  if (flags.items !== undefined) e.items = parseItems(flags.items);
  if (flags.expire !== undefined) e.expire = parseExpire(flags.expire);
  if (flags.uid !== undefined) e.uid = parseUids(flags.uid);
  if (flags.note !== undefined) e.note = flags.note === true ? die("--note 缺少内容") : String(flags.note);
  validateEntriesAndBuild(ledger.entries, ledger.salt);
  saveLedger(ledger);
  console.log(`[redeem] 已修改 ${e.code} (id=${e.id}) → ${formatItems(e.items)}${e.expire ? " 截止:" + e.expire : " 长期"}`);
  if (doPublish) publishLedger(ledger);
  return;
 }

 if (cmd === "disable" || cmd === "enable") {
  assertMaxPos(pos, 1, "用法：" + cmd + " <码或id> [--publish]");
  const target = pos[0];
  if (!target) die("用法：" + cmd + " <码或id> [--publish]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  e.disabled = cmd === "disable";
  saveLedger(ledger);
  console.log(`[redeem] 已${e.disabled ? "停用" : "启用"} ${e.code} (id=${e.id})`);
  if (doPublish) publishLedger(ledger);
  return;
 }

 if (cmd === "del" || cmd === "delete" || cmd === "rm") {
  assertMaxPos(pos, 1, "用法：del <码或id> [--publish]");
  const target = pos[0];
  if (!target) die("用法：del <码或id> [--publish]");
  const e = findEntry(ledger, target);
  if (!e) die("找不到条目：" + target);
  ledger.entries = ledger.entries.filter(x => x !== e);
  saveLedger(ledger);
  console.log(`[redeem] 已删除 ${e.code} (id=${e.id})`);
  if (doPublish) publishLedger(ledger);
  return;
 }

 if (cmd === "admin") {
  const sub = pos[0];
  assertMaxPos(pos, 2, "用法：admin global|add|on|off|del <参数> [--publish]");
  if (sub === "global") {
   const mode = pos[1];
   if (mode !== "on" && mode !== "off") die("用法：admin global on|off [--publish]");
   ledger.debug.enabled = mode === "on";
   saveLedger(ledger);
   console.log("[redeem] 调试全局总闸已设为：" + (ledger.debug.enabled ? "开" : "关"));
   if (doPublish) publishLedger(ledger);
   return;
  }
  const uid = normalizeUidStrict(pos[1]);
  if (!uid) die("用法：admin add|on|off|del <合法TapTap用户ID> [--publish]");
  const onFlag = parseBoolFlag(flags.on, "on");
  const offFlag = parseBoolFlag(flags.off, "off");
  if (onFlag && offFlag) die("--on 和 --off 不能同时传入");
  if (sub === "add") {
   const prev = ledger.debug.users[uid] || { enabled: true, flags: { panel: true }, note: "" };
   const enabled = offFlag ? false : (onFlag ? true : prev.enabled === true);
   if (flags.note === true) die("--note 缺少内容");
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
  if (doPublish) publishLedger(ledger);
  return;
 }

 if (cmd === "publish") {
  assertMaxPos(pos, 0);
  saveLedger(ledger);
  publishLedger(ledger);
  return;
 }
}

main();
