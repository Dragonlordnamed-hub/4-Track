# Quatre Pistes

A pocket four-track recorder for iPhone, served with GitHub Pages and added to the Home Screen.

- Four tracks with pan, fader, meter, arm, mute and solo
- Per-track HPF, low / mid (with frequency) / high EQ, compressor, drive and tape character; tracks can be renamed
- Metronome: tempo, tap tempo, 2/4 to 6/4, click volume, count-in (1 or 2 bars), pre-roll (2 or 4 s)
- Loop: one-tap toggle, drag the ends on the bar, gapless repeat, recording with loop on records just the loop
- Bookmarks, 15-second jumps, punch-in and punch-out
- Input panel: pick iPhone mic, AirPods, headset or USB interface; monitoring; overdub timing
- Songs: as many as you like, each with its own tracks, mix, tempo and loop
- Bounce shares a .zip with the mix and a dry WAV per track

Takes are stored on the device (IndexedDB), not in this repo.

## Hosting

Cloudflare (Workers Builds) linked to this private repo. Deploy command `npx wrangler deploy`, settings in `wrangler.jsonc`, files left out in `.assetsignore`.
`_headers` ships the security headers and allows the microphone for this site only.

Install: open the pages.dev address in Safari → Share → Add to Home Screen.
