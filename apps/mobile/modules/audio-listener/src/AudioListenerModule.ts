import { NativeModule, requireNativeModule } from 'expo';
export type HistoryMessage = {
  seq: number; id: string; receivedAt: number; text: string;
  threadId: string | null; threadTitle: string | null;
  projectId: string | null; projectName: string | null;
};
export type ListenerStatus = {
  historyRevision: number; waveFinEnabled: boolean;
  paired: boolean; running: boolean; state: string; lastText: string;
  lastAt: number; serverUrl: string; needsPairing: boolean; batteryExempt: boolean; speechEngine: string;
  speechBusy: boolean; useKokoro: boolean; kokoroVoice: string; lastVoice: string;
  connectionError: string; connectionErrorAt: number;
};
export type SpeechVoice = { id: string; language: string; label: string; online: boolean };
export type VoiceCatalogue = {
  engineId: string; engineLabel: string; selectedEngine: string; selectedVoice: string;
  voices: SpeechVoice[];
};
export type KokoroCatalogue = {
  enabled: boolean; available: boolean;
  voices: { id: string; name: string; description: string }[];
};
export type PlaybackState = { revision: string; paused: boolean; macOnly: boolean; locked: boolean };
export type PlaybackControl = 'paused' | 'macOnly';
declare class AudioListenerModule extends NativeModule<{ onPlaybackChange: () => void }> {
  playback(): PlaybackState | null;
  setPlayback(control: PlaybackControl, value: boolean, revision: string): Promise<void>;
  kokoroVoices(): Promise<KokoroCatalogue>;
  setKokoroVoice(voice: string): void;
  setUseKokoro(enabled: boolean): void;
  testFallbackSpeech(): void;
  voices(): Promise<VoiceCatalogue>;
  setVoice(engineId: string, name: string): Promise<void>;
  status(): ListenerStatus;
  replay(id: string, text: string): Promise<void>;
  stopReplay(): Promise<void>;
  historySince(after: number): Promise<HistoryMessage[]>;
  pair(url: string, code: string): Promise<void>;
  start(): void; stop(): void; testSpeech(): void;
  waveFinSettings(): void; batterySettings(): void; speechSettings(): void;
}
export default requireNativeModule<AudioListenerModule>('AudioListener');
