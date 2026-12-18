-- Armory Hall addon (folder and saved data keep the old LionholdExport name): records bags, bank and equipped gear for each character, and builds one export string
-- ("LHX1:" + base64) that Armory Hall reads, either pasted or from this addon's SavedVariables file.
-- Nothing leaves the game by itself; addons have no network access.

local FORMAT = "LHX1"
local NUM_BAGS = NUM_BAG_SLOTS or 4
local NUM_BANK_BAGS = NUM_BANKBAGSLOTS or 6
local BANK_MAIN = BANK_CONTAINER or -1

-- Forever's client may use the modern C_Container API or the old globals; support both.
local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots

local function nameFromLink(link)
  return link and link:match("%[(.-)%]") or nil
end

local function slotItem(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if info and info.itemID then
      return info.itemID, info.stackCount or 1, info.quality or -1, info.itemName or nameFromLink(info.hyperlink) or ""
    end
  elseif GetContainerItemInfo then
    local _, count, _, quality, _, _, link, _, _, itemID = GetContainerItemInfo(bag, slot)
    if link then
      return itemID or tonumber(link:match("item:(%d+)")), count or 1, quality or -1, nameFromLink(link) or ""
    end
  end
end

local function clean(text)
  return (tostring(text or ""):gsub("[\t\n\r]", " "))
end

local function scanContainer(bag)
  local size = GetNumSlots(bag) or 0
  local items = {}
  for slot = 1, size do
    local id, count, quality, name = slotItem(bag, slot)
    if id then
      items[#items + 1] = table.concat({ slot, id, count, quality, clean(name) }, "\t")
    end
  end
  return { size = size, items = items }
end

local function character()
  LionholdExportDB = LionholdExportDB or {}
  local db = LionholdExportDB
  db.version = 1
  db.chars = db.chars or {}
  local guid = UnitGUID("player")
  if not guid then return nil end
  local c = db.chars[guid] or {}
  db.chars[guid] = c
  local _, classToken = UnitClass("player")
  local _, raceToken = UnitRace("player")
  c.name = UnitName("player")
  c.level = UnitLevel("player")
  c.class = classToken
  c.race = raceToken
  c.faction = UnitFactionGroup("player")
  c.realm = GetRealmName and GetRealmName() or ""
  -- The guild name isn't known for a few seconds after login; keep the last one we saw.
  local guild = GetGuildInfo and GetGuildInfo("player")
  if guild and guild ~= "" then c.guild = guild elseif c.guild == nil then c.guild = "" end
  return c
end

-- Right after login and during logout the game reports empty bags (size 0). Such a read is never saved, so it can't
-- replace real data. The backpack always has 16 slots once inventory has loaded.
local function scanBags()
  if (GetNumSlots(0) or 0) == 0 then return false end
  local c = character()
  if not c then return false end
  local bags = {}
  for bag = 0, NUM_BAGS do
    bags[bag + 1] = scanContainer(bag)
    bags[bag + 1].bag = bag
  end
  c.bags = bags
  c.bagsAt = time()
  return true
end

-- The bank can only be read while the bank window is open, so it is saved on each visit.
local function scanBank()
  local main = scanContainer(BANK_MAIN)
  if main.size == 0 then return false end
  local c = character()
  if not c then return false end
  main.bag = BANK_MAIN
  local bank = { main }
  for bag = NUM_BAGS + 1, NUM_BAGS + NUM_BANK_BAGS do
    local scanned = scanContainer(bag)
    scanned.bag = bag
    bank[#bank + 1] = scanned
  end
  c.bank = bank
  c.bankAt = time()
  return true
end

local function scanEquipment()
  local equipped = {}
  for slot = 1, 19 do
    local link = GetInventoryItemLink("player", slot)
    local id = GetInventoryItemID and GetInventoryItemID("player", slot) or (link and tonumber(link:match("item:(%d+)")))
    if id then
      local quality = GetInventoryItemQuality and GetInventoryItemQuality("player", slot) or -1
      equipped[#equipped + 1] = table.concat({ slot, id, quality or -1, clean(nameFromLink(link)) }, "\t")
    end
  end
  -- Nothing equipped at all means the game hasn't loaded gear yet (or is logging out).
  if #equipped == 0 then return false end
  local c = character()
  if not c then return false end
  c.equipped = equipped
  c.equipAt = time()
  return true
end

-- Gold, in copper. Read during play only (like bags, it isn't trustworthy while logging out).
local function scanMoney()
  local money = GetMoney and GetMoney()
  if money == nil then return false end
  local c = character()
  if not c then return false end
  c.money = money
  c.moneyAt = time()
  return true
end

-- Currencies (Merchant's Favor and any others), from the currency tab. Feature-detected: older clients lack the API.
local function hasCurrencyApi()
  return C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListSize and C_CurrencyInfo.GetCurrencyListInfo
end
local function scanCurrencies()
  if not hasCurrencyApi() then return false end
  local list = {}
  for i = 1, C_CurrencyInfo.GetCurrencyListSize() or 0 do
    local info = C_CurrencyInfo.GetCurrencyListInfo(i)
    if info and not info.isHeader and info.name and (info.quantity or 0) > 0 then
      list[#list + 1] = clean(info.name) .. "\t" .. (info.quantity or 0)
    end
  end
  local c = character()
  if not c then return false end
  c.currencies = list
  c.currenciesAt = time()
  return true
end

-- ---------- World map: zone placement, flight masters, last position ----------
-- Everything here comes from the game's own Lua API. Each call is feature-detected and wrapped in pcall, so a client
-- without an API simply records less; it never breaks the bag export.
local CONTINENTS = { 1415, 1414 } -- Eastern Kingdoms, Kalimdor
local GEO_VERSION = "1.2.0" -- re-capture when the addon's geometry format changes
local MAP_TYPE_CONTINENT = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2
local MAP_TYPE_ZONE = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3

local function round4(n)
  return n and math.floor(n * 10000 + 0.5) / 10000 or 0
end

local function xyOf(pos)
  if not pos then return nil end
  if pos.GetXY then return pos:GetXY() end
  return pos.x, pos.y
end

-- The texture files the game draws a map with (its first art layer), so the site can show the same map the player
-- sees with pins that line up: "mapId layerW layerH tileW tileH id,id,...".
local function artOf(mapId)
  if not (C_Map.GetMapArtLayers and C_Map.GetMapArtLayerTextures) then return nil end
  local okL, layers = pcall(C_Map.GetMapArtLayers, mapId)
  local layer = okL and layers and layers[1]
  if not layer then return nil end
  local okT, textures = pcall(C_Map.GetMapArtLayerTextures, mapId, 1)
  if not okT or not textures or #textures == 0 then return nil end
  return table.concat({ mapId, layer.layerWidth or 0, layer.layerHeight or 0, layer.tileWidth or 0, layer.tileHeight or 0,
    table.concat(textures, ",") }, "\t")
end

-- Zone rectangles on each continent, every flight master the map knows about, and each map's art tiles. Account-wide,
-- captured automatically once per client build and addon version (it only changes with patches).
local function scanGeometry(force)
  if not (C_Map and C_Map.GetMapChildrenInfo and C_Map.GetMapRectOnMap) then return false end
  LionholdExportDB = LionholdExportDB or {}
  local db = LionholdExportDB
  local build = select(2, GetBuildInfo()) or ""
  if not force and db.geo and db.geo.build == build and db.geo.version == GEO_VERSION and #(db.geo.zones or {}) > 0 then return true end
  local zones, nodes, art = {}, {}, {}
  for _, cont in ipairs(CONTINENTS) do
    art[#art + 1] = artOf(cont)
    local ok, children = pcall(C_Map.GetMapChildrenInfo, cont, MAP_TYPE_ZONE, false)
    for _, child in ipairs(ok and children or {}) do
      local okRect, minX, maxX, minY, maxY = pcall(C_Map.GetMapRectOnMap, child.mapID, cont)
      if okRect and minX and maxX and maxX > minX then
        zones[#zones + 1] = table.concat({ cont, child.mapID, round4(minX), round4(maxX), round4(minY), round4(maxY), clean(child.name) }, "\t")
        art[#art + 1] = artOf(child.mapID)
      end
    end
    if C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap then
      local okNodes, list = pcall(C_TaxiMap.GetTaxiNodesForMap, cont)
      for _, n in ipairs(okNodes and list or {}) do
        local x, y = xyOf(n.position)
        if n.nodeID and x then
          nodes[#nodes + 1] = table.concat({ cont, n.nodeID, round4(x), round4(y), n.faction or -1, clean(n.atlasName), clean(n.name) }, "\t")
        end
      end
    end
  end
  if #zones == 0 then return false end
  db.geo = { build = build, version = GEO_VERSION, at = time(), zones = zones, nodes = nodes, art = art }
  return true
end

-- Flight paths this character knows, read while a flight master's map is open. Known nodes accumulate across visits
-- (each flight master only shows its own continent).
local KNOWN_STATES = { CURRENT = true, REACHABLE = true, DISTANT = true }
local function scanTaxi()
  local c = character()
  if not c then return false end
  c.taxi = c.taxi or {}
  local mapId = (GetTaxiMapID and GetTaxiMapID()) or 0
  local seen = 0
  if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and mapId > 0 then
    local ok, list = pcall(C_TaxiMap.GetAllTaxiNodes, mapId)
    local current = Enum and Enum.FlightPathState and Enum.FlightPathState.Current or 0
    local reachable = Enum and Enum.FlightPathState and Enum.FlightPathState.Reachable or 1
    for _, n in ipairs(ok and list or {}) do
      if n.nodeID and (n.state == current or n.state == reachable) then
        local x, y = xyOf(n.position)
        c.taxi["id" .. n.nodeID] = table.concat({ n.nodeID, mapId, round4(x), round4(y), clean(n.name) }, "\t")
        seen = seen + 1
      end
    end
  end
  if seen == 0 and NumTaxiNodes and TaxiNodeName then
    -- The classic API: no node ids, so nodes are keyed by name.
    for i = 1, NumTaxiNodes() or 0 do
      local kind = TaxiNodeGetType and TaxiNodeGetType(i) or "REACHABLE"
      if KNOWN_STATES[kind] then
        local name = TaxiNodeName(i)
        local x, y = 0, 0
        if TaxiNodePosition then x, y = TaxiNodePosition(i) end
        if name then
          c.taxi["n" .. name] = table.concat({ 0, mapId, round4(x), round4(y), clean(name) }, "\t")
          seen = seen + 1
        end
      end
    end
  end
  if seen > 0 then c.taxiAt = time() end
  return seen > 0
end

-- Where the character is. Saved on logout, /reload and zone changes; it is only ever "last synced".
local function continentOf(mapId)
  local guard = 0
  while mapId and mapId > 0 and guard < 10 do
    local info = C_Map.GetMapInfo(mapId)
    if not info then return nil end
    if info.mapType == MAP_TYPE_CONTINENT then return mapId end
    mapId = info.parentMapID
    guard = guard + 1
  end
end
local function scanPosition()
  if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then return false end
  local ok, mapId = pcall(C_Map.GetBestMapForUnit, "player")
  if not ok or not mapId then return false end
  local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapId, "player")
  local x, y = xyOf(okPos and pos or nil)
  if not x then return false end -- instances and some cities report no position: keep the last good one
  local cont = continentOf(mapId) or 0
  local cx, cy = 0, 0
  if cont > 0 then
    local okC, cpos = pcall(C_Map.GetPlayerMapPosition, cont, "player")
    cx, cy = xyOf(okC and cpos or nil)
  end
  local info = C_Map.GetMapInfo(mapId)
  local c = character()
  if not c then return false end
  c.pos = table.concat({ time(), mapId, round4(x), round4(y), cont, round4(cx or 0), round4(cy or 0), clean(info and info.name) }, "\t")
  return true
end

-- Hearthstone: the game only names the place (GetBindLocation). When the player binds at an innkeeper they are
-- standing there, so that moment's position becomes the hearth's spot on the map.
local function scanHearth(justBound)
  local name = GetBindLocation and GetBindLocation()
  if not name or name == "" then return false end
  local c = character()
  if not c then return false end
  local mapId, x, y, cont, cx, cy = 0, 0, 0, 0, 0, 0
  if justBound and c.pos then
    local _, m, px, py, pc, pcx, pcy = strsplit("\t", c.pos)
    mapId, x, y, cont, cx, cy = m, px, py, pc, pcx, pcy
  elseif c.hearth then
    local old = { strsplit("\t", c.hearth) }
    if old[1] == clean(name) then mapId, x, y, cont, cx, cy = old[2], old[3], old[4], old[5], old[6], old[7] end
  end
  c.hearth = table.concat({ clean(name), mapId or 0, x or 0, y or 0, cont or 0, cx or 0, cy or 0 }, "\t")
  return true
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(data)
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local c1 = math.floor(n / 262144) % 64
    local c2 = math.floor(n / 4096) % 64
    local c3 = math.floor(n / 64) % 64
    local c4 = n % 64
    out[#out + 1] = B64:sub(c1 + 1, c1 + 1)
      .. B64:sub(c2 + 1, c2 + 1)
      .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
      .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
  end
  return table.concat(out)
end

-- One line per record, tab separated:
--   C guid name level class race faction realm guild bagsAt bankAt equipAt money moneyAt
--   K where(bags|bank) bagId size        (a container)
--   I where bagId slot itemId count quality name
--   E slot itemId quality name
--   M name quantity                       (a currency)
--   P at mapId x y continentId cx cy zoneName       (last position; x/y on the zone map, cx/cy on the continent)
--   T nodeId taxiMapId x y name           (a flight path this character knows)
--   H name mapId x y continentId cx cy     (the Hearthstone's inn; position 0 until the player binds again)
-- Account-wide lines, before the characters:
--   Z continentId zoneId minX maxX minY maxY name    (a zone's rectangle on its continent)
--   N continentId nodeId x y faction atlas name      (a flight master on the world map)
--   A mapId layerW layerH tileW tileH fileIds        (the map's art tiles, comma separated, row by row)
local function buildExport()
  local db = LionholdExportDB
  if not db or not db.chars then return nil end
  local lines = { FORMAT }
  for _, z in ipairs(db.geo and db.geo.zones or {}) do lines[#lines + 1] = "Z\t" .. z end
  for _, n in ipairs(db.geo and db.geo.nodes or {}) do lines[#lines + 1] = "N\t" .. n end
  for _, a in ipairs(db.geo and db.geo.art or {}) do lines[#lines + 1] = "A\t" .. a end
  for guid, c in pairs(db.chars) do
    lines[#lines + 1] = table.concat({ "C", guid, clean(c.name), c.level or 0, c.class or "", c.race or "", c.faction or "",
      clean(c.realm), clean(c.guild), c.bagsAt or 0, c.bankAt or 0, c.equipAt or 0, c.money or -1, c.moneyAt or 0 }, "\t")
    for _, where in ipairs({ "bags", "bank" }) do
      for _, container in ipairs(c[where] or {}) do
        lines[#lines + 1] = table.concat({ "K", where, container.bag, container.size }, "\t")
        for _, item in ipairs(container.items or {}) do
          lines[#lines + 1] = "I\t" .. where .. "\t" .. container.bag .. "\t" .. item
        end
      end
    end
    for _, item in ipairs(c.equipped or {}) do
      lines[#lines + 1] = "E\t" .. item
    end
    for _, currency in ipairs(c.currencies or {}) do
      lines[#lines + 1] = "M\t" .. currency
    end
    if c.pos then lines[#lines + 1] = "P\t" .. c.pos end
    if c.hearth then lines[#lines + 1] = "H\t" .. c.hearth end
    for _, node in pairs(c.taxi or {}) do
      lines[#lines + 1] = "T\t" .. node
    end
  end
  db.export = FORMAT .. ":" .. base64(table.concat(lines, "\n"))
  db.exportAt = time()
  return db.export
end

local function scanAll()
  scanBags()
  scanEquipment()
  scanMoney()
  scanCurrencies()
end

-- A small window with the export string selected, ready to copy (Ctrl/Cmd+C).
local exportFrame
local function showExport()
  scanAll()
  local text = buildExport() or ""
  if not exportFrame then
    exportFrame = CreateFrame("Frame", "LionholdExportFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    exportFrame:SetSize(520, 220)
    exportFrame:SetPoint("CENTER")
    exportFrame:SetFrameStrata("DIALOG")
    exportFrame:EnableMouse(true)
    exportFrame:SetMovable(true)
    exportFrame:RegisterForDrag("LeftButton")
    exportFrame:SetScript("OnDragStart", exportFrame.StartMoving)
    exportFrame:SetScript("OnDragStop", exportFrame.StopMovingOrSizing)
    if exportFrame.SetBackdrop then
      exportFrame:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
      })
    end
    local title = exportFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Armory Hall: press Ctrl+C (Cmd+C on Mac) to copy")
    local scroll = CreateFrame("ScrollFrame", "LionholdExportScroll", exportFrame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -42)
    scroll:SetPoint("BOTTOMRIGHT", -40, 46)
    local box = CreateFrame("EditBox", nil, scroll)
    box:SetMultiLine(true)
    box:SetFontObject(ChatFontNormal)
    box:SetWidth(440)
    box:SetAutoFocus(true)
    box:SetScript("OnEscapePressed", function() exportFrame:Hide() end)
    scroll:SetScrollChild(box)
    exportFrame.box = box
    local close = CreateFrame("Button", nil, exportFrame, "UIPanelButtonTemplate")
    close:SetSize(100, 24)
    close:SetPoint("BOTTOM", 0, 16)
    close:SetText(CLOSE or "Close")
    close:SetScript("OnClick", function() exportFrame:Hide() end)
  end
  exportFrame.box:SetText(text)
  exportFrame:Show()
  exportFrame.box:SetFocus()
  exportFrame.box:HighlightText()
end

local function after(seconds, fn)
  if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) else fn() end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("BAG_UPDATE_DELAYED")
frame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
frame:RegisterEvent("BANKFRAME_OPENED")
frame:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
frame:RegisterEvent("PLAYER_GUILD_UPDATE")
frame:RegisterEvent("PLAYER_MONEY")
pcall(frame.RegisterEvent, frame, "CURRENCY_DISPLAY_UPDATE")
frame:RegisterEvent("PLAYER_LOGOUT")
pcall(frame.RegisterEvent, frame, "PLAYER_LEAVING_WORLD")
pcall(frame.RegisterEvent, frame, "ZONE_CHANGED_NEW_AREA")
pcall(frame.RegisterEvent, frame, "TAXIMAP_OPENED")
pcall(frame.RegisterEvent, frame, "HEARTHSTONE_BOUND")
local bankOpen = false
frame:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_ENTERING_WORLD" then
    -- Inventory and guild info arrive a moment after entering the world.
    after(3, scanAll)
    after(15, scanAll)
    after(5, function() pcall(scanGeometry) end)
    after(5, function() pcall(scanPosition) end)
    after(6, function() pcall(scanHearth) end)
  elseif event == "BAG_UPDATE_DELAYED" then
    scanBags()
    if bankOpen then scanBank() end
  elseif event == "PLAYER_EQUIPMENT_CHANGED" then
    scanEquipment()
  elseif event == "PLAYER_GUILD_UPDATE" then
    character()
  elseif event == "PLAYER_MONEY" then
    scanMoney()
  elseif event == "CURRENCY_DISPLAY_UPDATE" then
    scanCurrencies()
  elseif event == "BANKFRAME_OPENED" then
    bankOpen = true
    after(0.5, scanBank)
  elseif event == "PLAYERBANKSLOTS_CHANGED" then
    if bankOpen then scanBank() end
  elseif event == "HEARTHSTONE_BOUND" then
    pcall(scanPosition)
    pcall(scanHearth, true)
  elseif event == "TAXIMAP_OPENED" then
    after(0.2, function() pcall(scanTaxi) end)
  elseif event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_LEAVING_WORLD" then
    pcall(scanPosition)
  elseif event == "PLAYER_LOGOUT" then
    pcall(scanPosition)
    -- Don't scan bags here: the game has already emptied the inventory. Just package what was read during play;
    -- SavedVariables are written right after this event.
    buildExport()
  end
end)
-- BANKFRAME_CLOSED is registered separately so a missing event on some clients can't break the rest.
pcall(frame.RegisterEvent, frame, "BANKFRAME_CLOSED")
frame:HookScript("OnEvent", function(_, event)
  if event == "BANKFRAME_CLOSED" then bankOpen = false end
end)

SLASH_LIONHOLD1 = "/lionhold"
SLASH_LIONHOLD2 = "/armoryhall"
SlashCmdList.LIONHOLD = function(msg)
  msg = (msg or ""):lower():match("^%s*(.-)%s*$")
  if msg == "export" then
    showExport()
  elseif msg == "raid" or msg:match("^raid%s") then
    if ArmoryHallRaid_Command then ArmoryHallRaid_Command(msg:match("^raid%s*(.-)$") or "") end
  elseif msg == "goals" or msg == "goal" then
    if ArmoryHallGoals_Toggle then ArmoryHallGoals_Toggle() end
  elseif msg == "map" then
    scanGeometry(true)
    scanPosition()
    local db = LionholdExportDB or {}
    local c = character()
    local known = 0
    for _ in pairs(c and c.taxi or {}) do known = known + 1 end
    print("|cffd4a84aArmory Hall map|r: " .. #((db.geo and db.geo.zones) or {}) .. " zones, " ..
      #((db.geo and db.geo.nodes) or {}) .. " flight masters, " .. known .. " known on this character" ..
      ((c and c.pos) and (", position saved in " .. (c.pos:match("([^\t]*)$") or "?")) or ", no position yet") ..
      ". Open a flight master to record your flight paths.")
  elseif msg == "debug" then
    local api = (C_Container and C_Container.GetContainerItemInfo) and "C_Container" or (GetContainerItemInfo and "global" or "none")
    local sizes = {}
    for bag = 0, NUM_BAGS do sizes[#sizes + 1] = tostring(GetNumSlots(bag) or "nil") end
    local c = character()
    print("|cffd4a84aArmory Hall debug|r: API " .. api .. ", bag sizes " .. table.concat(sizes, "/") ..
      ", saved bags " .. ((c and c.bagsAt) and date("%H:%M:%S", c.bagsAt) or "never") ..
      ", bank " .. ((c and c.bankAt) and date("%H:%M:%S", c.bankAt) or "never") ..
      ", gear " .. ((c and c.equipAt) and date("%H:%M:%S", c.equipAt) or "never") ..
      ", guild " .. ((c and c.guild ~= "" and c.guild) or "none") ..
      ", currency API " .. (hasCurrencyApi() and ("yes, " .. #((c and c.currencies) or {}) .. " saved") or "not in this client"))
  else
    local c = character()
    local db = LionholdExportDB
    local count = 0
    for _ in pairs(db and db.chars or {}) do count = count + 1 end
    print("|cffd4a84aArmory Hall|r: " .. count .. " character(s) saved.")
    if c and not c.bankAt then
      print("Visit a banker once on this character so its bank is included.")
    end
    print("Type |cffffffff/armoryhall goals|r to see the gear goals you track on armoryhall.app.")
    print("Type |cffffffff/armoryhall raid|r for raid lineups from the armoryhall.app raid builder.")
    print("Type |cffffffff/armoryhall export|r to copy your data, or upload the SavedVariables file at armoryhall.app/me/bags after logging out.")
  end
end
