local ADDON = ...

local MEDIA = "Interface\\AddOns\\GroupLog\\"
local ICON = MEDIA .. "GroupLog"
local STAR = MEDIA .. "Media\\Star"
local WHITE = "Interface\\Buttons\\WHITE8X8"

local GOOD_TAGS = { "Great tank", "Great heals", "Friendly", "Knows the route" }
local BAD_TAGS = { "Ninja loot", "Left mid-run", "AFK", "Rude" }
local TRADE_TAGS = { "Fair trade", "Good crafter", "Scammer", "Backed out" }
local TRADE_BAD = { Scammer = true, ["Backed out"] = true }
local ALL_TAGS, IS_BAD = {}, {}
for _, t in ipairs(GOOD_TAGS) do ALL_TAGS[#ALL_TAGS + 1] = t end
for _, t in ipairs(BAD_TAGS) do ALL_TAGS[#ALL_TAGS + 1] = t; IS_BAD[t] = true end
for _, t in ipairs(TRADE_TAGS) do ALL_TAGS[#ALL_TAGS + 1] = t; IS_BAD[t] = TRADE_BAD[t] end

local C_GOLD = { 0.88, 0.70, 0.32 }
local C_RED = { 0.88, 0.40, 0.31 }
local C_EMPTY = { 0.32, 0.30, 0.27 }
local HEX_GOLD, HEX_RED, HEX_DIM, HEX_NOTE = "|cffe0b252", "|cffe0654f", "|cff8a8478", "|cffcfc8b8"
local ROLE_TEXT = { TANK = "Tank", HEALER = "Healer", DAMAGER = "DPS" }
local REASON_TEXT = { manual = "Added by you", alt = "Your character", friend = "Friend", guild = "Guild" }

local DEFAULTS = {
    silenceFriends = true,
    silenceGuild = false,
    silenceAlts = true,
    chatAlerts = true,
    inviteWarning = true,
    groupWarning = true,
    overlayAll = false,
    tooltip = true,
    promptOnLeave = true,
    promptMinMinutes = 5,
    tradePrompt = false,
    scammerWarns = true,
    warnThreshold = 2,
    hideMinimap = false,
    minimapAngle = 200,
}

local db, myKey, myRealm
local session, lastSession
local frame, prompt, editor, inviteWarn, tradeWarn
local controls = {}
local Refresh, EndSession, ShowPrompt, OpenEditor, UpdateOverlay, ShowBanner

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(HEX_GOLD .. "GroupLog|r: " .. tostring(msg))
end

local function SafeCall(fn, ...)
    if not fn then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
end

local function Esc(s)
    return (tostring(s or ""):gsub("|", "||"))
end

local function Join(parts, sep)
    local out = {}
    for _, v in ipairs(parts) do
        if v and v ~= "" then out[#out + 1] = v end
    end
    return table.concat(out, sep or " · ")
end

local function MyRealm()
    if myRealm then return myRealm end
    local r = SafeCall(GetNormalizedRealmName)
    if not r or r == "" then r = ((GetRealmName() or "?"):gsub("[%s%-]", "")) end
    myRealm = r
    return r
end

local function IsSecret(v)
    return issecretvalue and issecretvalue(v) or false
end

local function MakeKey(name, surname)
    if type(name) ~= "string" or IsSecret(name) then return nil end
    if type(surname) ~= "string" or IsSecret(surname) then surname = nil end
    if surname and surname ~= "" then name = name .. " " .. surname end
    name = strtrim((name:gsub("[%s%-]+", " ")))
    if name == "" or name == UNKNOWNOBJECT then return nil end
    return name
end

local function KeyFromUnit(unit)
    if not unit or not UnitExists(unit) or not UnitIsPlayer(unit) then return nil end
    local name, surname = UnitName(unit)
    return MakeKey(name, surname)
end

local function FindKey(input)
    local key = MakeKey(input)
    if not key then return nil end
    if db.players[key] then return key end
    local low = key:lower()
    for k in pairs(db.players) do
        if k:lower() == low then return k end
    end
    local prefix, found, count = low .. " ", nil, 0
    for k in pairs(db.players) do
        if k:lower():sub(1, #prefix) == prefix then found, count = k, count + 1 end
    end
    if count == 1 then return found end
    return (key:gsub("(%S)(%S*)", function(a, b)
        if a:byte() < 128 then return a:upper() .. b:lower() end
        return a .. b
    end))
end

local function ShortName(key)
    return key
end

local function MigrateKeys(tbl)
    local moves = {}
    local realm = MyRealm()
    for k in pairs(tbl) do
        local n = k
        if realm ~= "" and realm ~= "?" and n:sub(-#realm - 1) == "-" .. realm then n = n:sub(1, -#realm - 2) end
        local new = MakeKey(n)
        if new ~= k then moves[k] = new end
    end
    for old, new in pairs(moves) do
        if new and tbl[new] == nil then tbl[new] = tbl[old] end
        tbl[old] = nil
    end
end

local function ClassRGB(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function ClassHex(class)
    local r, g, b = ClassRGB(class)
    return string.format("|cff%02x%02x%02x", math.floor(r * 255), math.floor(g * 255), math.floor(b * 255))
end

local function ColoredName(key, class)
    return ClassHex(class) .. ShortName(key) .. "|r"
end

local function ClassName(class)
    if not class then return nil end
    if LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class] then
        return LOCALIZED_CLASS_NAMES_MALE[class]
    end
    return class:sub(1, 1) .. class:sub(2):lower()
end

local function IsWarning(rating)
    return rating and rating <= (db.warnThreshold or 2)
end

local function IsScammer(p)
    return db.scammerWarns and p and p.tags and p.tags.Scammer
end

local function ShouldWarn(p)
    return p and (IsWarning(p.rating) or IsScammer(p))
end

local function WarnReason(p)
    if IsWarning(p.rating) then
        return "you rated " .. p.rating .. (p.rating == 1 and " star" or " stars")
    end
    return "you tagged as a scammer"
end

local function StarColor(rating)
    if IsWarning(rating) then return C_RED end
    return C_GOLD
end

local function StarString(rating, size)
    size = size or 12
    local col = StarColor(rating)
    local out = {}
    for i = 1, 5 do
        local c = (rating and i <= rating) and col or C_EMPTY
        out[i] = string.format("|T%s:%d:%d:0:0:32:32:0:32:0:32:%d:%d:%d|t", STAR, size, size,
            math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255))
    end
    return table.concat(out)
end

local function Ago(ts)
    if not ts then return "never" end
    local d = time() - ts
    if d < 90 then return "just now" end
    if d < 3600 then return math.floor(d / 60) .. " min ago" end
    if d < 86400 then
        local h = math.floor(d / 3600)
        return h .. (h == 1 and " hour ago" or " hours ago")
    end
    local days = math.floor(d / 86400)
    if days == 1 then return "yesterday" end
    if days < 60 then return days .. " days ago" end
    return math.floor(days / 30) .. " months ago"
end

local function HistoryText(p)
    if not p then return "Not grouped yet" end
    local parts = {}
    if p.times and p.times > 0 then
        local s = "Grouped " .. p.times .. "×"
        if p.last then
            s = s .. " · last: " .. (p.zone and (p.zone .. ", ") or "") .. Ago(p.last)
        end
        parts[#parts + 1] = s
    end
    if p.trades and p.trades > 0 then
        parts[#parts + 1] = "Traded " .. p.trades .. "×" .. (p.lastTrade and (", " .. Ago(p.lastTrade)) or "")
    end
    if #parts == 0 then return "Not grouped yet" end
    return table.concat(parts, " · ")
end

local function SortedTags(tags)
    local list = {}
    if tags then
        for _, t in ipairs(ALL_TAGS) do
            if tags[t] then list[#list + 1] = t end
        end
    end
    return list
end

local function TagLine(p)
    local list = SortedTags(p and p.tags)
    if #list == 0 then return nil end
    for i, t in ipairs(list) do
        list[i] = (IS_BAD[t] and HEX_RED or "|cff9fd98a") .. t .. "|r"
    end
    return table.concat(list, HEX_DIM .. "  ·  |r")
end

local function NoteText(p)
    if not p then return nil end
    local tags = SortedTags(p.tags)
    local parts = {}
    if #tags > 0 then parts[#parts + 1] = table.concat(tags, ", ") end
    if p.note and p.note ~= "" then parts[#parts + 1] = "\"" .. Esc(p.note) .. "\"" end
    if #parts == 0 then return nil end
    return table.concat(parts, " - ")
end

local function CopyTags(t)
    if not t then return nil end
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

local function GetPlayer(key, create)
    local p = db.players[key]
    if not p and create then
        p = { times = 0 }
        db.players[key] = p
    end
    return p
end

local function UpdateFromUnit(p, unit)
    local _, class = UnitClass(unit)
    p.class = class or p.class
    local lvl = UnitLevel(unit)
    if lvl and lvl > 0 then p.level = lvl end
    p.guid = UnitGUID(unit) or p.guid
end

local function IsFriendOf(key, p)
    local guid = p and p.guid
    if guid then
        if C_FriendList and C_FriendList.IsFriend and SafeCall(C_FriendList.IsFriend, guid) then return true end
        if C_BattleNet and C_BattleNet.GetAccountInfoByGUID and SafeCall(C_BattleNet.GetAccountInfoByGUID, guid) then
            return true
        end
        if BNGetGameAccountInfoByGUID then
            local _, charName = SafeCall(BNGetGameAccountInfoByGUID, guid)
            if charName then return true end
        end
    end

    if C_FriendList and C_FriendList.GetFriendInfo and SafeCall(C_FriendList.GetFriendInfo, key) then
        return true
    end
    return false
end

local function IsGuildmate(p, unit)
    if unit and UnitIsInMyGuild and SafeCall(UnitIsInMyGuild, unit) then return true end
    if p and p.guid and IsGuildMember and SafeCall(IsGuildMember, p.guid) then return true end
    return false
end

local function SilenceReason(key, p, unit)
    if p and p.silenced then return "manual" end
    if p and p.rateAnyway then return nil end
    if db.silenceAlts and db.alts[key] then return "alt" end
    if db.silenceFriends and IsFriendOf(key, p) then return "friend" end
    if db.silenceGuild and IsGuildmate(p, unit) then return "guild" end
    return nil
end

local function SetRating(key, n)
    if not key then return end
    local p = GetPlayer(key, true)
    if p.rating == n then p.rating = nil else p.rating = n end
    p.ratedAt = time()
    Refresh()
end

local function Alert(text)
    local shown = ShowBanner and pcall(ShowBanner, text)
    if not shown and UIErrorsFrame then
        UIErrorsFrame:AddMessage(text, C_RED[1], C_RED[2], C_RED[3])
    end
    SafeCall(PlaySound, (SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959)
end

local function NoteSuffix(p)
    local note = NoteText(p)
    if not note then return "" end
    return " " .. HEX_NOTE .. note .. "|r"
end

local function Announce(key, p, isLeader)
    if not db.chatAlerts or not (p.rating or IsScammer(p)) then return end
    local before = p.times or 0
    local warn = ShouldWarn(p) and (HEX_RED .. "Warning:|r ") or ""
    DEFAULT_CHAT_FRAME:AddMessage(HEX_GOLD .. "[GroupLog]|r " .. warn .. ColoredName(key, p.class)
        .. (isLeader and (HEX_DIM .. " (leader)|r") or "") .. " " .. StarString(p.rating)
        .. NoteSuffix(p) .. HEX_DIM .. " · grouped " .. before .. "× before|r")
end

local function UpdateZone()
    if not session then return end
    local inInst, itype = IsInInstance()
    if inInst and (itype == "party" or itype == "raid") then
        session.wasInInstance = true
        local name = GetInstanceInfo()
        if name and name ~= "" then session.zone = name end
    end
end

local function GroupUnits()
    local units = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. i end
    elseif IsInGroup() then
        for i = 1, GetNumSubgroupMembers() do units[#units + 1] = "party" .. i end
    end
    return units
end

local function ShortNote(p)
    local note = NoteText(p)
    if not note or note == "" then return nil end
    if #note > 40 then note = note:sub(1, 37) .. "..." end
    return note
end

local function CheckWarnings()
    if not db.groupWarning or not session then return end
    session.warned = session.warned or {}
    local fresh = {}
    for key, m in pairs(session.members) do
        local p = db.players[key]
        if not m.left and not session.warned[key] and ShouldWarn(p) and not SilenceReason(key, p) then
            session.warned[key] = true
            fresh[#fresh + 1] = key
        end
    end
    if #fresh == 0 then return end
    session.overlayClosed = nil
    if UpdateOverlay then UpdateOverlay() end
    table.sort(fresh, function(a, b)
        if (a == session.leader) ~= (b == session.leader) then return a == session.leader end
        return a < b
    end)
    local function Label(key)
        return ShortName(key) .. (key == session.leader and " (leader)" or "")
    end
    if #fresh == 1 then
        local key = fresh[1]
        local p = db.players[key]
        local why = WarnReason(p)
        local note = ShortNote(p)
        Alert("GroupLog warning: " .. Label(key) .. " is in your group - " .. why .. (note and (", " .. note) or ""))
    else
        local names = {}
        for i, key in ipairs(fresh) do names[i] = Label(key) end
        Alert("GroupLog warning: " .. #fresh .. " players you flagged are in your group: " .. table.concat(names, ", "))
    end
end

local rescanQueued, logQueued
local LOG_AFTER = 60
local function ScanGroup()
    if not db then return end
    if not IsInGroup() then
        if session then EndSession() end
        db.session = nil
        UpdateOverlay()
        return
    end
    local joined = false
    if not session then
        if db.session and db.session.members then
            session = db.session
        else
            session = { start = time(), members = {} }
            joined = true
        end
        db.session = session
    end
    if IsInRaid() then session.raid = true end
    UpdateZone()

    local present, unknown, leader, pending = {}, false, nil, false
    for _, unit in ipairs(GroupUnits()) do
        if UnitExists(unit) and not UnitIsUnit(unit, "player") then
            local key = KeyFromUnit(unit)
            if not key then
                unknown = true
            else
                present[key] = true
                local isLeader = UnitIsGroupLeader(unit)
                if isLeader then leader = key end
                local p = db.players[key]
                local m = session.members[key]
                if not m then
                    m = { joined = time(), logged = false }
                    session.members[key] = m
                    if p and not SilenceReason(key, p, unit) then Announce(key, p, isLeader) end
                else
                    m.left, m.leftAt = nil, nil
                    if m.logged == nil then m.logged = true end
                end
                UpdateFromUnit(m, unit)
                if not m.logged then
                    if session.wasInInstance or time() - m.joined >= LOG_AFTER then
                        m.logged = true
                        p = GetPlayer(key, true)
                        p.times = (p.times or 0) + 1
                        if session.zone then p.zone = session.zone end
                    else
                        pending = true
                    end
                end
                if p then
                    UpdateFromUnit(p, unit)
                    if m.logged then p.last = time() end
                end
                if UnitGroupRolesAssigned then
                    local role = UnitGroupRolesAssigned(unit)
                    if role and role ~= "NONE" then m.role = role end
                end
                m.silenced = SilenceReason(key, p or { guid = m.guid }, unit)
            end
        end
    end

    session.leader = (not UnitIsGroupLeader("player")) and leader or nil
    if not unknown then
        local inInst = IsInInstance()
        for key, m in pairs(session.members) do
            if not present[key] and not m.left then
                m.left = time()
                if inInst and session.wasInInstance then
                    m.leftAt = math.floor((m.left - session.start) / 60)
                end
            end
        end
    elseif not rescanQueued then
        rescanQueued = true
        C_Timer.After(2, function() rescanQueued = false; ScanGroup() end)
    end

    if pending and not logQueued then
        logQueued = true
        C_Timer.After(LOG_AFTER + 1, function() logQueued = false; ScanGroup() end)
    end
    if joined then C_Timer.After(1, CheckWarnings) else CheckWarnings() end
    Refresh()
end

local function PromptMembers(s)
    local list, skipped = {}, 0
    for key, m in pairs(s.members) do
        if m.logged ~= false or db.players[key] then
            if SilenceReason(key, db.players[key]) then
                skipped = skipped + 1
            else
                list[#list + 1] = key
            end
        end
    end
    table.sort(list, function(a, b) return (s.members[a].joined or 0) < (s.members[b].joined or 0) end)
    return list, skipped
end

function EndSession()
    local s = session
    session = nil
    db.session = nil
    if not s then return end
    local now = time()
    s.ended = now
    for key, m in pairs(s.members) do
        local p = db.players[key]
        if p and m.logged ~= false then
            p.last = m.left or now
            if s.zone then p.zone = s.zone end
        end
    end
    lastSession = s
    Refresh()
    if not db.promptOnLeave or s.raid or not s.wasInInstance then return end
    if (s.ended - s.start) < (db.promptMinMinutes or 5) * 60 then return end
    local list = PromptMembers(s)
    if #list > 0 then
        C_Timer.After(1.5, function() ShowPrompt(s) end)
    end
end

local function NewFrame(kind, name, parent, template)
    local tpl = template and (template .. ",BackdropTemplate") or "BackdropTemplate"
    local ok, f = pcall(CreateFrame, kind, name, parent, tpl)
    if ok and f then return f end
    return CreateFrame(kind, name, parent, template)
end

local function Box(f, bg, border, thick)
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = WHITE,
            edgeFile = thick and "Interface\\Tooltips\\UI-Tooltip-Border" or WHITE,
            edgeSize = thick and 14 or 1,
            insets = thick and { left = 3, right = 3, top = 3, bottom = 3 } or { left = 1, right = 1, top = 1, bottom = 1 },
        })
        f:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
        f:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
    else
        if not f.boxBg then
            f.boxBg = f:CreateTexture(nil, "BACKGROUND")
            f.boxBg:SetAllPoints()
        end
        f.boxBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
    end
end

local function BoxColor(f, bg, border)
    if f.SetBackdropColor then
        f:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
        f:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
    elseif f.boxBg then
        f.boxBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
    end
end

local function Text(parent, font, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    fs:SetJustifyH(justify or "LEFT")
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end

local function Button(parent, label, w, h, onClick)
    local ok, b = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
    if ok and b then
        b:SetText(label)
    else
        b = NewFrame("Button", nil, parent)
        Box(b, { 0.15, 0.13, 0.10, 1 }, { 0.62, 0.52, 0.32, 1 })
        b.label = Text(b, "GameFontNormalSmall", "CENTER")
        b.label:SetPoint("CENTER")
        b.label:SetText(label)
        b.SetText = function(self, t) self.label:SetText(t) end
    end
    b:SetSize(w, h)
    if onClick then b:SetScript("OnClick", onClick) end
    return b
end

local function CreatePanel(name, w, h, title)
    local f = NewFrame("Frame", name, UIParent)
    f:SetSize(w, h)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    if f.SetToplevel then f:SetToplevel(true) end
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    Box(f, { 0.05, 0.06, 0.08, 0.96 }, { 0.62, 0.52, 0.32, 1 }, true)

    f.title = Text(f, "GameFontNormalLarge")
    f.title:SetPoint("TOPLEFT", 14, -12)
    f.title:SetText(title or "")
    f.title:SetTextColor(C_GOLD[1], C_GOLD[2], C_GOLD[3])

    local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
    if ok and close then
        close:SetPoint("TOPRIGHT", -2, -2)
        close:SetScript("OnClick", function() f:Hide() end)
        f.close = close
    end
    f:Hide()
    return f
end

local function SyncControls()
    for _, c in ipairs(controls) do c.Sync() end
end

local function MakeCheck(parent, size, radio)
    local tpl = radio and "UIRadioButtonTemplate" or "UICheckButtonTemplate"
    local ok, b = pcall(CreateFrame, "CheckButton", nil, parent, tpl)
    if ok and b then
        b:SetSize(size, size)
        if b.text then b.text:SetText("") end
        if b.Text then b.Text:SetText("") end
        b.SetOn = function(self, v) self:SetChecked(v and true or false) end
        b.IsOn = function(self) return self:GetChecked() and true or false end
        return b
    end
    b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    local box = b:CreateTexture(nil, "ARTWORK")
    box:SetSize(size * 0.6, size * 0.6)
    box:SetPoint("CENTER")
    box:SetColorTexture(1, 1, 1, 0.15)
    local mark = b:CreateTexture(nil, "OVERLAY")
    mark:SetSize(size * 0.35, size * 0.35)
    mark:SetPoint("CENTER")
    mark:SetColorTexture(C_GOLD[1], C_GOLD[2], C_GOLD[3], 1)
    b.SetOn = function(self, v) self.on = v and true or false; mark:SetShown(self.on) end
    b.IsOn = function(self) return self.on end
    b:HookScript("OnClick", function(self) self:SetOn(not self.on) end)
    return b
end

local function CheckBox(parent, label, x, y, get, set, radio)
    local b = MakeCheck(parent, radio and 16 or 22, radio)
    b:SetPoint("TOPLEFT", x, y)
    local text = Text(parent, "GameFontHighlight")
    text:SetPoint("LEFT", b, "RIGHT", radio and 4 or 2, 0)
    text:SetText(label)
    b:SetHitRectInsets(0, -(text:GetStringWidth() + 6), 0, 0)
    b:SetScript("OnClick", function()
        set(not get())
        SyncControls()
        Refresh()
    end)
    b.Sync = function() b:SetOn(get()) end
    controls[#controls + 1] = b
    return b
end

local function Stepper(parent, label, x, y, opts)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetPoint("TOPLEFT", x, y)
    holder:SetSize(300, 22)
    local text = Text(holder, "GameFontHighlightSmall")
    text:SetPoint("LEFT", 0, 0)
    text:SetText(label)
    local minus = Button(holder, "-", 22, 20)
    minus:SetPoint("LEFT", text, "RIGHT", 8, 0)
    local value = Text(holder, "GameFontHighlight", "CENTER")
    value:SetWidth(52)
    value:SetPoint("LEFT", minus, "RIGHT", 2, 0)
    local plus = Button(holder, "+", 22, 20)
    plus:SetPoint("LEFT", value, "RIGHT", 2, 0)
    local function Change(d)
        local v = math.floor(((opts.get() or opts.min) + d) / opts.step + 0.5) * opts.step
        opts.set(math.min(opts.max, math.max(opts.min, v)))
        holder.Sync()
    end
    minus:SetScript("OnClick", function() Change(-opts.step) end)
    plus:SetScript("OnClick", function() Change(opts.step) end)
    holder.Sync = function()
        local v = opts.get() or opts.min
        value:SetText(opts.format(v))
        if minus.SetEnabled then
            minus:SetEnabled(v > opts.min)
            plus:SetEnabled(v < opts.max)
        end
        holder:SetAlpha((not opts.enabled or opts.enabled()) and 1 or 0.5)
    end
    controls[#controls + 1] = holder
    return holder
end

local function SectionHeader(parent, text, x, y)
    local h = Text(parent, "GameFontNormal")
    h:SetPoint("TOPLEFT", x, y)
    h:SetText(text)
    h:SetTextColor(C_GOLD[1], C_GOLD[2], C_GOLD[3])
    return h
end

local function SearchBox(parent, w, placeholder, onChange)
    local ok, eb = pcall(CreateFrame, "EditBox", nil, parent, "InputBoxTemplate")
    if not ok or not eb then
        eb = NewFrame("EditBox", nil, parent)
        Box(eb, { 0.04, 0.05, 0.06, 1 }, { 0.3, 0.27, 0.22, 1 })
        eb:SetFontObject("GameFontHighlight")
        eb:SetTextInsets(6, 6, 0, 0)
    end
    eb:SetSize(w, 22)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(200)
    local ph = Text(eb, "GameFontDisable")
    ph:SetPoint("LEFT", 6, 0)
    ph:SetText(placeholder or "")
    eb:SetScript("OnEscapePressed", eb.ClearFocus)
    eb:SetScript("OnEnterPressed", eb.ClearFocus)
    eb:SetScript("OnTextChanged", function(self, user)
        ph:SetShown((self:GetText() or "") == "")
        if user and onChange then onChange(self) end
    end)
    eb.placeholder = ph
    return eb
end

local function CreateStarBar(parent, size, onPick)
    local bar = CreateFrame("Frame", nil, parent)
    local gap = 2
    bar:SetSize(size * 5 + gap * 4, size)
    bar.stars = {}
    for i = 1, 5 do
        local b = CreateFrame("Button", nil, bar)
        b:SetSize(size, size)
        b:SetPoint("LEFT", (i - 1) * (size + gap), 0)
        local t = b:CreateTexture(nil, "ARTWORK")
        t:SetAllPoints()
        t:SetTexture(STAR)
        b.tex = t
        b:SetScript("OnClick", function() onPick(bar, i) end)
        b:SetScript("OnEnter", function() bar:Paint(i) end)
        b:SetScript("OnLeave", function() bar:Paint(bar.value) end)
        bar.stars[i] = b
    end
    function bar:Paint(n)
        local col = StarColor(n)
        for i, b in ipairs(self.stars) do
            local c = (n and i <= n) and col or C_EMPTY
            b.tex:SetVertexColor(c[1], c[2], c[3])
        end
    end
    function bar:SetValue(n)
        self.value = n
        self:Paint(n)
    end
    bar:SetValue(nil)
    return bar
end

local function CreateTagButton(parent, label, w)
    local b = NewFrame("Button", nil, parent)
    b:SetSize(w, 22)
    Box(b, { 0.11, 0.11, 0.14, 1 }, { 0.23, 0.20, 0.15, 1 })
    b.text = Text(b, "GameFontHighlightSmall", "CENTER")
    b.text:SetPoint("CENTER")
    b.text:SetText(label)
    b.tag = label
    function b:SetOn(v)
        self.on = v and true or false
        if not self.on then
            BoxColor(self, { 0.11, 0.11, 0.14, 1 }, { 0.23, 0.20, 0.15, 1 })
            self.text:SetTextColor(0.72, 0.70, 0.64)
        elseif IS_BAD[self.tag] then
            BoxColor(self, { 0.23, 0.11, 0.09, 1 }, C_RED)
            self.text:SetTextColor(0.95, 0.65, 0.59)
        else
            BoxColor(self, { 0.12, 0.18, 0.10, 1 }, { 0.50, 0.69, 0.41, 1 })
            self.text:SetTextColor(0.72, 0.86, 0.65)
        end
    end
    b:SetScript("OnClick", function(self)
        self:SetOn(not self.on)
        if self.onChange then self.onChange() end
    end)
    b:SetOn(false)
    return b
end

local function CreateRemarkPanel(parent, width)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetSize(width, 130)
    panel.label = Text(panel, "GameFontNormalSmall")
    panel.label:SetPoint("TOPLEFT", 0, 0)
    panel.label:SetText("Remark (optional)")
    panel.tags = {}
    local cols, gap = 4, 6
    local bw = math.floor((width - gap * (cols - 1)) / cols)
    for i, tag in ipairs(ALL_TAGS) do
        local b = CreateTagButton(panel, tag, bw)
        local row, col = math.floor((i - 1) / cols), (i - 1) % cols
        b:SetPoint("TOPLEFT", col * (bw + gap), -18 - row * 26)
        panel.tags[tag] = b
    end
    local eb = SearchBox(panel, width - 8, "Note (optional)")
    eb:SetPoint("TOPLEFT", 6, -104)
    panel.edit = eb
    function panel:Load(tags, note)
        for tag, b in pairs(self.tags) do b:SetOn(tags and tags[tag]) end
        self.edit:SetText(note or "")
        self.edit.placeholder:SetShown((note or "") == "")
        self.edit:ClearFocus()
    end
    function panel:Get()
        local t, any = {}, false
        for tag, b in pairs(self.tags) do
            if b.on then t[tag] = true; any = true end
        end
        local note = strtrim(self.edit:GetText() or "")
        return any and t or nil, note ~= "" and note or nil
    end
    return panel
end

local function CreateList(parent, rowH, numRows, makeRow, fillRow)
    local list = CreateFrame("Frame", nil, parent)
    list.rows, list.data, list.offset, list.numRows = {}, {}, 0, numRows
    for i = 1, numRows do
        local r = makeRow(list)
        r:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -(i - 1) * rowH)
        r:SetPoint("RIGHT", list, "RIGHT", 0, 0)
        r:SetHeight(rowH)
        r:Hide()
        list.rows[i] = r
    end
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(self, delta)
        local maxOff = math.max(0, #self.data - self.numRows)
        self.offset = math.min(maxOff, math.max(0, self.offset - delta * 3))
        self:Update()
    end)
    function list:SetData(d)
        self.data = d
        self.offset = math.min(self.offset, math.max(0, #d - self.numRows))
        self:Update()
    end
    function list:Update()
        for i, r in ipairs(self.rows) do
            local item = self.data[i + self.offset]
            if item then
                fillRow(r, item)
                r:Show()
            else
                r:Hide()
            end
        end
        if self.onUpdate then self.onUpdate(self) end
    end
    function list:Range()
        local n = #self.data
        if n == 0 then return "" end
        if n <= self.numRows then return n == 1 and "1 player" or (n .. " players") end
        return string.format("%d-%d of %d · scroll for more", self.offset + 1,
            math.min(n, self.offset + self.numRows), n)
    end
    return list
end

local ROW_H = 38

local function ShowRowTooltip(r)
    if not r.key then return end
    local p = db.players[r.key] or r.m or {}
    GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
    GameTooltip:SetText(ColoredName(r.key, p.class))
    if p.rating then GameTooltip:AddLine(StarString(p.rating, 14)) end
    local tags = TagLine(p)
    if tags then GameTooltip:AddLine(tags, 1, 1, 1, true) end
    if p.note and p.note ~= "" then
        GameTooltip:AddLine("\"" .. Esc(p.note) .. "\"", 0.81, 0.78, 0.72, true)
    end
    if r.silenced then
        GameTooltip:AddLine("Silenced (" .. REASON_TEXT[r.silenced] .. ")", 0.54, 0.52, 0.47)
    end
    GameTooltip:AddLine(HistoryText(p), 0.54, 0.52, 0.47, true)
    GameTooltip:AddLine("Click to edit", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function CreatePlayerRow(parent)
    local r = CreateFrame("Button", nil, parent)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.05)
    local sep = r:CreateTexture(nil, "BACKGROUND")
    sep:SetColorTexture(1, 1, 1, 0.06)
    sep:SetHeight(1)
    sep:SetPoint("BOTTOMLEFT")
    sep:SetPoint("BOTTOMRIGHT")
    r.bar = r:CreateTexture(nil, "ARTWORK")
    r.bar:SetSize(3, ROW_H - 14)
    r.bar:SetPoint("LEFT", 4, 0)
    r.name = Text(r, "GameFontHighlight")
    r.name:SetPoint("TOPLEFT", 14, -5)
    r.name:SetWidth(176)
    r.sub = Text(r, "GameFontDisableSmall")
    r.sub:SetPoint("TOPLEFT", 14, -21)
    r.sub:SetWidth(176)
    r.stars = CreateStarBar(r, 16, function(_, n) SetRating(r.key, n) end)
    r.stars:SetPoint("LEFT", 196, 0)
    r.edit = Button(r, "Edit", 52, 20, function() OpenEditor(r.key) end)
    r.edit:SetPoint("RIGHT", -6, 0)
    r.note = Text(r, "GameFontHighlightSmall")
    r.note:SetPoint("TOPLEFT", 296, -6)
    r.note:SetPoint("RIGHT", r.edit, "LEFT", -8, 0)
    r.info = Text(r, "GameFontDisableSmall")
    r.info:SetPoint("TOPLEFT", 296, -21)
    r.info:SetPoint("RIGHT", r.edit, "LEFT", -8, 0)
    r:SetScript("OnClick", function() OpenEditor(r.key) end)
    r:SetScript("OnEnter", ShowRowTooltip)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return r
end

local function FillPlayerRow(r, item)
    r.key, r.m, r.silenced = item.key, item.m, item.silenced
    local p = db.players[item.key] or item.m or {}
    r.bar:SetColorTexture(ClassRGB(p.class))
    r.name:SetText(ColoredName(item.key, p.class) .. (item.leader and (" " .. HEX_GOLD .. "Leader|r") or ""))
    r.sub:SetText(item.sub or "")
    r.stars:SetValue(p.rating)
    local note = NoteText(p)
    if item.silenced then
        r.note:SetText(HEX_DIM .. "Silenced (" .. REASON_TEXT[item.silenced] .. ")|r" .. (note and (" " .. HEX_NOTE .. note .. "|r") or ""))
    elseif note then
        r.note:SetText(HEX_NOTE .. note .. "|r")
    else
        r.note:SetText(HEX_DIM .. (p.rating and "No remark" or "Not rated yet") .. "|r")
    end
    r.info:SetText(HistoryText(p))
    if GameTooltip:IsShown() and GameTooltip:GetOwner() == r then ShowRowTooltip(r) end
end

local function BuildGroupPage(f)
    local page = CreateFrame("Frame", nil, f)
    page:SetPoint("TOPLEFT", 12, -70)
    page:SetPoint("BOTTOMRIGHT", -12, 32)
    page.list = CreateList(page, ROW_H, 10, CreatePlayerRow, FillPlayerRow)
    page.list:SetPoint("TOPLEFT")
    page.list:SetPoint("BOTTOMRIGHT")
    page.empty = Text(page, "GameFontDisable", "CENTER")
    page.empty:SetPoint("CENTER")
    if page.empty.SetWordWrap then page.empty:SetWordWrap(true) end
    page.empty:SetWidth(420)
    page.empty:SetText("You're not in a group.\nOpen the Log tab to look up players you've rated.")
    function page:Update()
        local data = {}
        if session then
            for key, m in pairs(session.members) do
                if not m.left then
                    local p = db.players[key] or m
                    data[#data + 1] = {
                        key = key,
                        m = m,
                        joined = m.joined or 0,
                        leader = session.leader == key,
                        silenced = SilenceReason(key, db.players[key] or { guid = m.guid }),
                        sub = Join({ ClassName(p.class), m.role and ROLE_TEXT[m.role], p.level and ("Level " .. p.level) }),
                    }
                end
            end
            table.sort(data, function(a, b) return a.joined < b.joined end)
        end
        self.list:SetData(data)
        self.empty:SetShown(#data == 0)
        f.footer:SetText("Click a star to rate. Click it again to clear. Ratings save right away.")
    end
    return page
end

local LOG_FILTERS = {
    { "all", "All" },
    { "warn", "Warnings" },
    { "fav", "Favourites" },
    { "unrated", "Unrated" },
    { "silenced", "Silenced" },
}

local function MatchFilter(id, p, silenced)
    if id == "warn" then return ShouldWarn(p) end
    if id == "fav" then return p.rating and p.rating >= 4 end
    if id == "unrated" then return not p.rating end
    if id == "silenced" then return silenced ~= nil end
    return true
end

local function MatchSearch(q, key, p)
    if q == "" or key:lower():find(q, 1, true) then return true end
    if p.note and p.note:lower():find(q, 1, true) then return true end
    if p.tags then
        for tag in pairs(p.tags) do
            if tag:lower():find(q, 1, true) then return true end
        end
    end
    return false
end

local function BuildLogPage(f)
    local page = CreateFrame("Frame", nil, f)
    page:SetPoint("TOPLEFT", 12, -70)
    page:SetPoint("BOTTOMRIGHT", -12, 32)
    page.filter = "all"
    page.search = SearchBox(page, 164, "Name, tag or note", function() page:Update() end)
    page.search:SetPoint("TOPLEFT", 6, -2)
    page.filterButtons = {}
    local prev
    for _, def in ipairs(LOG_FILTERS) do
        local b = CreateTagButton(page, def[2], 90)
        b.id = def[1]
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 6, 0) else b:SetPoint("LEFT", page.search, "RIGHT", 12, 0) end
        b:SetScript("OnClick", function() page.filter = b.id; page:Update() end)
        page.filterButtons[#page.filterButtons + 1] = b
        prev = b
    end
    page.list = CreateList(page, ROW_H, 9, CreatePlayerRow, FillPlayerRow)
    page.list:SetPoint("TOPLEFT", 0, -32)
    page.list:SetPoint("BOTTOMRIGHT")
    page.empty = Text(page, "GameFontDisable", "CENTER")
    page.empty:SetPoint("CENTER", 0, -16)
    page.list.onUpdate = function(list) f.footer:SetText(list:Range()) end
    function page:Update()
        local q = strtrim(self.search:GetText() or ""):lower()
        local counts = {}
        for _, def in ipairs(LOG_FILTERS) do counts[def[1]] = 0 end
        local data = {}
        for key, p in pairs(db.players) do
            if key ~= myKey then
                local silenced = SilenceReason(key, p)
                for _, def in ipairs(LOG_FILTERS) do
                    if MatchFilter(def[1], p, silenced) then counts[def[1]] = counts[def[1]] + 1 end
                end
                if MatchFilter(self.filter, p, silenced) and MatchSearch(q, key, p) then
                    data[#data + 1] = {
                        key = key,
                        last = math.max(p.last or p.ratedAt or 0, p.lastTrade or 0),
                        sub = ClassName(p.class) or "",
                        silenced = silenced,
                    }
                end
            end
        end
        table.sort(data, function(a, b)
            if a.last ~= b.last then return a.last > b.last end
            return a.key < b.key
        end)
        for _, b in ipairs(self.filterButtons) do
            local label
            for _, def in ipairs(LOG_FILTERS) do
                if def[1] == b.id then label = def[2] end
            end
            b.text:SetText(label .. " (" .. counts[b.id] .. ")")
            b:SetOn(b.id == self.filter)
        end
        f.logCount = counts.all
        self.empty:SetText(counts.all == 0 and "Nobody logged yet. Players you group with show up here." or "No players match.")
        self.empty:SetShown(#data == 0)
        self.list:SetData(data)
    end
    return page
end

local function CreateSilenceRow(parent)
    local r = CreateFrame("Frame", nil, parent)
    local sep = r:CreateTexture(nil, "BACKGROUND")
    sep:SetColorTexture(1, 1, 1, 0.06)
    sep:SetHeight(1)
    sep:SetPoint("BOTTOMLEFT")
    sep:SetPoint("BOTTOMRIGHT")
    r.name = Text(r, "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 4, 0)
    r.name:SetWidth(120)
    r.source = Text(r, "GameFontDisableSmall")
    r.source:SetPoint("LEFT", 128, 0)
    r.source:SetWidth(80)
    r.button = Button(r, "Remove", 80, 18, function()
        local p = GetPlayer(r.key, true)
        if r.reason == "manual" then p.silenced = nil else p.rateAnyway = true end
        Refresh()
    end)
    r.button:SetPoint("RIGHT", -2, 0)
    return r
end

local function FillSilenceRow(r, item)
    r.key, r.reason = item.key, item.reason
    local p = db.players[item.key] or {}
    r.name:SetText(ColoredName(item.key, p.class))
    r.source:SetText(REASON_TEXT[item.reason] or "")
    r.button:SetText(item.reason == "manual" and "Remove" or "Rate anyway")
end

local function BuildSettingsPage(f)
    local page = CreateFrame("Frame", nil, f)
    page:SetPoint("TOPLEFT", 12, -70)
    page:SetPoint("BOTTOMRIGHT", -12, 32)

    local X = 4
    SectionHeader(page, "Who to silence", X, -2)
    CheckBox(page, "Silence friends (Battle.net and friends list)", X, -20,
        function() return db.silenceFriends end, function(v) db.silenceFriends = v end)
    CheckBox(page, "Silence guild members", X, -44,
        function() return db.silenceGuild end, function(v) db.silenceGuild = v end)
    CheckBox(page, "Silence your own characters", X, -68,
        function() return db.silenceAlts end, function(v) db.silenceAlts = v end)
    local hint = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", X + 4, -96)
    hint:SetWidth(300)
    hint:SetJustifyH("LEFT")
    hint:SetText("Silenced players are skipped in the rate prompt and never trigger warnings. Ratings you already gave them are kept.")

    SectionHeader(page, "Alerts", X, -132)
    CheckBox(page, "Chat message when rated players join", X, -150,
        function() return db.chatAlerts end, function(v) db.chatAlerts = v end)
    CheckBox(page, "Warn when a low-rated player invites or trades", X, -174,
        function() return db.inviteWarning end, function(v) db.inviteWarning = v end)
    CheckBox(page, "Alert when someone rated low is in your group", X, -198,
        function() return db.groupWarning end, function(v) db.groupWarning = v end)
    CheckBox(page, "Keep the group overlay open for anyone you rated", X, -222,
        function() return db.overlayAll end, function(v) db.overlayAll = v; UpdateOverlay() end)
    CheckBox(page, "Show ratings in unit tooltips", X, -246,
        function() return db.tooltip end, function(v) db.tooltip = v end)
    CheckBox(page, "Ask to rate the group after a dungeon", X, -270,
        function() return db.promptOnLeave end, function(v) db.promptOnLeave = v end)
    Stepper(page, "Only if the group lasted at least", X + 26, -294, {
        min = 0, max = 60, step = 5,
        get = function() return db.promptMinMinutes end,
        set = function(v) db.promptMinMinutes = v end,
        format = function(v) return v .. " min" end,
        enabled = function() return db.promptOnLeave end,
    })
    CheckBox(page, "Ask to rate after a trade", X, -318,
        function() return db.tradePrompt end, function(v) db.tradePrompt = v end)
    CheckBox(page, "Scammer tag always warns", X, -342,
        function() return db.scammerWarns end, function(v) db.scammerWarns = v end)
    CheckBox(page, "Show minimap button", X, -366,
        function() return not db.hideMinimap end,
        function(v)
            db.hideMinimap = not v
            if GroupLogMinimapButton then GroupLogMinimapButton:SetShown(v) end
        end)

    SectionHeader(page, "Warn at this rating or lower", X, -398)
    for i = 1, 3 do
        CheckBox(page, i .. (i == 1 and " star" or " stars"), X + 3 + (i - 1) * 100, -420,
            function() return db.warnThreshold == i end,
            function() db.warnThreshold = i end, true)
    end

    local RX = 340
    SectionHeader(page, "Silenced players", RX, -2)
    local add = SearchBox(page, 196, "First and last name")
    add:SetPoint("TOPLEFT", RX + 6, -22)
    local function DoAdd()
        local key = FindKey(add:GetText())
        if not key then return end
        local p = GetPlayer(key, true)
        p.silenced = true
        p.rateAnyway = nil
        add:SetText("")
        add:ClearFocus()
        Print(ShortName(key) .. " is silenced.")
        Refresh()
    end
    add:SetScript("OnEnterPressed", DoAdd)
    local addBtn = Button(page, "Silence", 80, 22, DoAdd)
    addBtn:SetPoint("LEFT", add, "RIGHT", 8, 0)

    page.list = CreateList(page, 24, 14, CreateSilenceRow, FillSilenceRow)
    page.list:SetPoint("TOPLEFT", RX, -52)
    page.list:SetPoint("BOTTOMRIGHT", 0, 0)
    page.empty = Text(page, "GameFontDisableSmall")
    page.empty:SetPoint("TOPLEFT", RX + 4, -60)
    page.empty:SetWidth(290)
    if page.empty.SetWordWrap then page.empty:SetWordWrap(true) end
    page.empty:SetText("Nobody silenced yet. Friends and guild members you group with show up here once you've grouped with them.")

    function page:Update()
        SyncControls()
        local data = {}
        for key, p in pairs(db.players) do
            local reason = SilenceReason(key, p)
            if reason and key ~= myKey then data[#data + 1] = { key = key, reason = reason } end
        end
        table.sort(data, function(a, b)
            if (a.reason == "manual") ~= (b.reason == "manual") then return a.reason == "manual" end
            return a.key < b.key
        end)
        self.list:SetData(data)
        self.empty:SetShown(#data == 0)
        f.footer:SetText("Tip: right-click a party frame and pick GroupLog > Silence, or type /glog silence Adam Frank.")
    end
    return page
end

local TAB_NAMES = { "Current group", "Log", "Settings" }

local function SelectTab(i)
    frame.tab = i
    for n, page in ipairs(frame.pages) do page:SetShown(n == i) end
    for n, b in ipairs(frame.tabs) do
        local on = n == i
        b.line:SetShown(on)
        if on then b.text:SetTextColor(1, 0.95, 0.85) else b.text:SetTextColor(0.6, 0.58, 0.53) end
    end
    frame.pages[i]:Update()
end

local function BuildFrame()
    local f = CreatePanel("GroupLogFrame", 680, 548, "GroupLog")
    tinsert(UISpecialFrames, "GroupLogFrame")
    f.subtitle = Text(f, "GameFontDisableSmall")
    f.subtitle:SetPoint("LEFT", f.title, "RIGHT", 10, -1)

    f.tabs = {}
    local prev
    for i, name in ipairs(TAB_NAMES) do
        local b = CreateFrame("Button", nil, f)
        b.text = Text(b, "GameFontNormal", "CENTER")
        b.text:SetPoint("CENTER", 0, 1)
        b.text:SetText(name)
        b:SetSize(math.max(80, b.text:GetStringWidth() + 28), 26)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 12, -36) end
        b.line = b:CreateTexture(nil, "OVERLAY")
        b.line:SetColorTexture(C_GOLD[1], C_GOLD[2], C_GOLD[3], 1)
        b.line:SetHeight(2)
        b.line:SetPoint("BOTTOMLEFT", 4, 0)
        b.line:SetPoint("BOTTOMRIGHT", -4, 0)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 1, 1, 0.05)
        b:SetScript("OnClick", function() SelectTab(i) end)
        f.tabs[i] = b
        prev = b
    end
    local rule = f:CreateTexture(nil, "ARTWORK")
    rule:SetColorTexture(C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.25)
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", 10, -62)
    rule:SetPoint("TOPRIGHT", -10, -62)

    f.footer = Text(f, "GameFontDisableSmall")
    f.footer:SetPoint("BOTTOMLEFT", 16, 12)
    f.footer:SetPoint("RIGHT", -16, 0)

    frame = f
    f.pages = { BuildGroupPage(f), BuildLogPage(f), BuildSettingsPage(f) }
    f:SetScript("OnShow", function() SelectTab(f.tab or 1) end)
    return f
end

function Refresh()
    UpdateOverlay()
    if not frame or not frame:IsShown() then return end
    frame.pages[frame.tab or 1]:Update()
    local count = 0
    for key in pairs(db.players) do
        if key ~= myKey then count = count + 1 end
    end
    frame.tabs[2].text:SetText("Log (" .. count .. ")")
    if session then
        frame.subtitle:SetText(Join({ session.zone, math.floor((time() - session.start) / 60) .. " min" }))
    else
        frame.subtitle:SetText("")
    end
end

local function Open(tab)
    if not frame then BuildFrame() end
    frame.tab = tab or frame.tab or 1
    if frame:IsShown() then SelectTab(frame.tab) else frame:Show() end
    Refresh()
end

local function Toggle(tab)
    if frame and frame:IsShown() and (not tab or tab == frame.tab) then
        frame:Hide()
    else
        Open(tab)
    end
end

function GroupLog_OnCompartmentClick()
    Toggle()
end

local function Metadata(field)
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    return get and get(ADDON, field)
end

local function OpenFromOptions()
    if SettingsPanel and SettingsPanel:IsShown() then
        if not pcall(HideUIPanel, SettingsPanel) then pcall(SettingsPanel.Hide, SettingsPanel) end
    end
    if InterfaceOptionsFrame and InterfaceOptionsFrame:IsShown() then pcall(HideUIPanel, InterfaceOptionsFrame) end
    if GameMenuFrame and GameMenuFrame:IsShown() then pcall(HideUIPanel, GameMenuFrame) end
    Open(3)
end

local function CreateOptionsPanel()
    local p = CreateFrame("Frame")
    p.name = "GroupLog"

    local icon = p:CreateTexture(nil, "ARTWORK")
    icon:SetSize(32, 32)
    icon:SetPoint("TOPLEFT", 16, -16)
    icon:SetTexture(ICON)

    local title = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    title:SetText("GroupLog")

    local ver = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ver:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    ver:SetText("v" .. (Metadata("Version") or "?"))

    local line = p:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 1, 1, 0.15)
    line:SetHeight(1)
    line:SetPoint("TOPLEFT", icon, "BOTTOMLEFT", 0, -10)
    line:SetPoint("RIGHT", p, "RIGHT", -16, 0)

    local notes = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    notes:SetPoint("TOPLEFT", line, "BOTTOMLEFT", 0, -12)
    notes:SetPoint("RIGHT", p, "RIGHT", -16, 0)
    notes:SetJustifyH("LEFT")
    notes:SetText(Metadata("Notes") or "")

    local btn = Button(p, "Open Settings", 220, 26, OpenFromOptions)
    btn:SetPoint("TOPLEFT", notes, "BOTTOMLEFT", 0, -16)

    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(p, p.name)
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(p)
    end
end

local function BuildEditor()
    local e = CreatePanel("GroupLogEditor", 420, 332, "")
    tinsert(UISpecialFrames, "GroupLogEditor")
    e:SetFrameLevel(50)
    e.info = Text(e, "GameFontDisableSmall")
    e.info:SetPoint("TOPLEFT", 14, -36)
    e.info:SetPoint("RIGHT", -14, 0)
    e.stars = CreateStarBar(e, 24, function(bar, n)
        if bar.value == n then bar:SetValue(nil) else bar:SetValue(n) end
    end)
    e.stars:SetPoint("TOPLEFT", 14, -58)
    e.panel = CreateRemarkPanel(e, 392)
    e.panel:SetPoint("TOPLEFT", 14, -96)
    e.silence = MakeCheck(e, 22)
    e.silence:SetPoint("TOPLEFT", 10, -232)
    local st = Text(e, "GameFontHighlight")
    st:SetPoint("LEFT", e.silence, "RIGHT", 2, 0)
    st:SetText("Silence this player (no prompts or warnings)")
    e.silence:SetHitRectInsets(0, -(st:GetStringWidth() + 6), 0, 0)

    e.delete = Button(e, "Forget", 80, 22, function()
        StaticPopup_Show("GROUPLOG_DELETE", ShortName(e.key), nil, e.key)
    end)
    e.delete:SetPoint("BOTTOMLEFT", 14, 14)
    local save = Button(e, "Save", 90, 22, function()
        local p = GetPlayer(e.key, true)
        if e.unit and KeyFromUnit(e.unit) == e.key then UpdateFromUnit(p, e.unit) end
        p.rating = e.stars.value
        p.tags, p.note = e.panel:Get()
        p.ratedAt = time()
        if e.silence:IsOn() then
            p.silenced = true
            p.rateAnyway = nil
        else
            p.silenced = nil
        end
        e:Hide()
        Refresh()
    end)
    save:SetPoint("BOTTOMRIGHT", -14, 14)
    e.panel.edit:SetScript("OnEnterPressed", function() save:Click() end)
    local cancel = Button(e, "Cancel", 90, 22, function() e:Hide() end)
    cancel:SetPoint("RIGHT", save, "LEFT", -8, 0)
    editor = e
    return e
end

function OpenEditor(key, unit, intro)
    if not key then return end
    local e = editor or BuildEditor()
    e.key, e.unit = key, unit
    local p = db.players[key]
    local class = p and p.class
    if not class and unit then class = select(2, UnitClass(unit)) end
    e.title:SetText(ColoredName(key, class))
    e.info:SetText(intro and (HEX_GOLD .. intro .. "|r · " .. HistoryText(p)) or HistoryText(p))
    e.stars:SetValue(p and p.rating)
    e.panel:Load(p and p.tags, p and p.note)
    e.silence:SetOn(p and p.silenced)
    e.delete:SetShown(p ~= nil)
    e:Show()
    e:Raise()
end

local PROMPT_ROWS, PROMPT_ROW_H, PROMPT_W = 5, 34, 480

local function PromptSelect(key)
    local pr = prompt
    if pr.selected and pr.pending[pr.selected] then
        local v = pr.pending[pr.selected]
        v.tags, v.note = pr.panel:Get()
    end
    pr.selected = key
    local v = pr.pending[key]
    pr.panel:Load(v.tags, v.note)
    pr.panel.label:SetText("Remark for " .. ShortName(key) .. " (optional)")
    for _, r in ipairs(pr.rows) do
        r.sel:SetShown(r.key == key)
        r.remark:SetText(r.key == key and "Editing" or "Remark")
    end
end

local function BuildPrompt()
    local pr = CreatePanel("GroupLogPrompt", PROMPT_W, 300, "Rate your group")
    tinsert(UISpecialFrames, "GroupLogPrompt")
    pr:SetPoint("CENTER", 0, 80)
    pr.subline = Text(pr, "GameFontDisableSmall")
    pr.subline:SetPoint("TOPLEFT", 14, -36)
    pr.subline:SetPoint("RIGHT", -14, 0)
    pr.rows = {}
    for i = 1, PROMPT_ROWS do
        local r = CreateFrame("Frame", nil, pr)
        r:SetSize(PROMPT_W - 28, PROMPT_ROW_H)
        r:SetPoint("TOPLEFT", 14, -56 - (i - 1) * PROMPT_ROW_H)
        r.sel = r:CreateTexture(nil, "BACKGROUND")
        r.sel:SetAllPoints()
        r.sel:SetColorTexture(C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.08)
        local sep = r:CreateTexture(nil, "BORDER")
        sep:SetColorTexture(1, 1, 1, 0.06)
        sep:SetHeight(1)
        sep:SetPoint("BOTTOMLEFT")
        sep:SetPoint("BOTTOMRIGHT")
        r.name = Text(r, "GameFontHighlight")
        r.name:SetPoint("TOPLEFT", 6, -3)
        r.name:SetWidth(200)
        r.sub = Text(r, "GameFontDisableSmall")
        r.sub:SetPoint("TOPLEFT", 6, -19)
        r.sub:SetWidth(220)
        r.remark = Button(r, "Remark", 72, 20, function() PromptSelect(r.key) end)
        r.remark:SetPoint("RIGHT", -4, 0)
        r.stars = CreateStarBar(r, 18, function(bar, n)
            local v = pr.pending[r.key]
            if v.rating == n then v.rating = nil else v.rating = n end
            bar:SetValue(v.rating)
        end)
        r.stars:SetPoint("RIGHT", r.remark, "LEFT", -12, 0)
        pr.rows[i] = r
    end
    pr.panel = CreateRemarkPanel(pr, PROMPT_W - 28)
    pr.more = Text(pr, "GameFontDisableSmall")
    pr.hint = Text(pr, "GameFontDisableSmall")
    pr.hint:SetPoint("BOTTOMLEFT", 16, 20)
    pr.hint:SetText("/glog rate opens this again")
    local save = Button(pr, "Save", 90, 24, function()
        PromptSelect(pr.selected)
        local n = 0
        for key, v in pairs(pr.pending) do
            local p = db.players[key]
            local changed = v.rating or v.tags or v.note or (p and (p.rating or p.tags or p.note))
            if changed then
                p = GetPlayer(key, true)
                if p.rating ~= v.rating or p.note ~= v.note or v.tags then p.ratedAt = time() end
                p.rating, p.tags, p.note = v.rating, v.tags, v.note
                if v.rating then n = n + 1 end
            end
        end
        pr:Hide()
        Refresh()
        if n > 0 then Print("Saved ratings for " .. n .. (n == 1 and " player." or " players.")) end
    end)
    save:SetPoint("BOTTOMRIGHT", -14, 14)
    local later = Button(pr, "Later", 90, 24, function() pr:Hide() end)
    later:SetPoint("RIGHT", save, "LEFT", -8, 0)
    prompt = pr
    return pr
end

function ShowPrompt(s)
    if not s then
        Print("There's no group to rate yet.")
        return
    end
    local list, skipped = PromptMembers(s)
    if #list == 0 then
        Print("Nobody to rate from that group" .. (skipped > 0 and " (everyone was silenced)." or "."))
        return
    end
    local pr = prompt or BuildPrompt()
    pr.session = s
    pr.pending, pr.selected = {}, nil
    local shown = math.min(#list, PROMPT_ROWS)
    for i, r in ipairs(pr.rows) do
        local key = list[i]
        r.key = key
        if key and i <= shown then
            local p = db.players[key] or {}
            local m = s.members[key] or {}
            pr.pending[key] = { rating = p.rating, tags = CopyTags(p.tags), note = p.note }
            r.name:SetText(ColoredName(key, p.class or m.class))
            r.sub:SetText(Join({
                ClassName(p.class or m.class),
                m.role and ROLE_TEXT[m.role],
                m.leftAt and (HEX_RED .. "left at " .. m.leftAt .. " min|r"),
                (p.times or 0) <= 1 and "new to you" or nil,
            }))
            r.stars:SetValue(p.rating)
            r:Show()
        else
            r:Hide()
        end
    end
    local y = -56 - shown * PROMPT_ROW_H
    if #list > shown then
        pr.more:ClearAllPoints()
        pr.more:SetPoint("TOPLEFT", 20, y - 4)
        pr.more:SetText("+" .. (#list - shown) .. " more: rate them from the Current group or Log tab.")
        pr.more:Show()
        y = y - 18
    else
        pr.more:Hide()
    end
    pr.panel:ClearAllPoints()
    pr.panel:SetPoint("TOPLEFT", 14, y - 12)
    pr:SetHeight(-y + 12 + 130 + 56)
    local minutes = math.floor(((s.ended or time()) - s.start) / 60)
    pr.subline:SetText(Join({
        s.ended and "You left the group" or "Current group",
        s.zone,
        minutes .. " min",
        skipped > 0 and (skipped .. (skipped == 1 and " silenced player skipped" or " silenced players skipped")) or nil,
    }))
    PromptSelect(list[1])
    pr:Show()
    pr:Raise()
end

local INVITE_W, INVITE_H = 440, 186

local function FindInvitePopup()
    for i = 1, 4 do
        local f = _G["StaticPopup" .. i]
        if f and f:IsShown() and f.which == "PARTY_INVITE" then return f end
    end
    return nil
end

local function InviteTimeoutDefault()
    local d = StaticPopupDialogs and StaticPopupDialogs.PARTY_INVITE
    local t = d and tonumber(d.timeout)
    if t and t > 0 then return t end
    return 60
end

local function BuildWarnPanel(name, strata, left, right)
    local f = CreatePanel(name, INVITE_W, left and INVITE_H or (INVITE_H - 40), "")
    f:SetFrameStrata(strata)
    f:SetFrameLevel(60)
    if f.close and left then f.close:Hide() end
    Box(f, { 0.06, 0.06, 0.08, 1 }, C_RED, true)
    f.title:SetTextColor(1, 1, 1)
    f.title:SetFontObject("GameFontHighlight")
    f.head = Text(f, "GameFontNormalSmall")
    f.head:SetPoint("TOPLEFT", 14, -34)
    f.head:SetText("GroupLog warning")
    f.head:SetTextColor(C_RED[1], C_RED[2], C_RED[3])
    f.rated = Text(f, "GameFontHighlightSmall")
    f.rated:SetPoint("TOPLEFT", 14, -54)
    f.tags = Text(f, "GameFontHighlightSmall")
    f.tags:SetPoint("TOPLEFT", 14, -76)
    f.tags:SetPoint("RIGHT", -14, 0)
    f.note = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.note:SetPoint("TOPLEFT", 14, -98)
    f.note:SetWidth(INVITE_W - 28)
    f.note:SetJustifyH("LEFT")
    f.note:SetTextColor(0.81, 0.78, 0.72)
    if f.note.SetMaxLines then f.note:SetMaxLines(2) end
    f.timer = Text(f, "GameFontDisableSmall")
    f.timer:SetPoint("BOTTOMLEFT", 14, 18)
    if left and right then
        local r = Button(f, right[1], 110, 24, function() right[2](); f:Hide() end)
        r:SetPoint("BOTTOMRIGHT", -14, 12)
        local l = Button(f, left[1], 110, 24, function() left[2](); f:Hide() end)
        l:SetPoint("RIGHT", r, "LEFT", -8, 0)
    end
    return f
end

local function FillWarnPanel(f, key, p, title)
    f.title:SetText(ColoredName(key, p.class) .. " " .. title)
    f.rated:SetText(Join({
        p.rating and ("You rated them " .. StarString(p.rating)) or "Tagged as a scammer",
        p.ratedAt and Ago(p.ratedAt),
        p.times and p.times > 0 and ("grouped " .. p.times .. "×"),
        p.trades and p.trades > 0 and ("traded " .. p.trades .. "×"),
    }, HEX_DIM .. "  ·  |r"))
    f.tags:SetText(TagLine(p) or (HEX_DIM .. "No tags|r"))
    f.note:SetText(p.note and p.note ~= "" and ("\"" .. Esc(p.note) .. "\"") or (HEX_DIM .. "No remark|r"))
    f.timer:SetText("")
end

local function BuildInviteWarning()
    local f = BuildWarnPanel("GroupLogInviteWarning", "FULLSCREEN_DIALOG",
        { "Accept", function()
            SafeCall(AcceptGroup)
            SafeCall(StaticPopup_Hide, "PARTY_INVITE")
        end },
        { "Decline", function()
            SafeCall(DeclineGroup)
            SafeCall(StaticPopup_Hide, "PARTY_INVITE")
        end })
    f:SetScript("OnUpdate", function(self, elapsed)
        self.tick = (self.tick or 0) + elapsed
        if self.tick < 0.2 then return end
        self.tick = 0
        local left
        if self.popup then
            if not self.popup:IsShown() or self.popup.which ~= "PARTY_INVITE" then
                self:Hide()
                return
            end
            left = tonumber(self.popup.timeleft)
        end
        if not left or left <= 0 then left = self.expires - GetTime() end
        if left <= 0 then
            self:Hide()
            return
        end
        self.timer:SetText("Expires in " .. math.ceil(left) .. "s")
    end)
    inviteWarn = f
    return f
end

local function ShowInviteWarning(key, p)
    local f = inviteWarn or BuildInviteWarning()
    FillWarnPanel(f, key, p, "invited you to a group")
    f.expires = GetTime() + InviteTimeoutDefault()
    f.tick = 1
    f:ClearAllPoints()
    f.popup = FindInvitePopup()
    if f.popup then
        f:SetPoint("TOP", f.popup, "TOP", 0, 16)
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -120)
    end
    f:Show()
    f:Raise()
end

local function ShowTradeWarning(key, p)
    local f = tradeWarn
    if not f then
        f = BuildWarnPanel("GroupLogTradeWarning", "DIALOG")
        tradeWarn = f
    end
    FillWarnPanel(f, key, p, "is trading with you")
    f:ClearAllPoints()
    if TradeFrame and TradeFrame:IsShown() then
        f:SetPoint("TOPLEFT", TradeFrame, "TOPRIGHT", 8, 0)
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -120)
    end
    f:Show()
    f:Raise()
end

local banner
function ShowBanner(text)
    if not banner then
        banner = CreateFrame("Frame", "GroupLogBanner", UIParent)
        banner:SetSize(900, 60)
        banner:SetPoint("TOP", UIParent, "TOP", 0, -150)
        banner:SetFrameStrata("HIGH")
        banner.text = banner:CreateFontString(nil, "OVERLAY", GameFontNormalHuge and "GameFontNormalHuge" or "GameFontNormalLarge")
        banner.text:SetPoint("CENTER")
        banner.text:SetWidth(880)
        banner.text:SetTextColor(1, 0.35, 0.28)
        banner.text:SetShadowOffset(2, -2)
        banner.text:SetShadowColor(0, 0, 0, 1)
        banner:SetScript("OnUpdate", function(self, elapsed)
            self.left = self.left - elapsed
            if self.left <= 0 then
                self:Hide()
            elseif self.left < 1.5 then
                self:SetAlpha(self.left / 1.5)
            end
        end)
    end
    banner.text:SetText(text)
    banner.left = 7
    banner:SetAlpha(1)
    banner:Show()
end

local overlay
local OVERLAY_ROWS = 8

local function SaveOverlayPos(f)
    local point, _, rel, x, y = f:GetPoint(1)
    db.overlayPos = { point = point, rel = rel, x = x, y = y }
end

local function BuildOverlay()
    local f = NewFrame("Frame", "GroupLogOverlay", UIParent)
    f:SetSize(270, 60)
    f:SetFrameStrata("MEDIUM")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SaveOverlayPos(self)
    end)
    local pos = db.overlayPos
    if pos and pos.point then
        f:SetPoint(pos.point, UIParent, pos.rel or pos.point, pos.x or 0, pos.y or 0)
    else
        f:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -240, -220)
    end

    f.title = Text(f, "GameFontNormal")
    f.title:SetPoint("TOPLEFT", 10, -9)
    f.title:SetText("GroupLog")
    f.title:SetTextColor(C_GOLD[1], C_GOLD[2], C_GOLD[3])
    f.sub = Text(f, "GameFontDisableSmall")
    f.sub:SetPoint("LEFT", f.title, "RIGHT", 8, 0)

    local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
    if ok and close then
        close:SetSize(22, 22)
        close:SetPoint("TOPRIGHT", 0, 0)
        close:SetScript("OnClick", function()
            if session then session.overlayClosed = true end
            f:Hide()
        end)
    end

    f.rows = {}
    for i = 1, OVERLAY_ROWS do
        local r = CreateFrame("Button", nil, f)
        r:SetHeight(30)
        r:SetPoint("TOPLEFT", 6, -26 - (i - 1) * 32)
        r:SetPoint("TOPRIGHT", -6, -26 - (i - 1) * 32)
        r.bg = r:CreateTexture(nil, "BACKGROUND")
        r.bg:SetAllPoints()
        r.bg:SetTexture(WHITE)
        r.stripe = r:CreateTexture(nil, "ARTWORK")
        r.stripe:SetPoint("TOPLEFT")
        r.stripe:SetPoint("BOTTOMLEFT")
        r.stripe:SetWidth(3)
        r.stripe:SetTexture(WHITE)
        r.stripe:SetVertexColor(C_RED[1], C_RED[2], C_RED[3])
        r.name = Text(r, "GameFontHighlightSmall")
        r.name:SetPoint("TOPLEFT", 9, -3)
        r.stars = Text(r, "GameFontHighlightSmall", "RIGHT")
        r.stars:SetPoint("TOPRIGHT", -6, -3)
        r.note = Text(r, "GameFontDisableSmall")
        r.note:SetPoint("BOTTOMLEFT", 9, 3)
        r.note:SetPoint("BOTTOMRIGHT", -6, 3)
        r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        r:SetScript("OnClick", function(self)
            if self.key then OpenEditor(self.key) end
        end)
        r:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:SetText(self.key or "")
            GameTooltip:AddLine("Click to edit rating or remark", 0.7, 0.7, 0.7)
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r:Hide()
        f.rows[i] = r
    end
    f.more = Text(f, "GameFontDisableSmall")
    f:Hide()
    overlay = f
    return f
end

function UpdateOverlay()
    if not db then return end
    if not session or not IsInGroup() or session.overlayClosed then
        if overlay then overlay:Hide() end
        return
    end
    local items, flagged = {}, 0
    for key, m in pairs(session.members) do
        local p = db.players[key]
        if not m.left and p and not SilenceReason(key, p) then
            local warn = ShouldWarn(p)
            local note = ShortNote(p)
            if warn or p.rating or note then
                if warn then flagged = flagged + 1 end
                items[#items + 1] = { key = key, p = p, warn = warn, note = note }
            end
        end
    end
    local want = (db.groupWarning and flagged > 0) or (db.overlayAll and #items > 0)
    if not want then
        if overlay then overlay:Hide() end
        return
    end
    table.sort(items, function(a, b)
        local wa, wb = a.warn and 1 or 0, b.warn and 1 or 0
        if wa ~= wb then return wa > wb end
        local ra, rb = a.p.rating or 6, b.p.rating or 6
        if ra ~= rb then return ra < rb end
        return a.key < b.key
    end)
    local f = overlay or BuildOverlay()
    local shown = math.min(#items, OVERLAY_ROWS)
    for i, r in ipairs(f.rows) do
        local it = items[i]
        if i <= shown then
            r.key = it.key
            r.name:SetText(ColoredName(it.key, it.p.class) .. (it.key == session.leader and (HEX_DIM .. " (leader)|r") or ""))
            r.stars:SetText(it.p.rating and StarString(it.p.rating, 11) or (HEX_DIM .. "no stars|r"))
            r.note:SetText(it.note or (it.warn and "Tagged as a scammer" or ""))
            if it.warn then
                r.bg:SetVertexColor(0.45, 0.12, 0.10, 0.55)
                r.stripe:Show()
            else
                r.bg:SetVertexColor(1, 1, 1, 0.04)
                r.stripe:Hide()
            end
            r:Show()
        else
            r.key = nil
            r:Hide()
        end
    end
    local h = 26 + shown * 32 + 4
    if #items > shown then
        f.more:ClearAllPoints()
        f.more:SetPoint("TOPLEFT", 10, -h)
        f.more:SetText("+" .. (#items - shown) .. " more in the Current group tab")
        f.more:Show()
        h = h + 16
    else
        f.more:Hide()
    end
    f:SetHeight(h + 4)
    if flagged > 0 then
        f.sub:SetText(HEX_RED .. flagged .. (flagged == 1 and " warning" or " warnings") .. "|r")
        Box(f, { 0.05, 0.06, 0.08, 0.92 }, C_RED, true)
    else
        f.sub:SetText(#items .. " rated in group")
        Box(f, { 0.05, 0.06, 0.08, 0.92 }, { 0.62, 0.52, 0.32, 1 }, true)
    end
    f:Show()
end

local function OnInvite(name)
    if not name then return end
    local key = FindKey(name)
    local p = key and db.players[key]
    if not p or SilenceReason(key, p) then return end
    if ShouldWarn(p) then
        if db.inviteWarning then ShowInviteWarning(key, p) end
        Print(HEX_RED .. "Invite from someone " .. WarnReason(p) .. ":|r " .. ColoredName(key, p.class) .. " "
            .. StarString(p.rating) .. NoteSuffix(p))
    elseif p.rating and db.chatAlerts then
        Print("Invite from " .. ColoredName(key, p.class) .. " " .. StarString(p.rating) .. NoteSuffix(p))
    end
end

local tradeInfo

local function OnTradeShow()
    tradeInfo = nil
    local key = KeyFromUnit("NPC")
    if not key or key == myKey then return end
    tradeInfo = { key = key }
    UpdateFromUnit(tradeInfo, "NPC")
    local p = db.players[key]
    if not p or SilenceReason(key, p, "NPC") then return end
    if ShouldWarn(p) then
        if db.inviteWarning then ShowTradeWarning(key, p) end
        Print(HEX_RED .. "Trading with someone " .. WarnReason(p) .. ":|r " .. ColoredName(key, p.class) .. " "
            .. StarString(p.rating) .. NoteSuffix(p))
    elseif p.rating and db.chatAlerts then
        Print("Trading with " .. ColoredName(key, p.class) .. " " .. StarString(p.rating) .. NoteSuffix(p))
    end
end

local function OnTradeComplete()
    local t = tradeInfo
    tradeInfo = nil
    if not t then return end
    local p = db.players[t.key]
    if not p and not db.tradePrompt then return end
    p = GetPlayer(t.key, true)
    p.class = t.class or p.class
    p.level = t.level or p.level
    p.guid = t.guid or p.guid
    p.trades = (p.trades or 0) + 1
    p.lastTrade = time()
    Refresh()
    if db.tradePrompt and not SilenceReason(t.key, p) then
        C_Timer.After(0.5, function() OpenEditor(t.key, nil, "You just traded with them") end)
    end
end

local function AddTooltip(tt, unit)
    if not db or not db.tooltip or not unit then return end
    local ok, key = pcall(KeyFromUnit, unit)
    if not ok or not key or key == myKey then return end
    local p = db.players[key]
    if not p or not (p.rating or p.note or p.tags) then return end
    tt:AddLine(HEX_GOLD .. "GroupLog|r " .. StarString(p.rating, 14))
    local note = NoteText(p)
    if note then tt:AddLine(note, 0.81, 0.78, 0.72, true) end
    tt:AddLine(HistoryText(p), 0.54, 0.52, 0.47)
end

local function SetupTooltip()
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tt)
            if tt ~= GameTooltip then return end
            local _, unit = tt:GetUnit()
            AddTooltip(tt, unit)
        end)
    elseif GameTooltip and GameTooltip:HasScript("OnTooltipSetUnit") then
        GameTooltip:HookScript("OnTooltipSetUnit", function(tt)
            local _, unit = tt:GetUnit()
            AddTooltip(tt, unit)
        end)
    end
end

local function SetupUnitMenus()
    if not (Menu and Menu.ModifyMenu) then return end
    local tags = {
        "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_PLAYER",
        "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_FRIEND",
    }
    for _, tag in ipairs(tags) do
        pcall(Menu.ModifyMenu, tag, function(_, root, ctx)
            if not db or not ctx then return end
            local unit = ctx.unit
            local key
            if unit and UnitExists(unit) then
                if not UnitIsPlayer(unit) then return end
                key = KeyFromUnit(unit)
            elseif ctx.name then
                key = MakeKey(ctx.name, ctx.server)
            end
            if not key or key == myKey then return end
            root:CreateDivider()
            root:CreateTitle("GroupLog")
            root:CreateButton("Rate or add remark", function() OpenEditor(key, unit) end)
            local p = db.players[key]
            if p and p.silenced then
                root:CreateButton("Unsilence", function()
                    p.silenced = nil
                    Print(ShortName(key) .. " is no longer silenced.")
                    Refresh()
                end)
            else
                root:CreateButton("Silence", function()
                    local q = GetPlayer(key, true)
                    if unit and UnitExists(unit) then UpdateFromUnit(q, unit) end
                    q.silenced = true
                    q.rateAnyway = nil
                    Print(ShortName(key) .. " is silenced.")
                    Refresh()
                end)
            end
        end)
    end
end

local function CreateMinimapButton()
    if not Minimap then return end
    local b = CreateFrame("Button", "GroupLogMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local overlay = b:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetPoint("TOPLEFT")
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(19, 19)
    icon:SetPoint("TOPLEFT", 6, -5)
    icon:SetTexture(ICON)

    local function UpdatePos()
        local a = math.rad(db.minimapAngle or 200)
        local radius = (Minimap:GetWidth() / 2) + 5
        b:ClearAllPoints()
        b:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * radius, math.sin(a) * radius)
    end

    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local s = Minimap:GetEffectiveScale()
            db.minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            UpdatePos()
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            ShowPrompt(session and setmetatable({}, { __index = session }) or lastSession)
        else
            Toggle()
        end
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("GroupLog")
        GameTooltip:AddLine("Left-click: open", 1, 1, 1)
        GameTooltip:AddLine("Right-click: rate your group", 1, 1, 1)
        GameTooltip:AddLine("Drag: move button", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdatePos()
    if db.hideMinimap then b:Hide() end
end

local function CurrentForPrompt()
    if session then return setmetatable({}, { __index = session }) end
    return lastSession
end

SLASH_GROUPLOG1, SLASH_GROUPLOG2 = "/glog", "/grouplog"
SlashCmdList.GROUPLOG = function(msg)
    if not db then return end
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()
    if cmd == "" or cmd == "show" then
        Toggle()
    elseif cmd == "rate" then
        ShowPrompt(CurrentForPrompt())
    elseif cmd == "log" then
        Open(2)
    elseif cmd == "settings" or cmd == "config" then
        Open(3)
    elseif cmd == "silence" or cmd == "unsilence" then
        local key = FindKey(rest)
        if not key then
            Print("Usage: /glog " .. cmd .. " First Last (e.g. Adam Frank)")
            return
        end
        local p = GetPlayer(key, true)
        if cmd == "silence" then
            p.silenced = true
            p.rateAnyway = nil
            Print(ShortName(key) .. " is silenced.")
        else
            p.silenced = nil
            if SilenceReason(key, p) then p.rateAnyway = true end
            Print(ShortName(key) .. " is no longer silenced.")
        end
        Refresh()
    elseif cmd == "minimap" then
        db.hideMinimap = not db.hideMinimap
        if GroupLogMinimapButton then GroupLogMinimapButton:SetShown(not db.hideMinimap) end
        SyncControls()
        Print("Minimap button " .. (db.hideMinimap and "hidden." or "shown."))
    else
        local name = strtrim(msg or "")
        local key = cmd ~= "help" and FindKey(name)
        if key and key ~= myKey and (db.players[key] or name:find("%S%s+%S")) then
            OpenEditor(key, nil, not db.players[key] and "Not in your log yet" or nil)
            return
        end
        Print("/glog - open | /glog First Last - look up or rate a player | /glog rate | /glog log | /glog settings"
            .. " | /glog silence First Last | /glog unsilence First Last | /glog minimap")
    end
end

local function Init()
    GroupLogDB = GroupLogDB or {}
    db = GroupLogDB
    db.players = db.players or {}
    db.alts = db.alts or {}
    if db.leaderWarning ~= nil then
        if db.groupWarning == nil then db.groupWarning = db.leaderWarning end
        db.leaderWarning = nil
    end
    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    MigrateKeys(db.players)
    MigrateKeys(db.alts)
    if db.session and db.session.members then MigrateKeys(db.session.members) end
    if db.session and db.session.leader then
        local t = { [db.session.leader] = true }
        MigrateKeys(t)
        db.session.leader = next(t)
    end
    myKey = MakeKey(UnitName("player"))
    if myKey then db.alts[myKey] = true end

    StaticPopupDialogs.GROUPLOG_DELETE = {
        text = "Forget everything GroupLog knows about %s?",
        button1 = YES or "Yes",
        button2 = NO or "No",
        OnAccept = function(_, key)
            if key then db.players[key] = nil end
            if editor then editor:Hide() end
            Refresh()
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }

    CreateMinimapButton()
    pcall(CreateOptionsPanel)
    SetupTooltip()
    SetupUnitMenus()
    Print("loaded. Type |cffffff00/glog|r or click the minimap button.")
    C_Timer.After(3, ScanGroup)
end

local ev = CreateFrame("Frame")
ev:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        Init()
    elseif not db then
        return
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PARTY_LEADER_CHANGED" then
        ScanGroup()
        if inviteWarn and IsInGroup() then inviteWarn:Hide() end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        UpdateZone()
        C_Timer.After(2, ScanGroup)
    elseif event == "PARTY_INVITE_REQUEST" then
        OnInvite((...))
    elseif event == "PARTY_INVITE_CANCEL" then
        if inviteWarn then inviteWarn:Hide() end
    elseif event == "TRADE_SHOW" then
        OnTradeShow()
    elseif event == "TRADE_CLOSED" then
        if tradeWarn then tradeWarn:Hide() end
    elseif event == "UI_INFO_MESSAGE" then
        local a, b = ...
        local message = type(b) == "string" and b or a
        if message and message == ERR_TRADE_COMPLETE then OnTradeComplete() end
    end
end)

for _, e in ipairs({
    "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA",
    "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED",
    "PARTY_INVITE_REQUEST", "PARTY_INVITE_CANCEL",
    "TRADE_SHOW", "TRADE_CLOSED", "UI_INFO_MESSAGE",
}) do
    pcall(ev.RegisterEvent, ev, e)
end
