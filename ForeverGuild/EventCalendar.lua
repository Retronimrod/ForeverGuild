local _, addon = ...
-- Blizzard calendar integration of the event planner (0.9.72).
--
-- ForeverGuild keeps its own event data (Events.lua); this module only LINKS an event to a native guild
-- sign-up event of the game calendar (C_Calendar) and moves data between the two. There is no second event
-- database: a link is { eventID, state, sig, rev, ... } per event id, kept next to the events in
-- ForeverGuildEvents[guild].cal.
--
-- Facts about the WoW Forever calendar API this module relies on (wowaddons.gg/forever-api/C_Calendar):
--   * CreateGuildSignUpEvent + EventSet* + AddEvent create an event, OpenEvent + EventSet* + UpdateEvent change it,
--     RemoveEvent deletes the opened one, EventInvite(name) invites, EventSignUp/EventTentative/EventDecline
--     answer for the own character, GetNumInvites/EventGetInvite read the sign-ups of the opened event.
--   * CalendarDayEvent/CalendarGuildEventInfo carry an eventID; GetEventIndexInfo(eventID) turns it into the
--     (offsetMonths, monthDay, eventIndex) that OpenEvent needs. Index based access itself is not stable.
--   * The documentation names no protected / hardware event / combat restriction and no numeric limits. Every
--     call is therefore made inside pcall, never during combat lockdown, and a refused write leaves the job
--     "blocked" until the next click on the sync dialog (no workaround, no automation of protected actions).
--   * The creator's description is the one place that survives everything, so every published event carries
--     the marker "FG:<event id>" at the end of its description. Identity is (eventID, marker); title and time
--     alone never identify an event.
-- Nothing here was verified in the real client; see the ingame test sheet in the release notes.
local events = addon.events
local cal = {}
addon.eventCalendar = cal

cal.MARK = "FG:"
cal.TIMEOUT = 8              -- seconds to wait for an answer of the calendar
cal.MAX_TRIES = 3            -- attempts per event and sync before it is reported as failed
cal.OPEN_MAX = 8             -- candidates that are opened to find the marker
cal.IMPORT_EVERY = 90        -- seconds between two automatic reads of the same event
cal.AUTO_MAX = 6             -- events read per automatic run
cal.DESC_MAX = 255
cal.TITLE_MAX = 31           -- the client's own edit box limits the title to 31 characters
cal.NATIVE_EVERY = 300       -- seconds between two searches for native guild events that ForeverGuild does not know yet
cal.NATIVE_REFRESH = 300     -- seconds between two reads of an imported event (participants, title, time)
cal.NATIVE_MAX = 6           -- native events opened per automatic run (the rest follows with the next run)
cal.NATIVE_MONTHS = 2        -- months ahead that are searched day by day (ForeverGuild accepts events 60 days ahead)
cal.NATIVE_TRIES = 3         -- reads of one native event that ended without a result before it is left alone
-- The calendar invites every guild member to sign up for a guild event by itself. The client's own text for the refusal of an
-- explicit invitation (GlobalStrings CALENDAR_ERROR_NO_COMMUNITY_INVITES, build 71309) is "Members are automatically invited
-- to sign up for this event." ForeverGuild therefore does not send invitations to guild events (EventInvite stays in the
-- code for other event types, but cal.invite refuses while this flag is set).
cal.NATIVE_AUTO_INVITE = true

-- 0.9.89: organizer status (EventSetInviteStatus) and the withdrawal of an own sign-up (RemoveEvent). Source of build 71309
-- (Blizzard_Calendar): the organizer's context menu in the edit frame offers EventGetStatusOptions(inviteIndex) and calls
-- EventSetInviteStatus(inviteIndex, status) for an EXISTING invite entry; a guild SIGN-UP event only has entries for the creator and
-- for members that signed up (real client data of 0.9.88: three events, invite list = the creator only). "Remove sign-up" of the
-- view frame is C_Calendar.RemoveEvent() - the same function deletes an event for its creator, so it is only called for a verified
-- own, non-creator sign-up (see withdrawGuard).
cal.STATUS_MAX = 8           -- native status changes per job (indices are re-read before every call)
cal.STATUS_RETRY = 1800      -- seconds before an organizer status that the calendar did not take is tried again (same decision)
cal.FAST_REFRESH = 60        -- seconds between two reads of an event after the calendar announced a change of its event list
-- Native names of the new writes. The alias keeps the phase rule of the old names (EventSet* = phase B/C) away from them.
local ALIAS = { RemoveSignup = "RemoveEvent", SetInviteStatus = "EventSetInviteStatus" }
-- Enum.CalendarStatus (build 71309): Invited 0, Available 1, Declined 2, Confirmed 3, Out 4, Standby 5, Signedup 6, NotSignedup 7, Tentative 8
local ST = { invited = 0, available = 1, declined = 2, confirmed = 3, out = 4, standby = 5, signedup = 6, notsignedup = 7, tentative = 8 }
cal.ST = ST
-- native status that ForeverGuild asks for an organizer decision, and the native statuses it may be set FROM (never over a
-- decline, a withdrawal or a player's own "tentative" with a confirmation)
local WANT_OF = { C = ST.confirmed, W = ST.standby }
local WANT_FROM = { C = { [ST.signedup] = true, [ST.available] = true, [ST.standby] = true },
    W = { [ST.signedup] = true, [ST.available] = true, [ST.confirmed] = true, [ST.tentative] = true } }
local ACTIVE = { [ST.available] = true, [ST.confirmed] = true, [ST.standby] = true, [ST.signedup] = true, [ST.tentative] = true }

-- Settings are owned by the UI (EventsUI.lua); a missing provider means "default on".
cal.setting = function() return true end
cal.now = function() return GetServerTime and GetServerTime() or time() end
cal.inCombat = function() return InCombatLockdown and InCombatLockdown() or false end
cal.after = function(seconds, func) if C_Timer and C_Timer.After then C_Timer.After(seconds, func) end end

-- Write phases (0.9.85). Native calendar WRITES are released phase by phase, each only after its client acceptance:
--   A read only (default)  B publish new events  C update an existing event  D participants (invite / own sign-up)
-- Deleting native events is not available in any phase. Reading (search, link, participant import) is always allowed.
-- The phase is a player setting (/fguild calwrite A|B|C|D); a missing provider means "A".
cal.phaseSetting = function() return "A" end      -- the UI provides the player setting (default B since 0.9.85)
local PHASE_RANK = { A = 0, B = 1, C = 2, D = 3 }
function cal.writePhase()
    local phase = cal.phaseSetting()
    return PHASE_RANK[phase] and phase or "A"
end
-- Phase that a native write needs. nil = never allowed. existing: the write targets an already existing event.
local function phaseNeeded(name, existing)
    if name == "RemoveEvent" then return nil end
    if name == "RemoveSignup" or name == "SetInviteStatus" then return "D" end   -- guarded participant writes (0.9.89), see withdrawGuard / PHASES.statusFound
    if name == "CreateGuildSignUpEvent" or name == "AddEvent" then return "B" end
    if name == "UpdateEvent" then return "C" end
    if name:sub(1, 8) == "EventSet" then return existing and "C" or "B" end
    return "D"                                          -- EventInvite, EventSignUp, EventTentative, EventDecline
end
function cal.writeAllowed(name, existing)
    local need = phaseNeeded(name, existing)
    return need ~= nil and PHASE_RANK[cal.writePhase()] >= PHASE_RANK[need], need
end
-- What the current phase allows, for the synchronization dialog: lists of capability keys.
cal.CAPABILITIES = { { "publish", "CreateGuildSignUpEvent" }, { "read", false }, { "update", "UpdateEvent" }, { "import", false },
    { "invite", "EventInvite" }, { "status", "SetInviteStatus" }, { "withdraw", "RemoveSignup" }, { "remove", "RemoveEvent" } }
function cal.capabilities()
    local open, locked, unsupported = {}, {}, {}
    for _, entry in ipairs(cal.CAPABILITIES) do
        local allowed = entry[2] == false or cal.writeAllowed(entry[2], entry[1] ~= "publish")
        if entry[1] == "invite" and cal.NATIVE_AUTO_INVITE then unsupported[#unsupported + 1] = entry[1]     -- the calendar invites members itself
        elseif allowed then open[#open + 1] = entry[1] else locked[#locked + 1] = entry[1] end
    end
    return open, locked, unsupported
end
-- The integration switched off: nothing is started or continued.
function cal.disabled() return not cal.setting("enabled") end

local function api() return _G.C_Calendar end
local function idOf(ev) return ev.id or events.id(ev.owner, ev.token) end

local NEEDED = { "CreateGuildSignUpEvent", "AddEvent", "UpdateEvent", "RemoveEvent", "OpenEvent", "GetEventInfo",
    "EventSetTitle", "EventSetDescription", "EventSetDate", "EventSetTime", "EventSetType", "GetNumGuildEvents",
    "GetGuildEventInfo", "GetEventIndexInfo", "OpenCalendar", "GetNumInvites", "EventGetInvite", "CanAddEvent" }

-- Is the calendar API of this client complete? Returns true or false, name of the first missing function.
function cal.supported()
    local C = api()
    if type(C) ~= "table" then return false, "C_Calendar" end
    for _, name in ipairs(NEEDED) do
        if type(C[name]) ~= "function" then return false, name end
    end
    return true
end

-- Time -------------------------------------------------------------------------------------------------------------
-- The calendar speaks server time as calendar fields; ForeverGuild stores Unix seconds (GetServerTime). The offset
-- between the two is read from the client once per call (it cannot be assumed to be 0 or the local time zone).

local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function civilFromDays(z)
    z = z + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp + (mp < 10 and 3 or -9)
    if m <= 2 then y = y + 1 end
    return y, m, d
end

-- Calendar fields read as if they were UTC (no time zone involved).
function cal.fieldsToSeconds(year, month, day, hour, minute)
    return daysFromCivil(year, month, day) * 86400 + (hour or 0) * 3600 + (minute or 0) * 60
end

function cal.secondsToFields(seconds)
    local days = math.floor(seconds / 86400)
    local rest = seconds - days * 86400
    local y, m, d = civilFromDays(days)
    return { year = y, month = m, monthDay = d, hour = math.floor(rest / 3600), minute = math.floor(rest % 3600 / 60) }
end

-- Offset (seconds) to add to a Unix time to get the server's calendar fields; rounded to 15 minutes.
-- Returns nil when the client does not tell the current calendar time.
function cal.serverOffset()
    local source = _G.C_DateAndTime
    local current = source and source.GetCurrentCalendarTime and source.GetCurrentCalendarTime()
    if type(current) ~= "table" or not current.year then return nil end
    local server = cal.now()
    local raw = cal.fieldsToSeconds(current.year, current.month, current.monthDay, current.hour, current.minute) - server
    return math.floor(raw / 900 + 0.5) * 900
end

function cal.toCalendar(seconds, offset)
    return cal.secondsToFields(seconds + (offset or 0))
end

function cal.fromCalendar(fields, offset)
    return cal.fieldsToSeconds(fields.year, fields.month, fields.monthDay, fields.hour, fields.minute) - (offset or 0)
end

-- Content -------------------------------------------------------------------------------------------------------------
-- ForeverGuild activity -> Enum.CalendarEventType (Raid 0, Dungeon 1, PvP 2, Meeting 3, Other 4).
local TYPE_OF = { dungeon = 1, raid = 0, worldboss = 0, pvp = 2, guild = 3 }
function cal.typeOf(ev) return TYPE_OF[ev.cat or ""] or 4 end

-- The marker is the only durable proof that a native event belongs to a ForeverGuild event, so it stays; it is kept
-- short ("FG:<character part of the GUID>/<token>") and sits compactly on the last line. The long form of earlier
-- versions ("FG:Player-6941-...") is still recognized, so events published by 0.9.72/0.9.73 keep their link.
function cal.shortId(id)
    return (tostring(id):gsub("^Player%-%d+%-", ""))
end
function cal.marker(ev) return cal.MARK .. cal.shortId(idOf(ev)) end
function cal.legacyMarker(ev) return cal.MARK .. idOf(ev) end

-- Which event id does a description carry? Returns the marker text without "FG:" or nil.
function cal.markerIn(description)
    if type(description) ~= "string" then return nil end
    return description:match(cal.MARK:gsub("%p", "%%%0") .. "(%S+)%s*$")
end

local function roleWanted(ev)
    local L = addon.L or setmetatable({}, { __index = function(_, key) return key end })
    local slots = ev.slots
    if type(slots) ~= "table" then return nil end
    local parts = {}
    for _, role in ipairs({ "T", "H", "D" }) do
        if (slots[role] or 0) > 0 then parts[#parts + 1] = slots[role] .. " " .. L[role == "T" and "Tank" or role == "H" and "Healer" or "DPS"] end
    end
    return #parts > 0 and table.concat(parts, " · ") or nil
end

-- Title, description and start of the native event. Title: the client limits it to 31 characters, so the full ForeverGuild
-- title is repeated as the first line of the description when it had to be shortened. Description (255): readable lines
-- first, the marker last.
function cal.content(ev, ctx)
    local L = addon.L or setmetatable({}, { __index = function(_, key) return key end })
    local full = ev.title ~= "" and ev.title or (ctx and ctx.categoryLabel and ctx.categoryLabel(ev)) or ev.cat or ""
    local title = events.clean(full, cal.TITLE_MAX)
    local marker = cal.marker(ev)
    local room = cal.DESC_MAX - #marker - 1
    local lines, used = {}, 0
    local function add(text, shrink)
        if not text or text == "" then return end
        local free = room - used - (#lines > 0 and 1 or 0)
        if free < 8 then return end
        if #text > free then
            if not shrink then return end
            text = events.clean(text, free)
        end
        lines[#lines + 1] = text
        used = used + #text + (#lines > 1 and 1 or 0)
    end
    -- priority: full title, activity, organizer, description, requirements / meeting point, wanted roles
    if title ~= full or #full > 20 then add(full, true) end
    local activity = ctx and ctx.calendarActivity and ctx.calendarActivity(ev)
    if activity and activity ~= "" then add(activity) end
    if ev.ownerName and ev.ownerName ~= "" then add(L["Organizer"] .. ": " .. ev.ownerName) end
    if ev.desc and ev.desc ~= "" then add(ev.desc, true) end
    if ev.req and ev.req ~= "" then add(L["Requirements"] .. ": " .. ev.req, true) end
    if ev.place and ev.place ~= "" then add(L["Meeting point"] .. ": " .. ev.place, true) end
    add(roleWanted(ev) and (L["Looking for"] .. ": " .. roleWanted(ev)))
    add("ForeverGuild")
    local text = table.concat(lines, string.char(10))
    return { title = title, description = (text ~= "" and (text .. string.char(10)) or "") .. marker, type = cal.typeOf(ev),
        starts = ev.starts, full = full }
end

-- Fingerprint of what is pushed; a different one means "update required".
function cal.signature(ev, ctx)
    local content = cal.content(ev, ctx)
    return table.concat({ content.title, content.description, content.type, ("%.0f"):format(content.starts or 0),
        ev.status or "" }, "\1")
end

-- Storage ---------------------------------------------------------------------------------------------------------------
-- Client build (second value of GetBuildInfo): stored restrictions are valid for one build only.
function cal.buildNumber()
    local ok, _, build = pcall(_G.GetBuildInfo)
    return ok and build ~= nil and tostring(build) or nil
end

function cal.store(guild)
    local root = events.store(guild)
    root.cal = root.cal or {}
    root.cal.links = root.cal.links or {}
    if not root.cal.migrated then
        -- 0.9.73 stored "locked" whenever CanAddEvent() was false (a limit or a busy calendar, not a proven missing right)
        for _, link in pairs(root.cal.links) do
            if link.state == "locked" and not link.eventID then link.state, link.err = "none", nil end
        end
        root.cal.migrated = 1
    end
    if not root.cal.noInvites and type(root.cal.diag) == "table" then
        -- 0.9.78 logged the refusal but did not remember it: take it over from the stored diagnostic log (same build only)
        local count = 0
        for _, entry in ipairs(root.cal.diag) do
            if type(entry) == "table" and type(entry.m) == "string" and entry.m:find("calendar error: CALENDAR_ERROR_NO_COMMUNITY_INVITES", 1, true) then
                count = count + 1
                root.cal.noInvites = { at = entry.t, err = "CALENDAR_ERROR_NO_COMMUNITY_INVITES", build = cal.buildNumber(), fromLog = true, count = count }
            end
        end
    end
    return root.cal
end

function cal.link(guild, ev, create)
    if not guild or not ev then return nil end
    local links = cal.store(guild).links
    local link = links[idOf(ev)]
    if not link and create then
        link = { state = "none", seen = {} }
        links[idOf(ev)] = link
    end
    return link
end

function cal.forget(guild, id)
    if guild then cal.store(guild).links[id] = nil end
end

-- Which events take part: own planned events that are still ahead and not cancelled; partner and legacy events
-- are never published.
function cal.eligible(ev, now)
    if not ev or ev.stub or (ev.kind ~= nil and ev.kind ~= "event") then return false end
    if ev.legacy or ev.partnerGuild or ev.mode ~= "plan" then return false end
    if ev.status == "cancelled" or ev.status == "done" then return false end
    return (ev.starts or 0) > now
end

-- Display state of one event for the overview icon and the dialog:
--   synced, pending (published but outdated / waiting), none (only in ForeverGuild), failed, locked (no right).
function cal.state(guild, ev, me, _now, ctx)
    local link = cal.link(guild, ev)
    if not cal.setting("enabled") then return "off", link end
    if link and link.state == "failed" then return "failed", link end
    if link and link.state == "locked" then return "locked", link end
    if link and (link.state == "pending" or link.state == "unclear") then return "pending", link end
    if link and link.state == "synced" then
        if link.sig ~= cal.signature(ev, ctx) then return "pending", link end
        return "synced", link
    end
    if not events.mayManage(ev, me) and ev.calPub then return "synced", link end
    return "none", link
end

-- Precise status of one event's calendar link (for the dialog; never "confirmed" without a confirmed native event):
--   confirmed | outdated | confirm-pending (written, marker not read back yet) | not-loaded (calendar data empty) |
--   not-found (linked event not found, may still be loading) | gone (verifiably deleted) | ambiguous | failed | locked | none
local function baseStatus(link, ev, ctx)
    if not link then return "none" end
    if link.state == "locked" then return "locked" end
    if link.state == "failed" then return link.err == "missing" and "gone" or "failed" end
    if link.state == "synced" then
        if ev and link.sig ~= cal.signature(ev, ctx) then return "outdated" end
        return "confirmed"
    end
    if link.err == "ambiguous" then return "ambiguous" end
    if link.state == "unclear" or link.err == "not-confirmed" then return "confirm-pending" end
    if link.state == "pending" and link.err == "not-found" then
        return link.readable == false and "not-loaded" or "not-found"
    end
    if link.state == "pending" then return "confirm-pending" end
    return "none"
end

-- With a scan (existing unlinked events that match) the status can also be: candidate (one matching native event, link needed,
-- also for a stale stored ID) or multiple (several match). A candidate never counts as "to be published".
local UNLINKED = { none = true, ["not-found"] = true, ["not-loaded"] = true, gone = true, ["confirm-pending"] = true, failed = true }
function cal.linkStatus(link, ev, ctx, scan)
    local status = baseStatus(link, ev, ctx)
    -- the stored native ID exists in the loaded calendar: the identity is confirmed, whatever a later operation reported
    if scan and scan.ownPresent and link and link.eventID ~= nil and (status == "not-found" or status == "not-loaded"
        or status == "confirm-pending" or status == "gone") then
        return (ev and link.sig ~= cal.signature(ev, ctx)) and "outdated" or "confirmed"
    end
    if scan and UNLINKED[status] then
        if #scan.exact > 1 then return "multiple" end
        if #scan.exact == 1 then return "candidate" end
    end
    return status
end

-- Counts for the sync dialog, from the real event stock. mine = events this player may publish.
function cal.summary(guild, me, now, ctx)
    local result = { total = 0, synced = 0, missing = 0, outdated = 0, foreign = 0, failed = 0, linkable = 0, list = {} }
    for _, ev in pairs(events.all(guild)) do
        if cal.eligible(ev, now) then
            result.total = result.total + 1
            local mine = events.mayManage(ev, me)
            local link = cal.link(guild, ev)
            local entry = { ev = ev, mine = mine }
            if not mine then
                result.foreign = result.foreign + 1
                entry.kind = "foreign"
            elseif cal.supported() and link and link.eventID ~= nil and link.state ~= "failed" and link.state ~= "locked"
                and cal.scan(guild, ev, ctx).ownPresent then
                -- the stored native ID exists in the loaded calendar: linked (up to date or only the content to update)
                if link.sig == cal.signature(ev, ctx) then
                    result.synced = result.synced + 1
                    entry.kind = "synced"
                else
                    result.outdated = result.outdated + 1
                    entry.kind = "outdated"
                end
            elseif cal.supported() and (not link or link.state ~= "synced") and #cal.scan(guild, ev, ctx).exact > 0
                and not (link and link.state == "locked") then
                -- an existing native event matches: it has to be linked, never published a second time
                result.linkable = result.linkable + 1
                entry.kind = "linkable"
            elseif link and (link.state == "failed" or (link.state == "locked" and link.eventID)) then
                result.failed = result.failed + 1
                entry.kind = "failed"
            elseif link and link.state == "synced" then
                if link.sig == cal.signature(ev, ctx) then
                    result.synced = result.synced + 1
                    entry.kind = "synced"
                else
                    result.outdated = result.outdated + 1
                    entry.kind = "outdated"
                end
            else
                result.missing = result.missing + 1
                entry.kind = "missing"
            end
            result.list[#result.list + 1] = entry
        end
    end
    table.sort(result.list, function(a, b) return (a.ev.starts or 0) < (b.ev.starts or 0) end)
    return result
end

-- Native invite status -> ForeverGuild decision. Enum.CalendarStatus (client build 71309, CalendarConstantsDocumentation): Invited 0,
-- Available 1, Declined 2, Confirmed 3, Out 4, Standby 5, Signedup 6, NotSignedup 7, Tentative 8. Invited and NotSignedup carry
-- no answer. Standby (the organizer's bench) is the waitlist ("W"); until 0.9.87 it was read as "confirmed".
local DECISION_OF = { [1] = "C", [3] = "C", [5] = "W", [6] = "C", [8] = "T", [2] = "O", [4] = "O" }
function cal.decisionOf(status) return DECISION_OF[status] end

-- Native status wished for the own sign-up of a ForeverGuild state ("in", "tent", "out").
local FUNCTION_OF = { ["in"] = "EventSignUp", tent = "EventTentative", out = "EventDecline" }

-- Job queue ---------------------------------------------------------------------------------------------------------------
-- One job at a time; a job is a small state machine advanced by calendar events, by a timeout (single timer, no
-- OnUpdate) or by a click. Nothing is retried endlessly: MAX_TRIES per job and run.
cal.queue = {}
cal.current = nil
cal.log = {}
-- Result of the current run, counted PER EVENT: every event gets exactly one final result, however many internal jobs
-- (publish, update, read, invite, retry) it needed. outcome ranks: the most serious outcome of an event wins.
local OUTCOME_RANK = { skipped = 0, already = 1, updated = 2, imported = 2, created = 3, pending = 4, locked = 5, failed = 6 }
local function newResult()
    return { total = 0, done = 0, created = 0, updated = 0, already = 0, pending = 0, locked = 0, failed = 0, skipped = 0,
        blocked = 0, events = {}, reasons = {}, order = {}, phaseLocked = {} }
end
cal.result = newResult()
cal.listeners = {}

local function eventRecord(id)
    local record = cal.result.events[id]
    if not record then
        record = { open = 0 }
        cal.result.events[id] = record
        cal.result.order[#cal.result.order + 1] = id
        cal.result.total = cal.result.total + 1
    end
    return record
end

local function closeEvent(_, record)
    local result = cal.result
    record.closed = true
    result.done = result.done + 1
    result[record.outcome] = (result[record.outcome] or 0) + 1
end

local function reopenEvent(record)
    if record.closed then
        record.closed = false
        cal.result.done = cal.result.done - 1
        cal.result[record.outcome] = cal.result[record.outcome] - 1
    end
end

-- Registers an event of the run that needs no job (nothing to do / not ours).
function cal.settle(id, outcome)
    local record = eventRecord(id)
    if record.open == 0 and not record.closed then
        record.outcome = outcome
        closeEvent(id, record)
    end
end

-- Diagnostic log: kept in memory and (last 40 lines per guild) in the saved event store, so the real reason of a refused
-- calendar action can be read after the session. It never contains chat texts or personal data.
cal.DIAG_MAX = 80
local function note(text, guild)
    local entry = { t = cal.now(), m = text }
    cal.log[#cal.log + 1] = entry
    while #cal.log > 100 do table.remove(cal.log, 1) end
    guild = guild or cal.diagGuild
    if guild then
        local ok, root = pcall(cal.store, guild)
        if ok and root then
            root.diag = root.diag or {}
            root.diag[#root.diag + 1] = entry
            while #root.diag > cal.DIAG_MAX do table.remove(root.diag, 1) end
        end
    end
end
cal.note = note

local function fire(kind, ...)
    for _, listener in ipairs(cal.listeners) do pcall(listener, kind, ...) end
end

local function guard(func, ...)
    local ok, a, b, c = pcall(func, ...)
    if not ok then return false, a end
    return true, a, b, c
end

-- One line per write operation for the diagnosis: ForeverGuild event, native ID, operation, phase, API, the context it ran
-- in (click = a hardware event is active; handler = calendar event handler / timer, where protected functions are blocked)
-- and later the client's answer (ADDON_ACTION_BLOCKED is recorded in cal.onEvent).
local function opLog(job, apiName)
    local native = job.native and job.native.eventID or job.link and job.link.eventID
    local okInfo, info = pcall(function() return api().GetEventInfo() end)
    local opened = okInfo and type(info) == "table" and ("'%s' creator=%s type=%s"):format(tostring(info.title), tostring(info.creator),
        tostring(info.eventType)) or "none"
    cal.note(("op %s ev=%s expectedNative=%s phase=%s api=%s opened=%s context=%s hardware=%s"):format(tostring(job.kind), tostring(job.id),
        tostring(native), tostring(job.phase), apiName, opened, cal.hardware and "click" or "handler", tostring(cal.hardware == true)), job.guild)
end

-- Native IDs of the guild list and of the day lists of every date with a future ForeverGuild event (read only).
function cal.nativeIDs(guild)
    local C = api()
    local ids = {}
    if not C then return ids end
    local total = tonumber(select(2, pcall(C.GetNumGuildEvents or function() return 0 end))) or 0
    for index = 1, math.min(total, 50) do
        local ok, info = pcall(C.GetGuildEventInfo, index)
        if ok and type(info) == "table" and info.eventID then ids[info.eventID] = tostring(info.title) end
    end
    local offset = cal.serverOffset()
    if offset and guild then
        local seen = {}
        for _, ev in pairs(events.all(guild)) do
            if cal.eligible(ev, cal.now()) then
                local at = cal.toCalendar(ev.starts, offset)
                local key = at.year * 10000 + at.month * 100 + at.monthDay
                if not seen[key] then
                    seen[key] = true
                    local off = cal.monthOffsetOf(at)
                    if off then
                        for _, entry in ipairs((cal.dayEntries(off, at.monthDay, 20))) do
                            if entry.eventID then ids[entry.eventID] = tostring(entry.title) end
                        end
                    end
                end
            end
        end
    end
    return ids
end

-- Writes that act on the OPENED event: it must be the marker event of this job right before the call.
local CONTEXT_WRITES = { UpdateEvent = true, RemoveEvent = true, EventInvite = true, EventSignUp = true, EventTentative = true, EventDecline = true,
    RemoveSignup = true, SetInviteStatus = true }
local STATE_WRITES = { AddEvent = true, UpdateEvent = true, RemoveEvent = true, EventInvite = true, EventSignUp = true, EventTentative = true,
    EventDecline = true, RemoveSignup = true, SetInviteStatus = true }

-- Calls a WRITING C_Calendar function. pcall alone proves nothing: the client does not raise a Lua error for a protected
-- function called outside a hardware event, it skips the call and fires ADDON_ACTION_BLOCKED (recorded on the job by
-- cal.onEvent while this call runs). Returns true, or false + "error" / "action-blocked".
local function protectedCall(job, name, ...)
    local func = api() and api()[ALIAS[name] or name]
    job.actionBlocked = nil
    opLog(job, name)
    if type(func) ~= "function" then return false, "unsupported" end
    if cal.disabled() then return false, "disabled" end
    if not cal.writeAllowed(name, CONTEXT_WRITES[name] == true) then
        cal.note(("%s %s: %s NOT called - native writes are locked (phase %s, needs %s)"):format(job.kind, tostring(job.id), name,
            cal.writePhase(), tostring(select(2, cal.writeAllowed(name, CONTEXT_WRITES[name] == true)) or "never")), job.guild)
        return false, "write-locked"
    end
    if CONTEXT_WRITES[name] and not cal.verifyOpened(job) then
        cal.note(("%s %s: %s NOT called - the opened calendar event is not the marker event of this job"):format(job.kind, tostring(job.id), name), job.guild)
        return false, "wrong-context"
    end
    if STATE_WRITES[name] and not job.invBefore then
        job.invBefore = cal.nativeIDs(job.guild)
        local count = 0
        for _ in pairs(job.invBefore) do count = count + 1 end
        cal.note(("inventory before %s ev=%s: %d native events known"):format(name, tostring(job.id), count), job.guild)
    end
    local ok, err = guard(func, ...)
    if not ok then job.error = tostring(err); return false, "error" end
    if job.actionBlocked then
        cal.note(("%s %s: %s was BLOCKED by the client (ADDON_ACTION_BLOCKED) - not done"):format(job.kind, tostring(job.id), name), job.guild)
        return false, "action-blocked"
    end
    return true
end

local function inQueue(kind, id)
    if cal.current and cal.current.kind == kind and cal.current.id == id then return true end
    for _, job in ipairs(cal.queue) do if job.kind == kind and job.id == id then return true end end
    return false
end

-- kind: publish | update | remove | import | own | invite. Returns false when it was already queued.
local KIND_WRITE = { publish = "AddEvent", update = "UpdateEvent", own = "EventSignUp", invite = "EventInvite", remove = "RemoveEvent", status = "SetInviteStatus",
    repair = false, adopt = false, import = false }
function cal.enqueue(job)
    if cal.disabled() then return false, "disabled" end
    local write = KIND_WRITE[job.kind]
    if write and not cal.writeAllowed(write, write ~= "AddEvent") then
        cal.note(("%s %s: not queued - native writes of this kind are locked (phase %s)"):format(job.kind, tostring(job.id), cal.writePhase()), job.guild)
        return false, "write-locked"
    end
    if inQueue(job.kind, job.id) then return false end
    if not cal.busy() and not cal.planning then cal.reset() end       -- a new run starts with fresh counters
    job.tries = 0
    local record = eventRecord(job.id)
    reopenEvent(record)
    record.open = record.open + 1
    cal.queue[#cal.queue + 1] = job
    return true
end

function cal.busy() return cal.current ~= nil or #cal.queue > 0 end

-- Counts for the dialog. Events that wait for a click or for the calendar count as pending until they are settled.
function cal.progress()
    local result = cal.result
    local left = #cal.queue + (cal.current and 1 or 0)
    local waiting, seen = 0, {}
    for _, job in ipairs(cal.queue) do
        local record = result.events[job.id]
        if job.blocked and record and not record.closed and not seen[job.id] then seen[job.id] = true; waiting = waiting + 1 end
    end
    return { total = result.total, left = left, done = result.done, failed = result.failed, locked = result.locked,
        pending = result.pending + waiting, blocked = waiting, created = result.created, updated = result.updated,
        already = result.already, skipped = result.skipped, imported = result.imported or 0, current = cal.current, reasons = result.reasons }
end

function cal.reset()
    cal.scans = nil
    cal.queue, cal.current = {}, nil
    cal.result = newResult()
end

-- Which API / step a refusal came from, and whether another try can help (shown per event in the sync dialog).
local API_OF = {
    ["cannot-add"] = "C_Calendar.CanAddEvent", busy = "C_Calendar.IsActionPending", missing = "C_Calendar.GetGuildEventInfo / OpenEvent",
    ["not-found"] = "C_Calendar.GetGuildEventInfo / OpenEvent", ["not-confirmed"] = "C_Calendar.AddEvent / GetGuildEventInfo",
    ["native-error"] = "CALENDAR_UPDATE_ERROR", limit = "CALENDAR_UPDATE_ERROR", blocked = "C_Calendar (write call)",
    combat = "InCombatLockdown", ["no-time"] = "GetServerTime / C_DateAndTime", unsupported = "C_Calendar", tries = "-",
    invite = "C_Calendar.EventInvite", disabled = "C_GuildInfo.AreGuildEventsEnabled",
    ambiguous = "C_Calendar.GetEventInfo (marker)", ["repair-none"] = "C_Calendar.GetGuildEventInfo / GetDayEvent",
    ["not-published"] = "-", ["action-blocked"] = "ADDON_ACTION_BLOCKED (protected C_Calendar function)",
    ["wrong-context"] = "C_Calendar.GetEventInfo (marker)", ["needs-link"] = "C_Calendar.GetDayEvent (matching event)",
    ["not-opened"] = "C_Calendar.OpenEvent / GetEventInfo", ["not-offered"] = "C_Calendar.EventGetStatusOptions / EventCanEdit / EventGetInvite", incomplete = "C_Calendar.EventGetInvite (creator)",
}
local NO_RETRY = { locked = true, ["other-creator"] = true, unsupported = true }
function cal.failureInfo(job, reason)
    local name = API_OF[reason]
    if reason == "locked" or reason == "other-creator" then
        name = job.kind == "invite" and "C_Calendar.CanSendInvite" or "C_Calendar.EventCanEdit"
    end
    return { reason = reason, api = name or "C_Calendar", step = job.kind, retry = not NO_RETRY[reason] }
end

-- Events of the current run that did not end well: { id, title, outcome, reason, api, step, retry }.
function cal.failures()
    local list = {}
    for _, id in ipairs(cal.result.order) do
        local record = cal.result.events[id]
        if record and record.fail and record.outcome and record.outcome ~= "skipped" then
            local item = { id = id, title = record.title, outcome = record.outcome }
            for key, value in pairs(record.fail) do item[key] = value end
            list[#list + 1] = item
        end
    end
    return list
end

local function outcomeOf(job, ok, reason)
    if ok then
        if job.didCreate then return "created" end
        if job.didImport then return "imported" end
        if job.didUpdate then return "updated" end
        return "already"
    end
    if reason == "locked" or reason == "other-creator" then return "locked" end
    if reason == "not-confirmed" or reason == "busy" or reason == "not-found" or reason == "ambiguous" or reason == "action-blocked"
        or reason == "wrong-context" or reason == "needs-link" or reason == "not-opened"
        or reason == "repair-none" or reason == "not-published" or reason == "incomplete" then return "pending" end
    if reason == "not-offered" then return "skipped" end
    return "failed"
end

local function finish(job, ok, reason)
    if job.finished then
        -- one operation ends exactly once: a second completion (late callback, nested call) is ignored
        note(("%s %s: duplicate completion ignored (op #%s, %s)"):format(job.kind, tostring(job.id), tostring(job.op),
            ok and "ok" or tostring(reason)), job.guild)
        return
    end
    job.finished = true
    if cal.current == job then cal.current = nil end
    job.token = nil
    local link = job.link
    if not ok and reason == "blocked" then
        cal.result.blocked = cal.result.blocked + 1
        job.blocked = true
        job.tries = math.max(0, (job.tries or 1) - 1)      -- a refused write is not an attempt
        -- stays queued for the next click; the event stays open (pending) in the run
        job.finished = false
        job.phase = job.restart or "start"
        if job.needsClick then table.insert(cal.queue, 1, job) else cal.queue[#cal.queue + 1] = job end
        fire("blocked", job)
        return
    end
    if job.invBefore then
        local before, after = job.invBefore, cal.nativeIDs(job.guild)
        job.invBefore = nil
        local new, gone = {}, {}
        for id, title in pairs(after) do if before[id] == nil then new[#new + 1] = tostring(id) .. ":" .. title end end
        for id, title in pairs(before) do if after[id] == nil then gone[#gone + 1] = tostring(id) .. ":" .. title end end
        table.sort(new); table.sort(gone)
        note(("inventory after %s ev=%s: new=[%s] vanished=[%s]"):format(tostring(job.kind), tostring(job.id), table.concat(new, "; "),
            table.concat(gone, "; ")), job.guild)
        if #gone > 0 and job.kind ~= "remove" then
            -- a write is followed by a native event that is no longer found: stop, change nothing else, show it
            cal.paused = { at = cal.now(), op = job.kind, id = job.id, gone = table.concat(gone, "; ") }
            note("SYNCHRONIZATION PAUSED: native events vanished after " .. tostring(job.kind) .. ": " .. cal.paused.gone, job.guild)
        end
    end
    cal.lastJobEnd = cal.now()
    local outcome = outcomeOf(job, ok, reason)
    local record = eventRecord(job.id)
    record.open = math.max(0, record.open - 1)
    if not record.outcome or OUTCOME_RANK[outcome] > OUTCOME_RANK[record.outcome] then
        record.outcome = outcome
        record.fail = (not ok) and cal.failureInfo(job, reason or "error") or nil
        record.title = job.ev and job.ev.title or record.title
    end
    if not ok then
        cal.result.reasons[reason or "error"] = (cal.result.reasons[reason or "error"] or 0) + 1
        if link and job.kind ~= "import" and job.kind ~= "native" and job.kind ~= "own" and job.kind ~= "invite" and job.kind ~= "status" and reason ~= "not-confirmed"
            and reason ~= "busy" and reason ~= "not-found" and reason ~= "ambiguous" and reason ~= "repair-none"
            and reason ~= "not-published" and reason ~= "action-blocked" and reason ~= "wrong-context" and reason ~= "write-locked" and reason ~= "disabled" and reason ~= "needs-link" and reason ~= "not-opened" and job.kind ~= "repair" then
            link.state = (reason == "locked" or reason == "other-creator") and "locked" or "failed"
            link.err = reason
        end
    end
    if record.open == 0 then closeEvent(job.id, record) end
    note(("%s %s: %s%s [op #%s, %ds]"):format(job.kind, tostring(job.id), ok and "ok" or "failed", reason and (" (" .. reason .. ")") or "",
        tostring(job.op), cal.now() - (job.t0 or cal.now())))
    fire("job", job, ok, reason)
end

-- waiting: the job asks for one of these events; a timeout ends the wait with phase "timeout".
local function wait(job, names)
    job.waiting = names
    job.timedOut = nil                     -- a timeout belongs to the wait it ended, never to a later one
    cal.waitSeq = (cal.waitSeq or 0) + 1
    job.token = { seq = cal.waitSeq }
    local token = job.token
    cal.after(cal.TIMEOUT, function()
        -- only the wait that is still current, of the job that is still the active one, may time out
        if job.token ~= token or job.finished or cal.current ~= job then return end
        if cal.disabled() then return cal.cancelAll("disabled") end
        job.waiting, job.token = nil, nil
        job.timedOut = true
        job.timeouts = (job.timeouts or 0) + 1
        if job.timeouts > cal.OPEN_MAX + 4 then return finish(job, false, "tries") end     -- bounded: a job ends exactly once
        cal.run(job)
        cal.pump(false)
    end)
end

-- Locating the native event of a job (verification by the marker) --------------------------------------------------
local function descriptionHas(info, ev)
    if type(info) ~= "table" or type(info.description) ~= "string" then return false end
    local found = cal.markerIn(info.description)
    if not found then return false end
    return found == cal.shortId(idOf(ev)) or found == idOf(ev)
end

-- Calendar structures differ between the lists: CalendarGuildEventInfo has single year/month/monthDay/hour/minute fields,
-- CalendarDayEvent has a startTime table (and its own calendarType / eventType). Both are read into one shape.
local function timeOf(info)
    if type(info) ~= "table" then return nil end
    local t = type(info.startTime) == "table" and info.startTime or type(info.time) == "table" and info.time or info
    if t.month == nil or t.monthDay == nil then return nil end
    return { year = t.year, month = t.month, monthDay = t.monthDay, hour = t.hour, minute = t.minute }
end
cal.timeOf = timeOf

local function buildNumber() return cal.buildNumber() end

-- Month offset (relative to today, as GetNumDayEvents/GetDayEvent/OpenEvent expect) of a calendar date.
function cal.monthOffsetOf(at)
    local now = _G.C_DateAndTime and _G.C_DateAndTime.GetCurrentCalendarTime and _G.C_DateAndTime.GetCurrentCalendarTime()
    if type(now) ~= "table" or not now.year or not now.month then return nil end
    return (at.year - now.year) * 12 + (at.month - now.month)
end

-- Every entry of one calendar day as plain data (read only). The fields differ between the lists, so each one is read
-- defensively; a missing field stays nil.
function cal.dayEntries(off, day, limit)
    local C = api()
    local list = {}
    if not (C and C.GetNumDayEvents and C.GetDayEvent) then return list, false end
    local okCount, count = pcall(C.GetNumDayEvents, off, day)
    if not okCount then return list, false end
    for index = 1, math.min(tonumber(count) or 0, limit or 20) do
        local ok, info = pcall(C.GetDayEvent, off, day, index)
        if ok and type(info) == "table" then
            local at = timeOf(info) or {}
            list[#list + 1] = { index = index, title = info.title, eventID = info.eventID, hour = at.hour, minute = at.minute,
                month = at.month, monthDay = at.monthDay, year = at.year, calendarType = info.calendarType, eventType = info.eventType,
                inviteStatus = info.inviteStatus, modStatus = info.modStatus, invitedBy = info.invitedBy, inviteType = info.inviteType,
                clubID = info.clubID }
        end
    end
    return list, true, tonumber(count) or 0
end

-- Link candidates: existing native events that are not linked yet but match a ForeverGuild event. Read only (day list of the
-- event's date); nothing is opened. An EXACT candidate agrees in title (full or as shortened to the client's 31 characters),
-- start time, guild event type and - when the entry names one - the organizer. Entries that belong to another ForeverGuild event
-- or to this event's own current link are not candidates. The title alone never links anything; the player confirms.
local function norm(text)
    local value = tostring(text or ""):lower():gsub("%s+", " ")
    return (value:gsub("^ ", ""):gsub(" $", ""))
end
local function bareLower(name) return (tostring(name or ""):match("^[^-]+") or ""):lower() end

function cal.scan(guild, ev, ctx, fresh)
    cal.scans = cal.scans or {}
    local id = idOf(ev)
    local cached = cal.scans[id]
    if cached and not fresh and cached.rev == ev.rev and (cached.at or 0) + 5 > cal.now() then return cached end
    local result = { at = cal.now(), rev = ev.rev, exact = {}, others = {}, readable = false, present = {}, rejected = {}, duplicates = {} }
    cal.scans[id] = result
    local offset = cal.serverOffset()
    local C = api()
    if not offset or not C or not guild then return result end
    local wanted = cal.toCalendar(ev.starts, offset)
    local content = cal.content(ev, ctx)
    local titles = { [norm(content.title)] = true, [norm(ev.title)] = true, [norm(events.clean(ev.title or "", cal.TITLE_MAX))] = true }
    local linkedElsewhere = {}
    for otherID, link in pairs(cal.store(guild).links) do
        if otherID ~= id and link.eventID ~= nil then linkedElsewhere[tostring(link.eventID)] = otherID end
    end
    local own = cal.link(guild, ev)
    local off = cal.monthOffsetOf(wanted)
    if not off then return result end
    local entries, readable = cal.dayEntries(off, wanted.monthDay, 30)
    result.readable = readable
    for _, entry in ipairs(entries) do
        if entry.eventID then result.present[entry.eventID] = true end
        local foreign = cal.FOREIGN_TYPE[tostring(entry.calendarType)]
        -- IDs are compared as text (number or string, whichever the client returns). The event's OWN stored ID is never a reason
        -- to drop an entry: it is reported as the confirmed one; only an ID linked to ANOTHER ForeverGuild event is a conflict.
        local isOwn = entry.eventID ~= nil and own and own.eventID ~= nil and tostring(own.eventID) == tostring(entry.eventID)
        local other = entry.eventID ~= nil and linkedElsewhere[tostring(entry.eventID)]
        if isOwn then result.ownPresent, result.ownID = true, entry.eventID end
        if other and not foreign then
            result.rejected[#result.rejected + 1] = { eventID = entry.eventID, title = entry.title, reason = "linked-to-other-event", other = other,
                hour = entry.hour, minute = entry.minute }
        end
        if not foreign and not other and not isOwn then
            local sameTitle = titles[norm(entry.title)] == true
            local sameTime = entry.hour == wanted.hour and entry.minute == wanted.minute
            local guildType = entry.calendarType == nil or tostring(entry.calendarType) == "GUILD_EVENT"
            local organizer = entry.invitedBy or (tostring(entry.modStatus) == "CREATOR" and ev.ownerName) or nil
            local organizerOK = not (entry.invitedBy and ev.ownerName and ev.ownerName ~= "")
                or bareLower(entry.invitedBy) == bareLower(ev.ownerName)
            local cand = { eventID = entry.eventID, title = entry.title, hour = entry.hour, minute = entry.minute, day = wanted.monthDay,
                month = wanted.month, year = wanted.year, off = off, index = entry.index, calendarType = entry.calendarType,
                eventType = entry.eventType, modStatus = entry.modStatus, inviteType = entry.inviteType, clubID = entry.clubID,
                organizer = organizer, sameTitle = sameTitle, sameTime = sameTime }
            if sameTitle and sameTime and guildType and organizerOK then result.exact[#result.exact + 1] = cand
            else
                result.others[#result.others + 1] = cand
                result.rejected[#result.rejected + 1] = { eventID = entry.eventID, title = entry.title, reason = "not-exact", hour = entry.hour,
                    minute = entry.minute, sameTitle = sameTitle, sameTime = sameTime, guildType = guildType, organizerOK = organizerOK }
            end
        end
    end
    if result.ownPresent and #result.exact > 0 then
        -- the stored ID exists in the calendar: it IS the link. Further events with the same title and time are possible
        -- duplicates (reported, never taken over, never offered as a replacement).
        result.duplicates, result.exact = result.exact, {}
    end
    if fresh then
        for _, r in ipairs(result.rejected) do
            note(("scan %s: candidate %s '%s' %s:%02d rejected: %s%s"):format(tostring(id), tostring(r.eventID), tostring(r.title), tostring(r.hour),
                tonumber(r.minute) or 0, r.reason, r.reason == "linked-to-other-event" and (" " .. tostring(r.other))
                or (" (title=" .. tostring(r.sameTitle) .. " time=" .. tostring(r.sameTime) .. " guildType=" .. tostring(r.guildType)
                    .. " organizer=" .. tostring(r.organizerOK) .. ")")), guild)
        end
    end
    return result
end

-- One log line with the calendar inventory around a publish: the guild list and the day list of the event's date.
-- It answers "did an existing event disappear, or is it only missing from one list?".
function cal.inventory(job, label)
    local C = api()
    if not C or not job.ev then return end
    local parts = {}
    local total = tonumber(select(2, guard(C.GetNumGuildEvents))) or 0
    for index = 1, math.min(total, 10) do
        local ok, info = guard(C.GetGuildEventInfo, index)
        if ok and type(info) == "table" then
            parts[#parts + 1] = ("%s:%s@%s.%s %s:%02d"):format(tostring(info.eventID), tostring(info.title):sub(1, 18),
                tostring(info.monthDay), tostring(info.month), tostring(info.hour), tonumber(info.minute) or 0)
        end
    end
    local dayParts, dayText = {}, "n/a"
    local offset = job.offset or cal.serverOffset()
    if offset then
        local at = cal.toCalendar(job.ev.starts, offset)
        local off = cal.monthOffsetOf(at)
        if off then
            local entries, readable, count = cal.dayEntries(off, at.monthDay, 12)
            for _, entry in ipairs(entries) do
                dayParts[#dayParts + 1] = ("%s:%s@%s:%02d[%s]"):format(tostring(entry.eventID), tostring(entry.title):sub(1, 18),
                    tostring(entry.hour), tonumber(entry.minute) or 0, tostring(entry.calendarType))
            end
            dayText = ("%d.%d [%s %s] %s"):format(at.monthDay, at.month, readable and "n=" .. tostring(count) or "unreadable",
                tostring(#entries), table.concat(dayParts, "; "))
        end
    end
    note(("inventory %s ev=%s guildList[%d]= %s | day %s"):format(label, tostring(job.id), total, table.concat(parts, "; "), dayText), job.guild)
end

-- A stored client restriction: explicit invitations to guild events are refused (CALENDAR_ERROR_NO_COMMUNITY_INVITES).
-- It is kept for the client build; automatic runs never try again, an explicit user action may.
function cal.invitesBlocked(guild)
    if not guild then return false end
    local root = cal.store(guild)
    local flag = root.noInvites
    if not flag then return false end
    local build = buildNumber()
    if flag.build and build and flag.build ~= build then
        root.noInvites = nil
        return false
    end
    return true, flag
end

-- Day entries that can never be ours (Enum.CalendarType strings); an unknown or missing value is not excluded.
local FOREIGN_TYPE = { HOLIDAY = true, RAID_LOCKOUT = true, RAID_RESET = true, SYSTEM = true }
cal.FOREIGN_TYPE = FOREIGN_TYPE

-- Finds every entry that may be the native event of job.ev. The title is NOT a filter (the client shortens it or the
-- player edits it); identity is decided later by the marker in the opened event. Order: stored native ID, entries of
-- the right minute, then the rest of that day.
-- Is the event that is open RIGHT NOW the native event of this job? Called immediately before every state-changing call
-- (and before the first EventSet*); nothing is remembered from an earlier check. Returns true, or false + reason.
--   1. the client reports an open event (IsEventOpen) and its data can be read (GetEventInfo)
--   2. it carries no marker of a DIFFERENT ForeverGuild event, and is no holiday / lockout / system entry
--   3. the native ID: GetEventIndex() names the opened day entry, GetDayEvent() of that entry names its eventID, which must
--      be the expected one (job.native / stored link). The day index itself is never stored or reused as identity.
--   4. if the client cannot confirm the ID (functions or answer missing) the marker of THIS event and the content of the
--      expected list entry must match - the marker is the weaker proof (ForeverGuild wrote it itself), so an event that
--      carries no marker and cannot be confirmed by ID is NOT written.
function cal.verifyOpened(job)
    local C = api()
    if type(C) ~= "table" or type(C.GetEventInfo) ~= "function" then return false, "unsupported" end
    local ok, info = guard(C.GetEventInfo)
    if not (ok and type(info) == "table") then return false, "no-info" end
    if type(C.IsEventOpen) == "function" then
        local okOpen, open = guard(C.IsEventOpen)
        if okOpen and open == false then return false, "not-open" end
    end
    if info.calendarType ~= nil and FOREIGN_TYPE[tostring(info.calendarType)] then return false, "foreign-type" end
    local found = type(info.description) == "string" and cal.markerIn(info.description) or nil
    local ours = descriptionHas(info, job.ev)
    if found and not ours then return false, "identity-conflict" end
    local expected = job.native and job.native.eventID
    if expected == nil and job.link then expected = job.link.eventID end
    local confirmed
    if type(C.GetEventIndex) == "function" and type(C.GetDayEvent) == "function" then
        local okIndex, at = guard(C.GetEventIndex)
        if okIndex and type(at) == "table" and at.monthDay ~= nil and at.eventIndex ~= nil then
            local okDay, day = guard(C.GetDayEvent, at.offsetMonths or 0, at.monthDay, at.eventIndex)
            if okDay and type(day) == "table" and day.eventID ~= nil then
                if day.calendarType ~= nil and FOREIGN_TYPE[tostring(day.calendarType)] then return false, "foreign-type" end
                if expected ~= nil then
                    confirmed = tostring(day.eventID) == tostring(expected)
                    if not confirmed then return false, "id-mismatch" end
                end
            end
        end
    end
    -- an ID that is confirmed by the client is the proof (the marker may be unreadable after a reopen: no veto). A marker of
    -- ANOTHER ForeverGuild event was already refused above.
    if confirmed then return true, "id" end
    local manual = cal.matchesManual(job, info)
    if (ours or manual) and cal.matchesOpened(job, info) then return true, ours and "marker" or "manual" end
    return false, "unconfirmed"
end

-- The opened event has the content of the list entry that was asked for (title may be shortened, start time equal).
function cal.matchesOpened(job, info)
    local cand = job.native or (job.cands and job.cands[job.index])
    if not cand or cand.title == nil then return true end
    local a, b = norm(info.title), norm(cand.title)
    if a ~= b and a:sub(1, #b) ~= b and b:sub(1, #a) ~= a then return false end
    local t = info.time
    if type(t) == "table" and tonumber(t.hour) and tonumber(cand.hour) and (tonumber(t.hour) ~= tonumber(cand.hour)
        or (tonumber(t.minute) or 0) ~= (tonumber(cand.minute) or 0)) then return false end
    return true
end
cal.contextMatches = function(job) return (cal.verifyOpened(job)) end

local function candidates(job)
    local C, ev = api(), job.ev
    local list = {}
    local offset = job.offset
    if not offset then return list end
    local wanted = cal.toCalendar(ev.starts, offset)
    local title = cal.content(ev).title
    local link = job.link
    local function add(eventID, off, day, index, rank, same)
        if not (off and day and index) then return end
        for _, other in ipairs(list) do
            if (eventID ~= nil and other.eventID == eventID) or (other.off == off and other.day == day and other.index == index) then return end
        end
        list[#list + 1] = { eventID = eventID, off = off, day = day, index = index, rank = rank or 3, n = #list, same = same }
    end
    if link and link.eventID and C.GetEventIndexInfo then
        local ok, info = guard(C.GetEventIndexInfo, link.eventID)
        if ok and type(info) == "table" and info.eventIndex then add(link.eventID, info.offsetMonths, info.monthDay, info.eventIndex, 0) end
    end
    local count = tonumber(select(2, guard(C.GetNumGuildEvents))) or 0
    for index = 1, count do
        local ok, info = guard(C.GetGuildEventInfo, index)
        local at = ok and timeOf(info)
        if at and at.month == wanted.month and at.monthDay == wanted.monthDay and (at.year == nil or at.year == wanted.year) then
            local ok2, where = guard(C.GetEventIndexInfo, info.eventID)
            if ok2 and type(where) == "table" and where.eventIndex then
                local exact = at.hour == wanted.hour and at.minute == wanted.minute
                add(info.eventID, where.offsetMonths, where.monthDay, where.eventIndex, (exact and 1 or 2) + (info.title == title and 0 or 0.5), info.title == title)
            end
        end
    end
    -- The day itself is always searched (the guild list may not reach the event: horizon, filters, not loaded yet).
    if C.GetNumDayEvents and C.GetDayEvent and C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime then
        local okNow, current = guard(C_DateAndTime.GetCurrentCalendarTime)
        if okNow and type(current) == "table" and current.year and current.month then
            local off = (wanted.year - current.year) * 12 + (wanted.month - current.month)
            local okCount, dayCount = guard(C.GetNumDayEvents, off, wanted.monthDay)
            for index = 1, math.min(okCount and tonumber(dayCount) or 0, 20) do
                local okInfo, info = guard(C.GetDayEvent, off, wanted.monthDay, index)
                if okInfo and type(info) == "table" and not FOREIGN_TYPE[tostring(info.calendarType)] then
                    local at = timeOf(info)
                    local exact = at and at.hour == wanted.hour and at.minute == wanted.minute
                    add(info.eventID, off, wanted.monthDay, index, (exact and 1 or 2) + (info.title == title and 0 or 0.5), info.title == title)
                end
            end
        end
    end
    table.sort(list, function(x, y) if x.rank ~= y.rank then return x.rank < y.rank end return x.n < y.n end)
    local byDay = {}
    for _, c in ipairs(list) do
        local key = tostring(c.off) .. ":" .. tostring(c.day)
        if not byDay[key] then byDay[key] = (cal.dayEntries(c.off, c.day, 30)) end
        for _, e in ipairs(byDay[key]) do
            if e.eventID ~= nil and c.eventID ~= nil and tostring(e.eventID) == tostring(c.eventID) then c.title, c.hour, c.minute = e.title, e.hour, e.minute end
        end
    end
    return list
end
cal.candidates = candidates

-- Manual link: the player says "this open calendar event is that ForeverGuild event". It is accepted for the next
-- job only when title and start agree with the ForeverGuild event; the update that follows writes the marker.
function cal.matchesManual(job, info)
    local link = job.link
    if not (link and link.manual) or type(info) ~= "table" or type(info.time) ~= "table" then return false end
    if cal.markerIn(info.description) then return false end          -- belongs to a ForeverGuild event already
    local at = cal.toCalendar(job.ev.starts, job.offset)
    local t = info.time
    return info.title == cal.content(job.ev, job.ctx).title and t.year == at.year and t.month == at.month
        and t.monthDay == at.monthDay and t.hour == at.hour and t.minute == at.minute
end

-- The event that is currently open in the calendar window becomes the native event of `ev`. Returns true or false, reason.
function cal.linkOpen(guild, ev, ctx)
    local C = api()
    if type(C) ~= "table" or type(C.GetEventInfo) ~= "function" then return false, "unsupported" end
    local ok, info = guard(C.GetEventInfo)
    if not ok or type(info) ~= "table" or type(info.time) ~= "table" then return false, "no-open-event" end
    local found = cal.markerIn(info.description)
    if found and found ~= cal.shortId(idOf(ev)) and found ~= idOf(ev) then return false, "foreign" end
    local offset = cal.serverOffset()
    if not offset then return false, "no-time" end
    local link = cal.link(guild, ev, true)
    link.manual, link.state, link.err = true, "pending", nil
    link.by = ctx and ctx.player and ctx.player() or link.by
    if not (found or cal.matchesManual({ link = link, ev = ev, offset = offset, ctx = ctx }, info)) then
        link.manual, link.state = nil, link.state == "pending" and "none" or link.state
        return false, "mismatch"
    end
    note("manual link accepted for " .. tostring(idOf(ev)), guild)
    cal.update(guild, ev, ctx, true)
    cal.pump(true)
    return true
end

-- Phases ------------------------------------------------------------------------------------------------------------------
local advance

local function apply(job, name, ...)
    local C = api()
    -- EventSet* only fills the edit buffer, but it is the first step of a native write: same gate, and for an existing
    -- event the opened event is verified BEFORE the first field is touched.
    local existing = job.native ~= nil
    if not cal.writeAllowed(name, existing) then job.error = "write-phase"; return false end
    if existing and not cal.verifyOpened(job) then job.error = "wrong-context"; return false end
    local ok, err = guard(C[name], ...)
    if not ok then
        job.error = tostring(err)
        return false
    end
    return true
end

-- The description the opened event should carry: the generated one; a linked event that never carried the marker keeps its own
-- text and only gets the marker appended.
local function descriptionOverride(job)
    local old = job.native and job.native.info
    if job.link and job.link.adopted and not job.link.markerSeen and type(old) == "table" and type(old.description) == "string"
        and old.description ~= "" and not cal.markerIn(old.description) then
        local marker = cal.marker(job.ev)
        return events.clean(old.description, cal.DESC_MAX - #marker - 1) .. string.char(10) .. marker
    end
    return nil
end

-- Fields that differ between the opened native event and the ForeverGuild event (empty list = nothing to write).
function cal.contentDiff(job)
    local info = job.native and job.native.info
    local diffs = {}
    if type(info) ~= "table" then return nil end
    local content = cal.content(job.ev, job.ctx)
    local at = cal.toCalendar(job.ev.starts, job.offset)
    local function lines(text) return (tostring(text or ""):gsub("\r\n", "\n"):gsub("%s+$", "")) end
    if info.title ~= content.title then diffs[#diffs + 1] = ("title native='%s' wanted='%s'"):format(tostring(info.title), content.title) end
    local wantedDesc = descriptionOverride(job) or content.description
    if lines(info.description) ~= lines(wantedDesc) then
        diffs[#diffs + 1] = ("description native=%d chars, wanted=%d chars, marker native=%s"):format(#tostring(info.description or ""), #wantedDesc,
            tostring(cal.markerIn(info.description) ~= nil))
    end
    local t = info.time
    if type(t) == "table" and (tonumber(t.monthDay) ~= at.monthDay or tonumber(t.month) ~= at.month or (t.year and tonumber(t.year) ~= at.year)
        or tonumber(t.hour) ~= at.hour or (tonumber(t.minute) or 0) ~= at.minute) then
        diffs[#diffs + 1] = ("time native=%s.%s.%s %s:%02d wanted=%d.%d.%d %d:%02d"):format(tostring(t.monthDay), tostring(t.month), tostring(t.year),
            tostring(t.hour), tonumber(t.minute) or 0, at.monthDay, at.month, at.year, at.hour, at.minute)
    end
    return diffs
end

-- Sets the editable fields of the candidate/opened event from the event content.
local function setFields(job)
    local C, ev = api(), job.ev
    local content = cal.content(ev, job.ctx)
    local at = cal.toCalendar(ev.starts, job.offset)
    job.descOverride = descriptionOverride(job)
    if not (apply(job, "EventSetTitle", content.title) and apply(job, "EventSetDescription", job.descOverride or content.description)
        and apply(job, "EventSetDate", at.month, at.monthDay, at.year) and apply(job, "EventSetTime", at.hour, at.minute)) then
        return false
    end
    -- The type index is checked against what the client reports; a mismatch is only a note (the event is usable).
    if apply(job, "EventSetType", content.type) and C.GetEventInfo then
        local ok, info = guard(C.GetEventInfo)
        if ok and type(info) == "table" and info.eventType ~= nil and info.eventType ~= content.type then
            note("event type reads back as " .. tostring(info.eventType) .. ", wanted " .. tostring(content.type))
        end
    end
    return true
end

local function actionPending()
    local C = api()
    if C and type(C.IsActionPending) == "function" then
        local ok, value = pcall(C.IsActionPending)
        if ok then return value end
    end
    return nil
end

local openNext
function openNext(job)
    local C = api()
    local cand = job.cands[job.index]
    if not cand or job.index > cal.OPEN_MAX then
        job.native = nil
        return false
    end
    -- While the calendar still works on an earlier request (IsActionPending) a new OpenEvent is not made: the job waits for
    -- CALENDAR_ACTION_PENDING(false). A wait that ends by timeout does not skip the candidate (see PHASES.open): the call is made
    -- once anyway and the diagnosis says so.
    if actionPending() == true and not job.ignoreBusy then
        job.pendingWait = true
        note(("%s %s: op #%s calendar busy (IsActionPending) - OpenEvent for %s waits"):format(job.kind, tostring(job.id), tostring(job.op),
            tostring(cand.eventID)), job.guild)
        wait(job, { CALENDAR_ACTION_PENDING = true })
        return true
    end
    job.ignoreBusy = nil
    -- The wait is registered BEFORE the call: the client may fire CALENDAR_OPEN_EVENT inside OpenEvent() itself (data already
    -- cached); registering afterwards missed it and cost the full timeout (8 s) per candidate.
    wait(job, { CALENDAR_OPEN_EVENT = true })
    job.inOpenCall = true
    local ok, opened = guard(C.OpenEvent, cand.off, cand.day, cand.index)
    job.inOpenCall = nil
    note(("%s %s: op #%s OpenEvent(%s,%s,%s) for native %s -> %s (pending=%s, open=%s)"):format(job.kind, tostring(job.id), tostring(job.op),
        tostring(cand.off), tostring(cand.day), tostring(cand.index), tostring(cand.eventID), ok and tostring(opened) or ("error " .. tostring(opened)),
        tostring(actionPending()), tostring(select(2, guard(C.IsEventOpen)))), job.guild)
    if not ok then
        job.waiting, job.token = nil, nil
        job.error = tostring(opened)
        return nil
    end
    if opened == false then
        -- the calendar refused to open this entry: the next candidate at once, no timeout
        job.waiting, job.token = nil, nil
        job.index = job.index + 1
        return openNext(job)
    end
    return true
end

-- Facts about what the client allows, each kept apart (a temporary state is never a missing right):
--   guild events switched off | calendar busy (action pending) | cannot add (limit or right: the API cannot tell which) |
--   cannot edit THIS event (EventCanEdit, only valid while the event is open) | cannot invite (CanSendInvite).
local function guildEventsEnabled()
    local info = _G.C_GuildInfo
    if info and type(info.AreGuildEventsEnabled) == "function" then
        local ok, value = pcall(info.AreGuildEventsEnabled)
        if ok then return value end
    end
    return nil
end

-- One line with every precondition value (nil = API missing or call failed), written to the diagnostic log.
local function snapshot()
    local C = api()
    local function value(func, ...)
        if type(func) ~= "function" then return "n/a" end
        local ok, a = pcall(func, ...)
        if not ok then return "error" end
        return tostring(a)
    end
    local info = _G.C_GuildInfo or {}
    return ("inGuild=%s guildEvents=%s CanAddEvent=%s pending=%s guildList=%s"):format(value(_G.IsInGuild),
        value(info.AreGuildEventsEnabled), value(C and C.CanAddEvent), value(C and C.IsActionPending),
        value(C and C.GetNumGuildEvents))
end
cal.snapshot = snapshot

-- Read-only calendar test (manual, from the sync dialog): writes NOTHING to the calendar (no event is created, changed or
-- removed, no invite sent). It only asks the client what it answers and lists it as copyable text. OpenCalendar() is the
-- native read request and is called once so that the counts below are not those of an unopened calendar.
function cal.diagnose(guild)
    local C = api() or {}
    local lines = {}
    local function add(pattern, ...) lines[#lines + 1] = select("#", ...) > 0 and pattern:format(...) or pattern end
    local function call(func, ...)
        if type(func) ~= "function" then return "n/a" end
        local ok, a, b = pcall(func, ...)
        if not ok then return "error: " .. tostring(a) end
        if b ~= nil then return tostring(a) .. ", " .. tostring(b) end
        return tostring(a)
    end
    local version = _G.C_AddOns and _G.C_AddOns.GetAddOnMetadata and _G.C_AddOns.GetAddOnMetadata("ForeverGuild", "Version")
        or _G.GetAddOnMetadata and _G.GetAddOnMetadata("ForeverGuild", "Version")
    add("ForeverGuild %s | client %s", tostring(version), call(_G.GetBuildInfo))
    local guildName = call(_G.GetGuildInfo, "player")
    add("character %s | guid %s | realm %s", call(_G.UnitName, "player"), call(_G.UnitGUID, "player"), call(_G.GetRealmName))
    add("IsInGuild=%s | GetGuildInfo=%s", call(_G.IsInGuild), guildName)
    local info = _G.C_GuildInfo or {}
    add("C_GuildInfo.AreGuildEventsEnabled=%s", call(info.AreGuildEventsEnabled))
    add("CanAddEvent=%s | IsActionPending=%s | GetNumGuildEvents=%s", call(C.CanAddEvent), call(C.IsActionPending),
        call(C.GetNumGuildEvents))
    add("EventCanEdit (open event)=%s | GetNumInvites=%s", call(C.EventCanEdit), call(C.GetNumInvites))
    -- 0.9.89: what the calendar says about the participants of the event that is OPEN right now (open it in the calendar first).
    -- Read only: the status options per entry are the allowed changes (EventGetStatusOptions), nothing is changed. This answers by
    -- measurement what the source cannot: which entries a guild sign-up event really lists, which statuses it offers.
    do
        local okOpen, opened = pcall(C.GetEventInfo or function() end)
        if okOpen and type(opened) == "table" then
            add("PARTICIPANTS of the open event '%s': calendarType=%s inviteType=%s eventType=%s clubID=%s", tostring(opened.title),
                tostring(opened.calendarType), tostring(opened.inviteType), tostring(opened.eventType), tostring(opened.clubID))
            add("  CanSendInvite=%s | EventHasPendingInvite=%s | AreNamesReady=%s | EventGetClubId=%s | EventGetCalendarType=%s",
                call(C.CanSendInvite), call(C.EventHasPendingInvite), call(C.AreNamesReady), call(C.EventGetClubId), call(C.EventGetCalendarType))
            local total = tonumber(select(2, pcall(C.GetNumInvites or function() return 0 end))) or 0
            add("  entries: %d (a guild sign-up event is expected to list the creator and the members that signed up)", total)
            for index = 1, math.min(total, 40) do
                local okInvite, invite = pcall(C.EventGetInvite, index)
                if okInvite and type(invite) == "table" then
                    local options = {}
                    if not invite.inviteIsMine and type(C.EventGetStatusOptions) == "function" then
                        local okOptions, list = pcall(C.EventGetStatusOptions, index)
                        if okOptions and type(list) == "table" then
                            for _, option in ipairs(list) do options[#options + 1] = tostring(option.status) end
                        else options[1] = "error" end
                    end
                    add("  #%d %s guid=%s status=%s mod=%s type=%s mine=%s options=[%s]", index, tostring(invite.name), tostring(invite.guid),
                        tostring(invite.inviteStatus), tostring(invite.modStatus), tostring(invite.type), tostring(invite.inviteIsMine),
                        table.concat(options, ","))
                end
            end
        else
            add("PARTICIPANTS: no event is open (open the event in the calendar window, then run the diagnosis again)")
        end
    end
    local missing = {}
    for _, name in ipairs(NEEDED) do if type(C[name]) ~= "function" then missing[#missing + 1] = name end end
    add("missing C_Calendar functions: %s", #missing > 0 and table.concat(missing, ", ") or "none")
    local present = {}
    for _, name in ipairs({ "CreateGuildSignUpEvent", "CreateGuildAnnouncementEvent", "CreatePlayerEvent", "CreateCommunitySignUpEvent",
        "EventInvite", "CanSendInvite", "MassInviteGuild", "EventSetInviteStatus", "EventSignUp", "EventTentative", "EventDecline",
        "EventSetClubId", "EventGetClubId", "ContextMenuEventSignUp", "ContextMenuInviteAvailable" }) do
        present[#present + 1] = name .. "=" .. (type(C[name]) == "function" and "yes" or "no")
    end
    add("C_Calendar creation/invite functions: %s", table.concat(present, " "))
    local restricted = cal.invitesBlocked(guild)
    local stored = restricted and cal.store(guild).noInvites
    add("stored invite restriction: %s", stored and ("CALENDAR_ERROR_NO_COMMUNITY_INVITES, refusals=" .. tostring(stored.count or 1)) or "none")
    local now = _G.C_DateAndTime and _G.C_DateAndTime.GetCurrentCalendarTime and _G.C_DateAndTime.GetCurrentCalendarTime()
    if type(now) == "table" then
        add("calendar date %s-%s-%s %s:%s | serverOffset=%s", tostring(now.year), tostring(now.month), tostring(now.monthDay),
            tostring(now.hour), tostring(now.minute), tostring(cal.serverOffset()))
        local count = tonumber((select(2, pcall(C.GetNumDayEvents or function() return 0 end, 0, now.monthDay)))) or 0
        add("events today: %d", count)
        for index = 1, math.min(count, 5) do
            local ok, event = pcall(C.GetDayEvent, 0, now.monthDay, index)
            if ok and type(event) == "table" then
                add("  day event %d: %s | calendarType=%s eventType=%s id=%s", index, tostring(event.title),
                    tostring(event.calendarType), tostring(event.eventType), tostring(event.eventID))
            end
        end
    end
    local total = tonumber((select(2, pcall(C.GetNumGuildEvents or function() return 0 end)))) or 0
    for index = 1, math.min(total, 8) do
        local ok, event = pcall(C.GetGuildEventInfo, index)
        if ok and type(event) == "table" then
            add("  guild event %d: %s | %s-%s-%s %s:%s | id=%s", index, tostring(event.title), tostring(event.year), tostring(event.month),
                tostring(event.monthDay), tostring(event.hour), tostring(event.minute), tostring(event.eventID))
        end
    end
    local okDays, dayErr = pcall(function()
        if not guild then return end
        local offset = cal.serverOffset()
        local byNative = {}
        local okStore, root = pcall(cal.store, guild)
        if okStore and root then
            for id, link in pairs(root.links or {}) do if link.eventID then byNative[link.eventID] = id end end
            local blocked, flag = cal.invitesBlocked(guild)
            add("stored restriction: explicit invitations %s", blocked and ("REFUSED since " .. tostring(flag.at) .. " (" .. tostring(flag.err) .. ", build " .. tostring(flag.build) .. ")") or "not restricted")
        end
        if not offset then add("day lists: server offset unknown") return end
        local dates, seen = {}, {}
        for _, ev in pairs(events.all(guild)) do
            if cal.eligible(ev, cal.now()) then
                local at = cal.toCalendar(ev.starts, offset)
                local key = at.year * 10000 + at.month * 100 + at.monthDay
                if not seen[key] then seen[key] = true; dates[#dates + 1] = { key = key, at = at } end
            end
        end
        table.sort(dates, function(x, y) return x.key < y.key end)
        local shown = 0
        for _, ev in pairs(events.all(guild)) do
            if cal.eligible(ev, cal.now()) and shown < 12 then
                shown = shown + 1
                local scan = cal.scan(guild, ev, nil, true)
                local ids, dups = {}, {}
                for _, cand in ipairs(scan.exact) do ids[#ids + 1] = tostring(cand.eventID) end
                for _, cand in ipairs(scan.duplicates or {}) do dups[#dups + 1] = tostring(cand.eventID) end
                local link = cal.link(guild, ev)
                add("ForeverGuild event %s | link=%s/%s id=%s adopted=%s | status=%s | stored id in calendar=%s | exact candidates=[%s] possible duplicates=[%s] rejected=%d",
                    tostring(ev.title), tostring(link and link.state), tostring(link and link.err), tostring(link and link.eventID),
                    tostring(link and link.adopted), cal.linkStatus(link, ev, nil, scan), tostring(scan.ownPresent == true), table.concat(ids, ","),
                    table.concat(dups, ","), #(scan.rejected or {}))
                for _, r in ipairs(scan.rejected or {}) do
                    add("    rejected %s '%s' %s:%02d: %s%s", tostring(r.eventID), tostring(r.title), tostring(r.hour), tonumber(r.minute) or 0, r.reason,
                        r.other and (" " .. tostring(r.other)) or (" (title=" .. tostring(r.sameTitle) .. " time=" .. tostring(r.sameTime) .. ")"))
                end
            end
        end
        local guildIDs = {}
        for index = 1, math.min(tonumber((select(2, pcall(C.GetNumGuildEvents or function() return 0 end)))) or 0, 20) do
            local ok, event = pcall(C.GetGuildEventInfo, index)
            if ok and type(event) == "table" and event.eventID then guildIDs[event.eventID] = true end
        end
        for index = 1, math.min(#dates, 8) do
            local at = dates[index].at
            local off = cal.monthOffsetOf(at)
            local entries, readable, count = cal.dayEntries(off or 0, at.monthDay, 20)
            add("day %02d.%02d.%d (offset %s): %s entries%s", at.monthDay, at.month, at.year, tostring(off), tostring(count),
                readable and "" or " (day list not readable)")
            for _, entry in ipairs(entries) do
                add("  [%d] %s | id=%s | %s-%s-%s %s:%02d | calendarType=%s eventType=%s inviteType=%s | inviteStatus=%s modStatus=%s invitedBy=%s clubID=%s | in guild list=%s | ForeverGuild link=%s",
                    entry.index, tostring(entry.title), tostring(entry.eventID), tostring(entry.year), tostring(entry.month),
                    tostring(entry.monthDay), tostring(entry.hour), tonumber(entry.minute) or 0, tostring(entry.calendarType),
                    tostring(entry.eventType), tostring(entry.inviteType), tostring(entry.inviteStatus), tostring(entry.modStatus),
                    tostring(entry.invitedBy), tostring(entry.clubID), tostring(guildIDs[entry.eventID] == true),
                    tostring(byNative[entry.eventID] or "none (marker only readable when the event is opened)"))
            end
        end
    end)
    if not okDays then add("day lists: error %s", tostring(dayErr)) end
    local okOpen, open = pcall(C.GetEventInfo or function() end)
    add("open event: %s", okOpen and type(open) == "table" and ("%s | type=%s | creator=%s"):format(tostring(open.title),
        tostring(open.eventType), tostring(open.creator)) or "none")
    if guild then
        local okStore, root = pcall(cal.store, guild)
        if okStore and root then
            local counts, linkTotal = {}, 0
            for _, link in pairs(root.links or {}) do
                counts[link.state or "?"] = (counts[link.state or "?"] or 0) + 1
                linkTotal = linkTotal + 1
            end
            local parts = {}
            for state, number in pairs(counts) do parts[#parts + 1] = state .. "=" .. number end
            table.sort(parts)
            add("saved links: %d (%s)", linkTotal, table.concat(parts, ", "))
        end
    end
    add("queue: %d waiting, current=%s | hardware event now=%s", #cal.queue, tostring(cal.current and cal.current.id or "none"),
        tostring(cal.hardware))
    if cal.paused then add("SYNCHRONIZATION PAUSED after %s %s: vanished=%s (until /reload)", tostring(cal.paused.op), tostring(cal.paused.id), cal.paused.gone) end
    for _, entry in ipairs(cal.events or {}) do add("event %s %s %s", tostring(entry.t), entry.n, entry.a) end
    for index = math.max(1, #cal.log - 29), #cal.log do add("log %s %s", tostring(cal.log[index].t), cal.log[index].m) end
    return table.concat(lines, string.char(10))
end

-- Asks the calendar for its data once, then reports after a short pause (a read, no write).
function cal.runDiagnosis(guild, deliver)
    local C = api()
    if C and type(C.OpenCalendar) == "function" then pcall(C.OpenCalendar) end
    cal.after(2, function() deliver(cal.diagnose(guild)) end)
end

-- Re-checks the preconditions of a write for a NEW event; returns false, reason.
local function mayWrite(job)
    if cal.inCombat() then return false, "combat" end
    if job.kind == "publish" then
        -- AreGuildEventsEnabled() is NOT a gate: its value is only logged (the client may answer false while guild data is
        -- still loading, and earlier runs created events although it was not true). The server decides on the attempt.
        if actionPending() == true then return false, "busy" end
        local C = api()
        local ok, can = guard(C.CanAddEvent)
        if ok and can == false then return false, "cannot-add" end
    end
    return true
end

-- EventCanEdit() answers for the OPEN event and only once it is loaded; a first "false" is checked again after the
-- calendar reported its next update. Returns true / false (confirmed) / nil (not yet known: wait).
local function canEditOpen(job)
    local C = api()
    if type(C.EventCanEdit) ~= "function" then return true end
    local ok, can = guard(C.EventCanEdit)
    if not ok or can ~= false then return true end
    if job.editChecked then return false end
    job.editChecked = true
    note(("%s %s: EventCanEdit=false, checking again after the next calendar update"):format(job.kind, tostring(job.id)))
    return nil
end

-- A confirmed refusal to edit: the event exists (marker found) but this character may not change it.
local function lockedReason(job)
    local link = job.link
    if link and link.by and job.me and link.by ~= job.me then return "other-creator" end
    return "locked"
end

-- Start of every job that needs the native event: find it by its marker.
local function startLocate(job, nextPhase)
    job.offset = cal.serverOffset()
    if not job.offset then finish(job, false, "no-time"); return end
    -- every job searches and verifies its event itself: an identity confirmed by an earlier job is never reused
    guard(api().OpenCalendar)
    job.cands = candidates(job)
    if nextPhase == "publish" and not cal.knownEvent(job.link) then
        -- never published before: only entries with its own title can be an earlier, unrecorded copy; the other entries of
        -- the day are foreign events and are not opened one by one (each opening is a calendar round trip)
        local keep = {}
        for _, cand in ipairs(job.cands) do if cand.same or cand.rank == 0 then keep[#keep + 1] = cand end end
        job.cands = keep
    end
    job.index = 1
    job.after = nextPhase
    job.phase = "open"
    advance(job)
end

local PHASES = {}

-- Was this event published (or linked) before? Then "not found" is not yet "deleted".
-- "Known" means a NATIVE identity exists or an earlier AddEvent may still show up: a stored native ID, a confirmed link, or a
-- recent unconfirmed write. History alone (link.at, adopted, an old "missing" mark, an old attempt) is no identity: a link
-- whose native event is gone and that holds no ID has nothing left to protect, so the publication creates it (0.9.87;
-- before, such a link ended in "not-found" for ever because verifiedMissing() never lets a known event through).
cal.ATTEMPT_WINDOW = 1800
function cal.knownEvent(link)
    if link == nil then return false end
    if link.eventID ~= nil or link.state == "synced" then return true end
    return link.attempt ~= nil and cal.now() - link.attempt < cal.ATTEMPT_WINDOW
        and link.err ~= "native-error" and link.err ~= "limit" and link.err ~= "locked"
end

-- A native event counts as gone only after repeated, spaced searches (at least two minutes apart) that all failed, two
-- when the guild list was readable at the time, three otherwise. Until then nothing is created again (no duplicates)
-- and the event stays "pending" instead of "failed".
cal.MISS_GAP = 120
function cal.verifiedMissing(job)
    local link = job.link
    local now = cal.now()
    if (link.missAt or 0) + cal.MISS_GAP <= now then
        link.misses, link.missAt = (link.misses or 0) + 1, now
    end
    local readable = (select(2, guard(api().GetNumGuildEvents)) or 0) > 0
    link.readable = readable
    -- A repeat counter is no proof of deletion (the calendar loads asynchronously, lists can be partial): the link stays
    -- "not found" until the player repairs it (search by marker) and, if nothing exists, confirms a republish.
    note(("%s %s: not found, search %d (guildList readable=%s) -> kept as not found, never concluded as deleted"):format(job.kind,
        tostring(job.id), link.misses or 0, tostring(readable)))
    return false
end

-- The calendar data counts as loaded when the guild list answers with entries: waiting for a "calendar updated" event
-- that will not come (nothing changed) only costs the full timeout (8 s) per job.
function cal.dataLoaded()
    local C = api()
    return (tonumber(select(2, guard(C.GetNumGuildEvents))) or 0) > 0
end

PHASES.start = function(job)
    local kind = job.kind
    if kind == "native" then return PHASES.nativeStart(job) end
    job.link = job.link or cal.link(job.guild, job.ev, true)
    if cal.inCombat() then return finish(job, false, "blocked") end
    if kind == "publish" then return startLocate(job, "publish") end
    if kind == "update" then return startLocate(job, "update") end
    if kind == "import" then return startLocate(job, "import") end
    if kind == "own" then return startLocate(job, "own") end
    if kind == "invite" then return startLocate(job, "invite") end
    if kind == "status" then return startLocate(job, "status") end
    if kind == "repair" then return startLocate(job, "repair") end
    if kind == "adopt" then return startLocate(job, "adopt") end
    finish(job, false, "kind")
end

PHASES.open = function(job)
    if job.waiting then return end
    if job.timedOut then
        if job.pendingWait then
            -- the calendar stayed busy for the whole wait: not the candidate's fault - ask once anyway
            job.pendingWait, job.timedOut, job.ignoreBusy = nil, nil, true
            note(("%s %s: op #%s calendar still busy after the wait - OpenEvent is called anyway"):format(job.kind, tostring(job.id), tostring(job.op)), job.guild)
        else
            job.timedOut, job.index = nil, job.index + 1
        end
    end
    job.pendingWait = nil
    local result = openNext(job)
    if result == nil then return finish(job, false, "blocked") end
    if result == false then
        if cal.knownEvent(job.link) and not job.relocated and job.after ~= "remove" and not cal.dataLoaded() then
            -- ForeverGuild has published this event before: one fresh look (calendar data loads asynchronously) before
            -- anything is concluded from "not found"
            job.relocated = true
            note(("%s %s: published earlier but not found (candidates=%d, %s), looking again"):format(job.kind, tostring(job.id),
                #(job.cands or {}), cal.snapshot()))
            guard(api().OpenCalendar)
            job.phase = "relocate"
            wait(job, { CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_UPDATE_GUILD_EVENTS = true })
            return
        end
        job.phase = job.after .. "Missing"
        return advance(job)
    end
end

PHASES.relocate = function(job)
    if job.waiting then return end
    job.cands = candidates(job)
    job.index = 1
    job.phase = "open"
    advance(job)
end

-- A candidate was opened: is it ours?
-- The calendar answers OpenEvent with CALENDAR_OPEN_EVENT, but late answers of an earlier call (or of the update that just ran)
-- look the same. GetEventInfo() has no event ID, so the opened event is compared with the list entry that was asked for
-- (title, start time): a mismatch is a stale answer - keep waiting for the real one instead of judging the wrong event.
local function openedMatches(ok, info, cand)
    if not cand or cand.title == nil then return true end
    if not ok or type(info) ~= "table" then return false end
    local a, b = norm(info.title), norm(cand.title)
    if a ~= b and a:sub(1, #b) ~= b and b:sub(1, #a) ~= a then return false end
    local t = info.time
    if type(t) == "table" and tonumber(t.hour) and tonumber(cand.hour) and (tonumber(t.hour) ~= tonumber(cand.hour)
        or (tonumber(t.minute) or 0) ~= (tonumber(cand.minute) or 0)) then return false end
    return true
end

PHASES.opened = function(job)
    local C = api()
    local ok, info = guard(C.GetEventInfo)
    local cand = job.cands[job.index]
    local link = job.link
    if job.timedOut then job.timedOut, job.stale = nil, 99 end         -- the real answer did not come: judge what is open now, once
    if job.staleIndex ~= job.index then job.staleIndex, job.stale = job.index, 0 end
    if cand and (job.stale or 0) < 3 and not openedMatches(ok, info, cand) then
        job.stale = (job.stale or 0) + 1
        note(("%s %s: op #%s ignored a stale CALENDAR_OPEN_EVENT: open event is '%s' %s:%02d, asked for %s '%s' %s:%02d - waiting for the real answer (%d)"):format(
            job.kind, tostring(job.id), tostring(job.op), ok and type(info) == "table" and tostring(info.title) or "?",
            ok and type(info) == "table" and type(info.time) == "table" and tostring(info.time.hour) or "?",
            ok and type(info) == "table" and type(info.time) == "table" and tonumber(info.time.minute) or 0, tostring(cand.eventID),
            tostring(cand.title), tostring(cand.hour), tonumber(cand.minute) or 0, job.stale), job.guild)
        job.phase = "opened"
        wait(job, { CALENDAR_OPEN_EVENT = true })
        return
    end
    if job.kind == "native" then return PHASES.nativeOpened(job, ok, info, cand) end
    -- ONE identification path for every operation: the stored native ID is the primary identity. Title, time and description
    -- only matter as an identity CONFLICT: the opened event carries the marker of a different ForeverGuild event.
    local marked = ok and type(info) == "table" and descriptionHas(info, job.ev)
    local otherMarker = ok and type(info) == "table" and not marked and cal.markerIn(info.description) or nil
    local sameID = ok and type(info) == "table" and link and link.eventID ~= nil and cand and cand.eventID ~= nil
        and tostring(cand.eventID) == tostring(link.eventID)
    local byID = sameID and not otherMarker and openedMatches(ok, info, cand)
    if sameID and otherMarker then
        note(("%s %s: native event %s carries the marker of another ForeverGuild event (%s) - identity conflict, not used"):format(
            tostring(job.kind), tostring(job.id), tostring(cand.eventID), tostring(otherMarker)))
    end
    if job.after == "repair" then
        -- repair looks at every candidate: two different events with our marker are ambiguous and are never guessed
        if ok and (marked or byID) then
            job.found = job.found or {}
            -- the same event is met again after the fresh look (relocate): counted once
            for _, known in ipairs(job.found) do
                if (cand.eventID ~= nil and known.eventID == cand.eventID) or (known.off == cand.off and known.day == cand.day
                    and known.index == cand.index) then cand = nil break end
            end
            if cand then job.found[#job.found + 1] = { eventID = cand.eventID, off = cand.off, day = cand.day, index = cand.index, title = info.title } end
        end
        job.index = job.index + 1
        job.phase = "open"
        return advance(job)
    end
    if ok and (marked or cal.matchesManual(job, info) or byID) then
        job.native = { eventID = cand.eventID, off = cand.off, day = cand.day, index = cand.index, info = info, title = cand.title,
            hour = cand.hour, minute = cand.minute }
        job.link.eventID = cand.eventID or job.link.eventID
        job.link.misses, job.link.missAt = nil, nil
        if byID and link.state == "pending" and link.err == "not-found" then
            -- an earlier operation reported "not found" although the event exists: the link is valid again
            link.err = nil
            if link.sig then link.state = "synced" end
        end
        job.phase = job.after .. "Found"
    else
        note(("%s %s: candidate %s (index %s) rejected: stored id=%s, opened title='%s', marker=%s, own marker=%s"):format(tostring(job.kind),
            tostring(job.id), tostring(cand and cand.eventID), tostring(cand and cand.index), tostring(link and link.eventID),
            ok and type(info) == "table" and tostring(info.title) or "?", tostring(otherMarker or (marked and "own") or "none"), tostring(marked == true)))
        job.index = job.index + 1
        job.phase = "open"
    end
    advance(job)
end

-- repair: "Kalenderverknüpfung reparieren" ----------------------------------------------------------------------------
-- Searches the native event by its stored ID, the guild list and the day of the event; accepts only entries that carry
-- the ForeverGuild marker of THIS event. One match relinks (the normal update follows), several are ambiguous, none
-- ends as "repair-none" and the player may republish after an explicit confirmation. Nothing is created or deleted here.
PHASES.repairMissing = function(job)
    local link = job.link
    local found = job.found or {}
    if #found > 1 and link.eventID ~= nil then
        -- several events qualify but one of them IS the stored link: it stays (nothing is replaced, nothing guessed)
        for _, entry in ipairs(found) do
            if tostring(entry.eventID) == tostring(link.eventID) then
                note(("repair %s: %d matching events, the stored link %s is kept (possible duplicates are not taken over)"):format(
                    tostring(job.id), #found, tostring(link.eventID)))
                found = { entry }
                break
            end
        end
    end
    if #found == 1 then
        local only = found[1]
        link.eventID, link.misses, link.missAt, link.attempt = only.eventID, nil, nil, nil
        link.state, link.err, link.sig = "pending", nil, nil
        note(("repair %s: relinked to native event %s"):format(tostring(job.id), tostring(only.eventID)))
        job.relinked = true
        finish(job, true)
        cal.update(job.guild, job.ev, job.ctx, true)       -- writes the marker/content into the relinked event
        return
    end
    if #found > 1 then
        link.state, link.err = "pending", "ambiguous"
        note(("repair %s: %d events carry the marker, not guessing"):format(tostring(job.id), #found))
        return finish(job, false, "ambiguous")
    end
    link.state, link.err = "pending", "not-found"
    link.misses, link.missAt = nil, nil
    link.repairNone = cal.now()
    link.markerSearchedAt = cal.now()
    note(("repair %s: no event with the marker (candidates=%d)"):format(tostring(job.id), #(job.cands or {})))
    finish(job, false, "repair-none")
end
PHASES.repairFound = PHASES.repairMissing

-- adopt: the player confirmed that a native event IS this ForeverGuild event ------------------------------------------------------------
-- Nothing is written to the calendar: the native ID replaces the old link (stale or none); the marker follows with the next
-- update (existing description kept). The event, its participants, roles and groups are not touched.
PHASES.adoptFound = function(job)
    local link, info = job.link, job.native and job.native.info
    link.state, link.err, link.at, link.tries = "synced", nil, cal.now(), 0
    link.sig, link.rev = cal.signature(job.ev, job.ctx), job.ev.rev
    if type(info) == "table" and cal.markerIn(info.description) then link.markerSeen = true end
    if not job.ev.calPub and job.ctx and job.ctx.send then cal.markPublished(job.ev, job.ctx.send, cal.now()) end
    job.didUpdate = true
    note(("adopt %s: linked to native event %s (previous link %s)"):format(tostring(job.id), tostring(link.eventID), tostring(link.oldEventID)))
    finish(job, true)
    cal.import(job.guild, job.ev, job.ctx)
end
local openFailed
PHASES.adoptMissing = function(job)
    if openFailed(job) then return end
    job.link.state, job.link.err = "pending", "not-found"
    note(("adopt %s: the confirmed native event %s could not be opened"):format(tostring(job.id), tostring(job.link.eventID)))
    finish(job, false, "not-found")
end

-- publish ----------------------------------------------------------------------------------------------------------------
PHASES.publishFound = function(job)
    -- already there (own earlier run, another organizer, or an unclear earlier result): adopt, then update if needed
    local link, info = job.link, job.native and job.native.info
    local content = cal.content(job.ev, job.ctx)
    link.state, link.err = "synced", nil
    link.at = cal.now()
    if type(info) == "table" and info.title == content.title and info.description == content.description then
        if not job.ev.calPub and job.ctx and job.ctx.send then cal.markPublished(job.ev, job.ctx.send, cal.now()) end
        link.sig, link.rev = cal.signature(job.ev, job.ctx), job.ev.rev
        return finish(job, true)
    end
    link.sig, link.rev = nil, job.ev.rev
    job.phase = "updateFound"
    advance(job)
end

-- A matching native event exists that is not linked: creating another one would be a duplicate. The player links it
-- (repair dialog); only an explicit republish (nothing matched) creates.
local function needsLink(job)
    if job.republish then return false end
    local scan = cal.scan(job.guild, job.ev, job.ctx, true)
    if #scan.exact == 0 then return false end
    note(("%s %s: %d existing native event(s) match title, date and time (ids %s) - not creating a duplicate, link needed"):format(
        job.kind, tostring(job.id), #scan.exact, (function() local ids = {} for _, c in ipairs(scan.exact) do ids[#ids + 1] = tostring(c.eventID) end return table.concat(ids, ",") end)()),
        job.guild)
    job.link.err = nil
    return true
end

PHASES.publishCreate = function(job)
    local C = api()
    if needsLink(job) then return finish(job, false, "needs-link") end
    if not job.closedFirst then
        -- the native UI closes the selected event before a new one is created (CalendarFrame_CloseEvent); an event that an earlier
        -- job left open must not be the context in which CanAddEvent() and the new edit buffer are judged. CloseEvent does not save.
        job.closedFirst = true
        local okOpen, isOpen = guard(C.IsEventOpen)
        if type(C.CloseEvent) == "function" and (not okOpen or isOpen ~= false) then
            guard(C.CloseEvent)
            note(("publish %s: closed the open calendar event before creating (%s)"):format(tostring(job.id), snapshot()), job.guild)
        end
    end
    local ok, reason = mayWrite(job)
    cal.diagGuild = job.guild
    if not ok and reason == "busy" and (job.busyWaits or 0) < 2 then
        job.busyWaits = (job.busyWaits or 0) + 1
        note(("publish %s: calendar busy (action pending), waiting"):format(tostring(job.id)))
        job.phase = "publishCreate"
        wait(job, { CALENDAR_ACTION_PENDING = true })
        return
    end
    if not ok and reason == "cannot-add" and not job.addChecked then
        -- one fresh look before believing it: the answer depends on calendar data that loads asynchronously
        job.addChecked = true
        note(("publish %s: CanAddEvent=false, refreshing once (%s)"):format(tostring(job.id), snapshot()))
        guard(C.OpenCalendar)
        job.phase = "publishCreate"
        wait(job, { CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_UPDATE_GUILD_EVENTS = true })
        return
    end
    if not ok then
        note(("publish %s: not started (%s) %s"):format(tostring(job.id), tostring(reason), snapshot()))
        return finish(job, false, reason == "combat" and "blocked" or reason)
    end
    if guildEventsEnabled() == false and not job.guildChecked then
        -- the value contradicts earlier successful runs: ask for fresh guild data once, then try anyway
        job.guildChecked = true
        note(("publish %s: AreGuildEventsEnabled=false, refreshing once and trying anyway (%s)"):format(tostring(job.id), snapshot()))
        guard(C.OpenCalendar)
        local info = _G.C_GuildInfo
        if info and type(info.GuildRoster) == "function" then pcall(info.GuildRoster) end
        job.phase = "publishCreate"
        wait(job, { CALENDAR_UPDATE_GUILD_EVENTS = true, CALENDAR_UPDATE_EVENT_LIST = true })
        return
    end
    -- Everything up to here only reads. The write (new event + AddEvent) needs a hardware event: without one the job
    -- waits, visibly, for the next click (the sync dialog or the event's own button) and nothing is created.
    job.phase = "publishWrite"
    if not cal.hardware then
        job.needsClick = true
        job.restart = "publishWrite"
        note(("publish %s: ready - AddEvent needs a click, waiting for the user (%s)"):format(tostring(job.id), snapshot()))
        return finish(job, false, "blocked")
    end
    advance(job)
end

-- The write itself: runs inside the click that started it, without any wait before AddEvent.
PHASES.publishWrite = function(job)
    local C = api()
    job.needsClick, job.restart = nil, nil
    if needsLink(job) then return finish(job, false, "needs-link") end
    local ok = mayWrite(job)
    if not ok then
        -- busy or CanAddEvent=false right now: back to the checks (they wait / refresh and then ask for a click again)
        job.phase = "publishCreate"
        return advance(job)
    end
    job.link.state = "unclear"           -- written first: a crash or a lost answer is found again by its marker
    job.link.attempt = cal.now()
    cal.inventory(job, "before AddEvent")
    -- an event opened while searching (a candidate that turned out to be foreign) must not be the edit buffer of the new one
    if type(C.CloseEvent) == "function" then guard(C.CloseEvent) end
    job.native = nil                     -- the edit buffer is a NEW event now: no context of a found event applies
    if not cal.writeAllowed("CreateGuildSignUpEvent") then
        job.link.attempt, job.link.state = nil, job.link.state == "unclear" and "none" or job.link.state
        note(("publish %s: native writes are locked (phase %s) - nothing created"):format(tostring(job.id), cal.writePhase()))
        return finish(job, false, "write-locked")
    end
    local made, madeErr = guard(C.CreateGuildSignUpEvent)
    if not made then
        note(("publish %s: CreateGuildSignUpEvent refused (%s)"):format(tostring(job.id), tostring(madeErr)))
        job.link.attempt, job.link.state = nil, "none"           -- the write was refused: nothing exists yet
        return finish(job, false, "blocked")
    end
    if not setFields(job) then
        note(("publish %s: EventSet* refused (%s)"):format(tostring(job.id), tostring(job.error)))
        job.link.attempt, job.link.state = nil, "none"           -- the write was refused: nothing exists yet
        return finish(job, false, "blocked")
    end
    local canEdit = C.EventCanEdit and select(2, guard(C.EventCanEdit))
    local okInfo, info = guard(C.GetEventInfo)
    note(("publish %s: %s EventCanEdit=%s typeWanted=%s typeRead=%s titleRead=%s"):format(tostring(job.id), snapshot(),
        tostring(canEdit), tostring(cal.content(job.ev, job.ctx).type), tostring(okInfo and type(info) == "table" and info.eventType),
        tostring(okInfo and type(info) == "table" and info.title ~= nil)))
    if okInfo and type(info) == "table" and info.title ~= nil and info.title ~= cal.content(job.ev, job.ctx).title then
        -- the edit buffer is not the new event (e.g. an existing event is still selected): never add or overwrite
        note(("publish %s: edit buffer title '%s' differs from the new event - AddEvent not called"):format(tostring(job.id), tostring(info.title)))
        job.link.attempt, job.link.state = nil, "none"
        job.error = "buffer"
        return finish(job, false, "native-error")
    end
    local added, addErr = protectedCall(job, "AddEvent")
    cal.hardware = false                 -- one click, one protected write: the next event needs its own click
    if not added then
        note(("publish %s: AddEvent refused (%s)"):format(tostring(job.id), tostring(addErr)))
        job.link.attempt, job.link.state = nil, "none"           -- the write was refused: nothing exists yet
        if addErr == "action-blocked" then return finish(job, false, "action-blocked") end
        return finish(job, false, "blocked")
    end
    job.phase = "afterAdd"
    wait(job, { CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_UPDATE_GUILD_EVENTS = true, CALENDAR_ACTION_PENDING = true })
end

-- The calendar answered (or the wait ran out): look for the event again; only a found marker confirms it.
PHASES.afterAdd = function(job)
    if job.waiting then return end
    job.waiting = nil
    job.verifying = true
    guard(api().OpenCalendar)
    job.cands = candidates(job)
    job.index = 1
    job.after = "confirm"
    job.phase = "open"
    advance(job)
end

-- What did the calendar answer? The error text is localized by the client; it is compared with the client's own strings
-- when those exist, otherwise it stays a plain native error (never assumed to be a missing right).
local function sameText(text, names)
    for _, name in ipairs(names) do
        local value = _G[name]
        if type(value) == "string" and value ~= "" and value == text then return true end
    end
    return false
end
function cal.errorKind(text)
    if type(text) == "string" and text:find("NO_COMMUNITY_INVITES", 1, true) then return "no-invites" end
    if sameText(text, { "CALENDAR_ERROR_NO_COMMUNITY_INVITES", "ERR_CALENDAR_NO_COMMUNITY_INVITES" }) then return "no-invites" end
    if sameText(text, { "ERR_CALENDAR_PERMISSIONS", "CALENDAR_ERROR_PERMISSIONS", "CALENDAR_ERROR_NO_PERMISSION" }) then return "locked" end
    if sameText(text, { "ERR_CALENDAR_EVENTS_EXCEEDED", "CALENDAR_ERROR_EVENTS_EXCEEDED", "ERR_CALENDAR_GUILD_EVENTS_EXCEEDED" }) then
        return "limit"
    end
    return "native-error"
end

PHASES.confirmCreate = function(job)
    -- The calendar list is refreshed asynchronously: look once more after a short wait before giving up.
    if not job.rechecked then
        job.rechecked = true
        note(("publish %s: marker not found after AddEvent, waiting once more"):format(tostring(job.id)))
        job.phase = "afterAdd"
        wait(job, { CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_UPDATE_GUILD_EVENTS = true })
        return
    end
    -- The marker could not be read (several events with the same title and time make the search ambiguous), but the write itself
    -- is proven by the inventory: exactly ONE native event is new since AddEvent and it matches title, date and time. It is
    -- taken over by its ID (never published again); the marker is appended by the next update, the description is kept.
    if not job.nativeError and job.invBefore then
        local scan = cal.scan(job.guild, job.ev, job.ctx, true)
        local fresh = {}
        for _, cand in ipairs(scan.exact) do
            if cand.eventID ~= nil and job.invBefore[cand.eventID] == nil then fresh[#fresh + 1] = cand end
        end
        if #fresh == 1 then
            local cand = fresh[1]
            note(("publish %s: marker not read, but exactly one new native event matches title, date and time (id %s) - taken over by ID"):format(
                tostring(job.id), tostring(cand.eventID)))
            job.link.eventID, job.link.nativeTitle, job.link.adopted, job.link.markerSeen = cand.eventID, cand.title, true, nil
            return PHASES.confirmFound(job)
        end
    end
    note(("publish %s: not confirmed (nativeError=%s)"):format(tostring(job.id), tostring(job.nativeError)))
    if job.nativeError then
        -- the calendar itself reported an error for this write: a definite result, not an open question
        local kind = cal.errorKind(job.nativeError)
        job.link.state, job.link.err, job.link.nativeText = "failed", kind, job.nativeError
        job.link.attempt = nil              -- a refusal by the calendar itself: nothing was created, a later try is no duplicate
        return finish(job, false, kind)
    end
    -- not found after the add: not confirmed, never published a second time automatically
    job.link.state = "unclear"
    job.link.err = "not-confirmed"
    finish(job, false, "not-confirmed")
end

PHASES.confirmMissing = PHASES.confirmCreate

PHASES.confirmFound = function(job)
    local link = job.link
    job.didCreate = true
    cal.inventory(job, "after confirmed")
    if not job.ev.calPub and job.ctx and job.ctx.send then cal.markPublished(job.ev, job.ctx.send, cal.now()) end
    link.state, link.err, link.tries = "synced", nil, 0
    link.sig, link.rev, link.at = cal.signature(job.ev, job.ctx), job.ev.rev, cal.now()
    link.by = job.me or link.by
    -- the participants of the new event are only READ, and before the next event is prepared (front of the queue); queued
    -- before the publication ends so that both belong to one result of this event
    if cal.import(job.guild, job.ev, job.ctx, "publish-confirmed") then
        table.insert(cal.queue, 1, table.remove(cal.queue))
    end
    finish(job, true)
end

PHASES.publishMissing = function(job)
    if job.ev.status == "cancelled" then return finish(job, true) end
    if not job.republish and openFailed(job) then return end
    if cal.knownEvent(job.link) and not job.republish and not cal.verifiedMissing(job) then
        job.link.state, job.link.err = "pending", "not-found"
        return finish(job, false, "not-found")
    end
    job.link.eventID = nil
    job.link.misses, job.link.missAt, job.link.err = nil, nil, nil
    job.phase = "publishCreate"
    advance(job)
end

-- update -----------------------------------------------------------------------------------------------------------------
-- The stored native ID exists in the loaded calendar but this operation could not open or read it. That is the result of
-- THIS operation only: the link (identity), the publication and the update state stay as they are.
function openFailed(job)
    local link = job.link
    if not (link and link.eventID ~= nil and job.guild and cal.supported()) then return false end
    if not cal.scan(job.guild, job.ev, job.ctx, true).ownPresent then return false end
    link.lastOp = { op = job.kind, err = "not-opened", at = cal.now() }
    note(("%s %s: native event %s exists in the calendar but could not be opened/read by op #%s - link unchanged"):format(job.kind,
        tostring(job.id), tostring(link.eventID), tostring(job.op)), job.guild)
    finish(job, false, "not-opened")
    return true
end

PHASES.updateMissing = function(job)
    if openFailed(job) then return end
    -- the link points to nothing any more: report it, the next publish recreates it deliberately
    cal.verifiedMissing(job)
    job.link.state, job.link.err = "pending", "not-found"
    finish(job, false, "not-found")
end

PHASES.updateFound = function(job)
    local ev, link = job.ev, job.link
    if link.sig == cal.signature(ev, job.ctx) and link.state == "synced" and job.kind == "update" and not job.force then
        return finish(job, true)
    end
    if job.needsClick then
        -- resumed by a click: the event must still be the one that was opened for this job (nothing else ran meanwhile)
        job.needsClick, job.restart = nil, nil
        if not cal.verifyOpened(job) then
            job.relocated, job.phase = nil, "start"
            return advance(job)
        end
    end
    if not job.needsClick and job.kind == "update" then
        local diffs = cal.contentDiff(job)
        if diffs and #diffs == 0 then
            -- nothing differs: no write, the stored state is brought up to date (a changed signature alone is no reason to write)
            note(("update %s: the calendar event already carries this content - no write"):format(tostring(job.id)), job.guild)
            link.state, link.err, link.tries = "synced", nil, 0
            link.sig, link.rev, link.at = cal.signature(ev, job.ctx), ev.rev, cal.now()
            return finish(job, true)
        end
        if diffs then note(("update %s: differences: %s"):format(tostring(job.id), table.concat(diffs, "; ")), job.guild) end
    end
    local can = canEditOpen(job)
    if can == nil then
        job.phase = "updateFound"
        wait(job, { CALENDAR_UPDATE_EVENT = true, CALENDAR_UPDATE_INVITE_LIST = true, CALENDAR_ACTION_PENDING = true })
        return
    end
    if can == false then
        note(("%s %s: opened event cannot be edited by this character (link.by=%s me=%s)"):format(job.kind, tostring(job.id),
            tostring(job.link.by), tostring(job.me)))
        return finish(job, false, lockedReason(job))
    end
    local ok, reason = mayWrite(job)
    if not ok then return finish(job, false, reason == "combat" and "blocked" or reason) end
    -- C_Calendar.UpdateEvent is #hwevent (confirmed by the client: ADDON_ACTION_BLOCKED from the CALENDAR_OPEN_EVENT handler).
    -- The event stays open and the job waits for a click; nothing else runs meanwhile (the queue is paused behind it).
    if not cal.hardware then
        job.needsClick, job.restart, job.action = true, "updateFound", "UpdateEvent"
        note(("update %s: ready - UpdateEvent needs a click, waiting for the user"):format(tostring(job.id)))
        return finish(job, false, "blocked")
    end
    -- identity is checked here, BEFORE the first EventSet* (apply() repeats it for every field, protectedCall before UpdateEvent)
    local verified, verifyWhy = cal.verifyOpened(job)
    if not verified then
        note(("%s %s: opened event is not the expected native event (%s) - nothing written"):format(job.kind, tostring(job.id), tostring(verifyWhy)), job.guild)
        return finish(job, false, "wrong-context")
    end
    if not cal.writeAllowed("UpdateEvent", true) then return finish(job, false, "write-locked") end
    if not setFields(job) then return finish(job, false, job.error == "wrong-context" and "wrong-context" or job.error == "write-phase" and "write-locked" or "blocked") end
    local done, why = protectedCall(job, "UpdateEvent")
    cal.hardware = false                 -- one click, one protected write
    if not done then
        if why == "action-blocked" then
            job.link.state, job.link.err = "pending", "action-blocked"
            return finish(job, false, "action-blocked")
        end
        if why == "wrong-context" then return finish(job, false, "wrong-context") end
        return finish(job, false, "blocked")
    end
    job.phase = "afterUpdate"
    wait(job, { CALENDAR_UPDATE_EVENT = true, CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_ACTION_PENDING = true })
end

-- The update only counts when the event read back from the calendar carries the new content (UpdateEvent returning
-- without an error is no proof: a blocked call does not raise one).
PHASES.afterUpdate = function(job)
    if job.waiting then return end
    if job.nativeError then return finish(job, false, job.nativeError) end
    guard(api().OpenCalendar)
    job.cands = candidates(job)
    job.index = 1
    job.after = "updateVerify"
    job.phase = "open"
    advance(job)
end

local function updateVerified(job)
    local link, info = job.link, job.native and job.native.info
    local content = cal.content(job.ev, job.ctx)
    if type(info) == "table" and info.title == content.title and info.description == (job.descOverride or content.description) then
        job.didUpdate = true
        if link.adopted then link.markerSeen, link.nativeTitle = true, content.title end
        link.state, link.err, link.tries = "synced", nil, 0
        link.sig, link.rev, link.at = cal.signature(job.ev, job.ctx), job.ev.rev, cal.now()
        return finish(job, true)
    end
    link.state, link.err = "pending", "not-confirmed"
    note(("update %s: read back differs from the wanted content - not confirmed"):format(tostring(job.id)))
    finish(job, false, "not-confirmed")
end
PHASES.updateVerifyFound = updateVerified
PHASES.updateVerifyMissing = function(job)
    if openFailed(job) then return end
    job.link.state, job.link.err = "pending", "not-found"
    finish(job, false, "not-found")
end

-- remove: deleting native events is NOT available (0.9.85). A cancelled ForeverGuild event leaves its calendar event and its
-- link untouched. A later deletion needs an explicit confirmation by the player, a freshly verified identity and the
-- confirmed native answer - none of that exists yet, so there is no phase for it (cal.enqueue refuses kind "remove").

-- import: read the sign-ups of the opened event -----------------------------------------------------------------
PHASES.importMissing = function(job)
    local link = job.link
    if link.state == "synced" and openFailed(job) then return end
    if link.state ~= "synced" then return finish(job, true) end      -- not published (yet): nothing to read
    cal.verifiedMissing(job)
    link.state, link.err = "pending", "not-found"
    finish(job, false, "not-found")
end

PHASES.importFound = function(job)
    local C = api()
    if job.ev and job.ev.native and job.native and job.native.info then cal.refreshNative(job, job.native.info) end
    -- the list arrives asynchronously after OpenEvent; use it at once when it is already loaded
    if (select(2, guard(C.GetNumInvites)) or 0) > 0 then
        cal.readInvites(job, true)
        return finish(job, true)
    end
    job.phase = "read"
    wait(job, { CALENDAR_UPDATE_INVITE_LIST = true })
end

PHASES.read = function(job)
    if job.waiting then return end
    -- the wait ran out: use what is loaded, flagged as incomplete (never used to remove anyone)
    cal.readInvites(job, false)
    finish(job, true)
end


-- Native guild events -> ForeverGuild (0.9.88) --------------------------------------------------------------------------------
-- Guild events that were created in the Blizzard calendar (by a player with or without ForeverGuild) are taken over as events of
-- the "Groups & Events" board. Reading only: nothing is written to the calendar and nothing is sent to the guild (every client
-- with the event in its calendar builds the same event, see events.importNative). Source of the behaviour: Blizzard_Calendar of
-- build 71309 (wow-ui-source branch "forever"): guild sign-up events have calendarType "GUILD_EVENT", the creator is the invite
-- with modStatus "CREATOR", every member is invited automatically (inviteType Signup, status NotSignedup until the answer).
--   native store: root.native[tostring(eventID)] = { kind = "imported" | "mirror" | "skip" | "retry", fg = id, at, tries, why }
--   imported  the ForeverGuild event of this native event exists (the link of that event holds the native ID)
--   mirror    carries the marker of a ForeverGuild event: ForeverGuild's own network data is the source, nothing is imported
--   skip      no guild sign-up event, or not importable (reason in why)
--   retry     the read ended without a result (invite list or creator not loaded yet): tried again later, NATIVE_TRIES at most
function cal.nativeMap(guild)
    local root = cal.store(guild)
    root.native = root.native or {}
    return root.native
end

-- IDs that already belong to a ForeverGuild event of this guild (own links), compared as text.
local function knownNativeIDs(guild)
    local known = {}
    for _, link in pairs(cal.store(guild).links) do
        if link.eventID ~= nil then known[tostring(link.eventID)] = true end
    end
    return known
end

-- All guild sign-up events of the calendar in the next months, from the guild list and the day lists (read only, nothing
-- opened). Each entry: eventID, title, starts, off/day/index (where OpenEvent finds it), clubID, eventType, hour, minute.
function cal.nativeCandidates(_, now)
    local C = api()
    local offset = cal.serverOffset()
    local found, order = {}, {}
    if not C or not offset then return order end
    local function add(entry)
        if entry.eventID == nil then return end
        local key = tostring(entry.eventID)
        local old = found[key]
        if old then
            for field, value in pairs(entry) do if old[field] == nil then old[field] = value end end
            return
        end
        found[key] = entry
        order[#order + 1] = entry
    end
    local count = tonumber(select(2, guard(C.GetNumGuildEvents))) or 0
    for index = 1, math.min(count, 100) do
        local ok, info = guard(C.GetGuildEventInfo, index)
        local at = ok and timeOf(info)
        if at and info.eventID ~= nil and at.year then
            add({ eventID = info.eventID, title = info.title, hour = at.hour, minute = at.minute, calendarType = info.calendarType,
                eventType = info.eventType, clubID = info.clubID, at = at })
        end
    end
    local current = _G.C_DateAndTime and _G.C_DateAndTime.GetCurrentCalendarTime and select(2, guard(_G.C_DateAndTime.GetCurrentCalendarTime))
    if type(current) == "table" and current.year and current.month and C.GetNumDayEvents then
        for off = 0, cal.NATIVE_MONTHS do
            local days = 31
            local okMonth, monthInfo = guard(C.GetMonthInfo, off)
            if okMonth and type(monthInfo) == "table" and tonumber(monthInfo.numDays) then days = tonumber(monthInfo.numDays) end
            for day = 1, days do
                local okCount, dayCount = guard(C.GetNumDayEvents, off, day)
                if okCount and (tonumber(dayCount) or 0) > 0 then
                    for _, entry in ipairs((cal.dayEntries(off, day, 30))) do
                        if entry.eventID ~= nil and entry.year then
                            add({ eventID = entry.eventID, title = entry.title, hour = entry.hour, minute = entry.minute, calendarType = entry.calendarType,
                                eventType = entry.eventType, clubID = entry.clubID, off = off, day = day, index = entry.index,
                                at = { year = entry.year, month = entry.month, monthDay = entry.monthDay, hour = entry.hour, minute = entry.minute } })
                        end
                    end
                end
            end
        end
    end
    local result = {}
    for _, entry in ipairs(order) do
        entry.starts = cal.fromCalendar(entry.at, offset)
        -- only guild sign-up events of the future that ForeverGuild accepts (a missing calendarType is NOT assumed to be one)
        if tostring(entry.calendarType) == "GUILD_EVENT" and entry.starts and entry.starts > now and entry.starts <= now + events.MAX_AHEAD then
            result[#result + 1] = entry
        end
    end
    table.sort(result, function(a, b) if a.starts ~= b.starts then return a.starts < b.starts end return tostring(a.eventID) < tostring(b.eventID) end)
    return result
end

-- A ForeverGuild event with the same title and start that is not itself an import: the native event is probably its copy that
-- was written without a marker. It is never imported (no duplicate) and shown as a suspected duplicate.
local function lookalike(guild, entry)
    local title = norm(entry.title)
    for _, ev in pairs(events.all(guild)) do
        if not ev.stub and not ev.native and ev.starts == entry.starts and norm(ev.title) == title then return ev end
    end
    return nil
end

-- Which candidates need a job: never read, or read without a result (limited tries, spaced by NATIVE_EVERY).
function cal.nativeTodo(guild, now)
    local map, known, todo, suspected = cal.nativeMap(guild), knownNativeIDs(guild), {}, 0
    for _, entry in ipairs(cal.nativeCandidates(guild, now)) do
        local key = tostring(entry.eventID)
        local state = map[key]
        -- left out: an own event of this client (its link is the identity), a decided native event, a retry that is not due yet
        local decided = state and (state.kind == "imported" or state.kind == "mirror" or state.kind == "skip")
        local waiting = state and state.kind == "retry" and ((state.tries or 0) >= cal.NATIVE_TRIES or (state.at or 0) + cal.NATIVE_EVERY > now)
        if not (known[key] or decided or waiting) then
            local twin = lookalike(guild, entry)
            if twin then
                map[key] = { kind = "skip", why = "lookalike", fg = events.id(twin.owner, twin.token), at = now }
                suspected = suspected + 1
            else
                todo[#todo + 1] = entry
            end
        end
    end
    return todo, suspected
end

-- Queues the read of up to `limit` native events. Returns the number of jobs.
function cal.importNative(guild, entry, ctx)
    local job = { kind = "native", id = "native:" .. tostring(entry.eventID), guild = guild, ctx = ctx, cand = entry,
        me = ctx and ctx.player and ctx.player() or nil, apply = ctx and ctx.calendarApply, after = "native" }
    return cal.enqueue(job)
end

-- The search for native events: throttled (NATIVE_EVERY), never while the player uses the calendar window, in combat or
-- while a job runs. force: an explicit action (synchronize button) ignores the throttle.
function cal.discoverNative(guild, now, ctx, force)
    if not guild or not cal.setting("enabled") or not cal.setting("import") or not cal.supported() or cal.paused then return 0 end
    if cal.inCombat() or (not force and cal.busy()) then return 0 end
    if not force and cal.userBusy and cal.userBusy() then return 0 end
    local root = cal.store(guild)
    if not force and (root.nativeAt or 0) + cal.NATIVE_EVERY > now then return 0 end
    guard(api().OpenCalendar)
    local todo, suspected = cal.nativeTodo(guild, now)
    root.nativeAt = cal.dataLoaded() and now or (now - cal.NATIVE_EVERY + 60)
    local queued = 0
    for _, entry in ipairs(todo) do
        if queued >= (force and 20 or cal.NATIVE_MAX) then break end
        if cal.importNative(guild, entry, ctx) then queued = queued + 1 end
    end
    cal.result.suspected = (cal.result.suspected or 0) + suspected
    if queued > 0 then
        note(("native import: %d guild event(s) to read (%d candidates, %d suspected duplicates)"):format(queued, #todo, suspected), guild)
    end
    return queued
end

local function nativeDone(job, ok, reason)
    local C = api()
    if type(C.CloseEvent) == "function" and not (cal.userBusy and cal.userBusy()) then guard(C.CloseEvent) end
    return finish(job, ok, reason)
end

local function nativeMark(job, state)
    local entry = job.cand
    state.at = cal.now()
    cal.nativeMap(job.guild)[tostring(entry.eventID)] = state
end

local function nativeRetry(job, why)
    local entry = job.cand
    local old = cal.nativeMap(job.guild)[tostring(entry.eventID)]
    nativeMark(job, { kind = "retry", why = why, tries = ((old and old.tries) or 0) + 1 })
    note(("native %s: no result (%s), try %d of %d"):format(tostring(entry.eventID), why, cal.nativeMap(job.guild)[tostring(entry.eventID)].tries, cal.NATIVE_TRIES), job.guild)
    return nativeDone(job, false, "incomplete")
end

PHASES.nativeStart = function(job)
    if cal.inCombat() then return finish(job, false, "blocked") end
    job.offset = cal.serverOffset()
    if not job.offset then return finish(job, false, "no-time") end
    guard(api().OpenCalendar)
    local cand = job.cand
    -- the day index is only valid for the moment it was read: ask for the current place of this native ID
    local C = api()
    local okWhere, where = guard(C.GetEventIndexInfo, cand.eventID)
    if okWhere and type(where) == "table" and where.eventIndex then
        cand.off, cand.day, cand.index = where.offsetMonths, where.monthDay, where.eventIndex
    end
    if cand.off == nil or cand.day == nil or cand.index == nil then return finish(job, false, "not-found") end
    job.cands, job.index = { cand }, 1
    job.phase = "open"
    advance(job)
end

PHASES.nativeMissing = function(job)
    local entry = job.cand
    note(("native %s: could not be opened"):format(tostring(entry.eventID)), job.guild)
    return finish(job, false, "not-found")
end

-- Is the opened event the native event of this job? true / false by native ID, nil when the client cannot say.
local function nativeIdentity(cand)
    local C = api()
    if type(C.GetEventIndex) ~= "function" or type(C.GetDayEvent) ~= "function" then return nil end
    local okIndex, at = guard(C.GetEventIndex)
    if not (okIndex and type(at) == "table" and at.monthDay ~= nil and at.eventIndex ~= nil) then return nil end
    local okDay, day = guard(C.GetDayEvent, at.offsetMonths or 0, at.monthDay, at.eventIndex)
    if not (okDay and type(day) == "table" and day.eventID ~= nil) then return nil end
    return tostring(day.eventID) == tostring(cand.eventID), day
end

PHASES.nativeOpened = function(job, ok, info, cand)
    local C = api()
    if not ok or type(info) ~= "table" then return nativeDone(job, false, "not-opened") end
    local same, day = nativeIdentity(cand)
    if same == false then
        note(("native %s: the opened event has another native ID - nothing is read from it"):format(tostring(cand.eventID)), job.guild)
        return nativeDone(job, false, "wrong-context")
    end
    local calendarType = tostring(info.calendarType or (day and day.calendarType))
    if calendarType ~= "GUILD_EVENT" then
        nativeMark(job, { kind = "skip", why = calendarType })
        note(("native %s: calendar type %s is not a guild sign-up event - not imported"):format(tostring(cand.eventID), calendarType), job.guild)
        return nativeDone(job, true)
    end
    local marker = cal.markerIn(info.description)
    if marker then
        local fg
        for key in pairs(events.all(job.guild)) do if cal.shortId(key) == marker or key == marker then fg = key break end end
        nativeMark(job, { kind = "mirror", fg = fg or marker })
        note(("native %s: carries the ForeverGuild marker %s - its ForeverGuild event is the source, nothing imported"):format(tostring(cand.eventID), marker), job.guild)
        return nativeDone(job, true)
    end
    job.info = info
    job.phase = "nativeRead"
    local loaded = (select(2, guard(C.GetNumInvites)) or 0) > 0
    if loaded then return advance(job) end
    wait(job, { CALENDAR_UPDATE_INVITE_LIST = true })
end

-- The creator (modStatus "CREATOR" of the invite list) identifies the event's organizer. Without it the event is not created:
-- an owner that is guessed would give another ID than the other clients build (duplicates). The owner is the creator's GUID
-- (the same on every client, whether or not the creator is still in the guild roster); only an invite without a GUID falls back
-- to the member lookup of the UI.
PHASES.nativeRead = function(job)
    if job.waiting then return end
    local C, cand, info, guild, ctx = api(), job.cand, job.info, job.guild, job.ctx
    local creator
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local ok, invite = guard(C.EventGetInvite, index)
        if ok and type(invite) == "table" and tostring(invite.modStatus) == "CREATOR" then creator = invite break end
    end
    if not creator then
        if not job.listWaited and not job.timedOut then
            job.listWaited = true
            job.phase = "nativeRead"
            wait(job, { CALENDAR_UPDATE_INVITE_LIST = true })
            return
        end
        return nativeRetry(job, "creator")
    end
    local owner = type(creator.guid) == "string" and creator.guid ~= "" and creator.guid or (ctx and ctx.calendarMember and ctx.calendarMember(creator)) or nil
    local now = cal.now()
    local starts = type(info.time) == "table" and cal.fromCalendar(info.time, job.offset) or cand.starts
    if not owner or not starts then return nativeRetry(job, owner and "time" or "member") end
    local spec = { owner = owner, ownerName = creator.name, nativeID = cand.eventID, clubID = cand.clubID, title = info.title or cand.title,
        desc = info.description, starts = starts, nativeType = info.eventType }
    local ev, created = events.importNative(guild, spec, now)
    if not ev then
        nativeMark(job, { kind = "skip", why = tostring(created) })
        note(("native %s: not imported (%s)"):format(tostring(cand.eventID), tostring(created)), guild)
        return nativeDone(job, true)
    end
    local id = idOf(ev)
    local link = cal.link(guild, ev, true)
    link.eventID, link.state, link.err, link.at, link.origin = cand.eventID, "synced", nil, now, "native"
    link.rev, link.sig = ev.rev, cal.signature(ev, ctx)
    nativeMark(job, { kind = "imported", fg = id })
    job.ev, job.link = ev, link
    if not created then cal.refreshNative(job, info) end
    job.didImport = created
    if created then
        cal.result.importedList = cal.result.importedList or {}
        cal.result.importedList[#cal.result.importedList + 1] = ev.title
        note(("native %s: imported as %s (organizer %s, %s)"):format(tostring(cand.eventID), id, tostring(creator.name), tostring(ev.title)), guild)
        fire("imported", ev)
    end
    cal.readInvites(job, job.listComplete ~= false)
    link.importAt = now
    return nativeDone(job, true)
end

-- Title, description and start of an imported event follow the native event (reads only).
function cal.refreshNative(job, info)
    local ev = job.ev
    if not ev or not ev.native or type(info) ~= "table" then return false end
    local starts = type(info.time) == "table" and job.offset and cal.fromCalendar(info.time, job.offset) or nil
    if not starts and type(info.time) == "table" then
        local offset = cal.serverOffset()
        starts = offset and cal.fromCalendar(info.time, offset) or nil
    end
    local changed = events.refreshNative(ev, { title = info.title, desc = info.description, starts = starts }, cal.now())
    if changed then
        local link = job.link or cal.link(job.guild, ev)
        if link then link.rev, link.sig = ev.rev, cal.signature(ev, job.ctx) end
        note(("native %s: changed in the calendar, ForeverGuild event %s follows"):format(tostring(ev.native.id), tostring(idOf(ev))), job.guild)
        fire("imported", ev)
    end
    return changed
end

-- own sign-up of this character --------------------------------------------------------------------------------
-- The native event of a participant job was not found: that is never a success. Unsynced events have nothing to
-- transfer yet (skipped, no claim); a linked event that cannot be found blocks the participant operation as "pending".
local function participantMissing(job)
    local link = job.link
    if openFailed(job) then return end
    if link.state ~= "synced" then
        -- the publish of this very event is still queued (waiting for its click): follow it instead of giving up
        for _, other in ipairs(cal.queue) do
            if other ~= job and other.kind == "publish" and other.id == job.id then
                job.restart = "start"
                return finish(job, false, "blocked")
            end
        end
        job.skipReason = "not-published"
        return finish(job, false, "not-published")
    end
    link.state, link.err = "pending", "not-found"
    return finish(job, false, "not-found")
end
PHASES.ownMissing = participantMissing

-- The own invite of the OPENED event and its index (the index is only valid for this call, never stored).
local function ownInvite()
    local C = api()
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local ok, invite = guard(C.EventGetInvite, index)
        if ok and type(invite) == "table" and invite.inviteIsMine then return invite, index end
    end
end

-- "Remove sign-up" of the game is C_Calendar.RemoveEvent() - the function that DELETES an event for its creator. It is therefore only
-- called when all of this is proven for the opened event: guild SIGN-UP event (calendarType GUILD_EVENT, inviteType Signup), the own
-- invite exists and is NOT the creator, the character may not edit the event (EventCanEdit false), and the ForeverGuild event is not
-- owned by the character. The caller has verified the identity of the opened event (protectedCall).
local function withdrawGuard(job, opened)
    local C = api()
    if type(C.RemoveEvent) ~= "function" then return false, "unsupported" end
    if not (type(opened) == "table" and opened.calendarType == "GUILD_EVENT" and tonumber(opened.inviteType) == 1) then return false, "not-offered" end
    if job.ev and job.me and events.same(job.ev.owner, job.me) then return false, "not-offered" end
    local mine = ownInvite()
    if not mine or tostring(mine.modStatus) == "CREATOR" then return false, "not-offered" end
    if type(C.EventCanEdit) ~= "function" then return false, "not-offered" end
    local okEdit, can = guard(C.EventCanEdit)
    if not okEdit or can ~= false then return false, "not-offered" end
    return true, mine
end
cal.withdrawGuard = withdrawGuard

PHASES.ownFound = function(job)
    local C = api()
    local name = FUNCTION_OF[job.state]
    if not name or type(C[name]) ~= "function" then return finish(job, false, "unsupported") end
    local callName = name
    -- Source of build 71309 (Blizzard_Calendar, CalendarViewEvent_SetEventButtons): for a guild SIGN-UP event (invite type Signup) the
    -- game shows "Sign up", "Tentative" and "Remove sign-up" - there is NO decline button. The withdrawal is C_Calendar.RemoveEvent().
    if job.state == "out" then
        local okInfo, opened = guard(C.GetEventInfo)
        if okInfo and type(opened) == "table" and tonumber(opened.inviteType) == 1 then
            local mine = ownInvite()
            if mine and mine.inviteStatus == ST.notsignedup then
                note(("own %s: the calendar already shows 'not signed up' - nothing to withdraw"):format(tostring(job.id)), job.guild)
                job.phase = "ownConfirm"
                return PHASES.ownConfirm(job)
            end
            local okGuard, why = withdrawGuard(job, opened)
            if not okGuard then
                note(("own %s: the withdrawal of the sign-up is not passed on (%s): creator, editor, unknown invite or no sign-up event"):format(tostring(job.id), tostring(why)), job.guild)
                return finish(job, false, why)
            end
            callName = "RemoveSignup"
        end
    end
    local ok, reason = mayWrite(job)
    if not ok then return finish(job, false, reason == "combat" and "blocked" or reason) end
    local signed, signWhy = protectedCall(job, callName)
    if not signed then return finish(job, false, (signWhy == "action-blocked" or signWhy == "wrong-context") and signWhy or "blocked") end
    -- the call alone proves nothing: the answer counts as passed on only when the invite list shows it afterwards (ownConfirm)
    job.phase = "ownConfirm"
    wait(job, { CALENDAR_UPDATE_INVITE_LIST = false, CALENDAR_UPDATE_EVENT = true, CALENDAR_ACTION_PENDING = true })
end

-- Enum.CalendarStatus values that show the own answer "in" / "tent" / "out" in the invite list (Signedup 6, Available 1, Confirmed 3 /
-- Tentative 8 / Declined 2, Out 4).
local OWN_STATUS = { ["in"] = { [6] = true, [1] = true, [3] = true }, tent = { [8] = true }, out = { [2] = true, [4] = true, [7] = true } }
PHASES.ownConfirm = function(job)
    if job.waiting then return end
    local mine = ownInvite()
    local confirmed = mine ~= nil and (OWN_STATUS[job.state] or {})[mine.inviteStatus] == true
    local link = job.link
    -- own = what ForeverGuild asked for and what the calendar answered: confirmed is true ONLY when the list shows it
    link.own = { want = job.state, status = mine and mine.inviteStatus or nil, confirmed = confirmed, at = cal.now() }
    note(("own %s: asked for '%s', the invite list shows status %s -> %s"):format(tostring(job.id), tostring(job.state),
        tostring(mine and mine.inviteStatus), confirmed and "confirmed by the calendar" or "NOT confirmed by the calendar"), job.guild)
    if not confirmed then return finish(job, false, "not-confirmed") end
    finish(job, true)
end

-- invites ------------------------------------------------------------------------------------------------------------------
-- ForeverGuild participants that are not yet on the native invite list get an invitation (EventInvite). An invitation
-- is NOT a personal answer: the status stays "invited" until the player answers in the calendar. Whether the invitation
-- was accepted by the calendar is only believed after the name shows up in the invite list (checked in afterInvite).
local function bareName(name) return (tostring(name or ""):match("^[^-]+") or ""):lower() end

PHASES.inviteMissing = participantMissing

-- The calendar refuses explicit invitations to guild events (CALENDAR_ERROR_NO_COMMUNITY_INVITES, also reported for Classic Era
-- by another addon author with calendarType=GUILD_EVENT). That is a restriction of the client/server, not a failure of the event:
-- it is stored for this client build, nothing is retried automatically, the event and its link stay valid.
local function inviteUnsupported(job)
    if not (job.nativeError and cal.errorKind(job.nativeError) == "no-invites") then return false end
    local old = cal.store(job.guild).noInvites
    cal.store(job.guild).noInvites = { at = cal.now(), err = tostring(job.nativeError), build = buildNumber(), count = (old and old.fromLog and old.count) or (((old and old.count) or 0) + (job.noInvites and 0 or 1)) }
    -- what the calendar had open when the server refused: type, invite type, club, rights, click or handler (diagnosis only)
    local C = api()
    local okInfo, opened = guard(C.GetEventInfo)
    opened = okInfo and type(opened) == "table" and opened or {}
    local can = C.CanSendInvite and select(2, guard(C.CanSendInvite))
    note(("invite refusal context ev=%s: opened calendarType=%s eventType=%s inviteType=%s clubID=%s CanSendInvite=%s hardware=%s names=%d (e.g. %s) refusals=%d"):format(
        tostring(job.id), tostring(opened.calendarType), tostring(opened.eventType), tostring(opened.inviteType), tostring(opened.clubID),
        tostring(can), tostring(cal.hardware == true), #(job.batch or job.todo or {}), tostring((job.batch or job.todo or {})[1]),
        cal.store(job.guild).noInvites.count), job.guild)
    job.link.inviteState = "unsupported"
    job.noInvites = true
    note(("invite %s: the calendar refuses explicit invitations (%s) - stored for this client build, not retried automatically"):format(
        tostring(job.id), tostring(job.nativeError)))
    finish(job, true)
    return true
end

local function sendBatch(job, batch)
    for _, name in ipairs(batch) do
        local sent, why = protectedCall(job, "EventInvite", name)
        if not sent and (why == "action-blocked" or why == "wrong-context") then finish(job, false, why) return false end
        if inviteUnsupported(job) then return false end        -- the answer can arrive during the call: stop at once
    end
    job.batch = batch
    job.phase = "afterInvite"
    wait(job, { CALENDAR_UPDATE_INVITE_LIST = false, CALENDAR_UPDATE_EVENT = true, CALENDAR_ACTION_PENDING = true })
    return true
end

PHASES.inviteFound = function(job)
    local C = api()
    if type(C.EventInvite) ~= "function" then return finish(job, false, "unsupported") end
    if not job.force and cal.invitesBlocked(job.guild) then
        job.link.inviteState = "unsupported"
        note(("invite %s: skipped, explicit invitations are refused by this client (stored restriction)"):format(tostring(job.id)))
        return finish(job, true)
    end
    local can = C.CanSendInvite and select(2, guard(C.CanSendInvite))
    if can == false then
        if not job.inviteChecked then
            job.inviteChecked = true
            job.phase = "inviteFound"
            wait(job, { CALENDAR_UPDATE_EVENT = true, CALENDAR_UPDATE_INVITE_LIST = true })
            return
        end
        note(("invite %s: CanSendInvite=false for the opened event"):format(tostring(job.id)))
        return finish(job, false, lockedReason(job))
    end
    local ok, reason = mayWrite(job)
    if not ok then return finish(job, false, reason == "combat" and "blocked" or reason) end
    local names = job.names
    if not names and job.ctx and job.ctx.calendarNames then names = job.ctx.calendarNames(job.ev) end
    -- skip: already on the native list, own character, refused within the last day
    local present = {}
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local okInvite, invite = guard(C.EventGetInvite, index)
        if okInvite and type(invite) == "table" and invite.name then present[bareName(invite.name)] = true end
    end
    local refused = job.link.refused or {}
    job.link.refused = refused
    local todo = {}
    for _, name in ipairs(names or {}) do
        local key = bareName(name)
        if key ~= "" and not present[key] and key ~= bareName(job.me) and (refused[key] or 0) <= cal.now() - 86400 then
            todo[#todo + 1] = name
        end
    end
    if #todo == 0 then return finish(job, true) end
    job.todo = todo
    job.sentTotal, job.failTotal = 0, 0
    -- until one invitation of this event was accepted, ONE name is sent first (a refusal then costs one call, not one per name)
    local probe = #todo > 1 and job.link.inviteState ~= "done"
    job.probed = probe
    sendBatch(job, probe and { todo[1] } or todo)
end

PHASES.afterInvite = function(job)
    if job.waiting then return end
    if inviteUnsupported(job) then return end
    local C = api()
    local batch = job.batch or job.todo or {}
    -- the invite list of the opened event is refreshed asynchronously: one more look before a name counts as not invited
    if not job.inviteRechecked then
        local have = 0
        for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
            local okInvite, invite = guard(C.EventGetInvite, index)
            if okInvite and type(invite) == "table" and invite.name then
                for _, name in ipairs(batch) do if bareName(name) == bareName(invite.name) then have = have + 1 end end
            end
        end
        if have < #batch and not job.nativeError then
            job.inviteRechecked = true
            job.phase = "afterInvite"
            wait(job, { CALENDAR_UPDATE_EVENT = true })
            return
        end
    end
    local present = {}
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local okInvite, invite = guard(C.EventGetInvite, index)
        if okInvite and type(invite) == "table" and invite.name then present[bareName(invite.name)] = true end
    end
    local sent, failed = 0, 0
    local invited = job.link.invited or {}
    job.link.invited = invited
    for _, name in ipairs(batch) do
        local key = bareName(name)
        if present[key] then
            sent = sent + 1
            invited[key] = cal.now()
        else
            failed = failed + 1
            job.link.refused[key] = cal.now()
        end
    end
    job.sentTotal, job.failTotal = (job.sentTotal or 0) + sent, (job.failTotal or 0) + failed
    if sent > 0 then job.link.inviteState = "done" end
    if job.probed and failed == 0 and #(job.todo or {}) > #batch then
        -- the probe was accepted: the rest follows in one batch
        job.probed, job.inviteRechecked = false, nil
        local rest = {}
        for index = #batch + 1, #job.todo do rest[#rest + 1] = job.todo[index] end
        sendBatch(job, rest)
        return
    end
    job.sent, job.failedInvites = job.sentTotal, job.failTotal
    note(("invite %s: %d accepted by the calendar, %d not on the invite list (nativeError=%s)"):format(tostring(job.id), job.sentTotal,
        job.failTotal, tostring(job.nativeError)))
    finish(job, job.failTotal == 0, job.failTotal > 0 and "invite" or nil)
end

-- Organizer status of participants (0.9.89) --------------------------------------------------------------------------------------
-- The organizer's decision "confirmed" / "waitlist" (menu of the participant list, flag decision.manual) is passed on to the invite
-- ENTRY of that player - and only if the entry exists: a guild sign-up event lists the creator and the members that signed up,
-- nobody else (members are invited automatically but get no entry before they answer), and EventInvite is refused. The native flow
-- of the edit frame (Blizzard_Calendar, build 71309): EventGetStatusOptions(inviteIndex) -> EventSetInviteStatus(inviteIndex, status).
-- Every call is preceded by a fresh read of the list (the index is looked up by the player's GUID right before the call and never
-- stored) and followed by a read-back; link.pushed[member] = { drev, want, status, confirmed, why, at } remembers the result per
-- decision, so the same decision is not sent again and a refusal is not retried every run.
local function pushedOf(link)
    link.pushed = link.pushed or {}
    return link.pushed
end

-- Is there something to pass on? Looks at the invite statuses read last (link.seen), nothing is opened.
function cal.statusDue(guild, ev, ctx, now)
    local link = cal.link(guild, ev)
    if not link or link.state ~= "synced" or not ctx or not ctx.calendarWanted or not ctx.calendarMember then return false end
    local pushed = link.pushed or {}
    for _, wish in ipairs(ctx.calendarWanted(ev) or {}) do
        local want, from = WANT_OF[wish.code], WANT_FROM[wish.code]
        local record = pushed[wish.key]
        local settled = record and record.drev == wish.drev and (record.confirmed or (record.at or 0) + cal.STATUS_RETRY > now)
        if want and not settled then
            for key, status in pairs(link.seen or {}) do
                if status ~= want and from[status] and ctx.calendarMember({ guid = key, name = key }) == wish.key then return true end
            end
        end
    end
    return false
end

PHASES.statusMissing = participantMissing

PHASES.statusFound = function(job)
    local C = api()
    if type(C.EventSetInviteStatus) ~= "function" or type(C.EventGetStatusOptions) ~= "function" or not (job.ctx and job.ctx.calendarWanted) then
        return finish(job, false, "unsupported")
    end
    local can = canEditOpen(job)
    if can == nil then
        job.phase = "statusFound"
        wait(job, { CALENDAR_UPDATE_EVENT = true })
        return
    end
    if can == false then return finish(job, false, lockedReason(job)) end
    job.tried, job.done, job.confirmedN, job.failedN, job.notOffered = {}, 0, 0, 0, 0
    job.phase = "statusNext"
    return PHASES.statusNext(job)
end

local function statusEnd(job)
    if job.confirmedN > 0 then job.didUpdate = true end
    if job.failedN > 0 then return finish(job, false, "not-confirmed") end
    if job.notOffered > 0 and job.confirmedN == 0 then return finish(job, false, "not-offered") end
    finish(job, true)
end

PHASES.statusNext = function(job)
    if job.waiting then return end
    local C, ctx, link = api(), job.ctx, job.link
    if job.done >= cal.STATUS_MAX then return statusEnd(job) end
    if cal.inCombat() then return finish(job, false, "blocked") end
    if type(C.AreNamesReady) == "function" then
        local okNames, ready = guard(C.AreNamesReady)
        if okNames and ready == false then
            if job.namesWaited then return statusEnd(job) end
            job.namesWaited = true
            job.phase = "statusNext"
            wait(job, { CALENDAR_UPDATE_INVITE_LIST = true })
            return
        end
    end
    local wishes = {}
    for _, wish in ipairs(ctx.calendarWanted(job.ev) or {}) do wishes[wish.key] = wish end
    local pushed, now = pushedOf(link), cal.now()
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local okInvite, invite = guard(C.EventGetInvite, index)
        -- the creator and the own entry are never touched; the player is identified by GUID (name only as the fallback of the client)
        if okInvite and type(invite) == "table" and invite.name and not invite.inviteIsMine and tostring(invite.modStatus) ~= "CREATOR" then
            local key = ctx.calendarMember and ctx.calendarMember(invite)
            local wish = key and wishes[key]
            if wish and not job.tried[key] then
                local want, status = WANT_OF[wish.code], invite.inviteStatus
                local record = pushed[key]
                if want and status == want then
                    pushed[key] = { drev = wish.drev, want = want, status = status, confirmed = true, at = now }
                elseif want and WANT_FROM[wish.code][status] and not (record and record.drev == wish.drev and (record.confirmed or (record.at or 0) + cal.STATUS_RETRY > now)) then
                    job.tried[key] = true
                    local offered = false
                    local okOptions, options = guard(C.EventGetStatusOptions, index)
                    if okOptions and type(options) == "table" then
                        for _, option in ipairs(options) do if type(option) == "table" and option.status == want then offered = true end end
                    end
                    if not offered then
                        pushed[key] = { drev = wish.drev, want = want, status = status, confirmed = false, why = "not-offered", at = now }
                        job.notOffered = job.notOffered + 1
                        note(("status %s: the calendar does not offer status %s for %s (current %s)"):format(tostring(job.id), tostring(want), tostring(invite.name), tostring(status)), job.guild)
                    else
                        local ok, reason = mayWrite(job)
                        if not ok then return finish(job, false, reason == "combat" and "blocked" or reason) end
                        job.nativeError = nil
                        local called, why = protectedCall(job, "SetInviteStatus", index, want)
                        if not called then
                            -- refused before it reached the calendar (protected action, wrong context, locked): remembered like a refusal,
                            -- so the next automatic run does not try the same decision again at once
                            pushed[key] = { drev = wish.drev, want = want, status = status, confirmed = false, why = why, at = now }
                            return finish(job, false, why)
                        end
                        job.pending = { key = key, want = want, drev = wish.drev, guid = invite.guid, name = invite.name, before = status }
                        job.phase = "statusConfirm"
                        job.confirmWaits = 0
                        wait(job, { CALENDAR_UPDATE_INVITE_LIST = true, CALENDAR_UPDATE_EVENT = true, CALENDAR_ACTION_PENDING = true })
                        return
                    end
                end
            end
        end
    end
    statusEnd(job)
end

PHASES.statusConfirm = function(job)
    if job.waiting then return end
    local C, link, p = api(), job.link, job.pending
    -- the entry is looked up again by GUID: the index of the call is no identity any more
    local entry
    for index = 1, (select(2, guard(C.GetNumInvites)) or 0) do
        local okInvite, invite = guard(C.EventGetInvite, index)
        if okInvite and type(invite) == "table" and invite.name then
            local same = (type(p.guid) == "string" and p.guid ~= "" and invite.guid == p.guid) or ((p.guid == nil or p.guid == "") and bareName(invite.name) == bareName(p.name))
            if same then entry = invite break end
        end
    end
    local confirmed = entry ~= nil and entry.inviteStatus == p.want
    if not confirmed and not job.timedOut and not job.nativeError and job.confirmWaits < 1 then
        job.confirmWaits = job.confirmWaits + 1                 -- the list may still show the old status: one more look after the next update
        job.phase = "statusConfirm"
        wait(job, { CALENDAR_UPDATE_INVITE_LIST = true, CALENDAR_UPDATE_EVENT = true })
        return
    end
    pushedOf(link)[p.key] = { drev = p.drev, want = p.want, status = entry and entry.inviteStatus or nil, confirmed = confirmed,
        why = (not confirmed) and (job.nativeError or "not-confirmed") or nil, at = cal.now() }
    note(("status %s: asked %s -> %s, the invite list shows %s -> %s%s"):format(tostring(job.id), tostring(p.name), tostring(p.want),
        tostring(entry and entry.inviteStatus), confirmed and "confirmed by the calendar" or "NOT confirmed by the calendar",
        job.nativeError and (" (calendar error " .. tostring(job.nativeError) .. ")") or ""), job.guild)
    job.done = job.done + 1
    if confirmed then
        job.confirmedN = job.confirmedN + 1
        if link.seen then link.seen[p.guid or p.name] = p.want end
    else
        job.failedN = job.failedN + 1
    end
    job.pending, job.timedOut = nil, nil
    job.phase = "statusNext"
    return PHASES.statusNext(job)
end

advance = function(job)
    local phase = PHASES[job.phase or "start"]
    if not phase then return finish(job, false, "phase") end
    local before = job.phase
    phase(job)
    -- phases that only change `job.phase` hand over by calling advance themselves
    return before
end

-- Next job to run. While a job waits for a click NOTHING else starts without one (the opened native event must stay as
-- it is). Participant jobs (invite, own sign-up, import) wait for every write job (publish, update, repair) of the SAME
-- event that is queued before them: no invitation to an event that is still being created or confirmed.
local DEPENDENT = { invite = true, own = true, import = true, status = true }
local WRITER = { publish = true, update = true, repair = true, adopt = true }
function cal.pick(click)
    if cal.paused then return nil end
    if not click then
        for _, queued in ipairs(cal.queue) do if queued.needsClick then return nil end end
    end
    for index, queued in ipairs(cal.queue) do
        local waits = false
        if DEPENDENT[queued.kind] then
            for earlier = 1, index - 1 do
                local other = cal.queue[earlier]
                if other.id == queued.id and WRITER[other.kind] then waits = true break end
            end
        end
        if not waits then return table.remove(cal.queue, index) end
    end
    return nil
end

-- Switching the integration off ends every job: the one that waits, the queued ones, their timers (they find no current
-- job / matching token any more) and the open-event bookkeeping. Nothing is written to the calendar.
function cal.cancelAll(reason)
    local jobs = {}
    if cal.current then jobs[#jobs + 1] = cal.current end
    for _, queued in ipairs(cal.queue) do jobs[#jobs + 1] = queued end
    cal.queue = {}
    for _, job in ipairs(jobs) do
        job.waiting, job.token, job.needsClick = nil, nil, nil
        if not job.finished then finish(job, false, reason or "disabled") end
    end
    cal.current = nil
    cal.hardware = false
end

-- Runs (or continues) the current job. click = true when called from a button click (retries blocked jobs).
function cal.run(job, click)
    if cal.disabled() then return cal.cancelAll("disabled") end
    if job and job == cal.current and not job.waiting then
        advance(job)                      -- job.timedOut stays set: the phase that ends a wait reads it (and wait() resets it)
        return
    end
    if cal.current then return end
    local nextJob = cal.pick(click)
    if not nextJob then return end
    if nextJob.blocked and not click then
        cal.queue[#cal.queue + 1] = nextJob
        return
    end
    nextJob.blocked = nil
    nextJob.tries = (nextJob.tries or 0) + 1
    if nextJob.tries > cal.MAX_TRIES then
        cal.current = nextJob
        return finish(nextJob, false, "tries")
    end
    cal.current = nextJob
    cal.opSeq = (cal.opSeq or 0) + 1
    nextJob.op, nextJob.t0 = cal.opSeq, cal.now()
    note(("op #%d start %s ev=%s expectedNative=%s phase=%s (queue %d)"):format(nextJob.op, nextJob.kind, tostring(nextJob.id),
        tostring((nextJob.link or cal.link(nextJob.guild, nextJob.ev)) and (nextJob.link or cal.link(nextJob.guild, nextJob.ev)).eventID), tostring(nextJob.phase or "start"), #cal.queue), nextJob.guild)
    nextJob.phase = nextJob.phase or "start"
    advance(nextJob)
end

-- Runs jobs one after the other until the queue is empty or one waits for the calendar.
function cal.pump(click)
    if cal.disabled() then return cal.cancelAll("disabled") end
    -- cal.hardware: this call stack was started by a click (a hardware event). C_Calendar.AddEvent() is documented as
    -- hardware-event restricted, so it is only ever called while this flag is set - never from a timer, a calendar event
    -- handler or a queue that continues by itself (those stop at "publishWrite" and wait for the next click).
    cal.hardware = click and true or false
    local guardCount = 0
    while not cal.current and #cal.queue > 0 and guardCount < 50 do
        guardCount = guardCount + 1
        local before = #cal.queue
        cal.run(nil, click)
        if cal.current and cal.current.waiting then break end
        if #cal.queue >= before and not cal.current then break end
    end
    cal.hardware = false
end

-- Calendar events -------------------------------------------------------------------------------------------------
-- Called by the event frame of the UI with the name and payload of a CALENDAR_* event.
local TRACKED_EVENT = { CALENDAR_OPEN_EVENT = true, CALENDAR_UPDATE_EVENT = true, CALENDAR_UPDATE_EVENT_LIST = true, CALENDAR_ACTION_PENDING = true,
    CALENDAR_UPDATE_INVITE_LIST = true }
function cal.onEvent(name, ...)
    cal.events = cal.events or {}
    cal.events[#cal.events + 1] = { t = cal.now(), n = name, a = tostring((...)) }
    while #cal.events > 25 do table.remove(cal.events, 1) end
    local job = cal.current
    if cal.disabled() and (job or #cal.queue > 0) then cal.cancelAll("disabled") return end
    if name == "ADDON_ACTION_BLOCKED" or name == "ADDON_ACTION_FORBIDDEN" then
        local who, func = ...
        if who == "ForeverGuild" then
            cal.blocked = (cal.blocked or 0) + 1
            cal.lastBlocked = { t = cal.now(), fn = tostring(func), job = job and job.kind, id = job and job.id, phase = job and job.phase }
            if job then job.actionBlocked = tostring(func) end
            note(("%s: %s (job %s %s, phase %s, hardware=%s)"):format(name, tostring(func), job and job.kind or "none",
                job and tostring(job.id) or "-", job and tostring(job.phase) or "-", tostring(cal.hardware == true)))
        end
        return
    end
    if name == "UI_ERROR_MESSAGE" then
        if job then
            local _, message = ...
            job.uiError = tostring(message or (...))
            note("client message: " .. job.uiError)
        end
        return
    end
    if name == "CALENDAR_UPDATE_ERROR" or name == "CALENDAR_UPDATE_ERROR_WITH_COUNT"
        or name == "CALENDAR_UPDATE_ERROR_WITH_PLAYER_NAME" then
        if job then job.nativeError = tostring((...) or "error") end
        note("calendar error: " .. tostring((...)))
    end
    if (name == "CALENDAR_UPDATE_EVENT_LIST" or name == "CALENDAR_UPDATE_PENDING_INVITES") and not job and #cal.queue == 0
        and cal.now() - (cal.lastJobEnd or 0) > 10 then
        cal.listChangedAt = cal.now()
    end
    if job and TRACKED_EVENT[name] then
        local consumed = job.waiting and job.waiting[name] and not (name == "CALENDAR_ACTION_PENDING" and (...))
        note(("event %s(%s) -> op #%s %s %s phase=%s: %s"):format(name, tostring((...)), tostring(job.op), job.kind, tostring(job.id),
            tostring(job.phase), consumed and "consumed" or (job.waiting and "ignored (job waits for another event)" or "ignored (job is not waiting)")),
            job.guild)
    end
    if job and job.waiting and (job.waiting[name]) then
        if job.kind == "status" and name == "CALENDAR_UPDATE_INVITE_LIST" then
            job.waiting, job.token = nil, nil
            advance(job)
            return cal.pump(false)
        end
        if job.kind == "native" and name == "CALENDAR_UPDATE_INVITE_LIST" then
            job.waiting, job.token = nil, nil
            job.listComplete = (...)
            job.phase = "nativeRead"
            advance(job)
            return cal.pump(false)
        end
        if name == "CALENDAR_UPDATE_INVITE_LIST" then
            local complete = (...)
            job.waiting, job.token = nil, nil
            cal.readInvites(job, complete ~= false)
            return finish(job, true)
        end
        if name == "CALENDAR_ACTION_PENDING" and (...) then return end   -- still pending: keep waiting
        job.waiting, job.token = nil, nil
        if name == "CALENDAR_OPEN_EVENT" then job.phase = "opened" end
        local nested = job.inOpenCall          -- the event arrived inside OpenEvent(): the caller continues, no pump from here
        advance(job)
        if nested then return end
        return cal.pump(false)
    end
    -- passive: an event that the player opened in the calendar window (marker in its description)
    if name == "CALENDAR_UPDATE_INVITE_LIST" and cal.passive then cal.passive(...) end
end

-- Reads the invite list of the opened event into ForeverGuild decisions. Only changes since the last read are
-- applied, so an older native status never overwrites a newer ForeverGuild decision; nobody is ever removed.
function cal.readInvites(job, complete)
    local C = api()
    local ev, link = job.ev, job.link
    if not ev or not link or not job.apply then return 0 end
    local count = select(2, guard(C.GetNumInvites)) or 0
    local changed = 0
    for index = 1, count do
        local ok, invite = guard(C.EventGetInvite, index)
        if ok and type(invite) == "table" and invite.name then
            local key = invite.guid or invite.name
            local status = invite.inviteStatus
            local decision = cal.decisionOf(status)
            local before = link.seen[key]
            -- the own answer that ForeverGuild passed on shows up in the list later: now it is confirmed by the calendar
            if invite.inviteIsMine and link.own and not link.own.confirmed and (OWN_STATUS[link.own.want] or {})[status] then
                link.own.status, link.own.confirmed, link.own.at = status, true, cal.now()
            end
            if decision and before ~= status then
                if job.apply(ev, invite, decision, status) then changed = changed + 1 end
                link.seen[key] = status
            elseif not decision then
                -- 0.9.89: an entry that was active (signed up / tentative / confirmed / standby) and now reads "not signed up" or
                -- "invited" is a withdrawn sign-up. The entry itself is the proof (a missing or unloaded entry is never one).
                if before ~= status and ACTIVE[before] and (status == ST.notsignedup or status == ST.invited) then
                    if job.apply(ev, invite, "O", status) then changed = changed + 1 end
                end
                link.seen[key] = status
            end
        end
    end
    link.readAt, link.complete = cal.now(), complete and true or false
    job.changed = changed
    return changed
end

-- Public entry points ----------------------------------------------------------------------------------------------------
local function base(kind, guild, ev, ctx)
    return { kind = kind, id = idOf(ev), guild = guild, ev = ev, ctx = ctx, me = ctx and ctx.player and ctx.player() or nil,
        apply = ctx and ctx.calendarApply }
end

function cal.pushStatus(guild, ev, ctx)
    if not cal.setting("enabled") or not cal.setting("sync") or not cal.supported() then return false, "unsupported" end
    local me = ctx and ctx.player and ctx.player() or nil
    if not me or not events.mayManage(ev, me) then return false, "other-creator" end
    local link = cal.link(guild, ev)
    if not link or link.state ~= "synced" then return false, "not-published" end
    local job = base("status", guild, ev, ctx)
    return cal.enqueue(job)
end

function cal.publish(guild, ev, ctx)
    if not cal.setting("enabled") or not cal.supported() then return false, "unsupported" end
    if ev.native then return false, "native-origin" end
    local link = cal.link(guild, ev, true)
    if link.state == "failed" then link.state = "none" end
    return cal.enqueue(base("publish", guild, ev, ctx))
end

function cal.update(guild, ev, ctx, force)
    local link = cal.link(guild, ev)
    if not link or not cal.setting("enabled") or not cal.supported() then return false end
    if ev.native then return false, "native-origin" end
    local job = base("update", guild, ev, ctx)
    job.force = force
    return cal.enqueue(job)
end

-- Deleting the native event of a cancelled ForeverGuild event is disabled: nothing is queued, the link stays.
function cal.remove()
    return false, "removal-disabled"
end

-- A link that was reported "not found" while its stored native ID exists in the loaded calendar is valid again (identity is the
-- native ID; a failed read or search never destroys it). Reads only; nothing is written to the calendar.
function cal.heal(guild, ev, ctx)
    local link = cal.link(guild, ev)
    if not link or link.eventID == nil or link.state ~= "pending" or link.err ~= "not-found" or not cal.supported() then return false end
    if not cal.scan(guild, ev, ctx, true).ownPresent then return false end
    note(("link %s: stored native event %s exists in the loaded calendar - link valid again (was reported as not found)"):format(
        tostring(idOf(ev)), tostring(link.eventID)), guild)
    link.err, link.misses, link.missAt = nil, nil, nil
    link.state = "synced"
    return true
end

function cal.import(guild, ev, ctx, source)
    cal.heal(guild, ev, ctx)
    local link = cal.link(guild, ev)
    if not link or link.state ~= "synced" or not cal.supported() then return false end
    link.nextRead = (link.readAt or 0) + cal.IMPORT_EVERY
    local job = base("import", guild, ev, ctx)
    job.source = source or "caller"
    local queued, why = cal.enqueue(job)
    if queued then
        link.importAt = cal.now()                  -- automatic runs do not ask again within IMPORT_EVERY, whatever the result was
        note(("import %s queued by %s"):format(tostring(idOf(ev)), job.source), guild)
    end
    return queued, why
end

-- Per-event repair of the calendar link (see PHASES.repairMissing). Only this event's link is touched.
function cal.repair(guild, ev, ctx)
    if not cal.setting("enabled") or not cal.supported() then return false, "unsupported" end
    local link = cal.link(guild, ev, true)
    if link.state == "failed" or link.state == "locked" then link.state, link.err = "pending", nil end
    link.misses, link.missAt = nil, nil
    return cal.enqueue(base("repair", guild, ev, ctx))
end

-- Explicit republish after a repair found nothing: the old link (ID, attempt, searches) is reset, the ForeverGuild
-- event, its participants and roles stay. The write still needs its own click (hardware event).
function cal.republish(guild, ev, ctx)
    if not cal.setting("enabled") or not cal.supported() then return false, "unsupported" end
    local link = cal.link(guild, ev, true)
    link.eventID, link.attempt, link.misses, link.missAt, link.err, link.state, link.sig = nil, nil, nil, nil, nil, "none", nil
    link.repairNone = nil
    local job = base("publish", guild, ev, ctx)
    job.republish = true
    return cal.enqueue(job)
end

-- The player confirmed `cand` (an entry of cal.scan) as the native event of `ev`. Replaces a stale or missing link.
function cal.adopt(guild, ev, ctx, cand)
    if not cal.setting("enabled") or not cal.supported() or type(cand) ~= "table" or cand.eventID == nil then return false, "unsupported" end
    local link = cal.link(guild, ev, true)
    if link.eventID ~= cand.eventID then link.oldEventID = link.eventID or link.oldEventID end
    link.eventID, link.nativeTitle = cand.eventID, cand.title
    link.state, link.err, link.adopted, link.markerSeen = "pending", nil, true, nil
    link.misses, link.missAt, link.attempt, link.sig, link.repairNone = nil, nil, nil, nil, nil
    link.by = ctx and ctx.player and ctx.player() or link.by
    cal.scans = nil
    return cal.enqueue(base("adopt", guild, ev, ctx))
end

function cal.signUpOwn(guild, ev, ctx, state)
    if not cal.setting("enabled") or not cal.setting("sync") or not cal.supported() then return false end
    local job = base("own", guild, ev, ctx)
    job.state = state
    return cal.enqueue(job)
end

function cal.invite(guild, ev, ctx, names, force)
    if not cal.supported() then return false end
    if cal.NATIVE_AUTO_INVITE then return false, "auto-invited" end
    -- automatic runs respect a stored refusal; only an explicit user action (participant dialog) tries again
    local blocked, flag = cal.invitesBlocked(guild)
    if blocked and (not force or (flag.count or 1) >= 2) then return false, "refused" end
    local job = base("invite", guild, ev, ctx)
    job.force = force
    job.names = names
    return cal.enqueue(job)
end

-- "Sync everything": which jobs a run needs for the events of this player. mode: "all", "missing", "participants".
-- Every event of the overview takes part in the run and ends with exactly one result (also "already" or "skipped").
function cal.plan(guild, me, now, ctx, mode)
    local summary = cal.summary(guild, me, now, ctx)
    if cal.paused then return 0, summary end
    local jobs = 0
    if not cal.busy() then cal.reset() end
    cal.result.mode = cal.result.mode or mode
    cal.planning = true
    -- what the run does NOT do because its write phase is not released yet is counted and shown (never skipped silently)
    local function lockedBy(kind) cal.result.phaseLocked[kind] = (cal.result.phaseLocked[kind] or 0) + 1 end
    for _, entry in ipairs(summary.list) do
        local ev = entry.ev
        local id = idOf(ev)
        local queued = 0
        if ev.native then
            -- an event taken over from the calendar: only its participants (and title / time) are read, nothing is written back
            local nativeLink = cal.link(guild, ev)
            if (mode == "all" or mode == "participants") and nativeLink and nativeLink.state == "synced" and cal.import(guild, ev, ctx, "sync") then
                queued = queued + 1
            end
            -- organizer status: only where this character manages the event (EventCanEdit is checked again on the opened event)
            if (mode == "all" or mode == "participants") and cal.statusDue(guild, ev, ctx, now) then
                local okQ, whyQ = cal.pushStatus(guild, ev, ctx)
                if okQ then queued = queued + 1 elseif whyQ == "write-locked" then lockedBy("status") end
            end
        elseif entry.mine then
            cal.heal(guild, ev, ctx)
            local planLink = cal.link(guild, ev)
            if planLink and planLink.state == "unclear" then
                -- an unclear earlier write is never published again by a run: the repair (marker search) decides first
                if cal.repair(guild, ev, ctx) then queued = queued + 1 end
            elseif (mode == "all" or mode == "missing") and (entry.kind == "missing" or entry.kind == "failed") then
                local okQ, whyQ = cal.publish(guild, ev, ctx)
                if okQ then queued = queued + 1 elseif whyQ == "write-locked" then lockedBy("publish") end
            elseif mode == "all" and entry.kind == "outdated" then
                local okQ, whyQ = cal.update(guild, ev, ctx)
                if okQ then queued = queued + 1 elseif whyQ == "write-locked" then lockedBy("update") end
            elseif (mode == "all" or mode == "missing") and entry.kind == "linkable" then
                -- an existing native event matches: first the marker search (it relinks an event that ForeverGuild published
                -- itself); what carries no marker waits for the player's confirmation. Searched once per hour at most.
                local link = cal.link(guild, ev)
                if not (link and link.markerSearchedAt and link.markerSearchedAt + 3600 > now) and cal.repair(guild, ev, ctx) then
                    queued = queued + 1
                end
            end
            if (mode == "all" or mode == "participants") then
                if (entry.kind == "synced" or entry.kind == "outdated") and cal.import(guild, ev, ctx) then queued = queued + 1 end
                if cal.statusDue(guild, ev, ctx, now) then
                    local okQ, whyQ = cal.pushStatus(guild, ev, ctx)
                    if okQ then queued = queued + 1 elseif whyQ == "write-locked" then lockedBy("status") end
                end
                if ctx and ctx.calendarNames and #(ctx.calendarNames(ev) or {}) > 0 then
                    local okQ, whyQ = cal.invite(guild, ev, ctx)
                    if okQ then queued = queued + 1 elseif whyQ == "write-locked" then lockedBy("invite") end
                end
            end
        end
        jobs = jobs + queued
        if queued == 0 then cal.settle(id, (entry.mine and entry.kind == "synced") and "already" or "skipped") end
    end
    -- native guild events that ForeverGuild does not know yet (explicit synchronization: not throttled)
    if mode == "all" or mode == "participants" then jobs = jobs + cal.discoverNative(guild, now, ctx, true) end
    cal.planning = nil
    return jobs, summary
end

-- Automatic run (login, planner opened, calendar events): reads participants of a few linked events, bounded, no
-- full scans and no timers of its own.
function cal.auto(guild, me, now, ctx)
    if not cal.setting("enabled") or not cal.supported() or cal.inCombat() or cal.busy() or cal.paused then return 0 end
    -- never open events behind the back of a player who is using the calendar window (passive reading covers that case)
    if cal.userBusy and cal.userBusy() then return 0 end
    local jobs = 0
    local list = cal.summary(guild, me, now, ctx).list
    for _, entry in ipairs(list) do
        local link = cal.link(guild, entry.ev)
        local every = entry.ev.native and cal.NATIVE_REFRESH or cal.IMPORT_EVERY
        -- the calendar announced a change of its event list after the last read: look again after FAST_REFRESH seconds
        if cal.listChangedAt and cal.listChangedAt > (link and link.readAt or 0) then every = math.min(every, cal.FAST_REFRESH) end
        if (entry.mine or entry.ev.native) and link and link.state == "synced" and (link.readAt or 0) + every <= now
            and (link.importAt or 0) + every <= now then
            if cal.setting("sync") and cal.import(guild, entry.ev, ctx, "auto") then jobs = jobs + 1 end
            if jobs >= cal.AUTO_MAX then break end
        end
    end
    -- organizer decisions that the native invite entry does not show yet (phase D only; nothing is opened when nothing is due)
    if cal.setting("sync") and cal.writeAllowed("SetInviteStatus", true) then
        for _, entry in ipairs(list) do
            if jobs >= cal.AUTO_MAX then break end
            if (entry.mine or entry.ev.native) and cal.statusDue(guild, entry.ev, ctx, now) and cal.pushStatus(guild, entry.ev, ctx) then jobs = jobs + 1 end
        end
    end
    if jobs < cal.AUTO_MAX then jobs = jobs + cal.discoverNative(guild, now, ctx, false) end
    if jobs > 0 then cal.pump(false) end
    return jobs
end

-- Flags a published event so that other clients know it has a calendar entry (header flag "c").
function cal.markPublished(ev, send, now)
    if ev.calPub then return end
    ev.calPub = true
    ev.rev = ev.rev + 1
    ev.dirty, ev.nextShare = true, 0
    if send then events.flush(ev, send, now) end
end

-- Passive observation: the player opened one of our events in the calendar window. Its sign-ups are taken over at
-- once (no extra calendar calls) and a change of title or time made there is adopted when ForeverGuild itself has
-- not changed the event since the last sync (otherwise ForeverGuild wins and pushes its data again).
function cal.passiveRead(guild, me, ctx, complete)
    local C = api()
    if not guild or not cal.setting("enabled") or type(C) ~= "table" or type(C.GetEventInfo) ~= "function" then return false end
    local ok, info = guard(C.GetEventInfo)
    if not ok or type(info) ~= "table" or type(info.description) ~= "string" then return false end
    local id = cal.markerIn(info.description)
    local ev = id and events.all(guild)[id]
    if id and not ev then
        for key, candidate in pairs(events.all(guild)) do
            if cal.shortId(key) == id then ev = candidate; break end
        end
    end
    if not ev or not events.mayManage(ev, me) then return false end
    local link = cal.link(guild, ev, true)
    if link.state ~= "synced" then link.state, link.err = "synced", nil; link.rev = link.rev or ev.rev end
    if cal.setting("update") and link.rev == ev.rev and type(info.time) == "table" and info.time.year then
        local offset = cal.serverOffset()
        local starts = offset and cal.fromCalendar(info.time, offset)
        local title = events.clean(info.title or "", 52)
        if (starts and starts ~= ev.starts and starts > cal.now()) or (title ~= "" and title ~= ev.title and info.title ~= nil) then
            local fields = events.copyFields(ev)
            if starts and starts > cal.now() then fields.starts = starts end
            if title ~= "" then fields.title = title end
            local changes = events.edit(ev, fields, cal.now())
            if changes then
                events.flush(ev, ctx.send, cal.now())
                link.rev, link.sig = ev.rev, cal.signature(ev, ctx)
            end
        end
    end
    local job = { ev = ev, link = link, apply = ctx.calendarApply }
    local changed = cal.readInvites(job, complete ~= false)
    link.at = cal.now()
    fire("passive", ev, changed)
    return true
end
