-- The Sh*t List -- Alerts. DESIGN.md step 5, the last one and the one that matters.
--
-- After a bad run you can tell the guild about one player. It costs you one of
-- ten a day, it only works for someone you actually just grouped with, and it
-- carries your name. Receivers get it once, in a toast they can dismiss, mute or
-- act on; it lands in db.guild like any other claim and ages out.
--
-- THIS FILE OWNS THE ONLY BRIDGE INTO My list. Invariant 1 says db.players is
-- written only by its owner, and copyToMyList() below is the single place guild
-- data can become an owner entry -- reached only by the user clicking "Copy to
-- my list" on a toast or a Guild row. It writes through ns.entryFor exactly as a
-- manual rating does, so what lands is indistinguishable from something you
-- typed yourself, which is the point: once it is in My list it is YOUR claim,
-- not a cached copy of someone else's.
--
-- PROOF OF CONTACT is the design's strongest control, and it is worth being
-- precise about what it is. It stops this addon from EXPRESSING a claim about
-- someone you did not just group with: no drive-by slander of a name seen in
-- chat, no re-firing a months-old grudge as news. It is enforced on the sending
-- client, which means it binds everyone running this addon and nobody who edits
-- it -- the same honest limit the design already states for retention. It is not
-- a security control; it makes the dishonest thing inexpressible rather than
-- impossible. The design's abuse model calls fabricated encounters "mitigated",
-- which is true in the sense that matters and worth not overstating.
--
-- Receivers cannot verify proof of contact. They CAN notice a claim whose runAt
-- is nowhere near now, which no honest sender running this addon can produce, so
-- there is a generous sanity window below. Hygiene, not security.

local ADDON, ns = ...

-- 4 hours, up from the design's proposed 2. Two hours pushes you to flag while
-- still annoyed; four lets you cool off and decide, which tends to produce
-- better claims rather than worse ones, and is still nowhere near re-firing an
-- old grudge as news. Every message and UI string derives from this constant.
--
-- This number used to be mostly decorative, because only ONE past run was kept
-- and entering a second dungeon wiped the first. The run tracker now keeps the
-- last few runs, so four hours is the limit that actually binds.
local ALERT_WINDOW  = 4 * 3600
-- 10 a day, up from the design's proposed 3. Three is too tight for a heavy
-- dungeon session: a cap that blocks honest use fails exactly when the feature
-- matters. At 3 the cap was also doing the noise control; at 10 the RECEIVER's
-- side carries that instead -- mute and the TTL -- which is fine with a handful
-- of active sharers and would not be if sharing went guild-wide. Worth watching.
local ALERT_CAP     = 10          -- per day, account-wide
local RECV_SLACK    = 24 * 3600   -- receiver-side sanity window on runAt
local TOAST_SECONDS = 30

local alert = {}
ns.alert = alert
alert.ALERT_CAP, alert.ALERT_WINDOW = ALERT_CAP, ALERT_WINDOW

local function say(...)
    if ns.say then ns.say(...) else print("TSL:", ...) end
end

local function grey(s) return ns.color(ns.GREY, s) end

-- ---------------------------------------------------------------- state

local function today() return date("%Y-%m-%d") end

-- Account-wide, not per character: a daily cap you can refresh by switching alts
-- is not a cap. `mine` records what this account has claimed, so a retraction
-- knows there is something to withdraw.
local function store()
    if not ns.db then return nil end
    ns.db.alerts = ns.db.alerts or {}
    local a = ns.db.alerts
    if a.day ~= today() then a.day, a.sent = today(), 0 end
    a.sent = a.sent or 0
    a.mine = a.mine or {}
    return a
end
alert.store = store

function alert.remaining()
    local a = store()
    if not a then return 0 end
    return math.max(0, ALERT_CAP - a.sent)
end

-- ---------------------------------------------------------------- proof of contact

local function proofFrom(run, guid, now)
    if type(run) ~= "table" or type(run.members) ~= "table" then return nil end
    if type(run.start) ~= "number" then return nil end
    if not run.members[guid] then return nil end
    if now - run.start > ALERT_WINDOW then return nil end
    return run, run.members[guid]
end

-- Returns run, member on success; nil, reason otherwise. The run is per
-- character (TheShtListBackup), which is right: you grouped with them on this
-- character, and that is the circumstance being claimed.
--
-- It picks the STRONGEST shared run in the window, not the most recent one, and
-- that distinction is load-bearing. Now that a run's kind decides which tags may
-- travel, taking the latest run quietly downgrades the claim: walk out of a
-- dungeon with the group still together and the live run is an open-world one, so
-- "bad tank" would be refused about someone you had just finished tanking for. A
-- dungeon beats a world group; among equals the newer wins. Every candidate is
-- already a real run inside the window, so preferring one over another cannot
-- weaken proof of contact -- it only stops it understating what happened.
--
-- Runs recorded before this version carry no kind. They were all instances, so
-- that is what they are read as.
function alert.proof(guid)
    if type(guid) ~= "string" or guid == "" then return nil, "no player" end
    if type(TheShtListBackup) ~= "table" then return nil, "no run history on this character" end
    local now = time()
    local best, bestM

    local function consider(r)
        local run, m = proofFrom(r, guid, now)
        if not run then return end
        if not best then best, bestM = run, m; return end
        local bestIsRun = (best.kind or "instance") == "instance"
        local thisIsRun = (run.kind or "instance") == "instance"
        if (thisIsRun and not bestIsRun)
           or (thisIsRun == bestIsRun and (run.start or 0) > (best.start or 0)) then
            best, bestM = run, m
        end
    end

    consider(ns.liveRun and ns.liveRun() or TheShtListBackup.run)
    for _, r in ipairs(ns.runHistory and ns.runHistory() or {}) do consider(r) end

    if not best then
        -- "Grouped" is honest again: the tracker now records open-world groups as
        -- well as dungeons, so this no longer silently means "dungeon or raid".
        return nil, ("you haven't been grouped with them in the last %d hours")
            :format(ALERT_WINDOW / 3600)
    end
    return best, bestM
end

-- Only BAD tags travel. An alert is a warning by construction -- there is no
-- such thing as alerting the guild that someone was great, because praise does
-- not need a scarce rate-limited channel and mixing the two would make the
-- toast ambiguous. Good tags still reach people through Ask the guild.
-- Tags that only mean anything from a dungeon or raid. Letting open-world groups
-- count as proof of contact is what closed the gap where a ninja looter in a
-- group-quest party was unflaggable -- but a claim about how someone played their
-- ROLE needs a run they played it in. "Bad tank" from a ninety-second quest group
-- is not an observation, and the two kinds of group are not equally good evidence
-- for every kind of claim. Loot and behaviour happen anywhere; healing a dungeon
-- does not. So the gate is on the claim, not on the group.
local INSTANCE_ONLY = { baddps = true, badheal = true, badtank = true, pulls = true }
alert.INSTANCE_ONLY = INSTANCE_ONLY

-- THE one place that decides what travels. Both the wire (badTagIds) and the
-- confirmation the sender reads (buildConfirm) go through it, so the dialog
-- cannot promise one thing and the message carry another -- which is exactly the
-- bug a second walker would eventually introduce.
--
-- Returns: ids that go, their labels, and the labels held back.
local function splitTags(e, kind)
    local ids, going, held = {}, {}, {}
    for _, t in ipairs(ns.TAGS or {}) do
        if t.bad and e and e.tags and e.tags[t.id] then
            if kind == "instance" or not INSTANCE_ONLY[t.id] then
                ids[#ids + 1] = t.id
                going[#going + 1] = t.text
            else
                held[#held + 1] = t.text
            end
        end
    end
    return ids, going, held
end
alert.splitTags = splitTags

-- Comma-separated ids that may travel, how many those are, and how many bad tags
-- are held in total -- the third number is what lets the refusal say "you only
-- tagged them with things that need a dungeon" instead of the flatly wrong "tag
-- them with something bad first".
local function badTagIds(e, kind)
    local ids, _, held = splitTags(e, kind)
    return table.concat(ids, ","), #ids, #ids + #held
end
alert.badTagIds = badTagIds

local function parseTags(s)
    local tags, n = {}, 0
    if type(s) ~= "string" then return tags, 0 end
    for id in s:gmatch("[^,]+") do
        if ns.TAG_BY_ID and ns.TAG_BY_ID[id] and not tags[id] then
            tags[id] = true
            n = n + 1
        end
    end
    return tags, n
end

-- Can this player be alerted about right now, and if not, why. The menu uses the
-- reason as its own explanation rather than hiding the option and leaving the
-- user guessing.
function alert.eligible(guid)
    if not (ns.sharing and ns.sharing.enabled()) then return false, "guild sharing is off" end
    local s = ns.db and ns.db.settings
    if not (s and s.shareAlerts) then return false, "sending alerts is off" end
    if alert.remaining() <= 0 then
        return false, ("you've used all %d alerts today"):format(ALERT_CAP)
    end
    local run, why = alert.proof(guid)
    if not run then return false, why end
    local e = ns.players and ns.players[guid]
    local _, n, held = badTagIds(e, run.kind or "instance")
    if n == 0 then
        if held > 0 then
            return false, ("the bad tags you gave them only count from a dungeon or raid, and %s was an open-world group")
                :format(run.where or "that group")
        end
        return false, "tag them with something bad first - only bad tags are sent"
    end
    return true, nil, run
end

-- ---------------------------------------------------------------- the sender's warning

-- An alert goes over the GUILD addon channel, which reaches every guild member
-- running this addon. There is no way to send to the guild and leave one person
-- out. So if the person you are flagging is in your guild, they get the bytes,
-- and onAlert tells them plainly rather than hiding what landed on their own
-- machine. That is defensible -- but only if the SENDER knows it before sending,
-- which until now they did not. Flagging a guildmate was an ambush in both
-- directions: they found out, and you had no idea they would.
local rosterAsked = 0

local function plain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

-- true / false / nil, where nil honestly means "cannot tell". The roster is not
-- loaded until something asks for it, so the first call of a session may well be
-- the one that asks; the dialog words itself differently rather than guessing.
local function inMyGuild(name)
    if not (IsInGuild and IsInGuild()) then return false end
    if type(name) ~= "string" or name == "" then return nil end

    local n = GetNumGuildMembers and GetNumGuildMembers() or 0
    if not n or n == 0 then
        local now = GetTime and GetTime() or 0
        if now - rosterAsked > 30 then
            rosterAsked = now
            if C_GuildInfo and C_GuildInfo.GuildRoster then pcall(C_GuildInfo.GuildRoster)
            elseif GuildRoster then pcall(GuildRoster) end
        end
        return nil
    end

    local want = name:lower()
    for i = 1, n do
        local ok, full = pcall(GetGuildRosterInfo, i)
        if ok and plain(full) and type(full) == "string" then
            -- Forever roster names carry the surname; other clients append
            -- "-Realm". Match the whole string or the part before either.
            local first = full:match("^([^%-%s]+)") or full
            if full:lower() == want or first:lower() == want then return true end
        end
    end
    return false
end

local function bullet(list)
    return "  " .. table.concat(list, "\n  ")
end

StaticPopupDialogs.THESHITLIST_ALERT_CONFIRM = {
    text = "%s",
    button1 = "Tell the guild",
    button2 = CANCEL or "Cancel",
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    OnAccept = function(self, data)
        if type(data) == "table" then alert.send(data, true) end
    end,
}

local function buildConfirm(snap, run, going, held)
    local who = ns.color(ns.YELLOW, snap.name or "?")
    local lines = {
        "|cffff5555The Sh*t List|r  -  tell the guild about " .. who .. "?",
        "",
        "|cffffd200What goes out|r",
        bullet(going),
    }

    if #held > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "|cffffd200What stays on your machine|r"
        lines[#lines + 1] = bullet(held)
        lines[#lines + 1] = "Tags about how someone played their role only count from a"
            .. " dungeon or raid, and " .. (run.where or "that group") .. " was an open-world group."
    end

    lines[#lines + 1] = ""
    local known = inMyGuild(snap.name)
    if known == true then
        lines[#lines + 1] = "|cffff5555" .. (snap.name or "They") .. " is in your guild, so they will see this too|r,"
            .. " including that it came from you. There is no way to tell the guild and leave them out."
    elseif known == false then
        lines[#lines + 1] = "They are not on your guild roster, so they will not see this."
            .. " Everyone in your guild who uses the addon will."
    else
        lines[#lines + 1] = "|cffff5555If they are in your guild, they will see this too|r,"
            .. " including that it came from you. (Couldn't read your guild roster to check.)"
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = ("Costs 1 of your %d alerts today. |cff9d9d9d/tsl untell|r takes it back"
        .. " from everyone online."):format(ALERT_CAP)

    return table.concat(lines, "\n")
end

-- ---------------------------------------------------------------- sending

-- confirmed = the user has read the dialog above and pressed the button. Every
-- other caller gets the dialog, including a future one that forgets this exists:
-- the default is the safe direction.
function alert.send(snap, confirmed)
    if type(snap) ~= "table" or type(snap.guid) ~= "string" then return false end
    local guid = snap.guid
    local ok, why, run = alert.eligible(guid)
    if not ok then
        say("can't tell the guild: " .. tostring(why))
        return false
    end

    if not confirmed then
        -- Re-checked after the dialog too, deliberately: the cap, the window and
        -- the tags can all change while it sits open.
        local _, going, held = splitTags(ns.players and ns.players[guid], run.kind or "instance")
        StaticPopup_Show("THESHITLIST_ALERT_CONFIRM", buildConfirm(snap, run, going, held), nil, snap)
        return false
    end

    local e = ns.players[guid]
    -- Same call, same kind: whatever eligible() decided may travel is exactly what
    -- goes. Filtering in one place and sending from another is how a gate like this
    -- gets quietly bypassed later.
    local ids = badTagIds(e, run.kind or "instance")
    local name = ns.displayName(e)
    local a = store()

    -- runAt is run.start as recorded, on this machine's clock. DESIGN.md's
    -- disputed-claims note suggested GetServerTime() would let two clients agree
    -- exactly; we are deliberately NOT doing that. run.start was written with
    -- time() when the run began, so converting it now means applying an offset
    -- measured at a different moment, and a version that sent server time
    -- alongside versions that send local time would mix two time bases on one
    -- channel. The 30-minute tolerance in disputeIndex() already covers ordinary
    -- skew, which is why it is staying.
    local sent = ns.comm.send("A", { guid, name, ids, run.where or "", tostring(run.start) },
        function(delivered, code)
            if delivered then
                -- Only count it once the client confirms it went. The result code
                -- is an exact delivery predictor on this build, so a throttled
                -- send that never left should not cost an alert.
                a.sent = a.sent + 1
                a.mine[guid] = { at = time(), tags = ids, name = name }
                say(("told the guild about %s (%s). %d of %d alerts left today.")
                    :format(name, ids:gsub(",", ", "), alert.remaining(), ALERT_CAP))
                say(grey("  you can take it back with /tsl untell - it disappears for everyone online."))
            else
                say("the alert did NOT go out: " .. tostring(code and ns.comm.codeName(code) or "?"))
            end
        end)
    if not sent then return false end
    return true
end

-- Retraction. It reaches everyone online now and nobody who is offline, which is
-- an open question in the design rather than something this fixes.
function alert.retract(guid)
    local a = store()
    if not a then return false end
    if not guid then
        -- No argument: retract the most recent one, which is what someone typing
        -- this in a hurry almost always means.
        local newest, newestAt = nil, 0
        for g, rec in pairs(a.mine) do
            if (rec.at or 0) > newestAt then newest, newestAt = g, rec.at or 0 end
        end
        guid = newest
    end
    if not guid or not a.mine[guid] then
        say("you haven't told the guild about anyone recently.")
        return false
    end
    local rec = a.mine[guid]
    return ns.comm.send("X", { guid }, function(delivered, code)
        if delivered then
            a.mine[guid] = nil
            say(("took back your claim about %s. It's gone for everyone online."):format(rec.name or "them"))
            -- Deliberately does not refund the cap: the cost of an alert is paid
            -- when you send it, or the cap becomes a draft-and-undo loop.
            say(grey("  that doesn't give the alert back - you still have " .. alert.remaining() .. " today."))
        else
            say("the retraction did NOT go out: " .. tostring(code and ns.comm.codeName(code) or "?")
                .. " - try /tsl untell again.")
        end
    end)
end

-- ---------------------------------------------------------------- My list bridge

-- THE ONLY path from db.guild into db.players, reached only by a user click.
-- It writes a fresh owner entry through ns.entryFor, the same call a manual
-- rating uses, and copies tag IDS rather than the claim table -- so nothing in
-- My list shares a table with a guild claim and the integrity check stays clean.
function alert.copyToMyList(guid, name, class, tags)
    if type(guid) ~= "string" or type(tags) ~= "table" then return false end
    local e = ns.entryFor({ guid = guid, name = name, class = class }, true)
    if not e then return false end
    e.tags = e.tags or {}
    local added = 0
    for id in pairs(tags) do
        if ns.TAG_BY_ID[id] and not e.tags[id] then
            e.tags[id] = true
            added = added + 1
        end
    end
    e.updated = time()
    if ns.refresh then ns.refresh() end
    say(("copied %s to your own list (%d tag%s). It's yours now - edit or remove it like any other.")
        :format(name or "them", added, added == 1 and "" or "s"))
    return true
end

-- ---------------------------------------------------------------- toast

local toast

local function buildToast()
    local f = CreateFrame("Frame", "TheShtListAlertToast", UIParent, "BackdropTemplate")
    f:SetSize(430, 86)
    f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    f:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0.08, 0.02, 0.02, 0.95)
    f:SetBackdropBorderColor(0.8, 0.3, 0.3, 1)
    f:SetFrameStrata("HIGH")
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:Hide()

    f.line = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.line:SetPoint("TOPLEFT", 12, -10)
    f.line:SetWidth(406)
    f.line:SetJustifyH("LEFT")

    f.detail = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.detail:SetPoint("TOPLEFT", 12, -30)
    f.detail:SetWidth(406)
    f.detail:SetJustifyH("LEFT")

    local function btn(label, width, x)
        local b = CreateFrame("Button", nil, f, "BackdropTemplate")
        b:SetSize(width, 20)
        b:SetPoint("BOTTOMLEFT", x, 10)
        b:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        b:SetBackdropColor(0.15, 0.15, 0.15, 0.9)
        b:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.text:SetPoint("CENTER")
        b.text:SetText(label)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetPoint("TOPLEFT", 2, -2)
        hl:SetPoint("BOTTOMRIGHT", -2, 2)
        hl:SetColorTexture(1, 1, 1, 0.12)
        return b
    end

    f.copy    = btn("Copy to my list", 130, 12)
    f.dismiss = btn("Dismiss", 80, 148)
    f.mute    = btn("Mute sender", 110, 234)

    f.copy:SetScript("OnClick", function()
        local d = f.data
        if d then alert.copyToMyList(d.guid, d.name, d.class, d.tags) end
        f:Hide()
    end)
    -- Dismiss ONLY closes the toast. The claim is already in db.guild and stays
    -- in the Guild tab: dismissing is "I have read this", not "I reject it".
    f.dismiss:SetScript("OnClick", function() f:Hide() end)
    f.mute:SetScript("OnClick", function()
        local d = f.data
        if d and d.sender and ns.sharing then
            ns.sharing.mute(d.sender)
            say("muted " .. d.sender .. " - nothing they send will reach you. Undo it in /tsl, Settings.")
        end
        f:Hide()
    end)

    toast = f
    return f
end

-- One toast at a time, replaced by the newest. Everything is in chat and in the
-- Guild tab anyway, so a queue would only delay information the user already has.
local function showToast(data)
    local f = toast or buildToast()
    f.data = data
    f.line:SetText(("%s flagged %s"):format(ns.color(ns.YELLOW, data.sender),
        ns.color(ns.RED, data.name or "someone")))
    local bits = {}
    if data.tagText ~= "" then bits[#bits + 1] = data.tagText end
    if data.where and data.where ~= "" then bits[#bits + 1] = grey("grouped in " .. data.where) end
    if data.runAt then bits[#bits + 1] = grey(ns.guild.ago(data.runAt)) end
    f.detail:SetText(table.concat(bits, grey("  -  ")))
    f:Show()
    if C_Timer and C_Timer.After then
        local shownFor = data.guid
        C_Timer.After(TOAST_SECONDS, function()
            if f.data and f.data.guid == shownFor then f:Hide() end
        end)
    end
end

alert.showToast = showToast

-- ---------------------------------------------------------------- receiving

local function onAlert(fields, sender, fromSelf)
    if fromSelf then return end
    if not (ns.sharing and ns.sharing.canReceive()) then return end
    if ns.sharing.isMuted(sender) then return end

    local guid, name, ids, where, runAtStr = fields[1], fields[2], fields[3], fields[4], fields[5]
    if type(guid) ~= "string" or not guid:find("^Player%-") then return end

    -- Never accept a claim about yourself as a guild claim. It is not useful,
    -- and quietly storing other people's flags about you is a nasty surprise to
    -- find in your own UI.
    if guid == UnitGUID("player") then
        say(("%s just flagged YOU to the guild (%s). Not stored."):format(sender, tostring(ids)))
        return
    end

    local tags, n = parseTags(ids)
    if n == 0 then return end

    local runAt = tonumber(runAtStr)
    -- Sender-side proof of contact cannot be checked from here. What can be
    -- checked is that the claimed run is anywhere near now: no honest sender
    -- running this addon can produce one older than ALERT_WINDOW, so a wildly
    -- old or future runAt means a broken clock or an edited addon. The slack is
    -- generous because rejecting a legitimate alert over clock skew is worse
    -- than accepting a dubious one that is attributed and expires anyway.
    local now = time()
    if runAt and (runAt > now + RECV_SLACK or now - runAt > RECV_SLACK) then
        say(grey(("ignored an alert from %s: it claims a run %s, which can't be right.")
            :format(sender, ns.guild.ago(runAt))))
        return
    end

    ns.guild.addClaim(guid, { name = name }, sender,
        { tags = tags, where = where, runAt = runAt, src = "alert" })

    local claim = { tags = tags }
    local tagText = ns.guild.claimText(claim)
    say(("%s flagged %s: %s%s"):format(ns.color(ns.YELLOW, sender), ns.color(ns.RED, name or "?"),
        tagText, where and where ~= "" and grey("  (in " .. where .. ")") or ""))

    local s = ns.db and ns.db.settings
    if s and s.banner then
        showToast({ guid = guid, name = name, sender = sender, tags = tags,
                    tagText = tagText, where = where, runAt = runAt })
    end
end

local function onRetract(fields, sender, fromSelf)
    if fromSelf then return end
    local guid = fields[1]
    if type(guid) ~= "string" then return end
    local entry = ns.guild.get(guid)
    local name = entry and entry.name or "someone"
    if ns.guild.removeClaim(guid, sender) then
        say(("%s took back their claim about %s."):format(sender, name))
        if toast and toast:IsShown() and toast.data and toast.data.guid == guid
           and toast.data.sender == sender then
            toast:Hide()
        end
        if ns.refresh then ns.refresh() end
    end
end

ns.comm.on("A", onAlert)
ns.comm.on("X", onRetract)

-- ---------------------------------------------------------------- debug

-- One string, printed by `status` and by the unknown-subcommand fallback below,
-- so the two can never disagree about what exists.
local USAGE = "/tsl debug alert [status | proof | fakerun <name> [world] | forgetruns | faketoast | fakealert | cap]"

-- status and proof read state and explain refusals -- the two worth having when
-- someone reports that alerting will not let them. Everything else fabricates a
-- run, a toast or a claim, or mangles the cap.
local SAFE = { [""] = true, status = true, proof = true }

function alert.debug(arg)
    local what, rest = strtrim(arg or ""):match("^(%S*)%s*(.-)$")
    what = (what or ""):lower()
    if not (ns.debugGate and ns.debugGate("alert", what, SAFE)) then return end
    local a = store()

    if what == "status" or what == "" then
        say(("alerts [v%s]: %d of %d left today, %d claim(s) of yours outstanding")
            :format(ns.version and ns.version() or "?", alert.remaining(), ALERT_CAP, (function()
                local n = 0; for _ in pairs(a and a.mine or {}) do n = n + 1 end; return n end)()))
        local s = ns.db and ns.db.settings
        say(("  shareAlerts=%s recvAlerts=%s optIn=%s banner=%s")
            :format(tostring(s and s.shareAlerts), tostring(s and s.recvAlerts),
                    tostring(ns.sharing and ns.sharing.enabled()), tostring(s and s.banner)))

        -- A version number is useless here: the TOC says 1.2.0-dev1 for every
        -- build of this feature, so it cannot tell you whether the client in
        -- front of you has the thing you are about to test. These probe for the
        -- objects themselves, which cannot drift from reality the way a
        -- hand-bumped number does.
        local function probe(label, present)
            return label .. " " .. (present and ns.color(ns.GREEN, "yes") or ns.color(ns.RED, "NO"))
        end
        local loaded = probe("run-history", ns.runHistory ~= nil)
            .. ", " .. probe("world-runs", splitTags ~= nil and alert.INSTANCE_ONLY ~= nil)
            .. ", " .. probe("send-confirm", StaticPopupDialogs
                                             and StaticPopupDialogs.THESHITLIST_ALERT_CONFIRM ~= nil)
        say("  loaded: " .. loaded)
        if not (ns.runHistory and StaticPopupDialogs and StaticPopupDialogs.THESHITLIST_ALERT_CONFIRM) then
            say(ns.color(ns.RED, "  a NO above means this client is running an older build - /reload it."))
        end
        local function line(run, label)
            local n = 0
            for _ in pairs(run.members or {}) do n = n + 1 end
            say(("  %s %s: %s, %d member(s), started %s%s"):format(label,
                (run.kind or "instance") == "instance" and "dungeon" or "world group",
                tostring(run.where), n, ns.guild.ago(run.start),
                (time() - (run.start or 0) > ALERT_WINDOW) and " (too old to alert about)" or " (still in window)"))
        end
        local live = ns.liveRun and ns.liveRun()
        if live then line(live, "live") end
        local hist = ns.runHistory and ns.runHistory() or {}
        for i, r in ipairs(hist) do line(r, "kept #" .. i) end
        if not live and #hist == 0 then
            say("  no run recorded on this character - proof of contact will refuse everything")
        end
        say(USAGE)

    elseif what == "proof" then
        -- Checks proof of contact against everyone in the current/last run, so
        -- the rule can be seen working rather than inferred from a refusal.
        local seen, any = {}, false
        local function check(run)
            for guid, m in pairs(run.members or {}) do
                if not seen[guid] then
                    seen[guid] = true
                    any = true
                    local ok, why = alert.eligible(guid)
                    say(("  %s (%s): %s"):format(tostring(m.name), tostring(run.where),
                        ok and ns.color(ns.GREEN, "can alert") or ns.color(ns.GREY, tostring(why))))
                end
            end
        end
        local live = ns.liveRun and ns.liveRun()
        if live then check(live) end
        for _, r in ipairs(ns.runHistory and ns.runHistory() or {}) do check(r) end
        if not any then say("no run on this character.") end

    elseif what == "faketoast" then
        -- The toast only, no network, so the buttons can be checked in isolation.
        showToast({ guid = "Player-9999-TOAST001", name = "[test] Bobbo Deadhammer",
                    sender = "[test] Jaxyl Nightreaver", class = "ROGUE",
                    tags = { ninja = true, quitter = true },
                    tagText = ns.guild.claimText({ tags = { ninja = true, quitter = true } }),
                    where = "The Deadmines", runAt = time() - 360 })
        say("toast shown. Copy writes to My list, Mute adds to the mute list, Dismiss just closes it.")

    elseif what == "fakealert" then
        -- The whole receive path, injected at the handler with a sender that is
        -- not us -- the same trick the ask tests use, and for the same reason.
        onAlert({ "Player-9999-ALERT001", "[test] Grimwald Oakfist", "ninja,nolisten",
                  "Blackrock Depths", tostring(time() - 600) }, "[test] Mirela Sunweaver", false)
        say(grey("  if nothing appeared, check recvAlerts and the opt-in: /tsl debug alert status"))

    elseif what == "fakerun" then
        -- FORGES PROOF OF CONTACT, so it refuses to run outside a -dev build.
        --
        -- Proof of contact was never a security control: it is enforced on the
        -- sending client, and the design says plainly that it binds everyone
        -- running this addon and nobody who edits it. But its worth comes from
        -- being EXPENSIVE to fake -- faking a shared instance costs a dungeon
        -- run, which is most of why the rule means anything. A shipped command
        -- that forges it for free lowers that from "can edit Lua" to "can type",
        -- and contradicts the reasoning the feature rests on.
-- The whitelist above already stops this in a release. Kept anyway, through the
        -- shared definition of a dev build, because this is the one command whose
        -- danger is specific rather than generic: it forges the control the whole
        -- feature rests on, and a second gate on exactly that is cheap.
        if not (ns.isDev and ns.isDev()) then
            say(ns.color(ns.RED, "fakerun is dev-only.") .. " This build is "
                .. (ns.version and ns.version() or "?")
                .. "; it forges proof of contact, so it refuses to run in a release.")
            return
        end

        -- "fakerun <name> world" forges an OPEN-WORLD group instead of a dungeon,
        -- which is the only way to see the tag gate refuse a role tag without
        -- actually standing in Elwynn with a willing accomplice.
        local fakeKind = "instance"
        local stripped = rest:gsub("%s*world$", "")
        if stripped ~= rest or rest == "world" then
            fakeKind = "group"
            rest = (rest == "world") and "" or strtrim(stripped)
        end

        local guid, who
        if rest ~= "" then
            local want = rest:lower()
            for g, entry in pairs(ns.players or {}) do
                if ns.isActive(entry) then
                    local full = ns.displayName(entry):lower()
                    if full == want or (entry.name or ""):lower() == want then
                        guid, who = g, ns.displayName(entry)
                        break
                    end
                end
            end
            if not guid then
                say("nobody on your list called '" .. rest .. "'. Use the full name as /tsl list shows it.")
                return
            end
        elseif UnitExists("target") and UnitIsPlayer("target") and UnitGUID("target") ~= UnitGUID("player") then
            guid = UnitGUID("target")
            local n, s = UnitName("target")
            who = (s and s ~= "") and (n .. " " .. s) or n
        else
            say("/tsl debug alert fakerun <name on your list>, or target a player first.")
            return
        end

        -- Into history, not over the live run, so this cannot interfere with a
        -- dungeon in progress. The place name is deliberately obvious: `where`
        -- travels on the wire, so a receiver can see the run was fabricated.
        local now = time()
        local run = {
            id = now .. ":FAKERUN", kind = fakeKind,
            key = (fakeKind == "instance") and "FAKERUN" or "world",
            where = (fakeKind == "instance") and "[test] Fabricated Depths"
                                              or "[test] Fabricated Fields",
            start = now - 300, ended = now - 60, votes = {},
            members = { [guid] = { guid = guid, name = who, since = now - 300, last = now - 60 } },
        }
        if ns.rememberRun then ns.rememberRun(run) else TheShtListBackup.runs = { run } end
        say(("fabricated a %s with %s, started 5 minutes ago."):format(
            fakeKind == "instance" and "dungeon run" or "world group", tostring(who)))
        local can, why = alert.eligible(guid)
        say(can and ns.color(ns.GREEN, "  proof of contact now passes - Tell the guild should be available")
                or ("  still can't alert: " .. tostring(why)))

    elseif what == "forgetruns" then
        -- Clears your own kept runs. Not dev-gated, because forgetting a run can
        -- only ever REMOVE your ability to alert -- there is nothing to forge
        -- here, which is the opposite of fakerun.
        --
        -- It exists because a fabricated run is indistinguishable from a real one
        -- to everything except the eye, and the upgrade to run history folded the
        -- old single lastRun in -- test runs included. Leaves a LIVE run alone:
        -- wiping that mid-dungeon would lose the members it has collected and
        -- silently restart the run, which is a worse outcome than a stale record.
        local B = TheShtListBackup
        local n = 0
        if type(B) == "table" then
            if type(B.runs) == "table" then n = #B.runs end
            B.runs, B.lastRun = {}, nil
        end
        say(("forgot %d kept run(s). Proof of contact and /tsl rate have nothing to work from until your next group."):format(n))
        if B and B.run then
            say(grey("  the run you are in right now is untouched - leave the group to end it normally."))
        end

    elseif what == "cap" then
        if rest == "reset" then
            a.sent = 0
            say("daily alert count reset to 0.")
        else
            a.sent = ALERT_CAP
            say(("daily alert count set to %d - sending should now refuse. 'cap reset' puts it back.")
                :format(ALERT_CAP))
        end

    else
        -- This branch was missing, and it cost a testing session. An unknown
        -- subcommand fell through every elseif and did nothing AT ALL -- no
        -- error, no output -- so typing a command from a build that wasn't
        -- loaded yet was indistinguishable from the command running and failing
        -- to do its job. The other four debug surfaces all had this; only alerts
        -- did not. Silence is a fine answer on the wire and a terrible one at a
        -- prompt.
        say("don't know '" .. ns.color(ns.YELLOW, tostring(what)) .. "'."
            .. ns.color(ns.GREY, " If you just updated the addon, /reload first."))
        say(USAGE)
    end
end
