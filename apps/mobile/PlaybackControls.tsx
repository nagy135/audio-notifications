import { useEffect, useRef, useState } from 'react';
import { AppState, Pressable, StyleSheet, Text, View } from 'react-native';
import Listener, { type PlaybackControl } from './modules/audio-listener/src/AudioListenerModule';
import Icon from './Icon';

type Request = { control: PlaybackControl; value: boolean };

export default function PlaybackControls({ running, connected }: { running: boolean; connected: boolean }) {
  const [mac, setMac] = useState(() => Listener.playback());
  const [pending, setPending] = useState(false);
  const [error, setError] = useState('');
  const request = useRef<Request | null>(null);

  function finish(message = '') {
    request.current = null;
    setPending(false);
    setError(message);
  }

  useEffect(() => {
    function refresh() {
      const current = Listener.playback();
      setMac(current);
      const sent = request.current;
      if (!current || !sent) finish();
      else finish(current[sent.control] === sent.value ? '' : 'Mac settings changed. Try again.');
    }
    const sub = Listener.addListener('onPlaybackChange', refresh);
    const app = AppState.addEventListener('change', state => {
      if (state === 'active') setMac(Listener.playback());
    });
    refresh();
    return () => { sub.remove(); app.remove(); };
  }, []);

  useEffect(() => {
    if (!pending) return;
    const timeout = setTimeout(() => finish('No reply from Mac. Try again.'), 5000);
    return () => clearTimeout(timeout);
  }, [pending]);

  async function change(control: PlaybackControl) {
    if (!mac || request.current) return;
    const sent = { control, value: !mac[control] };
    request.current = sent;
    setPending(true);
    setError('');
    try {
      await Listener.setPlayback(control, sent.value, mac.revision);
    } catch {
      if (request.current === sent) finish('Could not update Mac. Try again.');
    }
  }

  const route = !running ? 'Start listening to control your Mac' :
    !mac ? (connected ? 'Mac offline' : 'Connecting…') :
    mac.paused ? 'Android only · Mac paused' :
    mac.locked ? 'Android only · Mac locked' :
    mac.macOnly ? 'Mac only while unlocked' : 'Mac and Android';

  function button(control: PlaybackControl, icon: 'speakerOff' | 'laptop', label: string) {
    const active = mac?.[control] ?? false;
    const disabled = !running || !mac || pending;
    return (
      <Pressable accessibilityRole="button" accessibilityLabel={control === 'paused' ? label + ' Mac' : label}
        accessibilityState={{ selected: active, disabled }} disabled={disabled} onPress={() => change(control)}
        style={({ pressed }) => [s.button, active && s.active, (!mac || pressed) && s.dim]}>
        <Icon name={icon} color={active ? '#ffffff' : '#c6d0dc'} size={19} />
        <Text style={s.label}>{label}</Text>
      </Pressable>
    );
  }

  return (
    <View style={s.container}>
      <View style={s.row}>
        {button('paused', 'speakerOff', mac?.paused ? 'Resume' : 'Pause')}
        {button('macOnly', 'laptop', 'Mac only')}
      </View>
      <Text accessibilityLiveRegion="polite" style={[s.route, !!error && s.error]}>
        {error || (pending ? 'Updating Mac…' : route)}
      </Text>
    </View>
  );
}

const s = StyleSheet.create({
  container: { paddingHorizontal: 18, gap: 7, paddingBottom: 8 },
  row: { flexDirection: 'row', gap: 10 },
  button: { flex: 1, flexDirection: 'row', gap: 8, minHeight: 46, paddingVertical: 8,
    borderRadius: 12, backgroundColor: '#25303a', alignItems: 'center', justifyContent: 'center' },
  active: { backgroundColor: '#3465bb' },
  dim: { opacity: 0.5 },
  label: { color: '#f2f4f8', fontWeight: '600', fontSize: 14 },
  route: { color: '#aeb9c6', fontSize: 13, textAlign: 'center' },
  error: { color: '#edbc83' },
});
