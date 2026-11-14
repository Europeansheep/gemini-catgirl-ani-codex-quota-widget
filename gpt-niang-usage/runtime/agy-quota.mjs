import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const DEFAULT_PORT_TIMEOUT_MS = 2500;
const PS_EXE = process.platform === 'win32'
  ? path.join(process.env.WINDIR || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  : null;

function toGroupId(displayName, index) {
  const slug = String(displayName || '')
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
  return slug || `group-${index + 1}`;
}

function normalizeWindow(bucket) {
  if (!bucket || typeof bucket !== 'object' || Array.isArray(bucket)) return null;
  const rawFraction = bucket.remainingFraction;
  let f = NaN;
  if (typeof rawFraction === 'number') {
    f = rawFraction;
  } else if (typeof rawFraction === 'string') {
    const trimmed = rawFraction.trim();
    if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
      f = Number(trimmed);
    }
  }
  if (!Number.isFinite(f) || f < 0 || f > 1) return null;

  const winType = String(bucket.window || '').trim().toLowerCase();
  const bucketId = String(bucket.bucketId || '').trim();
  let id = bucketId || winType || 'custom';
  let label = String(bucket.displayName || bucket.window || '配額').trim();
  let minutes = null;

  if (winType === '5h' || /5h$/i.test(bucketId)) {
    id = '5h';
    label = '5 小時';
    minutes = 300;
  } else if (winType === 'weekly' || /weekly$/i.test(bucketId)) {
    id = 'week';
    label = '每週';
    minutes = 10080;
  } else if (winType === 'daily' || winType === '24h' || /(?:daily|24h)$/i.test(bucketId)) {
    id = 'daily';
    label = String(bucket.displayName || '每日').trim();
    minutes = 1440;
  }

  let resetsAt = null;
  if (typeof bucket.resetTime === 'string' && bucket.resetTime.trim()) {
    const parsedMs = Date.parse(bucket.resetTime.trim());
    if (Number.isFinite(parsedMs) && parsedMs > 0) {
      resetsAt = Math.floor(parsedMs / 1000);
    }
  }

  const remaining = Math.round(f * 1000) / 10;
  const used = Math.round((1 - f) * 1000) / 10;

  return { id, label, minutes, remaining, used, resetsAt };
}

export function normalizeQuotaResponse(quotaSummary, userStatus = null, nowMs = Date.now()) {
  const rawGroups = Array.isArray(quotaSummary?.response?.groups)
    ? quotaSummary.response.groups
    : Array.isArray(quotaSummary?.groups)
      ? quotaSummary.groups
      : null;

  const rawPlan = userStatus?.userStatus?.planStatus?.planInfo?.planName;
  const plan = typeof rawPlan === 'string' && rawPlan.trim() ? rawPlan.trim() : null;

  if (!rawGroups) {
    return {
      provider: 'antigravity',
      updatedAt: new Date(nowMs).toISOString(),
      observedAt: nowMs,
      ok: false,
      queryOk: false,
      error: 'Antigravity 配額回應格式無效',
      plan,
      planLabel: plan,
      groups: []
    };
  }

  const groups = [];
  for (let i = 0; i < rawGroups.length; i++) {
    const g = rawGroups[i];
    if (!g || typeof g !== 'object') continue;
    const displayName = typeof g.displayName === 'string' && g.displayName.trim()
      ? g.displayName.trim()
      : `Model Group ${i + 1}`;
    const description = typeof g.description === 'string' ? g.description.trim() : '';
    const buckets = Array.isArray(g.buckets) ? g.buckets : [];
    const windows = [];
    for (const b of buckets) {
      const w = normalizeWindow(b);
      if (w) windows.push(w);
    }
    if (windows.length === 0) continue;
    groups.push({
      id: toGroupId(displayName, i),
      displayName,
      description,
      windows
    });
  }

  const hasValidData = groups.length > 0;
  return {
    provider: 'antigravity',
    updatedAt: new Date(nowMs).toISOString(),
    observedAt: nowMs,
    ok: hasValidData,
    queryOk: hasValidData,
    error: hasValidData ? null : 'Antigravity 未回傳有效配額視窗',
    plan,
    planLabel: plan,
    groups
  };
}

function discoverWindowsServers() {
  if (!PS_EXE || !fs.existsSync(PS_EXE)) {
    return Promise.resolve([]);
  }
  const psScript = `
$ErrorActionPreference = 'SilentlyContinue'
$procs = Get-CimInstance Win32_Process -Filter "Name LIKE 'language_server%'"
$out = @()
foreach ($p in $procs) {
  $cmd = [string]$p.CommandLine
  $exe = [string]$p.ExecutablePath
  if (($cmd -notmatch 'antigravity') -and ($exe -notmatch 'antigravity')) { continue }
  $token = $null
  if ($cmd -match '--csrf_token(?:=|\\s+)(?:"([^"]+)"|(\\S+))') {
    $token = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
  }
  if (-not $token) { continue }
  $ports = @(Get-NetTCPConnection -OwningProcess ([int]$p.ProcessId) -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalAddress -in @('127.0.0.1','0.0.0.0','::','::1') } |
    Select-Object -ExpandProperty LocalPort -Unique)
  if ($ports.Count -gt 0) {
    $out += [pscustomobject]@{ pid = [int]$p.ProcessId; csrf = $token; ports = @($ports) }
  }
}
$out | ConvertTo-Json -Compress -Depth 4
`;
  const encoded = Buffer.from(psScript, 'utf16le').toString('base64');
  return new Promise(resolve => {
    execFile(
      PS_EXE,
      ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
      { timeout: 5000, windowsHide: true, maxBuffer: 1024 * 1024 },
      (err, stdout) => {
        if (err || !stdout || !stdout.trim()) {
          resolve([]);
          return;
        }
        try {
          const parsed = JSON.parse(stdout.trim());
          resolve(Array.isArray(parsed) ? parsed : [parsed]);
        } catch {
          resolve([]);
        }
      }
    );
  });
}

async function postLanguageServer(port, csrf, method) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), DEFAULT_PORT_TIMEOUT_MS);
  try {
    const res = await fetch(`http://127.0.0.1:${port}/exa.language_server_pb.LanguageServerService/${method}`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Codeium-Csrf-Token': csrf,
        'X-CSRF-Token': csrf
      },
      body: '{}',
      signal: controller.signal
    });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export async function fetchAntigravityQuota() {
  const nowMs = Date.now();
  const servers = await discoverWindowsServers();
  if (!servers.length) {
    return {
      provider: 'antigravity',
      updatedAt: new Date(nowMs).toISOString(),
      observedAt: nowMs,
      ok: false,
      queryOk: false,
      error: '無法連線至 Antigravity 語言伺服器',
      plan: null,
      planLabel: null,
      groups: []
    };
  }

  for (const srv of servers) {
    const csrf = typeof srv?.csrf === 'string' ? srv.csrf : '';
    const ports = Array.isArray(srv?.ports) ? srv.ports : [];
    if (!csrf) continue;
    for (const rawPort of ports) {
      const port = Number(rawPort);
      if (!Number.isInteger(port) || port <= 0 || port > 65535) continue;
      const quotaSummary = await postLanguageServer(port, csrf, 'RetrieveUserQuotaSummary');
      if (!quotaSummary || (!quotaSummary.response?.groups && !quotaSummary.groups)) continue;
      const userStatus = await postLanguageServer(port, csrf, 'GetUserStatus');
      return normalizeQuotaResponse(quotaSummary, userStatus, Date.now());
    }
  }

  return {
    provider: 'antigravity',
    updatedAt: new Date(nowMs).toISOString(),
    observedAt: nowMs,
    ok: false,
    queryOk: false,
    error: '無法連線至 Antigravity 語言伺服器',
    plan: null,
    planLabel: null,
    groups: []
  };
}

export function writeAtomicJson(targetPath, data) {
  const dir = path.dirname(targetPath);
  fs.mkdirSync(dir, { recursive: true });
  const tempPath = `${targetPath}.${randomUUID()}.tmp`;
  try {
    fs.writeFileSync(tempPath, JSON.stringify(data, null, 2), 'utf8');
    fs.renameSync(tempPath, targetPath);
  } finally {
    try {
      if (fs.existsSync(tempPath)) fs.unlinkSync(tempPath);
    } catch {}
  }
}

function parseCliArgs(argv) {
  let outPath = null;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--out' && i + 1 < argv.length) {
      outPath = argv[i + 1];
      i++;
    }
  }
  return { outPath };
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
if (isMain) {
  const { outPath } = parseCliArgs(process.argv.slice(2));
  const rootDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const resolvedOut = outPath ? path.resolve(outPath) : path.join(rootDir, 'state', 'agy-status.json');
  const snapshot = await fetchAntigravityQuota();
  writeAtomicJson(resolvedOut, snapshot);
  process.stdout.write(JSON.stringify({
    ok: snapshot.ok,
    queryOk: snapshot.queryOk,
    updatedAt: snapshot.updatedAt,
    groupCount: snapshot.groups.length,
    out: resolvedOut
  }) + '\n');
}
