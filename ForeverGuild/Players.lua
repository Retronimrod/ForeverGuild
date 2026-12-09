local _, addon = ...
-- Player identity: which characters belong to the same player, and what that allows.
--
-- Three levels, all on top of the existing identity (Identity.lua) and the own-character list (Twinks.lua):
--
--   character   the Blizzard GUID of one character (identity.members / UnitGUID). Creator and editor of a record are
--               characters and never change retroactively.
--   player      the set of characters that are provably the same player ("family"). It does not depend on which
--               character is the main: choosing another main changes nothing here.
--   main        only a display and chat tag choice (Twinks.lua). It is NOT a proof of anything.
--
-- Proof of "same player":
--   * on this client: both characters are in the account's own list (saved.own). Only a real login registers a
--     character there, so nobody can add a foreign character.
--   * on other clients: BOTH characters have announced each other ("F:" message). Every announcement is sent by the
--     character itself and tied to the server-reported sender (identity.sender), so a player can only vouch for
--     characters that vouch back. Declaring somebody else's character as "mine" gives no right at all.
--
-- A shared main/twink assignment ("M:") is deliberately not a proof. Announcements are only sent while the player has
-- switched on sharing (default off) and are withdrawn once when it is switched off again.
local players = {}
addon.players = players

players.MAX = 10 -- characters in one announcement (one chat message holds 255 bytes)

local function identity() return addon.identity end
local function twinks() return addon.twinks end
local function isGUID(value) return identity().isGUID(value) end

local function guildFamilies(create)
    local key = identity().currentGuild
    local guilds = identity().saved.guilds
    if not key or type(guilds) ~= "table" then return nil end
    local guild = guilds[key]
    if not guild then
        if not create then return nil end
        guild = {}
        guilds[key] = guild
    end
    if type(guild.families) ~= "table" then
        if not create then return nil end
        guild.families = {}
    end
    return guild.families
end

-- GUID of a character given as GUID or name (names only through the guild's member list / own characters).
function players.guid(value)
    if value == nil then return nil end
    return twinks().resolve(value)
end

function players.isOwn(value)
    local guid = players.guid(value)
    return guid ~= nil and twinks().isOwn(guid)
end

-- What a character announced (set of GUIDs) or nil.
local function declared(guid)
    local families = guildFamilies(false)
    local entry = families and families[guid]
    return entry and entry.set or nil
end

-- Are these two different characters provably the same player?
function players.proven(a, b)
    if not (isGUID(a) and isGUID(b)) or a == b then return false end
    local tw = twinks()
    if tw.isOwn(a) and tw.isOwn(b) then return true end
    local fromA, fromB = declared(a), declared(b)
    return fromA ~= nil and fromB ~= nil and fromA[b] == true and fromB[a] == true
end

-- Same character or provably the same player. Unknown names never match (no guessing).
function players.same(a, b)
    if a == nil or b == nil then return false end
    local x, y = players.guid(a), players.guid(b)
    if not x or not y then return false end
    return x == y or players.proven(x, y)
end

-- May `actor` manage a record whose creator is `owner`? The one question every ownership check asks.
-- Only the player's own characters qualify; guild ranks and the shared main/twink assignment play no part.
function players.mayAct(actor, owner)
    return players.same(actor, owner)
end

-- All characters provably belonging to the player of `value` (itself first, then by name).
function players.family(value)
    local guid = players.guid(value)
    if not guid then return {} end
    local list = { guid }
    local tw = twinks()
    if tw.isOwn(guid) then
        for _, other in ipairs(tw.ownGUIDs()) do if other ~= guid then list[#list + 1] = other end end
    else
        local from = declared(guid)
        for other in pairs(from or {}) do
            if other ~= guid and players.proven(guid, other) then list[#list + 1] = other end
        end
    end
    local first = table.remove(list, 1)
    table.sort(list, function(a, b)
        return (twinks().nameOf(a) or a) < (twinks().nameOf(b) or b)
    end)
    table.insert(list, 1, first)
    return list
end

-- The characters of the logged in player: GUID, name, class, level, "main"/"twink"/nil. The current one is marked.
function players.ownCharacters()
    return twinks().ownList()
end

------------------------------------------------------------------------------
-- Announcement "F:<revision>:<GUID,GUID,...>" (or "F:<revision>:-" to withdraw) on the role prefix
------------------------------------------------------------------------------
-- The message the logged in character should send now and the function that records it as sent; nil when there is
-- nothing to say (sharing never on). Same contract as Twinks.outgoing.
function players.outgoing()
    local tw = twinks()
    local guid = tw.api.guid()
    if not isGUID(guid) or not tw.isOwn(guid) then return nil end
    local f = tw.data()
    if type(f.famPublished) ~= "table" then f.famPublished = {} end
    local desired
    if f.share then
        local list = { guid }
        for _, other in ipairs(tw.ownGUIDs()) do
            if other ~= guid and #list < players.MAX then list[#list + 1] = other end
        end
        desired = table.concat(list, ",")
    end
    local current = f.famPublished[guid]
    if desired == nil and current == nil then return nil end
    local differs = desired ~= current
    local revision = tonumber(f.famRev) or 0
    if differs then revision = math.max(revision + 1, tw.api.now() * 1000) end
    local message = ("F:%.0f:%s"):format(revision, desired or "-")
    return message, function()
        f.famRev = math.max(tonumber(f.famRev) or 0, revision)
        f.famPublished[guid] = desired
    end, differs
end

-- Incoming announcement. The sender (as the server reports it) is the character that vouches for the listed ones.
function players.receive(message, sender)
    local revision, list = tostring(message):match("^F:(%d+):([%x%-,Player]+)$")
    if not revision or #message > 255 then return false end
    revision = tonumber(revision)
    local ident = identity()
    local guid = ident.sender(sender)
    if not guid or guid == ident.selfGUID or twinks().isOwn(guid) then return false end
    if revision > twinks().api.now() * 1000 + 60000 then return false end
    local families = guildFamilies(true)
    if not families then return false end
    local previous = families[guid]
    if previous and revision <= previous.rev then return false end
    local set = {}
    if list ~= "-" then
        local count = 0
        for item in list:gmatch("[^,]+") do
            if not isGUID(item) then return false end
            count = count + 1
            if count > players.MAX then return false end
            set[item] = true
        end
        set[guid] = true
    end
    families[guid] = { rev = revision, set = next(set) and set or {}, at = twinks().api.now() }
    twinks().changed()
    return true
end

-- Drops announcements of characters that left the guild (when the member list is known).
function players.prune()
    local ident = identity()
    local families = guildFamilies(false)
    if not families or not ident.ready() then return 0 end
    local removed = 0
    for guid in pairs(families) do
        if not ident.members[guid] then families[guid] = nil; removed = removed + 1 end
    end
    return removed
end

-- Diagnostic lines (no GUID lists, only counts).
function players.diagnosticLines()
    local families = guildFamilies(false) or {}
    local count, mutual = 0, 0
    for guid, entry in pairs(families) do
        count = count + 1
        for other in pairs(entry.set) do
            if other ~= guid and players.proven(guid, other) then mutual = mutual + 1 end
        end
    end
    return { ("player identity: %d own characters, %d announcements received, %d proven links"):format(
        #twinks().ownGUIDs(), count, mutual) }
end
