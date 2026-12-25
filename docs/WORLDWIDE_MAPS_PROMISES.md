# Worldwide Linux Maps — Features & Promises Specification

*Collaboratively authored by Gemini Neon (High), Claude Fable 5.2 (`maps-user`, `goal-guard`, `mem-cop`), Astra 6.3 (`planner`, `done-cop`, `seams-police`), and Claude Opus 5.6 (`apple-ux-critic`).*  
*Strictly user-oriented features and promises — no implementation or code prescriptions.*

---

## 1. Mission & Verification Standard

Build a **genuinely Apple-Maps-caliber, worldwide Linux desktop Maps application** backed by open OpenStreetMap data, proving our standalone Zig reactive engine (`packages/reactive_graph` + `packages/reactive_stores`) under real planet-scale streaming, dynamic catalogs, network races, cancellation, and 60 fps motion.

**Proof of Done (every wave, every feature):**
- Unit tests, mocks, endpoint checks, and static screenshots alone **never** prove done.
- For **every** implementable feature, `maps-user` (Claude Fable 5.2) launches the real Linux GTK4 build on real data, performs live multi-city errands, inspects screenshots and frame timings, and renders an explicit per-feature verdict that it looks and feels **at least as good as Apple Maps**.
- `apple-ux-critic` (Claude Opus 5.6) audits multi-city, multi-zoom visual craft (Light & Dark, 1× & 2×).
- `seams-police`, `mem-cop`, `done-cop`, and `goal-guard` enforce reactive integrity, flat memory/disk bounds, real-app stability, and zero goal displacement.
- Existing offline Portland browsing, saves, trips, and `zig build test` (zero leaks) must remain working at the end of every wave.

---

## 2. Prioritized Feature Waves (Most Important → Least Important)

### Wave 1 (W1) — Worldwide Map, 60 fps Motion, Styles & Clean Chrome *(Hard Gate Before W2)*
- **Planet-scale map (zooms 2–19):** Smooth continuous exploration from the whole world down to individual buildings anywhere on Earth (Tokyo, Paris, Cairo, Austin, São Paulo, rural Montana, Reykjavík — crossing the date line cleanly).
- **Zoom-appropriate cartography:**
  - `z2–4`: Oceans, land tints, country borders, country & ocean names (zero repeated/clipped labels).
  - `z5–8`: States/provinces, importance-ranked major cities, motorways, large lakes & parks.
  - `z9–12`: City shape, water, green space, motorway shields, districts, airports, main rail.
  - `z13–15`: Neighborhood names, full street grid, transit stations, major landmarks (~25 named places max on screen by default; no confetti dots).
  - `z16–19`: Building footprints (with gentle height depth where available), paths, one-way arrows, shops revealed by importance.
- **Multilingual, collision-free labels:** Upright, non-overlapping, non-flickering labels in the user's language (plus local script where different, e.g. Tokyo / Cairo / Athens) with zero missing-glyph boxes.
- **Apple-Maps-grade motion & input:**
  - 1:1 pointer drag with natural inertial coasting; continuous pointer-anchored scroll zoom; trackpad two-finger pan & pinch zoom; double-click & `+/-` zoom; smooth interruptible rise-travel-descend fly-to (grabbing mid-flight stops immediately).
  - Progressive sharpening over stretched parent/cached tiles — **zero blank or grey rectangles**.
- **Map styles & Light/Dark mode:** **Explore**, **Muted**, and **Transit** (rail/metro/tram forward, roads quiet) in both **Light** and **Dark** (designed dark palette — deep blue-grey land, darker water, crisp dark halos, matching dark GTK chrome — never an inversion or white flash on switch), following system preference or user override instantly without reloading tiles.
- **Clean hero-map chrome & Preferences:** Collapsible sidebar; compact floating controls (sidebar toggle, map style, Directions, share/copy); View menu for Compare, Overview, Coordinates Readout (Readout & Overview start OFF); latitude-accurate km/mi scale bar; visible attribution (`© OpenStreetMap contributors` / OpenFreeMap); quick coordinate / city jump; Preferences dialog (Theme, Map Style, Units km/mi, Wheel behavior, Offline-only toggle, Disk cache size limit, live disk usage & one-click Clear, instant Portland offline mode).

### Wave 2 (W2) — Worldwide Search, Instant Place Cards, Right-Click Context Menus & Dropped Pins
- **Unified global search & autocomplete:** Single box for places, street addresses, cities, categories (`coffee`, `pharmacy`), and coordinates in any script; debounced, polite, latest-query-only (older replies never overwrite newer typing); nearby bias that still finds `"Tokyo"` from Portland; deduplicated station/entrance results; clear name + category + locality + distance per row; keyboard navigation (arrows, Enter, Esc); editable/clearable recent searches; `"Search this area"` button after panning (never reshuffling results underneath the user).
- **Instant, non-blocking place cards:** Clicking any labelled place, search result, or dropped pin opens a card immediately with what the map/search already knows (never blocked on slow Overpass!); additional details (local `opening_hours` with Open/Closed now, phone, website, cuisine, wheelchair access, address) stream in asynchronously without reshuffling controls under the pointer, or honestly show `"More details unavailable · Retry"`. Missing facts are omitted (never `"unknown"`). Selected pin stays visible and clear of the card. Actions: Directions, Save to Guide, Copy/Share, Website, Open on OpenStreetMap.
- **Right-click context menu (and Menu / Shift+F10):** Opens **instantly** at the pointer before any network reply, filling in the reverse-geocoded place/address without resizing under the pointer. Context-aware actions for empty map, place, dropped pin, or route:
  - **Directions From Here** · **Directions To Here** · **Drop Pin** · **What's Here / Explore Here** · **Search Nearby** · **Measure Distance** · **Copy Coordinates** · **Center Map Here**.
  - Works offline for Drop Pin, Copy Coordinates, Measure Distance, and Center; explains clearly why network items are unavailable.
- **Dropped pins & Distance Measure tool:** Dropped pin lands cleanly, can be named, saved, moved, routed to, or removed. Measure tool lets users click a chain of points with live segment & running total in km/mi, undo last point, and `Esc` to exit.

### Wave 3 (W3) — Worldwide Multi-Stop Directions & Turn-by-Turn Navigation
- **Drive, Walk & Cycle anywhere on Earth:** From/To fields (searchable, right-clickable, or from Home/Work/dropped pins), swap endpoints, add/drag-reorder/remove intermediate stops (including repeat visits to the same place), and reverse trip.
- **Alternates & human-readable steps:** Distinct alternate routes labelled on the map with time and distance (`"without traffic"`), selectable by clicking the line or list; human-readable turn-by-turn steps with street names & chosen units; clicking any step frames that turn on the map; full route overview clear of panels.
- **Clean async recalculation & honesty:** Previous route stays clearly marked (`"Previous route · recalculating"`) while new inputs compute; rapid mode/stop changes coalesce to latest-only; impossible legs (e.g. driving across an ocean) explain clearly rather than hanging or faking another mode.

### Wave 4 (W4) — Guides / Collections, Home & Work, Compare & Polish
- **Guides / Collections:** User-created named collections with color/symbol, per-place notes, drag reorder, undo delete, frame-all-in-guide, `"Start trip from guide"`, and file import/export (preserving existing Portland saved places and `.zktrip` merge).
- **Home & Work favorites:** One-click favorites usable directly as route endpoints.
- **Enhanced Transit & Compare polish:** Coloured transit lines where open OSM data provides them (never guessed colors); Compare split pane and Overview staying synchronized cleanly across worldwide coordinates, styles, and routes.

### Wave 5 (W5) — Real Worldwide Offline Region Downloads & Trail Export
- **User-framed offline areas:** Frame any city/region on Earth, preview estimated download size & exactly what works offline before committing, download/pause/resume/cancel/update/delete multiple regions independently.
- **True offline continuity:** Protected offline downloads survive temporary cache clearing; disconnected browsing, search, and routing work inside downloaded regions (and always in bundled Portland) and honestly mark coverage edges outside them.
- **Simulated GPS trail & GPX 1.1 export** along any worldwide route.

### Explicitly Excluded (Absent, Never Faked or Greyed Out)
Look Around / street-level imagery, satellite photography, Apple Flyover / handcrafted 3D models, live traffic & traffic-adjusted ETAs, third-party ratings/reviews/photos, restaurant bookings, live transit departure timetables, and hill-shading/contours until an open elevation source is added.

---

## 3. Cross-Cutting Non-Functional Promises (Enforced From W1)

1. **Performance & Motion:** Locked **60 fps** pan, inertia, scroll-zoom, and fly-to at 1× and **4K HiDPI**; zero blank frames; input never blocked during animations or tile fetches; honors reduced-motion preference.
2. **Stability & Network Resilience:** Zero crashes, hangs, or GTK critical warnings. Polite client of free public OSM servers (identifying `User-Agent`, debounced search, bounded in-flight concurrency, backoff, disk cache, zero request storms on fling). Slow, disconnected, timed-out, or throttled services keep the map usable with honest status and retry, recovering automatically when online without restart. Agents test against cached/recorded replies by default with deliberate, bounded live runs.
3. **Memory & Disk Bounds (`mem-cop`):**
   - **Flat RAM over time & per-window ceiling:** Looped multi-continent world tours plateau after warm-up (steady-state per-view tile-picture store capped at 64 MiB, single-pane process RSS plateau <= 450 MiB at 4K @ 1.5x / <= 400 MiB at 1080p on integrated GPU); closing panes/windows reclaims session tile/texture resources and returns to flat baseline across 1,000 open/close cycles; clean exit reports zero leaks and zero live reactive handles/owners/effects/guards/nodes.
   - **Bounded disk cache:** User-visible & configurable disk cap (LRU eviction for browsed map tiles; explicit offline regions protected in their own budget); atomic writes (no orphaned temp files after crash/cancel); one-click Clear drops shown and actual disk usage to near zero; writes stay strictly inside app cache/config/data folders.
   - **Dynamic catalog replacement:** Swapping cities 500 times holds one city's catalog, never 500; continent flings immediately drop superseded in-flight requests.
4. **Accessibility & Input:** Full keyboard parity (`Ctrl+F`, `Ctrl+L`, `Ctrl+,`, arrows, `+/-`, `Menu`/`Shift+F10`, `Tab`, `Esc`, `Ctrl+Z`), always-visible focus, named controls, high-contrast Light & Dark palettes, zero clipped or overlapping layouts from narrow tiling columns (Hyprland/Sway) up to 4K monitors.
5. **Configurability & Privacy:** Light/Dark/System theme, Explore/Muted/Transit style, km/mi, wheel behavior, offline-only switch (verified **zero** outbound network packets when enabled), cache controls, session restore on relaunch, zero accounts, zero tracking/telemetry, transparent list of open data services in Preferences.
6. **Reactive Seams (`seams-police`):** One reactive source of truth per fact via public `packages/reactive_graph` + `packages/reactive_stores` APIs; zero shadow registries, direct cross-pane widget refreshes, or polling workarounds. Any library gap encountered is treated as a first-class library finding and fixed at the seam.
