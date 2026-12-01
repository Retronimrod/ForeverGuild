-- Tests for Identity.lua: Blizzard guild club ID and character GUIDs, member index, name
-- spellings of WoW Forever, sender verification, migration of event data, diagnostics.
-- The WoW API is replaced by a mock built from the values confirmed in the Forever client
-- (C_Club.GetMemberInfoForSelf of Sonarok, guild "Evoke", realm names empty).
-- Usage: lua tools/test_identity.lua   (from the repository root)
local fails = 0
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end
local addon = {}
assert(loadfile("ForeverGuild/Identity.lua"))("ForeverGuild", addon)
local I = addon.identity
I.localRealm = ""

local SON, GRU, TWIN, BOB, MAL = "Player-6941-00600928", "Player-6941-00600A11", "Player-6941-00600B22",
    "Player-6941-00600C33", "Player-6941-00600D44"
local club = 4242
local members = {
    { guid = SON, memberId = 2, name = "Sonarok Nimrison", guildRank = "Trial", guildRankOrder = 6, classID = 7, presence = 1, isSelf = true },
    { guid = GRU, memberId = 5, name = "Gruffi Og", guildRank = "Member", guildRankOrder = 4, presence = 3 },
    { guid = TWIN, memberId = 7, name = "Sonarok Andersson", guildRank = "Member", guildRankOrder = 4, presence = 3 },
    { guid = BOB, memberId = 9, name = "Bob", guildRank = "Member", guildRankOrder = 4, presence = 1 },
}
local apiClub, apiMembers = club, members
I.api = {
    clubId = function() return apiClub end,
    selfGUID = function() return SON end,
    selfInfo = function(id) if id == club then return members[1] end end,
    members = function(id) if id == club then return apiMembers end end,
}
local saved = {}
I.attach(saved)
I.currentGuild = ":Evoke"
I.now = function() return 1000 end
local function keyOf(name) return (name:match("^([^%-]+)") or name):gsub("%s+$", "") .. "-" end

-- 1. Club data ----------------------------------------------------------------------------------------
local stats = I.refresh({}, keyOf)
check("club data used", stats.source, "club")
check("club members counted", stats.clubMembers, 4)
check("own GUID", I.selfGUID, SON)
check("own member ID", I.selfMemberId, 2)
check("own rank order kept for the diagnostics", stats.selfRankOrder, 6)
check("ready", I.ready(), true)

-- 2. Spellings of the same character ----------------------------------------------------------------------
for _, spelling in ipairs({ "Sonarok-Nimrison", "Sonarok Nimrison-", "Sonarok Nimrison", "sonarok nimrison", " Sonarok  Nimrison " }) do
    check("spelling '" .. spelling .. "'", I.guidOf(spelling), SON)
end
check("Gruffi-Og (UnitFullName form)", I.guidOf("Gruffi-Og"), GRU)
check("Gruffi Og- (addon message form)", I.guidOf("Gruffi Og-"), GRU)
check("GUID resolves to itself", I.guidOf(GRU), GRU)
check("given name of two members is not resolved", I.guidOf("Sonarok"), nil)
check("other surname is another character", I.guidOf("Sonarok Andersson-"), TWIN)
check("unique given name without surname", I.guidOf("Bob-"), BOB)
check("unknown character", I.guidOf("Fremder Irgendwer-"), nil)
check("member ID belongs to the club", I.byMemberId[5], GRU)

-- 3. Membership and sender verification ---------------------------------------------------------------------
check("member", I.isMember("Gruffi Og-"), true)
check("foreign GUID is no member", I.isMember(MAL), false)
check("sender name gives the GUID", I.sender("Gruffi Og-"), GRU)
check("claimed GUID matches the sender", I.verify("Gruffi Og-", GRU), true)
check("claimed foreign GUID is refused", I.verify("Gruffi Og-", SON), false)
check("sender outside the guild has no identity", I.sender("Fremder Irgendwer-"), nil)
check("online state from presence", I.members[BOB].online, true)
check("offline state from presence", I.members[GRU].online, false)
check("display name", I.nameOf(GRU), "Gruffi Og")

-- 4. Roster link (ForeverGuild keys) and roster fallback -------------------------------------------------------
I.refresh({ { name = "Gruffi Og", guid = GRU, key = "Gruffi Og-", rankIndex = 3, online = false },
    { name = "Neuling", guid = nil, key = "Neuling-" } }, keyOf)
check("roster key of a GUID", I.rosterKey(GRU), "Gruffi Og-")
check("GUID of a roster key", I.guidOfRosterKey("Gruffi Og-"), GRU)
check("roster member without GUID stays unresolved", I.unresolved[1], "Neuling-")
apiMembers = nil
local fallback = I.refresh({ { name = "Gruffi Og", guid = GRU, key = "Gruffi Og-" } }, keyOf)
check("without club member list: own entry via GetMemberInfoForSelf", I.guidOf("Sonarok Nimrison"), SON)
check("roster GUIDs used when the club list is missing", fallback.rosterGUIDs, 1)
check("member from the roster fallback", I.isMember("Gruffi Og-"), true)
apiMembers = members

-- 5. Name change and guild change -----------------------------------------------------------------------------------
members[2].name = "Gruffi Steinbart"
I.refresh({}, keyOf)
check("renamed character keeps its GUID", I.guidOf("Gruffi Steinbart-"), GRU)
check("old name no longer resolves", I.guidOf("Gruffi Og-"), nil)
members[2].name = "Gruffi Og"
apiClub = 5151
I.refresh({}, keyOf)
check("guild change recorded", saved.guilds[":Evoke"].previousClubId, club)
check("member list of the other club not mixed in", I.isMember("Gruffi Og-"), false)
apiClub = club
I.refresh({}, keyOf)

-- 6. Migration of event data (repeatable, IDs unchanged) -----------------------------------------------------------
local root = { events = {
    ["Sonarok-Nimrison/100-1"] = { owner = "Sonarok-Nimrison", token = "100-1", rev = 3,
        signups = { ["Gruffi Og-"] = { rev = 2, state = "in" }, ["Alt Unbekannt-"] = { rev = 1, state = "in" },
            [GRU] = { rev = 1, state = "out" } },
        decisions = { ["Gruffi Og-"] = { drev = 1, d = "C" } }, coorg = { "Bob-" } },
}, tombs = { ["Sonarok-Nimrison/90-1"] = 900 }, series = { ["100-1"] = { owner = "Sonarok-Nimrison" } } }
local result = I.migrateEvents(root, 1000, ":Evoke")
local ev = root.events["Sonarok-Nimrison/100-1"]
check("event ID unchanged", ev ~= nil, true)
check("owner spelling kept (part of the ID)", ev.owner, "Sonarok-Nimrison")
check("owner GUID added", ev.ownerGUID, SON)
check("sign-up moved to the GUID, higher revision wins", ev.signups[GRU].rev, 2)
check("old name key removed", ev.signups["Gruffi Og-"], nil)
check("unresolvable sign-up kept", ev.signups["Alt Unbekannt-"] ~= nil, true)
check("decision moved", ev.decisions[GRU] and ev.decisions[GRU].d, "C")
check("co-organizer moved", ev.coorg[1], BOB)
check("series owner moved", root.series["100-1"].owner, SON)
check("tombstones untouched", root.tombs["Sonarok-Nimrison/90-1"], 900)
check("pending counted", result.pending, 1)
check("merged counted", result.merged, 1)
check("unresolved listed", result.unresolved[1], "Alt Unbekannt-")
check("migration due again while something is pending", I.migrationDue(":Evoke"), true)
local again = I.migrateEvents(root, 1100, ":Evoke")
check("second run changes nothing", again.members + again.owners, 0)
check("second run keeps the data", ev.signups[GRU].rev, 2)
members[#members + 1] = { guid = "Player-6941-00600E55", memberId = 11, name = "Alt Unbekannt", presence = 3 }
I.refresh({}, keyOf)
local late = I.migrateEvents(root, 1200, ":Evoke")
check("resolved later when the member appears", ev.signups["Player-6941-00600E55"] ~= nil and late.pending == 0, true)
check("no migration due any more", I.migrationDue(":Evoke"), false)

-- 7. Diagnostics -----------------------------------------------------------------------------------------------------
I.reject("organizer not in guild", "Mallory-", "EH", 1300)
local lines = table.concat(I.diagnosticLines(function(t) return tostring(t) end, "Sonarok-Nimrison"), "\n")
check("identity section", lines:find("== Identity ==", 1, true) ~= nil, true)
check("club ID listed", lines:find("club ID " .. club, 1, true) ~= nil, true)
check("own GUID listed", lines:find(SON, 1, true) ~= nil, true)
check("migration result listed", lines:find("event migration v1", 1, true) ~= nil, true)
check("rejections listed", lines:find("organizer not in guild from Mallory-", 1, true) ~= nil, true)
for index = 1, 100 do I.reject("x", "y", nil, index) end
check("rejection list bounded", #I.rejects <= I.REJECT_MAX, true)

print(fails == 0 and "\nALL OK" or ("\n%d FAILED"):format(fails))
os.exit(fails == 0 and 0 or 1)
