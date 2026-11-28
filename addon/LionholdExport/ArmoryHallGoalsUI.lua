-- Armory Hall gear goals: the guides you track on armoryhall.app, shown in game. The uploader writes them into
-- ArmoryHallGoals.lua; the game reads that file at login and on /reload. Progress is checked live from what you're
-- wearing and carrying, so a piece ticks off the moment you equip or loot it.

local GOLD = "|cffd4a84a"
local QUALITY = {
  POOR = "9d9d9d", COMMON = "ffffff", UNCOMMON = "1eff00", RARE = "0070dd", EPIC = "a335ee", LEGENDARY = "ff8000",
}
local ROW_HEIGHT = 40
local WIDTH = 360

-- This character's goals: matched by GUID when the site knows it, otherwise by first name (if only one matches).
local function myGoals()
  local data = ArmoryHallGoals
  if type(data) ~= "table" or type(data.characters) ~= "table" then return nil end
  local guid = UnitGUID("player")
  local name = (UnitName("player") or ""):lower()
  local byName, nameMatches = nil, 0
  for _, c in ipairs(data.characters) do
    if c.guid and c.guid == guid then return c end
    if c.name == name then
      byName = c
      nameMatches = nameMatches + 1
    end
  end
  if nameMatches == 1 then return byName end
  return nil
end

local function status(id)
  if IsEquippedItem and IsEquippedItem(id) then return "equipped" end
  if (GetItemCount(id, true) or 0) > 0 then return "bags" end
  return "missing"
end

local function progress(guide)
  local have = 0
  for _, item in ipairs(guide.items or {}) do
    if status(item.id) ~= "missing" then have = have + 1 end
  end
  return have, #(guide.items or {})
end

-- itemID -> "Guide title" (or several, joined), for item tooltips anywhere in the game.
local goalIndex = {}
local function buildIndex()
  goalIndex = {}
  local c = myGoals()
  for _, guide in ipairs(c and c.guides or {}) do
    for _, item in ipairs(guide.items or {}) do
      goalIndex[item.id] = goalIndex[item.id] and (goalIndex[item.id] .. ", " .. guide.title) or guide.title
    end
  end
end

local function onTooltipItem(tooltip)
  if not tooltip or not tooltip.GetItem then return end
  local _, link = tooltip:GetItem()
  local id = link and tonumber(link:match("item:(%d+)"))
  local titles = id and goalIndex[id]
  if titles then
    tooltip:AddLine(GOLD .. "Armory Hall goal:|r " .. titles, 1, 1, 1, true)
    tooltip:Show()
  end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, onTooltipItem)
else
  for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
    if tooltip then pcall(tooltip.HookScript, tooltip, "OnTooltipSetItem", onTooltipItem) end
  end
end

-- ---------- the window ----------

local window, content, rows, headers = nil, nil, {}, {}

local function makeWindow()
  window = CreateFrame("Frame", "ArmoryHallGoalsFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  window:SetSize(WIDTH + 40, 460)
  window:SetPoint("CENTER", 260, 0)
  window:SetFrameStrata("MEDIUM")
  window:SetClampedToScreen(true)
  window:EnableMouse(true)
  window:SetMovable(true)
  window:RegisterForDrag("LeftButton")
  window:SetScript("OnDragStart", window.StartMoving)
  window:SetScript("OnDragStop", window.StopMovingOrSizing)
  if window.SetBackdrop then
    window:SetBackdrop({
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
      edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
      tile = true, tileSize = 32, edgeSize = 32,
      insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
  end
  tinsert(UISpecialFrames, "ArmoryHallGoalsFrame") -- Escape closes it

  local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 22, -20)
  title:SetText("Armory Hall: gear goals")

  local close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -6, -6)

  local scroll = CreateFrame("ScrollFrame", "ArmoryHallGoalsScroll", window, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 18, -46)
  scroll:SetPoint("BOTTOMRIGHT", -36, 18)
  content = CreateFrame("Frame", nil, scroll)
  content:SetSize(WIDTH, 10)
  scroll:SetScrollChild(content)

  window.empty = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  window.empty:SetPoint("TOPLEFT", 4, -4)
  window.empty:SetWidth(WIDTH - 8)
  window.empty:SetJustifyH("LEFT")
end

local function header(i)
  local h = headers[i]
  if h then return h end
  h = CreateFrame("Frame", nil, content)
  h:SetSize(WIDTH, 44)
  h.title = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  h.title:SetPoint("TOPLEFT", 4, -4)
  h.title:SetWidth(WIDTH - 90)
  h.title:SetJustifyH("LEFT")
  h.count = h:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  h.count:SetPoint("TOPRIGHT", -4, -6)
  h.bar = CreateFrame("StatusBar", nil, h)
  h.bar:SetPoint("TOPLEFT", 4, -24)
  h.bar:SetSize(WIDTH - 8, 10)
  h.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  h.bar:SetStatusBarColor(0.83, 0.66, 0.29)
  local bg = h.bar:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.6)
  headers[i] = h
  return h
end

local function row(i)
  local r = rows[i]
  if r then return r end
  r = CreateFrame("Button", nil, content)
  r:SetSize(WIDTH, ROW_HEIGHT)
  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(32, 32)
  r.icon:SetPoint("LEFT", 4, 0)
  r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 8, -1)
  r.name:SetWidth(WIDTH - 52)
  r.name:SetJustifyH("LEFT")
  r.info = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.info:SetPoint("TOPLEFT", r.name, "BOTTOMLEFT", 0, -3)
  r.info:SetWidth(WIDTH - 52)
  r.info:SetJustifyH("LEFT")
  r.info:SetWordWrap(false)
  local hl = r:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.06)
  r:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetHyperlink("item:" .. self.item.id)
    if self.item.where and self.item.where ~= "" then
      GameTooltip:AddLine(" ")
      GameTooltip:AddLine(GOLD .. "Where to get it|r", 1, 1, 1)
      GameTooltip:AddLine(self.item.where, 1, 1, 1, true)
    end
    GameTooltip:Show()
  end)
  r:SetScript("OnLeave", function() GameTooltip:Hide() end)
  rows[i] = r
  return r
end

local ORDER = { missing = 1, bags = 2, equipped = 3 }

local function refresh()
  if not window or not window:IsShown() then return end
  for _, h in ipairs(headers) do h:Hide() end
  for _, r in ipairs(rows) do r:Hide() end
  local c = myGoals()
  if not c or not c.guides or #c.guides == 0 then
    window.empty:SetText("No gear goals for " .. (UnitName("player") or "this character") .. ".\n\n" ..
      "Open a gear guide on armoryhall.app, press \"Track on my character\", then type /reload here.\n\n" ..
      "The Armory Hall Uploader has to be running to bring goals into the game.")
    window.empty:Show()
    content:SetHeight(120)
    return
  end
  window.empty:Hide()

  local y, hi, ri = 0, 0, 0
  local level = UnitLevel("player") or 0
  for _, guide in ipairs(c.guides) do
    hi = hi + 1
    local h = header(hi)
    local have, total = progress(guide)
    h.title:SetText(guide.title)
    h.count:SetText(have .. " of " .. total)
    h.bar:SetMinMaxValues(0, math.max(total, 1))
    h.bar:SetValue(have)
    h:SetPoint("TOPLEFT", 0, -y)
    h:Show()
    y = y + 44

    local items = {}
    for i, item in ipairs(guide.items or {}) do items[#items + 1] = { item = item, status = status(item.id), n = i } end
    table.sort(items, function(a, b)
      if a.status ~= b.status then return ORDER[a.status] < ORDER[b.status] end
      return a.n < b.n
    end)
    for _, entry in ipairs(items) do
      ri = ri + 1
      local r = row(ri)
      local item = entry.item
      r.item = item
      r.icon:SetTexture((GetItemIcon and GetItemIcon(item.id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
      r.icon:SetDesaturated(entry.status == "missing")
      r.icon:SetAlpha(entry.status == "missing" and 0.7 or 1)
      r.name:SetText("|cff" .. (QUALITY[item.quality] or "ffffff") .. item.name .. "|r")
      local info
      if entry.status == "equipped" then
        info = "|cff1eff00Equipped|r"
      elseif entry.status == "bags" then
        info = GOLD .. "In your bags|r"
      else
        local lvl = ""
        if (item.level or 0) > 0 then
          lvl = ((item.level > level) and "|cffff6a5a" or "|cffbbbbbb") .. "Level " .. item.level .. "|r  "
        end
        info = lvl .. "|cffbbbbbb" .. (item.where or "") .. "|r"
      end
      r.info:SetText(info)
      r:SetPoint("TOPLEFT", 0, -y)
      r:Show()
      y = y + ROW_HEIGHT
    end
    y = y + 10
  end
  content:SetHeight(math.max(y, 10))
end

function ArmoryHallGoals_Toggle()
  if not window then makeWindow() end
  if window:IsShown() then
    window:Hide()
  else
    window:Show()
    refresh()
  end
end

-- ---------- noticing new pieces ----------

local owned, ready = {}, false

local function snapshot()
  local c = myGoals()
  local now = {}
  for _, guide in ipairs(c and c.guides or {}) do
    for _, item in ipairs(guide.items or {}) do
      if status(item.id) ~= "missing" then now[item.id] = true end
    end
  end
  return now, c
end

local function checkNew()
  -- Bags read as empty for a moment after login and while zoning; don't announce anything until they've loaded.
  local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  if not ready or (GetNumSlots and (GetNumSlots(0) or 0) == 0) then return end
  local now, c = snapshot()
  for _, guide in ipairs(c and c.guides or {}) do
    for _, item in ipairs(guide.items or {}) do
      if now[item.id] and not owned[item.id] then
        local have, total = progress(guide)
        local text = "Armory Hall: got " .. item.name .. " (" .. have .. " of " .. total .. " for " .. guide.title .. ")"
        print(GOLD .. "Armory Hall|r: got |cff" .. (QUALITY[item.quality] or "ffffff") .. item.name .. "|r (" ..
          have .. " of " .. total .. " for " .. guide.title .. ")")
        if UIErrorsFrame then UIErrorsFrame:AddMessage(text, 0.83, 0.66, 0.29) end
      end
    end
  end
  owned = now
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("BAG_UPDATE_DELAYED")
events:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
events:RegisterEvent("PLAYER_LEVEL_UP")
local loggedIn = false
events:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_ENTERING_WORLD" then
    buildIndex()
    if loggedIn then return end
    loggedIn = true
    local function start()
      owned = snapshot()
      ready = true
      local c = myGoals()
      if c and c.guides and #c.guides > 0 then
        local parts = {}
        for _, guide in ipairs(c.guides) do
          local have, total = progress(guide)
          parts[#parts + 1] = guide.title .. " " .. have .. "/" .. total
        end
        print(GOLD .. "Armory Hall|r gear goals: " .. table.concat(parts, ", ") .. ". Type |cffffffff/armoryhall goals|r to see them.")
      end
    end
    if C_Timer and C_Timer.After then C_Timer.After(6, start) else start() end
  else
    checkNew()
    refresh()
  end
end)
