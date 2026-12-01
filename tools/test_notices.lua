-- Tests for Notices.lua (shared notification view: tab counters, minimap letter, overview)
-- and the event notifications that use it, with the permissive frame mock of
-- test_market_ui.lua. Layout, textures and real events need the game.
-- Usage: lua tools/test_notices.lua   (from the repository root)
local failures = 0
local function check(name, condition, detail)
    io.write((condition and "ok   " or "FAIL ") .. name .. (detail ~= nil and not condition and (" – " .. tostring(detail)) or "") .. "\n")
    if not condition then failures = failures + 1 end
end
local source = assert(io.open("tools/test_market_ui.lua", "rb")):read("*a")
local mock = source:match("(local timers = {}.-)\nlocal whispered")
assert(mock, "mock not found")
assert(loadstring(mock .. "\n_G.__object = object"))()
local object = _G.__object
_G.Minimap = object("Frame")
_G.Minimap._state.width = 140
_G.Minimap.GetCenter = function() return 500, 500 end
_G.GetCursorPosition = function() return 400, 500 end
_G.ForeverGuildSettings, _G.ForeverGuildMarket, _G.ForeverGuildEvents, _G.ForeverGuildOrderSequence = {}, {}, nil, 0
_G.CreateColor = function() return {} end
_G.tinsert = table.insert
local addon = {}
for _, file in ipairs({ "Locale.lua", "Market.lua", "GroupActivities.lua", "BoardNotes.lua", "Events.lua", "EventsUI.lua",
    "Notices.lua" }) do
    assert(loadfile("ForeverGuild/" .. file))("ForeverGuild", addon)
end
local N, market, E, UI, L = addon.notices, addon.market, addon.events, addon.eventsUI, addon.L
local G, now = "Realm:Gilde", 1700000000

-- Host: a window with the two side tabs.
local function tab()
    local frame = CreateFrame("Frame")
    frame.Icon = object("Texture")
    frame.click = CreateFrame("Button")
    return frame
end
local window = { ordersTab = tab(), boardTab = tab() }
local openedNotes, openedSettings = 0, 0
N.host.guild = function() return G end
N.host.window = function() return window end
N.host.inCombat = function() return false end
N.host.openNotes = function() openedNotes = openedNotes + 1 end
N.host.openSettings = function() openedSettings = openedSettings + 1 end
local legacy = 0
N.host.legacyUnread = function() return legacy end

-- 1. Categories -------------------------------------------------------------------------------------------
check("direct order = new personal order", N.category({ code = "direct" }) == "order")
check("assigned order = new personal order", N.category({ code = "assigned" }) == "order")
check("public order on the board", N.category({ code = "match" }) == "public")
check("other order codes = change", N.category({ code = "accepted" }) == "orderChange")
check("new event", N.category({ source = "event", code = "new" }) == "event")
check("event change", N.category({ source = "event", code = "moved" }) == "eventChange")

-- 2. Counting: per tab, deduplicated by key, read and disabled categories excluded -----------------------
market.notify(G, "o1@1:direct", { key = "O1", code = "direct" }, now)
market.notify(G, "o1@2:accepted", { key = "O1", code = "accepted" }, now)
market.notify(G, "o1@3:progress", { key = "O1", code = "progress" }, now)
market.notify(G, "o2@1:match", { key = "O2", code = "match" }, now)
local again = market.notify(G, "o2@1:match", { key = "O2", code = "match" }, now)
check("repeated sync does not store twice", again == false)
N.addEvent(G, "new:E1", { code = "new", key = "E1", eventId = "E1", title = "Neu", detail = "x" }, now)
N.addEvent(G, "new:E1", { code = "new", key = "E1", eventId = "E1", title = "Neu", detail = "x" }, now)
N.addEvent(G, "moved:E2", { code = "moved", key = "E2", eventId = "E2", title = "Verschoben", detail = "y" }, now)
local counts = N.summary(G)
check("one new personal order", counts.order == 1, counts.order)
check("two change notes of one order count once", counts.orderChange == 1, counts.orderChange)
check("one public order", counts.public == 1)
check("one new event (stored once)", counts.event == 1, counts.event)
check("one event change", counts.eventChange == 1)
check("total", counts.total == 5, counts.total)
check("orders tab: one order (key O1)", counts.tabs.orders == 1, counts.tabs.orders)
check("board tab: public order and two events", counts.tabs.board == 3, counts.tabs.board)
N.set("public", false)
check("public orders can be switched off", N.summary(G).public == 0 and N.summary(G).tabs.board == 2)
N.set("public", nil)
N.set("events", false)
check("new events can be switched off", N.summary(G).event == 0)
N.set("events", nil)
N.extra.orders = function() return { O1 = true, O9 = true } end
N.extra.board = function() return { E1 = true, E7 = true } end
counts = N.summary(G)
check("actions without notification are added once", counts.extra.orders == 1 and counts.tabs.orders == 2, counts.tabs.orders)
check("event action and notification of the same event count once", counts.extra.board == 1 and counts.tabs.board == 4, counts.tabs.board)
check("actions do not raise the minimap total", counts.total == 5)
legacy = 2
check("unread orders of the former direct system count", N.summary(G).order == 3 and N.summary(G).total == 7)
legacy = 0
N.extra = {}

-- 3. Read state: only explicit, saved with the notes -------------------------------------------------------
check("notes saved in the character's notification store", #_G.ForeverGuildMarket.notes[G] == 6, #_G.ForeverGuildMarket.notes[G])
N.markEventRead(G, "E1")
check("opening an event marks only its notes", N.summary(G).event == 0 and N.summary(G).eventChange == 1)
N.markRead(G, function(note) return note.key == "O1" end, false)
check("marked unread again", N.summary(G).event == 0 and N.summary(G).order == 1)

-- 4. Tab markers --------------------------------------------------------------------------------------------
N.refresh()
local deco = window.ordersTab.fgNotice
check("orders tab: glow and counter shown", deco and deco.glow:IsShown() and deco.badge:IsShown())
check("orders tab: count", deco and deco.text:GetText() == "1", deco and deco.text:GetText())
check("board tab: count", window.boardTab.fgNotice.text:GetText() == "2", window.boardTab.fgNotice.text:GetText())
local lines = N.lines(N.summary(G), "board")
check("tooltip lines name the kinds", #lines == 2 and lines[1]:find(L["%d new public crafting orders"]:format(1), 1, true) ~= nil, lines[1])
N.set("tabs", false)
N.refresh()
check("tab counters can be switched off", not window.ordersTab.fgNotice.badge:IsShown())
N.set("tabs", nil)

-- 5. Minimap letter -------------------------------------------------------------------------------------------
local icon = N.createMinimap()
N.refresh()
check("letter shown with unread notifications", icon:IsShown())
check("letter counter", icon.count:GetText() == tostring(N.summary(G).total))
icon._state.scripts.OnClick(icon, "LeftButton")
check("left click opens the notification overview", openedNotes == 1)
icon._state.scripts.OnClick(icon, "RightButton")
check("right click opens the notification settings", openedSettings == 1)
icon._state.scripts.OnDragStart(icon)
icon._state.scripts.OnUpdate(icon)
icon._state.scripts.OnDragStop(icon)
check("dragging saves the position (angle)", N.setting("angle") == 180, N.setting("angle"))
icon._state.scripts.OnClick(icon, "LeftButton")
check("the click that ends a drag opens nothing", openedNotes == 1)
N.resetPosition()
check("position reset", N.setting("angle") == nil)
N.set("minimap", false)
N.refresh()
check("letter can be switched off", not icon:IsShown())
N.set("minimap", nil)
market.markRead(G)
N.markRead(G)
N.refresh()
check("letter hidden without unread notifications", not icon:IsShown())
check("tab markers hidden without unread notifications", not window.boardTab.fgNotice.badge:IsShown())

-- 6. Event notifications go to the shared store; reminders do not ---------------------------------------------
local ctx = { guild = function() return G end, clock = function() return now end, player = function() return "Anna-Realm" end,
    displayName = function(name) return name:match("^[^-]+") end, isMember = function() return true end,
    hidden = function() return false end, myLevel = function() return 52 end, boardTab = function() return window.boardTab end,
    icon = "icon", button = function(parent) return CreateFrame("Button", nil, parent) end }
local ev = E.create(G, "Bert-Realm", { cat = "dungeon", mode = "plan", title = "Stratholme", starts = now + 86400,
    model = "dungeon", slots = { T = 1, H = 1, D = 3 }, ownerRole = "T", dungeon = 25 }, now)
_G.print = function() end
UI.notify(ctx, "new", ev, nil, "new:" .. E.id(ev.owner, ev.token))
UI.notify(ctx, "new", ev, nil, "new:" .. E.id(ev.owner, ev.token))
counts = N.summary(G)
check("new event: one notification for board and minimap", counts.event == 1 and counts.tabs.board == 1, counts.event)
UI.notify(ctx, "confirmed", ev, nil, "confirmed:" .. E.id(ev.owner, ev.token) .. "::1")
check("sign-up change stored as event change", N.summary(G).eventChange == 1)
UI.notify(ctx, "soon", ev, "x", "soon:1")
check("reminder is not stored as notification", N.summary(G).total == 2)
local stored
for _, note in ipairs(market.notes(G)) do
    if note.source == "event" and note.code == "new" and note.eventId == E.id(ev.owner, ev.token) then stored = note end
end
check("notification with title, description, time and icon", stored ~= nil and stored.title ~= "" and stored.detail:find("Stratholme", 1, true) ~= nil
    and stored.at == now and stored.icon ~= nil)
ev.id, ev.kind = E.id(ev.owner, ev.token), "event"
UI.markRead(ctx, ev)
check("showing an event does not mark its notifications", N.summary(G).event == 1)
UI.markRead(ctx, ev, true)
check("opening it does", N.summary(G).event == 0 and N.summary(G).eventChange == 0)

-- 7. Shared context menu with header (class color, level and class) ----------------------------------------------
_G.GetCursorPosition = function() return 300, 300 end
UI.menu(nil, "Sonarok Nimrison", { { text = "Anflüstern", func = function() end }, { divider = true },
    { text = "Inspizieren", disabled = true, tooltip = "Ziel auswählen" } },
    { titleColor = { .1, .5, .9 }, subtitle = "Stufe 60 · Schamane · Online" })
local menu = _G.ForeverGuildEventMenu
check("menu shown with subtitle", menu:IsShown() and menu.subtitle:GetText() == "Stufe 60 · Schamane · Online")
check("closing with Escape (registered)", (function()
    for _, name in ipairs(_G.UISpecialFrames) do if name == "ForeverGuildEventMenu" then return true end end
    return false
end)())
UI.menu(nil, "Ohne Kopf", { { text = "x", func = function() end } })
check("menus without header keep working", menu:IsShown() and not menu.subtitle:IsShown())

io.write(failures == 0 and "\nALL TESTS PASSED\n" or ("\n%d FAILURE(S)\n"):format(failures))
os.exit(failures == 0 and 0 or 1)
