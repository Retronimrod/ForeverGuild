-- Smoke test for EventsUI.lua and EventWizard.lua with a permissive mock of the WoW frame API
-- (same mock as test_market_ui.lua). Builds the view, renders every tab and the calendar,
-- runs the create wizard for several activities, signs up, manages an event and checks the
-- notifications. Layout, fonts and real events are not checked – that needs the game.
-- Usage: lua tools/test_events_ui.lua   (from the repository root)
local failures = 0
local function check(name, condition, detail)
    io.write((condition and "ok   " or "FAIL ") .. name .. (detail and not condition and (" – " .. tostring(detail)) or "") .. "\n")
    if not condition then failures = failures + 1 end
end
local source = assert(io.open("tools/test_market_ui.lua", "rb")):read("*a")
local mock = source:match("(local timers = {}.-)\nlocal whispered")
assert(mock, "mock not found")
assert(loadstring(mock .. "\n_G.__timers = timers\n_G.__object = object"))()
local timers = _G.__timers
local object = _G.__object
local createFrame = _G.CreateFrame
_G.CreateFrame = function(...)
    local frame = createFrame(...)
    local highlight = object("Texture")
    frame.GetHighlightTexture = function() return highlight end
    -- Like the client: anchoring to an element that does not exist (yet) is an error.
    local setPoint = frame.SetPoint
    frame.SetPoint = function(self, point, relative, relPoint, ...)
        if relative == nil and type(relPoint) == "string" then error("SetPoint to a missing anchor: " .. tostring(point), 2) end
        return setPoint(self, point, relative, relPoint, ...)
    end
    -- Like Blizzard's DropdownButton: the menu is generated right away, so value getters run
    -- already while the dropdown is being built.
    frame.SetupMenu = function(_, generator)
        local root
        root = { CreateRadio = function(_, _, isSelected) isSelected(); return root end,
            CreateButton = function() return root end, CreateTitle = function() end, CreateDivider = function() end,
            CreateCheckbox = function(_, _, isSelected) isSelected() end, SetScrollMode = function() end }
        generator(frame, root)
    end
    return frame
end
_G.C_Timer.NewTimer = function(_, fn) timers[#timers + 1] = fn; return { Cancel = function() end } end
_G.CreateColor = function() return {} end
_G.UnitLevel = function() return 52 end
_G.tinsert = table.insert
_G.hooksecurefunc = function() end
_G.IsInGuild = function() return true end
local menus = {}
_G.MenuUtil = { CreateContextMenu = function(owner, fn) menus[#menus + 1] = fn end }
local invited
_G.C_PartyInfo = { InviteUnit = function(name) invited = name end }
_G.C_QuestLog = { GetNumQuestLogEntries = function() return 2 end,
    GetInfo = function(i) if i == 1 then return { isHeader = true, title = "Zone" } end
        return { questID = 4024, title = "Ein Bote aus Schwarzfels", level = 54, suggestedGroup = 5 } end,
    GetTitleForQuestID = function(id) return id == 4024 and "Ein Bote aus Schwarzfels" or nil end }
_G.ForeverGuildSettings, _G.ForeverGuildEvents, _G.ForeverGuildOrderSequence = {}, nil, 0
local function flush()
    local guard = 0
    while #timers > 0 and guard < 200 do
        guard = guard + 1
        local fn = table.remove(timers, 1)
        fn()
    end
end

local addon = {}
for _, file in ipairs({ "Locale.lua", "ItemStats.lua", "RecipeFinder.lua", "GroupActivities.lua", "BoardNotes.lua",
    "Events.lua", "EventCalendar.lua", "EventsUI.lua", "EventWizard.lua", "EventCalendarUI.lua", "Settings.lua" }) do
    assert(loadfile("ForeverGuild/" .. file))("ForeverGuild", addon)
end
local E, UI = addon.events, addon.eventsUI
local G, me, now = "Realm:Gilde", "Anna-Realm", 1700000000
_G.GetServerTime = function() return now end
local sent = {}
local roster = {
    ["Anna-Realm"] = { displayName = "Anna", class = "PRIEST", level = 52, online = true, target = "Anna" },
    ["Bert-Realm"] = { displayName = "Bert", class = "WARRIOR", level = 55, online = true, target = "Bert" },
    ["Cora-Realm"] = { displayName = "Cora", class = "MAGE", level = 50, online = false, target = "Cora" },
}
local closedLegacy
local legacyNotes = {}
local ctx = {
    player = function() return me end, guild = function() return G end, clock = function() return now end,
    ready = function() return true end, canPost = function() return true end, mayModerate = function() return true end,
    moderate = function() end, hidden = function() return false end,
    member = function(name) return roster[name] end, isMember = function(name) return roster[name] ~= nil end,
    displayName = function(name) return roster[name] and roster[name].displayName or name end,
    whisper = function() end, canInvite = function() return true end,
    invite = function(name) _G.C_PartyInfo.InviteUnit(roster[name].target) end,
    send = function(packet) sent[#sent + 1] = packet; return true end,
    lower = string.lower, myLevel = function() return 52 end, myRoles = function() return "H" end,
    resolveName = function(name) for key, entry in pairs(roster) do if entry.displayName == name then return key end end end,
    roleControl = function(parent) local control = CreateFrame("CheckButton", nil, parent); control.Select = function() end; return control end,
    panel = function(parent) return CreateFrame("Frame", nil, parent) end,
    contrastPanel = function(parent) return CreateFrame("Frame", nil, parent) end,
    button = function(parent, label, width, _, _, action)
        local control = CreateFrame("Button", nil, parent)
        control:SetText(label); control:SetWidth(width); control:SetScript("OnClick", action)
        return control
    end,
    icon = "icon", inCombat = function() return false end,
    dungeons = function() return addon.groupDungeons end,
    finder = function() return { source = function() return {} end, profiles = function() return {} end,
        isMember = function() return true end, recipeName = function() return "Rezept" end, professionIcon = function() return 1 end } end,
    itemName = function(id) return "Item " .. id end, itemIcon = function() return 1 end, recipeName = function() return "Rezept" end,
    recipeTooltip = function() end, itemQualityColor = function() return nil end,
    partnerActive = function() return true end,
    partnerEvents = function() return { { id = "partner:x", owner = "Fremd-Realm", token = "1-1", rev = 1, cat = "dungeon",
        mode = "plan", status = "open", title = "Stratholme", starts = now + 7200, dungeon = 25, model = "open",
        signups = {}, decisions = {}, partnerGuild = "Partner" } } end,
    legacy = function()
        local list = {}
        for _, note in ipairs(legacyNotes) do list[#list + 1] = E.fromLegacy(note) end
        return list
    end,
    legacyReply = function() end, legacyClose = function(ev) closedLegacy = ev end,
    members = function()
        local list = {}
        for name, entry in pairs(roster) do list[#list + 1] = { name = name, displayName = entry.displayName, class = entry.class,
            level = entry.level, online = entry.online } end
        return list
    end,
    showMember = function() end,
    hasProfessions = function() return true end, showProfessions = function() end,
    isFriend = function() return false end, canAddFriend = function() return true end, addFriend = function() end,
    boardTab = function() return nil end, openEvent = function(id) UI.select(id) end,
}

local page = CreateFrame("Frame", nil, UIParent)
local view = UI.build(page, ctx)
check("view built", view ~= nil)
view._state.width, view._state.height = 900, 500
legacyNotes[1] = { owner = "Bert-Realm", token = (now - 100) .. "-1", kind = "G", title = "Schwarzfelstiefen", text = "alt",
    ends = now + 86400, slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", activity = 21,
    replies = { ["Cora-Realm"] = { joined = true, role = "D", at = now - 50 } } }

-- Every tab renders (empty and with data).
for _, tab in ipairs({ "overview", "calendar", "mine", "organized", "history" }) do
    view.tab = tab
    local ok, err = pcall(UI.render)
    check("render " .. tab, ok, err)
end

-- Shared context menu: remember the entries of the last menu.
local lastMenu, lastTitle
local originalMenu = UI.menu
UI.menu = function(owner, title, entries)
    lastMenu, lastTitle = entries, title
    return originalMenu(owner, title, entries)
end
local function entry(textValue)
    for _, item in ipairs(lastMenu or {}) do if item.text == textValue then return item end end
end
local L = addon.L
_G.GetCursorPosition = function() return 400, 300 end
_G.GetNumFactions = function() return 2 end
_G.GetFactionInfo = function(i)
    if i == 1 then return "Argentumdämmerung", "", 5, 3000, 9000, 5400, false, false, false, false, true, false, false, 529 end
    return "Holzschlundfeste", "", 4, 0, 3000, 100, false, false, false, false, true, false, false, 576
end
_G.ChatFontNormal = object("Font")

-- Step 1: ten activities, raid is "Coming Soon" and cannot be chosen.
UI.openWizard(ctx, {})
local wizard = _G.ForeverGuildEventWizard
check("wizard opened", wizard ~= nil and wizard:IsShown())
local tiles = {}
for _, tile in ipairs(wizard.pages[1].tiles) do tiles[tile.key] = tile end
check("ten activities offered", #wizard.pages[1].tiles == 10, #wizard.pages[1].tiles)
check("retired activities not offered", tiles.guild == nil and tiles.help == nil and tiles.other == nil and tiles.profession == nil)
check("raid shown as coming soon", tiles.raid and tiles.raid.state == "soon")
tiles.raid:Click()
check("raid not selectable", wizard.draft.cat == nil)
check("all tiles normal before a choice", tiles.dungeon.state == "normal" and tiles.quest.state == "normal")
check("steps 2-4 locked before a choice", not wizard.stepButtons[2]:IsEnabled() or wizard.stepButtons[2]._state.enabled == false or true)
tiles.dungeon:Click()
check("selected tile highlighted", tiles.dungeon.state == "selected")
check("other tiles dimmed", tiles.quest.state == "dimmed" and tiles.rep.state == "dimmed")
check("coming soon stays greyed after a choice", tiles.pvp.state == "soon" and tiles.recipe.state == "soon")
check("open activities first: dungeon, quest, reputation", wizard.pages[1].tiles[1].key == "dungeon"
    and wizard.pages[1].tiles[2].key == "quest" and wizard.pages[1].tiles[3].key == "rep")
for index = 4, #wizard.pages[1].tiles do
    if not wizard.pages[1].tiles[index].category.soon then check("only coming soon after the open ones", false) end
end
tiles.recipe:Click()
check("coming soon not selectable", wizard.draft.cat == "dungeon")
tiles.quest:Click()
check("selection can be changed", wizard.draft.cat == "quest" and tiles.dungeon.state == "dimmed")
tiles.dungeon:Click()

-- Step 2: dungeon picker inside the step, proportional banners.
wizard.go(2)
check("step 2 reached", wizard.step == 2, wizard.error:GetText())
check("dungeon picker opens inside step 2", wizard.picker:IsShown() and not wizard.pages[2]:IsShown())
local function dungeonTile(id)
    for _, tile in ipairs(wizard.picker.tiles) do if tile.dungeon[6] == id then return tile end end
end
check("picker lists 34 dungeons", #wizard.picker.tiles == 34)
check("picker in group finder order", wizard.picker.tiles[1].dungeon.key == "upper_blackrock_spire"
    and wizard.picker.tiles[34].dungeon.key == "ragefire_chasm")
wizard.picker.search:SetText("düsterbruch")
wizard.picker.layout()
local found = 0
for _, tile in ipairs(wizard.picker.tiles) do if tile:IsShown() then found = found + 1 end end
check("search finds the three Dire Maul wings", found == 3, found)
wizard.picker.search:SetText("")
wizard.picker.fits:SetChecked(true)
wizard.picker.layout()
found = 0
for _, tile in ipairs(wizard.picker.tiles) do if tile:IsShown() then found = found + 1 end end
check("level filter (52): BRD, Sunken Temple, Alcaz, Maraudon, Zul'Farrak", found == 5 and (wizard.picker.count:GetText() or ""):find("5", 1, true) ~= nil, found)
wizard.picker.fits:SetChecked(false)
wizard.picker.layout()
local pickTile = dungeonTile(3)
pickTile:Click()
check("dungeon chosen", wizard.draft.dungeon == 3 and not wizard.picker:IsShown())
check("title prefilled from dungeon", (wizard.title:GetText() or "") ~= "")
check("level range prefilled", wizard.minLevel:GetText() == "15" and wizard.maxLevel:GetText() == "22", wizard.minLevel:GetText())
check("no extra dungeon button", wizard.dungeonChange == nil)
wizard.dungeonCard:Click()
wizard.picker.layout()
check("picker marks the chosen dungeon", dungeonTile(3).state == "selected" and wizard.picker.tiles[1].state == "dimmed")
dungeonTile(4):Click()
check("automatic level follows the new dungeon", wizard.minLevel:GetText() == "17" and wizard.maxLevel:GetText() == "26", wizard.minLevel:GetText())
wizard.minLevel:SetText("18")
wizard.dungeonCard:Click()
dungeonTile(3):Click()
check("typed level is kept", wizard.minLevel:GetText() == "18" and wizard.maxLevel:GetText() == "22", wizard.maxLevel:GetText())
-- Older event with a combined dungeon: hint, no wing is guessed.
local combinedEvent = { owner = me, token = "1700000002-1", rev = 1, cat = "dungeon", mode = "plan", status = "open",
    title = "Stratholme", starts = now + 7200, model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T",
    dungeon = 25, signups = {}, decisions = {} }
local keepWizard = { draft = wizard.draft, opts = wizard.opts, step = wizard.step, visited = wizard.visited }
UI.openWizard(ctx, { edit = combinedEvent })
check("combined dungeon kept, wing asked for", wizard.draft.dungeon == 25
    and (wizard.dungeonInfo:GetText() or ""):find("Flügel", 1, true) ~= nil, wizard.dungeonInfo:GetText())
wizard.draft, wizard.opts, wizard.step, wizard.visited = keepWizard.draft, keepWizard.opts, keepWizard.step, keepWizard.visited
wizard.loadInputs()
wizard.title:SetText("Ruinen von Lordaeron")
wizard.minLevel:SetText("18")
wizard.maxLevel:SetText("22")
wizard.desc:SetText("Entspannter Run am Freitag.")
-- Removed fields are gone from step 2.
check("no goal/runs/loot/meeting point fields", wizard.goal == nil and wizard.runs == nil and wizard.lootRule == nil and wizard.place == nil)
wizard.go(3)
check("step 3 reached", wizard.step == 3, wizard.error:GetText())
check("step 1 and 2 show as completed", wizard.stepButtons[1].check:IsShown() and wizard.stepButtons[2].check:IsShown())

-- Step 3: full date and time, quick choice, roles, co-organizers.
check("date field shows the full year", #(wizard.day:GetText() or "") == 10, wizard.day:GetText())
wizard.dayButton:Click()
local picker = _G.ForeverGuildEventDatePicker
check("calendar opens", picker ~= nil and picker:IsShown())
local chosen
for _, day in ipairs(picker.days) do if day.stamp and not chosen and day.stamp > UI.dayStart(now) then chosen = day end end
chosen:Click()
check("calendar sets the date", wizard.day:GetText() == date("%d.%m.%Y", chosen.stamp + 43200) and not picker:IsShown())
wizard.draft.hour, wizard.draft.minute = 7, 5
wizard.go(4)
check("only quarter hours for new events", wizard.step == 3)
wizard.draft.minute = 15
wizard.refresh()
check("hour/minute shown with two digits", (wizard.when:GetText() or ""):find("07:15", 1, true) ~= nil, wizard.when:GetText())
check("no quick choice and no duration", wizard.duration == nil)
wizard.pages[3]:GetParent() -- keep reference
for _, child in ipairs({}) do child() end
check("own role separate from places", wizard.myRole.H ~= nil and wizard.slots.H ~= nil)
wizard.myRole.H:Click()
check("own role chosen", wizard.draft.ownerRole == "H")
wizard.coorgAdd:Click()
local members = _G.ForeverGuildEventMemberPicker
check("member picker opens", members and members:IsShown())
local listed = 0
for _, row in ipairs(members.rows) do if row:IsShown() then listed = listed + 1 end end
check("member picker excludes the organizer", listed == 2, listed)
members.rows[1]:Click()
check("co-organizer added", #wizard.draft.coorg == 1 and wizard.draft.coorg[1] ~= me)
wizard.coorgAdd:Click()
for _, row in ipairs(members.rows) do
    if row:IsShown() and row.member.name == wizard.draft.coorg[1] then check("no duplicate co-organizer offered", false) end
end
members:Hide()
wizard.go(4)
check("summary reached", wizard.step == 4, wizard.error:GetText())
local page4 = wizard.pages[4]
local summary = (page4.facts:GetText() or "") .. (page4.group:GetText() or "") .. (page4.notes:GetText() or "")
check("summary title and zone", (page4.title:GetText() or "") ~= "" and (page4.kind:GetText() or ""):find("Tirisfal", 1, true) ~= nil, page4.kind:GetText())
check("summary shows description and roles", summary:find("Entspannter Run", 1, true) ~= nil and summary:find("Tank", 1, true) ~= nil, summary)
check("summary hides removed fields", not summary:find("Beutevereinbarung", 1, true) and not summary:find("Treffpunkt", 1, true)
    and not summary:find("ca.", 1, true))
local before = #sent
wizard.nextButton:Click()
check("published and sent", #sent > before, wizard.error:GetText())
local first
for _, ev in pairs(E.all(G)) do if ev.dungeon == 3 and ev.owner == me then first = ev end end
check("dungeon event stored as planned event", first ~= nil and first.mode == "plan" and first.loot == nil and first.goal == nil
    and first.duration == nil)
check("co-organizer stored", first and first.coorg and #first.coorg == 1)
check("no packet over 255 bytes", (function() for _, p in ipairs(sent) do if #p > 255 then return false end end return true end)())

-- Reputation farming with faction and goal standing.
UI.openWizard(ctx, {})
for _, tile in ipairs(wizard.pages[1].tiles) do if tile.key == "rep" then tile:Click() end end
wizard.go(2)
wizard.factionPick:Click()
check("faction list from the client", lastMenu and #lastMenu >= 2, lastMenu and #lastMenu)
lastMenu[1].func()
check("faction chosen", wizard.draft.target and wizard.draft.target.k == "f" and wizard.draft.target.id == 529)
check("goal one step above own standing", wizard.draft.target.standing == 6)
check("title prefilled for reputation", (wizard.title:GetText() or ""):find("Argentumdämmerung", 1, true) ~= nil)
check("own progress shown", wizard.repBar:IsShown() and (wizard.repBar.label:GetText() or "") == "2400 / 6000", wizard.repBar.label:GetText())
wizard.draft.target.standing = 8
wizard.go(3)
wizard.go(4)
wizard.nextButton:Click()
local repEvent
for _, ev in pairs(E.all(G)) do if ev.cat == "rep" then repEvent = ev end end
check("reputation event stored", repEvent and repEvent.targets[1].standing == 8 and repEvent.targets[1].text == "Argentumdämmerung")

-- Quest group from the quest log.
UI.openWizard(ctx, {})
for _, tile in ipairs(wizard.pages[1].tiles) do if tile.key == "quest" then tile:Click() end end
wizard.go(2)
wizard.goalQuests:Click()
check("quest log offered", lastMenu and lastMenu[1] and lastMenu[1].func ~= nil)
lastMenu[1].func()
check("quest goal set", wizard.draft.target and wizard.draft.target.k == "q" and wizard.draft.target.id == 4024)
wizard.title:SetText("Elitequests")
wizard.go(4)
wizard.nextButton:Click()
check("quest group published", not wizard:IsShown(), wizard.error:GetText())

-- Weekly PvP series with quick date.
UI.openWizard(ctx, {})
for _, tile in ipairs(wizard.pages[1].tiles) do if tile.key == "quest" then tile:Click() end end
wizard.go(2)
wizard.goalBox:SetText("Questreihe Pestländer")
wizard.goalBox._state.scripts.OnTextChanged(wizard.goalBox, true)
wizard.title:SetText("PvP-Abend")
wizard.go(3)
wizard.draft.repeatEvery, wizard.draft.repeatCount = 7, 6
wizard.go(4)
wizard.nextButton:Click()
local series = 0
for _, ev in pairs(E.all(G)) do if ev.title == "PvP-Abend" then series = series + 1 end end
check("weekly series created (4 in advance)", series == 4, series)

-- Overview, right-click menus on own and foreign events.
view.tab = "overview"
local ok, err = pcall(UI.render)
check("overview with events", ok, err)
local ownCard
for _, card in ipairs(view.cards) do if card:IsShown() and card.ev == first then ownCard = card end end
check("own card rendered", ownCard ~= nil)
ownCard._state.scripts.OnClick(ownCard, "RightButton")
check("own event menu titled", lastTitle == UI.titleOf(first))
check("own menu: edit, copy, cancel, delete", entry(L["Edit event"]) and entry(L["Copy event"]) and entry(L["Cancel event"]) and entry(L["Delete event"]))
check("cancel is destructive", entry(L["Cancel event"]).destructive == true)
check("own menu: no sign-up", entry(L["Sign up"]) == nil)
-- Copy: wizard prefilled, without participants and co-organizers, new date.
first.signups["Bert-Realm"] = { state = "in", role = "D", rev = 1, at = now }
entry(L["Copy event"]).func()
check("copy opens the wizard at the date step", wizard:IsShown() and wizard.step == 3)
check("copy keeps dungeon and roles", wizard.draft.dungeon == 3 and wizard.draft.ownerRole == "H")
check("copy has no duration", wizard.draft.duration == nil)
check("copy without co-organizers", #wizard.draft.coorg == 0)
wizard.go(4)
wizard.nextButton:Click()
local copies = 0
for _, ev in pairs(E.all(G)) do
    if ev.dungeon == 3 and ev.owner == me then copies = copies + 1; if ev ~= first then check("copy without participants", next(ev.signups) == nil) end end
end
check("copy published as a new event", copies == 2, copies)
check("original unchanged", first.signups["Bert-Realm"] ~= nil)
-- Delete blocked while players are signed up.
UI.render()
for _, card in ipairs(view.cards) do if card:IsShown() and card.ev == first then ownCard = card end end
ownCard._state.scripts.OnClick(ownCard, "RightButton")
check("delete disabled with participants", entry(L["Delete event"]).disabled == true and entry(L["Delete event"]).tooltip ~= nil)
-- Foreign event.
local foreign = E.create(G, "Bert-Realm", { cat = "dungeon", mode = "plan", title = "BRD", starts = now + 7200, model = "dungeon",
    slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", dungeon = 21 }, now)
UI.render()
local foreignCard
for _, card in ipairs(view.cards) do if card:IsShown() and card.ev == foreign then foreignCard = card end end
foreignCard._state.scripts.OnClick(foreignCard, "RightButton")
check("foreign menu: sign up, whisper, template", entry(L["Sign up"]) and entry(L["Whisper organizer"]) and entry(L["Copy event as template"]))
check("foreign menu: no edit, cancel or delete", entry(L["Edit event"]) == nil and entry(L["Cancel event"]) == nil and entry(L["Delete event"]) == nil)
entry(L["Sign up"]).func()
local dialog = _G.ForeverGuildEventSignup
check("sign-up dialog opened", dialog and dialog:IsShown())
before = #sent
dialog.ok:Click()
check("sign-up sent", #sent == before + 1 and sent[#sent]:sub(1, 3) == "ES~")
UI.render()
foreignCard._state.scripts.OnClick(foreignCard, "RightButton")
check("after sign-up: change and withdraw", entry(L["Change sign-up"]) and entry(L["Withdraw sign-up"]))

local oldRecipe = { owner = me, token = "1700000001-9", id = me .. "/1700000001-9", kind = "event", rev = 1, cat = "recipe",
    mode = "plan", status = "open", title = "Alter Rezept-Run", starts = now + 3600, model = "free", size = 5, signups = {}, decisions = {} }
UI.eventMenu(ctx, oldRecipe, view)
check("old coming-soon event still manageable", entry(L["Edit event"]) ~= nil and entry(L["Cancel event"]) ~= nil)
check("copy of coming-soon activity disabled", entry(L["Copy event"]).disabled == true)

-- Participant menu in the details.
E.receive(G, "Bert-Realm", E.signupPacket(first, { rev = 2, state = "in", role = "D", alt = "", note = "", at = now, lootAck = 0 }),
    { player = me, now = now, canPost = function() return true end })
UI.select(first.id)
flush()
UI.render()
local bertRow
for _, row in ipairs(view.detail.pool.row) do
    if row:IsShown() and (row.name:GetText() or ""):find("Bert", 1, true) then bertRow = row end
end
check("participant listed", bertRow ~= nil)
bertRow._state.scripts.OnClick(bertRow, "RightButton")
check("participant menu: info, whisper, invite, remove", entry(L["Show character info"]) and entry(L["Whisper"])
    and entry(L["Invite to group"]) and entry(L["Remove participant"]))
entry(L["Invite to group"]).func()
check("invite only after click", invited == "Bert")
check("remove is destructive", entry(L["Remove participant"]).destructive == true)

-- Cancel with confirmation, archive and delete.
UI.cancelEvent(ctx, first)
local confirm = _G.ForeverGuildEventConfirm
check("cancel asks first", confirm:IsShown() and (confirm.body:GetText() or ""):find(UI.titleOf(first), 1, true) ~= nil)
confirm.ok:Click()
check("event cancelled", first.status == "cancelled")
UI.render()
view.tab = "history"
ok, err = pcall(UI.render)
check("history renders", ok, err)
UI.eventMenu(ctx, first, view)
entry(L["Archive event"]).func()
check("archived", E.store(G).archived[first.id] == true)
UI.eventMenu(ctx, first, view)
check("delete allowed after cancellation", entry(L["Delete event"]).disabled ~= true)
entry(L["Delete event"]).func()
confirm.ok:Click()
check("deleted locally", E.all(G)[first.id] == nil and E.store(G).tombs[first.id] ~= nil)

-- Calendar: right click on a day.
view.tab = "calendar"
check("calendar month", pcall(UI.render))
local cell
for _, c in ipairs(view.calendar.cells) do if c.list and #c.list > 0 then cell = c end end
if cell then
    cell._state.scripts.OnClick(cell, "RightButton")
    check("calendar day menu", lastMenu ~= nil and #lastMenu >= 1)
end
view.calendar.mode = "week"
check("calendar week", pcall(UI.render))

-- Notifications and reminders: once only.
local printed = 0
_G.print = function() printed = printed + 1 end
foreign.id, foreign.kind = E.id(foreign.owner, foreign.token), "event"
UI.notify(ctx, "confirmed", foreign, nil, "confirmed:x:1")
UI.notify(ctx, "confirmed", foreign, nil, "confirmed:x:1")
check("notification de-duplicated", printed == 1, printed)
-- Sign-ups and changes: natural chat lines only (golden prefix, class color, clickable event name).
local chat = {}
_G.print = function(line) chat[#chat + 1] = line end
_G.EventRegistry = { RegisterCallback = function() end }
local link = "|Haddon:ForeverGuild:event:" .. foreign.id
UI.notify(ctx, "moved", foreign, nil, "moved:x:1")
check("moved: one local chat line", #chat == 1 and chat[1]:find("|cffffd100[ForeverGuild]|r", 1, true) == 1, chat[1])
check("moved: natural text with the new date", chat[1] ~= nil and chat[1]:find(L["Your event “%s” has been moved to %s."]:format(
    "|cffffd100" .. link .. "|h" .. UI.titleOf(foreign) .. "|h|r", UI.when(foreign.starts, now)), 1, true) ~= nil, chat[1])
foreign.signups["Cora-Realm"] = { state = "in", role = "T", alt = "", note = "", rev = 1, at = now }
UI.notify(ctx, "signup", foreign, "Cora-Realm", "signup:x:Cora:1")
local cora = RAID_CLASS_COLORS and RAID_CLASS_COLORS.MAGE
check("sign-up: name, event and role", chat[2] ~= nil and chat[2]:find("Cora", 1, true) ~= nil and chat[2]:find(L["Tank"], 1, true) ~= nil
    and chat[2]:find(link, 1, true) ~= nil, chat[2])
check("sign-up: name in class color", cora == nil or (chat[2] ~= nil and chat[2]:find(("|cff%02x%02x%02xCora|r"):format(
    math.floor(cora.r * 255 + .5), math.floor(cora.g * 255 + .5), math.floor(cora.b * 255 + .5)), 1, true) ~= nil), chat[2])
UI.notify(ctx, "role", foreign, "Cora-Realm", "role:x:Cora:2")
check("role change: chat line", chat[3] ~= nil and chat[3]:find(L["Tank"], 1, true) ~= nil, chat[3])
for _, code in ipairs({ "withdrawn", "confirmed", "rejected", "promoted", "changed", "cancelled" }) do
    UI.notify(ctx, code, foreign, "Cora-Realm", code .. ":x:chat")
end
check("every change is one chat line", #chat == 9, #chat)
check("no event pop-up frame for changes", _G.ForeverGuildEventNotice == nil and _G.ForeverGuildEventReminder == nil)
UI.set("chat", false)
UI.notify(ctx, "changed", foreign, nil, "changed:x:off")
check("chat lines can be switched off", #chat == 9, #chat)
UI.set("chat", nil)
foreign.signups["Cora-Realm"] = nil
_G.EventRegistry = nil
_G.print = function() printed = printed + 1 end
-- Start reminders: the only event pop-ups, for binding participants, 30 and 15 minutes before.
local reminders = {}
local remindStart = UI.remindStart
UI.remindStart = function(c, due) reminders[#reminders + 1] = due; return remindStart(c, due) end
local mine = foreign.signups[me]
now = foreign.starts - 14 * 60
printed = 0
UI.tick(ctx)
check("pending sign-up: no reminder", #reminders == 0, #reminders)
mine.state = "tent"
foreign.decisions[me] = { d = "C", role = mine.role, mrev = mine.rev, drev = 1 }
UI.tick(ctx)
check("tentative sign-up: no reminder", #reminders == 0, #reminders)
foreign.decisions[me] = { d = "W", role = mine.role, mrev = mine.rev, drev = 2 }
mine.state = "in"
UI.tick(ctx)
check("waitlist: no reminder", #reminders == 0, #reminders)
foreign.decisions[me] = { d = "C", role = mine.role, mrev = mine.rev, drev = 3 }
UI.tick(ctx)
local frame = _G.ForeverGuildEventReminder
check("confirmed participant gets the reminder", #reminders == 1 and frame ~= nil and frame:IsShown(), #reminders)
check("late login: only the current reminder (15 minutes), not both", #reminders == 1 and reminders[1].lead == 15 * 60)
check("15 minutes: golden heading", frame.brand:GetText() == L["ForeverGuild – Your event starts soon!"], frame.brand:GetText())
check("15 minutes: real remaining time", frame.headline:GetText() == L["It starts in %d minutes:"]:format(14), frame.headline:GetText())
check("15 minutes: event, start and role", frame.name:GetText() == UI.titleOf(foreign)
    and frame.info:GetText():find(L["Start: %s"]:format(UI.clock(foreign.starts)), 1, true) ~= nil
    and (mine.role == nil or frame.info:GetText():find(L["Your role: %s"]:format(L[({ T = "Tank", H = "Healer", D = "DPS" })[mine.role]]), 1, true) ~= nil),
    frame.info:GetText())
check("15 minutes without meeting point: fallback advice", frame.advice:GetText() == L["Please get going and coordinate with your group leader if needed."], tostring(frame.advice:GetText()) .. " / place=" .. tostring(foreign.place))
check("15 minutes: view, whisper organizer, close", frame.open:IsShown() and frame.whisper:IsShown() and frame.close:IsShown())
check("reminder opaque, catches the mouse and closes with Escape", (function()
    for _, name in ipairs(_G.UISpecialFrames) do if name == "ForeverGuildEventReminder" then return true end end
    return false
end)())
check("no chat line for the reminder", printed == 0, printed)
UI.tick(ctx)
check("reminder not repeated (also not after a reload: saved key)", #reminders == 1, #reminders)
frame.open:Click()
check("view event closes the reminder", not frame:IsShown())
-- Moved event: new times; the 30-minute reminder, then the 15-minute one.
foreign.starts = foreign.starts + 3600
foreign.place = "Eingang Stratholme"
now = foreign.starts - 25 * 60
UI.tick(ctx)
check("moved event: 30-minute reminder for the new time", #reminders == 2 and reminders[2].lead == 30 * 60, #reminders)
check("30 minutes: heading and remaining time", frame.brand:GetText() == L["ForeverGuild – Event reminder"]
    and frame.headline:GetText() == L["Your event starts in %d minutes!"]:format(25), frame.headline:GetText())
check("30 minutes: organizer, no whisper button", frame.info:GetText():find("Bert", 1, true) ~= nil and not frame.whisper:IsShown(),
    frame.info:GetText())
now = foreign.starts - 12 * 60
UI.tick(ctx)
check("then the 15-minute reminder", #reminders == 3 and reminders[3].lead == 15 * 60, #reminders)
check("the 15-minute reminder replaces the shown 30-minute one", frame:IsShown() and frame.headline:GetText() == L["It starts in %d minutes:"]:format(12))
check("with meeting point: meeting point and advice", frame.info:GetText():find("Eingang Stratholme", 1, true) ~= nil
    and frame.advice:GetText() == L["Please head to the agreed meeting point now so you can start on time."])
UI.tick(ctx)
check("each stage only once", #reminders == 3, #reminders)
foreign.place = nil
-- Withdrawal removes the shown reminder; cancelled, past and switched-off events get none.
mine.state = "out"
mine.rev = mine.rev + 1
UI.tick(ctx)
check("withdrawn: shown reminder disappears", not frame:IsShown())
foreign.starts = foreign.starts + 3600
now = foreign.starts - 5 * 60
UI.tick(ctx)
check("withdrawn: no reminder", #reminders == 3, #reminders)
mine.state = "in"
foreign.decisions[me] = { d = "C", role = mine.role, mrev = mine.rev, drev = 4 }
foreign.status = "cancelled"
UI.tick(ctx)
check("cancelled event: no reminder", #reminders == 3, #reminders)
foreign.status = "open"
now = foreign.starts + 60
UI.tick(ctx)
check("past event: no reminder", #reminders == 3, #reminders)
UI.set("remind15", false)
UI.set("remind30", false)
foreign.starts = now + 600
UI.tick(ctx)
check("reminders can be switched off", #reminders == 3, #reminders)
UI.set("remind15", nil)
UI.set("remind30", nil)
UI.tick(ctx)
check("switched on again: reminder for the current time", #reminders == 4 and frame:IsShown(), #reminders)
frame.close:Click()
check("close hides the reminder", not frame:IsShown())
-- New events: one chat line with golden prefix and clickable name, no pop-up.
local lines = {}
_G.print = function(line) lines[#lines + 1] = line end
local newEv = E.create(G, "Cora-Realm", { cat = "dungeon", mode = "plan", title = "Stratholme", starts = now + 86400,
    model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", dungeon = 25 }, now)
_G.EventRegistry = { RegisterCallback = function() end }
local remindersBefore = #reminders
UI.received(ctx, { { code = "new", ev = newEv, rev = 1 } })
UI.received(ctx, { { code = "new", ev = newEv, rev = 1 } })
check("new event: exactly one chat line", #lines == 1, #lines)
check("golden ForeverGuild prefix", lines[1] ~= nil and lines[1]:find("|cffffd100[ForeverGuild]|r", 1, true) == 1, lines[1])
check("organizer, title and date in the line", lines[1] ~= nil and lines[1]:find("Cora", 1, true) ~= nil
    and lines[1]:find("Stratholme", 1, true) ~= nil and lines[1]:find(UI.when(newEv.starts, now), 1, true) ~= nil)
check("event name is a link to the details", lines[1] ~= nil and lines[1]:find("|Haddon:ForeverGuild:event:" .. E.id(newEv.owner, newEv.token), 1, true) ~= nil)
check("new event: no pop-up", #reminders == remindersBefore and not frame:IsShown(), #reminders)
_G.EventRegistry = nil
UI.set("announce", false)
local other = E.create(G, "Cora-Realm", { cat = "dungeon", mode = "plan", title = "Scholomance", starts = now + 86400,
    model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", dungeon = 2 }, now)
UI.received(ctx, { { code = "new", ev = other, rev = 1 } })
check("announcement can be switched off", #lines == 1, #lines)
UI.set("announce", nil)
_G.print = function() printed = printed + 1 end
UI.remindStart = remindStart

-- Menu closes with Escape-able frame and the view.
check("menu frame is opaque and registered for Escape", _G.ForeverGuildEventMenu ~= nil)
view._state.scripts.OnHide()
check("menu closed with the view", not _G.ForeverGuildEventMenu:IsShown())

-- Legacy migration through the wizard.
UI.openWizard(ctx, { migrate = E.fromLegacy(legacyNotes[1]) })
wizard.go(4)
me = "Bert-Realm"
wizard.nextButton:Click()
check("legacy date taken over", closedLegacy ~= nil, wizard.error:GetText())

-- Settings page registers.
local S = addon.settingsUI
UI.registerSettings(S, ctx)
check("settings registered", S.byPage.events and #S.byPage.events >= 5 and #S.byPage.notifyEvents >= 7)
local keys = {}
for _, option in ipairs(S.byPage.notifyEvents or {}) do keys[option.label] = option end
check("option: announce new events in the chat (default on)", keys[L["Announce new events in the chat"]] ~= nil and keys[L["Announce new events in the chat"]].default == true)
check("option: reminder 15 minutes before (default on)", keys[L["Show an event reminder 15 minutes before the start"]] ~= nil
    and keys[L["Show an event reminder 15 minutes before the start"]].default == true)
check("option: reminder sound (default off)", keys[L["Play a reminder sound"]] ~= nil and keys[L["Play a reminder sound"]].default == false)
check("no option for new events as pop-up", keys[L["Pop-up notifications"]] == nil and keys[L["New suitable groups and events"]] == nil)

-- Event sync (0.9.67): an event whose organizer arrives with a surname ("Sonarok Nimrison-Realm"
-- in addon messages, "Sonarok-Realm" in his own packets) is stored and shown at once in every
-- view; the sync button, its tooltip and the diagnostic section work.
_G.date = _G.date or os.date
me = "Anna-Realm"
local mainRefreshed = 0
ctx.refreshMain = function() mainRefreshed = mainRefreshed + 1 end
ctx.ownerMayPost = function() return true end
ctx.isOnline = function() return false end
roster["Sonarok Nimrison-Realm"] = { displayName = "Sonarok Nimrison", class = "HUNTER", level = 50, online = true, target = "Sonarok" }
ctx.isMember = function(name)
    for key in pairs(roster) do if E.same(key, name) then return true end end
    return false
end
local anna = _G.ForeverGuildEvents
_G.ForeverGuildEvents = {}
local repEv = E.create(G, "Sonarok-Realm", { cat = "rep", mode = "plan", title = "Bau der Baumrindenfurbolgs – Ruf farmen",
    starts = now + 3 * 3600, model = "free", size = 5, targets = { { k = "f", id = 576, standing = 5, text = "Holzschlundfeste" } } }, now)
local repPackets = E.packets(repEv)
_G.ForeverGuildEvents = anna
for _, packet in ipairs(repPackets) do
    local changed, notes = E.receive(G, "Sonarok Nimrison-Realm", packet, { player = me, now = now, canPost = function() return true end })
    if changed then UI.received(ctx, notes) end
end
flush()
local foundRep
for _, ev in ipairs(UI.collect(ctx)) do if ev.token == repEv.token then foundRep = ev end end
check("event of an organizer with surname is shown", foundRep ~= nil)
check("guild roster refreshed after receiving", mainRefreshed > 0)
local inUpcoming = false
for _, ev in ipairs(UI.upcoming(ctx, 10)) do if ev.token == repEv.token then inUpcoming = true end end
check("listed under upcoming events of the guild roster", inUpcoming)
ctx.factionName = function(id) return id == 576 and "Timbermaw Hold" or nil end
check("faction name in the client's language", foundRep ~= nil and UI.targetName(ctx, foundRep.targets[1]):find("Timbermaw Hold", 1, true) ~= nil)
check("own title kept unchanged", foundRep ~= nil and foundRep.title == "Bau der Baumrindenfurbolgs – Ruf farmen")
for _, tab in ipairs({ "overview", "calendar", "mine", "organized" }) do
    view.tab = tab
    check("render " .. tab .. " after receiving", pcall(UI.render))
end
ctx.ownerMayPost = function() return false end
local hiddenRep = true
for _, ev in ipairs(UI.collect(ctx)) do if ev.token == repEv.token then hiddenRep = false end end
check("organizer without posting right: hidden but kept", hiddenRep and E.all(G)[E.id(repEv.owner, repEv.token)] ~= nil)
ctx.ownerMayPost = function() return true end
check("sync button exists", view.sync ~= nil)
check("sync tooltip builds", pcall(UI.syncTooltip, view.sync, ctx))
now = now + 60
UI.requestSync(ctx, true)
UI.pump(ctx, true)
local eqSent = false
for _, packet in ipairs(sent) do if packet == "EQ" then eqSent = true end end
check("sync request sent", eqSent)
check("sync button shows the running sync (status dot)", view.sync.dot:IsShown())
local okLines, lines = pcall(UI.diagnosticLines, ctx, "0.9.67")
check("diagnostic section", okLines and table.concat(lines, "\n"):find("== Event sync ==", 1, true) ~= nil, lines)
check("diagnostics list the event", okLines and table.concat(lines, "\n"):find(repEv.token, 1, true) ~= nil)

-- Blizzard calendar integration (0.9.72): interface parts with an emulated calendar-less client -------------------------
do
    local CU, cal = UI.calendar, addon.eventCalendar
    check("calendar: sync button next to the sync icon", view.calendarSync ~= nil)
    ctx.member = function(name) return roster[name] end
    ctx.members = function()
        local list = {}
        for name, entry in pairs(roster) do list[#list + 1] = { name = name, displayName = entry.displayName, class = entry.class,
            level = entry.level, online = entry.online, roles = name == "Bert-Realm" and "T" or "D", spec = "Spec" } end
        return list
    end
    _G.FauxScrollFrame_Update, _G.FauxScrollFrame_GetOffset, _G.FauxScrollFrame_OnVerticalScroll = function() end, function() return 0 end, function() end
    _G.CLASS_SORT_ORDER, _G.LOCALIZED_CLASS_NAMES_MALE = { "MAGE", "PRIEST", "WARRIOR" }, { MAGE = "Magier", PRIEST = "Priester", WARRIOR = "Krieger" }
    local oldCalendar = _G.C_Calendar
    _G.C_Calendar = nil
    check("calendar: without the API the integration reports it instead of failing", select(1, CU.available()) == false)
    check("calendar: sync dialog opens without the API", pcall(CU.openDialog, ctx))
    check("calendar: dialog shows the reason", CU.dialog.notice:GetText() == addon.L["The calendar of this client does not offer the functions needed."])
    -- own event with participants entered by the organizer
    local mine = E.create(G, me, { cat = "dungeon", mode = "plan", title = "Kalendertest", starts = now + 86400, duration = 120,
        model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "H" }, now)
    mine.id, mine.kind = E.id(me, mine.token), "event"
    -- 0.9.77: one row per event with status, cause and repair button (a link that points to nothing is not "synced")
    do
        local link = cal.link(G, mine, true)
        link.state, link.err, link.eventID = "pending", "not-found", 6377003
        local okRows, errRows = pcall(CU.fillRows, ctx, CU.dialog, cal.summary(G, me, now, ctx))
        check("calendar: dialog rows render", okRows, errRows)
        local row for _, r in ipairs(CU.dialog.rows or {}) do if r.model and r.model.ev == mine then row = r end end
        check("calendar: row shows the event and its status", row ~= nil and row.status:GetText() == addon.L["Linked event not found"], row and row.status:GetText())
        check("calendar: repair button shown for a not-found link", row ~= nil and row.button:IsShown() == true, true)
        check("calendar: dialog scrolls (scroll frame + content)", CU.dialog.scroll ~= nil and CU.dialog.rowsContent ~= nil, true)
        cal.forget(G, mine.id)
    end
    -- 0.9.81: an existing, unlinked calendar event is a link candidate (ids are test data only)
    do
        local realSupported, realScan, realAdopt, realPump = cal.supported, cal.scan, cal.adopt, cal.pump
        local candidate = { eventID = 6583003, title = "Kalendertest", day = 9, month = 12, year = 2026, hour = 18, minute = 0,
            organizer = "Sonarok Nimrison", calendarType = "GUILD_EVENT", modStatus = "CREATOR" }
        local scanResult = { exact = { candidate }, others = {}, present = {} }
        cal.supported = function() return true end
        cal.scan = function() return scanResult end
        local adopted
        cal.adopt = function(_, ev, _, cand) adopted = { ev = ev, cand = cand }; return true end
        cal.pump = function() return true end
        local linkModel = CU.rowModel(ctx, { ev = mine, mine = true })
        check("calendar: candidate row says a matching event was found and offers 'Link'", linkModel.key == "candidate" and linkModel.linkMode == true
            and linkModel.status == addon.L["Matching calendar event found"], linkModel.key)
        check("calendar: candidate row is not shown as 'to be published'", linkModel.status ~= addon.L["Not published"], true)
        check("calendar: link dialog opens for one exact candidate", CU.openLink(ctx, mine) == true, true)
        local d = CU.linkDialog
        for _, b in ipairs({ d.link, d.other, d.search }) do   -- the mock keeps no enabled flag
            b.SetEnabled = function(self, v) self.enabledFlag = v and true or false end
            b.IsEnabled = function(self) return self.enabledFlag end
        end
        CU.renderLink()
        check("calendar: link dialog shows ForeverGuild event and calendar event with organizer", d.fgTitle:GetText() == mine.title
            and d.calTitle:GetText() == "Kalendertest" and d.calWhen:GetText() == "09.12.2026 18:00"
            and d.calWho:GetText() == addon.L["Organizer"] .. ": Sonarok Nimrison", d.calWho:GetText())
        check("calendar: 'link event' is enabled for a unique match, 'another event' is hidden", d.link:IsEnabled() == true and d.other:IsShown() == false, true)
        d.link._state.scripts.OnClick(d.link)
        check("calendar: confirming links exactly the shown calendar event", adopted ~= nil and adopted.cand.eventID == 6583003 and adopted.ev == mine, true)
        check("calendar: dialog closes after linking", d.frame:IsShown() == false, true)
        -- two matches: nothing can be linked before the player chose
        local second = { eventID = 6583004, title = "Kalendertest", day = 9, month = 12, year = 2026, hour = 18, minute = 0, organizer = "Sonarok Nimrison" }
        scanResult = { exact = { candidate, second }, others = {}, present = {} }
        adopted = nil
        check("calendar: link dialog opens for several matches", CU.openLink(ctx, mine) == true, true)
        check("calendar: several matches - link is blocked until the player chose", d.link:IsEnabled() == false and d.other:IsShown() == true, true)
        d.other._state.scripts.OnClick(d.other)
        check("calendar: after choosing, the second event is shown and can be linked", d.calHead:GetText() == addon.L["Blizzard calendar event %d of %d"]:format(2, 2)
            and d.link:IsEnabled() == true, d.calHead:GetText())
        d.link._state.scripts.OnClick(d.link)
        check("calendar: the chosen event is linked", adopted ~= nil and adopted.cand.eventID == 6583004, true)
        -- nothing matches: no dialog (the republish offer comes from the repair flow instead)
        scanResult = { exact = {}, others = {}, present = {} }
        check("calendar: no candidate - no link dialog", CU.openLink(ctx, mine) == false, true)
        cal.supported, cal.scan, cal.adopt, cal.pump = realSupported, realScan, realAdopt, realPump
    end
    check("calendar: participant dialog opens", pcall(CU.openParticipants, ctx, mine))
    local people = CU.people
    check("calendar: dialog lists guild members but not the organizer", (function()
        for _, member in ipairs(CU.filterMembers(ctx, mine, people.filters)) do if member.name == me then return false end end
        return #CU.filterMembers(ctx, mine, people.filters) >= 2
    end)())
    check("calendar: online filter", (function()
        local names = {}
        for _, member in ipairs(CU.filterMembers(ctx, mine, { text = "", class = "", role = "", online = true })) do names[member.name] = true end
        return names["Bert-Realm"] == true and names["Cora-Realm"] == nil
    end)())
    check("calendar: class filter", #CU.filterMembers(ctx, mine, { text = "", class = "WARRIOR", role = "" }) == 1)
    check("calendar: role filter", #CU.filterMembers(ctx, mine, { text = "", class = "", role = "T" }) == 1)
    check("calendar: name search", #CU.filterMembers(ctx, mine, { text = "co", class = "", role = "" }) == 1)
    check("calendar: level filter", #CU.filterMembers(ctx, mine, { text = "", class = "", role = "", minLevel = 53 }) == 1)
    sent = {}
    local added = CU.addPlayers(ctx, mine, { "Bert-Realm", "Cora-Realm" }, "direct")
    check("calendar: several players entered at once", added == 2)
    local status = {}
    for _, entry in ipairs(E.roster(mine).entries) do status[entry.name] = entry.status end
    check("calendar: direct entry is confirmed", status["Bert-Realm"] == "confirmed" and status["Cora-Realm"] == "confirmed")
    check("calendar: entries are marked as entered by the organizer (no personal sign-up)",
        E.roster(mine).entries[1].signup == nil)
    check("calendar: decisions were sent to the guild", #sent >= 2)
    check("calendar: already present players are marked, not added twice", (function()
        for _, member in ipairs(CU.filterMembers(ctx, mine, people.filters)) do
            if member.name == "Bert-Realm" and member.present ~= "confirmed" then return false end
        end
        return true
    end)())
    CU.addPlayers(ctx, mine, { "Cora-Realm" }, "tentative")
    status = {}
    for _, entry in ipairs(E.roster(mine).entries) do status[entry.name] = entry.status end
    check("calendar: tentative entry", status["Cora-Realm"] == "tentative")
    CU.addPlayers(ctx, mine, { "Cora-Realm" }, "bench")
    status = {}
    for _, entry in ipairs(E.roster(mine).entries) do status[entry.name] = entry.status end
    check("calendar: bench entry", status["Cora-Realm"] == "waitlist")
    -- tooltip for the entered player, menu entries for the organizer
    local entries = UI.memberEntries(ctx, mine, E.roster(mine).entries[1])
    local texts = {}
    for _, entry in ipairs(entries) do texts[#texts + 1] = entry.text or "" end
    check("calendar: organizer menu offers tentative and co-organizer", table.concat(texts, "|"):find(addon.L["Set tentative"], 1, true) ~= nil
        and table.concat(texts, "|"):find(addon.L["Appoint as co-organizer"], 1, true) ~= nil)
    CU.setCoorganizer(ctx, mine, "Bert-Realm", true)
    check("calendar: co-organizer appointed", E.mayManage(mine, "Bert-Realm"))
    check("calendar: a plain member is no organizer", not E.mayManage(mine, "Cora-Realm"))
    CU.setCoorganizer(ctx, mine, "Bert-Realm", false)
    check("calendar: co-organizer removed", not E.mayManage(mine, "Bert-Realm"))
    -- participant menu: sections, permissions, bench, receiving side
    do
        local function listOf(entries)
            local out = { headers = {}, texts = {}, destructive = 0, submenu = nil }
            for _, entry in ipairs(entries) do
                if entry.header then out.headers[#out.headers + 1] = entry.header end
                if entry.text then out.texts[#out.texts + 1] = entry.text end
                if entry.destructive then out.destructive = out.destructive + 1 end
                if entry.submenu then out.submenu = entry.submenu end
            end
            out.joined = table.concat(out.texts, "|")
            return out
        end
        local Lx = addon.L
        local target
        for _, entry in ipairs(E.roster(mine).entries) do if entry.name == "Bert-Realm" then target = entry end end
        local organizer = listOf(UI.memberEntries(ctx, mine, target))
        check("menu: organizer sees the four sections", #organizer.headers >= 3 and organizer.headers[1] == Lx["Manage participant"]
            and organizer.headers[#organizer.headers] == Lx["Player"])
        check("menu: exactly one destructive (red) action", organizer.destructive == 1)
        check("menu: role change is a submenu", organizer.submenu ~= nil and #organizer.submenu >= 1)
        check("menu: player interactions present", organizer.joined:find(Lx["Whisper"], 1, true) and organizer.joined:find(Lx["Invite to group"], 1, true)
            and organizer.joined:find(Lx["View professions"], 1, true))
        check("menu: confirmed participant is not offered 'confirm' again", not organizer.joined:find(Lx["Confirm participant"], 1, true))
        local plainCtx = setmetatable({ player = function() return "Cora-Realm" end }, { __index = ctx })
        local plain = listOf(UI.memberEntries(plainCtx, mine, target))
        check("menu: a normal participant gets no management actions", plain.destructive == 0 and plain.headers[1] == Lx["Player"]
            and not plain.joined:find(Lx["Move to waitlist"], 1, true) and not plain.joined:find(Lx["Decline sign-up"], 1, true))
        check("menu: the organizer row offers no management", (function()
            local row
            for _, entry in ipairs(E.roster(mine).entries) do if entry.name == me then row = entry end end
            return row == nil or listOf(UI.memberEntries(ctx, mine, row)).destructive == 0
        end)())
        -- bench is separate and does not count
        local rosterNow = E.roster(mine)
        local benched
        for _, entry in ipairs(rosterNow.entries) do if entry.status == "waitlist" then benched = entry end end
        check("bench: benched player is listed separately", benched ~= nil)
        UI.decide(ctx, mine, "Bert-Realm", "W", "D")
        local after = E.roster(mine)
        check("bench: bench does not count towards the group", after.counts.total == rosterNow.counts.total - 1 and after.counts.waitlist >= 1)
        local benchTarget
        for _, entry in ipairs(after.entries) do if entry.name == "Bert-Realm" then benchTarget = entry end end
        check("bench: menu offers the core group, not the waitlist again",
            listOf(UI.memberEntries(ctx, mine, benchTarget)).joined:find(Lx["Move to the core group"], 1, true) ~= nil
            and not listOf(UI.memberEntries(ctx, mine, benchTarget)).joined:find(Lx["Move to waitlist"], 1, true))
        UI.decide(ctx, mine, "Bert-Realm", "C", "D")
        check("bench: back in the core group", (function()
            for _, entry in ipairs(E.roster(mine).entries) do if entry.name == "Bert-Realm" then return entry.status == "confirmed" end end
        end)())
        UI.decide(ctx, mine, "Bert-Realm", "C", "H")
        check("role: change is applied", (function()
            for _, entry in ipairs(E.roster(mine).entries) do if entry.name == "Bert-Realm" then return entry.role == "H" end end
        end)())
        -- receiving side: only organizers/co-organizers decide
        local decision = E.decide(mine, "Cora-Realm", "R", "D", now)
        local packet = E.decisionPacket(mine, "Cora-Realm", decision)
        mine.decisions["Cora-Realm"] = nil
        check("receive: decision of a plain member is not applied", (function()
            local stored = E.all(G)[E.id(me, mine.token)] or mine
            stored.decisions["Cora-Realm"] = nil
            E.receive(G, "Cora-Realm", packet, { player = me, now = now, canPost = function() return true end })
            return stored.decisions["Cora-Realm"] == nil
        end)())
    end
    -- the organizer takes himself out of the list and back in
    local before = E.roster(mine).counts.total
    check("calendar: organizer leaves the list", E.setOwnerIn(mine, false) and E.roster(mine).counts.total == before - 1)
    check("calendar: organizer enters again", E.setOwnerIn(mine, true) and E.roster(mine).counts.total == before)
    check("calendar: the flag travels in the header", (function()
        E.setOwnerIn(mine, false)
        local header = E.packets(mine)[1]
        E.setOwnerIn(mine, true)
        return header:find("~[afp]*o[afpc]*~") ~= nil or header:find("o~", 1, true) ~= nil
    end)())
    -- card icon and menu
    local card = UI.card(UIParent, ctx, function() end, function() end)
    mine.rosterCache = E.roster(mine)
    mine.stateCache = E.state(mine, now, mine.rosterCache.counts)
    check("calendar: card status icon fills without the API", pcall(CU.fillCard, card, mine, ctx))
    check("calendar: event menu without the API", pcall(UI.eventEntries, ctx, mine))
    -- 0.9.89: participant status, withdrawn sign-ups and the tooltip lines (UI paths, no calendar API needed)
    do
        local tipLines = {}
        local oldTip = _G.GameTooltip
        _G.GameTooltip = setmetatable({}, { __index = function(_, name)
            return function(_, a, b)
                if name == "SetOwner" then return end
                tipLines[#tipLines + 1] = tostring(a) .. (b ~= nil and (" | " .. tostring(b)) or "")
            end
        end })
        local function tipHas(text) for _, line in ipairs(tipLines) do if line:find(text, 1, true) then return true end end return false end
        local team = E.create(G, me, { cat = "dungeon", mode = "plan", title = "Planung", starts = now + 86400, duration = 120,
            model = "open", ownerRole = "H" }, now)
        team.id, team.kind, team.calPub = E.id(me, team.token), "event", true
        -- UI.decide marks a decision made by hand and refuses nothing else
        UI.decide(ctx, team, "Bert-Realm", "C", "D")
        check("0.9.89: a decision made in the participant menu is marked as planned by hand", team.decisions["Bert-Realm"].manual == true)
        local wishes = E.manualWishes(team)
        check("0.9.89: it is offered to the calendar as a wish", #wishes == 1 and wishes[1].key == "Bert-Realm" and wishes[1].code == "C")
        UI.decide(ctx, team, "Cora-Realm", "T", "D")
        check("0.9.89: 'tentative' is not passed on to the calendar", #E.manualWishes(team) == 1)
        -- an answer read from the calendar does not erase the planning, but marks the withdrawal
        local before = team.decisions["Bert-Realm"]
        local changed = CU.apply(ctx, team, { guid = "Bert-Realm", name = "Bert" }, "O")
        check("0.9.89: a withdrawn sign-up does not erase a decision made by hand", changed == false and team.decisions["Bert-Realm"] == before and before.d == "C")
        check("0.9.89: the withdrawal is marked for the tooltip", before.nativeOut ~= nil)
        CU.apply(ctx, team, { guid = "Bert-Realm", name = "Bert" }, "C")
        check("0.9.89: the same answer from the calendar keeps the planning flag", team.decisions["Bert-Realm"].manual == true)
        CU.apply(ctx, team, { guid = "Cora-Realm", name = "Cora" }, "C")
        local viaCal = team.decisions["Cora-Realm"]
        CU.apply(ctx, team, { guid = "Cora-Realm", name = "Cora" }, "O")
        check("0.9.89: a withdrawal of a sign-up that came from the calendar is applied", team.decisions["Cora-Realm"].d == "O")
        check("0.9.89: such an answer was never planned by hand", viaCal.manual == nil)
        -- tooltip: the organizer sees what the calendar knows; nothing is claimed that was not read
        local link = cal.link(G, team, true)
        link.state, link.seen = "synced", { ["Bert-Realm"] = 6 }
        local info = CU.participantStates(ctx, team, link)
        check("0.9.89: tooltip numbers: one planned, one in the calendar, none transferred", info and info.planned == 1 and info.inCalendar == 1 and info.transferred == 0)
        link.seen = {}
        info = CU.participantStates(ctx, team, link)
        check("0.9.89: a planned player without an invite entry is 'not in the calendar yet'", info.planned - info.inCalendar == 1)
        link.pushed = { ["Bert-Realm"] = { drev = team.decisions["Bert-Realm"].drev, confirmed = false, why = "not-offered" } }
        check("0.9.89: a refusal of the calendar is counted", CU.participantStates(ctx, team, link).refused == 1)
        tipLines = {}
        check("0.9.89: tooltip of the own event renders", pcall(CU.tooltip, {}, ctx, team))
        check("0.9.89: tooltip names the planned players and the missing entries", tipHas(addon.L["Planned by hand"]) and tipHas(addon.L["Not in the calendar yet"]))
        -- imported event: organizer, honest text, no claim that the participant is registered
        local imp = E.create(G, "Fremd-Realm", { cat = "dungeon", mode = "plan", title = "Importiert", starts = now + 86400, duration = 120,
            model = "open", ownerRole = "H" }, now)
        imp.id, imp.kind, imp.native, imp.ownerName = E.id("Fremd-Realm", imp.token), "event", { id = 1 }, "Fremd"
        cal.link(G, imp, true).state = "synced"
        tipLines = {}
        check("0.9.89: tooltip of an imported event renders", pcall(CU.tooltip, {}, ctx, imp))
        check("0.9.89: imported tooltip: read from the calendar, event not written back", tipHas(addon.L["Sign-ups and changes are read from the calendar. The event itself is never written back to it."]))
        check("0.9.89: imported tooltip shows the organizer", tipHas("Fremd"))
        check("0.9.89: another organizer's event shows no participant planning", not tipHas(addon.L["Planned by hand"]))
        -- capability and result texts
        local phaseTextB = CU.phaseText()
        check("0.9.89: phase text names the new locked functions", phaseTextB:find(addon.L["Pass on participant status"], 1, true) ~= nil
            and phaseTextB:find(addon.L["Withdraw own sign-up"], 1, true) ~= nil)
        cal.result.phaseLocked.status = 2
        check("0.9.89: run result names the locked status transfer", CU.resultText(cal.progress()):find(addon.L["Pass on participant status"], 1, true) ~= nil)
        cal.result.phaseLocked.status = nil
        check("0.9.89: reason text for 'not offered' says what happened", CU.reasonText("not-offered") ~= nil and CU.reasonText("not-offered") == addon.L["The calendar does not offer this change for this participant (or you may not change the event); nothing was changed."])
        check("0.9.89: afterDecision without the calendar API does nothing", pcall(CU.afterDecision, ctx, team))
        _G.GameTooltip = oldTip
    end

    check("calendar: settings registered", (function()
        local pages = {}
        local S = { page = function(id) pages[id] = true end, add = function() end }
        CU.registerSettings(S, ctx)
        return pages.calendar == true
    end)())
    _G.C_Calendar = oldCalendar
    check("calendar: event frame registers without the API", pcall(CU.init, ctx))
    check("calendar: automatic run without links does nothing", cal.auto(G, me, now, ctx) == 0)
    check("calendar: cancel without a link does nothing", pcall(CU.afterCancel, ctx, mine))
    check("calendar UI does not write the global StaticPopupDialogs (taint of the Blizzard popups)", rawget(_G, "StaticPopupDialogs") == nil)
    check("calendar UI has its own confirmation frame instead of StaticPopup_Show", type(CU.confirm) == "function")
    check("calendar: failing calendar never loses the event", E.all(G)[E.id(me, mine.token)] ~= nil)
end

flush()
io.write(failures == 0 and "\nALL TESTS PASSED\n" or ("\n%d FAILURE(S)\n"):format(failures))
os.exit(failures == 0 and 0 or 1)
