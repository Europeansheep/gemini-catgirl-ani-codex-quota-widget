import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fetchAntigravityQuota, mergeQuotaSnapshot, normalizeQuotaResponse, writeAtomicJson } from '../runtime/agy-quota.mjs';

const cliGroup = {
  name: 'Gemini Models', description: 'Flash and Pro',
  buckets: [
    { id: 'gemini-5h', remaining_fraction: '0.875', reset_time: '1970-01-01T00:00:00Z' },
    { id: 'monthly', name: 'Monthly quota', remaining_fraction: 0, reset_time: '2026-01-01T00:00:00Z' }
  ]
};

test('official CLI envelopes preserve names, fractions and valid reset times', () => {
  const data = { groups: [cliGroup] };
  for (const payload of [{ command: { data } }, { data }]) {
    const result = normalizeQuotaResponse({ status: 'success', ...payload });
    assert.equal(result.queryOk, true);
    assert.equal(result.planLabel, null);
    assert.deepEqual(result.groups, [{
      id: 'gemini-models', displayName: cliGroup.name, description: cliGroup.description,
      windows: [
        { id: '5h', label: '5 小時', minutes: 300, remaining: 87.5, used: 12.5, resetsAt: null },
        { id: 'monthly', label: 'Monthly quota', minutes: null, remaining: 0, used: 100, resetsAt: 1767225600 }
      ]
    }]);
  }
});

test('CLI error status rejects even usable groups, and invalid fractions never become zero', () => {
  for (const status of ['ERROR', '', null]) {
    const result = normalizeQuotaResponse({ status, command: { data: { groups: [cliGroup] } } });
    assert.equal(result.ok, false);
    assert.equal(result.queryOk, false);
    assert.deepEqual(result.groups, []);
  }
  const buckets = [null, '', ' ', false, true, [], [0], NaN, Infinity, -1, 1.01]
    .map(remaining_fraction => ({ remaining_fraction }));
  assert.deepEqual(normalizeQuotaResponse({ data: { groups: [{ buckets }] } }).groups, []);
});

test('CLI success invokes /quota directly and skips RPC discovery', async () => {
  const result = await fetchAntigravityQuota({
    agyPath: 'test path/agy.exe',
    execFile(file, args, options, done) {
      assert.equal(file, 'test path/agy.exe');
      assert.deepEqual(args, ['-p', '/quota', '--output-format', 'json']);
      const { env, ...execOptions } = options;
      assert.deepEqual(execOptions, { timeout: 8000, windowsHide: true, maxBuffer: 2 * 1024 * 1024 });
      assert.ok(env?.AGY_CLI_DISABLE_AUTO_UPDATE === 'true', 'The quota CLI must disable auto-update');
      const { AGY_CLI_DISABLE_AUTO_UPDATE: ignored, ...inheritedEnv } = process.env;
      assert.ok(Object.entries(inheritedEnv).every(([key, value]) => env[key] === value), 'The quota CLI must inherit other environment variables');
      done(null, JSON.stringify({ command: { data: { groups: [cliGroup] } } }));
    },
    discoverWindowsServers() { assert.fail('unexpected RPC discovery'); }
  });
  assert.equal(result.groups[0].windows[0].remaining, 87.5);
});

test('unavailable, malformed and unsuccessful CLI responses fall back to legacy RPC', async () => {
  for (const output of [null, '{', '{"status":"FAILED","data":{"groups":[]}}']) {
    const calls = [];
    const result = await fetchAntigravityQuota({
      execFile(file, args, options, done) {
        calls.push('cli');
        done(output === null ? new Error('unavailable') : null, output);
      },
      discoverWindowsServers() { calls.push('discover'); return [{ ports: [1234], csrf: 'fixture' }]; },
      postLanguageServer(port, csrf, method) {
        assert.equal(port, 1234);
        assert.equal(csrf, 'fixture');
        calls.push(method);
        if (method === 'GetUserStatus') return { userStatus: { planStatus: { planInfo: { planName: 'Pro' } } } };
        return { response: { groups: [{ displayName: 'Legacy', buckets: [{ window: 'weekly', remainingFraction: 1 }] }] } };
      }
    });
    assert.deepEqual(calls, ['cli', 'discover', 'RetrieveUserQuotaSummary', 'GetUserStatus']);
    assert.equal(result.groups[0].displayName, 'Legacy');
    assert.equal(result.planLabel, 'Pro');
  }
});

test('failed refresh preserves the observed snapshot until a fresh observation replaces it', () => {
  const good = normalizeQuotaResponse({ groups: [cliGroup] },
    { userStatus: { planStatus: { planInfo: { planName: 'Pro' } } } }, 1000);
  const bad = normalizeQuotaResponse(null, null, 2000);
  const stale = mergeQuotaSnapshot(good, bad, 3000);
  assert.deepEqual(stale, { ...good, checkedAt: 3000, updatedAt: new Date(3000).toISOString(),
    stale: true, queryOk: false, error: bad.error });
  assert.equal(mergeQuotaSnapshot(stale, bad, 4000).observedAt, 1000);
  assert.deepEqual(mergeQuotaSnapshot(stale, good, 5000), { ...good, stale: false, checkedAt: 5000 });
  assert.deepEqual(mergeQuotaSnapshot(null, bad, 3000), { ...bad, stale: false, checkedAt: 3000 });
});

test('atomic JSON write retries transient rename errors and leaves only the snapshot', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'agy-quota-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const target = path.join(dir, 'agy-status.json');
  writeAtomicJson(target, { previous: true });

  const errors = ['EBUSY', 'EPERM', 'EACCES'];
  let attempts = 0;
  writeAtomicJson(target, { ok: true }, {
    renameSync(from, to) {
      const code = errors[attempts++];
      if (code) throw Object.assign(new Error(code), { code });
      fs.renameSync(from, to);
    }
  });

  assert.equal(attempts, 4);
  assert.deepEqual(JSON.parse(fs.readFileSync(target, 'utf8')), { ok: true });
  assert.deepEqual(fs.readdirSync(dir), ['agy-status.json']);
});

test('atomic JSON write cleans up after an immediate or exhausted rename failure', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'agy-quota-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const target = path.join(dir, 'agy-status.json');
  writeAtomicJson(target, { previous: true });

  for (const [code, expectedAttempts] of [['ENOSPC', 1], ['EBUSY', 4]]) {
    const error = Object.assign(new Error(code), { code });
    let attempts = 0;
    assert.throws(() => writeAtomicJson(target, { ok: true }, {
      renameSync() {
        attempts++;
        throw error;
      }
    }), { code });
    assert.equal(attempts, expectedAttempts);
    assert.deepEqual(JSON.parse(fs.readFileSync(target, 'utf8')), { previous: true });
    assert.deepEqual(fs.readdirSync(dir), ['agy-status.json']);
  }
});

test('normalizeQuotaResponse rejects null, empty string, and boolean remainingFraction', () => {
  const res = normalizeQuotaResponse({
    groups: [
      {
        displayName: 'Bad Pool',
        buckets: [
          { window: '5h', bucketId: 'b1-5h', remainingFraction: null },
          { window: 'weekly', bucketId: 'b2-weekly', remainingFraction: '' },
          { window: '5h', bucketId: 'b3-5h', remainingFraction: false },
          { window: 'weekly', bucketId: 'b4-weekly', remainingFraction: [] }
        ]
      }
    ]
  }, null, 1794645766000);

  assert.equal(res.ok, false);
  assert.equal(res.queryOk, false);
  assert.equal(res.groups.length, 0);
});

test('normalizeQuotaResponse distinguishes 5h, weekly, daily, and unknown periods without defaulting unknown to weekly', () => {
  const res = normalizeQuotaResponse({
    groups: [
      {
        displayName: 'Mixed Windows',
        buckets: [
          { window: '5h', bucketId: 'g-5h', remainingFraction: 0.9 },
          { window: 'weekly', bucketId: 'g-weekly', remainingFraction: 0.75 },
          { window: 'daily', bucketId: 'g-daily', displayName: '每日重置', remainingFraction: 0.5 },
          { window: 'monthly', bucketId: 'g-custom', displayName: '每月總額度', remainingFraction: 0.8 },
          { window: '5h', bucketId: 'g-str', remainingFraction: '0.25' }
        ]
      }
    ]
  }, { userStatus: { planStatus: { planInfo: { planName: 'Pro' } } } }, 1794645766000);

  assert.equal(res.ok, true);
  assert.equal(res.plan, 'Pro');
  assert.equal(res.groups.length, 1);
  const wins = res.groups[0].windows;
  assert.equal(wins.length, 5);
  assert.deepEqual(wins[0].minutes, 300);
  assert.deepEqual(wins[1].minutes, 10080);
  assert.deepEqual(wins[2].minutes, 1440);
  assert.equal(wins[2].label, '每日重置');
  assert.equal(wins[3].minutes, null);
  assert.equal(wins[3].label, '每月總額度');
  assert.equal(wins[4].remaining, 25);
});
