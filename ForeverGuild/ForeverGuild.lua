local _, addon = ...
local orderBook = addon and addon.orders
local guildBank, guildBankOpen = addon and addon.guildBank, false
local bankScan, startBankScan, scanVisibleBank, requestBankSnapshot
local lastBankRequest, lastBankReply = -60, -60
local showOrderMenu, showOrderDialog, orderMenu, orderDialog, orderChannel
local orderNotice, updateOrderNotice
local addonVersion = "0.9.94"
local settingsWindow, minimapIcon, guildShortcut
local updateGuildShortcut
local prefix, rolePrefix = "ForeverGuild1", "ForeverGuildRole"
local roleChannel, memberRoles, roleRecords
local canEditMember
local receiveRole
local rosterSelected
local frame = CreateFrame("Frame")
local trade = C_TradeSkillUI
local chat = C_ChatInfo
local de = GetLocale() == "deDE"
local L = addon.L
local guildKey, database, player, registered
local pending, response, scanPending = {}, false, false
local queue, sending, sequence = {}, false, 0
local lastRequest, lastPublish, lastGuildQuery = -60, -60, -300
local backgroundScan
local window, search
local selected, activeTab = nil, "roster"
local roster, expanded, collapsedCategories = {}, {}, {}
local logEvent
local refresh
local utf8Lower = strlower or string.lower

local function diagnose(level, area, detail)
    ForeverGuildDiagnostics = ForeverGuildDiagnostics or {}
    local history = ForeverGuildDiagnostics
    local clean = tostring(detail):gsub("|", "/"):gsub("[%c]", " ")
    history[#history + 1] = { at = time(), level = level, area = area, detail = clean:sub(1, 450) }
    if #history > 400 then table.remove(history, 1) end
end

local function preference(key)
    return not ForeverGuildSettings or ForeverGuildSettings[key] ~= false
end

local function uiInCombat()
    return (InCombatLockdown and InCombatLockdown())
        or (UnitAffectingCombat and UnitAffectingCombat("player"))
end

local function reportError(area, err)
    diagnose("ERROR", area, err)
    if geterrorhandler then geterrorhandler()(err) end
end

local function after(delay, callback)
    C_Timer.After(delay, function()
        local ok, err = pcall(callback)
        if not ok then reportError("timer", err) end
    end)
end

local function registerMessagePrefix(value)
    if not chat or not chat.RegisterAddonMessagePrefix then return false end
    local ok, result = pcall(chat.RegisterAddonMessagePrefix, value)
    local codes = Enum and Enum.RegisterAddonMessagePrefixResult
    local success = codes and codes.Success or 0
    local duplicate = codes and codes.DuplicatePrefix or 1
    if ok and (result == true or result == success or result == duplicate) then return true end
    if chat.IsAddonMessagePrefixRegistered then
        local checked, active = pcall(chat.IsAddonMessagePrefixRegistered, value)
        return checked and active == true
    end
    return false
end

local function guildIdentity()
    local name, _, _, realm = GetGuildInfo("player")
    if not name or name == "" or (IsInGuild and not IsInGuild()) then return end
    return (realm or GetNormalizedRealmName()) .. ":" .. name
end

local function fullName(name, realm)
    local character, suffix = name:match("^([^-]+)%-(.*)$")
    character = (character or name):match("^%s*(.-)%s*$")
    realm = suffix or realm
    if not realm or not realm:find("[^%s%-]") then realm = GetNormalizedRealmName() end
    local normalizedRealm = realm:gsub("[%s%-]", "")
    local key = character .. "-" .. normalizedRealm
    -- Forever reports the own character as "Sonarok-Nimrison" (UnitFullName) and as
    -- "Sonarok Nimrison-" (roster, addon messages). Same given name alone is not enough:
    -- surnames must match whenever both spellings carry one (Events.lua parser).
    if player and addon.events.compatible(key, player) then
        return player
    end
    return key
end

-- Roster key of a character in any spelling ("Sonarok-Nimrison", "Sonarok Nimrison-",
-- "Sonarok Nimrison"). Only a unique roster entry is returned; two candidates (for example
-- the same given name with different surnames) are never merged.
local function roleMemberKey(name)
    -- Shared resolution (Identity.lua): Blizzard member data decides when available.
    local known = addon.identity.rosterKey(name)
    if known and (known == player or roster[known]) then return known end
    local key = fullName(name)
    if key == player or roster[key] then return key end
    if not addon.events.parseName(key) then return key end
    local match
    for candidate in pairs(roster) do
        if addon.events.compatible(key, candidate) then
            if match then return key end
            match = candidate
        end
    end
    return match or key
end

local function normalizeRoleRecords()
    local aliases = {}
    for key in pairs(roleRecords or {}) do
        local target = roleMemberKey(key)
        if target ~= key then aliases[key] = target end
    end
    for alias, target in pairs(aliases) do
        local record, current = roleRecords[alias], roleRecords[target]
        if not current or record.revision > current.revision then roleRecords[target] = record end
        roleRecords[alias] = nil
    end
    for key, record in pairs(roleRecords or {}) do
        if record.author then record.author = roleMemberKey(record.author) end
    end
    local legacyAliases = {}
    for key in pairs(memberRoles or {}) do
        local target = roleMemberKey(key)
        if target ~= key then legacyAliases[key] = target end
    end
    for alias, target in pairs(legacyAliases) do
        if memberRoles[target] == nil then memberRoles[target] = memberRoles[alias] end
        memberRoles[alias] = nil
    end
end

local function normalizeProfiles()
    local normalized = {}
    for name, data in pairs(database) do
        local key = fullName(name)
        local previous = normalized[key]
        if key ~= player and (not previous or data.updated > previous.updated) then
            normalized[key] = data
        end
    end
    for key in pairs(database) do database[key] = nil end
    for key, data in pairs(normalized) do database[key] = data end
    if addon.recipeFinder then addon.recipeFinder.invalidate() end
end

local refreshQueued = false
local function queueRefresh()
    if refreshQueued or not window or not window:IsShown() then return end
    refreshQueued = true
    after(.08, function()
        refreshQueued = false
        refresh()
    end)
end

local function sendNext()
    local message = table.remove(queue, 1)
    if message and guildIdentity() == guildKey and database then
        if message:sub(1, 2) == "B:" and not preference("bankShare") then
            after(0, sendNext)
            return
        end
        local channelPrefix = message:match("^[RASMF]:") and rolePrefix or prefix
        local ok, status = pcall(chat.SendAddonMessage, channelPrefix, message, "GUILD")
        local success = Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.Success or 0
        if not ok or (status ~= nil and status ~= success and status ~= true) then
            diagnose("ERROR", "send", status)
        end
        after(0.25, sendNext)
    else
        queue = {}
        sending = false
    end
end

local function enqueue(messages)
    if not registered or #queue + #messages > 140 then
        diagnose("WARN", "queue", "Message batch could not be queued")
        return false
    end
    for _, message in ipairs(messages) do queue[#queue + 1] = message end
    if not sending then
        sending = true
        sendNext()
    end
    return true
end

local function writeProfile()
    local lines = {}
    for id, profession in pairs(ForeverGuildCharacter) do
        local ids = {}
        for recipe in pairs(profession.recipes) do ids[#ids + 1] = recipe end
        table.sort(ids)
        lines[#lines + 1] = table.concat({
            id, profession.skill, profession.maximum, profession.scanned and 1 or 0, table.concat(ids, ",")
        }, ":")
    end
    table.sort(lines)
    return table.concat(lines, ";")
end

local function readProfile(payload)
    local profile = {}
    if payload == "-" then return profile end
    if payload == "" then return end
    local count = 0
    for line in payload:gmatch("[^;]+") do
        local id, skill, maximum, scanned, recipes = line:match("^(%d+):(%d+):(%d+):([01]):([%d,]*)$")
        if not id then return end
        id, skill, maximum = tonumber(id), tonumber(skill), tonumber(maximum)
        count = count + 1
        if count > 16 or profile[id] or id > 100000 or skill > 1000 or maximum > 1000 then return end
        local profession = { skill = skill, maximum = maximum, scanned = scanned == "1", recipes = {} }
        for recipe in recipes:gmatch("%d+") do
            local recipeID = tonumber(recipe)
            if recipeID < 1 or recipeID > 2147483647 then return end
            profession.recipes[recipeID] = true
        end
        profile[id] = profession
    end
    if count > 0 then return profile end
end

local function selfRoleMessage(record)
    return ("S:%.0f:%d:%d"):format(record.revision, record.mask, record.spec)
end

-- The own main/twink assignment, only while sharing is on (or once to withdraw it): Twinks.lua decides.
local function publishLink(force)
    if not database or not roleChannel then return end
    local message, commit, differs = addon.twinks.outgoing()
    if message and (force or differs) and enqueue({ message }) then commit() end
    -- The player identity announcement (Players.lua): only while sharing is on, withdrawn once when it is switched off.
    local announcement, done, changed = addon.players.outgoing()
    if announcement and (force or changed) and enqueue({ announcement }) then done() end
end

local function publishRoles()
    if not database or not roleChannel then return end
    publishLink(true)
    local own = roleRecords[player]
    if own and own.author == player then enqueue({ selfRoleMessage(own) }) end
    enqueue({ "R:" .. (own and own.mask or ForeverGuildOwnRoles or 0) })
    for target, record in pairs(roleRecords) do
        if record.author == player and canEditMember(target) then
            enqueue({ ("A:%.0f:%d:%d:%s"):format(record.revision, record.mask, record.spec, target) })
        end
    end
end

local function publish()
    if not database or not registered then return end
    publishRoles()
    local payload = writeProfile()
    if payload == "" then payload = "-" end
    local count = math.ceil(#payload / 210)
    if count > 60 then
        diagnose("WARN", "publish", "Profile exceeds transfer size")
        return
    end
    sequence = sequence + 1
    local messages = {}
    for index = 1, count do
        messages[index] = ("D:%d:%d:%d:%s"):format(sequence, index, count, payload:sub((index - 1) * 210 + 1, index * 210))
    end
    enqueue(messages)
    diagnose("INFO", "publish", ("%d chunks, %d bytes queued"):format(count, #payload))
    lastPublish = GetTime()
    logEvent(L["Sent own profession data"])
end

local function schedulePublish(delay)
    if response or not database then return end
    response = true
    after(delay, function()
        response = false
        if GetTime() - lastPublish >= 3 then publish() end
    end)
end

local function updateGuild()
    local key = guildIdentity()
    if key == guildKey then return end
    guildKey, database, pending, queue = key, nil, {}, {}
    guildBankOpen, bankScan = false, nil
    lastBankRequest, lastBankReply = -60, -60
    if guildBank then guildBank.reset() end
    memberRoles, roleRecords, rosterSelected = nil, nil, nil
    lastRequest, lastPublish, lastGuildQuery = -60, -60, -300
    if key then
        ForeverGuildDB[key] = ForeverGuildDB[key] or {}
        database = ForeverGuildDB[key]
        ForeverGuildRoles[key] = ForeverGuildRoles[key] or {}
        memberRoles = ForeverGuildRoles[key]
        ForeverGuildRoleRecords[key] = ForeverGuildRoleRecords[key] or {}
        roleRecords = ForeverGuildRoleRecords[key]
        normalizeProfiles()
    end
    diagnose("INFO", "guild", key and "Guild profile loaded" or "No active guild")
    selected, roster = nil, {}
    if orderDialog then orderDialog.delivery = nil; orderDialog:Hide() end
    if orderMenu then orderMenu:Hide() end
    if updateOrderNotice then updateOrderNotice() end
    refresh()
end

local function requestSync(periodic)
    -- Login and the manual guild sync also ask for missing and newer events (own 20 s guard).
    if periodic ~= true and addon.eventsUI and guildKey then addon.eventsUI.requestSync(addon.eventContext(), false) end
    if not database or not registered or GetTime() - lastRequest < 20 then return end
    lastRequest = GetTime()
    lastGuildQuery = lastRequest
    enqueue({ "Q" })
    logEvent(L["Requested guild sync"])
    publish()
    return true
end

local professionIDs = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 755 }
local function updateSkills()
    if addon.recipeFinder then addon.recipeFinder.invalidate() end
    if not GetProfessions or not GetProfessionInfo then
        if not trade or not trade.GetProfessionInfoBySkillLineID then return end
        for _, id in ipairs(professionIDs) do
            local info = trade.GetProfessionInfoBySkillLineID(id)
            if info and info.skillLevel and info.skillLevel > 0 then
                local entry = ForeverGuildCharacter[id] or { recipes = {} }
                entry.skill, entry.maximum = info.skillLevel, info.maxSkillLevel or info.skillLevel
                ForeverGuildCharacter[id] = entry
            end
        end
        return
    end
    local known = {}
    for _, index in pairs({ GetProfessions() }) do
        local _, _, skill, maximum, _, _, id = GetProfessionInfo(index)
        if id and skill and maximum then
            local entry = ForeverGuildCharacter[id] or { recipes = {} }
            entry.skill, entry.maximum = skill, maximum
            known[id] = entry
        end
    end
    if next(known) then ForeverGuildCharacter = known end
end

local function scanProfession(expectedID)
    if not trade or not trade.GetBaseProfessionInfo or not trade.GetRecipeInfo then return end
    local getIDs = trade.GetAllRecipeIDs or trade.GetFilteredRecipeIDs
    if not getIDs then return end
    if trade.IsTradeSkillReady and not trade.IsTradeSkillReady() then return end
    if (trade.IsTradeSkillLinked and trade.IsTradeSkillLinked())
        or (trade.IsTradeSkillGuild and trade.IsTradeSkillGuild())
        or (trade.IsNPCCrafting and trade.IsNPCCrafting()) then return end
    local info = trade.GetBaseProfessionInfo()
    if not info or not info.professionID or not info.skillLevel or info.skillLevel < 1 then return end
    if expectedID and info.professionID ~= expectedID then return end
    local ids = getIDs()
    if not ids or #ids == 0 then return end
    local learned = {}
    local previous = ForeverGuildCharacter[info.professionID]
    if not trade.GetAllRecipeIDs and previous then
        for id in pairs(previous.recipes or {}) do learned[id] = true end
    end
    local totalLearned = 0
    for _, id in ipairs(ids) do
        local recipe = trade.GetRecipeInfo(id)
        if not recipe then return end
        learned[id] = recipe.learned and true or nil
        if not addon.recipeCatalog[id] and not ForeverGuildDiscoveredRecipes[id] then
            local ok, schematic
            if trade.GetRecipeSchematic then ok, schematic = pcall(trade.GetRecipeSchematic, id, false) end
            ForeverGuildDiscoveredRecipes[id] = { profession = info.professionID,
                output = ok and schematic and schematic.outputItemID or nil,
                name = recipe.name, locale = GetLocale() }
        end
    end
    for _ in pairs(learned) do totalLearned = totalLearned + 1 end
    ForeverGuildCharacter[info.professionID] = {
        skill = info.skillLevel,
        maximum = info.maxSkillLevel or info.skillLevel,
        scanned = true,
        recipes = learned,
    }
    diagnose("INFO", "scan", ("Profession %d, %d learned recipes"):format(info.professionID, totalLearned))
    if addon.recipeFinder then addon.recipeFinder.invalidate() end
    return true
end

local function scheduleScan()
    if scanPending or backgroundScan then return end
    scanPending = true
    after(0.4, function()
        scanPending = false
        if backgroundScan then return end
        local previous = writeProfile()
        updateSkills()
        scanProfession()
        if writeProfile() ~= previous then
            refresh()
            schedulePublish(math.max(1, 4 - (GetTime() - lastPublish)))
        end
    end)
end

local craftingProfessions = { 129, 164, 165, 171, 185, 186, 197, 202, 333, 755 }

local function professionWindow()
    return _G.ProfessionsFrame or _G.TradeSkillFrame or _G.CraftFrame
end

local function silenceProfessionWindow()
    local visible = professionWindow()
    if not backgroundScan or not visible or not visible:IsShown() or backgroundScan.window then return end
    backgroundScan.window, backgroundScan.alpha = visible, visible:GetAlpha()
    visible:SetAlpha(0)
end

local function finishBackgroundScan()
    local job = backgroundScan
    backgroundScan = nil
    if writeProfile() ~= job.before then
        refresh()
        schedulePublish(math.max(1, 4 - (GetTime() - lastPublish)))
    end
    if job.scanned > 0 then
        logEvent((L["Professions scanned in background · "]) .. job.scanned)
    end
end

local function scanNextProfession()
    local job = backgroundScan
    local visible = professionWindow()
    if not database or guildKey ~= job.guild or (InCombatLockdown and InCombatLockdown())
        or (visible and visible:IsShown()) or #job.ids == 0 then
        finishBackgroundScan()
        return
    end
    local professionID = table.remove(job.ids, 1)
    local ok, opened = pcall(trade.OpenTradeSkill, professionID)
    if not ok or not opened then
        diagnose("WARN", "scan", ("OpenTradeSkill %d: %s"):format(professionID, tostring(opened)))
        after(.2, scanNextProfession)
        return
    end
    silenceProfessionWindow()
    local attempts = 0
    local function collect()
        attempts = attempts + 1
        silenceProfessionWindow()
        local captured = scanProfession(professionID)
        if not captured and attempts < 8 then
            after(.2, collect)
            return
        end
        if captured then job.scanned = job.scanned + 1
        else diagnose("WARN", "scan", ("Profession %d: recipe data not ready"):format(professionID)) end
        local windowOpened = job.window
        local info = trade.GetBaseProfessionInfo()
        if captured or not info or info.professionID == professionID or not info.professionID or info.professionID == 0 then
            pcall(trade.CloseTradeSkill)
        end
        if windowOpened then windowOpened:SetAlpha(job.alpha) end
        job.window, job.alpha = nil, nil
        after(.2, scanNextProfession)
    end
    after(.2, collect)
end

local function scanInBackground()
    if ForeverGuildBackgroundScan ~= true or backgroundScan or not database or not trade or not trade.OpenTradeSkill
        or not trade.CloseTradeSkill or not trade.GetBaseProfessionInfo
        or (InCombatLockdown and InCombatLockdown()) then return end
    local visible = professionWindow()
    if visible and visible:IsShown() then return end
    local before = writeProfile()
    updateSkills()
    local ids = {}
    for _, id in ipairs(craftingProfessions) do
        if ForeverGuildCharacter[id] then ids[#ids + 1] = id end
    end
    backgroundScan = { guild = guildKey, ids = ids, before = before, scanned = 0 }
    scanNextProfession()
    return true
end

local scanGeneration = 0
local function queueBackgroundScan(delay)
    scanGeneration = scanGeneration + 1
    local generation = scanGeneration
    after(delay, function()
        if generation == scanGeneration then scanInBackground() end
    end)
end

local function periodicSync()
    if preference("periodicSync") and database and GetTime() - lastGuildQuery >= 240 then requestSync(true) end
    after(300 + math.random(0, 60), periodicSync)
end

local function receive(message, sender)
    sender = fullName(sender)
    if not database or sender == player then return end
    if message == "Q" then
        lastGuildQuery = GetTime()
        schedulePublish(3 + math.random() * 9)
        return
    end
    local transfer, index, total, data = message:match("^D:(%d+):(%d+):(%d+):([%d:;,%-]+)$")
    if not transfer then diagnose("WARN", "receive", "Invalid message format"); return end
    index, total = tonumber(index), tonumber(total)
    if total < 1 or total > 60 or index < 1 or index > total or #data > 210 then
        diagnose("WARN", "receive", "Invalid transfer bounds")
        return
    end
    local now = GetTime()
    local batch = pending[sender]
    if not batch or now - batch.started > 40 or batch.transfer ~= transfer then
        batch = { transfer = transfer, started = now, total = total, parts = {}, received = 0 }
        pending[sender] = batch
        after(41, function()
            if pending[sender] == batch then
                pending[sender] = nil
                diagnose("WARN", "receive", ("Incomplete transfer: %d/%d chunks"):format(batch.received, batch.total))
            end
        end)
    end
    if total ~= batch.total or batch.parts[index] then return end
    batch.parts[index] = data
    batch.received = batch.received + 1
    if batch.received == total then
        pending[sender] = nil
        local profile = readProfile(table.concat(batch.parts))
        if profile then
            database[sender] = { professions = profile, updated = time() }
            if addon.recipeFinder then addon.recipeFinder.invalidate() end
            logEvent((L["Received profession data · "]) .. sender:match("^[^-]+"))
            queueRefresh()
        else
            diagnose("WARN", "receive", "Invalid profession profile")
        end
    end
end

local professionNames = {
    [129] = {"Erste Hilfe", "First Aid"}, [164] = {"Schmiedekunst", "Blacksmithing"},
    [165] = {"Lederverarbeitung", "Leatherworking"}, [171] = {"Alchemie", "Alchemy"},
    [182] = {"Kräuterkunde", "Herbalism"}, [185] = {"Kochkunst", "Cooking"},
    [186] = {"Bergbau", "Mining"}, [197] = {"Schneiderei", "Tailoring"},
    [202] = {"Ingenieurskunst", "Engineering"}, [333] = {"Verzauberkunst", "Enchanting"},
    [356] = {"Angeln", "Fishing"}, [393] = {"Kürschnerei", "Skinning"},
    [755] = {"Juwelenschleifen", "Jewelcrafting"},
}

local function professionName(id)
    local info = trade and trade.GetProfessionInfoBySkillLineID and trade.GetProfessionInfoBySkillLineID(id)
    if info and info.professionName and info.professionName ~= "" then return info.professionName end
    return professionNames[id] and professionNames[id][de and 1 or 2] or tostring(id)
end

local recipeNames = {}
local function recipeName(id)
    if recipeNames[id] then return recipeNames[id] end
    local record = addon.recipeCatalog[id]
    local locale = GetLocale()
    if record and record.name and (locale == "deDE" or locale == "enUS" or locale == "enGB") then
        return record.name
    end
    local found = ForeverGuildDiscoveredRecipes and ForeverGuildDiscoveredRecipes[id]
    if found and found.locale == locale and found.name and found.name ~= "" then return found.name end
    local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
    if not name or name == "" then
        local info = trade and trade.GetRecipeInfo and trade.GetRecipeInfo(id)
        name = info and info.name
    end
    if name and name ~= "" then
        recipeNames[id] = name
        return name
    end
    return record and record.name or ("#" .. id)
end

local function updateRoster()
    if not database or not GetNumGuildMembers or not GetGuildRosterInfo then return end
    local current, rows = {}, {}
    for index = 1, GetNumGuildMembers() do
        local name, rank, rankIndex, level, class, zone, note, _, online, _, classFile, _, _, _, _, _, guid = GetGuildRosterInfo(index)
        if type(name) == "string" then
            local key = fullName(name)
            rows[#rows + 1] = { name = name, guid = guid, key = key, rankIndex = rankIndex, online = online }
            local displayName = name:match("^[^-]+")
            local previous = current[key]
            if not previous or #displayName > #previous.displayName then
                local offline
                if not online and GetGuildRosterLastOnline then
                    local years, months, days, hours = GetGuildRosterLastOnline(index)
                    if years then
                        offline = ("%dy %dm %dd %dh"):format(years, months or 0, days or 0, hours or 0)
                    end
                end
                current[key] = { class = classFile, className = class, displayName = displayName, online = online,
                    rank = rank, rankIndex = rankIndex, level = level, zone = zone, offline = offline, target = name,
                    note = type(note) == "string" and note or nil }
            end
        end
    end
    if next(current) then
        roster = current
        normalizeRoleRecords()
    end
    addon.refreshIdentity(rows)
end

-- Blizzard identities (Identity.lua): rebuilt at most every 5 seconds from the club member
-- list and the roster; afterwards the repeatable migration of the event data runs.
function addon.refreshIdentity(rows, force)
    local ident = addon.identity
    local function serverNow() return GetServerTime and GetServerTime() or time() end
    ident.selfKey, ident.currentGuild, ident.now = player, guildKey, serverNow
    if not force and GetTime() - (addon.identityRefreshedAt or -60) < 5 then return end
    addon.identityRefreshedAt = GetTime()
    local ok, err = pcall(ident.refresh, rows, fullName)
    if not ok then diagnose("ERROR", "identity", err); return end
    if addon.twinks then
        addon.twinks.register(player and player:match("^[^-]+"))
        addon.twinks.prune()
        addon.players.prune()
    end
    if guildKey and ident.ready() and ident.migrationDue(guildKey) and ForeverGuildEvents and ForeverGuildEvents[guildKey]
        and GetTime() - (addon.identityMigratedAt or -120) >= 60 then
        addon.identityMigratedAt = GetTime()
        local done, result = pcall(ident.migrateEvents, ForeverGuildEvents[guildKey], serverNow(), guildKey)
        if done then
            diagnose("INFO", "identity", ("Event migration: %d members resolved, %d pending"):format(result.members + result.owners, result.pending))
        else
            diagnose("ERROR", "identity", result)
        end
    end
end

local function officer(member)
    if not member then return false end
    -- The guild master can define which ranks count as officers (shared via P:O);
    -- without that, the rank name decides as before.
    local limit = guildKey and addon.boardRights and addon.boardRights.officerRank(guildKey)
    if limit then return member.rankIndex ~= nil and member.rankIndex <= limit end
    local rank = utf8Lower(member.rank or "")
    return member.rankIndex == 0 or rank == "offizier" or rank == "officer"
end

canEditMember = function(target)
    return target ~= nil and roleRecords ~= nil and roleChannel and
        (target == player or (roster[target] ~= nil and officer(roster[player]))) or false
end

addon.memberVersions = {}
function addon.isOlderVersion(version)
    if not version then return false end
    local a = { version:match("^(%d+)%.(%d+)%.(%d+)$") }
    local b = { addonVersion:match("^(%d+)%.(%d+)%.(%d+)$") }
    if #a < 3 or #b < 3 then return false end
    for i = 1, 3 do
        if tonumber(a[i]) ~= tonumber(b[i]) then return tonumber(a[i]) < tonumber(b[i]) end
    end
    return false
end

function addon.boardCan(rule, key)
    key = key or player
    local member = roster[key]
    return addon.boardRights.has(guildKey, member, key, rule, officer(member), member and member.rankIndex == 0)
end

function addon.boardMayModerate(kind, key)
    local permission = ({ O = "modOrder", G = "modGroup", A = "modNews" })[kind]
    return permission and addon.boardCan(permission, key)
end

local function roleNow()
    return (GetServerTime and GetServerTime() or time()) * 1000
end

local function ownSpec(target)
    local record = roleRecords and roleRecords[target]
    return record and record.spec or 0
end

local function memberMask(target)
    local record = roleRecords and roleRecords[target]
    if record then return record.mask end
    if target == player then return ForeverGuildOwnRoles or 0 end
    return memberRoles and memberRoles[target] or 0
end

local function editMember(target, mask, spec)
    updateRoster()
    if not canEditMember(target) then return end
    local previous = roleRecords[target]
    local revision = math.max(roleNow(), previous and previous.revision + 1 or 0)
    roleRecords[target] = { revision = revision, mask = mask, spec = spec, author = player }
    if target == player then ForeverGuildOwnRoles = mask end
    if target == player then enqueue({ selfRoleMessage(roleRecords[target]) }) end
    enqueue({ ("A:%.0f:%d:%d:%s"):format(revision, mask, spec, target) })
    if target == player then enqueue({ "R:" .. mask }) end
end

receiveRole = function(message, sender)
    local author = roleMemberKey(sender)
    if author == player then return end
    local revision, mask, spec = message:match("^S:(%d+):([0-7]):([0-3])$")
    local target = author
    if not revision then
        local rawTarget
        revision, mask, spec, rawTarget = message:match("^A:(%d+):([0-7]):([0-3]):([^:]+)$")
        if not revision then
            local legacy = tonumber(message:match("^R:([0-7])$"))
            if legacy and not roleRecords[author] then memberRoles[author] = legacy end
            return
        end
        target = roleMemberKey(rawTarget)
        if author ~= target then
            updateRoster()
            author, target = roleMemberKey(sender), roleMemberKey(rawTarget)
            if author ~= target and (not officer(roster[author]) or (target ~= player and not roster[target])) then
                if C_GuildInfo and C_GuildInfo.GuildRoster and not roster[author] then C_GuildInfo.GuildRoster() end
                diagnose("WARN", "roles", "Rejected unverified roster edit")
                return
            end
        end
    end
    revision = tonumber(revision)
    if revision > roleNow() + 60000 then return end
    local previous = roleRecords[target]
    if previous and (revision < previous.revision or
        (revision == previous.revision and author <= previous.author)) then return end
    roleRecords[target] = { revision = revision, mask = tonumber(mask), spec = tonumber(spec), author = author }
    if target == player then ForeverGuildOwnRoles = tonumber(mask) end
end

logEvent = function(message)
    diagnose("INFO", "activity", message)
    if not guildKey then return end
    local history = ForeverGuildLog[guildKey] or {}
    ForeverGuildLog[guildKey] = history
    table.insert(history, 1, { at = time(), message = message })
    if #history > 150 then table.remove(history) end
    if activeTab == "log" then queueRefresh() end
end

local function panel(parent, alpha, name, fillOpacity)
    local box = CreateFrame("Frame", name, parent, "BackdropTemplate")
    local base = box:CreateTexture(nil, "BACKGROUND", nil, -8)
    base:SetPoint("TOPLEFT", 2, -2)
    base:SetPoint("BOTTOMRIGHT", -2, 2)
    if fillOpacity then base:SetColorTexture(.055, .037, .025, fillOpacity)
    else base:SetColorTexture(.105, .078, .055, 1) end
    box:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    box:SetBackdropColor(.34, .25, .17, alpha or .32)
    box:SetBackdropBorderColor(.50, .34, .17)
    return box
end

local function contrastPanel(parent)
    return panel(parent, .18, nil, .83)
end

local function pageBackdrop(page, asset, aspect, opacity)
    local art = page:CreateTexture(nil, "BACKGROUND", nil, -4)
    art:SetPoint("TOPLEFT", 4, -4)
    art:SetPoint("BOTTOMRIGHT", -4, 4)
    art:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\" .. asset)
    art:SetAlpha(opacity)
    local function crop(_, width, height)
        if width <= 8 or height <= 8 then return end
        local scale = (width - 8) / ((height - 8) * aspect)
        if scale >= 1 then
            art:SetTexCoord(0, 1, 1 - 1 / scale, 1)
        else
            local margin = (1 - scale) / 2
            art:SetTexCoord(margin, 1 - margin, 0, 1)
        end
    end
    page:HookScript("OnSizeChanged", crop)
    crop(page, page:GetSize())
end

local skillColors = {
    [129] = {.42, .72, .26}, [164] = {.67, .53, .37}, [165] = {.72, .46, .26},
    [171] = {.48, .73, .29}, [182] = {.48, .64, .30}, [185] = {.55, .68, .73},
    [186] = {.58, .60, .65}, [197] = {.48, .39, .92}, [202] = {.78, .56, .30},
    [333] = {.88, .46, .25}, [356] = {.36, .59, .88}, [393] = {.69, .48, .34},
    [755] = {.50, .72, .77},
}
local defaultSkillColor = {.73, .51, .24}

local function createSkillScale(parent, width)
    local track = CreateFrame("Frame", nil, parent)
    track:SetSize(width, 13)
    track:SetPoint("RIGHT", -19, 0)
    local base = track:CreateTexture(nil, "BACKGROUND")
    base:SetAllPoints()
    base:SetAtlas("UI-HUD-ExperienceBar-Background")
    local rim = track:CreateTexture(nil, "OVERLAY")
    rim:SetAllPoints()
    rim:SetAtlas("UI-HUD-ExperienceBar-Frame")
    local fillWidth = width - 4
    track.fill = track:CreateTexture(nil, "ARTWORK")
    track.fill:SetPoint("LEFT", 2, 0)
    track.fill:SetHeight(8)
    track.fill:SetColorTexture(1, 1, 1, 1)
    for index = 1, 9 do
        local tick = track:CreateTexture(nil, "ARTWORK", nil, 1)
        tick:SetPoint("CENTER", track, "LEFT", 2 + index * fillWidth / 10, 0)
        tick:SetSize(1, 8)
        tick:SetColorTexture(.10, .065, .04, .75)
    end
    track.labels = {}
    for index = 1, 3 do
        local label = track:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOP", track, "BOTTOMLEFT", 2 + index * fillWidth / 3 - (index == 3 and 8 or 0), -2)
        label:SetTextColor(.83, .74, .59)
        track.labels[index] = label
    end
    track.marker = track:CreateTexture(nil, "OVERLAY", nil, 2)
    track.marker:SetSize(1, 19)
    track.marker:SetColorTexture(1, .79, .32, 1)
    local diamond = track:CreateTexture(nil, "OVERLAY", nil, 2)
    diamond:SetSize(5, 5)
    diamond:SetPoint("TOP", track.marker)
    diamond:SetColorTexture(1, .79, .32, 1)
    diamond:SetRotation(math.pi / 4)
    track.value = track:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    track.value:SetPoint("BOTTOM", diamond, "TOP", 0, 1)
    track.width = fillWidth
    return track
end

local function setSkillScale(track, skill, professionID)
    local progress = math.min(1, math.max(0, skill / 300))
    local fillWidth = track.width * progress
    local color = skillColors[professionID] or defaultSkillColor
    track.fill:SetShown(fillWidth > 0)
    if fillWidth > 0 then
        track.fill:SetWidth(fillWidth)
        track.fill:SetGradient("VERTICAL", CreateColor(color[1] * .38, color[2] * .38, color[3] * .38, 1),
            CreateColor(color[1], color[2], color[3], 1))
    end
    for index, label in ipairs(track.labels) do label:SetText(index * 100) end
    local position = 2 + fillWidth
    track.marker:ClearAllPoints()
    track.marker:SetPoint("CENTER", track, "LEFT", position, 1)
    track.value:SetText(skill)
end

local function list(parent, left, top, right, bottom, width, rowHeight, tooltip)
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", left, top)
    scroll:SetPoint("BOTTOMRIGHT", right, bottom)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(width, 1)
    scroll:SetScrollChild(content)
    scroll:HookScript("OnSizeChanged", function(_, newWidth)
        if newWidth > 0 then content:SetWidth(newWidth) end
    end)
    if scroll:GetWidth() > 0 then content:SetWidth(scroll:GetWidth()) end
    local rows = {}
    return function(entries)
        local height = 0
        for index, entry in ipairs(entries) do
            local row = rows[index]
            if not row then
                row = CreateFrame("Button", nil, content)
                row:SetSize(width, rowHeight)
                row:SetPoint("TOPLEFT", 0, -(index - 1) * rowHeight)
                row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
                row.tint = row:CreateTexture(nil, "BACKGROUND")
                row.tint:SetAllPoints()
                row.icon = row:CreateTexture(nil, "ARTWORK")
                row.icon:SetSize(rowHeight - 4, rowHeight - 4)
                row.icon:SetPoint("LEFT", 3, 0)
                row.check = row:CreateTexture(nil, "OVERLAY")
                row.check:SetSize(17, 17)
                row.check:SetPoint("RIGHT", -5, 0)
                row.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
                row.check:SetVertexColor(.32, 1, .38)
                row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.label:SetPoint("RIGHT", -4, 0)
                row.label:SetJustifyH("LEFT")
                row.label:SetWordWrap(false)
                row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
                row:SetScript("OnClick", function(self, mouseButton)
                    if mouseButton == "RightButton" then
                        if self.entry.menu then self.entry.menu(self)
                        elseif self.entry.recipe and self.entry.crafter then showOrderMenu(self) end
                    else
                        if orderMenu then orderMenu:Hide() end
                        if self.entry.action then self.entry.action() end
                    end
                end)
                if tooltip then
                    row:SetScript("OnEnter", tooltip)
                    row:SetScript("OnLeave", function()
                        GameTooltip:Hide()
                    end)
                else
                    -- Rows may bring their own tooltip (e.g. the guild roster: full texts).
                    row:SetScript("OnEnter", function(self) if self.entry and self.entry.tooltip then self.entry.tooltip(self) end end)
                    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
                end
                rows[index] = row
            end
            local isCard = entry.maximum ~= nil
            local isCategory = entry.category == true
            local size = isCard and 67 or (isCategory and 23 or rowHeight)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -height)
            row:SetPoint("TOPRIGHT", 0, -height)
            row:SetHeight(size)
            height = height + size + (isCard and 4 or (isCategory and 2 or 0))
            row.icon:SetSize(isCard and 35 or rowHeight - 4, isCard and 35 or rowHeight - 4)
            row.icon:ClearAllPoints()
            row.icon:SetPoint("LEFT", isCard and 13 or (entry.recipe and 18 or 5), 0)
            row.entry = entry
            if entry.columns then
                row.columns = row.columns or {}
                for index, entryColumn in ipairs(entry.columns) do
                    local column = row.columns[index]
                    if not column then
                        column = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                        column:SetJustifyH("LEFT")
                        column:SetWordWrap(false)
                        row.columns[index] = column
                    end
                    column:ClearAllPoints()
                    column:SetPoint("LEFT", entryColumn[1], 0)
                    column:SetWidth(entryColumn[2])
                    column:SetText(entryColumn[3])
                    column:Show()
                end
            elseif row.columns then
                for _, column in ipairs(row.columns) do column:Hide() end
            end
            if isCard and not row.card then
                row.card = contrastPanel(row)
                row.card:SetAllPoints()
                row.card:SetFrameLevel(row:GetFrameLevel() - 1)
                row.bar = createSkillScale(row, math.floor(width * .59))
            end
            if row.card then
                row.card:SetShown(isCard)
                row.bar:SetShown(isCard)
            end
            if isCard then
                setSkillScale(row.bar, entry.skill, entry.professionID)
            end
            if isCategory and not row.categoryBar then
                row.categoryBar = panel(row)
                row.categoryBar:SetPoint("TOPLEFT", 2, -1)
                row.categoryBar:SetPoint("BOTTOMRIGHT", -3, 1)
                row.categoryBar:SetFrameLevel(row:GetFrameLevel() - 1)
                row.categoryBar:SetBackdropBorderColor(.58, .40, .22, 1)
                local face = row.categoryBar:CreateTexture(nil, "ARTWORK")
                face:SetPoint("TOPLEFT", 3, -3)
                face:SetPoint("BOTTOMRIGHT", -3, 3)
                face:SetColorTexture(.19, .10, .045, .9)
                row.categoryMinus = row:CreateTexture(nil, "OVERLAY")
                row.categoryMinus:SetSize(11, 2)
                row.categoryMinus:SetPoint("RIGHT", -12, 0)
                row.categoryMinus:SetColorTexture(1, .79, .19)
                row.categoryPlus = row:CreateTexture(nil, "OVERLAY")
                row.categoryPlus:SetSize(2, 11)
                row.categoryPlus:SetPoint("CENTER", row.categoryMinus, "CENTER")
                row.categoryPlus:SetColorTexture(1, .79, .19)
            end
            if row.categoryBar then
                row.categoryBar:SetShown(isCategory)
                row.categoryMinus:SetShown(isCategory and entry.action ~= nil)
                row.categoryPlus:SetShown(isCategory and entry.collapsed == true)
            end
            local canOrder = orderBook and entry.recipe ~= nil and entry.crafter ~= nil
            if canOrder and not row.orderButton then
                local control = CreateFrame("Button", nil, row)
                control:SetSize(105, 20)
                control:SetPoint("RIGHT", -7, 0)
                local hover = control:CreateTexture(nil, "HIGHLIGHT")
                hover:SetAllPoints()
                hover:SetColorTexture(.82, .53, .20, .20)
                local icon = control:CreateTexture(nil, "ARTWORK")
                icon:SetSize(17, 17)
                icon:SetPoint("LEFT", 6, 0)
                icon:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\TabOrders")
                local caption = control:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                caption:SetPoint("LEFT", icon, "RIGHT", 5, 0)
                caption:SetTextColor(.95, .77, .44)
                caption:SetText(L["Place order"])
                control:SetScript("OnClick", function()
                    if orderMenu then orderMenu:Hide() end
                    GameTooltip:Hide()
                    local order = row.entry
                    showOrderDialog(order.recipe, order.crafter, order.professionID)
                end)
                row.orderButton = control
            end
            if row.orderButton then row.orderButton:SetShown(canOrder and true or false) end
            row.label:SetFontObject(isCategory and GameFontNormal or GameFontHighlightSmall)
            row.label:ClearAllPoints()
            row.label:SetPoint("LEFT", entry.icon and row.icon or row, entry.icon and "RIGHT" or "LEFT", entry.icon and 9 or (entry.labelOffset or 7), 0)
            if entry.columns then
                row.label:SetWidth(entry.labelWidth)
            else
                row.label:SetPoint("RIGHT", isCard and -math.floor(width * .64) or (canOrder and -120 or ((entry.synced or isCategory) and -27 or -8)), 0)
            end
            row.check:ClearAllPoints()
            if entry.checkOffset then
                row.check:SetPoint("CENTER", row, "LEFT", entry.checkOffset, 0)
            else
                row.check:SetPoint("RIGHT", -5, 0)
            end
            row.check:SetShown(entry.synced == true)
            row.label:SetText(entry.text)
            local color = entry.color
            if color then row.label:SetTextColor(color.r, color.g, color.b) else row.label:SetTextColor(1, .89, .72) end
            row.icon:SetTexture(entry.icon)
            row.tint:SetColorTexture(entry.selected and .48 or .30, .22, .10,
                (isCard or isCategory) and 0 or (entry.selected and .65 or (index % 2 == 0 and .16 or .05)))
            if entry.boardCard and not row.boardCard then
                local card = panel(row, .25, nil, .96)
                card:SetFrameLevel(row:GetFrameLevel())
                card:SetPoint("TOPLEFT", 3, -2)
                card:SetPoint("BOTTOMRIGHT", -4, 2)
                row.boardCard = card
                row.boardSubtitle = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.boardSubtitle:SetPoint("TOPLEFT", 46, -30)
                row.boardSubtitle:SetPoint("RIGHT", -33, 0)
                row.boardSubtitle:SetJustifyH("LEFT")
                row.boardSubtitle:SetWordWrap(false)
                row.boardArt = card:CreateTexture(nil, "ARTWORK", nil, -4)
                row.boardArt:SetPoint("TOPRIGHT", -3, -3)
                row.boardArt:SetWidth(208)
                row.boardArt:SetPoint("BOTTOMRIGHT", -3, 3)
                row.boardArt:SetAlpha(.78)
                row.boardShade = card:CreateTexture(nil, "ARTWORK", nil, -3)
                row.boardShade:SetAllPoints(row.boardArt)
                row.boardShade:SetColorTexture(1, 1, 1, 1)
                row.boardShade:SetGradient("HORIZONTAL", CreateColor(.055,.037,.025,1), CreateColor(.055,.037,.025,.10))
                -- Keep the row text in front of the card artwork.
                card:SetFrameLevel(math.max(0, row:GetFrameLevel() - 1))
                row.boardPin = row:CreateTexture(nil, "OVERLAY")
                row.boardPin:SetSize(13, 13)
                row.boardPin:SetPoint("TOPRIGHT", -11, -7)
                row.boardPin:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\BoardPin")
            end
            if row.boardCard then
                row.boardCard:SetShown(entry.boardCard == true)
                row.boardSubtitle:SetShown(entry.boardCard == true)
                row.boardPin:SetShown(entry.boardCard == true)
                row.boardArt:SetShown(entry.boardCard == true and entry.banner ~= nil)
                row.boardShade:SetShown(entry.boardCard == true and entry.banner ~= nil)
                if entry.banner then
                    row.boardArt:SetTexture(entry.banner)
                    addon.fitDungeonArtwork(row.boardArt, 208, size - 10)
                end
            end
            row:GetHighlightTexture():SetAlpha(entry.boardCard and .14 or 1)
            if entry.boardCard then
                local frame = row.boardCard
                if entry.selected then frame:SetBackdropBorderColor(.82, .59, .28, 1)
                else frame:SetBackdropBorderColor(.44, .31, .21, .9) end
                row.label:ClearAllPoints()
                row.label:SetPoint("TOPLEFT", 46, -12)
                row.label:SetPoint("RIGHT", -32, 0)
                row.icon:ClearAllPoints()
                row.icon:SetPoint("LEFT", 11, 0)
                row.icon:SetSize(26, 26)
                row.boardSubtitle:SetText(entry.subtitle or "")
                local tone = entry.statusColor or { r = .76, g = .67, b = .55 }
                row.boardSubtitle:SetTextColor(tone.r, tone.g, tone.b)
                row.tint:SetColorTexture(0, 0, 0, 0)
            end
            row:Show()
        end
        for index = #entries + 1, #rows do rows[index]:Hide() end
        content:SetHeight(math.max(1, height))
        local range = math.max(0, content:GetHeight() - scroll:GetHeight())
        if scroll:GetVerticalScroll() > range then scroll:SetVerticalScroll(range) end
    end, scroll
end

local function recipeDetails(id)
    local recipe = trade and trade.GetRecipeLink and trade.GetRecipeLink(id)
    if recipe == "" then recipe = nil end
    local schematic = trade and trade.GetRecipeSchematic and trade.GetRecipeSchematic(id, false)
    local outputID = schematic and schematic.outputItemID
    local catalog = addon.recipeCatalog[id] or (ForeverGuildDiscoveredRecipes and ForeverGuildDiscoveredRecipes[id])
    local known = addon.recipeOutputs and addon.recipeOutputs[id]
    if not known and catalog then known = catalog.output end
    if not outputID or outputID < 1 then
        outputID = type(known) == "table" and known[1] or (type(known) == "number" and known or nil)
    end
    if not outputID and trade and trade.GetRecipeItemLink then
        local output = trade.GetRecipeItemLink(id)
        if output then outputID = tonumber(output:match("|Hitem:(%d+)")) end
    end
    return recipe or ("spell:" .. id), outputID, type(known) == "table" and known[2] or nil
end

local function recipeTooltip(row)
    local id = row.entry.recipe
    if not id then return end
    local recipe = recipeDetails(id)
    local tooltip = GameTooltip
    tooltip:SetOwner(row, "ANCHOR_NONE")
    tooltip:SetHyperlink(recipe:match("|H(.-)|h") or recipe)

    local parentScale = UIParent:GetEffectiveScale()
    local rowScale = row:GetEffectiveScale() / parentScale
    local tooltipScale = tooltip:GetEffectiveScale() / parentScale
    local screenWidth, screenHeight = UIParent:GetSize()
    local width, height = tooltip:GetWidth() * tooltipScale, tooltip:GetHeight() * tooltipScale
    local margin = 8
    local x = row:GetLeft() * rowScale - width - margin
    if x < margin then x = row:GetRight() * rowScale + margin end
    x = math.max(margin, math.min(x, screenWidth - width - margin))
    local y = math.min(screenHeight - margin, math.max(height + margin, row:GetTop() * rowScale))
    tooltip:ClearAllPoints()
    tooltip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
end

local gold = { r = 1, g = .82, b = .24 }
local muted = { r = .65, g = .60, b = .53 }
local professionIcons = {
    [129] = 135966, [164] = 136241, [165] = 133611, [171] = 136240,
    [182] = 136246, [185] = 133971, [186] = 136248, [197] = 136249,
    [202] = 136243, [333] = 136244, [356] = 136245, [393] = 134366, [755] = 134071,
}

local enchantSlots = {
    Bracer = "Armschienen", Cloak = "Umhang", Chest = "Brust", Boots = "Stiefel",
    Gloves = "Handschuhe", Shield = "Schild", Weapon = "Waffe", ["2H Weapon"] = "Zweihandwaffe",
    Ring = "Ring", Helm = "Kopf", Shoulders = "Schultern", Belt = "Gürtel",
}

local itemDetails, pendingItems = {}, {}
local recipeLoad = { ids = {}, total = 0, remaining = 0, failed = 0 }

local function recipeItemDetails(itemID)
    if not itemID then return end
    local details = itemDetails[itemID]
    if not details and not pendingItems[itemID] then
        local getItemInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
        if getItemInfo then
            local name, _, quality, _, requiredLevel = getItemInfo(itemID)
            if quality ~= nil then
                details = { name = name, quality = quality, level = requiredLevel }
                itemDetails[itemID] = details
            else
                pendingItems[itemID] = true
                if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
            end
        end
    end
    if details then return ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[details.quality], details.level, details.quality end
end

local function preloadRecipeItems()
    local items, seen = {}, {}
    local function add(id)
        if type(id) == "number" and id > 0 and not seen[id] and not itemDetails[id] then
            seen[id] = true
            items[#items + 1] = id
        end
    end
    local function addRecipe(recipe)
        local record = addon.recipeCatalog[recipe]
        if record then
            add(record.output)
            for id in pairs(record.reagents or {}) do add(id) end
        end
        local output = addon.recipeOutputs[recipe]
        add(type(output) == "table" and output[1] or output)
    end
    -- Warm the visible order data before the rest of the catalog.
    for _, order in pairs(addon.board.records(guildKey)) do addRecipe(order.recipe) end
    for _, order in pairs(ForeverGuildOrders or {}) do
        if orderBook.belongsToGuild(order, guildKey) then addRecipe(order.recipe) end
    end
    for recipe, record in pairs(addon.recipeCatalog) do
        addRecipe(recipe)
        if not record.name and C_Spell and C_Spell.RequestLoadSpellData then
            pcall(C_Spell.RequestLoadSpellData, recipe)
        end
    end
    for _, record in pairs(ForeverGuildDiscoveredRecipes) do add(record.output) end

    recipeLoad.ids, recipeLoad.total, recipeLoad.remaining = seen, #items, #items
    recipeLoad.failed = 0
    local function finish(id, loaded)
        local state = recipeLoad.ids[id]
        if state == "missing" then
            if loaded then
                recipeLoad.failed = recipeLoad.failed - 1
                recipeLoad.ids[id] = nil
            end
        elseif state then
            recipeLoad.remaining = recipeLoad.remaining - 1
            recipeLoad.ids[id] = not loaded and "missing" or nil
            if not loaded then recipeLoad.failed = recipeLoad.failed + 1 end
        end
    end
    recipeLoad.finish = finish

    local index = 1
    local function batch()
        for i = index, math.min(index + 39, #items) do
            local id = items[i]
            recipeItemDetails(id)
            if itemDetails[id] then finish(id, true) end
        end
        local catalog = window and window.boardCatalog
        if catalog and catalog:IsShown() then catalog.updateProgress() end
        index = index + 40
        if index <= #items then after(.10, batch) end
    end
    batch()
    if #items > 0 then
        after(25, function()
            for id in pairs(recipeLoad.ids) do finish(id, itemDetails[id] ~= nil) end
            local catalog = window and window.boardCatalog
            if catalog and catalog:IsShown() then catalog.updateProgress() end
        end)
    end
end

local function recipePresentation(id, title, professionID)
    local _, outputID, enchantSlot = recipeDetails(id)
    local _, _, _, equipment, itemIcon, classID, subclassID
    if outputID and C_Item and C_Item.GetItemInfoInstant then
        _, _, _, equipment, itemIcon, classID, subclassID = C_Item.GetItemInfoInstant(outputID)
    end
    if not itemIcon and outputID and C_Item and C_Item.GetItemIconByID then
        itemIcon = C_Item.GetItemIconByID(outputID)
    end
    local info = trade and trade.GetRecipeInfo and trade.GetRecipeInfo(id)
    local category
    if enchantSlot then category = de and (enchantSlots[enchantSlot] or enchantSlot) or enchantSlot end
    if not category and professionID == 333 then
        local lower = utf8Lower(title)
        if lower:find("^runenverziert") or lower:find("^runed.+rod$") then
            category = L["Runed enchanting rods"]
        end
    end
    if not category and professionID == 333 then category = title:match("^(.-)%s+%-[%s]+") end
    if not category and equipment and equipment ~= "" then category = _G[equipment] end
    if not category and classID and subclassID and subclassID ~= 0 and C_Item.GetItemSubClassInfo then
        category = C_Item.GetItemSubClassInfo(classID, subclassID)
    end
    if not category and info and info.categoryID and trade.GetCategoryInfo then
        local group = trade.GetCategoryInfo(info.categoryID, true)
        if type(group) == "table" and group.name ~= "" and group.name ~= professionName(professionID) then category = group.name end
    end
    local icon = itemIcon or (info and info.icon)
    if not icon and not outputID and C_Spell and C_Spell.GetSpellTexture then icon = C_Spell.GetSpellTexture(id) end
    if not icon or icon == 134400 then icon = professionIcons[professionID] or 134400 end
    local color, requiredLevel, quality = recipeItemDetails(outputID)
    local requiredSkill = addon and addon.recipeSkills and addon.recipeSkills[id]
    return category or (L["Other recipes"]), icon, color, requiredSkill, requiredLevel, quality, outputID
end

local function selectSideTab(tab, active)
    if tab.SetChecked then tab:SetChecked(active) end
    if tab.SelectedTexture then tab.SelectedTexture:SetShown(active) end
end

local roles = {
    { bit = 1, label = "Tank", column = 0, row = 1 },
    { bit = 2, label = L["Healer"], column = 1, row = 0 },
    { bit = 4, label = L["DPS"], column = 1, row = 1 },
}

local function hasRole(mask, bit)
    return math.floor((mask or 0) / bit) % 2 == 1
end

local function roleText(mask)
    local labels = {}
    for _, role in ipairs(roles) do
        if hasRole(mask, role.bit) then labels[#labels + 1] = role.label end
    end
    return #labels > 0 and table.concat(labels, " / ") or "–"
end

local specs = {
    WARRIOR = {{"Waffen","Arms"},{"Furor","Fury"},{"Schutz","Protection"}},
    PALADIN = {{"Heilig","Holy"},{"Schutz","Protection"},{"Vergeltung","Retribution"}},
    HUNTER = {{"Tierherrschaft","Beast Mastery"},{"Treffsicherheit","Marksmanship"},{"Überleben","Survival"}},
    ROGUE = {{"Meucheln","Assassination"},{"Kampf","Combat"},{"Täuschung","Subtlety"}},
    PRIEST = {{"Disziplin","Discipline"},{"Heilig","Holy"},{"Schatten","Shadow"}},
    SHAMAN = {{"Elementar","Elemental"},{"Verstärkung","Enhancement"},{"Wiederherstellung","Restoration"}},
    MAGE = {{"Arkan","Arcane"},{"Feuer","Fire"},{"Frost","Frost"}},
    WARLOCK = {{"Gebrechen","Affliction"},{"Dämonologie","Demonology"},{"Zerstörung","Destruction"}},
    DRUID = {{"Gleichgewicht","Balance"},{"Wilder Kampf","Feral Combat"},{"Wiederherstellung","Restoration"}},
}

local talentIcons = {
    WARRIOR = {"Ability_Warrior_SavageBlow", "Ability_Warrior_InnerRage", "INV_Shield_06"},
    PALADIN = {"Spell_Holy_HolyBolt", "Spell_Holy_DevotionAura", "Spell_Holy_AuraOfLight"},
    HUNTER = {"Ability_Hunter_BeastTaming", "Ability_Marksmanship", "Ability_Hunter_SwiftStrike"},
    ROGUE = {"Ability_Rogue_Eviscerate", "Ability_BackStab", "Ability_Stealth"},
    PRIEST = {"Spell_Holy_WordFortitude", "Spell_Holy_HolyBolt", "Spell_Shadow_ShadowWordPain"},
    SHAMAN = {"Spell_Nature_Lightning", "Spell_Nature_LightningShield", "Spell_Nature_MagicImmunity"},
    MAGE = {"Spell_Holy_MagicalSentry", "Spell_Fire_FireBolt02", "Spell_Frost_FrostBolt02"},
    WARLOCK = {"Spell_Shadow_DeathCoil", "Spell_Shadow_Metamorphosis", "Spell_Shadow_RainOfFire"},
    DRUID = {"Spell_Nature_StarFall", "Ability_Racial_BearForm", "Spell_Nature_HealingTouch"},
}

local talentBackgrounds = {
    WARRIOR = {"WarriorArms", "WarriorFury", "WarriorProtection"},
    PALADIN = {"PaladinHoly", "PaladinProtection", "PaladinCombat"},
    HUNTER = {"HunterBeastMastery", "HunterMarksmanship", "HunterSurvival"},
    ROGUE = {"RogueAssassination", "RogueCombat", "RogueSubtlety"},
    PRIEST = {"PriestDiscipline", "PriestHoly", "PriestShadow"},
    SHAMAN = {"ShamanElementalCombat", "ShamanEnhancement", "ShamanRestoration"},
    MAGE = {"MageArcane", "MageFire", "MageFrost"},
    WARLOCK = {"WarlockCurses", "WarlockSummoning", "WarlockDestruction"},
    DRUID = {"DruidBalance", "DruidFeralCombat", "DruidRestoration"},
}

local function specializationArt(class, index, own)
    local icons = talentIcons[class]
    local backgrounds = talentBackgrounds[class]
    local icon = icons and ("Interface\\Icons\\" .. icons[index]) or 134400
    local background = backgrounds and backgrounds[index]
    if own and GetTalentTabInfo then
        local _, nameOrIcon, pointsOrDescription, nativeIcon, _, nativeBackground = GetTalentTabInfo(index)
        if type(pointsOrDescription) == "number" then
            nativeIcon, nativeBackground = nameOrIcon, nativeIcon
        end
        if type(nativeIcon) == "string" or type(nativeIcon) == "number" then icon = nativeIcon end
        if type(nativeBackground) == "string" and nativeBackground ~= "" then background = nativeBackground end
        if type(nativeBackground) == "number" and nativeBackground > 0 then background = nativeBackground end
    end
    if type(background) == "string" and not background:find("\\", 1, true) then
        background = "Interface\\TalentFrame\\" .. background .. "-TopLeft"
    end
    return icon, background
end

local function specName(class, index)
    local options = specs[class]
    return options and options[index] and options[index][de and 1 or 2]
end

local function refreshRosterView()
    window.rosterGuildName:SetText(guildKey and GetGuildInfo("player") or (L["No guild"]))
    if window.rosterNextEvent then
        local upcoming = guildKey and addon.eventsUI.upcoming(addon.eventContext(), 3) or {}
        window.rosterNextEvent.events = upcoming
        local first = upcoming[1]
        window.rosterNextEvent:SetShown(first ~= nil)
        if first then
            local label = window.rosterNextEvent.label
            local when = addon.eventsUI.when(first.starts, addon.eventContext().clock())
            label:SetText(L["Next event: %s · %s"]:format(when, addon.eventsUI.titleOf(first)))
            -- Narrow window: date only, the title stays in the tooltip; nothing is drawn on top.
            if label:GetStringWidth() > window.rosterNextEvent:GetWidth() then label:SetText(L["Next event: %s"]:format(when)) end
        end
    end
    local stats, totalCount, onlineCount, master, officers = window.rosterGuildStats, 0, 0, nil, {}
    local outdated = 0
    for key, member in pairs(roster) do
        if addon.isOlderVersion(addon.memberVersions[key]) then outdated = outdated + 1 end
        totalCount = totalCount + 1
        if member.online then onlineCount = onlineCount + 1 end
        if member.rankIndex == 0 then master = member.displayName
        elseif officer(member) then officers[#officers + 1] = member.displayName end
    end
    table.sort(officers)
    stats.officers = officers
    stats.counts:SetText(guildKey and ((L["%d members · %d online"]):format(totalCount, onlineCount)
        .. (outdated > 0 and ((L[" · %d outdated"]):format(outdated)) or "")) or "")
    stats.leaders:SetText(guildKey and master and ((L["Guild master: %s · %d officers"])
        :format(master, #officers)) or "")
    local query = utf8Lower(window.rosterSearch:GetText())
    local members, rows, pinned, selection = {}, {}, {}, nil
    local onlineOnly = window.onlineOnly:GetChecked()
    -- Guild note and current zone: Blizzard member data (C_Club, by GUID) first, the
    -- guild roster as fallback. Offline members never show a former zone.
    local function extra(name, member)
        local ident = addon.identity
        local guid = ident.guidOfRosterKey(name) or (name == player and ident.selfGUID) or nil
        local data = guid and ident.members[guid]
        local note = (data and data.memberNote) or member.note or ""
        local online = member.online or name == player
        local zone = online and ((data and data.zone) or member.zone) or nil
        return note, (zone ~= "" and zone or nil), online
    end
    -- Main / twink filter: by the assignments the player made or members chose to share (Twinks.lua).
    local kindFilter = window.rosterKind or "all"
    local function twinkRole(name)
        local guid = addon.identity.guidOfRosterKey(name) or (name == player and addon.identity.selfGUID) or nil
        return addon.twinks.roleOf(guid or name), guid
    end
    for name, member in pairs(roster) do
        local mask = memberMask(name)
        local note, zone = extra(name, member)
        local searchable = table.concat({member.displayName, member.rank or "", member.className or "", roleText(mask),
            specName(member.class, ownSpec(name)) or "", note, zone or ""}, " ")
        local kindOk = kindFilter == "all" or twinkRole(name) == kindFilter
        if name == player or (kindOk and (not onlineOnly or member.online) and utf8Lower(searchable):find(query, 1, true)) then
            members[#members + 1] = { name = name, member = member, roles = mask, note = note, zone = zone }
        end
    end
    local sortKey = window.rosterSort
    local function sortValue(entry)
        local member = entry.member
        if sortKey == "level" then return member.level or 0 end
        if sortKey == "rankIndex" then return member.rankIndex or 99 end
        if sortKey == "online" then return (member.online or entry.name == player) and 1 or 0 end
        if sortKey == "sync" then return database and database[entry.name] and 1 or 0 end
        if sortKey == "roles" then return utf8Lower(roleText(entry.roles)) end
        if sortKey == "spec" then return utf8Lower(specName(member.class, ownSpec(entry.name)) or "~") end
        if sortKey == "note" then return utf8Lower(entry.note ~= "" and entry.note or "~") end
        if sortKey == "zone" then return utf8Lower(entry.zone or "~") end
        return utf8Lower(tostring(member[sortKey] or "~"))
    end
    table.sort(members, function(a, b)
        if a.name == player then return b.name ~= player end
        if b.name == player then return false end
        local av, bv = sortValue(a), sortValue(b)
        if av == bv then
            -- Ties: online members first, then by name.
            local ao, bo = a.member.online and 1 or 0, b.member.online and 1 or 0
            if ao ~= bo then return ao > bo end
            return a.name < b.name
        end
        if window.rosterReverse then return av > bv end
        return av < bv
    end)
    for _, entry in ipairs(members) do
        if entry.name == rosterSelected then selection = entry end
    end
    selection = selection or members[1]
    rosterSelected = selection and selection.name
    for _, entry in ipairs(members) do
        local name, member = entry.name, entry.member
        local online = member.online or name == player
        local destination = name == player and pinned or rows
        local status = online and L["Online"] or L["Offline"]
        if addon.isOlderVersion(addon.memberVersions[name]) then status = status .. " · v" .. addon.memberVersions[name] end
        local values = { tostring(member.level or "–"), member.className or "–", member.rank or "–",
            roleText(entry.roles), specName(member.class, ownSpec(name)) or "–",
            entry.note ~= "" and entry.note or "–", entry.zone or "–", status }
        local columns = {}
        for index, value in ipairs(values) do
            local field = window.rosterColumns[index == 1 and 1 or index + 1]
            columns[index] = { field.x, field.width - 5, value }
        end
        local classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.class]
        local synced = database and database[name] ~= nil
        destination[#destination + 1] = {
            text = member.displayName .. addon.twinks.marker(addon.identity.guidOfRosterKey(name)
                or (name == player and addon.identity.selfGUID) or name), selected = name == rosterSelected,
            color = online and (classColor or gold) or muted,
            synced = synced,
            labelOffset = window.rosterColumns[2].x,
            labelWidth = window.rosterColumns[2].width - 8,
            checkOffset = window.rosterColumns[10].x + window.rosterColumns[10].width / 2 - 4,
            columns = columns,
            action = function()
                if rosterSelected ~= name then window.rosterDetailScroll:SetVerticalScroll(0) end
                rosterSelected = name
                refresh()
            end,
            menu = function(row) addon.memberMenu(name, row) end,
            -- Full texts of shortened columns.
            tooltip = function(row)
                GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
                GameTooltip:SetText(member.displayName, classColor and classColor.r or 1, classColor and classColor.g or .82,
                    classColor and classColor.b or .24)
                GameTooltip:AddLine(("%s %s · %s"):format(L["Level"], tostring(member.level or "–"), member.className or "–"), 1, 1, 1)
                addon.twinks.tooltipLines(GameTooltip, addon.identity.guidOfRosterKey(name)
                    or (name == player and addon.identity.selfGUID) or name, L)
                GameTooltip:AddDoubleLine(L["Guild rank"], member.rank or "–", 1, .82, .24, 1, 1, 1)
                GameTooltip:AddDoubleLine(L["Roles"], roleText(entry.roles), 1, .82, .24, 1, 1, 1)
                GameTooltip:AddDoubleLine(L["Specialization"], specName(member.class, ownSpec(name)) or "–", 1, .82, .24, 1, 1, 1)
                GameTooltip:AddDoubleLine(L["Location#roster"], entry.zone or (online and "–" or L["Offline"]), 1, .82, .24, 1, 1, 1)
                GameTooltip:AddDoubleLine("Status", online and L["Online"]
                    or (member.offline and (L["Last online: "] .. member.offline) or L["Offline"]), 1, .82, .24, 1, 1, 1)
                GameTooltip:AddDoubleLine("Sync", synced and L["Profile received"] or L["No profile yet"], 1, .82, .24, 1, 1, 1)
                if entry.note ~= "" then
                    GameTooltip:AddLine(" ")
                    GameTooltip:AddLine(L["Guild note"], 1, .82, .24)
                    GameTooltip:AddLine(entry.note, 1, 1, 1, true)
                end
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine(L["Left click: profile · Right click: actions"], .7, .7, .7)
                GameTooltip:Show()
            end,
        }
    end
    window.renderPinnedMember(pinned)
    window.renderRoster(rows)

    local member = selection and selection.member
    local own = rosterSelected ~= nil and rosterSelected == player
    local profile = own and { professions = ForeverGuildCharacter } or (database and rosterSelected and database[rosterSelected])
    window.rosterName:SetText(member and member.displayName or (L["No results"]))
    local presence = member and ((own or member.online) and (member.zone and member.zone ~= "" and member.zone or "Online")
        or (member.offline and ((L["Last online: "]) .. member.offline) or "Offline"))
    window.profileRank:SetText(member and member.rank or "–")
    window.profileClass:SetText(member and ((member.className or "–") .. "  ·  " .. (member.level or "–")) or "–")
    window.profilePresence:SetText(presence or "–")
    window.profileSync:SetText(profile and profile.updated and date("%d.%m.%Y %H:%M", profile.updated) or "–")
    local professions = {}
    for id, data in pairs(profile and profile.professions or {}) do
        professions[#professions + 1] = { name = professionName(id), icon = professionIcons[id],
            skill = data.skill, maximum = data.maximum }
    end
    table.sort(professions, function(a, b) return a.name < b.name end)
    window.renderCharacterSection(own, own and addon.identity.selfGUID
        or (rosterSelected and (addon.identity.guidOfRosterKey(rosterSelected) or rosterSelected)))
    window.renderProfileProfessions(professions)
    window.rosterRecipes:SetEnabled(profile ~= nil and #professions > 0)
    window.rosterWhisper:SetEnabled(member ~= nil and not own and member.online == true and ChatFrame_SendTell ~= nil)
    local invite = C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit
    window.rosterInvite:SetEnabled(member ~= nil and not own and member.online == true and invite ~= nil)
    local editable = canEditMember(rosterSelected)
    window.rolesHeading:SetText(own and (L["My roles and specialization"])
        or (L["Roles and specialization"]))
    for index, check in ipairs(window.roleChecks) do
        check:Select(hasRole(memberMask(rosterSelected), roles[index].bit))
        check:SetEnabled(editable)
    end
    for index, control in ipairs(window.specButtons) do
        local name = member and specName(member.class, index)
        control:SetShown(name ~= nil)
        if name then
            control:SetTitle(name)
            control:SetTalentArt(specializationArt(member.class, index, own))
            control:Select(ownSpec(rosterSelected) == index)
            control:SetEnabled(editable)
        end
    end
end

refresh = function()
    if not window or not window:IsShown() or not window.renderPlayers or not window.log then return end
    local logOpen = activeTab == "log"
    local rosterOpen = activeTab == "roster"
    local adminOpen = activeTab == "admin"
    local ordersOpen = activeTab == "orders"
    local helpOpen = activeTab == "help"
    local bankOpen = activeTab == "bank"
    local boardOpen = activeTab == "board"
    if window.board then
        window.board:SetShown(boardOpen)
        selectSideTab(window.boardTab, boardOpen)
    end
    if window.bank then
        window.bank:SetShown(bankOpen)
        selectSideTab(window.bankTab, bankOpen)
    end
    if window.help then
        window.help:SetShown(helpOpen)
        selectSideTab(window.helpTab, helpOpen)
    end
    if orderMenu and (ordersOpen or adminOpen or logOpen or rosterOpen or helpOpen or bankOpen or boardOpen) then orderMenu:Hide() end
    if window.orders then
        window.orders:SetShown(ordersOpen)
        selectSideTab(window.ordersTab, ordersOpen)
    end
    if window.admin then
        window.admin:SetShown(adminOpen)
        selectSideTab(window.adminTab, adminOpen)
    end
    window.professions:SetShown(not logOpen and not rosterOpen and not adminOpen and not ordersOpen and not helpOpen and not bankOpen and not boardOpen)
    window.rosterView:SetShown(rosterOpen)
    selectSideTab(window.rosterTab, rosterOpen)
    window.log:SetShown(logOpen)
    selectSideTab(window.professionTab, not logOpen and not rosterOpen and not adminOpen and not ordersOpen and not helpOpen and not bankOpen and not boardOpen)
    selectSideTab(window.logTab, logOpen)
    if helpOpen then return end
    if boardOpen then window.refreshBoard(); return end
    if bankOpen then window.refreshBank(); return end
    if ordersOpen then window.refreshOrders(); return end
    if adminOpen then window.refreshAdmin(); return end
    if rosterOpen then refreshRosterView(); return end
    if logOpen then
        local rows = {}
        for _, entry in ipairs(ForeverGuildLog[guildKey] or {}) do
            rows[#rows + 1] = { text = date("%d.%m.%Y  %H:%M:%S", entry.at) .. "    " .. entry.message }
        end
        if #rows == 0 then rows[1] = { text = L["No events yet."], color = muted } end
        window.renderLog(rows)
        return
    end

    if window.finder then
        local recipesMode = window.professionMode() == "recipes"
        window.finder:SetShown(recipesMode)
        window.recipePanel:SetShown(not recipesMode)
        window.guildPanel:SetShown(not recipesMode)
        if recipesMode then
            window.finder.refresh(false)
            return
        end
    end
    local query = utf8Lower(search:GetText())
    local function matches(value) return utf8Lower(value):find(query, 1, true) end
    local profiles = {}
    for name in pairs(roster) do profiles[name] = {} end
    for name, profile in pairs(database or {}) do
        if not next(roster) or roster[name] then profiles[name] = profile end
    end
    if player then profiles[player] = { professions = ForeverGuildCharacter } end

    local names, online, total = {}, 0, 0
    for name, profile in pairs(profiles) do
        total = total + 1
        if name == player or (roster[name] and roster[name].online) then online = online + 1 end
        local rows = {}
        local matchesCharacter = matches(roster[name] and roster[name].displayName or name)
        for professionID, entry in pairs(profile.professions or {}) do
            local profession = professionName(professionID)
            local showAll = matchesCharacter or matches(profession)
            local recipes
            if not showAll then
                for recipe in pairs(entry.recipes) do
                    local title = recipeName(recipe)
                    if matches(title) then
                        recipes = recipes or {}
                        recipes[#recipes + 1] = { text = title, recipe = recipe }
                    end
                end
            end
            if showAll or recipes then
                rows[#rows + 1] = { id = professionID, name = profession, entry = entry, recipes = recipes }
            end
        end
        if matchesCharacter or #rows > 0 then
            table.sort(rows, function(a, b) return a.name < b.name end)
            names[#names + 1] = { name = name, professions = rows, updated = profile.updated }
        end
    end
    table.sort(names, function(a, b)
        local aOnline = a.name == player or (roster[a.name] and roster[a.name].online) or false
        local bOnline = b.name == player or (roster[b.name] and roster[b.name].online) or false
        if aOnline ~= bOnline then return aOnline end
        return a.name < b.name
    end)

    local current
    for _, candidate in ipairs(names) do
        if candidate.name == (selected or player) then current = candidate end
    end
    current = current or names[1]
    selected = current and current.name
    local players = {}
    for _, candidate in ipairs(names) do
        local name = candidate.name
        local member = roster[name] or {}
        local classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.class]
        local isOnline = name == player or member.online
        players[#players + 1] = {
            text = member.displayName or name:match("^[^-]+"), selected = selected == name,
            synced = database and database[name] ~= nil,
            color = isOnline and (classColor or gold) or muted,
            action = function()
                selected = name
                window.recipeScroll:SetVerticalScroll(0)
                refresh()
            end,
        }
    end
    window.rosterLabel:SetText(("%d/%d online"):format(online, total))
    window.renderPlayers(players)

    local rows = {}
    local title = L["No results"]
    if current then
        local member = roster[current.name]
        title = member and member.displayName or current.name:match("^[^-]+")
    end
    if current and current.updated then title = title .. "   ·   " .. date("%d.%m.%Y %H:%M", current.updated) end
    window.memberLabel:SetText(title)
    for _, profession in ipairs(current and current.professions or {}) do
        local entry = profession.entry
        local key = current.name .. ":" .. profession.id
        local opened = query ~= "" or expanded[key]
        rows[#rows + 1] = {
            text = profession.name .. (opened and "  −" or "  +"),
            color = gold, icon = professionIcons[profession.id],
            skill = entry.skill, maximum = entry.maximum, professionID = profession.id,
            action = function()
                expanded[key] = not expanded[key]
                refresh()
            end,
        }
        if opened then
            local recipes = profession.recipes
            if not recipes then
                recipes = {}
                for id in pairs(entry.recipes) do
                    recipes[#recipes + 1] = { text = recipeName(id), recipe = id }
                end
            end
            local groups, titles = {}, {}
            for _, recipe in ipairs(recipes) do
                local category, icon, color, skill, level = recipePresentation(recipe.recipe, recipe.text, profession.id)
                if not groups[category] then
                    groups[category] = {}
                    titles[#titles + 1] = category
                end
                local entries = groups[category]
                entries[#entries + 1] = { text = recipe.text, recipe = recipe.recipe, icon = icon, color = color,
                    requiredSkill = skill or math.huge, requiredLevel = level or math.huge,
                    crafter = current.name, professionID = profession.id }
            end
            table.sort(titles)
            for _, category in ipairs(titles) do
                local categoryKey = key .. ":" .. category
                local collapsed = collapsedCategories[categoryKey] == true
                rows[#rows + 1] = {
                    text = category, color = gold, category = true, collapsed = collapsed,
                    action = function()
                        collapsedCategories[categoryKey] = not collapsed or nil
                        refresh()
                    end,
                }
                if not collapsed then
                    local entries = groups[category]
                    table.sort(entries, function(a, b)
                        if a.requiredSkill ~= b.requiredSkill then return a.requiredSkill < b.requiredSkill end
                        if a.requiredLevel ~= b.requiredLevel then return a.requiredLevel < b.requiredLevel end
                        if a.text ~= b.text then return a.text < b.text end
                        return a.recipe < b.recipe
                    end)
                    for _, recipe in ipairs(entries) do rows[#rows + 1] = recipe end
                end
            end
            if #recipes == 0 then
                local status = entry.scanned and (L["No recipes recorded"])
                    or (L["Recipes not scanned yet"])
                rows[#rows + 1] = { text = "    " .. status, color = muted }
            end
            rows[#rows + 1] = { text = "" }
        end
    end
    if current and #rows == 0 then
        rows[1] = { text = L["No profession data received yet."], color = muted }
    end
    window.renderRecipes(rows)
end

local function heading(parent, text, x, y)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", x, y)
    label:SetText(text)
    return label
end

local function button(parent, text, width, x, y, action)
    local control = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    control:SetSize(width, 24)
    control:SetPoint("TOPLEFT", x, y)
    -- Switches to the small button font when a caption would not fit the button.
    local setText = control.SetText
    control.SetText = function(self, value)
        setText(self, value)
        local label = self:GetFontString()
        if not label then return end
        self:SetNormalFontObject(GameFontNormal)
        self:SetHighlightFontObject(GameFontHighlight)
        self:SetDisabledFontObject(GameFontDisable)
        if label:GetStringWidth() > self:GetWidth() - 16 then
            self:SetNormalFontObject(GameFontNormalSmall)
            self:SetHighlightFontObject(GameFontHighlightSmall)
            self:SetDisabledFontObject(GameFontDisableSmall)
        end
    end
    control:SetText(text)
    control:SetScript("OnClick", action)
    return control
end

local addonIcon = "Interface\\AddOns\\ForeverGuild\\Art\\ForeverGuildEmblem"
-- Shared module icons (navigation, help, tour).
addon.moduleIcons = {
    roster = "Interface\\AddOns\\ForeverGuild\\Art\\TabRoster",
    professions = "Interface\\AddOns\\ForeverGuild\\Art\\TabProfessions",
    orders = "Interface\\AddOns\\ForeverGuild\\Art\\TabOrders",
    board = "Interface\\AddOns\\ForeverGuild\\Art\\BulletinBoard",
    groups = "Interface\\AddOns\\ForeverGuild\\Art\\TabRoster",
    bank = "Interface\\AddOns\\ForeverGuild\\Art\\GuildBank",
    admin = "Interface\\AddOns\\ForeverGuild\\Art\\TabAdministration",
    help = "Interface\\AddOns\\ForeverGuild\\Art\\TabHelp",
    log = "Interface\\AddOns\\ForeverGuild\\Art\\TabLog",
    settings = "Interface\\AddOns\\ForeverGuild\\Art\\SettingsGear",
    notify = "Interface\\Icons\\INV_Letter_15",
}
local exportFrame

local function showDiagnostics()
    if uiInCombat() then return end
    if not exportFrame then
        exportFrame = CreateFrame("Frame", "ForeverGuildDiagnosticsWindow", UIParent, "PortraitFrameTemplate")
        exportFrame:SetSize(740, 460)
        exportFrame:SetPoint("CENTER")
        exportFrame:SetFrameStrata("FULLSCREEN_DIALOG")
        exportFrame:SetClampedToScreen(true)
        exportFrame:SetTitle(L["ForeverGuild · Diagnostic export"])
        exportFrame:SetPortraitToAsset(addonIcon)
        table.insert(UISpecialFrames, "ForeverGuildDiagnosticsWindow")
        heading(exportFrame, L["Press Ctrl+C to copy the selected log."], 18, -43)
        local scroll = CreateFrame("ScrollFrame", nil, exportFrame, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 16, -66)
        scroll:SetPoint("BOTTOMRIGHT", -35, 14)
        local edit = CreateFrame("EditBox", nil, scroll)
        edit:SetWidth(685)
        edit:SetMultiLine(true)
        edit:SetAutoFocus(false)
        edit:SetFontObject(ChatFontNormal)
        edit:SetScript("OnEscapePressed", function() exportFrame:Hide() end)
        scroll:SetScrollChild(edit)
        exportFrame.edit = edit
    end
    local version, build, _, interface = GetBuildInfo()
    local lines = { ("ForeverGuild %s | WoW %s (%s), Interface %s | %s"):format(
        addonVersion, tostring(version), tostring(build), tostring(interface), GetLocale()) }
    for _, entry in ipairs(ForeverGuildDiagnostics or {}) do
        lines[#lines + 1] = ("%s [%s] %s: %s"):format(date("%Y-%m-%d %H:%M:%S", entry.at),
            entry.level, entry.area, entry.detail)
    end
    do
        local ok, identityLines = pcall(addon.identity.diagnosticLines,
            function(t) return t and date("%Y-%m-%d %H:%M:%S", t) or "-" end, player)
        if ok then
            for _, line in ipairs(identityLines) do lines[#lines + 1] = (tostring(line):gsub("|", "/")) end
        else
            lines[#lines + 1] = "Identity section failed: " .. tostring(identityLines)
        end
    end
    if addon.eventsUI and addon.eventsUI.diagnosticLines then
        local ok, eventLines = pcall(addon.eventsUI.diagnosticLines, addon.eventContext(), addonVersion)
        if ok then
            for _, line in ipairs(eventLines) do lines[#lines + 1] = (tostring(line):gsub("|", "/")) end
        else
            lines[#lines + 1] = "Event sync section failed: " .. tostring(eventLines)
        end
    end
    local edit = exportFrame.edit
    edit:SetText(table.concat(lines, "\n"))
    edit:SetHeight(math.max(350, #lines * 22))
    exportFrame:Show()
    edit:SetFocus()
    edit:HighlightText()
end

local function iconTooltip(control, title, detail)
    control:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title)
        if detail then GameTooltip:AddLine(detail, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    control:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local roleAtlas = "Interface\\LFGFrame\\UI-LFG-ICON-ROLES"

local function roleControl(parent, role, x, y)
    local control = CreateFrame("CheckButton", nil, parent)
    control:SetSize(64, 60)
    control:SetPoint("TOPLEFT", x, y)
    local art = control:CreateTexture(nil, "ARTWORK")
    art:SetSize(64, 64)
    art:SetPoint("CENTER", 0, 2)
    art:SetTexture(roleAtlas)
    local cell = 67 / 256
    art:SetTexCoord(role.column * cell, (role.column + 1) * cell,
        role.row * cell, (role.row + 1) * cell)
    local check = control:CreateTexture(nil, "OVERLAY")
    check:SetSize(19, 19)
    check:SetPoint("BOTTOMLEFT", 2, 3)
    local checkbox = control:CreateTexture(nil, "ARTWORK", nil, 2)
    checkbox:SetAllPoints(check)
    checkbox:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
    check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    control:SetCheckedTexture(check)
    control:SetDisabledCheckedTexture(check)
    local function update()
        local active = control:GetChecked()
        art:SetAlpha(active and 1 or .78)
    end
    function control:Select(checked)
        self:SetChecked(checked)
        update()
    end
    iconTooltip(control, role.label)
    control:HookScript("OnEnter", function() art:SetAlpha(1) end)
    control:HookScript("OnLeave", update)
    return control
end

local function talentCard(parent, width, x, y, action, wide)
    local card = CreateFrame("Button", nil, parent, "BackdropTemplate")
    card:SetSize(width, wide and 46 or 83)
    card:SetPoint("TOPLEFT", x, y)
    card:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
        insets = {left = 2, right = 2, top = 2, bottom = 2} })
    card:SetBackdropColor(.064, .040, .026, 1)
    local background = card:CreateTexture(nil, "ARTWORK")
    background:SetPoint("TOPLEFT", 3, -3)
    background:SetPoint("BOTTOMRIGHT", -3, 3)
    background:SetTexCoord(.04, .94, .05, wide and .31 or .65)
    local veil = card:CreateTexture(nil, "ARTWORK", nil, 1)
    veil:SetAllPoints(background)
    veil:SetColorTexture(1, 1, 1, 1)
    if wide then
        veil:SetGradient("HORIZONTAL", CreateColor(.07, .045, .03, .76), CreateColor(.07, .045, .03, .12))
    else
        veil:SetGradient("VERTICAL", CreateColor(.07, .045, .03, .93), CreateColor(.07, .045, .03, .12))
    end

    local medallion = CreateFrame("Frame", nil, card)
    medallion:SetSize(38, 38)
    if wide then medallion:SetPoint("LEFT", 9, 0) else medallion:SetPoint("TOP", 0, -7) end
    local function circularTexture(size, layer)
        local texture = medallion:CreateTexture(nil, "ARTWORK", nil, layer)
        texture:SetSize(size, size)
        texture:SetPoint("CENTER")
        local mask = medallion:CreateMaskTexture()
        mask:SetAllPoints(texture)
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask",
            "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        texture:AddMaskTexture(mask)
        return texture
    end
    local rim = circularTexture(38, 0)
    rim:SetColorTexture(1, 1, 1, 1)
    local inset = circularTexture(34, 1)
    inset:SetColorTexture(.085, .049, .025, 1)
    local icon = circularTexture(30, 2)
    icon:SetTexCoord(.08, .92, .08, .92)
    function card:SetTalentArt(texture, backdrop)
        icon:SetTexture(texture)
        background:SetTexture(backdrop or "Interface\\DialogFrame\\UI-DialogBox-Background")
    end

    local label = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", wide and 57 or 5, wide and -3 or -53)
    label:SetPoint("BOTTOMRIGHT", wide and -27 or -5, 4)
    label:SetJustifyH(wide and "LEFT" or "CENTER")
    if wide then label:SetFontObject(GameFontHighlight) end
    label:SetJustifyV("MIDDLE")
    label:SetWordWrap(true)
    function card:SetTitle(title) label:SetText(title) end
    local check = card:CreateTexture(nil, "OVERLAY")
    check:SetSize(18, 18)
    if wide then check:SetPoint("RIGHT", -10, 0) else check:SetPoint("TOPRIGHT", -4, -4) end
    check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    function card:Select(selected)
        self.selected = selected
        self:SetBackdropBorderColor(selected and .95 or .44, selected and .68 or .28, selected and .28 or .14)
        label:SetTextColor(1, selected and .83 or .94, selected and .38 or .83)
        background:SetAlpha(selected and .95 or .66)
        check:SetShown(selected)
        rim:SetGradient("VERTICAL", CreateColor(.33, .20, .10, 1),
            selected and CreateColor(1, .80, .41, 1) or CreateColor(.69, .50, .29, 1))
    end
    card:Select(false)
    card:SetScript("OnClick", action)
    card:SetScript("OnEnter", function()
        if card:IsEnabled() then background:SetAlpha(1) end
    end)
    card:SetScript("OnLeave", function() background:SetAlpha(card.selected and .95 or .66) end)
    return card
end

local function sideTab(parent, index, icon, title, action, description)
    local ok, tab = pcall(CreateFrame, "Frame", nil, parent, "LargeSideTabButtonTemplate")
    if not ok then
        tab = panel(parent)
        tab:SetSize(50, 50)
        tab.Icon = tab:CreateTexture(nil, "ARTWORK")
        tab.Icon:SetPoint("TOPLEFT", 3, -3)
        tab.Icon:SetPoint("BOTTOMRIGHT", -3, 3)
        tab.SelectedTexture = tab:CreateTexture(nil, "OVERLAY")
        tab.SelectedTexture:SetAllPoints()
        tab.SelectedTexture:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
        tab.SelectedTexture:SetBlendMode("ADD")
        tab.SelectedTexture:SetVertexColor(1, .76, .25)
    end
    tab.fillToInterior = false
    tab:ClearAllPoints()
    if index > 0 then
        tab:SetPoint("TOPLEFT", parent, "TOPRIGHT", -6, -60 - (index - 1) * (tab:GetHeight() + 2))
    else
        tab:SetPoint("BOTTOMLEFT", parent, "BOTTOMRIGHT", -6, 60 + (-index - 1) * (tab:GetHeight() + 2))
    end
    tab:SetFrameLevel(parent:GetFrameLevel() + 5)
    tab.Icon:ClearAllPoints()
    tab.Icon:SetPoint("CENTER", tab, "CENTER", -1, 0)
    tab.Icon:SetSize(42, 42)
    tab.Icon:SetTexture(icon)
    tab.Icon:SetTexCoord(0, 1, 0, 1)
    selectSideTab(tab, false)
    local click = CreateFrame("Button", nil, tab)
    click:SetAllPoints()
    click:SetScript("OnClick", action)
    iconTooltip(click, title, description)
    tab.click = click
    return tab
end

local function buildRosterView()
    local root = panel(window, 0)
    window.rosterView = root
    -- Tour target: the member list.
    root:SetPoint("TOPLEFT", 14, -46)
    root:SetPoint("BOTTOMRIGHT", -14, 13)
    pageBackdrop(root, "GuildHall", 1.5, .85)
    local members = contrastPanel(root)
    window.rosterMembers = members
    members:SetPoint("TOPLEFT", 9, -9)
    members:SetPoint("BOTTOMLEFT", 9, 9)
    members:SetPoint("TOPRIGHT", root, "TOPRIGHT", -353, -9)
    local guildBanner = contrastPanel(members)
    guildBanner:SetPoint("TOPLEFT", 10, -10)
    guildBanner:SetPoint("TOPRIGHT", -10, -10)
    guildBanner:SetHeight(54)
    local emblem = guildBanner:CreateTexture(nil, "ARTWORK")
    emblem:SetSize(46, 46)
    emblem:SetPoint("LEFT", 8, 0)
    emblem:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\TabRoster")
    window.rosterGuildName = heading(guildBanner, "", 62, -9)
    window.rosterGuildName:SetFontObject(GameFontNormalLarge)
    local guildStats = CreateFrame("Frame", nil, guildBanner)
    guildStats:SetPoint("TOPRIGHT", -10, -8)
    guildStats:SetPoint("BOTTOMRIGHT", -10, 8)
    guildStats:SetWidth(250)
    guildStats.counts = guildStats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    guildStats.counts:SetPoint("TOPRIGHT")
    guildStats.counts:SetJustifyH("RIGHT")
    guildStats.leaders = guildStats:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    guildStats.leaders:SetPoint("BOTTOMRIGHT")
    guildStats.leaders:SetJustifyH("RIGHT")
    guildStats.leaders:SetWidth(250)
    guildStats.leaders:SetWordWrap(false)
    guildStats:SetScript("OnEnter", function(self)
        if not self.officers or #self.officers == 0 then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:SetText(L["Officers"])
        for _, name in ipairs(self.officers) do GameTooltip:AddLine(name, 1, 1, 1) end
        GameTooltip:Show()
    end)
    guildStats:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.rosterGuildStats = guildStats
    window.rosterGuildName:SetPoint("RIGHT", guildStats, "LEFT", -8, 0)
    -- Compact hint to the next guild event (Groups & events); click opens its details.
    -- Own area right of "Guild members", never on top of it.
    window.rosterMembersLabel = heading(guildBanner, L["Guild members"], 63, -32)
    local nextEvent = CreateFrame("Button", nil, guildBanner)
    nextEvent:SetPoint("LEFT", window.rosterMembersLabel, "RIGHT", 18, 0)
    nextEvent:SetPoint("RIGHT", guildStats, "LEFT", -10, 0)
    nextEvent:SetHeight(16)
    nextEvent.label = nextEvent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    nextEvent.label:SetAllPoints()
    nextEvent.label:SetJustifyH("LEFT")
    nextEvent.label:SetWordWrap(false)
    nextEvent:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    nextEvent:SetScript("OnClick", function(self, mouse)
        local first = self.events and self.events[1]
        if not first then return end
        if mouse == "RightButton" then addon.eventsUI.eventMenu(addon.eventContext(), first, self)
        else addon.eventContext().openEvent(first.id) end
    end)
    nextEvent:SetScript("OnEnter", function(self)
        if not self.events or #self.events == 0 then return end
        local ectx = addon.eventContext()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:SetText(L["UPCOMING GUILD EVENTS"])
        for _, ev in ipairs(self.events) do
            local counts = ev.rosterCache.counts
            GameTooltip:AddLine(addon.eventsUI.when(ev.starts, ectx.clock()), 1, .82, .24)
            GameTooltip:AddLine(addon.eventsUI.titleOf(ev) .. (counts.capacity and ("  ·  " .. L["%d/%d players"]:format(counts.total, counts.capacity)) or ""), 1, 1, 1)
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L["Click to open the next event. All events are on the bulletin board under Groups & events."], .8, .75, .65, true)
        GameTooltip:Show()
    end)
    nextEvent:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.rosterNextEvent = nextEvent
    window.rosterGuildName:SetJustifyH("LEFT")
    window.rosterGuildName:SetWordWrap(false)
    local filter = CreateFrame("EditBox", nil, members, "InputBoxTemplate")
    filter:SetSize(352, 24)
    filter:SetPoint("TOPLEFT", 19, -74)
    filter:SetAutoFocus(false)
    filter:SetScript("OnEscapePressed", filter.ClearFocus)
    filter:SetScript("OnTextChanged", refresh)
    window.rosterSearch = filter
    local online = CreateFrame("CheckButton", nil, members, "UICheckButtonTemplate")
    online:SetPoint("TOPLEFT", 382, -69)
    online:SetScript("OnClick", refresh)
    heading(members, L["Online only"], 412, -80)
    window.onlineOnly = online
    -- All characters / main characters / twinks (session filter, nothing is saved).
    window.rosterKind = "all"
    local kindFilter = addon.recipeFinder.widgets.dropdown(members, 150, function()
        return { { "all", L["All characters"] }, { "main", L["Main characters"] }, { "twink", L["Twinks"] } }
    end, function() return window.rosterKind end, function(value) window.rosterKind = value; refresh() end)
    kindFilter:SetPoint("TOPLEFT", 500, -72)
    kindFilter:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["Main and twink filter"])
        GameTooltip:AddLine(L["Based on assignments that members chose to share (and your own)."], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    kindFilter:HookScript("OnLeave", function() GameTooltip:Hide() end)
    window.rosterKindFilter = kindFilter
    -- { caption, base width, sort key, share of extra room, minimum width }
    local headers = {
        { L["Level"], 37, "level", 0, 30 }, { "Name", 99, "displayName", .22, 70 },
        { L["Class"], 65, "className", .10, 48 }, { L["Guild rank"], 73, "rankIndex", .12, 50 },
        { L["Roles"], 56, "roles", .07, 40 }, { L["Specialization"], 80, "spec", .13, 48 },
        { L["Guild note"], 90, "note", .18, 44 }, { L["Location#roster"], 85, "zone", .18, 44 },
        { "Status", 52, "online", 0, 44 }, { "Sync", 36, "sync", 0, 32 },
    }
    window.rosterColumns = {}
    for index, header in ipairs(headers) do
        local label, key = header[1], header[3]
        local column = CreateFrame("Button", nil, members)
        column:SetHeight(24)
        window.rosterColumns[index] = { control = column }
        local text = heading(column, label, 0, -5)
        text:SetWordWrap(false)
        window.rosterColumns[index].label = text
        if key then
            column:SetScript("OnClick", function()
                window.rosterReverse = window.rosterSort == key and not window.rosterReverse
                window.rosterSort = key
                refresh()
            end)
            column:SetScript("OnEnter", function() text:SetTextColor(1, .96, .77) end)
            column:SetScript("OnLeave", function() text:SetTextColor(1, .82, .24) end)
        end
    end
    -- Widths follow the list: extra room goes to the text columns, a narrow window shrinks
    -- them down to their minimum. Captions are cut to their column, so they never overlap.
    local function layoutColumns()
        local base, flexible = 0, 0
        for _, header in ipairs(headers) do
            base = base + header[2]
            if header[4] > 0 then flexible = flexible + (header[2] - header[5]) end
        end
        local available = members:GetWidth() - 53
        local extra = math.max(0, available - base)
        local shrink = available < base and flexible > 0 and math.min(1, (base - available) / flexible) or 0
        local x = 7
        for index, header in ipairs(headers) do
            local field = window.rosterColumns[index]
            local width = header[2] + math.floor(extra * header[4])
            if shrink > 0 and header[4] > 0 then width = math.floor(header[2] - (header[2] - header[5]) * shrink) end
            field.x, field.width = x, width
            field.control:ClearAllPoints()
            field.control:SetPoint("TOPLEFT", 10 + x, -105)
            field.control:SetWidth(field.width)
            field.label:SetWidth(math.max(10, field.width - 4))
            x = x + field.width
        end
    end
    layoutColumns()
    members:HookScript("OnSizeChanged", function()
        layoutColumns()
        if window.renderRoster then refresh() end
    end)
    local rule = members:CreateTexture(nil, "ARTWORK")
    rule:SetPoint("TOPLEFT", 13, -129)
    rule:SetPoint("TOPRIGHT", -35, -129)
    rule:SetHeight(1)
    rule:SetColorTexture(.53, .36, .18, .8)

    window.rosterSort, window.rosterReverse = "online", true
    local pinnedScroll
    window.renderPinnedMember, pinnedScroll = list(members, 10, -134, -36, 0, 538, 23)
    pinnedScroll:ClearAllPoints()
    pinnedScroll:SetPoint("TOPLEFT", 10, -134)
    pinnedScroll:SetPoint("TOPRIGHT", -36, -134)
    pinnedScroll:SetHeight(23)
    if pinnedScroll.ScrollBar then pinnedScroll.ScrollBar:Hide() end
    pinnedScroll:EnableMouseWheel(false)
    window.renderRoster = list(members, 10, -159, -36, 14, 538, 23)

    local detailPanel = panel(root, 0, nil, .53)
    detailPanel:SetPoint("TOPLEFT", members, "TOPRIGHT", 7, 0)
    detailPanel:SetPoint("BOTTOMRIGHT", -9, 9)
    local detailScroll = CreateFrame("ScrollFrame", nil, detailPanel, "UIPanelScrollFrameTemplate")
    detailScroll:SetPoint("TOPLEFT", 9, -9)
    detailScroll:SetPoint("BOTTOMRIGHT", -29, 9)
    local details = CreateFrame("Frame", nil, detailScroll)
    details:SetSize(299, 1)
    detailScroll:SetScrollChild(details)
    window.rosterDetailScroll = detailScroll

    local profileCard = contrastPanel(details)
    profileCard:SetPoint("TOPLEFT")
    profileCard:SetPoint("TOPRIGHT")
    profileCard:SetHeight(126)
    window.rosterName = profileCard:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    window.rosterName:SetPoint("TOPLEFT", 12, -11)
    window.rosterName:SetPoint("RIGHT", -10, 0)
    window.rosterName:SetJustifyH("LEFT")
    local function field(caption, x, y, width)
        local label = profileCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetPoint("TOPLEFT", x, y)
        label:SetText(caption)
        local value = profileCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        value:SetPoint("TOPLEFT", x, y - 14)
        value:SetWidth(width)
        value:SetJustifyH("LEFT")
        value:SetWordWrap(false)
        return value
    end
    window.profileRank = field(L["Guild rank"], 12, -40, 125)
    window.profileClass = field(L["Class and level"], 154, -40, 133)
    window.profilePresence = field(L["Location"], 12, -82, 135)
    window.profileSync = field(L["Profession sync"], 154, -82, 133)

    local careers = contrastPanel(details)
    careers:SetPoint("TOPLEFT", profileCard, "BOTTOMLEFT", 0, -8)
    careers:SetPoint("TOPRIGHT", profileCard, "BOTTOMRIGHT", 0, -8)
    heading(careers, L["Professions"], 12, -9)
    local careerRows = {}
    local controls = CreateFrame("Frame", nil, details)
    controls:SetPoint("TOPLEFT", careers, "BOTTOMLEFT", 0, -8)
    controls:SetSize(299, 296)
    window.renderProfileProfessions = function(professions)
        local rows = professions
        if #rows == 0 then rows = {{ name = L["No profession data available"] }} end
        for index, entry in ipairs(rows) do
            local row = careerRows[index]
            if not row then
                row = CreateFrame("Frame", nil, careers)
                row:SetPoint("TOPLEFT", 8, -29 - (index - 1) * 24)
                row:SetPoint("TOPRIGHT", -8, -29 - (index - 1) * 24)
                row:SetHeight(22)
                local shade = row:CreateTexture(nil, "BACKGROUND")
                shade:SetAllPoints()
                shade:SetColorTexture(.31, .20, .10, index % 2 == 0 and .18 or .07)
                row.icon = row:CreateTexture(nil, "ARTWORK")
                row.icon:SetSize(17, 17)
                row.icon:SetPoint("LEFT", 5, 0)
                row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.name:SetPoint("LEFT", 29, 0)
                row.skill = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                row.skill:SetPoint("RIGHT", -8, 0)
                careerRows[index] = row
            end
            row.icon:SetTexture(entry.icon)
            row.name:SetText(entry.name)
            row.skill:SetText(entry.skill and ("%d / %d"):format(entry.skill, entry.maximum) or "")
            row:Show()
        end
        for i = #rows + 1, #careerRows do careerRows[i]:Hide() end
        local height = 34 + #rows * 24
        careers:SetHeight(height)
        details:SetHeight(126 + 8 + height + 8 + controls:GetHeight())
        detailScroll:SetVerticalScroll(math.min(detailScroll:GetVerticalScroll(),
            math.max(0, details:GetHeight() - detailScroll:GetHeight())))
    end
    window.rosterRecipes = button(controls, L["Show recipes"], 122, 2, 0, function()
        if not rosterSelected then return end
        selected = rosterSelected
        search:SetText("")
        window.recipeScroll:SetVerticalScroll(0)
        activeTab = "professions"
        refresh()
    end)
    window.rosterWhisper = button(controls, L["Whisper"], 82, 126, 0, function()
        local member = roster[rosterSelected]
        if member and ChatFrame_SendTell then ChatFrame_SendTell(member.target) end
    end)
    window.rosterInvite = button(controls, L["Invite"], 86, 210, 0, function()
        local member = roster[rosterSelected]
        local invite = C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit
        if member and invite then invite(member.target) end
    end)
    window.rolesHeading = heading(controls, "", 1, -41)
    window.roleChecks, window.specButtons = {}, {}
    for index, role in ipairs(roles) do
        local x = (299 - 64) / 2 + (index - 2) * 84
        local check = roleControl(controls, role, x, -63)
        window.roleChecks[index] = check
        check:SetScript("OnClick", function(self)
            local mask = memberMask(rosterSelected)
            local wasSet = hasRole(mask, role.bit)
            local isSet = self:GetChecked() and true or false
            if isSet ~= wasSet then
                editMember(rosterSelected, mask + (isSet and role.bit or -role.bit), ownSpec(rosterSelected))
            end
            refresh()
        end)
    end
    for index = 1, 3 do
        local choice = index
        local control = talentCard(controls, 295, 2, -133 - (index - 1) * 52, function()
            local current = ownSpec(rosterSelected)
            editMember(rosterSelected, memberMask(rosterSelected), current == choice and 0 or choice)
            refresh()
        end, true)
        window.specButtons[index] = control
    end

    -- Character assignment (main / twink) below the roles. Own character: editable, with the data of the settings page
    -- (addon.twinks); every other member: the shared assignment, read only.
    local tw = addon.twinks
    local top = 296
    window.assignHeading = heading(controls, L["Character assignment"], 1, -top)
    -- Compact choice button: icon left of the caption, bronze frame, gold frame + green check when active.
    local function chooseCard(x, title, icon, tip, action)
        local card = CreateFrame("Button", nil, controls, "BackdropTemplate")
        card:SetSize(145, 38)
        card:SetPoint("TOPLEFT", x, -(top + 22))
        card:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 2, right = 2, top = 2, bottom = 2 } })
        local glow = card:CreateTexture(nil, "BACKGROUND", nil, 1)
        glow:SetPoint("TOPLEFT", 3, -3)
        glow:SetPoint("BOTTOMRIGHT", -3, 3)
        glow:SetColorTexture(1, .82, .38, 1)
        local art = card:CreateTexture(nil, "ARTWORK")
        art:SetSize(23, 23)
        art:SetPoint("LEFT", 9, 0)
        art:SetTexture(icon)
        local label = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", art, "RIGHT", 6, 0)
        label:SetPoint("RIGHT", -26, 0)
        label:SetJustifyH("LEFT")
        label:SetWordWrap(false)
        label:SetText(title)
        local check = card:CreateTexture(nil, "OVERLAY")
        check:SetSize(16, 16)
        check:SetPoint("RIGHT", -8, 0)
        check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
        local function paint(hover)
            local active = card.selected
            if active then card:SetBackdropColor(.17, .115, .05, 1) else card:SetBackdropColor(.05, .032, .022, 1) end
            card:SetBackdropBorderColor(active and .95 or .44, active and .68 or .28, active and .28 or .14)
            glow:SetAlpha(hover and .16 or (active and .08 or 0))
            label:SetTextColor(1, active and .83 or .86, active and .38 or .74)
            art:SetAlpha(active and 1 or (hover and .95 or .72))
            art:SetDesaturated(not active and not hover)
            check:SetShown(active and true or false)
        end
        function card:Select(selected) self.selected = selected; paint(self:IsMouseOver()) end
        card:HookScript("OnEnable", function() paint(false) end)
        card:HookScript("OnDisable", function() art:SetAlpha(.4); label:SetTextColor(.5, .5, .5) end)
        card:SetScript("OnClick", action)
        card:SetScript("OnEnter", function(self)
            if self:IsEnabled() then paint(true) end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(title)
            GameTooltip:AddLine(tip, 1, 1, 1, true)
            if self.hint then GameTooltip:AddLine(self.hint, 1, .82, .24, true) end
            GameTooltip:Show()
        end)
        card:SetScript("OnLeave", function(self)
            if self:IsEnabled() then paint(false) end
            GameTooltip:Hide()
        end)
        card:Select(false)
        return card
    end
    local function assign(role, mainGUID)
        local oldMain = tw.changesMain(role, mainGUID)
        local function run()
            window.assignPending = false
            tw.assignCurrent(role, mainGUID) -- listeners: chat tag, shared link, settings page, this view
            refresh()
        end
        local calendar = addon.eventsUI and addon.eventsUI.calendar
        if oldMain and calendar and calendar.confirm then
            local newMain = role == "main" and tw.api.guid() or mainGUID
            calendar.confirm(addon.eventContext(), L["%s becomes your main character. The previous main character %s becomes a twink. Continue?"]
                :format(tw.nameOf(newMain) or "?", tw.nameOf(oldMain) or "?"), run)
            return
        end
        run()
    end
    window.assignMain = chooseCard(2, L["Main character"], "Interface\\GroupFrame\\UI-Group-LeaderIcon",
        L["Marks this character as your main character. Your other characters become its twinks. The chat tag follows your settings at once."],
        function()
            if tw.currentAssignment().role ~= "main" then assign("main") end
        end)
    window.assignTwink = chooseCard(152, L["Twink"], addon.moduleIcons.roster,
        L["Marks this character as a twink of your main character. Choose the main character below."],
        function()
            local state = tw.currentAssignment()
            if state.role == "twink" or #state.candidates == 0 then return end
            local main = tw.mainGUID()
            if main and main ~= state.guid then assign("twink", main) -- the existing main assignment is used
            else window.assignPending = true; refresh() end
        end)
    window.assignCaption = controls:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    window.assignCaption:SetPoint("TOPLEFT", 4, -(top + 68))
    window.assignCaption:SetText(L["Main character"])
    local dropdown = CreateFrame("DropdownButton", nil, controls, "WowStyle1DropdownTemplate")
    dropdown:SetPoint("TOPLEFT", 2, -(top + 82))
    dropdown:SetWidth(295)
    dropdown:SetupMenu(function(_, root)
        for _, item in ipairs(tw.currentAssignment().candidates) do
            root:CreateRadio(item.name, function() return tw.currentAssignment().main == item.guid end,
                function() assign("twink", item.guid) end, item.guid)
        end
    end)
    if dropdown.SetDefaultText then dropdown:SetDefaultText(L["Choose main character"]) end
    window.assignDropdown = dropdown
    window.assignNote = controls:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    window.assignNote:SetWidth(295)
    window.assignNote:SetJustifyH("LEFT")
    window.assignNote:SetWordWrap(true)

    window.renderCharacterSection = function(isOwn, guid)
        local lines = (not isOwn and guid) and tw.readOnlyLines(guid, L) or {}
        local show = isOwn or #lines > 0
        for _, part in ipairs({ window.assignHeading, window.assignMain, window.assignTwink, window.assignCaption,
            dropdown, window.assignNote }) do part:SetShown(false) end
        if not show then
            window.assignPending = false
            controls:SetHeight(top)
            return
        end
        window.assignHeading:Show()
        window.assignNote:ClearAllPoints()
        window.assignNote:Show()
        if not isOwn then
            window.assignPending = false
            window.assignNote:SetPoint("TOPLEFT", 4, -(top + 22))
            window.assignNote:SetText(table.concat(lines, "\n") .. "\n|cff9a9a9a" .. L["Shared assignment of this player (read only)"] .. "|r")
            controls:SetHeight(top + 30 + math.max(36, window.assignNote:GetStringHeight()))
            return
        end
        local state = tw.currentAssignment()
        window.assignMain:Show()
        window.assignTwink:Show()
        window.assignMain:Select(state.role == "main")
        window.assignTwink:Select(state.role == "twink")
        window.assignMain:SetEnabled(true)
        window.assignTwink:SetEnabled(#state.candidates > 0 or state.role == "twink")
        window.assignTwink.hint = #state.candidates == 0 and state.role ~= "twink"
            and L["No other character of your account is known yet. Log in with it once."] or nil
        local showDropdown = #state.candidates > 0 and (state.role == "twink" or window.assignPending)
        if state.role == "twink" then window.assignPending = false end
        if showDropdown then
            window.assignCaption:Show()
            dropdown:Show()
            if dropdown.GenerateMenu then dropdown:GenerateMenu() end
            window.assignNote:SetPoint("TOPLEFT", 4, -(top + 114))
            window.assignNote:SetText(window.assignPending and L["Choose the main character to make this character a twink."] or "")
            controls:SetHeight(top + 146)
        else
            window.assignNote:SetPoint("TOPLEFT", 4, -(top + 68))
            window.assignNote:SetText(#state.candidates == 0
                and L["No other character of your account is known yet. Log in with it once."] or "")
            controls:SetHeight(top + 106)
        end
    end
end

local setupDialog, setupMask, setupSpec

local function prepareProfessionButtons(dialog)
    if InCombatLockdown and InCombatLockdown() then
        dialog.status:SetText(L["Open professions after combat."])
        return
    end
    updateSkills()
    local spells = {}
    if GetProfessions and GetProfessionInfo and C_SpellBook and C_SpellBook.GetSpellBookItemInfo
        and Enum and Enum.SpellBookSpellBank then
        for _, index in pairs({ GetProfessions() }) do
            local _, _, _, _, _, offset, id = GetProfessionInfo(index)
            if id and offset then
                local entry = C_SpellBook.GetSpellBookItemInfo(offset + 1, Enum.SpellBookSpellBank.Player)
                if entry then spells[id] = entry.spellID end
            end
        end
    end
    local count, missing = 0, 0
    for _, id in ipairs(craftingProfessions) do
        if ForeverGuildCharacter[id] then
            if spells[id] then
                count = count + 1
                local control = dialog.professionButtons[count]
                if not control then
                    control = CreateFrame("Button", nil, dialog.professionArea, "UIPanelButtonTemplate,SecureActionButtonTemplate")
                    control:SetSize(210, 23)
                    control:SetPoint("TOPLEFT", 16 + ((count - 1) % 2) * 222, -26 * math.floor((count - 1) / 2))
                    control:RegisterForClicks("AnyUp", "AnyDown")
                    control:SetAttribute("type", "spell")
                    dialog.professionButtons[count] = control
                end
                control:SetAttribute("spell", spells[id])
                control:SetText(professionName(id))
                control:Show()
            else
                missing = missing + 1
            end
        end
    end
    for index = count + 1, #dialog.professionButtons do dialog.professionButtons[index]:Hide() end
    if count == 0 then
        dialog.status:SetText(L["Open your professions in the spellbook, then click Sync guild."])
    elseif missing > 0 then
        dialog.status:SetText(L["Click each profession. Open any missing professions in the spellbook."])
    else
        dialog.status:SetText(L["Click each profession separately, then sync the guild."])
    end
end

local function showSetup()
    if uiInCombat() then return end
    if not player then return end
    local class = roster[player] and roster[player].class
    if not class and UnitClass then
        local _, classFile = UnitClass("player")
        class = classFile
    end
    if not setupDialog then
        local dialog = CreateFrame("Frame", "ForeverGuildSetupWindow", UIParent, "PortraitFrameTemplate")
        setupDialog = dialog
        dialog:SetSize(500, 566)
        dialog:SetPoint("CENTER")
        dialog:SetFrameStrata("FULLSCREEN_DIALOG")
        dialog:SetClampedToScreen(true)
        dialog:SetTitle(L["ForeverGuild · Character setup"])
        dialog:SetPortraitToAsset(addonIcon)
        table.insert(UISpecialFrames, "ForeverGuildSetupWindow")

        local body = panel(dialog)
        body:SetPoint("TOPLEFT", 12, -47)
        body:SetPoint("BOTTOMRIGHT", -12, 12)
        dialog.character = heading(body, "", 17, -17)
        local subtitle = body:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        subtitle:SetPoint("TOPLEFT", 17, -39)
        subtitle:SetPoint("RIGHT", -17, 0)
        subtitle:SetJustifyH("LEFT")
        subtitle:SetText(L["Choose your roles and current specialization for the guild roster."])
        dialog.roles, dialog.specs = {}, {}
        for index, role in ipairs(roles) do
            local x = (476 - 64) / 2 + (index - 2) * 105
            local check = roleControl(body, role, x, -63)
            check:SetScript("OnClick", function(self)
                local checked = self:GetChecked() and true or false
                if checked ~= hasRole(setupMask, role.bit) then
                    setupMask = setupMask + (checked and role.bit or -role.bit)
                end
                self:Select(checked)
            end)
            dialog.roles[index] = check
        end
        heading(body, L["Specialization"], 17, -128)
        for index = 1, 3 do
            local choice = index
            local control = talentCard(body, 143, 16 + (index - 1) * 148, -147, function()
                setupSpec = setupSpec == choice and 0 or choice
                for i, specButton in ipairs(dialog.specs) do specButton:Select(setupSpec == i) end
            end)
                dialog.specs[index] = control
        end
        -- Tour target: role and specialization choice.
        dialog.choiceArea = CreateFrame("Frame", nil, body)
        dialog.choiceArea:SetPoint("TOPLEFT", 6, -56)
        dialog.choiceArea:SetPoint("BOTTOMRIGHT", body, "TOPRIGHT", -6, -258)
        dialog.professionArea = CreateFrame("Frame", nil, body)
        dialog.professionArea:SetPoint("TOPLEFT", 0, -331)
        dialog.professionArea:SetPoint("BOTTOMRIGHT", 0, 45)
        dialog.professionButtons = {}
        dialog.scan = button(body, L["Scan professions"], 210, 16, -267, function()
            prepareProfessionButtons(dialog)
        end)
        dialog.sync = button(body, L["Sync guild"], 210, 238, -267, function()
            if requestSync() then
                dialog.status:SetText(L["Guild sync requested."])
            else
                schedulePublish(math.max(1, 4 - (GetTime() - lastPublish)))
                dialog.status:SetText(L["Profession data queued for publication."])
            end
        end)
        dialog.status = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        dialog.status:SetPoint("TOPLEFT", 17, -301)
        dialog.status:SetPoint("RIGHT", -17, 0)
        dialog.status:SetJustifyH("LEFT")
        dialog.save = button(body, L["Save"], 112, 347, -472, function()
            editMember(player, setupMask, setupSpec)
            refresh()
            dialog:Hide()
        end)
        button(body, L["Later"], 100, 240, -472, function() dialog:Hide() end)
    end
    setupMask, setupSpec = memberMask(player), ownSpec(player)
    setupDialog.character:SetText(roster[player] and roster[player].displayName or player:match("^[^-]+"))
    for index, check in ipairs(setupDialog.roles) do check:Select(hasRole(setupMask, roles[index].bit)) end
    for index, control in ipairs(setupDialog.specs) do
        local label = specName(class, index)
        control:SetShown(label ~= nil)
        control:SetTitle(label or "")
        if label then control:SetTalentArt(specializationArt(class, index, true)) end
        control:Select(setupSpec == index)
    end
    setupDialog.status:SetText("")
    setupDialog.scan:SetEnabled(database ~= nil)
    setupDialog.sync:SetEnabled(database ~= nil and registered == true)
    setupDialog.save:SetEnabled(canEditMember(player))
    setupDialog:Show()
end

local function maybeShowSetup()
    if not UIParent or not preference("setupPrompt") or not canEditMember(player) or ForeverGuildSetupShown
        or (InCombatLockdown and InCombatLockdown()) then return end
    if memberMask(player) ~= 0 or ownSpec(player) ~= 0 then return end
    showSetup()
    ForeverGuildSetupShown = true
end

local function showSettings(pageId)
    if uiInCombat() then return end
    local S = addon.settingsUI
    local function setPreference(key, value)
        ForeverGuildSettings = ForeverGuildSettings or {}
        ForeverGuildSettings[key] = value
    end
    -- Registered once; all keys are the existing ones, so saved settings stay as they are.
    if not settingsWindow then
        settingsWindow = true
        local function check(page, key, label, desc, scope, extra)
            local entry = { page = page, kind = "check", label = label, desc = desc, scope = scope or "account",
                get = function() return preference(key) end, set = function(value) setPreference(key, value) end, default = true }
            for field, value in pairs(extra or {}) do entry[field] = value end
            S.add(entry)
        end
        S.page("ui", "general", "User interface")
        check("ui", "minimap", L["Show minimap icon"], L["Left-click opens ForeverGuild. Right-click opens the diagnostic export."],
            "account", { set = function(value)
                setPreference("minimap", value)
                if minimapIcon then minimapIcon:SetShown(value) end
            end })
        local tabs = { { "professions", L["Guild professions"] }, { "roster", L["Guild roster"] },
            { "orders", L["Crafting orders"] }, { "board", L["Bulletin board"] } }
        if guildBank then tabs[#tabs + 1] = { "bank", L["Guild bank"] } end
        S.add({ page = "ui", kind = "choice", label = L["Default view when opening"], scope = "account", default = "last",
            desc = L["Which page ForeverGuild shows when the window opens."],
            options = function()
                local options = { { "last", L["Last used page"] } }
                for _, tab in ipairs(tabs) do options[#options + 1] = tab end
                return options
            end, get = function() return ForeverGuildSettings and ForeverGuildSettings.startTab or "last" end,
            set = function(value) setPreference("startTab", value ~= "last" and value or nil) end })
        S.add({ page = "ui", kind = "choice", label = L["Window scale"], scope = "account", default = 100,
            desc = L["Size of the ForeverGuild main window."],
            options = function() return { { 80, "80 %" }, { 90, "90 %" }, { 100, "100 %" }, { 110, "110 %" }, { 120, "120 %" } } end,
            get = function() return ForeverGuildSettings and ForeverGuildSettings.windowScale or 100 end,
            set = function(value)
                setPreference("windowScale", value ~= 100 and value or nil)
                if window then window:SetScale(value / 100) end
            end })

        S.page("character", "general", "Character profile")
        S.add({ page = "character", kind = "button", label = L["Character setup"], buttonLabel = L["Open character setup"],
            scope = "character", desc = L["Roles and specialization of this character. Guild masters and officers can edit them for other members."],
            action = function() showSetup() end })
        check("character", "setupPrompt", L["First-login setup prompt"],
            L["Shown once for a character without roles or a specialization."])

        S.page("behavior", "general", "Behavior")
        check("behavior", "guildShortcut", L["Guild button opens ForeverGuild"],
            L["Opens ForeverGuild from the guild icon on the WoW menu bar."], "account", {
                get = function() return ForeverGuildSettings and ForeverGuildSettings.guildShortcut == true end,
                set = function(value) setPreference("guildShortcut", value); updateGuildShortcut() end, default = false })

        addon.twinks.registerSettings(S, L)

        S.page("professions", "guild", "Guild professions")
        S.add({ page = "professions", kind = "check", label = L["Open professions automatically"], scope = "character",
            desc = L["Optional per character. WoW may block automatic opening."], default = false,
            get = function() return ForeverGuildBackgroundScan == true end,
            set = function(value)
                ForeverGuildBackgroundScan = value
                if value then queueBackgroundScan(.5) elseif backgroundScan then backgroundScan.ids = {} end
            end })
        S.add({ page = "professions", kind = "choice", label = L["Default view of guild professions"], scope = "account",
            default = "recipes", desc = L["By recipe: guild-wide search. By crafter: the previous overview."],
            options = function() return { { "recipes", L["By recipe"] }, { "crafters", L["By crafter"] } } end,
            get = function() return ForeverGuildSettings and ForeverGuildSettings.professionView or "recipes" end,
            set = function(value) setPreference("professionView", value) end })
        S.add({ page = "professions", kind = "custom", label = L["Attribute weights"], scope = "account",
            desc = L["Your own weights for the “Value” column and the comparison filter. Example values are no proven best-in-slot weights; set and fill only what fits your character."],
            info = L["Score = sum of attribute × weight. Weapon speed, set bonuses, special effects and enchantments are not included, so the score is a decision aid, not a damage simulation."],
            keywords = "gewichtung weights score wertung",
            build = function(container, entry)
                entry.boxes = {}
                for index, attribute in ipairs(addon.itemStats.attributes) do
                    local column, row = (index - 1) % 3, math.floor((index - 1) / 3)
                    local label = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                    label:SetPoint("TOPLEFT", column * 170, -row * 24 - 4)
                    label:SetWidth(108)
                    label:SetJustifyH("LEFT")
                    label:SetText(addon.itemStats.label(attribute.id))
                    local box = CreateFrame("EditBox", nil, container, "InputBoxTemplate")
                    box:SetSize(40, 18)
                    box:SetPoint("TOPLEFT", column * 170 + 114, -row * 24)
                    box:SetAutoFocus(false)
                    box:SetMaxLetters(5)
                    box:SetScript("OnEscapePressed", box.ClearFocus)
                    box:SetScript("OnTextChanged", function(self, user)
                        if not user then return end
                        local value = tonumber((self:GetText():gsub(",", ".")))
                        ForeverGuildSettings = ForeverGuildSettings or {}
                        ForeverGuildSettings.statWeights = ForeverGuildSettings.statWeights or {}
                        ForeverGuildSettings.statWeights[attribute.id] = value ~= 0 and value or nil
                    end)
                    entry.boxes[attribute.id] = box
                end
            end,
            height = function() return math.ceil(#addon.itemStats.attributes / 3) * 24 + 4 end,
            refresh = function(entry)
                local weights = addon.itemStats.weights()
                for id, box in pairs(entry.boxes) do
                    if not box:HasFocus() then box:SetText(weights[id] and tostring(weights[id]) or "") end
                end
            end })

        if guildBank then
            S.page("bank", "guild", "Guild bank")
            check("bank", "bankAutoRequest", L["Request guild snapshot automatically"],
                L["Requests the latest shared stock when ForeverGuild or the bank tab opens."])
            check("bank", "bankShare", L["Share bank stock automatically"],
                L["Shares scanned tabs and the balance with the entire guild."], "account", {
                    info = L["Sharing includes tabs that only certain ranks can view directly in WoW."],
                    set = function(value)
                        setPreference("bankShare", value)
                        guildBank.beginScan()
                    end })
            S.add({ page = "bank", kind = "button", label = L["Request guild snapshot"], scope = "guild",
                desc = L["Asks online members with ForeverGuild for their latest bank snapshot."],
                action = function() requestBankSnapshot() end })
        end
        local market = addon.marketContext()
        addon.marketUI.registerSettings(S, market)
        addon.notices.registerSettings(S)
        addon.eventsUI.registerSettings(S, addon.eventContext())
        addon.bankUI.registerSettings(S, addon.bankContext())
        S.page("partners", "guild", "Partner guilds")
        S.add({ page = "partners", kind = "button", label = L["Guild management"], buttonLabel = L["Open partner guilds"],
            scope = "master", desc = L["Connections with partner guilds are set up by the guild master under Guild management."],
            enabled = function() return addon.partnerMaster() and true or false end,
            action = function() addon.openMainTab("admin") end })

        S.page("sync", "system", "Synchronization")
        check("sync", "periodicSync", L["Periodic guild sync"], L["Requests updated guild data about every five minutes."])
        S.add({ page = "sync", kind = "button", label = L["Sync now"], scope = "guild",
            desc = L["Opening a profession normally captures its recipes. Received profiles remain available locally."],
            action = function()
                local requested = requestSync()
                if database and registered then
                    print("ForeverGuild · " .. (requested and L["Guild sync requested."] or L["A sync was requested less than 20 seconds ago."]))
                else
                    print("ForeverGuild · " .. L["The guild channel is currently unavailable."])
                end
            end })

        S.page("diagnostics", "system", "Diagnostics")
        S.add({ page = "diagnostics", kind = "custom", label = L["Info and diagnostics"], scope = "character",
            desc = L["The diagnostic log retains up to 400 events per character. Copy the export when troubleshooting."],
            build = function(container, entry)
                entry.state = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                entry.state:SetPoint("TOPLEFT")
                entry.state:SetJustifyH("LEFT")
            end,
            height = function() return 46 end,
            refresh = function(entry)
                local profiles = 0
                for _ in pairs(database or {}) do profiles = profiles + 1 end
                entry.state:SetText((L["Version %s\nReceived profession profiles: %d\nDiagnostic entries: %d"]):format(
                    addonVersion, profiles, #(ForeverGuildDiagnostics or {})))
            end })
        S.add({ page = "diagnostics", kind = "button", label = L["Export diagnostics"], scope = "character",
            action = function() showDiagnostics() end })

        S.page("tour", "help", "Introduction tour")
        S.add({ page = "tour", kind = "button", label = L["Introduction tour"], buttonLabel = L["Start tour"], scope = "account",
            desc = L["A guided tour through the ForeverGuild window. It does not create orders or change guild data."],
            action = function() addon.tour.start(addon.tourContext(), 1) end })
        S.add({ page = "tour", kind = "button", label = L["Continue tour"], buttonLabel = L["Continue tour"], scope = "account",
            desc = L["Continues where you left the tour."],
            enabled = function() return addon.tour.resumable() end,
            action = function() addon.tour.start(addon.tourContext()) end })
        S.page("help", "help", "Help")
        S.add({ page = "help", kind = "button", label = L["Help"], buttonLabel = L["Open help"], scope = "account",
            desc = L["The in-game guide with all ForeverGuild pages."], action = function() addon.openMainTab("help") end })
        S.add({ page = "help", kind = "text", label = L["Commands"], scope = "account",
            desc = L["Commands: /fguild · /fguild setup · /fguild settings"] })
        S.page("changelog", "help", "What's new")
        S.add({ page = "changelog", kind = "text", label = "ForeverGuild " .. addonVersion, scope = "account",
            desc = L["CHANGELOG_CURRENT"] })
    end
    S.toggle(addon.settingsContext(), pageId)
end

function addon.settingsContext()
    return { inCombat = uiInCombat, icon = addonIcon, panel = panel, contrastPanel = contrastPanel, button = button,
        version = addonVersion, market = addon.marketContext() }
end
addon.showSettings = function(pageId) showSettings(pageId) end

local function resizeMainWindow()
    if not window then return end
    local width, height = UIParent:GetSize()
    window:SetSize(math.min(1248, math.max(960, width - 96)),
        math.min(767, math.max(590, height - 24)))
end

local function guildAPI(method, legacy)
    return (C_GuildInfo and C_GuildInfo[method]) or (legacy and _G[legacy])
end

local function guildPermission(method)
    local check = guildAPI(method, method)
    if not check then return false end
    local ok, allowed = pcall(check)
    return ok and (allowed == true or allowed == 1)
end

local function readGuildNote(memberKey, officerNote)
    if not guildKey or guildIdentity() ~= guildKey or not memberKey
        or not GetNumGuildMembers or not GetGuildRosterInfo then return end
    if officerNote and not guildPermission("CanViewOfficerNote") then return end
    for index = 1, GetNumGuildMembers() do
        local name, _, _, _, _, _, public, private, _, _, _, _, _, _, _, _, guid = GetGuildRosterInfo(index)
        if type(name) == "string" and fullName(name) == memberKey then
            return (officerNote and (private or "") or (public or "")), index, guid
        end
    end
end

local function openNativeGuild()
    local native = _G.GuildMicroButton or _G.CommunitiesMicroButton
    if native and native.Click then
        native:Click()
        return true
    end
    local open = _G.ToggleGuildFrame or _G.ToggleCommunitiesFrame
    if open then open(); return true end
    return false
end

local function writeGuildField(kind, target, value)
    if not guildKey or guildIdentity() ~= guildKey then return false end
    if kind == "motd" then
        local action = guildAPI("SetMOTD", "GuildSetMOTD")
        if action and guildPermission("CanEditMOTD") then return action(value) ~= false end
        return false
    end
    local isOfficer = kind == "officer"
    local permission = isOfficer and "CanEditOfficerNote" or "CanEditPublicNote"
    if not guildPermission(permission) then return false end
    local _, index, guid = readGuildNote(target, isOfficer)
    if not index then return false end
    if guid and C_GuildInfo and C_GuildInfo.SetNote then
        return C_GuildInfo.SetNote(guid, value, not isOfficer) ~= false
    end
    local action = isOfficer and _G.GuildRosterSetOfficerNote or not isOfficer and _G.GuildRosterSetPublicNote
    if action then return action(index, value) ~= false end
    return false
end

local function buildGuildAdmin()
    local admin = panel(window, 0)
    window.admin = admin
    admin:SetPoint("TOPLEFT", 14, -46)
    admin:SetPoint("BOTTOMRIGHT", -14, 13)
    pageBackdrop(admin, "GuildAdministration", 1.5, .88)
    local members = contrastPanel(admin)
    members:SetPoint("TOPLEFT", 17, -51)
    members:SetPoint("BOTTOMLEFT", 17, 17)
    members:SetWidth(252)
    heading(admin, L["Guild management"], 16, -16)
    local direct = button(admin, L["Open WoW guild management"], 235, 0, 0, function()
        local ok, opened = pcall(openNativeGuild)
        if ok and opened then window:Hide()
        else admin.status:SetText(L["Could not open the WoW guild window."]) end
    end)
    direct:ClearAllPoints()
    direct:SetPoint("TOPRIGHT", -14, -10)

    local filter = CreateFrame("EditBox", nil, members, "InputBoxTemplate")
    filter:SetSize(218, 25)
    filter:SetPoint("TOPLEFT", 15, -12)
    filter:SetAutoFocus(false)
    filter:SetScript("OnEscapePressed", filter.ClearFocus)
    local renderMembers = list(members, 8, -46, -26, 9, 218, 23)
    local content = contrastPanel(admin)
    content:SetPoint("TOPLEFT", members, "TOPRIGHT", 8, 0)
    content:SetPoint("BOTTOMRIGHT", -17, 17)
    admin.status = heading(content, "", 14, -324)
    local subject = heading(content, "", 14, -130)
    local selection, previous, previousGuild
    local function editor(title, y, kind, limit)
        heading(content, title, 14, y)
        local input = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
        input:SetPoint("TOPLEFT", 19, y - 24)
        input:SetPoint("TOPRIGHT", -145, y - 24)
        input:SetHeight(27)
        input:SetMaxBytes(limit)
        input:SetAutoFocus(false)
        input:SetScript("OnEscapePressed", input.ClearFocus)
        local save = button(content, L["Save"], 110, 0, 0, function()
            local target = selection
            admin.lastEdit = GetTime()
            admin.blockedEdit = false
            local ok, sent = pcall(writeGuildField, kind, target, input:GetText())
            if admin.blockedEdit then return end
            if not ok or not sent then
                admin.status:SetText(L["Unable to edit. Use the WoW guild window."])
                diagnose("WARN", "guild admin", kind .. " update rejected")
            else
                admin.status:SetText(L["Change submitted to WoW."])
                diagnose("INFO", "guild admin", kind .. " update requested")
                input:ClearFocus()
            end
        end)
        save:ClearAllPoints()
        save:SetPoint("LEFT", input, "RIGHT", 12, 0)
        return { input = input, button = save }
    end
    local motd = editor(L["Guild message of the day"], -15, "motd", 128)
    local public = editor(L["Public note"], -161, "public", 31)
    local officer = editor(L["Officer note"], -238, "officer", 31)
    local function setEditor(slot, value, editable, reset)
        if reset or not editable then slot.input:ClearFocus() end
        if not slot.input:HasFocus() then slot.input:SetText(value or "") end
        slot.input:EnableMouse(editable)
        slot.button:SetEnabled(editable)
    end

    local rights = addon.buildBoardRights(admin)
    local partners = addon.buildGuildPartners(admin)
    local adminTab = 1
    local tabs = {}
    for index, caption in ipairs({L["Overview"], L["Roles & permissions"], L["Partner guilds"]}) do
        local tab = CreateFrame("Button", nil, admin)
        tab:SetSize(145, 31)
        tab:SetPoint("TOPLEFT", 177 + (index-1)*147, -8)
        local texture = tab:CreateTexture(nil, "BACKGROUND")
        texture:SetAllPoints()
        local label = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("CENTER")
        label:SetText(caption)
        tab:SetScript("OnClick", function()
            adminTab = index
            window.refreshAdmin()
        end)
        tabs[index] = function(active)
            texture:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\BoardHeaderTab" .. (active and "Active" or "Idle"))
            label:SetTextColor(active and 1 or .83, active and .85 or .74, active and .50 or .61)
        end
    end

    -- Opens the guild management overview with a member selected (member context menu).
    window.adminSelect = function(name)
        selection = name
        adminTab = 1
        activeTab = "admin"
        refresh()
    end
    window.refreshAdmin = function()
        for index, selectTab in ipairs(tabs) do selectTab(index == adminTab) end
        members:SetShown(adminTab == 1)
        content:SetShown(adminTab == 1)
        direct:SetShown(adminTab == 1)
        rights:SetShown(adminTab == 2)
        partners:SetShown(adminTab == 3)
        if adminTab == 2 then rights.load(); return end
        if adminTab == 3 then partners.load(); return end
        local changedGuild = previousGuild ~= guildKey
        if changedGuild then
            selection, previous = nil, nil
            previousGuild = guildKey
            admin.status:SetText("")
        end
        local query, names, rows = utf8Lower(filter:GetText()), {}, {}
        for name, member in pairs(roster) do
            if utf8Lower(member.displayName):find(query, 1, true) then names[#names + 1] = name end
        end
        table.sort(names)
        if not selection or not roster[selection] then selection = names[1] end
        for _, name in ipairs(names) do
            local member = roster[name]
            rows[#rows + 1] = { text = member.displayName, selected = selection == name, action = function()
                selection = name
                admin.status:SetText("")
                window.refreshAdmin()
            end }
        end
        renderMembers(rows)
        local getMOTD = guildAPI("GetMOTD", "GetGuildRosterMOTD")
        local selected = selection and roster[selection]
        local reset = previous ~= selection or changedGuild
        previous = selection
        subject:SetText(selected and selected.displayName or (L["No member selected"]))
        local publicText, publicIndex, publicGuid = readGuildNote(selection, false)
        local officerText, officerIndex, officerGuid = readGuildNote(selection, true)
        local setNote = C_GuildInfo and C_GuildInfo.SetNote
        setEditor(motd, database and getMOTD and getMOTD(),
            database ~= nil and guildAPI("SetMOTD", "GuildSetMOTD") ~= nil and guildPermission("CanEditMOTD"), changedGuild)
        setEditor(public, publicText, publicIndex ~= nil and guildPermission("CanEditPublicNote")
            and ((publicGuid ~= nil and setNote ~= nil) or _G.GuildRosterSetPublicNote ~= nil), reset)
        setEditor(officer, officerText, officerIndex ~= nil and guildPermission("CanEditOfficerNote")
            and ((officerGuid ~= nil and setNote ~= nil) or _G.GuildRosterSetOfficerNote ~= nil), reset)
    end
    filter:SetScript("OnTextChanged", window.refreshAdmin)
end

local function materialRows(recipe, quantity)
    if not recipe then return {} end
    local materials = orderBook.materials(recipe)
    if not materials then
        return {{ text = L["Materials are unavailable. Check with the crafter."] }}
    end
    if #materials == 0 then
        return {{ text = L["No required materials listed."] }}
    end
    local getName = C_Item and C_Item.GetItemNameByID
    local rows = {}
    for _, slot in ipairs(materials) do
        for index, id in ipairs(slot.items) do
            recipeItemDetails(id)
            local cached = itemDetails[id]
            local name = (cached and cached.name) or (getName and getName(id)) or ("Item #" .. id)
            local alternative = index > 1 and (L["   or "]) or ""
            rows[#rows + 1] = { itemID = id, text = ("%s%d × %s"):format(alternative, slot.count * quantity, name) }
        end
    end
    return rows
end

local function orderText(parent, x, y, right)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("TOPLEFT", x, y)
    label:SetPoint("RIGHT", -right, 0)
    label:SetJustifyH("LEFT")
    label:SetSpacing(4)
    return label
end

local function sendOrderMessage(target, message)
    if not orderChannel or not database or guildKey ~= guildIdentity() then return false end
    -- WoW enforces guild membership for the transport. Targeted packets are
    -- routed by the receiving addon, never sent as cross-guild whispers.
    if target then
        local member = roster[roleMemberKey(target)]
        if not member or not member.online then return false end
        message = "T:" .. member.target .. ":" .. message
    end
    if #message > 255 then return false end
    local ok, result = pcall(chat.SendAddonMessage, orderBook.prefix, message, "GUILD")
    local success = Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.Success or 0
    return ok and (result == nil or result == success or result == true)
end

local function broadcastOrder(message)
    return sendOrderMessage(nil, message)
end

local function orderClock()
    return GetServerTime and GetServerTime() or time()
end

function addon.boardPolicySend(packet)
    if not orderChannel or not database or guildKey ~= guildIdentity() then return end
    local member = roster[player]
    if addon.boardRights.receive(guildKey, player, packet, member and member.rankIndex == 0,
        function(kind) return addon.boardMayModerate(kind) end, orderClock()) then
        broadcastOrder(packet)
        queueRefresh()
        return true
    end
end

function addon.boardSetHidden(kind, owner, token, hide)
    if not addon.boardMayModerate(kind) or not guildKey then return end
    local previous = addon.boardRights.store(guildKey).hidden[kind .. "/" .. owner .. "/" .. token]
    local revision = math.max(orderClock() * 1000, (previous and previous.revision or 0) + 1)
    return addon.boardPolicySend(("P:Y:%s:%s:%.0f:%d:%s"):format(kind, token, revision, hide and 1 or 0, owner))
end

function addon.boardModerate(kind, owner, token)
    return addon.boardSetHidden(kind, owner, token, true)
end

function addon.boardRestore(kind, owner, token)
    return addon.boardSetHidden(kind, owner, token, false)
end

function addon.buildBoardRights(admin)
    local body = contrastPanel(admin)
    body:SetPoint("TOPLEFT", 17, -51)
    body:SetPoint("BOTTOMRIGHT", -17, 17)
    admin.rights = body
        local rolesList = { L["Member defaults"], L["Board moderators"], L["Dungeon planners"], L["Order moderators"] }
        local roleDescriptions = { L["This profile applies to every guild member. Assigned roles add to these permissions."], L["For members who oversee crafting orders, dungeon events and announcements on the bulletin board."], L["For members who organize dungeon events and moderate other members’ events when needed."], L["For members who oversee open crafting orders on the bulletin board. Direct orders are separate."] }
        local role, selected = 1, nil
        local filters, permissions, assignments = {}, {}, {}
        heading(body, L["Role profile"], 16, -18)
        local rolePanel = contrastPanel(body)
        rolePanel:SetPoint("TOPLEFT", 14, -41)
        rolePanel:SetSize(218, 223)
        heading(body, L["Permissions"], 253, -18)
        heading(body, L["Guild members"], 558, -18)
        local function actionButton(label, width, x, y, callback)
            local control = CreateFrame("Button", nil, body, "BackdropTemplate")
            control:SetSize(width, 27)
            control:SetPoint("TOPLEFT", x, y)
            control:SetBackdrop({bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10})
            control:SetBackdropColor(.16, .11, .07, 1)
            control:SetBackdropBorderColor(.57, .41, .24, 1)
            control:SetNormalFontObject(GameFontNormal)
            control:SetDisabledFontObject(GameFontDisable)
            control:SetHighlightFontObject(GameFontHighlight)
            control:SetText(label)
            control:SetScript("OnClick", callback)
            return control
        end
        for idx, caption in ipairs(rolesList) do
            filters[idx] = actionButton(caption, 178, 21, -50 - (idx-1)*43, function()
                role = idx
                body.load()
            end)
            local help = CreateFrame("Button", nil, body)
            help:SetSize(18, 22)
            help:SetPoint("LEFT", filters[idx], "RIGHT", 2, 0)
            local mark = help:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
            mark:SetPoint("CENTER")
            mark:SetText("!")
            mark:SetTextColor(1, .82, 0)
            help:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
                GameTooltip:SetText(caption)
                GameTooltip:AddLine(roleDescriptions[idx], 1, 1, 1, true)
                local mask = guildKey and addon.boardRights.mask(guildKey, idx) or 0
                GameTooltip:AddLine(L["Currently enabled for this role"], 1, .82, 0, true)
                local any
                for _, entry in ipairs(addon.boardRights.labels) do
                    local flag = addon.boardRights.flags[entry[1]]
                    if math.floor(mask / flag) % 2 == 1 then
                        GameTooltip:AddLine(entry[de and 2 or 3], .85, .85, .85, true)
                        any = true
                    end
                end
                if not any then GameTooltip:AddLine(L["None"], .8, .8, .8) end
                GameTooltip:Show()
            end)
            help:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        for idx, entry in ipairs(addon.boardRights.labels) do
            local check = CreateFrame("CheckButton", nil, body, "UICheckButtonTemplate")
            check:SetPoint("TOPLEFT", 251, -41 - (idx-1)*30)
            heading(body, entry[de and 2 or 3], 281, -49 - (idx-1)*30)
            permissions[idx] = check
        end
        local function revision(previous)
            return math.max(orderClock()*1000, (previous and previous.revision or 0) + 1)
        end
        local function master()
            return roster[player] and roster[player].rankIndex == 0 and guildKey == guildIdentity() and orderChannel
        end
        local saveRole = actionButton(L["Save role permissions"], 175, 253, -237, function()
            if not master() then return end
            local mask = 0
            for idx, check in ipairs(permissions) do
                if check:GetChecked() then mask = mask + addon.boardRights.flags[addon.boardRights.labels[idx][1]] end
            end
            local previous = addon.boardRights.store(guildKey).roles[role]
            addon.boardPolicySend(("P:R:%d:%d:%.0f"):format(role, mask, revision(previous)))
            body.load()
        end)
        local function rankNames()
            local names, highest = {}, 0
            for _, member in pairs(roster) do
                if member.rankIndex then
                    names[member.rankIndex] = names[member.rankIndex] or member.rank
                    highest = math.max(highest, member.rankIndex)
                end
            end
            return names, highest
        end
        local officerButton = actionButton("", 196, 21, -226, function()
            if not master() then return end
            local _, highest = rankNames()
            local current = addon.boardRights.officerRank(guildKey) or 0
            local nextValue = current + 1
            if nextValue >= highest then nextValue = 0 end
            local previous = addon.boardRights.store(guildKey).officer
            addon.boardPolicySend(("P:O:%d:%.0f"):format(nextValue, revision(previous)))
            body.load()
        end)
        officerButton:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
            GameTooltip:SetText(L["Officer ranks"])
            GameTooltip:AddLine(L["Sets which guild ranks count as officers. “Automatic” detects ranks named Officer."], 1, 1, 1, true)
            GameTooltip:Show()
        end)
        officerButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
        local members = contrastPanel(body)
        members:SetPoint("TOPLEFT", 555, -41)
        members:SetPoint("BOTTOMRIGHT", -14, 99)
        local render = list(members, 7, -7, -28, 8, 302, 22)
        for idx = 2, 4 do
            local check = CreateFrame("CheckButton", nil, body, "UICheckButtonTemplate")
            check:SetPoint("BOTTOMLEFT", 12+(idx-2)*209, 53)
            heading(check, rolesList[idx], 28, -9)
            assignments[idx] = check
        end
        local feedback = orderText(body, 17, -292, 14)
        local saveMember = actionButton(L["Save assignment"], 175, 0, 0, function()
            if not master() or not roster[selected] then return end
            local mask = 0
            for idx, check in pairs(assignments) do if check:GetChecked() then mask = mask + 2^(idx-2) end end
            local previous = addon.boardRights.store(guildKey).members[selected]
            addon.boardPolicySend(("P:M:%d:%.0f:%s"):format(mask, revision(previous), selected))
            body.load()
        end)
        saveMember:ClearAllPoints()
        saveMember:SetPoint("BOTTOMRIGHT", -15, 14)
        body.load = function()
            if not guildKey then return end
            local editable = not not master()
            local mask = addon.boardRights.mask(guildKey, role)
            for idx, check in ipairs(permissions) do
                local flag = addon.boardRights.flags[addon.boardRights.labels[idx][1]]
                check:SetChecked(math.floor(mask/flag)%2 == 1)
                check:SetEnabled(editable)
            end
            for idx, control in ipairs(filters) do
                local active = idx == role
                control:SetBackdropColor(active and .28 or .12, active and .18 or .08, active and .09 or .05, 1)
                control:SetBackdropBorderColor(active and .88 or .44, active and .62 or .30, .19, 1)
            end
            local keys, rows = {}, {}
            for key in pairs(roster) do keys[#keys+1] = key end
            table.sort(keys, function(a,b) return roster[a].displayName < roster[b].displayName end)
            if not roster[selected] then selected = keys[1] end
            for _, key in ipairs(keys) do
                rows[#rows+1] = {text = roster[key].displayName, selected = selected == key,
                    action = function() selected = key; body.load() end}
            end
            render(rows)
            local assigned = selected and addon.boardRights.memberMask(guildKey, selected) or 0
            for idx, check in pairs(assignments) do
                check:SetChecked(math.floor(assigned/(2^(idx-2)))%2 == 1)
                check:SetEnabled(editable and selected ~= nil)
            end
            saveMember:SetEnabled(editable and selected ~= nil)
            saveRole:SetEnabled(editable)
            local limit = addon.boardRights.officerRank(guildKey)
            local names = rankNames()
            officerButton:SetText(limit and ((L["Officers: up to %s"]):format(names[limit] or ("#" .. limit)))
                or (L["Officers: automatic"]))
            officerButton:SetEnabled(editable)
            local text = editable and (L["Select a member and assign roles below."])
                or (L["The guild master can edit permissions."])
            -- Officers may publish announcements only until the base profile is saved once;
            -- make that implicit rule visible instead of letting it change silently.
            local baseSaved = addon.boardRights.store(guildKey).roles[1] ~= nil
            local baseNews = math.floor(addon.boardRights.mask(guildKey, 1) / addon.boardRights.flags.news) % 2 == 1
            if not baseSaved then
                text = text .. "\n" .. (L["Officers may publish announcements until the member defaults are saved once."])
            elseif not baseNews then
                text = text .. "\n" .. (L["Officers no longer have their own announcement right – assign a role if needed."])
            end
            feedback:SetText(text)
        end
    body:Hide()
    return body
end

function addon.partnerMaster()
    return guildKey and guildKey == guildIdentity() and roster[player] and roster[player].rankIndex == 0
end

-- The character that handles partner messages: the guild master, or a relay the guild
-- master chose (e.g. a twink on the same account, which shares the saved partner data).
function addon.partnerRelay()
    local state = guildKey and addon.guildPartners.store(guildKey)
    return state and state.relay or player
end

function addon.partnerActive()
    if not guildKey or guildKey ~= guildIdentity() or not roster[player] then return false end
    if roster[player].rankIndex == 0 then return true end
    local relay = addon.guildPartners.store(guildKey).relay
    return relay ~= nil and utf8Lower(fullName(relay)) == utf8Lower(player)
end

addon.partnerProbedAt = {}
function addon.sendPartnerMessage(target, packet)
    if not addon.partnerActive() or not orderChannel or not chat or not chat.SendAddonMessage then return false end
    addon.partnerProbedAt[utf8Lower(target)] = GetTime()
    local ok, result = pcall(chat.SendAddonMessage, orderBook.prefix, packet, "WHISPER", target)
    local success = Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.Success or 0
    return ok and (result == nil or result == true or result == success)
end

do
    local addFilter = ChatFrame_AddMessageEventFilter or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
    local format = ERR_CHAT_PLAYER_NOT_FOUND_S
    if addFilter and format then
        local pattern = "^" .. (format:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%%%s", "(.+)")) .. "$"
        addFilter("CHAT_MSG_SYSTEM", function(_, _, message)
            local name = type(message) == "string" and message:match(pattern)
            local probed = name and (addon.partnerProbedAt[utf8Lower(name)] or addon.partnerProbedAt[utf8Lower(fullName(name))])
            return probed ~= nil and GetTime() - probed < 5
        end)
    end
end

function addon.buildGuildPartners(admin)
    local pane = contrastPanel(admin)
    pane:SetPoint("TOPLEFT", 17, -51)
    pane:SetPoint("BOTTOMRIGHT", -17, 17)
    local left = contrastPanel(pane)
    left:SetPoint("TOPLEFT", 10, -10)
    left:SetPoint("BOTTOMLEFT", 10, 10)
    left:SetWidth(290)
    heading(left, L["Partner guilds"], 13, -12)
    local render = list(left, 8, -43, -26, 8, 250, 26)
    local right = contrastPanel(pane)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 10, 0)
    right:SetPoint("BOTTOMRIGHT", -10, 10)

    local function input(y, caption)
        heading(right, caption, 14, y)
        local box = CreateFrame("EditBox", nil, right, "InputBoxTemplate")
        box:SetPoint("TOPLEFT", 19, y - 23)
        box:SetPoint("TOPRIGHT", -18, y - 23)
        box:SetHeight(26)
        box:SetAutoFocus(false)
        box:SetMaxBytes(235)
        box:SetScript("OnEscapePressed", box.ClearFocus)
        return box
    end
    local ownID = orderText(right, 14, -13, 14)
    local code = input(-42, L["Your connection code · Ctrl+C to copy"])
    local incoming = input(-110, L["Other guild’s connection code"])
    local preview = orderText(right, 14, -180, 14)
    local status = orderText(right, 14, -276, 14)
    local relayInput = input(-318, L["Relay (guild master or a twink on this account)"])
    relayInput:SetPoint("TOPRIGHT", -150, -341)
    local relaySave = button(right, L["Apply"], 120, 0, 0, function()
        if not addon.partnerMaster() then return end
        local name = relayInput:GetText():match("^%s*(.-)%s*$")
        addon.guildPartners.store(guildKey).relay = name ~= "" and fullName(name) or nil
        relayInput:ClearFocus()
        pane.load()
    end)
    relaySave:ClearAllPoints()
    relaySave:SetPoint("LEFT", relayInput, "RIGHT", 10, 0)
    local selected
    local function describe(peer, now)
        local state = addon.guildPartners.status(peer, now)
        local seen = peer.lastSeen and date("%d.%m. %H:%M", peer.lastSeen)
        local suffix = seen and ((L[" · last seen "]) .. seen) or ""
        if state == "disconnected" then return L["Disconnected"] end
        if state == "waiting" then return L["Waiting for the other guild"] end
        if state == "inactive" then return (L["Inactive"]) .. suffix end
        if state == "unreachable" then return (L["Confirmed · Relay unavailable"]) .. suffix end
        return L["Connected"]
    end
    local confirm = button(right, L["Confirm connection"], 188, 14, -227, function()
        if not addon.partnerMaster() or not orderChannel then return end
        local peer = addon.guildPartners.approve(guildKey, incoming:GetText(), orderClock(), addon.sendPartnerMessage)
        if peer then
            selected = peer.id
            incoming:ClearFocus()
            incoming:SetText("")
            pane.load()
        end
    end)
    local remove = button(right, L["Disconnect"], 170, 216, -227, function()
        if not addon.partnerMaster() or not orderChannel or not selected then return end
        addon.guildPartners.disconnect(guildKey, selected, orderClock(), addon.sendPartnerMessage)
        pane.load()
    end)
    local ownCode, lastGuild
    code:SetScript("OnTextChanged", function(self)
        if ownCode and self:GetText() ~= ownCode then self:SetText(ownCode) end
    end)
    code:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)

    local function updatePreview()
        local decoded = addon.guildPartners.decode(incoming:GetText())
        local valid = decoded and guildKey and decoded.id ~= addon.guildPartners.id(guildKey)
        confirm:SetEnabled(not not (valid and addon.partnerMaster() and orderChannel))
        if valid then
            local ownRealm = guildKey and guildKey:match("^([^:]+):")
            local hint = ownRealm and decoded.realm ~= ownRealm and ("\n" .. (L["Different realm: only works if the realms are connected and players can whisper each other."])) or ""
            preview:SetText(("%s · %s\n%s %s%s"):format(decoded.name, decoded.realm,
                L["Relay:"], decoded.relay, hint))
        elseif incoming:GetText() ~= "" then
            preview:SetText(L["Invalid or own connection code."])
        else
            preview:SetText(L["Both guild masters must confirm the other guild’s code."])
        end
    end
    incoming:SetScript("OnTextChanged", updatePreview)
    pane.load = function()
        if lastGuild ~= guildKey then
            lastGuild, selected = guildKey, nil
            incoming:SetText("")
        end
        local master = addon.partnerMaster()
        local relay = master and (addon.guildPartners.store(guildKey).relay or roster[player].target or player)
        ownCode = relay and addon.guildPartners.code(guildKey, relay) or ""
        if code:GetText() ~= ownCode then code:SetText(ownCode) end
        ownID:SetText(guildKey and ((L["Guild ID: "]) .. addon.guildPartners.id(guildKey)) or "")
        code:SetEnabled(ownCode ~= "")
        incoming:SetEnabled(not not master)
        if guildKey and not relayInput:HasFocus() then
            relayInput:SetText(addon.guildPartners.store(guildKey).relay or player or "")
        end
        relayInput:SetEnabled(not not master)
        relaySave:SetEnabled(not not master)
        updatePreview()
        local saved = guildKey and (master and addon.guildPartners.store(guildKey).peers
            or addon.guildPartners.store(guildKey).known) or {}
        local keys, rows = {}, {}
        for id in pairs(saved) do keys[#keys + 1] = id end
        table.sort(keys, function(a, b) return saved[a].name < saved[b].name end)
        if not saved[selected] then selected = keys[1] end
        for _, id in ipairs(keys) do
            rows[#rows + 1] = { text = saved[id].name .. " · " .. saved[id].realm,
                selected = selected == id, action = function() selected = id; pane.load() end }
        end
        if #rows == 0 then rows[1] = { text = L["No connections configured."], color = muted } end
        render(rows)
        local peer = saved[selected]
        remove:SetEnabled(not not (peer and peer.consent and orderChannel))
        if not master then
            local known = peer and (peer.active and (L["Active partner guild"])
                or (L["Not active"]))
            status:SetText((known and (peer.name .. " · " .. known .. "\n") or "")
                .. (L["Only the guild master can establish a connection."]))
        elseif peer then
            status:SetText(peer.name .. " · " .. describe(peer, orderClock()))
        else
            status:SetText(L["The connection does not share bulletin board posts yet."])
        end
    end
    pane:Hide()
    return pane
end

function addon.partnerTick()
    local now = orderClock()
    if (addon.nextVersionShare or 0) <= now then
        addon.nextVersionShare = now + 600
        broadcastOrder("P:V:" .. addonVersion)
    end
    local notes = addon.boardNotes.records(guildKey)
    local _, flags = addon.guildPartners.events(guildKey)
    addon.partnerFlagNext = addon.partnerFlagNext or {}
    local own, sent = {}, 0
    for id, at in pairs(flags) do
        local note = notes[id]
        if not note or note.ends <= now then
            if at < now - 31 * 86400 then flags[id] = nil end
        elseif note.kind == "G" and not addon.boardRights.hidden(guildKey, note.kind, note.owner, note.token) then
            own[#own + 1] = { owner = note.owner, token = note.token, ends = note.ends, closed = note.closed,
                activity = note.activity, title = note.title }
            if note.owner == player and sent < 2 and (addon.partnerFlagNext[id] or 0) <= now then
                addon.partnerFlagNext[id] = now + 300
                broadcastOrder("P:S:" .. note.token)
                sent = sent + 1
            end
        end
    end
    for _, ev in pairs(addon.events.all(guildKey)) do
        local ownerKey = addon.memberRosterKey(ev.owner)
        if not ev.stub and ev.partners and addon.events.active(ev, now) and ownerKey and roster[ownerKey]
            and not addon.boardRights.hidden(guildKey, "G", ev.owner, ev.token) then
            own[#own + 1] = { owner = ownerKey, token = ev.token, ends = ev.starts, closed = ev.status ~= "open",
                activity = ev.dungeon, title = ev.title }
        end
    end
    if addon.partnerActive() then
        addon.guildPartners.relayEvents(guildKey, own, now, addon.sendPartnerMessage, broadcastOrder)
    end
end

local function dispatchOrders()
    if orderChannel and database and guildKey == guildIdentity() then
        local now = orderClock()
        orderBook.sharePending(guildKey, roster, broadcastOrder, now)
        orderBook.sendStatuses(guildKey, roster, sendOrderMessage, now)
        if orderBook.dispatch(guildKey, roster, sendOrderMessage, now) and activeTab == "orders" then
            queueRefresh()
        end
    end
end

local nextOrderRegistration = 0
local function pollOrders()
    if guildKey and not orderChannel and GetTime() >= nextOrderRegistration then
        nextOrderRegistration = GetTime() + 60
        orderChannel = registerMessagePrefix(orderBook.prefix)
    end
    if orderBook.hasPending(guildKey) or orderBook.hasRelay(guildKey) or orderBook.hasStatusPending(guildKey) then
        updateRoster()
        dispatchOrders()
        if orderChannel and database and guildKey == guildIdentity() then
            orderBook.deliverRelays(guildKey, roster, sendOrderMessage, orderClock())
        end
    end
    if orderChannel and database and guildKey == guildIdentity() then
        addon.board.tick(guildKey, player, orderClock(),
            function(key) return roster[key] and roster[key].online end, broadcastOrder, sendOrderMessage)
        addon.marketUI.tick(addon.marketContext())
        addon.boardNotes.tick(guildKey, player, orderClock(), addon.boardCan("news"), broadcastOrder)
        addon.eventsUI.autoArchive(addon.eventContext())
        addon.eventsUI.tick(addon.eventContext())
        addon.boardRights.tick(guildKey, player, roster[player] and roster[player].rankIndex == 0, orderClock(),
            function(kind) return addon.boardMayModerate(kind) end, broadcastOrder)
        if addon.partnerActive() then addon.guildPartners.tick(guildKey, orderClock(), addon.sendPartnerMessage) end
        if addon.partnerMaster() then addon.guildPartners.shareKnown(guildKey, orderClock(), broadcastOrder) end
        addon.partnerTick()
        local master = roster[player] and roster[player].rankIndex == 0
        addon.boardRights.prune(guildKey, orderClock(), master, next(roster) and function(key) return roster[key] ~= nil end)
        if activeTab == "board" or activeTab == "admin" or activeTab == "orders" then queueRefresh() end
    end
    after(15 + math.random(0, 8), pollOrders)
end

-- Event sync: send queue, answers to sync requests and relays, about once per second
-- while there is something to do (idle cost: one check).
addon.eventPump = { running = false }
function addon.eventPump.step()
    if orderChannel and database and guildKey and guildKey == guildIdentity() then
        addon.eventsUI.pump(addon.eventContext())
    end
    after(1, addon.eventPump.step)
end
function addon.eventPump.start()
    if addon.eventPump.running then return end
    addon.eventPump.running = true
    after(2, addon.eventPump.step)
end

local function showOrderConfirmation(key, token)
    if activeTab == "orders" then queueRefresh() end
    local dialog = orderDialog
    if dialog and dialog.delivery and dialog.delivery.key == key and dialog.delivery.token == token then
        dialog.prepare:SetEnabled(false)
        dialog.status:SetText(L["The crafter received the order."])
    end
end

local function acceptOrder(origin, message, address)
    local token, created = orderBook.accept(origin, message, address, guildKey)
    if created then
        if updateOrderNotice then updateOrderNotice() end
        if activeTab == "orders" then queueRefresh() end
        local member = roster[origin]
        print((L["ForeverGuild · New crafting order from %s."])
            :format(member and member.displayName or origin))
    end
    return token
end

-- Event packets that could not be assigned to a guild member yet (roster not loaded or
-- not complete). Bounded (100 packets, 10 minutes) and checked again after roster updates.
addon.eventRetry = { list = {} }
function addon.eventRetry.keep(sender, message, reason)
    local kept, now = addon.eventRetry.list, orderClock()
    -- A packet checked again keeps its first arrival time, so it expires after 10 minutes.
    local first = addon.eventRetry.current or now
    for index = #kept, 1, -1 do if kept[index].at < now - 600 then table.remove(kept, index) end end
    for _, item in ipairs(kept) do if item.sender == sender and item.message == message then return end end
    if #kept >= 100 then table.remove(kept, 1) end
    kept[#kept + 1] = { sender = sender, message = message, at = first }
    if not addon.eventRetry.current then
        addon.events.log({ t = now, d = "Q", k = message:sub(1, 2), n = #message, p = sender,
            m = reason .. ": kept, checked again after the next roster update" })
    end
end
function addon.eventRetry.replay()
    local waiting = addon.eventRetry.list
    if #waiting == 0 then return end
    addon.eventRetry.list = {}
    addon.events.log({ t = orderClock(), d = "Q", m = ("roster updated: %d kept event packets checked again"):format(#waiting) })
    for _, item in ipairs(waiting) do
        if item.at >= orderClock() - 600 then
            addon.eventRetry.current = item.at
            local ok, err = pcall(addon.eventRetry.receive, item.sender, item.message)
            addon.eventRetry.current = nil
            if not ok then diagnose("ERROR", "eventRetry", err) end
        end
    end
end

-- Member names in event packets in this client's spelling (roster key, own name for the
-- own character); the same character may be reported with or without surname.
function addon.eventMemberKey(name)
    if type(name) ~= "string" or name == "" then return name end
    local guid = addon.identity.guidOf(name)
    if guid then return guid end
    if addon.events.same(name, player) then return addon.identity.selfId(player) end
    return roleMemberKey(name)
end

-- Roster key (ForeverGuild's name based key) of a GUID or any spelling, nil if unknown.
function addon.memberRosterKey(value)
    if value == nil then return nil end
    local key = addon.identity.rosterKey(value)
    if key and (key == player or roster[key]) then return key end
    if addon.identity.isGUID(value) then
        return value == addon.identity.selfGUID and player or nil
    end
    key = roleMemberKey(value)
    return (key == player or roster[key]) and key or nil
end

local function receiveOrderMessage(sender, message)
    local destination, payload = message:match("^T:([^:%c]+):(.+)$")
    if destination and fullName(destination) ~= player then return end
    local key = roleMemberKey(sender)
    if key == player or not database or guildKey ~= guildIdentity() then return end
    if not roster[key] then
        updateRoster()
        key = roleMemberKey(sender)
    end
    if not roster[key] then
        -- Event data from a member the roster does not know yet: checked again after the
        -- next roster update instead of being lost.
        if not destination and message:sub(1, 1) == "E" then addon.eventRetry.keep(sender, message, "sender not in roster yet") end
        return
    end
    local boardPacket = payload or message
    local fromMaster = roster[key].rankIndex == 0
    if not destination and boardPacket:sub(1, 4) == "P:V:" then
        local version = boardPacket:match("^P:V:(%d+%.%d+%.%d+)$")
        if version then
            addon.memberVersions[key] = version
            addon.market.noteVersion(guildKey, key, version)
        end
        return
    end
    if not destination and boardPacket:sub(1, 4) == "P:S:" then
        local token = boardPacket:match("^P:S:(%d+%-%d+)$")
        if token and #token <= 24 then
            local _, flags = addon.guildPartners.events(guildKey)
            flags[key .. "/" .. token] = orderClock()
        end
        return
    end
    if not destination and boardPacket:sub(1, 4) == "P:Q:" then
        addon.guildPartners.receiveRelay(guildKey, boardPacket, fromMaster)
        return
    end
    if not destination and boardPacket:sub(1, 4) == "P:F:" then
        local relay = addon.guildPartners.store(guildKey).announcedRelay
        local trusted = fromMaster or (relay ~= nil and utf8Lower(fullName(relay)) == utf8Lower(key))
        if addon.guildPartners.receiveGuildEvent(guildKey, boardPacket, trusted, orderClock()) and activeTab == "board" then
            queueRefresh()
        end
        return
    end
    if boardPacket:sub(1, 4) == "P:G:" then
        if not destination and addon.guildPartners.receiveKnown(guildKey, boardPacket, roster[key].rankIndex == 0, orderClock())
            and activeTab == "admin" then queueRefresh() end
        return
    end
    if boardPacket:sub(1, 2) == "P:" then
        if not destination and addon.boardRights.receive(guildKey, key, boardPacket, roster[key].rankIndex == 0,
            function(kind) return addon.boardMayModerate(kind, key) end, orderClock()) then
            queueRefresh()
            if window and window.admin and window.admin.rights and window.admin.rights:IsVisible() then window.admin.rights.load() end
        end
        return
    end
    if not destination and boardPacket:sub(1, 1) == "E" and boardPacket:sub(3, 3) ~= ":" then
        local ectx = addon.eventContext()
        local ident = addon.identity
        -- The sender is the name reported by the server; its GUID comes from the guild's
        -- member data. GUIDs inside packets are only trusted when they match it.
        local senderId = key
        if ident.ready() then
            senderId = ident.sender(sender) or ident.sender(key)
            if not senderId then
                ident.reject("sender not in guild member data", sender, boardPacket:sub(1, 2), orderClock())
                addon.eventRetry.keep(sender, boardPacket, "sender identity not confirmed yet")
                return
            end
        end
        local changed, notes = addon.events.receive(guildKey, senderId, boardPacket, {
            player = ident.selfId(player), now = orderClock(),
            canPost = function(who)
                local rosterKey = addon.memberRosterKey(who)
                return rosterKey ~= nil and addon.boardCan("group", rosterKey) and true or false
            end,
            canon = addon.eventMemberKey,
            isOnline = function(who)
                local entry = ident.member(who)
                if entry and entry.online ~= nil then return entry.online == true end
                local rosterKey = addon.memberRosterKey(who)
                return rosterKey ~= nil and roster[rosterKey] ~= nil and roster[rosterKey].online == true
            end,
            isMember = function(who)
                if ident.ready() then return ident.isMember(who) or ident.guidOf(who) == ident.selfGUID end
                return addon.memberRosterKey(who) ~= nil
            end })
        if changed then addon.eventsUI.received(ectx, notes)
        elseif addon.events.lastReject == "organizer not in guild" or addon.events.lastReject == "member not in guild" then
            ident.reject(addon.events.lastReject, sender, boardPacket:sub(1, 2), orderClock())
            addon.eventRetry.keep(sender, boardPacket, addon.events.lastReject .. " (checked again)")
        end
        return
    end
    if boardPacket:sub(1, 2) == "M:" then
        local token, closed = boardPacket:match("^M:N:([^:]+):G:%d+:([01]):")
        if token and not addon.boardCan("group", key)
            and (closed ~= "1" or not addon.boardNotes.records(guildKey)[key .. "/" .. token]) then return end
        if not destination and addon.boardNotes.receive(guildKey, key, boardPacket, addon.boardCan("news", key), orderClock())
            and activeTab == "board" then queueRefresh() end
        return
    end
    if boardPacket:sub(1, 2) == "B:" then
        -- Direct orders (flag d) are private requests, not board posts: no posting right needed.
        local direct = (boardPacket:match("^B:N:[^:]+:%d+:%d+:%d+:%u:(%a*):") or ""):find("d", 1, true)
        if not destination and not direct and not addon.boardCan("order", key) then
            local token = boardPacket:match("^B:[SNA]:(%d+%-%d+):") or boardPacket:match("^B:V:%d+:(%d+%-%d+):")
            if not token or not addon.board.records(guildKey)[key .. "/" .. token] then return end
        end
        if addon.board.receive(guildKey, player, key, boardPacket, destination ~= nil, broadcastOrder, sendOrderMessage)
            and (activeTab == "board" or activeTab == "orders") then queueRefresh() end
        return
    end
    local now = orderClock()

    if not destination then
        local confirmedToken, original = message:match("^K:(%d+%-%d+):([^:%c]+)$")
        if confirmedToken and #original < 130 then
            local origin = roleMemberKey(original)
            if orderBook.ackRelay(guildKey, origin, confirmedToken, key, now, origin == player) and origin == player then
                showOrderConfirmation(key, confirmedToken)
            end
            return
        end
        local kind, token, recipe, quantity, target = orderBook.parseRelay(message, now)
        if kind ~= "Q" then return end
        local recipient = roleMemberKey(target)
        if recipient == player then
            if acceptOrder(key, ("O:%s:%d:%d"):format(token, recipe, quantity), sender) then
                broadcastOrder("K:" .. token .. ":" .. key)
            end
        elseif recipient ~= key and roster[recipient] then
            if orderBook.relayReceipt(guildKey, key, token, recipient, now) then
                sendOrderMessage(sender, "D:" .. token .. ":" .. recipient)
            else
                orderBook.cacheRelay(guildKey, key, recipient, token, recipe, quantity, now)
            end
        end
        return
    end

    message = payload
    local statusToken, statusVersion, statusFlag = message:match("^C:(%d+%-%d+):(%d+):([01])$")
    if statusToken then
        local revision = tonumber(statusVersion)
        if #statusToken > 24 or revision < 1 or revision > 2147483647 then return end
        local order, notify = orderBook.receiveStatus(statusToken, key, revision, statusFlag == "1", guildKey)
        if order then
            sendOrderMessage(sender, ("F:%s:%d"):format(statusToken, revision))
            if updateOrderNotice then updateOrderNotice() end
            if activeTab == "orders" then queueRefresh() end
            if notify then
                local member = roster[key]
                print((L["ForeverGuild · %s marked your order for %s as complete."])
                    :format(member and member.displayName or key, recipeName(order.recipe)))
            end
        end
        return
    end
    local statusAck, acknowledgedVersion = message:match("^F:(%d+%-%d+):(%d+)$")
    if statusAck then
        orderBook.ackStatus(statusAck, key, tonumber(acknowledgedVersion), guildKey)
        return
    end
    local receipt, relayedRecipient = message:match("^D:(%d+%-%d+):([^:%c]+)$")
    if receipt then
        local recipient = roleMemberKey(relayedRecipient)
        if roster[recipient] and orderBook.confirm(receipt, recipient, guildKey) then showOrderConfirmation(recipient, receipt) end
        return
    end
    local ack = message:match("^A:(%d+%-%d+)$")
    if ack then
        if orderBook.confirm(ack, key, guildKey) then showOrderConfirmation(key, ack) end
        return
    end

    local kind, token, recipe, quantity, original = orderBook.parseRelay(message, now)
    if kind == "R" then
        local origin = roleMemberKey(original)
        local member = roster[origin]
        if origin ~= player and member and acceptOrder(origin, ("O:%s:%d:%d"):format(token, recipe, quantity), member.target) then
            broadcastOrder("K:" .. token .. ":" .. origin)
        end
        return
    end
    token = acceptOrder(key, message, sender)
    if token then
        sendOrderMessage(sender, "A:" .. token)
        broadcastOrder("K:" .. token .. ":" .. key)
    end
end

addon.eventRetry.receive = receiveOrderMessage

showOrderDialog = function(recipe, owner, professionID, boardOnly)
    if uiInCombat() then return end
    orderDialog = addon.marketUI.openDialog(addon.marketContext(), { recipe = recipe,
        crafter = owner ~= player and owner or nil, professionID = professionID, public = boardOnly })
end

showOrderMenu = function(row)
    if uiInCombat() then return end
    if not orderBook then return end
    if not orderMenu then
        orderMenu = panel(UIParent)
        orderMenu:SetSize(164, 34)
        orderMenu:SetFrameStrata("FULLSCREEN_DIALOG")
        orderMenu:SetClampedToScreen(true)
        button(orderMenu, L["Place order#2"], 152, 6, -5, function()
            local entry = orderMenu.entry
            orderMenu:Hide()
            showOrderDialog(entry.recipe, entry.crafter, entry.professionID)
        end)
    end
    if orderMenu:IsShown() and orderMenu.anchor == row then orderMenu:Hide(); return end
    orderMenu.entry, orderMenu.anchor = row.entry, row
    orderMenu:ClearAllPoints()
    orderMenu:SetPoint("TOPLEFT", row, "BOTTOMLEFT", 24, 0)
    orderMenu:Show()
    GameTooltip:Hide()
end

local function describeOrderRecipe(order)
    local id = order.recipe
    local catalog = addon.recipeCatalog[id] or ForeverGuildDiscoveredRecipes[id]
    local profession = order.professionID or (catalog and catalog.profession) or addon.recipeProfessions[id]
    if not profession and trade and trade.GetProfessionInfoByRecipeID then
        local ok, info = pcall(trade.GetProfessionInfoByRecipeID, id)
        if ok and info and info.professionID and info.professionID > 0 then profession = info.professionID end
    end
    local name = recipeName(id)
    local _, icon, color, _, _, quality, itemID = recipePresentation(id, name, profession)
    return { name = name, profession = profession and professionName(profession), professionID = profession,
        quality = quality, itemID = itemID, recipeID = id, icon = icon, color = color,
        rarity = quality and _G["ITEM_QUALITY" .. quality .. "_DESC"] }
end


-- Read-only access for the guild recipe search (RecipeFinder.lua). Uses the existing
-- profession data, roster and order dialog; it sends no messages of its own.
function addon.finderContext(picker)
    local cached = picker and addon.finderPickerCtx or (not picker and addon.finderCtx)
    if cached then return cached end
    local function isMember(name)
        return name == player or not next(roster) or roster[name] ~= nil
    end
    local ctx = {
        source = function() return database end,
        profiles = function()
            local result = {}
            for name, profile in pairs(database or {}) do
                if type(profile) == "table" and type(profile.professions) == "table" then result[name] = profile end
            end
            if player then result[player] = { professions = ForeverGuildCharacter or {}, own = true } end
            return result
        end,
        isMember = isMember,
        isOnline = function(name)
            return name == player or (roster[name] ~= nil and roster[name].online == true)
        end,
        member = function(name) return roster[name] end,
        -- Other characters of the same player (main and twinks) with their online state.
        linked = function(name)
            local list = {}
            for _, other in ipairs(addon.twinks.linked(name)) do
                local entry = addon.identity.members[other.guid]
                list[#list + 1] = { name = other.name, role = other.role,
                    online = other.guid == addon.identity.selfGUID or (entry ~= nil and entry.online == true) }
            end
            return list
        end,
        displayName = function(name)
            local member = roster[name]
            return member and member.displayName or name:match("^[^-]+") or name
        end,
        dataCoverage = function()
            local with, without = 0, 0
            if not next(roster) then
                for _ in pairs(database or {}) do with = with + 1 end
                return with, 0
            end
            for name in pairs(roster) do
                if name == player or (database and database[name]) then with = with + 1 else without = without + 1 end
            end
            return with, without
        end,
        player = function() return player end,
        recipeName = recipeName,
        recipeDetails = recipeDetails,
        professionName = professionName,
        professionIcon = function(id) return professionIcons[id] end,
        requestItem = recipeItemDetails,
        recipeTooltip = recipeTooltip,
        materialRows = materialRows,
        order = function(recipe, crafter, professionID)
            if crafter == player then return end
            showOrderDialog(recipe, crafter, professionID)
        end,
        panel = contrastPanel,
        button = button,
        inCombat = uiInCombat,
    }
    if picker then
        -- Confirmed recipes (catalog and recipes discovered in the client) without a crafter.
        ctx.catalogRecipes = function()
            local recipes = {}
            for id, record in pairs(addon.recipeCatalog) do
                if record.profession then recipes[id] = record.profession end
            end
            for id, record in pairs(ForeverGuildDiscoveredRecipes or {}) do
                if record.profession and not recipes[id] then recipes[id] = record.profession end
            end
            return recipes
        end
        addon.finderPickerCtx = ctx
    else
        addon.finderCtx = ctx
    end
    return ctx
end

local function buildOrders()
    if not orderBook then return end
    addon.marketUI.buildManager(window, addon.marketContext())
end

-- Order picker: the shared recipe search (RecipeFinder.lua) in picker mode. It lists the
-- guild's recipes and, optionally, confirmed recipes without a known crafter for public orders.
local function openBoardCatalog()
    if uiInCombat() then return end
    local dialog = window.boardCatalog
    if not dialog then
        dialog = CreateFrame("Frame", "ForeverGuildBoardCatalog", UIParent, "PortraitFrameTemplate")
        window.boardCatalog = dialog
        table.insert(UISpecialFrames, "ForeverGuildBoardCatalog")
        local availableWidth, availableHeight = UIParent:GetSize()
        dialog:SetSize(math.min(1120, availableWidth - 44), math.min(720, availableHeight - 44))
        dialog:SetPoint("CENTER")
        dialog:SetFrameStrata("FULLSCREEN_DIALOG")
        dialog:SetClampedToScreen(true)
        dialog:SetTitle(L["ForeverGuild · Choose item for a crafting order"])
        dialog:SetPortraitToAsset(addonIcon)
        local body = panel(dialog)
        body:SetPoint("TOPLEFT", 12, -45)
        body:SetPoint("BOTTOMRIGHT", -12, 13)
        pageBackdrop(body, "GuildProfessions", 1.5, .88)
        local ctx = addon.finderContext(true)
        ctx.order = function(recipe, crafter, professionID)
            if crafter == player then return end
            dialog:Hide()
            showOrderDialog(recipe, crafter, professionID)
        end
        ctx.public = function(recipe, professionID)
            dialog:Hide()
            showOrderDialog(recipe, nil, professionID, true)
        end
        dialog.finder = addon.recipeFinder.create(body, ctx, { picker = true })
        dialog.finder:SetPoint("TOPLEFT", 8, -8)
        dialog.finder:SetPoint("BOTTOMRIGHT", -8, 8)
        dialog.updateProgress = function() end
        local queued
        dialog.queueItemRefresh = function()
            if queued then return end
            queued = true
            after(.6, function()
                queued = false
                if dialog:IsShown() then dialog.finder.refresh(false) end
            end)
        end
    end
    dialog:Show()
    dialog.finder:Show()
    dialog.finder.refresh(true)
end

function addon.showHiddenPosts(parent)
    local dialog = addon.hiddenDialog
    if not dialog then
        dialog = contrastPanel(parent)
        addon.hiddenDialog = dialog
        dialog:SetSize(430, 330)
        dialog:SetPoint("CENTER")
        dialog:SetFrameLevel(parent:GetFrameLevel() + 40)
        dialog:EnableMouse(true)
        heading(dialog, L["Hidden posts"], 14, -12)
        dialog.render = list(dialog, 8, -38, -8, 48, 390, 24)
        dialog.restore = button(dialog, L["Restore"], 150, 0, 0, function()
            local row = dialog.selected
            if row and addon.boardRestore(row.kind, row.owner, row.token) then
                dialog.selected = nil
                queueRefresh()
            end
            dialog.load()
        end)
        dialog.restore:ClearAllPoints()
        dialog.restore:SetPoint("BOTTOMRIGHT", -12, 12)
        local close = button(dialog, L["Close"], 110, 0, 0, function() dialog:Hide() end)
        close:ClearAllPoints()
        close:SetPoint("BOTTOMLEFT", 12, 12)
        dialog.load = function()
            local kinds = { O = L["Order"], G = L["Event"], A = L["Announcement"] }
            local rows = {}
            for _, row in ipairs(guildKey and addon.boardRights.hiddenList(guildKey) or {}) do
                rows[#rows + 1] = { text = ("%s · %s · %s %s"):format(kinds[row.kind] or row.kind,
                    (roster[row.owner] and roster[row.owner].displayName) or row.owner,
                    L["by"], (roster[row.by] and roster[row.by].displayName) or row.by or "?"),
                    selected = dialog.selected == row, action = function() dialog.selected = row; dialog.load() end }
            end
            if #rows == 0 then rows[1] = { text = L["No hidden posts."], color = muted } end
            dialog.render(rows)
            dialog.restore:SetEnabled(dialog.selected ~= nil and addon.boardMayModerate(dialog.selected.kind) and true or false)
        end
    end
    dialog.selected = nil
    dialog.load()
    dialog:Show()
end

local function buildBoard()
    local page = panel(window, 0)
    window.board = page
    page:SetPoint("TOPLEFT", 14, -46)
    page:SetPoint("BOTTOMRIGHT", -14, 13)
    pageBackdrop(page, "GuildAdministration", 1.5, .88)
    heading(page, L["Bulletin board"], 18, -14):SetFontObject(GameFontNormalLarge)

    local section = "orders"
    local notesPane = addon.eventsUI.build(page, addon.eventContext())
    window.boardNotes = notesPane
    window.eventsView = notesPane
    local rail = page:CreateTexture(nil, "ARTWORK")
    rail:SetPoint("TOPLEFT", 18, -38)
    rail:SetPoint("TOPRIGHT", -18, -38)
    rail:SetHeight(1)
    rail:SetColorTexture(.50, .35, .19, .9)
    local hiddenButton = button(page, L["Hidden posts"], 190, 0, 0, function()
        addon.showHiddenPosts(page)
    end)
    hiddenButton:ClearAllPoints()
    hiddenButton:SetPoint("TOPRIGHT", -18, -8)
    page:HookScript("OnShow", function()
        hiddenButton:SetShown(guildKey ~= nil and (addon.boardMayModerate("O") or addon.boardMayModerate("G")
            or addon.boardMayModerate("A")) and true or false)
    end)
    local sections = {}
    for index, entry in ipairs({
        { "orders", L["Crafting orders"], "TabOrders" },
        { "G", L["Groups & events"], "TabRoster" },
    }) do
        local key, caption, asset = entry[1], entry[2], entry[3]
        local tab = CreateFrame("Button", nil, page)
        tab:SetSize(174, 33)
        tab:SetPoint("BOTTOMLEFT", rail, "TOPLEFT", 234 + (index - 1) * 175, -1)
        local background = tab:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints()
        local tabArt = "Interface\\AddOns\\ForeverGuild\\Art\\BoardHeaderTab"
        tab:SetHighlightTexture(tabArt .. "Active")
        tab:GetHighlightTexture():SetAlpha(.2)

        local icon = tab:CreateTexture(nil, "ARTWORK")
        icon:SetSize(19, 19)
        icon:SetPoint("LEFT", 12, -2)
        icon:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\" .. asset)
        local label = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("LEFT", icon, "RIGHT", 7, 0)
        label:SetPoint("RIGHT", tab, "RIGHT", -10, 0)
        label:SetJustifyH("LEFT")
        label:SetText(caption)

        tab:SetScript("OnClick", function()
            section = key
            window.refreshBoard()
        end)
        -- Lets the tour switch between crafting orders and group search.
        window.showBoardSection = function(wanted)
            section = wanted
            window.refreshBoard()
        end
        sections[key] = function(active)
            background:SetTexture(tabArt .. (active and "Active" or "Idle"))
            if active then
                label:SetTextColor(1, .85, .50)
            else
                label:SetTextColor(.83, .74, .61)
            end
        end
    end
    local orderView = addon.marketUI.buildBoard(page, addon.marketContext())
    window.boardOrders = orderView
    window.refreshBoard = function()
        for key, setActive in pairs(sections) do setActive(key == section) end
        local showOrders = section == "orders"
        notesPane:SetShown(not showOrders)
        orderView:SetShown(showOrders)
        if not showOrders then addon.eventsUI.refresh(); return end
        orderView.refresh()
    end
end

requestBankSnapshot = function()
    if guildBank and guildKey and guildKey == guildIdentity() and GetTime() - lastBankRequest >= 30 and enqueue({"BQ"}) then
        lastBankRequest = GetTime()
    end
end

local function buildGuildBank()
    local page = panel(window, 0)
    window.bank = page
    page:SetPoint("TOPLEFT", 14, -46)
    page:SetPoint("BOTTOMRIGHT", -14, 13)
    -- No guild vault artwork yet: the existing backdrop stays (see README for the wanted asset).
    pageBackdrop(page, "GuildAdministration", 1.5, .88)
    local bankView = addon.bankUI.build(page, addon.bankContext())
    window.bankView = bankView
    window.bankFocus = bankView.focus
    window.refreshBank = function() addon.bankUI.refresh() end
end

local function buildHelp()
    local page = panel(window, 0)
    window.help = page
    page:SetPoint("TOPLEFT", 14, -46)
    page:SetPoint("BOTTOMRIGHT", -14, 13)
    pageBackdrop(page, "GuildAdministration", 1.5, .88)
    heading(page, L["ForeverGuild help"], 19, -15)
    local navigation = contrastPanel(page)
    navigation:SetPoint("TOPLEFT", 17, -44)
    navigation:SetPoint("BOTTOMLEFT", 17, 17)
    navigation:SetWidth(212)
    local details = contrastPanel(page)
    details:SetPoint("TOPLEFT", navigation, "TOPRIGHT", 12, 0)
    details:SetPoint("BOTTOMRIGHT", -17, 17)
    local title = heading(details, "", 20, -20)
    title:SetFontObject(GameFontNormalLarge)
    local summary = orderText(details, 20, -56, 20)
    local actions = orderText(details, 20, -115, 20)
    local topics = {
        {L["Guild professions"],
            L["Find recipes and crafters in your guild."],
            L["By recipe: choose a category on the left or combine search terms such as “tailor bracers”. Filters narrow the list by profession, slot, quality, level, crafter and online status. Each item appears once; click it to see recipe variants, materials and every guild member who knows the recipe. Place order opens the order dialog with item and crafter preselected.\n\nBy crafter: select a guild member on the right, expand a profession and click Place order next to the recipe.\n\nOnly synced recipes count. Members without synced data are not treated as unable to craft."]},
        {L["Guild roster"],
            L["See who is online and which roles and specializations are listed."],
            L["Select your character to set your roles and specialization. Guild leaders and officers can also edit other members."]},
        {L["Guild management"],
            L["Read the guild message and any member notes you can view."],
            L["With the relevant WoW permissions, you can edit the message and notes. Open WoW guild management for ranks and other guild actions."]},
        {L["Crafting orders"],
            L["Manage requests, accepted orders, handoffs and payments in one place."],
            L["Tabs: Incoming orders (direct requests to you), My accepted orders, My orders, Ready for handoff and History. Select a card to see materials, payment, handoff and the order history; the buttons below change with the order status and your role.\n\nThe order dialog sets crafts, materials you provide, tip or fixed fee, material reimbursement, handoff method, message, posting duration and completion deadline. Payments are only recorded: players pay each other at handoff, ForeverGuild never holds gold.\n\nNotifications appear as pop-up, chat line and counter; set them up under Settings, Notifications. Orders of older versions can be cancelled, archived or removed locally; see Settings, Data management."]},
        {"Log",
            L["Check when ForeverGuild synchronized data."],
            L["Use Export diagnostics to copy the logs for a bug report."]},
        {L["Settings"],
            L["Customize ForeverGuild with the gear icon in the top right."],
            L["From there you can start guild sync, set up your character and change minimap icon visibility."]},
        {L["Guild bank"],
            L["Browse the latest known stock and check the balance."],
            L["Open the guild vault to scan it. In the addon, select a tab or search across all tabs. Bank settings show the selected tab’s permissions when WoW provides them."]},
    }
    local illustrations = {
        {"GuideProfessions", 1.61861}, {"GuideRoster", 1.61358},
        {"GuideAdministration", 1.61780}, {"GuideOrders", 1.56414},
        {"GuideLog", 1.57143}, {"GuideSettings", 1.70297}, {"GuildAdministration", 1.5},
    }
    local topicIcons = {
        "TabProfessions", "TabRoster", "TabAdministration",
        "TabOrders", "TabLog", "SettingsGear", addon.moduleIcons.bank,
    }
    local advice = { L["The dialog lists the materials for the chosen number of crafts; enter how many you provide. Your order then appears under Crafting orders, My orders."], L["Use search and Online only to filter the roster; the search also covers guild notes, locations, roles and specializations. Click a column header to sort. Select a member to see their professions; right-click a member for whisper, invite, profile, professions, crafting order and more."], L["Select a character on the left to edit member notes. Public and officer notes each have their own save button."], L["Cards marked with ! need your action. Hover an item or material to see its tooltip. A change you request stays pending until the requester’s client confirms it."], L["After a failed sync, export the diagnostics and share the log with a description of the problem."], L["Under Guild bank, you can separately configure automatic requests and sharing."], L["The saved snapshot is available with the vault closed. Automatic sync uses the WoW guild channel. Both options are under Settings, then Guild bank."] }
    local icon = details:CreateTexture(nil, "ARTWORK")
    icon:SetSize(44, 44)
    icon:SetPoint("TOPLEFT", 18, -15)
    title:ClearAllPoints()
    title:SetPoint("LEFT", icon, "RIGHT", 9, 0)
    local tip = orderText(details, 20, -265, 20)
    tip:ClearAllPoints()
    tip:SetPoint("TOPLEFT", actions, "BOTTOMLEFT", 0, -16)
    tip:SetPoint("RIGHT", details, "RIGHT", -20, 0)
    tip:SetTextColor(.94, .80, .58)
    local artwork = CreateFrame("Frame", nil, details)
    artwork:SetPoint("TOPLEFT", tip, "BOTTOMLEFT", 0, -18)
    artwork:SetPoint("BOTTOMRIGHT", details, "BOTTOMRIGHT", -20, 20)
    local illustration = artwork:CreateTexture(nil, "ARTWORK")
    local aspect = 1
    local function layoutIllustration()
        local width, height = artwork:GetSize()
        local fittedWidth = math.max(1, math.min(width, height * aspect))
        illustration:SetSize(fittedWidth, fittedWidth / aspect)
    end
    illustration:SetPoint("TOP", artwork)
    artwork:SetScript("OnSizeChanged", layoutIllustration)
    local artPath = "Interface\\AddOns\\ForeverGuild\\Art\\"
    local function showScreenshot(asset, ratio)
        illustration:SetTexture(artPath .. asset)
        aspect = ratio
        layoutIllustration()
    end
    local showOrderExample = false
    local example
    example = button(details, L["Order dialog"], 140, 0, 0, function()
        showOrderExample = not showOrderExample
        if showOrderExample then
            showScreenshot("GuideOrderDialog", 1.61649)
            example:SetText(L["Professions overview"])
        else
            showScreenshot(unpack(illustrations[1]))
            example:SetText(L["Order dialog"])
        end
    end)
    example:ClearAllPoints()
    example:SetPoint("TOPRIGHT", -20, -20)
    local screenshotLanguage = details:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    screenshotLanguage:SetText("Screenshots shown in German")
    screenshotLanguage:SetPoint("BOTTOMRIGHT", -20, 6)
    screenshotLanguage:SetShown(not de)
    local buttons = {}
    local function selectTopic(index)
        for i, control in ipairs(buttons) do
            local active = i == index
            control:SetBackdropColor(.29, .17, .055, active and 1 or .55)
            control:SetBackdropBorderColor(.73, .47, .19, active and 1 or .60)
            control.marker:SetShown(active)
        end
        local topic = topics[index]
        title:SetText(topic[1])
        icon:SetTexture(index == 7 and topicIcons[index] or artPath .. topicIcons[index])
        showScreenshot(unpack(illustrations[index]))
        showOrderExample = false
        example:SetText(L["Order dialog"])
        example:SetShown(index == 1)
        summary:SetText(topic[2])
        actions:SetText(topic[3])
        tip:SetText(advice[index])
    end
    heading(navigation, L["Guide topics"], 13, -13):SetFontObject(GameFontNormalLarge)
    local groups = {
        {L["Crafting"], 1, 4},
        {L["Guild"], 2, 3, 7},
        {L["Other"], 5, 6},
    }
    local y = -40
    for _, group in ipairs(groups) do
        local category = panel(navigation, .8, nil, .96)
        category:SetPoint("TOPLEFT", 13, y)
        category:SetSize(186, 22)
        heading(category, group[1], 7, -4)
        y = y - 26
        for position = 2, #group do
            local index = group[position]
            local control = CreateFrame("Button", nil, navigation, "BackdropTemplate")
            control:SetPoint("TOPLEFT", 13, y)
            control:SetSize(186, 26)
            control:SetBackdrop({bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1})
            local caption = control:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            caption:SetPoint("LEFT", 9, 0)
            caption:SetText(topics[index][1])
            control.marker = control:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            control.marker:SetPoint("RIGHT", -9, 0)
            control.marker:SetText("›")
            local hover = control:CreateTexture(nil, "HIGHLIGHT")
            hover:SetAllPoints()
            hover:SetColorTexture(.88, .60, .21, .16)
            control:SetScript("OnClick", function() selectTopic(index) end)
            buttons[index] = control
            y = y - 30
        end
        y = y - 6
    end
    selectTopic(1)
end

local function toggle()
    if uiInCombat() then return end
    if window then
        if window:IsShown() then window:Hide() else window:Show() end
        return
    end
    window = CreateFrame("Frame", "ForeverGuildWindow", UIParent, "PortraitFrameTemplate")
    table.insert(UISpecialFrames, "ForeverGuildWindow")
    resizeMainWindow()
    local gear = button(window, "", 27, 0, 0, function() showSettings() end)
    window.gearButton = gear
    gear:ClearAllPoints()
    gear:SetSize(27, 18)
    if window.CloseButton then
        gear:SetPoint("RIGHT", window.CloseButton, "LEFT", -4, 0)
        gear:SetFrameLevel(window.CloseButton:GetFrameLevel() + 2)
    else
        gear:SetPoint("TOPRIGHT", -34, -5)
        gear:SetFrameLevel(window:GetFrameLevel() + 5)
    end
    local gearIcon = gear:CreateTexture(nil, "OVERLAY")
    gearIcon:SetSize(16, 16)
    gearIcon:SetPoint("CENTER")
    gearIcon:SetTexture("Interface\\AddOns\\ForeverGuild\\Art\\SettingsGear")
    iconTooltip(gear, L["Settings"])
    window:SetPoint("CENTER")
    -- Window scale and start page from the settings (both optional, account-wide).
    local function applyStartSettings()
        local saved = ForeverGuildSettings or {}
        window:SetScale((tonumber(saved.windowScale) or 100) / 100)
        if saved.startTab then activeTab = saved.startTab end
    end
    applyStartSettings()
    window:HookScript("OnShow", function()
        applyStartSettings()
        refresh()
    end)
    window:SetMovable(true)
    window:SetClampedToScreen(true)
    window:SetClampRectInsets(0, 42, 0, 0)
    window:SetFrameStrata("DIALOG")
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    window:SetTitle("Forever Guild")
    window:SetPortraitToAsset(addonIcon)
    local opaque = window:CreateTexture(nil, "BACKGROUND", nil, -8)
    opaque:SetPoint("TOPLEFT", 8, -26)
    opaque:SetPoint("BOTTOMRIGHT", -5, 5)
    opaque:SetColorTexture(.094, .072, .055, 1)

    local load = C_AddOns and C_AddOns.LoadAddOn or LoadAddOn
    if load and not (InCombatLockdown and InCombatLockdown()) then pcall(load, "Blizzard_Professions") end
    window.professionTab = sideTab(window, 2, "Interface\\AddOns\\ForeverGuild\\Art\\TabProfessions", L["Guild professions"], function()
        activeTab = "professions"
        refresh()
    end, L["Search the recipes of all guild members and find a crafter for every item."])
    window.logTab = sideTab(window, -3, "Interface\\AddOns\\ForeverGuild\\Art\\TabLog", "Log", function()
        activeTab = "log"
        refresh()
    end, L["Chronicle of synchronizations and guild activity."])
    window.rosterTab = sideTab(window, 1, "Interface\\AddOns\\ForeverGuild\\Art\\TabRoster", L["Guild roster"], function()
        updateRoster()
        activeTab = "roster"
        if database and C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
        refresh()
    end, L["Guild members with roles, specializations, classes and online status."])

    window.adminTab = sideTab(window, -2, "Interface\\AddOns\\ForeverGuild\\Art\\TabAdministration", L["Guild management"], function()
        updateRoster()
        activeTab = "admin"
        if database and C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
        refresh()
    end, L["Guild message, member notes, permissions and partner guilds."])
    buildGuildAdmin()
    if orderBook then
        window.ordersTab = sideTab(window, 3, "Interface\\AddOns\\ForeverGuild\\Art\\TabOrders", L["Crafting orders"], function()
            activeTab = "orders"
            refresh()
        end, L["Manage your incoming, accepted and own orders including materials, crafting, payment and handoff."])
        buildOrders()
        window.boardTab = sideTab(window, 5, addon.moduleIcons.board, L["Bulletin board"], function()
            activeTab = "board"
            refresh()
        end, L["Find public crafting orders, offer your crafting services and plan group activities together."])
        buildBoard()
    end

    if guildBank then
        window.bankTab = sideTab(window, 4, addon.moduleIcons.bank, L["Guild bank"], function()
            activeTab = "bank"
            if preference("bankAutoRequest") then requestBankSnapshot() end
            scanVisibleBank()
            refresh()
        end, L["Search the last synchronized items of your guild bank and see which materials are available."])
        buildGuildBank()
    end

    window.helpTab = sideTab(window, -1, "Interface\\AddOns\\ForeverGuild\\Art\\TabHelp", L["Help"], function()
        activeTab = "help"
        refresh()
    end, L["The in-game guide to every ForeverGuild page."])
    buildHelp()

    window.professions = panel(window, 0)
    window.professions:SetPoint("TOPLEFT", 14, -46)
    window.professions:SetPoint("BOTTOMRIGHT", -14, 13)
    pageBackdrop(window.professions, "GuildProfessions", 1.5, .88)
    -- View switch: guild-wide recipe search (default) or the per-crafter overview.
    local modeButtons = {}
    local function professionMode()
        local view = ForeverGuildSettings and ForeverGuildSettings.professionView
        return view == "crafters" and "crafters" or "recipes"
    end
    for index, mode in ipairs({ { "recipes", L["By recipe"] }, { "crafters", L["By crafter"] } }) do
        modeButtons[mode[1]] = button(window.professions, mode[2], 150, 9 + (index - 1) * 156, -9, function()
            ForeverGuildSettings = ForeverGuildSettings or {}
            ForeverGuildSettings.professionView = mode[1]
            refresh()
        end)
    end
    window.professionMode = function()
        local mode = professionMode()
        for key, control in pairs(modeButtons) do control:SetEnabled(key ~= mode) end
        return mode
    end
    local guildPanel = contrastPanel(window.professions)
    guildPanel:SetPoint("TOPRIGHT", -9, -40)
    guildPanel:SetPoint("BOTTOMRIGHT", -9, 9)
    guildPanel:SetWidth(285)
    heading(guildPanel, L["Guild members"], 14, -13)
    window.rosterLabel = heading(guildPanel, "", 14, -33)
    local recipePanel = panel(window.professions, 0, nil, .72)
    window.guildPanel, window.recipePanel = guildPanel, recipePanel
    if addon.recipeFinder then
        window.finder = addon.recipeFinder.create(window.professions, addon.finderContext())
        window.finder:SetPoint("TOPLEFT", 9, -40)
        window.finder:SetPoint("BOTTOMRIGHT", -9, 9)
    end
    recipePanel:SetPoint("TOPLEFT", 9, -40)
    recipePanel:SetPoint("BOTTOMRIGHT", guildPanel, "BOTTOMLEFT", -7, 0)
    window.memberLabel = heading(recipePanel, "", 14, -44)
    local orderHint = orderText(recipePanel, 14, -64, 31)
    orderHint:SetFontObject(GameFontHighlightSmall)
    orderHint:SetText(L["Expand a profession and click Place order next to the recipe you want."])
    search = CreateFrame("EditBox", nil, recipePanel, "InputBoxTemplate")
    search:SetSize(320, 24)
    search:SetPoint("TOPLEFT", 19, -10)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    heading(recipePanel, L["Character, profession or recipe"], 355, -16)
    window.renderPlayers = list(guildPanel, 12, -56, -35, 14, 237, 21)
    window.renderRecipes, window.recipeScroll = list(recipePanel, 12, -87, -36, 14, 590, 24, recipeTooltip)
    search:SetScript("OnTextChanged", function()
        window.recipeScroll:SetVerticalScroll(0)
        refresh()
    end)

    buildRosterView()
    window.log = panel(window)
    window.log:SetPoint("TOPLEFT", 14, -46)
    window.log:SetPoint("BOTTOMRIGHT", -14, 13)
    heading(window.log, L["Sync and received data"], 13, -13)
    local export = button(window.log, L["Export diagnostics"], 160, 750, -9, showDiagnostics)
    export:ClearAllPoints()
    export:SetPoint("TOPRIGHT", -18, -9)
    window.renderLog = list(window.log, 13, -38, -36, 14, 879, 23)
    window:SetScript("OnHide", function()
        if orderMenu then orderMenu:Hide() end
        GameTooltip:Hide()
    end)
    local function showRoster()
        activeTab = "roster"
        updateRoster()
        if database and C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
        if preference("bankAutoRequest") then requestBankSnapshot() end
        refresh()
    end
    window:SetScript("OnShow", showRoster)
    showRoster()
end

updateGuildShortcut = function()
    local enabled = ForeverGuildSettings and ForeverGuildSettings.guildShortcut == true
    if not enabled then
        if guildShortcut then guildShortcut:Hide() end
        return
    end
    if InCombatLockdown and InCombatLockdown() then return end
    local native = _G.GuildMicroButton or _G.CommunitiesMicroButton
    if not native then return end
    if not guildShortcut then
        local shortcut = CreateFrame("Button", nil, native)
        shortcut:SetAllPoints()
        shortcut:SetFrameLevel(native:GetFrameLevel() + 8)
        shortcut:RegisterForClicks("LeftButtonUp")
        local backing = shortcut:CreateTexture(nil, "ARTWORK")
        backing:SetSize(20, 24)
        backing:SetPoint("CENTER", 0, -1)
        backing:SetColorTexture(.055, .030, .017, 1)

        local emblem = shortcut:CreateTexture(nil, "ARTWORK", nil, 1)
        emblem:SetSize(20, 20)
        emblem:SetPoint("CENTER", backing, "CENTER")
        emblem:SetTexture(addonIcon)
        emblem:SetTexCoord(.035, .965, .035, .965)

        local highlight = shortcut:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints(backing)
        highlight:SetColorTexture(.94, .65, .29, .18)
        highlight:SetBlendMode("ADD")
        shortcut:SetScript("OnClick", function()
            local ok, err = pcall(toggle)
            if not ok then reportError("guild shortcut", err) end
        end)
        iconTooltip(shortcut, "ForeverGuild", L["Opens the guild overview."])
        guildShortcut = shortcut
    end
    guildShortcut:Show()
end

local function createMinimapIcon()
    if not Minimap then return end
    local icon = CreateFrame("Button", "ForeverGuildMinimapButton", Minimap)
    minimapIcon = icon
    icon:SetSize(32, 32)
    icon:SetPoint("TOPLEFT", Minimap, "TOPLEFT", 8, -8)
    icon:SetFrameLevel(Minimap:GetFrameLevel() + 8)
    icon:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local image = icon:CreateTexture(nil, "ARTWORK")
    image:SetSize(21, 21)
    image:SetPoint("CENTER")
    image:SetTexture(addonIcon)
    local border = icon:CreateTexture(nil, "OVERLAY")
    border:SetSize(52, 52)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    icon:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")
    icon:SetScript("OnClick", function(_, mouseButton)
        local action = mouseButton == "RightButton" and showDiagnostics or toggle
        local ok, err = pcall(action)
        if not ok then reportError("minimap", err) end
    end)
    iconTooltip(icon, "ForeverGuild", L["Left click: overview · Right click: diagnostic export"])
    icon:SetShown(preference("minimap"))
end

-- Counters at the tabs and the minimap letter: one shared source (Notices.lua).
updateOrderNotice = function()
    addon.notices.refresh()
end

local function createOrderNotice()
    if not Minimap or orderNotice then return end
    local host = addon.notices.host
    host.guild = function() return guildKey end
    host.window = function() return window end
    host.inCombat = uiInCombat
    host.openNotes = function() addon.marketUI.showNotes(addon.marketContext()) end
    host.openSettings = function() showSettings("notifyGeneral") end
    host.legacyUnread = function(guild) return orderBook and guild and (orderBook.unread(guild)) or 0 end
    addon.notices.extra.orders = function() return addon.marketUI.actionKeys(addon.marketContext()) end
    addon.notices.extra.board = function() return addon.eventsUI.badgeKeys(addon.eventContext()) end
    orderNotice = addon.notices.createMinimap()
    updateOrderNotice()
end

-- Access for the crafting marketplace (Market.lua, Board.lua, MarketUI.lua). Messages
-- use the existing order channel; nothing is sent outside the guild transport.
function addon.marketContext()
    if addon.marketCtx then return addon.marketCtx end
    local function member(name)
        return name and (roster[name] or roster[fullName(name)])
    end
    local ctx = {}
    ctx.boardIcon = addon.moduleIcons and addon.moduleIcons.board
    ctx.player = function() return player end
    ctx.guild = function() return guildKey end
    ctx.clock = orderClock
    ctx.normalize = function(name) return name and fullName(name) end
    ctx.same = function(name) return name ~= nil and (name == player or fullName(name) == player) end
    ctx.key = function(order) return addon.board.id(order.owner, order.token) end
    ctx.ready = function() return database ~= nil and orderChannel ~= nil and orderChannel ~= false and guildKey == guildIdentity() end
    ctx.canPost = function() return addon.boardCan("order") and true or false end
    ctx.isOnline = function(name) local entry = member(name); return entry ~= nil and entry.online == true end
    ctx.displayName = function(name)
        local entry = member(name)
        return entry and entry.displayName or (name and name:match("^[^-]+")) or "–"
    end
    ctx.whisper = function(name)
        local entry = member(name)
        if ChatFrame_SendTell and name then ChatFrame_SendTell((entry and entry.target) or name) end
    end
    ctx.describe = describeOrderRecipe
    ctx.recipeName = recipeName
    ctx.recipeTooltip = recipeTooltip
    ctx.skill = function(recipe) return addon.recipeSkills and addon.recipeSkills[recipe] end
    ctx.materials = function(recipe) return recipe and orderBook.materials(recipe) end
    ctx.itemName = function(id)
        recipeItemDetails(id)
        local cached = itemDetails[id]
        local getName = C_Item and C_Item.GetItemNameByID
        return (cached and cached.name) or (getName and getName(id)) or ("Item #" .. id)
    end
    ctx.itemIcon = function(id)
        return C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id) or "Interface\\Icons\\INV_Misc_QuestionMark"
    end
    ctx.knows = function(recipe)
        for _, profession in pairs(ForeverGuildCharacter or {}) do
            if type(profession) == "table" and profession.recipes and profession.recipes[recipe] then return true end
        end
        return false
    end
    ctx.crafters = function(recipe)
        local found = {}
        for name, profile in pairs(database or {}) do
            if name ~= player and roster[name] and type(profile) == "table" then
                for _, profession in pairs(profile.professions or {}) do
                    if type(profession) == "table" and profession.recipes and profession.recipes[recipe] then
                        local online = roster[name].online
                        found[#found + 1] = { name = name, online = online, label = roster[name].displayName
                            .. (online and ("  |cff73dc73" .. L["Online"] .. "|r") or ("  |cff9b9389" .. L["Offline"] .. "|r")) }
                        break
                    end
                end
            end
        end
        table.sort(found, function(a, b)
            if a.online ~= b.online then return a.online and true or false end
            return a.label < b.label
        end)
        return found
    end
    ctx.supportsMarket = function(name) return addon.market.supports(guildKey, name) end
    -- Central orderability check (RecipeFinder.lua): TRADEABLE, SERVICE, NON_TRADEABLE or UNKNOWN.
    ctx.orderStatus = function(recipe, professionID)
        local status = addon.recipeFinder.recipeTradeStatus(recipe, professionID, addon.finderContext())
        return status
    end
    ctx.hidden = function(order) return addon.boardRights.hidden(guildKey, "O", order.owner, order.token) ~= nil end
    ctx.mayModerate = function() return addon.boardMayModerate("O") and true or false end
    ctx.moderate = function(order) addon.boardModerate("O", order.owner, order.token); queueRefresh() end
    ctx.legacyOrders = function() return ForeverGuildOrders end
    ctx.isArchived = function(key) return addon.market.isArchived(guildKey, key) end
    ctx.archive = function(key, archived)
        addon.market.archive(guildKey, key, orderClock(), archived)
        if archived ~= false then addon.market.markRead(guildKey, key) end
        if updateOrderNotice then updateOrderNotice() end
        queueRefresh()
    end
    ctx.removeLocal = function(key, legacy)
        if legacy then
            orderBook.removeLocal(key)
            addon.market.remove(guildKey, key, orderClock())
        else
            addon.board.removeLocal(guildKey, key, orderClock())
        end
        addon.market.markRead(guildKey, key)
        if updateOrderNotice then updateOrderNotice() end
        queueRefresh()
    end
    ctx.legacyWithdraw = function(key)
        orderBook.withdraw(key)
        queueRefresh()
    end
    ctx.belongs = function(order) return orderBook.belongsToGuild(order, guildKey) end
    ctx.legacyRead = function(key) if orderBook.markRead(key) and updateOrderNotice then updateOrderNotice() end end
    ctx.legacySetDone = function(key, done)
        orderBook.setDone(key, done, guildKey)
        dispatchOrders()
        queueRefresh()
    end
    ctx.legacySend = function(name, recipe, quantity, professionID)
        if not database or guildKey ~= guildIdentity() then return end
        local _, token = orderBook.packet(recipe, quantity)
        if not token then return end
        orderBook.track(token, name, recipe, quantity, professionID, roster[name] and roster[name].target or name, guildKey)
        dispatchOrders()
        queueRefresh()
    end
    ctx.create = function(fields)
        if not ctx.ready() then return end
        local order = addon.board.create(guildKey, player, fields, broadcastOrder)
        queueRefresh()
        return order
    end
    ctx.editOrder = function(order, fields)
        if not ctx.ready() then return false end
        local ok = addon.board.edit(guildKey, order, fields, broadcastOrder)
        queueRefresh()
        return ok
    end
    ctx.act = function(order, action, arg, text)
        if not ctx.ready() then return end
        addon.board.action(order, player, action, broadcastOrder, sendOrderMessage, orderClock(), arg, text, guildKey)
        queueRefresh()
    end
    ctx.edit = function(order) orderDialog = addon.marketUI.openDialog(ctx, { order = order }) end
    ctx.reorder = function(order) orderDialog = addon.marketUI.openDialog(ctx, { copy = order }) end
    ctx.openCatalog = function() openBoardCatalog() end
    addon.tourContext = function()
        return { window = function() return window end, openTab = function(tab) addon.openMainTab(tab) end,
            inCombat = uiInCombat, icon = addonIcon, button = button,
            officer = function()
                return addon.partnerMaster() or guildPermission("CanEditPublicNote") or guildPermission("CanEditMOTD")
            end,
            -- Opening these windows only shows them; nothing is saved by the tour. An already
            -- open character setup is reused so unsaved choices are kept.
            openSetup = function(reuse)
                if reuse and setupDialog then setupDialog:Show(); return setupDialog end
                showSetup()
                return setupDialog
            end,
            openNotes = function() addon.marketUI.showNotes(ctx); return _G.ForeverGuildMarketNotes end,
            openSettings = function()
                local current = _G.ForeverGuildSettingsWindow
                if current and current:IsShown() then return current end
                showSettings()
                return _G.ForeverGuildSettingsWindow
            end,
            setupWindow = function() return setupDialog end,
            settingsWindow = function() return _G.ForeverGuildSettingsWindow end,
            notesWindow = function() return _G.ForeverGuildMarketNotes end,
            currentTab = function() return activeTab end,
            mainShown = function() return window ~= nil and window:IsShown() end,
            hideMain = function() if window then window:Hide() end end,
            restoreMain = function(shown, tab)
                if shown then addon.openMainTab(tab) elseif window then window:Hide() end
            end,
            -- Further ForeverGuild windows that are hidden during the tour.
            otherWindows = function()
                return { orderDialog, window and window.boardCatalog, _G.ForeverGuildEventWizard, _G.ForeverGuildEventSignup,
                    _G.ForeverGuildEventConfirm, _G.ForeverGuildEventMessage, _G.ForeverGuildEventReminder, exportFrame,
                    _G.ForeverGuildMarketPrompt, _G.ForeverGuildLegacyOrders, orderMenu }
            end }
    end
    -- Used by the settings window and the tour (defined before toggle()).
    addon.openMainTab = function(tab)
        if uiInCombat() then return end
        if not window or not window:IsShown() then toggle() end
        if not window then return end
        activeTab = tab
        refresh()
    end
    ctx.openTab = function(tab)
        if uiInCombat() then return end
        if not window or not window:IsShown() then toggle() end
        if not window then return end
        if window.setOrderTab then window.setOrderTab(tab) end
        activeTab = "orders"
        refresh()
    end
    ctx.openOrder = function(key)
        if uiInCombat() then return end
        if not window or not window:IsShown() then toggle() end
        if not window or not window.selectOrder then return end
        window.selectOrder(key)
        activeTab = "orders"
        refresh()
    end
    ctx.refresh = function() if activeTab == "orders" or activeTab == "board" then queueRefresh() end end
    ctx.updateNotice = function() if updateOrderNotice then updateOrderNotice() end end
    ctx.finder = function() return addon.finderContext() end
    ctx.panel, ctx.contrastPanel, ctx.button, ctx.pageBackdrop = panel, contrastPanel, button, pageBackdrop
    ctx.icon = addonIcon
    ctx.inCombat = uiInCombat
    addon.marketCtx = ctx
    return ctx
end

-- Context for the guild bank page (BankUI.lua): display and the existing sync actions only.
function addon.bankContext()
    if addon.bankCtx then return addon.bankCtx end
    local ctx = {}
    ctx.guild = function() return guildKey end
    ctx.guildName = function() return guildKey and (GetGuildInfo("player") or guildKey) or "" end
    ctx.clock = orderClock
    ctx.lower = utf8Lower
    ctx.button = button
    ctx.displayName = function(name)
        local member = name and (roster[name] or roster[fullName(name)])
        return member and member.displayName or (name and name:match("^[^-]+")) or "–"
    end
    ctx.vaultOpen = function() return guildBankOpen and true or false end
    ctx.scanVault = function() return scanVisibleBank() end
    ctx.requestSnapshot = function() requestBankSnapshot() end
    ctx.openSettings = function() if not uiInCombat() then showSettings("guildBankView") end end
    addon.bankCtx = ctx
    return ctx
end

-- Small window with the character name selected, so it can be copied with Ctrl+C.
function addon.copyText(title, value)
    if uiInCombat() then return end
    local copy = addon.copyFrame
    if not copy then
        copy = CreateFrame("Frame", "ForeverGuildCopyName", UIParent, "BackdropTemplate")
        addon.copyFrame = copy
        copy:SetSize(320, 104)
        copy:SetPoint("CENTER", 0, 120)
        copy:SetFrameStrata("FULLSCREEN_DIALOG")
        copy:SetToplevel(true)
        copy:SetClampedToScreen(true)
        copy:EnableMouse(true)
        local base = copy:CreateTexture(nil, "BACKGROUND", nil, -8)
        base:SetPoint("TOPLEFT", 5, -5)
        base:SetPoint("BOTTOMRIGHT", -5, 5)
        base:SetColorTexture(.075, .055, .04, 1)
        copy:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 24,
            insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        copy.title = copy:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        copy.title:SetPoint("TOP", 0, -16)
        copy.edit = CreateFrame("EditBox", nil, copy, "InputBoxTemplate")
        copy.edit:SetSize(260, 22)
        copy.edit:SetPoint("TOP", 0, -40)
        copy.edit:SetAutoFocus(true)
        copy.edit:SetScript("OnEscapePressed", function() copy:Hide() end)
        copy.edit:SetScript("OnEnterPressed", function() copy:Hide() end)
        copy.edit:SetScript("OnTextChanged", function(self, user) if user then self:SetText(copy.value or ""); self:HighlightText() end end)
        copy.hint = copy:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        copy.hint:SetPoint("TOP", copy.edit, "BOTTOM", 0, -8)
        copy.hint:SetText(L["Press Ctrl+C to copy, Escape to close."])
        table.insert(UISpecialFrames, "ForeverGuildCopyName")
    end
    copy.value = value
    copy.title:SetText(title)
    copy:Show()
    copy.edit:SetText(value or "")
    copy.edit:SetFocus()
    copy.edit:HighlightText()
end

-- Right-click menu of a guild member (roster). Internal assignment by GUID (Identity.lua);
-- the character name is only passed to game APIs that need it (whisper, invite, friends).
-- Every action is a click of the player; nothing is sent or invited automatically.
function addon.memberMenu(name, owner)
    if uiInCombat() or not addon.eventsUI then return end
    local member = roster[name]
    if not member then return end
    local own = name == player
    local online = own or member.online == true
    local target = member.target or member.displayName
    local guid = addon.identity.guidOfRosterKey(name) or (own and addon.identity.selfGUID) or nil
    local entries = {}
    local function add(textValue, icon, func, disabled, tip)
        entries[#entries + 1] = { text = textValue, icon = "Interface\\Icons\\" .. icon, func = func,
            disabled = disabled and true or nil, tooltip = disabled and tip or nil }
    end
    local function divider() entries[#entries + 1] = { divider = true } end
    local offlineTip = L["Only possible while the character is online."]
    local missingTip = L["Not available in this client."]
    -- General player actions.
    if not own then
        add(L["Whisper"], "INV_Letter_02", function() ChatFrame_SendTell(target) end,
            not online or not ChatFrame_SendTell, not online and offlineTip or missingTip)
        local friends = C_FriendList
        local isFriend = false
        if friends and friends.GetFriendInfo then
            local ok, info = pcall(friends.GetFriendInfo, target)
            isFriend = ok and info ~= nil
        end
        local canAdd = friends and friends.AddFriend
        add(isFriend and L["Already on your friends list"] or L["Add friend"], "INV_Misc_GroupNeedMore",
            function() friends.AddFriend(target) end, isFriend or not canAdd,
            isFriend and L["This character is already on your friends list."] or missingTip)
        local invite = C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit
        local inGroup = (UnitInParty and UnitInParty(target)) or (UnitInRaid and UnitInRaid(target))
        local grouped = IsInGroup and IsInGroup()
        local leads = not grouped or (UnitIsGroupLeader and UnitIsGroupLeader("player"))
            or (UnitIsGroupAssistant and UnitIsGroupAssistant("player"))
        add(L["Invite to group"], "Spell_Holy_PrayerOfHealing", function() invite(target) end,
            not online or not invite or inGroup or not leads,
            (not online and offlineTip) or (inGroup and L["Already in your group."])
                or (not leads and L["Only the group leader or an assistant can invite."]) or missingTip)
        -- Inspecting needs a unit: the member must be the current target (checked by GUID).
        local targeted = guid ~= nil and UnitGUID and UnitGUID("target") == guid
        local canInspect = targeted and InspectUnit and (not CanInspect or CanInspect("target"))
        add(L["Inspect"], "INV_Misc_Spyglass_02", function() InspectUnit("target") end, not canInspect,
            (not InspectUnit and missingTip) or (not targeted and L["Target the character to inspect it."])
                or L["The character is too far away to inspect."])
    end
    add(L["Copy character name"], "INV_Scroll_03", function() addon.copyText(L["Character name"], member.displayName) end)
    divider()
    -- ForeverGuild functions.
    add(L["Show character profile"], "INV_Misc_Note_01", function()
        if not window or not window:IsShown() then toggle() end
        rosterSelected = name
        activeTab = "roster"
        refresh()
    end)
    local profile = own and ForeverGuildCharacter or (database and database[name] and database[name].professions)
    local hasProfessions = profile ~= nil and next(profile) ~= nil
    local function showRecipes()
        if not window or not window:IsShown() then toggle() end
        selected = name
        if search then search:SetText("") end
        if window.recipeScroll then window.recipeScroll:SetVerticalScroll(0) end
        activeTab = "professions"
        refresh()
    end
    add(L["View professions"], "Trade_BlackSmithing", showRecipes, not hasProfessions, L["No profession data from this character yet."])
    add(L["Create crafting order"], "INV_Hammer_20", showRecipes, own or not hasProfessions or not orderBook,
        own and L["Not possible for your own character."] or L["No profession data from this character yet."])
    -- Invitations to own open events: a prepared whisper the player sends with Enter.
    local ectx = addon.eventContext()
    local me, now = ectx.player(), ectx.clock()
    local invitable = {}
    for _, ev in pairs(guildKey and addon.events.all(guildKey) or {}) do
        if not ev.stub and ev.mode == "plan" and ev.status == "open" and addon.events.mayManage(ev, me)
            and addon.events.active(ev, now) then
            local signed = false
            for key, signup in pairs(ev.signups or {}) do
                if signup.state ~= "out" and addon.events.same(key, guid or name) then signed = true end
            end
            if not signed and not own then invitable[#invitable + 1] = ev end
        end
    end
    table.sort(invitable, function(a, b) return a.starts < b.starts end)
    if #invitable == 0 then
        add(L["Invite to an own event"], "INV_Misc_Note_02", nil, true,
            own and L["Not possible for your own character."] or L["You have no open event this member is not signed up for."])
    end
    for index, ev in ipairs(invitable) do
        if index > 4 then break end
        local title = addon.eventsUI.titleOf(ev)
        local when = addon.eventsUI.when(ev.starts, now)
        add(L["Invite to “%s”"]:format(title), "INV_Misc_Note_02", function()
            ChatFrame_OpenChat(("/w %s %s"):format(target, L["EVENT_INVITE_WHISPER"]:format(title, when)))
        end, not online or not ChatFrame_OpenChat, not online and offlineTip or missingTip)
    end
    divider()
    -- Administration (only with the matching rights).
    local canNote = guildPermission("CanEditPublicNote")
    add(L["Edit guild note"], "INV_Feather_05", function()
        if not window or not window:IsShown() then toggle() end
        if window.adminSelect then window.adminSelect(name) end
    end, not canNote, L["Your guild rank may not edit public notes."])
    local canRoles = canEditMember(name)
    add(L["Edit roles and specialization"], "Ability_Warrior_BattleShout", function()
        if not window or not window:IsShown() then toggle() end
        rosterSelected = name
        activeTab = "roster"
        refresh()
        if window.rosterDetailScroll then
            window.rosterDetailScroll:SetVerticalScroll(window.rosterDetailScroll:GetVerticalScrollRange())
        end
    end, not canRoles, L["Only the character itself or an officer can change roles."])
    local classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[member.class]
    addon.eventsUI.menu(owner, member.displayName, entries, {
        titleColor = classColor and { classColor.r, classColor.g, classColor.b } or nil,
        subtitle = ("%s %s · %s · %s"):format(L["Level"], tostring(member.level or "–"), member.className or "–",
            online and L["Online"] or L["Offline"]) })
end

-- Context for Groups & events (EventsUI.lua, EventWizard.lua).
function addon.eventContext()
    if addon.eventCtx then return addon.eventCtx end
    local market = addon.marketContext()
    local ctx = {}
    -- Members are addressed by GUID (Identity.lua); names only for display and game APIs.
    local function member(name)
        if not name then return nil end
        local key = addon.memberRosterKey(name)
        if key then return roster[key] or (key == player and roster[player]) or nil end
        if addon.identity.isGUID(name) then return nil end
        return roster[name] or roster[fullName(name)]
    end
    ctx.player = function() return addon.identity.selfId(player) end
    ctx.version = addonVersion
    ctx.guild = function() return guildKey end
    ctx.clock = orderClock
    ctx.ready = function() return database ~= nil and orderChannel ~= nil and orderChannel ~= false and guildKey == guildIdentity() end
    ctx.canPost = function() return guildKey ~= nil and addon.boardCan("group") and true or false end
    ctx.mayModerate = function() return guildKey ~= nil and addon.boardMayModerate("G") and true or false end
    ctx.moderate = function(ev) addon.boardModerate("G", ev.owner, ev.token) end
    ctx.hidden = function(ev) return guildKey ~= nil and addon.boardRights.hidden(guildKey, "G", ev.owner, ev.token) ~= nil end
    ctx.member = member
    ctx.isMember = function(name)
        if addon.events.same(name, ctx.player()) then return true end
        if addon.identity.ready() then return addon.identity.isMember(name) end
        return member(name) ~= nil or not next(roster)
    end
    ctx.isOnline = function(name) local entry = member(name); return entry ~= nil and entry.online == true end
    -- Posting right of an event's organizer, from this client's current rights data.
    ctx.ownerMayPost = function(name)
        if not next(roster) then return true end
        local key = addon.memberRosterKey(name)
        return key ~= nil and addon.boardCan("group", key) and true or false
    end
    ctx.refreshMain = function() if activeTab == "roster" or activeTab == "board" then queueRefresh() end end
    -- Faction names in this client's language (the event only carries the faction ID).
    ctx.factionName = function(id)
        local rep = C_Reputation
        if rep and rep.GetFactionDataByID then
            local ok, data = pcall(rep.GetFactionDataByID, id)
            if ok and type(data) == "table" and type(data.name) == "string" and data.name ~= "" then return data.name end
        end
        if GetFactionInfoByID then
            local ok, name = pcall(GetFactionInfoByID, id)
            if ok and type(name) == "string" and name ~= "" then return name end
        end
    end
    -- Tooltip line "Main: X" for a sign-up of a twink (setting; nothing about the sign-up changes).
    ctx.mainLine = function(tooltip, name)
        if addon.twinks.get("eventTooltip") then addon.twinks.tooltipLines(tooltip, name, L, true) end
    end
    ctx.displayName = function(name)
        local entry = member(name)
        if entry and entry.displayName then return entry.displayName end
        return addon.identity.nameOf(name) or "–"
    end
    ctx.whisper = function(name)
        local entry = member(name)
        local target = entry and entry.target or (not addon.identity.isGUID(name) and name) or addon.identity.nameOf(name)
        if ChatFrame_SendTell and target then ChatFrame_SendTell(target) end
    end
    ctx.canInvite = function() return (C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit) ~= nil end
    -- Inviting always needs the organizer's click; nothing is sent in the background.
    ctx.invite = function(name)
        local invite = C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit
        local entry = member(name)
        if invite and entry and entry.online and entry.target then invite(entry.target) end
    end
    ctx.send = function(packet) return broadcastOrder(packet) end
    ctx.lower = utf8Lower
    ctx.myLevel = function() return UnitLevel and UnitLevel("player") or 1 end
    ctx.myRoles = function()
        local mask, result = memberMask(player), ""
        for index, key in ipairs({ "T", "H", "D" }) do
            if hasRole(mask, roles[index].bit) then result = result .. key end
        end
        return result
    end
    ctx.resolveName = function(name)
        if not name or name == "" then return end
        local function id(key) return addon.identity.guidOfRosterKey(key) or key end
        if roster[name] then return id(name) end
        local full = fullName(name)
        if roster[full] then return id(full) end
        local wanted = utf8Lower(name)
        for key, entry in pairs(roster) do
            if utf8Lower(entry.displayName or "") == wanted or utf8Lower(key) == wanted then return id(key) end
        end
    end
    ctx.roleControl = function(parent, index, x, y) return roleControl(parent, roles[index], x, y) end
    ctx.panel, ctx.contrastPanel, ctx.button, ctx.icon = panel, contrastPanel, button, addonIcon
    ctx.inCombat = uiInCombat
    ctx.dungeons = function() return addon.groupDungeons end
    ctx.finder = function() return addon.finderContext(true) end
    ctx.itemName = market.itemName
    ctx.itemIcon = market.itemIcon
    ctx.recipeName = market.recipeName
    ctx.recipeTooltip = function(id) pcall(GameTooltip.SetHyperlink, GameTooltip, "spell:" .. id) end
    ctx.itemQualityColor = function(id)
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        local quality = getInfo and select(3, getInfo(id))
        local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
        return c and { c.r, c.g, c.b } or nil
    end
    ctx.partnerActive = function() return addon.partnerActive() and true or false end
    ctx.partnerEvents = function()
        local result = {}
        if not guildKey then return result end
        local known = addon.guildPartners.store(guildKey).known or {}
        for id, event in pairs(addon.guildPartners.events(guildKey)) do
            local partner = known[event.from]
            result[#result + 1] = { id = "partner:" .. id, owner = event.owner, token = event.token, rev = 1,
                cat = event.activity and "dungeon" or "other", mode = "plan", status = event.closed and "closed" or "open",
                title = event.title, starts = event.ends, dungeon = event.activity, model = "open", signups = {}, decisions = {},
                partnerGuild = partner and partner.name or "?" }
        end
        return result
    end
    -- Former dungeon dates (BoardNotes kind "G"), shown in the new view.
    ctx.legacy = function()
        local result = {}
        if not guildKey then return result end
        for _, note in pairs(addon.boardNotes.records(guildKey)) do
            if note.kind == "G" and (roster[note.owner] or note.owner == player or not next(roster)) then
                result[#result + 1] = addon.events.fromLegacy(note, function(name) return roster[name] ~= nil end)
            end
        end
        return result
    end
    ctx.legacyReply = function(ev)
        local note = guildKey and addon.boardNotes.records(guildKey)[ev.owner .. "/" .. ev.token]
        if not note or not ctx.ready() then return end
        local role
        if note.slots then
            local mine = ctx.myRoles()
            for _, key in ipairs({ "D", "H", "T" }) do
                if note.slots[key] > 0 and (mine == "" or mine:find(key, 1, true)) then role = key end
            end
            for _, key in ipairs({ "D", "H", "T" }) do if not role and note.slots[key] > 0 then role = key end end
        end
        addon.boardNotes.reply(note, player, orderClock(), broadcastOrder, role)
        addon.eventsUI.refresh()
    end
    ctx.legacyClose = function(ev)
        local note = guildKey and addon.boardNotes.records(guildKey)[ev.owner .. "/" .. ev.token]
        if note and note.owner == player and ctx.ready() then addon.boardNotes.close(note, player, broadcastOrder) end
        addon.eventsUI.refresh()
    end
    ctx.boardTab = function() return window and window.boardTab end
    -- Guild members for the co-organizer list.
    ctx.members = function()
        local result = {}
        for key, entry in pairs(roster) do
            local mask, letters = memberMask(key), ""
            for index, role in ipairs({ "T", "H", "D" }) do
                if hasRole(mask, roles[index].bit) then letters = letters .. role end
            end
            local okSpec, spec = pcall(function() return specName(entry.class, ownSpec(key)) end)
            result[#result + 1] = { name = addon.identity.guidOfRosterKey(key) or key, displayName = entry.displayName or key,
                class = entry.class, level = entry.level, online = entry.online == true, roles = letters,
                spec = okSpec and spec or nil, target = entry.target }
        end
        return result
    end
    -- Known roles (letters) of a member, for the automatic role of a manual entry.
    ctx.memberRoles = function(name)
        local key = addon.memberRosterKey(name) or name
        local mask, letters = memberMask(key), ""
        for index, role in ipairs({ "T", "H", "D" }) do
            if hasRole(mask, roles[index].bit) then letters = letters .. role end
        end
        return letters
    end
    -- Opens the member in the guild overview (profile with professions and roles).
    ctx.showMember = function(name)
        name = addon.memberRosterKey(name) or name
        if uiInCombat() or not roster[name] then return end
        if not window or not window:IsShown() then toggle() end
        if not window then return end
        if window.rosterSearch and window.rosterSearch.SetText then window.rosterSearch:SetText("") end
        rosterSelected = name
        activeTab = "roster"
        refresh()
    end
    -- Player interactions for the participant menu (same data and rules as the roster menu).
    local function targetOf(name)
        local entry = member(name)
        return entry and (entry.target or entry.displayName) or nil
    end
    ctx.canAddFriend = function() return C_FriendList ~= nil and C_FriendList.AddFriend ~= nil end
    ctx.isFriend = function(name)
        local target = targetOf(name)
        if not (target and C_FriendList and C_FriendList.GetFriendInfo) then return false end
        local ok, info = pcall(C_FriendList.GetFriendInfo, target)
        return ok and info ~= nil
    end
    ctx.addFriend = function(name)
        local target = targetOf(name)
        if target and C_FriendList and C_FriendList.AddFriend then C_FriendList.AddFriend(target) end
    end
    ctx.hasProfessions = function(name)
        local key = addon.memberRosterKey(name) or name
        local profile = key == player and ForeverGuildCharacter or (database and database[key] and database[key].professions)
        return profile ~= nil and next(profile) ~= nil
    end
    ctx.showProfessions = function(name)
        local key = addon.memberRosterKey(name) or name
        if uiInCombat() or not roster[key] then return end
        if not window or not window:IsShown() then toggle() end
        if not window then return end
        selected = key
        if search then search:SetText("") end
        if window.recipeScroll then window.recipeScroll:SetVerticalScroll(0) end
        activeTab = "professions"
        refresh()
    end
    ctx.openEvent = function(id)
        if uiInCombat() then return end
        if not window or not window:IsShown() then toggle() end
        if not window then return end
        activeTab = "board"
        refresh()
        if window.showBoardSection then window.showBoardSection("G") end
        addon.eventsUI.select(id)
    end
    addon.eventCtx = ctx
    return ctx
end

local function captureBankGold()
    if guildBankOpen and guildKey == guildIdentity() and guildBank.captureBalance(guildKey) then
        if preference("bankShare") then guildBank.shareBalance(guildKey, enqueue) end
        if activeTab == "bank" then queueRefresh() end
    end
end

local function captureBankTab(index, populatedOnly)
    local changed, captured = guildBank.capture(guildKey, index, populatedOnly)
    if captured and preference("bankShare") then
        guildBank.queueShare(captured)
        guildBank.share(guildKey, enqueue)
    end
    if changed and activeTab == "bank" then queueRefresh() end
    return captured ~= nil
end

local function guildBankInteraction()
    return Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.GuildBanker
end

scanVisibleBank = function()
    local interaction = guildBankInteraction()
    local manager = C_PlayerInteractionManager
    local interacting = interaction and manager and manager.IsInteractingWithNpcOfType
        and manager.IsInteractingWithNpcOfType(interaction)
    local nativeVisible = GuildBankFrame and GuildBankFrame:IsShown()
    if not guildBank or not guildKey or guildKey ~= guildIdentity()
        or not (guildBankOpen or interacting or nativeVisible) then return end
    local found = false
    local count = GetNumGuildBankTabs and GetNumGuildBankTabs() or 0
    for index = 1, math.min(count, 8) do
        if captureBankTab(index, true) then found = true end
    end
    if count == 0 then found = captureBankTab(nil, true) end
    return found
end

local function queryBankTabs(scan, first)
    if bankScan ~= scan or not guildBankOpen or scan.guild ~= guildIdentity() then return end
    local index = guildBank.queryNext(first)
    if not index then
        bankScan = nil
        local current = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
        if scan.original and scan.original > 0 and scan.index == current and current ~= scan.original and SetCurrentGuildBankTab then
            local ok = pcall(SetCurrentGuildBankTab, scan.original)
            if ok and QueryGuildBankTab and GetCurrentGuildBankTab() == scan.original then
                pcall(QueryGuildBankTab, scan.original)
            end
        end
        return
    end
    scan.index, scan.received = index, false
    after(3, function()
        if bankScan == scan and scan.index == index then
            if GetCurrentGuildBankTab() == index then queryBankTabs(scan, index + 1)
            else bankScan = nil end
        end
    end)
end

startBankScan = function()
    if guildBankOpen then return end
    guildBankOpen = guildBank ~= nil and guildKey ~= nil and guildKey == guildIdentity()
    if not guildBankOpen then return end
    guildBank.beginScan()
    local scan = { guild = guildKey }
    bankScan = scan
    after(.7, function()
        if bankScan ~= scan or scan.guild ~= guildIdentity() then return end
        scanVisibleBank()
        captureBankGold()
        scan.original = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
        queryBankTabs(scan, 1)
    end)
    local openedGuild = guildKey
    after(2, function()
        if guildBankOpen and openedGuild == guildKey then scanVisibleBank() end
    end)
end

local function initializePlayer()
    -- Saved data from an earlier version exists: an existing user, not a first start.
    addon.existingUser = ForeverGuildDB ~= nil or ForeverGuildSettings ~= nil
    ForeverGuildDB = ForeverGuildDB or {}
    ForeverGuildSettings = ForeverGuildSettings or {}
    ForeverGuildRoles = ForeverGuildRoles or {}
    ForeverGuildRoleRecords = ForeverGuildRoleRecords or {}
    ForeverGuildLog = ForeverGuildLog or {}
    ForeverGuildCharacter = ForeverGuildCharacter or {}
    ForeverGuildDiscoveredRecipes = ForeverGuildDiscoveredRecipes or {}
    ForeverGuildEventSync = type(ForeverGuildEventSync) == "table" and ForeverGuildEventSync or {}
    addon.events.attach(ForeverGuildEventSync)
    ForeverGuildIdentity = type(ForeverGuildIdentity) == "table" and ForeverGuildIdentity or {}
    addon.identity.attach(ForeverGuildIdentity)
    -- Realm of this client for the name parser ("" on WoW Forever: no realm names there).
    addon.events.localRealm = (GetNormalizedRealmName and GetNormalizedRealmName()) or ""
    addon.identity.localRealm = addon.events.localRealm
    addon.events.lower, addon.identity.lower = utf8Lower, utf8Lower
    -- Character identity is the Blizzard GUID; names are resolved through the guild's member data.
    addon.events.resolve = addon.identity.guidOf
    -- Same player (own characters, or announced by both sides): sign-ups are one per player, see Events.lua.
    addon.events.sameplayer = function(a, b) return addon.players.same(a, b) end
    addon.events.familyOf = function(name) return addon.players.family(name) end
    addon.events.nameOf = function(id) return addon.identity.nameOf(id) end
    addon.identity.selfGUID = UnitGUID and UnitGUID("player") or nil
    player = fullName(UnitFullName("player"))
    -- Main & twinks: the own character is registered, the chat tag hooks into Blizzard's pre-send notification and
    -- changes of the assignment are shared (only if the player allowed it) and shown.
    do
        local twinks = addon.twinks
        twinks.onError = function(err) diagnose("ERROR", "chattag", err) end
        twinks.register(player and player:match("^[^-]+"))
        if not twinks.install() then diagnose("WARN", "chattag", "Chat tag unavailable: no pre-send notification") end
        twinks.LISTENERS[#twinks.LISTENERS + 1] = function() publishLink(); queueRefresh() end
    end
    registered = registerMessagePrefix(prefix)
    roleChannel = registerMessagePrefix(rolePrefix)
    orderChannel = orderBook and registerMessagePrefix(orderBook.prefix)
    if orderBook and not orderChannel then diagnose("WARN", "orders", "Addon channel unavailable; local queue remains active") end
    updateSkills()
    diagnose(registered and "INFO" or "WARN", "login", registered and "Addon channel registered" or "Addon channel registration failed")
    updateGuild()
    ForeverGuildItemCache = ForeverGuildItemCache or {}
    local cacheKey = tostring(select(2, GetBuildInfo())) .. ":" .. GetLocale()
    if ForeverGuildItemCache.key ~= cacheKey or type(ForeverGuildItemCache.items) ~= "table" then
        ForeverGuildItemCache = { key = cacheKey, items = {} }
    end
    itemDetails = ForeverGuildItemCache.items
    preloadRecipeItems()
    createMinimapIcon()
    createOrderNotice()
    addon.marketUI.attach(addon.marketContext())
    updateGuildShortcut()
    after(5, requestSync)
    after(12, function() publishLink(true) end)
    queueBackgroundScan(8)
    after(6, maybeShowSetup)
    -- Existing users only get a hint; new accounts see the welcome window once.
    after(9, function()
        addon.marketContext()
        if addon.tourContext and not uiInCombat() then addon.tour.maybeWelcome(addon.tourContext(), addon.existingUser) end
    end)
    after(300 + math.random(0, 60), periodicSync)
    addon.eventPump.start()
    if orderBook then after(5, pollOrders) end
end

local function handleItemData(itemID, success)
    if recipeLoad.finish then recipeLoad.finish(itemID, not not success) end
    if pendingItems[itemID] then
        pendingItems[itemID] = nil
        if success then
            recipeItemDetails(itemID)
            if addon.recipeFinder then addon.recipeFinder.invalidateItems() end
            queueRefresh()
            local catalog = window and window.boardCatalog
            if catalog and catalog:IsShown() then
                catalog.updateProgress()
                catalog.queueItemRefresh()
            end
            local dialog = orderDialog
            if dialog and dialog:IsShown() and not dialog.itemRefreshPending then
                dialog.itemRefreshPending = true
                after(.25, function()
                    dialog.itemRefreshPending = nil
                    if dialog:IsShown() then addon.marketUI.updateDialog(addon.marketContext()) end
                end)
            end
        end
    end
end

-- Explicit two-client transport probe. It does not transmit board or guild data.
function addon.partnerProbe(target, incoming)
    local probe = addon.probe
    if not orderChannel or not chat or not chat.SendAddonMessage or not target then return end
    if incoming then
        if not probe or probe.untilTime < GetTime() or fullName(target) ~= probe.key then return end
        if incoming == "P:PROBE" then
            pcall(chat.SendAddonMessage, orderBook.prefix, "P:PROBE_ACK", "WHISPER", target)
        elseif incoming ~= "P:PROBE_ACK" then return end
        print((L["ForeverGuild · Partner probe received from %s."]):format(target))
        return
    end
    target = target:match("^%s*(.-)%s*$")
    if target == "" or #target > 115 or target:find("[%c|:]") then return end
    addon.probe = { key = fullName(target), untilTime = GetTime() + 120 }
    local ok, result = pcall(chat.SendAddonMessage, orderBook.prefix, "P:PROBE", "WHISPER", target)
    local accepted = Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.Success or 0
    if ok and (result == nil or result == true or result == accepted) then
        print(L["ForeverGuild · Partner probe sent. Waiting for a reply."])
    else
        print(L["ForeverGuild · The WoW client did not send the partner probe."])
    end
end

local function handleGuildMessage(incomingPrefix, message, channel, sender)
    if channel == "WHISPER" and orderBook and incomingPrefix == orderBook.prefix
        and sender and message:sub(1, 4) == "P:E:" then
        if addon.partnerActive() and addon.guildPartners.receiveEvent(guildKey, sender, message, orderClock(),
            function(actual, expected) return utf8Lower(fullName(actual)) == utf8Lower(fullName(expected)) end)
            and activeTab == "board" then
            queueRefresh()
        end
        return
    end
    if channel == "WHISPER" and orderBook and incomingPrefix == orderBook.prefix
        and sender and message:sub(1, 4) == "P:L:" then
        if addon.partnerActive() and addon.guildPartners.receive(guildKey, sender, message, orderClock(),
            function(actual, expected) return utf8Lower(fullName(actual)) == utf8Lower(fullName(expected)) end,
            addon.sendPartnerMessage) and activeTab == "admin" then
            queueRefresh()
        end
        return
    end
    if channel == "WHISPER" and orderBook and incomingPrefix == orderBook.prefix
        and (message == "P:PROBE" or message == "P:PROBE_ACK") then
        addon.partnerProbe(sender, message)
        return
    end
    if channel ~= "GUILD" or not database or not sender or guildKey ~= guildIdentity() then return end
    if orderBook and incomingPrefix == orderBook.prefix then
        receiveOrderMessage(sender, message)
    elseif incomingPrefix == prefix then
        if guildBank and (message == "BQ" or message:sub(1, 2) == "B:") then
            local member = roleMemberKey(sender)
            if member == player then return end
            if not roster[member] then updateRoster(); member = roleMemberKey(sender) end
            if not roster[member] then return end
            if message == "BQ" then
                if preference("bankShare") and GetTime() - lastBankReply >= 30 then
                    lastBankReply = GetTime()
                    guildBank.share(guildKey, enqueue, true)
                end
            elseif guildBank.receive(guildKey, member, message) and activeTab == "bank" then
                queueRefresh()
            end
        else
            receive(message, sender)
        end
    elseif incomingPrefix == rolePrefix and memberRoles then
        if message:sub(1, 2) == "M:" then
            -- Voluntarily shared main/twink assignment (Twinks.lua); roles are untouched.
            if addon.twinks.receive(message, sender) then queueRefresh() end
            return
        end
        if message:sub(1, 2) == "F:" then
            -- Player identity announcement (Players.lua): which own characters the sender vouches for.
            if addon.players.receive(message, sender) then queueRefresh() end
            return
        end
        receiveRole(message, sender)
        if activeTab == "roster" then queueRefresh() end
    end
end

local function closeCombatWindows()
    for _, dialog in pairs({ window, _G.ForeverGuildSettingsWindow, setupDialog, exportFrame,
        orderDialog, orderMenu, window and window.boardCatalog, _G.ForeverGuildEventWizard, _G.ForeverGuildEventSignup,
        _G.ForeverGuildEventConfirm, _G.ForeverGuildEventMessage, _G.ForeverGuildMarketPrompt, _G.ForeverGuildLegacyOrders, _G.ForeverGuildMarketNotes }) do
        if type(dialog) == "table" and dialog.IsShown and dialog:IsShown() then dialog:Hide() end
    end
    if addon.tour then addon.tour.pauseForCombat() end
end

local function onEvent(_, event, ...)
    if event == "PLAYER_LOGIN" then
        initializePlayer()
    elseif event == "PLAYER_GUILD_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        if event == "PLAYER_ENTERING_WORLD" then
            updateGuildShortcut()
            createOrderNotice()
        end
        local previous = guildKey
        updateGuild()
        if guildKey and guildKey ~= previous then
            after(5, requestSync)
            queueBackgroundScan(8)
            after(6, maybeShowSetup)
        end
    elseif event == "PLAYER_REGEN_DISABLED" then
        closeCombatWindows()
    elseif event == "PLAYER_REGEN_ENABLED" then
        updateGuildShortcut()
        maybeShowSetup()
    elseif event == "SPELL_DATA_LOAD_RESULT" then
        local spellID, success = ...
        if success and addon.recipeCatalog[spellID] and not addon.recipeCatalog[spellID].name then
            if addon.recipeFinder then addon.recipeFinder.invalidateItems() end
            local catalog = window and window.boardCatalog
            if catalog and catalog:IsShown() then catalog.queueItemRefresh() end
            queueRefresh()
        end
    elseif event == "GET_ITEM_INFO_RECEIVED" or event == "ITEM_DATA_LOAD_RESULT" then
        handleItemData(...)
    elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        resizeMainWindow()
    elseif event == "GUILDBANKFRAME_OPENED" or event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        if event == "GUILDBANKFRAME_OPENED" or (guildBankInteraction() and (...) == guildBankInteraction()) then
            startBankScan()
        end
    elseif event == "GUILDBANKFRAME_CLOSED" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        if event == "GUILDBANKFRAME_CLOSED" or (guildBankInteraction() and (...) == guildBankInteraction()) then
            guildBankOpen, bankScan = false, nil
        end
    elseif event == "GUILDBANK_UPDATE_MONEY" then
        captureBankGold()
    elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
        if guildBankOpen and guildKey == guildIdentity() then
            local scan = bankScan
            if scan and scan.index then
                local index = scan.index
                if GetCurrentGuildBankTab() ~= index then
                    bankScan = nil
                    captureBankTab()
                elseif not scan.received then
                    scan.received = true
                    local function finishTab()
                        if bankScan ~= scan or scan.index ~= index or scan.guild ~= guildIdentity() then return end
                        if GetCurrentGuildBankTab() ~= index then bankScan = nil; return end
                        if captureBankTab(index) then
                            queryBankTabs(scan, index + 1)
                        else
                            scan.received = false
                        end
                    end
                    after(.25, finishTab)
                end
            else
                captureBankTab()
            end
        end
    elseif event == "GUILD_MOTD" then
        if activeTab == "admin" or activeTab == "board" then queueRefresh() end
    elseif event == "GUILD_ROSTER_UPDATE" then
        updateRoster()
        dispatchOrders()
        if next(roster) then addon.eventRetry.replay() end
        refresh()
    elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        local addonName, blockedAction = ...
        if addonName == "ForeverGuild" and window and window.admin and window.admin.lastEdit
            and GetTime() - window.admin.lastEdit < 3 then
            window.admin.blockedEdit = true
            window.admin.status:SetText(L["WoW blocked the change. Open WoW guild management."])
        end
        if addonName == "ForeverGuild" then diagnose("ERROR", event, blockedAction) end
        if addonName == "ForeverGuild" and backgroundScan then
            ForeverGuildBackgroundScan = false
            backgroundScan.ids = {}
            logEvent(L["Automatic profession opening was blocked by the client"])
        end
    elseif event == "CHAT_MSG_ADDON" then
        handleGuildMessage(...)
    elseif backgroundScan then
        silenceProfessionWindow()
    elseif event == "NEW_RECIPE_LEARNED" then
        scheduleScan()
        queueBackgroundScan(1)
    else
        scheduleScan()
    end
end

frame:SetScript("OnEvent", function(...)
    local _, event = ...
    local ok, err = pcall(onEvent, ...)
    if not ok then reportError(event, err) end
end)

for _, event in ipairs({
    "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
    "GUILDBANKFRAME_OPENED", "GUILDBANKFRAME_CLOSED", "GUILDBANKBAGSLOTS_CHANGED", "GUILDBANK_UPDATE_MONEY",
    "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT", "SPELL_DATA_LOAD_RESULT", "DISPLAY_SIZE_CHANGED", "UI_SCALE_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_GUILD_UPDATE", "GUILD_ROSTER_UPDATE", "GUILD_MOTD", "CHAT_MSG_ADDON",
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "NEW_RECIPE_LEARNED", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED", "SKILL_LINES_CHANGED",
}) do
    pcall(frame.RegisterEvent, frame, event)
end

SLASH_FOREVERGUILD1 = "/fguild"
SlashCmdList.FOREVERGUILD = function(message)
    local partner = message:match("^partnertest%s+(.+)$")
    if partner then addon.partnerProbe(partner); return end
    if message == "hidden" or message:match("^restore%s+%d+$") then
        local rows = guildKey and addon.boardRights.hiddenList(guildKey) or {}
        local index = tonumber(message:match("(%d+)$"))
        if index then
            local row = rows[index]
            if row and addon.boardRestore(row.kind, row.owner, row.token) then
                print(L["ForeverGuild · Post restored."])
            else
                print(L["ForeverGuild · Cannot restore (unknown number or missing permission)."])
            end
            return
        end
        local kinds = { O = L["Order"], G = L["Event"], A = L["Announcement"] }
        if #rows == 0 then print(L["ForeverGuild · No hidden posts."]) end
        for i, row in ipairs(rows) do
            print(("%d. %s · %s · %s %s"):format(i, kinds[row.kind] or row.kind, row.owner,
                L["hidden by"], row.by or "?"))
        end
        if #rows > 0 then print(L["Restore: /fguild restore <number>"]) end
        return
    end
    local relayName = message:match("^partnerrelay%s*(.*)$")
    if relayName then
        if not addon.partnerMaster() then
            print(L["ForeverGuild · Only the guild master can set the relay."])
            return
        end
        local state = addon.guildPartners.store(guildKey)
        state.relay = relayName ~= "" and fullName(relayName) or nil
        print((L["ForeverGuild · Relay: %s. Partner guilds need your new connection code afterwards."]):format(state.relay or player))
        return
    end
    local phaseArg = message:match("^calwrite%s*(%a?)$")
    if phaseArg then
        -- Blizzard calendar: native writes are released phase by phase after their client acceptance (see EventCalendar.lua)
        local eventsUI = addon.eventsUI
        local chosen = phaseArg:upper()
        if chosen ~= "" and eventsUI and chosen:match("^[ABCD]$") then eventsUI.set("calWritePhase", chosen) end
        print((L["ForeverGuild · Calendar write phase: %s (A read only, B publish, C update, D participants). Change: /fguild calwrite A|B|C|D"]):format(
            addon.eventCalendar and addon.eventCalendar.writePhase() or "A"))
        return
    end
    if message == "settings" then
        showSettings()
        return
    end
    local bindRecipe = message:match("^bindcheck%s+#?(%d+)$")
    if bindRecipe then
        -- Diagnosis of the orderability decision for one recipe or spell ID.
        local text = addon.recipeFinder.diagnose(tonumber(bindRecipe), nil, addon.finderContext())
        print("ForeverGuild · " .. text)
        diagnose("INFO", "bindcheck", text)
        return
    end
    if message == "setup" then
        showSetup()
        return
    end
    if message == "debug" then
        local ok, err = pcall(showDiagnostics)
        if not ok then reportError("export", err) end
        return
    end
    if message == "scan on" or message == "scan off" then
        ForeverGuildBackgroundScan = message == "scan on"
        if ForeverGuildBackgroundScan then queueBackgroundScan(.5)
        elseif backgroundScan then backgroundScan.ids = {} end
        print(ForeverGuildBackgroundScan and L["ForeverGuild · Background scan enabled"]
            or L["ForeverGuild · Background scan disabled"])
        return
    end
    local ok, err = pcall(toggle)
    if not ok then reportError("window", err) end
end
