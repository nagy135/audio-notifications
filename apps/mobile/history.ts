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

export type Thread = {
  key: string;
  title: string;
  color: string;
  messages: HistoryMessage[];
};
export type TimelineRow =
  | { kind: 'heading'; key: string; thread: Thread }
  | { kind: 'message'; key: string; thread: Thread; message: HistoryMessage; first: boolean; last: boolean };
export type Day = { key: string; at: number; data: TimelineRow[] };

export function timeline(messages: HistoryMessage[], query: string, collapsed: ReadonlySet<string>): Day[] {
  const days = new Map<number, Map<string, Thread>>();
  const palette = new Map<string, string>();
  // Assign colours in arrival order so moving a thread never changes its colour.
  for (let i = messages.length - 1; i >= 0; i--) {
    const id = messages[i].threadId;
    if (id && !palette.has(id)) palette.set(id, colors[palette.size % colors.length]);
  }
  const filter = query.trim().toLocaleLowerCase();
  // Native storage returns newest first. The first occurrence determines group order.
  for (const message of messages) {
    const { receivedAt, threadId, threadTitle, text } = message;
    if (filter && ![threadTitle, text, threadId].some((value) => value?.toLocaleLowerCase().includes(filter)))
      continue;
    const day = dayOf(receivedAt);
    let groups = days.get(day);
    if (!groups) {
      groups = new Map();
      days.set(day, groups);
    }
    const key = threadId ? `${day}:thread:${threadId}` : `${day}:single:${message.id}`;
    let thread = groups.get(key);
    if (!thread) {
      thread = {
        key,
        title: threadTitle || 'Message',
        color: threadId ? palette.get(threadId)! : '#b5c3d2',
        messages: [],
      };
      groups.set(key, thread);
    }
    thread.messages.push(message);
  }
  return Array.from(days, ([day, groups]) => {
    const data: TimelineRow[] = [];
    for (const thread of groups.values()) {
      if (thread.messages[0].threadId) {
        data.push({ kind: 'heading', key: thread.key, thread });
        if (!filter && collapsed.has(thread.key)) continue;
      }
      thread.messages.forEach((message, index) => {
        data.push({
          kind: 'message',
          key: message.id,
          message,
          thread,
          first: index === 0,
          last: index === thread.messages.length - 1,
        });
      });
    }
    return { key: String(day), at: data[0].thread.messages[0].receivedAt, data };
  });
}
