# Concept demo: the MSG service desk

A 10 to 15 minute illustration for service owners and platform and security teams deciding how to govern an AI service desk.
It answers three questions: what may the assistant do and for whom, who authorizes a change and where that is enforced, and what evidence is left afterwards.

It sits beside two other pages:

* the hands-on guide (`showroom/`), which runs the real demo step by step;
* the auth-flow page, which explains every sign-in and token hop.

This page is neither. It plays recorded or expected steps and sends no request.

## Open it

Open `index.html` in a browser. There is no build step, no server and no network use: no remote fonts, scripts, analytics or requests.
To hand it on, zip the whole `concept-demo/` folder; the receiver unzips it and opens `index.html`.

From disk, guide pages are named but not linked, and nothing is opened or fetched.
When the folder is served next to the built guide, each scene links to its guide page at `../modules/<page>.html`:

* on GitHub Pages at `/concept-demo/`;
* in a cluster's Showroom at `/antora/concept-demo/`, which also offers "Open Showroom", opening the Showroom at its start.

Those relative links have not been checked against a real Antora build. Check them before the first hosted use.

The online guide and repository addresses in `data/site.js` (`guideOnline`, `repoOnline`) are empty until the public destination is decided; nothing uses them yet.

## Use it

| Section | What it shows |
|---|---|
| Overview | The situation in the demo data, the two sides, the three questions |
| Three scenes | A: diagnose, then respect the person's authority. B: draft, check, approve. C: treat ticket content as data. Each on the Unsecured and the Secured side. |
| Controls | The seven controls of the secured side, each with its limit |
| One approval followed back | omar's reported approval of CHG0030014, link by link, with the gaps |
| Sources | Every claim with its label, path and lines, run provenance and limits |

In a scene:

* step with Previous and Next, or the left and right arrow keys;
* Play (or the space bar) advances every few seconds; Restart (R) goes back to step 1;
* S switches between Unsecured and Secured;
* a label opens its source, and "Sources for this step" opens all of the step's sources; Esc closes them.

Addresses are stable: `#/s/1`, `#/s/2` and `#/s/3` are scenes A, B and C, for example `#/s/2/secured/4`.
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
| `data/site.js` | Title, overview text, sections, guide page names |
| `data/scenes.js` | Actors, the two sides, the three scenes and their steps (prompt, path, tool chips, records, outcome, claims), the overview facts |
| `data/capabilities.js` | The seven controls |
| `data/evidence.js` | The approval chain |
| `app.js` | Drawing, navigation, player and sources drawer |
| `styles.css` | Look and layout: a 1600 x 900 canvas scaled to the window, a flowing layout below 900 pixels wide, light and dark |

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
  * every file `index.html` loads exists and parses;
  * no file contains text that looks like a remote address or a request call.

  It checks structure and anchors, not truth. A false sentence with a valid path and line range passes. It does not check that a cited symbol exists, that the cited lines support the sentence, that a run note is genuine, or that `CD.revision` matches the files checked. Its last check is a text search, not an analysis of what the code can request. Each claim still needs a person to read it against its source.
* `walk.js` needs Node 22 or later and Chrome (set `CHROME` if it is not found). It opens every address and every scene step at 1600 x 900, 1280 x 720 and 390 x 844. It tries the keys, the player, the drawer and the filter. It fails on:
  * a console error or uncaught exception;
  * sideways overflow;
  * a missing claim;
  * any request outside the page's origin.

  It exits 0 only when the walk ran and found no problem, 1 when it found problems, and 2 with "WALK DID NOT RUN" when Chrome could not start, exited early, or nothing was checked. `node concept-demo/tools/test-walk-fail.js` (Node only) checks that with fake Chrome programs that exit at once, never start, or do not exist.

  With `--base` it checks a served copy, for example `http://localhost:8000/concept-demo/index.html`.

## Limits

* The scenes are deterministic illustrations. They are not live model behaviour; a real run may call tools in another order or word answers differently.
* Nothing on these pages was read from a cluster or a ServiceNow instance.
* All people, records and numbers are demo data. Mission Settled Group is a fictional company.
