import { useEffect, useState } from 'react';
import { Alert, AppState, Modal, PermissionsAndroid, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View } from 'react-native';
import { StatusBar } from 'expo-status-bar';
import { nativeApplicationVersion, nativeBuildVersion } from 'expo-application';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import Listener from './modules/audio-listener/src/AudioListenerModule';
import Icon from './Icon';
import PlaybackControls from './PlaybackControls';
import MessageHistory from './MessageHistory';
import { dayOf } from './history';
import VoicePicker from './VoicePicker';
import KokoroPicker from './KokoroPicker';

export default function App() {
  const [status, setStatus] = useState(() => Listener.status());
  const [url, setUrl] = useState(status.serverUrl);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [settings, setSettings] = useState(!status.paired || status.needsPairing);
  const [editing, setEditing] = useState(!status.paired || status.needsPairing);
  const refresh = () => setStatus(Listener.status());
  useEffect(() => {
    const timer = setInterval(refresh, 1000);
    const sub = AppState.addEventListener('change', state => { if (state === 'active') refresh(); });
    return () => { clearInterval(timer); sub.remove(); };
  }, []);
  async function run(action: () => void | Promise<void>) {
    setBusy(true);
    try { await action(); refresh(); } catch (e) { Alert.alert('Audio Notifications', e instanceof Error ? e.message : String(e)); }
    finally { setBusy(false); }
  }
  async function start() {
    if (Platform.OS === 'android' && Number(Platform.Version) >= 33) {
      const result = await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.POST_NOTIFICATIONS);
      if (result !== PermissionsAndroid.RESULTS.GRANTED) {
        Alert.alert('Allow notifications', 'Enable notifications in Android app settings so you can see and stop the background listener.');
        return;
      }
    }
    Listener.start();
  }
  const connected = status.state === 'Listening' || status.state.startsWith('Speaking') || status.state.startsWith('Preparing');
  const openSettings = () => setSettings(true);
  const closeSettings = () => { setCode(''); setEditing(!status.paired || status.needsPairing); setSettings(false); };
  const accent = connected ? '#b7f36b' : status.running ? '#edbc83' : '#c6d0dc';
  return <SafeAreaProvider><SafeAreaView style={s.page}>
    <StatusBar style="light" />
    <View style={s.top}>
      <Pressable accessibilityRole="button" accessibilityLabel={!status.paired ? 'Pair this phone' : status.running ? 'Stop listening' : 'Start listening'}
        style={s.live} disabled={busy} onPress={!status.paired ? openSettings : () => run(status.running ? () => Listener.stop() : start)}>
        <Icon name={status.running ? 'wave' : 'paused'} color={accent} size={19} />
        <Text style={[s.liveText, { color: accent }]} numberOfLines={1}>
          {!status.paired ? 'Pair this phone' : status.running ? status.state : 'Start listening'}
        </Text>
      </Pressable>
      <Pressable accessibilityRole="button" accessibilityLabel="Listener settings" onPress={openSettings} style={s.icon}><Icon name="settings" /></Pressable>
    </View>
    {status.running && !!status.connectionError && <Pressable onPress={openSettings}>
      <Text style={s.warning} numberOfLines={2}>{status.connectionError}</Text>
    </Pressable>}
    {status.paired && <PlaybackControls running={status.running} connected={connected} />}
    <MessageHistory revision={status.historyRevision} today={dayOf(Date.now())} />
    <Modal visible={settings} animationType="slide" onRequestClose={closeSettings}>
      <SafeAreaView style={s.page}>
        <View style={s.top}>
          <View style={s.settingsHeading}>
            <Text style={s.title}>{status.paired ? 'Listener settings' : 'Pair this phone'}</Text>
            <Text selectable style={s.hint}>Version {nativeApplicationVersion} · Build {nativeBuildVersion}</Text>
          </View>
          <Pressable accessibilityRole="button" accessibilityLabel="Close settings" style={s.icon} onPress={closeSettings}><Icon name="close" /></Pressable>
        </View>
        <ScrollView contentContainerStyle={s.content} keyboardShouldPersistTaps="handled">
          {status.paired && <>
            <View style={s.card}>
              <View style={s.statusRow}><View style={[s.dot, { backgroundColor: connected ? '#b7f36b' : '#8d95a3' }]} /><Text style={s.eyebrow}>{status.running ? 'LISTENER ACTIVE' : 'LISTENER PAUSED'}</Text></View>
              <Text accessibilityLiveRegion="polite" style={s.state}>{status.state}</Text>
              {!!status.connectionError && <View style={s.connectionIssue}>
                <Text style={s.issueText}>{status.connectionError}</Text>
                <Text style={s.hint}>{new Date(status.connectionErrorAt).toLocaleString()}</Text>
              </View>}
              <Text style={s.hint}>{status.running ? 'You can leave this screen or lock your phone.' : 'Start listening to hear incoming messages aloud.'}</Text>
              <Pressable accessibilityRole="button" disabled={!status.paired || busy} onPress={() => run(status.running ? () => Listener.stop() : start)} style={[s.primary, (!status.paired || busy) && s.disabled, status.running && s.stop]}>
                <Text style={[s.primaryText, status.running && { color: '#f2f4f8' }]}>{status.running ? 'Stop listening' : 'Start listening'}  {status.running ? 'Ⅱ' : '→'}</Text>
              </Pressable>
              {status.running && <Pressable accessibilityRole="button" onPress={() => run(() => Listener.testSpeech())} style={s.linkButton}><Text style={s.link}>Test voice ↗</Text></Pressable>}
            </View>
            <View style={s.section}>
              <Text style={s.noticeTitle}>Wave fin · {status.waveFinEnabled ? 'On' : 'Off'}</Text>
              <Text style={s.hint}>Tap the orange wave on the right edge to skip just the current voice notification, or T3 to open its thread. {status.waveFinEnabled ? 'Try it with Test voice.' : 'Select Audio Notifications and allow display over other apps.'}</Text>
              <Pressable accessibilityRole="button" onPress={() => run(() => Listener.waveFinSettings())} style={s.secondary}>
                <Text style={s.link}>{status.waveFinEnabled ? 'Manage display over other apps' : 'Enable Wave fin'} →</Text>
              </Pressable>
            </View>
            {!status.batteryExempt && <View style={s.notice}>
              <Text style={s.noticeTitle}>Let it listen while locked</Text>
              <Text style={s.hint}>Allow unrestricted battery use for reliable delivery with the screen off. Keep Tailscale connected and media volume audible.</Text>
              <Pressable accessibilityRole="button" onPress={() => run(() => Listener.batterySettings())} style={s.linkButton}><Text style={s.link}>Allow background listening →</Text></Pressable>
            </View>}
          </>}
          {editing && <View style={s.section}>
            <Text style={s.eyebrow}>CONNECT YOUR PHONE</Text>
            {status.needsPairing && <Text style={s.hint}>The notification server moved. Pair again with a new code, then start listening. Your history stays on this phone.</Text>}
            <Text style={s.label}>Server address</Text>
            <TextInput accessibilityLabel="Server address" value={url} onChangeText={setUrl} autoCapitalize="none" autoCorrect={false} keyboardType="url" style={s.input} editable={!status.running && !busy} />
            <Text style={s.label}>One-time pairing code</Text>
            <TextInput accessibilityLabel="Pairing code" value={code} onChangeText={setCode} autoCapitalize="characters" autoCorrect={false} maxLength={10} placeholder="XXXXXXXXXX" placeholderTextColor="#626d7c" style={s.input} editable={!status.running && !busy} />
            <Pressable accessibilityRole="button" disabled={busy || status.running || code.trim().length !== 10} onPress={() => run(async () => { await Listener.pair(url, code); setCode(''); setEditing(false); setSettings(false); })} style={[s.secondary, (busy || status.running || code.trim().length !== 10) && s.disabled]}><Text style={s.link}>{busy ? 'Connecting…' : 'Pair this phone →'}</Text></Pressable>
            {status.running && <Text style={s.hint}>Stop the listener before changing pairing.</Text>}
            {status.paired && <Pressable onPress={() => setEditing(false)} style={s.linkButton}><Text style={s.hint}>Cancel</Text></Pressable>}
          </View>}
          {status.paired && <>
            <KokoroPicker status={status} refresh={refresh} />
            <VoicePicker status={status} />
            <View style={s.footer}>
              <Pressable accessibilityRole="button" onPress={() => run(() => Listener.speechSettings())}><Text style={s.footerLink}>Voice settings</Text></Pressable>
              {status.paired && !editing && <Pressable accessibilityRole="button" onPress={() => setEditing(true)}><Text style={s.footerLink}>Change pairing</Text></Pressable>}
            </View>
            <Text style={s.fine}>Speech uses your media volume and current audio output. After a force-stop or phone restart, open the app and start listening again.</Text>
          </>}
        </ScrollView>
      </SafeAreaView>
    </Modal>
  </SafeAreaView></SafeAreaProvider>;
}
const s = StyleSheet.create({
  page: { flex: 1, backgroundColor: '#101419' }, content: { padding: 24, paddingTop: 18, paddingBottom: 32, gap: 24 },
  top: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingLeft: 18, paddingRight: 6, paddingTop: 6 },
  title: { color: '#f2f4f8', fontSize: 24, fontWeight: '600', letterSpacing: -0.6 },
  settingsHeading: { flex: 1, gap: 2, paddingLeft: 6, paddingTop: 6 },
  live: { flexDirection: 'row', alignItems: 'center', gap: 8, minHeight: 48, flexShrink: 1 },
  liveText: { fontSize: 14, fontWeight: '500', flexShrink: 1 },
  icon: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center' },
  warning: { color: '#edbc83', paddingHorizontal: 18, paddingBottom: 8 },
  card: { backgroundColor: '#1c242c', borderRadius: 24, padding: 24, borderWidth: 1, borderColor: '#303b45', gap: 16 }, statusRow: { flexDirection: 'row', gap: 8, alignItems: 'center' }, dot: { width: 7, height: 7, borderRadius: 4 }, eyebrow: { color: '#aeb9c6', fontSize: 10, letterSpacing: 2, fontWeight: '700' }, state: { color: '#f2f4f8', fontSize: 27, fontWeight: '500' }, hint: { color: '#9ba5b3', fontSize: 13, lineHeight: 20 },
  connectionIssue: { borderLeftWidth: 2, borderLeftColor: '#edba79', paddingLeft: 12, gap: 4 }, issueText: { color: '#edba79', fontSize: 13, lineHeight: 20 },
  primary: { backgroundColor: '#b7f36b', padding: 18, borderRadius: 14, alignItems: 'center', marginTop: 5 }, primaryText: { color: '#162211', fontSize: 16, fontWeight: '700' }, stop: { backgroundColor: '#303d48' }, disabled: { opacity: 0.4 }, link: { color: '#b7f36b', fontSize: 14, fontWeight: '600' }, linkButton: { alignItems: 'center', paddingVertical: 10 },
  notice: { borderLeftWidth: 2, borderLeftColor: '#b7f36b', paddingLeft: 16, gap: 8 }, noticeTitle: { color: '#e7ecdF', fontSize: 16, fontWeight: '600' }, section: { gap: 12 }, label: { color: '#c4cdd7', fontSize: 12 }, input: { color: '#f2f4f8', backgroundColor: '#1c242c', borderWidth: 1, borderColor: '#35404b', borderRadius: 12, padding: 14, fontSize: 14 }, secondary: { alignItems: 'center', borderWidth: 1, borderColor: '#596f42', padding: 16, borderRadius: 12 }, footer: { flexDirection: 'row', justifyContent: 'space-between', borderTopWidth: 1, borderTopColor: '#2a323c', paddingTop: 20 }, footerLink: { color: '#aab5c2', fontSize: 13, paddingVertical: 8 }, fine: { color: '#697687', fontSize: 11, lineHeight: 17, marginTop: -8 },
});
