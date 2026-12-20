/* Site-wide text and links. Edit here; the pages are drawn from it. */
var CD = window.CD = window.CD || {};

CD.site = {
  title: "MSG service desk",
  lede: "Mission Settled Group (MSG) is a fictional package carrier. Its package-tracking service is degraded. "
    + "lena, a service desk agent, works the incident with an AI assistant; omar, a change manager, approves changes. "
    + "The same assistant runs twice: once unsecured, once secured.",
  audience: "For service owners and platform and security teams deciding how to govern an AI service desk. About 10 to 15 minutes.",
  questions: [
    "What may the assistant do, and for whom?",
    "Who authorizes a change, and where is that enforced?",
    "What evidence is left afterwards, and where does it stop?"
  ],
  notThis: "This page is an illustration, not a portal: it plays recorded or expected steps and sends no request. "
    + "The hands-on guide runs the real demo; the auth-flow page explains every sign-in hop.",

  /* The hands-on guide pages for each scene, as Antora builds them next to this folder (hosted only). */
  guidePages: { a: "03-scene-a.html", b: "04-scene-b.html", c: "05-scene-c.html", index: "index.html" },
  /* Online addresses, opened only by a click. Left empty until the public destination is decided. */
  guideOnline: "",
  repoOnline: ""
};

CD.sections = [
  { route: "", label: "Overview" },
  { route: "scenes", label: "Three scenes" },
  { route: "controls", label: "Controls" },
  { route: "chain", label: "One approval followed back" },
  { route: "sources", label: "Sources" }
];
