local _, addon = ...
-- Interface of the Blizzard calendar integration (0.9.72): sync button and dialog, calendar status at the event
-- cards, participant dialog for organizers, settings and the glue to the existing event planner. All data work is
-- in EventCalendar.lua (links, jobs) and Events.lua (events, decisions); nothing here keeps its own event data.
local L = addon.L
local events = addon.events
local cal = addon.eventCalendar
local UI = addon.eventsUI
local CU = {}
UI.calendar = CU

local GREEN, YELLOW, GREY, RED = { .45, .86, .45 }, { 1, .82, .24 }, { .62, .57, .50 }, { 1, .35, .30 }
local LIGHT, MUTED = { .93, .87, .74 }, { .62, .57, .50 }
local ROLE_ORDER = { "D", "H", "T" }

-- Settings --------------------------------------------------------------------------------------------------------------
local DEFAULTS = { calEnabled = true, calWritePhase = "B", calPublish = true, calSync = true, calUpdate = true, calIcons = true, calSelf = true,
    calErrors = true, calImport = true }
for key, value in pairs(DEFAULTS) do UI.defaults[key] = value end
local KEY_OF = { enabled = "calEnabled", publish = "calPublish", sync = "calSync", update = "calUpdate", icons = "calIcons", import = "calImport" }
cal.setting = function(key) return UI.setting(KEY_OF[key] or key) ~= false end
cal.phaseSetting = function() return UI.setting("calWritePhase") end

-- Is the integration usable at all? Returns true or false, reason text.
function CU.available()
    if not cal.setting("enabled") then return false, L["The calendar integration is switched off in the settings."] end
    local ok = cal.supported()
    if not ok then return false, L["The calendar of this client does not offer the functions needed."] end
    return true
end

local function text(parent, font, justify, wrap)
    local label = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    label:SetJustifyH(justify or "LEFT")
    label:SetWordWrap(wrap and true or false)
    return label
end

local function color(label, c) label:SetTextColor(c[1], c[2], c[3]) end

-- Calendar status of an event: key, colour, caption ----------------------------------------------------------------------
local STATE_INFO = {
    synced = { GREEN, "Synchronized with the Blizzard calendar" },
    pending = { YELLOW, "Synchronization pending" },
    none = { GREY, "Only in ForeverGuild" },
    failed = { RED, "Synchronization failed" },
    locked = { RED, "No permission for the Blizzard calendar" },
}
local REASONS = {
    combat = "Not possible during combat.", blocked = "The client refused the action; use the next click in the sync dialog.",
    locked = "You may not create or change this calendar event.", missing = "The calendar event was not found any more.",
    ["not-confirmed"] = "The calendar did not confirm the event yet; it is checked again at the next sync.",
    ["no-time"] = "The server time of the calendar is not available.", unsupported = "The client does not offer this action.",
    tries = "Too many attempts; try again later.", invite = "The calendar refused some invitations.",
    disabled = "Guild events are switched off in this client.", busy = "The calendar is busy; try again in a moment.",
    ["cannot-add"] = "The calendar does not allow a new event right now (limit reached or no right; the client does not say which).",
    limit = "The calendar reports that the limit of events is reached.",
    ["native-error"] = "The calendar rejected the event (see the diagnostic log).",
    ["other-creator"] = "Created by another character; only that character (or a calendar moderator) can change it.",
    ["not-offered"] = "The calendar does not offer this change for this participant (or you may not change the event); nothing was changed.",
    ["action-blocked"] = "The game blocked a protected calendar action (it needs a real mouse click); nothing was changed.",
    ambiguous = "Several calendar events carry the ForeverGuild marker of this event; nothing is guessed.",
    ["repair-none"] = "No calendar event with the ForeverGuild marker was found at the date of this event.",
    ["not-published"] = "The event is not published in the calendar yet.",
    ["not-opened"] = "The calendar event exists, but this step could not read it; the link is unchanged and it is tried again at the next sync.",
    ["not-found"] = "The calendar event was not found yet (calendar data may still be loading). Nothing is created again; it is searched again at the next sync.",
}
local STEPS = { publish = "Publish", update = "Update", remove = "Remove", import = "Read participants", own = "Own sign-up",
    invite = "Invite participants" }
local MODES = { all = "Synchronize all", missing = "Publish missing only", participants = "Update participants" }
-- Details of the failed events of the last run: title, reason, API, step, retry (the log keeps the raw values).
function CU.failureText()
    local lines, list = {}, cal.failures()
    for index, item in ipairs(list) do
        if index > 4 then
            lines[#lines + 1] = L["... and %d more (diagnostic log)"]:format(#list - 4)
            break
        end
        lines[#lines + 1] = ("%s: %s"):format(item.title or item.id, CU.reasonText(item.reason) or item.reason)
        lines[#lines + 1] = ("   %s · %s · %s"):format(item.api or "?", L[STEPS[item.step] or "Publish"],
            item.retry and L["Try again possible"] or L["No retry possible"])
    end
    return table.concat(lines, string.char(10))
end

function CU.reasonText(reason) return reason and L[REASONS[reason] or "The calendar reported an error."] or nil end

-- Own event that is not published by this player but flagged by its organizer.
function CU.state(ctx, ev)
    if not ev or ev.kind ~= "event" then return nil end
    local key, link = cal.state(ctx.guild(), ev, ctx.player(), ctx.clock(), ctx)
    return key, link
end

-- What the calendar knows about the participants the organizer planned by hand (organizer only). Counted from stored data, nothing is read.
-- planned = decisions made by hand; inCalendar = the player has an invite entry (signed up in the game); transferred = the calendar
-- confirmed the status the organizer asked for; refused = the calendar did not take it. Players without an entry are not an error: the
-- game lists a member only after the member's own sign-up.
function CU.participantStates(ctx, ev, link)
    local planned, inCalendar, transferred, refused = 0, 0, 0, 0
    if not (link and ctx.calendarWanted and ctx.calendarMember) then return nil end
    local onList = {}
    for key in pairs(link.seen or {}) do
        local member = ctx.calendarMember({ guid = key, name = key })
        if member then onList[member] = true end
    end
    for _, wish in ipairs(ctx.calendarWanted(ev) or {}) do
        planned = planned + 1
        if onList[wish.key] then inCalendar = inCalendar + 1 end
        local record = link.pushed and link.pushed[wish.key]
        if record and record.drev == wish.drev then
            if record.confirmed then transferred = transferred + 1 elseif record.why then refused = refused + 1 end
        end
    end
    if planned == 0 then return nil end
    return { planned = planned, inCalendar = inCalendar, transferred = transferred, refused = refused }
end

function CU.participantLines(ctx, ev, link)
    if not events.mayManage(ev, ctx.player()) then return end
    local info = CU.participantStates(ctx, ev, link)
    if not info then return end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(L["Planned by hand"], tostring(info.planned), 1, 1, 1, .9, .9, .9)
    GameTooltip:AddDoubleLine(L["Status confirmed by the calendar"], tostring(info.transferred), 1, 1, 1, .45, .86, .45)
    if info.planned - info.inCalendar > 0 then
        GameTooltip:AddDoubleLine(L["Not in the calendar yet"], tostring(info.planned - info.inCalendar), 1, 1, 1, 1, .82, .24)
        GameTooltip:AddLine(L["The game lists a member only after the member's own sign-up. The planning stays in ForeverGuild."], .8, .8, .8, true)
    end
    if info.refused > 0 then GameTooltip:AddDoubleLine(L["Not accepted by the calendar"], tostring(info.refused), 1, 1, 1, 1, .45, .35) end
end

function CU.tooltip(self, ctx, ev)
    local key, link = CU.state(ctx, ev)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(L["Blizzard calendar"], 1, .82, .24)
    local info = STATE_INFO[key]
    if ev.native then
        GameTooltip:AddLine(L["Taken over from the Blizzard guild calendar"], .45, .86, .45, true)
        GameTooltip:AddLine(L["Sign-ups and changes are read from the calendar. The event itself is never written back to it."], .8, .8, .8, true)
        if ev.ownerName then GameTooltip:AddDoubleLine(L["Organizer"], ev.ownerName, 1, 1, 1, .9, .9, .9) end
        if link and link.importAt and link.importAt > 0 then
            GameTooltip:AddDoubleLine(L["Last synchronization"], UI.when(link.importAt, ctx.clock()), 1, 1, 1, .9, .9, .9)
        end
        if link and link.own then
            if link.own.confirmed then GameTooltip:AddDoubleLine(L["Your answer in the calendar"], L["Confirmed"], 1, 1, 1, .45, .86, .45)
            else GameTooltip:AddDoubleLine(L["Your answer in the calendar"], L["Not confirmed yet"], 1, 1, 1, 1, .82, .24) end
        end
        CU.participantLines(ctx, ev, link)
        GameTooltip:Show()
        return
    end
    if key == "off" then GameTooltip:AddLine(L["The calendar integration is switched off in the settings."], .8, .8, .8, true)
    elseif info then GameTooltip:AddLine(L[info[2]], info[1][1], info[1][2], info[1][3], true) end
    if link and link.at and link.at > 0 then
        GameTooltip:AddDoubleLine(L["Last synchronization"], UI.when(link.at, ctx.clock()), 1, 1, 1, .9, .9, .9)
    end
    if key == "synced" then
        GameTooltip:AddDoubleLine(L["Calendar entry"], L["Confirmed"], 1, 1, 1, .45, .86, .45)
    elseif key == "pending" then
        GameTooltip:AddLine(L["Changes are waiting to be sent to the calendar."], .95, .8, .45, true)
    elseif key == "none" and not events.mayManage(ev, ctx.player()) then
        GameTooltip:AddLine(L["Only the organizer (or a co-organizer) can publish this event in the calendar."], .8, .8, .8, true)
    end
    local reason = link and link.err and CU.reasonText(link.err)
    if reason then GameTooltip:AddLine(reason, 1, .45, .35, true) end
    if link and link.own then
        -- the own answer: only "confirmed" when the calendar's invite list showed it after the call
        if link.own.confirmed then GameTooltip:AddDoubleLine(L["Your answer in the calendar"], L["Confirmed"], 1, 1, 1, .45, .86, .45)
        else GameTooltip:AddDoubleLine(L["Your answer in the calendar"], L["Not confirmed yet"], 1, 1, 1, 1, .82, .24) end
    end
    if ev.calPub and key ~= "synced" and not events.mayManage(ev, ctx.player()) then
        GameTooltip:AddLine(L["The organizer published this event in the Blizzard guild calendar."], .8, .8, .8, true)
    end
    CU.participantLines(ctx, ev, link)
    GameTooltip:Show()
end

-- Small calendar symbol with a coloured status dot at an event card.
function CU.buildCardIcon(card, ctx)
    local button = CreateFrame("Button", nil, card)
    button:SetSize(18, 18)
    button:SetPoint("BOTTOMRIGHT", -12, 40)
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetAllPoints()
    button.icon:SetTexture(UI.ICONS.date)
    button.icon:SetTexCoord(.07, .93, .07, .93)
    button.dot = button:CreateTexture(nil, "OVERLAY")
    button.dot:SetSize(8, 8)
    button.dot:SetPoint("BOTTOMRIGHT", 2, -2)
    button.dot:SetTexture("Interface\\Buttons\\WHITE8X8")
    button:SetScript("OnEnter", function(self) if card.ev then CU.tooltip(self, ctx, card.ev) end end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.cal = button
    return button
end

function CU.fillCard(card, ev, ctx)
    local button = card.cal or CU.buildCardIcon(card, ctx)
    local key = ev.kind == "event" and UI.setting("calIcons") and UI.setting("calEnabled") and CU.state(ctx, ev)
    if not key or (key == "none" and not events.mayManage(ev, ctx.player())) and not ev.calPub then
        button:Hide()
        return
    end
    local info = STATE_INFO[key] or STATE_INFO.none
    button:Show()
    button.dot:SetVertexColor(info[1][1], info[1][2], info[1][3])
    button.icon:SetDesaturated(key == "none")
    button.icon:SetAlpha(key == "none" and .55 or 1)
end

-- Applying calendar answers to ForeverGuild ------------------------------------------------------------------------------
-- A calendar sign-up becomes a decision of the organizer (the organizer's packets are accepted by every client; a
-- forwarded sign-up of an online member would be refused). "T" tentative, "O" declined by the player, "C" confirmed.
local function freeRole(ev, preferred)
    local roster = events.roster(ev)
    local wanted = {}
    if preferred then for role in preferred:gmatch("[THD]") do wanted[#wanted + 1] = role end end
    for _, role in ipairs(ROLE_ORDER) do wanted[#wanted + 1] = role end
    for _, role in ipairs(wanted) do
        if events.free(ev, roster.counts, role) > 0 then return role end
    end
end

function CU.memberKey(ctx, invite)
    local guid = invite.guid
    if type(guid) == "string" and guid ~= "" and ctx.isMember(guid) then return guid end
    return invite.name and ctx.resolveName(invite.name) or nil
end

function CU.apply(ctx, ev, invite, code)
    local name = CU.memberKey(ctx, invite)
    if not name or events.same(name, ev.owner) or not ctx.isMember(name) then return false end
    local now = ctx.clock()
    local role
    if ev.slots and code ~= "O" then
        role = freeRole(ev, ctx.memberRoles and ctx.memberRoles(name) or nil)
        if not role then
            if code == "C" then code = "W" end
            role = ev.slots.D > 0 and "D" or (ev.slots.H > 0 and "H" or "T")
        end
    end
    local old = ev.decisions and ev.decisions[name]
    -- The organizer's own planning stays: a player that withdrew in the calendar does not erase a decision the organizer made by hand
    -- (it is only marked, see the tooltip); an answer that confirms the same decision keeps the "planned by the organizer" flag.
    if code == "O" and old and old.manual and not old.viaCalendar then
        old.nativeOut = now
        return false
    end
    local decision = events.decide(ev, name, code, role, now)
    if not decision then return false end
    decision.viaCalendar = true
    if old and old.manual and old.d == decision.d then decision.manual = true end
    -- an event taken over from the calendar exists as a local copy on every client that has it in its calendar: the answer is read
    -- there as well, so nothing is sent (no organizer's packet may be invented for an organizer without ForeverGuild)
    if ev.native then decision.pending = nil
    elseif ctx.send(events.decisionPacket(ev, name, decision)) then decision.pending = nil end
    return true
end

-- Events of the calendar -------------------------------------------------------------------------------------------------
local started = false
local lastAuto = 0

local function report(line)
    if UI.setting("calErrors") and DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffffd36c[ForeverGuild]|r " .. line)
    end
end

function CU.auto(ctx)
    local guild = ctx.guild()
    if not guild or not ctx.ready() or not UI.setting("calEnabled") then return end
    local now = ctx.clock()
    if now - lastAuto < 30 then return end
    lastAuto = now
    cal.auto(guild, ctx.player(), now, ctx)
end

function CU.init(ctx)
    if started then return end
    started = true
    ctx.calendarApply = function(ev, invite, code) return CU.apply(ctx, ev, invite, code) end
    ctx.calendarMember = function(invite) return CU.memberKey(ctx, invite) end
    -- Participants that ForeverGuild would like to see on the native invite list (organizer's own entry and everyone who
    -- answered in the calendar excluded; a bench player is not invited).
    ctx.calendarNames = function(ev)
        local list = {}
        for _, entry in ipairs(events.roster(ev).entries) do
            local active = entry.status == "confirmed" or entry.status == "tentative" or entry.status == "signed"
            local viaCalendar = entry.decision and entry.decision.viaCalendar
            local member = ctx.member(entry.name)
            if active and not viaCalendar and member and not events.same(entry.name, ev.owner) then
                list[#list + 1] = member.target or member.displayName
            end
        end
        return list
    end
    -- Organizer decisions made by hand that may be passed on to the invite entry of the player: { key, code = "C" | "W", drev }
    ctx.calendarWanted = events.manualWishes
    ctx.calendarActivity = function(ev) return UI.categoryLabel and UI.categoryLabel(ev) or nil end
    cal.userBusy = function()
        return (CalendarFrame and CalendarFrame:IsShown()) or false
    end
    cal.passive = function(complete)
        local guild = ctx.guild()
        if guild and UI.setting("calEnabled") and UI.setting("calSync") then
            local ok, handled = pcall(cal.passiveRead, guild, ctx.player(), ctx, complete)
            if ok and handled then UI.refresh() end
        end
    end
    cal.listeners[#cal.listeners + 1] = function(kind, job, ok, reason)
        if kind == "job" and not ok and reason and reason ~= "missing" and reason ~= "not-offered" and job.kind ~= "import" and job.kind ~= "native" then
            CU.failedRun = (CU.failedRun or 0) + 1      -- counted, not announced one by one
        end
        if kind == "job" and not cal.busy() and (CU.failedRun or 0) > 0 then
            if not (CU.dialog and CU.dialog:IsShown()) then
                report(L["Calendar: %d events could not be synchronized. Details in the synchronization dialog."]:format(CU.failedRun))
            end
            CU.failedRun = 0
        end
        if kind == "job" and ok and (job.kind == "import" and job.changed and job.changed > 0 or job.kind == "native") then UI.refresh() end
        if kind == "imported" then UI.refresh() end
        if kind == "job" and job.kind == "repair" and reason == "repair-none" then CU.offerRepublish(ctx, job) end
        if CU.dialog and CU.dialog:IsShown() then CU.refreshDialog(ctx) end
        UI.refresh()
    end
    local frame = CreateFrame("Frame")
    for _, name in ipairs({ "CALENDAR_UPDATE_EVENT_LIST", "CALENDAR_UPDATE_EVENT", "CALENDAR_UPDATE_INVITE_LIST",
        "CALENDAR_OPEN_EVENT", "CALENDAR_ACTION_PENDING", "CALENDAR_UPDATE_ERROR", "CALENDAR_UPDATE_ERROR_WITH_COUNT",
        "CALENDAR_UPDATE_ERROR_WITH_PLAYER_NAME", "CALENDAR_UPDATE_GUILD_EVENTS", "UI_ERROR_MESSAGE", "ADDON_ACTION_BLOCKED",
        "ADDON_ACTION_FORBIDDEN" }) do
        pcall(frame.RegisterEvent, frame, name)
    end
    frame:SetScript("OnEvent", function(_, name, ...)
        if not UI.setting("calEnabled") then return end
        cal.onEvent(name, ...)
        if name == "CALENDAR_UPDATE_GUILD_EVENTS" and not cal.busy() then
            if C_Timer and C_Timer.After then C_Timer.After(2, function() CU.auto(ctx) end) end
        end
    end)
    -- the calendar refuses write actions in combat; a job that waits starts again afterwards
    local after = CreateFrame("Frame")
    pcall(after.RegisterEvent, after, "PLAYER_REGEN_ENABLED")
    after:SetScript("OnEvent", function() if #cal.queue > 0 then cal.pump(false) end end)
    -- ForeverGuild keeps the calendar data fresh by itself: ask once for the guild events
    if cal.supported() then pcall(C_Calendar.OpenCalendar) end
end

-- Calls from the planner ----------------------------------------------------------------------------------------------------
-- All of these run inside the click that triggered them, so a client rule that wants a click is met.
function CU.afterCreate(ctx, ev, publish)
    local guild = ctx.guild()
    if not publish or not CU.available() then return end
    for _, other in ipairs(events.seriesMembers(guild, ev, false)) do
        if events.mayManage(other, ctx.player()) then cal.publish(guild, other, ctx) end
    end
    cal.pump(true)
end

function CU.afterEdit(ctx, ev, publish)
    local guild = ctx.guild()
    if not CU.available() then return end
    local link = cal.link(guild, ev)
    if link and link.state ~= "none" then
        if UI.setting("calUpdate") then cal.update(guild, ev, ctx) end
    elseif publish then
        cal.publish(guild, ev, ctx)
    end
    cal.pump(true)
end

-- A cancelled ForeverGuild event does NOT delete its native calendar event (0.9.85: automatic deletion is disabled until it
-- has a confirmation dialog, a freshly verified identity and a confirmed native answer). The link stays as it is.
function CU.afterCancel() end

-- The organizer decided about a participant by hand: pass it on to the calendar entry when there is one (phase D, checks inside).
function CU.afterDecision(ctx, ev)
    local guild = ctx.guild()
    if not ev or not ev.calPub or not UI.setting("calSync") or not UI.setting("calEnabled") or not events.mayManage(ev, ctx.player()) then return end
    if not cal.supported() or not cal.writeAllowed("SetInviteStatus", true) then return end
    if cal.statusDue(guild, ev, ctx, ctx.clock()) and cal.pushStatus(guild, ev, ctx) then cal.pump(true) end
end

function CU.afterSignup(ctx, ev, signup)
    local guild = ctx.guild()
    if not signup or not ev.calPub or events.mayManage(ev, ctx.player()) or not UI.setting("calSync") then return end
    cal.signUpOwn(guild, ev, ctx, signup.state)
    cal.pump(true)
end

function CU.syncEvent(ctx, ev)
    local guild = ctx.guild()
    local ok, why = CU.available()
    if not ok then report(why); return end
    local link = cal.link(guild, ev)
    if not (link and link.state == "synced") and cal.supported() and CU.openLink(ctx, ev) then return end
    local queued, lockWhy
    if not link or link.state == "none" or link.state == "failed" then queued, lockWhy = cal.publish(guild, ev, ctx)
    else queued, lockWhy = cal.update(guild, ev, ctx, true) end
    if not queued and lockWhy == "write-locked" then
        report((L["Writing to the Blizzard calendar is locked (phase %s). Only reading is active until the client acceptance of the next phase."]):format(cal.writePhase()))
    end
    cal.import(guild, ev, ctx)
    cal.pump(true)
    -- the game saves a new calendar event only on a click: if the click did not reach the write (the calendar had to
    -- answer first), the guided dialog shows the one button that finishes it
    for _, job in ipairs(cal.queue) do
        if job.needsClick then CU.openDialog(ctx) break end
    end
end

function CU.importEvent(ctx, ev)
    if cal.import(ctx.guild(), ev, ctx) then cal.pump(true) end
end

function CU.openInCalendar(_ctx, ev)
    if InCombatLockdown and InCombatLockdown() then return end
    if not CalendarFrame and Calendar_LoadUI then pcall(Calendar_LoadUI) end
    local offset = cal.serverOffset() or 0
    local at = cal.toCalendar(ev.starts, offset)
    if C_Calendar and C_Calendar.SetAbsMonth then pcall(C_Calendar.SetAbsMonth, at.month, at.year) end
    -- Blizzard's own toggle (secure code) instead of ShowUIPanel() from addon code, which taints the UI panel manager
    if (not CalendarFrame or not CalendarFrame:IsShown()) and ToggleCalendar then pcall(ToggleCalendar) end
end

-- Menu entries for an event (organizer) -------------------------------------------------------------------------------------
function CU.eventEntries(ctx, ev, add, divider)
    if ev.kind ~= "event" then return end
    if ev.native then
        -- taken over from the calendar: read only, never published or updated from here
        local availableNative, whyNative = CU.available()
        divider()
        add(L["Update participants from the calendar"], function() CU.importEvent(ctx, ev) end, UI.ICONS.signup,
            { disabled = not availableNative, tooltip = whyNative })
        add(L["Open in the calendar"], function() CU.openInCalendar(ctx, ev) end, UI.ICONS.details, { disabled = not availableNative })
        return
    end
    if not events.mayManage(ev, ctx.player()) then return end
    local available, why = CU.available()
    local link = cal.link(ctx.guild(), ev)
    local linked = link and link.state == "synced"
    divider()
    add(L["Add participants"], function() CU.openParticipants(ctx, ev) end, UI.ICONS.people)
    add(linked and L["Synchronize with the calendar"] or L["Publish in the Blizzard calendar"], function() CU.syncEvent(ctx, ev) end,
        UI.ICONS.date, { disabled = not available, tooltip = why })
    add(L["Update participants from the calendar"], function() CU.importEvent(ctx, ev) end, UI.ICONS.signup,
        { disabled = not (available and linked), tooltip = not linked and L["Publish the event in the calendar first."] or why })
    add(L["Open in the calendar"], function() CU.openInCalendar(ctx, ev) end, UI.ICONS.details,
        { disabled = not (available and linked) })
    add(L["Repair calendar link"], function() CU.repairEvent(ctx, ev) end, UI.ICONS.lock,
        { disabled = not available, tooltip = why or L["Searches the calendar for this event by its ForeverGuild marker and links it again. Only this event's link is touched; nothing is deleted."] })
    if available and not linked then
        add(L["Link with the open calendar event"], function() CU.linkOpen(ctx, ev) end, UI.ICONS.lock,
            { tooltip = L["Open the matching guild event in the game calendar first; title and start must agree."] })
    end
end

-- Manual link for an unclear assignment: only the open calendar event with the same title and start is accepted.
function CU.linkOpen(ctx, ev)
    local ok, why = cal.linkOpen(ctx.guild(), ev, ctx)
    local texts = { ["no-open-event"] = "No calendar event is open.", foreign = "The open event belongs to another ForeverGuild event.",
        mismatch = "Title or start of the open event do not match.", ["no-time"] = "The server time of the calendar is not available.",
        unsupported = "The client does not offer this action." }
    report(ok and L["The open calendar event is linked."] or L[texts[why] or "The calendar reported an error."])
    UI.refresh()
end

-- Per-event rows of the sync dialog -----------------------------------------------------------------------------------------
-- status key (cal.linkStatus) -> colour, caption, cause, action, repairable
local ROW_INFO = {
    confirmed = { GREEN, "Confirmed in the calendar", nil, nil },
    outdated = { YELLOW, "Update required", "Changes are waiting to be sent to the calendar.", "Synchronize all" },
    ["confirm-pending"] = { YELLOW, "Published, confirmation pending", "The calendar did not confirm the event yet.",
        "Synchronize again; the event is never published a second time by itself.", true },
    ["not-loaded"] = { YELLOW, "Calendar data not loaded", "The calendar returned no guild events yet.",
        "Open the calendar window once, then repair the link.", true },
    ["not-found"] = { RED, "Linked event not found", "The stored calendar event could not be found at the date of the event.",
        "Repair the calendar link.", true },
    gone = { RED, "Calendar event deleted", "The calendar event was searched repeatedly and is gone.",
        "Repair the calendar link (publishing again needs your confirmation).", true },
    ambiguous = { RED, "Several matches", "More than one calendar event carries the marker.", "Repair the link or link the right one manually.", true },
    candidate = { YELLOW, "Matching calendar event found", "An existing guild event of the calendar matches title, date and time. It is not linked yet.",
        "Link it to confirm.", true, true },
    multiple = { RED, "Several matching calendar events", "More than one calendar event matches; nothing is linked automatically.",
        "Choose the right one.", true, true },
    failed = { RED, "Synchronization failed", nil, "Try again.", true },
    locked = { RED, "No permission for the Blizzard calendar", nil, nil },
    none = { GREY, "Not published", "The event only exists in ForeverGuild.", "Publish it with the sync buttons." },
}

function CU.rowModel(ctx, entry)
    local ev = entry.ev
    local link = cal.link(ctx.guild(), ev)
    local scan = entry.mine and cal.supported() and cal.scan(ctx.guild(), ev, ctx) or nil
    local key = ev.native and "native" or entry.mine and cal.linkStatus(link, ev, ctx, scan) or "foreign"
    local info = ROW_INFO[key] or { GREY, "Only in ForeverGuild" }
    local model = { ev = ev, key = key, color = info[1], status = L[info[2]], mine = entry.mine, repair = info[5] and entry.mine,
        linkMode = info[6] and entry.mine and true or nil }
    if key == "native" then
        model.color, model.status = GREEN, L["Taken over from the Blizzard guild calendar"]
        model.cause = L["Sign-ups and changes are read from the calendar. Nothing is written back to it."]
        model.mine, model.repair, model.linkMode = false, nil, nil
        return model
    end
    if key == "foreign" then
        model.color, model.status, model.cause = GREY, L["Event of another organizer"], L["Published by its organizer."]
        return model
    end
    local reason = link and link.err and CU.reasonText(link.err)
    model.cause = (info[3] and L[info[3]]) or reason
    if key == "confirmed" and link then
        -- separate facts: published + link confirmed, participants read, explicit invitations
        local parts = { L["Calendar event published"], L["Calendar link confirmed"] }
        parts[#parts + 1] = (link.readAt and link.readAt > 0) and L["Participant import successful"] or L["Participants: not read yet"]
        if link.inviteState == "unsupported" or cal.invitesBlocked(ctx.guild()) then
            parts[#parts + 1] = L["%s"]:format(L["Direct calendar invitations were refused by the game. Personal sign-ups through the guild calendar remain possible if the client supports them."])
        elseif link.inviteState == "done" then
            parts[#parts + 1] = L["Participant transfer confirmed"]
        elseif #(ctx.calendarNames and ctx.calendarNames(ev) or {}) > 0 then
            parts[#parts + 1] = L["Participant transfer pending"]
        end
        model.cause = table.concat(parts, " · ")
    elseif link and (link.inviteState == "unsupported" or cal.invitesBlocked(ctx.guild())) then
        model.cause = (model.cause and (model.cause .. " ") or "")
            .. L["Direct calendar invitations were refused by the game. Personal sign-ups through the guild calendar remain possible if the client supports them."]
    end
    model.action = info[4] and L[info[4]] or nil
    if scan and scan.ownPresent and #(scan.duplicates or {}) > 0 then
        local ids = {}
        for _, cand in ipairs(scan.duplicates) do ids[#ids + 1] = tostring(cand.eventID) end
        model.cause = ((model.cause and (model.cause .. " ") or "")
            .. L["Another calendar event with the same title and time exists (ID %s). The existing link (ID %s) is kept; nothing is changed or deleted."]:format(
                table.concat(ids, ", "), tostring(link and link.eventID)))
    end
    local record = cal.result.events[ev.id or ""] or nil
    if record and record.fail and record.fail.reason and key ~= "confirmed" then
        model.cause = CU.reasonText(record.fail.reason) or model.cause
    end
    return model
end

-- "Repair calendar link": search, relink when unambiguous; when nothing exists the player may republish (explicit).
-- Own confirmation frame. ForeverGuild never touches StaticPopupDialogs / StaticPopup_Show (0.9.87): assigning the global
-- StaticPopupDialogs from addon code marks it as tainted, and every later Blizzard popup (e.g. the logout popup whose Cancel
-- calls the protected CancelLogout) then runs tainted and is blocked with ForeverGuild named as the cause.
function CU.confirm(ctx, message, onAccept)
    local frame = CU.confirmFrame
    if not frame then
        frame = CreateFrame("Frame", "ForeverGuildCalendarConfirm", UIParent, "BackdropTemplate")
        CU.confirmFrame = frame
        frame:SetSize(440, 170)
        frame:SetPoint("CENTER", 0, 140)
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        frame:SetToplevel(true)
        frame:EnableMouse(true)
        local base = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
        base:SetPoint("TOPLEFT", 5, -5)
        base:SetPoint("BOTTOMRIGHT", -5, 5)
        base:SetColorTexture(.075, .055, .04, 1)
        frame:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 24,
            insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        frame.message = text(frame, "GameFontHighlight", "CENTER", true)
        frame.message:SetPoint("TOPLEFT", 26, -28)
        frame.message:SetWidth(388)
        frame.yes = ctx.button(frame, _G.YES or "Yes", 120, 0, 0, function()
            frame:Hide()
            if frame.accept then frame.accept() end
        end)
        frame.yes:ClearAllPoints()
        frame.yes:SetPoint("BOTTOMRIGHT", frame, "BOTTOM", -8, 22)
        frame.no = ctx.button(frame, _G.NO or "No", 120, 0, 0, function() frame:Hide() end)
        frame.no:ClearAllPoints()
        frame.no:SetPoint("BOTTOMLEFT", frame, "BOTTOM", 8, 22)
        tinsert(UISpecialFrames, "ForeverGuildCalendarConfirm")
    end
    frame.accept = onAccept
    frame.message:SetText(message)
    frame:Show()
    frame:Raise()
end

function CU.repairEvent(ctx, ev)
    local guild = ctx.guild()
    local ok, why = CU.available()
    if not ok then report(why); return end
    if cal.busy() then return end
    -- an existing calendar event that matches is linked after the player's confirmation, not searched for again
    if CU.openLink(ctx, ev) then return end
    cal.reset()
    cal.result.mode = "repair"
    cal.repair(guild, ev, ctx)
    CU.repairOffer = ev.id
    cal.pump(true)
    CU.refreshDialog(ctx)
end

-- after a repair that found nothing: offer the republish (never automatic)
function CU.offerRepublish(ctx, job)
    if not job or job.kind ~= "repair" or not job.ev then return end
    local link = cal.link(ctx.guild(), job.ev)
    if not (link and link.repairNone) then return end
    link.repairNone = nil
    -- the republish is offered only when nothing matches
    if CU.openLink(ctx, job.ev) then return end
    local ev = job.ev
    CU.confirm(ctx, L["No matching calendar event was found for \"%s\". Publish it again now? Participants, roles and groups stay in ForeverGuild; no calendar event is deleted."]
        :format(UI.titleOf(ev)), function()
        cal.republish(ctx.guild(), ev, ctx)
        cal.pump(true)
        CU.refreshDialog(ctx)
    end)
end

-- Link dialog: ForeverGuild event next to the Blizzard guild event that matches it ------------------------------------------------
local function textHeight(label, minimum)
    local value = label:GetText()
    if not value or value == "" then return 0 end
    local height = label.GetStringHeight and label:GetStringHeight() or 14
    return math.max(minimum or 12, height or 14)
end

local function candidateTime(c)
    return ("%02d.%02d.%04d %02d:%02d"):format(c.day or 0, c.month or 0, c.year or 0, c.hour or 0, c.minute or 0)
end

function CU.renderLink()
    local d, state = CU.linkDialog, CU.linkState
    if not d or not state then return end
    local ctx, ev = state.ctx, state.ev
    local cand = state.list[state.index]
    d.fgTitle:SetText(UI.titleOf(ev))
    d.fgWhen:SetText(date("%d.%m.%Y %H:%M", ev.starts or 0))
    d.calHead:SetText(L["Blizzard calendar event %d of %d"]:format(state.index, #state.list))
    d.calTitle:SetText(cand and cand.title or "")
    d.calWhen:SetText(cand and candidateTime(cand) or "")
    d.calWho:SetText((cand and cand.organizer) and (L["Organizer"] .. ": " .. cand.organizer) or "")
    local exact = state.index <= state.exactCount
    if state.exactCount > 1 and not state.chosen then
        d.note:SetText(L["Several calendar events match. Choose the right one; nothing is linked automatically."])
        color(d.note, YELLOW)
    elseif exact then
        d.note:SetText(L["Title, date and time match."])
        color(d.note, GREEN)
    else
        d.note:SetText(L["This calendar event differs in title or time. Link it only if it is the right one."])
        color(d.note, YELLOW)
    end
    -- chained layout: every block follows the real height of the one above
    local y = 46
    local function put(label, x, gap)
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", x or 28, -y)
        y = y + textHeight(label, 12) + (gap or 4)
    end
    put(d.intro, 28, 12)
    put(d.fgHead, 28, 2); put(d.fgTitle, 36, 2); put(d.fgWhen, 36, 12)
    put(d.calHead, 28, 2); put(d.calTitle, 36, 2); put(d.calWhen, 36, 2); put(d.calWho, 36, 10)
    put(d.note, 28, 8)
    d.frame:SetHeight(y + 84)
    d.link:SetEnabled(cand ~= nil and not cal.busy() and not ctx.inCombat() and not (state.exactCount > 1 and not state.chosen))
    d.other:SetShown(#state.list > 1)
    d.search:SetEnabled(not cal.busy())
end

local function linkSearch(state, fresh)
    local ctx = state.ctx
    local scan = cal.scan(ctx.guild(), state.ev, ctx, fresh)
    local list = {}
    for _, c in ipairs(scan.exact) do list[#list + 1] = c end
    for _, c in ipairs(scan.others) do list[#list + 1] = c end
    state.list, state.exactCount, state.index, state.chosen = list, #scan.exact, 1, false
end

local function buildLinkDialog(ctx)
    local frame = CreateFrame("Frame", "ForeverGuildCalendarLink", UIParent, "BackdropTemplate")
    frame:SetSize(520, 340)
    frame:SetPoint("CENTER", 0, 80)
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetToplevel(true)
    frame:EnableMouse(true)
    frame:SetClampedToScreen(true)
    local base = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
    base:SetPoint("TOPLEFT", 5, -5)
    base:SetPoint("BOTTOMRIGHT", -5, 5)
    base:SetColorTexture(.075, .055, .04, 1)
    frame:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 } })
    local d = { frame = frame }
    CU.linkDialog = d
    local title = text(frame, "GameFontNormalLarge", "CENTER")
    title:SetPoint("TOP", 0, -18)
    title:SetText(L["Link calendar event"])
    local function line(font, width, wrap)
        local label = text(frame, font, "LEFT", wrap)
        label:SetWidth(width or 464)
        return label
    end
    d.intro = line("GameFontHighlightSmall", 464, true)
    d.intro:SetText(L["Link this ForeverGuild event with an existing event of the Blizzard guild calendar. Nothing is created or deleted."])
    d.fgHead = line("GameFontNormalSmall", 464, true)
    d.fgHead:SetText(L["ForeverGuild event"])
    d.fgTitle = line("GameFontNormal", 456, true)
    d.fgWhen = line("GameFontHighlight", 456, true)
    d.calHead = line("GameFontNormalSmall", 464, true)
    d.calTitle = line("GameFontNormal", 456, true)
    d.calWhen = line("GameFontHighlight", 456, true)
    d.calWho = line("GameFontHighlightSmall", 456, true)
    d.note = line("GameFontHighlightSmall", 464, true)
    d.link = ctx.button(frame, L["Link event"], 220, 0, 0, function()
        local state = CU.linkState
        local cand = state and state.list[state.index]
        if not cand or cal.busy() then return end
        local c = state.ctx
        cal.reset()
        cal.result.mode = "repair"
        local ok = cal.adopt(c.guild(), state.ev, c, cand)
        frame:Hide()
        if ok then
            cal.pump(true)
            report(L["The calendar event is being linked."])
        end
        CU.refreshDialog(c)
        UI.refresh()
    end)
    d.link:ClearAllPoints(); d.link:SetPoint("BOTTOMLEFT", 24, 52)
    UI.tooltip(d.link, L["Link event"], L["Stores the link to the existing calendar event. Nothing is deleted and the event is not published a second time."])
    d.other = ctx.button(frame, L["Choose another calendar event"], 220, 0, 0, function()
        local state = CU.linkState
        if not state or #state.list < 2 then return end
        state.index = state.index % #state.list + 1
        state.chosen = true
        CU.renderLink()
    end)
    d.other:ClearAllPoints(); d.other:SetPoint("BOTTOMRIGHT", -24, 52)
    d.search = ctx.button(frame, L["Search again"], 140, 0, 0, function()
        local state = CU.linkState
        if not state then return end
        linkSearch(state, true)
        if #state.list == 0 or state.exactCount == 0 then
            -- nothing matches any more: the marker search and, only then, the republish offer
            frame:Hide()
            CU.repairEvent(state.ctx, state.ev)
            return
        end
        CU.renderLink()
    end)
    d.search:ClearAllPoints(); d.search:SetPoint("BOTTOMLEFT", 24, 18)
    d.cancel = ctx.button(frame, L["Cancel"], 110, 0, 0, function() frame:Hide() end)
    d.cancel:ClearAllPoints(); d.cancel:SetPoint("BOTTOMRIGHT", -24, 18)
    tinsert(UISpecialFrames, "ForeverGuildCalendarLink")
    return d
end

-- Opens the dialog when an existing calendar event matches. Returns true when it was opened.
function CU.openLink(ctx, ev)
    if not cal.supported() then return false end
    local state = { ctx = ctx, ev = ev }
    linkSearch(state, true)
    -- a stored link that exists in the calendar is never replaced (same-title events are only reported as possible duplicates)
    if cal.scan(ctx.guild(), ev, ctx).ownPresent then return false end
    if state.exactCount == 0 then return false end
    CU.linkState = state
    local d = CU.linkDialog or buildLinkDialog(ctx)
    d.frame:Show()
    d.frame:Raise()
    CU.renderLink()
    return true
end

-- One scrollable row per event: title, date, status, cause and action. Every row is as high as its text needs.
local ROW_RESERVE = 160
function CU.fillRows(ctx, dialog, summary)
    dialog.rows = dialog.rows or {}
    local content = dialog.rowsContent
    local width = dialog.scroll and dialog.scroll.GetWidth and dialog.scroll:GetWidth() or 0
    if not width or width < 200 then width = 572 end
    local textWidth = width - ROW_RESERVE
    local y = 0
    for index, entry in ipairs(summary.list or {}) do
        local row = dialog.rows[index]
        if not row then
            row = CreateFrame("Frame", nil, content)
            row.title = text(row, "GameFontNormalSmall", "LEFT", true)
            row.status = text(row, "GameFontHighlightSmall", "LEFT", true)
            row.cause = text(row, "GameFontHighlightSmall", "LEFT", true)
            row.cause:SetJustifyV("TOP")
            row.button = ctx.button(row, L["Repair link"], 140, 0, 0, function()
                if not row.model then return end
                if row.model.linkMode then CU.openLink(ctx, row.model.ev) else CU.repairEvent(ctx, row.model.ev) end
            end)
            row.button:ClearAllPoints()
            row.button:SetPoint("TOPRIGHT", row, "TOPRIGHT", -2, -4)
            local line = row:CreateTexture(nil, "ARTWORK")
            line:SetPoint("BOTTOMLEFT", 0, 0)
            line:SetPoint("BOTTOMRIGHT", 0, 0)
            line:SetHeight(1)
            line:SetColorTexture(.45, .31, .16, .35)
            dialog.rows[index] = row
        end
        local model = CU.rowModel(ctx, entry)
        row.model = model
        row.title:SetWidth(textWidth); row.status:SetWidth(textWidth); row.cause:SetWidth(textWidth)
        row.title:SetText(("%s  ·  %s"):format(UI.titleOf(model.ev), date("%d.%m. %H:%M", model.ev.starts or 0)))
        row.status:SetText(model.status or "")
        color(row.status, model.color)
        row.cause:SetText(((model.cause or "") .. (model.action and (" " .. model.action) or "")))
        color(row.cause, MUTED)
        local caption = model.linkMode and L["Link"] or L["Repair link"]
        row.button:SetText(caption)
        UI.tooltip(row.button, caption, model.linkMode
            and L["Stores the link to the existing calendar event. Nothing is deleted and the event is not published a second time."]
            or L["Searches the calendar for this event by its ForeverGuild marker and links it again. Only this event's link is touched; nothing is deleted."])
        -- width follows the caption (padding left and right), never wider than the reserved column
        local label = row.button.GetFontString and row.button:GetFontString()
        if label and label.GetStringWidth then
            row.button:SetWidth(math.min(148, math.max(96, math.floor((label:GetStringWidth() or 0) + 30))))
        end
        local titleH, statusH, causeH = textHeight(row.title, 12), textHeight(row.status, 12), textHeight(row.cause, 0)
        row.title:ClearAllPoints(); row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -4)
        row.status:ClearAllPoints(); row.status:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -(4 + titleH + 2))
        row.cause:ClearAllPoints(); row.cause:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -(4 + titleH + 2 + statusH + 2))
        local height = math.max(4 + titleH + 2 + statusH + 2 + causeH + 8, 40)
        row:SetHeight(height)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
        row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
        y = y + height
        row.button:SetShown(model.repair and true or false)
        row.button:SetEnabled(not ctx.inCombat() and not cal.busy())
        row:Show()
    end
    for index = #(summary.list or {}) + 1, #dialog.rows do dialog.rows[index]:Hide() end
    content:SetHeight(math.max(1, y))
    dialog.empty:SetShown(#(summary.list or {}) == 0)
end

-- Sync dialog ------------------------------------------------------------------------------------------------------------------
local ROWS = {
    { "total", "Upcoming events" }, { "synced", "Already synchronized" }, { "linkable", "To be linked" }, { "missing", "To be published" },
    { "outdated", "Update required" }, { "failed", "Failed" }, { "foreign", "Events of other organizers" },
}

-- Compact result of a run: one block instead of one chat line per event. Details are in the diagnostic log.
-- What the current write phase allows (cal.capabilities), as text for the synchronization dialog.
local CAPABILITY = { publish = "Publish missing events", read = "Read existing events", update = "Update existing events",
    import = "Import events and participants", invite = "Transfer participants", remove = "Delete events",
    status = "Pass on participant status", withdraw = "Withdraw own sign-up" }
function CU.phaseText()
    local open, locked, unsupported = cal.capabilities()
    local function join(list)
        local names = {}
        for _, key in ipairs(list) do names[#names + 1] = L[CAPABILITY[key]] end
        return table.concat(names, " · ")
    end
    local out = (L["Calendar phase %s - available: %s"]):format(cal.writePhase(), join(open))
    if #locked > 0 then out = out .. string.char(10) .. (L["Locked: %s"]):format(join(locked)) end
    if #(unsupported or {}) > 0 then
        out = out .. string.char(10) .. (L["Not offered by the game: %s"]):format(join(unsupported))
    end
    return out
end

function CU.resultText(progress)
    local summaryText = L["Published: %d · Updated: %d · Already synchronized: %d"]:format(progress.created or 0, progress.updated or 0, progress.already or 0)
        .. string.char(10) .. L["Pending: %d · No permission: %d · Failed: %d · Skipped: %d"]:format(progress.pending or 0,
            progress.locked or 0, progress.failed or 0, progress.skipped or 0)
    if (progress.imported or 0) > 0 then
        summaryText = summaryText .. string.char(10) .. (L["Imported from the calendar: %d"]):format(progress.imported)
    end
    if (cal.result.suspected or 0) > 0 then
        summaryText = summaryText .. string.char(10) .. (L["Possible duplicates (not imported): %d"]):format(cal.result.suspected)
    end
    local top, count
    for reason, number in pairs(progress.reasons or {}) do
        if not count or number > count then top, count = reason, number end
    end
    if top then summaryText = summaryText .. string.char(10) .. ("%s ×%d"):format(CU.reasonText(top) or top, count) end
    -- what was NOT done because its write phase is locked is named, so the run never looks like a complete synchronization
    local lockedKinds = {}
    for kind, number in pairs(progress.phaseLocked or cal.result.phaseLocked or {}) do
        lockedKinds[#lockedKinds + 1] = ("%s ×%d"):format(L[({ publish = "Publish missing events", update = "Update existing events",
            invite = "Transfer participants", status = "Pass on participant status" })[kind] or kind], number)
    end
    if #lockedKinds > 0 then
        table.sort(lockedKinds)
        summaryText = summaryText .. string.char(10) .. (L["Not done - locked in phase %s: %s"]):format(cal.writePhase(), table.concat(lockedKinds, " · "))
    end
    return L["Last run: %s"]:format(L[MODES[cal.result.mode] or "Single event"]) .. string.char(10) .. summaryText
end

-- Chained layout of the sync dialog: overview, notice, progress, compact result, then the scrollable event list.
function CU.layoutDialog(dialog)
    local y = 44
    local function put(label, x, gap)
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", x or 28, -y)
        local height = textHeight(label, 12)
        if height > 0 then y = y + height + (gap or 4) end
    end
    put(dialog.intro, 28, 12)
    local shown = 0
    for index = 1, #ROWS do
        if dialog.visibleRow and dialog.visibleRow[index] then
            local at = -(y + shown * 20)
            dialog.labels[index]:ClearAllPoints(); dialog.labels[index]:SetPoint("TOPLEFT", 32, at)
            dialog.values[index]:ClearAllPoints(); dialog.values[index]:SetPoint("TOPRIGHT", -32, at)
            if dialog.lines and dialog.lines[index] then
                dialog.lines[index]:ClearAllPoints()
                dialog.lines[index]:SetPoint("TOPLEFT", 28, at - 16)
                dialog.lines[index]:SetPoint("TOPRIGHT", -28, at - 16)
            end
            shown = shown + 1
        end
    end
    y = y + shown * 20 + 8
    put(dialog.notice, 28, 8)
    put(dialog.phase, 28, 8)
    if dialog.barShown then
        dialog.bar:ClearAllPoints()
        dialog.bar:SetPoint("TOPLEFT", 28, -y)
        dialog.bar:SetPoint("TOPRIGHT", -28, -y)
        y = y + 20
    end
    put(dialog.current, 28, 4)
    put(dialog.result, 28, 8)
    dialog.scroll:ClearAllPoints()
    dialog.scroll:SetPoint("TOPLEFT", 24, -(y + 4))
    dialog.scroll:SetPoint("BOTTOMRIGHT", -44, 96)
end

function CU.refreshDialog(ctx)
    local dialog = CU.dialog
    if not dialog then return end
    local guild = ctx.guild()
    local ok, why = CU.available()
    local summary = guild and cal.summary(guild, ctx.player(), ctx.clock(), ctx) or { total = 0, synced = 0, missing = 0,
        outdated = 0, failed = 0, foreign = 0, linkable = 0 }
    dialog.visibleRow = {}
    for index, row in ipairs(ROWS) do
        local value = summary[row[1]] or 0
        dialog.values[index]:SetText(tostring(value))
        color(dialog.values[index], (row[1] == "failed" and value > 0) and RED
            or ((row[1] == "outdated" or row[1] == "linkable") and value > 0) and YELLOW or LIGHT)
        local visible = (row[1] ~= "failed" and row[1] ~= "linkable") or value > 0
        dialog.visibleRow[index] = visible
        dialog.labels[index]:SetShown(visible)
        dialog.values[index]:SetShown(visible)
        if dialog.lines and dialog.lines[index] then dialog.lines[index]:SetShown(visible) end
    end
    dialog.phase:SetText(CU.phaseText())
    dialog.notice:SetText(ok and (summary.foreign > 0 and L["Events of other organizers are published by their organizers (or co-organizers)."] or "") or why)
    color(dialog.notice, ok and MUTED or RED)
    local progress = cal.progress()
    local working = progress.left > 0
    local blocked, needsClick = false, nil
    for _, job in ipairs(cal.queue) do
        if job.blocked then blocked = true end
        if job.needsClick and not needsClick then needsClick = job end
    end
    if working or progress.total > 0 then
        local done = progress.done
        dialog.bar:SetMinMaxValues(0, math.max(1, progress.total))
        dialog.bar:SetValue(math.min(progress.total, done))
        dialog.barText:SetText(L["%d of %d events"]:format(math.min(progress.total, done), progress.total))
        dialog.bar:Show()
        dialog.barText:Show()
        dialog.barShown = true
        local current = progress.current or cal.queue[1]
        dialog.current:SetText(current and current.ev and (L["Current: %s"]:format(UI.titleOf(current.ev)) .. (progress.left > 1 and
            ("  ·  " .. L["%d remaining"]:format(progress.left - (progress.current and 1 or 0))) or "")) or "")
        if not working then
            dialog.result:SetText(CU.resultText(progress))
            color(dialog.result, (progress.failed > 0 or progress.locked > 0) and RED or (progress.pending > 0 and YELLOW or GREEN))
        else
            dialog.result:SetText(needsClick and (needsClick.kind == "update"
                    and L["Updating a calendar event needs your click: the game only changes a calendar event on a mouse click."]
                    or L["Publishing needs your click: the game only saves a calendar event on a mouse click."])
                or blocked and L["The client wants another click for the next event."] or L["Working ..."])
            if needsClick then
                -- guided queue: "Event 2 of 3 - title", one click per event
                dialog.current:SetText(L["Event %d of %d - %s: %s"]:format(math.min(progress.total, progress.done + 1),
                    math.max(1, progress.total), UI.titleOf(needsClick.ev),
                    needsClick.kind == "update" and L["Update calendar event"] or L["Publish in the calendar"]))
            end
            color(dialog.result, blocked and YELLOW or LIGHT)
        end
    else
        dialog.bar:Hide(); dialog.barText:Hide(); dialog.current:SetText(""); dialog.result:SetText("")
        dialog.barShown = false
    end
    CU.fillRows(ctx, dialog, summary)
    local idle = not working or blocked
    if cal.paused then
        dialog.result:SetText(L["Synchronization paused: a calendar event disappeared after a write (%s). Nothing else is changed. Copy the diagnostics; /reload resumes."]:format(cal.paused.gone or "?"))
        color(dialog.result, RED)
    end
    dialog.all:SetEnabled(ok and idle and not ctx.inCombat() and not cal.paused)
    dialog.missing:SetEnabled(ok and idle and not ctx.inCombat() and not cal.paused)
    dialog.people:SetEnabled(ok and idle and not ctx.inCombat() and not cal.paused)
    dialog.next:SetShown(blocked)
    dialog.next:SetText(needsClick and ((L["%s - %s"]):format(UI.titleOf(needsClick.ev),
        needsClick.kind == "update" and L["Update now"] or L["Publish now"])) or L["Synchronize next event"])
    dialog.next:SetEnabled(not ctx.inCombat())
    CU.layoutDialog(dialog)
    -- the planner's overview shows the changed icons
end

local function run(ctx, mode)
    local guild = ctx.guild()
    if not guild or not ctx.ready() or ctx.inCombat() then return end
    if #cal.queue == 0 and not cal.current then cal.reset() end
    cal.plan(guild, ctx.player(), ctx.clock(), ctx, mode)
    cal.pump(true)
    CU.refreshDialog(ctx)
end

-- Read-only calendar test: shows what the client answers as copyable text (select all, Ctrl+C).
function CU.showDiagnosis(ctx)
    local box = CU.diagFrame
    if not box then
        box = CreateFrame("Frame", "ForeverGuildCalendarDiagnosis", UIParent, "BackdropTemplate")
        CU.diagFrame = box
        box:SetSize(640, 420)
        box:SetPoint("CENTER")
        box:SetFrameStrata("FULLSCREEN_DIALOG")
        box:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32, insets = { left = 8, right = 8, top = 8, bottom = 8 } })
        box.title = box:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        box.title:SetPoint("TOP", 0, -16)
        box.title:SetText(L["Calendar diagnostics (select all, then Ctrl+C)"])
        local scroll = CreateFrame("ScrollFrame", nil, box, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 20, -42)
        scroll:SetPoint("BOTTOMRIGHT", -36, 50)
        box.edit = CreateFrame("EditBox", nil, scroll)
        box.edit:SetMultiLine(true)
        box.edit:SetAutoFocus(false)
        box.edit:SetFontObject("GameFontHighlightSmall")
        box.edit:SetWidth(570)
        box.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        scroll:SetScrollChild(box.edit)
        box.close = ctx.button(box, L["Close"], 110, 0, 0, function() box:Hide() end)
        box.close:ClearAllPoints()
        box.close:SetPoint("BOTTOM", 0, 14)
        tinsert(UISpecialFrames, "ForeverGuildCalendarDiagnosis")
    end
    box.edit:SetText(L["Reading the calendar ..."])
    box:Show()
    cal.runDiagnosis(ctx.guild(), function(dump)
        box.edit:SetText(dump)
        box.edit:HighlightText()
        box.edit:SetFocus()
    end)
end

function CU.openDialog(ctx)
    if not CU.dialog then
        local frame = CreateFrame("Frame", "ForeverGuildCalendarSync", UIParent, "BackdropTemplate")
        CU.dialog = frame
        frame:SetSize(640, 700)
        frame:SetPoint("CENTER", 0, 60)
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        frame:SetToplevel(true)
        frame:EnableMouse(true)
        frame:SetClampedToScreen(true)
        local base = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
        base:SetPoint("TOPLEFT", 5, -5)
        base:SetPoint("BOTTOMRIGHT", -5, 5)
        base:SetColorTexture(.075, .055, .04, 1)
        frame:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 24,
            insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        frame.title = text(frame, "GameFontNormalLarge", "CENTER")
        frame.title:SetPoint("TOP", 0, -18)
        frame.title:SetText(L["Synchronize calendar"])
        frame.intro = text(frame, "GameFontHighlightSmall", "CENTER", true)
        frame.intro:SetPoint("TOPLEFT", 24, -44)
        frame.intro:SetWidth(584)
        frame.intro:SetText(L["Compares your upcoming ForeverGuild events with the Blizzard guild calendar. Past and cancelled events are never published."])
        frame.labels, frame.values = {}, {}
        for index, row in ipairs(ROWS) do
            local y = -92 - (index - 1) * 20
            local line = frame:CreateTexture(nil, "ARTWORK")
            line:SetPoint("TOPLEFT", 28, y - 16)
            line:SetPoint("TOPRIGHT", -28, y - 16)
            line:SetHeight(1)
            line:SetColorTexture(.45, .31, .16, .5)
            frame.lines = frame.lines or {}
            frame.lines[index] = line
            frame.labels[index] = text(frame, "GameFontHighlight")
            frame.labels[index]:SetPoint("TOPLEFT", 32, y)
            frame.labels[index]:SetText(L[row[2]])
            frame.values[index] = text(frame, "GameFontNormal", "RIGHT")
            frame.values[index]:SetPoint("TOPRIGHT", -32, y)
        end
        frame.notice = text(frame, "GameFontHighlightSmall", "LEFT", true)
        frame.notice:SetPoint("TOPLEFT", 28, -222)
        frame.notice:SetWidth(584)
        frame.phase = text(frame, "GameFontNormalSmall", "LEFT", true)
        frame.phase:SetPoint("TOPLEFT", 28, -236)
        frame.phase:SetWidth(584)
        color(frame.phase, YELLOW)
        frame.bar = CreateFrame("StatusBar", nil, frame)
        frame.bar:SetPoint("TOPLEFT", 28, -250)
        frame.bar:SetPoint("TOPRIGHT", -28, -250)
        frame.bar:SetHeight(14)
        frame.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        frame.bar:SetStatusBarColor(.85, .62, .2)
        local track = frame.bar:CreateTexture(nil, "BACKGROUND")
        track:SetAllPoints()
        track:SetColorTexture(0, 0, 0, .55)
        frame.barText = text(frame.bar, "GameFontHighlightSmall", "CENTER")
        frame.barText:SetPoint("CENTER")
        frame.current = text(frame, "GameFontHighlightSmall", "LEFT", true)
        frame.current:SetPoint("TOPLEFT", 28, -270)
        frame.current:SetWidth(584)
        frame.result = text(frame, "GameFontHighlightSmall", "LEFT", true)
        frame.result:SetPoint("TOPLEFT", 28, -288)
        frame.result:SetWidth(584)
        -- one scrollable row per event: title, date, status, cause, action and (for not-found links) the repair button
        local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 24, -332)
        scroll:SetPoint("BOTTOMRIGHT", -44, 96)
        local rowsContent = CreateFrame("Frame", nil, scroll)
        rowsContent:SetSize(380, 1)
        scroll:SetScrollChild(rowsContent)
        scroll:SetScript("OnSizeChanged", function(_, width) if width and width > 0 then rowsContent:SetWidth(width) end end)
        frame.scroll, frame.rowsContent = scroll, rowsContent
        frame.empty = text(frame, "GameFontHighlightSmall", "CENTER", true)
        frame.empty:SetPoint("CENTER", scroll, "CENTER", 0, 0)
        frame.empty:SetText(L["No upcoming events."])
        frame.all = ctx.button(frame, L["Synchronize all"], 140, 0, 0, function() run(ctx, "all") end)
        frame.all:ClearAllPoints()
        frame.all:SetPoint("BOTTOMLEFT", 24, 52)
        frame.missing = ctx.button(frame, L["Publish missing only"], 150, 0, 0, function() run(ctx, "missing") end)
        frame.missing:ClearAllPoints()
        frame.missing:SetPoint("LEFT", frame.all, "RIGHT", 8, 0)
        frame.people = ctx.button(frame, L["Import from calendar"], 140, 0, 0, function() run(ctx, "participants") end)
        frame.people:ClearAllPoints()
        frame.people:SetPoint("LEFT", frame.missing, "RIGHT", 8, 0)
        frame.next = ctx.button(frame, L["Synchronize next event"], 200, 0, 0, function()
            cal.pump(true)
            CU.refreshDialog(ctx)
        end)
        frame.next:ClearAllPoints()
        frame.next:SetPoint("BOTTOMLEFT", 24, 18)
        frame.diag = ctx.button(frame, L["Copy diagnostics"], 140, 0, 0, function() CU.showDiagnosis(ctx) end)
        frame.diag:ClearAllPoints()
        frame.diag:SetPoint("BOTTOMRIGHT", -144, 18)
        UI.tooltip(frame.diag, L["Copy diagnostics"], L["Reads the calendar state (nothing is created, changed or removed) and shows it as text you can copy."])
        frame.close = ctx.button(frame, L["Close"], 110, 0, 0, function() frame:Hide() end)
        frame.close:ClearAllPoints()
        frame.close:SetPoint("BOTTOMRIGHT", -24, 18)
        UI.tooltip(frame.all, L["Synchronize all"], L["Publishes missing events (one click each), reads the sign-ups of your linked events. Updating, transferring participants and deleting stay locked until their phase is released."])
        UI.tooltip(frame.missing, L["Publish missing only"], L["Only events that have no calendar entry yet are published."])
        UI.tooltip(frame.people, L["Import from calendar"], L["Takes guild events that were created in the Blizzard calendar into ForeverGuild and reads sign-ups, tentative answers and declines of the linked events. Nothing is written to the calendar."])
        tinsert(UISpecialFrames, "ForeverGuildCalendarSync")
        frame:SetScript("OnShow", function() CU.refreshDialog(ctx) end)
    end
    CU.dialog:Show()
    CU.dialog:Raise()
    CU.refreshDialog(ctx)
end

-- The planner's button, next to the existing sync button.
function CU.buildButton(view, ctx)
    local button = ctx.button(view, "|T" .. UI.ICONS.date .. ":16|t " .. L["Sync calendar"], 150, 0, 0, function() CU.openDialog(ctx) end)
    button:ClearAllPoints()
    button:SetPoint("RIGHT", view.sync, "LEFT", -6, 0)
    button:SetHeight(28)
    UI.tooltip(button, L["Sync calendar"], L["Publishes your upcoming events in the Blizzard guild calendar and reads sign-ups back."])
    view.calendarSync = button
    return button
end

-- Participant dialog -------------------------------------------------------------------------------------------------------------
local ROWS_SHOWN = 12
local classLabels

local function classList()
    if classLabels then return classLabels end
    classLabels = { { "", L["All classes"] } }
    if CLASS_SORT_ORDER and LOCALIZED_CLASS_NAMES_MALE then
        for _, key in ipairs(CLASS_SORT_ORDER) do classLabels[#classLabels + 1] = { key, LOCALIZED_CLASS_NAMES_MALE[key] or key } end
    end
    return classLabels
end

local function memberRoles(ctx, name)
    for _, entry in ipairs(ctx.members()) do if entry.name == name then return entry.roles or "" end end
    return ""
end

function CU.filterMembers(ctx, ev, filters)
    local list = {}
    local present = {}
    for _, entry in ipairs(events.roster(ev).entries) do
        if entry.status ~= "out" and entry.status ~= "rejected" then present[entry.name] = entry.status end
    end
    local search = filters.text and ctx.lower(filters.text) or ""
    for _, member in ipairs(ctx.members()) do
        local name = member.name
        local isOwner = events.same(name, ev.owner)
        local ok = not isOwner
        local shown = ctx.lower(member.displayName or "")
        if ok and search ~= "" and not shown:find(search, 1, true) then ok = false end
        if ok and filters.class ~= "" and member.class ~= filters.class then ok = false end
        if ok and filters.role ~= "" and not (member.roles or ""):find(filters.role, 1, true) then ok = false end
        if ok and filters.minLevel and (member.level or 0) < filters.minLevel then ok = false end
        if ok and filters.online and not member.online then ok = false end
        if ok then
            local copy = {}
            for key, value in pairs(member) do copy[key] = value end
            copy.present = present[name]
            list[#list + 1] = copy
        end
    end
    table.sort(list, function(a, b)
        if (a.present ~= nil) ~= (b.present ~= nil) then return b.present ~= nil end
        if a.online ~= b.online then return a.online end
        return ctx.lower(a.displayName or "") < ctx.lower(b.displayName or "")
    end)
    return list
end

-- The decision an entry action writes: code and role; nil role keeps the member's known role.
local ACTIONS = { direct = "C", tentative = "T", bench = "W" }

function CU.addPlayers(ctx, ev, names, action, role)
    local now = ctx.clock()
    local added, skipped, invited = 0, 0, {}
    for _, name in ipairs(names) do
        local code = ACTIONS[action]
        if code then
            local pick = role
            if ev.slots then
                pick = pick or freeRole(ev, memberRoles(ctx, name))
                if code == "C" and (not pick or events.free(ev, events.roster(ev).counts, pick) < 1) then code = "W" end
                pick = pick or "D"
            else
                pick = nil
            end
            local decision = events.decide(ev, name, code, pick, now)
            if decision then
                decision.manual = true
                if ctx.send(events.decisionPacket(ev, name, decision)) then decision.pending = nil end
                added = added + 1
            else
                skipped = skipped + 1
            end
        end
        local member = ctx.member(name)
        invited[#invited + 1] = (member and member.target) or ctx.displayName(name)
    end
    local guild = ctx.guild()
    local link = cal.link(guild, ev)
    if link and link.state == "synced" and UI.setting("calSync") and (action == "invite" or ACTIONS[action]) then
        cal.invite(guild, ev, ctx, invited, true)
        cal.pump(true)
    end
    UI.refresh()
    return added, skipped
end

function CU.openParticipants(ctx, ev)
    if ctx.inCombat() or not events.mayManage(ev, ctx.player()) then return end
    local dialog = CU.people
    if not dialog then
        dialog = CreateFrame("Frame", "ForeverGuildAddParticipants", UIParent, "BackdropTemplate")
        CU.people = dialog
        dialog:SetSize(640, 520)
        dialog:SetPoint("CENTER", 0, 30)
        dialog:SetFrameStrata("FULLSCREEN_DIALOG")
        dialog:SetToplevel(true)
        dialog:EnableMouse(true)
        dialog:SetClampedToScreen(true)
        local base = dialog:CreateTexture(nil, "BACKGROUND", nil, -8)
        base:SetPoint("TOPLEFT", 5, -5)
        base:SetPoint("BOTTOMRIGHT", -5, 5)
        base:SetColorTexture(.075, .055, .04, 1)
        dialog:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 24,
            insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        dialog.title = text(dialog, "GameFontNormalLarge", "CENTER")
        dialog.title:SetPoint("TOP", 0, -18)
        dialog.title:SetText(L["Add participants"])
        dialog.filters = { text = "", class = "", role = "", online = false }
        dialog.selected = {}
        local dropdown = addon.recipeFinder.widgets.dropdown
        dialog.search = CreateFrame("EditBox", nil, dialog, "SearchBoxTemplate")
        dialog.search:SetSize(170, 22)
        dialog.search:SetPoint("TOPLEFT", 26, -48)
        dialog.search:SetAutoFocus(false)
        dialog.search:SetMaxLetters(40)
        dialog.search:HookScript("OnTextChanged", function(self) dialog.filters.text = self:GetText(); dialog.Render() end)
        dialog.class = dropdown(dialog, 130, classList, function() return dialog.filters.class end,
            function(value) dialog.filters.class = value; dialog.Render() end)
        dialog.class:SetPoint("LEFT", dialog.search, "RIGHT", 8, 0)
        dialog.role = dropdown(dialog, 110, function()
            return { { "", L["All roles"] }, { "T", L["Tank"] }, { "H", L["Healer"] }, { "D", L["DPS"] } }
        end, function() return dialog.filters.role end, function(value) dialog.filters.role = value; dialog.Render() end)
        dialog.role:SetPoint("LEFT", dialog.class, "RIGHT", 4, 0)
        dialog.level = CreateFrame("EditBox", nil, dialog, "InputBoxTemplate")
        dialog.level:SetSize(34, 20)
        dialog.level:SetPoint("LEFT", dialog.role, "RIGHT", 20, 2)
        dialog.level:SetAutoFocus(false)
        dialog.level:SetNumeric(true)
        dialog.level:SetMaxLetters(2)
        dialog.level:HookScript("OnTextChanged", function(self) dialog.filters.minLevel = tonumber(self:GetText()); dialog.Render() end)
        dialog.levelLabel = text(dialog, "GameFontHighlightSmall")
        dialog.levelLabel:SetPoint("BOTTOMLEFT", dialog.level, "TOPLEFT", -4, 1)
        dialog.levelLabel:SetText(L["Min. level"])
        dialog.online = CreateFrame("CheckButton", nil, dialog, "UICheckButtonTemplate")
        dialog.online:SetSize(24, 24)
        dialog.online:SetPoint("LEFT", dialog.level, "RIGHT", 6, -1)
        dialog.online:SetScript("OnClick", function(self) dialog.filters.online = self:GetChecked() and true or false; dialog.Render() end)
        dialog.onlineLabel = text(dialog.online, "GameFontHighlightSmall")
        dialog.onlineLabel:SetPoint("LEFT", dialog.online, "RIGHT", 0, 0)
        dialog.onlineLabel:SetText(L["Online"])
        -- header and rows
        dialog.head = text(dialog, "GameFontNormalSmall")
        dialog.head:SetPoint("TOPLEFT", 52, -84)
        dialog.head:SetText(L["Character"])
        dialog.headLevel = text(dialog, "GameFontNormalSmall", "RIGHT")
        dialog.headLevel:SetPoint("TOPRIGHT", -300, -84)
        dialog.headLevel:SetText(L["Level"])
        dialog.headRole = text(dialog, "GameFontNormalSmall")
        dialog.headRole:SetPoint("TOPLEFT", dialog, "TOPRIGHT", -285, -84)
        dialog.headRole:SetText(L["Role · Specialization"])
        dialog.scroll = CreateFrame("ScrollFrame", nil, dialog, "FauxScrollFrameTemplate")
        dialog.scroll:SetPoint("TOPLEFT", 22, -100)
        dialog.scroll:SetPoint("BOTTOMRIGHT", -38, 148)
        dialog.rows = {}
        for index = 1, ROWS_SHOWN do
            local row = CreateFrame("Button", nil, dialog)
            row:SetHeight(24)
            row:SetPoint("TOPLEFT", dialog.scroll, "TOPLEFT", 0, -(index - 1) * 24)
            row:SetPoint("RIGHT", dialog.scroll, "RIGHT", 0, 0)
            row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            row:GetHighlightTexture():SetAlpha(.3)
            row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
            row.check:SetSize(22, 22)
            row.check:SetPoint("LEFT", 0, 0)
            row.class = row:CreateTexture(nil, "ARTWORK")
            row.class:SetSize(18, 18)
            row.class:SetPoint("LEFT", row.check, "RIGHT", 2, 0)
            row.name = text(row, "GameFontHighlight")
            row.name:SetPoint("LEFT", row.class, "RIGHT", 6, 0)
            row.name:SetWidth(190)
            row.level = text(row, "GameFontHighlightSmall", "RIGHT")
            row.level:SetPoint("LEFT", row.name, "RIGHT", 4, 0)
            row.level:SetWidth(30)
            row.roleText = text(row, "GameFontHighlightSmall")
            row.roleText:SetPoint("LEFT", row.level, "RIGHT", 18, 0)
            row.roleText:SetPoint("RIGHT", -70, 0)
            row.state = text(row, "GameFontHighlightSmall", "RIGHT")
            row.state:SetPoint("RIGHT", -2, 0)
            row.check:SetScript("OnClick", function(self)
                if row.member and not row.member.present then dialog.selected[row.member.name] = self:GetChecked() or nil end
                dialog.UpdateButtons()
            end)
            row:SetScript("OnClick", function() if row.member and not row.member.present then row.check:Click() end end)
            dialog.rows[index] = row
        end
        dialog.scroll:SetScript("OnVerticalScroll", function(self, offset)
            FauxScrollFrame_OnVerticalScroll(self, offset, 24, dialog.Render)
        end)
        -- role for the entry, actions
        dialog.roleLabel = text(dialog, "GameFontHighlightSmall")
        dialog.roleLabel:SetPoint("BOTTOMLEFT", 26, 118)
        dialog.roleLabel:SetText(L["Role of the entry"])
        dialog.entryRole = ""
        dialog.rolePick = dropdown(dialog, 190, function()
            return { { "", L["Known role (automatic)"] }, { "T", L["Tank"] }, { "H", L["Healer"] }, { "D", L["DPS"] } }
        end, function() return dialog.entryRole end, function(value) dialog.entryRole = value end)
        dialog.rolePick:SetPoint("LEFT", dialog.roleLabel, "RIGHT", 6, -2)
        dialog.count = text(dialog, "GameFontNormal", "RIGHT")
        dialog.count:SetPoint("BOTTOMRIGHT", -30, 120)
        local function pick(action)
            local names = {}
            for name in pairs(dialog.selected) do names[#names + 1] = name end
            if #names == 0 then return end
            local current = dialog.ev
            local role = dialog.entryRole ~= "" and dialog.entryRole or nil
            if action == "invite" then
                local guild = ctx.guild()
                local link = cal.link(guild, current)
                if link and link.state == "synced" then
                    local targets = {}
                    for _, name in ipairs(names) do
                        local member = ctx.member(name)
                        targets[#targets + 1] = (member and member.target) or ctx.displayName(name)
                    end
                    local queued, why = cal.invite(guild, current, ctx, targets, true)
                    if not queued and why == "refused" then
                        report(L["The calendar refuses explicit invitations to guild events (answered by the server). Participants stay in ForeverGuild; members sign up in the Blizzard calendar themselves."])
                    end
                    cal.pump(true)
                end
            else
                CU.addPlayers(ctx, current, names, action, role)
            end
            dialog.selected = {}
            dialog.Render()
        end
        dialog.invite = ctx.button(dialog, L["Invite"], 120, 0, 0, function() pick("invite") end)
        dialog.direct = ctx.button(dialog, L["Enter directly"], 130, 0, 0, function() pick("direct") end)
        dialog.tentative = ctx.button(dialog, L["Enter tentatively"], 140, 0, 0, function() pick("tentative") end)
        dialog.bench = ctx.button(dialog, L["Reserve bench"], 120, 0, 0, function() pick("bench") end)
        dialog.invite:ClearAllPoints(); dialog.invite:SetPoint("BOTTOMLEFT", 24, 80)
        dialog.direct:ClearAllPoints(); dialog.direct:SetPoint("LEFT", dialog.invite, "RIGHT", 6, 0)
        dialog.tentative:ClearAllPoints(); dialog.tentative:SetPoint("LEFT", dialog.direct, "RIGHT", 6, 0)
        dialog.bench:ClearAllPoints(); dialog.bench:SetPoint("LEFT", dialog.tentative, "RIGHT", 6, 0)
        UI.tooltip(dialog.invite, L["Invite"], L["Sends a calendar invitation; the player answers himself. Needs a published event."])
        UI.tooltip(dialog.direct, L["Enter directly"], L["The player is planned by you, without his own sign-up. Shown as entered by the organizer."])
        UI.tooltip(dialog.tentative, L["Enter tentatively"], L["The player is planned as an unconfirmed participant."])
        UI.tooltip(dialog.bench, L["Reserve bench"], L["The player is planned as a substitute on the waitlist."])
        dialog.hint = text(dialog, "GameFontHighlightSmall", "LEFT", true)
        dialog.hint:SetPoint("BOTTOMLEFT", 26, 48)
        dialog.hint:SetPoint("RIGHT", -30, 0)
        dialog.hint:SetText(L["Members of partner guilds are not part of the guild roster; they stay with the partner function of the event."])
        dialog.close = ctx.button(dialog, L["Close"], 110, 0, 0, function() dialog:Hide() end)
        dialog.close:ClearAllPoints()
        dialog.close:SetPoint("BOTTOMRIGHT", -24, 14)
        tinsert(UISpecialFrames, "ForeverGuildAddParticipants")
        dialog.UpdateButtons = function()
            local count = 0
            for _ in pairs(dialog.selected) do count = count + 1 end
            dialog.count:SetText(count > 0 and L["%d selected"]:format(count) or "")
            dialog.direct:SetEnabled(count > 0)
            dialog.tentative:SetEnabled(count > 0)
            dialog.bench:SetEnabled(count > 0)
            local link = cal.link(ctx.guild(), dialog.ev)
            dialog.invite:SetEnabled(count > 0 and link ~= nil and link.state == "synced" and CU.available())
        end
        dialog.Render = function()
            if not dialog.ev then return end
            local list = CU.filterMembers(ctx, dialog.ev, dialog.filters)
            dialog.list = list
            FauxScrollFrame_Update(dialog.scroll, #list, ROWS_SHOWN, 24)
            local offset = FauxScrollFrame_GetOffset(dialog.scroll)
            for index, row in ipairs(dialog.rows) do
                local member = list[offset + index]
                row.member = member
                row:SetShown(member ~= nil)
                if member then
                    UI.classIcon(row.class, member.class)
                    row.name:SetText(member.displayName or "?")
                    local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.class]
                    if c then row.name:SetTextColor(c.r, c.g, c.b) else color(row.name, LIGHT) end
                    row.level:SetText(tostring(member.level or ""))
                    local parts = {}
                    for role in (member.roles or ""):gmatch("[THD]") do parts[#parts + 1] = L[UI.ROLE_NAMES[role]] end
                    local summary = table.concat(parts, "/")
                    if member.spec and member.spec ~= "" then summary = summary .. (summary ~= "" and " · " or "") .. member.spec end
                    row.roleText:SetText(summary ~= "" and summary or "–")
                    if member.present then
                        row.state:SetText(L["Already added"])
                        color(row.state, GREEN)
                    else
                        row.state:SetText(member.online and L["Online"] or L["Offline"])
                        color(row.state, member.online and GREEN or MUTED)
                    end
                    row.check:SetShown(not member.present)
                    row.check:SetChecked(dialog.selected[member.name] and true or false)
                end
            end
            dialog.UpdateButtons()
        end
    end
    dialog.ev = ev
    dialog.selected = {}
    dialog.title:SetText(L["Add participants"] .. " · " .. UI.titleOf(ev))
    dialog:Show()
    dialog:Raise()
    dialog.Render()
end

-- Member information in the participant list ----------------------------------------------------------------------------------
function CU.memberTooltipLine(entry)
    if entry and entry.decision and not entry.signup and entry.status ~= "out" then
        GameTooltip:AddLine(L["Entered by the organizer – no personal sign-up of the player."], .95, .8, .45, true)
    end
end

-- Menu entries for a participant (organizer) ---------------------------------------------------------------------------------------
function CU.memberEntries(ctx, ev, entry, add)
    if not (ev.kind == "event" and events.mayManage(ev, ctx.player())) or events.same(entry.name, ev.owner) then return end
    if entry.status == "out" or entry.status == "rejected" then return end
    if events.same(ev.owner, ctx.player()) then
        local coorg = false
        for _, other in ipairs(ev.coorg or {}) do if events.same(other, entry.name) then coorg = true end end
        if coorg then
            add(L["Remove co-organizer"], function() CU.setCoorganizer(ctx, ev, entry.name, false) end, UI.ICONS.people)
        elseif #(ev.coorg or {}) < 3 then
            add(L["Appoint as co-organizer"], function() CU.setCoorganizer(ctx, ev, entry.name, true) end, UI.ICONS.people)
        end
    end
end

function CU.setCoorganizer(ctx, ev, name, on)
    local fields = events.copyFields(ev)
    local list = {}
    for _, other in ipairs(fields.coorg or {}) do if not events.same(other, name) then list[#list + 1] = other end end
    if on then list[#list + 1] = name end
    fields.coorg = #list > 0 and list or nil
    if events.edit(ev, fields, ctx.clock()) then UI.sendEvent(ctx, ev) end
end

-- Own participation of the organizer ----------------------------------------------------------------------------------------------
function CU.ownerEntry(ctx, ev, add)
    if ev.kind ~= "event" or not events.same(ev.owner, ctx.player()) then return end
    local out = ev.ownerOut
    add(out and L["Enter myself as participant"] or L["Remove myself as participant"], function()
        if events.setOwnerIn(ev, out and true or false) then UI.sendEvent(ctx, ev) end
    end, UI.ICONS.signup)
end

-- Settings ----------------------------------------------------------------------------------------------------------------------------
function CU.registerSettings(S, _ctx)
    S.page("calendar", "guild", "Calendar integration")
    local function option(key, label, desc)
        S.add({ page = "calendar", kind = "check", label = label, desc = desc, scope = "account", default = DEFAULTS[key],
            keywords = "kalender calendar blizzard",
            get = function() return UI.setting(key) end,
            set = function(value) UI.set(key, value); UI.refresh() end })
    end
    option("calEnabled", L["Use the Blizzard calendar"], L["Connects the event planner with the guild calendar of the game. Switching it off never deletes calendar events."])
    option("calPublish", L["Publish new events in the Blizzard calendar"], L["Preselects the option when you create an event."])
    option("calImport", L["Import guild events from the Blizzard calendar"], L["Guild events that were created in the Blizzard calendar appear in Groups & Events. Nothing is written to the calendar and nothing is sent to the guild for them."])
    option("calSync", L["Synchronize sign-ups automatically"], L["Takes sign-ups, tentative answers and declines from the calendar and passes your own answers on."])
    option("calUpdate", L["Update linked events automatically"], L["Changes you make to a linked event are sent to the calendar; a title or time changed in the calendar is taken over when ForeverGuild did not change the event."])
    option("calIcons", L["Show the calendar status in the event overview"], L["A small calendar symbol with a coloured dot at every event."])
    option("calSelf", L["Enter me as participant at my own events"], L["Preselects the option when you create an event."])
    option("calErrors", L["Report synchronization errors"], L["A line in your own chat window when the calendar refuses something."])
end

return CU
