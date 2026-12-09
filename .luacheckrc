-- Luacheck-Konfiguration fuer ForeverGuild (WoW Forever, Interface 16001, Lua 5.1).
-- Globals wurden aus den tatsaechlich im Code referenzierten Namen abgeleitet
-- (luacheck-Lauf vom 2026-11-25), nicht geraten.
std = "lua51"

exclude_files = {
    "tools/test_*.lua",
    ".git/**",
    ".claude-context/**",
}

-- Blizzard-WoW-API und Lua-Erweiterungen, die dieses Addon lesend verwendet.
read_globals = {
    -- Blizzard calendar integration (0.9.72)
    "C_Calendar", "C_DateAndTime", "CalendarFrame", "Calendar_LoadUI", "ToggleCalendar", "DEFAULT_CHAT_FRAME", "ShowUIPanel", "CLASS_SORT_ORDER",
    "LOCALIZED_CLASS_NAMES_MALE", "FauxScrollFrame_GetOffset", "FauxScrollFrame_OnVerticalScroll", "FauxScrollFrame_Update",
    "C_AddOns", "C_ChatInfo", "C_GuildInfo", "C_Item", "C_PartyInfo",
    "C_PlayerInteractionManager", "C_Spell", "C_SpellBook", "C_Timer", "C_TradeSkillUI",
    "ChatFontNormal", "ChatFrame_SendTell", "CreateColor", "CreateFrame", "Enum",
    "ChatFrame_AddMessageEventFilter", "ChatFrameUtil", "ERR_CHAT_PLAYER_NOT_FOUND_S", "GameFontDisable", "GameFontDisableSmall", "GameFontHighlight", "GameFontHighlightSmall", "GameFontNormal", "GameFontNormalSmall", "GameFontNormalLarge",
    "GameTooltip", "GetBuildInfo", "GetCurrentGuildBankTab", "GetGuildBankItemInfo",
    "GetGuildBankItemLink", "GetGuildBankMoney", "GetGuildBankTabInfo", "GetGuildInfo",
    "GetGuildRosterInfo", "GetGuildRosterLastOnline", "GetItemClassInfo", "GetItemInfo",
    "GetItemInfoInstant", "GetItemSubClassInfo", "GetLocale", "GetNormalizedRealmName",
    "GetNumGuildBankTabs", "GetNumGuildMembers", "GetProfessionInfo", "GetProfessions",
    "GetServerTime", "GetTalentTabInfo", "GetTime", "GuildBankFrame", "ITEM_QUALITY_COLORS",
    "InCombatLockdown", "InviteUnit", "PlaySound", "SOUNDKIT", "UnitLevel", "GetInventoryItemLink", "GameTooltip_ShowCompareItem", "CloseDropDownMenus", "Menu", "IsInGuild", "LoadAddOn", "MAX_GUILDBANK_SLOTS_PER_TAB",
    "Minimap", "QueryGuildBankTab", "RAID_CLASS_COLORS", "CLASS_ICON_TCOORDS","SetCurrentGuildBankTab", "UIParent",
    "UISpecialFrames", "UnitAffectingCombat", "UnitClass", "UnitFactionGroup", "UnitFullName",
    "date", "geterrorhandler", "strlower", "time",
    -- Groups & events (0.9.66): quest log, link insertion, context menus, guild chat post.
    "C_QuestLog", "ChatEdit_InsertLink", "GetCursorPosition", "C_Reputation", "GetNumFactions", "GetFactionInfo",
    "ExpandFactionHeader",
    -- Event sync 0.9.67: faction name by ID in the client's language (guarded, as in
    -- ForeverDungeonJournal/CraftersJournal on WoW Forever).
    "GetFactionInfoByID",
    -- Identity 0.9.69: Blizzard guild club and character GUIDs (confirmed in the Forever client:
    -- C_Club.GetGuildClubId, C_Club.GetMemberInfoForSelf, UnitGUID; others guarded).
    "C_Club", "UnitGUID",
    -- Clickable "addon:" chat links (EventRegistry "SetItemRef", as used by ForeverAuras on Forever).
    "EventRegistry",
    -- Member context menu 0.9.70 (all guarded, disabled with a hint when missing).
    "C_FriendList", "UnitInParty", "UnitInRaid", "IsInGroup", "UnitIsGroupLeader", "UnitIsGroupAssistant",
    "InspectUnit", "CanInspect", "ChatFrame_OpenChat",
    -- Guild bank 0.9.66 display (guarded).
    "BreakUpLargeNumbers", "IsModifiedClick", "MenuUtil", "SendChatMessage", "hooksecurefunc", "tinsert",
}

-- Vom Addon selbst gesetzte globale Namen (SavedVariables, Slash-Befehle).
globals = {
    "ForeverGuildBackgroundScan", "ForeverGuildBankCache", "ForeverGuildBankGold",
    "ForeverGuildBoard", "ForeverGuildBoardNotes", "ForeverGuildMarket", "ForeverGuildBoardRights", "ForeverGuildPartners", "ForeverGuildCharacter", "ForeverGuildDB",
    "ForeverGuildDiagnostics", "ForeverGuildDiscoveredRecipes", "ForeverGuildItemCache",
    "ForeverGuildLog", "ForeverGuildOrderRelays", "ForeverGuildOrderSequence",
    "ForeverGuildOrders", "ForeverGuildOwnRoles", "ForeverGuildRoleRecords",
    "ForeverGuildRoles", "ForeverGuildSettings", "ForeverGuildSetupShown",
    "ForeverGuildEvents", "ForeverGuildEventSync", "ForeverGuildIdentity", "SLASH_FOREVERGUILD1",
}

-- Rezeptkataloge: generierte Datentabellen, lange Zeilen sind hier kein Stilproblem.
files["ForeverGuild/RecipeCatalog.lua"] = { max_line_length = false }
files["ForeverGuild/RecipeOutputs.lua"] = { max_line_length = false }

-- Translation catalog: long lines from translated strings are unavoidable.
files["ForeverGuild/Locale.lua"] = { max_line_length = false }
