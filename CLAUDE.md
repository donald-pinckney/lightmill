# Working on Lightmill

- **The maintainer's notes live in a private repository** checked out beside this one,
  `../lightmill-cloud`: the decisions log (`DECISIONS.md`), the status page, the roadmap,
  and the design docs (`docs/`). They don't go in this repository.
- **Decisions log.** `../lightmill-cloud/DECISIONS.md` records what's been decided, what's
  open and what was superseded. Update it after every *major* implementation milestone (a new subsystem, a
  change of approach, finishing or replacing something it lists), not after minor
  changes. Move replaced decisions to "Superseded" with the date and reason rather than
  deleting them.
- **Engine first, verified.** Logic goes in `LightmillCore` (or `LightmillGPU`) with tests, so it
  can be built and tested on Linux. The apps in `App/` stay thin.
- **Verification runs when it's needed, not on every pull request** (the maintainer,
  2026-12-15). CI on pull requests is only the quick checks (`checks.yml`: local-only,
  string catalogs, changelog; seconds, keep it under ~20). The full verification is
  `tools/check.sh`: the quick checks, the engine's tests (Apple tests included, with
  Metal's validation layer) and both apps built. Run it, or the tests that cover a change,
  before asking for review of anything that touches the engine or the apps, and say in the
  pull request what ran. `tools/release-alpha.sh` runs it before every release, and the
  engine's tests on Linux and macOS too (the Full tests workflow, also on demand).
- **Checks run once, and Linux's run on GitHub** (the maintainer, 2026-12-24), so that
  nobody waits for a queue on the maintainer's Mac:
  - **While working,** run only the tests that cover the change (`swift test --filter …`).
    Run `tools/check.sh` once, on the commit that's handed over.
    It runs a quarter of the engine tests' random trials; `tools/check.sh --full` runs them
    all, as GitHub and `tools/release-alpha.sh` do. A test that repeats something many times
    says how often with `trials(…)` (`LightmillTestSupport/Trials.swift`).
  - **Linux tests run on GitHub,** where several can run at once: push the branch, start
    `gh-bot workflow run tests.yml --ref <branch>`, and read it with `gh-bot run view <id>`.
    Check that it ran on the right commit. `tools/linux/test.sh` is for finding a Linux bug.
  - **A result counts for every commit with the same files** (the same
    `git rev-parse HEAD^{tree}`), so a rebase that changes none needs no new run.
  - **Pull requests that merge together need one full run,** on the last of them, over the
    current `main`. Two that each passed can still fail together.
  - **Only one heavy run at a time on the Mac** (`tools/check.sh`, `xcodebuild`), when several
    agents work there: `lockf -k <one lock file they share> <command>`.
  - **Read the result itself** ("All checks passed", the count of failures), not only that
    the command has ended.
  - **Keep array and arithmetic expressions in tests short:** GitHub's machine is slower, and
    the compiler gives up on long ones there.
- **Apple-only code is tested too.** Anything that needs Core Image, ImageIO or other
  Apple frameworks goes in `LightmillApple` (or another package target), not `App/`, with
  tests that run on a Mac. Test the property the user sees, end to end (file in, file
  or screen out), not only the step that changed. A change there isn't verified until
  those tests have run on a Mac; until then, say so.
- **CPU is the reference.** Every GPU kernel has a CPU implementation and a parity test.
  After changing `Shaders/Kernels.slang`, run `Shaders/build.sh` (it fetches the pinned
  slangc) and commit the outputs; `tools/check.sh` fails if they're stale.
- **Vendored LibRaw is never edited** (`LightmillCore/Sources/CLibRaw/LibRaw`). It's used under
  CDDL, which requires publishing changes to its files; adapt behaviour in
  `CLibRaw/shim` instead. It's upgraded only to releases, and each upgrade runs
  `tools/cameras/check.py` (what changed for a few cameras, `tools/cameras/cameras.json`)
  and `tools/cameras/survey.py --redo` (every camera on raw.pixls.us against its own JPEG,
  published in `docs/cameras.md`).
- **darktable's code is for file formats only.** Struct layouts, schema and XMP keys may be
  read from it; algorithms come from published sources. Never translate its code.
- **Honest status.** `../lightmill-cloud/docs/status.md` ("What's been verified, and what
  hasn't") must say
  what was actually built, run and tested, and what wasn't (e.g. not compiled with Xcode).
- **Commits and pull requests name only the maintainer.** No `Co-Authored-By` or
  `Claude-Session` trailers, and no "Generated with Claude Code" lines in pull request
  descriptions. `.claude/settings.json` turns Claude Code's attribution off for this
  repository; keep it that way. `AGENTS.md` is a symlink to this file for OpenCode, and
  `opencode.json` holds OpenCode's permissions.
- **Never commit as anyone but the maintainer's no-reply address**
  (`4752260+donald-pinckney@users.noreply.github.com`), set in the repository's git
  config.
- **Everything on GitHub goes through `scenic-bot`, never the maintainer's account**
  (the maintainer, 2026-12-10): pushes, pull requests, issues and comments. `origin`
  uses the scenic-bot GitHub App's token, and `gh-bot` is gh as the bot; plain `gh`
  (the maintainer's login) is refused.
- **Changes go through pull requests: the maintainer approves, Claude merges** (the
  maintainer, 2026-12-15). Branch from `main`, commit as the maintainer, push the branch,
  and open the pull request with `gh-bot pr create`, requesting review from
  @donald-pinckney. Never push to `main`. Branch protection requires the maintainer's
  approval; once a pull request is approved, act on its comments, rebase it if it
  conflicts, and merge it when its checks pass: `gh-bot pr merge N --rebase`, or
  `gh-bot stack merge N --yes --rebase` for one in a stack. Merges are "Rebase and
  merge" only, so every commit keeps its author. `../lightmill-cloud/tools/merge-inbox.py`
  lists what's approved, with its checks and comments; a hook in both Claude Code and
  OpenCode shows it.
- **The app icon is generated** (`App/Icon/AppIcon.icon`, an Icon Composer document) by
  `../lightmill-cloud/brand/brand.py`, from the same drawing as the website's mark and
  wordmark. Change the drawing there and regenerate; don't edit the layers by hand.
  `BrandMark` (`Theme.swift`) draws the same rotor in the app.
- **Text people see is localized** (string catalogs; American English is the only
  language yet). Write it in the code in American English: SwiftUI's `Text("…")`,
  `String(localized: "…")`, a `LocalizedStringResource` parameter for a view's own text,
  `localized("…")` in LightmillCore, `String(localized: "…", bundle: .module)` in
  LightmillApple. Counts are written plainly (`"\(n) photos"`), never with a hand-made
  plural. Numbers go through `Formats` (the apps) or `ValueDisplay` (the engine). After
  changing text, run `tools/i18n/sync.py` on a Mac and commit the catalogs; CI checks
  them (`--check`).
- **Every pull request that changes what people see adds a line to `CHANGELOG.md`** under
  Unreleased: one plain sentence about what's different, not how it was done. GitHub
  release notes and the website's changelog are made from it. If nobody will notice the
  change, put `Changelog: none` on its own line in the pull request's description.
- **Every release has a one-line theme** (the maintainer, 2026-12-22): plain words, at most
  80 characters, naming the two or three things in it people will care about most
  ("More cameras and truer colors"), not a slogan and nothing the release doesn't have.
  When a release is being prepared, Claude suggests two or three from what's under
  Unreleased and the maintainer picks. It ends the version's heading in `CHANGELOG.md`, put
  there by `tools/changelog.py release <version> "<theme>"`, and goes into the GitHub release's
  title and the website's changelog. CI refuses a release without one.
- **Every pull request that changes the apps says what it means for the website**, on its
  own line in the description: `Site: none`, or `Site:` and what the page should say. A
  substantial new feature, or a change that makes the page's copy wrong, needs one. The
  website is private (`../lightmill-cloud/site`) and changes with the release that ships
  the feature: `site/build.py pending` there lists these lines since the last release.
- CI checks both lines (or a changelog entry) on pull requests that touch `App/` or
  `LightmillCore/Sources/`.
- **Every bug goes on GitHub as soon as it's noticed**, by you or the maintainer, even if
  it's off topic or you mean to fix it straight away: `gh-bot issue create --label bug
  --label "area: …"`. Say what was done, what happened, what should have happened, where
  (app, device, build) and the date. Not only in chat, a TODO or the status page. A pull
  request that fixes one says `Fixes #N` in its description, so merging it closes the
  issue.
- **Issues include specific repro commands when possible** (the maintainer, 2026-12-18).
  Give commands someone can paste: the exact file (a raw.pixls.us link with its id, or
  the sample's path), the `lightmill-cli` or test command that shows the bug, and the
  number it gives today against what a fix should give (a survey cast, a brightness,
  a size). Say which commands were run, where and on which commit, and which weren't.
  When only the app shows it, give the steps and a sample instead.
- **Plans for larger changes go in GitHub issues labeled `plan`** (the maintainer,
  2026-12-21): a new subsystem, a change of approach, or work that takes more than one
  pull request. One issue per step, each with a written spec: goal, why, design, tests,
  verification, out of scope, and when it's done. Write them before starting the work,
  so the maintainer can review the plan, not only the code. The pull request that carries
  out a step says `Fixes #N` for its plan issue, and the issue is updated if the plan
  changes on the way.
- **Triage: Claude recommends, the maintainer decides** (the maintainer, 2026-12-15).
  Every new issue but a plan gets `needs triage` (the Triage workflow adds it). Claude may set the
  facts on its own: one `area: …` label, `needs repro` (can't be fixed until it's
  reproduced), `upstream` (waits for LibRaw's or another project's release). A camera
  survey finding whose cause isn't known yet gets `survey finding` instead of an area:
  the survey says a render differs, not why, so `area: cameras` waits until it's traced to
  the camera or its decoding (the maintainer, 2026-12-21; #17 turned out to be the
  default look). Priority
  (`priority: high`, `medium`, `low`) and the next release's milestone are the
  maintainer's. In a triage session Claude lists what's waiting
  (`../lightmill-cloud/tools/triage.py`), with a recommendation and a one-line reason for
  each, and applies what the maintainer decides: the priority, the milestone if it's for
  the next release, and `needs triage` removed. Work goes by milestone, then priority. A
  release that ships moves what's left in its milestone to the next one.
