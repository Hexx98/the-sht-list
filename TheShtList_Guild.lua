-- The Sh*t List -- the guild list. DESIGN.md step 3: storage, TTL expiry, nothing above it.
--
-- Two lists, never conflated. `db.players` is My list: mine, permanent,
-- authoritative, the only thing that fires the group-join banner. `db.guild` is
-- this: claims other people sent, attributed per claim, expiring, advisory.
--
-- INVARIANT 1 ("db.players is written only by its owner") is structural here
-- rather than remembered: this file NEVER WRITES db.players or ns.players. It
-- reads db.players in exactly one place -- integrity() below, which compares
-- table identities between the two stores and cannot do that without looking at
-- both. Grep for `db.players` in this file: one read, no writes, and it is right
-- there. The design's promotion path -- one explicit click copying a claim into
-- My list -- is the only bridge that will ever exist, and it is not built yet,
-- so for now the invariant holds by construction rather than by discipline.
--
-- `integrity()` below checks the property that would actually bite: that no Lua
-- TABLE is reachable from both stores. Sharing a table between them would mean
-- editing a claim silently edits My list, which is the exact bug Invariant 1
-- exists to prevent and the one that would be invisible in testing.
--
-- Deliberately NOT here: receiving (step 4/5 register comm handlers), sending,
-- the opt-in settings (step 7), and promotion. Nothing in this file is reachable
-- from an incoming message yet, because nothing is listening for claims.
--
-- One divergence from DESIGN.md, which predates the surname work: the document's
-- example keys claims as "Hexx-Ghostwalker", a name-realm shape. On Forever the
-- sender arrives as "Hexx Xx" -- first name, separator, surname, no realm on a
-- guild channel -- so the key is the sender string exactly as received, and the
-- subject's `name` is the single wire string rather than the split name/realm
-- pair My list stores. Guild rows therefore print `name` directly and must not
-- go through ns.displayName.

local ADDON, ns = ...

local DAY = 86400

-- Presets, not a typed number of days. 0 means never.
local TTL_PRESETS = {
    { days = 30,  label = "1 month" },
    { days = 90,  label = "3 months" },
    { days = 180, label = "6 months" },
    { days = 365, label = "1 year" },
    { days = 0,   label = "never" },
}
local TTL_DEFAULT = 180

local guild = {}
ns.guild = guild
guild.TTL_PRESETS = TTL_PRESETS

-- ---------------------------------------------------------------- store

-- ns.db is set by initDB on ADDON_LOADED; everything here runs later (PLAYER_LOGIN,
-- a slash command, or the window opening), but ensure rather than assume.
local function store()
    if not ns.db then return nil end
    ns.db.guild = ns.db.guild or {}
    return ns.db.guild
end
guild.store = store

function guild.ttlDays()
    local s = ns.db and ns.db.settings
    local v = s and s.guildTTL
    if type(v) ~= "number" or v < 0 then return TTL_DEFAULT end
    return v
end

function guild.ttlLabel()
    local d = guild.ttlDays()
    for _, p in ipairs(TTL_PRESETS) do
        if p.days == d then return p.label end
    end
    return d .. " days"
end

-- Shortening the TTL takes effect immediately, which the design asks for
-- explicitly: predictable beats clever.
function guild.setTTL(days)
    if not (ns.db and ns.db.settings) then return false end
    for _, p in ipairs(TTL_PRESETS) do
        if p.days == days then
            ns.db.settings.guildTTL = days
            local claims, players = guild.expire()
            return true, claims, players
        end
    end
    return false
end

-- ---------------------------------------------------------------- ages

-- Showing the age is the real protection against an old grudge reading as fresh
-- news -- not the TTL. Remembering for a long time and presenting as current are
-- different things, and only the second one is unfair.
function guild.ago(t, now)
    if type(t) ~= "number" then return "at an unknown time" end
    local d = math.floor(((now or time()) - t) / DAY)
    if d <= 0 then return "today" end
    if d == 1 then return "yesterday" end
    if d < 30 then return d .. " days ago" end
    if d < 365 then
        local m = math.floor(d / 30)
        return m .. (m == 1 and " month ago" or " months ago")
    end
    local y = math.floor(d / 365)
    return y .. (y == 1 and " year ago" or " years ago")
end

-- Fresh claims read normally; older ones are de-emphasised rather than hidden.
function guild.isStale(claim, now)
    if not claim or type(claim.at) ~= "number" then return true end
    return ((now or time()) - claim.at) > 30 * DAY
end

-- ---------------------------------------------------------------- writing

-- addClaim(guid, subject, sender, claim)
--   subject = { name = "<wire name string>", class = "ROGUE" }
--   claim   = { tags = {id=true,...}, where = "Deadmines", runAt = <epoch>,
--               lastSeen = <epoch>, src = "alert" | "ask" }
--
-- `src` exists because the two features mean different things and must not read
-- the same. An alert is someone pushing a judgment at you unasked; a reply to an
-- ask is someone answering a question you chose to put. "Jaxyl flagged him" and
-- "Jaxyl answered: ninja looter" are different claims about the world, and
-- flattening them would overstate the first or understate the second.
-- `lastSeen` only arrives on an ask reply, where it is the context that makes
-- the answer worth anything: a tag from someone who grouped with them last week
-- is not a tag from someone who grouped with them two years ago.
--
-- `at` is set here, by the receiver, from the receiver's clock. It is never taken
-- from the wire: the age shown to the user is "how long I have held this", which
-- a sender cannot backdate or forward-date. runAt stays as sent, because it is
-- only used to pair up claims about the same run for disputed detection.
function guild.addClaim(guid, subject, sender, claim)
    local g = store()
    if not g then return false, "no db yet" end
    if type(guid) ~= "string" or guid == "" then return false, "no guid" end
    if type(sender) ~= "string" or sender == "" then return false, "no sender" end

    local e = g[guid]
    if not e then
        e = { claims = {} }
        g[guid] = e
    end
    e.claims = e.claims or {}

    if subject then
        if type(subject.name) == "string" and subject.name ~= "" then e.name = subject.name end
        if type(subject.class) == "string" and subject.class ~= "" then e.class = subject.class end
    end

    -- A fresh table every time. Never store a caller's table: the caller may be a
    -- message handler reusing a buffer, and aliasing is how two stores quietly
    -- become one.
    local tags = {}
    if type(claim) == "table" and type(claim.tags) == "table" then
        for id in pairs(claim.tags) do
            if ns.TAG_BY_ID and ns.TAG_BY_ID[id] then tags[id] = true end
        end
    end

    local c = type(claim) == "table" and claim or {}
    e.claims[sender] = {
        tags     = tags,
        where    = type(c.where) == "string" and c.where ~= "" and c.where or nil,
        runAt    = type(c.runAt) == "number" and c.runAt or nil,
        lastSeen = type(c.lastSeen) == "number" and c.lastSeen > 0 and c.lastSeen or nil,
        src      = (c.src == "ask" or c.src == "alert") and c.src or nil,
        at       = time(),
    }
    return true
end

-- A sender withdrawing their claim: it disappears, and if that was the only claim
-- about this player, so does the player.
function guild.removeClaim(guid, sender)
    local g = store()
    if not g or not g[guid] or not g[guid].claims then return false end
    if not g[guid].claims[sender] then return false end
    g[guid].claims[sender] = nil
    if not next(g[guid].claims) then g[guid] = nil end
    return true
end

function guild.forget(guid)
    local g = store()
    if not g or not g[guid] then return false end
    g[guid] = nil
    return true
end

function guild.wipe()
    if ns.db then ns.db.guild = {} end
end

-- ---------------------------------------------------------------- disputes

-- Two players from the same run flagging each other is more likely a loot
-- argument than two independent offences, so both claims are marked rather than
-- either being taken at face value. The addon cannot adjudicate it and should
-- not pretend to.
--
-- Detection works on NAMES, not GUIDs, and that is forced rather than chosen:
-- claims are keyed by the sender string the wire gives us ("Hexx Xx"), and a
-- subject's `name` is the same kind of string, so the two live in one namespace.
-- X flagged Y is a claim under Y's guid keyed "X"; Y flagged X back is a claim
-- under X's guid keyed "Y". Both must exist, name the same place, and come from
-- the same run.
--
-- Two characters sharing a full first+last name would confuse this. Surnames
-- make that much less likely than single names did, and the consequence is a
-- wrongly-marked dispute rather than a wrongly-trusted claim, which is the right
-- way round for a mistake to fall.
local RUN_SKEW = 1800  -- seconds of tolerance when matching runAt

-- Clock skew is the reason this is a window and not equality: `runAt` is stamped
-- by each sender from their own machine. If step 5 stamps it with GetServerTime()
-- the two clients agree exactly and this tolerance stops mattering -- but a
-- tolerance that is never needed costs nothing, and equality that turns out to be
-- wrong would silently stop detecting disputes at all.
local function sameRun(a, b)
    if type(a) ~= "number" or type(b) ~= "number" then return false end
    return math.abs(a - b) <= RUN_SKEW
end

local function disputeKey(guid, sender) return guid .. "\0" .. sender end

-- Built in one pass, keyed guid+sender, so the window can mark rows without
-- rescanning the store for every claim it draws.
function guild.disputeIndex()
    local idx = {}
    local g = store()
    if not g then return idx end

    local byName = {}
    for guid, e in pairs(g) do
        if type(e) == "table" and type(e.name) == "string" and e.name ~= "" then
            byName[e.name:lower()] = guid
        end
    end

    for guid, e in pairs(g) do
        if type(e) == "table" and type(e.claims) == "table" and type(e.name) == "string" then
            for sender, claim in pairs(e.claims) do
                -- A dispute is about a specific shared run, so it needs both the
                -- place and the time. Ask replies carry neither and can never be
                -- disputed, which is correct: nobody was answering about a run.
                if type(claim) == "table" and claim.where and claim.runAt
                   and sender:lower() ~= e.name:lower() then
                    local otherGuid = byName[sender:lower()]
                    local other = otherGuid and g[otherGuid]
                    local back = other and type(other.claims) == "table" and other.claims[e.name]
                    if back and back.where == claim.where and sameRun(back.runAt, claim.runAt) then
                        idx[disputeKey(guid, sender)] = {
                            withGuid = otherGuid, withSender = e.name, where = claim.where,
                        }
                    end
                end
            end
        end
    end
    return idx
end

function guild.isDisputed(guid, sender, idx)
    idx = idx or guild.disputeIndex()
    return idx[disputeKey(guid, sender)]
end

function guild.countDisputed()
    local n = 0
    for _ in pairs(guild.disputeIndex()) do n = n + 1 end
    return n
end

-- ---------------------------------------------------------------- reading

function guild.get(guid)
    local g = store()
    return g and g[guid] or nil
end

-- Flat list of { guid, entry, sender, claim }, newest claim first. One row per
-- claim, because attribution is part of the claim -- "4 guildies flagged him"
-- as a single aggregated score is exactly what the design refuses to show.
function guild.allClaims()
    local out = {}
    local g = store()
    if not g then return out end
    -- One index for the whole list rather than a rescan per row.
    local idx = guild.disputeIndex()
    for guid, e in pairs(g) do
        if type(e) == "table" and type(e.claims) == "table" then
            for sender, claim in pairs(e.claims) do
                out[#out + 1] = { guid = guid, entry = e, sender = sender, claim = claim,
                                  disputed = idx[disputeKey(guid, sender)] }
            end
        end
    end
    table.sort(out, function(a, b)
        local ta, tb = a.claim.at or 0, b.claim.at or 0
        if ta ~= tb then return ta > tb end
        local na, nb = (a.entry.name or ""):lower(), (b.entry.name or ""):lower()
        if na ~= nb then return na < nb end
        return (a.sender or "") < (b.sender or "")
    end)
    return out
end

function guild.count()
    local players, claims = 0, 0
    local g = store()
    if not g then return 0, 0 end
    for _, e in pairs(g) do
        if type(e) == "table" and type(e.claims) == "table" and next(e.claims) then
            players = players + 1
            for _ in pairs(e.claims) do claims = claims + 1 end
        end
    end
    return players, claims
end

-- Tag ids -> readable text, in TAGS order so bad tags come first, matching how
-- My list already renders them.
function guild.claimText(claim)
    if type(claim) ~= "table" or type(claim.tags) ~= "table" then return "" end
    local parts = {}
    for _, t in ipairs(ns.TAGS or {}) do
        if claim.tags[t.id] then
            parts[#parts + 1] = ns.color(t.bad and ns.RED or ns.GREEN, t.text)
        end
    end
    return table.concat(parts, ", ")
end

-- ---------------------------------------------------------------- expiry

-- Run on login, and immediately when the TTL is shortened. Returns how much went.
function guild.expire(now)
    local g = store()
    if not g then return 0, 0 end
    local ttl = guild.ttlDays()
    if ttl == 0 then return 0, 0 end   -- "never"
    now = now or time()
    local cutoff = now - ttl * DAY

    local droppedClaims, droppedPlayers = 0, 0
    for guid, e in pairs(g) do
        if type(e) ~= "table" or type(e.claims) ~= "table" then
            g[guid] = nil
            droppedPlayers = droppedPlayers + 1
        else
            for sender, claim in pairs(e.claims) do
                -- A claim with no usable timestamp cannot be aged, and an
                -- un-ageable claim would live forever. Drop it.
                if type(claim) ~= "table" or type(claim.at) ~= "number" or claim.at < cutoff then
                    e.claims[sender] = nil
                    droppedClaims = droppedClaims + 1
                end
            end
            if not next(e.claims) then
                g[guid] = nil
                droppedPlayers = droppedPlayers + 1
            end
        end
    end
    return droppedClaims, droppedPlayers
end

-- ---------------------------------------------------------------- integrity

-- The check that matters. Invariant 1 is about My list never being written by
-- anyone else; the way that breaks in practice is not a stray assignment, it is
-- a shared table -- store a claim's table in db.players once and from then on
-- editing either edits both, invisibly and permanently.
--
-- Returns ok, list of problems.
function guild.integrity()
    local problems = {}
    if not ns.db then return false, { "no db" } end

    local function walk(root, seen, depth)
        if type(root) ~= "table" or depth > 6 then return end
        for k, v in pairs(root) do
            if type(v) == "table" then
                if not seen[v] then
                    seen[v] = true
                    walk(v, seen, depth + 1)
                end
            end
        end
    end

    local mine, theirs = {}, {}
    walk(ns.db.players or {}, mine, 0)
    walk(ns.db.guild or {}, theirs, 0)

    local shared = 0
    for t in pairs(theirs) do
        if mine[t] then shared = shared + 1 end
    end
    if shared > 0 then
        problems[#problems + 1] = shared .. " table(s) reachable from BOTH db.players and db.guild"
    end

    -- Other people's opinions are disposable by design: the per-character backup
    -- mirrors My list only, so a lost guild list costs nothing.
    if TheShtListBackup and TheShtListBackup.guild ~= nil then
        problems[#problems + 1] = "db.guild has leaked into TheShtListBackup"
    end

    -- Shape, so a malformed entry is caught here rather than in the window.
    for guid, e in pairs(ns.db.guild or {}) do
        if type(guid) ~= "string" then
            problems[#problems + 1] = "non-string guid key in db.guild"
        elseif type(e) ~= "table" or type(e.claims) ~= "table" then
            problems[#problems + 1] = "malformed guild entry " .. tostring(guid)
        else
            for sender, claim in pairs(e.claims) do
                if type(sender) ~= "string" then
                    problems[#problems + 1] = "non-string sender key under " .. tostring(guid)
                elseif type(claim) ~= "table" or type(claim.at) ~= "number" then
                    problems[#problems + 1] = "claim from " .. tostring(sender) .. " has no timestamp"
                elseif type(claim.tags) ~= "table" then
                    problems[#problems + 1] = "claim from " .. tostring(sender) .. " has no tags table"
                end
            end
        end
    end

    return #problems == 0, problems
end

-- ---------------------------------------------------------------- login

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function()
    store()
    local claims, players = guild.expire()
    if claims > 0 and ns.say then
        ns.say(("dropped %d guild claim%s older than %s (%d player%s).")
            :format(claims, claims == 1 and "" or "s", guild.ttlLabel(),
                    players, players == 1 and "" or "s"))
    end

    -- Cheap, and the failure it looks for is silent and permanent: if the two
    -- stores ever shared a table, My list would be getting edited by other
    -- people's claims and nothing would look wrong until much later.
    local ok, problems = guild.integrity()
    if not ok and ns.say then
        ns.say(ns.color(ns.RED, "guild list integrity problem - please report:"))
        for _, msg in ipairs(problems) do ns.say("  " .. msg) end
    end
end)

-- ---------------------------------------------------------------- debug

-- Step 3 has no way to receive a claim -- nothing is listening yet -- so without
-- this the Guild tab and the expiry logic would be untestable, which is the same
-- as untested. Seeded claims are deliberately obvious: fake GUIDs, and senders
-- named so nobody mistakes them for real guild mates.
-- The guids are explicit, and two rows deliberately SHARE one: a player carrying
-- claims from two different senders is the case the Guild tab's one-row-per-claim
-- layout and the tooltip's "every claim about this player" list both exist for.
-- Giving every row its own guid, which the first version of this did, would have
-- made the test pass without ever exercising that path.
local SEED = {
    { guid = "Player-9999-SEED0001", name = "Bobbo Deadhammer", class = "ROGUE",
      sender = "[seed] Jaxyl Nightreaver",
      tags = { "ninja", "quitter" },   where = "The Deadmines",              ageDays = 0 },
    { guid = "Player-9999-SEED0002", name = "Grimwald Oakfist", class = "WARRIOR",
      sender = "[seed] Hexx Xx",
      tags = { "pulls" },              where = "Blackrock Depths",           ageDays = 65 },
    { guid = "Player-9999-SEED0002", name = "Grimwald Oakfist", class = "WARRIOR",
      sender = "[seed] Mirela Sunweaver",
      tags = { "nolisten", "baddps" }, where = "Blackrock Depths",           ageDays = 150 },
    { guid = "Player-9999-SEED0003", name = "Sallow Thinreed",  class = "PRIEST",
      sender = "[seed] Jaxyl Nightreaver",
      tags = { "goodheal", "fun" },    where = "The Temple of Atal'Hakkar",  ageDays = 12 },
    { guid = "Player-9999-SEED0004", name = "Oldgrudge Mcfaded", class = "MAGE",
      sender = "[seed] Jaxyl Nightreaver",
      tags = { "afk" },                where = "Zul'Farrak",                 ageDays = 220 },

    -- A disputed pair. Detection matches a subject's `name` against the other
    -- claim's SENDER key, so both of these carry the "[seed]" prefix on both
    -- sides -- the convention has to hold in the name field too, or the pair
    -- would not pair up.
    { guid = "Player-9999-SEED0005", name = "[seed] Dorn Blackkettle", class = "PALADIN",
      sender = "[seed] Vessa Quickstep",
      tags = { "ninja" },              where = "Scholomance",                ageDays = 4 },
    { guid = "Player-9999-SEED0006", name = "[seed] Vessa Quickstep", class = "ROGUE",
      sender = "[seed] Dorn Blackkettle",
      tags = { "ninja", "asshole" },   where = "Scholomance",                ageDays = 4 },
}

function guild.seed()
    local g = store()
    if not g then return 0 end
    local now = time()
    local n = 0
    for _, s in ipairs(SEED) do
        local guid = s.guid
        local tags = {}
        for _, id in ipairs(s.tags) do tags[id] = true end
        guild.addClaim(guid, { name = s.name, class = s.class }, s.sender,
            { tags = tags, where = s.where, runAt = now - s.ageDays * DAY, src = "alert" })
        -- addClaim stamps `at` with the real clock, which is correct for real
        -- traffic; backdate it here so expiry has something to actually expire.
        g[guid].claims[s.sender].at = now - s.ageDays * DAY
        n = n + 1
    end
    return n
end

-- check is the integrity walk and reads only. seed fabricates claims, clear and
-- expire destroy them, ttl changes a real setting that Settings already exposes.
local SAFE = { [""] = true, check = true }

function guild.debug(arg)
    local say = ns.say or print
    local what = (arg or ""):lower():match("^(%S*)") or ""
    if not (ns.debugGate and ns.debugGate("guild", what, SAFE)) then return end

    if what == "seed" then
        local n = guild.seed()
        local p, c = guild.count()
        say(("seeded %d claims -> %d players, %d claims held (expect 6 players / 7 claims: Grimwald carries two)."):format(n, p, c))
        say(("disputed: %d (expect 2 - Dorn and Vessa flagged each other over the same Scholomance run)"):format(guild.countDisputed()))
        say(("TTL is %s, so /tsl debug guild expire should drop exactly the 220-day one, leaving 5 players / 6 claims."):format(guild.ttlLabel()))
    elseif what == "expire" then
        local claims, players = guild.expire()
        local p, c = guild.count()
        say(("expired %d claim(s) and %d player(s) at TTL %s -> %d players, %d claims left")
            :format(claims, players, guild.ttlLabel(), p, c))
    elseif what == "clear" then
        guild.wipe()
        say("guild list wiped")
    elseif what == "ttl" then
        local days = tonumber((arg or ""):match("%s(%d+)"))
        if days then
            local ok, claims = guild.setTTL(days)
            if ok then say(("TTL now %s; dropped %d claim(s) immediately"):format(guild.ttlLabel(), claims or 0))
            else
                local opts = {}
                for _, p in ipairs(TTL_PRESETS) do opts[#opts + 1] = p.days .. " (" .. p.label .. ")" end
                say("TTL presets: " .. table.concat(opts, ", "))
            end
        else
            say("TTL is " .. guild.ttlLabel() .. " (" .. guild.ttlDays() .. " days)")
        end
    elseif what == "check" then
        local ok, problems = guild.integrity()
        if ok then
            local p, c = guild.count()
            say(("integrity OK -- %d players, %d claims, no table shared with My list"):format(p, c))
        else
            for _, msg in ipairs(problems) do say("|cffff5555" .. msg .. "|r") end
        end
    else
        local p, c = guild.count()
        say(("guild: %d players, %d claims (%d disputed), TTL %s")
            :format(p, c, guild.countDisputed(), guild.ttlLabel()))
        say("/tsl debug guild [seed | expire | clear | ttl <days> | check]")
    end
end
