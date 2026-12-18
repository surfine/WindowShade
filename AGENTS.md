# WindowShade — agent instructions

## Build and repo layout

The app lives in `prototype/` and is built by `prototype/build.sh`; there is no
Xcode project. Build verification is `scripts/local-gate.sh check` (it runs
`./build.sh --check`), and `docs/testing.md` says which test layer a change
needs.

`site/` is plain HTML/CSS/JS with no framework or bundler; keep it that way
unless asked, because the site is deployed as-is.

`Topit/` is a git-ignored reference clone of another app, not this project.
`promo/`, `film/` and `video/` are git-ignored; rendered media from them stays
out of commits because of its size.

## Public copy

`docs/releases/` and `CHANGELOG.md` are read by Mac users through GitHub
Releases and the Sparkle appcast. Write them with `no-slop` and
`docs/copy-guide.md`, and leave out internal performance numbers, symbol and
test names, commit hashes and build UUIDs, because users can't act on them.

## Web motion (site/)

Animate only `transform` and `opacity`, and keep layout reads
(`getBoundingClientRect`, `offsetHeight`) out of per-frame loops, because
anything else forces layout every frame and stutters on phones. Honour
`prefers-reduced-motion`. The budget is LCP ≤ 2.5 s, CLS ≤ 0.1 and
INP ≤ 200 ms at p75 mobile; report a performance number only from a measured
Lighthouse or Performance-panel run, since reading the code cannot produce one.

## Skills

Skill descriptions already say when each applies; these are the choices they
leave open.

- Promo film: `windowshade-promo` first, then the `remotion-*` skills it points
  to.
- `album-to-story`, `huashu-art-motion` and `hairline-create` only when the
  request names them, because their descriptions also match ordinary video and
  drawing work.
