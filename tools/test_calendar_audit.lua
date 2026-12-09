-- Reproduction and regression tests for the findings of the independent code audit of the calendar integration (0.9.84 -> 0.9.85).
-- AUTHOR NOTE: these checks were written by the ForeverGuild developer (Claude) because the audit's own file
-- "ForeverGuild_Audit_Regression.lua" was not available locally. They are NOT that file. When the audit file is placed in tools/,
-- it has to be run as well and must pass unchanged.
--
-- The emulation has REAL semantics for the part that matters here: the native event ID is not the day index. The index is the
-- position in the list of one day, it changes when events of that day appear or vanish. It proves the logic of ForeverGuild,
-- NOT the behaviour of the WoW Forever client. Usage: lua tools/test_calendar_audit.lua   (from the repository root)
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
local SERVER_OFFSET = 2 * 3600
_G.ForeverGuildEvents = {}
_G.GetServerTime = function() return NOW end
_G.InCombatLockdown = function() return false end
_G.C_DateAndTime = { GetCurrentCalendarTime = function() return cal.secondsToFields(NOW + SERVER_OFFSET) end }

-- Emulated calendar -------------------------------------------------------------------------------------------------------
local native, pending, opened, candidate, nextID = {}, {}, nil, nil, 100
local timers, calls, edits, removed = {}, {}, {}, {}
_G.C_Timer = { After = function(_, func) timers[#timers + 1] = func end }
cal.after = function(_, func) timers[#timers + 1] = func end
cal.now = function() return NOW end
local function queue(name, ...) pending[#pending + 1] = { name, ... } end
local function flush()
    local list = pending
    pending = {}
    for _, item in ipairs(list) do
        if item[1] == "CALENDAR_ACTION_PENDING" and item[2] == false then _G.C_Calendar.pending = false end
        cal.onEvent(unpack(item))
    end
    local later = _G.C_Calendar.delayed or {}
    _G.C_Calendar.delayed = {}
    for _, item in ipairs(later) do
        item.n = (item.n or 0) - 1
        if item.n <= 0 then pending[#pending + 1] = item else _G.C_Calendar.delayed[#_G.C_Calendar.delayed + 1] = item end
    end
end
local function runTimers()
    -- time passes: a busy calendar (busy mode) finishes its work and says so
    if _G.C_Calendar and _G.C_Calendar.pending then _G.C_Calendar.pending = false; queue("CALENDAR_ACTION_PENDING", false) end
    local list = timers
    timers = {}
    for _, func in ipairs(list) do func() end
end
local fake = { silent = false }
_G.C_Calendar = fake
local function log(name) calls[#calls + 1] = name end
local function target() return candidate or opened end
local function dayList(off, day)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    local m, y = cur.month + off, cur.year
    while m > 12 do m, y = m - 12, y + 1 end
    local list = {}
    for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
    return list
end
function fake.CanAddEvent() if fake.addNeedsClosed and opened ~= nil then return false end return true end
function fake.IsActionPending() return fake.pending == true end
function fake.CloseEvent() log("CloseEvent"); opened = nil end
function fake.OpenCalendar() end
function fake.CreateGuildSignUpEvent() log("CreateGuildSignUpEvent"); candidate = { invites = {} }; opened = nil end
function fake.EventSetTitle(v) log("EventSetTitle"); if opened and not candidate then edits[#edits + 1] = opened.eventID end target().title = v end
function fake.EventSetDescription(v) log("EventSetDescription"); target().description = v end
function fake.EventSetDate(month, day, year) log("EventSetDate"); local t = target(); t.month, t.monthDay, t.year = month, day, year end
function fake.EventSetTime(hour, minute) log("EventSetTime"); local t = target(); t.hour, t.minute = hour, minute end
function fake.EventSetType(v) log("EventSetType"); target().eventType = v end
function fake.AddEvent()
    log("AddEvent")
    nextID = nextID + 1
    candidate.eventID = nextID
    native[#native + 1] = candidate
    candidate = nil
    queue("CALENDAR_UPDATE_EVENT_LIST")
end
function fake.UpdateEvent() log("UpdateEvent"); queue("CALENDAR_UPDATE_EVENT") end
function fake.RemoveEvent() log("RemoveEvent"); removed[#removed + 1] = opened and opened.eventID end
function fake.GetNumGuildEvents() return #native end
function fake.GetGuildEventInfo(index)
    local item = native[index]
    return { eventID = item.eventID, year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute,
        title = item.title }
end
function fake.GetNumDayEvents(off, day) return #dayList(off, day) end
function fake.GetDayEvent(off, day, index)
    local item = dayList(off, day)[index]
    if not item then return nil end
    return { eventID = item.eventID, title = item.title, calendarType = "GUILD_EVENT", eventType = 0,
        startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
end
local function monthOffset(item)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    return (item.year - cur.year) * 12 + item.month - cur.month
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
    log("OpenEvent:" .. tostring(dayList(off, day)[index] and dayList(off, day)[index].eventID))
    local item = dayList(off, day)[index]
    if not item then return false end
    if fake.busyMode and fake.pending then return false end        -- HYPOTHESIS of the busy mode: refused while an action is pending
    opened = item
    if fake.busyMode then
        -- the calendar stays busy after the open answer until time passes (runTimers)
        fake.pending = true
        queue("CALENDAR_ACTION_PENDING", true)
    end
    if not fake.silent then
        queue("CALENDAR_OPEN_EVENT")
        if fake.doubleAnswer then queue("CALENDAR_OPEN_EVENT") end
    end
    return true
end
function fake.GetEventIndex()
    if not opened or not opened.eventID then return nil end
    local off = monthOffset(opened)
    for index = 1, fake.GetNumDayEvents(off, opened.monthDay) do
        local entry = fake.GetDayEvent(off, opened.monthDay, index)
        if entry and entry.eventID == opened.eventID then return { offsetMonths = off, monthDay = opened.monthDay, eventIndex = index } end
    end
end
function fake.IsEventOpen() return opened ~= nil end
function fake.GetEventInfo()
    local item = target()
    if not item then return nil end
    return { title = item.title, description = item.description, eventType = item.eventType,
        time = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
end
function fake.EventCanEdit() return true end
function fake.GetNumInvites() return opened and #opened.invites or 0 end
function fake.EventGetInvite(index) return opened and opened.invites[index] end
function fake.EventInvite(name)
    log("EventInvite")
    if fake.inviteFails then error("invite refused") end
    opened.invites[#opened.invites + 1] = { name = name, guid = "G-" .. name, inviteStatus = 0 }
end
function fake.CanSendInvite() return true end
function fake.EventSignUp() log("EventSignUp"); opened.own = 6 end

-- hardware events: AddEvent / UpdateEvent only inside a click (cal.pump(true))
local inClick = false
local realPump = cal.pump
cal.pump = function(click)
    local was = inClick
    inClick = click and true or false
    realPump(click)
    inClick = was
end
for _, name in ipairs({ "AddEvent", "UpdateEvent" }) do
    local real = fake[name]
    fake[name] = function(...)
        if not inClick then cal.onEvent("ADDON_ACTION_BLOCKED", "ForeverGuild", "UNKNOWN") return end
        return real(...)
    end
end

-- Helpers -----------------------------------------------------------------------------------------------------------------
local applied
local ctx = { player = function() return ME end, send = function() return true end,
    calendarApply = function(_, invite, code) applied[#applied + 1] = invite.name .. ":" .. code; return true end,
    calendarNames = function() return { "Anna-Realm" } end }
local function setPhase(phase) cal.phaseSetting = function() return phase end end
cal.NATIVE_AUTO_INVITE = false      -- 0.9.88: invitation mechanics are tested with the flag off; the default is tested in test_calendar_native.lua
local function newEvent(title, offset)
    local f = { cat = "dungeon", mode = "plan", title = title, starts = NOW + offset, duration = 120, model = "dungeon",
        slots = { T = 1, H = 1, D = 3 }, ownerRole = "D", desc = "Ablauf" }
    local ev = assert(E.create(G, ME, f, NOW))
    ev.id, ev.kind = E.id(ME, ev.token), "event"
    return ev
end
local function drain()
    for _ = 1, 20 do
        cal.pump(true)
        if not cal.current then break end
        if #pending > 0 then flush() else runTimers() end
        cal.pump(true)
    end
    for _ = 1, 10 do if #pending > 0 then flush() else runTimers() end cal.pump(true) end
end
local function reset()
    cal.reset()
    cal.queue, cal.current, cal.paused = {}, nil, nil
    native, pending, opened, candidate, calls, edits, removed, applied, timers = {}, {}, nil, nil, {}, {}, {}, {}, {}
    fake.silent, fake.doubleAnswer, fake.inviteFails, fake.busyMode, fake.pending, fake.addNeedsClosed = false, false, false, false, false, false
    cal.setting = function() return true end
    _G.ForeverGuildEvents = {}
end
-- a native event of `ev` with its own ID; marked = true writes the ForeverGuild marker into the description
local function nat(ev, id, marked, title)
    local t = cal.toCalendar(ev.starts, SERVER_OFFSET)
    local item = { eventID = id, title = title or cal.content(ev, ctx).title, invites = {}, year = t.year, month = t.month, monthDay = t.monthDay,
        hour = t.hour, minute = t.minute, description = marked and cal.content(ev, ctx).description or "" }
    native[#native + 1] = item
    return item
end
local function link(ev, id, extra)
    local l = cal.link(G, ev, true)
    l.eventID, l.state, l.sig, l.rev, l.at = id, "synced", cal.signature(ev, ctx), ev.rev, NOW
    for k, v in pairs(extra or {}) do l[k] = v end
    return l
end
local function edit(ev, title)
    local fields = E.copyFields(ev)
    fields.title = title
    E.edit(ev, fields, NOW)
end
local function count(prefix)
    local n = 0
    for _, name in ipairs(calls) do if name:sub(1, #prefix) == prefix then n = n + 1 end end
    return n
end
local function writes()
    local n = 0
    for _, name in ipairs(calls) do
        if name == "AddEvent" or name == "UpdateEvent" or name == "RemoveEvent" or name == "EventInvite" or name == "EventSignUp"
            or name == "CreateGuildSignUpEvent" or name:sub(1, 8) == "EventSet" then n = n + 1 end
    end
    return n
end
local jobEnds = {}
table.insert(cal.listeners, function(kind, job, ok, reason) if kind == "job" then jobEnds[#jobEnds + 1] = { id = job.id, ok = ok, reason = reason }; calls[#calls + 1] = "end:" .. job.kind .. ":" .. tostring(job.id) end end)
local function endsOf(ev) local n = 0 for _, e in ipairs(jobEnds) do if e.id == ev.id then n = n + 1 end end return n end

-- 1. The mock has the real semantics: ID and day index are different things -------------------------------------------------
reset(); setPhase("D")
do
    local a, b, c = newEvent("Eins", DAY), newEvent("Zwei", DAY), newEvent("Drei", DAY)
    nat(a, 500, true); nat(b, 7, true); nat(c, 90000, true)
    check("mock: the native ID of the second entry is NOT its day index", fake.GetEventIndexInfo(7).eventIndex, 2)
    table.remove(native, 1)
    check("mock: the day index changes when an earlier event vanishes, the ID does not", fake.GetEventIndexInfo(7).eventIndex, 1)
end

-- 2. Write phases: A reads only, B publishes, C updates, D participants; deletion never ---------------------------------------
reset(); setPhase("A")
do
    local ev = newEvent("Phase A", DAY)
    local queued = cal.publish(G, ev, ctx); drain()
    check("phase A: publishing is not queued", queued, false)
    check("phase A: no native event is created", #native, 0)
    local x = newEvent("Bestehend", DAY * 2)
    local item = nat(x, 31, true)
    link(x, 31)
    edit(x, "Geaendert")
    check("phase A: updating is not queued", (cal.update(G, x, ctx, true)), false)
    check("phase A: inviting is not queued", (cal.invite(G, x, ctx, { "Anna-Realm" }, true)), false)
    check("phase A: own sign-up is not queued", (cal.signUpOwn(G, x, ctx, "accepted")), false)
    check("phase A: removing is not queued", (cal.remove(G, x, ctx)), false)
    drain()
    check("phase A: not one native write call, the foreign-looking title is unchanged", writes() == 0 and item.title == cal.content(x, ctx).title or item.title ~= "Geaendert", true)
    check("phase A: no write call at all", writes(), 0)
    item.invites[1] = { name = "Bob-Realm", guid = "G-Bob", inviteStatus = 2 }
    check("phase A: reading the participants of a linked event is allowed", (cal.import(G, x, ctx)), true)
    drain()
    check("phase A: the import ended without a failure and wrote nothing", cal.result.events[x.id] and cal.result.events[x.id].outcome ~= "failed" and writes() == 0, true)
end
reset(); setPhase("B")
do
    local ev = newEvent("Phase B", DAY)
    check("phase B: publishing is queued", (cal.publish(G, ev, ctx)), true); drain()
    check("phase B: exactly one native event is created", #native, 1)
    local first = native[1]
    local second = newEvent("Phase B zwei", DAY + 7200)
    cal.publish(G, second, ctx); drain()
    check("phase B: a second event is a second native event and the first stays unchanged", #native == 2 and native[1] == first
        and first.title == cal.content(ev, ctx).title, true)
    edit(ev, "Geaendert B")
    check("phase B: updating is still locked", (cal.update(G, ev, ctx, true)), false)
    check("phase B: inviting is still locked", (cal.invite(G, ev, ctx, { "Anna-Realm" }, true)), false)
end
reset(); setPhase("C")
do
    local ev, other = newEvent("Phase C", DAY), newEvent("Phase C anderes", DAY)
    local item, untouched = nat(ev, 41, true), nat(other, 42, true)
    link(ev, 41); link(other, 42)
    edit(ev, "Geaendert C")
    check("phase C: updating is queued", (cal.update(G, ev, ctx, true)), true); drain()
    check("phase C: the chosen event is updated", item.title, "Geaendert C")
    check("phase C: the other event is unchanged", untouched.title, cal.content(other, ctx).title)
    check("phase C: inviting is still locked", (cal.invite(G, ev, ctx, { "Anna-Realm" }, true)), false)
end
reset(); setPhase("D")
do
    local ev = newEvent("Phase D", DAY)
    local item = nat(ev, 51, true)
    link(ev, 51)
    check("phase D: inviting is queued", (cal.invite(G, ev, ctx, { "Anna-Realm" }, true)), true); drain()
    check("phase D: the invitation reached the opened event", #item.invites, 1)
    check("phase D: deleting is still impossible", (cal.remove(G, ev, ctx)), false)
end

-- 3. The identity of the open event is verified right before the write (reported: job.idVerified accepted ANY open event) ------
reset(); setPhase("D")
do
    local ev, foreign = newEvent("Onyxia Chronalis", DAY), newEvent("Onyxia Somnus", DAY + 3600)
    local mine = nat(ev, 6583004, false)               -- linked by ID, no marker in the description (an adopted / older event)
    local theirs = nat(foreign, 6562001, false)        -- another event, also without marker
    link(ev, 6583004)
    edit(ev, "Onyxia Chronalis (neu)")
    cal.update(G, ev, ctx, true)
    cal.pump(false); flush(); cal.pump(false)          -- located and ready: UpdateEvent waits for a click
    check("identity: the job waits for the click with the right event open", cal.current ~= nil or #cal.queue > 0, true)
    opened = theirs                                    -- the player opens ANOTHER event while the job waits for the click
    cal.pump(true); drain()
    check("identity: the other event that was opened meanwhile is never written", theirs.title, cal.content(foreign, ctx).title)
    for _, id in ipairs(edits) do check("identity: every EventSet* went into the expected event (" .. tostring(id) .. ")", id, 6583004) end
    check("identity: the linked event is updated after it was found again", mine.title, "Onyxia Chronalis (neu)")
    opened = nil
end
reset(); setPhase("D")
do
    local ev = newEvent("Kein Fenster", DAY)
    nat(ev, 61, false); link(ev, 61)
    edit(ev, "Kein Fenster (neu)")
    cal.update(G, ev, ctx, true)
    cal.pump(false); flush(); cal.pump(false)
    opened = nil                                       -- the calendar window was closed in between: nothing is open any more
    cal.pump(true)
    check("identity: nothing open when the click arrives - no field is touched before the event is opened again", edits[1] == nil or edits[1] == 61, true)
end

-- 4. Different IDs, changing day indexes, identical titles and times --------------------------------------------------------
reset(); setPhase("D")
do
    local a, b, c = newEvent("Raid A", DAY), newEvent("Raid B", DAY), newEvent("Raid C", DAY)
    local ia, ib, ic = nat(a, 500, true), nat(b, 7, true), nat(c, 90000, true)
    link(a, 500); link(b, 7); link(c, 90000)
    -- an unrelated event appears in front of them, the first one vanishes: every day index is different now
    table.insert(native, 1, { eventID = 12, title = "Fremd", description = "fremd", invites = {}, year = ib.year, month = ib.month,
        monthDay = ib.monthDay, hour = 1, minute = 0 })
    table.remove(native, 2)
    check("indexes: the index of 'Raid B' changed (ID 7 is no index)", fake.GetEventIndexInfo(7).eventIndex, 2)
    edit(b, "Raid B (neu)")
    cal.update(G, b, ctx, true); drain()
    check("indexes: the event with the stored ID is updated", ib.title, "Raid B (neu)")
    check("indexes: the others are unchanged", ic.title == cal.content(c, ctx).title and native[1].title == "Fremd", true)
    for _, id in ipairs(edits) do check("indexes: write target is ID 7 (" .. tostring(id) .. ")", id, 7) end
end
reset(); setPhase("D")
do
    local ev = newEvent("Gleicher Name", DAY)
    local t = cal.toCalendar(ev.starts, SERVER_OFFSET)
    local stranger = { eventID = 3000, title = cal.content(ev, ctx).title, description = "Fremd", invites = {}, year = t.year, month = t.month,
        monthDay = t.monthDay, hour = t.hour, minute = t.minute }
    native[1] = stranger                               -- same title, same time, listed FIRST (index 1)
    local mine = nat(ev, 4000, false)
    link(ev, 4000)
    edit(ev, "Gleicher Name (neu)")
    cal.update(G, ev, ctx, true); drain()
    check("identical titles and times: the foreign event is untouched", stranger.title == cal.content(ev, ctx).title or stranger.description == "Fremd", true)
    check("identical titles and times: only the linked ID was written", mine.title == "Gleicher Name (neu)" and stranger.description == "Fremd", true)
    for _, id in ipairs(edits) do check("identical titles and times: write target is ID 4000", id, 4000) end
end

-- 5. Lost answers: bounded, one end per job, old timers do not touch new jobs -------------------------------------------------
reset(); setPhase("D")
do
    local ev = newEvent("Antwortet nie", DAY)
    nat(ev, 71, true); link(ev, 71)
    fake.silent = true                                 -- OpenEvent returns true, CALENDAR_OPEN_EVENT never arrives
    jobEnds = {}
    cal.import(G, ev, ctx); cal.pump(false)
    for _ = 1, 40 do runTimers(); cal.pump(false) end
    check("lost answer: OpenEvent is called a bounded number of times (no endless retry of the same entry)", count("OpenEvent") <= cal.OPEN_MAX + 1, true)
    check("lost answer: the job is over (not waiting forever)", cal.current == nil and #cal.queue == 0, true)
    check("lost answer: the job ended exactly once", endsOf(ev), 1)
    local before = count("OpenEvent")
    for _ = 1, 10 do runTimers(); cal.pump(false) end
    check("lost answer: old timers start nothing new", count("OpenEvent"), before)
    -- an old timer must not end the wait of a NEW job
    local old = timers
    timers = {}
    local ev2 = newEvent("Zweiter Auftrag", DAY * 2)
    nat(ev2, 72, true); link(ev2, 72)
    cal.import(G, ev2, ctx); cal.pump(false)
    local job2 = cal.current
    for _, func in ipairs(old) do func() end
    check("old timers: the new job still waits for its own answer", cal.current == job2 and job2 ~= nil and job2.waiting ~= nil and not job2.finished, true)
    fake.silent = false
    cal.queue, cal.current = {}, nil
end

-- 6. Late and duplicate answers, incomplete lists ---------------------------------------------------------------------------------
reset(); setPhase("D")
do
    local ev = newEvent("Doppelte Antwort", DAY)
    local item = nat(ev, 81, true); link(ev, 81)
    item.invites[1] = { name = "Bob-Realm", guid = "G-Bob", inviteStatus = 2 }
    fake.doubleAnswer = true
    jobEnds = {}
    cal.import(G, ev, ctx); drain()
    check("duplicate answers: the job ended exactly once", endsOf(ev), 1)
    fake.doubleAnswer = false
    check("duplicate answers: nothing was written", writes(), 0)
    -- the day list is incomplete (nothing loaded): the stored link survives, nothing is created or deleted
    local keepNum, keepDay = fake.GetNumDayEvents, fake.GetDayEvent
    fake.GetNumDayEvents, fake.GetDayEvent = function() return 0 end, function() return nil end
    local keepGuild = fake.GetNumGuildEvents
    fake.GetNumGuildEvents = function() return 0 end
    cal.reset(); cal.import(G, ev, ctx); drain()
    fake.GetNumDayEvents, fake.GetDayEvent, fake.GetNumGuildEvents = keepNum, keepDay, keepGuild
    check("incomplete list: the link keeps its native ID", cal.link(G, ev).eventID, 81)
    check("incomplete list: nothing created, nothing removed", #native == 1 and #removed == 0 and writes() == 0, true)
end

-- 7. Disabled integration: nothing starts, nothing continues, queued jobs and timers die -----------------------------------------
reset(); setPhase("D")
do
    local ev = newEvent("Abgeschaltet", DAY)
    nat(ev, 91, true); link(ev, 91)
    cal.setting = function(key) return key ~= "enabled" end
    check("disabled: publish is refused", (cal.publish(G, newEvent("Neu", DAY * 2), ctx)), false)
    check("disabled: update is refused", (cal.update(G, ev, ctx, true)), false)
    check("disabled: import is refused", (cal.import(G, ev, ctx)), false)
    check("disabled: invite is refused", (cal.invite(G, ev, ctx, { "Anna-Realm" }, true)), false)
    check("disabled: remove is refused", (cal.remove(G, ev, ctx)), false)
    drain()
    check("disabled: not one calendar call", #calls, 0)
    cal.setting = function() return true end
    -- jobs that already wait when the player switches the integration off
    local a, b = newEvent("Wartet A", DAY * 3), newEvent("Wartet B", DAY * 4)
    nat(a, 92, true); nat(b, 93, true); link(a, 92); link(b, 93)
    fake.silent = true
    jobEnds = {}
    cal.import(G, a, ctx); cal.import(G, b, ctx); cal.pump(false)
    check("disabled: one job waits and one is queued", cal.current ~= nil and #cal.queue == 1, true)
    local opens = count("OpenEvent")
    cal.setting = function(key) return key ~= "enabled" end
    flush(); runTimers(); cal.pump(true); cal.onEvent("CALENDAR_OPEN_EVENT")
    check("disabled: no job is left (current and queue are empty)", cal.current == nil and #cal.queue == 0 and not cal.busy(), true)
    check("disabled: no further OpenEvent after the switch", count("OpenEvent"), opens)
    check("disabled: every job ended exactly once", endsOf(a) == 1 and endsOf(b) == 1, true)
    check("disabled: the links survive", cal.link(G, a).eventID == 92 and cal.link(G, b).eventID == 93, true)
    for _ = 1, 5 do runTimers(); cal.pump(true) end
    check("disabled: old timers do nothing", count("OpenEvent"), opens)
    cal.setting = function() return true end
    fake.silent = false
end

-- 8. Cancelling and deleting: the native event and the link stay ---------------------------------------------------------------------
reset(); setPhase("D")
do
    local ev = newEvent("Wird abgesagt", DAY)
    local item = nat(ev, 101, true); link(ev, 101)
    E.setStatus(ev, "cancelled", NOW)
    local ok, why = cal.remove(G, ev, ctx); drain()
    check("remove: nothing is queued and the reason is given", ok == false and why == "removal-disabled", true)
    check("remove: no RemoveEvent call, the native event and the link stay", count("RemoveEvent") == 0 and native[1] == item and cal.link(G, ev).eventID == 101, true)
    cal.setting = function(key) return key ~= "enabled" end
    check("remove while disabled: nothing is queued, the link stays", cal.remove(G, ev, ctx) == false and cal.link(G, ev) ~= nil and not cal.busy(), true)
    cal.setting = function() return true end
end

-- 9. A failed participant operation keeps the valid link --------------------------------------------------------------------------------
reset(); setPhase("D")
do
    local ev = newEvent("Einladung scheitert", DAY)
    local item = nat(ev, 111, true); link(ev, 111)
    fake.inviteFails = true
    cal.invite(G, ev, ctx, { "Anna-Realm" }, true); drain()
    fake.inviteFails = false
    check("failed invite: the link and its native ID are unchanged", cal.link(G, ev).eventID == 111 and cal.link(G, ev).state == "synced", true)
    check("failed invite: no new event, nothing removed, nothing else written", #native == 1 and native[1] == item and #removed == 0 and #item.invites == 0, true)
end

-- 10. Phase B in the client constellation: publish the two missing events, read the others, change nothing else -------------------
local function settle() for _ = 1, 12 do if #pending > 0 then flush() else runTimers() end cal.pump(false) end end
local function barrowOf(ev)
    local t = cal.toCalendar(ev.starts, SERVER_OFFSET)
    return { eventID = 4701004, title = "Barrow Deeps", description = "fremd", invites = {}, year = t.year, month = t.month, monthDay = t.monthDay,
        hour = 21, minute = 0 }
end
reset(); setPhase("B")
do
    local chron, scry, somn = newEvent("Onyxia Chronalis", DAY), newEvent("Onyxia Scryer", DAY + 1800), newEvent("Onyxia Somnus", DAY + 3600)
    local nScry = nat(scry, 6591005, true); link(scry, 6591005)
    local barrow = barrowOf(scry); native[#native + 1] = barrow
    local scryTitle, scryDesc = nScry.title, nScry.description
    local open, locked = cal.capabilities()
    check("phase B: publishing, reading and the participant import are available", table.concat(open, ","), "publish,read,import")
    check("phase B: update, participant transfer and deletion are locked", table.concat(locked, ","), "update,invite,status,withdraw,remove")
    jobEnds = {}
    cal.plan(G, ME, NOW, ctx, "all"); settle()
    check("phase B: without a click nothing is written", count("AddEvent") == 0 and count("CreateGuildSignUpEvent") == 0 and #native == 2, true)
    local waiting
    for _, job in ipairs(cal.queue) do if job.needsClick then waiting = job break end end
    check("phase B: the first missing event waits for its click", waiting ~= nil and waiting.kind == "publish", true)
    cal.pump(true); settle()
    check("phase B: one click, one AddEvent, one new native event", count("AddEvent") == 1 and #native == 3, true)
    local firstID = nextID
    local addAt, importEnd, createAt
    for index, name in ipairs(calls) do
        if name == "AddEvent" then addAt = index end
        if name == "end:import:" .. tostring(chron.id) and addAt and not importEnd then importEnd = index end
        if name == "CreateGuildSignUpEvent" then createAt = index end
    end
    check("phase B: the participant import of the new event ran (read only) right after its publication", firstID ~= nil and addAt ~= nil and importEnd ~= nil and importEnd > addAt, true)
    cal.pump(true); settle()
    local secondCreate
    for index, name in ipairs(calls) do if name == "CreateGuildSignUpEvent" and index > addAt then secondCreate = index end end
    check("phase B: the second event is prepared only after the first one was published and read", secondCreate ~= nil and importEnd ~= nil and secondCreate > importEnd and createAt < addAt, true)
    check("phase B: the second click publishes the second event", count("AddEvent") == 2 and #native == 4, true)
    check("phase B: Scryer (6591005) is unchanged and was never opened for writing", nScry.title == scryTitle and nScry.description == scryDesc
        and (function() for _, id in ipairs(edits) do if id == 6591005 then return false end end return true end)(), true)
    check("phase B: Barrow Deeps (4701004) is unchanged", barrow.title == "Barrow Deeps" and barrow.description == "fremd", true)
    check("phase B: no UpdateEvent, no invitation, no sign-up, no removal", count("UpdateEvent") + count("EventInvite") + count("EventSignUp")
        + count("RemoveEvent"), 0)
    local ids = {}
    for _, ev in ipairs({ chron, somn }) do
        local l = cal.link(G, ev)
        check("phase B: the new event is linked and confirmed (" .. ev.title .. ")", l.state == "synced" and l.eventID ~= nil, true)
        ids[tostring(l.eventID)] = true
    end
    check("phase B: both new events have different IDs, neither is the old one", ids[tostring(cal.link(G, chron).eventID)] and ids[tostring(cal.link(G, somn).eventID)]
        and cal.link(G, chron).eventID ~= cal.link(G, somn).eventID and not ids["6591005"], true)
    -- again: read only, nothing is created twice
    cal.reset(); cal.plan(G, ME, NOW, ctx, "all"); settle(); cal.pump(true); settle()
    check("phase B: a second run creates nothing (no duplicates)", count("AddEvent") == 2 and #native == 4, true)
    check("phase B: the four events are all still there", #native == 4 and native[1] == nScry and native[2] == barrow, true)
end
reset(); setPhase("B")
do
    -- an outdated event is not updated in phase B, and the run says so
    local scry = newEvent("Onyxia Scryer", DAY)
    local nScry = nat(scry, 6591005, true); link(scry, 6591005)
    edit(scry, "Onyxia Scryer neu")
    local title = nScry.title
    cal.plan(G, ME, NOW, ctx, "all"); settle(); cal.pump(true); settle()
    check("phase B: the outdated event stays unchanged", nScry.title == title and count("UpdateEvent") == 0, true)
    check("phase B: the run names what it did not do", cal.result.phaseLocked.update, 1)
    -- a native event vanishing during a publication stops everything
    reset(); setPhase("B")
    local a, b, keep = newEvent("Erster", DAY), newEvent("Zweiter", DAY + 1800), newEvent("Bestand", DAY + 3600)
    local nKeep = nat(keep, 6591005, true); link(keep, 6591005)
    local realAdd = fake.AddEvent
    fake.AddEvent = function(...)
        for index, item in ipairs(native) do if item == nKeep then table.remove(native, index) break end end
        return realAdd(...)
    end
    cal.plan(G, ME, NOW, ctx, "all"); settle(); cal.pump(true); settle(); cal.pump(true); settle(); cal.pump(true); settle()
    fake.AddEvent = realAdd
    check("vanished event: the synchronization is paused", cal.paused ~= nil, true)
    check("vanished event: no further event is published", count("AddEvent"), 1)
    check("vanished event: nothing was updated or removed", count("UpdateEvent") + count("RemoveEvent"), 0)
    cal.paused = nil
end

-- 11. Repeated imports: automatic runs do not read the same event again and again ---------------------------------------------------
reset(); setPhase("B")
do
    local scry = newEvent("Onyxia Scryer", DAY)
    nat(scry, 6591005, true); link(scry, 6591005)
    fake.silent = true                                  -- the read never finishes cleanly: it still must not be asked for again at once
    local first = cal.auto(G, ME, NOW, ctx)
    for _ = 1, 40 do runTimers(); cal.pump(false) end
    local opens = count("OpenEvent")
    local second = cal.auto(G, ME, NOW + 30, ctx)
    local third = cal.auto(G, ME, NOW + 60, ctx)
    check("auto: the first run reads the linked event once", first, 1)
    check("auto: a run 30 and 60 seconds later reads nothing again", second == 0 and third == 0 and count("OpenEvent") == opens, true)
    fake.silent = false
end

-- 12. 0.9.87: findings of the second analysis -----------------------------------------------------------------------------------------
-- 12a. A link with history but WITHOUT a native ID (adopted, old timestamps, state none) is published when its event does not exist.
--      (Before: knownEvent() was true because of link.at, verifiedMissing() never lets a known event through -> "not-found" for ever.)
reset(); setPhase("B")
do
    local somn, scry = newEvent("Onyxia Somnus", DAY + 3600), newEvent("Onyxia Scryer", DAY + 1800)
    nat(scry, 6591005, true); link(scry, 6591005)
    local l = cal.link(G, somn, true)
    l.state, l.adopted, l.markerSeen, l.at, l.nativeTitle, l.oldEventID, l.markerSearchedAt = "none", true, true, NOW - 3600, "Onyxia Somnus", 6583004, NOW - 100
    cal.plan(G, ME, NOW, ctx, "all"); settle(); cal.pump(true); settle()
    check("history without an ID: the missing event is created (not 'not-found')", count("AddEvent") == 1 and #native == 2, true)
    check("history without an ID: it is linked to the NEW native ID", cal.link(G, somn).eventID ~= nil and cal.link(G, somn).eventID ~= 6583004 and cal.link(G, somn).state == "synced", true)
    check("history without an ID: Scryer is unchanged", native[1].title == cal.content(scry, ctx).title and count("UpdateEvent") == 0, true)
end
-- 12b. A link WITH a stored native ID whose event is gone is not recreated blindly (explicit repair/republish only).
reset(); setPhase("B")
do
    local ev = newEvent("Verschwunden", DAY)
    link(ev, 777)                                   -- the native event 777 does not exist
    cal.publish(G, ev, ctx); settle(); cal.pump(true); settle()
    check("stored ID but gone: nothing is created automatically", count("AddEvent") == 0 and #native == 0, true)
    check("stored ID but gone: the link stays and reports not-found", cal.link(G, ev).eventID == 777 and cal.link(G, ev).err == "not-found", true)
end
-- 12c. HYPOTHESIS (to be confirmed in the client): while an action is pending OpenEvent is refused. The job waits for
--      CALENDAR_ACTION_PENDING(false) instead of calling OpenEvent at once and giving up ("not-opened") on every candidate.
reset(); setPhase("B")
do
    local a, b = newEvent("Chronalis", DAY), newEvent("Scryer", DAY + 1800)
    nat(a, 6604010, true); nat(b, 6591005, true); link(a, 6604010); link(b, 6591005)
    fake.busyMode = true
    jobEnds = {}
    cal.import(G, a, ctx, "test"); settle()
    local function outcome(ev) return cal.result.events[ev.id] and cal.result.events[ev.id].outcome end
    check("busy calendar: the first import succeeds", outcome(a) ~= "failed" and endsOf(a) == 1, true)
    fake.pending = true                              -- the calendar still works on the invite list of the first event
    local opens = count("OpenEvent")
    cal.import(G, b, ctx, "test"); cal.pump(false); flush()
    check("busy calendar: no OpenEvent is made while the calendar is busy", count("OpenEvent") == opens and cal.current ~= nil, true)
    settle(); settle()
    check("busy calendar: after the calendar is free the event is opened and read (no not-opened)", endsOf(b) == 1 and outcome(b) ~= "failed"
        and cal.link(G, b).lastOp == nil and count("OpenEvent") > opens, true)
    check("busy calendar: both links are untouched", cal.link(G, a).eventID == 6604010 and cal.link(G, b).eventID == 6591005, true)
end
-- 12d. HYPOTHESIS: CanAddEvent() is false while an event is open. The open event is closed first (as the native UI does).
reset(); setPhase("B")
do
    local scry, new = newEvent("Scryer", DAY), newEvent("Neu", DAY + 3600)
    nat(scry, 6591005, true); link(scry, 6591005)
    fake.addNeedsClosed = true
    opened = native[1]                               -- an earlier job left Scryer open
    cal.publish(G, new, ctx); settle(); cal.pump(true); settle()
    check("event left open: it is closed before the new one is created", count("CloseEvent") >= 1 and count("AddEvent") == 1 and #native == 2, true)
    check("event left open: the open event was not written", native[1].title == cal.content(scry, ctx).title and count("UpdateEvent") == 0, true)
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
if fails > 0 then os.exit(1) end
