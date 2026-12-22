import type { HistoryMessage } from './modules/audio-listener/src/AudioListenerModule';

const colors = ['#b7f36b', '#86c5ff', '#beaff6', '#83d5c6', '#efbd83', '#f7a9c5'];
const dateFormat = new Intl.DateTimeFormat('en-GB', { weekday: 'short', day: 'numeric', month: 'short' });
const clock = new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

export function displayText({ text, threadTitle }: HistoryMessage) {
  if (!threadTitle) return text;
  const prefix = `${threadTitle} update,`;
  return text.startsWith(prefix) ? text.slice(prefix.length).trimStart() || text : text;
}

export function timeOf(at: number) {
  return clock.format(at);
}

// Count local calendar days even across daylight saving changes.
export function dayOf(at: number) {
  const d = new Date(at);
  return Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000;
}

export function dateLabel(at: number, today: number) {
  const days = today - dayOf(at);
  const date = dateFormat.format(at);
  const year = new Date(at).getFullYear();
  const exact = year === new Date(today * 86400000).getUTCFullYear() ? date : `${date} ${year}`;
  if (days < 0) return { exact, age: '' };
  if (days === 0) return { exact, age: 'Today' };
  if (days === 1) return { exact, age: 'Yesterday' };
  if (days % 7 === 0) return { exact, age: days === 7 ? '1 week ago' : `${days / 7} weeks ago` };
  return { exact, age: `${days} days ago` };
}

export type Mode = 'Project' | 'Thread' | 'Arrival';
type Thread = { title: string; color: string };
type Entry = { message: HistoryMessage; thread: Thread };
export type TimelineRow =
  | { kind: 'heading'; key: string; title: string; subtitle?: string; color: string; count: number; at: number }
  | (Entry & { kind: 'message'; key: string; first: boolean; last: boolean });
export type Day = { key: string; at: number; data: TimelineRow[] };

export function timeline(messages: HistoryMessage[], query: string, collapsed: ReadonlySet<string>, mode: Mode) {
  const days = new Map<number, Map<string, Entry[]>>();
  const palette = new Map<string, string>();
  const projects = new Map<string, HistoryMessage>();
  // Keep colors stable. A later delivery can identify older messages from the same thread.
  for (let i = messages.length - 1; i >= 0; i--) {
    const m = messages[i];
    if (!m.threadId) continue;
    if (!palette.has(m.threadId)) palette.set(m.threadId, colors[palette.size % colors.length]);
    if (m.projectName) projects.set(m.threadId, m);
  }
  const filter = query.trim().toLocaleLowerCase();
  // Native storage returns newest first. The first occurrence determines group order.
  for (const original of messages) {
    const known = original.threadId && projects.get(original.threadId);
    const message = !original.projectName && known
      ? { ...original, projectId: known.projectId, projectName: known.projectName }
      : original;
    const { receivedAt, threadId, threadTitle, text, projectId, projectName } = message;
    if (filter && ![threadTitle, text, threadId, projectName].some((v) => v?.toLocaleLowerCase().includes(filter)))
      continue;
    const day = dayOf(receivedAt);
    let groups = days.get(day);
    if (!groups) {
      groups = new Map();
      days.set(day, groups);
    }
    const key = mode === 'Project'
      ? day + ':project:' + (projectId ? 'id:' + projectId : projectName ? 'name:' + projectName : 'unknown')
      : mode === 'Thread' && threadId ? day + ':thread:' + threadId : day + ':single:' + message.id;
    const thread = { title: threadTitle || 'Message', color: palette.get(threadId ?? '') ?? '#b5c3d2' };
    const entries = groups.get(key);
    if (entries) entries.push({ message, thread });
    else groups.set(key, [{ message, thread }]);
  }
  return Array.from(days, ([day, groups]) => {
    const data: TimelineRow[] = [];
    for (const [key, entries] of groups) {
      const { thread, message } = entries[0];
      const project = mode === 'Project';
      if (project || (mode === 'Thread' && message.threadId)) {
        data.push({
          kind: 'heading', key, count: entries.length, at: message.receivedAt,
          title: project ? message.projectName ?? 'No project' : thread.title,
          subtitle: project ? undefined : message.projectName ?? undefined,
          color: project ? '#f2f4f8' : thread.color,
        });
        if (!filter && collapsed.has(key)) continue;
      }
      entries.forEach((entry, index) => data.push({
        ...entry, kind: 'message', key: entry.message.id, first: project || index === 0,
        last: project || index === entries.length - 1,
      }));
    }
    const first = data[0];
    return { key: String(day), at: first.kind === 'heading' ? first.at : first.message.receivedAt, data };
  });
}
