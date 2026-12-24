# macOS app: control panel and system UX

**Status:** proposed in #269, not built yet. This page says what to build and how each step is checked; the code is
the reference for what exists. Clickable prototype: <https://redivesue.github.io/OpenVoice/>.

## 1. Each capability where attention already is

OpenVoice is used inside other apps, so the window is the place people visit least.

| Surface | How often | Job | Must never |
| --- | --- | --- | --- |
| Floating bar | Hundreds of times a day | Show it's hearing you, what it heard, and where the words went | Take focus or need a click to finish |
| Menu bar icon and menu | Tens of times a day | Ready, loading or needs attention; start a mode; recent results; the fix | Show "ready" while a model is down |
| Answer panel | Several times a day | Agent answers, rewrites and action approvals | Act without the user's OK |
| Control panel | Weekly | Set up, understand, personalise, manage | Be needed for daily use |

## 2. One state, shown the same everywhere

One status model, fed by `HostSupervisor`, `Permissions` and `DictationController`, drives every surface. Today the
menu bar's status and icon follow `DictationController.status`, with a loading hint and a missing-permission row on
top; there is no state for a model that failed or isn't downloaded, so a broken model can look ready.

| State | Menu bar icon | Floating bar | Home |
| --- | --- | --- | --- |
| Setting up (permissions or models missing) | Outline icon | A key press says why nothing happens | Checklist |
| Loading | Progress | "Speech model loading" on a key press | Progress |
| Ready | Normal icon | Hidden | Status line |
| Listening / processing | Filled / spinner | Level, live text / "Cleaning up…" | — |
| Needs attention | Icon with a dot | Says what still works | One sentence and one fix |

## 3. Control panel

A sidebar in three groups replaces the five tabs. Each section answers one question.

| Group | Section | Answers | Holds what is today in |
| --- | --- | --- | --- |
| Everyday | Home | Is it working, and what do I do next? | New; reuses the Get started steps |
| Everyday | History | What did I say? | History tab: list, filters, retention, pins and export |
| Make it mine | Modes & keys | How do I talk to it? | Hotkeys and mode options from Settings |
| Make it mine | Dictionary | Does it know my words? | Vocabulary tab |
| Make it mine | Knowledge & tools | What can Agent use? | Notes & Tools tab |
| System | Models & services | What runs on this Mac, and can it? | Model tab |
| System | Privacy | What leaves my Mac? | The keep-history switch, moved from History; where each stage runs (new) |
| System | General | Everything else | The rest of Settings; the app's version, today only in About (new here) |

## 4. Rules this design keeps

- **Local first** ([D-001](decisions/D-001-local-first.md)): when a stage uses a cloud provider, Home, the menu bar,
  Models & services and Privacy all say so.
- **Ask before acting** ([D-009](decisions/D-009-ask-before-acting.md)), unchanged: the user clicks or says yes or
  no, no answer in 60 seconds is no, and any negation wins. The answer panel names the exact action and its target.
- **Labs:** TTS stays behind the Labs switch.
- **One streaming route** ([D-002](decisions/D-002-one-streaming-route.md)): hold-to-talk keeps using
  `vad: {"model": "off"}` on `/v1/listen`.
- **Colours and text:** system semantic colours only, so dark mode follows macOS; every string in a String Catalog,
  in English and Chinese.

## 5. V1, in rounds

A round batches work for one fast-forward of `main`, when maintainers promote `dev` under
[D-010](decisions/D-010-native-gate.md). Every PR, including each PR in a stack, stays under 200 changed lines.

### Round 0 · Foundations
- [ ] **String Catalog.** Every user-facing string comes from the catalog in English and Chinese; switching the app
  language shows the same text as before.
- [ ] **One status model.** A failed or missing model shows "needs attention" in the menu bar icon and menu; tests
  cover each combination of host, permissions and session state.

### Round 1 · Works the first time
- [ ] **Sidebar shell.** Eight sections in three groups; every setting reachable today is still reachable.
- [ ] **Home.** Until setup is done, a checklist with the Get started steps (permissions, models, a first try);
  after, the status line and the keys. Closing and reopening the window keeps progress.
- [ ] **Models & services.** No red mark before a model was ever downloaded; with nothing installed, a plan from this
  Mac's memory and free disk; a failed model shows one sentence and one fix.

### Round 2 · OK at a glance
- [ ] **Menu bar.** The header says the state in words; a fix row appears only when needed and opens the right place.

### Round 3 · The floating bar
- [ ] **States.** Listening, processing, pasted and fallback, each saying where the words went ("Copied, no text
  field"); Esc cancels; the bar never takes focus.

### Round 4 · The other sections
- [ ] **History and Dictionary** in the new layout, keeping every current feature.
- [ ] **Knowledge & tools, Privacy and General.** Privacy shows where each stage runs, read from the stage settings;
  General shows the app's version.

## 6. Not in V1

Each has its own issue and decision: notifications (#271); automatic updates (#272); uninstall and delete-all-data
(#273); a privacy receipt of outbound connections, which needs host logging (#274); usage counters (#275); inserting
through Accessibility (#276) and per-app rules (#277); Fn/Globe as a key (#278); interface languages beyond English
and Chinese (#279); Cantonese as a spoken language (#280); suggestions learned from corrections (#166).
