-- The Sh*t List -- guild transport. DESIGN.md step 2: the wire, and nothing above it.
--
-- WHAT THIS DOES NOT DO, deliberately: it never sends anything on its own. There
-- is no event that triggers a send in this file. The only way a byte leaves this
-- client is `/tsl debug comm ping`, typed by hand. Storage (`db.guild`), the
-- features, and the opt-in settings are steps 3-7; wiring any of them in early
-- would mean an addon that broadcasts player judgments before the user has agreed
-- to share anything, which Invariant-adjacent or not is indefensible.
--
-- It listens, because the prefix has to be registered before CHAT_MSG_ADDON will
-- fire at all and there is no way to test receive without it. Received messages
-- are decoded, counted and logged to a ring buffer for `/tsl debug comm log`.
-- Nothing is stored and nothing is shown unless you ask for it.
--
-- Everything here is shaped by what the pre-flight measured on interface 16001
-- (see DESIGN.md, Transport):
--
--   * The legacy SendAddonMessage/RegisterAddonMessagePrefix globals are nil.
--     C_ChatInfo only, no fallback branch.
--   * RegisterAddonMessagePrefix returns a status code from its own set, where 0
--     is the only success. It is NOT the send enum: a 17-character prefix returns
--     2, which is "InvalidMessage" in the send enum and plainly is not that.
--   * Every send returns one Enum.SendAddonMessageResult code, and it is an EXACT
--     delivery predictor -- a burst of 20 gave 10 Success and 10
--     AddonMessageThrottle, 10 arrived, none unaccounted for. So a send is
--     verifiable: onDone(true) means it really went.
--   * EXCEPT for length. An oversize payload returns Success and is silently
--     truncated to 255 bytes. That is the one thing the client lies about, so the
--     length check here is load-bearing and the sentinel below exists.
--   * We hear our own guild messages back (~390ms). Handy for development, and
--     something every handler must account for.

local ADDON, ns = ...

local PREFIX    = "TSL"
local PROTOCOL  = 1
local MAX_BYTES = 255     -- measured ceiling. Over this is truncated, not refused.
local SENTINEL  = "!"
local CHANNEL   = "GUILD"
local RETRY_AFTER = 0.5
local LOG_MAX   = 30

-- A circuit breaker, not a throttle. Nothing in the design sends more than a
-- couple of messages at a time (ALERT_CAP is 10 a day), so hitting this means a
-- bug has started looping -- and the blast radius of that bug is every guild
-- member's chat. Refusing loudly beats spamming 156 people.
local SEND_BUDGET, SEND_WINDOW = 20, 60

local comm = {}
ns.comm = comm

-- ---------------------------------------------------------------- wire grammar

-- Field count AFTER kind and version. Checked on receipt so a truncated message
-- that happens to end in the sentinel byte still fails on shape.
local SHAPE = {
    A = 5,  -- guid name tagids where runAt   alert
    X = 1,  -- guid                           retract my claim
    Q = 2,  -- guid nonce                     ask the guild
    R = 4,  -- guid nonce tagids lastSeen     reply to an ask
    P = 1,  -- nonce                          debug ping, NOT in DESIGN.md
}

-- Kinds a future version may add are ignored rather than errored, which is the
-- whole reason the version is field two. Same for a protocol we do not know.
local function split(s, sep)
    local out, i = {}, 1
    while true do
        local j = s:find(sep, i, true)
        if not j then out[#out + 1] = s:sub(i) return out end
        out[#out + 1] = s:sub(i, j - 1)
        i = j + 1
    end
end

local function encode(kind, fields)
    local n = SHAPE[kind]
    if not n then return nil, "unknown kind " .. tostring(kind) end
    local parts = { kind, PROTOCOL }
    for i = 1, n do
        local v = (fields or {})[i]
        v = (v == nil) and "" or tostring(v)
        -- No field may carry a delimiter or the sentinel. No WoW name, zone name,
        -- GUID or tag id can, so this only ever fires on a programming mistake --
        -- but it fires before the bytes leave, which is the point.
        if v:find("|", 1, true) then return nil, "field " .. i .. " contains '|'" end
        if v:find(SENTINEL, 1, true) then return nil, "field " .. i .. " contains '" .. SENTINEL .. "'" end
        parts[#parts + 1] = v
    end
    local body = table.concat(parts, "|") .. SENTINEL
    -- The client would accept this and truncate it. We will not.
    if #body > MAX_BYTES then
        return nil, ("%d bytes, max %d"):format(#body, MAX_BYTES)
    end
    return body
end

-- Returns kind, fields on success; nil, reason otherwise. "Reason" covers both
-- corruption and messages that are simply not for us, because the caller treats
-- them identically: ignore.
local function decode(body)
    if type(body) ~= "string" then return nil, "not a string" end
    if #body == 0 then return nil, "empty" end
    if #body > MAX_BYTES then return nil, "longer than the wire allows" end
    if body:sub(-1) ~= SENTINEL then return nil, "no sentinel, so it was truncated" end

    local parts = split(body:sub(1, -2), "|")
    local kind, ver = parts[1], tonumber(parts[2])
    if not kind or kind == "" then return nil, "no kind" end
    if not ver then return nil, "no protocol version" end
    if ver ~= PROTOCOL then return nil, "protocol " .. ver .. ", we speak " .. PROTOCOL end

    local n = SHAPE[kind]
    if not n then return nil, "unknown kind " .. kind end
    if #parts - 2 ~= n then
        return nil, ("%d fields, expected %d"):format(#parts - 2, n)
    end

    local fields = {}
    for i = 3, #parts do fields[i - 2] = parts[i] end
    return kind, fields
end

comm.encode, comm.decode, comm.MAX_BYTES, comm.SENTINEL = encode, decode, MAX_BYTES, SENTINEL

-- ---------------------------------------------------------------- result codes

local R = Enum and Enum.SendAddonMessageResult or {
    Success = 0, InvalidPrefix = 1, InvalidMessage = 2, AddonMessageThrottle = 3,
    InvalidChatType = 4, NotInGroup = 5, TargetRequired = 6, InvalidChannel = 7,
    ChannelThrottle = 8, GeneralError = 9, NotInGuild = 10,
    AddOnMessageLockdown = 11, TargetOffline = 12,
}

-- Only the throttles get a second attempt. Everything else is either permanent
-- (NotInGuild, InvalidPrefix, InvalidMessage) or not understood well enough to
-- retry safely -- AddOnMessageLockdown in particular: we have not measured what
-- triggers it on this client, and a retry loop against an unknown state is worse
-- than a dropped message. It is logged loudly instead, so we find out.
local RETRYABLE = { [R.AddonMessageThrottle] = true, [R.ChannelThrottle] = true }

local CODE_NAME = {}
for name, code in pairs(R) do CODE_NAME[code] = name end
local function codeName(c)
    return CODE_NAME[c] or ("unnamed:" .. tostring(c))
end
comm.codeName = codeName

-- ---------------------------------------------------------------- state

local registered, registerCode = false, nil
local handlers = {}
local log, logN = {}, 0
local stats = { sent = 0, delivered = 0, refused = 0, failed = 0, received = 0, ignored = 0 }
local sendTimes = {}

local function plain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

local function say(...)
    if ns.say then ns.say(...) else print("TSL:", ...) end
end

local function note(fmt, ...)
    local line = select("#", ...) > 0 and fmt:format(...) or fmt
    logN = logN + 1
    log[(logN - 1) % LOG_MAX + 1] = ("[%s] %s"):format(date("%H:%M:%S"), line)
    return line
end

-- Our own name as it arrives in the sender field: first name, the surname
-- separator, surname. Measured as "Hexx Xx", with no -Realm on a guild channel.
local function myName()
    local n, s = UnitName("player")
    if not plain(n) or type(n) ~= "string" then return nil end
    local sep = " "
    local c = Constants and Constants.CharacterNameSeparatorConsts
    if c and type(c.CHARACTERNAME_SURNAME_SEPARATOR) == "string" then
        sep = c.CHARACTERNAME_SURNAME_SEPARATOR
    end
    if plain(s) and type(s) == "string" and s ~= "" then return n .. sep .. s end
    return n
end
comm.myName = myName

-- WoW names cannot contain a hyphen, so anything from the first one is a realm
-- suffix. It only appears cross-realm, which a guild channel should never be,
-- but comparing without it costs nothing.
local function baseName(s)
    if type(s) ~= "string" then return nil end
    return (s:gsub("%-.*$", ""))
end

local function isSelf(sender)
    local me = myName()
    if not me or not plain(sender) or type(sender) ~= "string" then return false end
    return baseName(sender):lower() == baseName(me):lower()
end

-- ---------------------------------------------------------------- registration

local function register()
    if not (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) then
        registered, registerCode = false, "no C_ChatInfo.RegisterAddonMessagePrefix"
        note("cannot register: %s", registerCode)
        return false
    end
    local ok, code = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
    if not ok then
        registered, registerCode = false, tostring(code)
        note("register errored: %s", registerCode)
        return false
    end
    -- Registration's return is its OWN code set, where only 0 means success. A
    -- truthiness test would pass here even on a rejection, because every failure
    -- code is also truthy in Lua.
    registerCode = code
    registered = (code == 0)
    if not registered then
        note("register refused prefix %q with code %s", PREFIX, tostring(code))
    end
    return registered
end

function comm.isReady()
    return registered
end

-- ---------------------------------------------------------------- sending

local function budgetOk()
    local now = GetTime and GetTime() or 0
    local keep = {}
    for _, t in ipairs(sendTimes) do
        if now - t < SEND_WINDOW then keep[#keep + 1] = t end
    end
    sendTimes = keep
    return #sendTimes < SEND_BUDGET
end

local function transmit(body, attempt, onDone)
    local ok, code = pcall(C_ChatInfo.SendAddonMessage, PREFIX, body, CHANNEL)

    if not ok then
        stats.failed = stats.failed + 1
        note("send errored: %s", tostring(code))
        if onDone then onDone(false, nil, tostring(code)) end
        return
    end

    -- No return value at all would mean we cannot verify delivery. The pre-flight
    -- says this client always returns one; if that ever changes, treat it as sent
    -- but say so, rather than silently assuming either way.
    if code == nil then
        stats.sent = stats.sent + 1
        note("sent %d bytes, client returned nothing -- delivery unverifiable", #body)
        if onDone then onDone(true, nil, "no result code") end
        return
    end

    if code == R.Success then
        stats.sent = stats.sent + 1
        stats.delivered = stats.delivered + 1
        note("sent %d bytes, Success%s", #body, attempt > 1 and " (on retry)" or "")
        if onDone then onDone(true, code) end
        return
    end

    if RETRYABLE[code] and attempt == 1 and C_Timer and C_Timer.After then
        note("send returned %s, retrying once in %.1fs", codeName(code), RETRY_AFTER)
        C_Timer.After(RETRY_AFTER, function() transmit(body, 2, onDone) end)
        return
    end

    stats.failed = stats.failed + 1
    if code == R.AddOnMessageLockdown then
        note("send returned AddOnMessageLockdown -- NOT retried, we have not measured what causes it. Worth investigating if you see this.")
    else
        note("send failed: %s%s", codeName(code), attempt > 1 and " (after a retry)" or "")
    end
    if onDone then onDone(false, code) end
end

-- comm.send(kind, fields, onDone, opts) -> accepted, reason
--
-- "accepted" only means it passed our own checks and was handed to the client.
-- onDone(true, code) is the real confirmation that it went, which is what makes
-- "did my retraction reach the guild?" answerable.
--
-- opts.bypassOptIn: for the debug ping only, which has to work before anyone has
-- opted into anything in order to test the transport at all.
function comm.send(kind, fields, onDone, opts)
    -- A deliberate layering violation: transport asking a policy question. One
    -- choke point is worth more than clean layers here, because the failure it
    -- prevents is broadcasting someone's private judgments to a guild that never
    -- agreed to any of it. A future feature that forgets to check consent cannot
    -- get past this line.
    if not (opts and opts.bypassOptIn) then
        if not ns.sharing then
            stats.refused = stats.refused + 1
            return false, note("refused: sharing policy module didn't load")
        end
        local ok, why = ns.sharing.canSend()
        if not ok then
            stats.refused = stats.refused + 1
            return false, note("refused: %s", tostring(why))
        end
    end

    if not registered then
        stats.refused = stats.refused + 1
        return false, note("refused: prefix not registered (code %s)", tostring(registerCode))
    end
    if not (IsInGuild and IsInGuild()) then
        stats.refused = stats.refused + 1
        return false, note("refused: not in a guild")
    end
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then
        stats.refused = stats.refused + 1
        return false, note("refused: no C_ChatInfo.SendAddonMessage")
    end

    local body, err = encode(kind, fields)
    if not body then
        stats.refused = stats.refused + 1
        return false, note("refused %s: %s", tostring(kind), err)
    end

    if not budgetOk() then
        stats.refused = stats.refused + 1
        return false, note("refused: %d sends in the last %ds, something is looping", SEND_BUDGET, SEND_WINDOW)
    end
    sendTimes[#sendTimes + 1] = GetTime and GetTime() or 0

    transmit(body, 1, onDone)
    return true
end

-- ---------------------------------------------------------------- receiving

-- comm.on(kind, fn): fn(fields, sender, fromSelf). Steps 4 and 5 plug in here.
-- fromSelf is always passed because we DO hear ourselves, and a handler that
-- forgets will act on its own claims.
function comm.on(kind, fn)
    handlers[kind] = fn
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        register()
        return
    end

    local prefix, body, channel, sender = ...
    if not plain(prefix) or prefix ~= PREFIX then return end

    stats.received = stats.received + 1
    local kind, fields = decode(body)
    if not kind then
        stats.ignored = stats.ignored + 1
        note("ignored from %s: %s", tostring(plain(sender) and sender or "?"), tostring(fields))
        return
    end

    local fromSelf = isSelf(sender)
    note("recv %s from %s%s (%d bytes)", kind,
        tostring(plain(sender) and sender or "?"), fromSelf and " [self]" or "",
        type(body) == "string" and #body or -1)

    local h = handlers[kind]
    if h then
        local ok, err = pcall(h, fields, plain(sender) and sender or nil, fromSelf)
        if not ok then note("handler for %s errored: %s", kind, tostring(err)) end
    end
end)

-- ---------------------------------------------------------------- self test

-- Most of this protocol can be proven without putting a byte on the wire, which
-- matters a lot here: the client reports Success for a message it truncated, so
-- the guards are the only thing standing between a bug and a silently corrupted
-- claim. These run locally.
local function selftest()
    local pass, fail = 0, 0
    local function check(what, cond, detail)
        if cond then pass = pass + 1
        else
            fail = fail + 1
            say(("|cffff5555FAIL|r %s%s"):format(what, detail and (" - " .. detail) or ""))
        end
    end

    -- round trip, every kind in the grammar
    for kind, n in pairs(SHAPE) do
        local fields = {}
        for i = 1, n do fields[i] = "f" .. i end
        local body, err = encode(kind, fields)
        check("encode " .. kind, body ~= nil, err)
        if body then
            check("sentinel on " .. kind, body:sub(-1) == SENTINEL)
            local k2, f2 = decode(body)
            check("decode " .. kind, k2 == kind, tostring(f2))
            if k2 then
                local same = #f2 == n
                for i = 1, n do if f2[i] ~= fields[i] then same = false end end
                check("round trip " .. kind, same)
            end
        end
    end

    -- empty fields must survive, because a player with no tags sends an empty one
    local body = encode("R", { "Player-1-1", "n1", "", "0" })
    check("encode with an empty field", body ~= nil)
    if body then
        local k, f = decode(body)
        check("empty field survives", k == "R" and f[3] == "", f and tostring(f[3]))
    end

    -- truncation: the case the client will not tell us about
    local full = encode("A", { "Player-6921-0051A7CF", "Adven Turer", "ninja,afk", "Blackrock Depths", "1764512345" })
    check("alert encodes", full ~= nil)
    if full then
        check("alert is within budget", #full <= MAX_BYTES, tostring(#full) .. " bytes")
        for cut = 1, 12 do
            local k, why = decode(full:sub(1, #full - cut))
            check("truncation by " .. cut .. " rejected", k == nil, "decoded anyway")
        end
        -- the nasty one: losing exactly the last field would still field-count wrong,
        -- but losing part of runAt is what the sentinel is actually for
        local chopped = full:gsub("1764512345" .. SENTINEL .. "$", "17645")
        check("partial timestamp rejected", decode(chopped) == nil)
    end

    -- oversize must be refused by us, since it would be accepted and mangled
    local big = string.rep("x", MAX_BYTES)
    local body2, err2 = encode("X", { big })
    check("oversize refused before sending", body2 == nil, "encoded " .. tostring(body2 and #body2) .. " bytes")

    -- delimiters in a field
    check("pipe in a field refused", encode("X", { "a|b" }) == nil)
    check("sentinel in a field refused", encode("X", { "a" .. SENTINEL .. "b" }) == nil)

    -- forward compatibility: both must be ignored, not errored
    check("unknown kind ignored", decode("Z|1|whatever" .. SENTINEL) == nil)
    check("future protocol ignored", decode("X|99|Player-1-1" .. SENTINEL) == nil)

    -- shape
    check("too few fields rejected", decode("A|1|g|n" .. SENTINEL) == nil)
    check("too many fields rejected", decode("X|1|g|extra" .. SENTINEL) == nil)
    check("garbage rejected", decode("") == nil and decode("!") == nil and decode("|||" .. SENTINEL) == nil)

    say(("selftest: %d passed, %s"):format(pass,
        fail == 0 and "|cff55ff550 failed|r" or ("|cffff5555" .. fail .. " FAILED|r")))
    return fail == 0
end

-- ---------------------------------------------------------------- debug command

local function status()
    say("comm: prefix " .. PREFIX .. ", protocol " .. PROTOCOL .. ", max " .. MAX_BYTES .. " bytes")
    say(("  registered=%s (code %s)  inGuild=%s  me=%s")
        :format(tostring(registered), tostring(registerCode),
                tostring(IsInGuild and IsInGuild() or false), tostring(myName())))
    if C_ChatInfo and C_ChatInfo.IsAddonMessagePrefixRegistered then
        local ok, v = pcall(C_ChatInfo.IsAddonMessagePrefixRegistered, PREFIX)
        say("  IsAddonMessagePrefixRegistered=" .. tostring(ok and v))
    end
    say(("  sent=%d delivered=%d failed=%d refused=%d | received=%d ignored=%d")
        :format(stats.sent, stats.delivered, stats.failed, stats.refused,
                stats.received, stats.ignored))
    local n = 0
    for _ in pairs(handlers) do n = n + 1 end
    say("  handlers registered: " .. n .. " (none expected until step 4)")
end

-- Called with everything after "/tsl debug comm".
-- ping and gated put a real message on the guild channel; the rest only read or
-- exercise encode(), so they ship.
local SAFE = { [""] = true, selftest = true, log = true, oversize = true }

function comm.debug(arg)
    local what = strtrim(arg or ""):lower():match("^(%S*)") or ""
    if not (ns.debugGate and ns.debugGate("comm", what, SAFE)) then return end
    if what == "" then
        status()
    elseif what == "selftest" then
        selftest()
    elseif what == "log" then
        if logN == 0 then say("comm log is empty") return end
        local first = logN > LOG_MAX and (logN - LOG_MAX) or 0
        for i = first + 1, logN do
            say("  " .. tostring(log[(i - 1) % LOG_MAX + 1]))
        end
    elseif what == "ping" then
        -- The only thing in this file that sends. P is a debug kind: a future
        -- version that does not know it will ignore it rather than break.
        local nonce = tostring(math.random(100000, 999999))
        local ok, why = comm.send("P", { nonce }, function(sent, code, extra)
            say(("ping %s: %s%s"):format(sent and "accepted by the server" or "did NOT go",
                tostring(code and codeName(code) or extra or "?"),
                sent and " -- watch for it coming back" or ""))
        end, { bypassOptIn = true })
        if ok then say("ping " .. nonce .. " handed to the client")
        else say("ping refused: " .. tostring(why)) end
    elseif what == "gated" then
        -- Tests the consent choke point itself, which nothing else reaches.
        -- ask.start checks the opt-in and shows the dialog BEFORE it ever calls
        -- send, so going through the features only ever exercises their own
        -- guard. This calls send the way a feature does -- no bypassOptIn -- so
        -- the refusal inside comm.send is the only thing that can stop it.
        local nonce = tostring(math.random(100000, 999999))
        local on = ns.sharing and ns.sharing.enabled()
        say(("guild sharing is %s - a feature-grade send should %s")
            :format(on and "ON" or "OFF", on and "go out" or "be REFUSED"))
        local ok, why = comm.send("P", { nonce }, function(sent, code)
            say("  result: " .. (sent and "sent" or "not sent") .. " " .. tostring(code and codeName(code) or ""))
        end)
        if ok then say(ns.color(on and ns.GREEN or ns.RED, "  accepted by comm.send" .. (on and "" or " -- THE GATE FAILED")))
        else say(ns.color(on and ns.RED or ns.GREEN, "  refused: " .. tostring(why))) end

    elseif what == "oversize" then
        -- Proves the guard, not the client. The client would take this and truncate.
        local body, err = encode("X", { string.rep("x", MAX_BYTES) })
        if body then say("|cffff5555BUG: oversize was encoded (" .. #body .. " bytes)|r")
        else say("oversize correctly refused: " .. tostring(err)) end
    else
        say("/tsl debug comm [ping | gated | selftest | log | oversize]")
    end
end

-- A handler for the debug ping, so the round trip is visible end to end rather
-- than only in the log.
comm.on("P", function(fields, sender, fromSelf)
    say(("ping %s came back from %s%s"):format(tostring(fields[1]), tostring(sender),
        fromSelf and " (that's us -- self-echo, as expected)" or ""))
end)
