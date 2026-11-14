import test from 'node:test';
import assert from 'node:assert/strict';
import { normalizeQuotaResponse } from '../runtime/agy-quota.mjs';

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
