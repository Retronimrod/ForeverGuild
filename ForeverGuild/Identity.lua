local _, addon = ...
-- Identity: guild and character identities provided by Blizzard.
--
--   guild      C_Club.GetGuildClubId()                      (club ID, confirmed on WoW Forever)
--   character  UnitGUID("player") / ClubMemberInfo.guid    ("Player-6941-00600928", confirmed)
--   membership club ID + memberId                          (memberId alone is not unique)
--
-- Names are only used for display and where game APIs need a name. A name is mapped to a
-- GUID only through the member list of the own guild (server data): exactly by its full
-- spelling ("Sonarok Nimrison", "Sonarok Nimrison-", "Sonarok-Nimrison" on Forever where
-- realms are empty), or by the given name alone when exactly one member has it.
--
-- The WoW API is reached through identity.api (replaceable in tests). Nothing here sends
-- messages; ForeverGuild.lua calls identity.refresh() after guild roster updates.
local identity = {}
addon.identity = identity

identity.MIGRATION = 1          -- version of the data migration to GUID identities
identity.REJECT_MAX = 60        -- rejected identities kept for the diagnostics

local function isGUID(value)
    return type(value) == "string" and value:match("^Player%-%d+%-%x+$") ~= nil
end
identity.isGUID = isGUID

-- WoW API access (guarded; every call may be missing or fail on this client).
identity.api = {
    clubId = function()
        if not (C_Club and C_Club.GetGuildClubId) then return nil end
        local ok, id = pcall(C_Club.GetGuildClubId)
        return ok and id or nil
    end,
    selfGUID = function() return UnitGUID and UnitGUID("player") or nil end,
    selfInfo = function(clubId)
        if not (C_Club and C_Club.GetMemberInfoForSelf) then return nil end
        local ok, info = pcall(C_Club.GetMemberInfoForSelf, clubId)
        return ok and type(info) == "table" and info or nil
    end,
    members = function(clubId)
        if not (C_Club and C_Club.GetClubMembers and C_Club.GetMemberInfo) then return nil end
        local ok, ids = pcall(C_Club.GetClubMembers, clubId)
        if not ok or type(ids) ~= "table" then return nil end
        local list = {}
        for _, memberId in ipairs(ids) do
            local okInfo, info = pcall(C_Club.GetMemberInfo, clubId, memberId)
            if okInfo and type(info) == "table" then list[#list + 1] = info end
        end
        return list
    end,
}

-- State of the current session (rebuilt by refresh); persistent data in identity.saved.
identity.clubId, identity.selfGUID, identity.selfMemberId, identity.selfName = nil, nil, nil, nil
identity.members, identity.byName, identity.byGiven, identity.byMemberId, identity.byRosterKey = {}, {}, {}, {}, {}
identity.variants, identity.rejects = {}, {}
identity.stats = { source = "none", scans = 0, clubMembers = 0, rosterGUIDs = 0, withoutGUID = 0, ambiguous = 0 }
identity.saved = { version = 0, names = {}, guilds = {}, migrations = {} }

function identity.attach(saved)
    if type(saved) ~= "table" then return end
    saved.names = type(saved.names) == "table" and saved.names or {}
    saved.guilds = type(saved.guilds) == "table" and saved.guilds or {}
    saved.migrations = type(saved.migrations) == "table" and saved.migrations or {}
    identity.saved = saved
end

identity.lower = string.lower
identity.localRealm = nil -- normalized realm of this client ("" on WoW Forever)

-- Full spelling key: "given surname" plus "-realm" only for another realm. Spellings with
-- the realm part on Forever (UnitFullName: "Sonarok-Nimrison") are given name + surname.
function identity.nameKey(name)
    if type(name) ~= "string" then return nil end
    local base, suffix = name:match("^%s*([^%-]-)%s*%-%s*(.-)%s*$")
    if not base then base, suffix = name:match("^%s*(.-)%s*$"), "" end
    if base == "" then return nil end
    base = base:gsub("%s+", " ")
    suffix = suffix:gsub("[%s%-]", "")
    local lower = identity.lower
    if suffix ~= "" and not base:find(" ", 1, true) and identity.localRealm == "" then
        base, suffix = base .. " " .. suffix, ""
    elseif suffix ~= "" and identity.localRealm and lower(suffix) == lower((identity.localRealm:gsub("[%s%-]", ""))) then
        suffix = ""
    end
    return lower(base) .. (suffix ~= "" and ("-" .. lower(suffix)) or "")
end

local function givenKey(key) return key and key:match("^([^%s%-]+)") end

-- Rebuilds the member index. rosterEntries: optional list { name, guid, key } from
-- GetGuildRosterInfo (fallback and link to ForeverGuild's roster keys).
function identity.refresh(rosterEntries, keyOf)
    local api = identity.api
    local clubId = api.clubId()
    identity.clubId = clubId
    identity.selfGUID = api.selfGUID() or identity.selfGUID
    local members, byName, byGiven, byMemberId = {}, {}, {}, {}
    local stats = { source = "none", scans = (identity.stats.scans or 0) + 1, clubMembers = 0, rosterGUIDs = 0,
        withoutGUID = 0, ambiguous = 0, selfInfo = false, selfRankOrder = nil }
    local function add(guid, name, extra)
        if not isGUID(guid) then
            if name then stats.withoutGUID = stats.withoutGUID + 1 end
            return
        end
        local entry = members[guid] or { guid = guid }
        members[guid] = entry
        for key, value in pairs(extra or {}) do if value ~= nil then entry[key] = value end end
        if type(name) == "string" and name ~= "" then
            entry.name = entry.name or name:match("^([^%-]+)") or name
            local key = identity.nameKey(name)
            if key then
                if byName[key] and byName[key] ~= guid then stats.ambiguous = stats.ambiguous + 1; byName[key] = false
                elseif byName[key] == nil then byName[key] = guid end
                local given = givenKey(key)
                if given then
                    if byGiven[given] and byGiven[given] ~= guid then byGiven[given] = false
                    elseif byGiven[given] == nil then byGiven[given] = guid end
                end
            end
            identity.saved.names[guid] = entry.name
        end
    end
    if clubId then
        local list = api.members(clubId)
        if list then
            stats.source = "club"
            for _, info in ipairs(list) do
                local online = info.presence ~= nil and info.presence ~= 3 and info.presence ~= 0
                add(info.guid, info.name, { memberId = info.memberId, rank = info.guildRank, rankOrder = info.guildRankOrder,
                    online = online, classID = info.classID, level = info.level, club = true,
                    -- Guild note and current zone (ClubMemberInfo.memberNote/zone, confirmed for the own entry).
                    memberNote = type(info.memberNote) == "string" and info.memberNote or nil,
                    zone = online and type(info.zone) == "string" and info.zone ~= "" and info.zone or nil })
                if isGUID(info.guid) then
                    stats.clubMembers = stats.clubMembers + 1
                    if info.memberId then byMemberId[info.memberId] = info.guid end
                end
            end
        end
        local self = api.selfInfo(clubId)
        if self then
            stats.selfInfo = true
            stats.selfRankOrder = self.guildRankOrder
            identity.selfMemberId = self.memberId
            identity.selfName = self.name
            if isGUID(self.guid) then identity.selfGUID = self.guid end
            add(self.guid, self.name, { memberId = self.memberId, rank = self.guildRank, rankOrder = self.guildRankOrder,
                isSelf = true, club = true, memberNote = type(self.memberNote) == "string" and self.memberNote or nil,
                zone = type(self.zone) == "string" and self.zone ~= "" and self.zone or nil })
            if self.memberId and isGUID(self.guid) then byMemberId[self.memberId] = self.guid end
        end
    end
    local unresolved = {}
    for _, row in ipairs(rosterEntries or {}) do
        local guid = row.guid
        -- No GUID from the roster: take the club entry with exactly this full spelling.
        if not isGUID(guid) and row.name then
            local key = identity.nameKey(row.name)
            guid = key and byName[key] or nil
        end
        if isGUID(row.guid) then stats.rosterGUIDs = stats.rosterGUIDs + 1 end
        if stats.source == "none" and isGUID(row.guid) then stats.source = "roster" end
        if isGUID(guid) then
            add(guid, row.name, { rosterKey = row.key, rankIndex = row.rankIndex, online = row.online })
        elseif row.key then
            -- Without a GUID the member stays assigned by name only (diagnostics: unresolved).
            unresolved[#unresolved + 1] = row.key
        end
    end
    table.sort(unresolved)
    identity.unresolved = unresolved
    -- Own character: UnitGUID is authoritative even before the member list is loaded.
    if identity.selfGUID then
        local own = members[identity.selfGUID] or { guid = identity.selfGUID }
        members[identity.selfGUID] = own
        own.isSelf = true
        if keyOf and identity.selfKey then own.rosterKey = own.rosterKey or identity.selfKey end
    end
    -- Roster keys of club entries (ForeverGuild's key for each name), for name based modules.
    if keyOf then
        for _, entry in pairs(members) do
            if not entry.rosterKey and entry.name then entry.rosterKey = keyOf(entry.name) end
        end
    end
    local byRosterKey = {}
    for guid, entry in pairs(members) do if entry.rosterKey then byRosterKey[entry.rosterKey] = guid end end
    identity.members, identity.byName, identity.byGiven, identity.byMemberId = members, byName, byGiven, byMemberId
    identity.byRosterKey = byRosterKey
    identity.stats = stats
    if clubId and identity.currentGuild then
        local guild = identity.saved.guilds[identity.currentGuild] or {}
        identity.saved.guilds[identity.currentGuild] = guild
        if guild.clubId and guild.clubId ~= clubId then
            guild.previousClubId, guild.changedAt = guild.clubId, identity.now and identity.now() or nil
        end
        guild.clubId = clubId
    end
    return stats
end

function identity.ready()
    return next(identity.members) ~= nil and (identity.stats.clubMembers > 0 or identity.stats.rosterGUIDs > 0)
end

-- GUID of a character given by GUID or any spelling of its name; nil if not unique.
function identity.guidOf(value)
    if value == nil then return nil end
    if isGUID(value) then return value end
    local key = identity.nameKey(value)
    if not key then return nil end
    local guid = identity.byName[key]
    if guid then return guid end
    if guid == false then return nil end
    -- Only the given name (no surname known): unique given names only.
    if not key:find(" ", 1, true) then
        local byGiven = identity.byGiven[givenKey(key)]
        if byGiven then return byGiven end
    end
    return nil
end

function identity.member(value)
    local guid = identity.guidOf(value)
    return guid and identity.members[guid] or nil, guid
end

-- Confirmed member of the own guild (club member list or roster with GUID).
function identity.isMember(value)
    local entry = identity.member(value)
    return entry ~= nil and (entry.club or entry.rosterKey ~= nil or entry.isSelf == true)
end

function identity.nameOf(value)
    local entry, guid = identity.member(value)
    if entry and entry.name then return entry.name end
    if guid and identity.saved.names[guid] then return identity.saved.names[guid] end
    if not isGUID(value) and type(value) == "string" then return value:match("^([^%-]+)") or value end
end

function identity.guidOfRosterKey(key)
    return key and identity.byRosterKey[key] or nil
end

function identity.rosterKey(value)
    local entry = identity.member(value)
    return entry and entry.rosterKey or nil
end

function identity.selfId(fallback)
    return identity.selfGUID or fallback
end

-- Sender of an addon message (name reported by the server) as GUID. A GUID claimed in a
-- packet is only trusted when it equals this value.
function identity.sender(name)
    local guid = identity.guidOf(name)
    if guid and identity.members[guid] then
        local key = identity.nameKey(name)
        if key and key ~= identity.nameKey(identity.members[guid].name or "") then identity.variants[key] = guid end
        return guid
    end
end

function identity.verify(senderName, claimed)
    local guid = identity.sender(senderName)
    return guid ~= nil and guid == claimed
end

function identity.reject(reason, sender, detail, now)
    local list = identity.rejects
    list[#list + 1] = { at = now, reason = reason, sender = sender, detail = detail }
    while #list > identity.REJECT_MAX do table.remove(list, 1) end
end

-- Migration of the event data to GUIDs (repeatable, never changes IDs or removes data).
-- Owners keep their stored spelling (it is part of the event ID); the resolved GUID is
-- added as ownerGUID. Sign-ups, decisions and co-organizers are re-keyed to GUIDs only
-- when the name resolves uniquely; the higher revision wins if both keys exist.
function identity.migrateEvents(root, now, guild)
    local result = { version = identity.MIGRATION, at = now, events = 0, owners = 0, members = 0, pending = 0, merged = 0 }
    local pendingNames = {}
    local function rekey(map, revField)
        for name, value in pairs(map) do
            if not isGUID(name) then
                local guid = identity.guidOf(name)
                if guid then
                    local existing = map[guid]
                    if existing then
                        result.merged = result.merged + 1
                        if (value[revField] or 0) > (existing[revField] or 0) then map[guid] = value end
                    else
                        map[guid] = value
                    end
                    map[name] = nil
                    result.members = result.members + 1
                else
                    result.pending = result.pending + 1
                    pendingNames[name] = true
                end
            end
        end
    end
    if type(root) == "table" then
        for _, ev in pairs(root.events or {}) do
            result.events = result.events + 1
            if not isGUID(ev.owner) and not ev.ownerGUID then
                local guid = identity.guidOf(ev.owner)
                if guid then ev.ownerGUID = guid; result.owners = result.owners + 1
                else result.pending = result.pending + 1; pendingNames[ev.owner] = true end
            end
            -- pairs() over a table while moving keys: collect first.
            local signups, decisions = {}, {}
            for name, value in pairs(ev.signups or {}) do signups[name] = value end
            for name, value in pairs(ev.decisions or {}) do decisions[name] = value end
            rekey(signups, "rev")
            rekey(decisions, "drev")
            if ev.signups then ev.signups = signups end
            if ev.decisions then ev.decisions = decisions end
            for index, name in ipairs(ev.coorg or {}) do
                if not isGUID(name) then
                    local guid = identity.guidOf(name)
                    if guid then ev.coorg[index] = guid; result.members = result.members + 1
                    else result.pending = result.pending + 1; pendingNames[name] = true end
                end
            end
        end
        for _, series in pairs(root.series or {}) do
            if not isGUID(series.owner) then
                local guid = identity.guidOf(series.owner)
                if guid then series.owner = guid; result.owners = result.owners + 1 end
            end
        end
    end
    result.unresolved = {}
    for name in pairs(pendingNames) do result.unresolved[#result.unresolved + 1] = name end
    table.sort(result.unresolved)
    identity.saved.migrations["events:" .. tostring(guild)] = result
    identity.lastMigration = result
    return result
end

function identity.migrationDue(guild)
    local done = identity.saved.migrations["events:" .. tostring(guild)]
    return not done or (done.version or 0) < identity.MIGRATION or (done.pending or 0) > 0
end

-- Diagnostic section "Identity".
function identity.diagnosticLines(stamp, player)
    local stats = identity.stats
    local lines = { "", "== Identity ==" }
    lines[#lines + 1] = ("club ID %s | own GUID %s | own member ID %s | club name of self %s | ForeverGuild name %s"):format(
        tostring(identity.clubId), tostring(identity.selfGUID), tostring(identity.selfMemberId), tostring(identity.selfName),
        tostring(player))
    lines[#lines + 1] = ("local realm %q | source %s | scans %d | club members %d | roster GUIDs %d | without GUID %d | ambiguous names %d"):format(
        tostring(identity.localRealm), stats.source, stats.scans or 0, stats.clubMembers or 0, stats.rosterGUIDs or 0,
        stats.withoutGUID or 0, stats.ambiguous or 0)
    local count, withRoster = 0, 0
    for _, entry in pairs(identity.members) do
        count = count + 1
        if entry.rosterKey then withRoster = withRoster + 1 end
    end
    lines[#lines + 1] = ("members with GUID %d | linked to roster entries %d | own guildRankOrder %s (roster rankIndex %s)"):format(
        count, withRoster, tostring(stats.selfRankOrder),
        tostring(identity.selfGUID and identity.members[identity.selfGUID] and identity.members[identity.selfGUID].rankIndex))
    local variants = {}
    for key, guid in pairs(identity.variants) do variants[#variants + 1] = key .. " -> " .. guid end
    table.sort(variants)
    local open = identity.unresolved or {}
    lines[#lines + 1] = ("roster members without GUID %d%s"):format(#open,
        #open > 0 and (": " .. table.concat(open, ", ", 1, math.min(#open, 20))) or "")
    lines[#lines + 1] = "name variants seen: " .. (#variants > 0 and table.concat(variants, "; ") or "-")
    local migration = identity.lastMigration or (identity.currentGuild and identity.saved.migrations["events:" .. identity.currentGuild])
    if migration then
        lines[#lines + 1] = ("event migration v%d at %s: %d events, %d owners and %d members resolved, %d merged, %d pending"):format(
            migration.version or 0, stamp(migration.at), migration.events or 0, migration.owners or 0, migration.members or 0,
            migration.merged or 0, migration.pending or 0)
        if migration.unresolved and #migration.unresolved > 0 then
            lines[#lines + 1] = "unresolved identities: " .. table.concat(migration.unresolved, ", ")
        end
    else
        lines[#lines + 1] = "event migration: not run yet (waiting for guild member data)"
    end
    lines[#lines + 1] = ("-- rejected identities (latest %d)"):format(#identity.rejects)
    for _, entry in ipairs(identity.rejects) do
        lines[#lines + 1] = ("%s %s from %s %s"):format(stamp(entry.at), entry.reason, tostring(entry.sender), entry.detail or "")
    end
    return lines
end
