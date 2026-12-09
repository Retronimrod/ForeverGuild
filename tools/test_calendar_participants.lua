-- Tests of the participant operations of the Blizzard calendar integration (0.9.89): organizer status (EventGetStatusOptions +
-- EventSetInviteStatus), withdrawal of an own sign-up (RemoveEvent), withdrawn sign-ups in the import, faster reading.
-- AUTHOR NOTE: written by the ForeverGuild developer (Claude). The calendar emulation has the semantics that the Blizzard_Calendar source
-- of build 71309 shows (see CALENDAR-TECHNICAL-AUDIT.md section 17):
--   * a guild SIGN-UP event lists the creator and the members that signed up; nobody else has an invite entry
--   * EventSetInviteStatus(inviteIndex, status) acts on an EXISTING entry of the OPEN event; EventGetStatusOptions(inviteIndex) lists the allowed statuses
--   * RemoveEvent() deletes the event for its creator and removes the sign-up for everyone else ("Remove sign-up")
--   * every write is recorded with the player it was addressed to, looked up in the list AT THE MOMENT OF THE CALL
-- It proves the logic of ForeverGuild, NOT the behaviour of the WoW Forever client. What the server does with such a call is open (marked).
-- Usage: lua tools/test_calendar_participants.lua   (from the repository root)
local addon = {}
_G.ForeverGuildEvents, _G.ForeverGuildOrderSequence = nil, 0
assert(loadfile("ForeverGuild/GroupActivities.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/BoardNotes.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Events.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/EventCalendar.lua"))("ForeverGuild", addon)
local E, cal, fails = addon.events, addon.eventCalendar, 0
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end

local DAY, NOW = 86400, 1800000000
local G, ME = "Realm:Gilde", "Player-1-AAAA"
local ORGANIZER = { name = "Orga-Realm", guid = "Player-1-ORGA" }
local SERVER_OFFSET = 2 * 3600
_G.GetServerTime = function() return NOW end
_G.InCombatLockdown = function() return false end
_G.C_DateAndTime = { GetCurrentCalendarTime = function() return cal.secondsToFields(NOW + SERVER_OFFSET) end }

-- Emulated calendar ---------------------------------------------------------------------------------------------------------
local native, pending, opened, timers, calls = {}, {}, nil, {}, {}
cal.after = function(_, func) timers[#timers + 1] = func end
cal.now = function() return NOW end
local fake = {}
_G.C_Calendar = fake
local function log(name) calls[#calls + 1] = name end
local function queue(...) pending[#pending + 1] = { ... } end
local function flush()
    local list = pending
    pending = {}
    for _, item in ipairs(list) do
        if item[1] == "CALENDAR_UPDATE_INVITE_LIST" and opened then opened.loaded = true end
        cal.onEvent(unpack(item))
    end
end
local function runTimers()
    local list = timers
    timers = {}
    for _, func in ipairs(list) do func() end
end
local function step()
    if #pending > 0 then flush() else runTimers() end
end
local function dayList(off, day)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    local m, y = cur.month + off, cur.year
    while m > 12 do m, y = m - 12, y + 1 end
    local list = {}
    for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
    return list
end
local function monthOffset(item)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    return (item.year - cur.year) * 12 + item.month - cur.month
end
function fake.OpenCalendar() log("OpenCalendar") end
function fake.IsActionPending() return false end
function fake.CanAddEvent() return true end
function fake.GetNumGuildEvents() local n = 0 for _, item in ipairs(native) do if item.calendarType ~= "HOLIDAY" then n = n + 1 end end return n end
function fake.GetGuildEventInfo(index)
    local n = 0
    for _, item in ipairs(native) do
        if item.calendarType ~= "HOLIDAY" then
            n = n + 1
            if n == index then
                return { eventID = item.eventID, year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute,
                    eventType = item.eventType, title = item.title, calendarType = item.calendarType, clubID = item.clubID }
            end
        end
    end
end
function fake.GetMonthInfo() return { numDays = 30 } end
function fake.GetNumDayEvents(off, day) return #dayList(off, day) end
function fake.GetDayEvent(off, day, index)
    local item = dayList(off, day)[index]
    if not item then return nil end
    return { eventID = item.eventID, title = item.title, calendarType = item.calendarType, eventType = item.eventType, clubID = item.clubID,
        invitedBy = ORGANIZER.name, startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
end
function fake.GetEventIndexInfo(eventID)
    for _, item in ipairs(native) do
        if item.eventID == eventID then
            local off = monthOffset(item)
            for index, entry in ipairs(dayList(off, item.monthDay)) do
                if entry == item then return { offsetMonths = off, monthDay = item.monthDay, eventIndex = index } end
            end
        end
    end
end
function fake.OpenEvent(off, day, index)
    log("OpenEvent")
    local item = dayList(off, day)[index]
    if not item then return false end
    opened = item
    opened.loaded = not fake.listLater
    queue("CALENDAR_OPEN_EVENT", item.calendarType)
    if fake.listLater then queue("CALENDAR_UPDATE_INVITE_LIST", true) end
    return true
end
function fake.CloseEvent() log("CloseEvent"); opened = nil end
function fake.IsEventOpen() return opened ~= nil end
function fake.GetEventIndex()
    if not opened then return nil end
    local off = monthOffset(opened)
    for index, entry in ipairs(dayList(off, opened.monthDay)) do
        if entry == opened then return { offsetMonths = off, monthDay = opened.monthDay, eventIndex = index } end
    end
end
function fake.GetEventInfo()
    if not opened then return nil end
    return { title = opened.title, description = opened.description, eventType = opened.eventType, calendarType = opened.calendarType,
        clubID = opened.clubID, creator = ORGANIZER.name, inviteType = 1,
        time = { year = opened.year, month = opened.month, monthDay = opened.monthDay, hour = opened.hour, minute = opened.minute } }
end
function fake.GetNumInvites() return opened and opened.loaded and #opened.invites or 0 end
function fake.EventGetInvite(index) return opened and opened.loaded and opened.invites[index] or nil end
for _, name in ipairs({ "CreateGuildSignUpEvent", "AddEvent", "UpdateEvent", "RemoveEvent", "EventInvite", "EventSignUp", "EventTentative",
    "EventDecline", "EventSetTitle", "EventSetDescription", "EventSetDate", "EventSetTime", "EventSetType", "EventSetInviteStatus" }) do
    fake[name] = function() log(name) end                     -- every write is recorded; an import must not call any
end
local function writes()
    local n = 0
    for _, name in ipairs(calls) do if name ~= "OpenCalendar" and name ~= "OpenEvent" and name ~= "CloseEvent" then n = n + 1 end end
    return n
end
local function count(name) local n = 0 for _, c in ipairs(calls) do if c == name then n = n + 1 end end return n end

-- Helpers ---------------------------------------------------------------------------------------------------------------------
local sent, applied = 0, {}
local jobEnds = {}
table.insert(cal.listeners, function(kind, job, ok, reason) if kind == "job" then jobEnds[#jobEnds + 1] = { id = job.id, ok = ok, reason = reason } end end)
local ctx = { player = function() return ME end, send = function() sent = sent + 1; return true end,
    calendarMember = function(invite) return invite.guid end,
    calendarApply = function(ev, invite, code)
        if E.same(invite.guid, ev.owner) then return false end      -- like CU.apply: the organizer is no participant
        applied[#applied + 1] = invite.name .. ":" .. code
        return E.decide(ev, invite.guid, code, nil, NOW) ~= nil
    end }
local function reset()
    cal.reset()
    cal.queue, cal.current, cal.paused, cal.userBusy = {}, nil, nil, nil
    native, pending, opened, timers, calls, applied, sent = {}, {}, nil, {}, {}, {}, 0
    fake.listLater = false
    cal.setting = function() return true end
    cal.phaseSetting = function() return "B" end
    cal.NATIVE_AUTO_INVITE = true
    _G.ForeverGuildEvents = {}
    cal.scans = nil
end
local function drain()
    for _ = 1, 60 do
        cal.pump(false)
        if not cal.busy() and #pending == 0 then break end
        step()
    end
end
-- a native guild event; status table: invite entries { name, status }
local function nat(id, title, offsetDays, hour, spec)
    spec = spec or {}
    local t = cal.toCalendar(NOW + offsetDays * DAY, SERVER_OFFSET)
    local invites = { { name = (spec.creator or ORGANIZER).name, guid = (spec.creator or ORGANIZER).guid, modStatus = "CREATOR", inviteStatus = 3 } }
    for _, who in ipairs(spec.invites or {}) do
        invites[#invites + 1] = { name = who[1], guid = "Player-1-" .. who[1], modStatus = "NONE", inviteStatus = who[2] }
    end
    local item = { eventID = id, title = title, description = spec.description or "Treffpunkt Eingang", invites = invites, year = t.year,
        month = t.month, monthDay = t.monthDay, hour = hour or 19, minute = 30, calendarType = spec.calendarType or "GUILD_EVENT",
        eventType = spec.eventType or 1, clubID = 4242 }
    native[#native + 1] = item
    return item
end
local function importAll(force)
    cal.discoverNative(G, NOW, ctx, force ~= false)
    drain()
end
local function eventFor(id)
    return E.all(G)[E.id(ORGANIZER.guid, E.nativeToken(id))]
end
local function eventCount() local n = 0 for _ in pairs(E.all(G)) do n = n + 1 end return n end


-- Extra emulation: statuses, options, rights, removal -------------------------------------------------------------------------------------------
fake.canEdit = function() return opened ~= nil and opened.creatorGuid == ME end        -- the creator (and moderators) may edit
function fake.EventCanEdit() return fake.canEdit() end
function fake.AreNamesReady() return true end
function fake.GetEventInfo()
    if not opened then return nil end
    return { title = opened.title, description = opened.description, eventType = opened.eventType, calendarType = opened.calendarType,
        clubID = opened.clubID, creator = ORGANIZER.name, inviteType = opened.inviteType or 1,
        time = { year = opened.year, month = opened.month, monthDay = opened.monthDay, hour = opened.hour, minute = opened.minute } }
end
fake.options = function() return { { status = 3, statusString = "CALENDAR_STATUS_CONFIRMED" }, { status = 5, statusString = "CALENDAR_STATUS_STANDBY" },
    { status = 4, statusString = "CALENDAR_STATUS_OUT" } } end
function fake.EventGetStatusOptions(index)
    log("EventGetStatusOptions")
    if not (opened and opened.loaded and opened.invites[index]) then return {} end
    return fake.options(index)
end
local setLog = {}                                                  -- "<guid>:<status>" - the player the call addressed AT THE MOMENT OF THE CALL
fake.statusEffect = "apply"                                        -- "apply" | "ignore" | "error"
fake.reorderAfterCall = false
function fake.EventSetInviteStatus(index, status)
    log("EventSetInviteStatus")
    local invite = opened and opened.invites[index]
    setLog[#setLog + 1] = (invite and invite.guid or "?") .. ":" .. tostring(status)
    if fake.statusEffect == "apply" and invite then invite.inviteStatus = status
    elseif fake.statusEffect == "error" then queue("CALENDAR_UPDATE_ERROR", "CALENDAR_ERROR_INVALID_STATUS") end
    if fake.reorderAfterCall then                                  -- the list is rebuilt in another order: indices from before are wrong now
        local rev = {}
        for i = #opened.invites, 1, -1 do rev[#rev + 1] = opened.invites[i] end
        opened.invites = rev
    end
    queue("CALENDAR_UPDATE_INVITE_LIST", true)
end
fake.removed = {}
fake.removeEffect = "signup"                                       -- "signup" = own entry becomes 'not signed up'; "ignore"
function fake.RemoveEvent()
    log("RemoveEvent")
    if not opened then return end
    if opened.creatorGuid == ME then fake.removed[#fake.removed + 1] = "DELETED:" .. tostring(opened.eventID); return end
    if fake.removeEffect == "signup" then
        for _, invite in ipairs(opened.invites) do if invite.inviteIsMine then invite.inviteStatus = 7 end end
    end
    queue("CALENDAR_UPDATE_INVITE_LIST", true)
end
local function wipeSetLog() setLog = {}; fake.removed = {} end

-- Events: ME is the creator ("mine") or another player is; invites: { name, status }
local function mineEvent(id, title, invites, extra)
    local spec = { creator = { name = "Ich-Realm", guid = ME }, invites = invites }
    for k, v in pairs(extra or {}) do spec[k] = v end
    local item = nat(id, title, 3, 19, spec)
    item.creatorGuid = ME
    item.invites[1].inviteIsMine = true
    return item
end
local function statusOf(item, name)
    for _, invite in ipairs(item.invites) do if invite.name == name then return invite.inviteStatus end end
end
local function plan(ev, name, code)
    local decision = E.decide(ev, "Player-1-" .. name, code, nil, NOW)
    decision.manual = true
    return decision
end
ctx.calendarWanted = E.manualWishes
ctx.calendarMember = function(invite) return invite.guid end
local function imported(id)
    local ev = eventFor_(id)
    return ev
end
function eventFor_(id)
    for _, ev in pairs(E.all(G)) do if ev.native and ev.native.id == id then return ev end end
end
local function lastEnd() return jobEnds[#jobEnds] end
local function boot()
    reset()
    wipeSetLog()
    jobEnds = {}
    cal.phaseSetting = function() return "D" end
    cal.listChangedAt, cal.lastJobEnd = nil, nil
    fake.canEdit = function() return opened ~= nil and opened.creatorGuid == ME end
    fake.options = function() return { { status = 3, statusString = "CALENDAR_STATUS_CONFIRMED" }, { status = 5, statusString = "CALENDAR_STATUS_STANDBY" },
        { status = 4, statusString = "CALENDAR_STATUS_OUT" } } end
    fake.statusEffect, fake.reorderAfterCall, fake.removeEffect = "apply", false, "signup"
end
local function runStatus(ev)
    local ok, why = cal.pushStatus(G, ev, ctx)
    drain()
    return ok, why
end

-- P1. Organizer confirms a player that signed up: the call addresses exactly that player, the list shows it afterwards -----------------------------------
boot()
do
    local item = mineEvent(7001, "Gruppenabend", { { "Anna", 6 }, { "Bert", 8 }, { "Cleo", 6 } })
    importAll()
    local ev = eventFor_(7001)
    check("P1: the event of this character was imported as its own", ev ~= nil and E.mayManage(ev, ME), true)
    check("P1: import wrote nothing", writes(), 0)
    plan(ev, "Anna", "C"); plan(ev, "Bert", "W")
    check("P1: something is due (statuses read earlier differ)", cal.statusDue(G, ev, ctx, NOW), true)
    calls = {}
    local queued = runStatus(ev)
    check("P1: job queued", queued, true)
    check("P1: exactly the two planned players were addressed", table.concat(setLog, ","), "Player-1-Anna:3,Player-1-Bert:5")
    check("P1: confirmed from the calendar, not from the call", statusOf(item, "Anna") == 3 and statusOf(item, "Bert") == 5, true)
    check("P1: the player without a decision was left alone", statusOf(item, "Cleo"), 6)
    check("P1: no invitation was sent", count("EventInvite"), 0)
    check("P1: nothing but status changes was written", writes() - count("EventSetInviteStatus") - count("EventGetStatusOptions"), 0)
    local link = cal.link(G, ev)
    check("P1: result remembered per player (Anna confirmed)", link.pushed["Player-1-Anna"] and link.pushed["Player-1-Anna"].confirmed, true)
    check("P1: the job ended successfully", lastEnd().ok, true)
    check("P1: the options were asked before every change", count("EventGetStatusOptions"), 2)
    check("P1: nothing is due any more", cal.statusDue(G, ev, ctx, NOW), false)
    calls, setLog = {}, {}
    local jobs = cal.plan(G, ME, NOW + 5, ctx, "participants")
    drain()
    check("P1: repeated sync does not call again", count("EventSetInviteStatus"), 0)
    check("P1: repeated sync queued no status job", (jobs or 0) <= 1, true)
end

-- P2. A player planned by hand that never signed up has no entry: nothing is opened, nothing is written -----------------------------------------------
boot()
do
    mineEvent(7002, "Ohne Eintrag", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7002)
    plan(ev, "Dora", "C")
    calls = {}
    check("P2: nothing due for a player without an entry", cal.statusDue(G, ev, ctx, NOW), false)
    cal.auto(G, ME, NOW + 1000, ctx)
    drain()
    check("P2: no EventInvite, no status call", count("EventInvite") + count("EventSetInviteStatus"), 0)
    check("P2: the planning stays in ForeverGuild", ev.decisions["Player-1-Dora"].d, "C")
end

-- P3. Phase gate ----------------------------------------------------------------------------------------------------------------------------------
boot()
do
    mineEvent(7003, "Phase", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7003)
    plan(ev, "Anna", "C")
    cal.phaseSetting = function() return "B" end
    calls = {}
    local ok, why = cal.pushStatus(G, ev, ctx)
    check("P3: below phase D the job is refused", ok, false)
    check("P3: refused as write-locked", why, "write-locked")
    check("P3: nothing was called", count("EventSetInviteStatus") + count("OpenEvent"), 0)
    local open, locked = cal.capabilities()
    check("P3: capabilities list status and withdrawal as locked", table.concat(locked, ","):find("status", 1, true) ~= nil and table.concat(locked, ","):find("withdraw", 1, true) ~= nil, true)
    cal.phaseSetting = function() return "D" end
    open = cal.capabilities()
    check("P3: phase D opens them", table.concat(open, ","):find("status", 1, true) ~= nil and table.concat(open, ","):find("withdraw", 1, true) ~= nil, true)
end

-- P4. The calendar does not offer the status: reported, not repeated ------------------------------------------------------------------------------------
boot()
do
    local item = mineEvent(7004, "Nicht angeboten", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7004)
    plan(ev, "Anna", "C")
    fake.options = function() return { { status = 4, statusString = "CALENDAR_STATUS_OUT" } } end
    calls = {}
    runStatus(ev)
    check("P4: no change is sent for a status that is not offered", count("EventSetInviteStatus"), 0)
    check("P4: ended as not-offered", lastEnd().reason, "not-offered")
    check("P4: remembered with the reason", cal.link(G, ev).pushed["Player-1-Anna"].why, "not-offered")
    check("P4: native status unchanged", statusOf(item, "Anna"), 6)
    check("P4: not due again right away", cal.statusDue(G, ev, ctx, NOW + 10), false)
    check("P4: due again after the retry time", cal.statusDue(G, ev, ctx, NOW + cal.STATUS_RETRY + 1), true)
    plan(ev, "Anna", "W")
    check("P4: a NEW decision of the organizer is passed on at once", cal.statusDue(G, ev, ctx, NOW + 10), true)
end

-- P5. The call is accepted but the list does not change: not confirmed, one attempt only -----------------------------------------------------------------
boot()
do
    local item = mineEvent(7005, "Ignoriert", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7005)
    plan(ev, "Anna", "C")
    fake.statusEffect = "ignore"
    calls = {}
    runStatus(ev)
    check("P5: one call", count("EventSetInviteStatus"), 1)
    check("P5: reported as not confirmed", lastEnd().reason, "not-confirmed")
    check("P5: remembered as not confirmed", cal.link(G, ev).pushed["Player-1-Anna"].confirmed, false)
    check("P5: the event link stays valid", cal.link(G, ev).state, "synced")
    check("P5: native status unchanged", statusOf(item, "Anna"), 6)
    check("P5: not retried in a loop", cal.statusDue(G, ev, ctx, NOW + 5), false)
    calls = {}
    runStatus(ev)
    check("P5: a second job for the same decision does not call again", count("EventSetInviteStatus"), 0)
    fake.statusEffect = "error"
    plan(ev, "Anna", "W")
    calls = {}
    runStatus(ev)
    check("P5: a calendar error is stored with the entry", tostring(cal.link(G, ev).pushed["Player-1-Anna"].why):find("INVALID_STATUS", 1, true) ~= nil, true)
end

-- P6. Rights: an event of another organizer is never changed -------------------------------------------------------------------------------------------
boot()
do
    local item = nat(7006, "Fremd", 3, 19, { invites = { { "Anna", 6 } } })
    importAll()
    local ev = eventFor_(7006)
    check("P6: imported event belongs to another player", E.mayManage(ev, ME), false)
    plan(ev, "Anna", "C")
    calls = {}
    local ok, why = cal.pushStatus(G, ev, ctx)
    check("P6: pushStatus refuses another creator's event", ok == false and why, "other-creator")
    check("P6: auto run does not touch it", (cal.auto(G, ME, NOW + 1000, ctx)), 1)   -- the normal read only
    drain()
    check("P6: no status call", count("EventSetInviteStatus"), 0)
    -- the event is mine for ForeverGuild but the client says the character may not edit it (e.g. moderator right removed)
    local own = mineEvent(7007, "Eigen ohne Recht", { { "Bert", 6 } })
    importAll()
    local ev2 = eventFor_(7007)
    plan(ev2, "Bert", "C")
    fake.canEdit = function() return false end
    calls = {}
    runStatus(ev2)
    check("P6: EventCanEdit=false stops before any call", count("EventSetInviteStatus"), 0)
    check("P6: reported as locked", lastEnd().reason, "locked")
    check("P6: native status unchanged", statusOf(own, "Bert"), 6)
end

-- P7. Never over a decline, a withdrawal, an invitation or a player's own 'tentative' with a confirmation ------------------------------------------------
boot()
do
    local item = mineEvent(7008, "Schutz", { { "Anna", 2 }, { "Bert", 8 }, { "Cleo", 7 }, { "Dora", 0 }, { "Emil", 4 } })
    importAll()
    local ev = eventFor_(7008)
    for _, who in ipairs({ "Anna", "Bert", "Cleo", "Dora", "Emil" }) do plan(ev, who, "C") end
    calls = {}
    runStatus(ev)
    check("P7: no status is forced over decline / tentative / not signed up / invited / out", count("EventSetInviteStatus"), 0)
    check("P7: no job needed", cal.statusDue(G, ev, ctx, NOW), false)
    for _, who in ipairs({ "Anna", "Cleo", "Dora", "Emil" }) do plan(ev, who, "W") end
    calls = {}
    runStatus(ev)
    check("P7: standby is not forced over decline / not signed up / invited / out either", count("EventSetInviteStatus"), 0)
    -- confirmed -> standby IS allowed (the organizer moves a confirmed player to the waitlist)
    item.invites[#item.invites + 1] = { name = "Fritz", guid = "Player-1-Fritz", modStatus = "NONE", inviteStatus = 3 }
    cal.link(G, ev).readAt, cal.link(G, ev).importAt = 0, 0
    cal.import(G, ev, ctx, "sync"); drain()
    plan(ev, "Fritz", "W")
    calls = {}
    runStatus(ev)
    check("P7: confirmed -> standby is passed on", table.concat(setLog, ","), "Player-1-Fritz:5")
end

-- P8. Indices are looked up again for every call: a rebuilt list does not send the second change to the wrong player ---------------------------------------
boot()
do
    local item = mineEvent(7009, "Index", { { "Anna", 6 }, { "Bert", 6 }, { "Cleo", 6 } })
    importAll()
    local ev = eventFor_(7009)
    plan(ev, "Anna", "C"); plan(ev, "Bert", "C"); plan(ev, "Cleo", "C")
    fake.reorderAfterCall = true
    calls = {}
    runStatus(ev)
    table.sort(setLog)
    check("P8: each player got exactly one change, none twice", table.concat(setLog, ","), "Player-1-Anna:3,Player-1-Bert:3,Player-1-Cleo:3")
    check("P8: all confirmed in the calendar", statusOf(item, "Anna") == 3 and statusOf(item, "Bert") == 3 and statusOf(item, "Cleo") == 3, true)
end

-- P9. The opened event is another one at the moment of the call ------------------------------------------------------------------------------------------
boot()
do
    mineEvent(7010, "Eins", { { "Anna", 6 } })
    local other = mineEvent(7011, "Zwei", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7010)
    plan(ev, "Anna", "C")
    local real = fake.OpenEvent
    fake.OpenEvent = function(off, day, index)
        local ok = real(off, day, index)
        opened = other; opened.loaded = true                          -- the client shows the other event
        return ok
    end
    calls = {}
    runStatus(ev)
    fake.OpenEvent = real
    check("P9: no status call on a foreign open event", count("EventSetInviteStatus"), 0)
    check("P9: no invitation either", count("EventInvite"), 0)
end

-- P10. Own withdrawal ("Remove sign-up") -------------------------------------------------------------------------------------------------------------------
boot()
do
    local item = nat(7012, "Abmelden", 3, 19, { invites = { { "Anna", 6 } } })
    item.invites[#item.invites + 1] = { name = "Ich-Realm", guid = ME, modStatus = "NONE", inviteStatus = 6, inviteIsMine = true }
    importAll()
    local ev = eventFor_(7012)
    ev.id, ev.kind = E.id(ev.owner, ev.token), "event"
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("P10: RemoveEvent called exactly once for a sign-up of someone else's event", count("RemoveEvent"), 1)
    check("P10: no decline call (the game has none for sign-up events)", count("EventDecline"), 0)
    check("P10: the event was not deleted", #fake.removed, 0)
    check("P10: confirmed because the list shows 'not signed up'", cal.link(G, ev).own.confirmed, true)
    check("P10: job ok", lastEnd().ok, true)
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("P10: already withdrawn: no second call", count("RemoveEvent"), 0)
    check("P10: still confirmed", cal.link(G, ev).own.confirmed, true)
    -- accepted without effect
    item.invites[#item.invites].inviteStatus = 6
    fake.removeEffect = "ignore"
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("P10: call without effect is NOT confirmed", cal.link(G, ev).own.confirmed, false)
    check("P10: reported as not confirmed", lastEnd().reason, "not-confirmed")
    -- late confirmation by the next read
    item.invites[#item.invites].inviteStatus = 7
    cal.link(G, ev).readAt, cal.link(G, ev).importAt = 0, 0
    cal.import(G, ev, ctx, "sync"); drain()
    check("P10: the next read confirms it", cal.link(G, ev).own.confirmed, true)
    cal.phaseSetting = function() return "B" end
    item.invites[#item.invites].inviteStatus = 6
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("P10: locked below phase D", count("RemoveEvent"), 0)
end

-- P11. RemoveEvent can DELETE an event: it is never called for the creator, an editor or an unknown own entry --------------------------------------------
boot()
do
    local item = mineEvent(7013, "Eigener Termin", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7013)
    ev.id, ev.kind = E.id(ev.owner, ev.token), "event"
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("P11: creator: RemoveEvent is never called", count("RemoveEvent"), 0)
    check("P11: nothing was deleted", #fake.removed, 0)
    check("P11: refused as not offered", lastEnd().reason, "not-offered")
    -- an editor (moderator) of someone else's event
    local mod = nat(7014, "Moderator", 3, 19, { invites = {} })
    mod.invites[#mod.invites + 1] = { name = "Ich-Realm", guid = ME, modStatus = "MODERATOR", inviteStatus = 6, inviteIsMine = true }
    importAll()
    local ev2 = eventFor_(7014)
    ev2.id, ev2.kind = E.id(ev2.owner, ev2.token), "event"
    fake.canEdit = function() return true end
    calls = {}
    cal.signUpOwn(G, ev2, ctx, "out")
    drain()
    check("P11: editor: RemoveEvent is not called", count("RemoveEvent"), 0)
    fake.canEdit = function() return false end
    -- no own entry at all
    local none = nat(7015, "Ohne mich", 3, 19, { invites = { { "Anna", 6 } } })
    importAll()
    local ev3 = eventFor_(7015)
    ev3.id, ev3.kind = E.id(ev3.owner, ev3.token), "event"
    calls = {}
    cal.signUpOwn(G, ev3, ctx, "out")
    drain()
    check("P11: unknown own entry: RemoveEvent is not called", count("RemoveEvent"), 0)
    -- not a sign-up event (normal invitation): the game's decline is used instead
    local plain = nat(7016, "Einladung", 3, 19, { invites = {} })
    plain.inviteType = 0
    plain.invites[#plain.invites + 1] = { name = "Ich-Realm", guid = ME, modStatus = "NONE", inviteStatus = 1, inviteIsMine = true }
    importAll()
    local ev4 = eventFor_(7016)
    if ev4 then
        ev4.id, ev4.kind = E.id(ev4.owner, ev4.token), "event"
        calls = {}
        cal.signUpOwn(G, ev4, ctx, "out")
        drain()
        check("P11: invite-type event: RemoveEvent is not used", count("RemoveEvent"), 0)
    end
end

-- P12. Withdrawn sign-ups in the import ----------------------------------------------------------------------------------------------------------------------
boot()
do
    local item = nat(7017, "Rueckzug", 3, 19, { invites = { { "Anna", 6 }, { "Bert", 8 }, { "Cleo", 6 } } })
    importAll()
    local ev = eventFor_(7017)
    check("P12: sign-ups imported", ev.decisions["Player-1-Anna"].d == "C" and ev.decisions["Player-1-Bert"].d == "T", true)
    applied = {}
    local function reread() cal.link(G, ev).readAt, cal.link(G, ev).importAt = 0, 0; cal.import(G, ev, ctx, "sync"); drain() end
    item.invites[2].inviteStatus = 7                                 -- Anna: the entry says 'not signed up' after being signed up
    reread()
    check("P12: a withdrawn sign-up is no active confirmation any more", ev.decisions["Player-1-Anna"].d, "O")
    check("P12: the others stay", ev.decisions["Player-1-Bert"].d, "T")
    -- the entry vanishes from the list: no reliable proof -> nothing is removed
    table.remove(item.invites, 3)
    reread()
    check("P12: a missing entry removes nobody", ev.decisions["Player-1-Cleo"].d, "C")
    -- an entry that was never active and is 'invited' changes nothing
    item.invites[#item.invites + 1] = { name = "Dora", guid = "Player-1-Dora", modStatus = "NONE", inviteStatus = 0 }
    reread()
    check("P12: 'invited' without an earlier answer creates no decision", ev.decisions["Player-1-Dora"], nil)
    check("P12: the import wrote nothing", writes(), 0)
end

-- P13. Faster reading after the calendar announced a change --------------------------------------------------------------------------------------------------
boot()
do
    mineEvent(7018, "Schnell", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7018)
    local link = cal.link(G, ev)
    link.readAt, link.importAt = NOW - 100, NOW - 100
    check("P13: without an announcement nothing is read after 100 s", cal.auto(G, ME, NOW, ctx), 0)
    cal.lastJobEnd = NOW - 100
    cal.onEvent("CALENDAR_UPDATE_EVENT_LIST")
    check("P13: an idle client remembers the announcement", cal.listChangedAt, NOW)
    check("P13: now the event is read again (after the short time)", cal.auto(G, ME, NOW, ctx) >= 1, true)
    drain()
    check("P13: the read cleared the reason", link.readAt, NOW)
    check("P13: no second read right away", cal.auto(G, ME, NOW + 5, ctx), 0)
    cal.listChangedAt = nil
    cal.lastJobEnd = NOW
    cal.onEvent("CALENDAR_UPDATE_EVENT_LIST")
    check("P13: an announcement caused by our own job is not an announcement", cal.listChangedAt, nil)
    calls = {}
    cal.setting = function(key) return key ~= "enabled" end
    check("P13: switched off: no read", cal.auto(G, ME, NOW + 1000, ctx), 0)
    check("P13: switched off: no calendar call", writes() + count("OpenEvent"), 0)
end

-- P9b. The calendar switches to another event between the options and the call: the call is not made -------------------------------------------------------
boot()
do
    mineEvent(7020, "Erst", { { "Anna", 6 } })
    local other = mineEvent(7021, "Dann", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7020)
    plan(ev, "Anna", "C")
    local realOptions = fake.EventGetStatusOptions
    fake.EventGetStatusOptions = function(index) local r = realOptions(index); opened = other; opened.loaded = true; return r end
    calls = {}
    runStatus(ev)
    fake.EventGetStatusOptions = realOptions
    check("P9b: the verified context is checked right before the call", count("EventSetInviteStatus"), 0)
    check("P9b: the other event was not changed", statusOf(other, "Anna"), 6)
end

-- P14. At most STATUS_MAX changes per job; the rest follows with the next run ---------------------------------------------------------------------------
boot()
do
    local names = {}
    for i = 1, 11 do names[#names + 1] = { "Spieler" .. string.char(64 + i), 6 } end
    local item = mineEvent(7022, "Viele", names)
    importAll()
    local ev = eventFor_(7022)
    for _, entry in ipairs(names) do plan(ev, entry[1], "C") end
    calls = {}
    runStatus(ev)
    check("P14: one job changes at most STATUS_MAX players", count("EventSetInviteStatus"), cal.STATUS_MAX)
    calls = {}
    cal.plan(G, ME, NOW + 5, ctx, "participants")
    drain()
    check("P14: the next run finishes the rest", count("EventSetInviteStatus"), 11 - cal.STATUS_MAX)
    local confirmed = 0
    for _, entry in ipairs(names) do if statusOf(item, entry[1]) == 3 then confirmed = confirmed + 1 end end
    check("P14: all of them are confirmed in the end", confirmed, 11)
end

-- P15. Each guard of the withdrawal on its own (the guards are redundant on purpose: no single one may be the only protection) ---------------------------
boot()
do
    local item = nat(7023, "Guards", 3, 19, { invites = {} })
    item.invites[#item.invites + 1] = { name = "Ich-Realm", guid = ME, modStatus = "NONE", inviteStatus = 6, inviteIsMine = true }
    importAll()
    local ev = eventFor_(7023)
    local job = { ev = ev, me = ME }
    local function open() calls = {}; opened = item; opened.loaded = true end
    open()
    local info = fake.GetEventInfo()
    check("P15: baseline: sign-up of someone else's event, may not edit: allowed", (cal.withdrawGuard(job, info)), true)
    local mineInvite = item.invites[#item.invites]
    mineInvite.modStatus = "CREATOR"
    check("P15: own entry is the creator: refused", (cal.withdrawGuard(job, info)), false)
    mineInvite.modStatus = "NONE"
    check("P15: ForeverGuild event owned by this character: refused", (cal.withdrawGuard({ ev = { owner = ME }, me = ME }, info)), false)
    check("P15: invite type 'normal': refused", (cal.withdrawGuard(job, { calendarType = "GUILD_EVENT", inviteType = 0 })), false)
    check("P15: personal event: refused", (cal.withdrawGuard(job, { calendarType = "PLAYER", inviteType = 1 })), false)
    fake.canEdit = function() return true end
    check("P15: the character may edit: refused", (cal.withdrawGuard(job, info)), false)
    fake.canEdit = function() return false end
    mineInvite.inviteIsMine = false
    check("P15: no own entry: refused", (cal.withdrawGuard(job, info)), false)
end

-- P16. The diagnosis lists the participants of the open event and changes nothing ------------------------------------------------------------------------
boot()
do
    local item = mineEvent(7030, "Diagnose", { { "Anna", 6 }, { "Bert", 8 } })
    importAll()
    opened = item; opened.loaded = true
    calls = {}
    local text = cal.diagnose(G)
    check("P16: the diagnosis names the event type and the invite type", text:find("calendarType=GUILD_EVENT inviteType=1", 1, true) ~= nil, true)
    check("P16: every entry is listed with guid, status and the allowed statuses", text:find("guid=Player-1-Anna status=6 mod=NONE", 1, true) ~= nil
        and text:find("options=[3,5,4]", 1, true) ~= nil, true)
    check("P16: the diagnosis changed nothing", writes() - count("EventGetStatusOptions"), 0)
    opened = nil
    check("P16: without an open event it says so", cal.diagnose(G):find("PARTICIPANTS: no event is open", 1, true) ~= nil, true)
end

-- P17. The client blocks the protected call: reported, remembered, not repeated at once ---------------------------------------------------------------------
boot()
do
    local item = mineEvent(7031, "Blockiert", { { "Anna", 6 } })
    importAll()
    local ev = eventFor_(7031)
    plan(ev, "Anna", "C")
    local real = fake.EventSetInviteStatus
    fake.EventSetInviteStatus = function() log("EventSetInviteStatus"); cal.onEvent("ADDON_ACTION_BLOCKED", "ForeverGuild", "EventSetInviteStatus") end
    calls = {}
    runStatus(ev)
    fake.EventSetInviteStatus = real
    check("P17: the blocked call ended as action-blocked", lastEnd().reason, "action-blocked")
    check("P17: nothing was claimed as done", statusOf(item, "Anna") == 6 and cal.link(G, ev).pushed["Player-1-Anna"].confirmed == false, true)
    check("P17: not repeated right away", cal.statusDue(G, ev, ctx, NOW + 30), false)
    check("P17: the event link is untouched", cal.link(G, ev).state, "synced")
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
