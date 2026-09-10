import React from "react";
import {
  AbsoluteFill,
  Easing,
  Html5Audio,
  Img,
  interpolate,
  OffthreadVideo,
  Sequence,
  spring,
  staticFile,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";

const COLORS = {
  ink: "#F8FAFF",
  muted: "#AAB5D0",
  panel: "rgba(16, 20, 42, 0.78)",
  purple: "#9B7BFF",
  cyan: "#46D8FF",
  blue: "#5577FF",
  green: "#6EE7B7",
  orange: "#FFB86B",
};

type Feature = {
  from: number;
  duration: number;
  eyebrow: string;
  title: string;
  body: string;
  keys?: string[];
  accent: string;
  details?: string[];
};

const features: Feature[] = [
  {
    from: 0,
    duration: 105,
    eyebrow: "NATIVE MACOS APP SWITCHING",
    title: "Switch apps like playing chords.",
    body: "KeyChord turns memorable key combinations into instant, muscle-memory navigation.",
    keys: ["⌥", "Q"],
    accent: COLORS.purple,
  },
  {
    from: 90,
    duration: 105,
    eyebrow: "01 · INSTANT SWITCH",
    title: "Press a chord. Land in the right app.",
    body: "Map a unique global shortcut to every essential app—then jump there from anywhere.",
    keys: ["⌥", "C"],
    accent: COLORS.cyan,
  },
  {
    from: 180,
    duration: 105,
    eyebrow: "02 · SMART TOGGLE",
    title: "Press it again to get back to focus.",
    body: "When the target app is already active, the same chord can hide it instantly.",
    keys: ["⌥", "Z"],
    accent: COLORS.purple,
  },
  {
    from: 270,
    duration: 120,
    eyebrow: "03 · LAUNCH IF NEEDED",
    title: "Closed app? Your chord still works.",
    body: "Optionally launch an app when it is not running—without changing your workflow.",
    keys: ["⌥", "L"],
    accent: COLORS.orange,
  },
  {
    from: 380,
    duration: 115,
    eyebrow: "04 · WINDOW CONTROL",
    title: "Bring the whole workspace forward.",
    body: "Activate every window for an app, or only its front window. You choose per shortcut.",
    keys: ["⌥", "⇧", "E"],
    accent: COLORS.cyan,
  },
  {
    from: 480,
    duration: 150,
    eyebrow: "05 · YOUR RULES, PER APP",
    title: "Record a chord. Tune the behavior.",
    body: "Add apps in native SwiftUI settings, search your list, enable only what you need, and save.",
    accent: COLORS.purple,
    details: ["Launch if closed", "Hide when active", "Activate all windows"],
  },
  {
    from: 620,
    duration: 115,
    eyebrow: "06 · NATIVE & DEPENDABLE",
    title: "Fast, private, and conflict-aware.",
    body: "Native Carbon hot keys. No Accessibility or Input Monitoring permission. Clear collision warnings.",
    accent: COLORS.green,
    details: ["No account", "No analytics", "No network access"],
  },
];

const clamp = {
  extrapolateLeft: "clamp" as const,
  extrapolateRight: "clamp" as const,
};

const Keycap: React.FC<{label: string; accent: string; index: number}> = ({
  label,
  accent,
  index,
}) => {
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();
  const pop = spring({
    frame: frame - index * 3,
    fps,
    config: {damping: 13, mass: 0.6, stiffness: 180},
  });

  return (
    <div
      style={{
        width: label.length > 1 ? 92 : 72,
        height: 72,
        borderRadius: 18,
        display: "grid",
        placeItems: "center",
        fontSize: 34,
        fontWeight: 750,
        color: COLORS.ink,
        background:
          "linear-gradient(180deg, rgba(255,255,255,0.17), rgba(255,255,255,0.06))",
        border: `1px solid ${accent}88`,
        boxShadow: `0 14px 30px ${accent}20, inset 0 1px 0 rgba(255,255,255,0.18)`,
        transform: `scale(${pop}) translateY(${(1 - pop) * 16}px)`,
      }}
    >
      {label}
    </div>
  );
};

const FeatureCard: React.FC<{feature: Feature}> = ({feature}) => {
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();
  const enter = spring({
    frame,
    fps,
    config: {damping: 18, mass: 0.8, stiffness: 115},
  });
  const exit = interpolate(
    frame,
    [feature.duration - 18, feature.duration],
    [1, 0],
    clamp,
  );
  const opacity = enter * exit;
  const y = interpolate(enter, [0, 1], [52, 0]);

  return (
    <div
      style={{
        width: 650,
        opacity,
        transform: `translateY(${y}px)`,
      }}
    >
      <div
        style={{
          color: feature.accent,
          fontSize: 19,
          fontWeight: 760,
          letterSpacing: 2.8,
          marginBottom: 22,
        }}
      >
        {feature.eyebrow}
      </div>
      <div
        style={{
          fontSize: 67,
          lineHeight: 1.02,
          letterSpacing: -3.3,
          fontWeight: 760,
          color: COLORS.ink,
          maxWidth: 640,
        }}
      >
        {feature.title}
      </div>
      <div
        style={{
          marginTop: 25,
          color: COLORS.muted,
          fontSize: 26,
          lineHeight: 1.38,
          maxWidth: 610,
        }}
      >
        {feature.body}
      </div>

      {feature.keys ? (
        <div style={{display: "flex", gap: 12, marginTop: 34}}>
          {feature.keys.map((key, index) => (
            <Keycap
              key={`${feature.eyebrow}-${key}-${index}`}
              label={key}
              accent={feature.accent}
              index={index}
            />
          ))}
        </div>
      ) : null}

      {feature.details ? (
        <div
          style={{
            display: "flex",
            flexDirection: "column",
            gap: 11,
            marginTop: 30,
            width: 510,
          }}
        >
          {feature.details.map((detail, index) => {
            const rowEnter = spring({
              frame: frame - 8 - index * 5,
              fps,
              config: {damping: 18, stiffness: 150},
            });
            return (
              <div
                key={detail}
                style={{
                  display: "flex",
                  alignItems: "center",
                  gap: 14,
                  color: COLORS.ink,
                  fontSize: 21,
                  opacity: rowEnter,
                  transform: `translateX(${(1 - rowEnter) * 24}px)`,
                }}
              >
                <span
                  style={{
                    width: 26,
                    height: 26,
                    borderRadius: 13,
                    display: "grid",
                    placeItems: "center",
                    color: "#08111A",
                    background: feature.accent,
                    fontSize: 15,
                    fontWeight: 900,
                    boxShadow: `0 0 24px ${feature.accent}55`,
                  }}
                >
                  ✓
                </span>
                {detail}
              </div>
            );
          })}
        </div>
      ) : null}
    </div>
  );
};

const Background: React.FC = () => {
  const frame = useCurrentFrame();
  const drift = Math.sin(frame / 52) * 34;
  const drift2 = Math.cos(frame / 68) * 42;

  return (
    <AbsoluteFill
      style={{
        background:
          "radial-gradient(circle at 72% 34%, #1C285C 0%, #0B1027 38%, #070A17 74%)",
      }}
    >
      <div
        style={{
          position: "absolute",
          width: 620,
          height: 620,
          right: 90 + drift,
          top: -260 + drift2,
          borderRadius: "50%",
          background: "rgba(126, 96, 255, 0.22)",
          filter: "blur(110px)",
        }}
      />
      <div
        style={{
          position: "absolute",
          width: 530,
          height: 530,
          right: -150 + drift2,
          bottom: -190 + drift,
          borderRadius: "50%",
          background: "rgba(57, 213, 255, 0.14)",
          filter: "blur(100px)",
        }}
      />
      <div
        style={{
          position: "absolute",
          inset: 0,
          opacity: 0.2,
          backgroundImage:
            "linear-gradient(rgba(255,255,255,.035) 1px, transparent 1px), linear-gradient(90deg, rgba(255,255,255,.035) 1px, transparent 1px)",
          backgroundSize: "72px 72px",
          maskImage:
            "linear-gradient(90deg, rgba(0,0,0,.82), rgba(0,0,0,.18))",
        }}
      />
    </AbsoluteFill>
  );
};

const Recording: React.FC = () => {
  const source = staticFile("recording.mp4");

  return (
    <AbsoluteFill>
      <Sequence from={0} durationInFrames={396}>
        <OffthreadVideo
          src={source}
          playbackRate={2}
          muted
          style={{width: "100%", height: "100%", objectFit: "cover"}}
        />
      </Sequence>
      <Sequence from={396} durationInFrames={396}>
        <OffthreadVideo
          src={source}
          playbackRate={2}
          muted
          style={{width: "100%", height: "100%", objectFit: "cover"}}
        />
      </Sequence>
    </AbsoluteFill>
  );
};

const DemoWindow: React.FC = () => {
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();
  const appear = spring({
    frame: frame - 12,
    fps,
    config: {damping: 18, stiffness: 100, mass: 0.9},
  });
  const handoff = spring({
    frame: frame - 396,
    fps,
    config: {damping: 19, stiffness: 105},
  });
  const angle = interpolate(handoff, [0, 1], [0.6, -1.2]);
  const scale = interpolate(appear, [0, 1], [0.9, 1]);

  return (
    <div
      style={{
        position: "absolute",
        left: 792,
        top: 187,
        width: 1055,
        height: 686,
        borderRadius: 28,
        overflow: "hidden",
        background: "#0A0D18",
        border: "1px solid rgba(255,255,255,0.18)",
        boxShadow:
          "0 50px 100px rgba(0,0,0,0.46), 0 0 0 1px rgba(123,151,255,0.11), 0 0 85px rgba(91,106,255,0.18)",
        opacity: appear,
        transform: `perspective(1600px) rotateY(${angle}deg) scale(${scale})`,
      }}
    >
      <div
        style={{
          height: 54,
          padding: "0 19px",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          background: "rgba(14,18,34,0.96)",
          borderBottom: "1px solid rgba(255,255,255,0.09)",
        }}
      >
        <div style={{display: "flex", gap: 10}}>
          {["#FF5F57", "#FEBC2E", "#28C840"].map((color) => (
            <div
              key={color}
              style={{width: 14, height: 14, borderRadius: 7, background: color}}
            />
          ))}
        </div>
        <div
          style={{
            fontSize: 15,
            color: "#AEB9D2",
            fontWeight: 650,
            letterSpacing: 0.3,
          }}
        >
          KEYCHORD · LIVE WORKFLOW
        </div>
        <div
          style={{
            display: "flex",
            gap: 7,
            alignItems: "center",
            fontSize: 13,
            color: COLORS.cyan,
            fontWeight: 760,
            letterSpacing: 0.8,
          }}
        >
          <span
            style={{
              width: 7,
              height: 7,
              borderRadius: 4,
              background: COLORS.cyan,
              boxShadow: `0 0 12px ${COLORS.cyan}`,
            }}
          />
          2× VISUAL
        </div>
      </div>
      <div style={{position: "absolute", inset: "54px 0 0 0"}}>
        <Recording />
        <div
          style={{
            position: "absolute",
            inset: 0,
            boxShadow: "inset 0 0 70px rgba(9,11,24,0.28)",
            pointerEvents: "none",
          }}
        />
      </div>
    </div>
  );
};

const BrandHeader: React.FC = () => {
  return (
    <div
      style={{
        position: "absolute",
        left: 72,
        right: 72,
        top: 55,
        display: "flex",
        justifyContent: "space-between",
        alignItems: "center",
      }}
    >
      <div style={{display: "flex", alignItems: "center", gap: 16}}>
        <Img
          src={staticFile("app-icon.png")}
          style={{
            width: 54,
            height: 54,
            borderRadius: 13,
            boxShadow: "0 12px 35px rgba(92,104,255,0.35)",
          }}
        />
        <div>
          <div
            style={{
              color: COLORS.ink,
              fontSize: 24,
              fontWeight: 800,
              letterSpacing: -0.7,
            }}
          >
            KeyChord
          </div>
          <div
            style={{
              color: "#8290B2",
              fontSize: 13,
              marginTop: 2,
              letterSpacing: 1.4,
              fontWeight: 650,
            }}
          >
            NATIVE · FAST · FOCUSED
          </div>
        </div>
      </div>
      <div
        style={{
          padding: "11px 15px",
          borderRadius: 999,
          border: "1px solid rgba(255,255,255,0.13)",
          background: "rgba(255,255,255,0.055)",
          color: "#AAB5D0",
          fontSize: 14,
          fontWeight: 650,
          letterSpacing: 0.5,
        }}
      >
        macOS 14+
      </div>
    </div>
  );
};

const Timeline: React.FC = () => {
  const frame = useCurrentFrame();
  const progress = frame / 791;
  const active = features.findIndex(
    (feature) => frame >= feature.from && frame < feature.from + feature.duration,
  );

  return (
    <div
      style={{
        position: "absolute",
        left: 72,
        right: 72,
        bottom: 54,
        display: "flex",
        alignItems: "center",
        gap: 24,
      }}
    >
      <div
        style={{
          width: 90,
          color: "#8190B3",
          fontSize: 13,
          letterSpacing: 1.4,
          fontWeight: 760,
        }}
      >
        {String(Math.min(active + 1, 7)).padStart(2, "0")} / 07
      </div>
      <div
        style={{
          height: 3,
          flex: 1,
          borderRadius: 2,
          overflow: "hidden",
          background: "rgba(255,255,255,0.1)",
        }}
      >
        <div
          style={{
            height: "100%",
            width: `${progress * 100}%`,
            borderRadius: 2,
            background: `linear-gradient(90deg, ${COLORS.purple}, ${COLORS.cyan})`,
            boxShadow: `0 0 16px ${COLORS.cyan}77`,
          }}
        />
      </div>
      <div
        style={{
          width: 250,
          color: "#8F9DBD",
          fontSize: 13,
          textAlign: "right",
          letterSpacing: 1.1,
          fontWeight: 650,
        }}
      >
        ORIGINAL AUDIO · 1× SPEED
      </div>
    </div>
  );
};

const Outro: React.FC = () => {
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();
  const reveal = spring({
    frame,
    fps,
    config: {damping: 17, stiffness: 100},
  });
  const fade = interpolate(frame, [58, 74], [1, 0], clamp);

  return (
    <div
      style={{
        position: "absolute",
        inset: 0,
        display: "grid",
        placeItems: "center",
        background:
          "radial-gradient(circle at 50% 48%, rgba(91,103,255,.38), rgba(7,10,23,.96) 43%, #070A17 76%)",
        opacity: interpolate(frame, [0, 18], [0, 1], clamp) * fade,
      }}
    >
      <div
        style={{
          display: "flex",
          alignItems: "center",
          gap: 32,
          transform: `scale(${interpolate(reveal, [0, 1], [0.86, 1])})`,
        }}
      >
        <Img
          src={staticFile("app-icon.png")}
          style={{
            width: 152,
            height: 152,
            borderRadius: 36,
            boxShadow: "0 32px 80px rgba(67,90,255,.45)",
          }}
        />
        <div>
          <div
            style={{
              fontSize: 82,
              lineHeight: 1,
              color: COLORS.ink,
              fontWeight: 820,
              letterSpacing: -4.5,
            }}
          >
            KeyChord
          </div>
          <div
            style={{
              marginTop: 17,
              fontSize: 25,
              color: "#B7C1DA",
              letterSpacing: 0.2,
            }}
          >
            Play a chord. Move instantly. Stay in flow.
          </div>
        </div>
      </div>
    </div>
  );
};

export const KeyChordPromo: React.FC = () => {
  const frame = useCurrentFrame();
  const audio = staticFile("recording.mp4");
  const outroFade = interpolate(frame, [718, 738], [1, 0], clamp);

  return (
    <AbsoluteFill
      style={{
        fontFamily:
          'Inter, ui-sans-serif, -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", Arial, sans-serif',
        overflow: "hidden",
      }}
    >
      <Background />
      <Html5Audio src={audio} volume={1} />

      <div style={{opacity: outroFade}}>
        <BrandHeader />
        <DemoWindow />
        <div
          style={{
            position: "absolute",
            left: 72,
            top: 216,
            width: 650,
            height: 690,
            display: "flex",
            alignItems: "center",
          }}
        >
          {features.map((feature) => (
            <Sequence
              key={feature.eyebrow}
              from={feature.from}
              durationInFrames={feature.duration}
              layout="none"
            >
              <FeatureCard feature={feature} />
            </Sequence>
          ))}
        </div>
        <Timeline />
      </div>

      <Sequence from={718} durationInFrames={74} layout="none">
        <Outro />
      </Sequence>

      <div
        style={{
          position: "absolute",
          inset: 0,
          pointerEvents: "none",
          opacity: 0.12,
          background:
            "linear-gradient(110deg, transparent 15%, rgba(255,255,255,.1) 47%, transparent 62%)",
          transform: `translateX(${interpolate(
            frame,
            [0, 791],
            [-1900, 1900],
            {easing: Easing.inOut(Easing.quad), ...clamp},
          )}px)`,
        }}
      />
    </AbsoluteFill>
  );
};
