import { memo, useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  BackHandler,
  Modal,
  Pressable,
  ScrollView,
  SectionList,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import Listener, { type HistoryMessage } from './modules/audio-listener/src/AudioListenerModule';
import { dateLabel, displayText, timeOf, timeline, type Day, type TimelineRow } from './history';
import Icon from './Icon';

type Selection = Extract<TimelineRow, { kind: 'message' }>;

function Detail({ row, today, dismiss }: { row: Selection; today: number; dismiss: () => void }) {
  const { thread, message } = row;
  const { exact, age } = dateLabel(message.receivedAt, today);
  const insets = useSafeAreaInsets();
  const [playing, setPlaying] = useState(false);
  const [error, setError] = useState('');
  const pending = useRef(false);

  useEffect(
    () => () => {
      if (pending.current) void Listener.stopReplay();
    },
    [],
  );

  async function replay() {
    if (pending.current) {
      await Listener.stopReplay();
      return;
    }
    pending.current = true;
    setPlaying(true);
    setError('');
    try {
      await Listener.replay(message.id, message.text);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not replay this message.');
    } finally {
      pending.current = false;
      setPlaying(false);
    }
  }
  return (
    <Modal transparent animationType="fade" onRequestClose={dismiss}>
      <View style={s.overlay}>
        <Pressable style={StyleSheet.absoluteFill} onPress={dismiss} accessibilityLabel="Dismiss message" />
        <View style={[s.sheet, { paddingBottom: insets.bottom + 22 }]}>
          <View style={s.row}>
            {!!message.threadId && <Icon name="thread" color={thread.color} size={19} />}
            <Text style={[s.detailTitle, { color: thread.color }]}>{thread.title}</Text>
            <Pressable
              style={s.icon}
              onPress={dismiss}
              accessibilityRole="button"
              accessibilityLabel="Close message"
            >
              <Icon name="close" />
            </Pressable>
          </View>
          <Text style={s.meta}>{[exact, timeOf(message.receivedAt), age].filter(Boolean).join(' · ')}</Text>
          <ScrollView style={s.body}>
            <Text selectable style={s.full}>
              {displayText(message)}
            </Text>
          </ScrollView>
          {!!error && (
            <Text accessibilityLiveRegion="polite" style={s.error}>
              {error}
            </Text>
          )}
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={playing ? 'Stop replay' : 'Replay message'}
            onPress={replay}
            style={({ pressed }) => [s.replay, { backgroundColor: thread.color, opacity: pressed ? 0.75 : 1 }]}
          >
            <Icon name={playing ? 'stop' : 'replay'} color="#101419" size={19} />
            <Text style={s.replayLabel}>{playing ? 'Stop replay' : 'Replay'}</Text>
          </Pressable>
          {!!message.threadId && (
            <Text selectable style={s.meta}>
              Thread ID {message.threadId}
            </Text>
          )}
        </View>
      </View>
    </Modal>
  );
}

function MessageHistory({ revision, today }: { revision: number; today: number }) {
  const [messages, setMessages] = useState<HistoryMessage[] | null>(null);
  const newest = useRef(0);
  const [retry, setRetry] = useState(0);
  const [failed, setFailed] = useState(false);
  const [search, setSearch] = useState(false);
  const [query, setQuery] = useState('');
  const [selected, setSelected] = useState<Selection | null>(null);
  const [collapsed, setCollapsed] = useState(new Set<string>());
  const list = useRef<SectionList<TimelineRow, Day>>(null);
  const sections = useMemo(() => timeline(messages ?? [], query, collapsed), [messages, query, collapsed]);

  useEffect(() => {
    let current = true;
    Listener.historySince(newest.current)
      .then((incoming) => {
        if (!current) return;
        if (incoming.length) newest.current = incoming[0].seq;
        setMessages((previous) => [...incoming, ...(previous ?? [])]);
        setFailed(false);
      })
      .catch(() => {
        if (current) setFailed(true);
      });
    return () => {
      current = false;
    };
  }, [revision, retry]);

  function closeSearch() {
    setSearch(false);
    setQuery('');
  }
  useEffect(() => {
    if (!search) return;
    const sub = BackHandler.addEventListener('hardwareBackPress', () => {
      closeSearch();
      return true;
    });
    return () => sub.remove();
  }, [search]);

  function toggle(key: string) {
    setCollapsed((previous) => {
      const next = new Set(previous);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  }

  function renderItem({ item }: { item: TimelineRow }) {
    const { thread } = item;
    if (item.kind === 'heading') {
      const count = thread.messages.length;
      const folded = !query.trim() && collapsed.has(thread.key);
      return (
        <Pressable
          accessibilityRole="button"
          accessibilityState={{ expanded: !folded }}
          disabled={!!query.trim()}
          onPress={() => toggle(thread.key)}
          style={s.heading}
        >
          <Icon name="thread" color={thread.color} size={17} />
          <Text numberOfLines={1} style={[s.name, { color: thread.color }]}>
            {thread.title}
          </Text>
          <Text style={s.count}>
            {folded && timeOf(thread.messages[0].receivedAt) + ' · '}
            {count} {count === 1 ? 'message' : 'messages'}
          </Text>
          {!query.trim() && <Icon name={folded ? 'down' : 'up'} size={16} />}
        </Pressable>
      );
    }
    const { message, first, last } = item;
    const color = { backgroundColor: thread.color };
    return (
      <Pressable
        accessibilityRole="button"
        onPress={() => setSelected(item)}
        android_ripple={{ color: '#28313a' }}
        style={s.message}
      >
        <Text style={s.time}>{timeOf(message.receivedAt)}</Text>
        <View style={s.rail}>
          {!first && <View style={[s.line, color, { top: 0, height: 12 }]} />}
          {!last && <View style={[s.line, color, { top: 24, bottom: 0 }]} />}
          <View style={[s.dot, color]} />
        </View>
        <Text numberOfLines={2} style={s.preview}>
          {displayText(message)}
        </Text>
      </Pressable>
    );
  }

  return (
    <View style={s.container}>
      <View style={s.titleBar}>
        {search ? (
          <TextInput
            autoFocus
            accessibilityLabel="Search messages"
            placeholder="Search messages"
            placeholderTextColor="#a5b1bf"
            value={query}
            onChangeText={(value) => {
              list.current?.getScrollResponder()?.scrollTo({ y: 0, animated: false });
              setQuery(value);
            }}
            style={s.input}
          />
        ) : (
          <Text style={s.title}>Messages</Text>
        )}
        <Pressable
          accessibilityRole="button"
          style={s.icon}
          accessibilityLabel={search ? 'Close search' : 'Search messages'}
          onPress={search ? closeSearch : () => setSearch(true)}
        >
          <Icon name={search ? 'close' : 'search'} size={22} />
        </Pressable>
      </View>
      {failed && (
        <Pressable onPress={() => setRetry((n) => n + 1)}>
          <Text style={s.empty}>Could not load messages. Tap to retry.</Text>
        </Pressable>
      )}
      <SectionList<TimelineRow, Day>
        ref={list}
        sections={sections}
        keyExtractor={(item) => item.key}
        stickySectionHeadersEnabled
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        contentContainerStyle={s.list}
        renderItem={renderItem}
        renderSectionHeader={({ section }) => {
          const { exact, age } = dateLabel(section.at, today);
          return (
            <View style={s.date}>
              <Text accessibilityRole="header" style={s.exact}>
                {exact}
              </Text>
              <Text style={[s.age, { color: age === 'Today' ? '#b7f36b' : '#edbc83' }]}>{age}</Text>
            </View>
          );
        }}
        renderSectionFooter={() => <View style={{ height: 14 }} />}
        ListEmptyComponent={
          failed ? null : messages === null ? (
            <ActivityIndicator color="#b7f36b" />
          ) : (
            <Text style={s.empty}>
              {query.trim() ? 'No matching messages.' : 'No messages yet. New notifications will appear here.'}
            </Text>
          )
        }
      />
      {selected && <Detail row={selected} today={today} dismiss={() => setSelected(null)} />}
    </View>
  );
}

export default memo(MessageHistory);

const s = StyleSheet.create({
  container: { flex: 1 },
  row: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  titleBar: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 18, minHeight: 52, gap: 10 },
  title: { flex: 1, color: '#f2f4f8', fontWeight: '700', fontSize: 31, letterSpacing: -1.2 },
  input: {
    flex: 1,
    backgroundColor: '#1b232b',
    borderRadius: 12,
    color: '#f2f4f8',
    fontSize: 16,
    paddingHorizontal: 12,
    paddingVertical: 9,
  },
  icon: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center', marginRight: -12 },
  list: { paddingHorizontal: 18, paddingBottom: 30 },
  date: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingVertical: 12,
    backgroundColor: '#101419',
    borderBottomWidth: 1,
    borderColor: '#303a44',
  },
  exact: { fontSize: 17, fontWeight: '600', letterSpacing: -0.3, color: '#f2f4f8' },
  age: { fontSize: 13, fontWeight: '500' },
  heading: { flexDirection: 'row', alignItems: 'center', minHeight: 48, gap: 8, paddingVertical: 10 },
  name: { flex: 1, fontSize: 15, fontWeight: '600' },
  count: { fontSize: 12, color: '#a5b1bf' },
  message: { flexDirection: 'row', gap: 7, minHeight: 46 },
  time: { color: '#aab7c4', fontVariant: ['tabular-nums'], fontSize: 13, lineHeight: 21, paddingVertical: 8 },
  rail: { width: 16, alignItems: 'center' },
  line: { position: 'absolute', width: 1.5, opacity: 0.6 },
  dot: { width: 8, height: 8, borderRadius: 4, marginTop: 14 },
  preview: { flex: 1, color: '#edf2f7', fontSize: 15, lineHeight: 21, paddingVertical: 8 },
  empty: { fontSize: 15, lineHeight: 23, color: '#a5b1bf', paddingVertical: 22 },
  overlay: { flex: 1, backgroundColor: '#03060ab8', justifyContent: 'flex-end' },
  sheet: {
    paddingHorizontal: 20,
    paddingTop: 14,
    maxHeight: '85%',
    borderTopLeftRadius: 26,
    borderTopRightRadius: 26,
    backgroundColor: '#202932',
  },
  detailTitle: { flex: 1, fontWeight: '600', fontSize: 18, letterSpacing: -0.4 },
  meta: { color: '#b3c0cd', fontSize: 13, lineHeight: 20 },
  replay: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 8,
    minHeight: 48,
    borderRadius: 14,
    marginBottom: 12,
  },
  replayLabel: { fontSize: 16, fontWeight: '600', color: '#101419' },
  error: { color: '#edbc83', lineHeight: 20, marginBottom: 12 },
  body: { marginVertical: 20, flexShrink: 1 },
  full: { fontSize: 17, lineHeight: 26, color: '#f2f4f8' },
});
