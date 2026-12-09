local _, addon = ...
-- Main & twinks: the player's own characters grouped under a main character, an optional chat tag, and a voluntary,
-- revocable share of the assignment inside the guild.
--
-- Design notes (see also .claude-context/ARCHITECTURE.md):
--   * Identity is the Blizzard GUID of Identity.lua. No second character database and no name guessing: the own
--     characters are registered when they log in (saved.own), assignments are made by the player and nothing is ever
--     derived from similar names or guild notes.
--   * Data lives in the existing ForeverGuildIdentity variable: saved.own / saved.family (account wide, the player's
--     own choices) and saved.guilds[guild].links (assignments other members chose to share, by their GUID).
--   * Sync: one small message "M:<revision>:<main GUID>" (or "M:<revision>:-" to revoke) on the existing role prefix,
--     sent by the twink itself, so the server-reported sender is the identity. Nothing is sent unless the player
--     switched sharing on, and a revoke is sent once.
--   * Chat tag: Blizzard's own extension point for addons, EventRegistry "ChatFrame.OnEditBoxPreSendText", which the
--     chat edit box triggers right before it sends typed text. No game function is replaced or wrapped, so no taint
--     and no effect on other chat addons. Only text the player typed in the chat input is touched: macros, slash
--     commands (already handled before the hook), emotes, system and addon messages never pass there.
local tw = {}
addon.twinks = tw

tw.MAX_BYTES = 255 -- native limit of one chat message
tw.TAG_MAX = 24    -- characters of a tag
tw.LISTENERS = {}

local DEFAULTS = {
    enabled = false, custom = false, tag = "", onlyTwinks = true,
    guild = true, officer = false, party = false, raid = false, whisper = false,
    eventTooltip = true,
}
tw.DEFAULTS = DEFAULTS

-- Chat types of the edit box and the setting that controls each of them.
tw.CHANNELS = {
    GUILD = "guild", OFFICER = "officer",
    PARTY = "party", PARTY_LEADER = "party", INSTANCE_CHAT = "party", INSTANCE_CHAT_LEADER = "party",
    RAID = "raid", RAID_LEADER = "raid",
    WHISPER = "whisper",
}

-- Game access (replaceable in tests).
tw.api = {
    guid = function() return UnitGUID and UnitGUID("player") or nil end,
    unitName = function() return _G.UnitName and _G.UnitName("player") or nil end,
    classFile = function() if UnitClass then return select(2, UnitClass("player")) end end,
    level = function() return UnitLevel and UnitLevel("player") or nil end,
    now = function() return GetServerTime and GetServerTime() or time() end,
}

local MAX_LISTED = 6
local function identity() return addon.identity end
local function isGUID(value) return identity().isGUID(value) end

------------------------------------------------------------------------------
-- Settings (account wide, ForeverGuildSettings.twinks; only values that differ from the default are stored)
------------------------------------------------------------------------------
local function settingsTable()
    ForeverGuildSettings = type(ForeverGuildSettings) == "table" and ForeverGuildSettings or {}
    if type(ForeverGuildSettings.twinks) ~= "table" then ForeverGuildSettings.twinks = {} end
    return ForeverGuildSettings.twinks
end

function tw.get(key)
    local value = settingsTable()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

local function changed()
    for _, listener in ipairs(tw.LISTENERS) do pcall(listener) end
end
tw.changed = changed

function tw.set(key, value)
    local settings = settingsTable()
    if value == DEFAULTS[key] then settings[key] = nil else settings[key] = value end
    changed()
end

------------------------------------------------------------------------------
-- Own characters and the assignment (saved in ForeverGuildIdentity)
------------------------------------------------------------------------------
local function saved() return identity().saved end

local function ownTable()
    local data = saved()
    if type(data.own) ~= "table" then data.own = {} end
    return data.own
end

local function family()
    local data = saved()
    if type(data.family) ~= "table" then data.family = {} end
    local f = data.family
    if type(f.links) ~= "table" then f.links = {} end       -- own twink GUID -> own main GUID
    if type(f.excluded) ~= "table" then f.excluded = {} end -- own characters the player took out of the twinks
    if type(f.published) ~= "table" then f.published = {} end -- own character GUID -> main GUID last shared
    f.rev = tonumber(f.rev) or 0
    return f
end

tw.data = family -- the account's family table (read by Players.lua, which adds the player identity on top)

-- GUIDs of the characters this account has logged in with (the local proof of "this is mine").
function tw.ownGUIDs()
    local list = {}
    for guid in pairs(ownTable()) do list[#list + 1] = guid end
    table.sort(list)
    return list
end

-- Main of an own character. With a main set, every other own character is a twink of it, unless the player removed
-- that character's assignment (excluded). An explicit link (older saves) names the main too.
local function ownMain(guid)
    local f = family()
    if not f.main or guid == f.main or not ownTable()[guid] or f.excluded[guid] then return nil end
    return f.links[guid] or f.main
end

local function revision()
    local f = family()
    local now = tw.api.now() * 1000
    f.rev = math.max(f.rev + 1, now)
    return f.rev
end

-- First name of a character ("Sonarok Nimrison" -> "Sonarok"); the chat tag is built from it.
function tw.givenName(name)
    if type(name) ~= "string" then return nil end
    return name:match("^%s*([^%s%-]+)")
end

-- Registers the character that is logged in. nameHint: its name as ForeverGuild knows it.
function tw.register(nameHint)
    local guid = tw.api.guid()
    if not isGUID(guid) then return nil end
    local own = ownTable()
    local entry = own[guid] or {}
    own[guid] = entry
    local ident = identity()
    local name = (ident.members[guid] and ident.members[guid].name) or nameHint or tw.api.unitName() or entry.name
    if type(name) == "string" and name ~= "" then entry.name = name:match("^([^%-]+)") or name end
    entry.classFile = tw.api.classFile() or entry.classFile
    entry.level = tw.api.level() or entry.level
    entry.seen = tw.api.now()
    return entry, guid
end

function tw.isOwn(guid) return guid ~= nil and ownTable()[guid] ~= nil end

-- The account's characters, the main first, then by name.
function tw.ownList()
    local f = family()
    local list = {}
    for guid, entry in pairs(ownTable()) do
        local role = guid == f.main and "main" or (ownMain(guid) and "twink") or nil
        list[#list + 1] = { guid = guid, name = entry.name or guid, classFile = entry.classFile, level = entry.level,
            role = role, current = guid == tw.api.guid() }
    end
    table.sort(list, function(a, b)
        if (a.role == "main") ~= (b.role == "main") then return a.role == "main" end
        return (a.name or "") < (b.name or "")
    end)
    return list
end

function tw.mainGUID() return family().main end

-- The main character of this account (nil: not set). Switching re-points the existing twinks to the new main.
function tw.setMain(guid)
    local f = family()
    if guid ~= nil and not ownTable()[guid] then return false end
    local old = f.main
    if guid == old then return true end
    if guid == nil then
        f.main = nil
        f.links = {}
        f.excluded = {}
    else
        f.main = guid
        f.links[guid] = nil
        f.excluded[guid] = nil
        if old then
            for twink, target in pairs(f.links) do if target == old then f.links[twink] = guid end end
        end
    end
    revision()
    changed()
    return true
end

function tw.addTwink(guid)
    local f = family()
    if not f.main or guid == f.main or not ownTable()[guid] then return false end
    f.links[guid] = f.main
    f.excluded[guid] = nil
    revision()
    changed()
    return true
end

function tw.removeTwink(guid)
    local f = family()
    if not ownMain(guid) then return false end
    f.links[guid] = nil
    f.excluded[guid] = true
    revision()
    changed()
    return true
end

-- Member view, own character: the same data as the settings page, seen from the logged in character.
-- -> { guid, role = "main"|"twink"|nil, main = guid of its main (twink), candidates = the other own characters }
function tw.currentAssignment()
    local guid = tw.api.guid()
    local f = family()
    local info = { guid = guid, candidates = {} }
    if guid and ownTable()[guid] then
        info.role = guid == f.main and "main" or (ownMain(guid) and "twink") or nil
        info.main = ownMain(guid)
    end
    for _, item in ipairs(tw.ownList()) do
        if item.guid ~= guid then info.candidates[#info.candidates + 1] = item end
    end
    return info
end

-- The main that would become a twink by this change (the caller asks first), nil if none changes.
-- role "main": the logged in character becomes the main; role "twink": mainGUID is the main of this character.
function tw.changesMain(role, mainGUID)
    local f = family()
    local newMain = role == "main" and tw.api.guid() or mainGUID
    if f.main and newMain and f.main ~= newMain then return f.main end
    return nil
end

-- Sets the role of the logged in character. A different main re-points the assignments (setMain); the former main is
-- a twink of the new one afterwards. Always the account-wide data of the settings page, nothing of its own.
function tw.assignCurrent(role, mainGUID)
    local guid = tw.api.guid()
    if not guid or not ownTable()[guid] then return false end
    if role == "main" then return tw.setMain(guid) end
    if role ~= "twink" or not mainGUID or mainGUID == guid or not ownTable()[mainGUID] then return false end
    if family().main ~= mainGUID then tw.setMain(mainGUID) end
    if ownMain(guid) == mainGUID then return true end
    return tw.addTwink(guid)
end

-- Read-only lines for any member (the shared assignment): "Main character" / "Twink of X" (+ the known twinks).
function tw.readOnlyLines(value, L)
    local info = tw.describe(value)
    if not info then return {} end
    if info.role == "twink" then return { L["Twink of %s"]:format(info.mainName) } end
    local lines = { L["Main character"] }
    if #info.twinks > 0 then
        local names = {}
        for index, twink in ipairs(info.twinks) do
            if index > MAX_LISTED then names[#names + 1] = ("+%d"):format(#info.twinks - MAX_LISTED); break end
            names[#names + 1] = twink.name
        end
        lines[2] = L["Twinks: %s"]:format(table.concat(names, ", "))
    end
    return lines
end

-- Sharing of the assignment inside the guild (default off).
function tw.shareEnabled() return family().share == true end

function tw.setShare(value)
    local f = family()
    f.share = value and true or nil
    revision()
    changed()
end

------------------------------------------------------------------------------
-- Assignments of other members (shared by them, saved per guild)
------------------------------------------------------------------------------
local function guildLinks(create)
    local key = identity().currentGuild
    if not key then return nil end
    local guilds = saved().guilds
    if type(guilds) ~= "table" then return nil end
    local entry = guilds[key]
    if not entry then
        if not create then return nil end
        entry = {}
        guilds[key] = entry
    end
    if type(entry.links) ~= "table" then
        if not create then return nil end
        entry.links = {}
    end
    return entry.links
end

-- A GUID from a GUID or any spelling of a name (own characters also when the guild list does not know them).
local function resolve(value)
    if value == nil then return nil end
    if isGUID(value) then return value end
    local ident = identity()
    local guid = ident.guidOf(value)
    if guid then return guid end
    local key = type(value) == "string" and ident.nameKey(value)
    if key then
        for ownGUID, entry in pairs(ownTable()) do
            if entry.name and ident.nameKey(entry.name) == key then return ownGUID end
        end
    end
end
tw.resolve = resolve

local function nameOfGUID(guid)
    if not guid then return nil end
    local own = ownTable()[guid]
    return identity().nameOf(guid) or (own and own.name) or nil
end
tw.nameOf = nameOfGUID

-- Main GUID of a twink, nil if it is no (known) twink. The own characters follow the own assignment.
function tw.mainOf(value)
    local guid = resolve(value)
    if not guid then return nil end
    if ownTable()[guid] then return ownMain(guid) end
    local links = guildLinks(false)
    local link = links and links[guid]
    return link and link.main or nil
end

-- Twinks (GUIDs) of a main character, own and shared ones, by name.
function tw.twinksOf(value)
    local main = resolve(value)
    if not main then return {} end
    local seen, list = {}, {}
    local function add(guid) if not seen[guid] then seen[guid] = true; list[#list + 1] = guid end end
    for ownGUID in pairs(ownTable()) do if ownMain(ownGUID) == main then add(ownGUID) end end
    for twink, link in pairs(guildLinks(false) or {}) do
        if link.main == main and not ownTable()[twink] then add(twink) end
    end
    table.sort(list, function(a, b) return (nameOfGUID(a) or "") < (nameOfGUID(b) or "") end)
    return list
end

-- "main", "twink" or nil for characters nothing is known about.
function tw.roleOf(value)
    local guid = resolve(value)
    if not guid then return nil end
    if tw.mainOf(guid) then return "twink" end
    if guid == family().main then return "main" end
    if #tw.twinksOf(guid) > 0 then return "main" end
    return nil
end

-- Everything the member views need: role, the main (guid, name) and the twins (list of guid, name).
function tw.describe(value)
    local guid = resolve(value)
    if not guid then return nil end
    local role = tw.roleOf(guid)
    if not role then return nil end
    local info = { guid = guid, role = role, twinks = {} }
    if role == "twink" then
        info.main = tw.mainOf(guid)
        info.mainName = nameOfGUID(info.main)
        if not info.mainName then return nil end -- the main is not known by name: nothing to show
    else
        for _, twink in ipairs(tw.twinksOf(guid)) do
            local name = nameOfGUID(twink)
            if name then info.twinks[#info.twinks + 1] = { guid = twink, name = name } end
        end
    end
    return info
end

-- The other characters of the same player (main and twinks), by name.
function tw.linked(value)
    local guid = resolve(value)
    if not guid then return {} end
    local main = tw.mainOf(guid) or (#tw.twinksOf(guid) > 0 and guid) or nil
    if not main then return {} end
    local list = {}
    local function add(other, role)
        local name = other ~= guid and nameOfGUID(other)
        if name then list[#list + 1] = { guid = other, name = name, role = role } end
    end
    add(main, "main")
    for _, twink in ipairs(tw.twinksOf(main)) do add(twink, "twink") end
    return list
end

-- Drops assignments of characters that are no longer in the guild (when the member list is known).
function tw.prune()
    local ident = identity()
    local links = guildLinks(false)
    if not links or not ident.ready() then return 0 end
    local removed = 0
    for twink, link in pairs(links) do
        if not ident.members[twink] or (link.main and not ident.members[link.main]) then
            links[twink] = nil
            removed = removed + 1
        end
    end
    return removed
end

------------------------------------------------------------------------------
-- Sync: one message per assignment change, on the existing role prefix
------------------------------------------------------------------------------
-- The message the logged in character should send now, and the function that records it as sent. Nothing is
-- offered while sharing was never on; a revoke is offered once.
function tw.outgoing()
    local guid = tw.api.guid()
    if not isGUID(guid) or not ownTable()[guid] then return nil end
    local f = family()
    local desired = f.share and ownMain(guid) or nil
    local current = f.published[guid]
    if desired == nil and current == nil then return nil end
    local message = ("M:%.0f:%s"):format(f.rev, desired or "-")
    return message, function() f.published[guid] = desired end, desired ~= current
end

-- Incoming "M:<revision>:<GUID or ->". The sender (as the server reports it) is the twink.
function tw.receive(message, sender)
    local rev, main = tostring(message):match("^M:(%d+):(.+)$")
    if not rev then return false end
    rev = tonumber(rev)
    local ident = identity()
    local guid = ident.sender(sender)
    if not guid or guid == ident.selfGUID then return false end
    if rev > tw.api.now() * 1000 + 60000 then return false end
    local links = guildLinks(true)
    if not links then return false end
    local previous = links[guid]
    if previous and rev <= previous.rev then return false end
    if main == "-" then
        links[guid] = { rev = rev, at = tw.api.now() }
    elseif isGUID(main) and main ~= guid and (not ident.ready() or ident.members[main]) then
        links[guid] = { rev = rev, main = main, at = tw.api.now() }
    else
        return false
    end
    changed()
    return true
end

------------------------------------------------------------------------------
-- Chat tag
------------------------------------------------------------------------------
-- A tag without characters that could break the message, at most TAG_MAX characters (UTF-8 aware).
function tw.sanitize(text)
    if type(text) ~= "string" then return "" end
    text = text:gsub("|", ""):gsub("[%[%]{}]", ""):gsub("%c", " "):gsub("%s+", " ")
    text = text:match("^%s*(.-)%s*$") or ""
    local count, cut = 0, #text
    local position = 1
    while position <= #text do
        local lead = text:byte(position)
        local length = lead >= 240 and 4 or lead >= 224 and 3 or lead >= 192 and 2 or 1
        count = count + 1
        if count > tw.TAG_MAX then cut = position - 1; break end
        position = position + length
    end
    return (text:sub(1, cut):match("^%s*(.-)%s*$")) or ""
end

-- The tag the logged in character puts in front of its messages, nil for none.
function tw.currentTag()
    if not tw.get("enabled") then return nil end
    local guid = tw.api.guid()
    local f = family()
    local mainOfThis = guid and ownMain(guid) or nil
    local twink = mainOfThis ~= nil
    if tw.get("onlyTwinks") and not twink then return nil end
    local text = tw.get("custom") and tw.sanitize(tw.get("tag")) or ""
    if text == "" then
        local main = mainOfThis or f.main
        text = tw.sanitize(tw.givenName(main and nameOfGUID(main)) or "")
    end
    return text ~= "" and text or nil
end

-- The message with the tag in front, or the unchanged message (setting off, channel not selected, nothing to
-- tag, tag already there, or the result would exceed the native length).
function tw.apply(text, chatType)
    if type(text) ~= "string" or text == "" then return text end
    local group = tw.CHANNELS[chatType]
    if not group or not tw.get("enabled") or not tw.get(group) then return text end
    if text:find("^%s*$") or text:sub(1, 1) == "/" then return text end
    local tag = tw.currentTag()
    if not tag then return text end
    local prefix = "[" .. tag .. "] "
    if text:sub(1, #prefix) == prefix or text == "[" .. tag .. "]" then return text end
    local result = prefix .. text
    if #result > tw.MAX_BYTES then
        tw.skippedLong = (tw.skippedLong or 0) + 1
        return text
    end
    return result
end

-- Blizzard calls this right before the chat edit box sends typed text; the text may still be changed here.
function tw.onPreSend(...)
    local editBox
    for index = 1, select("#", ...) do
        local value = select(index, ...)
        if type(value) == "table" and type(value.GetChatType) == "function" and type(value.GetText) == "function" then
            editBox = value
            break
        end
    end
    if not editBox then return end
    local chatType, text = editBox:GetChatType(), editBox:GetText()
    local result = tw.apply(text, chatType)
    if result ~= text then editBox:SetText(result) end
end

function tw.install()
    if tw.installed then return true end
    if not (EventRegistry and EventRegistry.RegisterCallback) then return false end
    EventRegistry:RegisterCallback("ChatFrame.OnEditBoxPreSendText", function(...)
        local ok, err = pcall(tw.onPreSend, ...)
        if not ok and tw.onError then tw.onError(err) end
    end, tw)
    tw.installed = true
    return true
end

-- Preview of the message of the logged in character: "[Guild] [Name]: [Tag] Text".
function tw.preview(L)
    local chatType = "GUILD"
    for _, candidate in ipairs({ "GUILD", "OFFICER", "PARTY", "RAID", "WHISPER" }) do
        if tw.get(tw.CHANNELS[candidate]) then chatType = candidate; break end
    end
    local sample = L["Good morning everyone!"]
    local result = tw.apply(sample, chatType)
    local guid = tw.api.guid()
    local name = tw.givenName(guid and nameOfGUID(guid)) or tw.api.unitName() or "?"
    local labels = { GUILD = _G.GUILD or "Guild", OFFICER = _G.OFFICER or "Officer", PARTY = _G.PARTY or "Party",
        RAID = _G.RAID or "Raid", WHISPER = _G.WHISPER or "Whisper" }
    local line = ("[%s] [%s]: %s"):format(labels[chatType], name, result)
    local info = _G.ChatTypeInfo and _G.ChatTypeInfo[chatType]
    if info then
        line = ("|cff%02x%02x%02x%s|r"):format((info.r or 1) * 255, (info.g or 1) * 255, (info.b or 1) * 255, line)
    end
    local note
    if not tw.get("enabled") then note = L["The chat tag is switched off."]
    elseif result == sample then note = L["This character sends no tag in this channel."] end
    return line, note
end

------------------------------------------------------------------------------
-- Tooltip lines (member roster, event sign-ups): dezent, one or two lines
------------------------------------------------------------------------------
local BLUE = { .55, .82, 1 }

-- value: GUID or name. onlyTwink: only the "Main: X" line of a twink (event tooltips). -> true if a line was added
function tw.tooltipLines(tooltip, value, L, onlyTwink)
    local info = tw.describe(value)
    if not info then return false end
    if info.role == "twink" then
        tooltip:AddLine((onlyTwink and L["Main: %s"] or L["Main character: %s"]):format(info.mainName), BLUE[1], BLUE[2], BLUE[3])
        return true
    end
    if onlyTwink or #info.twinks == 0 then return false end
    local names = {}
    for index, twink in ipairs(info.twinks) do
        if index > MAX_LISTED then names[#names + 1] = ("+%d"):format(#info.twinks - MAX_LISTED); break end
        names[#names + 1] = twink.name
    end
    tooltip:AddLine(L["Twinks: %s"]:format(table.concat(names, ", ")), BLUE[1], BLUE[2], BLUE[3], true)
    return true
end

-- Small marker for the member list ("" for characters nothing is known about).
function tw.marker(value)
    local role = tw.roleOf(value)
    if role == "main" then return " |TInterface\\GroupFrame\\UI-Group-LeaderIcon:12:12|t" end
    if role == "twink" then return " |TInterface\\GroupFrame\\UI-Group-AssistantIcon:12:12|t" end
    return ""
end

------------------------------------------------------------------------------
-- Settings page "Main & Twinks"
------------------------------------------------------------------------------
function tw.registerSettings(S, L)
    if tw.settingsRegistered then return end
    tw.settingsRegistered = true
    S.page("twinks", "general", "Main & Twinks")
    local function check(key, label, desc, info)
        S.add({ page = "twinks", kind = "check", label = label, desc = desc, info = info, scope = "account",
            default = DEFAULTS[key], get = function() return tw.get(key) end, set = function(value) tw.set(key, value) end,
            enabled = key ~= "enabled" and function() return tw.get("enabled") end or nil })
    end
    check("enabled", L["Enable chat tag"],
        L["Puts a tag in front of the messages you type, so everyone in the channel sees whose character this is."],
        L["The tag becomes part of the sent message, so it is visible without ForeverGuild. Macros, slash commands, emotes and addon messages are never changed."])
    S.add({ page = "twinks", kind = "choice", label = L["Main character"], scope = "account", default = "none",
        desc = L["One of your own characters that ForeverGuild has seen. A character appears here after its first login with this version."],
        options = function()
            local options = { { "none", L["Not set"] } }
            for _, entry in ipairs(tw.ownList()) do options[#options + 1] = { entry.guid, entry.name } end
            return options
        end,
        get = function() return tw.mainGUID() or "none" end,
        set = function(value) tw.setMain(value ~= "none" and value or nil) end })
    check("custom", L["Use custom tag"], L["Uses the text below instead of the main character's first name."])
    S.add({ page = "twinks", kind = "custom", label = L["Custom tag"], scope = "account",
        desc = L["Up to 24 characters; brackets and special markup are removed."],
        enabled = function() return tw.get("enabled") and tw.get("custom") end,
        build = function(container, entry)
            local box = CreateFrame("EditBox", nil, container, "InputBoxTemplate")
            box:SetSize(220, 20)
            box:SetPoint("TOPLEFT", 6, 0)
            box:SetAutoFocus(false)
            box:SetMaxLetters(tw.TAG_MAX * 4)
            box:SetScript("OnEscapePressed", box.ClearFocus)
            box:SetScript("OnEnterPressed", box.ClearFocus)
            box:SetScript("OnTextChanged", function(self, user)
                if user then tw.set("tag", tw.sanitize(self:GetText())) end
            end)
            entry.box = box
        end,
        height = function() return 24 end,
        refresh = function(entry)
            if not entry.box:HasFocus() then entry.box:SetText(tw.get("tag")) end
            entry.box:SetEnabled(tw.get("enabled") and tw.get("custom"))
        end })
    check("onlyTwinks", L["Show the tag only on twinks"],
        L["Your main character sends its messages without a tag."])
    S.add({ page = "twinks", kind = "text", label = L["Channels"], scope = "account",
        desc = L["Only the selected channels get the tag; every other channel stays untouched."] })
    check("guild", L["Guild chat"], nil)
    check("officer", L["Officer chat"], nil)
    check("party", L["Party chat"], nil)
    check("raid", L["Raid chat"], nil)
    check("whisper", L["Whispers"], nil)
    -- Preview of the message, updated with every change.
    S.add({ page = "twinks", kind = "custom", label = L["Preview"], scope = "account",
        build = function(container, entry)
            entry.line = container:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
            entry.line:SetPoint("TOPLEFT", 6, -2)
            entry.line:SetPoint("RIGHT", -6, 0)
            entry.line:SetJustifyH("LEFT")
            entry.line:SetWordWrap(true)
            entry.note = container:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            entry.note:SetPoint("TOPLEFT", entry.line, "BOTTOMLEFT", 0, -3)
            entry.note:SetPoint("RIGHT", -6, 0)
            entry.note:SetJustifyH("LEFT")
            tw.previewEntry = entry
        end,
        height = function() return 50 end,
        refresh = function(entry)
            local line, note = tw.preview(L)
            entry.line:SetText(line)
            entry.note:SetText(note or "")
        end })
    -- The own characters: set the main, add or remove twinks.
    S.add({ page = "twinks", kind = "custom", label = L["Your characters"], scope = "account",
        desc = L["A character that is not listed yet appears after its next login."],
        info = L["With a main set, your other characters are its twinks; remove an assignment to take a character out. ForeverGuild never guesses from names or guild notes."],
        build = function(_, entry)
            entry.rows = {}
            tw.listEntry = entry
        end,
        height = function()
            local entry = tw.listEntry
            return entry and math.max(24, #tw.ownList() * 26 + 4) or 24
        end,
        refresh = function(entry)
            local list = tw.ownList()
            local container = entry.control
            local mainGUID = tw.mainGUID()
            for index, item in ipairs(list) do
                local row = entry.rows[index]
                if not row then
                    row = CreateFrame("Frame", nil, container)
                    row:SetHeight(24)
                    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    row.name:SetPoint("LEFT", 6, 0)
                    row.name:SetWidth(170)
                    row.name:SetJustifyH("LEFT")
                    row.role = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                    row.role:SetPoint("LEFT", row.name, "RIGHT", 6, 0)
                    row.role:SetWidth(110)
                    row.role:SetJustifyH("LEFT")
                    local function make(width)
                        local button = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
                        button:SetSize(width, 22)
                        return button
                    end
                    row.main = make(120)
                    row.main:SetPoint("LEFT", row.role, "RIGHT", 6, 0)
                    row.twink = make(140)
                    row.twink:SetPoint("LEFT", row.main, "RIGHT", 6, 0)
                    row.main:SetScript("OnClick", function(self) tw.setMain(self:GetParent().guid); tw.refreshPage() end)
                    row.twink:SetScript("OnClick", function(self)
                        local parent = self:GetParent()
                        if parent.role == "twink" then tw.removeTwink(parent.guid) else tw.addTwink(parent.guid) end
                        tw.refreshPage()
                    end)
                    entry.rows[index] = row
                end
                row.guid, row.role = item.guid, item.role
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", 0, -(index - 1) * 26)
                row:SetPoint("RIGHT")
                local color = _G.RAID_CLASS_COLORS and item.classFile and _G.RAID_CLASS_COLORS[item.classFile]
                row.name:SetText(item.name .. (item.current and ("  |cff9a9a9a(" .. L["this character"] .. ")|r") or ""))
                if color then row.name:SetTextColor(color.r, color.g, color.b) else row.name:SetTextColor(1, 1, 1) end
                row.role:SetText(item.role == "main" and L["Main character"] or item.role == "twink" and L["Twink"] or "")
                row.main:SetText(L["Make main"])
                row.main:SetShown(item.role ~= "main")
                row.twink:SetText(item.role == "twink" and L["Remove assignment"] or L["Add as twink"])
                row.twink:SetShown(item.role ~= "main")
                row.twink:SetEnabled(mainGUID ~= nil)
                row:Show()
            end
            for index = #list + 1, #entry.rows do entry.rows[index]:Hide() end
        end })
    S.add({ page = "twinks", kind = "check", label = L["Share assignment with the guild"], scope = "guild", default = false,
        desc = L["Lets guild members with ForeverGuild see whose twink a character is. Off by default; turning it off withdraws the assignment again."],
        info = L["Only the link from a twink to its main character is shared, nothing else about your account. Members without ForeverGuild see nothing. It also tells ForeverGuild members that these characters are one player, so a sign-up with several of them counts once."],
        get = function() return tw.shareEnabled() end,
        set = function(value) tw.setShare(value) end })
    check("eventTooltip", L["Show the main character in event tooltips"],
        L["Sign-ups of twinks show the main character in their tooltip. Nothing about the sign-up is changed."])
    -- Preview, enabled states and the list follow every change.
    tw.LISTENERS[#tw.LISTENERS + 1] = function()
        local frame = _G.ForeverGuildSettingsWindow
        if not (frame and frame:IsShown() and frame.current == "twinks") then return end
        for _, entry in ipairs(S.byPage.twinks) do
            if entry.sync and entry.frame then entry.sync() end
        end
    end
end

-- Rebuilds the settings page after a change of the list (keeps the scroll position).
function tw.refreshPage()
    local S = addon.settingsUI
    local frame = _G.ForeverGuildSettingsWindow
    if not (S and frame and frame:IsShown() and frame.current == "twinks") then return end
    local offset = frame.scroll and frame.scroll:GetVerticalScroll() or 0
    S.showPage("twinks")
    if frame.scroll then frame.scroll:SetVerticalScroll(math.min(offset, frame.scroll:GetVerticalScrollRange() or 0)) end
end
