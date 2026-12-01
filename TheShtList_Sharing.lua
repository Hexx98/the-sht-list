-- The Sh*t List -- consent and policy for guild sharing. DESIGN.md step 7.
--
-- Everything that decides WHETHER the addon may talk to your guild lives here.
-- Storage is TheShtList_Guild.lua, the wire is TheShtList_Comm.lua, the features
-- are TheShtList_Ask.lua and (step 5) alerts. None of them decide policy.
--
-- THE MASTER SWITCH IS NOT IN DESIGN.md, and adding it is the one place this
-- implementation goes beyond the document. The document gives per-feature
-- defaults and then one sequencing rule: recvAlerts "defaults true because
-- receiving costs the user nothing, but it is only reachable once sharing has
-- been opted into -- nobody is a silent recipient of a feature they never
-- enabled." That rule cannot be expressed by defaults alone. "Off until you say
-- yes once" needs somewhere to record that you said yes, so `shareOptIn` exists.
-- Without it, recvAlerts = true would mean a fresh install quietly accumulating
-- other people's judgments about players, which is exactly what the rule forbids.
--
-- The opt-in text below is the actual deliverable of this step. It states what
-- leaves the machine, what cannot leave it, and the limit the design is careful
-- about: expiry is the receiver's setting on the receiver's computer in an addon
-- they can edit, so it is a courtesy and not a guarantee. A consent dialog that
-- omits that would be collecting consent for something it had misdescribed.

local ADDON, ns = ...

local sharing = {}
ns.sharing = sharing

-- Keys this module owns. guildTTL and answerAsks are declared in TheShtList.lua's
-- DEFAULTS because earlier steps needed them; the rest are set up here.
local function settings()
    if not (ns.db and ns.db.settings) then return nil end
    local s = ns.db.settings
    if s.shareOptIn == nil then s.shareOptIn = false end
    if s.shareAlerts == nil then s.shareAlerts = false end
    if s.recvAlerts == nil then s.recvAlerts = true end
    -- Built here rather than in DEFAULTS on purpose: the DEFAULTS loop assigns
    -- the default VALUE, so a table there would be shared by reference with
    -- saved settings -- the same aliasing trap the guild store avoids.
    if type(s.muted) ~= "table" then s.muted = {} end
    return s
end
sharing.settings = settings

local function say(...)
    if ns.say then ns.say(...) else print("TSL:", ...) end
end

-- Every function here that changes policy refreshes the UI itself, rather than
-- leaving it to whatever clicked. The opt-in goes through a StaticPopup, which
-- returns immediately and resolves whenever the user answers -- so a refresh
-- written next to the click runs BEFORE the answer and the panel still reads
-- "off" while chat says it is on. Putting it on the state change instead covers
-- the dialog, the slash commands and anything added later for free.
local function refreshUI()
    if ns.refresh then ns.refresh() end
end

-- ---------------------------------------------------------------- predicates

function sharing.enabled()
    local s = settings()
    return (s and s.shareOptIn) and true or false
end

-- Can anything go out at all right now. Checked at the single choke point in
-- comm.send, so a feature that forgets to ask cannot get past it.
function sharing.canSend()
    if not sharing.enabled() then return false, "guild sharing is off" end
    if not (IsInGuild and IsInGuild()) then return false, "you're not in a guild" end
    if not (ns.comm and ns.comm.isReady()) then return false, "the addon channel isn't registered" end
    return true
end

-- Alerts others send (step 5). Receiving is opt-in-gated too, not because it
-- costs the user anything, but because silently keeping other people's
-- judgments is itself a thing to agree to.
function sharing.canReceive()
    local s = settings()
    return sharing.enabled() and s and s.recvAlerts and true or false
end

function sharing.canAnswer()
    local s = settings()
    return sharing.enabled() and s and s.answerAsks and true or false
end

function sharing.canAlert()
    local s = settings()
    return sharing.enabled() and s and s.shareAlerts and true or false
end

-- ---------------------------------------------------------------- mute

-- Per-sender, and it applies to everything they send: an ask reply from someone
-- you muted is as unwanted as an alert from them.
function sharing.isMuted(sender)
    local s = settings()
    if not s or type(sender) ~= "string" then return false end
    return s.muted[sender] and true or false
end

function sharing.mute(sender)
    local s = settings()
    if not s or type(sender) ~= "string" or sender == "" then return false end
    s.muted[sender] = true
    refreshUI()
    return true
end

function sharing.unmute(sender)
    local s = settings()
    if not s then return false end
    if not s.muted[sender] then return false end
    s.muted[sender] = nil
    refreshUI()
    return true
end

function sharing.mutedList()
    local s = settings()
    local out = {}
    for sender in pairs(s and s.muted or {}) do out[#out + 1] = sender end
    table.sort(out)
    return out
end

-- ---------------------------------------------------------------- opt in / out

StaticPopupDialogs.THESHITLIST_OPTIN = {
    text = "|cffff5555The Sh*t List|r  -  share with your guild?\n\n"
        .. "This lets the addon talk to your guild over the hidden addon channel. "
        .. "Nothing appears in normal chat and nobody can see that you use it.\n\n"
        .. "|cffffd200What can leave your machine|r\n"
        .. "Tag names, and the name of the character you're playing. That's all. "
        .. "Your notes and your thumbs never travel - the messages the addon sends "
        .. "have no room for them.\n\n"
        .. "|cffffd200Only when you choose|r\n"
        .. "\"Ask the guild\" is a button you click, one player at a time. Answering "
        .. "other people's asks starts OFF. Sending alerts after a run starts OFF.\n\n"
        .. "|cffffd200What arrives|r\n"
        .. "Other people's claims, each with their name and a date, in a separate "
        .. "Guild tab. They never touch your own list and never fire your group-join "
        .. "warning. They're held for %s, then dropped.\n\n"
        .. "|cffff5555The honest limit|r\n"
        .. "You can retract a claim and it disappears from everyone online. You "
        .. "cannot control how long it survives on someone else's computer after "
        .. "that - the expiry is their setting, in an addon they can edit. Expiry is "
        .. "a courtesy, not a guarantee. What you send, you've sent.\n\n"
        .. "You can turn all of this off again in /tsl, Settings.",
    button1 = "Turn on sharing",
    button2 = CANCEL or "Not now",
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    OnAccept = function(self, data)
        sharing.optIn()
        if type(data) == "function" then data() end
    end,
}

function sharing.promptOptIn(onAccepted)
    local s = settings()
    if not s then return end
    if s.shareOptIn then
        if onAccepted then onAccepted() end
        return
    end
    local ttl = ns.guild and ns.guild.ttlLabel and ns.guild.ttlLabel() or "6 months"
    StaticPopup_Show("THESHITLIST_OPTIN", ttl, nil, onAccepted)
end

function sharing.optIn()
    local s = settings()
    if not s then return false end
    s.shareOptIn = true
    say(ns.color(ns.GREEN, "guild sharing is on."))
    say(ns.color(ns.GREY, "answering asks is " .. (s.answerAsks and "on" or "off")
        .. ", sending alerts is " .. (s.shareAlerts and "on" or "off")
        .. ", receiving alerts is " .. (s.recvAlerts and "on" or "off")
        .. ". Change them in /tsl, Settings."))
    refreshUI()
    return true
end

-- Turning it off stops everything immediately, but it deliberately does NOT
-- delete the claims you already hold. They are data you were given and they age
-- out on their own; silently binning them would be a different decision than the
-- one the user made, which was to stop taking part.
function sharing.optOut()
    local s = settings()
    if not s then return false end
    s.shareOptIn = false
    local c = 0
    if ns.guild and ns.guild.count then
        local _, claims = ns.guild.count()
        c = claims or 0
    end
    say("guild sharing is off. Nothing will be sent or accepted.")
    if c > 0 then
        say(ns.color(ns.GREY, "the " .. c .. " claim(s) you already hold are kept and will age out normally - /tsl debug guild clear drops them now."))
    end
    refreshUI()
    return true
end

-- The mute list is set from the alert toast, which is step 5. Without a way to
-- put something in it, the Settings tab's mute rows would ship untested.
-- Every one of these mutates consent or the mute list, and Settings exposes all
-- of it properly. Nothing here belongs in a release.
local SAFE = { [""] = true }

function sharing.debug(arg)
    local what, rest = strtrim(arg or ""):match("^(%S*)%s*(.-)$")
    what = (what or ""):lower()
    if not (ns.debugGate and ns.debugGate("sharing", what, SAFE)) then return end
    local s = settings()
    if not s then return end

    if what == "mute" and rest ~= "" then
        sharing.mute(rest)
        say("muted " .. rest .. " - they should appear in /tsl Settings.")
    elseif what == "unmute" and rest ~= "" then
        say(sharing.unmute(rest) and ("unmuted " .. rest) or (rest .. " wasn't muted"))
    elseif what == "optout" then
        sharing.optOut()
    else
        say(("sharing: optIn=%s answerAsks=%s recvAlerts=%s shareAlerts=%s muted=%d")
            :format(tostring(s.shareOptIn), tostring(s.answerAsks), tostring(s.recvAlerts),
                    tostring(s.shareAlerts), #sharing.mutedList()))
        local ok, why = sharing.canSend()
        say("  canSend=" .. tostring(ok) .. (ok and "" or (" (" .. tostring(why) .. ")"))
            .. "  canAnswer=" .. tostring(sharing.canAnswer()))
        say("/tsl debug sharing [mute <name> | unmute <name> | optout]")
    end
end

function sharing.toggle(key)
    local s = settings()
    if not s then return nil end
    if key ~= "answerAsks" and key ~= "shareAlerts" and key ~= "recvAlerts" then return nil end
    if not s.shareOptIn then
        -- Flipping a sub-setting is a reasonable moment to ask the question the
        -- master switch exists for, rather than silently storing a preference
        -- that cannot take effect.
        sharing.promptOptIn(function() s[key] = not s[key]; refreshUI() end)
        return nil
    end
    s[key] = not s[key]
    refreshUI()
    return s[key]
end
