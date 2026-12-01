-- Network regression test for the event sync (0.9.67): several clients, each with its own
-- saved data and its own session (send queue, scheduled answers), connected by a simulated
-- guild channel that can lose, reorder, duplicate and throttle messages. Names are reported
-- as on WoW Forever: other clients see a character with surname ("Sonarok Nimrison-Forever"),
-- the character itself only knows "Sonarok-Forever".
-- Usage: lua tools/test_events_sync.lua   (from the repository root)
math.randomseed(7)
local G = "Forever:Gilde"
local now = 1800000000
local fails = 0
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end
_G.ForeverGuildOrderSequence = 0
_G.time = function() return now end

local function loadEvents()
    local addon = {}
    assert(loadfile("ForeverGuild/GroupActivities.lua"))("ForeverGuild", addon)
    assert(loadfile("ForeverGuild/BoardNotes.lua"))("ForeverGuild", addon)
    assert(loadfile("ForeverGuild/Events.lua"))("ForeverGuild", addon)
    return addon.events
end

-- World -------------------------------------------------------------------------------------------
local world
local function newWorld()
    world = { clients = {}, list = {}, queue = {}, throttle = 0, drop = nil, maxPacket = 0, rights = {} }
end
local function client(name, shown, locale)
    local c = { name = name, shown = shown or name, E = loadEvents(), store = {}, online = true, locale = locale, notes = {} }
    c.E.attach({})
    world.clients[name] = c
    world.list[#world.list + 1] = c
    return c
end
-- Runs fn with this client's saved variables and client language active.
local function with(c, fn, ...)
    _G.ForeverGuildEvents = c.store
    _G.GetLocale = function() return c.locale end
    return fn(...)
end
local function sender(c)
    return function(packet)
        if world.throttle > 0 then world.throttle = world.throttle - 1; return false end
        if #packet > world.maxPacket then world.maxPacket = #packet end
        if #packet > 255 then return false end
        for _, other in ipairs(world.list) do
            if other ~= c and other.online and not (world.drop and world.drop(packet, c, other)) then
                world.queue[#world.queue + 1] = { from = c, to = other, packet = packet }
            end
        end
        return true
    end
end
local function ctxFor(c)
    return { player = c.name, now = now,
        canPost = function(who)
            for _, other in ipairs(world.list) do
                if c.E.same(who, other.name) then return world.rights[other.name] ~= false end
            end
            return false
        end,
        canon = function(name)
            for _, other in ipairs(world.list) do
                if c.E.same(name, other.name) then return other == c and c.name or other.shown end
            end
            return name
        end,
        isMember = function(name)
            for _, other in ipairs(world.list) do if c.E.same(name, other.name) then return true end end
            return false
        end }
end
local function deliver(reorder)
    if reorder then
        local reversed = {}
        for index = #world.queue, 1, -1 do reversed[#reversed + 1] = world.queue[index] end
        world.queue = reversed
    end
    local guard = 0
    while #world.queue > 0 and guard < 5000 do
        guard = guard + 1
        local item = table.remove(world.queue, 1)
        if item.to.online then
            with(item.to, function()
                local _, notes = item.to.E.receive(G, item.from.shown, item.packet, ctxFor(item.to))
                for _, note in ipairs(notes or {}) do item.to.notes[#item.to.notes + 1] = note.code end
            end)
        end
    end
end
-- Simulated seconds: pump every second, tick every 20 seconds, deliver in between.
local function run(seconds)
    for _ = 1, seconds do
        now = now + 1
        for _, c in ipairs(world.list) do
            if c.online then
                with(c, c.E.pump, G, c.name, now, sender(c))
                if now % 20 == 0 then with(c, c.E.tick, G, c.name, now, sender(c), 30) end
            end
        end
        deliver()
    end
end
local function stored(c, id) return c.store[G] and c.store[G].events[id] end
local function has(list, value) for _, item in ipairs(list) do if item == value then return true end end return false end
local function create(c, fields)
    return with(c, function()
        local ev = c.E.create(G, c.name, fields, now)
        c.E.flush(ev, sender(c), now)
        return ev, c.E.id(ev.owner, ev.token)
    end)
end

local REP = { cat = "rep", mode = "plan", title = "Bau der Baumrindenfurbolgs – Ruf farmen", model = "free", size = 5,
    targets = { { k = "f", id = 576, standing = 5, text = "Holzschlundfeste" } } }
local function rep(extra)
    local fields = {}
    for key, value in pairs(REP) do fields[key] = value end
    fields.targets = { { k = "f", id = 576, standing = 5, text = "Holzschlundfeste" } }
    fields.starts = now + 3 * 3600
    for key, value in pairs(extra or {}) do fields[key] = value end
    return fields
end

-- 1. German client creates a reputation event, English client (online) receives it. ---------------
newWorld()
local son = client("Sonarok-Forever", "Sonarok Nimrison-Forever", "deDE")
local gru = client("Gruffi-Forever", "Gruffi Bartbrecher-Forever", "enUS")
local ev, id = create(son, rep())
deliver()
local copy = stored(gru, id)
check("1 EN client stores the DE event (organizer with surname)", copy ~= nil and not copy.stub, true)
check("1 category is the stable key", copy and copy.cat, "rep")
check("1 faction by ID", copy and copy.targets and copy.targets[1].id, 576)
check("1 goal standing as number (Friendly = 5)", copy and copy.targets[1].standing, 5)
check("1 own title unchanged", copy and copy.title, REP.title)
check("1 start time identical (Unix time)", copy and copy.starts, ev.starts)
check("1 sign-up open", copy and copy.status, "open")
check("1 nothing missing", copy and #gru.E.missing(copy, gru.name), 0)
check("1 direct, not relayed", copy and copy.via, nil)
check("1 'new' notification", has(gru.notes, "new"), true)
check("1 organizer considers the share delivered", ev.dirty, nil)
check("1 receiving does not depend on the client language", copy and copy.mode == "plan" and copy.model == "free", true)

-- 2. English client creates a dungeon event, German client receives it. ---------------------------
local dun, did = create(gru, { cat = "dungeon", mode = "plan", title = "Blackrock Depths", starts = now + 7200,
    model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", dungeon = 21, goal = "full" })
run(6)
local dcopy = stored(son, did)
check("2 DE client stores the EN dungeon event", dcopy ~= nil and not dcopy.stub, true)
check("2 dungeon ID", dcopy and dcopy.dungeon, 21)
check("2 role slots", dcopy and dcopy.slots and (dcopy.slots.T .. dcopy.slots.H .. dcopy.slots.D), "113")
check("2 organizer role", dcopy and dcopy.ownerRole, "T")
check("2 owner in the organizer's own spelling", dcopy and dcopy.owner, dun.owner)

-- 3. Quest group with quest IDs and a free text goal. ---------------------------------------------
local _, qid = create(son, { cat = "quest", mode = "plan", title = "Elitequests Schwarzfels", starts = now + 5400,
    model = "free", size = 5, minLevel = 50, targets = { { k = "q", id = 4024 }, { k = "t", text = "Kette abschließen" } } })
run(6)
local qcopy = stored(gru, qid)
check("3 quest group received", qcopy ~= nil and qcopy.cat == "quest", true)
check("3 quest ID", qcopy and qcopy.targets[1].k .. qcopy.targets[1].id, "q4024")
check("3 free text goal", qcopy and qcopy.targets[2].text, "Kette abschließen")
check("3 level", qcopy and qcopy.minLevel, 50)

-- 4. Sign-up and withdrawal, decisions in both spellings. ------------------------------------------
with(gru, function()
    local s = gru.E.signUp(copy, gru.name, { state = "in" }, now)
    sender(gru)(gru.E.signupPacket(copy, s))
end)
deliver()
check("4 organizer notified of the sign-up", has(son.notes, "signup"), true)
check("4 sign-up stored under the roster name", ev.signups[gru.shown] ~= nil, true)
with(son, function()
    for _, change in ipairs(son.E.reconcile(ev, now)) do sender(son)(son.E.decisionPacket(ev, change.name, change.decision)) end
end)
deliver()
check("4 member notified of the confirmation (name with surname resolved)", has(gru.notes, "confirmed"), true)
check("4 decision stored under the member's own name", copy.decisions[gru.name] ~= nil, true)
gru.notes = {}
-- 5. Date change reaches the signed-up member. -------------------------------------------------------
with(son, function()
    local fields = son.E.copyFields(ev)
    fields.starts = ev.starts + 3600
    son.E.edit(ev, fields, now)
    son.E.flush(ev, sender(son), now)
end)
run(6)
check("5 moved notification", has(gru.notes, "moved"), true)
check("5 new start time", copy.starts, ev.starts)
gru.notes = {}
with(son, function()
    local fields = son.E.copyFields(ev)
    fields.title = "Stratholme (Haupttor)"
    son.E.edit(ev, fields, now)
    son.E.flush(ev, sender(son), now)
end)
run(6)
check("5 changed event reaches the participant", has(gru.notes, "changed"), true)
check("5 a changed title is not reported as moved", has(gru.notes, "moved"), false)
-- Role change in the dungeon event of section 2 (only events with role slots carry roles).
with(son, function()
    local s = son.E.signUp(dcopy, son.name, { state = "in", role = "D" }, now)
    sender(son)(son.E.signupPacket(dcopy, s))
end)
deliver()
gru.notes = {}
with(son, function()
    local s = son.E.signUp(dcopy, son.name, { state = "in", role = "H" }, now)
    sender(son)(son.E.signupPacket(dcopy, s))
end)
deliver()
check("5 role change reaches the organizer", has(gru.notes, "role"), true)
check("5 role change is not a new sign-up", has(gru.notes, "signup"), false)
gru.notes = {}
with(gru, function()
    local s = gru.E.signUp(copy, gru.name, { state = "out" }, now + 1)
    sender(gru)(gru.E.signupPacket(copy, s))
end)
son.notes = {}
deliver()
check("5 withdrawal reaches the organizer", has(son.notes, "withdrawn"), true)

-- 6. Lost packets: a lost title and a lost header are requested again. -------------------------------
local droppedTitle, droppedHeader = false, false
world.drop = function(packet)
    if packet:sub(1, 2) == "ET" and not droppedTitle then droppedTitle = true; return true end
end
local _, lid = create(son, rep({ title = "Ruf: Holzschlund, Teil 2" }))
run(3)
world.drop = nil
check("6 title lost: event incomplete", has(gru.E.missing(stored(gru, lid), gru.name), "ET"), true)
run(70)
check("6 missing title requested and completed", stored(gru, lid).title, "Ruf: Holzschlund, Teil 2")
check("6 complete now", #gru.E.missing(stored(gru, lid), gru.name), 0)
world.drop = function(packet)
    if packet:sub(1, 2) == "EH" and not droppedHeader then droppedHeader = true; return true end
end
local _, hid = create(son, rep({ title = "Ohne Kopf" }))
run(3)
world.drop = nil
check("6 header lost: only a stub", stored(gru, hid) ~= nil and stored(gru, hid).stub, true)
run(70)
check("6 lost header requested and completed", stored(gru, hid) and not stored(gru, hid).stub and stored(gru, hid).title, "Ohne Kopf")

-- 7. Wrong order and duplicates. ------------------------------------------------------------------------
now = now + 10
local _, rid = create(son, rep({ title = "Rückwärts", desc = string.rep("Beschreibung ", 11), req = "Stufe 50" }))
deliver(true)
local rcopy = stored(gru, rid)
check("7 parts before the header: complete after reordering", rcopy and not rcopy.stub and rcopy.title, "Rückwärts")
check("7 description arrived", rcopy and rcopy.req, "Stufe 50")
local before = #gru.notes
local dups = gru.E.session.stats.duplicate
with(son, function() for _, packet in ipairs(son.E.packets(stored(son, rid))) do sender(son)(packet) end end)
with(son, function() for _, packet in ipairs(son.E.packets(stored(son, rid))) do sender(son)(packet) end end)
deliver()
check("7 duplicates change nothing and notify nobody", #gru.notes, before)
check("7 duplicates are counted", gru.E.session.stats.duplicate > dups, true)

-- 8. Long description and requirements are split instead of being lost. ----------------------------
local long = { desc = string.rep("x", 140) .. " Ende", req = string.rep("y", 95) .. " Ende" }
local _, sid = create(son, rep({ title = "Langer Text", desc = long.desc, req = long.req }))
run(6)
with(gru, function() gru.E.removeLocal(G, sid, now); gru.store[G].tombs[sid] = nil end)
local splitSeen = false
local splitPackets = son.E.packets(stored(son, sid))
for _, packet in ipairs(splitPackets) do if packet:sub(1, 2) == "ER" then splitSeen = true end end
-- Deliver directly in reverse order (ER before ED, parts before the header).
for index = #splitPackets, 1, -1 do world.queue[#world.queue + 1] = { from = son, to = gru, packet = splitPackets[index] } end
deliver()
check("8 texts split into ED + ER", splitSeen, true)
check("8 description complete", stored(gru, sid).desc, long.desc)
check("8 requirements complete (ER before ED)", stored(gru, sid).req, long.req)
check("8 no packet above 255 bytes", world.maxPacket <= 255, true)

-- 9. Server throttle: failed sends are not counted as delivered and are retried. ------------------
world.throttle = 3
local tev, tid = create(son, rep({ title = "Gedrosselt" }))
check("9 share not delivered while the client refuses", tev.dirty, true)
check("9 packets stay queued", son.E.queued("share:" .. tid) > 0, true)
run(40)
check("9 retried and delivered", stored(gru, tid) and stored(gru, tid).title, "Gedrosselt")
check("9 share counted only after delivery", tev.dirty, nil)
local failedLogged = false
for _, entry in ipairs(son.E.persist.log) do if entry.d == "F" then failedLogged = true end end
check("9 failed attempts in the diagnostics", failedLogged, true)

-- 10. Later login while the organizer is offline: another client forwards the event. --------------
newWorld()
son = client("Sonarok-Forever", "Sonarok Nimrison-Forever", "deDE")
gru = client("Gruffi-Forever", "Gruffi Bartbrecher-Forever", "enUS")
local bob = client("Bob-Forever", "Bob-Forever", "enUS")
bob.online = false
local oev, oid = create(son, rep({ desc = "Treffpunkt Holzschlund", targets = { { k = "f", id = 576, standing = 5, text = "Holzschlundfeste" } } }))
run(6)
with(gru, function()
    local s = gru.E.signUp(stored(gru, oid), gru.name, { state = "in", note = "komme etwas später" }, now)
    sender(gru)(gru.E.signupPacket(stored(gru, oid), s))
end)
deliver()
son.online = false
bob.online = true
with(bob, bob.E.requestSync, G, bob.name, now, false)
run(45)
local bcopy = stored(bob, oid)
check("10 late login receives the event from another client", bcopy ~= nil and not bcopy.stub, true)
check("10 complete data (title, description, goal)", bcopy and bcopy.title == REP.title and bcopy.desc == "Treffpunkt Holzschlund"
    and bcopy.targets and bcopy.targets[1].id == 576, true)
check("10 marked as forwarded by Gruffi", bcopy and bcopy.via, gru.shown)
check("10 sign-up of Gruffi forwarded as well", bcopy and bcopy.signups[gru.shown] and bcopy.signups[gru.shown].note, "komme etwas später")
check("10 sync counted as successful", with(bob, bob.E.syncStatus, G, bob.name, now).lastSuccess ~= nil, true)
check("10 forwarding was logged", (function()
    for _, entry in ipairs(gru.E.persist.log) do if entry.d == "Q" and (entry.m or ""):find("relay", 1, true) then return true end end
    return false
end)(), true)

-- 11. Forged changes: a forwarder cannot change verified data; the organizer's data wins. --------
local mallory = client("Mallory-Forever", "Mallory-Forever", "enUS")
local forged = son.E.packets(oev)[1]:gsub("~Bau", "~Bau"):gsub("^(EH~[^~]+~[^~]+~)(%d+)", function(p) return p .. "9" end)
forged = forged:gsub("~open~", "~cancelled~")
with(gru, function() gru.E.receive(G, mallory.shown, forged, ctxFor(gru)) end)
check("11 verified copy not changed by a forwarder", stored(gru, oid).status, "open")
check("11 rejection with reason in the diagnostics", (gru.E.lastReject or ""):find("not authorized", 1, true) ~= nil, true)
with(bob, function() bob.E.receive(G, mallory.shown, forged, ctxFor(bob)) end)
check("11 forwarded copy takes the newer forwarded revision (unverified)", stored(bob, oid).status, "cancelled")
son.online = true
with(son, function() oev.nextShare = 0 end)
run(25)
check("11 organizer's own data replaces the forwarded copy", stored(bob, oid).status, "open")
check("11 now verified", stored(bob, oid).via, nil)
check("11 own events are never changed by others", (function()
    with(son, function() son.E.receive(G, mallory.shown, forged, ctxFor(son)) end)
    return oev.status
end)(), "open")

-- 12. Organizer receives a sign-up made while he was offline (forwarded by Bob). -------------------
son.online = false
with(bob, function()
    local s = bob.E.signUp(stored(bob, oid), bob.name, { state = "in" }, now)
    sender(bob)(bob.E.signupPacket(stored(bob, oid), s))
end)
deliver()
bob.online = false
son.online = true
son.notes = {}
with(son, son.E.requestSync, G, son.name, now, false)
run(45)
check("12 organizer gets the sign-up of a member who is offline now", oev.signups[bob.shown] ~= nil, true)
check("12 organizer notified", has(son.notes, "signup"), true)

-- 13. Cancel, delete and stale data. ---------------------------------------------------------------------
bob.online = false
with(son, function()
    son.E.setStatus(oev, "cancelled", now)
    son.E.flush(oev, sender(son), now)
end)
run(6)
check("13 cancellation received", stored(gru, oid).status, "cancelled")
son.online = false
bob.online = true
with(bob, function() bob.E.session.sync = {} end)
with(bob, bob.E.requestSync, G, bob.name, now, false)
run(45)
-- Bob holds a copy confirmed by the organizer: a forwarded newer revision is not taken over
-- without the organizer, but it is announced and shown as such.
check("13 verified copy is not changed by forwarded data", stored(bob, oid).status, "open")
check("13 newer revision is announced", stored(bob, oid).newerRev, oev.rev)
check("13 shown in the sync status", #with(bob, bob.E.syncStatus, G, bob.name, now).outdated, 1)
son.online = true
with(son, function() oev.nextShare = 0 end)
run(25)
check("13 cancellation taken over as soon as the organizer is online", stored(bob, oid).status, "cancelled")
check("13 announcement cleared", stored(bob, oid).newerRev, nil)
son.online = false
-- A member who never had the event gets the cancelled version forwarded.
local dora = client("Dora-Forever", "Dora-Forever", "deDE")
with(dora, dora.E.requestSync, G, dora.name, now, false)
run(45)
check("13 cancelled event forwarded to a member without a copy", stored(dora, oid) and stored(dora, oid).status, "cancelled")
local staleOpen = son.E.packets(oev)[1]:gsub("~cancelled~", "~open~"):gsub("^(EH~[^~]+~[^~]+~)(%d+)", function(p) return p .. "1" end)
with(gru, function() gru.E.receive(G, son.shown, staleOpen, ctxFor(gru)) end)
check("13 old packet does not reopen a cancelled event", stored(gru, oid).status, "cancelled")
with(gru, function() gru.E.removeLocal(G, oid, now) end)
with(bob, function() for _, packet in ipairs(bob.E.fullShare(stored(bob, oid), bob.name)) do sender(bob)(packet) end end)
deliver()
check("13 deleted event is not restored by forwarded data", stored(gru, oid), nil)

-- 14. Missing rights data never discards a valid event. ------------------------------------------------
newWorld()
son = client("Sonarok-Forever", "Sonarok Nimrison-Forever", "deDE")
gru = client("Gruffi-Forever", "Gruffi-Forever", "enUS")
world.rights[son.name] = false
local _, wid = create(son, rep({ title = "Rechte noch unbekannt" }))
run(6)
check("14 event kept although the organizer's rights are not known here", stored(gru, wid) ~= nil and not stored(gru, wid).stub, true)
check("14 marked for the display check", stored(gru, wid).rightsOk, false)
local permLogged = false
for _, entry in ipairs(gru.E.persist.log) do if (entry.m or ""):find("rights missing", 1, true) then permLogged = true end end
check("14 rights check in the diagnostics", permLogged, true)

-- 15. Limits: bounded queue and bounded diagnostics. -------------------------------------------------------
with(son, function()
    for index = 1, 300 do son.E.enqueue("EA~" .. index, { key = "test" .. index, prio = 3 }, now) end
end)
check("15 send queue is bounded", #son.E.session.outbox <= son.E.OUTBOX_MAX, true)
with(son, function() for index = 1, 400 do son.E.log({ t = now, d = "Q", m = "x" .. index }) end end)
check("15 diagnostic log is bounded", #son.E.persist.log <= son.E.LOG_MAX, true)
check("15 too long packets are refused, not sent", son.E.enqueue(string.rep("E", 300), {}, now), false)

-- 16. Identity: given name and realm, surname ignored. ------------------------------------------------------
check("16 same character with and without surname", son.E.same("Sonarok Nimrison-Forever", "Sonarok-Forever"), true)
check("16 realm spelling normalized", son.E.same("Sonarok-Forever Realm", "Sonarok Nimrison-ForeverRealm"), true)
check("16 different characters differ", son.E.same("Sonarok-Forever", "Sonja-Forever"), false)
check("16 other realm differs", son.E.same("Sonarok-Forever", "Sonarok-Andere"), false)

-- 17. WoW Forever spellings (diagnostics of 0.9.67, guild "Evoke", realm empty): ------------------------
--   UnitFullName -> "Sonarok-Nimrison", addon messages -> "Sonarok Nimrison-", roster "Sonarok Nimrison-".
-- Membership is checked against the roster exactly like ForeverGuild.lua does (unique entry).
newWorld()
local forever = {}
local function foreverClient(own, roster, locale)
    local c = client(own, roster, locale)
    c.E.localRealm = ""
    forever[#forever + 1] = c
    return c
end
son = foreverClient("Sonarok-Nimrison", "Sonarok Nimrison-", "deDE")
gru = foreverClient("Gruffi-Og", "Gruffi Og-", "enUS")
-- Another member with the same given name: must never be merged with Sonarok.
local twin = foreverClient("Sonarok-Andersson", "Sonarok Andersson-", "deDE")
twin.online = false
local function rosterKey(c, name)
    local match
    for _, other in ipairs(world.list) do
        local key = other == c and c.name or other.shown
        if c.E.compatible(name, key) then
            if match and match ~= key then return nil end
            match = key
        end
    end
    return match
end
for _, c in ipairs(forever) do c.E.resolve = function(name) return rosterKey(c, name) end end
local baseCtx = ctxFor
ctxFor = function(c)
    local ctx = baseCtx(c)
    ctx.isMember = function(name) return rosterKey(c, name) ~= nil end
    ctx.canon = function(name) return rosterKey(c, name) or name end
    return ctx
end
check("17 own spelling = message spelling", son.E.same("Sonarok-Nimrison", "Sonarok Nimrison-"), true)
check("17 roster spelling without hyphen", son.E.same("Sonarok Nimrison", "Sonarok-Nimrison"), true)
check("17 surname is not taken for a realm", son.E.parseName("Gruffi-Og").surname, "Og")
check("17 same given name, other surname: different characters", son.E.same("Sonarok-Nimrison", "Sonarok Andersson-"), false)
check("17 ambiguous given name alone is not resolved", rosterKey(gru, "Sonarok"), nil)
check("17 case does not matter", son.E.same("sonarok nimrison-", "Sonarok-Nimrison"), true)
check("17 umlauts kept", son.E.parseName("Bärbel Öhler-").surname, "Öhler")
local fev, fid = create(son, rep())
run(6)
local fcopy = stored(gru, fid)
check("17 Gruffi (enUS) receives Sonarok's event", fcopy ~= nil and not fcopy.stub, true)
check("17 nothing rejected as 'organizer not in guild'", (function()
    for _, entry in ipairs(gru.E.persist.log) do if entry.d == "X" and (entry.m or ""):find("not in guild", 1, true) then return false end end
    return true
end)(), true)
check("17 organizer recognized as sender (not relayed)", fcopy and fcopy.via, nil)
with(gru, function()
    local s = gru.E.signUp(fcopy, gru.name, { state = "in" }, now)
    sender(gru)(gru.E.signupPacket(fcopy, s))
end)
deliver()
check("17 sign-up stored under Gruffi's roster name", fev.signups[gru.shown] ~= nil, true)
with(son, function()
    for _, change in ipairs(son.E.reconcile(fev, now)) do sender(son)(son.E.decisionPacket(fev, change.name, change.decision)) end
end)
deliver()
check("17 Gruffi sees his confirmation", fcopy.decisions[gru.name] ~= nil and has(gru.notes, "confirmed"), true)
-- The other Sonarok cannot change Sonarok Nimrison's event.
twin.online = true
local forgedTwin = son.E.packets(fev)[1]:gsub("~open~", "~cancelled~"):gsub("^(EH~[^~]+~[^~]+~)(%d+)", function(p) return p .. "7" end)
with(gru, function() gru.E.receive(G, twin.shown, forgedTwin, ctxFor(gru)) end)
check("17 namesake with another surname cannot edit", fcopy.status, "open")
-- A stranger who is not in the guild roster is still refused.
with(gru, function()
    local strange = son.E.packets(fev)[1]:gsub("^EH~Sonarok%-Nimrison~", "EH~Fremder-Irgendwer~")
    gru.E.receive(G, "Fremder Irgendwer-", strange, ctxFor(gru))
end)
check("17 organizer outside the guild still refused", gru.E.lastReject, "organizer not in guild")
-- Existing events after the update: a later login gets everything again.
local late = foreverClient("Bob-Bauer", "Bob Bauer-", "enUS")
late.E.resolve = function(name) return rosterKey(late, name) end
with(late, late.E.requestSync, G, late.name, now, false)
run(45)
check("17 existing events reach a client again after the update", stored(late, fid) ~= nil and not stored(late, fid).stub, true)

-- 18. Blizzard identities (0.9.69): GUIDs as technical identity, names only for display. -----------------
-- Each client has its own Identity module over the same guild member data (C_Club mock). The
-- sender passed to receive() is the GUID that belongs to the server-reported sender name.
newWorld()
local GUIDS = { son = "Player-6941-00600928", gru = "Player-6941-00600A11", mal = "Player-6941-00600D44",
    bob = "Player-6941-00600C33" }
local clubMembers = {
    { guid = GUIDS.son, memberId = 2, name = "Sonarok Nimrison", presence = 1 },
    { guid = GUIDS.gru, memberId = 5, name = "Gruffi Og", presence = 1 },
    { guid = GUIDS.mal, memberId = 6, name = "Mallory Falsch", presence = 1 },
    { guid = GUIDS.bob, memberId = 9, name = "Bob Bauer", presence = 3 },
}
local function presence(guid, online)
    for _, info in ipairs(clubMembers) do if info.guid == guid then info.presence = online and 1 or 3 end end
end
local function guidClient(key, shown, locale)
    local c = client(GUIDS[key], shown, locale)
    local idAddon = {}
    assert(loadfile("ForeverGuild/Identity.lua"))("ForeverGuild", idAddon)
    local I = idAddon.identity
    I.localRealm = ""
    I.api = { clubId = function() return 77 end, selfGUID = function() return GUIDS[key] end,
        selfInfo = function() return nil end, members = function() return clubMembers end }
    I.attach({})
    I.refresh({}, nil)
    c.I = I
    c.E.localRealm = ""
    c.E.resolve = I.guidOf
    c.E.nameOf = I.nameOf
    return c
end
son = guidClient("son", "Sonarok Nimrison-", "deDE")
gru = guidClient("gru", "Gruffi Og-", "enUS")
local mal = guidClient("mal", "Mallory Falsch-", "enUS")
local gbob = guidClient("bob", "Bob Bauer-", "enUS")
gbob.online = false
local function refreshAll() for _, c in ipairs(world.list) do c.I.refresh({}, nil) end end
ctxFor = function(c)
    return { player = c.name, now = now, canPost = function() return true end,
        canon = function(name) return c.I.guidOf(name) or name end,
        isMember = function(name) return c.I.isMember(name) end,
        isOnline = function(name) local entry = c.I.member(name); return entry ~= nil and entry.online == true end }
end
-- Delivery with the server-reported name turned into the GUID by the receiver.
deliver = function()
    local guard = 0
    while #world.queue > 0 and guard < 5000 do
        guard = guard + 1
        local item = table.remove(world.queue, 1)
        if item.to.online then
            with(item.to, function()
                local senderId = item.to.I.sender(item.from.shown)
                if senderId then
                    local _, notes = item.to.E.receive(G, senderId, item.packet, ctxFor(item.to))
                    for _, note in ipairs(notes or {}) do item.to.notes[#item.to.notes + 1] = note.code end
                end
            end)
        end
    end
end
local gev, gid = create(son, rep({ title = "GUID-Event" }))
run(6)
check("18 event ID uses the organizer's GUID", gid:find(GUIDS.son, 1, true) == 1, true)
check("18 organizer's display name travels with the event", gev.ownerName, "Sonarok Nimrison")
local gcopy = stored(gru, gid)
check("18 EN client receives the DE organizer's event", gcopy ~= nil and not gcopy.stub, true)
check("18 display name on the receiver", gcopy and gcopy.ownerName, "Sonarok Nimrison")
check("18 received directly (organizer confirmed by sender)", gcopy and gcopy.via, nil)
with(gru, function()
    local s = gru.E.signUp(gcopy, gru.name, { state = "in" }, now)
    sender(gru)(gru.E.signupPacket(gcopy, s))
end)
deliver()
check("18 sign-up stored under Gruffi's GUID", gev.signups[GUIDS.gru] ~= nil, true)
with(son, function()
    for _, change in ipairs(son.E.reconcile(gev, now)) do sender(son)(son.E.decisionPacket(gev, change.name, change.decision)) end
end)
deliver()
check("18 decision addressed by GUID reaches Gruffi", gcopy.decisions[GUIDS.gru] ~= nil and has(gru.notes, "confirmed"), true)
-- Start reminders follow the GUID identity: organizer and confirmed participant only.
check("18 organizer is a binding participant", son.E.bindingParticipant(gev, GUIDS.son), true)
check("18 confirmed participant by GUID", gru.E.bindingParticipant(gcopy, GUIDS.gru), true)
check("18 same check with a name spelling of the GUID", gru.E.bindingParticipant(gcopy, "Gruffi-Og"), true)
check("18 member without sign-up is not", gru.E.bindingParticipant(gcopy, GUIDS.bob), false)
local due = with(gru, gru.E.dueStartReminders, G, GUIDS.gru, gcopy.starts - 600)
check("18 reminder due for the confirmed participant", #due == 1 and due[1].key:find(GUIDS.gru, 1, true) ~= nil, true)
check("18 no reminder an hour before", #with(gru, gru.E.dueStartReminders, G, GUIDS.gru, gcopy.starts - 3600), 0)
local stage30 = with(gru, gru.E.dueStartReminders, G, GUIDS.gru, gcopy.starts - 25 * 60)
check("18 30-minute stage 25 minutes before", #stage30 == 1 and stage30[1].lead == 30 * 60 and stage30[1].key:sub(-3) == ":30", true)
check("18 10 minutes before: only the 15-minute stage, not both", #due == 1 and due[1].lead == 15 * 60, true)
check("18 15-minute key unchanged since 0.9.69 (no repeat after the update)", due[1].key,
    ("start:%s:%.0f:%s"):format(gid, gcopy.starts, GUIDS.gru))
check("18 no reminder after the start", #with(gru, gru.E.dueStartReminders, G, GUIDS.gru, gcopy.starts + 1), 0)
-- Manipulated identity: Mallory claims Sonarok's GUID as organizer of a new event.
local forgedNew = son.E.packets(gev)[1]:gsub("~" .. gev.token:gsub("%-", "%%-") .. "~", "~" .. (now - 5) .. "-99~")
with(gru, function() gru.E.receive(G, gru.I.sender(mal.shown), forgedNew, ctxFor(gru)) end)
check("18 foreign GUID while the organizer is online: refused", gru.E.lastReject, "forwarding refused: organizer is online")
local forgedEdit = son.E.packets(gev)[1]:gsub("~open~", "~cancelled~"):gsub("^(EH~[^~]+~[^~]+~)(%d+)", function(p) return p .. "8" end)
with(gru, function() gru.E.receive(G, gru.I.sender(mal.shown), forgedEdit, ctxFor(gru)) end)
check("18 forged change of a confirmed event refused", gcopy.status, "open")
check("18 sender identity cannot be claimed in the packet", gru.I.verify(mal.shown, GUIDS.son), false)
-- Organizer offline: another member forwards the event to a later login.
son.online = false
presence(GUIDS.son, false)
gbob.online = true
presence(GUIDS.bob, true)
refreshAll()
with(gbob, gbob.E.requestSync, G, gbob.name, now, false)
run(45)
local bcopyG = stored(gbob, gid)
check("18 later login gets the event from Gruffi", bcopyG ~= nil and not bcopyG.stub and bcopyG.title == "GUID-Event", true)
check("18 forwarded copy is marked with the forwarding member", bcopyG ~= nil and bcopyG.via ~= nil and bcopyG.via ~= GUIDS.son, true)
check("18 forwarded sign-up keeps Gruffi's GUID", bcopyG and bcopyG.signups[GUIDS.gru] ~= nil, true)
-- Old event of 0.9.68 (name as organizer) still works with GUID identities.
son.online = true
presence(GUIDS.son, true)
refreshAll()
local legacyEv = with(son, function()
    local e = son.E.create(G, "Sonarok-Nimrison", rep({ title = "Altes Event" }), now)
    son.E.flush(e, sender(son), now)
    return e
end)
run(6)
local legacyId = son.E.id(legacyEv.owner, legacyEv.token)
check("18 event with name as organizer (0.9.68) still accepted", stored(gru, legacyId) ~= nil and stored(gru, legacyId).via == nil, true)
check("18 old organizer name and GUID are the same character", gru.E.same("Sonarok-Nimrison", GUIDS.son), true)
check("18 own old event recognized as own", son.E.same(legacyEv.owner, son.name), true)

print(fails == 0 and "\nALL OK" or ("\n%d FAILED"):format(fails))
os.exit(fails == 0 and 0 or 1)
