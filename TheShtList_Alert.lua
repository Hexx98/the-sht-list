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
-- NOTE the real limit is often not this number: only ONE past run is kept
-- (TheShtListBackup.lastRun is overwritten by the next one), so entering a
-- second dungeon wipes your ability to alert about the first group however
-- recent it was. A longer window makes that MORE likely to be what stops you,
-- not less -- see DESIGN.md.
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
function alert.proof(guid)
    if type(guid) ~= "string" or guid == "" then return nil, "no player" end
    local B = TheShtListBackup
    if type(B) ~= "table" then return nil, "no run history on this character" end
    local now = time()
    local run, m = proofFrom(B.run, guid, now)
    if not run then run, m = proofFrom(B.lastRun, guid, now) end
    if not run then
        -- Says "dungeon or raid" because that is what it actually checks:
        -- instanceKey() only returns a key for party/raid instances, so the run
        -- tracker records nothing for an open-world group. "You haven't grouped
        -- with them" was true of the data and misleading about the rule.
        return nil, ("you haven't been in a dungeon or raid with them in the last %d hours")
            :format(ALERT_WINDOW / 3600)
    end
    return run, m
end

-- Only BAD tags travel. An alert is a warning by construction -- there is no
-- such thing as alerting the guild that someone was great, because praise does
-- not need a scarce rate-limited channel and mixing the two would make the
-- toast ambiguous. Good tags still reach people through Ask the guild.
local function badTagIds(e)
    local ids = {}
    for _, t in ipairs(ns.TAGS or {}) do
        if t.bad and e and e.tags and e.tags[t.id] then ids[#ids + 1] = t.id end
    end
    return table.concat(ids, ","), #ids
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
    local _, n = badTagIds(e)
    if n == 0 then return false, "tag them with something bad first - only bad tags are sent" end
    return true, nil, run
end

-- ---------------------------------------------------------------- sending

function alert.send(snap)
    if type(snap) ~= "table" or type(snap.guid) ~= "string" then return false end
    local guid = snap.guid
    local ok, why, run = alert.eligible(guid)
    if not ok then
        say("can't tell the guild: " .. tostring(why))
        return false
    end

    local e = ns.players[guid]
    local ids = badTagIds(e)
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

function alert.debug(arg)
    local what, rest = strtrim(arg or ""):match("^(%S*)%s*(.-)$")
    what = (what or ""):lower()
    local a = store()

    if what == "status" or what == "" then
        say(("alerts: %d of %d left today, %d claim(s) of yours outstanding")
            :format(alert.remaining(), ALERT_CAP, (function()
                local n = 0; for _ in pairs(a and a.mine or {}) do n = n + 1 end; return n end)()))
        local s = ns.db and ns.db.settings
        say(("  shareAlerts=%s recvAlerts=%s optIn=%s banner=%s")
            :format(tostring(s and s.shareAlerts), tostring(s and s.recvAlerts),
                    tostring(ns.sharing and ns.sharing.enabled()), tostring(s and s.banner)))
        local B = TheShtListBackup
        local run = B and (B.run or B.lastRun)
        if run then
            local n = 0
            for _ in pairs(run.members or {}) do n = n + 1 end
            say(("  last run: %s, %d member(s), started %s%s"):format(tostring(run.where),
                n, ns.guild.ago(run.start),
                (time() - (run.start or 0) > ALERT_WINDOW) and " (too old to alert about)" or " (still in window)"))
        else
            say("  no run recorded on this character - proof of contact will refuse everything")
        end
        say("/tsl debug alert [status | proof | fakerun <name> | faketoast | fakealert | cap]")

    elseif what == "proof" then
        -- Checks proof of contact against everyone in the current/last run, so
        -- the rule can be seen working rather than inferred from a refusal.
        local B = TheShtListBackup
        local run = B and (B.run or B.lastRun)
        if not run then say("no run on this character.") return end
        for guid, m in pairs(run.members or {}) do
            local ok, why = alert.eligible(guid)
            say(("  %s: %s"):format(tostring(m.name), ok and ns.color(ns.GREEN, "can alert")
                or ns.color(ns.GREY, tostring(why))))
        end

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
        local ver
        if C_AddOns and C_AddOns.GetAddOnMetadata then
            ver = C_AddOns.GetAddOnMetadata(ADDON, "Version")
        elseif GetAddOnMetadata then
            ver = GetAddOnMetadata(ADDON, "Version")
        end
        if not (type(ver) == "string" and ver:find("-dev", 1, true)) then
            say(ns.color(ns.RED, "fakerun is dev-only.") .. " This build is " .. tostring(ver)
                .. "; it forges proof of contact, so it refuses to run in a release.")
            return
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

        -- lastRun, not run, so this cannot interfere with a live dungeon. The
        -- place name is deliberately obvious: `where` travels on the wire, so a
        -- receiver can see the claimed run was fabricated for a test.
        local now = time()
        TheShtListBackup.lastRun = {
            id = now .. ":FAKERUN", key = "FAKERUN", where = "[test] Fabricated Depths",
            start = now - 300, ended = now - 60, votes = {},
            members = { [guid] = { guid = guid, name = who, since = now - 300, last = now - 60 } },
        }
        say(("fabricated a run with %s, started 5 minutes ago."):format(tostring(who)))
        local can, why = alert.eligible(guid)
        say(can and ns.color(ns.GREEN, "  proof of contact now passes - Tell the guild should be available")
                or ("  still can't alert: " .. tostring(why)))

    elseif what == "cap" then
        if rest == "reset" then
            a.sent = 0
            say("daily alert count reset to 0.")
        else
            a.sent = ALERT_CAP
            say(("daily alert count set to %d - sending should now refuse. 'cap reset' puts it back.")
                :format(ALERT_CAP))
        end
    end
end
