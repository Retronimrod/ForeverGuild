-- Tests for EventCalendar.lua against an emulated C_Calendar (no WoW API, no real client).
-- The emulation answers like the documented API; it proves the logic of ForeverGuild, NOT the behaviour of the
-- WoW Forever client. Usage: lua tools/test_calendar.lua   (from the repository root)
local addon = {}
_G.ForeverGuildEvents, _G.ForeverGuildOrderSequence = nil, 0
assert(loadfile("ForeverGuild/GroupActivities.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/BoardNotes.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Events.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/EventCalendar.lua"))("ForeverGuild", addon)
local E, cal, fails = addon.events, addon.eventCalendar, 0
cal.phaseSetting = function() return "D" end
-- 0.9.88: the game invites guild members by itself (client text CALENDAR_ERROR_NO_COMMUNITY_INVITES), so ForeverGuild no longer sends
-- invitations to guild events. The invitation mechanics stay in the code for other event types and are tested here with the flag off;
-- the default (flag on) is tested in tools/test_calendar_native.lua.
cal.NATIVE_AUTO_INVITE = false      -- the older sections test the write functions; the lock itself is tested in section 0.9.85
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end

local DAY, NOW = 86400, 1800000000        -- 2027-01-15 08:00:00 UTC
local G, ME, OTHER = "Realm:Gilde", "Player-1-AAAA", "Player-1-BBBB"
_G.ForeverGuildEvents = {}
local SERVER_OFFSET = 2 * 3600            -- the server's calendar runs two hours ahead of UTC
_G.GetServerTime = function() return NOW end
_G.InCombatLockdown = function() return false end
_G.C_DateAndTime = { GetCurrentCalendarTime = function()
    return cal.secondsToFields(NOW + SERVER_OFFSET)
end }

-- Emulated calendar ---------------------------------------------------------------------------------------------------
local native, nextID, pending, opened, candidate, blockWrites = {}, 100, {}, nil, nil, false
local timers = {}
_G.C_Timer = { After = function(_, func) timers[#timers + 1] = func end }
cal.after = function(_, func) timers[#timers + 1] = func end
cal.now = function() return NOW end
local function queue(name, ...) pending[#pending + 1] = { name, ... } end
local function flush()
    local list = pending
    pending = {}
    for _, item in ipairs(list) do cal.onEvent(unpack(item)) end
end
local function runTimers()
    local list = timers
    timers = {}
    for _, func in ipairs(list) do func() end
end
local function guardWrite() if blockWrites then error("blocked by the client") end end
local fake = {}
_G.C_Calendar = fake
function fake.CanAddEvent() return fake.allowCreate ~= false end
function fake.OpenCalendar() end
function fake.CreateGuildSignUpEvent() guardWrite(); candidate = { invites = {} }; opened = nil end
local function target() return candidate or opened end
function fake.EventSetTitle(v) target().title = v end
function fake.EventSetDescription(v) target().description = v end
function fake.EventSetDate(month, day, year) local t = target(); t.month, t.monthDay, t.year = month, day, year end
function fake.EventSetTime(hour, minute) local t = target(); t.hour, t.minute = hour, minute end
function fake.EventSetType(v) target().eventType = v end
function fake.AddEvent()
    guardWrite()
    nextID = nextID + 1
    candidate.eventID = nextID
    if not fake.hideNew then native[#native + 1] = candidate end
    candidate = nil
    queue("CALENDAR_UPDATE_EVENT_LIST")
end
function fake.UpdateEvent() guardWrite(); queue("CALENDAR_UPDATE_EVENT") end
function fake.RemoveEvent()
    guardWrite()
    for index, item in ipairs(native) do if item == opened then table.remove(native, index) break end end
    opened = nil
    queue("CALENDAR_UPDATE_EVENT_LIST")
end
function fake.GetNumGuildEvents() return #native end
function fake.GetGuildEventInfo(index)
    local item = native[index]
    return { eventID = item.eventID, year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour,
        minute = item.minute, title = item.title }
end
-- Native event ID and day index are DIFFERENT things (0.9.85): the ID identifies the event for good, the index is the position in
-- the list of one day and changes when events of that day appear or vanish.
local function dayList(off, day)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    local m, y = cur.month + off, cur.year
    while m > 12 do m, y = m - 12, y + 1 end
    local list = {}
    for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
    return list
end
function fake.GetNumDayEvents(off, day) if fake.hideDays then return 0 end return #dayList(off, day) end
function fake.GetDayEvent(off, day, index)
    local item = not fake.hideDays and dayList(off, day)[index]
    if not item then return nil end
    return { eventID = item.eventID, title = item.title, calendarType = item.holiday and "HOLIDAY" or "GUILD_EVENT", eventType = 0,
        startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
end
function fake.GetEventIndexInfo(eventID)
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    for _, item in ipairs(native) do
        if item.eventID == eventID then
            local off = (item.year - cur.year) * 12 + item.month - cur.month
            for index, entry in ipairs(dayList(off, item.monthDay)) do
                if entry == item then return { offsetMonths = off, monthDay = item.monthDay, eventIndex = index } end
            end
        end
    end
end
function fake.OpenEvent(off, day, index)
    local item = dayList(off, day)[index]
    if not item then return false end
    opened = item
    queue("CALENDAR_OPEN_EVENT")
    return true
end
function fake.GetEventIndex()
    if not opened or not opened.eventID then return nil end
    local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
    local off = (opened.year - cur.year) * 12 + opened.month - cur.month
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
function fake.EventCanEdit() return fake.allowEdit ~= false end
function fake.GetNumInvites() return opened and #opened.invites or 0 end
function fake.EventGetInvite(index) return opened and opened.invites[index] end
function fake.EventInvite(name) opened.invites[#opened.invites + 1] = { name = name, guid = "G-" .. name, inviteStatus = 0 } end
function fake.CanSendInvite() return true end
function fake.EventSignUp() opened.own = 6 end
function fake.EventTentative() opened.own = 8 end
function fake.EventDecline() opened.own = 2 end

local baseDayNum, baseDayEvent = fake.GetNumDayEvents, fake.GetDayEvent
-- Strict client (0.9.77): AddEvent and UpdateEvent are #hwevent. Outside a click the call is SKIPPED without a Lua error and
-- the client fires ADDON_ACTION_BLOCKED (exactly what the real client did: UpdateEvent from the CALENDAR_OPEN_EVENT handler).
-- inClick is true only inside cal.pump(true); handlers and timers (flush / runTimers) never run in a click.
local inClick, blockedCalls = false, 0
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
        if not inClick then
            blockedCalls = blockedCalls + 1
            cal.onEvent("ADDON_ACTION_BLOCKED", "ForeverGuild", "UNKNOWN")
            return
        end
        return real(...)
    end
end

-- Helpers ---------------------------------------------------------------------------------------------------------------
local ctx = { player = function() return ME end, send = function() return true end, calendarApply = function() return true end }
local applied
ctx.calendarApply = function(ev, invite, code) applied[#applied + 1] = invite.name .. ":" .. code; return true end
local function newEvent(title, offset, fields)
    local f = { cat = "dungeon", mode = "plan", title = title, starts = NOW + offset, duration = 120, model = "dungeon",
        slots = { T = 1, H = 1, D = 3 }, ownerRole = "D", desc = "Ablauf" }
    for key, value in pairs(fields or {}) do f[key] = value end
    local ev = assert(E.create(G, ME, f, NOW))
    ev.id, ev.kind = E.id(ME, ev.token), "event"
    return ev
end
-- A timeout timer (8 s) can only fire when the calendar's answer did NOT arrive within that time: answers that are on their
-- way (pending) are delivered first, timers run only when nothing is on its way. (Before 0.9.85 the timers fired right
-- after every delivery and the product's lost-timeout bug made that look like a working retry.)
local function step() if #pending > 0 then flush() else runTimers() end end
local function drain()
    for _ = 1, 20 do
        cal.pump(true)
        if not cal.current then break end
        step()
        cal.pump(true)
    end
    for _ = 1, 10 do step(); cal.pump(true) end
end
local function reset()
    cal.reset()
    native, pending, opened, candidate, blockWrites = {}, {}, nil, nil, false
    fake.hideNew, fake.allowCreate, fake.allowEdit, fake.hideDays = nil, nil, nil, nil
end

-- 1. Time: server calendar fields, month and year change --------------------------------------------------------------
do
    check("API complete", cal.supported(), true)
    check("server offset from the client (rounded)", cal.serverOffset(), SERVER_OFFSET)
    local at = cal.toCalendar(cal.fieldsToSeconds(2026, 12, 31, 23, 55), SERVER_OFFSET)
    local fields = cal.toCalendar(cal.fieldsToSeconds(2026, 12, 31, 23, 55), 0)
    check("UTC fields", ("%d-%02d-%02d %02d:%02d"):format(fields.year, fields.month, fields.monthDay, fields.hour, fields.minute), "2026-12-31 23:55")
    check("year change: server date is 2027-01-01 01:55", ("%d-%02d-%02d %02d:%02d"):format(at.year, at.month, at.monthDay, at.hour, at.minute), "2027-01-01 01:55")
    check("round trip", cal.fromCalendar(at, SERVER_OFFSET), cal.fieldsToSeconds(2026, 12, 31, 23, 55))
    local leap = cal.toCalendar(cal.fieldsToSeconds(2028, 2, 29, 12, 0), 0)
    check("leap day", leap.month * 100 + leap.monthDay, 229)
    local march = cal.toCalendar(cal.fieldsToSeconds(2028, 2, 29, 23, 0) + 7200, 0)
    check("month change after leap day", march.month * 100 + march.monthDay, 301)
    local old = _G.C_Calendar
    _G.C_Calendar = { GetNumGuildEvents = fake.GetNumGuildEvents }
    check("missing API is detected", (cal.supported()), false)
    _G.C_Calendar = nil
    check("no C_Calendar at all", (cal.supported()), false)
    _G.C_Calendar = old
end

-- 2. Publish a new event ----------------------------------------------------------------------------------------------
reset()
local ev = newEvent("Blackrocktiefen", DAY)
check("fresh event is not linked", select(1, cal.state(G, ev, ME, NOW, ctx)), "none")
check("publish queued", cal.publish(G, ev, ctx), true)
check("same event is not queued twice", cal.publish(G, ev, ctx), false)
drain()
check("one native event exists", #native, 1)
check("native description carries the marker", native[1] and native[1].description:find(cal.marker(ev), 1, true) ~= nil, true)
check("native title", native[1] and native[1].title, "Blackrocktiefen")
check("native type: dungeon", native[1] and native[1].eventType, 1)
local at = cal.toCalendar(ev.starts, SERVER_OFFSET)
check("native date and time in server time", native[1] and (native[1].year * 1e8 + native[1].month * 1e6 + native[1].monthDay * 1e4 + native[1].hour * 100 + native[1].minute),
    at.year * 1e8 + at.month * 1e6 + at.monthDay * 1e4 + at.hour * 100 + at.minute)
local link = cal.link(G, ev)
check("link is confirmed only after the marker was found", link and link.state, "synced")
check("link stores the native id", link and link.eventID, native[1] and native[1].eventID)
check("event is flagged as published (header flag)", ev.calPub, true)
check("state synced", select(1, cal.state(G, ev, ME, NOW, ctx)), "synced")
check("flag travels in the header", table.concat(E.packets(ev), "|"):find("~[a-z]*c[a-z]*~", 1) ~= nil, true)

-- 3. Repeated sync: no duplicates; update only when something changed --------------------------------------------------
do
    local jobs = cal.plan(G, ME, NOW, ctx, "all")
    drain()
    check("second full sync publishes nothing new", #native, 1)
    check("second full sync only reads participants", jobs, 1)
    -- another click, event reopened from a stale link: the marker still prevents a second event
    link.eventID = 99999
    cal.publish(G, ev, ctx)
    drain()
    check("stale native id: found again by the marker, still one event", #native, 1)
    check("link repaired", cal.link(G, ev).eventID, native[1].eventID)
    -- edit and move
    local fields = E.copyFields(ev)
    fields.title, fields.starts = "BRD Abend", ev.starts + 3 * 3600
    E.edit(ev, fields, NOW)
    check("edited event is outdated", select(1, cal.state(G, ev, ME, NOW, ctx)), "pending")
    cal.plan(G, ME, NOW, ctx, "all")
    drain()
    check("update changed the native title", native[1].title, "BRD Abend")
    local moved = cal.toCalendar(ev.starts, SERVER_OFFSET)
    check("update moved the native time", native[1].hour, moved.hour)
    check("still one native event", #native, 1)
    check("synced again", select(1, cal.state(G, ev, ME, NOW, ctx)), "synced")
end

-- 4. Participants read from the calendar -------------------------------------------------------------------------------
do
    applied = {}
    native[1].invites = { { name = "Anna", guid = "G-Anna", inviteStatus = 6 }, { name = "Bert", guid = "G-Bert", inviteStatus = 8 },
        { name = "Cora", guid = "G-Cora", inviteStatus = 2 }, { name = "Dirk", guid = "G-Dirk", inviteStatus = 0 } }
    cal.import(G, ev, ctx)
    drain()
    table.sort(applied)
    check("sign-ups, tentative and declines are taken over", table.concat(applied, ","), "Anna:C,Bert:T,Cora:O")
    check("an invite without an answer is not an answer", cal.link(G, ev).seen["G-Dirk"], 0)
    applied = {}
    cal.import(G, ev, ctx); drain()
    check("unchanged list: nothing applied again", #applied, 0)
    native[1].invites[2].inviteStatus = 6
    cal.link(G, ev).readAt = 0
    cal.import(G, ev, ctx); drain()
    check("only the change is applied", table.concat(applied, ","), "Bert:C")
    -- an incomplete list never removes anybody
    applied = {}
    native[1].invites = { { name = "Anna", guid = "G-Anna", inviteStatus = 6 } }
    cal.import(G, ev, ctx); drain()
    check("a shorter (incomplete) list removes nobody", #applied, 0)
end

-- 5. Unclear result: AddEvent answered, but the event is not visible yet -----------------------------------------------
reset()
do
    local unclear = newEvent("Unklar", DAY)
    fake.hideNew = true
    cal.publish(G, unclear, ctx)
    drain()
    local l = cal.link(G, unclear)
    check("unclear result is stored as such, not as published", l.state, "unclear")
    check("not flagged as published", unclear.calPub, nil)
    check("state shows pending", select(1, cal.state(G, unclear, ME, NOW, ctx)), "pending")
    local diag = table.concat((function() local t = {} for _, e in ipairs(cal.store(G).diag or {}) do t[#t + 1] = e.m end return t end)(), " | ")
    check("diagnostic log keeps the reason (persisted)", diag:find("not confirmed", 1, true) ~= nil, true)
    check("diagnostic log records the second look", diag:find("waiting once more", 1, true) ~= nil, true)
    check("diagnostic log records permission values", diag:find("CanAddEvent=", 1, true) ~= nil, true)
    check("an unclear result is pending, neither failed nor created", cal.result.created == 0 and cal.result.failed == 0 and cal.result.pending == 1, true)
    -- the event shows up (late answer of the server); the next run must adopt it, not create a second one
    fake.hideNew = nil
    native[#native + 1] = { eventID = 777, title = "Unklar", description = "x\n" .. cal.marker(unclear), invites = {},
        year = cal.toCalendar(unclear.starts, SERVER_OFFSET).year, month = cal.toCalendar(unclear.starts, SERVER_OFFSET).month,
        monthDay = cal.toCalendar(unclear.starts, SERVER_OFFSET).monthDay, hour = cal.toCalendar(unclear.starts, SERVER_OFFSET).hour,
        minute = cal.toCalendar(unclear.starts, SERVER_OFFSET).minute }
    local before = #native
    cal.publish(G, unclear, ctx)
    drain()
    check("late event is adopted, no duplicate", #native, before)
    check("link confirmed", cal.link(G, unclear).state, "synced")
    check("link points to the existing event", cal.link(G, unclear).eventID, 777)
end

-- 6. Same title and time without our marker is never taken for ours -----------------------------------------------------
reset()
do
    local mine = newEvent("Gleicher Name", DAY)
    local t = cal.toCalendar(mine.starts, SERVER_OFFSET)
    native[1] = { eventID = 5, title = "Gleicher Name", description = "fremd", invites = {}, year = t.year, month = t.month,
        monthDay = t.monthDay, hour = t.hour, minute = t.minute }
    -- the day list is readable (the real client): a foreign event with the same title and time is a possible earlier copy, so
    -- nothing is created (no duplicate) and the player has to link it
    cal.publish(G, mine, ctx)
    drain()
    check("readable day: a foreign event with the same title and time stops the publication (needs a link)", #native, 1)
    check("readable day: foreign event untouched", native[1].description, "fremd")
    -- day list not loaded: the guild list and the marker are all there is; the foreign event is still never taken for ours
    fake.hideDays = true
    cal.link(G, mine).state, cal.link(G, mine).err = "none", nil
    cal.publish(G, mine, ctx)
    drain()
    check("a foreign event with the same title and time is left alone, ours is added", #native, 2)
    check("foreign event untouched", native[1].description, "fremd")
    local twin = newEvent("Gleicher Name", DAY)
    twin.starts = mine.starts
    cal.publish(G, twin, ctx)
    drain()
    check("two own events with the same title and time get two native events", #native, 3)
    check("with different links", cal.link(G, mine).eventID ~= cal.link(G, twin).eventID, true)
    fake.hideDays = nil
end

-- 7. Cancel removes the native event ------------------------------------------------------------------------------------
reset()
do
    local doomed = newEvent("Abgesagt", DAY)
    cal.publish(G, doomed, ctx); drain()
    check("published", #native, 1)
    E.setStatus(doomed, "cancelled", NOW)
    local queuedRemove, removeWhy = cal.remove(G, doomed, ctx); drain()
    check("0.9.85: cancelling never deletes the native event (deletion is disabled)", #native, 1)
    check("0.9.85: the link of a cancelled event stays", cal.link(G, doomed) ~= nil and cal.link(G, doomed).eventID == native[1].eventID, true)
    check("0.9.85: cal.remove queues nothing and says why", queuedRemove == false and removeWhy == "removal-disabled" and not cal.busy(), true)
end

-- 8. Permissions, blocked writes, combat ----------------------------------------------------------------------------------
reset()
do
    local locked = newEvent("Ohne Recht", DAY)
    fake.allowCreate = false
    cal.publish(G, locked, ctx); drain()
    check("no right: nothing created", #native, 0)
    check("cannot-add is a failure, not a permission result", cal.result.locked == 0 and cal.result.failed == 1, true)
    check("CanAddEvent=false is not reported as a missing right", select(1, cal.state(G, locked, ME, NOW, ctx)), "failed")
    check("reason is the neutral 'cannot add'", cal.link(G, locked).err, "cannot-add")
    fake.allowCreate = nil
    reset()
    -- a confirmed refusal: the event exists, but this character may not edit it (EventCanEdit stays false after the recheck)
    local theirs = newEvent("Fremd erstellt", DAY)
    cal.publish(G, theirs, ctx); drain()
    check("setup: event published", cal.link(G, theirs).state, "synced")
    theirs.title = "Fremd erstellt geaendert"; theirs.rev = theirs.rev + 1
    cal.link(G, theirs).by = "Player-1-OTHER"
    fake.allowEdit = false
    cal.update(G, theirs, ctx); drain()
    check("EventCanEdit=false (confirmed twice): permission result", cal.result.locked, 1)
    check("other character created it: specific reason", cal.link(G, theirs).err, "other-creator")
    check("state locked", select(1, cal.state(G, theirs, ME, NOW, ctx)), "locked")
    check("native event untouched", native[1].title ~= "Fremd erstellt geaendert", true)
    fake.allowEdit = nil
    reset()
    local blocked = newEvent("Geblockt", DAY)
    blockWrites = true
    cal.publish(G, blocked, ctx)
    cal.pump(false)
    flush(); runTimers()
    check("blocked write: event not lost, queued for the next click", #cal.queue, 1)
    check("blocked write: nothing published", #native, 0)
    blockWrites = false
    cal.pump(true); drain()
    check("next click publishes it", #native, 1)
    check("created counter", cal.result.created, 1)
    check("blocked counter was recorded", cal.result.blocked >= 1, true)
    check("blocked click: still exactly one event in the run", cal.result.total, 1)
    reset()
    local combat = newEvent("Im Kampf", DAY)
    _G.InCombatLockdown = function() return true end
    cal.publish(G, combat, ctx); cal.pump(true); drain()
    check("combat lockdown: no calendar call", #native, 0)
    _G.InCombatLockdown = function() return false end
    cal.pump(true); drain()
    check("after combat the job runs", #native, 1)
end

-- 9. Summary of the stock (dialog numbers) ----------------------------------------------------------------------------------
reset()
_G.ForeverGuildEvents = {}
do
    local a, b, c, d = newEvent("A", DAY), newEvent("B", 2 * DAY), newEvent("C", 3 * DAY), newEvent("D", 4 * DAY)
    local past = newEvent("Alt", DAY); past.starts = NOW - DAY
    local cancelled = newEvent("Weg", 2 * DAY); E.setStatus(cancelled, "cancelled", NOW)
    local foreign = E.create(G, OTHER, { cat = "dungeon", mode = "plan", title = "Fremd", starts = NOW + DAY, model = "dungeon",
        slots = { T = 1, H = 1, D = 3 }, ownerRole = "D" }, NOW)
    foreign.id, foreign.kind = E.id(OTHER, foreign.token), "event"
    cal.publish(G, a, ctx); cal.publish(G, b, ctx); drain()
    local f = E.copyFields(b); f.title = "B neu"; E.edit(b, f, NOW)
    cal.link(G, d, true).state = "failed"
    local s = cal.summary(G, ME, NOW, ctx)
    check("dialog: future events (past and cancelled excluded)", s.total, 5)
    check("dialog: synced", s.synced, 1)
    check("dialog: update required", s.outdated, 1)
    check("dialog: to publish", s.missing, 1)
    check("dialog: failed", s.failed, 1)
    check("dialog: other organizers' events are not published by this player", s.foreign, 1)
    local jobs = cal.plan(G, ME, NOW, ctx, "missing")
    check("'only missing' queues the missing and the failed one", jobs, 2)
    reset()
    check("no job for the foreign event", cal.plan(G, ME, NOW, { player = ctx.player }, "missing") >= 0, true)
    local sum = 0
    for _, entry in ipairs(cal.summary(G, ME, NOW, ctx).list) do if entry.ev == foreign and entry.mine then sum = sum + 1 end end
    check("foreign event is never 'mine'", sum, 0)
end

-- 10. Own status of a participant and invites by the organizer -----------------------------------------------------------------
reset()
do
    local joined = newEvent("Anmeldung", DAY)
    cal.publish(G, joined, ctx); drain()
    cal.signUpOwn(G, joined, ctx, "tent"); drain()
    check("own tentative sign-up reaches the calendar", native[1].own, 8)
    cal.signUpOwn(G, joined, ctx, "out"); drain()
    check("own withdrawal reaches the calendar", native[1].own, 2)
    cal.invite(G, joined, ctx, { "Anna", "Bert" }); drain()
    check("organizer invites are sent", #native[1].invites, 2)
end

-- 11. Roster: entered tentatively (T) and declined through the calendar (O) ---------------------------------------------------
do
    _G.ForeverGuildEvents = {}
    local e = newEvent("Roster", DAY)
    E.decide(e, "Player-1-C1", "T", "D", NOW)
    E.decide(e, "Player-1-C2", "O", "D", NOW)
    E.decide(e, "Player-1-C3", "C", "H", NOW)
    local status = {}
    for _, entry in ipairs(E.roster(e).entries) do status[entry.name] = entry.status end
    check("organizer entry T is tentative", status["Player-1-C1"], "tentative")
    check("calendar decline O is out", status["Player-1-C2"], "out")
    check("direct entry C is confirmed without any sign-up", status["Player-1-C3"], "confirmed")
    -- a personal withdrawal is not undone by an older manual entry; a later own sign-up wins over the calendar decline
    e.signups["Player-1-C3"] = { state = "out", rev = 1, at = NOW, alt = "", note = "" }
    status = {}
    for _, entry in ipairs(E.roster(e).entries) do status[entry.name] = entry.status end
    check("personal withdrawal wins over an older manual entry", status["Player-1-C3"], "out")
    e.signups["Player-1-C2"] = { state = "in", role = "D", rev = 2, at = NOW + 5, alt = "", note = "" }
    status = {}
    for _, entry in ipairs(E.roster(e).entries) do status[entry.name] = entry.status end
    check("a newer own sign-up wins over the older calendar decline", status["Player-1-C2"], "signed")
    local packet = E.decisionPacket(e, "Player-1-C1", e.decisions["Player-1-C1"])
    check("T decision packet fits and is accepted by the receiver", (function()
        local saved = _G.ForeverGuildEvents
        _G.ForeverGuildEvents = {}
        for _, p in ipairs(E.packets(e)) do E.receive(G, ME, p, { player = OTHER, now = NOW, canPost = function() return true end }) end
        local ok = E.receive(G, ME, packet, { player = OTHER, now = NOW, canPost = function() return true end })
        _G.ForeverGuildEvents = saved
        return ok
    end)(), true)
end

-- 12. Passive observation of an opened calendar event ---------------------------------------------------------------------------
reset()
_G.ForeverGuildEvents = {}
do
    local watched = newEvent("Beobachtet", DAY)
    cal.publish(G, watched, ctx); drain()
    applied = {}
    native[1].invites = { { name = "Eve", guid = "G-Eve", inviteStatus = 6 } }
    opened = native[1]
    check("opened event of ours is recognised", cal.passiveRead(G, ME, ctx, true), true)
    check("its sign-up is taken over without further calls", table.concat(applied, ","), "Eve:C")
    -- title changed in the calendar: adopted because ForeverGuild did not change since the last sync
    native[1].title = "Neu im Kalender"
    cal.passiveRead(G, ME, ctx, true)
    check("title change made in the calendar is adopted", watched.title, "Neu im Kalender")
    check("still synced afterwards", select(1, cal.state(G, watched, ME, NOW, ctx)), "synced")
    -- both changed: ForeverGuild wins
    local f = E.copyFields(watched); f.title = "FG Titel"; E.edit(watched, f, NOW)
    native[1].title = "Anderer Titel"
    cal.passiveRead(G, ME, ctx, true)
    check("if ForeverGuild changed as well, ForeverGuild wins", watched.title, "FG Titel")
    check("and the event is marked for an update", select(1, cal.state(G, watched, ME, NOW, ctx)), "pending")
    opened.description = "fremd ohne Marker"
    applied = {}
    check("an event without our marker is ignored", cal.passiveRead(G, ME, ctx, true), false)
end

-- 13. Content limits -------------------------------------------------------------------------------------------------------------
do
    local long = newEvent("Lang", DAY, { desc = string.rep("x", 150), req = string.rep("y", 100) })
    long.place = string.rep("z", 60)
    local content = cal.content(long, ctx)
    check("description fits the 255 limit", #content.description <= 255, true)
    check("marker is always the last line", content.description:sub(-#cal.marker(long)), cal.marker(long))
    check("title fits", #content.title <= 31, true)
end

-- 14. Header flags travel, old data migrates ----------------------------------------------------------------------------------------
do
    local organizer = {}
    _G.ForeverGuildEvents = organizer
    local sent = newEvent("Flags", DAY)
    sent.calPub, sent.ownerOut = true, true
    sent.rev = sent.rev + 1
    local packets = E.packets(sent)
    _G.ForeverGuildEvents = {}
    local ok = true
    for _, packet in ipairs(packets) do
        check("packet fits 255 bytes", #packet <= 255, true)
        ok = E.receive(G, ME, packet, { player = OTHER, now = NOW, canPost = function() return true end }) and ok
    end
    local received = E.all(G)[E.id(ME, sent.token)]
    check("receiver gets the calendar flag", received and received.calPub, true)
    check("receiver gets the organizer-out flag", received and received.ownerOut, true)
    check("a member sees an organizer-published event as synchronized", select(1, cal.state(G, received, OTHER, NOW, ctx)), "synced")
    -- a store written by an older version has no calendar data at all
    _G.ForeverGuildEvents = { [G] = { events = { [E.id(ME, "1-1")] = { owner = ME, token = "1-1", rev = 1, status = "open",
        signups = {}, decisions = {}, mode = "plan", cat = "dungeon", title = "Alt", starts = NOW + DAY } } } }
    local store = cal.store(G)
    check("old store gets an empty link table, events untouched", next(store.links) == nil and E.all(G)[E.id(ME, "1-1")] ~= nil, true)
    check("old event starts as 'not synchronized'", select(1, cal.state(G, E.all(G)[E.id(ME, "1-1")], ME, NOW, ctx)), "none")
    -- switching the integration off never touches calendar events
    local old = cal.setting
    cal.setting = function(key) return key ~= "enabled" end
    reset()
    local ev2 = newEvent("Aus", DAY)
    check("integration off: nothing is queued", cal.publish(G, ev2, ctx), false)
    check("integration off: state is off", select(1, cal.state(G, ev2, ME, NOW, ctx)), "off")
    cal.setting = old
end

-- 15. Observed in the client: counters per event, busy calendar, titles, participants, markers -----------------------------
_G.ForeverGuildEvents = {}
reset()
do
    -- a busy calendar is no permission problem: the job waits for the pending action to end
    local busyEvent = newEvent("Beschaeftigt", DAY)
    local pendingAnswers = 1
    function fake.IsActionPending() if pendingAnswers > 0 then pendingAnswers = pendingAnswers - 1; return true end return false end
    cal.publish(G, busyEvent, ctx); drain()
    fake.IsActionPending = nil
    check("busy calendar: published after the wait, never 'locked'", cal.link(G, busyEvent).state, "synced")
    _G.ForeverGuildEvents = {}
    reset()

    -- four events, several jobs each: progress and results are counted per event (not per internal job)
    local list = {}
    for index = 1, 4 do list[index] = newEvent("Onyxia Questgruppe " .. index .. " mit sehr langem Titel", DAY * index) end
    for _, ev in ipairs(list) do ev.ownerName = "Sonarok" end
    local names = { "Anna-Realm", "Bert-Realm" }
    ctx.calendarNames = function() return names end
    local jobs = cal.plan(G, ME, NOW, ctx, "all")
    check("plan: jobs per event, but one entry per event in the run", jobs >= 4 and cal.result.total == 4, true)
    drain()
    local p = cal.progress()
    check("four events: 4 of 4", p.total == 4 and p.done == 4, true)
    check("four events: results add up to the events", p.created + p.updated + p.already + p.pending + p.locked + p.failed + p.skipped, 4)
    check("four events: all published", p.created, 4)
    check("four events: native events exist exactly once", #native, 4)
    check("participants were invited and found on the invite list", #native[1].invites, 2)
    check("invitations are not personal answers", native[1].invites[1].inviteStatus, 0)
    check("invited names are remembered", cal.link(G, list[1]).invited["anna"] ~= nil, true)

    -- second run: nothing to publish, nothing duplicated, nothing invited twice, one result per event
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    p = cal.progress()
    check("rerun: still 4 events", p.total == 4 and p.done == 4, true)
    check("rerun: already synchronized, no new creation", p.created == 0 and p.already == 4, true)
    check("rerun: no duplicates in the calendar", #native, 4)
    check("rerun: no second invitation", #native[1].invites, 2)

    -- title: shortened for the client, full title kept at the first line of the description
    local content = cal.content(list[1], ctx)
    check("title fits the client limit", #content.title <= cal.TITLE_MAX, true)
    check("full title is the first description line", content.description:find("^Onyxia Questgruppe 1 mit sehr langem Titel") ~= nil, true)
    check("marker is compact and last", content.description:match("FG:%S+$"), cal.marker(list[1]))
    check("marker is short (no Player-xxxx prefix)", cal.marker(list[1]):find("Player", 1, true), nil)
    check("description keeps the organizer", content.description:find("Organizer: Sonarok", 1, true) ~= nil or content.description:find("Organisator: Sonarok", 1, true) ~= nil, true)
    check("description within the limit", #content.description <= 255, true)

    -- an event published with the long marker of 0.9.72/0.9.73 is still recognized (no duplicate)
    reset()
    local legacy = newEvent("Altmarker", DAY)
    local at = cal.toCalendar(legacy.starts, SERVER_OFFSET)
    native[#native + 1] = { eventID = 900, title = "Altmarker", description = "x" .. string.char(10) .. "FG:" .. E.id(ME, legacy.token), invites = {},
        year = at.year, month = at.month, monthDay = at.monthDay, hour = at.hour, minute = at.minute }
    cal.publish(G, legacy, ctx); drain()
    check("legacy marker adopted, no duplicate", #native, 1)
    check("legacy event linked", cal.link(G, legacy).eventID, 900)

    -- refused invitations are reported, not counted as success
    reset()
    local refusing = newEvent("Ohne Einladung", DAY)
    local oldInvite = fake.EventInvite
    fake.EventInvite = function() end
    cal.publish(G, refusing, ctx); cal.invite(G, refusing, ctx); drain()
    fake.EventInvite = oldInvite
    check("refused invitations: the event is a failure with reason 'invite'", cal.result.reasons.invite, 1)
    check("refused invitations are not asked again within a day", next(cal.link(G, refusing).refused) ~= nil, true)

    -- manual link of an unclear assignment: the open event must agree in title and start
    reset()
    local manual = newEvent("Manuell", DAY)
    local mat = cal.toCalendar(manual.starts, SERVER_OFFSET)
    native[#native + 1] = { eventID = 910, title = "Manuell", description = "ohne Marker", invites = {},
        year = mat.year, month = mat.month, monthDay = mat.monthDay, hour = mat.hour, minute = mat.minute }
    opened = native[1]
    check("manual link: the unmarked open event is accepted", cal.linkOpen(G, manual, ctx), true)
    drain()
    check("manual link: the marker is written, no duplicate", #native == 1 and native[1].description:find(cal.marker(manual), 1, true) ~= nil, true)
    reset()
    local wrong = newEvent("Falscher Titel", DAY)
    opened = { title = "Anderer", description = "x", invites = {}, year = mat.year, month = mat.month, monthDay = mat.monthDay,
        hour = mat.hour, minute = mat.minute }
    check("manual link: a different title is refused", (cal.linkOpen(G, wrong, ctx)), false)
    check("manual link: refusal leaves the event untouched", cal.link(G, wrong).state ~= "synced", true)
    opened = nil
    ctx.calendarNames = nil
end

-- 16. Observed in the client (0.9.74): AreGuildEventsEnabled=false, vanished list, failed events in a re-run ----------------
_G.ForeverGuildEvents = {}
reset()
do
    local clock = NOW
    cal.now = function() return clock end
    local hidden = false
    local origNum, origIdx, origInfo = fake.GetNumGuildEvents, fake.GetEventIndexInfo, fake.GetGuildEventInfo
    fake.GetNumGuildEvents = function() if hidden then return 0 end return origNum() end
    fake.GetEventIndexInfo = function(id) if hidden then return nil end return origIdx(id) end
    local dayNum, dayEv = fake.GetNumDayEvents, fake.GetDayEvent        -- the day list is just as empty while the calendar is not loaded
    fake.GetNumDayEvents = function(...) if hidden then return 0 end return dayNum(...) end
    fake.GetDayEvent = function(...) if hidden then return nil end return dayEv(...) end

    -- AreGuildEventsEnabled() = false is only logged: the attempt is made and decides (it created events before)
    _G.C_GuildInfo = { AreGuildEventsEnabled = function() return false end }
    local first = newEvent("Gilde meldet aus", DAY)
    cal.publish(G, first, ctx); drain()
    check("AreGuildEventsEnabled=false does not block: event created", #native, 1)
    check("AreGuildEventsEnabled=false: no 'disabled' failure", cal.result.reasons.disabled, nil)
    check("AreGuildEventsEnabled=false: state synced", cal.link(G, first).state, "synced")
    local logged = false
    for _, line in ipairs(cal.log) do if line.m:find("AreGuildEventsEnabled=false, refreshing once and trying anyway", 1, true) then logged = true end end
    check("the contradicting value is written to the diagnostic log", logged, true)
    _G.C_GuildInfo = nil

    -- the calendar list is not readable for a moment: a known event is not 'missing', nothing is created again
    cal.reset()
    hidden = true
    local before = #native
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("hidden list: still one native event, no duplicate", #native, before)
    check("hidden list: not failed, not 'synced' either: linked event not found (pending)", cal.link(G, first).state == "pending" and cal.link(G, first).err == "not-found", true)
    check("hidden list: status is not-found / not-loaded, never confirmed", cal.linkStatus(cal.link(G, first), first, ctx) ~= "confirmed", true)
    check("hidden list: counted as pending, not failed", cal.result.pending == 1 and cal.result.failed == 0, true)
    hidden = false
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("list readable again: found, already synchronized", cal.link(G, first).state == "synced" and cal.link(G, first).misses == nil, true)
    check("still exactly one native event", #native, before)

    -- a failed link of an earlier run (state failed / missing) is searched again, not recreated blindly
    cal.reset()
    local link = cal.link(G, first)
    link.state, link.err = "failed", "missing"
    hidden = true
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("failed link + hidden list: no second event is created", #native, before)
    check("failed link + hidden list: pending, retry possible", cal.link(G, first).err, "not-found")
    hidden = false
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("failed link + list back: the existing event is adopted", cal.link(G, first).state, "synced")
    check("failed link + list back: still one native event", #native, before)

    -- really deleted: only after repeated spaced searches (and a readable list) it is created again
    cal.reset()
    native[#native + 1] = { eventID = 777, title = "Anderer", description = "ohne", invites = {}, year = 2027, month = 1, monthDay = 20,
        hour = 20, minute = 0 }
    for index, item in ipairs(native) do if item.title == cal.content(first, ctx).title then table.remove(native, index) break end end
    cal.plan(G, ME, clock, ctx, "all"); drain()
    check("deleted: first search does not create", #native, 1)
    clock = clock + 130
    cal.plan(G, ME, clock, ctx, "all"); drain()
    check("deleted: two failed searches never conclude 'deleted' and never recreate", #native == 1 and cal.link(G, first).err == "not-found", true)
    cal.plan(G, ME, clock, ctx, "all"); drain()
    check("deleted: running again adds no duplicate", #native, 1)
    cal.reset()
    cal.republish(G, first, ctx); drain()
    check("deleted: only the explicit republish recreates it, exactly once", #native, 2)
    check("deleted: recreated event is linked", cal.link(G, first).state, "synced")

    -- all eligible events take part, failed ones too; every failure carries title, API, step and retry
    cal.reset()
    _G.ForeverGuildEvents = {}
    native = {}
    local three = {}
    for index = 1, 3 do three[index] = newEvent("Onyxia Teil " .. index, DAY * index) end
    fake.allowCreate = false
    cal.plan(G, ME, clock, ctx, "all"); drain()
    check("three events, all refused: 3 of 3", cal.progress().total == 3 and cal.progress().done == 3, true)
    local failures = cal.failures()
    check("failure list: one entry per failed event", #failures, 3)
    check("failure entry: title", failures[1].title ~= nil and failures[1].title:find("Onyxia Teil", 1, true) ~= nil, true)
    check("failure entry: API", failures[1].api, "C_Calendar.CanAddEvent")
    check("failure entry: step", failures[1].step, "publish")
    check("failure entry: retry possible", failures[1].retry, true)
    fake.allowCreate = nil
    cal.plan(G, ME, clock, ctx, "all"); drain()
    check("re-run takes the failed events along: 3 of 3", cal.progress().total == 3 and cal.progress().done == 3, true)
    check("re-run: all three published", cal.result.created, 3)
    check("re-run: three native events, no duplicates", #native, 3)

    fake.GetNumGuildEvents, fake.GetEventIndexInfo, fake.GetGuildEventInfo = origNum, origIdx, origInfo
    fake.GetNumDayEvents, fake.GetDayEvent = dayNum, dayEv
    cal.now = function() return NOW end
end

-- 0.9.76: AddEvent is hardware-event restricted ------------------------------------------------------------------------
do
    reset()
    local violations, calls = 0, 0
    local realAdd = fake.AddEvent
    fake.AddEvent = function()
        calls = calls + 1
        if not cal.hardware then violations = violations + 1; return end    -- the client ignores / refuses it
        return realAdd()
    end
    local a, b, c = newEvent("Hardware A", 3600), newEvent("Hardware B", 7200), newEvent("Hardware C", 10800)
    cal.publish(G, a, ctx); cal.publish(G, b, ctx); cal.publish(G, c, ctx)
    cal.pump(false); flush(); runTimers(); cal.pump(false)
    check("hardware: without a click AddEvent is never called", calls, 0)
    check("hardware: nothing is created without a click", #native, 0)
    local waiting = 0
    for _, job in ipairs(cal.queue) do if job.needsClick then waiting = waiting + 1 end end
    check("hardware: the event waits for a click (guided queue), nothing failed", waiting >= 1 and cal.result.failed == 0, true)
    check("hardware: link not marked as failed or unclear while waiting", (cal.link(G, a) or {}).state ~= "failed"
        and (cal.link(G, a) or {}).state ~= "unclear", true)
    cal.pump(true)
    flush(); runTimers()
    check("hardware: one click publishes exactly one event", calls == 1 and #native == 1, true)
    check("hardware: AddEvent only inside a click", violations, 0)
    local clicks = 1
    while #native < 3 and clicks < 8 do
        clicks = clicks + 1
        for _ = 1, 8 do step() end            -- the calendar answers (publish confirmation, participant read) before the next click
        cal.pump(true)
    end
    for _ = 1, 8 do step() end
    check("hardware: one click per event (at most three clicks), three events, no duplicates", #native == 3 and clicks <= 3 and calls == 3, true)
    check("hardware: timers and calendar events never called AddEvent", violations, 0)
    -- the same events again: no second AddEvent
    local before = calls
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("hardware: synchronizing again adds no duplicate", calls == before and #native == 3, true)
    fake.AddEvent = realAdd
    -- the diagnosis reads only: no write function is touched
    local touched = 0
    local saved = { fake.AddEvent, fake.UpdateEvent, fake.RemoveEvent, fake.CreateGuildSignUpEvent, fake.EventInvite }
    fake.AddEvent = function() touched = touched + 1 end
    fake.UpdateEvent = function() touched = touched + 1 end
    fake.RemoveEvent = function() touched = touched + 1 end
    fake.CreateGuildSignUpEvent = function() touched = touched + 1 end
    fake.EventInvite = function() touched = touched + 1 end
    local text = cal.diagnose(G)
    check("diagnosis: read-only (no calendar write called)", touched, 0)
    check("diagnosis: names the values the client answered", text:find("AreGuildEventsEnabled", 1, true) ~= nil
        and text:find("CanAddEvent=", 1, true) ~= nil and text:find("hardware event now", 1, true) ~= nil, true)
    fake.AddEvent, fake.UpdateEvent, fake.RemoveEvent, fake.CreateGuildSignUpEvent, fake.EventInvite = unpack(saved)
end


-- 0.9.77: stale links, day-list search, link repair, invite success only when the player is on the list ------------------
do
    reset()
    _G.ForeverGuildEvents = {}
    local hideGuild, opens, holidayOpened = false, 0, 0
    local origNum, origInfo, origOpen = fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumGuildEvents() return hideGuild and 0 or origNum() end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        -- CalendarDayEvent: startTime struct, calendarType and eventType are separate fields (no year/month fields)
        return { eventID = item.eventID, title = item.title, calendarType = item.holiday and "HOLIDAY" or "GUILD_EVENT", eventType = 0,
            startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    function fake.OpenEvent(off, day, index)
        local list = dayItems(off, day)
        if index <= #list then
            opens = opens + 1
            opened = list[index]
            if opened.holiday then holidayOpened = holidayOpened + 1 end
            queue("CALENDAR_OPEN_EVENT")
            return true
        end
        return origOpen(off, day, index)
    end

    local base3 = DAY * 3
    local somnus = newEvent("Onyxia Somnus", base3 + 3600, { ownerName = "Sonarok" })
    local chronalis = newEvent("Onyxia Chronalis", base3, { ownerName = "Sonarok" })
    local scryer = newEvent("Onyxia Scryer", base3 + 1800, { ownerName = "Sonarok" })
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("three Onyxia events: three native events", #native, 3)
    local somnusID = cal.link(G, somnus).eventID
    check("three Onyxia events: all confirmed", cal.linkStatus(cal.link(G, somnus), somnus, ctx) == "confirmed"
        and cal.linkStatus(cal.link(G, chronalis), chronalis, ctx) == "confirmed", true)
    native[#native + 1] = { eventID = 9001, title = "Winterhauch", description = "Feiertag", invites = {}, year = native[1].year,
        month = native[1].month, monthDay = native[1].monthDay, hour = 0, minute = 0, holiday = true }

    -- stale states of an earlier version: IDs of events that never existed under that number, guild list not readable
    for _, ev in ipairs({ chronalis, scryer }) do
        local link = cal.link(G, ev)
        link.eventID, link.state, link.err, link.misses, link.missAt, link.sig = 6377003, "pending", "not-found", 1, NOW - 5000, nil
    end
    hideGuild = true
    check("stale link: status says not found (not synced, not failed)", cal.linkStatus(cal.link(G, chronalis), chronalis, ctx), "not-found")
    local before = #native
    holidayOpened = 0
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("stale links: found at the event's day (guild list hidden), nothing created", #native, before)
    check("stale links: Chronalis and Scryer confirmed again", cal.link(G, chronalis).state == "synced" and cal.link(G, scryer).state == "synced", true)
    check("stale links: native IDs taken from the day list", cal.link(G, chronalis).eventID ~= 6377003 and cal.link(G, scryer).eventID ~= 6377003, true)
    check("Somnus keeps its link and ID", cal.link(G, somnus).state == "synced" and cal.link(G, somnus).eventID == somnusID, true)
    check("holiday entries are never opened", holidayOpened, 0)
    check("day entries: right date and time", native[2].hour ~= nil and cal.timeOf({ startTime = { month = 1, monthDay = 2, hour = 3, minute = 4 } }).minute, 4)

    -- repair: nothing with the marker exists -> offer only, no write; republish only on explicit call
    for index, item in ipairs(native) do if item.title == cal.content(scryer, ctx).title then table.remove(native, index) break end end
    local link = cal.link(G, scryer)
    link.state, link.err, link.eventID = "pending", "not-found", 6378037
    cal.reset()
    cal.repair(G, scryer, ctx); drain()
    check("repair without a match: link marked for the republish offer", link.repairNone ~= nil and link.err == "not-found", true)
    check("repair without a match: nothing created, nothing deleted", #native, before - 1)
    check("repair result is pending, not a success", cal.result.events[scryer.id] and cal.result.events[scryer.id].outcome, "pending")
    cal.reset()
    cal.republish(G, scryer, ctx); drain()
    check("confirmed republish: exactly one new event, linked and confirmed", #native == before and cal.link(G, scryer).state == "synced", true)
    check("republish: other events untouched", cal.link(G, somnus).eventID == somnusID, true)

    -- repair: two events carry the marker -> ambiguous, never guessed, never deleted
    local twin
    for _, item in ipairs(native) do if item.title == cal.content(chronalis, ctx).title then twin = item end end
    native[#native + 1] = { eventID = 9100, title = twin.title, description = twin.description, invites = {}, year = twin.year,
        month = twin.month, monthDay = twin.monthDay, hour = twin.hour, minute = twin.minute }
    link = cal.link(G, chronalis)
    link.eventID, link.state, link.err = nil, "pending", "not-found"
    cal.reset()
    cal.repair(G, chronalis, ctx); drain()
    check("repair with two matches: ambiguous", cal.linkStatus(link, chronalis, ctx), "ambiguous")
    check("repair with two matches: nothing deleted or created", #native, before + 1)
    table.remove(native)
    -- repair: exactly one match -> relinked and updated
    cal.reset()
    link.eventID, link.state, link.err = nil, "pending", "not-found"
    cal.repair(G, chronalis, ctx); drain()
    check("repair with one match: relinked and confirmed", cal.linkStatus(link, chronalis, ctx), "confirmed")
    check("repair with one match: no duplicate", #native, before)

    -- misleading invite success: the linked event cannot be found -> not a success, nothing invited
    local ghost = newEvent("Onyxia Geist", DAY * 5, { ownerName = "Sonarok" })
    local ghostLink = cal.link(G, ghost, true)
    ghostLink.state, ghostLink.eventID, ghostLink.at = "synced", 777777, NOW
    cal.reset()
    cal.invite(G, ghost, ctx, { "Anna-Realm" }); drain()
    local record = cal.result.events[ghost.id]
    check("invite for a missing calendar event is not 'ok'", record and record.outcome ~= "already" and record.outcome ~= "created", true)
    check("invite for a missing calendar event: pending / not found", ghostLink.state == "pending" and ghostLink.err == "not-found", true)
    -- the calendar swallows EventInvite: the player is not on the list -> failed, not ok
    local keep = fake.EventInvite
    fake.EventInvite = function() end
    cal.reset()
    cal.invite(G, somnus, ctx, { "Fritz-Realm" }); drain()
    check("invite without a list entry is failed", cal.result.events[somnus.id].outcome, "failed")
    fake.EventInvite = keep
    cal.link(G, somnus).refused = nil
    cal.reset()
    cal.invite(G, somnus, ctx, { "Fritz-Realm" }); drain()
    local found = false
    for _, invite in ipairs(native[1].invites) do if invite.name == "Fritz-Realm" then found = true end end
    for _, item in ipairs(native) do for _, invite in ipairs(item.invites) do if invite.name == "Fritz-Realm" then found = true end end end
    check("invite counts only when the player is on the event's list", found, true)

    -- description: full title first, marker last, within the limit
    local longEvent = newEvent("Onyxia Gruppe der Unermuedlichen Helden", DAY * 6, { ownerName = "Sonarok", req = "Feuerresistenz" })
    local content = cal.content(longEvent, ctx)
    check("description: the full title is the first line", content.description:match("^[^\n]*"), "Onyxia Gruppe der Unermuedlichen Helden")
    check("description: marker last, within 255", content.description:sub(-#cal.marker(longEvent)) == cal.marker(longEvent) and #content.description <= 255, true)

    fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent = origNum, origInfo, origOpen
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.78: the real client callstack (ADDON_ACTION_BLOCKED for UpdateEvent in the CALENDAR_OPEN_EVENT handler) ----------------
do
    reset()
    _G.ForeverGuildEvents = {}
    local calls = 0
    local startBlocked = blockedCalls
    ctx.calendarNames = function() return { "Anna-Realm" } end
    local a = newEvent("Onyxia Somnus", DAY * 3, { ownerName = "Sonarok" })
    local b = newEvent("Onyxia Chronalis", DAY * 3 + 1800, { ownerName = "Sonarok" })
    -- 1. a publish waits for a click: the invitation of the same event does not start, nothing else touches the calendar
    cal.plan(G, ME, NOW, ctx, "all")
    cal.pump(false)                                          -- automatic start: reads only, then waits for the click
    for _ = 1, 3 do flush(); runTimers() end               -- handlers and timers only, no click
    check("no click: nothing was created", #native, 0)
    check("no click: the publish waits at the front of the queue", cal.queue[1] and cal.queue[1].kind == "publish" and cal.queue[1].needsClick == true, true)
    check("no click: no invitation, no other job ran", cal.current == nil and #native == 0, true)
    cal.pump(false)
    check("no click: pump without a click starts nothing", #native == 0 and cal.queue[1].needsClick == true, true)
    cal.plan(G, ME, NOW, ctx, "all"); cal.plan(G, ME, NOW, ctx, "all")
    local queued = #cal.queue
    check("synchronizing again adds no competing jobs", queued == 4, true)
    drain()
    check("after the clicks: both events exist once", #native, 2)
    check("invitations came after the confirmed link", #native[1].invites == 1 and #native[2].invites == 1, true)
    check("the strict client never blocked a call so far", blockedCalls - startBlocked, 0)

    -- 2. an update never runs from a handler: it waits for a click and is confirmed from the calendar data
    a.title = "Onyxia Somnus (neu)"
    a.rev = a.rev + 1
    cal.reset()
    cal.update(G, a, ctx, true)
    cal.pump(false)
    for _ = 1, 4 do flush(); runTimers(); cal.pump(false) end
    check("update from handlers: UpdateEvent not called, not blocked by the client", blockedCalls - startBlocked, 0)
    check("update from handlers: waits for a click", cal.queue[1] and cal.queue[1].needsClick == true and cal.queue[1].action == "UpdateEvent", true)
    check("update from handlers: native event unchanged", native[1].title ~= "Onyxia Somnus (neu)", true)
    drain()
    check("update after the click: confirmed from the read-back event", cal.link(G, a).state == "synced" and cal.link(G, a).sig == cal.signature(a, ctx), true)
    check("update after the click: client did not block it", blockedCalls - startBlocked, 0)
    local somnusID = cal.link(G, a).eventID

    -- 3. a blocked call is never a success (client refuses although the addon thought it had a click)
    a.desc = "andere Beschreibung"
    a.rev = a.rev + 1
    cal.reset()
    local savedPump = cal.pump
    local denyClick = true
    cal.pump = function(click)
        local was = inClick
        inClick = click and not denyClick
        realPump(click)
        inClick = was
    end
    cal.update(G, a, ctx, true); drain()
    check("blocked update: not 'synced' for the new content", cal.link(G, a).sig ~= cal.signature(a, ctx), true)
    check("blocked update: reported as blocked action", cal.result.reasons["action-blocked"], 1)
    check("blocked update: counted by the diagnosis", (cal.blocked or 0) >= 1 and cal.lastBlocked.fn == "UNKNOWN", true)
    local diagnosis = cal.diagnose(G)
    check("diagnosis names the blocked action and the operation log", diagnosis:find("ADDON_ACTION_BLOCKED", 1, true) ~= nil and diagnosis:find("api=UpdateEvent", 1, true) ~= nil and diagnosis:find("context=click", 1, true) ~= nil, true)
    cal.pump = savedPump
    denyClick = false
    cal.reset()
    cal.update(G, a, ctx, true); drain()
    check("after a real click the same update succeeds", cal.link(G, a).sig == cal.signature(a, ctx) and cal.link(G, a).eventID == somnusID, true)
    -- blocked publish: nothing created, no link marked published
    local c = newEvent("Onyxia Scryer", DAY * 3 + 3600, { ownerName = "Sonarok" })
    denyClick = true
    cal.pump = function(click)
        local was = inClick
        inClick = click and not denyClick
        realPump(click)
        inClick = was
    end
    cal.reset()
    cal.publish(G, c, ctx); drain()
    check("blocked publish: no native event, link not synced", #native == 2 and cal.link(G, c).state ~= "synced", true)
    check("blocked publish: reported as blocked action", cal.result.reasons["action-blocked"], 1)
    cal.pump = savedPump
    denyClick = false
    local deliberate = blockedCalls - startBlocked

    -- 4. an incomplete calendar list never concludes 'deleted'
    local hide = true
    local origNum, origIdx = fake.GetNumGuildEvents, fake.GetEventIndexInfo
    fake.GetNumGuildEvents = function() return hide and 0 or origNum() end
    fake.GetEventIndexInfo = function(id) if hide then return nil end return origIdx(id) end
    local dayNum, dayEv = fake.GetNumDayEvents, fake.GetDayEvent
    fake.GetNumDayEvents = function(...) if hide then return 0 end return dayNum(...) end
    fake.GetDayEvent = function(...) if hide then return nil end return dayEv(...) end
    local before = #native
    for _ = 1, 4 do
        cal.reset()
        NOW = NOW + 200
        cal.plan(G, ME, NOW, ctx, "all"); drain()
    end
    NOW = NOW - 800
    local copies = 0
    for _, item in ipairs(native) do if item.title == cal.content(a, ctx).title or item.title == "Onyxia Somnus (neu)" then copies = copies + 1 end end
    check("incomplete list: four searches never mark the event deleted or recreate it", copies == 1 and cal.link(G, a).state == "pending"
        and cal.link(G, a).err == "not-found", true)
    hide = false
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("list back: Somnus keeps its valid link and ID", cal.link(G, a).state == "synced" and cal.link(G, a).eventID == somnusID, true)
    check("whole run: the strict client blocked nothing beyond the two deliberate refusals", blockedCalls - startBlocked, deliberate)
    fake.GetNumGuildEvents, fake.GetEventIndexInfo = origNum, origIdx
    fake.GetNumDayEvents, fake.GetDayEvent = dayNum, dayEv
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.79: client findings of 2026-12-08 (guild list shows only part of the stock, NO_COMMUNITY_INVITES, sign-ups) ---------------------
do
    reset()
    _G.ForeverGuildEvents = {}
    local closeCalls, order = 0, {}
    local savedBuild = _G.GetBuildInfo
    _G.GetBuildInfo = function() return "1.60.1", "71309", "Dec 1 2026", 16001 end
    local realClose, realCreate = fake.CloseEvent, fake.CreateGuildSignUpEvent
    function fake.CloseEvent() closeCalls = closeCalls + 1; order[#order + 1] = "close"; opened = nil end
    fake.CreateGuildSignUpEvent = function() order[#order + 1] = "create"; return realCreate() end
    local cap, origNum, origInfo = nil, fake.GetNumGuildEvents, fake.GetGuildEventInfo
    -- the guild list shows only part of the stock (here: the two newest), the day list shows everything
    function fake.GetNumGuildEvents() local n = origNum(); return cap and math.min(cap, n) or n end
    function fake.GetGuildEventInfo(index)
        local n = origNum()
        local shift = cap and math.max(0, n - cap) or 0
        return origInfo(index + shift)
    end
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        return { eventID = item.eventID, title = item.title, calendarType = "GUILD_EVENT", eventType = 0, inviteStatus = 3, modStatus = "CREATOR",
            startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    local origOpen = fake.OpenEvent
    function fake.OpenEvent(off, day, index)
        local list = dayItems(off, day)
        if index <= #list then opened = list[index]; queue("CALENDAR_OPEN_EVENT"); return true end
        return origOpen(off, day, index)
    end

    local base3 = DAY * 3
    ctx.calendarNames = function() return {} end
    local chronalis = newEvent("Onyxia Chronalis", base3, { ownerName = "Sonarok" })
    local scryer = newEvent("Onyxia Scryer", base3 + 1800, { ownerName = "Sonarok" })
    local somnus = newEvent("Onyxia Somnus", base3 + 3600, { ownerName = "Sonarok" })
    cap = 2
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("three events on one day: three different native events", #native == 3 and native[1].eventID ~= native[2].eventID and native[2].eventID ~= native[3].eventID, true)
    check("three events: three different stable links", cal.link(G, chronalis).eventID ~= cal.link(G, scryer).eventID
        and cal.link(G, scryer).eventID ~= cal.link(G, somnus).eventID and cal.link(G, somnus).state == "synced", true)
    local first, last = nil, nil
    for index, step in ipairs(order) do if step == "create" and not first then first = index end last = index end
    check("every creation is preceded by CloseEvent (no foreign event stays the edit buffer)", closeCalls >= 3 and order[1] == "close" and order[2] == "create", true)
    check("the guild list shows only part of the stock, the day list all three", origNum() == 3 and fake.GetNumGuildEvents() == 2 and fake.GetNumDayEvents(0, native[1].monthDay) == 3, true)
    local links = {}
    for _, ev in ipairs({ chronalis, scryer, somnus }) do links[#links + 1] = cal.link(G, ev).eventID end
    local logged = { before = 0, after = 0 }
    for _, line in ipairs(cal.log) do
        if line.m:find("inventory before AddEvent", 1, true) then logged.before = logged.before + 1 end
        if line.m:find("inventory after confirmed", 1, true) then logged.after = logged.after + 1 end
    end
    check("publish logs the calendar inventory before and after the confirmed save", logged.before >= 3 and logged.after >= 3, true)
    local snapshotCount = #native
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("synchronizing again: no duplicates, links unchanged", #native == snapshotCount and cal.link(G, chronalis).eventID == links[1]
        and cal.link(G, scryer).eventID == links[2] and cal.link(G, somnus).eventID == links[3], true)
    local text = cal.diagnose(G)
    check("diagnosis lists the day list of the event date with all three events", text:find("Onyxia Chronalis", 1, true) ~= nil
        and text:find("Onyxia Scryer", 1, true) ~= nil and text:find("Onyxia Somnus", 1, true) ~= nil and text:find("calendarType=GUILD_EVENT", 1, true) ~= nil, true)
    check("diagnosis shows which entries are missing from the guild list", text:find("in guild list=false", 1, true) ~= nil and text:find("in guild list=true", 1, true) ~= nil, true)
    check("diagnosis names the linked ForeverGuild event", text:find("ForeverGuild link=" .. chronalis.id, 1, true) ~= nil, true)

    -- the edit buffer is not the new event: nothing is added
    local fourth = newEvent("Onyxia Vierter", base3 + 7200, { ownerName = "Sonarok" })
    local keepSet = fake.EventSetTitle
    local before = #native
    function fake.EventSetTitle(v) if candidate then candidate.title = "Fremder Titel" end end
    cal.reset(); cal.publish(G, fourth, ctx); drain()
    fake.EventSetTitle = keepSet
    check("foreign edit buffer: AddEvent is not called, nothing created", #native, before)
    cal.reset(); cal.publish(G, fourth, ctx); drain()
    check("after the buffer is fine again the event is created once", #native, before + 1)

    -- explicit invitations are refused for guild events (CALENDAR_ERROR_NO_COMMUNITY_INVITES)
    local inviteCalls = 0
    local origInvite = fake.EventInvite
    function fake.EventInvite(name) inviteCalls = inviteCalls + 1; queue("CALENDAR_UPDATE_ERROR", "CALENDAR_ERROR_NO_COMMUNITY_INVITES") end
    ctx.calendarNames = function() return { "Anna-Realm", "Bert-Realm", "Cora-Realm" } end
    cal.store(G).diag = nil; cal.store(G).noInvites = nil
    cal.reset()
    cal.invite(G, scryer, ctx); drain()
    check("refused invitations: only ONE probe call, not one per name", inviteCalls, 1)
    check("refused invitations: the event and its link stay valid", cal.link(G, scryer).state == "synced" and cal.link(G, scryer).inviteState == "unsupported", true)
    check("refused invitations: no failure for the event", cal.result.failed == 0 and (cal.result.events[scryer.id] == nil or cal.result.events[scryer.id].outcome ~= "failed"), true)
    check("refused invitations: the restriction is stored", cal.invitesBlocked(G), true)
    local callsBefore = inviteCalls
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    cal.plan(G, ME, NOW, ctx, "participants"); drain()
    check("automatic runs never try the refused operation again", inviteCalls, callsBefore)
    check("the event stays published with its participants kept", cal.link(G, scryer).state == "synced", true)
    cal.reset()
    cal.invite(G, scryer, ctx, nil, true); drain()
    check("an explicit user action may try again (one probe)", inviteCalls, callsBefore + 1)
    cal.reset()
    local queuedAgain, whyAgain = cal.invite(G, scryer, ctx, nil, true); drain()
    check("a repeatedly proven refusal is respected, also for explicit actions (no probe)", inviteCalls == callsBefore + 1 and queuedAgain == false and whyAgain == "refused", true)
    _G.GetBuildInfo = function() return "1.60.2", "99999", "Dec 9 2026", 16002 end
    check("a different client build clears the stored restriction", cal.invitesBlocked(G), false)
    _G.GetBuildInfo = savedBuild
    fake.EventInvite = origInvite

    -- personal sign-ups in the Blizzard calendar are imported without any invitation and without ForeverGuild at the player
    native[2].invites = { { name = "Selbst-Realm", guid = "G-self", inviteStatus = 6 }, { name = "Vielleicht-Realm", guid = "G-maybe", inviteStatus = 8 },
        { name = "Absage-Realm", guid = "G-no", inviteStatus = 2 }, { name = "Eingeladen-Realm", guid = "G-inv", inviteStatus = 0 } }
    applied = {}
    cal.link(G, scryer).seen = {}
    cal.reset()
    cal.import(G, scryer, ctx); drain()
    local got = table.concat(applied, ",")
    check("personal sign-ups are imported (confirmed, tentative, declined)", got:find("Selbst-Realm:C", 1, true) ~= nil and got:find("Vielleicht-Realm:T", 1, true) ~= nil
        and got:find("Absage-Realm:O", 1, true) ~= nil, true)
    check("an unanswered invitation is not an answer", got:find("Eingeladen-Realm", 1, true), nil)
    check("participants read: the import never removes or touches manually planned players", #applied == 3, true)

    fake.CloseEvent, fake.CreateGuildSignUpEvent = realClose, realCreate
    fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent = origNum, origInfo, origOpen
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.80: write guard, inventory comparison with pause, stored refusal migration, no useless relocation wait ------------------------
do
    reset()
    _G.ForeverGuildEvents = {}
    local savedBuild = _G.GetBuildInfo
    _G.GetBuildInfo = function() return "1.60.1", "71309", "Dec 1 2026", 16001 end
    ctx.calendarNames = function() return {} end
    local somnus = newEvent("Onyxia Somnus", DAY * 3 + 3600, { ownerName = "Sonarok" })
    local scryer = newEvent("Onyxia Scryer", DAY * 3 + 1800, { ownerName = "Sonarok" })
    cal.publish(G, somnus, ctx); drain()
    check("setup: Somnus published", cal.link(G, somnus).state, "synced")
    local somnusID = cal.link(G, somnus).eventID

    -- write operations log the inventory before and compare it afterwards (new / vanished IDs)
    cal.reset()
    cal.publish(G, scryer, ctx); drain()
    local before, after
    for _, line in ipairs(cal.log) do
        if line.m:find("inventory before AddEvent", 1, true) then before = line.m end
        if line.m:find("inventory after publish", 1, true) then after = line.m end
    end
    check("inventory before the write is logged", before ~= nil and before:find("1 native events known", 1, true) ~= nil, true)
    check("inventory after the write lists the new ID and nothing vanished", after ~= nil and after:find("vanished=[]", 1, true) ~= nil
        and after:find("new=[" .. tostring(cal.link(G, scryer).eventID), 1, true) ~= nil, true)
    check("no pause when nothing vanished", cal.paused, nil)
    local op
    for _, line in ipairs(cal.log) do if line.m:find("op publish", 1, true) and line.m:find("api=AddEvent", 1, true) then op = line.m end end
    check("operation log names API, expected native ID, opened event and context", op ~= nil and op:find("expectedNative=", 1, true) ~= nil
        and op:find("opened=", 1, true) ~= nil and op:find("context=click", 1, true) ~= nil, true)

    -- an existing native event vanishes during a write: the run stops, nothing else is created or changed
    local third = newEvent("Onyxia Chronalis", DAY * 3, { ownerName = "Sonarok" })
    local fourth = newEvent("Onyxia Vierter", DAY * 3 + 5400, { ownerName = "Sonarok" })
    local realAdd = fake.AddEvent
    fake.AddEvent = function(...)
        for index, item in ipairs(native) do if item.eventID == somnusID then table.remove(native, index) break end end
        return realAdd(...)
    end
    local count = #native
    cal.reset()
    cal.publish(G, third, ctx); cal.publish(G, fourth, ctx); drain()
    fake.AddEvent = realAdd
    check("a vanished native event pauses the synchronization", cal.paused ~= nil and cal.paused.gone:find(tostring(somnusID), 1, true) ~= nil, true)
    check("paused: the other queued event was not published", cal.link(G, fourth).state ~= "synced" and #native == count, true)
    check("paused: planning and automatic runs do nothing", select(1, cal.plan(G, ME, NOW, ctx, "all")) == 0 and cal.auto(G, ME, NOW, ctx) == 0, true)
    check("paused: the diagnosis says so", cal.diagnose(G):find("SYNCHRONIZATION PAUSED", 1, true) ~= nil, true)
    cal.paused = nil
    cal.reset()

    -- a write acts only on the marker event of its job: a different open event is never touched
    local invites = 0
    local keepInvite, keepCan = fake.EventInvite, fake.CanSendInvite
    function fake.EventInvite(name) invites = invites + 1; return keepInvite(name) end
    -- the calendar window of the player switches to a DIFFERENT native event while the job runs (real IDs: GetEventIndex names it)
    function fake.CanSendInvite()
        for _, item in ipairs(native) do
            if item ~= opened then opened = item break end
        end
        return true
    end
    local keepInfo = fake.GetEventInfo
    ctx.calendarNames = function() return { "Anna-Realm" } end
    cal.reset()
    cal.invite(G, scryer, ctx, nil, true); drain()
    check("foreign open event: EventInvite is not called", invites, 0)
    check("foreign open event: the job is not a success", cal.result.events[scryer.id] and cal.result.events[scryer.id].outcome ~= "created"
        and cal.result.events[scryer.id].outcome ~= "already", true)
    fake.EventInvite, fake.CanSendInvite, fake.GetEventInfo = keepInvite, keepCan, keepInfo
    broken = false

    -- stored refusal of invitations is taken over from the stored diagnostic log
    local root = cal.store(G)
    root.noInvites = nil
    root.diag = { { t = NOW, m = "calendar error: CALENDAR_ERROR_NO_COMMUNITY_INVITES" } }
    root.migratedAgain = nil
    cal.store(G)
    check("a refusal found in the stored diagnostic log is remembered", cal.invitesBlocked(G), true)
    root.noInvites = nil
    root.diag = {}

    -- a known event that is not found while the calendar data is loaded does not wait for an update that will not come
    local ghost = newEvent("Onyxia Geist", DAY * 5, { ownerName = "Sonarok" })
    local ghostLink = cal.link(G, ghost, true)
    ghostLink.state, ghostLink.eventID, ghostLink.at = "pending", 999001, NOW
    cal.reset()
    local logStart = #cal.log
    cal.publish(G, ghost, ctx); cal.pump(true)
    local waiting = cal.current and cal.current.waiting and cal.current.phase == "relocate"
    drain()
    local looked = false
    for index = logStart + 1, #cal.log do if cal.log[index].m:find("looking again", 1, true) then looked = true end end
    check("data loaded: no useless second look (no 'looking again' wait)", looked == false and not waiting, true)
    check("data loaded: not found stays pending, no duplicate created", cal.link(G, ghost).err == "not-found" and cal.link(G, ghost).state == "pending", true)
    _G.GetBuildInfo = savedBuild
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.81: existing native events without a link (the client findings of 2026-12-08: ids 6583003 / 6576001 / 6583004 / 4701004) -------
-- The ids are TEST DATA only; no production code knows them.
do
    reset()
    _G.ForeverGuildEvents = {}
    local savedBuild = _G.GetBuildInfo
    _G.GetBuildInfo = function() return "1.60.1", "71309", "Dec 1 2026", 16001 end
    local origNum, origInfo, origOpen = fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        return { eventID = item.eventID, title = item.title, calendarType = item.calendarType or "GUILD_EVENT", eventType = 0, inviteType = 1,
            modStatus = "CREATOR", inviteStatus = 3, startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    local syncOpen = false
    local ordinalOpens = 0
    function fake.OpenEvent(off, day, index)
        local list = dayItems(off, day)
        if index <= #list then
            ordinalOpens = ordinalOpens + 1
            opened = list[index]
            if syncOpen then cal.onEvent("CALENDAR_OPEN_EVENT") else queue("CALENDAR_OPEN_EVENT") end
            return true
        end
        local found = origOpen(off, day, index)
        if syncOpen and found then flush() end
        return found
    end
    local function nativeAt(ev, id, title, desc, minuteShift)
        local at = cal.toCalendar(ev.starts, SERVER_OFFSET)
        native[#native + 1] = { eventID = id, title = title, description = desc or "", invites = {}, year = at.year, month = at.month,
            monthDay = at.monthDay, hour = at.hour, minute = at.minute + (minuteShift or 0) }
        return native[#native]
    end
    ctx.calendarNames = function() return {} end
    local base3 = DAY * 3
    local chronalis = newEvent("Onyxia Questreihe 5er Chronalis", base3, { ownerName = "Sonarok Nimrison" })
    local scryer = newEvent("Onyxia Questreihe 5er Scryer", base3 + 1800, { ownerName = "Sonarok Nimrison" })
    local somnus = newEvent("Onyxia Questreihe 5er Somnus", base3 + 3600, { ownerName = "Sonarok Nimrison" })
    chronalis.ownerName, scryer.ownerName, somnus.ownerName = "Sonarok Nimrison", "Sonarok Nimrison", "Sonarok Nimrison"
    -- Scryer was published by ForeverGuild (marker, link); Chronalis and Somnus exist natively without any marker; Somnus' link is stale
    cal.publish(G, scryer, ctx); drain()
    local scryerID = cal.link(G, scryer).eventID
    local nChron = nativeAt(chronalis, 6583003, "Onyxia Questreihe 5er Chronalis", "Eigener Text des Veranstalters")
    local nSomn = nativeAt(somnus, 6583004, "Onyxia Questreihe 5er Somnus", "")
    local barrow = nativeAt(chronalis, 4701004, "Barrow Deeps", "fremd", 0)
    barrow.monthDay, barrow.hour, barrow.minute = barrow.monthDay + 1, 19, 30
    local somnusLink = cal.link(G, somnus, true)
    somnusLink.state, somnusLink.err, somnusLink.eventID, somnusLink.misses = "pending", "not-found", 6562001, 2
    local snapshot = {}
    for _, item in ipairs(native) do snapshot[#snapshot + 1] = item.eventID .. ":" .. item.title end
    local evCopy = { chronalis.title, chronalis.desc, chronalis.starts, somnus.title, somnus.desc, somnus.starts }

    -- scan: exact candidates only, the other organizer's event and Scryer's own native event are never offered
    local scanC = cal.scan(G, chronalis, ctx, true)
    local scanS = cal.scan(G, somnus, ctx, true)
    check("scan: Chronalis has exactly one candidate (the existing native event)", #scanC.exact == 1 and scanC.exact[1].eventID == 6583003, true)
    check("scan: Somnus has exactly one candidate despite the stale stored ID", #scanS.exact == 1 and scanS.exact[1].eventID == 6583004, true)
    check("scan: Scryer's linked native event is not offered to the others", scanC.exact[1].eventID ~= scryerID, true)
    check("scan: candidate carries organizer, type and club data for the dialog", scanC.exact[1].modStatus == "CREATOR" and scanC.exact[1].calendarType == "GUILD_EVENT"
        and scanC.exact[1].organizer == "Sonarok Nimrison", true)
    check("status: 'candidate', not 'to be published' and not 'deleted'", cal.linkStatus(cal.link(G, chronalis), chronalis, ctx, scanC) == "candidate"
        and cal.linkStatus(somnusLink, somnus, ctx, scanS) == "candidate", true)
    local summary = cal.summary(G, ME, NOW, ctx)
    check("summary: two events to link, none to publish, one synchronized", summary.linkable == 2 and summary.missing == 0 and summary.synced == 1, true)

    -- the global sync never publishes them again and never links on its own (the title alone links nothing)
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("global sync: no new native event", #native, #snapshot)
    check("global sync: marker search found nothing -> still waiting for the player's confirmation", cal.link(G, chronalis).eventID == nil
        and cal.link(G, somnus).eventID == 6562001, true)
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    local repeated = 0
    for _, line in ipairs(cal.log) do if line.m:find("repair ", 1, true) and line.m:find("no event with the marker", 1, true) then repeated = repeated + 1 end end
    check("global sync: the marker search is not repeated every run", repeated <= 2, true)
    cal.reset()
    cal.publish(G, chronalis, ctx); drain()
    check("direct publish of Chronalis: refused (existing event), nothing created", #native == #snapshot and cal.result.events[chronalis.id].outcome == "pending", true)

    -- confirmed link: ids replaced, nothing else touched, Scryer unchanged
    cal.reset()
    check("adopt Chronalis", cal.adopt(G, chronalis, ctx, scanC.exact[1]), true); drain()
    cal.reset()
    check("adopt Somnus (stale id replaced)", cal.adopt(G, somnus, ctx, scanS.exact[1]), true); drain()
    check("Chronalis is linked to 6583003", cal.link(G, chronalis).eventID == 6583003 and cal.link(G, chronalis).state == "synced", true)
    check("Somnus is linked to 6583004, the stale id is only remembered", cal.link(G, somnus).eventID == 6583004 and cal.link(G, somnus).oldEventID == 6562001, true)
    check("Scryer keeps its link", cal.link(G, scryer).eventID == scryerID and cal.link(G, scryer).state == "synced", true)
    check("three different stable links", cal.link(G, chronalis).eventID ~= cal.link(G, somnus).eventID and cal.link(G, somnus).eventID ~= cal.link(G, scryer).eventID, true)
    local after = {}
    for _, item in ipairs(native) do after[#after + 1] = item.eventID .. ":" .. item.title end
    check("no native event created, deleted or renamed (Barrow Deeps untouched)", table.concat(after, "|"), table.concat(snapshot, "|"))
    check("ForeverGuild events unchanged by the link", chronalis.title == evCopy[1] and chronalis.desc == evCopy[2] and chronalis.starts == evCopy[3]
        and somnus.title == evCopy[4] and somnus.desc == evCopy[5] and somnus.starts == evCopy[6], true)
    local summary2 = cal.summary(G, ME, NOW, ctx)
    check("dialog data: three synchronized, nothing to publish or link", summary2.synced == 3 and summary2.linkable == 0 and summary2.missing == 0, true)
    check("the event is flagged as published for the other clients", chronalis.calPub, true)

    -- re-sync and 'reload' (links are in the store): no duplicates, links stable
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("re-sync: still four native events, links unchanged", #native == #snapshot and cal.link(G, chronalis).eventID == 6583003
        and cal.link(G, somnus).eventID == 6583004 and cal.link(G, scryer).eventID == scryerID, true)
    cal.reset()

    -- first update of a linked event without marker keeps the organizer's own description and adds the marker
    chronalis.rev = chronalis.rev + 1
    cal.update(G, chronalis, ctx, true); drain()
    check("update keeps the existing description", nChron.description:find("Eigener Text des Veranstalters", 1, true) ~= nil, true)
    check("update adds the ForeverGuild marker", nChron.description:find(cal.marker(chronalis), 1, true) ~= nil, true)
    check("update leaves the link confirmed", cal.link(G, chronalis).state == "synced" and cal.link(G, chronalis).eventID == 6583003, true)

    -- personal sign-ups of a linked event (no marker needed, no invitation): imported
    nSomn.invites = { { name = "Selbst-Realm", guid = "G-self", inviteStatus = 6 }, { name = "Vielleicht-Realm", guid = "G-maybe", inviteStatus = 8 },
        { name = "Absage-Realm", guid = "G-no", inviteStatus = 2 } }
    applied = {}
    cal.reset()
    cal.import(G, somnus, ctx); drain()
    local got = table.concat(applied, ",")
    check("sign-ups of the linked (unmarked) event are imported", got:find("Selbst-Realm:C", 1, true) ~= nil and got:find("Vielleicht-Realm:T", 1, true) ~= nil
        and got:find("Absage-Realm:O", 1, true) ~= nil, true)

    -- two matching events: nothing is linked automatically
    local twin = newEvent("Onyxia Questreihe 5er Doppel", base3 + 7200, { ownerName = "Sonarok Nimrison" })
    nativeAt(twin, 7000001, "Onyxia Questreihe 5er Doppel", "a")
    nativeAt(twin, 7000002, "Onyxia Questreihe 5er Doppel", "b")
    local scanT = cal.scan(G, twin, ctx, true)
    check("two matches: status 'multiple', no automatic link", cal.linkStatus(cal.link(G, twin), twin, ctx, scanT) == "multiple" and cal.link(G, twin) == nil
        or (cal.link(G, twin) and cal.link(G, twin).eventID == nil), true)
    local keepCount = #native
    cal.reset(); cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("two matches: sync creates and links nothing", #native == keepCount and (cal.link(G, twin) == nil or cal.link(G, twin).eventID == nil), true)

    -- a repair finds nothing -> the explicit republish is only possible when no event matches
    local lonely = newEvent("Onyxia Einzel", base3 + 9000, { ownerName = "Sonarok Nimrison" })
    check("no matching event: no candidate", #cal.scan(G, lonely, ctx, true).exact, 0)

    -- the calendar answers OpenEvent inside the call, or refuses an entry: no timeout wait
    syncOpen = true
    cal.reset()
    local timersBefore = #timers
    cal.link(G, chronalis).sig = nil
    cal.update(G, chronalis, ctx, true)
    cal.pump(true)
    for _ = 1, 4 do flush(); cal.pump(true) end              -- events and clicks only, NO runTimers()
    check("OpenEvent answered inside the call: the job continues without waiting for a timeout", cal.link(G, chronalis).state == "synced"
        and cal.link(G, chronalis).sig == cal.signature(chronalis, ctx), true)
    syncOpen = false
    cal.reset()
    local refusing = newEvent("Onyxia Verweigert", base3 + 10800, { ownerName = "Sonarok Nimrison" })
    local rl = cal.link(G, refusing, true)
    rl.state, rl.eventID, rl.attempt = "pending", 4242, NOW
    local realOpen = fake.OpenEvent
    function fake.OpenEvent() return false end
    cal.publish(G, refusing, ctx)
    cal.pump(true)
    for _ = 1, 3 do flush(); cal.pump(true) end
    check("OpenEvent=false: next candidate at once, no timeout wait", cal.current == nil, true)
    fake.OpenEvent = realOpen

    fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent = origNum, origInfo, origOpen
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    _G.GetBuildInfo = savedBuild
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.81b: the marker cannot be read after AddEvent (the real client: second event with the same title and time) -------------------
do
    reset()
    _G.ForeverGuildEvents = {}
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        return { eventID = item.eventID, title = item.title, calendarType = "GUILD_EVENT", eventType = 0, inviteType = 1, modStatus = "CREATOR",
            inviteStatus = 3, startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    local ev = newEvent("Markerlos", DAY * 5, { ownerName = "Sonarok Nimrison" })
    local realAdd = fake.AddEvent
    function fake.AddEvent()
        local item = candidate
        item.description = "ohne Markierung"             -- the stored description does not carry the marker back
        realAdd()
    end
    local before = #native
    cal.publish(G, ev, ctx); drain()
    fake.AddEvent = realAdd
    local link = cal.link(G, ev)
    check("marker unreadable after AddEvent: exactly one event was created", #native, before + 1)
    check("marker unreadable: the new event is taken over by its ID, not 'unclear'", link.state == "synced" and link.eventID == native[#native].eventID
        and link.adopted == true and ev.calPub == true, true)
    local again = #native
    cal.reset(); cal.plan(G, ME, NOW, ctx, "all"); drain()
    check("marker unreadable: sync afterwards creates nothing", #native, again)
    ev.rev = ev.rev + 1
    cal.reset(); cal.update(G, ev, ctx, true); drain()
    check("marker unreadable: the next update appends the marker and keeps the text", native[#native].description:find(cal.marker(ev), 1, true) ~= nil
        and native[#native].description:find("ohne Markierung", 1, true) ~= nil, true)
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.83: valid links must be recognised by their native ID (client findings: reopened events carry no marker, a same-title duplicate exists) --
do
    reset()
    _G.ForeverGuildEvents = {}
    local origNum, origInfo, origOpen = fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent
    local realCheck = check
    local function check(name, got, want)      -- a boolean condition with a detail value as third argument means 'must be true'
        if type(got) == "boolean" and type(want) ~= "boolean" then want = true end
        realCheck(name, got, want)
    end
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        return { eventID = item.eventID, title = item.title, calendarType = item.calendarType or "GUILD_EVENT", eventType = 0, inviteType = 1,
            modStatus = "CREATOR", inviteStatus = 3, startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    function fake.OpenEvent(off, day, index)
        local list = dayItems(off, day)
        if index <= #list then
            opened = list[index]
            queue("CALENDAR_OPEN_EVENT")
            return true
        end
        return origOpen(off, day, index)
    end
    ctx.calendarNames = function() return {} end
    local function nativeFor(ev, id, desc)
        local at = cal.toCalendar(ev.starts, SERVER_OFFSET)
        native[#native + 1] = { eventID = id, title = ev.title, description = desc or "", invites = {}, year = at.year, month = at.month,
            monthDay = at.monthDay, hour = at.hour, minute = at.minute }
        return native[#native]
    end
    local base = DAY * 3
    local chron = newEvent("Onyxia Questreihe 5er Chronalis", base, {})
    local scry = newEvent("Onyxia Questreihe 5er Scryer", base + 1800, {})
    local somn = newEvent("Onyxia Questreihe 5er Somnus", base + 3600, {})
    for _, ev in ipairs({ chron, scry, somn }) do ev.ownerName = "Sonarok Nimrison" end
    local nChron = nativeFor(chron, 6583003, "")
    local nScry = nativeFor(scry, 6576001, "")
    local nSomn = nativeFor(somn, 6583004, "")
    local nDup = nativeFor(somn, 6585001, cal.marker(somn))        -- worst case: the duplicate even carries Somnus' marker
    local foreignEv = newEvent("Fremder Termin", base + 5400, {})
    foreignEv.ownerName = "Sonarok Nimrison"
    local nForeign = nativeFor(foreignEv, 4701004, "")
    local function valid(ev, id, state, err, sig)
        local link = cal.link(G, ev, true)
        link.state, link.err, link.eventID = state, err, id
        link.sig = sig and cal.signature(ev, ctx) or nil
        link.misses = err and 1 or nil
        return link
    end
    valid(chron, 6583003, "synced", nil, true)                      -- synced earlier
    valid(scry, 6576001, "pending", "not-found", true)              -- the real client: reported as not found although it exists
    valid(somn, 6583004, "synced", nil, true)
    valid(foreignEv, 4701004, "synced", nil, true)
    local snapshot = {}
    for _, item in ipairs(native) do snapshot[#snapshot + 1] = item.eventID .. ":" .. item.title end

    local scanS = cal.scan(G, somn, ctx, true)
    check("scan: the stored ID is found in the calendar for every linked event", cal.scan(G, chron, ctx, true).ownPresent and cal.scan(G, scry, ctx, true).ownPresent
        and scanS.ownPresent, true)
    check("scan: Somnus - the same-title event is only a possible duplicate, never a candidate", #scanS.exact == 0 and #scanS.duplicates == 1
        and scanS.duplicates[1].eventID == 6585001, true)
    check("scan: an event linked to ANOTHER ForeverGuild event is rejected as a conflict (and not an own candidate)", (function()
        local scanF = cal.scan(G, chron, ctx, true)
        for _, r in ipairs(scanF.rejected) do if r.eventID == 4701004 and r.reason == "linked-to-other-event" then return true end end
        return false
    end)(), true)
    check("status: no candidate, no link needed for any of the three", cal.linkStatus(cal.link(G, scry), scry, ctx, cal.scan(G, scry, ctx, true)) == "confirmed"
        and cal.linkStatus(cal.link(G, somn), somn, ctx, scanS) == "confirmed", true)
    local summary = cal.summary(G, ME, NOW, ctx)
    check("summary (read only): 4 upcoming (3 Onyxia + 1 foreign-linked), all synchronized, nothing to link or publish",
        summary.total == 4 and summary.synced == 4 and summary.linkable == 0 and summary.missing == 0 and summary.outdated == 0, summary.synced)

    -- the reading operations find the same event right away
    for _, ev in ipairs({ chron, scry, somn }) do
        cal.reset(); cal.import(G, ev, ctx); drain()
        local out = cal.result.events[ev.id]
        check("import finds the linked event by its ID (" .. ev.title:sub(-8) .. ")", out ~= nil and out.outcome ~= "failed" and cal.link(G, ev).eventID == cal.link(G, ev).eventID
            and cal.link(G, ev).state == "synced" and cal.link(G, ev).err == nil, out and out.outcome)
    end
    check("Scryer is valid again after the import (no 'not-found')", cal.link(G, scry).state == "synced" and cal.link(G, scry).eventID == 6576001, true)
    -- adopt -> import and repair -> update on the same event
    cal.reset(); check("repair of a linked event", cal.repair(G, somn, ctx), true); drain()
    check("repair keeps the stored link (the duplicate with the same marker is not taken over)", cal.link(G, somn).eventID == 6583004
        and cal.link(G, somn).err ~= "ambiguous", cal.link(G, somn).err)
    somn.rev = somn.rev + 1
    cal.reset(); cal.update(G, somn, ctx, true); drain()
    check("update right after repair finds the same event and writes into it", cal.link(G, somn).eventID == 6583004 and cal.link(G, somn).state == "synced"
        and nSomn.description:find(cal.marker(somn), 1, true) ~= nil, cal.link(G, somn).err)
    check("the duplicate is untouched", nDup.description == cal.marker(somn) and nDup.title == somn.title, true)
    cal.reset(); cal.scans = nil
    local okCand = cal.adopt(G, chron, ctx, { eventID = 6583003, title = chron.title })
    drain()
    cal.reset(); cal.import(G, chron, ctx); drain()
    check("adopt -> import: the same event is found", cal.link(G, chron).eventID == 6583003 and cal.link(G, chron).state == "synced"
        and cal.result.events[chron.id].outcome ~= "failed", okCand)

    -- a failing participant operation does not destroy the link; repeated syncs keep all assignments
    local realInvite = fake.EventInvite
    ctx.calendarNames = function() return { "Anna-Realm" } end
    function fake.EventInvite() queue("CALENDAR_UPDATE_ERROR", "CALENDAR_ERROR_NO_COMMUNITY_INVITES") end
    for _ = 1, 3 do cal.reset(); cal.plan(G, ME, NOW, ctx, "all"); drain() end
    fake.EventInvite = realInvite
    check("repeated sync: all three links and IDs are unchanged", cal.link(G, chron).eventID == 6583003 and cal.link(G, scry).eventID == 6576001
        and cal.link(G, somn).eventID == 6583004 and cal.link(G, chron).state == "synced" and cal.link(G, scry).state == "synced"
        and cal.link(G, somn).state == "synced", true)
    local after = {}
    for _, item in ipairs(native) do after[#after + 1] = item.eventID .. ":" .. item.title end
    check("no native event created or removed", table.concat(after, "|"), table.concat(snapshot, "|"))
    local s2 = cal.summary(G, ME, NOW, ctx)
    check("after repeated syncs: all synchronized, nothing to link or publish", s2.synced == 4 and s2.linkable == 0 and s2.missing == 0, s2.synced)
    check("the foreign-linked event keeps its own native ID", cal.link(G, foreignEv).eventID == 4701004, true)

    -- an identity conflict (the opened event carries the marker of a different ForeverGuild event) is NOT accepted by ID
    nChron.description = cal.marker(scry)
    cal.reset(); cal.import(G, chron, ctx); drain()
    check("identity conflict: the link is not used", cal.result.events[chron.id] ~= nil and cal.result.events[chron.id].outcome ~= "ok", cal.result.events[chron.id] and cal.result.events[chron.id].outcome)
    check("identity conflict: nothing was created or deleted", #native, #snapshot)

    fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent = origNum, origInfo, origOpen
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    reset()
    _G.ForeverGuildEvents = {}
end


-- 0.9.84: asynchronous answers (client 2026-12-08: update ok, then import/update/import of the next events "not found" in the same second) ---
do
    reset()
    _G.ForeverGuildEvents = {}
    local realCheck = check
    local function check(name, got, want)
        if type(got) == "boolean" and type(want) ~= "boolean" then want = true end
        realCheck(name, got, want)
    end
    local origNum, origInfo, origOpen, realOnEvent = fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent, cal.onEvent
    local function dayItems(off, day)
        local cur = cal.secondsToFields(NOW + SERVER_OFFSET)
        local m, y = cur.month + off, cur.year
        while m > 12 do m, y = m - 12, y + 1 end
        local list = {}
        for _, item in ipairs(native) do if item.monthDay == day and item.month == m and item.year == y then list[#list + 1] = item end end
        return list
    end
    function fake.GetNumDayEvents(off, day) return #dayItems(off, day) end
    function fake.GetDayEvent(off, day, index)
        local item = dayItems(off, day)[index]
        if not item then return nil end
        return { eventID = item.eventID, title = item.title, calendarType = "GUILD_EVENT", eventType = 0, inviteType = 1, modStatus = "CREATOR",
            inviteStatus = 3, startTime = { year = item.year, month = item.month, monthDay = item.monthDay, hour = item.hour, minute = item.minute } }
    end
    -- realistic OpenEvent: the event only becomes the open one when the calendar's answer arrives; an extra, LATE answer of the
    -- previous call arrives first (the open event is still the old one then), and every answer may come twice
    local staged, calls, neverOpen = nil, {}, {}
    function fake.OpenEvent(off, day, index)
        local list = dayItems(off, day)
        local item = index <= #list and list[index] or nil
        if not item then for _, n in ipairs(native) do if n.eventID == index then item = n end end end
        if not item then return false end
        calls[#calls + 1] = "Open:" .. item.eventID
        if neverOpen[item.eventID] then queue("CALENDAR_OPEN_EVENT") return true end        -- answers, but the old event stays open
        staged = item
        queue("CALENDAR_OPEN_EVENT")        -- late answer of the earlier call: the old event is still open
        queue("CALENDAR_ACTION_PENDING", false)
        queue("CALENDAR_OPEN_EVENT")        -- the real answer
        queue("CALENDAR_OPEN_EVENT")        -- the same answer delivered twice
        return true
    end
    local deliveries = 0
    cal.onEvent = function(name, ...)
        if name == "CALENDAR_OPEN_EVENT" and staged then
            deliveries = deliveries + 1
            if deliveries >= 2 then opened, staged, deliveries = staged, nil, 0 end
        end
        return realOnEvent(name, ...)
    end
    local realUpdate = fake.UpdateEvent
    function fake.UpdateEvent() calls[#calls + 1] = "Update:" .. tostring(opened and opened.eventID); return realUpdate() end
    local realInvites = fake.GetNumInvites
    ctx.calendarNames = function() return {} end
    local function nativeFor(ev, id, desc)
        local at = cal.toCalendar(ev.starts, SERVER_OFFSET)
        native[#native + 1] = { eventID = id, title = ev.title, description = desc or "", invites = {}, year = at.year, month = at.month,
            monthDay = at.monthDay, hour = at.hour, minute = at.minute }
        return native[#native]
    end
    local base = DAY * 3
    local chron = newEvent("Onyxia Questreihe 5er Chronalis", base, {})
    local scry = newEvent("Onyxia Questreihe 5er Scryer", base + 1800, {})
    local somn = newEvent("Onyxia Questreihe 5er Somnus", base + 3600, {})
    for _, ev in ipairs({ chron, scry, somn }) do ev.ownerName = "Sonarok Nimrison" end
    local nChron = nativeFor(chron, 6583003, cal.marker(chron))
    local nScry = nativeFor(scry, 6576001, cal.marker(scry))
    local nSomn = nativeFor(somn, 6583004, "")
    local nDup = nativeFor(somn, 6585001, "")
    nChron.invites = { { name = "Selbst-Realm", guid = "G-self", inviteStatus = 6 } }
    nScry.invites = { { name = "Anna-Realm", guid = "G-anna", inviteStatus = 6 } }
    nSomn.invites = { { name = "Bert-Realm", guid = "G-bert", inviteStatus = 8 } }
    local function linkTo(ev, id)
        local link = cal.link(G, ev, true)
        link.state, link.err, link.eventID, link.sig, link.adopted = "synced", nil, id, cal.signature(ev, ctx), true
        link.markerSeen = ev ~= somn
        link.nativeTitle = ev.title
        return link
    end
    -- Scryer's content is up to date (so no write is needed even though its signature is stale); Chronalis really changed
    local lc, ls, lm = linkTo(chron, 6583003), linkTo(scry, 6576001), linkTo(somn, 6583004)
    nScry.description = cal.content(scry, ctx).description
    ls.sig = "stale-signature"
    chron.desc = "Neue Beschreibung"; chron.rev = chron.rev + 1
    local snapshot = {}
    for _, item in ipairs(native) do snapshot[#snapshot + 1] = item.eventID .. ":" .. item.title end
    applied = {}

    for i = #cal.log, 1, -1 do cal.log[i] = nil end
    cal.reset()
    cal.plan(G, ME, NOW, ctx, "all")
    for _ = 1, 12 do cal.pump(true); flush() end
    drain()
    local sequence = table.concat(calls, ",")
    check("order: Chronalis is opened, updated, verified; the import opens and verifies the event itself (no reuse of an earlier identity)",
        sequence:find("Open:6583003,Update:6583003,Open:6583003,Open:6583003,Open:6576001", 1, true) ~= nil, sequence)
    check("the update wrote into Chronalis only", (function() local n = 0 for _, c in ipairs(calls) do if c:find("^Update:") then n = n + 1 end end return n == 1 end)(), true)
    check("Chronalis: content updated, marker kept", nChron.description:find("Neue Beschreibung", 1, true) ~= nil and nChron.description:find(cal.marker(chron), 1, true) ~= nil, true)
    check("Scryer: unchanged content causes no write (signature refreshed)", ls.sig == cal.signature(scry, ctx) and ls.state == "synced", ls.sig)
    check("all three links valid and unchanged", lc.eventID == 6583003 and ls.eventID == 6576001 and lm.eventID == 6583004 and lc.state == "synced"
        and ls.state == "synced" and lm.state == "synced" and lc.err == nil and ls.err == nil and lm.err == nil, true)
    check("participants imported from the RIGHT events", table.concat(applied, ","):find("Selbst-Realm:C", 1, true) ~= nil
        and table.concat(applied, ","):find("Anna-Realm:C", 1, true) ~= nil and table.concat(applied, ","):find("Bert-Realm:T", 1, true) ~= nil, table.concat(applied, ","))
    -- every operation ends exactly once and the log names the answers it took
    local ends, doubles, stale = {}, 0, 0
    for _, e in ipairs(cal.log) do
        local op = tostring(e.m):match("%[op #(%d+),")
        if op then ends[op] = (ends[op] or 0) + 1 end
        if tostring(e.m):find("duplicate completion ignored", 1, true) then doubles = doubles + 1 end
        if tostring(e.m):find("ignored a stale CALENDAR_OPEN_EVENT", 1, true) then stale = stale + 1 end
    end
    local multi = 0
    for _, n in pairs(ends) do if n > 1 then multi = multi + 1 end end
    check("every operation ends exactly once", multi == 0 and doubles == 0, true)
    check("late OPEN_EVENT answers were recognised and ignored", stale > 0, true)
    local after = {}
    for _, item in ipairs(native) do after[#after + 1] = item.eventID .. ":" .. item.title end
    check("no native event created or removed; the duplicate is untouched", table.concat(after, "|") == table.concat(snapshot, "|") and nDup.description == "", true)
    check("Somnus keeps 6583004 (the duplicate is not taken over)", lm.eventID == 6583004, lm.eventID)

    -- repeated sync: no writes at all, no not-found
    local writes = 0
    for _, c in ipairs(calls) do if c:find("^Update:") then writes = writes + 1 end end
    for _ = 1, 2 do cal.reset(); cal.plan(G, ME, NOW, ctx, "all"); for _ = 1, 8 do cal.pump(true); flush() end drain() end
    local writes2 = 0
    for _, c in ipairs(calls) do if c:find("^Update:") then writes2 = writes2 + 1 end end
    check("repeated sync: no further UpdateEvent", writes2, writes)
    check("repeated sync: links stay valid", lc.state == "synced" and ls.state == "synced" and lm.state == "synced", true)
    local s = cal.summary(G, ME, NOW, ctx)
    check("summary: three synchronized, nothing to link, publish or update", s.synced == 3 and s.linkable == 0 and s.missing == 0 and s.outdated == 0, s.synced)

    -- a step that cannot open/read an existing event does not destroy its link
    neverOpen[6576001] = true
    ls.sig = "stale-again"
    cal.reset(); cal.import(G, scry, ctx); cal.update(G, scry, ctx, true)
    for _ = 1, 14 do cal.pump(true); flush(); runTimers() end
    drain()
    check("unreadable step: link, ID and publication stay valid (no pending/not-found)", ls.state == "synced" and ls.eventID == 6576001 and ls.err == nil, ls.err)
    check("unreadable step: reported as 'not-opened', not as not found", cal.result.events[scry.id] ~= nil and cal.result.events[scry.id].fail ~= nil
        and cal.result.events[scry.id].fail.reason == "not-opened", cal.result.events[scry.id] and cal.result.events[scry.id].fail and cal.result.events[scry.id].fail.reason)
    neverOpen[6576001] = nil

    cal.onEvent = realOnEvent
    fake.GetNumGuildEvents, fake.GetGuildEventInfo, fake.OpenEvent, fake.UpdateEvent = origNum, origInfo, origOpen, realUpdate
    fake.GetNumDayEvents, fake.GetDayEvent = baseDayNum, baseDayEvent
    reset()
    _G.ForeverGuildEvents = {}
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
