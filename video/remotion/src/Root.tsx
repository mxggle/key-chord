import React from "react";
import {Composition} from "remotion";
import {KeyChordPromo} from "./KeyChordPromo";

export const RemotionRoot: React.FC = () => {
  return (
    <Composition
      id="KeyChordPromo"
      component={KeyChordPromo}
      durationInFrames={792}
      fps={30}
      width={1920}
      height={1080}
    />
  );
};
