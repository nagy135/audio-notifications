import Svg, { Path } from 'react-native-svg';

const paths = {
  folder: 'M3 7V5a1 1 0 0 1 1-1h5l2 3h9a1 1 0 0 1 1 1v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z',
  clock: 'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0 M12 7v5l3 2',
  replay: 'M3 4v6h6 M3.5 10a8.6 8.6 0 1 1 1 7',
  stop: 'M6 6h12v12H6z',
  wave: 'M2 10v4m4-8v12m4-15v18m4-13v8m4-11v14m4-9v4',
  speakerOff: 'M3 3l18 18 M9 9H3v6h4l5 4v-7 M12 7V5l-1 1 M16 9a5 5 0 0 1 1 3 M19 6a9 9 0 0 1 1.5 9',
  laptop: 'M4 16V6a1 1 0 0 1 1-1h14a1 1 0 0 1 1 1v10 M2 17h20l-1 2H3z',
  paused: 'M8 5v14m8-14v14',
  settings:
    'M10 2h4l.7 2.7 2.2 1.2 2.7-.7 2 3.5-2 2V13l2 2.1-2 3.6-2.7-.8-2.2 1.3L14 22h-4l-.8-2.8-2.2-1.3-2.7.8-2-3.6 2-2.1v-2.3l-2-2 2-3.5 2.7.7 2.2-1.2Z M15.4 12a3.4 3.4 0 1 1-6.8 0 3.4 3.4 0 1 1 6.8 0',
  search: 'M20 20l-5-5 M17 10.5a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0',
  thread:
    'M6 3v12 M18 9a7 7 0 0 1-7 7H6 M8.7 18.5a2.7 2.7 0 1 1-5.4 0 2.7 2.7 0 1 1 5.4 0 M20.7 6a2.7 2.7 0 1 1-5.4 0 2.7 2.7 0 1 1 5.4 0',
  close: 'M6 6l12 12M6 18L18 6',
  up: 'M6 15l6-6 6 6',
  down: 'M6 9l6 6 6-6',
};

export default function Icon({
  name,
  color = '#c6d0dc',
  size = 21,
}: {
  name: keyof typeof paths;
  color?: string;
  size?: number;
}) {
  return (
    <Svg width={size} height={size} viewBox="0 0 24 24">
      <Path
        d={paths[name]}
        stroke={color}
        fill="none"
        strokeWidth={1.8}
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </Svg>
  );
}
