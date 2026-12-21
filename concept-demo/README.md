# Concept demo: the MSG service desk

A 10 to 15 minute illustration for service owners and platform and security teams deciding how to govern an AI service desk.
It answers three questions: what may the assistant do and for whom, who authorizes a change and where that is enforced, and what evidence is left afterwards.

It sits beside two other pages:

* the hands-on guide (`showroom/`), which runs the real demo step by step;
* the auth-flow page, which explains every sign-in and token hop.

This page is neither. It plays recorded or expected steps and sends no request.

## Open it

Open `index.html` in a browser. There is no build step, no server and no network use: no remote fonts, scripts, analytics or requests. The Red Hat fonts and the logos are in the folder.
To hand it on, zip the whole `concept-demo/` folder; the receiver unzips it and opens `index.html`.

From disk, guide pages are named but not linked, and nothing is opened or fetched.
When the folder is served next to the built guide, each scene links to its guide page at `../modules/<page>.html`, and the top bar links to the guide:

* on GitHub Pages at `/concept-demo/`;
* in a cluster's Showroom at `/antora/concept-demo/`, where the links open the Showroom itself, at its start.

Those relative links have not been checked against a real Antora build. Check them before the first hosted use.

"The source code" (top right) is the only link that leaves the folder. Its address is `repoOnline` in `data/site.js`; it opens on a click, and nothing is loaded from it. The guide has no online address yet, so from disk it is not linked.

## Use it

| Section | What it shows |
|---|---|
| Overview | The three questions of the demo and of its scenes, and the seven controls around the assistant. Point at a line and its controls light up. The button (or F) turns the diagram to the full flow. |
| Controls | One control at a time, in five views: what it adds and its limit, the technology, where it sits, how it works together step by step, and where the scenes show it |
| Demo scenes | A: diagnose, then respect the person's authority. B: draft, check, approve. C: treat ticket content as data. Each has the case, the player on the Unsecured and the Secured side, how it is built, the rule to try (A and B) and the record. |
| Evidence | What is recorded, one approval followed back link by link with the gaps, what was stopped, and the checks in order |
| The sources (top right) | Every claim with its label, path and lines, run provenance and limits |

The arrow keys, or a presenter remote, walk every screen in the order of the menu.
In the player and in a flow they go through the steps first. In the player:

* Play all (or the space bar) advances every few seconds; R goes back to step 1;
* S switches between Unsecured and Secured;
* a cross on the diagram is a stop that is proven; a question mark means the step stopped somewhere after that part, and where is not proven.

A label opens its sources; a number on it says how many claims stand behind it. "Sources for this step" opens all of the step's sources. Esc closes them.

Addresses are stable: `#/s/1`, `#/s/2` and `#/s/3` are scenes A, B and C; `#/s/2/secured/4` is a step, `#/s/2/record` a view; `#/c/3/map` is a view of control 3; `#/evidence/chain` is the approval followed back.
Addresses of the earlier showcase version (`#/s/4` to `#/s/8`, night, kill) show a retired notice.

## Evidence labels

Every claim carries one label, shown next to the claim and not only in an appendix.

| Label | Meaning |
|---|---|
| Proven in code | A path and lines in this repository, at the revision in `data/sources.js`, establish the implementation or configuration. It does not prove that a deployment runs it. |
| Seen in a run | A run the guide records, or one reported with its date. The claim says who ran it, and whether first-hand or reported. An earlier run never covers a later implementation. |
| Not verified | An expected result, an uncertain link, or a result nobody kept evidence of. |

A step's outcome is labelled by its weakest claim.
Run notes kept outside the repository are named, not linked.
Trace ids and digests on the chain are placeholders marked illustrative.

## Change the content

All text is data; `app.js` holds none.

| File | Content |
|---|---|
| `data/sources.js` | The claim ledger: id, text, label, source paths and lines, run provenance, limits; the revision they refer to |
| `data/site.js` | Overview text and guide page names |
| `data/scenes.js` | Actors, the two sides, the three scenes and their steps (prompt, path, tool chips, records, outcome, claims), the overview facts |
| `data/capabilities.js` | The seven controls |
| `data/evidence.js` | The approval chain |
| `data/views.js` | What the views add: short lines, icons, the case of each scene, diagram lines and record states, control flows, evidence screens. Each text names its claims. |
| `app.js` | Drawing, navigation, player, flows and sources drawer |
| `styles.css` | Look and layout: a 1600 x 900 canvas scaled to the window like a slide; below 900 pixels wide the screens stack and scroll. The additions for labels, sources and stops are at the end. |
| `fonts/`, `img/` | Red Hat Display, Text and Mono (latin subset, SIL Open Font License 1.1, see `fonts/OFL.txt`), and the logos |

When the code or a guide prompt changes, update the claim and its revision, then run the checks.

## Check it

From the repository root:

```
node concept-demo/tools/check-data.js
node concept-demo/tools/walk.js [--base <url>] [--shots <dir>]
node concept-demo/tools/test-walk-fail.js
```

* `check-data.js` needs Node only. It makes structural checks:
  * every claim used exists and has a label;
  * every cited path exists and its lines are inside the file;
  * every typed prompt is word for word in its guide page;
  * every text and diagram step in `data/views.js` names its claims, and the record states match the scene steps;
  * the tools of "Try the rule" match the groups in the realm import;
  * every file `index.html` loads exists and parses, and every font and image is in the folder;
  * no file contains text that looks like a remote address or a request call, except the source code address in `data/site.js`, which must be exactly the one the check names.

  It checks structure and anchors, not truth. A false sentence with a valid path and line range passes. It does not check that a cited symbol exists, that the cited lines support the sentence, that a run note is genuine, or that `CD.revision` matches the files checked. Its last check is a text search, not an analysis of what the code can request. Each claim still needs a person to read it against its source.
* `walk.js` needs Node 22 or later and Chrome (set `CHROME` if it is not found). It opens every address and every scene step at 1600 x 900, 1280 x 720 and 390 x 844. It tries the keys, the player, a control flow, the diagram, the chain, Try the rule, the drawer and the filter. It fails on:
  * a console error or uncaught exception;
  * sideways overflow or content cut at the right edge;
  * a font or an image that does not load;
  * a missing claim;
  * any request outside the page's origin, or any link outside it other than "The source code".

  It exits 0 only when the walk ran and found no problem, 1 when it found problems, and 2 with "WALK DID NOT RUN" when Chrome could not start, exited early, or nothing was checked. `node concept-demo/tools/test-walk-fail.js` (Node only) checks that with fake Chrome programs that exit at once, never start, or do not exist.

  With `--base` it checks a served copy, for example `http://localhost:8000/concept-demo/index.html`.

## Limits

* The scenes are deterministic illustrations. They are not live model behaviour; a real run may call tools in another order or word answers differently.
* Nothing on these pages was read from a cluster or a ServiceNow instance.
* All people, records and numbers are demo data. Mission Settled Group is a fictional company.
