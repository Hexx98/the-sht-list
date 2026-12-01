# Changelog

All notable changes to The Sh\*t List.

Versions before 1.0.0 were development builds and were never published; they are
kept here for the record. Dates are the date the work landed, except 1.0.0, which
is the date it went up on CurseForge.

## [1.2.0] — 2026-11-30

There was a 1.1.0 with the last-name and sorting work in it. It was finished and
packaged but never published, because releasing it and guild sharing back to back
made less sense than releasing them together, so it is folded in here.

### Added

- **Share with your guild — and it is off until you turn it on.** Two separate
  things, both opt-in, neither of them automatic:
  - **Ask the guild about one player.** Target someone you are about to group
    with and ask. Any guildmate who has them rated *and* has chosen to answer
    replies with their tags, under their own name. Answering starts off.
  - **Tell the guild after a bad run.** One player, bad tags only, ten a day, and
    only about someone you actually grouped with in the last four hours. Sending
    starts off too.
- **A Guild tab for what other people send you.** One row per claim, with who
  said it and when. It never touches your own list and never fires your
  group-join warning — only your own ratings do that. Claims expire after six
  months by default, and you can set one month, three, a year, or never.
- **Mute anyone** whose claims you would rather not see, in Settings.
- **A Settings tab** in `/tsl` for all of the above.
- **Sort the list by rating**, worst first or best first. The sort button now
  cycles Name → Last grouped → Recently rated → Worst first → Best first. The
  order uses the same good-minus-bad sum that decides a player's colour, so the
  list can never put a red name above a green one.

### Fixed

- **Last names now read the way the game writes them.** Forever characters have a
  first name and a last name, and the addon was joining the two with a hyphen —
  the way other WoW clients tack on a realm — so "Adven Turer" showed up as
  "Adven-Turer". Names now use the client's own surname separator everywhere one
  appears: warnings, the list window, tooltips, the group finder, the end-of-run
  window and chat messages.
- **Your last few runs are remembered instead of just the last one.** Walking out
  of a dungeon into a quest group used to overwrite the dungeon, so telling the
  guild about the group you had just finished with stopped working as soon as
  anything else happened.

### Changed

- Searching the list window matches a whole name, so "Adven Turer" finds someone
  even though the first and last names are stored separately.
- **Open-world groups count as runs**, so a ninja looter at a rare spawn or in a
  group quest can be reported like one in a dungeon. Tags about how someone
  played their role — bad tank, bad healer, terrible damage, pulls everything —
  still need a dungeon or raid behind them. Battleground and arena groups do not
  count: nobody chose to be in one together.
- **The end-of-run rating window is unchanged**: still dungeons and raids only,
  still ten minutes, and `/tsl rate` still ignores a run too short for it.
- **Telling the guild asks first.** The confirmation says which of your tags are
  going and which are staying behind, and — if the player is in your guild — that
  they will see it too, with your name on it. An alert reaches every guild member
  running the addon and there is no way to leave one of them out, so the person
  being reported was always going to find out. Now you know that before you send,
  not after.

### Notes on what sharing does and does not do

- **Your notes and your thumbs never leave your machine.** The messages the addon
  sends have no room for them. Tag names and a character name, nothing else.
- **Nothing is merged into your list.** Someone else's claim stays theirs, in the
  Guild tab, unless you click "copy to my list" yourself.
- **Every claim carries the sender's name.** There are no anonymous claims.
- **You can take an alert back** with `/tsl untell`, and it disappears for
  everyone online.
- **The honest limit:** expiry is the recipient's setting, in an addon anyone can
  edit. It makes the decent behaviour the easy behaviour; it is not a guarantee.
  What you send, you have sent.
- `/tsl remove` takes either form, so `Adven-Turer` still works if that's what
  you're used to typing.
- Every sort falls back to the full name, first and last, when two entries are
  otherwise equal. Two characters sharing a first name used to come out in an
  arbitrary order.

### Notes

Nothing needs re-rating and no saved data changed — last names were already being
recorded, they were just being written out with the wrong separator.

## [1.0.1] — 2026-11-11

### Fixed

- **Files could install loose in your `AddOns` folder** instead of into their own
  `TheShtList` folder, leaving the addon missing from the in-game list entirely.
  The download now states its folder structure explicitly rather than leaving
  extractors to infer it from the file paths, so every unzip tool and addon
  manager puts the files where they belong.

  If you hit this, delete any stray `TheShtList...` files sitting directly in
  `Interface\AddOns` before installing this version — they are not cleaned up
  by reinstalling.

### Added

- `/tsl testinvite` previews the invite warning without needing a real invite.

### Notes

No addon code changed in this release; only the layout of the release archive.

## [1.0.0] — 2026-09-25

First public release, on CurseForge.

### Added

- **Rate anyone** by right-clicking them: portrait, party or raid frame, or their
  name in chat. Thumbs up or down, 16 canned tags, and your own notes.
- **Warnings** with a chat line, banner and sound when someone on your list joins
  your group or invites you. Red for the bad ones, green for the good. Nothing is
  sent to chat; only you see it.
- **Group finder flags:** listed players are marked with a thumbs up or down, and
  hovering shows why, plus when and where you last grouped with them.
- **End-of-run rating:** leave a dungeon or raid you spent 10+ minutes in and a
  window lists everyone you ran with, each with +1 / -1 buttons.
- **Running tally** per player (+4/-1) with the history behind it, so one bad night
  doesn't define someone and repeat offenders stand out.
- **Tooltips** show a player's rating.
- **List window** (`/tsl`) with search, filters and sorting.
- An icon, and thumbs up/down artwork.

### Changed

- Renamed the addon folder and files from `TheShitList` to `TheShtList`, with the
  display name `The Sh*t List` — CurseForge bars profanity in names and
  descriptions, and the saved-settings file takes the folder's name. Saved player
  IDs were unaffected.
- Tag `Complete asshole` became `Total jerk`, and `Doesn't listen` was added.

## [0.7.1] — 2026-09-24

### Fixed

- Rating from the right-click menu could taint Blizzard's own menu. The addon now
  opens its own context menu instead of adding a submenu inside Blizzard's, which
  re-evaluates its entries after a pick and needs protected calls to do it.

## [0.7.0] — 2026-09-24

### Added

- Optional macro backup (`/tsl macrobackup on`), which keeps an extra copy of your
  list in hidden macros. Those live on Blizzard's servers, so they survive a local
  saved-variables failure.

### Removed

- The local saved-variables workaround in the TOC, no longer needed once Blizzard
  fixed the Forever beta's loader bug.

## [0.6.0] — 2026-09-22

### Added

- Rated players are flagged in the group finder with a thumbs up or down, with a
  hover panel showing the rating and when and where you last grouped.

## [0.5.0] — 2026-09-22

### Added

- Rate players by right-clicking their name in chat.

## [0.4.0] — 2026-09-22

### Added

- A safety net for the Forever beta's saved-variables loader bug: if the game hands
  the addon an empty list when it shouldn't, the addon says so and pauses rating
  rather than quietly overwriting your list. `/tsl startfresh` overrides it when the
  list really is meant to be empty.

## [0.3.0] — 2026-09-22

First working version.

### Added

- Rate players thumbs up or down with canned tags and notes, keyed by character ID
  so renames and duplicate names are handled correctly.
- A roster scan that warns you, privately, when someone on your list is in your group.
- Account-wide storage with a per-character mirror, merged at login.
- The list window (`/tsl`) with filters, search and sorting.
- End-of-run rating prompt after dungeons and raids.
