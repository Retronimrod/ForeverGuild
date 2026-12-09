-- Tests of the import of native guild events (Blizzard calendar -> ForeverGuild), 0.9.88.
-- AUTHOR NOTE: written by the ForeverGuild developer (Claude). The calendar emulation below has the semantics that matter here:
--   * the native event ID is not the day index, and the index changes when other events of that day appear or vanish
--   * the invite list of an opened event arrives later than the open answer (async), and may be incomplete
--   * every write function of the calendar is recorded: an import must never call one of them
-- It proves the logic of ForeverGuild, NOT the behaviour of the WoW Forever client. Facts about the client come from the
-- Blizzard_Calendar source of build 71309 (see CALENDAR-TECHNICAL-AUDIT.md); everything else is marked as hypothesis.
-- Usage: lua tools/test_calendar_native.lua   (from the repository root)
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

-- 1. Identity of imported events --------------------------------------------------------------------------------------------------
reset()
check("token of a native ID is valid for the packet format", E.nativeToken(6591005), "0-6591005")
check("token refuses text that is not a number", E.nativeToken("abc"), nil)
check("token of a huge ID stays below 24 characters", #E.nativeToken(123456789012345678) <= 24, true)

-- 2. A native guild event of a player without ForeverGuild is imported ---------------------------------------------------------------
reset()
do
    nat(6591005, "Karazhan Nacht", 3, 19, { invites = { { "Anna", 6 }, { "Bert", 8 }, { "Cleo", 2 }, { "Dora", 5 }, { "Emil", 7 }, { "Fritz", 0 } } })
    importAll()
    local ev = eventFor(6591005)
    check("imported: the ForeverGuild event exists", ev ~= nil, true)
    check("imported: exactly one event", eventCount(), 1)
    check("imported: id is creator GUID / 0-<native ID>", E.id(ev.owner, ev.token), "Player-1-ORGA/0-6591005")
    check("imported: title", ev.title, "Karazhan Nacht")
    check("imported: description", ev.desc, "Treffpunkt Eingang")
    check("imported: start time equals the calendar date and time", ev.starts, (function()
        local t = cal.toCalendar(NOW + 3 * DAY, SERVER_OFFSET)
        return cal.fromCalendar({ year = t.year, month = t.month, monthDay = t.monthDay, hour = 19, minute = 30 }, SERVER_OFFSET)
    end)())
    check("imported: dungeon type becomes the dungeon category", ev.cat, "dungeon")
    check("imported: open group model (no invented roles or slots)", ev.model == "open" and ev.slots == nil, true)
    check("imported: organizer name kept for display", ev.ownerName, "Orga-Realm")
    check("imported: marked as native", ev.native and ev.native.id, 6591005)
    local roster = E.roster(ev)
    local status = {}
    for _, entry in ipairs(roster.entries) do status[entry.name:gsub("Player%-1%-", "")] = entry.status end
    check("status: signed up -> confirmed", status.Anna, "confirmed")
    check("status: tentative -> tentative", status.Bert, "tentative")
    check("status: declined -> out", status.Cleo, "out")
    check("status: standby (bench) -> waitlist", status.Dora, "waitlist")
    check("status: not signed up -> no entry", status.Emil, nil)
    check("status: only invited -> no entry", status.Fritz, nil)
    check("the organizer is not listed as a participant of the roster", status["ORGA"], nil)
    check("nothing was written to the calendar", writes(), 0)
    check("nothing was sent to the guild", sent, 0)
    check("the opened event was closed again", count("CloseEvent") >= 1 and opened == nil, true)
    local link = cal.link(G, ev)
    check("link: stored native ID", link.eventID, 6591005)
    check("link: counts as synced (the icon is not 'pending')", (cal.state(G, ev, ME, NOW, ctx)), "synced")
    check("result counts the import", cal.progress().imported, 1)
end

-- 3. Repeating the synchronization creates nothing new and opens nothing --------------------------------------------------------------
do
    local opens = count("OpenEvent")
    importAll()
    check("repeat: still one event", eventCount(), 1)
    check("repeat: no further OpenEvent for a decided event", count("OpenEvent"), opens)
    nat(6591006, "Neu danach", 4, 19, {})
    check("repeat: throttle - an automatic run within NATIVE_EVERY does not even look", cal.discoverNative(G, NOW + 10, ctx, false), 0)
    check("repeat: after NATIVE_EVERY the new event is found", cal.discoverNative(G, NOW + cal.NATIVE_EVERY + 10, ctx, false), 1)
    drain()
    check("repeat: and imported exactly once", eventCount(), 2)
end

-- 4. Two clients build the same event --------------------------------------------------------------------------------------------------
do
    local first = E.id(eventFor(6591005).owner, eventFor(6591005).token)
    _G.ForeverGuildEvents = {}                    -- a second client: its own, empty store
    cal.scans = nil
    importAll()
    check("second client: same ID", E.id(eventFor(6591005).owner, eventFor(6591005).token), first)
    importAll()
    check("second client: no duplicate after a repeat", eventCount(), 2)
end

-- 5. Filter: only future guild SIGN-UP events of this guild -------------------------------------------------------------------------------
reset()
do
    nat(1, "Gildenankuendigung", 2, 18, { calendarType = "GUILD_ANNOUNCEMENT" })
    nat(2, "Community Treffen", 2, 18, { calendarType = "COMMUNITY_EVENT" })
    nat(3, "Persoenlich", 2, 18, { calendarType = "PLAYER" })
    nat(4, "Feiertag", 2, 18, { calendarType = "HOLIDAY" })
    nat(5, "Zu weit weg", 80, 18)
    nat(6, "Gestern", -1, 18)
    nat(7, "Echt", 4, 18)
    importAll()
    check("filter: only the future guild sign-up event is imported", eventCount(), 1)
    check("filter: it is the right one", eventFor(7) ~= nil, true)
    local opens = count("OpenEvent")
    check("filter: nothing else was even opened", opens, 1)
end

-- 6. A published ForeverGuild event is never imported a second time ---------------------------------------------------------------------
reset()
do
    local own = assert(E.create(G, ORGANIZER.guid, { cat = "dungeon", mode = "plan", title = "FG Event", starts = NOW + 2 * DAY, duration = 120, model = "dungeon",
        slots = { T = 1, H = 1, D = 3 }, ownerRole = "D" }, NOW))
    own.id, own.kind = E.id(own.owner, own.token), "event"
    local item = nat(900, "FG Event", 2, 19, {})
    item.description = "Ablauf\n" .. cal.marker(own)
    importAll()
    check("marker: the native copy of a ForeverGuild event creates no second event", eventCount(), 1)
    local map = cal.nativeMap(G)["900"]
    check("marker: remembered as mirror", map and map.kind, "mirror")
    local opens = count("OpenEvent")
    importAll()
    check("marker: not opened again", count("OpenEvent"), opens)
end

-- 7. A look-alike (same title and start, no marker) is reported, never imported -----------------------------------------------------------
reset()
do
    local t = cal.toCalendar(NOW + 2 * DAY, SERVER_OFFSET)
    local starts = cal.fromCalendar({ year = t.year, month = t.month, monthDay = t.monthDay, hour = 19, minute = 30 }, SERVER_OFFSET)
    local own = assert(E.create(G, ME, { cat = "dungeon", mode = "plan", title = "Gleicher Titel", starts = starts, duration = 120, model = "dungeon",
        slots = { T = 1, H = 1, D = 3 }, ownerRole = "D" }, NOW))
    nat(901, "Gleicher Titel", 2, 19, {})
    importAll()
    check("look-alike: no import", eventCount(), 1)
    check("look-alike: counted as possible duplicate", cal.result.suspected, 1)
    check("look-alike: the existing event is untouched", own.rev, 1)
    check("look-alike: nothing was opened", count("OpenEvent"), 0)
end

-- 8. Asynchronous invite list and missing creator -------------------------------------------------------------------------------------------
reset()
do
    fake.listLater = true
    nat(910, "Spaete Liste", 2, 20, { invites = { { "Anna", 6 } } })
    importAll()
    check("async list: imported after the list arrived", eventFor(910) ~= nil, true)
    check("async list: sign-up read", #applied, 1)
end
reset()
do
    local item = nat(911, "Ohne Ersteller", 2, 20, { invites = { { "Anna", 6 } } })
    table.remove(item.invites, 1)                                   -- the creator is not in the (incomplete) list
    importAll()
    check("no creator: nothing is created from a guessed organizer", eventCount(), 0)
    check("no creator: marked for a later retry", cal.nativeMap(G)["911"].kind, "retry")
    check("no creator: one try recorded", cal.nativeMap(G)["911"].tries, 1)
    check("no creator: still no write", writes(), 0)
    cal.nativeMap(G)["911"].at = NOW - 10000
    table.insert(item.invites, 1, { name = ORGANIZER.name, guid = ORGANIZER.guid, modStatus = "CREATOR", inviteStatus = 3 })
    importAll()
    check("no creator: imported at the next run when the list is complete", eventFor(911) ~= nil, true)
end

-- 8b. The creator cannot be assigned to a guild member: no event is created from a guessed owner ------------------------------------------------------
reset()
do
    local item = nat(912, "Unbekannter Ersteller", 2, 20, {})
    item.invites[1].guid = nil
    local old = ctx.calendarMember
    ctx.calendarMember = function() return nil end
    importAll()
    ctx.calendarMember = old
    check("unknown creator: nothing is created", eventCount(), 0)
    check("unknown creator: retried later, not decided", cal.nativeMap(G)["912"].kind, "retry")
end

-- 9. Changes in the calendar follow; ForeverGuild decisions survive; an incomplete list removes nobody -----------------------------------------
reset()
do
    local item = nat(920, "Alt", 3, 19, { invites = { { "Anna", 6 }, { "Bert", 6 } } })
    importAll()
    local ev = eventFor(920)
    local rev = ev.rev
    -- the organizer of ForeverGuild puts Bert on the bench by hand; the calendar still says "signed up" (unchanged)
    E.decide(ev, "Player-1-Bert", "W", nil, NOW)
    item.title, item.description, item.hour = "Neu", "Neuer Treffpunkt", 21
    item.invites[2].inviteStatus = 2                                     -- Anna declines in the calendar
    table.remove(item.invites, 3)                                        -- Bert missing from the list (incomplete answer)
    cal.link(G, ev).importAt, cal.link(G, ev).readAt = 0, 0
    check("refresh: queued for an imported event", cal.import(G, ev, ctx, "test"), true)
    drain()
    check("refresh: title follows the calendar", ev.title, "Neu")
    check("refresh: description follows the calendar", ev.desc, "Neuer Treffpunkt")
    check("refresh: identity unchanged by the change", E.id(ev.owner, ev.token), "Player-1-ORGA/0-920")
    check("refresh: revision increased", ev.rev > rev, true)
    check("refresh: a decline in the calendar is taken over", E.roster(ev).entries[1].status ~= nil, true)
    local status = {}
    for _, entry in ipairs(E.roster(ev).entries) do status[entry.name] = entry.status end
    check("refresh: Anna is out", status["Player-1-Anna"], "out")
    check("refresh: the manual bench decision for Bert is kept (not overwritten by the unchanged calendar, not removed by the incomplete list)",
        status["Player-1-Bert"], "waitlist")
    check("refresh: still one event", eventCount(), 1)
    check("refresh: no write", writes(), 0)
end

-- 10. An event of native origin is never written back ------------------------------------------------------------------------------------
reset()
do
    nat(930, "Nur lesen", 3, 19, {})
    importAll()
    local ev = eventFor(930)
    ev.id, ev.kind = E.id(ev.owner, ev.token), "event"
    cal.phaseSetting = function() return "D" end
    local ok, why = cal.publish(G, ev, ctx)
    check("native origin: publishing is refused", ok == false and why, "native-origin")
    ok, why = cal.update(G, ev, ctx, true)
    check("native origin: updating is refused", ok == false and why, "native-origin")
    local jobs = cal.plan(G, ME, NOW, ctx, "all")
    drain()
    check("native origin: a full synchronization writes nothing", writes(), 0)
end

-- 11. No explicit invitations to guild events (the game invites every member itself) --------------------------------------------------------
reset()
do
    check("invitations: refused by default", select(2, cal.invite(G, {}, ctx, { "Anna" }, true)), "auto-invited")
    local open, locked, unsupported = cal.capabilities()
    check("capabilities: transferring participants is 'not offered', not 'locked'", table.concat(unsupported, ","), "invite")
    check("capabilities: importing is available", table.concat(open, ","):find("import", 1, true) ~= nil, true)
    check("capabilities: removal stays locked", table.concat(locked, ","):find("remove", 1, true) ~= nil, true)
end

-- 12. Switched off: nothing is read or queued ---------------------------------------------------------------------------------------------------
reset()
do
    nat(940, "Aus", 3, 19, {})
    cal.setting = function(key) return key ~= "enabled" end
    check("disabled: discovery queues nothing", cal.discoverNative(G, NOW, ctx, true), 0)
    cal.setting = function(key) return key ~= "import" end
    check("import setting off: discovery queues nothing", cal.discoverNative(G, NOW, ctx, true), 0)
    check("disabled: no calendar call at all", writes() + count("OpenEvent"), 0)
end

-- 13. Index shift: another event appears before the one that is asked for --------------------------------------------------------------------
reset()
do
    nat(950, "Zwei", 3, 20, {})
    local list = cal.nativeCandidates(G, NOW)
    check("shift: candidate found", #list, 1)
    local old = list[1].index
    table.insert(native, 1, { eventID = 949, title = "Neu davor", description = "", invites = {}, year = native[1].year, month = native[1].month,
        monthDay = native[1].monthDay, hour = 8, minute = 0, calendarType = "PLAYER", eventType = 4 })
    check("shift: the day index of the event changed", fake.GetEventIndexInfo(950).eventIndex ~= old, true)
    cal.importNative(G, list[1], ctx)
    drain()
    check("shift: the right event is read by its native ID, not by the stale index", eventFor(950) ~= nil and eventFor(950).title or "-", "Zwei")
end

-- 14. The opened event is another one than asked for (stale answer): nothing is read from it ------------------------------------------------------
reset()
do
    local a = nat(960, "Eins", 3, 19, {})
    nat(961, "Zwei", 3, 19, {})                                      -- same time on purpose: title and time cannot tell them apart
    local list = cal.nativeCandidates(G, NOW)
    local real = fake.OpenEvent
    fake.OpenEvent = function(off, day, index)
        local ok = real(off, day, index)
        opened = native[2] == opened and native[1] or native[2]       -- the client opens the OTHER entry
        opened.loaded = true
        return ok
    end
    cal.importNative(G, list[1], ctx)
    drain()
    fake.OpenEvent = real
    check("wrong open event: nothing is imported from a foreign entry", eventCount(), 0)
    check("wrong open event: the job ended as wrong-context, not as success", jobEnds[#jobEnds] and jobEnds[#jobEnds].reason, "wrong-context")
    check("wrong open event: no write", writes(), 0)
end

-- 15. Personal sign-up for an imported event goes through the verified own-sign-up path ---------------------------------------------------------------
reset()
do
    local item = nat(970, "Anmelden", 3, 19, { invites = { { "Anna", 6 } } })
    item.invites[#item.invites + 1] = { name = "Ich-Realm", guid = ME, modStatus = "NONE", inviteStatus = 7, inviteIsMine = true }
    importAll()
    local ev = eventFor(970)
    ev.id, ev.kind = E.id(ev.owner, ev.token), "event"
    cal.phaseSetting = function() return "D" end
    fake.EventSignUp = function() log("EventSignUp"); item.invites[#item.invites].inviteStatus = 6 end
    local queued = cal.signUpOwn(G, ev, ctx, "in")
    drain()
    check("own sign-up: queued for the imported event", queued, true)
    check("own sign-up: EventSignUp reached the verified event once", count("EventSignUp"), 1)
    check("own sign-up: confirmed only because the invite list shows 'signed up'", cal.link(G, ev).own and cal.link(G, ev).own.confirmed, true)
    check("own sign-up: the job ended successfully", jobEnds[#jobEnds].ok, true)
    -- the calendar accepts the call but the list does not change (hypothesis: a refused or delayed answer): NOT confirmed
    item.invites[#item.invites].inviteStatus = 7
    fake.EventSignUp = function() log("EventSignUp") end
    calls = {}
    cal.signUpOwn(G, ev, ctx, "in")
    drain()
    check("own sign-up: call without a visible effect is reported as not confirmed", cal.link(G, ev).own.confirmed, false)
    check("own sign-up: that job did not end as success", jobEnds[#jobEnds].reason, "not-confirmed")
    check("own sign-up: the imported event itself stays valid", cal.link(G, ev).state, "synced")
    -- the game has no decline for a guild sign-up event (button hidden); the withdrawal is RemoveEvent ("Remove sign-up"). Here the list
    -- already shows 'not signed up': nothing is called and the answer is confirmed. The calls of the withdrawal are tested in
    -- test_calendar_participants.lua (P10, P11).
    calls = {}
    cal.signUpOwn(G, ev, ctx, "out")
    drain()
    check("own withdrawal: nothing to withdraw, no call", count("EventDecline") + count("RemoveEvent"), 0)
    check("own withdrawal: confirmed by the list", cal.link(G, ev).own.confirmed, true)
    cal.phaseSetting = function() return "B" end
    calls = {}
    cal.signUpOwn(G, ev, ctx, "in")
    drain()
    check("own sign-up: locked below phase D", count("EventSignUp"), 0)
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
