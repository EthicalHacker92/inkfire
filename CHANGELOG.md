# InkFire changelog

## 3.1.0 — 2026-07-06

The Bookshelf update. Ideas adopted from the community Bookshelf plugin,
implemented fresh on InkFire's own architecture:

- **Library hero card** — the book you're in the middle of sits above the
  grid with cover, progress and time left. Tap to read, hold for details.
- **Swipe up to expand** — hides the hero for a bigger grid; swipe down
  brings it back. The choice is remembered.
- **Status chips** — Everything / Reading / Unread / Done, on top of the
  existing All / Books / Manga lanes.
- **Sorting** — Recent, Author, or Series (volumes ordered correctly).
- **Unified book modal** — hold any cover: Details (with Open and a
  mark-finished override), Notes (your highlights, read-only from KOReader),
  and Tags. Tags and overrides live in InkFire's own store — book files and
  KOReader data are never modified.
- **Settings** — library labels on/off, 2-5 columns, update check on wake.
- **In-plugin update check** — compares against this GitHub repo and shows
  this changelog. Installing stays deliberate (deploy script or Transfer).

## 3.0.0 — 2026-07-05

Hearth home, library cover grid, WiFi transfer, reading stats and streaks.
