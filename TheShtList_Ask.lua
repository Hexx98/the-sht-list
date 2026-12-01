-- The Sh*t List -- "Ask the guild". DESIGN.md step 4.
--
-- You are about to group with someone you know nothing about. Ask, and any
-- guildmate who has them on their own list and has opted into answering replies
-- with tags only. Replies collect for a few seconds, render once, and land in
-- db.guild like any other claim -- attributed, dated, advisory, never merged
-- into My list.
--
-- This is the smaller of the two sharing features and the design puts it first
-- deliberately: it proves transport and storage together with no broadcast risk.
-- An ask is a question about one player that you chose to send, not a judgment
-- pushed at 156 people unasked. Alerts are step 5.
--
-- INVARIANT 1: this file READS My list (that is the whole point -- answering
-- means consulting your own ratings) and NEVER WRITES IT. Claims go to
-- ns.guild.addClaim, never to ns.players. Grep for `ns.players` here: reads only.
--
-- INVARIANT 2: no free text crosses the wire. tagIds() below walks ns.TAGS and
-- emits ids from that fixed vocabulary, so it is structurally incapable of
-- sending e.note -- it never reads the field. Thumbs do not go either: the
-- grammar has no room for them, which also keeps "no aggregate verdicts" true.
--
-- Two judgment calls the design left open, both argued in the commit message:
--   * The reply window is 5 seconds, with replies jittered 0.4-2.0s.
--   * A guildmate with the player listed but NO TAGS stays silent.

local ADDON, ns = ...

local WINDOW      = 5.0   -- seconds spent collecting replies
local JITTER_MIN  = 0.4   -- so N guildmates do not all answer in the same frame
local JITTER_MAX  = 2.0   -- must stay comfortably inside WINDOW
local ASK_COOLDOWN = 10   -- seconds between asks, so this cannot become a feed

local ask = {}
ns.ask = ask

local pending      -- at most one ask at a time; nil when the window is closed
local lastAskAt = 0
local toldAbout = {}  -- guid -> whether we've explained a silent non-answer this session

local function say(...)
    if ns.say then ns.say(...) else print("TSL:", ...) end
end

local function grey(s) return ns.color(ns.GREY, s) end

-- ---------------------------------------------------------------- tags on the wire

-- Walks ns.TAGS, not e.tags, for three reasons: only ids from the fixed
-- vocabulary can ever go out, the order is stable, and this function never
-- touches e.note or e.up/e.down so it cannot leak them even by mistake.
local function tagIds(e)
    local ids = {}
    for _, t in ipairs(ns.TAGS or {}) do
        if e.tags and e.tags[t.id] then ids[#ids + 1] = t.id end
    end
    return table.concat(ids, ","), #ids
end

local function parseTags(s)
    local tags, n = {}, 0
    if type(s) ~= "string" then return tags, 0 end
    for id in s:gmatch("[^,]+") do
        -- Unknown ids are dropped rather than stored, so a future version adding
        -- tags can talk to this one without poisoning the store.
        if ns.TAG_BY_ID and ns.TAG_BY_ID[id] then
            if not tags[id] then n = n + 1 end
            tags[id] = true
        end
    end
    return tags, n
end

local function tagText(tags)
    local parts = {}
    for _, t in ipairs(ns.TAGS or {}) do
        if tags[t.id] then parts[#parts + 1] = ns.color(t.bad and ns.RED or ns.GREEN, t.text) end
    end
    return table.concat(parts, ", ")
end

-- ---------------------------------------------------------------- answering

-- A guildmate asked. Reply only if all of this holds, and otherwise say nothing:
-- the design is explicit that silence must stay indistinguishable from "nobody
-- has them", because anything else leaks who is online.
local function onAsk(fields, sender, fromSelf)
    if fromSelf then return end   -- you already know what is in your own list
    -- canAnswer() is opt-in AND answerAsks: a preference stored before anyone
    -- agreed to share must not take effect on its own.
    if not (ns.sharing and ns.sharing.canAnswer()) then return end
    if ns.sharing.isMuted(sender) then return end

    -- If the saved list failed to load this session, My list is empty-looking
    -- rather than empty. Answering from it would be answering from nothing.
    local failed = ns.loadFailed and ns.loadFailed()
    if failed then return end

    local guid, nonce = fields[1], fields[2]
    if type(guid) ~= "string" or guid == "" or type(nonce) ~= "string" or nonce == "" then return end

    local e = ns.players and ns.players[guid]
    if not e or not (ns.isActive and ns.isActive(e)) then return end

    local ids, n = tagIds(e)
    -- Listed but untagged: stay silent on the wire. An attributed claim with no
    -- content cannot inform, and in a list with this name "Hexx has them listed"
    -- reads as an accusation whether or not the rating was a good one. Thumbs and
    -- the note cannot substitute -- the grammar carries neither, by design.
    --
    -- But tell OURSELVES, because the first person to hit this rule was confused
    -- by it and the person who can fix it is the one who sees this. It leaks
    -- nothing: the asker still gets silence, indistinguishable from nobody
    -- having them. Once per player per session, so it cannot become noise.
    if n == 0 then
        toldAbout[guid] = toldAbout[guid] or 0
        if toldAbout[guid] == 0 then
            toldAbout[guid] = 1
            say(grey(("someone asked the guild about %s, who you have listed but haven't tagged - so nothing was sent. Add a tag and they'd hear about it.")
                :format(ns.displayName(e))))
        end
        return
    end

    local delay = JITTER_MIN + math.random() * (JITTER_MAX - JITTER_MIN)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            ns.comm.send("R", { guid, nonce, ids, tostring(e.lastSeen or 0) })
        end)
    else
        ns.comm.send("R", { guid, nonce, ids, tostring(e.lastSeen or 0) })
    end
end

-- ---------------------------------------------------------------- asking

local function render()
    local p = pending
    pending = nil
    if not p then return end

    local who = p.name or "them"
    local n = 0
    for _ in pairs(p.replies) do n = n + 1 end

    -- Store before printing, so what is shown and what is kept cannot diverge.
    for sender, r in pairs(p.replies) do
        ns.guild.addClaim(p.guid, { name = p.name, class = p.class }, sender,
            { tags = r.tags, lastSeen = r.lastSeen, src = "ask" })
    end

    -- Your own rating goes FIRST and says plainly that it is yours and local.
    -- It used to print last, directly under "nobody answered", where a line
    -- reading "yours: Ninja looter" was easily taken for a guild answer -- at
    -- exactly the moment someone is trying to work out whether sharing works.
    local mine = ns.players and ns.players[p.guid]
    if mine and ns.isActive and ns.isActive(mine) then
        say(grey("your own rating of " .. who .. " (not from anyone else): ") .. ns.describe(mine))
    end

    if n == 0 then
        say("nobody in the guild answered about " .. (ns.color(ns.YELLOW, who)) .. ".")
        -- Carefully not "nobody has them". Silence means nobody online had them
        -- listed, or nobody who does answers asks, and the difference is
        -- invisible from here. Reporting it as a clean record would be a lie the
        -- addon is not entitled to tell.
        say(grey("  that isn't a clean record - it means nobody online had them listed, or nobody who does answers asks."))
    else
        say(("asked the guild about %s - %d answer%s:"):format(ns.color(ns.YELLOW, who), n, n == 1 and "" or "s"))
        for sender, r in pairs(p.replies) do
            local line = "  " .. sender .. grey(" - ") .. tagText(r.tags)
            if r.lastSeen and r.lastSeen > 0 then
                line = line .. grey("  (grouped " .. ns.guild.ago(r.lastSeen) .. ")")
            end
            say(line)
        end
        say(grey("  kept in your Guild tab for up to " .. ns.guild.ttlLabel() .. ". Advisory - it isn't your list."))
    end
end

-- A reply arrived. Anything that does not match the ask currently open is
-- dropped, which covers replies after the window closed (render clears pending),
-- replies to someone else's ask, and a second reply from the same sender.
local function onReply(fields, sender, fromSelf)
    if not pending then return end
    if not sender or sender == "" then return end
    -- A mute covers everything that sender sends, not just alerts: an unwanted
    -- answer is as unwanted as an unwanted flag.
    if ns.sharing and ns.sharing.isMuted(sender) then return end
    local guid, nonce, ids, lastSeen = fields[1], fields[2], fields[3], fields[4]
    if guid ~= pending.guid or nonce ~= pending.nonce then return end
    if pending.replies[sender] then return end   -- at most once per nonce

    local tags, n = parseTags(ids)
    if n == 0 then return end  -- nothing usable; same rule as the sending side

    pending.replies[sender] = { tags = tags, lastSeen = tonumber(lastSeen) or nil }
end

-- ask.start(snap): snap = { guid, name, realm, class } as the menus already build.
function ask.start(snap)
    if type(snap) ~= "table" or type(snap.guid) ~= "string" or snap.guid == "" then
        say("don't know who to ask about.")
        return false
    end
    if snap.guid == UnitGUID("player") then
        say("that's you.")
        return false
    end
    if pending then
        say("already asking about " .. (pending.name or "someone") .. " - give it a few seconds.")
        return false
    end
    if not ns.sharing then say("sharing policy didn't load.") return false end
    if not ns.sharing.enabled() then
        -- THE opt-in flow. The moment you first reach for a sharing feature is
        -- when the question is relevant and when you have the context to answer
        -- it -- not a settings page you may never open, and certainly not a
        -- popup at login before you have any idea what it is for.
        ns.sharing.promptOptIn(function() ask.start(snap) end)
        return false
    end
    if not (ns.comm and ns.comm.isReady()) then
        say("can't ask: the addon channel isn't registered this session.")
        return false
    end
    if not (IsInGuild and IsInGuild()) then
        say("can't ask: you're not in a guild.")
        return false
    end
    local now = GetTime and GetTime() or 0
    if now - lastAskAt < ASK_COOLDOWN then
        say(("wait %ds before asking again."):format(math.ceil(ASK_COOLDOWN - (now - lastAskAt))))
        return false
    end

    -- Built from the subject's name as the wire will carry it, so the Guild tab
    -- shows the same string a pushed alert would produce.
    local name = snap.name or "?"
    if snap.realm and snap.realm ~= "" and ns.displayName then
        name = ns.displayName({ name = snap.name, realm = snap.realm })
    end

    local nonce = tostring(math.random(100000, 999999))
    pending = { guid = snap.guid, nonce = nonce, name = name, class = snap.class, replies = {}, at = now }
    lastAskAt = now

    local ok, why = ns.comm.send("Q", { snap.guid, nonce }, function(sent, code, extra)
        if not sent then
            pending = nil
            say("the ask didn't go out: " .. tostring(code and ns.comm.codeName(code) or extra or "?"))
        end
    end)
    if not ok then
        pending = nil
        say("can't ask: " .. tostring(why))
        return false
    end

    say("asked the guild about " .. ns.color(ns.YELLOW, name) .. grey(" - listening for " .. WINDOW .. "s..."))
    if C_Timer and C_Timer.After then
        C_Timer.After(WINDOW, render)
    else
        render()
    end
    return true
end

ns.comm.on("Q", onAsk)
ns.comm.on("R", onReply)

-- ---------------------------------------------------------------- resolving a target

-- You ask about people you do NOT know, so resolving by name from your own list
-- would be useless. Units are the only reliable source of a GUID: your target,
-- then your mouseover, then anyone in your group by name.
local function resolveUnit(rest)
    rest = strtrim(rest or "")
    if rest == "" then
        for _, unit in ipairs({ "target", "mouseover" }) do
            if UnitExists(unit) and UnitIsPlayer(unit) then
                local guid = UnitGUID(unit)
                if guid and guid ~= UnitGUID("player") then
                    local n, s = UnitName(unit)
                    local _, class = UnitClass(unit)
                    return { guid = guid, name = n, realm = s, class = class }
                end
            end
        end
        return nil, "target someone first, or use /tsl ask <name> for someone in your group."
    end

    local want = rest:lower()
    local prefix = IsInRaid() and "raid" or "party"
    local count = IsInRaid() and GetNumGroupMembers() or (GetNumSubgroupMembers and GetNumSubgroupMembers() or 0)
    for i = 1, count do
        local unit = prefix .. i
        if UnitExists(unit) and UnitIsPlayer(unit) then
            local n, s = UnitName(unit)
            local full = (s and s ~= "") and (n .. " " .. s) or n
            if n and (n:lower() == want or (full and full:lower() == want)) then
                local _, class = UnitClass(unit)
                return { guid = UnitGUID(unit), name = n, realm = s, class = class }
            end
        end
    end
    return nil, "nobody in your group called '" .. rest .. "'. Target them and use /tsl ask instead."
end

function ask.command(rest)
    local snap, why = resolveUnit(rest)
    if not snap then say(why) return end
    ask.start(snap)
end

-- ---------------------------------------------------------------- debug

-- Step 4 can be exercised solo, which the self-echo finding made possible, but
-- not entirely: your own Q is deliberately ignored by your own answer path, since
-- consulting your own list over the wire would be absurd. So the two halves are
-- tested by injecting messages at the handler, exactly as the comm layer would
-- deliver them, with a sender that is not us.
-- Five replies, of which exactly two must survive. The three rejects each
-- target a different filter, so the accepted count says WHICH one broke: 3 means
-- the duplicate-sender check failed, 4 the nonce check, 5 the tag validation.
local function injectReplies()
    if not pending then return end
    local g, n = pending.guid, pending.nonce
    onReply({ g, n, "ninja,quitter", tostring(time() - 3 * 86400) },  "[test] Jaxyl Nightreaver", false)
    onReply({ g, n, "goodheal,fun",  tostring(time() - 70 * 86400) }, "[test] Mirela Sunweaver", false)
    onReply({ g, n, "ninja",         tostring(time()) },              "[test] Jaxyl Nightreaver", false) -- duplicate sender
    onReply({ g, "wrongnonce", "afk", "0" },                          "[test] Wrong Nonce", false)       -- stale/foreign nonce
    onReply({ g, n, "notarealtag", "0" },                             "[test] No Valid Tags", false)     -- nothing usable
    local c = 0
    for _ in pairs(pending.replies) do c = c + 1 end
    say(("injected 5 replies, %d accepted (expect 2 - duplicate, wrong nonce and unknown-tags are dropped)."):format(c))
end

-- fakeask, fakeout, fakeround and toast all put a real Q or R on the guild
-- channel; fakereply injects claims; answerasks flips consent without the opt-in
-- prompt. None of it ships.
local SAFE = { [""] = true }

function ask.debug(arg)
    local what = (arg or ""):lower():match("^(%S*)") or ""
    if not (ns.debugGate and ns.debugGate("ask", what, SAFE)) then return end

    if what == "fakeask" then
        -- Pretend a guildmate asked about the first tagged player on My list.
        -- If answerAsks is on, this sends a REAL R to the guild channel.
        local guid, e
        for g, entry in pairs(ns.players or {}) do
            if ns.isActive(entry) then
                local _, n = tagIds(entry)
                if n > 0 then guid, e = g, entry; break end
            end
        end
        if not guid then
            say("no tagged player on your list to answer about - rate someone with a tag first.")
            return
        end
        local on = ns.db and ns.db.settings and ns.db.settings.answerAsks
        say(("simulating a guildmate asking about %s (%s). answerAsks is %s.")
            :format(ns.displayName(e), select(1, tagIds(e)), on and "ON - expect an R to go out" or "OFF - expect silence"))
        onAsk({ guid, "999999" }, "[test] Someone Else", false)
        if on then say(grey("  check /tsl debug comm log in a couple of seconds for the R.")) end

    elseif what == "fakeout" then
        -- Opens a real ask about a GUID nobody can have, so the reply path can be
        -- tested without needing a live player targeted. The Q genuinely goes to
        -- the guild; nobody will answer it, which is the point.
        ask.start({ guid = "Player-9999-ASKTEST", name = "Asktest Dummy", class = "WARLOCK" })

    elseif what == "fakeround" then
        -- The whole round trip in ONE command. The 5s window is correct for the
        -- real feature, where replies arrive from other clients on their own, but
        -- it cannot be hit by typing a second slash command -- and a test that
        -- depends on how fast you type is a flaky test, which when it passes
        -- tells you nothing.
        if ask.start({ guid = "Player-9999-ASKTEST", name = "Asktest Dummy", class = "WARLOCK" }) then
            if C_Timer and C_Timer.After then
                C_Timer.After(1.0, injectReplies)
            else
                injectReplies()
            end
        end

    elseif what == "toast" then
        -- Asks about the GUID that `/tsl debug alert faketoast` plus "Copy to my
        -- list" leaves on a list. That pair is the only way to get a KNOWN player
        -- onto a SECOND client's list without a third person standing still long
        -- enough to be targeted -- which is exactly why Q/R stayed the one pair
        -- never observed crossing clients while A/X was proven on day one.
        --
        -- Deliberately NOT the GUID fakeout/fakeround use. Those two count
        -- injected replies against a fixed expectation, so their subject has to
        -- stay unanswerable; if a guildmate could answer, "expect 2" would start
        -- failing for a reason that is not a bug.
        ask.start({ guid = "Player-9999-TOAST001", name = "[test] Bobbo Deadhammer", class = "ROGUE" })

    elseif what == "fakereply" then
        if not pending then
            say("no ask is open - use /tsl debug ask fakeround, which does both halves in one command.")
            return
        end
        injectReplies()

    elseif what == "answerasks" then
        -- Raw toggle, no opt-in prompt, because being asked a consent question
        -- mid-test is noise. It does mean the setting can be ON while having no
        -- effect, so say so rather than letting that look like a bug.
        local s = ns.db and ns.db.settings
        if not s then return end
        s.answerAsks = not s.answerAsks
        say("answerAsks is now " .. (s.answerAsks and "ON" or "OFF"))
        if s.answerAsks and not (ns.sharing and ns.sharing.enabled()) then
            say(grey("  but guild sharing is opted OUT, so nothing will answer. /tsl ask prompts the opt-in."))
        end

    else
        local s = ns.db and ns.db.settings
        say(("ask: window %ss, jitter %.1f-%.1fs, cooldown %ds, answerAsks=%s, pending=%s")
            :format(WINDOW, JITTER_MIN, JITTER_MAX, ASK_COOLDOWN,
                    tostring(s and s.answerAsks), pending and (pending.name or "yes") or "none"))
        say("/tsl debug ask [fakeask | fakeround | fakeout | fakereply | toast | answerasks]")
    end
end
