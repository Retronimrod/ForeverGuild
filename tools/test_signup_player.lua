-- Tests for one sign-up per player (Events.lua + Players.lua + Twinks.lua + Identity.lua). The game is replaced by a
-- mock; nothing here proves behaviour in the real client (see TESTING.md for the open client checks).
-- Usage: lua tools/test_signup_player.lua   (from the repository root)
local fails = 0
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end

local addon = {}
_G.ForeverGuildEvents, _G.ForeverGuildOrderSequence, _G.ForeverGuildSettings = nil, 0, {}
assert(loadfile("ForeverGuild/GroupActivities.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/BoardNotes.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Identity.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Twinks.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Players.lua"))("ForeverGuild", addon)
assert(loadfile("ForeverGuild/Events.lua"))("ForeverGuild", addon)
local I, tw, P, E = addon.identity, addon.twinks, addon.players, addon.events
I.localRealm = ""

local ORG, SON, NEP, FOR, THI = "Player-6941-00600001", "Player-6941-00600928", "Player-6941-00600A11",
    "Player-6941-00600C33", "Player-6941-00600B22"
local members = {
    { guid = ORG, memberId = 1, name = "Orga Nizer", presence = 1 },
    { guid = SON, memberId = 2, name = "Sonarok Nimrison", presence = 1 },
    { guid = NEP, memberId = 3, name = "Neptunia Nimrisdottir", presence = 1 },
    { guid = THI, memberId = 4, name = "Thirdy Nimrison", presence = 3 },
    { guid = FOR, memberId = 5, name = "Foreign Player", presence = 1 },
}
local current = NEP
I.api = {
    clubId = function() return 1 end,
    selfGUID = function() return current end,
    selfInfo = function() for _, m in ipairs(members) do if m.guid == current then return m end end end,
    members = function() return members end,
}
I.now = function() return 1000 end
local clock = 1800000000
tw.api.guid = function() return current end
tw.api.unitName = function() return "x" end
tw.api.now = function() return clock end
E.resolve = I.guidOf
E.sameplayer = function(a, b) return P.same(a, b) end
E.familyOf = function(name) return P.family(name) end
E.lower = string.lower
local DAY, G = 86400, ":Evoke"
local yes = function() return true end

-- Two clients: my account (Sonarok and Neptunia) and a foreign guild member's client.
local mine, theirs = {}, {}
local stores = { mine = {}, theirs = {} }
local function as(which, guid)
    current = guid
    I.attach(which == "mine" and mine or theirs)
    I.currentGuild = G
    I.refresh({}, function(name) return name end)
    _G.ForeverGuildEvents = stores[which]
end
local function register(guid, name)
    current = guid
    tw.register(name)
end
as("mine", SON); register(SON, "Sonarok Nimrison")
as("mine", NEP); register(NEP, "Neptunia Nimrisdottir")
as("theirs", FOR); register(FOR, "Foreign Player")

local function newEvent()
    as("mine", NEP)
    local ev = E.create(G, ORG, { cat = "dungeon", mode = "plan", title = "Barrow Deeps", starts = clock + DAY, duration = 120,
        model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T" }, clock)
    assert(ev, "event")
    return ev
end
local function active(ev, player) return #E.signupsOfPlayer(ev, player) end
local function ctx(viewer)
    return { player = viewer, now = clock + 5, canPost = yes, canon = function(x) return x end, isMember = yes,
        isOnline = function() return false end }
end

-- 1. Proof of "same player" ------------------------------------------------------------------------------------------
as("mine", NEP)
check("own characters are the same player", P.same(SON, NEP), true)
check("a foreign character is not", P.same(SON, FOR), false)
check("names resolve through the member list", P.same("Sonarok Nimrison", NEP), true)
check("an unknown name never matches", P.same("Nobody", NEP), false)
tw.setMain(SON)
check("changing the main changes nothing", P.same(SON, NEP), true)
tw.setMain(NEP)
check("still the same player after the next main", P.same(SON, NEP), true)
check("own family: three entries at most", #P.family(NEP), 2)

-- 2. Main signs up, twink sees it; switching the participating character --------------------------------------------
do
    local ev = newEvent()
    local s1 = E.signUp(ev, SON, { state = "in", role = "D" }, clock + 10)
    check("main signs up", s1 ~= nil, true)
    check("the twink finds the existing sign-up", active(ev, NEP), 1)
    check("... and it belongs to the main", E.signupsOfPlayer(ev, NEP)[1].member, SON)
    -- switching from Sonarok to Neptunia while logged in as Neptunia
    as("mine", NEP)
    local s2, released = E.signUp(ev, NEP, { state = "in", role = "D", member = NEP }, clock + 20)
    check("twink signs up", s2 ~= nil, true)
    check("the main's sign-up was released", released[1], SON)
    check("exactly one active sign-up", active(ev, SON), 1)
    check("the participant is the twink", E.signupsOfPlayer(ev, SON)[1].member, NEP)
    check("the old sign-up is kept as withdrawn (nothing deleted)", ev.signups[SON].state, "out")
    check("the withdrawn one is announced by this character", ev.signups[SON].byOther, NEP)
    -- switch back, entered with the other character
    local s3, rel3 = E.signUp(ev, NEP, { state = "in", role = "D", member = SON }, clock + 30)
    check("main chosen while logged in as the twink", s3 ~= nil, true)
    check("entered for the main", ev.signups[SON].state, "in")
    check("... by the twink", ev.signups[SON].byOther, NEP)
    check("the twink's sign-up is released", rel3[1], NEP)
    check("one active sign-up again", active(ev, NEP), 1)
    check("a foreign character cannot be entered", E.signUp(ev, NEP, { state = "in", role = "D", member = FOR }, clock + 40), nil)
    check("no sign-up of a stranger appeared", ev.signups[FOR], nil)
    check("withdrawing the participating character", E.signUp(ev, NEP, { state = "out", member = SON }, clock + 50) ~= nil, true)
    check("nobody is signed up now", active(ev, NEP), 0)
    check("the organizer's player cannot sign up as the organizer", E.signUp(ev, ORG, { state = "in", role = "D" }, clock + 60), nil)
end

-- 3. Existing duplicates: counted once, nothing deleted ---------------------------------------------------------------
do
    local ev = newEvent()
    ev.signups[SON] = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 10, lootAck = 0, mine = true }
    ev.signups[NEP] = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 20, lootAck = 0, mine = true }
    local roster = E.roster(ev)
    local statuses = {}
    for _, entry in ipairs(roster.entries) do statuses[entry.name] = entry.status end
    check("the most recent sign-up counts", statuses[NEP] ~= "duplicate", true)
    check("the other one is shown as duplicate", statuses[SON], "duplicate")
    check("the duplicate takes no place", roster.counts.pending, 1)
    check("... and is counted separately", roster.counts.duplicates, 1)
    check("nothing was deleted", ev.signups[SON].state, "in")
    -- a confirmed participation wins over a more recent sign-up
    E.decide(ev, SON, "C", "D", clock + 30)
    roster = E.roster(ev)
    statuses = {}
    for _, entry in ipairs(roster.entries) do statuses[entry.name] = entry.status end
    check("the confirmed one counts", statuses[SON], "confirmed")
    check("the newer, unconfirmed one is the duplicate", statuses[NEP], "duplicate")
    check("one place taken", roster.counts.D, 1)
    check("no double group place", roster.counts.total, 2) -- confirmed player + organizer
    -- the organizer's own other character is a duplicate of the organizer (unless the organizer is out)
    local own = E.create(G, SON, { cat = "dungeon", mode = "plan", title = "Eigene Gruppe", starts = clock + DAY, duration = 120,
        model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T" }, clock)
    own.signups[NEP] = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 5, lootAck = 0 }
    local r2 = E.roster(own)
    check("another character of the organizer is a duplicate", r2.entries[1].status, "duplicate")
    own.ownerOut = true
    check("... not when the organizer takes no part", E.roster(own).entries[1].status, "signed")
    -- a foreign member's sign-up is never touched
    local foreign = newEvent()
    foreign.signups[FOR] = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 1, lootAck = 0 }
    foreign.signups[SON] = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 2, lootAck = 0 }
    local r3 = E.roster(foreign)
    local seen = {}
    for _, entry in ipairs(r3.entries) do seen[entry.name] = entry.status end
    check("a foreign sign-up stays as it is", seen[FOR], "signed")
    check("the own one too", seen[SON], "signed")
end

-- 4. Synchronization on another client -------------------------------------------------------------------------------
do
    local ev = newEvent()
    local packets = E.packets(ev)
    as("theirs", FOR)
    for _, packet in ipairs(packets) do E.receive(G, ORG, packet, ctx(FOR)) end
    local copy = E.all(G)[E.id(ORG, ev.token)]
    check("the foreign client has the event", copy ~= nil, true)
    -- both characters sign up on their own (the situation of the bug report)
    as("mine", SON)
    local a = E.signUp(ev, SON, { state = "in", role = "D" }, clock + 10)
    local packetSon = E.signupPacket(ev, a)
    as("mine", NEP)
    ev.signups[SON].state = "in"
    local b = { state = "in", role = "D", alt = "", note = "", rev = 1, at = clock + 20, lootAck = 0, mine = true }
    local packetNep = E.signupPacket(ev, b)
    as("theirs", FOR)
    E.receive(G, SON, packetSon, ctx(FOR))
    E.receive(G, NEP, packetNep, ctx(FOR))
    local roster = E.roster(copy)
    check("without proof the foreign client sees two players", roster.counts.pending, 2)
    -- a switch announced by the main for the twink is only a forwarded copy without proof: the direct entry stays
    local out = { state = "out", role = "D", alt = "", note = "", rev = 2, at = clock + 20, lootAck = 0 }
    E.receive(G, SON, E.relaySignupPacket(ev, NEP, out), ctx(FOR))
    check("forwarded withdrawal does not override a direct sign-up", copy.signups[NEP].state, "in")
    -- the player shares the link between the characters (sharing on): both announce each other
    as("mine", SON)
    tw.setShare(true)
    local fromSon, commitSon = P.outgoing()
    commitSon()
    as("mine", NEP)
    tw.setShare(true)
    local fromNep, commitNep = P.outgoing()
    commitNep()
    check("announcement fits one message", #fromNep <= 255, true)
    check("announcement names the characters", fromNep:find(SON, 1, true) ~= nil and fromNep:find(NEP, 1, true) ~= nil, true)
    as("theirs", FOR)
    check("a stranger can announce the main as its own", P.receive(("F:%.0f:%s"):format(clock * 1000 + 1, THI .. "," .. SON), "Thirdy Nimrison"), true)
    check("... but a one-sided claim proves nothing", P.same(SON, THI), false)
    check("one announcement alone proves nothing", P.receive(fromSon, "Sonarok Nimrison"), true)
    check("... still not proven", P.proven(SON, NEP), false)
    check("the second announcement completes the proof", P.receive(fromNep, "Neptunia Nimrisdottir"), true)
    check("now proven on the foreign client", P.proven(SON, NEP), true)
    check("the foreign player is still not part of it", P.same(FOR, NEP), false)
    local roster2 = E.roster(copy)
    check("duplicates are recognised on the foreign client", roster2.counts.duplicates, 1)
    check("only one place is used", roster2.counts.pending, 1)
    check("announcements are rejected when old", P.receive(fromNep, "Neptunia Nimrisdottir"), false)
    -- now the withdrawal of the twink announced by the main is accepted as the twink's own
    E.receive(G, SON, E.relaySignupPacket(ev, NEP, out), ctx(FOR))
    check("authorised withdrawal is applied", copy.signups[NEP].state, "out")
    check("nothing of the foreign member changed", copy.signups[FOR], nil)
    -- a stranger cannot withdraw somebody else's sign-up
    local before = copy.signups[SON].state
    E.receive(G, FOR, E.relaySignupPacket(ev, SON, { state = "out", role = "D", alt = "", note = "", rev = 9, at = clock, lootAck = 0 }), ctx(FOR))
    check("a stranger's forwarded withdrawal is not applied", copy.signups[SON].state, before)
    -- withdrawn announcement revokes the proof
    as("mine", NEP)
    tw.setShare(false)
    local revoke = P.outgoing()
    check("a revoke is offered once", revoke ~= nil and revoke:match("^F:%d+:%-$") ~= nil, true)
    as("theirs", FOR)
    P.receive(revoke, "Neptunia Nimrisdottir")
    check("the proof is gone after the revoke", P.proven(SON, NEP), false)
end

-- 5. Sending side: packets and pending announcements --------------------------------------------------------------------
do
    local ev = newEvent()
    as("mine", NEP)
    local s, released = E.signUp(ev, NEP, { state = "in", role = "D", member = SON }, clock + 10)
    check("the sign-up is announced with the member's name", E.relaySignupPacket(ev, SON, s):match("^EU~") ~= nil, true)
    check("the packet fits one message", #E.relaySignupPacket(ev, SON, s) <= 255, true)
    check("nothing was released", #released, 0)
    check("it is marked for announcement", ev.signups[SON].byOther, NEP)
    -- after the next login of that character it is re-sent as its own sign-up and the mark disappears
    as("mine", SON)
    check("the character finds its own sign-up", E.signupsOfPlayer(ev, SON)[1].member, SON)
end

-- 6. Reload: the data is the saved data ---------------------------------------------------------------------------------
do
    local ev = newEvent()
    E.signUp(ev, SON, { state = "in", role = "D" }, clock + 10)
    I.attach(mine)
    as("mine", NEP)
    check("after reload the twink still finds the sign-up", active(E.all(G)[E.id(ORG, ev.token)], NEP), 1)
    check("... and the roster counts one", E.roster(E.all(G)[E.id(ORG, ev.token)]).counts.pending, 1)
end

-- 7. Wiring (source checks) ---------------------------------------------------------------------------------------------
local function read(path) local f = assert(io.open(path, "rb")); local data = f:read("*a"); f:close(); return (data:gsub(string.char(13), "")) end
local toc = read("ForeverGuild/ForeverGuild.toc")
check("Players.lua is loaded after Twinks.lua and before Events.lua", toc:find("Twinks%.lua%s+Players%.lua") ~= nil
    and toc:find("Players%.lua.-Events%.lua") ~= nil, true)
local guild = read("ForeverGuild/ForeverGuild.lua")
check("F messages use the role prefix", guild:find('message:match("^[RASMF]:") and rolePrefix', 1, true) ~= nil, true)
check("F messages reach Players.receive", guild:find("addon.players.receive(message, sender)", 1, true) ~= nil, true)
check("events use the player check", guild:find("addon.events.sameplayer", 1, true) ~= nil, true)
local wizard = read("ForeverGuild/EventWizard.lua")
check("the dialog sends the result through the one path", wizard:find("UI.sendSignupResult(ctx, current, member, result, released)", 1, true) ~= nil, true)
local ui = read("ForeverGuild/EventsUI.lua")
check("a character that is not the logged in one never triggers the calendar",
    ui:find("if member and not events.same(member, me) then", 1, true) ~= nil, true)

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
