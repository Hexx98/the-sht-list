-- The Shit List - list window (/tsl). Browse, filter, search and edit everyone you've rated.
-- Built from plain frames + BackdropTemplate only: several stock Blizzard templates are
-- missing on the WoW Forever beta, so nothing here depends on them (the close button tries
-- UIPanelCloseButton and falls back to a plain "X").

local ADDON, ns = ...

local ROWS, ROW_H, WIDTH = 12, 36, 580
local win
local rows = {}
local offset = 0
local filter = nil       -- nil = all, or "bad" / "good" / "mixed" / "note"
local search = ""
local sortMode = "name"  -- "name" / "seen" / "rated" / "worst" / "best"
local view = "mine"      -- "mine" = db.players, "guild" = db.guild. Never both.
local results = {}

-- "worst" comes before "best" in the cycle: this is a list of people you'd rather not
-- group with again, so the bad end is the one you reach for.
local SORT_LABEL = {
    name  = "Sort: Name",
    seen  = "Sort: Last grouped",
    rated = "Sort: Recently rated",
    worst = "Sort: Worst first",
    best  = "Sort: Best first",
}
local SORT_NEXT = { name = "seen", seen = "rated", rated = "worst", worst = "best", best = "name" }

local BACKDROP = {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local function stripColors(s)
    return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- ------------------------------------------------------------------ data
local function matches(e)
    if search == "" then return true end
    -- displayName first, so searching a full name ("Adven Turer") matches even though
    -- the two halves are stored in separate fields.
    local hay = { ns.displayName(e), (e.name or ""), (e.realm or ""), (e.note or ""), (e.lastSeenWhere or "") }
    for id in pairs(e.tags or {}) do
        local t = ns.TAG_BY_ID[id]
        if t then hay[#hay + 1] = t.text end
    end
    for _, h in ipairs(hay) do
        if h:lower():find(search, 1, true) then return true end
    end
    return false
end

local function collect()
    wipe(results)
    for guid, e in pairs(ns.players or {}) do
        if ns.isActive(e) and (not filter or ns.verdict(e) == filter) and matches(e) then
            results[#results + 1] = { guid = guid, e = e }
        end
    end
    table.sort(results, function(a, b)
        if sortMode == "seen" and (a.e.lastSeen or 0) ~= (b.e.lastSeen or 0) then
            return (a.e.lastSeen or 0) > (b.e.lastSeen or 0)
        elseif sortMode == "rated" and (a.e.updated or 0) ~= (b.e.updated or 0) then
            return (a.e.updated or 0) > (b.e.updated or 0)
        elseif sortMode == "worst" or sortMode == "best" then
            -- ns.score is the same good-minus-bad sum verdict() uses, so the order here
            -- always agrees with the colour on the row.
            local sa, sb = ns.score(a.e), ns.score(b.e)
            if sa ~= sb then
                if sortMode == "worst" then return sa < sb end
                return sa > sb
            end
        end
        -- Name is the tiebreak in every mode. displayName, not e.name, so two characters
        -- who share a first name fall through to their last name rather than landing in
        -- whatever order table.sort happened to leave them in.
        return ns.displayName(a.e):lower() < ns.displayName(b.e):lower()
    end)
end

-- Guild view collects one row per CLAIM, not per player. Attribution is part of
-- a claim, and the design explicitly refuses to show "4 guildies flagged him" as
-- an aggregate score -- so two claims about one player are two rows, each with a
-- name on it. ns.guild.allClaims() already returns them newest first, which is
-- the only ordering this view offers; the Mine sort modes do not apply.
local function matchesClaim(c)
    if search == "" then return true end
    local hay = { c.entry.name or "", c.sender or "", c.claim.where or "" }
    for id in pairs(c.claim.tags or {}) do
        local t = ns.TAG_BY_ID[id]
        if t then hay[#hay + 1] = t.text end
    end
    for _, h in ipairs(hay) do
        if h:lower():find(search, 1, true) then return true end
    end
    return false
end

local function collectGuild()
    wipe(results)
    if not (ns.guild and ns.guild.allClaims) then return end
    for _, c in ipairs(ns.guild.allClaims()) do
        if matchesClaim(c) then results[#results + 1] = c end
    end
end

local function seenText(e)
    if not e.lastSeen then return ns.color(ns.GREY, "never grouped") end
    return ns.color(ns.GREY, "grouped " .. (e.timesSeen or 1) .. "x, last " .. date("%b %d", e.lastSeen)
        .. (e.lastSeenWhere and (" - " .. e.lastSeenWhere) or ""))
end

-- ------------------------------------------------------------------ widgets
local function plainButton(parent, text, width, height)
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(width, height or 22)
    b:SetBackdrop(BACKDROP)
    b:SetBackdropColor(0.15, 0.15, 0.15, 0.9)
    b:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("CENTER")
    b.text:SetText(text)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetPoint("TOPLEFT", 3, -3)
    hl:SetPoint("BOTTOMRIGHT", -3, 3)
    hl:SetColorTexture(1, 1, 1, 0.12)
    function b:SetSelected(on)
        if on then
            self:SetBackdropColor(0.45, 0.1, 0.1, 0.95)
            self:SetBackdropBorderColor(1, 0.35, 0.35, 1)
        else
            self:SetBackdropColor(0.15, 0.15, 0.15, 0.9)
            self:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
        end
    end
    return b
end

local update, refreshSettings -- forward

-- ------------------------------------------------------------------ settings panel
--
-- All five of DESIGN.md's settings are live now that alerts exist. Four mute
-- rows rather than six: with two more toggles above, six ran into the footer,
-- and the count in the heading says when there are more than are shown.
local MUTE_ROWS = 4

local function settingRow(parent, label, desc, y, width)
    local b = plainButton(parent, label, width or 300, 24)
    b:SetPoint("TOPLEFT", 0, y)
    b.text:ClearAllPoints()
    b.text:SetPoint("LEFT", 8, 0)
    b.text:SetJustifyH("LEFT")
    b.desc = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    b.desc:SetPoint("TOPLEFT", b, "BOTTOMLEFT", 3, -2)
    b.desc:SetWidth(WIDTH - 50)
    b.desc:SetJustifyH("LEFT")
    b.desc:SetText(desc or "")
    return b
end

local function buildSettings()
    local p = CreateFrame("Frame", nil, win)
    p:SetPoint("TOPLEFT", 16, -72)
    p:SetPoint("BOTTOMRIGHT", -16, 40)
    p:Hide()

    p.master = settingRow(p, "", "", 0, 320)
    -- No update() after either of these. The policy functions refresh the UI
    -- themselves, which is what makes the opt-in dialog work: it returns
    -- immediately and resolves whenever the user answers, so a refresh here
    -- would run before the answer and leave the panel contradicting chat.
    p.master:SetScript("OnClick", function()
        if not ns.sharing then return end
        if ns.sharing.enabled() then ns.sharing.optOut() else ns.sharing.promptOptIn() end
    end)

    p.answer = settingRow(p, "", "", -50, 320)
    p.answer:SetScript("OnClick", function()
        if not ns.sharing then return end
        ns.sharing.toggle("answerAsks")
    end)

    p.shareAlerts = settingRow(p, "", "", -100, 320)
    p.shareAlerts:SetScript("OnClick", function()
        if not ns.sharing then return end
        ns.sharing.toggle("shareAlerts")
    end)

    p.recvAlerts = settingRow(p, "", "", -150, 320)
    p.recvAlerts:SetScript("OnClick", function()
        if not ns.sharing then return end
        ns.sharing.toggle("recvAlerts")
    end)

    p.ttl = settingRow(p, "", "", -200, 320)
    p.ttl:SetScript("OnClick", function()
        if not (ns.guild and ns.sharing) then return end
        local presets = ns.guild.TTL_PRESETS
        local cur, nextDays = ns.guild.ttlDays(), presets[1].days
        for i, pr in ipairs(presets) do
            if pr.days == cur then nextDays = presets[(i % #presets) + 1].days; break end
        end
        local ok, dropped = ns.guild.setTTL(nextDays)
        if ok and dropped and dropped > 0 then
            ns.say(("shortening the retention dropped %d claim(s) straight away."):format(dropped))
        end
        update()
    end)

    p.mutedTitle = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    p.mutedTitle:SetPoint("TOPLEFT", 0, -252)
    p.mutedTitle:SetJustifyH("LEFT")

    p.muteButtons = {}
    for i = 1, MUTE_ROWS do
        local b = plainButton(p, "", 300, 20)
        b:SetPoint("TOPLEFT", 8, -270 - (i - 1) * 21)
        b.text:ClearAllPoints()
        b.text:SetPoint("LEFT", 6, 0)
        b.text:SetJustifyH("LEFT")
        b:SetScript("OnClick", function()
            if b.sender and ns.sharing then
                ns.sharing.unmute(b.sender)
                ns.say("unmuted " .. b.sender .. ".")
                update()
            end
        end)
        b:Hide()
        p.muteButtons[i] = b
    end

    p.footer = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    p.footer:SetPoint("BOTTOMLEFT", 0, 4)
    p.footer:SetWidth(WIDTH - 50)
    p.footer:SetJustifyH("LEFT")
    -- Said in the UI, not just in the opt-in dialog, because it is the one thing
    -- about this feature a user could reasonably feel misled about later.
    p.footer:SetText("Retention is your setting, on your computer. Other people choose their own, "
        .. "and nothing stops someone keeping your flags longer - this addon is editable Lua on "
        .. "their machine. Expiry is a courtesy, not a guarantee, and what you send you've sent.")

    win.settingsPanel = p
end

function refreshSettings()
    local p = win and win.settingsPanel
    if not p or not ns.sharing then return end
    local on = ns.sharing.enabled()

    p.master.text:SetText((on and ns.color(ns.GREEN, "[on]") or ns.color(ns.GREY, "[off]"))
        .. "  Guild sharing")
    p.master.desc:SetText(on
        and "Click to turn off. Nothing will be sent or accepted; claims you already hold stay and age out."
        or "Off. Nothing leaves this machine and nothing is accepted. Click to see what turning it on means.")
    p.master:SetSelected(on)

    local answering = ns.sharing.canAnswer()
    p.answer.text:SetText((answering and ns.color(ns.GREEN, "[on]") or ns.color(ns.GREY, "[off]"))
        .. "  Answer other people's asks")
    p.answer.desc:SetText(answering
        and "A guildmate asking about someone on your list gets your tags, with your character name attached. Your notes and thumbs never travel."
        or "Nobody gets an answer from you. Asking is still a button you click, one player at a time.")
    p.answer:SetSelected(answering)

    local sending = ns.sharing.canAlert()
    p.shareAlerts.text:SetText((sending and ns.color(ns.GREEN, "[on]") or ns.color(ns.GREY, "[off]"))
        .. "  Tell the guild after a bad run")
    p.shareAlerts.desc:SetText(sending
        and ((ns.alert and ("%d of %d left today. Only players you grouped with in the last %d hours, only bad tags, and your name goes with it. Tags about how they played their role need a dungeon or raid.")
             :format(ns.alert.remaining(), ns.alert.ALERT_CAP, ns.alert.ALERT_WINDOW / 3600)) or "On.")
        or ("Off. Nobody hears about your bad runs unless you turn this on, and even then it's %d a day."):format(ns.alert and ns.alert.ALERT_CAP or 10))
    p.shareAlerts:SetSelected(sending)

    local receiving = ns.sharing.canReceive()
    p.recvAlerts.text:SetText((receiving and ns.color(ns.GREEN, "[on]") or ns.color(ns.GREY, "[off]"))
        .. "  Keep alerts other people send")
    p.recvAlerts.desc:SetText(receiving
        and "Shown once, then kept in the Guild tab. They never fire your group-join warning - only your own list does that."
        or "Off. Alerts sent to the guild are ignored and not stored.")
    p.recvAlerts:SetSelected(receiving)

    p.ttl.text:SetText("Keep guild claims for:  " .. ns.color(ns.YELLOW, ns.guild.ttlLabel()))
    p.ttl.desc:SetText("Click to cycle. Shortening it drops older claims immediately. Ages are always shown, so an old claim never reads as fresh.")

    local muted = ns.sharing.mutedList()
    if #muted == 0 then
        p.mutedTitle:SetText(ns.color(ns.GREY, "Nobody muted."))
    else
        p.mutedTitle:SetText("Muted (" .. #muted .. ") - click to unmute:")
    end
    for i, b in ipairs(p.muteButtons) do
        local sender = muted[i]
        b.sender = sender
        if sender then
            b.text:SetText(ns.color(ns.GREY, "[unmute]  ") .. sender)
            b:Show()
        else
            b:Hide()
        end
    end
    if #muted > MUTE_ROWS then
        p.mutedTitle:SetText(("Muted (%d, showing %d) - click to unmute:"):format(#muted, MUTE_ROWS))
    end
end

local function openRowMenu(row)
    local item = row.item
    if not item then return end
    -- A guild claim is somebody else's opinion, and the only route from here into
    -- My list is the explicit promotion click, which is not built yet. Until it
    -- is, say so rather than opening a rating menu that would look like editing
    -- their claim.
    if view == "guild" then
        local e, claim = item.entry, item.claim
        if not (MenuUtil and MenuUtil.CreateContextMenu) then
            ns.say("this client has no MenuUtil.CreateContextMenu - can't act on claims from the window.")
            return
        end
        MenuUtil.CreateContextMenu(row, function(owner, root)
            root:CreateTitle(ns.classColored(e, e.name or "?"))
            -- Said every time the menu opens. The whole design rests on a guild
            -- claim never quietly becoming your own opinion.
            root:CreateTitle(ns.color(ns.GREY, item.sender .. "'s claim, not yours"))
            if ns.alert then
                root:CreateButton("Copy to my list", function()
                    ns.alert.copyToMyList(item.guid, e.name, e.class, claim.tags)
                end)
            end
            if ns.sharing then
                root:CreateButton("Mute " .. item.sender, function()
                    ns.sharing.mute(item.sender)
                    ns.say("muted " .. item.sender .. " - undo it in Settings.")
                end)
            end
            root:CreateDivider()
            root:CreateButton(ns.color(ns.GREY, "Forget this claim"), function()
                ns.guild.removeClaim(item.guid, item.sender)
                update()
            end)
        end)
        return
    end
    local e = item.e
    local snap = { guid = item.guid, name = e.name, realm = e.realm, class = e.class }
    if MenuUtil and MenuUtil.CreateContextMenu then
        MenuUtil.CreateContextMenu(row, function(owner, root)
            root:CreateTitle(ns.classColored(e, ns.displayName(e)))
            ns.populateRatingMenu(root, snap)
        end)
    else
        ns.say("this client has no MenuUtil.CreateContextMenu - can't edit from the window.")
    end
end

-- Everything a guild claim shows is attributed and dated, and says plainly that
-- it is advisory. A claim must never read like a verdict from your own list.
local function showClaimTooltip(row)
    local item = row.item
    if not item then return end
    local e, claim = item.entry, item.claim
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(ns.classColored(e, e.name or "?"))
    GameTooltip:AddLine("Guild claim - advisory only, not your list", 1, 0.82, 0)
    GameTooltip:AddLine(" ")

    -- Every claim about this player, not just the row's, since that is the
    -- context you actually want when deciding.
    local entry = ns.guild.get(item.guid)
    local idx = ns.guild.disputeIndex()
    for sender, c in pairs(entry and entry.claims or {}) do
        local d = ns.guild.isDisputed(item.guid, sender, idx)
        local stale = ns.guild.isStale(c)
        local shade = stale and 0.55 or 1
        GameTooltip:AddLine(sender .. "  -  "
            .. ((c.src == "ask") and "answered your ask " or "flagged them ") .. ns.guild.ago(c.at),
            shade, shade, shade * 0.9)
        local txt = stripColors(ns.guild.claimText(c))
        if txt ~= "" then GameTooltip:AddLine("   " .. txt, shade, shade * 0.85, shade * 0.6, true) end
        if c.where then GameTooltip:AddLine("   in " .. c.where, 0.55, 0.55, 0.55) end
        if c.lastSeen and c.lastSeen > 0 then
            GameTooltip:AddLine("   they last grouped with them " .. ns.guild.ago(c.lastSeen), 0.55, 0.55, 0.55)
        end
        if d then
            -- Both claims stay fully visible, with their tags and their names.
            -- That is deliberate: marking a pair disputed and then hiding what
            -- was said would let whoever flags second erase the first claim.
            GameTooltip:AddLine("   disputed - " .. tostring(d.withSender)
                .. " flagged them back over the same run", 1, 0.82, 0, true)
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Held for up to " .. ns.guild.ttlLabel() .. ", then dropped", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Click to copy to your list, mute them, or forget it", 0.4, 0.8, 1)
    GameTooltip:Show()
end

local function showRowTooltip(row)
    local item = row.item
    if not item then return end
    if view == "guild" then return showClaimTooltip(row) end
    local e = item.e
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(ns.classColored(e, ns.displayName(e)))
    local v = ns.verdict(e)
    GameTooltip:AddLine(ns.color(ns.VERDICT_COLOR[v], v:upper()))
    for _, t in ipairs(ns.TAGS) do
        if e.tags and e.tags[t.id] then
            GameTooltip:AddLine((t.bad and "- " or "+ ") .. t.text, t.bad and 1 or 0.3, t.bad and 0.3 or 1, 0.35)
        end
    end
    if e.note and e.note ~= "" then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine('"' .. e.note .. '"', 1, 1, 1, true)
    end
    if e.history and #e.history > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Thumbs: +" .. (e.up or 0) .. " / -" .. (e.down or 0), 1, 0.82, 0)
        for i = #e.history, math.max(1, #e.history - 5), -1 do -- newest 6
            local h = e.history[i]
            GameTooltip:AddLine((h.vote == 1 and "+1  " or "-1  ") .. date("%b %d", h.t) .. "  " .. (h.where or "?"),
                h.vote == 1 and 0.4 or 1, h.vote == 1 and 1 or 0.4, 0.4)
        end
        if #e.history > 6 then GameTooltip:AddLine("...and " .. (#e.history - 6) .. " older", 0.6, 0.6, 0.6) end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(stripColors(seenText(e)), 0.6, 0.6, 0.6)
    if e.added then GameTooltip:AddLine("First rated " .. date("%b %d %Y", e.added), 0.6, 0.6, 0.6) end
    if e.updated then GameTooltip:AddLine("Last changed " .. date("%b %d %Y", e.updated), 0.6, 0.6, 0.6) end
    GameTooltip:AddLine("Click to edit", 0.4, 0.8, 1)
    GameTooltip:Show()
end

local function build()
    win = CreateFrame("Frame", "TheShtListWindow", UIParent, "BackdropTemplate")
    win:SetSize(WIDTH, ROWS * ROW_H + 118)
    win:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    win:SetBackdropColor(0.05, 0.05, 0.05, 0.94)
    win:SetFrameStrata("DIALOG")
    win:SetToplevel(true)
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win:SetMovable(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, _, x, y = self:GetPoint()
        ns.db.settings.window = { point = point, x = x, y = y }
    end)
    local pos = ns.db.settings.window
    if pos and pos.point then
        win:SetPoint(pos.point, UIParent, pos.point, pos.x, pos.y)
    else
        win:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, "TheShtListWindow") -- Escape closes it
    win:Hide()

    local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 18, -16)
    title:SetText("|cffff5555The Sh*t List|r")
    win.count = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    win.count:SetPoint("LEFT", title, "RIGHT", 10, -1)

    local okClose, close = pcall(CreateFrame, "Button", nil, win, "UIPanelCloseButton")
    if not okClose or not close then
        close = plainButton(win, "X", 22, 22)
    end
    close:SetPoint("TOPRIGHT", -8, -8)
    close:SetScript("OnClick", function() win:Hide() end)

    -- Mine / Guild tabs, on the title line so the filter row, search box and rows
    -- below keep the positions they already have. Two lists that are never
    -- conflated deserve two visibly separate views, not a mixed list with
    -- different colours.
    local tabSettings = plainButton(win, "Settings", 70)
    tabSettings:SetPoint("TOPRIGHT", -38, -14)
    local tabGuild = plainButton(win, "Guild", 58)
    tabGuild:SetPoint("RIGHT", tabSettings, "LEFT", -4, 0)
    local tabMine = plainButton(win, "Mine", 52)
    tabMine:SetPoint("RIGHT", tabGuild, "LEFT", -4, 0)
    tabMine.value, tabGuild.value, tabSettings.value = "mine", "guild", "settings"
    win.tabButtons = { tabMine, tabGuild, tabSettings }
    for _, b in ipairs(win.tabButtons) do
        b:SetScript("OnClick", function()
            view = b.value
            offset = 0
            update()
        end)
    end

    -- filter buttons
    local filters = { { nil, "All" }, { "bad", "Bad" }, { "good", "Good" }, { "mixed", "Mixed" }, { "note", "Notes only" } }
    win.filterButtons = {}
    local prev
    for _, fdef in ipairs(filters) do
        local b = plainButton(win, fdef[2], fdef[2] == "Notes only" and 80 or 56)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 16, -42) end
        b.value = fdef[1]
        b:SetScript("OnClick", function() filter = b.value; offset = 0; update() end)
        win.filterButtons[#win.filterButtons + 1] = b
        prev = b
    end

    win.sortButton = plainButton(win, SORT_LABEL[sortMode], 140)
    win.sortButton:SetPoint("TOPRIGHT", -16, -42)
    win.sortButton:SetScript("OnClick", function() sortMode = SORT_NEXT[sortMode]; offset = 0; update() end)

    -- search box
    local box = CreateFrame("EditBox", nil, win, "BackdropTemplate")
    box:SetSize(WIDTH - 32, 22)
    box:SetPoint("TOPLEFT", 16, -70)
    box:SetBackdrop(BACKDROP)
    box:SetBackdropColor(0, 0, 0, 0.8)
    box:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
    box:SetFontObject("ChatFontNormal")
    box:SetTextInsets(8, 8, 0, 0)
    box:SetAutoFocus(false)
    box:SetMaxLetters(60)
    local hint = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("LEFT", 9, 0)
    hint:SetText("Search names, tags, notes, places...")
    box:SetScript("OnTextChanged", function(self)
        local t = self:GetText() or ""
        hint:SetShown(t == "")
        search = strtrim(t):lower()
        offset = 0
        update()
    end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    win.search, win.searchHint = box, hint

    -- rows
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, win)
        row:SetSize(WIDTH - 32, ROW_H - 2)
        row:SetPoint("TOPLEFT", 16, -98 - (i - 1) * ROW_H)
        local bg = row:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0.0)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 0.3, 0.3, 0.15)

        row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        row.name:SetPoint("TOPLEFT", 6, -3)
        row.name:SetJustifyH("LEFT")
        row.seen = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.seen:SetPoint("TOPRIGHT", -6, -5)
        row.seen:SetJustifyH("RIGHT")
        row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.detail:SetPoint("BOTTOMLEFT", 6, 4)
        row.detail:SetWidth(WIDTH - 48)
        row.detail:SetJustifyH("LEFT")
        row.detail:SetWordWrap(false)

        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnClick", openRowMenu)
        row:SetScript("OnEnter", showRowTooltip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rows[i] = row
    end

    win.empty = win:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    win.empty:SetPoint("TOP", 0, -140)
    win.empty:SetWidth(WIDTH - 60)

    -- paging
    win.pageText = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    win.pageText:SetPoint("BOTTOM", 0, 16)
    win.prevButton = plainButton(win, "Prev", 60)
    win.prevButton:SetPoint("BOTTOMLEFT", 16, 12)
    win.prevButton:SetScript("OnClick", function() offset = math.max(0, offset - ROWS); update() end)
    win.nextButton = plainButton(win, "Next", 60)
    win.nextButton:SetPoint("BOTTOMRIGHT", -16, 12)
    win.nextButton:SetScript("OnClick", function() offset = offset + ROWS; update() end)

    win:EnableMouseWheel(true)
    win:SetScript("OnMouseWheel", function(_, delta)
        offset = offset - delta * 3
        update()
    end)
    buildSettings()

    win:SetScript("OnShow", function() update() end)
end

function update()
    if not win then return end
    for _, b in ipairs(win.tabButtons) do b:SetSelected(b.value == view) end

    -- Settings is a form, not a list, so it takes the whole body and everything
    -- built for browsing goes away rather than being left visible and inert.
    if view == "settings" then
        for _, row in ipairs(rows) do row:Hide() end
        for _, b in ipairs(win.filterButtons) do b:Hide() end
        win.sortButton:Hide()
        win.search:Hide()
        win.empty:Hide()
        win.prevButton:Hide()
        win.nextButton:Hide()
        win.pageText:SetText("")
        win.count:SetText("")
        win.settingsPanel:Show()
        refreshSettings()
        return
    end
    win.settingsPanel:Hide()
    win.search:Show()

    local guildView = (view == "guild") and ns.guild ~= nil
    if guildView then collectGuild() else collect() end
    local maxOffset = math.max(0, #results - ROWS)
    offset = math.max(0, math.min(offset, maxOffset))

    local total = 0
    for _, e in pairs(ns.players or {}) do if ns.isActive(e) then total = total + 1 end end

    if guildView then
        -- Kept short: three tabs now share the title line, and the retention
        -- figure has a home of its own in the Settings tab and the tooltip.
        local p, c = ns.guild.count()
        win.count:SetText(c .. " claim" .. (c == 1 and "" or "s") .. " on " .. p .. " player" .. (p == 1 and "" or "s"))
    else
        win.count:SetText(total .. " player" .. (total == 1 and "" or "s"))
    end

    -- The verdict filters and the sort modes are properties of My list. A guild
    -- claim has no verdict and no tally, so showing those controls here would
    -- imply the two lists are the same kind of thing.
    for _, b in ipairs(win.filterButtons) do
        b:SetShown(not guildView)
        b:SetSelected(b.value == filter)
    end
    win.sortButton:SetShown(not guildView)
    win.sortButton.text:SetText(SORT_LABEL[sortMode])
    if win.searchHint then
        win.searchHint:SetText(guildView and "Search players, who flagged them, tags, places..."
                                          or "Search names, tags, notes, places...")
    end

    for i, row in ipairs(rows) do
        local item = results[offset + i]
        row.item = item
        if item and guildView then
            local e, claim = item.entry, item.claim
            local stale = ns.guild.isStale(claim)
            -- Yellow already means "uncertain" in this addon (mixed verdicts, notes),
            -- so a disputed claim borrows it rather than inventing a colour.
            row.name:SetText(ns.classColored(e, e.name or "?")
                .. (item.disputed and ("  " .. ns.color(ns.YELLOW, "(disputed)")) or ""))
            -- The age is the honest part. A six-month-old grudge is allowed to be
            -- remembered; it is not allowed to read as fresh news.
            row.seen:SetText(ns.color(stale and ns.GREY or ns.YELLOW, ns.guild.ago(claim.at)))
            local tags = ns.guild.claimText(claim)
            if tags == "" then tags = ns.color(ns.GREY, "(no tags)") end
            -- An alert is a judgment pushed at you; a reply is someone answering
            -- a question you chose to ask. Reading the same would overstate one
            -- or understate the other.
            local verb = (claim.src == "ask") and " answered: " or ": "
            local detail = ns.color(ns.GREY, item.sender .. verb) .. tags
                .. (claim.where and ns.color(ns.GREY, "  -  " .. claim.where) or "")
                .. ((claim.lastSeen and claim.lastSeen > 0)
                    and ns.color(ns.GREY, "  -  grouped " .. ns.guild.ago(claim.lastSeen)) or "")
                .. (item.disputed
                    and ns.color(ns.YELLOW, "  -  they flagged each other") or "")
            -- Older claims are de-emphasised rather than hidden.
            row.detail:SetText(stale and ns.color(ns.GREY, stripColors(detail)) or detail)
            row:Show()
        elseif item then
            local e = item.e
            local v = ns.verdict(e)
            row.name:SetText(ns.classColored(e, ns.displayName(e)) .. "  " .. ns.color(ns.VERDICT_COLOR[v], "(" .. v .. ")"))
            row.seen:SetText(seenText(e))
            local d = ns.describe(e)
            row.detail:SetText(d ~= "" and d or ns.color(ns.GREY, "(no tags)"))
            row:Show()
        else
            row:Hide()
        end
    end

    local failed, marked = ns.loadFailed()
    if #results == 0 then
        if guildView then
            local _, held = ns.guild.count()
            if held > 0 then
                win.empty:SetText("No guild claims match that search.")
            elseif ns.sharing and not ns.sharing.enabled() then
                win.empty:SetText("Guild sharing is off.\n\n"
                    .. "Nothing leaves this machine and nothing is accepted.\n"
                    .. "The Settings tab says exactly what turning it on would mean.")
            else
                win.empty:SetText("Nothing has been shared with you.\n\n"
                    .. "Claims other people send show up here - attributed, dated, and "
                    .. "separate from your own list, which they never touch.")
            end
            win.empty:Show()
        elseif failed then
            win.empty:SetText("|cffff5555Your saved list (" .. (marked or "?") .. " players) didn't load this session.|r\n\n"
                .. "This is a known WoW Forever beta bug, not the addon. Rating is paused.\n"
                .. "Type /tsl help for how to get your list back.")
        elseif total == 0 then
            win.empty:SetText("Nobody on the list yet.\n\nRight-click any player (target, party or raid frame) and pick The Sh*t List to rate them.")
        else
            win.empty:SetText("No one matches that filter/search.")
        end
        win.empty:Show()
    else
        win.empty:Hide()
    end

    if #results > ROWS then
        win.pageText:SetText((offset + 1) .. "-" .. math.min(offset + ROWS, #results) .. " of " .. #results)
    else
        win.pageText:SetText("")
    end
    win.prevButton:SetShown(offset > 0)
    win.nextButton:SetShown(offset < maxOffset)
end

ns.refresh = function()
    if win and win:IsShown() then update() end
end

ns.toggleWindow = function()
    if not win then build() end
    if win:IsShown() then win:Hide() else win:Show() end
end
