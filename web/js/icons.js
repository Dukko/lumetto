// Title icons synced with macOS/iOS via the `icons` preference group (SF Symbol names).
// Full parity with macos/Sources/Lumetto/Glyphs.swift (12 groups, all SF Symbols, verb rules,
// specific-beats-general topic matching, and similar-title carry-over).
// Dependency-free so it can be imported safely in both browser and Node smoke tests.

const svg = (body) =>
  `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;

// Reusable crisp 24x24 stroke icons (Lucide-style) mapped to every Mac SF Symbol.
const P = {
  stethoscope: '<path d="M4.8 2.3A.3.3 0 1 0 5 2H4a2 2 0 0 0-2 2v5a6 6 0 0 0 6 6v0a6 6 0 0 0 6-6V4a2 2 0 0 0-2-2h-1a.2.2 0 1 0 .3.3"/><path d="M8 15v1a6 6 0 0 0 6 6v0a6 6 0 0 0 6-6v-4"/><circle cx="20" cy="10" r="2"/>',
  tooth: '<path d="M12 5.5c-1.5-2-4-2.5-5.5-1.5C4.5 5.3 4 7.8 4.8 10.5c.6 2 1.2 4.5 1.8 7.5.2 1.2 1.1 2 2 2s1.3-.9 1.6-2.5l.6-3c.2-.9.8-1.5 1.2-1.5s1 .6 1.2 1.5l.6 3c.3 1.6.7 2.5 1.6 2.5s1.8-.8 2-2c.6-3 1.2-5.5 1.8-7.5.8-2.7.3-5.2-1.7-6.5-1.5-1-4-.5-5.5 1.5z"/>',
  glasses: '<circle cx="6" cy="15" r="4"/><circle cx="18" cy="15" r="4"/><path d="M14 15a2 2 0 0 0-4 0"/><path d="M2.5 13 5 7c.7-1.3 1.4-2 3-2"/><path d="M21.5 13 19 7c-.7-1.3-1.4-2-3-2"/>',
  pill: '<path d="m10.5 20.5 10-10a4.95 4.95 0 1 0-7-7l-10 10a4.95 4.95 0 1 0 7 7Z"/><path d="m8.5 8.5 7 7"/>',
  syringe: '<path d="m18 2 4 4"/><path d="m17 7 3-3"/><path d="M19 9 8.7 19.3c-1 1-2.5 1-3.4 0l-.6-.6c-1-1-1-2.5 0-3.4L15 5"/><path d="m9 11 4 4"/><path d="m5 19-3 3"/><path d="m14 4 6 6"/>',
  medkit: '<rect x="3" y="7" width="18" height="14" rx="2"/><path d="M8 7V5a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><line x1="12" y1="11" x2="12" y2="17"/><line x1="9" y1="14" x2="15" y2="14"/>',
  heart: '<path d="M19 14c1.49-1.46 3-3.21 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.76 0-3 .5-4.5 2-1.5-1.5-2.74-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4.05 3 5.5l7 7Z"/>',
  pulse: '<path d="M22 12h-4l-3 9L9 3l-3 9H2"/>',
  brain: '<path d="M12 5a3 3 0 1 0-5.997.125 4 4 0 0 0-2.526 5.77 4 4 0 0 0 .556 6.588A4 4 0 1 0 12 18Z"/><path d="M12 5a3 3 0 1 1 5.997.125 4 4 0 0 1 2.526 5.77 4 4 0 0 1-.556 6.588A4 4 0 1 1 12 18Z"/><path d="M12 5v13"/>',
  ear: '<path d="M6 8.5a6.5 6.5 0 1 1 13 0c0 6-6 6-6 10a3.5 3.5 0 1 1-7 0"/><path d="M15 8.5a2.5 2.5 0 0 0-5 0v1a2 2 0 1 1 0 4"/>',
  wind: '<path d="M17.7 7.7a2.5 2.5 0 1 1 1.8 4.3H2"/><path d="M9.6 4.6A2 2 0 1 1 11 8H2"/><path d="M12.6 19.4A2 2 0 1 0 14 16H2"/>',
  bandage: '<rect x="3" y="8" width="18" height="8" rx="4" transform="rotate(-45 12 12)"/><path d="M10.5 10.5h.01"/><path d="M13.5 13.5h.01"/><path d="M13.5 10.5h.01"/><path d="M10.5 13.5h.01"/>',
  scale: '<rect x="4" y="4" width="16" height="16" rx="3"/><path d="M8 9a4 4 0 0 1 8 0Z"/><line x1="12" y1="9" x2="14" y2="7"/>',
  bed: '<path d="M2 4v16"/><path d="M2 8h18a2 2 0 0 1 2 2v10"/><path d="M2 17h20"/><path d="M6 8v9"/>',
  accessibility: '<circle cx="12" cy="4.5" r="1.5"/><path d="m6 9 6 1 6-1"/><path d="M12 10v4l-3 6"/><path d="m12 14 3 6"/>',
  kids: '<circle cx="9" cy="5" r="2"/><path d="M9 7v6l-2 7"/><path d="M9 13l2 7"/><circle cx="17" cy="10" r="1.5"/><path d="M17 11.5V16l-1.5 4"/><path d="M9 10h6"/>',
  baby: '<circle cx="12" cy="12" r="7"/><circle cx="9" cy="10" r=".8"/><circle cx="15" cy="10" r=".8"/><path d="M9.5 14.5a3 3 0 0 0 5 0"/><path d="M12 5a2 2 0 0 0 2-2"/>',
  person: '<circle cx="12" cy="8" r="4"/><path d="M20 21a8 8 0 0 0-16 0"/>',
  people: '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>',
  paw: '<circle cx="11" cy="4" r="2"/><circle cx="18" cy="8" r="2"/><circle cx="20" cy="16" r="2"/><path d="M9 10a5 5 0 0 1 5 5v3.5a3.5 3.5 0 0 1-6.84 1.045Q6.52 17.48 4.46 16.84A3.5 3.5 0 0 1 5.5 10Z"/>',
  bird: '<path d="M16 7h.01"/><path d="M3.4 18H12a8 8 0 0 0 8-8V7a4 4 0 0 0-7.28-2.3L2 20"/><path d="m20 7 2 .5-2 .5"/><path d="M10 18v3"/><path d="M14 17.75V21"/>',
  fish: '<path d="M6.5 12c.94-3.46 4.94-6 8.5-6 3.56 0 6.06 2.54 7 6-.94 3.47-3.44 6-7 6s-7.56-2.53-8.5-6Z"/><path d="M18 12v.5"/><path d="m2 9.5 4 2.5-4 2.5Z"/>',
  bug: '<rect x="8" y="6" width="8" height="14" rx="4"/><path d="m19 7-3 2"/><path d="m5 7 3 2"/><path d="m19 19-3-2"/><path d="m5 19 3-2"/><path d="M20 13h-4"/><path d="M4 13h4"/><path d="M12 6v14"/>',
  fork: '<path d="M3 2v7c0 1.1.9 2 2 2h4a2 2 0 0 0 2-2V2"/><path d="M7 2v20"/><path d="M21 15V2a5 5 0 0 0-5 5v6c0 1.1.9 2 2 2h3Zm0 0v7"/>',
  pan: '<circle cx="10" cy="12" r="6"/><path d="m14.5 16.5 5 5"/>',
  oven: '<rect x="3" y="4" width="18" height="16" rx="2"/><rect x="6" y="10" width="12" height="7" rx="1"/><line x1="7" y1="7" x2="7.01" y2="7"/><line x1="12" y1="7" x2="12.01" y2="7"/><line x1="17" y1="7" x2="17.01" y2="7"/>',
  fridge: '<rect x="5" y="2" width="14" height="20" rx="2"/><line x1="5" y1="10" x2="19" y2="10"/><line x1="9" y1="6" x2="9" y2="8"/><line x1="9" y1="14" x2="9" y2="17"/>',
  coffee: '<path d="M17 8h1a4 4 0 1 1 0 8h-1"/><path d="M3 8h14v9a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4Z"/><line x1="6" y1="2" x2="6" y2="4"/><line x1="10" y1="2" x2="10" y2="4"/><line x1="14" y1="2" x2="14" y2="4"/>',
  wine: '<path d="M8 22h8"/><path d="M7 10h10"/><path d="M12 15v7"/><path d="M12 15a5 5 0 0 0 5-5c0-2-.5-4-2-8H9c-1.5 4-2 6-2 8a5 5 0 0 0 5 5Z"/>',
  bottle: '<path d="M9 2h6v3l2 3v12a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V8l2-3Z"/><line x1="7" y1="12" x2="17" y2="12"/>',
  cake: '<path d="M20 21v-8a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8"/><path d="M4 16s.5-1 2-1 2.5 2 4 2 2.5-2 4-2 2.5 2 4 2 2-1 2-1"/><path d="M2 21h20"/><path d="M7 8v3"/><path d="M12 8v3"/><path d="M17 8v3"/><path d="M7 4h.01"/><path d="M12 4h.01"/><path d="M17 4h.01"/>',
  carrot: '<path d="M2.27 21.7s9.87-3.5 12.73-6.36a4.5 4.5 0 0 0-6.36-6.37C5.77 11.84 2.27 21.7 2.27 21.7z"/><path d="M16 4c1 2 4 2 4 2s0 3-2 4"/><path d="M15 8s-1-4 1-6"/>',
  cart: '<circle cx="8" cy="21" r="1"/><circle cx="19" cy="21" r="1"/><path d="M2.05 2.05h2l2.66 12.42a2 2 0 0 0 2 1.58h9.78a2 2 0 0 0 1.95-1.57l1.65-7.43H5.12"/>',
  basket: '<path d="m5 11 4-7"/><path d="m19 11-4-7"/><path d="M2 11h20"/><path d="m3.5 11 1.6 7.4a2 2 0 0 0 2 1.6h9.8a2 2 0 0 0 2-1.6l1.7-7.4"/>',
  home: '<path d="m3 9 9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><polyline points="9 22 9 12 15 12 15 22"/>',
  key: '<circle cx="7.5" cy="15.5" r="4.5"/><path d="m21 2-9.6 9.6"/><path d="m15.5 7.5 3 3L22 7l-3-3"/>',
  lock: '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>',
  appliance: '<rect x="4" y="3" width="16" height="18" rx="2"/><circle cx="12" cy="13" r="4.5"/><line x1="8" y1="6.5" x2="8.01" y2="6.5"/><line x1="12" y1="6.5" x2="12.01" y2="6.5"/>',
  shirt: '<path d="M20.38 3.46 16 2a4 4 0 0 1-8 0L3.62 3.46a2 2 0 0 0-1.34 2.23l.58 3.47a1 1 0 0 0 .99.84H6v10c0 1.1.9 2 2 2h8a2 2 0 0 0 2-2V10h2.15a1 1 0 0 0 .99-.84l.58-3.47a2 2 0 0 0-1.34-2.23z"/>',
  trash: '<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>',
  leaf: '<path d="M11 20A7 7 0 0 1 9.8 6.1C15.5 5 17 4.48 19 2c1 2 2 4.18 2 8 0 5.5-4.78 10-10 10Z"/><path d="M2 21c0-3 1.85-5.36 5.08-6C9.5 14.52 12 13 13 12"/>',
  tree: '<path d="m12 3-7 9h4l-3 6h12l-3-6h4Z"/><line x1="12" y1="18" x2="12" y2="22"/>',
  flower: '<circle cx="12" cy="12" r="3"/><path d="M12 2a3 3 0 0 1 3 3c0 1.2-.7 2.2-1.7 2.7A3 3 0 0 1 17 12a3 3 0 0 1-3 3 3 3 0 0 1-2 2.8A3 3 0 0 1 9 20a3 3 0 0 1-1-5.8A3 3 0 0 1 7 12a3 3 0 0 1 3.7-4.3A3 3 0 0 1 9 5a3 3 0 0 1 3-3Z"/>',
  wrench: '<path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z"/>',
  hammer: '<path d="m15 12-8.5 8.5c-.83.83-2.17.83-3 0 0 0 0 0 0 0a2.12 2.12 0 0 1 0-3L12 9"/><path d="M17.64 15 22 10.64"/><path d="m20.91 11.7-1.25-1.25c-.6-.6-.93-1.4-.93-2.25v-.86L16.01 4.6a5.56 5.56 0 0 0-3.94-1.64H9l.92.82A6.18 6.18 0 0 1 12 8.4v1.56l2 2h2.47l2.26 1.91"/>',
  brush: '<path d="m9.06 11.9 8.07-8.06a2.85 2.85 0 1 1 4.03 4.03l-8.06 8.08"/><path d="M7.07 14.94c-1.66 0-3 1.35-3 3.02 0 1.33-2.5 1.52-2 2.02 1.08 1.1 2.49 2.02 4 2.02 2.2 0 4-1.8 4-4.04a3.01 3.01 0 0 0-3-3.02z"/>',
  bulb: '<path d="M15 14c.2-1 .7-1.7 1.5-2.5 1-.9 1.5-2.2 1.5-3.5A6 6 0 0 0 6 8c0 1 .2 2.2 1.5 3.5.7.7 1.3 1.5 1.5 2.5"/><path d="M9 18h6"/><path d="M10 22h4"/>',
  lamp: '<path d="M8 2h8l4 10H4Z"/><path d="M12 12v8"/><path d="M8 22h8"/>',
  fan: '<circle cx="12" cy="12" r="2"/><path d="M12 10c0-3 2-7 4-7s2 4 0 6"/><path d="M14 12c3 0 7 2 7 4s-4 2-6 0"/><path d="M12 14c0 3-2 7-4 7s-2-4 0-6"/><path d="M10 12c-3 0-7-2-7-4s4-2 6 0"/>',
  thermometer: '<path d="M14 4v10.54a4 4 0 1 1-4 0V4a2 2 0 0 1 4 0Z"/>',
  drop: '<path d="M12 2.69l5.66 5.66a8 8 0 1 1-11.31 0z"/>',
  flame: '<path d="M8.5 14.5A2.5 2.5 0 0 0 11 12c0-1.38-.5-2-1-3-1.072-2.143-.224-4.054 2-6 .5 2.5 2 4.9 4 6.5 2 1.6 3 3.5 3 5.5a7 7 0 1 1-14 0c0-1.153.433-2.294 1-3a2.5 2.5 0 0 0 2.5 2.5z"/>',
  bath: '<path d="M9 6 6.5 3.5a1.5 1.5 0 0 0-1-.5C4.683 3 4 3.683 4 4.5V17a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5"/><line x1="2" y1="12" x2="22" y2="12"/><line x1="7" y1="19" x2="7" y2="21"/><line x1="17" y1="19" x2="17" y2="21"/>',
  shower: '<path d="m4 4 2.5 2.5"/><path d="M13.5 6.5a4.95 4.95 0 0 0-7 7"/><path d="M15 5 5 15"/><path d="M14 17v.01"/><path d="M10 16v.01"/><path d="M13 13v.01"/><path d="M16 10v.01"/><path d="M11 20v.01"/><path d="M17 14v.01"/><path d="M20 11v.01"/>',
  sofa: '<path d="M20 9V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v3"/><path d="M2 11v5a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-5a2 2 0 0 0-4 0v2H6v-2a2 2 0 0 0-4 0Z"/><path d="M4 18v2"/><path d="M20 18v2"/>',
  window: '<rect x="4" y="3" width="16" height="18" rx="1"/><line x1="12" y1="3" x2="12" y2="21"/><line x1="4" y1="12" x2="20" y2="12"/>',
  door: '<path d="M13 4h3a2 2 0 0 1 2 2v14"/><path d="M2 20h20"/><path d="M13 20V4L6 6v14"/><circle cx="10" cy="12" r=".7"/>',
  sparkles: '<path d="m12 3-1.912 5.813a2 2 0 0 1-1.275 1.275L3 12l5.813 1.912a2 2 0 0 1 1.275 1.275L12 21l1.912-5.813a2 2 0 0 1 1.275-1.275L21 12l-5.813-1.912a2 2 0 0 1-1.275-1.275L12 3Z"/>',
  box: '<path d="m7.5 4.27 9 5.15"/><path d="M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z"/><path d="m3.3 7 8.7 5 8.7-5"/><path d="M12 22V12"/>',
  archive: '<rect width="20" height="5" x="2" y="3" rx="1"/><path d="M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8"/><path d="M10 12h4"/>',
  bag: '<path d="M6 2 3 6v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V6l-3-4Z"/><path d="M3 6h18"/><path d="M16 10a4 4 0 0 1-8 0"/>',
  gift: '<rect x="3" y="8" width="18" height="4" rx="1"/><path d="M12 8v13"/><path d="M19 12v7a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-7"/><path d="M7.5 8a2.5 2.5 0 0 1 0-5A4.8 8 0 0 1 12 8a4.8 8 0 0 1 4.5-5 2.5 2.5 0 0 1 0 5"/>',
  store: '<path d="m2 7 4.41-4.41A2 2 0 0 1 7.83 2h8.34a2 2 0 0 1 1.42.59L22 7"/><path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"/><path d="M2 7h20"/>',
  tag: '<path d="M12 2H2v10l9.29 9.29a1 1 0 0 0 1.41 0l8.59-8.59a1 1 0 0 0 0-1.41Z"/><circle cx="7.5" cy="7.5" r="1"/>',
  barcode: '<path d="M3 5v14"/><path d="M8 5v14"/><path d="M12 5v14"/><path d="M17 5v14"/><path d="M21 5v14"/>',
  mail: '<rect width="20" height="16" x="2" y="4" rx="2"/><path d="m22 7-8.97 5.7a1.94 1.94 0 0 1-2.06 0L2 7"/>',
  scissors: '<circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><line x1="20" y1="4" x2="8.12" y2="15.88"/><line x1="14.47" y1="14.48" x2="20" y2="20"/><line x1="8.12" y1="8.12" x2="12" y2="12"/>',
  smile: '<circle cx="12" cy="12" r="9"/><path d="M8 14s1.5 2 4 2 4-2 4-2"/><line x1="9" y1="9" x2="9.01" y2="9"/><line x1="15" y1="9" x2="15.01" y2="9"/>',
  hand: '<path d="M18 11V6a2 2 0 0 0-4 0"/><path d="M14 10V4a2 2 0 0 0-4 0v6"/><path d="M10 10.5V6a2 2 0 0 0-4 0v8"/><path d="M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-5.99-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15"/>',
  badge: '<circle cx="12" cy="12" r="9"/><path d="m9 12 2 2 4-4"/>',
  id: '<rect width="20" height="14" x="2" y="5" rx="2"/><circle cx="8" cy="11" r="2"/><path d="M5 16a3 3 0 0 1 6 0"/><line x1="14" y1="10" x2="18" y2="10"/><line x1="14" y1="14" x2="17" y2="14"/>',
  pen: '<path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4Z"/>',
  card: '<rect width="20" height="14" x="2" y="5" rx="2"/><line x1="2" y1="10" x2="22" y2="10"/>',
  dollar: '<circle cx="12" cy="12" r="10"/><path d="M16 8h-6a2 2 0 1 0 0 4h4a2 2 0 1 1 0 4H8"/><path d="M12 18V6"/>',
  bank: '<line x1="3" y1="22" x2="21" y2="22"/><line x1="6" y1="18" x2="6" y2="11"/><line x1="10" y1="18" x2="10" y2="11"/><line x1="14" y1="18" x2="14" y2="11"/><line x1="18" y1="18" x2="18" y2="11"/><polygon points="12 2 20 7 4 7"/>',
  trend: '<polyline points="22 7 13.5 15.5 8.5 10.5 2 17"/><polyline points="16 7 22 7 22 13"/>',
  percent: '<line x1="19" y1="5" x2="5" y2="19"/><circle cx="6.5" cy="6.5" r="2.5"/><circle cx="17.5" cy="17.5" r="2.5"/>',
  wallet: '<path d="M21 12V7a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-3"/><circle cx="17" cy="12" r="1"/>',
  scroll: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><polyline points="14 2 14 8 20 8"/><line x1="8" y1="13" x2="16" y2="13"/><line x1="8" y1="17" x2="13" y2="17"/>',
  shield: '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/>',
  list: '<rect x="8" y="2" width="8" height="4" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/><path d="M9 12h6"/><path d="M9 16h6"/>',
  car: '<path d="M19 17h2c.6 0 1-.4 1-1v-3c0-.9-.7-1.7-1.5-1.9C18.7 10.6 16 10 16 10s-1.3-1.4-2.2-2.3c-.5-.4-1.1-.7-1.8-.7H5c-.6 0-1.1.4-1.4.9l-1.4 2.9A3.7 3.7 0 0 0 2 12v4c0 .6.4 1 1 1h2"/><circle cx="7" cy="17" r="2"/><path d="M9 17h6"/><circle cx="17" cy="17" r="2"/>',
  fuel: '<path d="M3 22V5a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v17"/><path d="M15 11h2a2 2 0 0 1 2 2v3a2 2 0 0 0 4 0V9l-3-3"/><line x1="3" y1="22" x2="15" y2="22"/>',
  bolt: '<polygon points="13 2 3 14 12 14 11 22 21 10 12 10 13 2"/>',
  wheel: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2"/><line x1="12" y1="14" x2="12" y2="21"/><line x1="10.2" y1="11" x2="3.5" y2="9"/><line x1="13.8" y1="11" x2="20.5" y2="9"/>',
  bus: '<rect x="4" y="3" width="16" height="16" rx="2"/><path d="M4 11h16"/><path d="M8 19v2"/><path d="M16 19v2"/><circle cx="8.5" cy="15" r="1"/><circle cx="15.5" cy="15" r="1"/>',
  ship: '<path d="M2 20c.6.5 1.2 1 2.5 1 2.5 0 2.5-2 5-2 2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1"/><path d="M19.38 20A11.6 11.6 0 0 0 21 14l-9-4-9 4c0 2.9.94 5.34 2.81 7.76"/><path d="M12 10V4"/>',
  plane: '<path d="M17.8 19.2 16 11l3.5-3.5C21 6 21.5 4 21 3c-1-.5-3 0-4.5 1.5L13 8 4.8 6.2c-.5-.1-.9.1-1.1.5l-.3.5c-.2.5-.1 1 .3 1.3L9 12l-2 3H4l-1 1 3 2 2 3 1-1v-3l3-2 3.5 5.3c.3.4.8.5 1.3.3l.5-.2c.4-.3.6-.7.5-1.2z"/>',
  suitcase: '<rect x="3" y="7" width="18" height="13" rx="2"/><path d="M8 7V5a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><line x1="12" y1="11" x2="12" y2="16"/>',
  umbrella: '<path d="M22 12a10.06 10.06 1 0 0-20 0Z"/><path d="M12 12v8a2 2 0 0 0 4 0"/><path d="M12 2v1"/>',
  map: '<polygon points="3 6 9 3 15 6 21 3 21 18 15 21 9 18 3 21"/><line x1="9" y1="3" x2="9" y2="18"/><line x1="15" y1="6" x2="15" y2="21"/>',
  pin: '<path d="M20 10c0 6-8 12-8 12s-8-6-8-12a8 8 0 0 1 16 0Z"/><circle cx="12" cy="10" r="3"/>',
  globe: '<circle cx="12" cy="12" r="10"/><line x1="2" y1="12" x2="22" y2="12"/><path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z"/>',
  tent: '<path d="M3.5 21 14 3"/><path d="M20.5 21 10 3"/><path d="M15.5 21 12 15l-3.5 6"/><path d="M2 21h20"/>',
  mountain: '<path d="m8 3 4 8 5-5 5 15H2L8 3z"/>',
  binoculars: '<circle cx="7" cy="16" r="3"/><circle cx="17" cy="16" r="3"/><path d="M10 16h4"/><path d="m4 15 2-9h3l1 7"/><path d="m20 15-2-9h-3l-1 7"/>',
  truck: '<path d="M14 18V6a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2v11a1 1 0 0 0 1 1h2"/><path d="M15 18H9"/><path d="M19 18h2a1 1 0 0 0 1-1v-3.65a1 1 0 0 0-.22-.624l-3.48-4.35A1 1 0 0 0 17.52 8H14"/><circle cx="17" cy="18" r="2"/><circle cx="7" cy="18" r="2"/>',
  run: '<circle cx="14" cy="4" r="2"/><path d="m4 17 5-3 3 2 4-5"/><path d="m12 11-3-1-3 3"/><path d="m15 14 2 6"/>',
  walk: '<circle cx="12" cy="4" r="1.8"/><path d="m10 21 2-6 3 2 1 4"/><path d="m9 11 3-2 3 3"/><path d="M12 9v6"/>',
  dumbbell: '<path d="m6.5 6.5 11 11"/><path d="m21 21-1-1"/><path d="m3 3 1 1"/><path d="m18 22 4-4"/><path d="m2 6 4-4"/><path d="m3 10 7-7"/><path d="m14 21 7-7"/>',
  bike: '<circle cx="18.5" cy="17.5" r="3.5"/><circle cx="5.5" cy="17.5" r="3.5"/><circle cx="15" cy="5" r="1"/><path d="M12 17.5V14l-3-3 4-3 2 3h2"/>',
  ball: '<circle cx="12" cy="12" r="9"/><path d="M12 3v18"/><path d="M3 12h18"/>',
  trophy: '<path d="M6 9H4.5a2.5 2.5 0 0 1 0-5H6"/><path d="M18 9h1.5a2.5 2.5 0 0 0 0-5H18"/><path d="M4 22h16"/><path d="M10 14.66V17c0 .55-.47.98-.97 1.21C7.85 18.75 7 20.24 7 22"/><path d="M14 14.66V17c0 .55.47.98.97 1.21C16.15 18.75 17 20.24 17 22"/><path d="M18 2H6v7a6 6 0 0 0 12 0V2Z"/>',
  medal: '<circle cx="12" cy="15" r="5"/><path d="M8.5 10.5 6 3h12l-2.5 7.5"/>',
  stopwatch: '<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2 2"/><path d="M9 2h6"/>',
  flag: '<path d="M4 15s1-1 4-1 5 2 8 2 4-1 4-1V3s-1 1-4 1-5-2-8-2-4 1-4 1z"/><line x1="4" y1="22" x2="4" y2="15"/>',
  video: '<polygon points="23 7 16 12 23 17 23 7"/><rect width="15" height="14" x="1" y="5" rx="2" ry="2"/>',
  phone: '<path d="M22 16.92v3a2 2 0 0 1-2.18 2 19.79 19.79 0 0 1-8.63-3.07 19.5 19.5 0 0 1-6-6 19.79 19.79 0 0 1-3.07-8.67A2 2 0 0 1 4.11 2h3a2 2 0 0 1 2 1.72 12.84 12.84 0 0 0 .7 2.81 2 2 0 0 1-.45 2.11L8.09 9.91a16 16 0 0 0 6 6l1.27-1.27a2 2 0 0 1 2.11-.45 12.84 12.84 0 0 0 2.81.7A2 2 0 0 1 22 16.92z"/>',
  briefcase: '<rect width="20" height="14" x="2" y="7" rx="2" ry="2"/><path d="M16 21V5a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v16"/>',
  building: '<rect x="4" y="2" width="16" height="20" rx="2"/><line x1="9" y1="22" x2="9" y2="18"/><line x1="15" y1="22" x2="15" y2="18"/><line x1="8" y1="6" x2="8.01" y2="6"/><line x1="12" y1="6" x2="12.01" y2="6"/><line x1="16" y1="6" x2="16.01" y2="6"/><line x1="8" y1="10" x2="8.01" y2="10"/><line x1="12" y1="10" x2="12.01" y2="10"/><line x1="16" y1="10" x2="16.01" y2="10"/>',
  grad: '<path d="M21.42 10.922a1 1 0 0 0-.019-1.838L12.83 5.18a2 2 0 0 0-1.66 0L2.6 9.08a1 1 0 0 0 0 1.832l8.57 3.908a2 2 0 0 0 1.66 0z"/><path d="M22 10v6"/><path d="M6 12.5V16a6 3 0 0 0 12 0v-3.5"/>',
  book: '<path d="M4 19.5v-15A2.5 2.5 0 0 1 6.5 2H20v20H6.5a2.5 2.5 0 0 1 0-5H20"/>',
  books: '<path d="M4 19.5v-15"/><path d="M8 19.5v-15"/><path d="M12 19.5v-15"/><path d="m16 4 4 15.5"/>',
  folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  paperclip: '<path d="m21.44 11.05-9.19 9.19a6 6 0 0 1-8.49-8.49l8.57-8.57A4 4 0 1 1 18 8.84l-8.59 8.57a2 2 0 0 1-2.83-2.83l8.49-8.48"/>',
  bar: '<line x1="12" y1="20" x2="12" y2="10"/><line x1="18" y1="20" x2="18" y2="4"/><line x1="6" y1="20" x2="6" y2="16"/>',
  pie: '<path d="M21.21 15.89A10 10 0 1 1 8 2.83"/><path d="M22 12A10 10 0 0 0 12 2v10z"/>',
  atom: '<circle cx="12" cy="12" r="1.5"/><ellipse cx="12" cy="12" rx="9" ry="4" transform="rotate(45 12 12)"/><ellipse cx="12" cy="12" rx="9" ry="4" transform="rotate(-45 12 12)"/>',
  flask: '<path d="M9 3h6"/><path d="M10 3v6l-5 9a2 2 0 0 0 1.7 3h10.6a2 2 0 0 0 1.7-3l-5-9V3"/>',
  laptop: '<rect width="18" height="12" x="3" y="4" rx="2" ry="2"/><line x1="2" y1="20" x2="22" y2="20"/>',
  server: '<rect x="2" y="3" width="20" height="8" rx="2"/><rect x="2" y="13" width="20" height="8" rx="2"/><line x1="6" y1="7" x2="6.01" y2="7"/><line x1="6" y1="17" x2="6.01" y2="17"/>',
  terminal: '<polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/>',
  printer: '<polyline points="6 9 6 2 18 2 18 9"/><path d="M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2"/><rect width="12" height="8" x="6" y="14"/>',
  calendar: '<rect width="18" height="18" x="3" y="4" rx="2" ry="2"/><line x1="16" y1="2" x2="16" y2="6"/><line x1="8" y1="2" x2="8" y2="6"/><line x1="3" y1="10" x2="21" y2="10"/>',
  clock: '<circle cx="12" cy="12" r="9"/><polyline points="12 7 12 12 15 14"/>',
  alarm: '<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2 2"/><path d="M5 3 2 6"/><path d="m22 6-3-3"/>',
  hourglass: '<path d="M5 22h14"/><path d="M5 2h14"/><path d="M17 22v-4.17a2 2 0 0 0-.59-1.42L12 12l-4.41 4.41A2 2 0 0 0 7 17.83V22"/><path d="M7 2v4.17a2 2 0 0 0 .59 1.42L12 12l4.41-4.41A2 2 0 0 0 17 6.17V2"/>',
  target: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="5"/><circle cx="12" cy="12" r="1.5"/>',
  megaphone: '<path d="m3 11 18-5v12L3 14v-3z"/><path d="M11.6 16.8a3 3 0 1 1-5.8-1.6"/>',
  news: '<path d="M4 22h16a2 2 0 0 0 2-2V4a2 2 0 0 0-2-2H8a2 2 0 0 0-2 2v16a2 2 0 0 1-2 2Zm0 0a2 2 0 0 1-2-2v-9c0-1.1.9-2 2-2h2"/><line x1="10" y1="6" x2="18" y2="6"/><line x1="10" y1="10" x2="18" y2="10"/>',
  music: '<path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/>',
  mic: '<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"/><path d="M19 10v2a7 7 0 0 1-14 0v-2"/><line x1="12" y1="19" x2="12" y2="22"/>',
  headphones: '<path d="M3 14h3a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a9 9 0 0 1 18 0v7a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3"/>',
  film: '<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M7 3v18"/><path d="M17 3v18"/><path d="M3 12h18"/>',
  tv: '<rect width="20" height="14" x="2" y="7" rx="2"/><polyline points="17 2 12 7 7 2"/>',
  gamepad: '<line x1="6" y1="12" x2="10" y2="12"/><line x1="8" y1="10" x2="8" y2="14"/><line x1="15" y1="13" x2="15.01" y2="13"/><line x1="18" y1="11" x2="18.01" y2="11"/><rect width="20" height="12" x="2" y="6" rx="6"/>',
  dice: '<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M8 8h.01"/><path d="M16 8h.01"/><path d="M12 12h.01"/><path d="M8 16h.01"/><path d="M16 16h.01"/>',
  puzzle: '<path d="M19.439 7.85c-.049.322.059.648.289.878l1.568 1.568c.47.47.706 1.087.706 1.704s-.235 1.233-.706 1.704l-1.611 1.611a.98.98 0 0 1-.837.276c-.47-.07-.802-.48-.968-.925a2.501 2.501 0 1 0-3.214 3.214c.446.166.855.497.925.968a.979.979 0 0 1-.276.837l-1.61 1.61a2.404 2.404 0 0 1-1.705.707 2.402 2.402 0 0 1-1.704-.706l-1.568-1.568a1.026 1.026 0 0 0-.877-.29c-.493.074-.84.504-1.02.968a2.5 2.5 0 1 1-3.237-3.237c.464-.18.894-.527.967-1.02a1.026 1.026 0 0 0-.289-.877l-1.568-1.568A2.402 2.402 0 0 1 1.998 12c0-.617.236-1.234.706-1.704L4.23 8.77c.24-.24.581-.353.917-.303.515.077.877.528 1.073 1.01a2.5 2.5 0 1 0 3.259-3.259c-.482-.196-.933-.558-1.01-1.073-.05-.336.062-.676.303-.917l1.525-1.525A2.402 2.402 0 0 1 12 1.998c.617 0 1.234.236 1.704.706l1.568 1.568c.23.23.556.338.877.29.493-.074.84-.504 1.02-.968a2.5 2.5 0 1 1 3.237 3.237c-.464.18-.894.527-.967 1.02Z"/>',
  camera: '<path d="M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z"/><circle cx="12" cy="13" r="3"/>',
  ticket: '<path d="M2 9a3 3 0 0 1 0 6v2a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-2a3 3 0 0 1 0-6V7a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2Z"/><path d="M13 5v2"/><path d="M13 17v2"/>',
  party: '<path d="M5.8 11.3 2 22l10.7-3.79"/><path d="M4 3h.01"/><path d="M22 8h.01"/><path d="M15 2h.01"/><path d="M22 20h.01"/><path d="m11 13 6-6"/>',
  crown: '<path d="m2 4 3 12h14l3-12-6 7-4-7-4 7-6-7zm3 16h14"/>',
  star: '<polygon points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/>',
  checksq: '<rect x="3" y="3" width="18" height="18" rx="2"/><path d="m9 12 2 2 4-4"/>',
  cross: '<path d="M12 2v20"/><path d="M5 9h14"/>',
  moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l1.41 1.41"/>',
  snow: '<line x1="2" y1="12" x2="22" y2="12"/><line x1="12" y1="2" x2="12" y2="22"/><path d="m20 16-4-4 4-4"/><path d="m4 8 4 4-4 4"/><path d="m16 4-4 4-4-4"/><path d="m8 20 4-4 4 4"/>',
  alert: '<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3Z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/>',
  bell: '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.94 1.94 0 0 0 3.4 0"/>',
  thumbtack: '<path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V17h14v-1.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/>',
  bookmark: '<path d="m19 21-7-4-7 4V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v16z"/>',
  rain: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M16 14v6"/><path d="M8 14v6"/><path d="M12 16v6"/>',
  cloudsnow: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M8 15h.01"/><path d="M8 19h.01"/><path d="M12 17h.01"/><path d="M12 21h.01"/><path d="M16 15h.01"/><path d="M16 19h.01"/>',
  sunset: '<path d="M12 10V2"/><path d="m4.93 10.93 1.41 1.41"/><path d="M2 18h2"/><path d="M20 18h2"/><path d="m19.07 10.93-1.41 1.41"/><path d="M22 22H2"/><path d="M16 18a4 4 0 0 0-8 0"/>',
  waves: '<path d="M2 6c.6.5 1.2 1 2.5 1C7 7 7 5 9.5 5c2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1"/><path d="M2 12c.6.5 1.2 1 2.5 1 2.5 0 2.5-2 5-2 2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1"/><path d="M2 18c.6.5 1.2 1 2.5 1 2.5 0 2.5-2 5-2 2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1"/>',
};

const g = (name, symbol, pathKey, words = "", also = "") => ({
  name,
  symbol,
  words,
  also,
  svg: svg(P[pathKey] || P.tag),
});

export function normalizeIconKey(raw) {
  return String(raw || "")
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((tok) => tok === "1" || /\p{L}/u.test(tok))
    .join(" ");
}

function titleWords(text) {
  return normalizeIconKey(text).split(" ").filter(Boolean);
}

// Complete catalog mirrored from macos/Sources/Lumetto/Glyphs.swift
export const ICON_GROUPS = [
  {
    title: "Health",
    icons: [
      g("doctor", "stethoscope", "stethoscope", "doctor,annual physical,physical exam,checkup,clinic,pediatrician,dermatologist,obgyn,urgent care", "health,appointment,medical"),
      g("dentist", "mouth.fill", "tooth", "dentist,dental,orthodontist,teeth cleaning", "tooth,teeth,braces"),
      g("eye doctor", "eyeglasses", "glasses", "optometrist,eye exam,eye doctor,optician,glasses", "vision,contacts,sight"),
      g("medicine", "pills.fill", "pill", "medication,meds,prescription,pharmacy,vitamins,refill", "pill,drug"),
      g("shot", "syringe.fill", "syringe", "flu shot,vaccine,vaccination,booster shot,immunization", "injection,needle"),
      g("first aid", "cross.case.fill", "medkit", "first aid,hospital,emergency room", "medical,kit"),
      g("love", "heart.fill", "heart", "therapy,therapist,counseling,date night,anniversary", "heart,valentine"),
      g("health record", "heart.text.square.fill", "pulse", "blood test,blood work,lab results", "medical,results"),
      g("mental health", "brain.head.profile", "brain", "psychiatrist,psychologist,meditation", "mind,think,adhd"),
      g("hearing", "ear.fill", "ear", "audiologist,hearing test", "ear"),
      g("breathing", "lungs.fill", "wind", "pulmonologist,breathwork", "lungs,breathe"),
      g("injury", "bandage.fill", "bandage", "bandage,stitches", "wound,hurt"),
      g("weight", "scalemass.fill", "scale", "weigh in", "scale,diet"),
      g("accessibility", "figure.roll", "accessibility", "", "wheelchair,mobility"),
      g("hotel or sleep", "bed.double.fill", "bed", "hotel,airbnb,bedtime,nap", "sleep,bed,rest"),
    ],
  },
  {
    title: "Family & pets",
    icons: [
      g("kids", "figure.and.child.holdinghands", "kids", "daycare,preschool,babysitter,playdate,school drop off,school pickup", "child,parent,family"),
      g("family", "figure.2.and.child.holdinghands", "people", "family dinner,family time,family visit", "parents,kids"),
      g("baby", "teddybear.fill", "baby", "baby shower,nursery,diapers", "toy,infant"),
      g("stroller", "stroller.fill", "baby", "", "baby,walk"),
      g("pet", "pawprint.fill", "paw", "vet,groomer,pet food,kennel,litter box", "animal,paw"),
      g("dog", "dog.fill", "paw", "dog,puppy,dog walk", "pet"),
      g("cat", "cat.fill", "paw", "cat,kitten", "pet"),
      g("bird", "bird.fill", "bird", "bird,birdseed", "pet"),
      g("fish", "fish.fill", "fish", "aquarium,fishing,fish tank", "pet,seafood"),
      g("rabbit", "hare.fill", "paw", "rabbit,bunny", "pet,fast"),
      g("turtle", "tortoise.fill", "paw", "turtle,tortoise", "pet,slow"),
      g("reptile", "lizard.fill", "bug", "lizard,gecko", "pet"),
      g("bugs", "ladybug.fill", "bug", "exterminator,pest control", "insect,bug"),
      g("friends", "figure.2.arms.open", "people", "", "people,hug"),
      g("person", "person.fill", "person", "", "someone,contact"),
      g("group", "person.3.fill", "people", "team lunch,all hands,town hall", "crowd,people,team"),
    ],
  },
  {
    title: "Food & drink",
    icons: [
      g("meal", "fork.knife", "fork", "lunch,dinner,breakfast,brunch,restaurant,potluck", "food,eat"),
      g("cooking", "frying.pan.fill", "pan", "cook,cooking,meal prep", "pan,kitchen"),
      g("baking", "oven.fill", "oven", "bake,baking,sourdough", "oven"),
      g("fridge", "refrigerator.fill", "fridge", "fridge,defrost", "food,kitchen"),
      g("coffee", "cup.and.saucer.fill", "coffee", "coffee,tea,cafe", "drink,espresso"),
      g("mug", "mug.fill", "coffee", "hot chocolate,cocoa", "drink,beer"),
      g("drinks", "wineglass.fill", "wine", "drinks,happy hour,wine,cocktails", "bar,drink"),
      g("water bottle", "waterbottle.fill", "bottle", "hydrate", "water,drink"),
      g("birthday", "birthday.cake.fill", "cake", "birthday,bday,cake", "party"),
      g("vegetables", "carrot.fill", "carrot", "vegetables,farmers market,csa", "carrot,food,diet"),
      g("takeout", "takeoutbag.and.cup.and.straw.fill", "bag", "takeout,doordash", "fast food,delivery"),
      g("popcorn", "popcorn.fill", "film", "popcorn", "snack,cinema"),
      g("groceries", "cart.fill", "cart", "groceries,grocery,costco,supermarket", "shopping,food"),
      g("basket", "basket.fill", "basket", "", "market,shopping,picnic"),
    ],
  },
  {
    title: "Home & chores",
    icons: [
      g("home", "house.fill", "home", "house,apartment,lease,smoke alarm", "home"),
      g("keys", "key.fill", "key", "keys,locksmith,spare key", "lock"),
      g("lock", "lock.fill", "lock", "password,locks", "security"),
      g("laundry", "washer.fill", "appliance", "laundry,washing machine", "wash,clothes"),
      g("dryer", "dryer.fill", "appliance", "dryer,dryer vent", "laundry"),
      g("dishes", "dishwasher.fill", "appliance", "dishes,dishwasher", "kitchen"),
      g("clothes", "tshirt.fill", "shirt", "dry cleaning,dry cleaner,clothes,uniform,tailor", "shirt,laundry"),
      g("shoes", "shoe.fill", "tag", "shoes,cobbler", "sneakers"),
      g("trash", "trash.fill", "trash", "trash,garbage,recycling,compost,bins", "waste"),
      g("plants", "leaf.fill", "leaf", "plants,garden,gardening,lawn,ficus,basil,mow,mower,rake,repot,water the ficus", "leaf,yard"),
      g("trees", "tree.fill", "tree", "christmas tree,tree trimming,arborist", "yard,forest"),
      g("flowers", "camera.macro", "flower", "flowers,florist,bouquet", "flower"),
      g("repair", "wrench.and.screwdriver.fill", "wrench", "repair,plumber,electrician,maintenance,faucet,handyman", "fix,tools"),
      g("building", "hammer.fill", "hammer", "hammer,carpentry,woodworking,renovation", "build,tools,diy"),
      g("assembly", "screwdriver.fill", "wrench", "assemble,screwdriver", "tools"),
      g("painting walls", "paintbrush.pointed.fill", "brush", "repaint,paint the", "paint,brush"),
      g("light", "lightbulb.fill", "bulb", "lightbulb,light bulb,brainstorm", "idea,lamp"),
      g("desk lamp", "lamp.desk.fill", "lamp", "", "light,study"),
      g("fan", "fan.fill", "fan", "ceiling fan,hvac,air filter", "cooling"),
      g("heating", "heater.vertical.fill", "flame", "heater,furnace,boiler,radiator", "heat"),
      g("air conditioning", "air.conditioner.horizontal.fill", "wind", "air conditioning,ac service", "cooling"),
      g("water supply", "spigot.fill", "drop", "water bill,sprinklers,hose", "tap,plumbing"),
      g("water", "drop.fill", "drop", "water filter,humidifier", "drop,liquid"),
      g("fire", "flame.fill", "flame", "fireplace,chimney,bonfire,campfire", "fire,hot"),
      g("bath", "bathtub.fill", "bath", "bath,bathtub", "bathroom"),
      g("shower", "shower.fill", "shower", "shower", "bathroom"),
      g("toilet", "toilet.fill", "bath", "toilet", "bathroom"),
      g("furniture", "sofa.fill", "sofa", "couch,sofa,furniture", "living room"),
      g("chair", "chair.fill", "sofa", "chairs,office chair", "seat"),
      g("table", "table.furniture.fill", "sofa", "desk,dining table,coffee table", "furniture"),
      g("windows", "window.vertical.closed", "window", "wash the windows,clean windows,window cleaning,blinds,curtains", "window"),
      g("door", "door.left.hand.closed", "door", "front door,garage door", "entry"),
      g("cleaning", "bubbles.and.sparkles.fill", "sparkles", "cleaning,deep clean,cleaners,housekeeper,vacuum", "clean,tidy,sparkle"),
      g("package", "shippingbox.fill", "box", "package,parcel,usps,fedex,shipping,postcards,post office", "box,delivery,mail"),
      g("storage", "archivebox.fill", "archive", "storage,declutter", "box,archive"),
    ],
  },
  {
    title: "Errands",
    icons: [
      g("shopping", "bag.fill", "bag", "shopping,mall,target run", "bag,store"),
      g("gift", "gift.fill", "gift", "gift,gifts", "present"),
      g("store", "storefront.fill", "store", "hardware store,pharmacy pickup", "shop,market"),
      g("sale", "tag.fill", "tag", "garage sale,yard sale", "price,label"),
      g("returns", "barcode", "barcode", "", "scan,code"),
      g("email", "envelope.fill", "mail", "email,inbox,newsletter", "mail,letter"),
      g("letters", "mail.stack.fill", "mail", "mail,letters,thank you notes", "post"),
      g("haircut", "scissors", "scissors", "haircut,barber,salon", "cut,hair"),
      g("hair care", "comb.fill", "scissors", "hair color,hair appointment", "hair,styling"),
      g("beauty", "sparkles", "sparkles", "manicure,pedicure,facial,spa,nails", "shine,special"),
      g("fun", "face.smiling.fill", "smile", "", "smile,happy"),
      g("volunteering", "hand.raised.fill", "hand", "volunteer,volunteering", "hand,help,stop"),
      g("official", "checkmark.seal.fill", "badge", "notary,certification", "verified,approve"),
      g("id", "person.text.rectangle.fill", "id", "drivers license,renew license,id card", "identity,badge"),
      g("signature", "signature", "pen", "signature,sign lease", "sign"),
    ],
  },
  {
    title: "Money",
    icons: [
      g("payment", "creditcard.fill", "card", "bill,bills,invoice,rent,payment,tuition", "card,pay"),
      g("money", "dollarsign.circle.fill", "dollar", "budget,payroll,reimbursement,taxes,tax,expenses", "cash,finance"),
      g("cash", "banknote.fill", "dollar", "atm,cash,allowance", "money"),
      g("bank", "building.columns.fill", "bank", "bank,mortgage,courthouse,jury duty", "court,government,museum"),
      g("investing", "chart.line.uptrend.xyaxis", "trend", "investing,investment,401k,retirement,stocks", "finance,growth"),
      g("interest", "percent", "percent", "interest rate,refinance", "percent,discount"),
      g("wallet", "wallet.pass.fill", "wallet", "", "tickets,pass"),
      g("legal", "scroll.fill", "scroll", "last will,living will,estate planning", "document,law"),
      g("insurance", "shield.fill", "shield", "insurance", "protect,security"),
      g("checklist", "list.bullet.clipboard.fill", "list", "checklist,inventory", "list,clipboard"),
    ],
  },
  {
    title: "Travel",
    icons: [
      g("car", "car.fill", "car", "car,carpool,parking,dmv,oil change,mechanic", "drive,vehicle"),
      g("fuel", "fuelpump.fill", "fuel", "fuel,gasoline,gas station", "gas"),
      g("charging", "bolt.car.fill", "bolt", "charge the car,ev charging", "electric,car"),
      g("road trip", "car.side.fill", "car", "road trip,car wash,car rental", "drive"),
      g("driving lesson", "steeringwheel", "wheel", "driving lesson,drivers ed,road test", "drive"),
      g("bus", "bus.fill", "bus", "bus", "transit"),
      g("train", "tram.fill", "bus", "tram,light rail,metro,subway", "transit,rail"),
      g("rail", "train.side.front.car", "bus", "amtrak,train ride", "rail"),
      g("ferry", "ferry.fill", "ship", "ferry,cruise", "boat,ship"),
      g("sailing", "sailboat.fill", "ship", "sailing,sailboat", "boat"),
      g("flight", "airplane", "plane", "flight,flights,airport,airplane,tsa", "plane,travel,fly"),
      g("departure", "airplane.departure", "plane", "fly to,departure", "leave,takeoff"),
      g("arrival", "airplane.arrival", "plane", "arrival,arrives,lands", "land"),
      g("luggage", "suitcase.fill", "suitcase", "suitcase,luggage,packing list", "bag,trip"),
      g("trip", "suitcase.rolling.fill", "suitcase", "business trip", "travel"),
      g("vacation", "beach.umbrella.fill", "umbrella", "vacation,beach,pto,holiday", "sun,off"),
      g("map", "map.fill", "map", "itinerary", "directions,route"),
      g("place", "mappin.and.ellipse", "pin", "", "location,pin,address"),
      g("abroad", "globe.americas.fill", "globe", "passport,visa", "world,international,earth"),
      g("camping", "tent.fill", "tent", "camping,campsite", "tent,outdoors"),
      g("mountains", "mountain.2.fill", "mountain", "mountains,climbing trip", "hill,outdoors"),
      g("sightseeing", "binoculars.fill", "binoculars", "birdwatching,birding,sightseeing", "look,search"),
      g("scooter", "scooter", "bike", "scooter", "ride"),
      g("moving", "truck.box.fill", "truck", "movers,moving truck,moving day", "truck,delivery"),
    ],
  },
  {
    title: "Sports & fitness",
    icons: [
      g("running", "figure.run", "run", "running,jog,jogging,5k,10k,marathon", "run,exercise"),
      g("walk", "figure.walk", "walk", "walk the,go for a walk", "steps,walking"),
      g("workout", "dumbbell.fill", "dumbbell", "gym,workout,lifting,weights,crossfit", "exercise,strength"),
      g("strength training", "figure.strengthtraining.traditional", "dumbbell", "strength training,deadlift,squats", "barbell"),
      g("gymnastics", "figure.gymnastics", "run", "gymnastics", "tumbling"),
      g("swimming", "figure.pool.swim", "waves", "swim,swimming,pool practice", "water"),
      g("dance", "figure.dance", "music", "dance,ballet,dancing", "move"),
      g("yoga", "figure.yoga", "accessibility", "yoga", "stretch"),
      g("pilates", "figure.pilates", "accessibility", "pilates", "core"),
      g("spin class", "figure.indoor.cycle", "bike", "spin class,peloton", "bike"),
      g("bike", "bicycle", "bike", "bike,biking,cycling", "ride"),
      g("hiking", "figure.hiking", "mountain", "hike,hiking", "trail"),
      g("climbing", "figure.climbing", "mountain", "climbing,bouldering", "wall"),
      g("skating", "figure.skating", "snow", "skating,ice rink", "ice"),
      g("skiing", "figure.skiing.downhill", "snow", "ski,skiing", "snow"),
      g("snowboarding", "figure.snowboarding", "snow", "snowboarding,snowboard", "snow"),
      g("rowing", "figure.rower", "waves", "rowing,crew practice", "boat"),
      g("surfing", "figure.surfing", "waves", "surfing,surf", "wave"),
      g("martial arts", "figure.martial.arts", "run", "karate,taekwondo,judo,jiu jitsu", "fight"),
      g("boxing", "figure.boxing", "dumbbell", "boxing", "fight,punch"),
      g("fencing", "figure.fencing", "run", "fencing", "sword"),
      g("archery", "figure.archery", "target", "archery", "bow"),
      g("horse riding", "figure.equestrian.sports", "run", "horse,riding lesson,equestrian", "pony"),
      g("soccer", "soccerball", "ball", "soccer", "football,ball"),
      g("basketball", "basketball.fill", "ball", "basketball", "ball,hoops"),
      g("baseball", "baseball.fill", "ball", "baseball,t ball,softball", "ball"),
      g("football", "football.fill", "ball", "football", "ball"),
      g("volleyball", "volleyball.fill", "ball", "volleyball", "ball"),
      g("tennis", "tennis.racket", "ball", "tennis", "racket"),
      g("tennis ball", "tennisball.fill", "ball", "pickleball", "racket"),
      g("hockey", "hockey.puck.fill", "ball", "hockey", "ice"),
      g("golf", "figure.golf", "flag", "golf,tee time", "club"),
      g("bowling", "figure.bowling", "ball", "bowling", "alley"),
      g("competition", "trophy.fill", "trophy", "tournament,competition,championship", "award,win,prize"),
      g("award", "medal.fill", "medal", "awards,medal ceremony", "prize"),
      g("game", "sportscourt.fill", "trophy", "home game,away game", "field,court,match"),
      g("timer", "stopwatch.fill", "stopwatch", "swim meet,track meet", "time,race"),
      g("race", "flag.checkered", "flag", "race day,fun run", "finish"),
    ],
  },
  {
    title: "Work & school",
    icons: [
      g("meeting", "person.2.fill", "people", "meeting,1:1,one on one,standup,sync,huddle,office hours", "people,chat"),
      g("presentation", "person.wave.2.fill", "megaphone", "presentation,keynote,defense,lecture", "talk,speak"),
      g("video call", "web.camera.fill", "video", "zoom,video call,webinar,facetime", "meet,camera"),
      g("phone call", "phone.fill", "phone", "phone", "call"),
      g("work", "briefcase.fill", "briefcase", "interview,job fair,career fair", "job,business,office"),
      g("office", "building.2.fill", "building", "site visit,office move", "company,work,campus"),
      g("class", "graduationcap.fill", "grad", "class,course,seminar,school,exam,quiz,graduation,midterm,midterms,homework,commencement", "study,university"),
      g("reading", "book.fill", "book", "reading,library,book club,journal club", "book,study"),
      g("library", "books.vertical.fill", "books", "literature review,bibliography", "books,shelf"),
      g("writing", "pencil.and.outline", "pen", "writing,draft,manuscript,essay,revisions", "write,edit"),
      g("pencil", "pencil", "pen", "tutoring,tutor", "write,edit"),
      g("annotating", "highlighter", "pen", "proofread,annotate", "mark,edit"),
      g("document", "doc.text.fill", "scroll", "report,paperwork,application,contract,proposal,syllabus", "file,paper"),
      g("folder", "folder.fill", "folder", "portfolio", "files"),
      g("attachment", "paperclip", "paperclip", "", "attach,clip"),
      g("data", "chart.bar.fill", "bar", "analysis,data,dashboard,metrics", "chart,stats"),
      g("survey", "chart.pie.fill", "pie", "survey,poll results", "chart"),
      g("math", "function", "bar", "math,statistics,calculus,algebra", "equation"),
      g("science", "atom", "atom", "physics,chemistry,science", "research"),
      g("lab", "testtube.2", "flask", "lab,experiment", "test,science"),
      g("research", "flask.fill", "flask", "research", "science,chemistry"),
      g("computer", "laptopcomputer", "laptop", "laptop,computer,software,deploy,coding", "code,tech"),
      g("desktop", "desktopcomputer", "laptop", "it support", "computer,screen"),
      g("server", "server.rack", "server", "server,backup,backups", "hosting,data"),
      g("terminal", "terminal.fill", "terminal", "hotfix", "code,shell"),
      g("bug", "ant.fill", "bug", "bug fix,debugging", "error"),
      g("printing", "printer.fill", "printer", "print,printing,printer", "paper"),
      g("calendar", "calendar", "calendar", "schedule review,calendar", "date,plan"),
      g("deadline", "clock.fill", "clock", "deadline,due date", "time,late"),
      g("alarm", "alarm.fill", "alarm", "wake up,alarm", "morning,clock"),
      g("waiting", "hourglass", "hourglass", "waiting on", "time"),
      g("goals", "target", "target", "goals,okrs,planning retreat", "aim,focus"),
      g("done", "checkmark.circle.fill", "badge", "", "check,complete"),
      g("announcement", "megaphone.fill", "megaphone", "announcement,campaign,marketing", "promote,shout"),
      g("news", "newspaper.fill", "news", "newspaper,press release", "article,media"),
      g("website", "globe", "globe", "website,domain renewal", "web,internet"),
    ],
  },
  {
    title: "Fun & hobbies",
    icons: [
      g("music", "music.note", "music", "music,concert,piano,violin,guitar,choir", "song"),
      g("singing", "music.mic", "mic", "karaoke,singing,voice lesson", "microphone"),
      g("piano", "pianokeys", "music", "piano lesson", "keyboard,music"),
      g("band", "guitars.fill", "music", "band practice,guitar lesson", "music"),
      g("listening", "headphones", "headphones", "podcast", "audio"),
      g("theatre", "theatermasks.fill", "smile", "theater,theatre,musical,rehearsal", "play,drama"),
      g("movie", "film.fill", "film", "movie,cinema", "film"),
      g("tv", "tv.fill", "tv", "season finale", "show,television"),
      g("games", "gamecontroller.fill", "gamepad", "game night,gaming", "play,video game"),
      g("board games", "dice.fill", "dice", "board games,dnd,dungeons", "dice,play"),
      g("puzzle", "puzzlepiece.fill", "puzzle", "puzzle,escape room", "piece"),
      g("cards", "suit.spade.fill", "dice", "poker,card game", "cards"),
      g("photos", "camera.fill", "camera", "photos,photoshoot,photo session", "camera,picture"),
      g("art", "paintbrush.fill", "brush", "art,painting,pottery,drawing", "craft,paint"),
      g("design", "paintpalette.fill", "brush", "art class,art show", "color,paint"),
      g("tickets", "ticket.fill", "ticket", "tickets,museum,exhibit,zoo", "event,admission"),
      g("bookshop", "books.vertical", "books", "bookstore", "books"),
    ],
  },
  {
    title: "Events",
    icons: [
      g("party", "party.popper.fill", "party", "party,celebration,wedding,reunion", "celebrate"),
      g("balloons", "balloon.2.fill", "party", "kids party,balloons", "birthday,party"),
      g("fireworks", "fireworks", "sparkles", "fireworks,new years eve", "celebrate"),
      g("special", "crown.fill", "crown", "coronation", "royal,vip"),
      g("star", "star.fill", "star", "", "favorite,important"),
      g("flag", "flag.fill", "flag", "election,early voting,vote", "milestone,important"),
      g("ballot", "checkmark.square.fill", "checksq", "ballot", "vote"),
      g("ceremony", "hands.clap.fill", "party", "ceremony,recital", "applause"),
      g("church", "cross.fill", "cross", "church,sunday mass", "religion,service"),
      g("night", "moon.stars.fill", "moon", "full moon,stargazing,sleepover", "moon,evening"),
      g("sunny", "sun.max.fill", "sun", "sunrise,summer camp", "sun,day"),
      g("winter", "snowflake", "snow", "snow,first frost", "cold,freeze"),
      g("holidays", "gift.circle.fill", "gift", "christmas,hanukkah", "present,season"),
      g("urgent", "exclamationmark.triangle.fill", "alert", "", "warning,alert,important"),
      g("reminder", "bell.fill", "bell", "", "alert,notify"),
      g("pinned", "pin.fill", "thumbtack", "", "note,important"),
      g("bookmark", "bookmark.fill", "bookmark", "", "save"),
    ],
  },
  {
    title: "Nature",
    icons: [
      g("rain", "cloud.rain.fill", "rain", "gutters", "weather,storm"),
      g("snowfall", "cloud.snow.fill", "cloudsnow", "snow removal,shovel snow", "weather"),
      g("wind", "wind", "wind", "leaf blower", "weather,air"),
      g("temperature", "thermometer.medium", "thermometer", "fever,sick day", "weather,sick,thermometer"),
      g("umbrella", "umbrella.fill", "umbrella", "", "rain,weather"),
      g("evening", "sunset.fill", "sunset", "sunset", "dusk"),
      g("lake", "water.waves", "waves", "lake day,kayak,kayaking,canoe", "water,swim"),
    ],
  },
];

// Build lookup maps & rule index mirroring Glyphs.swift
const ICON_BY_SYMBOL = new Map();
const RULE_INDEX = new Map();
const SEARCH_META = new Map();

// Legacy symbol alias from earlier web icon set
const SYMBOL_ALIASES = {
  "video.fill": "web.camera.fill",
};

for (const group of ICON_GROUPS) {
  const groupWords = titleWords(group.title);
  for (const entry of group.icons) {
    ICON_BY_SYMBOL.set(entry.symbol, entry);
    const wordList = entry.words.split(",").map((s) => s.trim()).filter(Boolean);
    const alsoList = entry.also.split(",").map((s) => s.trim()).filter(Boolean);
    for (const phrase of wordList) {
      const k = normalizeIconKey(phrase);
      if (k && !RULE_INDEX.has(k)) RULE_INDEX.set(k, entry.symbol);
    }
    const searchWords = [
      ...groupWords,
      ...titleWords(entry.name),
      ...wordList.flatMap(titleWords),
      ...alsoList.flatMap(titleWords),
    ];
    SEARCH_META.set(entry.symbol, searchWords);
  }
}

const GENERAL_WORDS = new Set(["class", "course", "school", "meeting", "sync", "party"]);
const FILLER_WORDS = new Set(["the", "and", "for", "with", "from", "our", "your", "today", "tomorrow"]);
const PHRASAL_VERBS = new Set([
  "pick up", "drop off", "sign up", "follow up", "check in", "check out",
  "set up", "clean up", "call back",
]);
const VERBS = {
  "pick up": "car.fill",
  "drop off": "car.fill",
  call: "phone.fill",
  "call back": "phone.fill",
  text: null,
  email: "envelope.fill",
  buy: "cart.fill",
  order: "bag.fill",
  pay: "creditcard.fill",
  send: null,
  submit: null,
  review: null,
  write: "pencil.and.outline",
  read: "book.fill",
  book: null,
  schedule: null,
  renew: null,
  return: null,
  clean: null,
  "clean up": null,
  fix: null,
  cancel: null,
  sign: null,
  "sign up": null,
  "follow up": null,
  check: null,
  "check in": null,
  "check out": null,
  "set up": null,
  pack: null,
  file: null,
  finish: null,
  prep: null,
  plan: null,
  meet: "person.2.fill",
  visit: null,
  water: null,
  feed: null,
  walk: null,
  wash: null,
  take: null,
  make: null,
  get: null,
  update: null,
  ask: null,
};

function leadingAction(words) {
  const two = words.slice(0, 2).join(" ");
  if (PHRASAL_VERBS.has(two)) return two;
  const first = words[0];
  if (first && Object.prototype.hasOwnProperty.call(VERBS, first)) return first;
  return null;
}

function findTopics(words) {
  const found = [];
  for (let start = 0; start < words.length; start += 1) {
    const endCap = Math.min(start + 3, words.length);
    for (let end = start; end < endCap; end += 1) {
      const phrase = words.slice(start, end + 1).join(" ");
      const sym = RULE_INDEX.get(phrase);
      if (sym) found.push({ word: phrase, symbol: sym });
    }
  }
  return found;
}

function containsPhrase(words, phrase) {
  const needle = titleWords(phrase).join(" ");
  if (!needle) return false;
  return ` ${words.join(" ")} `.includes(` ${needle} `);
}

function inferSubject(words, symbol) {
  const topics = findTopics(words);
  const fitting = topics.find((t) => t.symbol === symbol);
  if (fitting) return { kind: "topic", value: fitting.word };
  const act = leadingAction(words);
  if (act) return { kind: "action", value: act };
  if (topics.length) return { kind: "topic", value: topics[topics.length - 1].word };
  for (let i = words.length - 1; i >= 0; i -= 1) {
    const w = words[i];
    if (w.length > 2 && !FILLER_WORDS.has(w)) {
      return { kind: "topic", value: w };
    }
  }
  return null;
}

const _subjectMemo = new Map();
const _SUBJECT_MEMO_LIMIT = 1000;

function pickFromChoices(words, key, iconPrefs) {
  if (!iconPrefs || typeof iconPrefs !== "object") return undefined;
  if (Object.prototype.hasOwnProperty.call(iconPrefs, key)) {
    const exact = iconPrefs[key];
    if (exact === "" || (typeof exact === "string" && exact.length > 0)) return exact;
  }
  // Carry manual choices over to similar titles (matching Glyphs.swift)
  const act = leadingAction(words);
  const hay = ` ${words.join(" ")} `;
  for (const [otherKey, chosen] of Object.entries(iconPrefs)) {
    if (typeof chosen !== "string" || !chosen) continue;
    const memoKey = `${otherKey}\0${chosen}`;
    let subj = _subjectMemo.get(memoKey);
    if (subj === undefined) {
      const theirs = otherKey.split(" ").filter(Boolean);
      const raw = inferSubject(theirs, chosen);
      subj = raw ? (raw.kind === "topic" ? { kind: raw.kind, value: raw.value, needle: ` ${raw.value} ` } : raw) : null;
      if (_subjectMemo.size >= _SUBJECT_MEMO_LIMIT) _subjectMemo.clear();
      _subjectMemo.set(memoKey, subj);
    }
    if (!subj) continue;
    if (subj.kind === "action" && act === subj.value) return chosen;
    if (subj.kind === "topic" && hay.includes(subj.needle)) return chosen;
  }
  return undefined;
}

function ruledSymbol(words) {
  const found = findTopics(words);
  const specific = found.filter((t) => !GENERAL_WORDS.has(t.word));
  const pool = specific.length ? specific : found;
  if (pool.length) {
    let best = pool[0];
    for (let i = 1; i < pool.length; i += 1) {
      if (pool[i].word.length > best.word.length) best = pool[i];
    }
    return best.symbol;
  }
  const act = leadingAction(words);
  if (act && typeof VERBS[act] === "string") return VERBS[act];
  return null;
}

// Fallback SVG lookup for any synced SF Symbol outside the built-in catalog
const FALLBACK_KEYWORDS = [
  ["car", "car"], ["train", "bus"], ["bus", "bus"], ["plane", "plane"], ["airplane", "plane"],
  ["bike", "bike"], ["walk", "walk"], ["run", "run"], ["heart", "heart"], ["star", "star"],
  ["book", "book"], ["doc", "scroll"], ["note", "scroll"], ["mail", "mail"], ["envelope", "mail"],
  ["phone", "phone"], ["video", "video"], ["camera", "camera"], ["music", "music"], ["clock", "clock"],
  ["alarm", "alarm"], ["bell", "bell"], ["flag", "flag"], ["home", "home"], ["house", "home"],
  ["cart", "cart"], ["bag", "bag"], ["gift", "gift"], ["dollar", "dollar"], ["credit", "card"],
  ["calendar", "calendar"], ["person", "people"], ["leaf", "leaf"], ["flame", "flame"],
  ["sun", "sun"], ["moon", "moon"], ["cloud", "rain"], ["snow", "snow"], ["lock", "lock"],
  ["key", "key"], ["shield", "shield"], ["wrench", "wrench"], ["hammer", "hammer"],
  ["trophy", "trophy"], ["pin", "pin"], ["globe", "globe"], ["chart", "bar"],
];

export function getIconEntry(symbol) {
  if (!symbol || typeof symbol !== "string") return null;
  const resolved = SYMBOL_ALIASES[symbol] || symbol;
  if (ICON_BY_SYMBOL.has(resolved)) return ICON_BY_SYMBOL.get(resolved);
  const low = symbol.toLowerCase();
  for (const [kw, pathKey] of FALLBACK_KEYWORDS) {
    if (low.includes(kw)) {
      return { name: symbol, symbol, words: "", also: "", svg: svg(P[pathKey]) };
    }
  }
  return { name: symbol, symbol, words: "", also: "", svg: svg(P.tag) };
}

export function resolveIconSymbol(title, iconPrefs = {}) {
  const words = titleWords(title);
  const key = words.join(" ");
  if (!key || key === "untitled") return null;
  const chosen = pickFromChoices(words, key, iconPrefs);
  if (chosen !== undefined) {
    return chosen === "" ? null : chosen;
  }
  return ruledSymbol(words);
}

export function renderIconHtml(title, iconPrefs = {}) {
  const symbol = resolveIconSymbol(title, iconPrefs);
  const entry = getIconEntry(symbol);
  if (!entry) return "";
  return `<span class="ev-title-icon" aria-hidden="true">${entry.svg}</span>`;
}

export function searchIconGroups(query = "") {
  const typed = titleWords(query);
  if (!typed.length) return ICON_GROUPS;
  const out = [];
  for (const group of ICON_GROUPS) {
    const icons = group.icons.filter((entry) => {
      const known = SEARCH_META.get(entry.symbol) || [];
      return typed.every((word) => known.some((k) => k.startsWith(word)));
    });
    if (icons.length) out.push({ title: group.title, icons });
  }
  return out;
}
