local _, addon = ...
-- Notices: one view on the existing notification store (Market.lua: ForeverGuildMarket.notes,
-- per character, deduplicated by ID, read state saved) for every place that shows unread
-- notifications: the counters and glow at the side navigation tabs, the minimap letter and
-- the notification overview. Crafting orders store their notes there already; events add
-- theirs through notices.addEvent. Nothing here sends messages.
--
-- Categories and the tab that leads to the content:
--   order        new personal crafting order (direct/assigned)       -> Crafting orders
--   orderChange  relevant change of an existing order                 -> Crafting orders
--   public       new public order on the bulletin board (match)       -> Bulletin board
--   event        new guild event                                       -> Bulletin board
--   eventChange  change of an own sign-up or own event                 -> Bulletin board
local L = addon.L
local notices = {}
addon.notices = notices

local ART = "Interface\\AddOns\\ForeverGuild\\Art\\"
notices.TAB = { order = "orders", orderChange = "orders", public = "board", event = "board", eventChange = "board" }
notices.ORDER = { "order", "orderChange", "public", "event", "eventChange" }
notices.defaults = { tabs = true, minimap = true, public = true, events = true }
-- Host functions, set by ForeverGuild.lua: guild(), window(), openNotes(), openSettings(),
-- inCombat(), boardIcon. extra[tab](guild) may return further keys that need an action.
notices.host = {}
notices.extra = {}

function notices.setting(key)
    local saved = ForeverGuildSettings and ForeverGuildSettings.notices
    local value = saved and saved[key]
    if value == nil then return notices.defaults[key] end
    return value
end

function notices.set(key, value)
    ForeverGuildSettings = ForeverGuildSettings or {}
    ForeverGuildSettings.notices = ForeverGuildSettings.notices or {}
    ForeverGuildSettings.notices[key] = value
end

function notices.category(note)
    if note.source == "event" then return note.code == "new" and "event" or "eventChange" end
    if note.code == "match" then return "public" end
    if note.code == "direct" or note.code == "assigned" then return "order" end
    return "orderChange"
end

function notices.enabled(category)
    if category == "public" then return notices.setting("public") end
    if category == "event" then return notices.setting("events") end
    return true
end

local function notes(guild)
    if not guild or not addon.market then return {} end
    return addon.market.notes(guild)
end

-- Unread notifications per category and tab. Several notes about the same order or event
-- count once per category (key), so a repeated sync never counts twice.
function notices.summary(guild)
    local counts = { order = 0, orderChange = 0, public = 0, event = 0, eventChange = 0, total = 0,
        extra = { orders = 0, board = 0 } }
    local tabs = { orders = {}, board = {} }
    local seen = {}
    for _, note in ipairs(notes(guild)) do
        if not note.read then
            local category = notices.category(note)
            local key = category .. ":" .. tostring(note.key or note.id)
            if notices.enabled(category) and not seen[key] then
                seen[key] = true
                counts[category] = counts[category] + 1
                tabs[notices.TAB[category]][note.key or note.id] = true
            end
        end
    end
    -- Unread orders of the former direct order system (Orders.lua) count as new orders.
    local legacy = notices.host.legacyUnread and notices.host.legacyUnread(guild) or 0
    if legacy > 0 then
        counts.order = counts.order + legacy
        tabs.orders["legacy"] = true
    end
    for _, category in ipairs(notices.ORDER) do counts.total = counts.total + counts[category] end
    for tab, collect in pairs(notices.extra) do
        local ok, keys = pcall(collect, guild)
        if ok and type(keys) == "table" then
            for key in pairs(keys) do
                if not tabs[tab][key] then
                    tabs[tab][key] = true
                    counts.extra[tab] = counts.extra[tab] + 1
                end
            end
        end
    end
    counts.tabs = {}
    for tab, keys in pairs(tabs) do
        local count = 0
        for _ in pairs(keys) do count = count + 1 end
        counts.tabs[tab] = count
    end
    return counts
end

-- Event notifications in the shared store (deduplicated by their notification key).
function notices.addEvent(guild, key, entry, now)
    if not guild or not addon.market then return false end
    entry.source = "event"
    local stored = addon.market.notify(guild, "ev:" .. key, entry, now)
    if stored then notices.refresh(true) end
    return stored
end

-- Marks notes as read; filter(note) selects them (nil = all). Returns true if anything changed.
function notices.markRead(guild, filter, read)
    local changed = false
    read = read ~= false
    for _, note in ipairs(notes(guild)) do
        if (note.read == true) ~= read and (not filter or filter(note)) then
            note.read = read
            changed = true
        end
    end
    if changed then notices.refresh() end
    return changed
end

function notices.markEventRead(guild, eventId)
    return notices.markRead(guild, function(note) return note.source == "event" and note.eventId == eventId end)
end

-- Lines for tooltips ("2 new crafting orders").
local LINES = {
    order = "%d new personal crafting orders", orderChange = "%d changes to your crafting orders",
    public = "%d new public crafting orders", event = "%d new events", eventChange = "%d changes to your events and sign-ups",
}
function notices.lines(counts, tab)
    local list = {}
    for _, category in ipairs(notices.ORDER) do
        if (not tab or notices.TAB[category] == tab) and counts[category] > 0 then
            list[#list + 1] = L[LINES[category]]:format(counts[category])
        end
    end
    if tab and counts.extra[tab] > 0 then
        list[#list + 1] = L[tab == "orders" and "%d orders need your action" or "%d events need your action"]:format(counts.extra[tab])
    end
    return list
end

-- Navigation tabs ------------------------------------------------------------------------------------------
local function pulse(region)
    if not region.CreateAnimationGroup then return end
    if not region.pulse then
        local group = region:CreateAnimationGroup()
        local fade = group and group:CreateAnimation("Alpha")
        if not fade then return end
        if fade.SetFromAlpha then fade:SetFromAlpha(.2); fade:SetToAlpha(1) else fade:SetChange(.8) end
        fade:SetDuration(.45)
        group:SetLooping("BOUNCE")
        group:SetScript("OnLoop", function(self)
            self.loops = (self.loops or 0) + 1
            if self.loops >= 4 then self:Stop() end
        end)
        group:SetScript("OnStop", function(self) self.loops = 0 end)
        group:SetScript("OnFinished", function(self) self.loops = 0 end)
        region.pulse = group
    end
    region.pulse.loops = 0
    region.pulse:Stop()
    region.pulse:Play()
end
notices.pulse = pulse

-- Gold glow around the icon, red counter with gold rim at the top right, extended tooltip.
function notices.decorate(tab, count, title, lines, animate)
    if not tab then return end
    local deco = tab.fgNotice
    if not deco then
        deco = {}
        local anchor = tab.Icon or tab
        deco.glow = tab:CreateTexture(nil, "OVERLAY", nil, 6)
        deco.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
        deco.glow:SetBlendMode("ADD")
        deco.glow:SetVertexColor(1, .80, .28, .95)
        deco.glow:SetPoint("CENTER", anchor, "CENTER", 0, 0)
        deco.glow:SetSize(84, 84)
        deco.badge = CreateFrame("Frame", nil, tab)
        deco.badge:SetSize(21, 21)
        deco.badge:SetPoint("CENTER", anchor, "TOPRIGHT", -2, -2)
        deco.badge:SetFrameLevel(tab:GetFrameLevel() + 12)
        local disc = deco.badge:CreateTexture(nil, "ARTWORK")
        disc:SetAllPoints()
        disc:SetTexture(ART .. "NoticeBadge")
        deco.text = deco.badge:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        deco.text:SetPoint("CENTER", 0, 0)
        deco.text:SetTextColor(1, 1, 1)
        if tab.click and tab.click.HookScript then
            tab.click:HookScript("OnEnter", function()
                if deco.count and deco.count > 0 and GameTooltip:IsOwned(tab.click) then
                    GameTooltip:AddLine(" ")
                    GameTooltip:AddLine(L["%s: %d new notifications"]:format(deco.title or "", deco.count), 1, .82, .24)
                    for _, line in ipairs(deco.lines or {}) do GameTooltip:AddLine(line, 1, 1, 1) end
                    GameTooltip:Show()
                end
            end)
        end
        tab.fgNotice = deco
    end
    local shown = count > 0 and notices.setting("tabs")
    deco.count, deco.title, deco.lines = count, title, lines
    deco.glow:SetShown(shown)
    deco.badge:SetShown(shown)
    deco.text:SetText(count > 99 and "99+" or tostring(count))
    if shown and animate then pulse(deco.glow) end
end

-- Minimap letter --------------------------------------------------------------------------------------------
local icon
local function place(angle)
    if not icon or not Minimap then return end
    icon:ClearAllPoints()
    if angle then
        local radius = (Minimap:GetWidth() or 140) / 2 + 6
        local rad = math.rad(angle)
        icon:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * radius, math.sin(rad) * radius)
        return
    end
    -- Default: below the mail indicator if the client has one, else on the lower left of the
    -- ring – away from the mail indicator and the ForeverGuild button (top left).
    local mail = _G.MiniMapMailFrame
    if mail and mail.GetCenter and mail:GetCenter() then
        icon:SetPoint("TOP", mail, "BOTTOM", 0, -4)
    else
        place(200)
    end
end

function notices.resetPosition()
    notices.set("angle", nil)
    place(nil)
end

local function tooltip(self)
    local host = notices.host
    local counts = notices.summary(host.guild and host.guild())
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("ForeverGuild")
    GameTooltip:AddLine(counts.total == 1 and L["You have one new notification."]
        or L["You have %d new notifications."]:format(counts.total), 1, 1, 1)
    for _, line in ipairs(notices.lines(counts)) do GameTooltip:AddLine(line, .85, .77, .63) end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Left click: open notifications"], 1, .82, .24)
    GameTooltip:AddLine(L["Right click: notification settings"], 1, .82, .24)
    GameTooltip:AddLine(L["Drag: move the symbol"], .7, .7, .7)
    GameTooltip:Show()
end

function notices.createMinimap()
    if icon or not Minimap then return icon end
    icon = CreateFrame("Button", "ForeverGuildNotification", Minimap)
    icon:SetSize(32, 32)
    icon:SetFrameStrata("MEDIUM")
    icon:SetFrameLevel(Minimap:GetFrameLevel() + 9)
    icon:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    icon:RegisterForDrag("LeftButton")
    local letter = icon:CreateTexture(nil, "ARTWORK")
    letter:SetSize(25, 25)
    letter:SetPoint("CENTER", 0, 0)
    letter:SetTexture(ART .. "NoticeLetter")
    icon.letter = letter
    local border = icon:CreateTexture(nil, "OVERLAY")
    border:SetSize(52, 52)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetVertexColor(1, .86, .45)
    icon:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")
    icon.badge = CreateFrame("Frame", nil, icon)
    icon.badge:SetSize(17, 17)
    icon.badge:SetPoint("CENTER", icon, "TOPRIGHT", -5, -5)
    icon.badge:SetFrameLevel(icon:GetFrameLevel() + 3)
    local disc = icon.badge:CreateTexture(nil, "ARTWORK")
    disc:SetAllPoints()
    disc:SetTexture(ART .. "NoticeBadge")
    icon.count = icon.badge:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    icon.count:SetPoint("CENTER", 0, 0)
    icon.count:SetTextColor(1, 1, 1)
    icon:SetScript("OnEnter", tooltip)
    icon:SetScript("OnLeave", function() GameTooltip:Hide() end)
    icon:SetScript("OnClick", function(self, button)
        if self.dragged then self.dragged = nil; return end
        GameTooltip:Hide()
        local host = notices.host
        if host.inCombat and host.inCombat() then return end
        if button == "RightButton" then
            if host.openSettings then host.openSettings() end
        elseif host.openNotes then
            host.openNotes()
        end
    end)
    -- Moving: OnUpdate only while the symbol is dragged.
    icon:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            if not mx or not cx then return end
            local angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
            self.angle = angle
            place(angle)
        end)
    end)
    icon:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        if self.angle then notices.set("angle", math.floor(self.angle + .5)) end
        self.dragged = true
    end)
    place(notices.setting("angle"))
    icon:Hide()
    return icon
end

-- Event based: called whenever notifications or settings change (no timer, no OnUpdate).
local lastTotal = 0
function notices.refresh(animate)
    local host = notices.host
    local guild = host.guild and host.guild()
    local counts = notices.summary(guild)
    local window = host.window and host.window()
    local grew = counts.total > lastTotal
    lastTotal = counts.total
    if window then
        notices.decorate(window.ordersTab, counts.tabs.orders, L["Crafting orders"], notices.lines(counts, "orders"),
            animate or grew)
        notices.decorate(window.boardTab, counts.tabs.board, L["Bulletin board"], notices.lines(counts, "board"),
            animate or grew)
    end
    if icon then
        local shown = guild ~= nil and notices.setting("minimap") and counts.total > 0
        icon.count:SetText(counts.total > 99 and "99+" or tostring(counts.total))
        icon:SetShown(shown)
        if shown and (animate or grew) then pulse(icon.letter) end
    end
    return counts
end

-- Settings in the existing notification area (Notifications → General).
function notices.registerSettings(S)
    local function option(key, label, desc)
        S.add({ page = "notifyGeneral", kind = "check", label = label, desc = desc, scope = "account",
            default = notices.defaults[key], get = function() return notices.setting(key) end,
            set = function(value) notices.set(key, value); notices.refresh() end })
    end
    option("tabs", L["Show notification counters at the navigation tabs"],
        L["Gold frame and red counter at Crafting orders and Bulletin board while there is something new."])
    option("minimap", L["Show new notifications at the minimap"],
        L["A sealed letter next to the minimap while unread ForeverGuild notifications exist."])
    option("public", L["Inform about new public crafting orders"],
        L["Counts new public orders you can craft at the Bulletin board and the minimap letter."])
    option("events", L["Inform about new guild events"],
        L["Counts new events at the Bulletin board and the minimap letter. The chat line is set under Groups & events."])
    S.add({ page = "notifyGeneral", kind = "button", label = L["Reset the position of the notification symbol"], scope = "account",
        action = function() notices.resetPosition() end })
end
