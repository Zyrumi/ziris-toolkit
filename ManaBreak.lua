-- Ziri's Toolkit: mana break call-out
-- When you start drinking in a dungeon group, one short line in group chat
-- so the others know to wait: "Drinking", or a line like "Out of mana"
-- picked at random. Only under 40% mana: a quick top-up says nothing.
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
local LOW = 0.40 -- only a real refill counts: drinking under 40% mana

-- Spell names of drinking (English client).
local DRINK_NAMES = {
    ["Drink"] = true,
    ["Food & Drink"] = true,
    ["Refreshment"] = true,
}

ManaBreak.PLAIN = "Drinking"

ManaBreak.LINES = {
    "Drinking",
    "Out of mana",
    "Mana took a vacation",
    "Mana break",
    "Glug glug",
    "Sip sip",
    "Hydrating",
    "Thirsty",
    "Need a drink",
    "Water break",
    "Tea time",
    "Juice break",
    "One sec, drinking",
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

-- Your mana as 0-1, or nil when the game hides it from addons.
function ManaBreak.ManaShare()
    local cur, max = Get(UnitPower, "player", MANA), Get(UnitPowerMax, "player", MANA)
    if type(cur) == "number" and type(max) == "number" and max > 0 then
        return cur / max
    end
    return nil
end

-- True inside a dungeon (not raids, not out in the world).
function ManaBreak.InDungeon()
    if type(IsInInstance) ~= "function" then
        return false
    end
    local ok, inside, kind = pcall(IsInInstance)
    if not ok or IsSecret(inside) or IsSecret(kind) then
        return false
    end
    return inside == true and kind == "party"
end

-- A line to say: plain, or a random funny one (never the same twice in a row).
function ManaBreak.PickLine()
    if not Settings().funny then
        return ManaBreak.PLAIN
    end
    local lines = ManaBreak.LINES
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
    if not ManaBreak.InDungeon() then
        return
    end
    local channel = ManaBreak.Channel()
    if not channel or not UsesMana() then
        return
    end
    -- A quick sip at high mana is nobody's business. Hidden mana: say it.
    local share = ManaBreak.ManaShare()
    if share and share >= LOW then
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
    root.Print("  " .. (ManaBreak.InDungeon() and "in a dungeon" or "not in a dungeon, so it stays quiet here"))
    if Locked() then
        root.Print("  the game blocks addon chat right now")
    end
    if not UsesMana() then
        root.Print("  this character has no mana, so it never says anything")
    else
        local share = ManaBreak.ManaShare()
        if share then
            root.Print(("  your mana: %d%%, it speaks when you drink under %d%%"):format(
                math.floor(share * 100), math.floor(LOW * 100 + 0.5)))
        else
            root.Print("  the game hides your mana from addons right now, so it speaks on every drink")
        end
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
