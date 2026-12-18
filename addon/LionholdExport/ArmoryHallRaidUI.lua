-- Armory Hall raid plans: a lineup built in the armoryhall.app raid builder, brought into the game so the leader can
-- invite everyone and sort the groups. Plans arrive two ways:
--   * pasted: "Copy for addon" on the site gives an "AHR1:" string; /armoryhall raid opens a box to paste it into.
--   * synced: the Armory Hall Uploader writes saved lineups into ArmoryHallRaidPlans.lua, read at login and /reload.
-- Invites, whispers and group moves only ever happen from a button click, and never in combat. The panel shows one main
-- button at a time: "Invite 12 people" while people are missing, then "Sort groups", then "All set: everyone is in place".

local GOLD = "|cffd4a84a"
local FORMAT = "AHR1"
local WIDTH = 300
local ROW_HEIGHT = 16
local VISIBLE_ROWS = 14
local ROLE_TEXT = { tank = "|cff6fa8dcT|r", heal = "|cff6fd66fH|r", dps = "|cffd96f6fD|r" }
local ROLE_CODE = { t = "tank", h = "heal", d = "dps" }
local ROLE_WORD = { tank = "tank", heal = "healer", dps = "DPS" }

local window -- the panel, made on first use
local function say(text)
  print(GOLD .. "Armory Hall raid|r: " .. text)
  if window and window.status then window.status:SetText(text:sub(1, 1):upper() .. text:sub(2)) end
end

-- ---------- reading a plan string ----------

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_INDEX = {}
for i = 1, #B64 do B64_INDEX[B64:byte(i)] = i - 1 end

local function unbase64(data)
  data = data:gsub("[^%w%+/=]", "")
  local out = {}
  for i = 1, #data, 4 do
    local a, b, c, d = data:byte(i, i + 3)
    local n1, n2 = B64_INDEX[a or 0], B64_INDEX[b or 0]
    if not n1 or not n2 then return nil end
    local n3, n4 = B64_INDEX[c or 0], B64_INDEX[d or 0]
    local n = n1 * 262144 + n2 * 4096 + (n3 or 0) * 64 + (n4 or 0)
    out[#out + 1] = string.char(math.floor(n / 65536) % 256)
    if n3 then out[#out + 1] = string.char(math.floor(n / 256) % 256) end
    if n4 then out[#out + 1] = string.char(n % 256) end
  end
  return table.concat(out)
end

local function split(text, sep)
  local out, start = {}, 1
  while true do
    local i = text:find(sep, start, true)
    if not i then
      out[#out + 1] = text:sub(start)
      return out
    end
    out[#out + 1] = text:sub(start, i - 1)
    start = i + #sep
  end
end

local SIZES = { [5] = true, [10] = true, [20] = true, [40] = true }

-- "AHR1:..." -> { name, size, guild, savedAt, players = { { group, slot, name, realm, role, class, note } } }, or nil.
local function decodePlan(raw)
  if type(raw) ~= "string" or #raw > 8000 then return nil end
  local body = raw:match("^%s*AHR1:([%w%+/=%s]+)%s*$")
  if not body then return nil end
  local text = unbase64(body)
  if not text then return nil end
  local lines = split(text, "\n")
  if lines[1] ~= FORMAT then return nil end
  local plan, taken = nil, {}
  local players, subs = {}, {}
  for i = 2, #lines do
    local f = split(lines[i], "\t")
    if f[1] == "R" and not plan then
      local size = tonumber(f[3])
      if not size or not SIZES[size] then return nil end
      plan = { name = f[2] or "", size = size, guild = f[4] or "", savedAt = tonumber(f[5]) or 0 }
    elseif f[1] == "P" then
      local group, slot, role = tonumber(f[2]), tonumber(f[3]), ROLE_CODE[f[6] or ""]
      local key = (group or 0) .. "." .. (slot or 0)
      if group and slot and group >= 1 and group <= 8 and slot >= 1 and slot <= 5 and role and (f[4] or "") ~= "" and not taken[key] then
        taken[key] = true
        players[#players + 1] = { group = group, slot = slot, name = f[4], realm = f[5] or "", role = role, class = f[7] or "", note = f[8] or "" }
      end
    elseif f[1] == "S" and #subs < 40 then
      local role = ROLE_CODE[f[5] or ""]
      if role and (f[3] or "") ~= "" then
        subs[#subs + 1] = { order = #subs + 1, name = f[3], realm = f[4] or "", role = role, class = f[6] or "", note = f[7] or "" }
      end
    end
  end
  if not plan then return nil end
  plan.players = {}
  for _, p in ipairs(players) do
    if p.group <= plan.size / 5 then plan.players[#plan.players + 1] = p end
  end
  plan.subs = subs
  return plan
end
ArmoryHallRaid_Decode = decodePlan -- for testing

-- ---------- the plans we know about ----------

-- Plans from the uploader's file, then the last pasted plan (kept in this addon's saved data across sessions).
local function allPlans()
  local list = {}
  local synced = type(ArmoryHallRaidPlans) == "table" and ArmoryHallRaidPlans.plans
  if type(synced) == "table" then
    for _, p in ipairs(synced) do
      if type(p) == "table" and type(p.players) == "table" and SIZES[tonumber(p.size) or 0] then
        p.source = "site"
        if type(p.subs) ~= "table" then p.subs = {} end
        list[#list + 1] = p
      end
    end
  end
  local pasted = LionholdExportDB and LionholdExportDB.raidPaste and decodePlan(LionholdExportDB.raidPaste)
  if pasted then
    pasted.source = "pasted"
    list[#list + 1] = pasted
  end
  return list
end

local plans, current = {}, 1

local function plan()
  return plans[current]
end

-- ---------- who is where ----------

-- string.lower only handles A-Z, so fold the Latin-1 capitals (AE, O-slash, U-umlaut, ...) by hand: a plan typed as
-- "ælfrida" must match "Ælfrida" in the roster. UTF-8 capitals are C3 80-9E (except C3 97, the multiplication sign).
local function fold(text)
  return (text:lower():gsub("\195([\128-\158])", function(c)
    if c ~= "\151" then return "\195" .. string.char(c:byte() + 32) end
  end))
end

local function key(name)
  if not name then return nil end
  local short = Ambiguate and Ambiguate(name, "none") or name
  return fold(short:match("^[^-]+") or short)
end

local function planKey(p)
  return fold(p.name)
end

-- The full name to invite or whisper: "Name", or "Name-Realm" for another realm.
local function target(p)
  if p.realm and p.realm ~= "" then
    local mine = (GetNormalizedRealmName and GetNormalizedRealmName()) or ""
    if p.realm:gsub("%s", "") ~= mine then return p.name .. "-" .. p.realm:gsub("%s", "") end
  end
  return p.name
end

local guild = {} -- lower name -> online (true/false)
local guildLoaded = false

local function readGuild()
  guild = {}
  if not (IsInGuild and IsInGuild()) or not GetNumGuildMembers then return end
  local n = GetNumGuildMembers() or 0
  for i = 1, n do
    local name, _, _, _, _, _, _, _, online = GetGuildRosterInfo(i)
    if name then guild[key(name)] = online and true or false end
  end
  guildLoaded = n > 0
end

local function askGuild()
  if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() elseif GuildRoster then GuildRoster() end
end

-- lower name -> { index, group, online } for everyone in the group (raid index for SetRaidSubgroup).
local function readGroup()
  local out = {}
  if IsInRaid and IsInRaid() then
    for i = 1, GetNumGroupMembers() or 0 do
      local name, _, subgroup, _, _, _, _, online = GetRaidRosterInfo(i)
      if name then out[key(name)] = { index = i, group = subgroup, online = online } end
    end
  else
    local me = UnitName("player")
    if me then out[key(me)] = { index = 0, group = 1, online = true } end
    for i = 1, 4 do
      local name = UnitName("party" .. i)
      if name then out[key(name)] = { index = 0, group = 1, online = UnitIsConnected("party" .. i) } end
    end
  end
  return out
end

-- One player's state: "placed", "wrong", "party", "online", "offline", "noguild".
local function stateOf(p, group)
  local g = group[planKey(p)]
  if g then
    if IsInRaid and IsInRaid() then return g.group == p.group and "placed" or "wrong", g end
    return "party", g
  end
  local online = guild[planKey(p)]
  if online == true then return "online" end
  if online == false then return "offline" end
  return guildLoaded and "noguild" or "online"
end

local function canLead()
  if not IsInGroup or not IsInGroup() then return true end
  if UnitIsGroupLeader("player") then return true end
  return IsInRaid() and UnitIsGroupAssistant and UnitIsGroupAssistant("player") or false
end

local function blockedByCombat()
  if InCombatLockdown and InCombatLockdown() then
    say("not in combat. Try again when combat ends.")
    return true
  end
  return false
end

-- ---------- actions ----------

local function invite(name)
  local fn = (C_PartyInfo and C_PartyInfo.InviteUnit) or InviteUnit
  if fn then fn(name) end
end
local function convert()
  local fn = (C_PartyInfo and C_PartyInfo.ConvertToRaid) or ConvertToRaid
  if fn then fn() end
end
local wantRaid = false -- set by Invite when a party has to become a raid first
local invited = {}     -- lower name -> GetTime() of our last invite, so the count only shows people not yet asked
local INVITE_WAIT = 60
local refresh -- forward

local function now() return GetTime and GetTime() or 0 end
local function recentlyInvited(k) return invited[k] and now() - invited[k] < INVITE_WAIT end

-- Planned people we could invite now: not in the group, not known to be offline, not asked in the last minute.
local function invitable(pl, group)
  local me = key(UnitName("player"))
  local out, waiting = {}, 0
  for _, p in ipairs(pl.players) do
    local k = planKey(p)
    if k ~= me and not group[k] and guild[k] ~= false then
      if recentlyInvited(k) then waiting = waiting + 1 else out[#out + 1] = p end
    end
  end
  return out, waiting
end

local function misplaced(pl, group)
  if not (IsInRaid and IsInRaid()) then return 0 end
  local n = 0
  for _, p in ipairs(pl.players) do
    local g = group[planKey(p)]
    if g and g.group ~= p.group then n = n + 1 end
  end
  return n
end

local function inviteMissing()
  local pl = plan()
  if not pl or blockedByCombat() then return end
  if not canLead() then
    say("only the group leader (or a raid assistant) can invite.")
    return
  end
  readGuild()
  local group = readGroup()
  local inGroup = IsInGroup and IsInGroup()
  if pl.size > 5 and inGroup and not IsInRaid() then
    if UnitIsGroupLeader("player") then convert() else return say("ask the party leader to make it a raid.") end
  end
  -- Alone, a party holds 4 more. Invite those; the rest go out once it becomes a raid.
  local room = math.huge
  if pl.size > 5 and not inGroup then room = 4 end
  -- A 5-man plan only has to fit in a party; inside a raid there is no 5 person limit.
  if pl.size <= 5 and not (IsInRaid and IsInRaid()) then room = 5 - math.max(GetNumGroupMembers() or 0, 1) end
  local list = invitable(pl, group)
  local sent = {}
  for _, p in ipairs(list) do
    if #sent >= room then break end
    invite(target(p))
    invited[planKey(p)] = now()
    sent[#sent + 1] = p.name
  end
  local left = #list - #sent
  if left > 0 and pl.size > 5 then wantRaid = true end
  if #sent == 0 then
    say("nobody left to invite.")
  elseif left > 0 then
    say("invited " .. #sent .. ". When someone accepts it becomes a raid; then invite the other " .. left .. ".")
  else
    say("invited " .. #sent .. ": " .. table.concat(sent, ", ") .. ".")
  end
  refresh()
end

local function inviteNextSub()
  local pl = plan()
  if not pl or blockedByCombat() then return end
  if not canLead() then return say("only the group leader (or a raid assistant) can invite.") end
  readGuild()
  local group = readGroup()
  -- A full party can't take a 6th person: make it a raid first, as Invite does.
  if pl.size > 5 and IsInGroup and IsInGroup() and not IsInRaid() and UnitIsGroupLeader("player") and (GetNumGroupMembers() or 0) >= 5 then convert() end
  for _, s in ipairs(pl.subs or {}) do
    local k = planKey(s)
    if not group[k] and guild[k] ~= false and not recentlyInvited(k) then
      invite(target(s))
      invited[k] = now()
      say("invited sub " .. s.order .. ", " .. s.name .. " (" .. ROLE_WORD[s.role] .. ").")
      return refresh()
    end
  end
  say("no sub left who is online and not already asked.")
end

-- Sorting moves one person at a time and waits for the roster to show it before the next move. `pending` is the last
-- move sent; nothing else is sent until the roster shows it or 1.5 seconds pass, so a swap is never sent twice.
local sorting, sortSteps, pending = false, 0, nil

local function stopSort(text)
  sorting = false
  if text then say(text) end
  if refresh then refresh() end
end

local function sortStep()
  if not sorting then return end
  if InCombatLockdown and InCombatLockdown() then return stopSort("sorting paused for combat. Press Sort groups again after.") end
  if not (IsInRaid and IsInRaid()) then return stopSort("sorting needs a raid.") end
  local pl = plan()
  if not pl then return stopSort() end

  local members, count = {}, { 0, 0, 0, 0, 0, 0, 0, 0 }
  for i = 1, GetNumGroupMembers() or 0 do
    local name, _, subgroup = GetRaidRosterInfo(i)
    if name then
      members[#members + 1] = { index = i, key = key(name), group = subgroup }
      count[subgroup] = count[subgroup] + 1
    end
  end
  if pending then
    local done = false
    for _, m in ipairs(members) do
      if m.key == pending.key and m.group == pending.goal then done = true end
    end
    if not done and now() - pending.at < 1.5 then return end
    pending = nil
  end
  sortSteps = sortSteps + 1
  if sortSteps > 80 then return stopSort("stopped after 80 moves. Press Sort groups to try again.") end

  local want = {}
  for _, p in ipairs(pl.players) do want[planKey(p)] = p.group end
  local function placed(m) return want[m.key] == m.group end

  for _, m in ipairs(members) do
    local goal = want[m.key]
    if goal and goal ~= m.group then
      if count[goal] < 5 then
        SetRaidSubgroup(m.index, goal)
        pending = { key = m.key, goal = goal, at = now() }
        return
      end
      -- The group is full: swap with someone who doesn't belong there, best of all someone who belongs where m is.
      local partner
      for _, o in ipairs(members) do
        if o.group == goal and not placed(o) then
          if want[o.key] == m.group then partner = o break end
          if not partner or (want[partner.key] and not want[o.key]) then partner = o end
        end
      end
      if partner then
        SwapRaidSubgroup(m.index, partner.index)
        pending = { key = m.key, goal = goal, at = now() }
        return
      end
    end
  end
  stopSort("groups sorted.")
end

local function sortGroups()
  if not plan() or blockedByCombat() then return end
  if not (IsInRaid and IsInRaid()) then return say("groups can only be sorted in a raid. Invite everyone first.") end
  if not (UnitIsGroupLeader("player") or (UnitIsGroupAssistant and UnitIsGroupAssistant("player"))) then
    return say("sorting groups needs raid leader or assist.")
  end
  sorting, sortSteps, pending = true, 0, nil
  say("sorting groups...")
  sortStep()
end

local function whisperMissing()
  local pl = plan()
  if not pl or blockedByCombat() then return end
  readGuild()
  local group = readGroup()
  local sent = {}
  for _, p in ipairs(pl.players) do
    local k = planKey(p)
    if not group[k] and guild[k] == true then
      local text = "Raid forming" .. (pl.name ~= "" and (": " .. pl.name) or "") .. ". You're down for group " .. p.group ..
        " as " .. ROLE_WORD[p.role] .. ". Watch for my invite."
      SendChatMessage(text, "WHISPER", nil, target(p))
      sent[#sent + 1] = p.name
    end
  end
  say(#sent > 0 and ("whispered " .. table.concat(sent, ", ") .. ".") or "nobody online is missing.")
end

-- Planned people who are not in the group at all (offline, not in the guild, not asked yet).
local function absentCount(pl, group)
  local n = 0
  for _, p in ipairs(pl.players) do
    if not group[planKey(p)] then n = n + 1 end
  end
  return n
end

-- The finished state's button: asks the guild roster again and says in the status line where things stand.
local function recheck()
  local pl = plan()
  if not pl then return end
  askGuild()
  readGuild()
  local absent = absentCount(pl, readGroup())
  if absent == 0 then
    say("all set. Everyone in the plan is in their group. Nothing to invite or move.")
  else
    say("everyone available is in place. " .. absent .. (absent == 1 and " person in the plan is" or " people in the plan are") .. " not here.")
  end
end

-- The one thing to do next: label, whether it can be pressed, and what it does.
local function nextStep(pl, group)
  if sorting then return "Sorting groups...", false end
  local list, waiting = invitable(pl, group)
  if #list > 0 then return "Invite " .. #list .. (#list == 1 and " person" or " people"), true, inviteMissing end
  local off = misplaced(pl, group)
  if off > 0 then return "Sort groups (" .. off .. " to move)", true, sortGroups end
  if waiting > 0 then return "Waiting for " .. waiting .. " to accept", false end
  if IsInRaid and IsInRaid() then
    if absentCount(pl, group) == 0 then return "All set: everyone is in place", true, recheck end
    return "Everyone available is in place", true, recheck
  end
  return "Everyone available is here", false
end

-- ---------- the window ----------

local rows, pasteFrame = {}, nil
local offset = 0
local primaryAction

local function button(parent, text, width, template)
  local b = CreateFrame("Button", nil, parent, template or "UIPanelButtonTemplate")
  b:SetSize(width, 22)
  b:SetText(text)
  return b
end

local STATE_TEXT = {
  placed = "|cff1eff00In group|r",
  party = "|cff1eff00In party|r",
  wrong = "|cffffd100Wrong group|r",
  online = "|cffffffffOnline|r",
  offline = "|cff888888Offline|r",
  noguild = "|cffff8040Not in guild|r",
  invited = "|cff9fc5ffInvited|r",
}

local function classColor(token)
  local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[token]
  if c then return string.format("|cff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255) end
  return "|cffffffff"
end

local LIST_TOP = 62

local function makeRow(i)
  local r = CreateFrame("Frame", nil, window)
  r:SetSize(WIDTH - 32, ROW_HEIGHT)
  r:SetPoint("TOPLEFT", 16, -LIST_TOP - (i - 1) * ROW_HEIGHT)
  r.group = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.group:SetPoint("LEFT", 0, 0)
  r.group:SetWidth(34)
  r.group:SetJustifyH("LEFT")
  r.role = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.role:SetPoint("LEFT", 34, 0)
  r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.name:SetPoint("LEFT", 48, 0)
  r.name:SetWidth(120)
  r.name:SetJustifyH("LEFT")
  r.name:SetWordWrap(false)
  r.state = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.state:SetPoint("RIGHT", 0, 0)
  r.state:SetJustifyH("RIGHT")
  r:EnableMouse(true)
  r:SetScript("OnEnter", function(self)
    if not self.player then return end
    local p = self.player
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(p.name, 1, 1, 1)
    GameTooltip:AddLine((p.order and ("Sub " .. p.order) or ("Group " .. p.group)) .. ", " .. ROLE_WORD[p.role], 0.8, 0.8, 0.8)
    if p.note ~= "" then GameTooltip:AddLine(p.note, 0.83, 0.66, 0.29, true) end
    GameTooltip:Show()
  end)
  r:SetScript("OnLeave", function() GameTooltip:Hide() end)
  rows[i] = r
  return r
end

refresh = function()
  if not window or not window:IsShown() then return end
  local pl = plan()
  for i = 1, VISIBLE_ROWS do (rows[i] or makeRow(i)):Hide() end
  window.prev:SetShown(#plans > 1)
  window.next:SetShown(#plans > 1)
  window.whisper:SetEnabled(pl ~= nil)
  window.sub:SetEnabled(pl ~= nil and #(pl.subs or {}) > 0)
  if not pl then
    window.title:SetText("Raid plan")
    window.info:SetText("No raid plan yet.")
    window.summary:SetText("On armoryhall.app open your guild's Raid tab, press Copy for addon, then Paste plan here.")
    window.primary:SetText("Paste plan")
    window.primary:SetEnabled(true)
    primaryAction = function() ArmoryHallRaid_Command("paste") end
    window.more:SetText("")
    return
  end
  window.title:SetText(pl.name ~= "" and pl.name or "Raid plan")
  window.info:SetText(pl.size .. "-person raid, " .. (pl.source == "site" and "saved on the site" or "pasted") ..
    (#plans > 1 and ("  (" .. current .. " of " .. #plans .. ")") or ""))

  local group = readGroup()
  local list, here, missing, offline = {}, 0, 0, 0
  for _, p in ipairs(pl.players) do
    local st = stateOf(p, group)
    if (st == "online" or st == "noguild") and recentlyInvited(planKey(p)) then st = "invited" end
    list[#list + 1] = { p = p, st = st }
    if st == "placed" or st == "wrong" or st == "party" then here = here + 1
    elseif st == "offline" then offline = offline + 1
    else missing = missing + 1 end
  end
  table.sort(list, function(a, b)
    if a.p.group ~= b.p.group then return a.p.group < b.p.group end
    return a.p.slot < b.p.slot
  end)
  for _, s in ipairs(pl.subs or {}) do
    local st = stateOf({ name = s.name, group = 0 }, group)
    if st == "wrong" or st == "placed" then st = "party" end
    if (st == "online" or st == "noguild") and recentlyInvited(planKey(s)) then st = "invited" end
    list[#list + 1] = { p = s, st = st, sub = true }
  end
  window.summary:SetText(here .. " of " .. #pl.players .. " here" ..
    (missing > 0 and (", " .. missing .. " missing") or "") .. (offline > 0 and (", " .. offline .. " offline") or "") ..
    (#(pl.subs or {}) > 0 and (", " .. #pl.subs .. " subs") or ""))

  offset = math.max(0, math.min(offset, #list - VISIBLE_ROWS))
  for i = 1, VISIBLE_ROWS do
    local entry = list[i + offset]
    local r = rows[i]
    if entry then
      r.player = entry.p
      r.group:SetText(entry.sub and ("|cffbbbbbbSub " .. entry.p.order .. "|r") or ("G" .. entry.p.group))
      r.role:SetText(ROLE_TEXT[entry.p.role] or "")
      r.name:SetText(classColor(entry.p.class) .. entry.p.name .. "|r")
      r.state:SetText(STATE_TEXT[entry.st] or "")
      r:Show()
    end
  end
  window.more:SetText(#list > VISIBLE_ROWS and ("Scroll for more (" .. (offset + 1) .. "-" .. math.min(offset + VISIBLE_ROWS, #list) .. " of " .. #list .. ")") or "")

  local label, enabled, fn = nextStep(pl, group)
  window.primary:SetText(label)
  window.primary:SetEnabled(enabled and not (InCombatLockdown and InCombatLockdown()))
  primaryAction = fn
end

local function showPaste()
  if not pasteFrame then
    pasteFrame = CreateFrame("Frame", "ArmoryHallRaidPasteFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    pasteFrame:SetSize(420, 170)
    pasteFrame:SetPoint("CENTER", 0, 120)
    pasteFrame:SetFrameStrata("DIALOG")
    pasteFrame:EnableMouse(true)
    pasteFrame:SetMovable(true)
    pasteFrame:RegisterForDrag("LeftButton")
    pasteFrame:SetScript("OnDragStart", pasteFrame.StartMoving)
    pasteFrame:SetScript("OnDragStop", pasteFrame.StopMovingOrSizing)
    if pasteFrame.SetBackdrop then
      pasteFrame:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
      })
    end
    tinsert(UISpecialFrames, "ArmoryHallRaidPasteFrame")
    local title = pasteFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Paste the raid plan (Ctrl+V, or Cmd+V on Mac)")
    local scroll = CreateFrame("ScrollFrame", "ArmoryHallRaidPasteScroll", pasteFrame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -40)
    scroll:SetPoint("BOTTOMRIGHT", -40, 46)
    local box = CreateFrame("EditBox", nil, scroll)
    box:SetMultiLine(true)
    box:SetMaxLetters(8000)
    box:SetFontObject(ChatFontNormal)
    box:SetWidth(340)
    box:SetAutoFocus(true)
    box:SetScript("OnEscapePressed", function() pasteFrame:Hide() end)
    scroll:SetScrollChild(box)
    pasteFrame.box = box
    local load = button(pasteFrame, "Load plan", 110)
    load:SetPoint("BOTTOMRIGHT", pasteFrame, "BOTTOM", -4, 16)
    load:SetScript("OnClick", function()
      local text = box:GetText() or ""
      local pl = decodePlan(text)
      if not pl then
        say("that isn't a raid plan. On armoryhall.app press Copy for addon and paste the whole line.")
        return
      end
      LionholdExportDB = LionholdExportDB or {}
      LionholdExportDB.raidPaste = text:match("^%s*(.-)%s*$")
      plans = allPlans()
      current = #plans
      pasteFrame:Hide()
      ArmoryHallRaid_Show()
      say("loaded " .. (pl.name ~= "" and pl.name or "the plan") .. ": " .. #pl.players .. " players" ..
        (#pl.subs > 0 and (", " .. #pl.subs .. " subs") or "") .. ".")
    end)
    local cancel = button(pasteFrame, CANCEL or "Cancel", 110)
    cancel:SetPoint("BOTTOMLEFT", pasteFrame, "BOTTOM", 4, 16)
    cancel:SetScript("OnClick", function() pasteFrame:Hide() end)
  end
  pasteFrame.box:SetText("")
  pasteFrame:Show()
  pasteFrame.box:SetFocus()
end

local function makeWindow()
  window = CreateFrame("Frame", "ArmoryHallRaidFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  window:SetSize(WIDTH, LIST_TOP + VISIBLE_ROWS * ROW_HEIGHT + 104)
  window:SetPoint("CENTER", -260, 0)
  window:SetFrameStrata("MEDIUM")
  window:SetClampedToScreen(true)
  window:EnableMouse(true)
  window:EnableMouseWheel(true)
  window:SetMovable(true)
  window:RegisterForDrag("LeftButton")
  window:SetScript("OnDragStart", window.StartMoving)
  window:SetScript("OnDragStop", window.StopMovingOrSizing)
  window:SetScript("OnMouseWheel", function(_, delta)
    offset = offset - delta * 3
    refresh()
  end)
  if window.SetBackdrop then
    window:SetBackdrop({
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
  end
  tinsert(UISpecialFrames, "ArmoryHallRaidFrame")

  window.title = window:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  window.title:SetPoint("TOPLEFT", 16, -12)
  window.title:SetWidth(WIDTH - 110)
  window.title:SetJustifyH("LEFT")
  window.title:SetWordWrap(false)
  window.info = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.info:SetPoint("TOPLEFT", 16, -28)
  window.info:SetWidth(WIDTH - 32)
  window.info:SetJustifyH("LEFT")
  window.summary = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.summary:SetPoint("TOPLEFT", 16, -42)
  window.summary:SetWidth(WIDTH - 32)
  window.summary:SetJustifyH("LEFT")

  local close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 0, 0)
  window.next = button(window, ">", 24)
  window.next:SetPoint("TOPRIGHT", -28, -8)
  window.next:SetScript("OnClick", function()
    current = current % math.max(#plans, 1) + 1
    offset = 0
    refresh()
  end)
  window.prev = button(window, "<", 24)
  window.prev:SetPoint("RIGHT", window.next, "LEFT", -2, 0)
  window.prev:SetScript("OnClick", function()
    current = (current - 2) % math.max(#plans, 1) + 1
    offset = 0
    refresh()
  end)

  window.more = window:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  window.more:SetPoint("TOPLEFT", 16, -LIST_TOP - 2 - VISIBLE_ROWS * ROW_HEIGHT)

  -- What just happened, in plain words.
  window.status = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  window.status:SetPoint("BOTTOMLEFT", 16, 62)
  window.status:SetWidth(WIDTH - 32)
  window.status:SetJustifyH("LEFT")
  window.status:SetText("")

  -- The one main button, then three small ones.
  window.primary = button(window, "Invite", WIDTH - 32)
  window.primary:SetHeight(28)
  window.primary:SetPoint("BOTTOMLEFT", 16, 30)
  window.primary:SetScript("OnClick", function()
    if primaryAction then primaryAction() end
    refresh()
  end)
  local third = (WIDTH - 40) / 3
  window.sub = button(window, "Invite next sub", third)
  window.sub:SetPoint("BOTTOMLEFT", 16, 8)
  window.sub:SetScript("OnClick", inviteNextSub)
  window.whisper = button(window, "Whisper missing", third)
  window.whisper:SetPoint("LEFT", window.sub, "RIGHT", 4, 0)
  window.whisper:SetScript("OnClick", whisperMissing)
  local paste = button(window, "Paste plan", third)
  paste:SetPoint("LEFT", window.whisper, "RIGHT", 4, 0)
  paste:SetScript("OnClick", showPaste)
  for _, b in ipairs({ window.sub, window.whisper, paste }) do
    local fs = b.GetFontString and b:GetFontString()
    if fs then fs:SetFontObject(GameFontNormalSmall) end
  end
end

function ArmoryHallRaid_Show()
  if not window then makeWindow() end
  plans = allPlans()
  if current > #plans then current = math.max(#plans, 1) end
  window:Show()
  askGuild()
  readGuild()
  refresh()
end

function ArmoryHallRaid_Toggle()
  if window and window:IsShown() then window:Hide() else ArmoryHallRaid_Show() end
end

-- /armoryhall raid: the panel, or the paste box when there's no plan yet. "/armoryhall raid paste" always pastes.
function ArmoryHallRaid_Command(rest)
  if rest == "paste" or (#allPlans() == 0 and rest == "") then
    ArmoryHallRaid_Show()
    showPaste()
  else
    ArmoryHallRaid_Toggle()
  end
end

local events = CreateFrame("Frame")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("GUILD_ROSTER_UPDATE")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event)
  if event == "GUILD_ROSTER_UPDATE" then
    readGuild()
  elseif event == "GROUP_ROSTER_UPDATE" then
    -- Invite asked for a raid: convert as soon as the first person joins (no invites happen here).
    if wantRaid and IsInGroup() and not IsInRaid() and UnitIsGroupLeader("player") and not InCombatLockdown() then
      wantRaid = false
      convert()
      say("the party is now a raid. Press Invite again for the rest.")
    end
    if sorting then sortStep() end
  elseif event == "PLAYER_REGEN_DISABLED" then
    if sorting then stopSort("sorting paused for combat. Press Sort groups again after.") end
  elseif event == "PLAYER_ENTERING_WORLD" then
    events:UnregisterEvent("PLAYER_ENTERING_WORLD")
    if type(ArmoryHallRaidPlans) == "table" and type(ArmoryHallRaidPlans.plans) == "table" and #ArmoryHallRaidPlans.plans > 0 then
      say(#ArmoryHallRaidPlans.plans .. " saved raid(s) from armoryhall.app. Type |cffffffff/armoryhall raid|r to open.")
    end
  end
  refresh()
end)
-- Keep counts current while the panel is open (invites expire after a minute), and if a move never shows up in the
-- roster (the server refused it), carry on instead of hanging.
local tick = 0
events:SetScript("OnUpdate", function(_, elapsed)
  if sorting and pending and now() - pending.at > 1.5 then sortStep() end
  tick = tick + (elapsed or 0)
  if tick > 2 then
    tick = 0
    if window and window:IsShown() and not sorting then refresh() end
  end
end)
