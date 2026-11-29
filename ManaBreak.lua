-- Ziri's Toolkit: mana break call-out
-- When you start drinking in a group, one line in group chat so the others
-- know to wait before the next pull: "Drinking", or a funny line picked at
-- random.
--
-- Drinking is the game's "Drink" spell (any water, conjured or bought). It
-- can't be used in combat, so this never speaks during a fight. Sitting back
-- down to drink again soon after says nothing, so chat isn't spammed.

local ADDON_NAME, root = ...

local ManaBreak = {}
root.ManaBreak = ManaBreak

local IsSecret = root.IsSecret

local MANA = 0 -- Enum.PowerType.Mana
local QUIET = 30 -- seconds after a call-out before the next one

-- Spell names of drinking (English client).
local DRINK_NAMES = {
    ["Drink"] = true,
    ["Food & Drink"] = true,
    ["Refreshment"] = true,
}

ManaBreak.PLAIN = "Drinking"

-- Lines anyone can say.
ManaBreak.LINES = {
    "Mana break. Sit tight, heroes.",
    "Drinking. My mana bar is more of a rumour right now.",
    "Out of juice. Drinking.",
    "Drinking. Touch nothing.",
    "Running on fumes. Drinking.",
    "Hold the pull, I'm drinking.",
    "Drinking. If you pull now, I will watch with interest.",
    "Mana break. Applause is welcome.",
    "Drinking. This water is my whole personality now.",
    "Be right back, hydrating.",
    "Drinking. Use the time to admire the scenery.",
    "My mana went on holiday. Drinking.",
    "Drinking. Patience is a virtue, and also a requirement.",
    "Glug glug. Drinking.",
    "Mana is a finite resource. Drinking.",
    "Refilling the blue bar. Drinking.",
    "Drinking. Next pull in about 20 seconds.",
    "Drinking. Anyone who pulls buys the next round.",
}

-- Only when you are the tank (tank role, form or stance, or Righteous Fury).
ManaBreak.TANK_LINES = {
    "Drinking. Pull now and you tank it yourself.",
    "Tank is drinking. Nobody touches anything.",
    "Drinking. The mobs can wait, they're not going anywhere.",
}

-- Only with the healer group role.
ManaBreak.HEALER_LINES = {
    "Drinking. Pull now and you heal yourself.",
    "Healer is drinking. Pull now and pray.",
    "Drinking. Your health bars are safe in my hands in a moment.",
}

-- Anyone but the tank.
ManaBreak.NOT_TANK_LINES = {
    "Drinking. The tank may now stand around looking heroic.",
}

local lastSaid = -math.huge
local lastLine
local warnedLocked, warnedError

local function Get(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then
        return nil
    end
    return v
end

local function Settings()
    local db = root.db
    return db and db.manaBreak or { funny = true }
end

-- The group chat to use, or nil when solo.
function ManaBreak.Channel()
    if LE_PARTY_CATEGORY_INSTANCE and Get(IsInGroup, LE_PARTY_CATEGORY_INSTANCE) then
        return "INSTANCE_CHAT"
    end
    if Get(IsInRaid) then
        return "RAID"
    end
    if Get(IsInGroup) then
        return "PARTY"
    end
    return nil
end

-- True while the game blocks addons from sending chat.
local function Locked()
    return C_ChatInfo and Get(C_ChatInfo.InChatMessagingLockdown) == true
end

local function UsesMana()
    local max = Get(UnitPowerMax, "player", MANA)
    -- Hidden (secret) counts as "yes": only mana users drink anyway.
    return max == nil or max > 0
end

local function IsTank()
    local threat = root.Threat
    if threat and threat.IsTank then
        local ok, yes = pcall(threat.IsTank)
        return ok and yes == true
    end
    return false
end

local function IsHealer()
    return Get(UnitGroupRolesAssigned, "player") == "HEALER"
end

-- The funny lines that fit you right now.
function ManaBreak.Lines()
    local list = {}
    local function Add(t)
        for _, line in ipairs(t) do
            list[#list + 1] = line
        end
    end
    local tank = IsTank()
    Add(ManaBreak.LINES)
    if tank then
        Add(ManaBreak.TANK_LINES)
    else
        Add(ManaBreak.NOT_TANK_LINES)
    end
    if IsHealer() then
        Add(ManaBreak.HEALER_LINES)
    end
    return list
end

-- A line to say: plain, or a random funny one (never the same twice in a row).
function ManaBreak.PickLine()
    if not Settings().funny then
        return ManaBreak.PLAIN
    end
    local lines = ManaBreak.Lines()
    local line
    for _ = 1, 5 do
        line = lines[math.random(#lines)]
        if line ~= lastLine then
            break
        end
    end
    lastLine = line
    return line
end

local function Say(text, channel)
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if type(send) ~= "function" then
        return false
    end
    local ok, err = pcall(send, text, channel)
    if not ok and not warnedError then
        warnedError = true
        root.Print("mana break: the game did not send the line (" .. tostring(err) .. ").")
    end
    return ok
end

function ManaBreak.IsDrink(spellID)
    if spellID == nil or IsSecret(spellID) then
        return false
    end
    local name = root.SpellName(spellID)
    return name ~= nil and DRINK_NAMES[name] == true
end

function ManaBreak.OnDrink()
    if not root.ModuleOn("manaBreak") then
        return
    end
    local now = GetTime()
    if now - lastSaid < QUIET then
        return
    end
    local channel = ManaBreak.Channel()
    if not channel or not UsesMana() then
        return
    end
    if Locked() then
        if not warnedLocked then
            warnedLocked = true
            root.Print("mana break: the game blocks addon chat here, so nothing was said.")
        end
        return
    end
    if Say(ManaBreak.PickLine(), channel) then
        lastSaid = now
    end
end

function ManaBreak.Report()
    root.Print("Mana break call-out:")
    root.Print("  " .. (root.ModuleOn("manaBreak") and "on" or "off")
        .. (Settings().funny and ", funny lines" or ", just \"" .. ManaBreak.PLAIN .. "\""))
    local channel = ManaBreak.Channel()
    root.Print("  group chat: " .. (channel or "none, you are not in a group"))
    if Locked() then
        root.Print("  the game blocks addon chat right now")
    end
    if not UsesMana() then
        root.Print("  this character has no mana, so it never says anything")
    end
    root.Print("  a line it could say: " .. ManaBreak.PickLine())
end

local events = CreateFrame("Frame")
events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
events:SetScript("OnEvent", function(_, _, unit, _, spellID)
    if not root.db or unit ~= "player" then
        return
    end
    if ManaBreak.IsDrink(spellID) then
        local ok, err = pcall(ManaBreak.OnDrink)
        if not ok then
            root.Print("mana break: " .. tostring(err))
        end
    end
end)
