// ─────────────────────────────────────────────────────────────
//  The only file you need to edit.
// ─────────────────────────────────────────────────────────────
window.SITE = {
  // TODO: her name
  name: "Mashaaaa",

  // TODO: the birthday, as YYYY-MM-DD. The countdown ends at midnight, in
  // the time zone of whoever has the page open (so it opens at 00:00 where
  // she is, not where you are).
  birthday: "2026-11-30",

  // TODO: your message. One string per paragraph, plain text.
  message: [
    "Liebi Masha.",
    "2153 ",
  ],
  signature: "Noel",

  // Where the web build lives (the workflow puts it under /live/).
  liveUrl: "live/",

  // GitHub repository with the releases (for the install page downloads).
  repo: "nfa04/calendar",
};

// Try the other states without waiting:
//   index.html?now=2027-03-13T23:59:50     (ten seconds before)
//   index.html?now=2027-03-14              (birthday)
