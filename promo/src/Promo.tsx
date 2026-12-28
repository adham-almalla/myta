import React from 'react';
import {
  AbsoluteFill, Audio, Img, OffthreadVideo, Sequence, interpolate, interpolateColors, spring, staticFile,
  useCurrentFrame, useVideoConfig, Easing,
} from 'remotion';

// Timeline (60 fps)
// 120 BPM: beat = 30 frames. Cuts at 120, 420, 660, 900, 1080 (all on beats).
const S = {
  hook: [0, 130],
  importing: [110, 430],
  settings: [410, 670],
  features: [650, 910],
  devices: [890, 1090],
  end: [1070, 1380],
} as const;
export const DURATION = 1380;

const RED = '#F2474A', ORANGE = '#FF8A3D', PINK = '#E0408F', GREEN = '#34C759', TEAL = '#2EC4B6', VIOLET = '#5B4BFF';
const ease = Easing.bezier(0.22, 1, 0.36, 1);

const fonts = `
@font-face { font-family: Myta; font-weight: 400; src: url(${staticFile('BricolageMyta-Regular.ttf')}); }
@font-face { font-family: Myta; font-weight: 500; src: url(${staticFile('BricolageMyta-Medium.ttf')}); }
@font-face { font-family: Myta; font-weight: 600; src: url(${staticFile('BricolageMyta-SemiBold.ttf')}); }
@font-face { font-family: Myta; font-weight: 700; src: url(${staticFile('BricolageMyta-Bold.ttf')}); }
`;

const useWide = () => { const { width, height } = useVideoConfig(); return width > height; };

/** Fade + lift in, fade out at the end of a local sequence. */
const useInOut = (dur: number, inLen = 24, outLen = 20) => {
  const f = useCurrentFrame();
  const a = interpolate(f, [0, inLen], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease });
  const b = interpolate(f, [dur - outLen, dur], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  return Math.min(a, b);
};

// ---------- Background: black, drifting colour glow, film grain ----------
const Glow: React.FC = () => {
  const f = useCurrentFrame();
  const { width, height } = useVideoConfig();
  const done = interpolate(f, [285, 320], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const back = interpolate(f, [650, 700], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const mix = (warm: string, fresh: string, late: string) =>
    interpolateColors(back, [0, 1], [interpolateColors(done, [0, 1], [warm, fresh]), late]);
  const blobs = [
    { c: mix(RED, GREEN, VIOLET), x: 0.5, y: 0.42, r: 0.42, sx: 0.06, sy: 0.05, p: 0 },
    { c: mix(ORANGE, TEAL, PINK), x: 0.38, y: 0.5, r: 0.32, sx: 0.08, sy: 0.06, p: 2 },
    { c: mix(PINK, '#9BE15D', RED), x: 0.64, y: 0.36, r: 0.3, sx: 0.07, sy: 0.07, p: 4 },
  ];
  const s = Math.min(width, height);
  const intro = interpolate(f, [0, 70], [0, 1], { extrapolateRight: 'clamp', easing: ease });
  return (
    <AbsoluteFill style={{ background: '#000' }}>
      {blobs.map((b, i) => {
        const t = f / 60;
        const x = width * (b.x + b.sx * Math.sin(t * 0.55 + b.p));
        const y = height * (b.y + b.sy * Math.cos(t * 0.45 + b.p));
        const r = s * b.r * (0.85 + 0.15 * Math.sin(t * 0.7 + b.p)) * intro;
        return (
          <div key={i} style={{
            position: 'absolute', left: x - r, top: y - r, width: r * 2, height: r * 2, borderRadius: '50%',
            background: b.c, filter: `blur(${s * 0.11}px)`, opacity: 0.55,
          }} />
        );
      })}
      <Grain />
      <AbsoluteFill style={{ background: 'radial-gradient(ellipse at center, transparent 45%, rgba(0,0,0,0.75) 100%)' }} />
    </AbsoluteFill>
  );
};

const Grain: React.FC<{ opacity?: number }> = ({ opacity = 0.22 }) => {
  const f = useCurrentFrame();
  return (
    <AbsoluteFill style={{ mixBlendMode: 'overlay', opacity }}>
      <svg width="100%" height="100%">
        <filter id={`g${f % 6}`}>
          <feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves={2} seed={f % 6} stitchTiles="stitch" />
          <feColorMatrix type="saturate" values="0" />
        </filter>
        <rect width="100%" height="100%" filter={`url(#g${f % 6})`} />
      </svg>
    </AbsoluteFill>
  );
};

// ---------- Phone ----------
const SCREEN_RATIO = 2868 / 1320;
const Phone: React.FC<{ w: number; children: React.ReactNode; style?: React.CSSProperties }> = ({ w, children, style }) => {
  const h = w * SCREEN_RATIO;
  const bez = w * 0.032;
  const r = w * 0.135;
  return (
    <div style={{
      position: 'relative', width: w + bez * 2, height: h + bez * 2, borderRadius: r + bez, padding: bez,
      background: '#0a0a0b', boxSizing: 'border-box',
      boxShadow: `0 0 0 ${w * 0.004}px #3a3a3f, 0 0 0 ${w * 0.009}px #121214, 0 ${w * 0.08}px ${w * 0.25}px rgba(0,0,0,0.65)`,
      ...style,
    }}>
      <div style={{ position: 'relative', width: w, height: h, borderRadius: r, overflow: 'hidden', background: '#000' }}>
        {children}
        <div style={{
          position: 'absolute', top: w * 0.026, left: '50%', width: w * 0.29, height: w * 0.085,
          transform: 'translateX(-50%)', borderRadius: w, background: '#000',
        }} />
      </div>
    </div>
  );
};

const Clip: React.FC<{ from: number; rate?: number }> = ({ from, rate = 1 }) => (
  <OffthreadVideo src={staticFile('app.mp4')} startFrom={Math.round(from * 60)} playbackRate={rate} muted
    style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
);

// ---------- Type ----------
const T: React.FC<{ size: number; weight?: number; color?: string; style?: React.CSSProperties; children: React.ReactNode }> =
  ({ size, weight = 700, color = '#fff', style, children }) => (
    <div style={{ fontFamily: 'Myta', fontWeight: weight, fontSize: size, color, letterSpacing: '-0.035em', lineHeight: 1.02, ...style }}>
      {children}
    </div>
  );

/** Words rise in one by one from behind a mask. */
const Words: React.FC<{ text: string; size: number; delay?: number; color?: string; stagger?: number; align?: 'center' | 'left' }> =
  ({ text, size, delay = 0, color = '#fff', stagger = 5, align = 'center' }) => {
    const f = useCurrentFrame();
    const { fps } = useVideoConfig();
    return (
      <div style={{ display: 'flex', flexDirection: 'column', alignItems: align === 'center' ? 'center' : 'flex-start' }}>
        {text.split('|').map((line, li, lines) => {
          const before = lines.slice(0, li).join(' ').split(' ').filter(Boolean).length;
          return (
            <div key={li} style={{ display: 'flex', whiteSpace: 'nowrap', gap: `0 ${size * 0.24}px` }}>
              {line.trim().split(' ').map((w, wi) => {
                const i = before + wi;
                const p = spring({ frame: f - delay - i * stagger, fps, config: { damping: 200, mass: 0.6 } });
                return (
                  <span key={wi} style={{ display: 'inline-block', overflow: 'hidden', paddingBottom: size * 0.12 }}>
                    <span style={{ display: 'inline-block', transform: `translateY(${(1 - p) * 110}%)`, opacity: p }}>
                      <T size={size} color={color}>{w}</T>
                    </span>
                  </span>
                );
              })}
            </div>
          );
        })}
      </div>
    );
  };

// ---------- Scenes ----------
const Hook: React.FC = () => {
  const wide = useWide();
  const o = useInOut(S.hook[1] - S.hook[0], 1, 24);
  const f = useCurrentFrame();
  const scale = interpolate(f, [0, 130], [1.04, 1], { extrapolateRight: 'clamp' });
  const size = wide ? 124 : 92;
  return (
    <AbsoluteFill style={{ justifyContent: 'center', alignItems: 'center', opacity: o, transform: `scale(${scale})`, padding: 60 }}>
      <Words text="Your Ray-Ban Metas." size={size} delay={4} stagger={3} />
      <div style={{ height: size * 0.08 }} />
      <Words text="Without the Meta app." size={size} delay={24} stagger={3} color="rgba(255,255,255,0.45)" />
    </AbsoluteFill>
  );
};

const Caption: React.FC<{ a: string; b?: string; switchAt?: number; wide: boolean; side?: 'left' | 'right' }> =
  ({ a, b, switchAt = 99999, wide, side = 'left' }) => {
    const size = wide ? 96 : 80;
    const style: React.CSSProperties = wide
      ? { position: 'absolute', top: 0, bottom: 0, [side]: 140, width: 760, display: 'flex', flexDirection: 'column', justifyContent: 'center' }
      : { position: 'absolute', top: 88, left: 60, right: 60 };
    return (
      <>
        <Sequence durationInFrames={switchAt} layout="none">
          <div style={style}><Words text={a} size={size} delay={10} align={wide ? 'left' : 'center'} /></div>
        </Sequence>
        {b ? (
          <Sequence from={switchAt} layout="none">
            <div style={style}><Words text={b} size={size} align={wide ? 'left' : 'center'} /></div>
          </Sequence>
        ) : null}
      </>
    );
  };

const ImportScene: React.FC = () => {
  const wide = useWide();
  const { fps, height } = useVideoConfig();
  const f = useCurrentFrame();
  const dur = S.importing[1] - S.importing[0];
  const o = useInOut(dur, 1, 24);
  const rise = spring({ frame: f - 4, fps, config: { damping: 18, mass: 0.9, stiffness: 80 } });
  const pw = wide ? 380 : 540;
  const push = interpolate(f, [0, dur], [1, 1.04]);
  return (
    <AbsoluteFill style={{ opacity: o }}>
      <Caption a="Import in one tap." b="Straight to Photos." switchAt={190} wide={wide} />
      <AbsoluteFill style={{
        alignItems: wide ? 'flex-end' : 'center', justifyContent: wide ? 'center' : 'flex-start',
        paddingRight: wide ? 300 : 0, paddingTop: wide ? 0 : 250,
      }}>
        <div style={{ transform: `translateY(${(1 - rise) * height * 0.8}px) scale(${push})`, transformOrigin: 'center top' }}>
          <Phone w={pw}><Clip from={8.5} rate={1.52} /></Phone>
        </div>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

const SettingsScene: React.FC = () => {
  const wide = useWide();
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  const dur = S.settings[1] - S.settings[0];
  const o = useInOut(dur, 22, 22);
  const pw = wide ? 380 : 540;
  const turn = interpolate(f, [0, dur], [-14, 10], { easing: Easing.inOut(Easing.cubic) });
  const enter = spring({ frame: f, fps, config: { damping: 200 } });
  return (
    <AbsoluteFill style={{ opacity: o }}>
      <Caption a="Every setting.|In plain words." wide={wide} side="right" />
      <AbsoluteFill style={{
        alignItems: wide ? 'flex-start' : 'center', justifyContent: wide ? 'center' : 'flex-start', paddingLeft: wide ? 300 : 0, paddingTop: wide ? 0 : 330,
        perspective: 2200,
      }}>
        <div style={{
          transform: `rotateY(${turn}deg) scale(${0.94 + 0.06 * enter})`,
        }}>
          <Phone w={pw}><Clip from={21.7} rate={3.0} /></Phone>
        </div>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

const ICONS: Record<string, React.ReactNode> = {
  bot: <><path d="M12 3l1.8 4.6L18.5 9.4l-4.7 1.8L12 16l-1.8-4.8L5.5 9.4l4.7-1.8z" /><path d="M18.5 15.5l.8 2 2 .8-2 .8-.8 2-.8-2-2-.8 2-.8z" /></>,
  wake: <><path d="M4 5.5h16v10H9.5L5.5 19v-3.5H4z" /><path d="M8.5 10.5h.01M12 10.5h.01M15.5 10.5h.01" strokeWidth={2.6} /></>,
  mic: <><rect x="9" y="3" width="6" height="11" rx="3" /><path d="M5.5 11a6.5 6.5 0 0013 0M12 17.5V21" /></>,
  call: <path d="M6.5 3.5l3 .5 1.2 3.8-2 1.6a11 11 0 006 6l1.6-2 3.7 1.2.5 3a2 2 0 01-2 2.1A17 17 0 014.4 5.5a2 2 0 012.1-2z" />,
  film: <><rect x="3.5" y="5" width="17" height="14" rx="3" /><path d="M10.5 9.5v5l4-2.5z" /></>,
  lock: <><rect x="5" y="10.5" width="14" height="10" rx="2.5" /><path d="M8.5 10.5V7.5a3.5 3.5 0 017 0v3" /></>,
};

const FEATURES: [string, string, string, string][] = [
  ['bot', VIOLET, 'Your own AI bot', 'Not Meta AI'],
  ['wake', PINK, 'Custom wake phrase', 'Bye, "Hey Meta"'],
  ['mic', ORANGE, 'Transcribed locally', 'Your voice stays with you'],
  ['call', GREEN, 'Call by name', '"Call Mom" just works'],
  ['film', TEAL, 'Steady, finished video', 'Live Photos too'],
  ['lock', RED, 'You own the glasses', 'Meta login used once'],
];

const FeaturesScene: React.FC = () => {
  const wide = useWide();
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  const dur = S.features[1] - S.features[0];
  const o = useInOut(dur, 20, 22);
  const cols = wide ? 3 : 2;
  const cardW = wide ? 470 : 460;
  return (
    <AbsoluteFill style={{ opacity: o, alignItems: 'center', justifyContent: 'center', gap: wide ? 64 : 56 }}>
      <Words text="And it does more." size={wide ? 92 : 84} delay={6} />
      <div style={{ display: 'grid', gridTemplateColumns: `repeat(${cols}, ${cardW}px)`, gap: 22 }}>
        {FEATURES.map(([icon, color, title, sub], i) => {
          const p = spring({ frame: f - 36 - i * 15, fps, config: { damping: 16, mass: 0.7, stiffness: 120 } });
          const glint = interpolate(f - 36 - i * 15, [10, 40], [-120, 220], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
          return (
            <div key={i} style={{
              position: 'relative', overflow: 'hidden', padding: '30px 30px 28px', borderRadius: 30,
              background: 'rgba(255,255,255,0.075)', border: '1.5px solid rgba(255,255,255,0.12)',
              backdropFilter: 'blur(30px)', transform: `translateY(${(1 - p) * 60}px) scale(${0.9 + 0.1 * p})`, opacity: Math.min(1, p * 1.4),
            }}>
              <div style={{
                position: 'absolute', top: 0, bottom: 0, left: `${glint}%`, width: '40%',
                background: 'linear-gradient(100deg, transparent, rgba(255,255,255,0.10), transparent)',
              }} />
              <div style={{
                width: 64, height: 64, borderRadius: 19, marginBottom: 22, display: 'flex', alignItems: 'center', justifyContent: 'center',
                background: color + '33', boxShadow: `inset 0 0 0 1.5px ${color}55`,
              }}>
                <svg width={36} height={36} viewBox="0 0 24 24" fill="none" stroke={color} strokeWidth={1.9} strokeLinecap="round" strokeLinejoin="round">
                  {ICONS[icon]}
                </svg>
              </div>
              <T size={40} weight={700}>{title}</T>
              <T size={28} weight={500} color="rgba(255,255,255,0.5)" style={{ marginTop: 10, letterSpacing: '-0.01em' }}>{sub}</T>
            </div>
          );
        })}
      </div>
    </AbsoluteFill>
  );
};

const DevicesScene: React.FC = () => {
  const wide = useWide();
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  const dur = S.devices[1] - S.devices[0];
  const o = useInOut(dur, 20, 22);
  const a = spring({ frame: f - 10, fps, config: { damping: 18 } });
  const b = spring({ frame: f - 25, fps, config: { damping: 18 } });
  const c = spring({ frame: f - 40, fps, config: { damping: 18 } });
  const k = wide ? 0.9 : 1;
  const card = (img: string, w: number, h: number, r: number, p: number, rot: number, label: string) => (
    <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 26, transform: `translateY(${(1 - p) * 120}px) rotate(${rot * (1 - p)}deg)`, opacity: p }}>
      <div style={{
        width: w, height: h, borderRadius: r, overflow: 'hidden', background: '#000',
        boxShadow: '0 0 0 3px #2c2c30, 0 0 0 9px #0c0c0d, 0 40px 120px rgba(0,0,0,0.7)',
      }}>
        <Img src={staticFile(img)} style={{ width: '100%', height: '100%', objectFit: 'cover', objectPosition: 'top' }} />
      </div>
      <T size={34} weight={600} color="rgba(255,255,255,0.8)">{label}</T>
    </div>
  );
  return (
    <AbsoluteFill style={{ opacity: o, alignItems: 'center', justifyContent: 'center', gap: 70 }}>
      <Words text="iPhone. iPhone Duo. Mac." size={wide ? 92 : 80} delay={4} />
      <div style={{ display: 'flex', gap: 46 * k, alignItems: 'flex-end' }}>
        <div style={{ transform: `translateY(${(1 - a) * 120}px)`, opacity: a, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 26 }}>
          <Phone w={200 * k}><Clip from={14} rate={0.3} /></Phone>
          <T size={34} weight={600} color="rgba(255,255,255,0.8)">iPhone</T>
        </div>
        {card('duo.png', 300 * k, 436 * k, 40 * k, b, -4, 'iPhone Duo')}
        {card('mac.jpg', 340 * k, 319 * k, 22 * k, c, 4, 'Mac')}
      </div>
    </AbsoluteFill>
  );
};

const EndScene: React.FC = () => {
  const wide = useWide();
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  const pop = spring({ frame: f - 8, fps, config: { damping: 12, mass: 0.8, stiffness: 110 } });
  const o = interpolate(f, [0, 16], [0, 1], { extrapolateRight: 'clamp' });
  const pill = (label: string, d: number, bg: string, fg: string) => {
    const p = spring({ frame: f - d, fps, config: { damping: 200 } });
    return (
      <div style={{ padding: '22px 40px', borderRadius: 100, background: bg, transform: `translateY(${(1 - p) * 40}px)`, opacity: p }}>
        <T size={36} weight={700} color={fg} style={{ letterSpacing: '-0.02em' }}>{label}</T>
      </div>
    );
  };
  return (
    <AbsoluteFill style={{ opacity: o, alignItems: 'center', justifyContent: 'center', gap: 34 }}>
      <Img src={staticFile('icon.png')} style={{
        width: 220, height: 220, borderRadius: 50, transform: `scale(${pop})`,
        boxShadow: '0 30px 90px rgba(0,0,0,0.6), 0 0 0 1.5px rgba(255,255,255,0.15)',
      }} />
      <Words text="Myta" size={wide ? 150 : 140} delay={14} />
      <Words text="Ray-Ban Meta, your way." size={wide ? 54 : 50} delay={24} color="rgba(255,255,255,0.55)" stagger={3} />
      <div style={{ display: 'flex', gap: 20, marginTop: 20 }}>
        {pill('Free on the App Store', 40, '#fff', '#000')}
        {pill('Open source', 50, 'rgba(255,255,255,0.12)', '#fff')}
      </div>
      <div style={{ opacity: interpolate(f, [70, 100], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }), marginTop: 8 }}>
        <T size={30} weight={500} color="rgba(255,255,255,0.45)" style={{ letterSpacing: '-0.01em' }}>github.com/adham-almalla/myta</T>
      </div>
    </AbsoluteFill>
  );
};

/** Scene wrapper: blurs and settles in, blurs and drifts out. */
const Fx: React.FC<{ dur: number; children: React.ReactNode; first?: boolean; last?: boolean }> = ({ dur, children, first, last }) => {
  const f = useCurrentFrame();
  const inP = first ? 1 : interpolate(f, [0, 22], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease });
  const outP = last ? 0 : interpolate(f, [dur - 20, dur], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.in(Easing.cubic) });
  const blur = (1 - inP) * 24 + outP * 28;
  const scale = (1 - inP) * -0.04 + 1 + outP * 0.06;
  return <AbsoluteFill style={{ filter: blur > 0.2 ? `blur(${blur}px)` : undefined, transform: `scale(${scale})` }}>{children}</AbsoluteFill>;
};

export const Promo: React.FC = () => (
  <AbsoluteFill style={{ background: '#000' }}>
    <style>{fonts}</style>
    <Audio src={staticFile('score.wav')} />
    <Glow />
    <Sequence from={S.hook[0]} durationInFrames={S.hook[1] - S.hook[0]}><Fx dur={S.hook[1] - S.hook[0]} first><Hook /></Fx></Sequence>
    <Sequence from={S.importing[0]} durationInFrames={S.importing[1] - S.importing[0]}><Fx dur={S.importing[1] - S.importing[0]}><ImportScene /></Fx></Sequence>
    <Sequence from={S.settings[0]} durationInFrames={S.settings[1] - S.settings[0]}><Fx dur={S.settings[1] - S.settings[0]}><SettingsScene /></Fx></Sequence>
    <Sequence from={S.features[0]} durationInFrames={S.features[1] - S.features[0]}><Fx dur={S.features[1] - S.features[0]}><FeaturesScene /></Fx></Sequence>
    <Sequence from={S.devices[0]} durationInFrames={S.devices[1] - S.devices[0]}><Fx dur={S.devices[1] - S.devices[0]}><DevicesScene /></Fx></Sequence>
    <Sequence from={S.end[0]} durationInFrames={S.end[1] - S.end[0]}><Fx dur={S.end[1] - S.end[0]} last><EndScene /></Fx></Sequence>
    <Grain opacity={0.08} />
  </AbsoluteFill>
);
