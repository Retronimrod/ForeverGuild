local _, addon = ...
-- Groups & events: shared event model, life cycle, sign-ups, waitlist, recurring series,
-- reminders and the guild sync protocol. Pure logic without frames; the WoW API is only
-- reached through arguments, so the module is testable outside the client.
--
-- Sync model (no central server):
--   * The organizer owns the event data (header + text parts) and the decisions about
--     participants. Every change raises the event revision; older data is ignored.
--   * Each member owns their own sign-up (state, role, alternative roles, note) with a
--     member revision. A decision refers to the sign-up revision it was made for, so a
--     sign-up that the organizer has not seen yet is never shown as confirmed.
--   * Cancelled and completed events cannot be reopened by older packets, and locally
--     removed events are kept as tombstones so synchronization cannot bring them back.
local events = {}
addon.events = events

local DAY, HOUR = 86400, 3600
events.MAX_AHEAD = 60 * DAY          -- latest start that is accepted
events.SERIES_AHEAD = 4              -- future occurrences that exist at the same time
events.SERIES_MAX = 12               -- occurrences of one series in total
events.SHARE_EVERY = 150             -- organizer re-share interval (seconds)
events.SIGNUP_SHARE_EVERY = 210      -- member re-share interval for their own sign-up
events.PACKETS_PER_TICK = 6

-- Category catalog: key, English label, description, icon, banner art, default group model.
events.categories = {
    { key = "dungeon", label = "Dungeon", desc = "Dungeon runs, specific bosses or several runs in a row.",
      icon = "Interface\\Icons\\Spell_Arcane_PortalIronForge", art = "DungeonHall", model = "dungeon" },
    { key = "raid", label = "Raid", desc = "Planned raids and guild raids.",
      icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01", art = "BlackrockHall", model = "raid", soon = true },
    { key = "quest", label = "Quest group", desc = "Group quests, elite quests and quest chains.",
      icon = "Interface\\Icons\\INV_Misc_Map_01", art = "GuildHall", model = "free" },
    { key = "recipe", label = "Recipe run", desc = "Farm a specific crafting recipe together.",
      icon = "Interface\\Icons\\INV_Scroll_03", art = "GuildProfessions", model = "dungeon" , soon = true },
    { key = "gear", label = "Gear run", desc = "Farm weapons, armor or other items.",
      icon = "Interface\\Icons\\INV_Sword_04", art = "DungeonHall", model = "dungeon" , soon = true },
    { key = "material", label = "Material farming", desc = "Gather cloth, ore, herbs and more together.",
      icon = "Interface\\Icons\\INV_Ore_Copper_01", art = "GuildProfessions", model = "free" , soon = true },
    { key = "rep", label = "Reputation farming", desc = "Raise your standing with a faction together.",
      icon = "Interface\\Icons\\INV_Misc_Token_ArgentDawn", art = "GuildHall", model = "free" },
    { key = "level", label = "Leveling group", desc = "Quest and level up together.",
      icon = "Interface\\Icons\\Spell_Nature_Swiftness", art = "GuildHall", model = "free" , soon = true },
    { key = "profession", label = "Profession group", desc = "Level crafting professions together.",
      icon = "Interface\\Icons\\Trade_BlackSmithing", art = "GuildProfessions", model = "free" , retired = true },
    { key = "worldboss", label = "World boss", desc = "Gather a group for a world boss.",
      icon = "Interface\\Icons\\INV_Misc_Head_Dragon_Green", art = "BlackrockHall", model = "raid" , soon = true },
    { key = "pvp", label = "PvP", desc = "Battlegrounds and PvP together.",
      icon = "Interface\\Icons\\Ability_DualWield", art = "GuildAdministration", model = "free" , soon = true },
    { key = "guild", label = "Guild event", desc = "Guild meetings, contests and celebrations.",
      icon = "Interface\\Icons\\INV_Shirt_GuildTabard_01", art = "GuildHall", model = "open" , retired = true },
    { key = "help", label = "Help wanted", desc = "Get help with a personal task.",
      icon = "Interface\\Icons\\INV_Misc_Note_01", art = "GuildHall", model = "free" , retired = true },
    { key = "other", label = "Other", desc = "Any other activity you describe yourself.",
      icon = "Interface\\Icons\\INV_Misc_Bag_10", art = "GuildHall", model = "free" , retired = true },
}
-- Activities offered when creating an event (retired ones stay readable for older events).
events.creatable = {}
events.byCategory = {}
for index, category in ipairs(events.categories) do
    category.order = index
    events.byCategory[category.key] = category
    if not category.retired then events.creatable[#events.creatable + 1] = category end
end
-- Available activities first, "Coming Soon" afterwards (stable within each group).
table.sort(events.creatable, function(a, b)
    if (a.soon or false) ~= (b.soon or false) then return not a.soon end
    return a.order < b.order
end)

events.models = { dungeon = true, raid = true, free = true, open = true, custom = true }
events.goals = { "full", "bosses", "quest", "recipe", "gear", "multi", "custom" }
events.lootRules = { "need", "recipe", "item", "mats", "custom" }
events.roles = { "T", "H", "D" }
local validGoal, validLoot = {}, {}
for _, goal in ipairs(events.goals) do validGoal[goal] = true end
for _, rule in ipairs(events.lootRules) do validLoot[rule] = true end
local validStatus = { open = true, closed = true, started = true, done = true, cancelled = true }
local validState = { ["in"] = true, tent = true, out = true }
-- C confirmed, W waitlist, R declined by the organizer, A attended, N no-show; T entered tentatively and O declined
-- by the player (both written by an organizer, e.g. from the Blizzard calendar). Older versions ignore T and O.
local validDecision = { C = true, W = true, R = true, A = true, N = true, T = true, O = true }

-- Removes characters that would break the packet format or the chat/UI markup.
function events.clean(value, limit)
    value = tostring(value or ""):gsub("[%c|~;]", " "):gsub("%s+", " ")
    value = value:match("^%s*(.-)%s*$")
    if limit and #value > limit then
        value = value:sub(1, limit)
        -- Never cut a multi-byte UTF-8 character in half.
        while #value > 0 and value:byte(#value) >= 128 and value:byte(#value) < 192 do value = value:sub(1, -2) end
        if #value > 0 and value:byte(#value) >= 192 then value = value:sub(1, -2) end
    end
    return value
end

local function num(value)
    value = tonumber(value)
    if not value or value ~= value or value % 1 ~= 0 or value < 0 or value > 4294967295 then return nil end
    return value
end

function events.id(owner, token) return owner .. "/" .. token end

function events.token(now)
    ForeverGuildOrderSequence = (ForeverGuildOrderSequence or 0) + 1
    return ("%.0f-%d"):format(now, ForeverGuildOrderSequence)
end

local function tokenTime(token)
    return token and #token <= 24 and tonumber(token:match("^(%d+)%-%d+$"))
end

-- Storage -----------------------------------------------------------------------------------------

function events.store(guild)
    ForeverGuildEvents = ForeverGuildEvents or {}
    local root = ForeverGuildEvents[guild]
    if not root then
        root = {}
        ForeverGuildEvents[guild] = root
    end
    root.events = root.events or {}
    root.tombs = root.tombs or {}
    root.archived = root.archived or {}
    root.seen = root.seen or {}
    root.series = root.series or {}
    root.read = root.read or {}
    root.cal = root.cal or { links = {} }
    return root
end

function events.all(guild)
    if not guild then return {} end
    return events.store(guild).events
end

-- Life cycle ------------------------------------------------------------------------------------

-- End of an event: start plus a stored duration (older events). New events have no
-- duration, so their end is the start itself; nothing is invented.
function events.ends(ev)
    if ev.mode == "now" then return math.max(ev.expires or ev.starts, ev.starts) + (ev.duration or 0) * 60 end
    return ev.starts + (ev.duration or 0) * 60
end

-- An event that was never started moves to the history this long after its start/end.
-- It is shown as "Expired" there, never as completed; the organizer can still manage it.
events.GRACE = 6 * HOUR

-- Derived state: draft states are never stored; "ready" and "full" depend on the roster.
function events.state(ev, now, counts)
    if ev.status == "cancelled" then return "cancelled" end
    if ev.status == "done" then return "done" end
    if ev.status == "started" then return "started" end
    if ev.mode == "now" and now >= (ev.expires or ev.starts) then return "expired" end
    if ev.mode ~= "now" and now >= events.ends(ev) + events.GRACE then return "expired" end
    if ev.status == "closed" or (ev.deadline and now >= ev.deadline) then return "closed" end
    counts = counts or events.roster(ev).counts
    if counts.full then
        if ev.mode == "now" or ev.starts - now <= 30 * 60 then return "ready" end
        return "full"
    end
    return "open"
end

-- Active events appear in the group search; everything else belongs to the history.
function events.active(ev, now)
    local state = events.state(ev, now)
    if state == "cancelled" or state == "done" or state == "expired" then return false end
    -- A started event stays visible for a while so the organizer can complete it.
    if state == "started" then return now < events.ends(ev) + 2 * events.GRACE end
    return true
end

-- Identity ----------------------------------------------------------------------------------------------
-- WoW Forever spells the same character in several ways (diagnostics of 0.9.67):
--   UnitFullName("player")  -> "Sonarok", "Nimrison"  => own key "Sonarok-Nimrison"
--   CHAT_MSG_ADDON sender   -> "Sonarok Nimrison-"     (given name, surname, empty realm)
--   guild roster            -> "Sonarok Nimrison"
-- Forever has no realm names (GetNormalizedRealmName() is empty, the guild identity is
-- ":Evoke"), so the part after the hyphen is the surname there, never a realm. On clients
-- with real realm names that part stays the realm. events.localRealm is set by
-- ForeverGuild.lua at login (nil = unknown: the part after the hyphen is a realm).
events.localRealm = nil
events.lower = string.lower
-- Optional resolver (ForeverGuild.lua, Identity.lua): maps a GUID or any spelling of a
-- member's name to the character GUID, or nil when that is not unique.
events.resolve = nil
-- Optional display name of an identity (GUID), sent along with own events.
events.nameOf = nil

local function trim(value) return (value:gsub("^%s+", ""):gsub("%s+$", "")) end

-- Returns { given, surname, realm } (realm "" = own realm) or nil.
function events.parseName(name)
    if type(name) ~= "string" then return nil end
    name = trim(name)
    if name == "" then return nil end
    local base, suffix = name:match("^([^%-]*)%-(.*)$")
    if not base then base, suffix = name, "" end
    base = trim(base)
    local given, surname = base:match("^(%S+)%s+(.-)$")
    if not given then given, surname = base, "" end
    if given == "" or given:find("%s") then return nil end
    surname = trim(surname or ""):gsub("%s+", " ")
    suffix = suffix:gsub("[%s%-]", "")
    local realm = suffix
    local lower = events.lower
    local localRealm = events.localRealm
    if suffix ~= "" and surname == "" and localRealm == "" then
        -- No realms on this client (WoW Forever): "Sonarok-Nimrison" is given name + surname.
        surname, realm = suffix, ""
    elseif realm ~= "" and localRealm and localRealm ~= "" and lower(realm) == lower((localRealm:gsub("[%s%-]", ""))) then
        realm = ""
    end
    return { given = given, surname = surname, realm = realm }
end

local function identity(name)
    local parsed = events.parseName(name)
    if not parsed then return nil end
    local lower = events.lower
    return lower(parsed.given) .. "|" .. lower(parsed.surname) .. "|" .. lower(parsed.realm)
end
events.identity = identity

-- Given name and realm equal, surnames equal or one of them unknown (no roster needed).
function events.compatible(a, b)
    if a == nil or b == nil then return false end
    if a == b then return true end
    local p, q = events.parseName(a), events.parseName(b)
    if not p or not q then return false end
    local lower = events.lower
    if lower(p.given) ~= lower(q.given) or lower(p.realm) ~= lower(q.realm) then return false end
    return p.surname == "" or q.surname == "" or lower(p.surname) == lower(q.surname)
end

-- Same character? Given name and realm must match. Two known surnames must match as well;
-- if one spelling has no surname, the guild roster has to resolve both to the same unique
-- member (without a roster the given name decides, it is unique per realm in WoW).
function events.same(a, b)
    if a == nil or b == nil then return false end
    if a == b then return true end
    -- Blizzard identities first: both sides known as GUID (Identity.lua) decide alone.
    if events.resolve then
        local x, y = events.resolve(a), events.resolve(b)
        if x and y then return x == y end
    end
    local p, q = events.parseName(a), events.parseName(b)
    if not p or not q then return false end
    local lower = events.lower
    if lower(p.given) ~= lower(q.given) or lower(p.realm) ~= lower(q.realm) then return false end
    if p.surname ~= "" and q.surname ~= "" then return lower(p.surname) == lower(q.surname) end
    if events.resolve then
        local x, y = events.resolve(a), events.resolve(b)
        return x ~= nil and x == y
    end
    return true
end

function events.mayManage(ev, name)
    if not ev or not name then return false end
    if events.same(ev.owner, name) then return true end
    for _, other in ipairs(ev.coorg or {}) do if events.same(other, name) then return true end end
    return false
end

-- Roster: combines member sign-ups and organizer decisions -------------------------------------------

local STATUS_ORDER = { confirmed = 1, tentative = 2, attended = 3, signed = 4, waitlist = 5, noshow = 6, rejected = 7, out = 8, duplicate = 9 }
events.statusOrder = STATUS_ORDER

local function decisionValid(signup, decision)
    if not decision then return false end
    if not signup then return true end -- added by the organizer (or migrated)
    return (decision.mrev or 0) >= (signup.rev or 0)
end

-- One player, one place (0.9.94). Sign-ups and decisions are kept per character; what belongs to the same player is
-- decided by the hook events.sameplayer (Players.lua: own characters, or characters both sides announced). Several
-- active entries of one player are never deleted: one of them counts (a confirmed or attended one, else the most
-- recent sign-up) and the others are shown as "duplicate" and take no place, until the player chooses the character.
-- The organizer's own character takes part by itself (unless ownerOut), so another character of the organizer is a
-- duplicate as well.
local ACTIVE_STATUS = { confirmed = 1, attended = 1, tentative = 2, signed = 3, waitlist = 4 }
function events.markDuplicates(ev, entries)
    local same = events.sameplayer
    if not same then return end
    local groups = {}
    for _, entry in ipairs(entries) do
        if ACTIVE_STATUS[entry.status] then
            local placed = false
            for _, group in ipairs(groups) do
                if same(group[1].name, entry.name) then group[#group + 1] = entry; placed = true; break end
            end
            if not placed then groups[#groups + 1] = { entry } end
        end
    end
    for _, group in ipairs(groups) do
        local withOwner = not ev.ownerOut and ev.owner ~= nil and same(group[1].name, ev.owner)
        if #group > 1 or withOwner then
            local keep
            if not withOwner then
                for _, entry in ipairs(group) do
                    if not keep then keep = entry else
                        local a, b = ACTIVE_STATUS[entry.status], ACTIVE_STATUS[keep.status]
                        if a < b or (a == b and ((entry.at or 0) > (keep.at or 0)
                            or ((entry.at or 0) == (keep.at or 0) and entry.name < keep.name))) then keep = entry end
                    end
                end
            end
            for _, entry in ipairs(group) do
                if entry ~= keep then
                    entry.duplicate, entry.dupOf, entry.realStatus = true, keep and keep.name or ev.owner, entry.status
                    entry.status = "duplicate"
                end
            end
            if keep then keep.hasDuplicates = true end
        end
    end
end

-- Active sign-ups of all characters of one player (a character itself first): { { member, signup }, ... }.
function events.signupsOfPlayer(ev, player)
    local list = {}
    for member, signup in pairs(ev.signups or {}) do
        if signup.state ~= "out" and (events.same(member, player) or (events.sameplayer and events.sameplayer(member, player))) then
            list[#list + 1] = { member = member, signup = signup }
        end
    end
    table.sort(list, function(a, b)
        local x, y = events.same(a.member, player), events.same(b.member, player)
        if x ~= y then return x end
        return tostring(a.member) < tostring(b.member)
    end)
    return list
end

-- Returns { entries, counts } where counts[T/H/D] are occupied role slots, counts.total the
-- occupied places, counts.capacity the places in total (nil = open), counts.full.
function events.roster(ev, eligible)
    local entries, counts = {}, { T = 0, H = 0, D = 0, total = 0, waitlist = 0, pending = 0 }
    local names = {}
    for name in pairs(ev.signups or {}) do names[name] = true end
    for name in pairs(ev.decisions or {}) do names[name] = true end
    for name in pairs(names) do
        if not events.same(name, ev.owner) and (not eligible or eligible(name)) then
            local signup, decision = ev.signups and ev.signups[name], ev.decisions and ev.decisions[name]
            local status, role = "signed", signup and signup.role
            local valid = decisionValid(signup, decision)
            if signup and signup.state == "out" then
                status = "out"
            elseif valid then
                local code = decision.d
                status = (code == "C" and (signup and signup.state == "tent" and "tentative" or "confirmed"))
                    or (code == "W" and "waitlist") or (code == "R" and "rejected")
                    or (code == "A" and "attended") or (code == "N" and "noshow") or (code == "T" and "tentative")
                    or (code == "O" and "out") or "signed"
                role = decision.role or role
            end
            entries[#entries + 1] = { name = name, status = status, role = role, signup = signup, decision = decision,
                alt = signup and signup.alt or "", note = signup and signup.note or "", at = signup and signup.at or 0,
                synced = valid }
        end
    end
    events.markDuplicates(ev, entries)
    for _, entry in ipairs(entries) do
        local status, role = entry.status, entry.role
        if status == "confirmed" or status == "tentative" or status == "attended" then
            counts.total = counts.total + 1
            if role and counts[role] then counts[role] = counts[role] + 1 end
        elseif status == "waitlist" then
            counts.waitlist = counts.waitlist + 1
        elseif status == "signed" then
            counts.pending = counts.pending + 1
        elseif status == "duplicate" then
            counts.duplicates = (counts.duplicates or 0) + 1
        end
    end
    -- The organizer takes part with their own role, unless they have taken themselves out of the list (ownerOut).
    if not ev.ownerOut then
        counts.total = counts.total + 1
        if ev.ownerRole and counts[ev.ownerRole] then counts[ev.ownerRole] = counts[ev.ownerRole] + 1 end
    end
    table.sort(entries, function(a, b)
        local first, second = STATUS_ORDER[a.status] or 9, STATUS_ORDER[b.status] or 9
        if first ~= second then return first < second end
        if a.at ~= b.at then return a.at < b.at end
        return a.name < b.name
    end)
    if ev.model == "open" then
        counts.capacity = nil
    elseif ev.slots then
        counts.capacity = ev.slots.T + ev.slots.H + ev.slots.D
        counts.full = counts.T >= ev.slots.T and counts.H >= ev.slots.H and counts.D >= ev.slots.D
    else
        counts.capacity = ev.size
    end
    if counts.capacity and not ev.slots then counts.full = counts.total >= counts.capacity end
    return { entries = entries, counts = counts }
end

-- Organizer decisions made by hand (decision.manual) that may be passed on to the native invite entry of the player (0.9.89):
-- { key = member, code = "C" | "W", drev }. Players that answered "out" themselves, and the organizer, are not listed.
function events.manualWishes(ev)
    local list = {}
    for _, entry in ipairs(events.roster(ev).entries) do
        local decision = entry.decision
        if decision and decision.manual and (decision.d == "C" or decision.d == "W") and entry.status ~= "out" and not events.same(entry.name, ev.owner) then
            list[#list + 1] = { key = entry.name, code = decision.d, drev = decision.drev or 0 }
        end
    end
    return list
end

-- Free places for a role (nil role = any). Returns a number (math.huge when unlimited).
function events.free(ev, counts, role)
    if ev.model == "open" then return math.huge end
    if ev.slots then
        if role then return math.max(0, (ev.slots[role] or 0) - (counts[role] or 0)) end
        return math.max(0, ev.slots.T - counts.T) + math.max(0, ev.slots.H - counts.H) + math.max(0, ev.slots.D - counts.D)
    end
    return math.max(0, (ev.size or 0) - counts.total)
end

-- Waitlisted members that could take a free role (own or alternative role).
function events.candidates(ev, role)
    local list = {}
    for _, entry in ipairs(events.roster(ev).entries) do
        if entry.status == "waitlist" and (entry.role == role or (entry.alt or ""):find(role, 1, true)) then
            list[#list + 1] = entry
        end
    end
    return list
end

-- Validation and creation -------------------------------------------------------------------------

local function validSlots(slots, total)
    if type(slots) ~= "table" then return false end
    local sum = 0
    for _, role in ipairs(events.roles) do
        local n = slots[role]
        if type(n) ~= "number" or n < 0 or n > 40 or n % 1 ~= 0 then return false end
        sum = sum + n
    end
    return sum >= 1 and sum <= (total or 40)
end

local function validTargets(targets)
    if targets == nil then return true end
    if type(targets) ~= "table" or #targets > 6 then return false end
    -- The encoded goals must fit one packet (EG) next to the event ID.
    local size = 0
    for _, target in ipairs(targets) do size = size + 13 + #(target.text or "") end
    if size > 150 then return false end
    for _, target in ipairs(targets) do
        if target.k == "t" then
            if type(target.text) ~= "string" or target.text == "" or #target.text > 48 then return false end
        elseif target.k == "f" then
            -- Reputation goal: faction ID (0 = entered by name), target standing 1-8, faction name.
            if not num(target.id) or not num(target.standing) or target.standing < 1 or target.standing > 8
                or type(target.text) ~= "string" or target.text == "" or #target.text > 48 then return false end
        elseif target.k == "i" or target.k == "q" or target.k == "r" then
            if not num(target.id) or target.id < 1 then return false end
        else
            return false
        end
    end
    return true
end

-- Checks a complete event record; returns true or false plus a reason key.
function events.validate(ev, now)
    if not events.byCategory[ev.cat] then return false, "category" end
    if type(ev.title) ~= "string" or ev.title == "" or #ev.title > 52 then return false, "title" end
    if not num(ev.starts) or ev.starts > now + events.MAX_AHEAD then return false, "start" end
    if ev.mode ~= "now" and ev.mode ~= "plan" then return false, "mode" end
    if ev.mode == "now" and (not num(ev.expires) or ev.expires <= ev.starts or ev.expires > ev.starts + 12 * HOUR) then
        return false, "runtime"
    end
    if ev.duration and (not num(ev.duration) or ev.duration < 10 or ev.duration > 24 * 60) then return false, "duration" end
    if ev.deadline and (not num(ev.deadline) or ev.deadline > ev.starts) then return false, "deadline" end
    if ev.minLevel and (not num(ev.minLevel) or ev.minLevel < 1 or ev.minLevel > 60) then return false, "level" end
    if ev.maxLevel and (not num(ev.maxLevel) or ev.maxLevel < 1 or ev.maxLevel > 60) then return false, "level" end
    if ev.minLevel and ev.maxLevel and ev.minLevel > ev.maxLevel then return false, "level" end
    if not events.models[ev.model] then return false, "model" end
    if ev.model == "dungeon" or ev.model == "raid" or ev.model == "custom" then
        if not validSlots(ev.slots) then return false, "slots" end
        if not ev.ownerRole or (ev.slots[ev.ownerRole] or 0) < 1 then return false, "ownerRole" end
    elseif ev.model == "free" then
        if not num(ev.size) or ev.size < 2 or ev.size > 40 then return false, "size" end
    end
    if ev.goal and not validGoal[ev.goal] then return false, "goal" end
    if ev.runs and (not num(ev.runs) or ev.runs < 1 or ev.runs > 10) then return false, "runs" end
    if ev.dungeon and not (addon.getGroupDungeon and addon.getGroupDungeon(ev.dungeon)) then return false, "dungeon" end
    if not validTargets(ev.targets) then return false, "targets" end
    if ev.loot and (not validLoot[ev.loot.rule]) then return false, "loot" end
    if #(ev.desc or "") > 150 or #(ev.req or "") > 100 or #(ev.place or "") > 60 then return false, "text" end
    return true
end

local COPY = { "cat", "mode", "title", "desc", "req", "place", "starts", "duration", "deadline", "expires", "minLevel",
    "maxLevel", "model", "size", "ownerRole", "approve", "autofill", "partners", "dungeon", "goal", "runs", "ownerOut" }

local function copyTargets(targets)
    if not targets then return nil end
    local copy = {}
    for index, target in ipairs(targets) do
        copy[index] = { k = target.k, id = target.id, text = target.text, standing = target.standing }
    end
    return copy
end

function events.copyFields(source)
    local fields = {}
    for _, key in ipairs(COPY) do fields[key] = source[key] end
    if source.slots then fields.slots = { T = source.slots.T, H = source.slots.H, D = source.slots.D } end
    fields.targets = copyTargets(source.targets)
    if source.loot then fields.loot = { rule = source.loot.rule, item = source.loot.item, who = source.loot.who, text = source.loot.text } end
    if source.coorg then
        fields.coorg = {}
        for index, name in ipairs(source.coorg) do fields.coorg[index] = name end
    end
    return fields
end

local function normalize(fields)
    fields.title = events.clean(fields.title, 52)
    fields.desc = events.clean(fields.desc, 150)
    fields.req = events.clean(fields.req, 100)
    fields.place = events.clean(fields.place, 60)
    if fields.model == "open" or fields.model == "free" then fields.slots, fields.ownerRole = nil, fields.ownerRole end
    if fields.model ~= "free" then fields.size = nil end
    if fields.loot then
        fields.loot.text = events.clean(fields.loot.text, 80)
        if fields.loot.who then fields.loot.who = events.clean(fields.loot.who, 48) end
        if fields.loot.who == "" then fields.loot.who = nil end
    end
    for _, target in ipairs(fields.targets or {}) do
        if target.k == "t" or target.k == "f" then target.text = events.clean(target.text, 48) end
    end
end

local function apply(ev, fields)
    for _, key in ipairs(COPY) do ev[key] = fields[key] end
    ev.slots = fields.slots and { T = fields.slots.T, H = fields.slots.H, D = fields.slots.D } or nil
    ev.targets = copyTargets(fields.targets)
    ev.loot = fields.loot and { rule = fields.loot.rule, item = fields.loot.item, who = fields.loot.who, text = fields.loot.text }
end

-- Creates an event (and, for a series, its first occurrences). Returns the first event or nil, reason.
function events.create(guild, owner, fields, now, repeatEvery, repeatCount)
    fields = events.copyFields(fields)
    normalize(fields)
    local category = events.byCategory[fields.cat]
    if not category or category.retired or category.soon then return nil, "category" end
    local ok, reason = events.validate(fields, now)
    if not ok then return nil, reason end
    if fields.mode == "plan" and fields.starts <= now then return nil, "start" end
    local store = events.store(guild)
    local token = events.token(now)
    local ev = { owner = owner, token = token, rev = 1, lootRev = fields.loot and 1 or 0, status = "open",
        signups = {}, decisions = {}, created = now, coorg = fields.coorg,
        ownerName = events.nameOf and events.nameOf(owner) or nil }
    apply(ev, fields)
    if repeatEvery and repeatCount and repeatCount > 1 and fields.mode == "plan" then
        repeatCount = math.min(repeatCount, events.SERIES_MAX)
        ev.series = { sid = token, index = 1, total = repeatCount, every = repeatEvery }
        store.series[token] = { owner = owner, every = repeatEvery, total = repeatCount, created = 1,
            fields = events.copyFields(ev), first = ev.starts, cancelledFrom = nil }
    end
    store.events[events.id(owner, token)] = ev
    ev.dirty, ev.nextShare = true, 0
    if ev.series then events.extendSeries(guild, owner, now) end
    return ev
end

-- Native calendar events (0.9.88) ------------------------------------------------------------------------------------
-- A guild event that was created in the Blizzard calendar (and not by ForeverGuild) becomes a LOCAL copy here. The native
-- calendar is the shared medium: every client with the event in its calendar builds the same event, so nothing is sent for it.
-- The identity is deterministic: owner = the creator's GUID (read from the native invite list), token = "0-<native event ID>"
-- (the guild is the store key). "0-" keeps the token valid for the packet format (a creation time of 0 is never "in the
-- future"). When the creator runs ForeverGuild as well, the header of their own event carries the same ID and merges.
function events.nativeToken(nativeID)
    local text = type(nativeID) == "number" and ("%.0f"):format(nativeID) or tostring(nativeID or "")
    if not text:match("^%d+$") or #text > 22 then return nil end
    return "0-" .. text
end

local NATIVE_CATEGORY = { [0] = "raid", [1] = "dungeon", [2] = "pvp" }       -- Enum.CalendarEventType; Meeting/Other -> "guild"

-- spec: owner (GUID of the creator), ownerName, nativeID, clubID, title, desc, starts (server time), nativeType (CalendarEventType).
-- Returns ev, true (created) | ev, false (already known) | nil, reason.
function events.importNative(guild, spec, now)
    if type(spec) ~= "table" or not spec.owner or spec.owner == "" or #spec.owner > 60 then return nil, "owner" end
    local token = events.nativeToken(spec.nativeID)
    if not token then return nil, "id" end
    local store = events.store(guild)
    local id = events.id(spec.owner, token)
    if store.tombs[id] then return nil, "deleted" end
    local known = store.events[id]
    if known and not known.stub then return known, false end
    local fields = { cat = NATIVE_CATEGORY[tonumber(spec.nativeType) or -1] or "guild", mode = "plan", model = "open",
        title = events.clean(spec.title or "", 52), desc = events.clean(spec.desc or "", 150), starts = spec.starts }
    local ok, reason = events.validate(fields, now)
    if not ok then return nil, reason end
    local ev = known or { owner = spec.owner, token = token, signups = {}, decisions = {} }
    ev.stub, ev.rev, ev.lootRev, ev.status, ev.created = nil, 1, 0, "open", now
    ev.ownerName = events.clean(spec.ownerName or "", 48)
    if ev.ownerName == "" then ev.ownerName = nil end
    for key, value in pairs(fields) do ev[key] = value end
    ev.calPub = true                       -- it has a native calendar entry: personal answers can be passed on
    ev.native = { id = spec.nativeID, club = spec.clubID, at = now }
    ev.rightsOk = true                     -- the calendar server already checked who may create guild events
    store.events[id] = ev
    return ev, true
end

-- A change made in the native calendar (title, description, start) is taken over by a native event. Returns true when
-- something changed. Nothing else of the event (roles, participants, status) is touched.
function events.refreshNative(ev, spec, now)
    if not ev or not ev.native or ev.status == "cancelled" or ev.status == "done" or type(spec) ~= "table" then return false end
    local fields = { cat = ev.cat, mode = ev.mode, model = ev.model, title = events.clean(spec.title or ev.title, 52),
        desc = spec.desc ~= nil and events.clean(spec.desc, 150) or ev.desc, starts = spec.starts or ev.starts }
    if fields.title == "" then fields.title = ev.title end
    if fields.title == ev.title and fields.desc == ev.desc and fields.starts == ev.starts then return false end
    if not events.validate(fields, now) then return false end
    ev.title, ev.desc, ev.starts = fields.title, fields.desc, fields.starts
    ev.rev = ev.rev + 1
    ev.native.at = now
    return true
end

-- Organizer side: keeps up to SERIES_AHEAD future occurrences per series.
function events.extendSeries(guild, owner, now)
    local store = events.store(guild)
    local created = {}
    for sid, series in pairs(store.series) do
        if events.same(series.owner, owner) and series.created < series.total and not series.stopped then
            local future = 0
            for _, ev in pairs(store.events) do
                if ev.series and ev.series.sid == sid and ev.starts > now and ev.status ~= "cancelled" then future = future + 1 end
            end
            while future < events.SERIES_AHEAD and series.created < series.total do
                local index = series.created + 1
                local starts = series.first + (index - 1) * series.every * DAY
                series.created = index
                if starts > now and starts <= now + events.MAX_AHEAD then
                    local fields = events.copyFields(series.fields)
                    local offset = starts - fields.starts
                    fields.starts = starts
                    if fields.deadline then fields.deadline = fields.deadline + offset end
                    local token = events.token(now)
                    local ev = { owner = owner, token = token, rev = 1, lootRev = fields.loot and 1 or 0, status = "open",
                        signups = {}, decisions = {}, created = now, coorg = fields.coorg,
                        ownerName = events.nameOf and events.nameOf(owner) or nil,
                        series = { sid = sid, index = index, total = series.total, every = series.every } }
                    apply(ev, fields)
                    ev.dirty, ev.nextShare = true, 0
                    store.events[events.id(owner, token)] = ev
                    created[#created + 1] = ev
                    future = future + 1
                elseif starts > now + events.MAX_AHEAD then
                    series.created = index - 1
                    break
                end
            end
        end
    end
    return created
end

-- Organizer edit. Returns a change set { moved, loot } or nil, reason.
function events.edit(ev, fields, now)
    fields = events.copyFields(fields)
    normalize(fields)
    local ok, reason = events.validate(fields, now)
    if not ok then return nil, reason end
    if ev.status == "cancelled" or ev.status == "done" then return nil, "status" end
    local changes = { moved = fields.starts ~= ev.starts }
    local function lootKey(loot) return loot and (loot.rule .. "/" .. tostring(loot.item) .. "/" .. tostring(loot.who) .. "/" .. (loot.text or "")) or "" end
    if lootKey(fields.loot) ~= lootKey(ev.loot) then
        changes.loot = true
        ev.lootRev = (ev.lootRev or 0) + 1
    end
    apply(ev, fields)
    ev.coorg = fields.coorg
    ev.rev = ev.rev + 1
    ev.dirty, ev.nextShare = true, 0
    return changes
end

-- The organizer enters themselves into the participant list or leaves it (still the organizer).
function events.setOwnerIn(ev, enter)
    if ev.status == "cancelled" or ev.status == "done" then return false end
    local out = (not enter) or nil
    if (ev.ownerOut or nil) == out then return false end
    ev.ownerOut = out
    ev.rev = ev.rev + 1
    ev.dirty, ev.nextShare = true, 0
    return true
end

-- Organizer status change with the allowed transitions only.
local TRANSITIONS = {
    open = { closed = true, started = true, cancelled = true },
    closed = { open = true, started = true, cancelled = true },
    started = { done = true, cancelled = true },
}
function events.setStatus(ev, status, now)
    local allowed = TRANSITIONS[ev.status]
    if not allowed or not allowed[status] then return false end
    if status == "open" and now >= events.ends(ev) + events.GRACE then return false end
    ev.status = status
    ev.rev = ev.rev + 1
    ev.dirty, ev.nextShare = true, 0
    return true
end

-- Applies an edit or cancellation to the following occurrences of a series as well.
function events.seriesMembers(guild, ev, fromHere)
    local list = {}
    if not ev.series then return { ev } end
    for _, other in pairs(events.all(guild)) do
        if events.same(other.owner, ev.owner) and other.series and other.series.sid == ev.series.sid
            and (not fromHere or other.series.index >= ev.series.index) then
            list[#list + 1] = other
        end
    end
    table.sort(list, function(a, b) return a.series.index < b.series.index end)
    return list
end

function events.stopSeries(guild, ev)
    local series = ev.series and events.store(guild).series[ev.series.sid]
    if series then series.stopped = true end
end

function events.updateSeriesTemplate(guild, ev)
    local series = ev.series and events.store(guild).series[ev.series.sid]
    if not series then return end
    local fields = events.copyFields(ev)
    -- Keep the time of day and the rhythm; the template start follows the edited occurrence.
    series.first = ev.starts - (ev.series.index - 1) * series.every * DAY
    fields.starts = series.first
    if ev.deadline then fields.deadline = series.first - (ev.starts - ev.deadline) end
    series.fields = fields
end

-- Member sign-up ---------------------------------------------------------------------------------

-- fields: state ("in"/"tent"/"out"), role, alt (string of role letters), note, lootAck.
-- fields.member: the character that takes part (default: the logged in one). It has to belong to the same player.
-- Signing up with one character takes the sign-ups of the player's other characters out ("out", never deleted); they
-- are returned as a second value (list of member keys) so the caller can announce them.
function events.signUp(ev, player, fields, now)
    local member = fields.member or player
    if member ~= player and not (events.sameplayer and events.sameplayer(player, member)) then return nil end
    local actor = player
    player = member
    if events.same(ev.owner, player) or ev.status == "cancelled" or ev.status == "done" then return nil end
    local state = fields.state
    if not validState[state] then return nil end
    local old = ev.signups[player]
    if state ~= "out" then
        if ev.status ~= "open" or (ev.deadline and now >= ev.deadline) or not events.active(ev, now) then return nil end
        if ev.slots and (not fields.role or (ev.slots[fields.role] or 0) < 1) then return nil end
    elseif not old or old.state == "out" then
        return nil
    end
    local alt = ""
    for _, role in ipairs(events.roles) do
        if (fields.alt or ""):find(role, 1, true) and role ~= fields.role and (not ev.slots or ev.slots[role] > 0) then
            alt = alt .. role
        end
    end
    local signup = { state = state, role = ev.slots and fields.role or nil, alt = alt, note = events.clean(fields.note, 60),
        rev = (old and old.rev or 0) + 1,
        at = (old and old.state ~= "out" and old.at) or now,
        lootAck = fields.lootAck or (old and old.lootAck) or ev.lootRev or 0, mine = true, nextShare = 0,
        byOther = actor ~= player and actor or nil }
    if state == "out" then signup.role, signup.alt = old.role, old.alt end
    ev.signups[player] = signup
    local released = {}
    if state ~= "out" and events.sameplayer then
        local others = {}
        for key, other in pairs(ev.signups) do
            if key ~= player and other.state ~= "out" and not events.same(key, player) and events.sameplayer(key, player) then
                others[#others + 1] = key
            end
        end
        table.sort(others, function(a, b) return tostring(a) < tostring(b) end)
        for _, key in ipairs(others) do
            local other = ev.signups[key]
            ev.signups[key] = { state = "out", role = other.role, alt = other.alt, note = other.note, rev = (other.rev or 0) + 1,
                at = other.at, lootAck = other.lootAck, mine = true, nextShare = 0, switchedTo = player,
                byOther = actor ~= key and actor or nil }
            released[#released + 1] = key
        end
    end
    return signup, released
end

-- Organizer decision about a member. code: C, W, R, A, N or nil (remove the decision).
function events.decide(ev, member, code, role, now)
    if code and not validDecision[code] then return nil end
    if role and ev.slots and (ev.slots[role] or 0) < 1 then return nil end
    local signup = ev.signups[member]
    local old = ev.decisions[member]
    local decision = { d = code or "-", role = role or (signup and signup.role), mrev = signup and signup.rev or 0,
        drev = (old and old.drev or 0) + 1, at = now }
    ev.decisions[member] = decision
    ev.dirty, ev.nextShare = true, ev.nextShare or 0
    decision.pending = true
    return decision
end

-- Organizer client: confirms sign-ups automatically (if enabled), keeps decisions for
-- changes that do not affect the place and fills free places from the waitlist.
-- Processing order is the sign-up time, then the name, so every client agrees.
function events.reconcile(ev, now)
    local changed = {}
    if ev.status ~= "open" and ev.status ~= "closed" then return changed end
    local roster = events.roster(ev)
    for _, entry in ipairs(roster.entries) do
        local signup, decision = entry.signup, entry.decision
        if signup and signup.state ~= "out" and decision and (decision.mrev or 0) < signup.rev then
            -- Same role as before: the place is kept; otherwise the sign-up is decided again.
            local keep = decision.d ~= "-" and (decision.role == signup.role or not ev.slots)
                and not (decision.d == "W" and not ev.approve)
            if keep then
                local again = events.decide(ev, entry.name, decision.d, decision.role, now)
                if again and decision.manual then again.manual = true end
                changed[#changed + 1] = { name = entry.name, decision = again }
            end
        end
    end
    -- Sign-ups whose decision is outdated now count as open again.
    roster = events.roster(ev)
    local counts = roster.counts
    if ev.approve then return changed end
    local function place(entry)
        local wanted = { entry.role }
        for role in (entry.alt or ""):gmatch("[THD]") do wanted[#wanted + 1] = role end
        for _, role in ipairs(wanted) do
            if events.free(ev, counts, ev.slots and role or nil) > 0 then return role or "D" end
        end
        if not ev.slots and events.free(ev, counts) > 0 then return entry.role or "D" end
    end
    local queue = {}
    for _, entry in ipairs(roster.entries) do
        if entry.status == "signed" or (entry.status == "waitlist" and ev.autofill) then queue[#queue + 1] = entry end
    end
    table.sort(queue, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.name < b.name
    end)
    for _, entry in ipairs(queue) do
        local role = place(entry)
        if role then
            if ev.slots then counts[role] = counts[role] + 1 end
            counts.total = counts.total + 1
            changed[#changed + 1] = { name = entry.name, decision = events.decide(ev, entry.name, "C", ev.slots and role or nil, now),
                promoted = entry.status == "waitlist" }
        elseif entry.status == "signed" then
            changed[#changed + 1] = { name = entry.name, decision = events.decide(ev, entry.name, "W", entry.role, now) }
        end
    end
    return changed
end

-- Packets -------------------------------------------------------------------------------------------
-- All packets start with "E" and use "~" as separator. Text fields are cleaned of "~", "|",
-- ";" and control characters. Every packet stays below the 255-byte addon message limit;
-- longer description texts are split (ED + ER). Structured values are always language
-- independent: category keys, dungeon/quest/faction IDs, standing 1-8, role letters,
-- status keys and Unix timestamps (server time). Only titles and free texts are user text.
--
--   EH header, ET title/place, ED description(/requirements), ER requirements (split),
--   EG goals, EL loot, EO co-organizers                       -> organizer (or relayed copy)
--   ES own sign-up (sender = member), EU relayed sign-up (member named in the packet)
--   EC decision about a member (organizer, co-organizer or relayed copy)
--   EQ sync request, EA answer to it, EV offer "I hold id at rev/sig",
--   EW want "please send id, I hold rev/sig, parts missing"
--
-- Relays: any client forwards the packets it received from the organizer byte for byte.
-- Relayed data is marked with the forwarding member ("via"). It may create events that
-- are unknown here and update copies that are themselves relayed, but it never changes a
-- copy received from an authorized sender; the organizer's (or a co-organizer's) own
-- packets always replace relayed data. Own events are never changed by others.

local PART_KINDS = { "ET", "ED", "ER", "EG", "EL", "EO" }
local PART_BIT = { ED = 1, EG = 2, EL = 4, EO = 8, ER = 16 }

local function flagString(ev)
    return (ev.approve and "a" or "") .. (ev.autofill and "f" or "") .. (ev.partners and "p" or "") .. (ev.calPub and "c" or "") .. (ev.ownerOut and "o" or "")
end

local function hasBit(mask, bit) return mask and math.floor(mask / bit) % 2 == 1 end

local function encodeTargets(targets)
    local parts = {}
    for _, target in ipairs(targets or {}) do
        if target.k == "t" then parts[#parts + 1] = "t" .. target.text
        elseif target.k == "f" then parts[#parts + 1] = ("f%d,%d,%s"):format(target.id, target.standing, (target.text:gsub(",", " ")))
        else parts[#parts + 1] = target.k .. target.id end
    end
    return table.concat(parts, ";")
end

local function decodeTargets(text)
    local list = {}
    for part in (text or ""):gmatch("[^;]+") do
        local kind, rest = part:sub(1, 1), part:sub(2)
        if kind == "t" then list[#list + 1] = { k = "t", text = rest }
        elseif kind == "f" then
            local id, standing, name = rest:match("^(%d+),(%d),(.+)$")
            if id then list[#list + 1] = { k = "f", id = tonumber(id), standing = tonumber(standing), text = name } end
        elseif (kind == "i" or kind == "q" or kind == "r") and num(rest) then list[#list + 1] = { k = kind, id = num(rest) } end
    end
    return list
end

local function opt(value) return value and ("%.0f"):format(value) or "" end

-- Description and requirements: one packet when it fits, otherwise ED + ER.
local function textPackets(ev, id)
    local desc, req = ev.desc or "", ev.req or ""
    if desc == "" and req == "" then return {}, false end
    local both = table.concat({ "ED", id, desc, req }, "~")
    if #both <= 255 or req == "" then return { both }, false end
    return { table.concat({ "ED", id, desc, "" }, "~"), table.concat({ "ER", id, req }, "~") }, true
end

function events.packets(ev)
    local id = ev.owner .. "~" .. ev.token .. "~" .. ev.rev
    local slots = ev.slots or { T = 0, H = 0, D = 0 }
    local series = ev.series and ("%s,%d,%d,%d"):format(ev.series.sid, ev.series.index, ev.series.total, ev.series.every) or ""
    local texts, split = textPackets(ev, id)
    local mask = 0
    if #texts > 0 then mask = mask + 1 end
    if split then mask = mask + 16 end
    if ev.targets and #ev.targets > 0 then mask = mask + 2 end
    if ev.loot then mask = mask + 4 end
    if ev.coorg and #ev.coorg > 0 then mask = mask + 8 end
    local list = {
        table.concat({ "EH", id, ev.cat, ev.mode, ev.status, opt(ev.starts), opt(ev.duration), opt(ev.deadline),
            opt(ev.expires), opt(ev.minLevel), opt(ev.maxLevel), ev.model, slots.T, slots.H, slots.D, opt(ev.size),
            ev.ownerRole or "", flagString(ev), opt(ev.dungeon), ev.goal or "", opt(ev.runs), series, mask,
            ev.lootRev or 0, events.clean(ev.ownerName or "", 48) }, "~"),
        table.concat({ "ET", id, ev.title, ev.place or "" }, "~"),
    }
    for _, packet in ipairs(texts) do list[#list + 1] = packet end
    if ev.targets and #ev.targets > 0 then list[#list + 1] = table.concat({ "EG", id, encodeTargets(ev.targets) }, "~") end
    if ev.loot then
        list[#list + 1] = table.concat({ "EL", id, ev.loot.rule, opt(ev.loot.item), ev.loot.who or "", ev.loot.text or "" }, "~")
    end
    if ev.coorg and #ev.coorg > 0 then list[#list + 1] = table.concat({ "EO", id, table.concat(ev.coorg, ";") }, "~") end
    return list
end

function events.signupPacket(ev, signup)
    return table.concat({ "ES", ev.owner, ev.token, signup.rev, signup.state, signup.role or "", signup.alt or "",
        ("%.0f"):format(signup.at or 0), signup.lootAck or 0, signup.note or "" }, "~")
end

-- A member's sign-up forwarded by another client (the member is named in the packet).
function events.relaySignupPacket(ev, member, signup)
    return table.concat({ "EU", ev.owner, ev.token, member, signup.rev, signup.state, signup.role or "", signup.alt or "",
        ("%.0f"):format(signup.at or 0), signup.lootAck or 0, signup.note or "" }, "~")
end

function events.decisionPacket(ev, member, decision)
    return table.concat({ "EC", ev.owner, ev.token, member, decision.drev, decision.mrev, decision.d,
        decision.role or "" }, "~")
end

-- Compact fingerprint of the participant data: sign-up and decision revisions.
function events.signature(ev)
    local sum = 0
    for _, signup in pairs(ev.signups or {}) do sum = sum + (signup.rev or 0) end
    for _, decision in pairs(ev.decisions or {}) do sum = sum + (decision.drev or 0) end
    return sum % 2147483647
end

-- Parts of an event that are announced by its header but not (yet) received here.
function events.missing(ev, player)
    local list = {}
    if not ev then return list end
    if ev.stub then list[1] = "EH"; return list end
    if player and events.same(ev.owner, player) then return list end
    local parts, rev = ev.parts or {}, ev.rev or 0
    if not parts.ET and (ev.title or "") == "" then list[#list + 1] = "ET" end
    if ev.mask then
        for kind, bit in pairs(PART_BIT) do
            if hasBit(ev.mask, bit) and (parts[kind] or 0) < rev then list[#list + 1] = kind end
        end
    end
    table.sort(list)
    return list
end

local function split(packet)
    local fields = {}
    for field in (packet .. "~"):gmatch("([^~]*)~") do fields[#fields + 1] = field end
    return fields
end

local function emptyNil(value) if value == "" then return nil end return value end

-- Session state (not saved): send queue, scheduled answers, what was heard from others.
local session = { outbox = {}, seq = 0, tokens = 4, tokenAt = 0, tasks = {}, heard = {}, offers = {}, wants = {},
    sync = {}, stats = { sent = 0, failed = 0, received = 0, rejected = 0, duplicate = 0 } }
events.session = session
events.OUTBOX_MAX = 160          -- queued packets at most
events.MAX_TRIES = 6             -- send attempts per packet before it is given up
events.BUCKET = 4                -- burst of packets, refilled by one per second
events.LOG_MAX = 250             -- diagnostic log entries kept
events.SYNC_WAIT = 25            -- seconds to wait for answers after a sync request

-- Diagnostic log (bounded). ForeverGuild attaches the per-character saved table.
events.persist = { log = {}, guilds = {} }
function events.attach(saved)
    if type(saved) ~= "table" then return end
    saved.log = type(saved.log) == "table" and saved.log or {}
    saved.guilds = type(saved.guilds) == "table" and saved.guilds or {}
    events.persist = saved
end

function events.log(entry)
    local log = events.persist.log
    log[#log + 1] = entry
    while #log > events.LOG_MAX do table.remove(log, 1) end
end

local function syncInfo(guild)
    local guilds = events.persist.guilds
    guilds[guild] = guilds[guild] or {}
    return guilds[guild]
end

local function noteResponse(now)
    local sync = session.sync
    if sync.delivered and now >= sync.delivered and not sync.final then
        sync.responses = (sync.responses or 0) + 1
    end
    session.lastReceive = now
end

local function markHeard(id, now, rev, kind)
    local heard = session.heard[id] or {}
    session.heard[id] = heard
    heard.at = now
    if rev and rev > (heard.rev or 0) then heard.rev = rev end
    if kind == "EU" or kind == "EC" then heard.roster = now end
end

local lastReject
local function reject(reason) lastReject = reason; return false end
local function duplicate() lastReject = "duplicate"; return false end

-- Receives one packet. ctx: { player, now, canPost(owner), canon(name), isMember(name) }.
-- Returns changed (bool) and a list of notifications { code, ev, member } for the UI.
local receivePacket, scheduleOffers, scheduleRelay, want
function receivePacket(guild, sender, packet, ctx)
    if type(packet) ~= "string" or #packet > 255 or packet:sub(1, 1) ~= "E" then return reject("format") end
    local store = events.store(guild)
    local f = split(packet)
    local kind, now, player = f[1], ctx.now, ctx.player
    local canon = ctx.canon or function(name) return name end
    local notes = {}
    if kind == "EQ" then
        -- Somebody (re)joined or asked for a sync: share own events and sign-ups soon and
        -- offer what this client knows, so members can fetch events of offline organizers.
        for _, ev in pairs(store.events) do
            if events.same(ev.owner, player) then ev.nextShare = math.min(ev.nextShare or 0, now + math.random(2, 20)) end
            local mine = ev.signups and ev.signups[player]
            if mine and mine.mine then mine.nextShare = math.min(mine.nextShare or 0, now + math.random(5, 30)) end
        end
        scheduleOffers(guild, player, now, sender)
        lastReject = "request"
        return false
    end
    if kind == "EA" then
        noteResponse(now)
        lastReject = "answer"
        return false
    end
    local owner, token = f[2], f[3]
    if not owner or owner == "" or #owner > 60 or not tokenTime(token) then return reject("event id") end
    local id = events.id(owner, token)
    local own = events.same(owner, player)
    if kind == "EV" or kind == "EW" then
        local rev, sig = num(f[4]), num(f[5]) or 0
        if not rev then return reject("revision") end
        noteResponse(now)
        if store.tombs[id] then return reject("deleted here") end
        local ev = store.events[id]
        local mineRev = ev and not ev.stub and ev.rev or -1
        local mineSig = ev and not ev.stub and events.signature(ev) or -1
        local complete = ev and not ev.stub and #events.missing(ev, player) == 0
        if kind == "EV" then
            local offer = session.offers[id] or {}
            session.offers[id] = offer
            if rev >= (offer.rev or -1) then offer.rev, offer.sig, offer.at = rev, math.max(sig, offer.sig or 0), now end
            if ev and not ev.stub and not ev.via and rev > ev.rev and not events.same(sender, owner) then
                -- A verified copy only changes through the organizer: keep the hint visible.
                ev.newerRev, ev.newerVia = math.max(ev.newerRev or 0, rev), sender
            end
            if rev > mineRev or (rev == mineRev and sig > mineSig) then
                want(guild, id, ev, owner, token, now, player)
            elseif complete and (mineRev > rev or mineSig > sig) then
                scheduleRelay(guild, id, now, player, mineRev > rev and "rev" or "roster")
            end
            lastReject = "offer"
        else
            local need = num(f[6]) or 0
            if complete and (mineRev > rev or (mineRev == rev and (mineSig > sig or need > 0))) then
                scheduleRelay(guild, id, now, player, (mineRev > rev or need > 0) and "rev" or "roster")
            end
            lastReject = "want"
        end
        return false
    end
    if store.tombs[id] then return reject("deleted here (tombstone)") end
    local ev = store.events[id]
    local fromOwner = events.same(sender, owner)
    if kind == "ES" or kind == "EU" or kind == "EC" then
        markHeard(id, now, nil, kind)
        if not ev then
            if own then return reject("own event unknown here") end
            -- Sign-ups and decisions can arrive before the event itself; keep them until the header comes.
            ev = { owner = owner, token = token, rev = 0, signups = {}, decisions = {}, stub = true, received = now }
            store.events[id] = ev
        end
        if kind == "ES" or kind == "EU" then
            local relayed = kind == "EU"
            local base = relayed and 4 or 3
            local member = relayed and canon(f[4] or "") or sender
            if relayed and (member == "" or #member > 60 or member:find("[~;|%c]")) then return reject("member name") end
            -- A character of the same player (announced by both sides, Players.lua) speaks for the member itself: that is
            -- not a forwarded copy but the member's own sign-up, entered with another of their characters.
            local delegated = relayed and member ~= sender and events.sameplayer ~= nil and events.sameplayer(sender, member)
            if delegated then relayed = false end
            if relayed and ctx.isMember and not ctx.isMember(member) then return reject("member not in guild") end
            -- An online member shares the own sign-up; forwarding is only for offline members.
            if relayed and ctx.isOnline and ctx.isOnline(member) then return reject("forwarding refused: member is online") end
            local rev, state, role, alt = num(f[base + 1]), f[base + 2], emptyNil(f[base + 3]), f[base + 4] or ""
            local at, lootAck, note = num(f[base + 5]), num(f[base + 6]), f[base + 7] or ""
            if events.same(member, owner) then return reject("organizer cannot sign up") end
            if not rev or not validState[state] or not at or at > now + 300 then return reject("sign-up fields") end
            if role and not role:match("^[THD]$") then return reject("role") end
            if not alt:match("^[THD]*$") or #note > 60 or events.clean(note, 60) ~= note then return reject("sign-up text") end
            local old = ev.signups[member]
            if relayed then
                if old and old.mine then return reject("own sign-up is kept") end
                if old and (not old.via or old.rev >= rev) then return duplicate() end
            elseif old and old.rev >= rev and (not old.via or delegated) then
                return duplicate()
            end
            ev.signups[member] = { state = state, role = role, alt = alt, note = note, rev = rev, at = at, lootAck = lootAck or 0,
                via = relayed and sender or nil }
            if events.mayManage(ev, player) and not ev.stub then
                local wasIn = old and old.state ~= "out"
                if state ~= "out" and not wasIn then notes[#notes + 1] = { code = "signup", ev = ev, member = member, rev = rev }
                elseif state == "out" and wasIn then notes[#notes + 1] = { code = "withdrawn", ev = ev, member = member, rev = rev }
                elseif state ~= "out" and wasIn and role and old.role ~= role then
                    notes[#notes + 1] = { code = "role", ev = ev, member = member, rev = rev }
                end
            end
            return true, notes
        end
        local member, drev, mrev, code, role = canon(f[4] or ""), num(f[5]), num(f[6]), f[7], emptyNil(f[8])
        if member == "" or #member > 60 or not drev or not mrev or not (validDecision[code] or code == "-") then
            return reject("decision fields")
        end
        if role and not role:match("^[THD]$") then return reject("role") end
        local authorized = (not ev.stub and events.mayManage(ev, sender)) or (ev.stub and fromOwner)
        local old = ev.decisions[member]
        if not authorized and ctx.isOnline and ctx.isOnline(owner) then return reject("forwarding refused: organizer is online") end
        if authorized then
            if old and old.drev >= drev and not old.via then return duplicate() end
        else
            if own then return reject("own event: decision from " .. tostring(sender)) end
            if old and (not old.via or old.drev >= drev) then return duplicate() end
        end
        ev.decisions[member] = { d = code, role = role, mrev = mrev, drev = drev, via = not authorized and sender or nil }
        if member == player and not ev.stub then
            local signup = ev.signups[player]
            if decisionValid(signup, ev.decisions[member]) and not (signup and signup.state == "out") then
                local before = old and old.d
                if code == "C" and before ~= "C" then
                    notes[#notes + 1] = { code = before == "W" and "promoted" or "confirmed", ev = ev, rev = drev }
                elseif code == "R" and before ~= "R" then
                    notes[#notes + 1] = { code = "rejected", ev = ev, rev = drev }
                elseif code == "W" and before ~= "W" then
                    notes[#notes + 1] = { code = "waitlist", ev = ev, rev = drev }
                end
            end
        end
        return true, notes
    end

    local rev = num(f[4])
    if not rev or rev < 1 then return reject("revision") end
    local authorized = fromOwner or (ev ~= nil and not ev.stub and events.mayManage(ev, sender))
    if kind == "EH" then
        markHeard(id, now, rev, kind)
        if own and ev and not ev.stub then
            if rev <= ev.rev then return duplicate() end
            return reject("own event: newer header from " .. tostring(sender))
        end
        if ev and not ev.stub then
            if authorized then
                if rev <= ev.rev and not (ev.via and fromOwner) then return duplicate() end
            elseif not ev.via then
                if rev > ev.rev then ev.newerRev, ev.newerVia = math.max(ev.newerRev or 0, rev), sender end
                return reject("not authorized: " .. tostring(sender) .. " is neither organizer nor co-organizer")
            elseif rev <= ev.rev then
                return duplicate()
            end
        end
        if ctx.isMember and not ctx.isMember(owner) then return reject("organizer not in guild") end
        -- Forwarded data only while the organizer is offline; an online organizer answers himself.
        if not authorized and ctx.isOnline and ctx.isOnline(owner) then return reject("forwarding refused: organizer is online") end
        local cat, mode, status = f[5], f[6], f[7]
        if not events.byCategory[cat] then return reject("unknown category " .. tostring(cat)) end
        if (mode ~= "now" and mode ~= "plan") or not validStatus[status] then return reject("mode/status") end
        local fields = { cat = cat, mode = mode, starts = num(f[8]), duration = num(f[9]), deadline = num(f[10]),
            expires = num(f[11]), minLevel = num(f[12]), maxLevel = num(f[13]), model = f[14],
            size = num(f[18]), ownerRole = emptyNil(f[19]), dungeon = num(f[21]), goal = emptyNil(f[22]),
            runs = num(f[23]), title = "x" }
        local flags = f[20] or ""
        fields.approve, fields.autofill, fields.partners = flags:find("a", 1, true) ~= nil, flags:find("f", 1, true) ~= nil,
            flags:find("p", 1, true) ~= nil
        fields.calPub = flags:find("c", 1, true) ~= nil or nil
        fields.ownerOut = flags:find("o", 1, true) ~= nil or nil
        if fields.model == "dungeon" or fields.model == "raid" or fields.model == "custom" then
            fields.slots = { T = num(f[15]), H = num(f[16]), D = num(f[17]) }
        end
        if not fields.starts or fields.starts > now + events.MAX_AHEAD then return reject("start time out of range") end
        local created = tokenTime(token)
        if created > now + 300 then return reject("created in the future") end
        local ok, why = events.validate(fields, now)
        if not ok then return reject("invalid " .. tostring(why)) end
        if ev and not ev.stub and (ev.status == "cancelled" or ev.status == "done") and status ~= ev.status
            and not (ev.via and fromOwner) then
            return reject("cancelled/completed event cannot be reopened")
        end
        local series
        local sid, sindex, stotal, severy = (f[24] or ""):match("^(%d+%-%d+),(%d+),(%d+),(%d+)$")
        if sid then series = { sid = sid, index = tonumber(sindex), total = tonumber(stotal), every = tonumber(severy) } end
        local mask, lootRev = num(f[25]) or 0, num(f[26]) or 0
        local fresh = not ev or ev.stub
        local before = ev and not ev.stub and { starts = ev.starts, status = ev.status, lootRev = ev.lootRev or 0,
            sig = events.headerSig(ev) }
        ev = ev or { owner = owner, token = token, signups = {}, decisions = {} }
        ev.stub = nil
        for key, value in pairs(fields) do if key ~= "title" then ev[key] = value end end
        if fresh then ev.title = ev.title or "" end
        ev.status, ev.rev, ev.series, ev.lootRev, ev.mask = status, rev, series, lootRev, mask
        -- Display name only (never used for identity); taken from the organizer's own packets.
        local ownerName = events.clean(f[27] or "", 48)
        if ownerName ~= "" and (fromOwner or not ev.ownerName) then ev.ownerName = ownerName end
        ev.created = ev.created or created
        ev.received = now
        ev.via = not authorized and sender or nil
        if authorized and ev.newerRev and rev >= ev.newerRev then ev.newerRev, ev.newerVia = nil, nil end
        -- Rights are those of the organizer, checked here and again when the event is shown;
        -- missing or not yet synchronized rights never discard the data.
        ev.rightsOk = (not ctx.canPost) or ctx.canPost(owner) or false
        ev.parts = ev.parts or {}
        local raw = { EH = { rev = rev, p = packet } }
        for part, item in pairs(ev.raw or {}) do if part ~= "EH" and item.rev >= rev then raw[part] = item end end
        ev.raw = raw
        -- Parts that the organizer removed with this revision.
        if mask % 2 < 1 and (ev.parts.ED or 0) < rev and (ev.parts.ER or 0) < rev then ev.desc, ev.req = nil, nil end
        if mask % 4 < 2 and (ev.parts.EG or 0) < rev then ev.targets = nil end
        if mask % 8 < 4 and (ev.parts.EL or 0) < rev then ev.loot = nil end
        if mask % 16 < 8 and (ev.parts.EO or 0) < rev then ev.coorg = nil end
        store.events[id] = ev
        local mine = ev.signups[player]
        local involved = mine and mine.state ~= "out"
        if fresh then
            if not own then notes[#notes + 1] = { code = "new", ev = ev, rev = rev } end
        elseif involved then
            if before.status ~= status then
                if status == "cancelled" then notes[#notes + 1] = { code = "cancelled", ev = ev, rev = rev }
                elseif status == "started" then notes[#notes + 1] = { code = "started", ev = ev, rev = rev } end
            end
            if before.starts ~= ev.starts and status ~= "cancelled" then notes[#notes + 1] = { code = "moved", ev = ev, rev = rev }
            elseif status ~= "cancelled" and before.sig ~= events.headerSig(ev) then
                notes[#notes + 1] = { code = "changed", ev = ev, rev = rev }
            end
            if lootRev > before.lootRev then notes[#notes + 1] = { code = "loot", ev = ev, rev = lootRev } end
        end
        return true, notes
    end

    local known = false
    for _, part in ipairs(PART_KINDS) do if part == kind then known = true end end
    if not known then return reject("unknown packet " .. tostring(kind)) end
    markHeard(id, now, nil, kind)
    if not authorized and ctx.isOnline and ctx.isOnline(owner) then return reject("forwarding refused: organizer is online") end
    if not ev then
        if own then return reject("own event unknown here") end
        if ctx.isMember and not ctx.isMember(owner) then return reject("organizer not in guild") end
        -- A part before its header (direct or relayed): keep it so the header can complete the event.
        ev = { owner = owner, token = token, rev = 0, signups = {}, decisions = {}, stub = true, received = now }
        store.events[id] = ev
    elseif own and not ev.stub then
        return duplicate()
    end
    ev.parts = ev.parts or {}
    ev.partsVia = ev.partsVia or {}
    local partRev = ev.parts[kind] or 0
    if not ev.stub and rev < ev.rev then return duplicate() end
    if partRev >= rev and not (authorized and ev.partsVia[kind]) then return duplicate() end
    if not ev.stub and not authorized and not ev.via and rev ~= ev.rev then
        return reject("relayed part does not match the verified revision")
    end
    -- Changed title, meeting point or texts of a known event: a note for its participants.
    local textBefore = events.partText(ev, kind)
    if kind == "ET" then
        local title, place = events.clean(f[5], 52), events.clean(f[6], 60)
        if title == "" or title ~= f[5] then return reject("title") end
        ev.title, ev.place = title, emptyNil(place)
    elseif kind == "ED" then
        ev.desc = emptyNil(events.clean(f[5], 150))
        -- With split texts the requirements come in their own packet (ER).
        local separate = (ev.parts.ER or 0) >= rev or (ev.rev == rev and hasBit(ev.mask, 16))
        if not separate then ev.req = emptyNil(events.clean(f[6], 100)) end
    elseif kind == "ER" then
        ev.req = emptyNil(events.clean(f[5], 100))
    elseif kind == "EG" then
        local targets = decodeTargets(f[5])
        if not validTargets(targets) then return reject("goals") end
        ev.targets = targets
    elseif kind == "EL" then
        if not validLoot[f[5]] then return reject("loot") end
        ev.loot = { rule = f[5], item = num(f[6]), who = emptyNil(events.clean(f[7], 48)), text = emptyNil(events.clean(f[8], 80)) }
    elseif kind == "EO" then
        local list = {}
        for name in (f[5] or ""):gmatch("[^;]+") do if #list < 3 and #name <= 60 then list[#list + 1] = canon(name) end end
        ev.coorg = list
    end
    local mine = ev.signups[player]
    if textBefore and partRev > 0 and not ev.stub and ev.status ~= "cancelled" and mine and mine.state ~= "out"
        and textBefore ~= events.partText(ev, kind) then
        notes[#notes + 1] = { code = "changed", ev = ev, rev = rev }
    end
    ev.parts[kind] = rev
    ev.partsVia[kind] = not authorized and sender or nil
    ev.raw = ev.raw or {}
    ev.raw[kind] = { rev = rev, p = packet }
    return true, notes
end

-- Public receive: logs accepted and rejected packets for the diagnostics (duplicates are only counted).
function events.receive(guild, sender, packet, ctx)
    lastReject = nil
    local ok, changed, notes = pcall(receivePacket, guild, sender, packet, ctx)
    if not ok then
        lastReject = "error: " .. tostring(changed)
        changed, notes = false, nil
    end
    local kind = type(packet) == "string" and packet:sub(1, 2) or "?"
    local f = type(packet) == "string" and split(packet) or {}
    local id = f[2] and f[3] and events.id(f[2], f[3]) or nil
    local stats = session.stats
    events.lastReject = lastReject
    if changed then
        stats.received = stats.received + 1
        noteResponse(ctx.now)
        local ev = id and events.store(guild).events[id]
        local entry = { t = ctx.now, d = "R", k = kind, i = id, r = tonumber(f[4]) or nil, n = #packet, p = sender }
        if ev and kind == "EH" then
            entry.m = ("%s · organizer rights %s"):format(ev.via and ("relayed via " .. ev.via) or "direct",
                ev.rightsOk and "ok" or "missing (kept, hidden)")
        elseif ev and ev.via and kind ~= "ES" then
            entry.m = "relayed"
        end
        if ev and (kind == "EH" or kind:match("^E[TDRGLO]$")) then
            local missing = events.missing(ev, ctx.player)
            if #missing > 0 then entry.m = (entry.m and entry.m .. " · " or "") .. "missing " .. table.concat(missing, ",") end
        end
        events.log(entry)
    elseif lastReject == "duplicate" then
        stats.duplicate = stats.duplicate + 1
    elseif lastReject and lastReject ~= "request" and lastReject ~= "answer" and lastReject ~= "offer" and lastReject ~= "want" then
        stats.rejected = stats.rejected + 1
        events.log({ t = ctx.now, d = "X", k = kind, i = id, n = type(packet) == "string" and #packet or 0, p = sender, m = lastReject })
    elseif lastReject then
        events.log({ t = ctx.now, d = "R", k = kind, i = id, n = #packet, p = sender, m = lastReject })
    end
    return changed or false, notes
end

-- Send queue --------------------------------------------------------------------------------------------------
-- Bounded queue with priorities (0 = sync request, 1 = user action, 2 = regular share,
-- 3 = relay/answer),
-- a token bucket against the server's addon message throttle and retries with backoff.
-- A packet only counts as delivered when the client accepted it (SendAddonMessage result).

local function findItem(key)
    for index, item in ipairs(session.outbox) do if item.key == key then return index, item end end
end

local function removeItem(item)
    for index, other in ipairs(session.outbox) do
        if other == item then table.remove(session.outbox, index) return end
    end
end

function events.enqueue(packet, meta, now)
    meta = meta or {}
    local kind = type(packet) == "string" and packet:sub(1, 2) or "?"
    if type(packet) ~= "string" or #packet > 255 then
        events.log({ t = now, d = "X", k = kind, n = type(packet) == "string" and #packet or 0, m = "not queued: longer than 255 bytes" })
        return false
    end
    local key = meta.key or packet
    local _, existing = findItem(key)
    if existing then
        existing.packet, existing.tries, existing.next = packet, 0, 0
        existing.prio = math.min(existing.prio, meta.prio or 2)
        existing.meta = meta
        return true
    end
    if #session.outbox >= events.OUTBOX_MAX then
        -- Make room by dropping the lowest priority, oldest entry; never drop for a lower priority.
        local victim
        for _, item in ipairs(session.outbox) do
            if not victim or item.prio > victim.prio or (item.prio == victim.prio and item.seq < victim.seq) then victim = item end
        end
        if not victim or victim.prio < (meta.prio or 2) then
            events.log({ t = now, d = "X", k = kind, n = #packet, m = "queue full" })
            return false
        end
        removeItem(victim)
        events.log({ t = now, d = "X", k = victim.packet:sub(1, 2), n = #victim.packet, m = "dropped from full queue" })
    end
    session.seq = session.seq + 1
    session.outbox[#session.outbox + 1] = { packet = packet, key = key, group = meta.group, prio = meta.prio or 2,
        tries = 0, next = 0, seq = session.seq, meta = meta }
    return true
end

function events.dropGroup(group)
    for index = #session.outbox, 1, -1 do
        if session.outbox[index].group == group then table.remove(session.outbox, index) end
    end
end

function events.queued(group)
    local count = 0
    for _, item in ipairs(session.outbox) do if not group or item.group == group then count = count + 1 end end
    return count
end

local function delivered(item, now)
    local meta = item.meta
    if meta.onSent then meta.onSent(now) end
    local ev = meta.ev
    if ev and meta.member and meta.drev then
        local decision = ev.decisions and ev.decisions[meta.member]
        if decision and decision.drev == meta.drev then decision.pending = nil end
    end
    if ev and meta.share and item.group and events.queued(item.group) == 0 and ev.rev == meta.rev then
        ev.dirty = nil
        ev.sharedAt = now
    end
end

local function failed(item, now)
    local meta = item.meta
    if meta.onFail then meta.onFail(now) end
    if meta.ev and meta.share then
        -- The share is repeated later as a whole; nothing counts as delivered.
        meta.ev.dirty = true
        meta.ev.nextShare = now + 30
        if item.group then events.dropGroup(item.group) end
    end
end

function events.drain(now, send, limit, group)
    session.tokens = math.min(events.BUCKET, session.tokens + math.max(0, now - (session.tokenAt or 0)))
    session.tokenAt = now
    local due = {}
    for _, item in ipairs(session.outbox) do
        if item.next <= now and (not group or item.group == group) then due[#due + 1] = item end
    end
    table.sort(due, function(a, b) if a.prio ~= b.prio then return a.prio < b.prio end return a.seq < b.seq end)
    local sent = 0
    for _, item in ipairs(due) do
        if sent >= (limit or 3) or session.tokens < 1 then break end
        session.tokens = session.tokens - 1
        item.tries = item.tries + 1
        local ok = send(item.packet) and true or false
        local f = split(item.packet)
        local id = f[2] and f[3] and tokenTime(f[3]) and events.id(f[2], f[3]) or nil
        if ok then
            removeItem(item)
            sent = sent + 1
            session.stats.sent = session.stats.sent + 1
            events.log({ t = now, d = "S", k = item.packet:sub(1, 2), i = id, r = tonumber(f[4]), n = #item.packet,
                m = item.tries > 1 and ("ok after %d attempts"):format(item.tries) or nil })
            delivered(item, now)
        else
            session.stats.failed = session.stats.failed + 1
            if item.tries >= events.MAX_TRIES then
                removeItem(item)
                events.log({ t = now, d = "F", k = item.packet:sub(1, 2), i = id, n = #item.packet,
                    m = ("given up after %d attempts"):format(item.tries) })
                failed(item, now)
            else
                item.next = now + math.min(60, 2 ^ item.tries)
                events.log({ t = now, d = "F", k = item.packet:sub(1, 2), i = id, n = #item.packet,
                    m = ("attempt %d failed, retry in %ds"):format(item.tries, item.next - now) })
            end
        end
    end
    return sent
end

-- Regular share of an own event: header, parts and decisions (pending ones only for a flush).
local function enqueueShare(id, ev, now, prio, onlyPending)
    local group = "share:" .. id
    events.dropGroup(group)
    local packets = events.packets(ev)
    local decisions = {}
    for member, decision in pairs(ev.decisions or {}) do
        if decision.pending or not onlyPending then
            packets[#packets + 1] = events.decisionPacket(ev, member, decision)
            decisions[#packets] = { member = member, drev = decision.drev }
        end
    end
    local queued = 0
    for index, packet in ipairs(packets) do
        local meta = { key = group .. ":" .. index, group = group, prio = prio, ev = ev, rev = ev.rev, share = true }
        if decisions[index] then meta.member, meta.drev = decisions[index].member, decisions[index].drev end
        if events.enqueue(packet, meta, now) then queued = queued + 1 end
    end
    ev.nextShare = now + events.SHARE_EVERY + math.random(0, 60)
    return queued
end

-- Complete data of an event for a member who misses it: the organizer's packets byte for
-- byte where they were received, decisions and all sign-ups (forwarded as EU).
function events.fullShare(ev, player)
    local list
    local rawHeader = ev.raw and ev.raw.EH
    if events.mayManage(ev, player) or not rawHeader or rawHeader.rev ~= ev.rev then
        list = events.packets(ev)
    else
        list = { rawHeader.p }
        for _, kind in ipairs(PART_KINDS) do
            local raw = ev.raw[kind]
            if raw and raw.rev == ev.rev then list[#list + 1] = raw.p end
        end
    end
    for member, decision in pairs(ev.decisions or {}) do list[#list + 1] = events.decisionPacket(ev, member, decision) end
    for member, signup in pairs(ev.signups or {}) do
        if signup.mine then list[#list + 1] = events.signupPacket(ev, signup)
        elseif not events.same(member, player) then list[#list + 1] = events.relaySignupPacket(ev, member, signup) end
    end
    return list
end

-- Sends a change at once (for example right after a click). Packets that the client does
-- not accept stay queued and are retried; the event only counts as shared when every
-- packet was delivered.
function events.flush(ev, send, now)
    now = now or (time and time()) or 0
    local id = events.id(ev.owner, ev.token)
    ev.dirty = true
    enqueueShare(id, ev, now, 1, true)
    events.drain(now, send, events.BUCKET, "share:" .. id)
end

-- Sync requests, offers and relays ------------------------------------------------------------------------------

local function schedule(key, task)
    local existing = session.tasks[key]
    if existing and existing.at <= task.at then return end
    session.tasks[key] = task
end

function scheduleOffers(guild, player, now, requester)
    local store = events.store(guild)
    for id, ev in pairs(store.events) do
        if not ev.stub and now < events.ends(ev) + DAY and #events.missing(ev, player) == 0 then
            local delay = events.mayManage(ev, player) and math.random(1, 3) or math.random(3, 9)
            schedule("offer:" .. id, { kind = "offer", guild = guild, id = id, at = now + delay, since = now })
        end
    end
    schedule("answer", { kind = "answer", guild = guild, at = now + math.random(1, 6), since = now, to = requester })
end

function scheduleRelay(guild, id, now, player, reason)
    local ev = events.store(guild).events[id]
    if not ev then return end
    local delay = events.mayManage(ev, player) and math.random(0, 2) or math.random(2, 8)
    schedule("relay:" .. id, { kind = "relay", guild = guild, id = id, at = now + delay, since = now, reason = reason })
end

function want(_, id, ev, owner, token, now, player)
    local entry = session.wants[id] or { n = 0, at = -math.huge }
    session.wants[id] = entry
    if now - entry.at < 20 + 30 * entry.n or entry.n >= 6 then return false end
    entry.n, entry.at = entry.n + 1, now
    local rev = ev and not ev.stub and ev.rev or 0
    local sig = ev and not ev.stub and events.signature(ev) or 0
    local need = ev and #events.missing(ev, player) > 0 and 1 or 0
    return events.enqueue(table.concat({ "EW", owner, token, rev, sig, need }, "~"),
        { key = "EW:" .. id, prio = 2 }, now)
end
events.want = function(guild, id, now, player)
    local ev = events.store(guild).events[id]
    if not ev then return false end
    return want(guild, id, ev, ev.owner, ev.token, now, player)
end

local function runTask(task, player, now)
    local store = events.store(task.guild)
    if task.kind == "answer" then
        local count = 0
        for _, ev in pairs(store.events) do if not ev.stub and now < events.ends(ev) + DAY then count = count + 1 end end
        events.enqueue("EA~" .. count, { key = "EA", prio = 3 }, now)
        return
    end
    local ev = store.events[task.id]
    if not ev or ev.stub or store.tombs[task.id] then return end
    if task.kind == "offer" then
        local offer = session.offers[task.id]
        local sig = events.signature(ev)
        if offer and offer.at >= task.since and offer.rev >= ev.rev and (offer.sig or 0) >= sig then return end
        events.enqueue(table.concat({ "EV", ev.owner, ev.token, ev.rev, sig, ev.status or "" }, "~"),
            { key = "EV:" .. task.id, prio = 3 }, now)
    elseif task.kind == "relay" then
        local heard = session.heard[task.id]
        if heard and heard.at > task.since then
            if task.reason == "rev" and (heard.rev or 0) >= ev.rev then return end
            if task.reason == "roster" and heard.roster and heard.roster > task.since then return end
        end
        local group = "relay:" .. task.id
        events.dropGroup(group)
        for index, packet in ipairs(events.fullShare(ev, player)) do
            events.enqueue(packet, { key = group .. ":" .. index, group = group, prio = 3 }, now)
        end
        events.log({ t = now, d = "Q", k = "EH", i = task.id, r = ev.rev, m = "relay queued (" .. task.reason .. ")" })
    end
end

-- Asks reachable guild members for missing and newer events (login, guild sync, button).
function events.requestSync(guild, player, now, manual)
    local sync = session.sync
    if sync.requestAt and now - sync.requestAt < 20 then return false, "recent" end
    session.sync = { requestAt = now, manual = manual, responses = 0, guild = guild }
    sync = session.sync
    local store = events.store(guild)
    for _, ev in pairs(store.events) do
        if events.same(ev.owner, player) and not ev.stub then ev.nextShare = math.min(ev.nextShare or 0, now + 2) end
        local mine = ev.signups and ev.signups[player]
        if mine and mine.mine then mine.nextShare = math.min(mine.nextShare or 0, now + 5) end
    end
    local ok = events.enqueue("EQ", { key = "EQ", prio = 0,
        onSent = function(at) sync.delivered = at end,
        onFail = function(at) sync.failed, sync.final, sync.finalAt = true, true, at end }, now)
    events.log({ t = now, d = "Q", k = "EQ", m = manual and "manual sync request" or "sync request" })
    return ok
end

-- Called about once per second: scheduled offers/relays, the send queue and the sync state.
function events.pump(guild, player, now, send)
    for key, task in pairs(session.tasks) do
        if task.at <= now then
            session.tasks[key] = nil
            if task.guild == guild then runTask(task, player, now) end
        end
    end
    local sent = 0
    if #session.outbox > 0 then sent = events.drain(now, send, 2) end
    local sync = session.sync
    if sync.delivered and not sync.final and now - sync.delivered >= events.SYNC_WAIT then
        sync.final, sync.finalAt = true, now
        if (sync.responses or 0) > 0 and sync.guild then syncInfo(sync.guild).lastSuccess = sync.delivered end
        events.log({ t = now, d = "Q", k = "EQ", m = ("sync finished: %d answers"):format(sync.responses or 0) })
    end
    return sent
end

function events.busy()
    return #session.outbox > 0 or next(session.tasks) ~= nil or (session.sync.requestAt ~= nil and not session.sync.final)
end

-- Summary for the sync button and the diagnostics.
function events.syncStatus(guild, player, now)
    local store = events.store(guild)
    local known, incomplete, relayed, waitingRights, outdated = 0, {}, 0, 0, {}
    for id, ev in pairs(store.events) do
        if not ev.stub then
            known = known + 1
            if ev.newerRev and ev.newerRev > (ev.rev or 0) and now < events.ends(ev) + DAY then outdated[#outdated + 1] = id end
            if ev.via then relayed = relayed + 1 end
            if ev.rightsOk == false then waitingRights = waitingRights + 1 end
        end
        if (ev.stub or now < events.ends(ev) + DAY) and #events.missing(ev, player) > 0 then incomplete[#incomplete + 1] = id end
    end
    local sync = session.sync
    local status
    if sync.requestAt and not sync.final and not sync.delivered and #session.outbox > 0 then status = "sending"
    elseif sync.requestAt and not sync.final then status = "waiting"
    elseif sync.failed then status = "failed"
    elseif #incomplete > 0 or #outdated > 0 then status = "incomplete"
    elseif sync.final and (sync.responses or 0) == 0 then status = "noreply"
    elseif #session.outbox > 0 then status = "sending"
    elseif sync.final then status = "ok"
    else status = "idle" end
    return { status = status, known = known, incomplete = incomplete, outdated = outdated, relayed = relayed, waitingRights = waitingRights,
        pending = #session.outbox, lastSuccess = syncInfo(guild).lastSuccess, lastRequest = sync.requestAt,
        responses = sync.responses or 0, lastReceive = session.lastReceive, stats = session.stats }
end

-- Periodic work (every 15-25 s): re-share own events, own sign-ups and pending decisions,
-- ask for missing parts, grow series, prune. All packets go through the send queue.
function events.tick(guild, player, now, send, keepDays)
    local store = events.store(guild)
    events.extendSeries(guild, player, now)
    for id, ev in pairs(store.events) do
        ev.shareQueue = nil -- former in-event queue (v0.9.66), replaced by the send queue
        local finished = ev.stub and (tokenTime(ev.token) or 0) < now - 7 * DAY
            or (not ev.stub and events.ends(ev) + (keepDays or 30) * DAY < now)
        if finished then
            store.events[id] = nil
            store.tombs[id] = now
            events.dropGroup("share:" .. id)
        else
            local shareable = ev.stub or now < events.ends(ev) + DAY
            local own = not ev.stub and events.same(ev.owner, player)
            if own then
                if shareable and (ev.dirty or (ev.nextShare or 0) <= now) and events.queued("share:" .. id) == 0 then
                    enqueueShare(id, ev, now, ev.dirty and 1 or 2, false)
                end
            elseif shareable and #events.missing(ev, player) > 0 and now - (ev.received or 0) >= 15 then
                want(guild, id, ev, ev.owner, ev.token, now, player)
            end
            local mine = not ev.stub and ev.signups[player]
            if mine and mine.mine and shareable and (mine.nextShare or 0) <= now then
                events.enqueue(events.signupPacket(ev, mine), { key = "ES:" .. id, prio = 2 }, now)
                mine.nextShare = now + events.SIGNUP_SHARE_EVERY + math.random(0, 60)
                mine.byOther = nil
            end
            -- Sign-ups of the player's other characters that were entered with this character are announced with the
            -- member named (the character itself sends its own again after its next login).
            if not ev.stub and shareable and events.sameplayer then
                for member, signup in pairs(ev.signups) do
                    if signup.mine and signup.byOther and member ~= player and not events.same(member, player)
                        and (signup.nextShare or 0) <= now and events.sameplayer(member, player) then
                        events.enqueue(events.relaySignupPacket(ev, member, signup), { key = "EU:" .. id .. ":" .. tostring(member), prio = 2 }, now)
                        signup.nextShare = now + events.SIGNUP_SHARE_EVERY + math.random(0, 60)
                    end
                end
            end
            -- Decisions of co-organizers are shared by their own client.
            if not ev.stub and not own and events.mayManage(ev, player) and shareable then
                for member, decision in pairs(ev.decisions) do
                    if decision.pending then
                        events.enqueue(events.decisionPacket(ev, member, decision), { key = "EC:" .. id .. ":" .. member,
                            prio = 1, ev = ev, member = member, drev = decision.drev }, now)
                    end
                end
            end
        end
    end
    for id, at in pairs(store.tombs) do if at < now - 90 * DAY then store.tombs[id] = nil end end
    for key, at in pairs(store.seen) do if at < now - 90 * DAY then store.seen[key] = nil end end
    for sid, series in pairs(store.series) do
        if series.first + series.total * series.every * DAY < now - 30 * DAY then store.series[sid] = nil end
    end
    return events.drain(now, send, events.PACKETS_PER_TICK)
end

-- Removes an event from this character's data for good (tombstone against re-sync).
function events.removeLocal(guild, id, now)
    local store = events.store(guild)
    store.events[id] = nil
    store.tombs[id] = now
    store.archived[id] = nil
end

-- Participants that would be affected by a deletion (confirmed, tentative, signed up, waitlist).
function events.hasParticipants(ev)
    for _, entry in ipairs(events.roster(ev).entries) do
        if entry.status ~= "out" and entry.status ~= "rejected" then return true end
    end
    return false
end

-- Deleting: an active event with participants must be cancelled first. An own active event
-- without participants is cancelled for the guild (so it disappears for everybody) and then
-- removed locally with a tombstone, so no later sync can bring it back.
function events.delete(guild, ev, player, now, send)
    local active = events.active(ev, now)
    if active and events.hasParticipants(ev) then return false, "participants" end
    if active then
        if not events.same(ev.owner, player) or not events.setStatus(ev, "cancelled", now) then return false, "status" end
        events.flush(ev, send, now)
    end
    events.removeLocal(guild, events.id(ev.owner, ev.token), now)
    return true
end

function events.archive(guild, id, archived)
    events.store(guild).archived[id] = archived and true or nil
end

-- Notification de-duplication across reloads and repeated syncs.
function events.once(guild, key, now)
    local seen = events.store(guild).seen
    if seen[key] then return false end
    seen[key] = now
    return true
end

-- Reminders due now for events this character takes part in or organizes.
-- offsets: list of minutes before start (0 = at start).
function events.dueReminders(guild, player, now, offsets)
    local list = {}
    for id, ev in pairs(events.all(guild)) do
        if not ev.stub and ev.mode == "plan" and (ev.status == "open" or ev.status == "closed" or ev.status == "started") then
            local mine = events.same(ev.owner, player)
            if not mine then
                local signup = ev.signups[player]
                local decision = ev.decisions[player]
                mine = signup and signup.state ~= "out" and not (decisionValid(signup, decision) and decision.d == "R")
            end
            if mine then
                for _, offset in ipairs(offsets) do
                    local at = ev.starts - offset * 60
                    -- Only the latest due reminder; never for events that are already over.
                    if now >= at and now < ev.starts + 10 * 60 and now < at + math.max(15 * 60, offset * 6) then
                        local key = ("r:%s:%.0f:%d"):format(id, ev.starts, offset)
                        list[#list + 1] = { key = key, ev = ev, id = id, offset = offset }
                    end
                end
            end
        end
    end
    return list
end

-- Binding participation of a character (GUID or any spelling): the organizer, who always
-- takes part, or a confirmed participant. Tentative, pending, waitlisted, withdrawn and
-- declined sign-ups are not binding.
function events.bindingParticipant(ev, player)
    if not ev or ev.stub or not player then return false end
    if events.same(ev.owner, player) then return true end
    for _, entry in ipairs(events.roster(ev).entries) do
        if events.same(entry.name, player) then return entry.status == "confirmed" end
    end
    return false
end

-- Start reminders 30 and 15 minutes before the start, for binding participants only.
-- Only the latest stage that is due is returned, so a late login shows the current
-- reminder and never both. The key contains the event, its start time, the character
-- and the stage: a moved event is reminded again for its new time, every character at
-- most once per stage and start time, and a reload never repeats it (events.once).
-- The 15-minute key keeps the format of 0.9.69/0.9.70, so updating does not repeat it.
events.REMIND_STAGES = { 30 * 60, 15 * 60 }
events.REMIND_BEFORE = 15 * 60
function events.reminderKey(id, starts, player, lead)
    local key = ("start:%s:%.0f:%s"):format(id, starts, tostring(player))
    if lead ~= events.REMIND_BEFORE then key = key .. ":" .. math.floor(lead / 60) end
    return key
end

function events.dueStartReminders(guild, player, now, stages)
    if type(stages) == "number" then stages = { stages } end
    stages = stages or events.REMIND_STAGES
    local list = {}
    for id, ev in pairs(events.all(guild)) do
        if not ev.stub and ev.mode == "plan" and (ev.status == "open" or ev.status == "closed") and ev.starts
            and now < ev.starts and events.bindingParticipant(ev, player) then
            local stage
            for _, lead in ipairs(stages) do
                if now >= ev.starts - lead and (not stage or lead < stage) then stage = lead end
            end
            if stage then
                list[#list + 1] = { ev = ev, id = id, seconds = ev.starts - now, lead = stage, starts = ev.starts,
                    key = events.reminderKey(id, ev.starts, player, stage) }
            end
        end
    end
    table.sort(list, function(a, b) return a.ev.starts < b.ev.starts end)
    return list
end

-- Header fields whose change is reported to participants as "event changed" (date,
-- status and loot have their own notes).
function events.headerSig(ev)
    local slots = ev.slots or {}
    local fields = { ev.cat, ev.duration, ev.deadline, ev.minLevel, ev.maxLevel, ev.model, slots.T, slots.H, slots.D,
        ev.size, ev.dungeon, ev.goal, ev.runs, ev.approve, ev.mask }
    for index = 1, 15 do fields[index] = tostring(fields[index]) end
    return table.concat(fields, "|")
end

-- Texts carried by a part packet, compared to report changes (nil for other parts).
function events.partText(ev, kind)
    if kind == "ET" then return (ev.title or "") .. "\1" .. (ev.place or "") end
    if kind == "ED" or kind == "ER" then return (ev.desc or "") .. "\1" .. (ev.req or "") end
end

-- Migration of the former dungeon dates (BoardNotes kind "G") into the event view.
-- The old records stay untouched so older ForeverGuild versions keep working; this view
-- maps them 1:1 without inventing data. Returns an event-like table.
function events.fromLegacy(note, eligible)
    local ev = { legacy = true, owner = note.owner, token = note.token, rev = 1, cat = "dungeon", mode = "plan",
        status = note.closed and "cancelled" or "open", title = note.title, desc = note.text ~= "" and note.text or nil,
        starts = note.ends, duration = nil, dungeon = note.activity, model = note.slots and "dungeon" or "open",
        slots = note.slots and { T = note.slots.T, H = note.slots.H, D = note.slots.D } or nil, ownerRole = note.ownerRole,
        signups = {}, decisions = {}, partnerGuild = note.partnerGuild, created = tokenTime(note.token) }
    local queue = addon.boardNotes and addon.boardNotes.placements(note, eligible or function() return true end) or {}
    for _, entry in ipairs(queue) do
        ev.signups[entry.member] = { state = "in", role = entry.reply.role, alt = "", note = "", rev = 1, at = entry.reply.at or 0 }
        ev.decisions[entry.member] = { d = entry.confirmed and "C" or "W", role = entry.reply.role, mrev = 1, drev = 1 }
    end
    return ev
end

-- Fields of a legacy note for "take over into the new format" (organizer only).
function events.legacyFields(note)
    -- Accepts the stored note as well as its event view (fromLegacy).
    local dungeon = note.dungeon or note.activity
    return { cat = "dungeon", mode = "plan", title = note.title, desc = note.desc or note.text, starts = note.starts or note.ends,
        duration = 120, model = note.slots and "dungeon" or "open",
        slots = note.slots and { T = note.slots.T, H = note.slots.H, D = note.slots.D },
        ownerRole = note.ownerRole, dungeon = dungeon, goal = dungeon and "full" or nil }
end

-- Filters ---------------------------------------------------------------------------------------------

-- f: { text, cat, period ("now","today","tomorrow","week","all"), status ("open","full","waitlist"),
--      fits (bool), level, roles (mask string "THD"), role, mine ("in","notin"), organizer, guild ("own","partner") }
function events.matches(ev, f, ctx)
    local now = ctx.now
    if f.cat and f.cat ~= "all" and ev.cat ~= f.cat then return false end
    if f.text and f.text ~= "" then
        local hay = ev.searchText
        if not hay or ev.searchRev ~= ev.rev then
            hay = ctx.lower(table.concat({ ev.title or "", ev.desc or "", ev.place or "", ev.req or "", ctx.extra(ev) or "" }, " "))
            ev.searchText, ev.searchRev = hay, ev.rev
        end
        if not hay:find(ctx.lower(f.text), 1, true) then return false end
    end
    if f.period and f.period ~= "all" then
        local today = ctx.dayStart(now)
        if f.period == "now" and not (ev.mode == "now" or ev.starts <= now + HOUR) then return false end
        if f.period == "today" and ev.starts >= today + DAY then return false end
        if f.period == "tomorrow" and not (ev.starts >= today + DAY and ev.starts < today + 2 * DAY) then return false end
        if f.period == "week" and ev.starts >= today + 7 * DAY then return false end
    end
    local roster = ev.rosterCache or events.roster(ev)
    local counts = roster.counts
    if f.status == "open" and counts.full then return false end
    if f.status == "full" and not counts.full then return false end
    if f.status == "waitlist" and counts.waitlist == 0 then return false end
    if f.fits then
        local level = ctx.level
        if level and ((ev.minLevel and level < ev.minLevel) or (ev.maxLevel and level > ev.maxLevel)) then return false end
        if ev.slots and ctx.roles and ctx.roles ~= "" then
            local any = false
            for role in ctx.roles:gmatch("[THD]") do if events.free(ev, counts, role) > 0 then any = true end end
            if not any then return false end
        end
    end
    if f.role and f.role ~= "any" and ev.slots and events.free(ev, counts, f.role) == 0 then return false end
    if f.mine then
        local signup = ev.signups and ev.signups[ctx.player]
        local signed = (signup and signup.state ~= "out") or events.same(ev.owner, ctx.player)
        if f.mine == "in" and not signed then return false end
        if f.mine == "notin" and signed then return false end
    end
    if f.organizer and f.organizer ~= "all" and not events.same(ev.owner, f.organizer) then return false end
    if f.guild == "own" and ev.partnerGuild then return false end
    if f.guild == "partner" and not ev.partnerGuild then return false end
    return true
end

function events.sorter(key)
    if key == "created" then
        return function(a, b) if (a.created or 0) ~= (b.created or 0) then return (a.created or 0) > (b.created or 0) end return a.id < b.id end
    elseif key == "free" then
        return function(a, b)
            local first, second = a.freeCount or 0, b.freeCount or 0
            if first ~= second then return first > second end
            return a.starts < b.starts
        end
    elseif key == "category" then
        return function(a, b)
            local first, second = events.byCategory[a.cat].order, events.byCategory[b.cat].order
            if first ~= second then return first < second end
            return a.starts < b.starts
        end
    end
    return function(a, b) if a.starts ~= b.starts then return a.starts < b.starts end return a.id < b.id end
end
