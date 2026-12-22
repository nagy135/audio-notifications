import { test } from 'node:test';
import assert from 'node:assert/strict';
import { dateLabel, dayOf, displayText, timeline as grouped } from '../history.ts';

const timeline = (...args) => grouped(...args, 'Thread');
const today = new Date(2026, 11, 15, 14).getTime();
const earlier = new Date(2026, 11, 1, 14).getTime();
function message(seq, threadId, receivedAt = today, text = 'Test') {
  return { seq, id: String(seq), threadId, threadTitle: threadId ? 'Build' : null, receivedAt, text };
}

test('display hides only the matching spoken prefix and keeps the original for replay', () => {
  const item = message(1, 'first', today, 'Build update,  Tests passed.');
  assert.equal(displayText(item), 'Tests passed.');
  assert.equal(item.text, 'Build update,  Tests passed.');
  assert.equal(displayText({ ...item, threadTitle: null }), item.text);
  for (const text of ['Other update, Tests passed.', 'Build again.', 'New Build update, ready.', 'Build update,']) {
    assert.equal(displayText({ ...item, text }), text);
  }
});

const sample = [message(4, 'first'), message(3, 'second'), message(2, 'first'), message(1, 'first', earlier)];
const ids = (section) => section.data.filter((row) => row.kind === 'message').map((row) => row.message.seq);

test('interleaved threads with identical titles reorder as groups, with stable colours', () => {
  const [day, old] = timeline(sample, '', new Set());
  assert.deepEqual(ids(day), [4, 2, 3]);
  assert.deepEqual(ids(old), [1]);
  const [updated] = timeline([message(5, 'second'), ...sample], '', new Set());
  assert.deepEqual(ids(updated), [5, 3, 4, 2]);
  assert.equal(updated.data[0].color, day.data[3].color);
  assert.equal(day.data[0].color, old.data[0].color);
  assert.notEqual(day.data[0].color, updated.data[0].color);
  assert.deepEqual(
    day.data.slice(1, 3).map((r) => [r.first, r.last]),
    [
      [true, false],
      [false, true],
    ],
  );
});

test('collapsing a thread affects only that day, search includes hidden messages', () => {
  const key = timeline(sample, '', new Set())[0].data[0].key;
  const collapsed = new Set([key]);
  const [day, old] = timeline(sample, '', collapsed);
  assert.deepEqual(ids(day), [3]);
  assert.deepEqual(ids(old), [1]);
  assert.deepEqual(ids(timeline(sample, ' Build ', collapsed)[0]), [4, 2, 3]);
  assert.deepEqual(ids(timeline(sample, 'FIRST', collapsed)[0]), [4, 2]);
  assert.deepEqual(timeline(sample, 'missing', collapsed), []);
});

test('unthreaded messages stay independent and searchable', () => {
  const input = [message(2, null), message(1, null, today, 'Another notification')];
  const [day] = timeline(input, '', new Set());
  assert.ok(day.data.every((row) => row.kind === 'message' && row.first && row.last));
  assert.deepEqual(ids(timeline(input, 'another', new Set())[0]), [1]);
});

test('local dates show age across midnight, daylight saving changes and years', () => {
  assert.equal(dateLabel(earlier, dayOf(today)).age, '2 weeks ago');
  assert.equal(dateLabel(today, dayOf(today)).age, 'Today');
  const end = new Date(2026, 9, 25, 0, 1).getTime();
  assert.equal(dateLabel(end, dayOf(new Date(2026, 9, 26, 23).getTime())).age, 'Yesterday');
  assert.match(dateLabel(today, dayOf(new Date(2027, 0, 1).getTime())).exact, /2026/);
});

test('project, thread and arrival preserve context, color and receipt order', () => {
  const rows = [
    { ...message(5, 'a'), projectId: 'p', projectName: 'Audio' },
    { ...message(4, 'b'), projectId: 'q', projectName: 'Other' },
    { ...message(3, 'c'), projectId: 'p', projectName: 'Audio' },
    message(2, 'a'), message(1, null),
  ];
  const [project] = grouped(rows, '', new Set(), 'Project');
  assert.deepEqual(ids(project), [5, 3, 2, 4, 1]);
  assert.deepEqual(project.data.filter(r => r.kind === 'heading').map(r => r.title), ['Audio', 'Other', 'No project']);
  const folded = new Set([project.data[0].key]);
  assert.deepEqual(ids(grouped(rows, '', folded, 'Project')[0]), [4, 1]);
  assert.deepEqual(ids(grouped(rows, 'AUDIO', folded, 'Project')[0]), [5, 3, 2]);
  const [thread] = grouped(rows, '', folded, 'Thread');
  assert.equal(thread.data[0].subtitle, 'Audio');
  assert.deepEqual(ids(thread), [5, 2, 4, 3, 1]);
  const [arrival] = grouped(rows, '', folded, 'Arrival');
  assert.deepEqual(ids(arrival), [5, 4, 3, 2, 1]);
  assert.ok(arrival.data.every(r => r.kind === 'message' && r.first && r.last));
  assert.equal(arrival.data[3].message.projectName, 'Audio');
  assert.equal(arrival.data[0].thread.color, project.data[1].thread.color);
});
