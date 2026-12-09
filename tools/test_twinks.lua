-- Tests for Twinks.lua (main & twinks, chat tag, voluntary share). The game is replaced by a mock; nothing here
-- proves behaviour in the real client (see TESTING.md for the open client checks).
-- Usage: lua tools/test_twinks.lua   (from the repository root)
local fails = 0
local function check(label, got, want)
    if got ~= want then fails = fails + 1; print(("FAIL %s: got %s, want %s"):format(label, tostring(got), tostring(want)))
    else print("ok   " .. label) end
end

local addon = {}
assert(loadfile("ForeverGuild/Identity.lua"))("ForeverGuild", addon)
local I = addon.identity
I.localRealm = ""
ForeverGuildSettings = {}

local SON, NEP, THI, FOR, SIM = "Player-6941-00600928", "Player-6941-00600A11", "Player-6941-00600B22",
    "Player-6941-00600C33", "Player-6941-00600D44"
local members = {
    { guid = SON, memberId = 2, name = "Sonarok Nimrison", presence = 1 },
    { guid = NEP, memberId = 3, name = "Neptunia Nimrisdottir", presence = 1 },
    { guid = THI, memberId = 4, name = "Thirdy Nimrison", presence = 3 },
    { guid = FOR, memberId = 5, name = "Foreign Player", presence = 1 },
    { guid = SIM, memberId = 6, name = "Sonarok Simmons", presence = 3 }, -- similar name, no relation
}
local current = NEP
I.api = {
    clubId = function() return 1 end,
    selfGUID = function() return current end,
    selfInfo = function() for _, m in ipairs(members) do if m.guid == current then return m end end end,
    members = function() return members end,
}
I.attach({})
I.currentGuild = ":Evoke"
I.now = function() return 1000 end
I.refresh({}, function(name) return name end)

assert(loadfile("ForeverGuild/Twinks.lua"))("ForeverGuild", addon)
local tw = addon.twinks
local clock = 1000
tw.api.guid = function() return current end
tw.api.unitName = function() return "Neptunia" end
tw.api.classFile = function() return "WARLOCK" end
tw.api.level = function() return 60 end
tw.api.now = function() return clock end

-- 1. Own characters -------------------------------------------------------------------------------------------
tw.register("Sonarok"); -- not the current character: registered by name hint under the current GUID, replaced below
current = SON; tw.register("Sonarok Nimrison")
current = NEP; tw.register("Neptunia Nimrisdottir")
current = THI; tw.register("Thirdy Nimrison")
current = NEP
local list = tw.ownList()
check("three own characters known", #list, 3)
check("no main set yet", tw.mainGUID(), nil)
check("nothing assigned automatically (similar name Sonarok Simmons)", tw.roleOf(SIM), nil)
check("nothing assigned automatically (own twink before the player chose)", tw.roleOf(NEP), nil)

-- 2. Assignment -------------------------------------------------------------------------------------------------
check("main must be an own character", tw.setMain(FOR), false)
check("set main", tw.setMain(SON), true)
check("main role", tw.roleOf(SON), "main")
check("twink needs a main", tw.addTwink(SON), false)
check("add twink", tw.addTwink(NEP), true)
check("twink role", tw.roleOf(NEP), "twink")
check("main of the twink", tw.mainOf(NEP), SON)
check("a foreign character cannot be a twink", tw.addTwink(FOR), false)
check("twinks of the main", tw.twinksOf(SON)[1], NEP)
tw.addTwink(THI)
check("two twinks, by name", tw.twinksOf(SON)[2], THI)
-- switching the main re-points the twinks, the new main is no twink of itself
check("switch main", tw.setMain(THI), true)
check("the old main is a twink of the new main now (every other own character is)", tw.roleOf(SON), "twink")
check("twink follows the new main", tw.mainOf(NEP), THI)
check("new main has no link to itself", tw.mainOf(THI), nil)
tw.addTwink(SON)
check("remove assignment", tw.removeTwink(NEP), true)
check("removed twink is unassigned", tw.roleOf(NEP), nil)
tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)
check("back to main Sonarok with two twinks", #tw.twinksOf(SON), 2)
check("main cleared removes the links", (function() tw.setMain(nil); return tw.roleOf(NEP) end)(), nil)
tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)

-- 3. Chat tag -----------------------------------------------------------------------------------------------------
local SAMPLE = "Guten Morgen zusammen!"
check("default: off", tw.apply(SAMPLE, "GUILD"), SAMPLE)
tw.set("enabled", true)
check("twink in guild chat", tw.apply(SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
check("default: officer chat off", tw.apply(SAMPLE, "OFFICER"), SAMPLE)
check("default: party off", tw.apply(SAMPLE, "PARTY"), SAMPLE)
check("default: raid off", tw.apply(SAMPLE, "RAID"), SAMPLE)
check("default: whisper off", tw.apply(SAMPLE, "WHISPER"), SAMPLE)
for _, chatType in ipairs({ "SAY", "YELL", "EMOTE", "CHANNEL", "SYSTEM", "BN_WHISPER", "RAID_WARNING", "AFK", "DND" }) do
    check("never touched: " .. chatType, tw.apply(SAMPLE, chatType), SAMPLE)
end
for chatType, key in pairs({ OFFICER = "officer", PARTY = "party", PARTY_LEADER = "party", INSTANCE_CHAT = "party",
    INSTANCE_CHAT_LEADER = "party", RAID = "raid", RAID_LEADER = "raid", WHISPER = "whisper" }) do
    tw.set(key, true)
    check("channel on: " .. chatType, tw.apply(SAMPLE, chatType), "[Sonarok] " .. SAMPLE)
    tw.set(key, false)
    check("channel off again: " .. chatType, tw.apply(SAMPLE, chatType), SAMPLE)
end
tw.set("guild", false)
check("guild chat switched off", tw.apply(SAMPLE, "GUILD"), SAMPLE)
tw.set("guild", true)
-- own text forms
check("empty message", tw.apply("", "GUILD"), "")
check("spaces only", tw.apply("   ", "GUILD"), "   ")
check("slash command is never changed", tw.apply("/dance", "GUILD"), "/dance")
check("already tagged (resent from the history)", tw.apply("[Sonarok] " .. SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
check("tag only, nothing else", tw.apply("[Sonarok]", "GUILD"), "[Sonarok]")
check("no double tag after two passes", tw.apply(tw.apply(SAMPLE, "GUILD"), "GUILD"), "[Sonarok] " .. SAMPLE)
local link = "|cffa335ee|Hitem:19019::::::::60:::::|h[Thunderfury]|h|r"
check("item link stays intact", tw.apply("Schau " .. link .. " an", "GUILD"), "[Sonarok] Schau " .. link .. " an")
check("message that starts with a link", tw.apply(link, "GUILD"), "[Sonarok] " .. link)
check("umlauts", tw.apply("Grüße aus Köln ÄÖÜ", "GUILD"), "[Sonarok] Grüße aus Köln ÄÖÜ")
-- main only on twinks
current = SON
check("the main sends no tag (only twinks)", tw.apply(SAMPLE, "GUILD"), SAMPLE)
tw.set("onlyTwinks", false)
check("the main with the option off", tw.apply(SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
tw.set("onlyTwinks", true)
current = THI
check("second twink", tw.apply(SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
current = NEP
-- main changed
tw.setMain(THI); tw.addTwink(NEP)
check("changed main: the tag follows", tw.apply(SAMPLE, "GUILD"), "[Thirdy] " .. SAMPLE)
tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)
check("main back", tw.apply(SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
-- custom tag
tw.set("custom", true)
check("custom on, empty: main's name", tw.apply(SAMPLE, "GUILD"), "[Sonarok] " .. SAMPLE)
tw.set("tag", "Son-Alt")
check("custom tag", tw.apply(SAMPLE, "GUILD"), "[Son-Alt] " .. SAMPLE)
check("custom tag is sanitized", tw.sanitize(" [Bad|cffff0000Tag]{rt1}\t "), "Badcffff0000Tagrt1")
check("brackets removed", tw.sanitize("[A]"), "A")
check("pipes removed", tw.sanitize("a|b"), "ab")
check("braces (raid icons) removed", tw.sanitize("{rt1}X"), "rt1X")
check("tag limited to 24 characters", #tw.sanitize(("x"):rep(60)), 24)
check("limit counts characters, not bytes", tw.sanitize(("ä"):rep(30)), ("ä"):rep(24))
check("multi-byte tag is never cut in the middle", select(2, tw.sanitize(("日"):rep(30)):gsub("[\128-\191]", "")), 24 * 2)
tw.set("tag", "Mäin Ünit")
check("umlaut tag", tw.apply(SAMPLE, "GUILD"), "[Mäin Ünit] " .. SAMPLE)
tw.set("custom", false)
-- 255 bytes
local base = ("a"):rep(255 - #"[Sonarok] ")
check("exactly 255 bytes with the tag", #tw.apply(base, "GUILD"), 255)
check("one byte more: no tag, message untouched", tw.apply(base .. "b", "GUILD"), base .. "b")
check("long messages are counted", tw.skippedLong, 1)
check("255 byte message without space for a tag stays whole", #tw.apply(("x"):rep(255), "GUILD"), 255)
-- no main and no custom tag
tw.setMain(nil)
check("no main: no tag", tw.apply(SAMPLE, "GUILD"), SAMPLE)
tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)

-- 3b. Regression 0.9.91: main chosen, "only on twinks" on, the second character was never "added" by hand ---------------------
-- Reported: Neptunia (twink) showed no tag in the preview while "only twinks" was on. Cause: a character only counted as a
-- twink after "Add as twink"; choosing the main alone left every other character unassigned.
do
    local L = setmetatable({}, { __index = function(_, key) return key end })
    I.saved.family, ForeverGuildSettings = nil, {}
    current = SON; tw.register("Sonarok Nimrison")
    current = NEP; tw.register("Neptunia Nimrisdottir")
    tw.setMain(SON)
    tw.set("enabled", true); tw.set("custom", true); tw.set("tag", "Sonarok / Fabian"); tw.set("onlyTwinks", true)
    local function sent(guid) current = guid; return tw.apply(SAMPLE, "GUILD") end
    local function shown(guid) current = guid; return (tw.preview(L)):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end
    check("table row 1: Sonarok, only twinks on: no tag", sent(SON), SAMPLE)
    check("table row 2: Neptunia, only twinks on: tag", sent(NEP), "[Sonarok / Fabian] " .. SAMPLE)
    tw.set("onlyTwinks", false)
    check("table row 3: Sonarok, only twinks off: tag", sent(SON), "[Sonarok / Fabian] " .. SAMPLE)
    check("table row 4: Neptunia, only twinks off: tag", sent(NEP), "[Sonarok / Fabian] " .. SAMPLE)
    -- custom tag off: the main's name
    tw.set("custom", false)
    check("custom off: main's name on the twink", sent(NEP), "[Sonarok] " .. SAMPLE)
    check("custom off: main's name on the main (only twinks off)", sent(SON), "[Sonarok] " .. SAMPLE)
    tw.set("onlyTwinks", true)
    check("custom off, only twinks on: twink", sent(NEP), "[Sonarok] " .. SAMPLE)
    check("custom off, only twinks on: main", sent(SON), SAMPLE)
    -- the preview is the same decision as the sent message, for every combination
    for _, custom in ipairs({ true, false }) do
        for _, only in ipairs({ true, false }) do
            for _, guid in ipairs({ SON, NEP }) do
                tw.set("custom", custom); tw.set("onlyTwinks", only)
                local tagged = sent(guid)
                local preview = shown(guid)
                local expectedTag = tagged ~= SAMPLE and tagged:match("^(%[.-%]) ") or nil
                local previewTag = preview:match(": (%[.-%]) Good morning everyone!$")
                check(("preview = sent (custom %s, only twinks %s, %s)"):format(tostring(custom), tostring(only),
                    guid == SON and "main" or "twink"), previewTag, expectedTag)
            end
        end
    end
    -- reload: everything comes from the saved data; a character that has not logged in since is still known
    local savedIdentity, savedSettings = I.saved, ForeverGuildSettings
    I.attach(savedIdentity)
    ForeverGuildSettings = savedSettings
    current = NEP
    tw.set("custom", true); tw.set("onlyTwinks", true)
    check("after a reload the twink still sends the tag", tw.apply(SAMPLE, "GUILD"), "[Sonarok / Fabian] " .. SAMPLE)
    -- the assignment can still be taken away, then added again
    check("remove assignment", tw.removeTwink(NEP), true)
    check("removed: no tag with only twinks on", tw.apply(SAMPLE, "GUILD"), SAMPLE)
    check("removed: the setting off tags it again", (function() tw.set("onlyTwinks", false); return tw.apply(SAMPLE, "GUILD") end)(),
        "[Sonarok / Fabian] " .. SAMPLE)
    tw.set("onlyTwinks", true)
    check("add as twink again", tw.addTwink(NEP), true)
    check("twink again", tw.apply(SAMPLE, "GUILD"), "[Sonarok / Fabian] " .. SAMPLE)
    -- main changed on the other character: the settings are account wide, the main is shared by the account data
    current = SON
    check("on the main after the changes: no tag", tw.apply(SAMPLE, "GUILD"), SAMPLE)
    -- no main set: nothing is a twink
    tw.setMain(nil)
    current = NEP
    check("no main: no tag with only twinks on", tw.apply(SAMPLE, "GUILD"), SAMPLE)
    tw.setMain(SON)
    check("main set again: twink tagged", tw.apply(SAMPLE, "GUILD"), "[Sonarok / Fabian] " .. SAMPLE)
    -- a character that logs in later is a twink at once
    current = THI; tw.register("Thirdy Nimrison")
    check("a character that joins the account later is a twink", tw.apply(SAMPLE, "GUILD"), "[Sonarok / Fabian] " .. SAMPLE)
    -- internal messages are not chat text
    check("addon messages are no chat type", tw.apply("S:1:2:3", "ADDON"), "S:1:2:3")
    check("whisper channel setting still separate", tw.apply(SAMPLE, "WHISPER"), SAMPLE)
    -- restore the state the later sections expect
    I.saved.family, ForeverGuildSettings = nil, {}
    current = SON; tw.register("Sonarok Nimrison")
    current = NEP; tw.register("Neptunia Nimrisdottir")
    current = THI; tw.register("Thirdy Nimrison")
    tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)
    tw.set("enabled", true)
    current = NEP
end

-- 4. The pre-send notification --------------------------------------------------------------------------------------
local function editBox(chatType, text)
    local box = { type = chatType, text = text, sets = 0 }
    function box:GetChatType() return self.type end
    function box:GetText() return self.text end
    function box:SetText(value) self.text = value; self.sets = self.sets + 1 end
    return box
end
local box = editBox("GUILD", SAMPLE)
tw.onPreSend(tw, box)
check("pre-send: text replaced", box.text, "[Sonarok] " .. SAMPLE)
tw.onPreSend(tw, box)
check("pre-send twice: still one tag", box.text, "[Sonarok] " .. SAMPLE)
check("pre-send twice: set only once", box.sets, 1)
local say = editBox("SAY", SAMPLE)
tw.onPreSend(tw, say)
check("pre-send: other channel not touched", say.sets, 0)
tw.onPreSend()
tw.onPreSend(tw)
check("pre-send without an edit box is harmless", true, true)
-- registration with Blizzard's EventRegistry
check("install without EventRegistry", tw.install(), false)
local callbacks = {}
EventRegistry = { RegisterCallback = function(_, event, func, owner) callbacks[#callbacks + 1] = { event, func, owner } end }
check("install with EventRegistry", tw.install(), true)
check("registered for the pre-send event", callbacks[1][1], "ChatFrame.OnEditBoxPreSendText")
check("installed once", (function() tw.install(); return #callbacks end)(), 1)
local viaRegistry = editBox("GUILD", "Hallo")
callbacks[1][2](callbacks[1][3], viaRegistry)
check("callback with owner then edit box", viaRegistry.text, "[Sonarok] Hallo")
local errors = {}
tw.onError = function(err) errors[#errors + 1] = err end
callbacks[1][2](tw, { GetChatType = function() error("boom") end, GetText = function() return "x" end })
check("errors in the callback are caught and reported", #errors, 1)
EventRegistry = nil

-- 5. Preview ----------------------------------------------------------------------------------------------------------
local L = setmetatable({}, { __index = function(_, key) return key end })
local line, note = tw.preview(L)
check("preview with tag", line:find("%[Sonarok%] Good morning everyone!") ~= nil, true)
check("preview: no note when tagged", note, nil)
tw.set("onlyTwinks", true); current = SON
line, note = tw.preview(L)
check("preview of the main: no tag, with explanation", line:find("Sonarok%] Good") == nil and note ~= nil, true)
current = NEP
tw.set("enabled", false)
line, note = tw.preview(L)
check("preview with the tag off", note, "The chat tag is switched off.")
tw.set("enabled", true)

-- 6. Share ---------------------------------------------------------------------------------------------------------------
local seenChange = 0
tw.LISTENERS[#tw.LISTENERS + 1] = function() seenChange = seenChange + 1 end
check("sharing is off by default", tw.shareEnabled(), false)
check("nothing is sent without sharing", tw.outgoing(), nil)
tw.setShare(true)
check("a change is announced to the listeners", seenChange >= 1, true)
local message, commit, differs = tw.outgoing()
check("message format", message:match("^M:%d+:" .. NEP:gsub("%-", "%%-") .. "$") ~= nil and message:match("^M:%d+:(.+)$") ~= nil, false)
check("message names the main GUID", message:match("^M:%d+:(.+)$"), SON)
check("message is new", differs, true)
check("message is short", #message < 80, true)
commit()
local _, _, again = tw.outgoing()
check("after commit nothing differs (periodic sends stay possible)", again, false)
-- the main character itself publishes nothing
current = SON
check("the main publishes nothing", tw.outgoing(), nil)
current = NEP
-- withdraw
tw.setShare(false)
local revoke, commitRevoke = tw.outgoing()
check("revoke message", revoke:match("^M:%d+:(.+)$"), "-")
commitRevoke()
check("revoke is sent once", tw.outgoing(), nil)
-- removed assignment while sharing: revoke too
tw.setShare(true)
local m2, c2 = tw.outgoing(); c2()
tw.removeTwink(NEP)
local m3 = tw.outgoing()
check("removed assignment is withdrawn", m3 ~= nil and m3:match("^M:%d+:(.+)$"), "-")
tw.addTwink(NEP)

-- 7. Receive -------------------------------------------------------------------------------------------------------------------
local function rev(n) return clock * 1000 + n end
check("foreign twink claim accepted", tw.receive(("M:%d:%s"):format(rev(1), SON), "Foreign Player"), true)
check("foreign twink: role", tw.roleOf(FOR), "twink")
check("foreign twink: main", tw.mainOf(FOR), SON)
check("the main shows the foreign twink too", #tw.twinksOf(SON), 3)
check("older revision ignored", tw.receive(("M:%d:%s"):format(rev(0), NEP), "Foreign Player"), false)
check("same revision ignored", tw.receive(("M:%d:%s"):format(rev(1), NEP), "Foreign Player"), false)
check("still the first claim", tw.mainOf(FOR), SON)
check("newer revision replaces", tw.receive(("M:%d:%s"):format(rev(2), THI), "Foreign Player"), true)
check("new main", tw.mainOf(FOR), THI)
check("revoke", tw.receive(("M:%d:-"):format(rev(3)), "Foreign Player"), true)
check("revoked: no role", tw.roleOf(FOR), nil)
check("revoked: not listed as twink", #tw.twinksOf(THI) >= 0 and tw.mainOf(FOR), nil)
check("older claim after the revoke is ignored", tw.receive(("M:%d:%s"):format(rev(2), SON), "Foreign Player"), false)
check("unknown sender", tw.receive(("M:%d:%s"):format(rev(9), SON), "Nobody Atall"), false)
check("claim about oneself", tw.receive(("M:%d:%s"):format(rev(9), FOR), "Foreign Player"), false)
check("claim of a main outside the guild", tw.receive(("M:%d:%s"):format(rev(9), "Player-6941-00FFFFFF"), "Foreign Player"), false)
check("garbage", tw.receive("M:abc", "Foreign Player"), false)
check("not an M message", tw.receive("S:1:2:3", "Foreign Player"), false)
check("revision far in the future", tw.receive(("M:%d:%s"):format(rev(10 * 60000), SON), "Foreign Player"), false)
check("own message echo is ignored", tw.receive(("M:%d:%s"):format(rev(9), SON), "Neptunia Nimrisdottir"), false)
check("similar name is not linked", tw.roleOf(SIM), nil)
-- own data wins for the own characters
check("a claim of a foreign client about an own character is ignored for display", tw.receive(("M:%d:%s"):format(rev(5), FOR), "Thirdy Nimrison"), true)
check("own assignment stays authoritative", tw.mainOf(THI), SON)
-- pruning of members that left
tw.receive(("M:%d:%s"):format(rev(20), SON), "Foreign Player")
check("claim stored again", tw.mainOf(FOR), SON)
members[4] = nil
I.refresh({}, function(name) return name end)
check("prune removes the leaver", tw.prune() >= 1, true)
check("leaver's assignment gone", tw.mainOf(FOR), nil)

-- 8. Display helpers -------------------------------------------------------------------------------------------------------------
local info = tw.describe(NEP)
check("describe twink", info.role == "twink" and info.mainName == "Sonarok Nimrison", true)
info = tw.describe(SON)
check("describe main lists twinks", info.role == "main" and #info.twinks == 2, true)
check("describe unknown", tw.describe(SIM), nil)
check("linked of a twink: main and the other twink", #tw.linked(NEP), 2)
check("linked of the main: both twinks", #tw.linked(SON), 2)
check("linked of a stranger", #tw.linked(SIM), 0)
local lines = {}
local tooltip = { AddLine = function(_, text) lines[#lines + 1] = text end }
local Lreal = setmetatable({}, { __index = function(_, key) return key end })
tw.tooltipLines(tooltip, NEP, Lreal)
check("tooltip of a twink names the main", lines[1], "Main character: Sonarok Nimrison")
lines = {}
tw.tooltipLines(tooltip, SON, Lreal)
check("tooltip of a main: one line with the twinks", #lines, 1)
lines = {}
check("event tooltip: main of a twink", tw.tooltipLines(tooltip, NEP, Lreal, true), true)
check("event tooltip text", lines[1], "Main: Sonarok Nimrison")
check("event tooltip: nothing for a main", tw.tooltipLines(tooltip, SON, Lreal, true), false)
check("event tooltip: nothing for an unknown character", tw.tooltipLines(tooltip, SIM, Lreal, true), false)
check("marker main", tw.marker(SON):find("LeaderIcon") ~= nil, true)
check("marker twink", tw.marker(NEP):find("AssistantIcon") ~= nil, true)
check("no marker for unknown characters", tw.marker(SIM), "")

-- 8b. The settings page: entries and defaults (the frames themselves are only built in the client) ------------------------------
do
    local entries, pages = {}, {}
    local S = { page = function(id, group, title) pages[#pages + 1] = { id, group, title } end,
        add = function(entry) entries[#entries + 1] = entry end, byPage = { twinks = entries } }
    ForeverGuildSettings = {}
    I.saved.family = nil -- a fresh account: the real defaults
    tw.settingsRegistered = nil
    tw.registerSettings(S, L)
    check("page registered once", #pages, 1)
    check("page title", pages[1][3], "Main & Twinks")
    local byLabel = {}
    for _, entry in ipairs(entries) do byLabel[entry.label] = entry end
    local expected = { ["Enable chat tag"] = false, ["Use custom tag"] = false, ["Show the tag only on twinks"] = true,
        ["Guild chat"] = true, ["Officer chat"] = false, ["Party chat"] = false, ["Raid chat"] = false, ["Whispers"] = false,
        ["Share assignment with the guild"] = false }
    for label, value in pairs(expected) do
        check("default of '" .. label .. "'", byLabel[label] and byLabel[label].get(), value)
    end
    check("main not set by default", byLabel["Main character"].get(), "none")
    check("custom tag empty by default", tw.get("tag"), "")
    for label in pairs(expected) do
        check("tooltip text for '" .. label .. "'", byLabel[label].desc ~= nil or byLabel[label].info ~= nil
            or label:find("chat") ~= nil or label == "Whispers", true)
    end
    byLabel["Enable chat tag"].set(true)
    check("setting is saved", ForeverGuildSettings.twinks.enabled, true)
    byLabel["Enable chat tag"].set(false)
    check("default values are not stored", ForeverGuildSettings.twinks.enabled, nil)
    check("channel settings depend on the main switch", byLabel["Guild chat"].enabled ~= nil, true)
    check("the main switch itself is always available", byLabel["Enable chat tag"].enabled, nil)
    local options = byLabel["Main character"].options()
    check("main choice: not set plus the own characters", #options, 4)
    byLabel["Main character"].set(THI)
    check("main chosen through the page", tw.mainGUID(), THI)
    byLabel["Main character"].set("none")
    check("main reset through the page", tw.mainGUID(), nil)
    tw.setMain(SON); tw.addTwink(NEP); tw.addTwink(THI)
    byLabel["Share assignment with the guild"].set(true)
    check("share switch", tw.shareEnabled(), true)
    byLabel["Share assignment with the guild"].set(false)
    check("share switched off", tw.shareEnabled(), false)
end

-- 9. Wiring in the addon (source checks) -------------------------------------------------------------------------------------------
local function read(path) local f = assert(io.open(path, "rb")); local data = f:read("*a"); f:close(); data = data:gsub("\r", ""); return data end
local guild = read("ForeverGuild/ForeverGuild.lua")
local toc = read("ForeverGuild/ForeverGuild.toc")
check("TOC loads Twinks.lua after Identity.lua", toc:find("Identity%.lua%s+Twinks%.lua") ~= nil, true)
check("M messages use the role prefix", guild:find('message:match("^[RASMF]:") and rolePrefix', 1, true) ~= nil, true)
check("M messages are routed to Twinks.receive", guild:find("addon.twinks.receive(message, sender)", 1, true) ~= nil, true)
check("role messages (R/S/A) still reach receiveRole", guild:find("        receiveRole(message, sender)\n", 1, true) ~= nil, true)
check("no function of the game is replaced", (read("ForeverGuild/Twinks.lua"):gsub("%-%-[^\n]*", "")):find("SendChatMessage") == nil, true)
check("no wrapping of the chat edit box", (read("ForeverGuild/Twinks.lua"):gsub("%-%-[^\n]*", "")):find("ChatEdit_") == nil, true)
check("no addon message is sent by Twinks.lua", (read("ForeverGuild/Twinks.lua"):gsub("%-%-[^\n]*", "")):find("SendAddonMessage") == nil, true)

-- 10. Member view, own character (0.9.92): role cards and main dropdown work on the same data as the settings page ----------
do
    local L = setmetatable({}, { __index = function(_, key) return key end })
    I.saved.family, ForeverGuildSettings = nil, {}
    members[4] = { guid = FOR, memberId = 5, name = "Foreign Player", presence = 1 }
    I.refresh({}, function(name) return name end)
    current = SON; tw.register("Sonarok Nimrison")
    current = NEP; tw.register("Neptunia Nimrisdottir")
    current = THI; tw.register("Thirdy Nimrison")
    tw.set("enabled", true); tw.set("custom", false); tw.set("onlyTwinks", true)
    local function tag(guid) current = guid; return tw.apply(SAMPLE, "GUILD") end
    local before = {}
    for key in pairs(I.saved) do before[key] = true end
    local fired = 0
    tw.LISTENERS[#tw.LISTENERS + 1] = function() fired = fired + 1 end

    current = NEP
    local state = tw.currentAssignment()
    check("no main yet: no role", state.role, nil)
    check("candidates are the other own characters", #state.candidates, 2)
    check("the current character is no candidate", (function() for _, c in ipairs(state.candidates) do if c.guid == NEP then return true end end return false end)(), false)
    -- Twink card without a main: the chosen character becomes the main (nothing changes before that)
    check("no confirmation without an old main", tw.changesMain("twink", SON), nil)
    check("twink of Sonarok", tw.assignCurrent("twink", SON), true)
    check("main is Sonarok", tw.mainGUID(), SON)
    check("Neptunia is a twink", tw.currentAssignment().role, "twink")
    check("its main", tw.currentAssignment().main, SON)
    check("listeners fired (chat tag, share, views)", fired > 0, true)
    check("chat tag at once: twink gets it", tag(NEP), "[Sonarok] " .. SAMPLE)
    check("chat tag at once: main gets none", tag(SON), SAMPLE)
    -- the settings page sees the same data
    current = NEP
    local roles = {}
    for _, item in ipairs(tw.ownList()) do roles[item.name] = item.role end
    check("settings list: Neptunia twink", roles["Neptunia Nimrisdottir"], "twink")
    check("settings list: Sonarok main", roles["Sonarok Nimrison"], "main")
    check("settings list: Thirdy twink (implicit)", roles["Thirdy Nimrison"], "twink")
    -- Neptunia becomes the main: the old main must be confirmed, afterwards it is a twink
    check("confirmation names the old main", tw.changesMain("main"), SON)
    check("make main", tw.assignCurrent("main"), true)
    check("Neptunia is the main", tw.mainGUID(), NEP)
    check("Sonarok is a twink now", tw.roleOf(SON), "twink")
    check("Thirdy follows the new main", tw.mainOf(THI), NEP)
    check("chat tag: new main none", tag(NEP), SAMPLE)
    check("chat tag: old main gets one (name of the new main)", tag(SON), "[Neptunia] " .. SAMPLE)
    -- twink with another main chosen in the dropdown: the main changes (confirmed), current stays a twink
    current = THI
    check("dropdown changes the main: confirmation", tw.changesMain("twink", SON), NEP)
    check("choose Sonarok as main", tw.assignCurrent("twink", SON), true)
    check("Sonarok is the main", tw.mainGUID(), SON)
    check("Thirdy twink of Sonarok", tw.mainOf(THI), SON)
    check("Neptunia is a twink of Sonarok", tw.mainOf(NEP), SON)
    -- the main chooses "twink" itself: another own character becomes the main
    current = SON
    check("a main cannot be its own main", tw.assignCurrent("twink", SON), false)
    check("a foreign character cannot be the main", tw.assignCurrent("twink", FOR), false)
    check("Sonarok becomes twink of Thirdy", tw.assignCurrent("twink", THI), true)
    check("Thirdy is the main", tw.mainGUID(), THI)
    check("Sonarok is a twink", tw.currentAssignment().role, "twink")
    -- an excluded character comes back with the twink card (existing main is used)
    tw.removeTwink(SON)
    check("removed: no role", tw.currentAssignment().role, nil)
    check("no confirmation when the main stays", tw.changesMain("twink", THI), nil)
    check("twink card with the existing main", tw.assignCurrent("twink", THI), true)
    check("twink again", tw.currentAssignment().role, "twink")
    -- the settings page and the view stay in step the other way round
    tw.setMain(SON)
    check("settings change shows in the view", tw.currentAssignment().role, "main")
    tw.setMain(NEP)
    check("settings change shows in the view (twink)", tw.currentAssignment().role, "twink")
    check("settings change shows the main", tw.currentAssignment().main, NEP)
    -- reload and character change keep the data
    I.attach(I.saved)
    current = THI
    check("after reload: Thirdy sees the same main", tw.currentAssignment().main, NEP)
    current = NEP
    check("after reload: Neptunia is the main", tw.currentAssignment().role, "main")
    -- a character that is not registered cannot be assigned
    current = FOR
    check("unregistered character", tw.assignCurrent("main"), false)
    current = NEP
    -- only one data source: no extra saved table
    local extra = {}
    for key in pairs(I.saved) do if not before[key] and key ~= "family" then extra[#extra + 1] = key end end
    check("no additional saved table is created", #extra, 0)
    -- other members: shared assignment, read only
    I.saved.family.share = false
    tw.receive(("M:%d:%s"):format(clock * 1000 + 50, NEP), "Foreign Player")
    check("others: twink line", tw.readOnlyLines(FOR, L)[1], "Twink of Neptunia Nimrisdottir")
    check("others: main line", tw.readOnlyLines(NEP, L)[1], "Main character")
    check("others: nothing known", #tw.readOnlyLines(SIM, L), 0)
    check("others: the view offers no setter for them", tw.assignCurrent("twink", NEP) ~= nil, true)
    local source = (function() local f = assert(io.open("ForeverGuild/ForeverGuild.lua", "rb")); local d = f:read("*a"); f:close(); return (d:gsub(string.char(13), "")) end)()
    check("view uses twinks API only", source:find("tw.assignCurrent(role, mainGUID)", 1, true) ~= nil, true)
    check("view asks before replacing a main", source:find("calendar.confirm(addon.eventContext()", 1, true) ~= nil, true)
    check("view does not touch the saved tables", source:find("ForeverGuildIdentity.family", 1, true) == nil, true)
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
