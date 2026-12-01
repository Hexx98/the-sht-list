# Guild sharing — design

**Status:** proposed, nothing built. Written 2026-11-23.
**Decision owner:** Hexx.

## Where this came from

A user (Jaxyl) asked for guild sync so guildmates using the addon learn about
players others have run into. The motivating case is concrete and good: someone
ninjas a drop, and you want the rest of the guild to know tonight, before he
does it to them.

The reply was that the idea is worth doing but the obvious version is not:

> It's one thing if you think someone is an asshole, it's another if you're
> telling everyone you know just to mess with the guy.

That is the design constraint, and it is a constraint on *architecture*, not on
wording in a disclaimer.

## What the obvious version gets wrong

"Guild sync" normally means one replicated database: every member's flags merged
into every member's list, permanent, growing, indistinguishable from their own
ratings. That shape is what makes the abuse real — a standing corpus of
accusations about named players, on dozens of machines, that the accused can
never see or contest, and that outlives whatever argument produced it.

## Two lists

The addon keeps **two separate lists**, and never conflates them.

**My list** — `db.players`, what exists today. Written only by its owner.
Permanent. Authoritative: this is what fires the group-join banner.

**Guild list** — `db.guild`, claims other people have sent. Attributed per
claim, **expiring**, advisory only, never merged into My list.

```lua
db.guild = {
  [guid] = {
    name = "Bobbo", class = "ROGUE",
    claims = {
      ["Hexx-Ghostwalker"]  = { tags = {ninja=true}, where = "Deadmines",
                                runAt = 1764000000, at = 1764000120 },
      ["Jaxyl-Nightreaver"] = { tags = {quitter=true}, ... },
    },
  },
}
```

Keeping them apart is what makes the whole feature defensible. A guildmate's
opinion is visibly a guildmate's opinion, with a name on it, that ages out — not
a line in your own list that you can no longer tell you didn't write.

An earlier draft of this document hid incoming claims in a "received alerts log,
pruned after 30 days" and made *copy into my list* the only way to retain
anything. That log was a guild list wearing a different hat, and the hat did not
change its properties. Better to name it and give it rules.

### What makes the guild list safe enough to persist

1. **It expires, and it visibly ages.** Each claim carries `at`; claims older
   than `GUILD_TTL` (proposed: 180 days) are dropped on login, so nothing
   accumulates indefinitely. Six months rather than six weeks because this is a
   big game and you may not cross paths with someone for months — a list that
   forgets faster than you re-encounter people is empty precisely when it is
   needed. The protection against old grudges reading as fresh news is not the
   TTL, it is showing the age: "flagged 4 months ago", with older claims
   de-emphasised. Remembering for a long time and presenting as current are
   different things, and only the second one is unfair.
2. **It never fires the hard warning.** The group-join banner reads My list,
   full stop. A guild claim produces a quieter, visually distinct, attributed
   notice — "Jaxyl flagged him: Leaves mid-run" — that informs without
   pronouncing a verdict.
3. **Every claim is attributed** to the sending character. No aggregate verdicts,
   no "4 guildies flagged him" as a score. Who said it is part of the claim.
4. **It is retractable.** A sender can withdraw a claim, and it disappears from
   everyone online.
5. **It is not backed up.** `TheShtListBackup` mirrors My list only. Other
   people's opinions are disposable by design; losing them costs nothing.
6. **Promotion is explicit.** One click copies a guild claim into My list, where
   it becomes a normal owner-authored entry. That is the only path from `db.guild`
   into `db.players`.

## Invariants

1. **`db.players` is written only by its owner.** No incoming message ever
   modifies My list. Not on merge, not on "trust this person", never.
2. **No free text crosses the wire.** Tags only — the fixed `TAGS` vocabulary,
   which is 16 entries, not 17 as this said before it was counted. `e.note`
   stays local, always.
3. **Every shared claim is attributed** to the character that sent it.
4. **Only My list drives the group-join banner.**
5. **Guild claims expire by default** — but see "Retention is the receiver's
   choice": this is a default, not a guarantee the addon can enforce.
6. **Guild channel only.** No cross-guild federation, no export, no web upload.

## Three features

| | Direction | Lands in | Answers |
|---|---|---|---|
| **My list** | local | `db.players`, permanent | what exists today |
| **Alerts** | push, verified, rate-limited | `db.guild`, expiring | "don't let him get anyone else tonight" |
| **Ask the guild** | pull, on demand | `db.guild`, expiring | "is this guy worth grouping with?" |

Alerts and Ask share one transport and one wire grammar, so building both is
barely more work than either. Alerts answer Jaxyl's case. Ask covers the case
Alerts cannot: a player you are about to group with, whom nobody broadcast about.

## Proof of contact

The single strongest mitigation, and it needs no new bookkeeping.

`TheShtList.lua` records runs per character in `TheShtListBackup.run` (the live
one) and `.runs` (the last `RUNS_KEPT` = **6** finished ones, newest first):

```lua
run = { id = "<time>:<key>", kind = "instance" | "group", key = key, where = where,
        start = now, brief = true or nil,
        members = { [guid] = { guid, name, realm, class, since, last } },
        votes = {} }
```

**Rule:** a player may only be the subject of an outgoing Alert if their GUID
appears in the members of the live run or of a kept run, and that run started
less than `ALERT_WINDOW` (**4 hours**, raised from the proposed 2 on 2026-11-30)
ago.

Four rather than two because two hours pushes you to flag while still annoyed,
and four lets you cool off first — which tends to improve claim quality rather
than degrade it. Four hours is still far from re-firing an old grudge as news,
which is what the window is for.

**`alert.proof` picks the strongest qualifying run, not the latest one**, and
that is load-bearing rather than tidy. Since a run's `kind` now decides which
tags may travel (below), taking the most recent run silently downgrades the
claim: walk out of a dungeon with the group still together and the live run is an
*open-world* one, so a role tag would be refused about someone you had just
finished tanking for. A dungeon beats a world group; among equals the newer wins.
Every candidate is already a real run inside the window, so preferring one over
another cannot weaken proof of contact — it only stops it understating what
happened. (Found by the test port, not in game.)

**The window used to be mostly decorative.** Only one past run was kept —
`TheShtListBackup.lastRun`, overwritten by whatever happened next — so entering a
second dungeon ended your ability to alert about the first group however recently
it happened, and raising the window to four hours made that *more* likely to be
what stopped you. Fixed on 2026-11-30: `.runs` keeps six, and an old `.lastRun`
is folded into it once on upgrade. It is a list rather than an alias of the old
field on purpose — SavedVariables writes two references to one table as two
separate copies, so an alias would quietly stop being one after the next
`/reload` and the two would then drift apart.

What this buys:

- You cannot alert the guild about someone you never grouped with. Drive-by
  slander of a name you saw in chat is not expressible.
- You cannot re-fire a months-old grudge as fresh news.
- The claim carries verifiable circumstances for free — `where` and `start` are
  already in the run — so anyone else from that run can contradict it.

Ask-the-guild replies are *not* gated this way: answering "yes, he's on my list"
reveals nothing you did not already choose to record.

### It was narrower than "grouped" — found in testing, fixed 2026-11-30

`run.members` used to be populated only inside a **dungeon or raid instance**:
the old `instanceKey()` returned a key for `itype == "party"` or `"raid"` and nil
for everything else, so an open-world group recorded no run at all. Proof of
contact read "you were in an instance with them", not "you grouped with them" —
and said the latter.

**That was a real gap, not just wording.** Ninja looting is not dungeon-only — a
world boss, a rare spawn, a quest group sharing a drop are all open-world, and
none of them could be alerted about. The person wronged in exactly the situation
the feature exists for found it refused to help them.

Three options were on the table: leave it; track open-world groups too; or track
them and mark the claim so a receiver can weigh it. **Option 2 was chosen** and
is built, in the shape below. Option 3 was dropped because a receiver cannot
verify *any* of this — proof of contact binds the sending client, so a marker
saying "this was only a world group" is a courtesy the way the TTL is, and it
costs wire bytes to carry something no receiver can check. `where` already shows
"Elwynn Forest" rather than "Blackrock Depths", which is the same information
earned for free.

**What counts as a run now:**

- `itype == "party"` or `"raid"` → `kind = "instance"`, keyed on the instance id.
- `itype == "none"` → `kind = "group"`, keyed on the string `"world"` rather than
  on the zone, so walking from one zone into the next does not split a single
  quest group into two runs.
- Battlegrounds and arenas (`"pvp"`, `"arena"`) are **deliberately not runs**. A
  matchmaker put you in them, so being in one together says nothing either of you
  agreed to, and proof of contact is only worth something while it stays mutual:
  someone has to invite and someone has to accept. That mutuality is what makes
  the rule hard to use on a stranger.

**Manufactured contact was the live objection to option 2, and the answer is to
gate the claim rather than the group.** A world group is cheap to fabricate —
invite, wait, flag — whereas faking a shared instance costs a dungeon run. So
tags about how someone played their **role** (`baddps`, `badheal`, `badtank`,
`pulls`) can only travel from an instance, while loot and behaviour tags
(`ninja`, `quitter`, `afk`, `nolisten`, `asshole`) travel from either. "Bad tank"
from a ninety-second quest group is not an observation anyone made; a ninja loot
from a rare spawn is. This also means the cheap-to-fabricate route only ever
yields the claims that were always about behaviour, never the performance
judgments that needed a run to observe.

The refusal says which it is: *"the bad tags you gave them only count from a
dungeon or raid, and Elwynn Forest was an open-world group"* — naming the group,
rather than the old flat "tag them with something bad first", which would have
been simply false.

**Recording a run and offering to rate it are now two decisions**, and they used
to be one. Proof of contact wants anything that was really a group, so a run is
kept after `RUN_KEEP_SECONDS` (60) and marked `brief` if it did not reach
`RUN_MIN_SECONDS` (600); the end-of-run rating window is still a dungeon you sat
through for ten minutes, and `/tsl rate` skips `brief` runs so its "runs count
once you've been grouped inside for 10+ minutes" stays true. A thirty-second
invite-and-leave is kept nowhere and proves nothing.

**Known and left alone:** leaving a group and being invited into another within
the tracker's 2-second debounce would carry the old run forward, so its `start`
and `where` would describe the earlier group. It cannot add anyone you were not
grouped with — members are only ever added from the current roster, never
removed — so it cannot manufacture proof of contact. The worst case is a claim
whose circumstances are a few minutes stale.

A ghost legging it back to an instance door is still on that dungeon's run. Now
that the world outside counts as a group, without an explicit guard the graveyard
would end the dungeon run and open an unrelated world one in its place — which
would both fire the rating window mid-dungeon and downgrade every claim about
that group.

## Transport

`C_ChatInfo.RegisterAddonMessagePrefix("TSL")`, `C_ChatInfo.SendAddonMessage`
with channel `"GUILD"`, received via `CHAT_MSG_ADDON`.

### Pre-flight: DONE, 2026-11-30, interface 16001, build 1.60.1

Measured in game with a throwaway addon (`TSLPreflight`, prefix `TSLPF` so test
traffic could never be mistaken for a real claim). Raw results in that addon's
SavedVariables. **Guild addon messages work.** What the measurements change:

| Fact | Consequence |
| --- | --- |
| `C_ChatInfo` is a table; `SendAddonMessage`, `RegisterAddonMessagePrefix`, `IsAddonMessagePrefixRegistered`, `SendAddonMessageLogged` all present | Use them |
| The **legacy globals `SendAddonMessage` and `RegisterAddonMessagePrefix` are `nil`** | No fallback branch. ForeverDungeonJournal's `elseif SendAddonMessage` path is dead code on this client |
| `RegisterAddonMessagePrefix` returns a **status code, not a boolean**: `0` for `TSLPF`, `2` for a 17-char prefix | Compare `== 0`. Both values are truthy in Lua, so a truthiness test silently accepts failure |
| `CHAT_MSG_ADDON` fires with **9 args**, channel `"GUILD"`, latency ~340–434ms | Retail arg order holds |
| Sender arrives as **`"Hexx Xx"`** — first name, the surname separator, surname. No `-Realm` | Identical to `displayName()`. But it is a NAME, not a GUID: see the caveat below |
| **You receive your own messages** (`heardSelf` on every one) | Must drop own sends. Free delivery confirmation if wanted |
| **Oversize is silently TRUNCATED at 255, not rejected.** 256, 300 and 500 bytes all returned `Success` and arrived as exactly 255. Confirmed with result codes | The client will not tell us. Length-check before sending, and end every message with a sentinel so truncation fails closed — see below |
| **Burst: 20 sent, 10 arrived** | The other 10 returned `AddonMessageThrottle`. The client reports every drop — see below |

Byte budget re-checked against the real grammar rather than assumed: a GUID is
exactly 20 characters here, the longest tag id is 8, all 16 tags with commas is
115, a 12+12 name with its separator is 25. Worst-case alert, measured by
encoding one rather than adding up estimates — all 16 tags, a 19-character name,
`The Temple of Atal'Hakkar`, a 10-digit timestamp and the sentinel — is **198 of
255 bytes, 57 spare**. The headroom claim below holds, but with silent truncation
as the failure mode it needs a hard guard, not just headroom.

**Cross-client delivery: PROVEN 2026-11-30.** Everything up to this point was
self-echo or messages injected at the handler, and the ~390ms latency was only
strong evidence rather than proof — a local echo would have been ~0ms, but that
is an inference, not an observation. Two accounts on one machine, both characters
in the same guild, confirmed it directly: a `ping` sent from one client arrived
at the other, decoded, and dispatched to its handler with the sender's name
attached and no self flag.

Two accounts on one machine turned out to be better than two machines for this.
`Interface/AddOns` is per-install, so both clients run the same junction to
source — a source edit plus `/reload` on each is the whole iteration loop, with
no packaging step. SavedVariables are per account, so the two have genuinely
separate lists, opt-ins and mute lists. What it cannot test is version skew,
since both clients necessarily run identical code.

### The drop is NOT silent — re-measured 2026-11-30, harness v0.2.0

The first reading of the burst result claimed eleven messages "vanished with no
error". That was an artefact of the harness, which recorded only whether `pcall`
raised and discarded `SendAddonMessage`'s own return value. Re-measured properly:

- `Enum.SendAddonMessageResult` **exists on this client**, all 13 members:
  `Success` 0, `InvalidPrefix` 1, `InvalidMessage` 2, `AddonMessageThrottle` 3,
  `InvalidChatType` 4, `NotInGroup` 5, `TargetRequired` 6, `InvalidChannel` 7,
  `ChannelThrottle` 8, `GeneralError` 9, `NotInGuild` 10,
  `AddOnMessageLockdown` 11, `TargetOffline` 12.
- `SendAddonMessage` returns **exactly one value**: that code.
- A burst of 20 returned **10 × `Success` and 10 × `AddonMessageThrottle`**.
  **10 arrived, 0 unaccounted for.** Every send that returned `Success` was
  delivered; every send that was dropped said so.

So the return code is an exact delivery predictor, not a hint. A sender always
knows whether its claim landed — which matters well beyond throttling, because
"did my retraction reach the guild?" is answerable.

Two consequences for the build:

1. **No send queue and no `ChatThrottleLib`.** The original decision stands, now
   for a better reason than volume alone: there is nothing to pace blindly around
   when the client reports the throttle per message. Check the result; on
   `AddonMessageThrottle` retry once after ~0.5s. The per-burst allowance
   measured around 10 messages, and nothing here sends in bursts anyway —
   `ALERT_CAP` is 10 a day, sent one at a time, a guildmate answers at most once
   per nonce, a retraction is one message.
2. **Do not retry blindly.** `NotInGuild` (10) and `InvalidPrefix` (1) are
   permanent; retrying them is a loop. Only the throttle codes are worth a second
   attempt.

Registration returns a code from a different set — `0` for a good prefix but `2`
for a 17-character one, which is `InvalidMessage` in the enum above and clearly
is not what it means. Do not map registration's return through this enum; just
require `== 0`.

### Oversize: the one case where the client DOES lie — measured 2026-11-30

Re-ran the size sweep with result codes recorded. 16 through 255 bytes: `Success`,
arrived intact. **256, 300 and 500 bytes: `Success` as well, and all three arrived
as exactly 255 bytes, truncated.** So the client reports success for a message it
mangled. This is the opposite of the throttle case, where it is scrupulously
honest, and it means:

1. **`Success` does not mean "intact".** The sender must length-check before
   transmitting. There is no return code to lean on.
2. **A truncated message can still parse.** This is the real hazard, and field
   counting alone does not catch it. `A|1|<guid>|<name>|<tagids>|<where>|<runAt>`
   losing its tail does not necessarily lose a whole field — a `runAt` of
   `1764512345` chopped to `17645` is a perfectly plausible timestamp, and the
   receiver would store a claim dated 1970 without noticing anything was wrong.

So every message gets a **trailing sentinel** — one byte, `!` as the final
character — and the receiver discards anything that does not end with it.
Truncation then always fails closed instead of silently corrupting the last
field. A worst-case alert is 198 bytes with the sentinel already counted, so it
costs nothing, and it covers a case that should be impossible but would be
invisible if it ever happened.

That closes the pre-flight. The only question left is cross-client delivery,
which needs a second character and is not required until Alerts (step 5).

Every message fits in a single 255-byte payload. No chunking, no serialisation
library and no `ChatThrottleLib`. Pipe-delimited, version number second
so the grammar can change later:

```
A|1|<guid>|<name>|<tagids>|<where>|<runAt>!    alert
X|1|<guid>!                                     retract my claim
Q|1|<guid>|<nonce>!                             ask the guild
R|1|<guid>|<nonce>|<tagids>|<lastSeen>!         reply to an ask
```

The trailing `!` is the truncation sentinel described above, not decoration: a
message that does not end in it was cut short and must be discarded unparsed.

`<tagids>` is a comma-separated list of ids from `TAGS` (`ninja`, `goodheal`,
…). Unknown ids are ignored by the receiver, so adding tags later is safe. A
GUID is ~20 characters, so even a long tag list leaves headroom.

## Alerts: lifecycle

**Sending.** After a run, the existing rate prompt gains a "tell the guild"
checkbox, available only for bad tags and only while proof of contact holds.
Nothing leaves until a confirmation dialog has been read and accepted: it names
the tags that will travel, the tags being held back and why, whether the subject
is on your guild roster and will therefore see it with your name on it, and the
cost against the daily cap. `alert.send(snap)` shows that dialog; only
`alert.send(snap, true)` transmits, so the safe direction is the default for any
caller that forgets this exists.

The dialog and the wire read **one walker** (`splitTags`), deliberately: a
second one would eventually let the dialog promise one set of tags while the
message carried another, which is the worst possible failure for a feature whose
whole claim is that you know what you sent.
Capped at `ALERT_CAP` per day (**10**, raised from the proposed 3 on
2026-11-30), which keeps an alert a scarce signal rather than a feed and bounds
how much damage one bad evening does.

**Verified in game, 2026-11-30**, two accounts on one machine in the same guild:
the dialog with both buttons, "what goes out" carrying only the loot tag, "what
stays" carrying the role tag, that whole section *absent* when nothing is held
back, Cancel costing nothing (checked against `status` either side of two
cancels), and a real send dropping the count by exactly one with the subject's
client reporting it.

**Measured API fact, and the part of this change least likely to work:**
`GetGuildRosterInfo(i)` on interface 16001 returns a name that matches what
`ns.displayName` produces for a Forever character *including the surname*, so
"Hexx Too" matched the roster directly. The dialog's guild line is therefore the
precise wording ("X is in your guild, so they will see this too") rather than
either fallback. The roster is not loaded until something asks for it, so
`inMyGuild` returns true/false/**nil** and requests it on nil rather than
guessing; the nil wording exists because the first alert of a session can hit
it.

Three turned out to be too tight for a heavy dungeon session — a cap that blocks
honest use fails exactly when the feature matters. The trade: at 3 the cap was
also doing the noise control, and at 10 the receiver's side carries that instead,
through mute and the TTL. Fine with a handful of active sharers in a 156-person
guild; not fine if sharing ever went guild-wide, at which point 10 each is a feed.
Worth watching rather than worth pre-empting. A side benefit: at 3, "retracting
does not refund the cap" was a real penalty, and at 10 it is barely one, so
retraction becomes something people will actually use.

**Receiving.** Shown once — chat line, or toast if `banner` is on:

> **Hexx** flagged **Bobbo** — Ninja looter · grouped in Deadmines, 6 min ago
> `[Copy to my list]` `[Dismiss]` `[Mute Hexx]`

Either way it lands in `db.guild` under the sender's name, and ages out on
`GUILD_TTL`. `[Dismiss]` only closes the toast. `[Copy to my list]` is the sole
path into `db.players`, writing a normal owner-authored entry with
`updated = time()` exactly as a manual rating would.

**Retracting.** `X` removes the sender's claim from `db.guild` on every client
online at the time. It does not reach people who were offline; see open
questions. Retracting does not restore the daily cap.

## Ask the guild: lifecycle

Right-click a player, or hover a name in the LFG scanner → "ask the guild".
Broadcasts `Q` with a nonce. Online guildmates whose My list holds an active
entry for that GUID reply `R`. Results collect for a few seconds, render once,
and are stored in `db.guild` like any other claim:

> **Bobbo** — asked the guild: **Hexx** (Ninja looter), **Jaxyl** (Leaves mid-run)

No reply, no answer. Silence is indistinguishable from "nobody has him", which
is correct and avoids leaking who is online. A guildmate answers at most once
per nonce; replies arriving after the window closes are ignored.

## Where the two lists show up

- **Window** (`TheShtList_Window.lua`): tabs, **Mine** and **Guild**. The Guild
  tab lists each player with who flagged them, which tag, and how long ago.
- **Group-join banner:** My list only, unchanged. A guild claim gets a separate,
  quieter line underneath, attributed.
- **LFG scanner** (`TheShtList_LFG.lua`): the highest-value spot, since it is
  where you decide whether to group at all. Show guild claims, but visually
  distinct from your own and always with the sender's name — advisory, not a
  verdict.

## Disputed claims

When two players from the same run flag each other, the real event was probably
a loot argument, not a ninja. Both claims carry the same `where`/`runAt`, so it
is cheap to spot.

Show both marked **disputed** rather than taking either at face value. Costs
almost nothing and refuses to pick a side the addon cannot adjudicate.

**Built 2026-11-30.** `guild.disputeIndex()` builds the pairing in one pass, so
the window marks rows without rescanning per row. Detection matches on NAMES
rather than GUIDs, which is forced rather than chosen: claims are keyed by the
sender string the wire gives us, and a subject's `name` is the same kind of
string, so the two share one namespace. A pair must name the same place and fall
within 30 minutes on `runAt` — a tolerance needed because `runAt` is stamped from
each sender's own clock.

**Decided in step 5: we are NOT switching to `GetServerTime()`.** It would let
two clients agree exactly, but `run.start` is written with `time()` when the run
begins, so converting at send time means applying an offset measured at a
different moment — and a version sending server time alongside versions sending
local time would put two time bases on one channel, where the failure is silent.
The tolerance covers ordinary skew, so it earns its keep instead.

Ask replies carry neither `where` nor `runAt` and so can never be disputed,
which is right: nobody was answering about a run.

### Dispute poisoning — raised, then mostly talked down

Marking a pair disputed is in principle **exploitable by the party who deserved
the flag**. A genuine ninja looter, flagged by their victim, can flag the victim
back over the same run and buy a "disputed" label that makes a true claim look
like a squabble. Proof of contact does not help, because the ninja really was in
that run, and `ALERT_CAP` limits volume rather than this.

**But count what it costs them.** To produce a poisoned dispute on anyone's
client the ninja must be in your guild (this is guild-channel only, with no
federation), have been in the same instance within four hours, be running this
addon, have opted in with `shareAlerts` on, and be willing to put their own name
on a false claim in front of their own guild — about a run whose other members
can contradict them.

What they gain for that is **plausible deniability, not erasure**: both claims
stay fully visible, both named, both with their tags. The trade is poor, and
"this addon will not adjudicate it" is the right answer precisely because two
named guildmates contradicting each other is a social problem with social
consequences. The design already says it assumes a social group with shared
reputation stakes, and this is that assumption doing its job.

**The guild-only scope is carrying most of the weight.** The identical mechanism
on a cross-realm or public channel would be genuinely exploitable, because the
attacker would be anonymous and unaccountable. That is worth remembering if
federation is ever reconsidered — "no cross-guild federation" is not only a
scope decision, it is load-bearing for this.

The mitigation already in place is that **both claims stay fully visible**, with
their tags and both names. Marking a pair disputed and then hiding what was said
would let whoever flags second erase the first claim, which is strictly worse
than not detecting disputes at all.

What might help, unbuilt and undecided: claims carry `at`, so we know which one
we heard first, and "we heard Jaxyl's claim two hours before the reply" is
information a reader can weigh without the addon drawing a conclusion. It is
imperfect — `at` is the receiver's arrival time, so a victim who was offline when
the ninja sent theirs would appear to have flagged second. Worth discussing
before building: showing a misleading order may be worse than showing none.

## Settings and defaults

All sharing is **off by default**. An addon that starts broadcasting player
judgments on first login would be indefensible.

```lua
shareAlerts = false   -- send my alerts to the guild
recvAlerts  = true    -- show and keep alerts others send
answerAsks  = false   -- reply when a guildmate asks about someone on my list
guildTTL    = 180     -- days before a guild claim expires (0 = never)
muted       = {}      -- per-sender mute, set from the alert toast
```

`recvAlerts` defaults true because receiving costs the user nothing, but it is
only reachable once sharing has been opted into — nobody is a silent recipient
of a feature they never enabled.

### Retention is the receiver's choice

`guildTTL` is applied locally, by the client holding the claim, as presets rather
than a typed number of days: **1 month / 3 months / 6 months / 1 year / never**.
Six months is the default. Shortening it takes effect on the next login and drops
older claims immediately — predictable beats clever.

The receiver is the right place for the knob, because it is their disk and their
list. But it has an honest consequence: **you cannot control how long your claim
survives on someone else's machine.** A guildmate who picks "never" keeps your
flag forever, and nothing stops them, because this is an open-source Lua addon
running on their computer — they can set the value, or edit the file.

So expiry is a courtesy default that makes the decent behaviour the easy
behaviour. It is not a technical guarantee, and the design should not lean on it
as one. A sender-specified expiry carried in the claim would be equally advisory
for the same reason, so it is not worth the bytes.

What *is* enforceable sits on the sending side, where this addon is the only
thing that can produce a valid claim at all: proof of contact, the alert window,
the daily cap, tags-only, and attribution. Those hold regardless of what any
recipient configures, which is why they carry the weight here.

## Abuse model

**Mitigated**

- Fabricated encounters — proof of contact makes them inexpressible. Qualified
  since open-world groups began counting: fabricating a *world* group is cheap
  (invite, wait, flag), so role tags are refused from one and only loot and
  behaviour tags travel. Fabricating a shared instance still costs a dungeon run.
- Stale grudges re-fired as news — the 4-hour alert window.
- Mass dumping and brigading — the daily cap plus attribution.
- Character assassination in prose — notes never leave the client.
- One person's grudge becoming everyone's automatic red flag — only My list
  fires the banner, and only its owner writes it.
- A permanent shared record *by default* — claims expire on a six-month TTL and
  are never backed up. Qualified, not solved: see below.
- Untraceable claims — every claim carries the sender's name.

**Not mitigated, honestly**

- **Spite-flagging a real encounter.** Someone loses a roll fairly, is annoyed,
  and flags you as a ninja. Proof of contact is satisfied. No addon can
  adjudicate a loot dispute, and disputed-claim detection only catches the
  symmetric case. This is the residual risk, and it is real.
- **The subject of an intra-guild alert always finds out, immediately, and who
  sent it.** Found in testing 2026-11-30, and the design had not thought it
  through. An alert goes over the GUILD addon channel, which reaches every
  member running the addon — there is no way to address the guild and leave one
  person out, so the bytes arrive on the subject's machine whatever their client
  does with them. `onAlert` refuses to store a claim about yourself and says so
  in chat, which is the right call: an addon that receives something about you
  and conceals it from its own user is working against the person running it,
  and hiding it would only work against someone running the stock build.

  The cost is that this makes **dispute poisoning** (above) as easy as it can
  be. The subject learns instantly, they are in the guild, they were in the same
  run, so their retaliatory counter-flag satisfies proof of contact cleanly.
  What limits it is scope: this only fires when the person flagged is in your
  guild *and* runs the addon. A pug ninja — probably the common case — is told
  nothing.

  What was actually wrong was the asymmetry: they found out and the sender had
  no idea they would. Fixed by a confirmation before anything is sent.
- **Screenshots.** Once a claim renders on someone else's screen it can be
  pasted into guild chat with the sender's name on it. None of this prevents
  reputation damage; it changes how easy, deniable and scalable it is.
- **A guild that wants to be a mob.** The design assumes a social group with
  shared reputation stakes. It does not survive a guild that collectively
  decides to harass someone, and should not pretend to.
- **Retention, on someone else's machine.** `guildTTL` is a local setting in a
  Lua addon, so a recipient can keep your claim forever by choosing "never" or
  by editing the file. Expiry makes the decent default easy; it does not bind
  anyone. Only the sending-side rules — proof of contact, window, cap,
  tags-only, attribution — hold no matter how a recipient is configured.

If the residual risk is unacceptable, declining Jaxyl's request outright is a
legitimate outcome. The addon is already useful as a private memory aid — which
is exactly what the current 46-entry list is.

## Out of scope

- Syncing `e.note`, ever.
- Syncing `e.up` / `e.down` tallies — personal counters, not claims; aggregating
  them across people turns the addon into a scoring system.
- Merging incoming claims into `db.players` automatically, however trusted the
  sender.
- Cross-guild sharing, party/raid broadcast, public lists, web export.
- Reusing `merge()` for anything shared. It is last-write-wins on `updated`,
  right for reconciling your own characters and wrong for other people's
  opinions — it would let a guildmate overwrite your rating.

## Open questions

1. **Attribution in the inline warning.** Signed claims deter slander but expose
   the sender; "Hexx flagged the GM's mate" has social cost inside a guild,
   which suppresses honest use. Option: attributed in the Guild tab, unattributed
   in the toast. Unresolved.
2. **Should good tags broadcast too?** Symmetric sharing makes the feature read
   as reputation rather than a hit list, a genuine counterweight. But it doubles
   traffic and dilutes the alert's scarcity. Leaning yes, with good-tag alerts
   not counting against `ALERT_CAP`.
3. **Window and cap values.** Both were revised on 2026-11-30 from real use:
   the window from 2 to 4 hours, the cap from 3 to 10 a day. Still worth an evening of
   real use before fixing them. Note that the alert window and the TTL are
   unrelated knobs and should not be tuned together: the window is how fresh an
   encounter must be to broadcast at all, the TTL is how long the guild
   remembers. Keeping the window short and the TTL long is deliberate.
4. **Retracts miss offline players.** Accept it, or carry tombstones in the next
   `R` reply.
5. **Does the Guild tab need a size cap** as well as a TTL? Rough arithmetic says
   not urgently: My list is 46 entries in a 14 KB saved-variables file, about
   300 bytes each, so an active 50-person guild flagging a few players a month
   each lands around 900 claims and ~270 KB over six months. Tolerable. Revisit
   if a 300-member guild actually produces an unusable Guild tab, and solve it
   by paging the UI before trimming anyone's data.

## Build order

1. ~~Pre-flight: verify `C_ChatInfo` and guild addon messages on interface 16001.~~
   **Done 2026-11-30 — transport works.** See the Transport section for the three
   findings that change the protocol: no legacy globals, a status-code return from
   both registration and every send, and a ~10-message burst allowance that the
   client reports hitting rather than dropping silently.
2. ~~Transport, wire grammar, prefix registration, plus `/tsl debug comm`.~~
   **Done 2026-11-30 — `TheShtList_Comm.lua`.** Verified in game: 45 local
   assertions pass (`/tsl debug comm selftest`), and `ping` completed a real
   round trip — encode, send, `Success`, server echo, decode, handler dispatch.
   Registration compared `== 0`; every send's result checked with `onDone`;
   retry once on throttle codes only, never on `AddOnMessageLockdown`; trailing
   sentinel and a hard length check against the silent-truncation behaviour; a
   20-sends-a-minute circuit breaker in case a future bug loops. No send queue.
   **It has no automatic senders at all** — the only send path is the debug
   ping, so nothing can broadcast before the opt-in lands in step 7.
3. ~~`db.guild` storage, TTL expiry on login, and the Guild tab.~~
   **Done 2026-11-30 — `TheShtList_Guild.lua`.** Verified in game with seeded
   claims: 4 players / 5 claims after seeding (one player carrying claims from
   two senders, which is what the one-row-per-claim layout exists for), exactly
   one claim dropped at the 180-day TTL leaving 3 / 4, both claims visible in
   the tooltip, and `integrity` clean against populated data — no Lua table
   reachable from both `db.players` and `db.guild`, which is how Invariant 1
   would really break. Invariant 1 is structural: the module never writes
   `db.players` and reads it only inside `integrity()`. `at` is stamped by the
   receiver, so a sender cannot backdate the age shown. No promotion path yet,
   so there is still no route from `db.guild` into `db.players` at all.
4. ~~**Ask the guild.** The smaller feature, and it proves transport and storage
   with no broadcast risk.~~ **Done 2026-11-30 — `TheShtList_Ask.lua`.** Verified
   in game: 2 of 5 injected replies accepted (the duplicate sender, the stale
   nonce and the unknown-tag-ids one each dropped by their own check), the window
   rendered both answers with ages, and they landed in `db.guild` with
   `src = "ask"` so the Guild tab reads "answered:" rather than "flagged".
   `answerAsks` defaults off. Two gaps this document left open were decided here:
   a **5-second window** with replies jittered 0.4–2.0s, and **a guildmate with
   the player listed but no tags stays silent** — an attributed claim that
   carries no content reads as an accusation in a list with this name, and that
   is the call most worth revisiting if asks come back emptier than expected.
   Still unproven: a real guildmate answering. Only self-echo and injected
   replies have been exercised.
5. ~~**Alerts** — proof of contact, the cap, the toast, copy-to-my-list.~~
   **Done 2026-11-30 — `TheShtList_Alert.lua`.** Verified across two clients,
   two accounts on one machine in the same guild: proof of contact **allowing**
   (after a dev-only fabricated run), the alert sent, received on another
   client, validated, stored with attribution and the place name, and rendered
   with a bare colon rather than "answered:" — so `src` survives the wire and an
   alert does not read like a solicited answer. Then `/tsl untell` removed the
   stored claim from the other client's Guild tab, which is the promise the
   opt-in dialog makes in as many words.

   The subject does not need to be online, only the sender and receiver — so
   alerting about a character and then logging a *different* character on that
   account reaches the full stored-claim path with two accounts. That is how
   this was tested, and it is better than the three-characters-in-a-dungeon plan
   it replaced.

   **`Q` and `R` crossing clients: closed 2026-11-30.** For a while this was the
   one pair proven only by self-echo and by replies injected at the handler. The
   reason it lagged is structural rather than lazy: `resolveUnit` takes a target,
   a mouseover or a name in your group and never a GUID off your own list, so an
   ask needs a live third player standing still long enough for both clients to
   target them. Tested both ways and both worked: once against a real stranger
   both characters could target, and once through `/tsl debug ask toast`, which
   aims an ask at the GUID that `/tsl debug alert faketoast` plus "Copy to my
   list" leaves on the second client — the only way to put a *known* player onto
   another list with nobody else involved. Deliberately not the GUID
   `fakeout`/`fakeround` use, since those count injected replies against a fixed
   expectation and their subject has to stay unanswerable.

   Every message kind in the grammar has now been seen crossing two clients.
6. ~~Disputed-claim detection.~~ **Done 2026-11-30.** Verified in game with a
   seeded mutual pair: 6 players / 7 claims / 2 disputed, both marked in the
   Guild tab with the other five unmarked, the tooltip naming who flagged back,
   and the dispute count unchanged through expiry — so the index is built from
   the live set rather than a stale one. The poisoning vector above is recorded,
   not solved.
7. ~~Settings UI and the opt-in flow.~~ **Done 2026-11-30 —
   `TheShtList_Sharing.lua` + a Settings tab.** Verified in game: the opt-in
   dialog, the panel tracking state, retention cycling, mute/unmute, and the
   consent gate proven in BOTH directions — refused while opted out, accepted
   while opted in.

   **This step added a master switch (`shareOptIn`) that this document does not
   name.** The settings block gives per-feature defaults plus one sequencing
   rule: `recvAlerts` is "only reachable once sharing has been opted into".
   Defaults cannot express that — "off until you say yes once" needs somewhere to
   record the yes, or `recvAlerts = true` means a fresh install quietly
   accumulating other people's judgments.

   The consent gate sits at a single choke point inside `comm.send`, which is a
   deliberate layering violation (transport asking a policy question) taken
   because a feature that forgets to check consent must not be able to broadcast.
   Note that the features' own checks run first, so going through a feature never
   exercises the choke point — `/tsl debug comm gated` exists to test it
   directly, after the original test turned out to reach only `ask.start`'s
   guard.

   Opting out stops everything but does not delete claims already held; they age
   out. The expiry caveat from the retention section is repeated in the Settings
   tab, not just the dialog, because it is the one thing a user could reasonably
   feel misled about later.

Shipping 1–4 alone would already be a useful release, and it stays reversible in
a way a merged, permanent shared list never is.

### After the build order: run history and open-world groups, 2026-11-30

All seven steps done, then two things real use turned up, both in the proof-of-
contact section above: the window was raised to 4 hours and the cap to 10, and
the instance-only gap was closed by option 2 — run history, open-world groups as
runs, and tags gated by run kind.

This is the first change in this feature's life that touched code the published
addon already depends on. Everything in steps 1–7 was additive and inert until
switched on; `trackRun`/`finishRun` drive the end-of-run rating window that
people are already using, so a bug there breaks something that shipped. Verified
by a Python port of the whole state machine (42 assertions: the dungeon-then-
world-group case, the tag gate both ways, resume, the history cap, the upgrade
from a single `lastRun`, the ghost guard, brief runs, the window, and
battlegrounds), with five mutations run to prove the tests can fail. The port
found the strongest-run-not-latest bug before the game did.

The last open item from the build order, `Q`/`R` crossing clients, was closed
the same day — see step 4. Nothing in the wire grammar is now unproven between
two real clients.

All of it is now verified in game (2026-11-30), including the pieces that could
only be checked with two clients: the run-history migration off `lastRun` (read
back out of the saved file, not just modelled), an open-world group recorded as a
run, a loot tag travelling from one, a role tag refused from one, the role tag
being dropped from a send that carried both, and the send confirmation.

Release prep done 2026-11-30: TOC at `1.2.0`, `CHANGELOG.md` and the CurseForge
paste copy both carry a single 1.2.0 section with 1.1.0 folded into it, the
project description gained a sharing section and the two missing sort modes, and
`releases/TheShtList-1.2.0.zip` is built and layout-checked (16 files, no
`DESIGN.md`, TOC inside reads `1.2.0` so the dev gate ships closed).

**Published to CurseForge 2026-11-30.** The TOC is back to `1.2.1-dev1` so the
source build is a dev build again and the testing commands are available.

Guild sharing is therefore live, in the hands of people who are not us, with
every sending-side rule enforced on their clients: proof of contact, the 4-hour
window, the 10-a-day cap, bad tags only, role tags needing a dungeon,
attribution, and the confirmation before anything goes. What is not enforceable
there is unchanged and still stated honestly in the abuse model — retention on
someone else's machine, spite-flagging a real encounter, and dispute poisoning.

Worth watching now that it is real, in rough order of likelihood:

- **The cap at 10.** Raised from 3 on reasoning, not evidence. At 10 the
  receiver's side carries the noise control, which is fine with a handful of
  active sharers and not fine if sharing goes guild-wide.
- **Dispute poisoning**, which the subject being told instantly makes as easy as
  it can be. Still only mitigated by both claims staying visible.
- **`guildTTL` set to "never"** becoming the norm, which would quietly turn an
  expiring advisory record into a permanent one.

### Testing commands are gated to dev builds, 2026-11-30

Twenty-two debug subcommands exist across the five modules. Sixteen of them send
real messages on the guild channel, fabricate claims, runs or toasts in someone's
stores, or destroy state — none of which belongs in a published build. They were
**gated rather than deleted**, because `comm selftest` is 45 assertions running
against the real client and is the only test here that is not a Python model of
it; delete it and the next change to the wire grammar ships untested.

The gate is a **whitelist per module**, which is the point: anything not named
safe is dev-only, so a subcommand added later is closed by accident rather than
shipped by accident. Six are safe, and "safe" means strictly read-only — sends
nothing, writes nothing, fabricates nothing:

| Module | Open in a release |
|---|---|
| `comm` | `selftest`, `log`, `oversize` (encode only, nothing transmitted) |
| `guild` | `check` (the integrity walk) |
| `sharing` | none — every one of them mutates consent, and Settings exposes it properly |
| `ask` | none — all four either put a real Q/R on the channel or flip consent |
| `alert` | `status`, `proof` |

Those six stay because they are how a user's bug report gets diagnosed. `alert
status` caught a stale client twice in one afternoon.

`isDev()` is one definition, reading `-dev` out of the TOC Version, and
`fakerun` keeps a second explicit check through it — not redundancy for its own
sake, but because that command forges the control the whole feature rests on and
a second gate on exactly that is cheap.

**The gate's weak point is the release process, not the code.** It depends on the
Version string, so packaging a `-dev` TOC would publish every testing command
enabled, and the addon cannot tell "I am a dev build" from "someone shipped a dev
build". `package.ps1` therefore refuses a `-dev` version outright, with
`-AllowDev` for the deliberate case of handing a test build to another machine.
Verified both ways.

A note on how two of these sessions were lost: a debug command typed into a
client that had not reloaded the build it belongs to was indistinguishable from
a command that ran and did nothing — once because `alert.debug` had no final
`else` (silent on an unknown subcommand), once because with two clients open only
one was reloaded. Both are fixed, the second by `/tsl debug alert status` probing
for the objects themselves (`run-history`, `world-runs`, `send-confirm`) rather
than printing a version the TOC repeats across every build of a feature.
