import React from 'react';
import { Composition } from 'remotion';
import { Promo, DURATION } from './Promo';

export const Root: React.FC = () => (
  <>
    <Composition id="Promo" component={Promo} durationInFrames={DURATION} fps={60} width={1080} height={1350} />
    <Composition id="PromoWide" component={Promo} durationInFrames={DURATION} fps={60} width={1920} height={1080} />
  </>
);
