local ESX = exports['es_extended']:getSharedObject()

-- =====================================================
-- NOTIFY
-- =====================================================
local function notify(src, msg)
    TriggerClientEvent('peche:notify', src, msg)
end

local function getIdentifier(src)
    local xPlayer = ESX.GetPlayerFromId(src)
    return xPlayer and xPlayer.identifier or nil
end

-- =====================================================
-- POINTS PÊCHE (BDD oxmysql) + cache
-- =====================================================
local PointsCache = {}        -- [identifier] = points
local PendingSave = {}        -- debounce save
local SourceIdentifier = {}   -- [src] = identifier

local function scheduleSave(identifier)
    if PendingSave[identifier] then return end
    PendingSave[identifier] = true

    SetTimeout(2500, function()
        PendingSave[identifier] = nil
        local pts = PointsCache[identifier] or 0

        exports.oxmysql:execute(
            'INSERT INTO peche_points (identifier, points) VALUES (?, ?) ON DUPLICATE KEY UPDATE points = VALUES(points)',
            { identifier, pts }
        )
    end)
end

local function loadPoints(src, cb)
    local identifier = getIdentifier(src)
    if not identifier then
        if cb then cb(0) end
        return
    end

    SourceIdentifier[src] = identifier

    if PointsCache[identifier] ~= nil then
        if cb then cb(PointsCache[identifier]) end
        return
    end

    exports.oxmysql:single(
        'SELECT points FROM peche_points WHERE identifier = ?',
        { identifier },
        function(row)
            local pts = 0

            if row and row.points ~= nil then
                pts = tonumber(row.points) or 0
            else
                exports.oxmysql:execute(
                    'INSERT INTO peche_points (identifier, points) VALUES (?, ?)',
                    { identifier, 0 }
                )
                pts = 0
            end

            PointsCache[identifier] = pts
            if cb then cb(pts) end
        end
    )
end

local function getPoints(src, cb)
    loadPoints(src, function(pts)
        cb(pts or 0)
    end)
end

local function setPoints(src, amount)
    local identifier = getIdentifier(src)
    if not identifier then return end
    SourceIdentifier[src] = identifier

    amount = math.max(0, math.floor(tonumber(amount) or 0))
    PointsCache[identifier] = amount

    TriggerClientEvent('peche:updatePoints', src, amount)
    scheduleSave(identifier)
end

local function addPoints(src, amount)
    amount = tonumber(amount) or 0
    loadPoints(src, function(pts)
        setPoints(src, (pts or 0) + amount)
    end)
end

local function removePoints(src, amount)
    amount = tonumber(amount) or 0
    loadPoints(src, function(pts)
        setPoints(src, (pts or 0) - amount)
    end)
end

RegisterNetEvent('peche:requestPoints', function()
    local src = source
    getPoints(src, function(pts)
        TriggerClientEvent('peche:syncPoints', src, pts)
    end)
end)

AddEventHandler('esx:playerLoaded', function(playerId)
    loadPoints(playerId, function(pts)
        TriggerClientEvent('peche:updatePoints', playerId, pts)
    end)
end)

-- =====================================================
-- BOUTIQUE
-- =====================================================
local ShopItems = {
    ['Hameçon en fer'] = { item = 'hook_iron',  label = 'Hameçon en fer',  price = 500,  currency = 'money', count = 1 },
    ['Hameçon en acier'] = { item = 'hook_steel', label = 'Hameçon en acier', price = 150,  currency = 'pts',   count = 1 },
    ['Hameçon doré'] = { item = 'hook_gold',  label = 'Hameçon doré',  price = 500,  currency = 'pts',   count = 1 },

    ['Canne en bois'] = { item = 'rod_wood',   label = 'Canne en bois',   price = 200,  currency = 'pts',   count = 1 },
    ['Canne en carbone'] = { item = 'rod_carbon', label = 'Canne en carbone', price = 1200, currency = 'pts', count = 1 },
    ['Canne du maître'] = { item = 'rod_master', label = 'Canne du maître', price = 3500, currency = 'pts', count = 1 },

    ['Glacière'] = { item = 'cooler', label = 'Glacière', price = 500, currency = 'pts', count = 1 },
    ['Radar à poissons'] = { item = 'fish_radar', label = 'Radar à poissons', price = 2000, currency = 'pts', count = 1 },
}

RegisterNetEvent('peche:buyItem', function(itemName)
    local src = source
    local xPlayer = ESX.GetPlayerFromId(src)
    if not xPlayer then return end

    local entry = ShopItems[itemName]
    if not entry then
        notify(src, '~r~Article introuvable.')
        return
    end

    local price = tonumber(entry.price) or 0
    local currency = entry.currency
    local count = entry.count or 1

    if currency == 'money' then
        local money = xPlayer.getMoney()
        if money < price then
            notify(src, "~r~Pas assez d'argent.")
            return
        end

        xPlayer.removeMoney(price)
        xPlayer.addInventoryItem(entry.item, count)
        notify(src, ('~g~Achat effectué : ~s~%s ~g~(-%s$)~s~'):format(entry.label, price))
        return
    end

    if currency == 'pts' then
        getPoints(src, function(pts)
            if (pts or 0) < price then
                notify(src, '~r~Pas assez de points pêche.')
                return
            end

            setPoints(src, (pts or 0) - price)
            xPlayer.addInventoryItem(entry.item, count)
            notify(src, ('~g~Achat effectué : ~s~%s ~y~(-%s PTS)~s~'):format(entry.label, price))
        end)
        return
    end

    notify(src, '~r~Monnaie invalide.')
end)

-- =====================================================
-- QUÊTES (permanentes) + DAILY
-- =====================================================
local QUEST_PED_COORDS = vector3(-1813.86, -1213.48, 13.01)
local QUEST_PED_RADIUS = 4.0

local function isNearQuestPed(src)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return false end
    local coords = GetEntityCoords(ped)
    return #(coords - QUEST_PED_COORDS) <= QUEST_PED_RADIUS
end

-- =====================================================
-- DEFINITIONS QUETES (titres + rewards)
-- =====================================================
local QuestDefs = {
    beginner = { title = 'Pêcheur Débutant', target = 5, rewards = { money = 500, pts = 50 } },
    shark    = { title = 'Chasseur de Requins', target = 1, rewards = { money = 2500, pts = 200 } },
    legendary= { title = 'Poisson Rare', target = 4, rewards = { money = 5000, pts = 500 } },
    first    = { title = 'Premier Lancer', target = 1, rewards = { money = 100, pts = 20 } },
}

-- Exemple daily (adapte si tu as déjà)
local DailyDefs = {
    [1] = { title='Marée abondante', target=10, rewards={ money=1500, pts=250 }, icon='🌊', description='Attrapez 10 poissons.' },
    [2] = { title='Chasse aux prédateurs', target=3, rewards={ money=2800, pts=450 }, icon='🦈', description='Attrapez 3 gros poissons ou requins.' },
    [3] = { title='Session nocturne', target=8, rewards={ money=1800, pts=300 }, icon='🌙', description='Attrapez 8 poissons.' },
    [4] = { title='Maître de la jetée', target=12, rewards={ money=2200, pts=350 }, icon='⚓', description='Effectuez 12 prises depuis une jetée.' },
    [5] = { title='Collection colorée', target=5, rewards={ money=2500, pts=400 }, icon='🐠', description='Attrapez 5 types de poissons différents.' },
}

local function dateKey()
    return tonumber(os.date('%Y%m%d'))
end

local function dailyQuestIdForToday()
    local dayOfYear = tonumber(os.date('%j')) or 1
    local n = 0
    for _ in pairs(DailyDefs) do n = n + 1 end
    return (dayOfYear % n) + 1
end

local function scheduleQuestSave(identifier)
    if QuestSavePending[identifier] then return end
    QuestSavePending[identifier] = true

    SetTimeout(3000, function()
        QuestSavePending[identifier] = nil
        local cache = QuestCache[identifier]
        if not cache then return end

        -- save permanent quests
        for key, st in pairs(cache.quests) do
            exports.oxmysql:execute(
                'INSERT INTO peche_quests (identifier, quest_key, progress, claimed) VALUES (?, ?, ?, ?) ' ..
                'ON DUPLICATE KEY UPDATE progress = VALUES(progress), claimed = VALUES(claimed)',
                { identifier, key, st.progress or 0, st.claimed and 1 or 0 }
            )
        end

        -- save daily
        local d = cache.daily
        if d then
            local metaJson = d.metaTbl and json.encode(d.metaTbl) or nil
            exports.oxmysql:execute(
                'INSERT INTO peche_daily (identifier, date_key, quest_id, progress, claimed, meta) VALUES (?, ?, ?, ?, ?, ?) ' ..
                'ON DUPLICATE KEY UPDATE quest_id=VALUES(quest_id), progress=VALUES(progress), claimed=VALUES(claimed), meta=VALUES(meta)',
                { identifier, d.date_key, d.quest_id, d.progress or 0, d.claimed and 1 or 0, metaJson }
            )
        end
    end)
end

local function ensureQuestCache(src, cb)
    local identifier = getIdentifier(src)
    if not identifier then return cb(nil) end

    if QuestCache[identifier] then
        return cb(QuestCache[identifier])
    end

    local cache = { quests = {}, daily = nil }
    for k, _ in pairs(QuestDefs) do
        cache.quests[k] = { progress = 0, claimed = false }
    end

    exports.oxmysql:query(
        'SELECT quest_key, MAX(progress) AS progress, MAX(claimed) AS claimed FROM peche_quests WHERE identifier = ? GROUP BY quest_key',
        { identifier },
        function(rows)
            if rows then
                for _, r in ipairs(rows) do
                    if cache.quests[r.quest_key] then
                        cache.quests[r.quest_key].progress = tonumber(r.progress) or 0
                        cache.quests[r.quest_key].claimed = (tonumber(r.claimed) or 0) == 1
                    end
                end
            end

            local dk = dateKey()
            exports.oxmysql:single(
                'SELECT quest_id, progress, claimed, meta FROM peche_daily WHERE identifier = ? AND date_key = ?',
                { identifier, dk },
                function(row)
                    local qid = dailyQuestIdForToday()
                    local progress = 0
                    local claimed = false
                    local metaTbl = {}

                    if row then
                        qid = tonumber(row.quest_id) or qid
                        progress = tonumber(row.progress) or 0
                        claimed = (tonumber(row.claimed) or 0) == 1
                        if row.meta and row.meta ~= '' then
                            local ok, decoded = pcall(json.decode, row.meta)
                            if ok and type(decoded) == 'table' then metaTbl = decoded end
                        end
                    else
                        exports.oxmysql:execute(
                            'INSERT INTO peche_daily (identifier, date_key, quest_id, progress, claimed, meta) VALUES (?, ?, ?, 0, 0, NULL)',
                            { identifier, dk, qid }
                        )
                    end

                    cache.daily = {
                        date_key = dk,
                        quest_id = qid,
                        progress = progress,
                        claimed = claimed,
                        metaTbl = metaTbl
                    }

                    QuestCache[identifier] = cache
                    cb(cache)
                end
            )
        end
    )
end

local function giveRewards(src, rewards)
    local xPlayer = ESX.GetPlayerFromId(src)
    if not xPlayer or not rewards then return end

    if rewards.money and rewards.money > 0 then
        xPlayer.addMoney(rewards.money)
    end
    if rewards.pts and rewards.pts > 0 then
        addPoints(src, rewards.pts)
    end
end

local function pushQuestToClient(src, key, st)
    local def = QuestDefs[key]
    if not def then return end
    TriggerClientEvent('peche:questUpdate', src, key, st.progress or 0, def.target, st.claimed and true or false)
end

local function pushDailyToClient(src, daily)
    local def = DailyDefs[daily.quest_id]
    if not def then return end
    TriggerClientEvent('peche:setDailyQuest', src, def)
    TriggerClientEvent('peche:dailyProgress', src, daily.progress or 0, def.target, daily.claimed and true or false)
end

RegisterNetEvent('peche:requestQuestData', function()
    local src = source

    ensureQuestCache(src, function(cache)
        if not cache then return end

        local payload = {}
        for key, st in pairs(cache.quests) do
            payload[key] = {
                progress = st.progress or 0,
                target = QuestDefs[key].target,
                claimed = st.claimed and true or false
            }
        end

        local dailyDef = DailyDefs[cache.daily.quest_id]
        TriggerClientEvent('peche:syncQuestData', src, payload, {
            progress = cache.daily.progress or 0,
            target = dailyDef.target,
            claimed = cache.daily.claimed and true or false,
            quest = dailyDef
        })
    end)
end)

-- =====================================================
-- PÊCHE : sessions + règles 1 canne / 1 hameçon total
-- =====================================================
local FishingSessions = {}
local FishingCooldown = {}

local FishingZonesServer = {
    [1] = { coords = vector3(-1859.49, -1242.59, 8.61), radius = 3.0, isPier = true } -- isPier pour daily #4
}

local RodItems  = { 'rod_wood', 'rod_carbon', 'rod_master' }
local HookItems = { 'hook_iron', 'hook_steel', 'hook_gold' }

local RodTiers  = { rod_wood = 1, rod_carbon = 2, rod_master = 3 }
local HookTiers = { hook_iron = 1, hook_steel = 2, hook_gold = 3 }

local FishDefs = {
    sardine = { item = 'fish_sardine', label = 'Sardine', pts = 10, weight = 60, diff = 1 },
    salmon  = { item = 'fish_salmon',  label = 'Saumon',  pts = 18, weight = 25, diff = 2 },
    tuna    = { item = 'fish_tuna',    label = 'Thon',    pts = 30, weight = 12, diff = 3 },
    shark   = { item = 'fish_shark',   label = 'Requin',  pts = 80, weight =  3, diff = 5 },
}

local FishPoolByHookTier = {
    [1] = { FishDefs.sardine, FishDefs.salmon },                                -- fer
    [2] = { FishDefs.sardine, FishDefs.salmon, FishDefs.tuna },                 -- acier
    [3] = { FishDefs.sardine, FishDefs.salmon, FishDefs.tuna, FishDefs.shark }, -- doré
}

local function nowMs()
    return (os.time() * 1000)
end

local function getCount(src, xPlayer, item)
    local ok, res = pcall(function()
        return exports.ox_inventory:Search(src, 'count', item)
    end)
    if ok and type(res) == 'number' then
        return res
    end
    local it = xPlayer.getInventoryItem(item)
    return (it and it.count) or 0
end

local function getTotalAndSingleItem(src, xPlayer, items)
    local total = 0
    local single = nil
    for _, name in ipairs(items) do
        local c = getCount(src, xPlayer, name)
        if c > 0 then
            total = total + c
            if not single then single = name end
        end
    end
    return total, single
end

local function pickFish(hookTier)
    hookTier = tonumber(hookTier) or 1
    if hookTier < 1 then hookTier = 1 end
    if hookTier > 3 then hookTier = 3 end

    local pool = FishPoolByHookTier[hookTier] or FishPoolByHookTier[1]
    local total = 0
    for _, f in ipairs(pool) do total = total + (f.weight or 1) end

    local rnd = math.random() * total
    for _, f in ipairs(pool) do
        rnd = rnd - (f.weight or 1)
        if rnd <= 0 then return f end
    end
    return pool[1]
end

local function completeNotify(src, title)
    notify(src, ('~g~Quête terminée :~s~ %s'):format(title))
end

-- Appelé quand le joueur commence à pêcher pour la 1ère fois
local function onFirstCast(src)
    ensureQuestCache(src, function(cache)
        if not cache then return end
        local identifier = getIdentifier(src)
        if not identifier then return end

        local key = 'first'
        local def = QuestDefs[key]
        local st = cache.quests[key]

        local wasComplete = (st.progress or 0) >= def.target
        if not wasComplete then
            st.progress = def.target
            -- claimed reste false => claim manuel à l’UI
            saveQuestRow(identifier, key, st) -- ✅ persiste après restart
            completeNotify(src, def.title)
            pushQuestToClient(src, key, st)
        end
    end)
end

local function onFishCaught(src, fishItem, zoneIndex)
    ensureQuestCache(src, function(cache)
        if not cache then return end
        local identifier = getIdentifier(src)
        if not identifier then return end

        -- beginner: +1 poisson
        do
            local key = 'beginner'
            local def = QuestDefs[key]
            local st = cache.quests[key]
            local before = st.progress or 0

            if before < def.target then
                st.progress = math.min(def.target, before + 1)
                saveQuestRow(identifier, key, st) -- ✅ persiste

                if before < def.target and st.progress >= def.target then
                    completeNotify(src, def.title)
                end

                pushQuestToClient(src, key, st)
            end
        end

        -- shark quest: si requin
        if fishItem == 'fish_shark' then
            do
                local key = 'shark'
                local def = QuestDefs[key]
                local st = cache.quests[key]
                local before = st.progress or 0

                if before < def.target then
                    st.progress = def.target
                    saveQuestRow(identifier, key, st)
                    completeNotify(src, def.title)
                    pushQuestToClient(src, key, st)
                end
            end

            -- legendary: on considère requin comme rare
            do
                local key = 'legendary'
                local def = QuestDefs[key]
                local st = cache.quests[key]
                local before = st.progress or 0

                if before < def.target then
                    st.progress = math.min(def.target, before + 1)
                    saveQuestRow(identifier, key, st)

                    if before < def.target and st.progress >= def.target then
                        completeNotify(src, def.title)
                    end

                    pushQuestToClient(src, key, st)
                end
            end
        end

        -- DAILY progression (exemple simple: +1 par poisson)
        local daily = cache.daily
        local dailyDef = DailyDefs[daily.quest_id]
        if dailyDef and not daily.claimed then
            local before = daily.progress or 0
            if before < dailyDef.target then
                daily.progress = math.min(dailyDef.target, before + 1)
                saveDailyRow(identifier, daily)

                if before < dailyDef.target and daily.progress >= dailyDef.target then
                    notify(src, ('~g~Quête quotidienne terminée :~s~ %s'):format(dailyDef.title))
                end

                pushDailyToClient(src, daily)
            end
        end
    end)
end

RegisterNetEvent('peche:tryStartFishing', function(zoneIndex)
    local src = source
    local xPlayer = ESX.GetPlayerFromId(src)
    if not xPlayer then return end

    zoneIndex = tonumber(zoneIndex) or 1
    if not FishingZonesServer[zoneIndex] then
        notify(src, '~r~Zone invalide.')
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end

    -- cleanup session expirée
    local existing = FishingSessions[src]
    if existing and nowMs() > (existing.expiresAt or 0) then
        FishingSessions[src] = nil
    end

    -- cooldown
    local t = nowMs()
    if FishingCooldown[src] and (t - FishingCooldown[src]) < 1500 then
        notify(src, '~y~Doucement...')
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end
    FishingCooldown[src] = t

    if FishingSessions[src] then
        notify(src, '~y~Vous pêchez déjà.')
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end

    -- 1 seule canne
    local rodTotal, rodItem = getTotalAndSingleItem(src, xPlayer, RodItems)
    if rodTotal <= 0 then
        notify(src, "~r~Vous n'avez pas de canne à pêche.")
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end
    if rodTotal > 1 then
        notify(src, "~r~Vous avez plusieurs cannes sur vous. Gardez-en une seule.")
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end
    local rodTier = RodTiers[rodItem] or 1

    -- 1 seul hameçon (quantité totale = 1)
    local hookTotal, hookItem = getTotalAndSingleItem(src, xPlayer, HookItems)
    if hookTotal <= 0 then
        notify(src, "~r~Vous n'avez pas d'hameçon.")
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end
    if hookTotal > 1 then
        notify(src, "~r~Vous devez avoir 1 seul hameçon sur vous (déposez les autres).")
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end
    if not hookItem or not HookTiers[hookItem] then
        notify(src, "~r~Hameçon invalide.")
        TriggerClientEvent('peche:fishingDenied', src)
        return
    end

    -- Quête "Premier lancer"
    onFirstCast(src)

    local hookTier = HookTiers[hookItem]
    local hasRadar = (getCount(src, xPlayer, 'fish_radar') or 0) > 0

    local fish = pickFish(hookTier)

    local waitMin, waitMax = 4500, 11000
    if hasRadar then
        waitMin, waitMax = 3000, 8000
    end

    local biteWindow = 1400 - (fish.diff * 90)
    if rodTier >= 3 then biteWindow = biteWindow + 120 end
    biteWindow = math.max(650, biteWindow)

    local greenSize = ({ [1] = 0.22, [2] = 0.28, [3] = 0.34 })[rodTier] or 0.22
    local greenMin, greenMax = 0.5 - greenSize / 2, 0.5 + greenSize / 2

    local sessionId = tostring(math.random(100000, 999999)) .. tostring(os.time())

    FishingSessions[src] = {
        sessionId = sessionId,
        zoneIndex = zoneIndex,
        fish = fish,
        createdAt = t,
        expiresAt = t + 120000
    }

    TriggerClientEvent('peche:fishingSession', src, {
        sessionId = sessionId,
        zoneIndex = zoneIndex,

        waitMinMs = waitMin,
        waitMaxMs = waitMax,
        biteWindowMs = biteWindow,

        maxFightMs = 9000 + (fish.diff * 800),
        greenMin = greenMin,
        greenMax = greenMax,

        pullStrength = 0.10 + (fish.diff * 0.05),
        reelStrength = 0.35 + (rodTier * 0.07),
        slackStrength = 0.45 + (rodTier * 0.06),

        progressGain = 0.18 - (fish.diff * 0.015),
        progressLoss = 0.22 + (fish.diff * 0.02),
    })
end)

RegisterNetEvent('peche:cancelFishing', function(sessionId)
    local src = source
    local s = FishingSessions[src]
    if not s then return end

    if sessionId == 'all' or sessionId == nil or sessionId == false then
        FishingSessions[src] = nil
        return
    end

    if tostring(sessionId) ~= tostring(s.sessionId) then return end
    FishingSessions[src] = nil
end)

RegisterNetEvent('peche:finishFishing', function(sessionId, success)
    local src = source
    local xPlayer = ESX.GetPlayerFromId(src)
    if not xPlayer then return end

    local s = FishingSessions[src]
    if not s then return end
    if tostring(sessionId) ~= tostring(s.sessionId) then return end

    local t = nowMs()
    if t > (s.expiresAt or 0) then
        FishingSessions[src] = nil
        notify(src, '~r~Session expirée.')
        return
    end

    if (t - (s.createdAt or t)) < 2500 then
        FishingSessions[src] = nil
        notify(src, '~r~Action invalide.')
        return
    end

    FishingSessions[src] = nil

    if not success then
        notify(src, '~y~Aucune prise.')
        return
    end

    local fish = s.fish
    xPlayer.addInventoryItem(fish.item, 1)
    addPoints(src, fish.pts)

    notify(src, ('~g~Vous avez attrapé : ~y~%s~s~  (~g~+%d PTS~s~)'):format(fish.label, fish.pts))

    -- Quêtes
    onFishCaught(src, fish, s.zoneIndex)
end)

AddEventHandler('playerDropped', function()
    local src = source
    local identifier = SourceIdentifier[src]
    SourceIdentifier[src] = nil

    FishingSessions[src] = nil
    FishingCooldown[src] = nil

    -- save points immédiat
    if identifier then
        local pts = PointsCache[identifier]
        if pts ~= nil then
            exports.oxmysql:execute(
                'INSERT INTO peche_points (identifier, points) VALUES (?, ?) ON DUPLICATE KEY UPDATE points = VALUES(points)',
                { identifier, pts }
            )
        end
        -- force save quêtes
        local cache = QuestCache[identifier]
        if cache then
            QuestSavePending[identifier] = nil
            for key, st in pairs(cache.quests) do
                exports.oxmysql:execute(
                    'INSERT INTO peche_quests (identifier, quest_key, progress, claimed) VALUES (?, ?, ?, ?) ' ..
                    'ON DUPLICATE KEY UPDATE progress = VALUES(progress), claimed = VALUES(claimed)',
                    { identifier, key, st.progress or 0, st.claimed and 1 or 0 }
                )
            end
            local d = cache.daily
            if d then
                exports.oxmysql:execute(
                    'INSERT INTO peche_daily (identifier, date_key, quest_id, progress, claimed, meta) VALUES (?, ?, ?, ?, ?, ?) ' ..
                    'ON DUPLICATE KEY UPDATE quest_id=VALUES(quest_id), progress=VALUES(progress), claimed=VALUES(claimed), meta=VALUES(meta)',
                    { identifier, d.date_key, d.quest_id, d.progress or 0, d.claimed and 1 or 0, d.metaTbl and json.encode(d.metaTbl) or nil }
                )
            end
        end
    end
end)

-- =====================================================
-- SAUVEGARDE IMMEDIATE (ANTI RECLAIM AU RESTART)
-- =====================================================
local QuestCache = QuestCache or {} -- garde si tu l'avais déjà

local function saveQuestRow(identifier, key, st)
    exports.oxmysql:execute(
        'INSERT INTO peche_quests (identifier, quest_key, progress, claimed) VALUES (?, ?, ?, ?) ' ..
        'ON DUPLICATE KEY UPDATE progress = GREATEST(progress, VALUES(progress)), claimed = VALUES(claimed)',
        { identifier, key, st.progress or 0, st.claimed and 1 or 0 }
    )
end

local function saveDailyRow(identifier, d)
    exports.oxmysql:execute(
        'INSERT INTO peche_daily (identifier, date_key, quest_id, progress, claimed, meta) VALUES (?, ?, ?, ?, ?, ?) ' ..
        'ON DUPLICATE KEY UPDATE quest_id=VALUES(quest_id), progress=VALUES(progress), claimed=VALUES(claimed), meta=VALUES(meta)',
        { identifier, d.date_key, d.quest_id, d.progress or 0, d.claimed and 1 or 0, d.metaTbl and json.encode(d.metaTbl) or nil }
    )
end

-- =====================================================
-- CLAIM RECOMPENSE QUETE (UI -> serveur)
-- =====================================================
RegisterNetEvent('peche:claimQuest', function(key)
    local src = source
    if not isNearQuestPed(src) then
        notify(src, "~r~Vous devez être au pêcher pour récupérer les récompenses.")
        return
    end

    ensureQuestCache(src, function(cache)
        if not cache then return end

        local def = QuestDefs[key]
        if not def then
            notify(src, '~r~Quête inconnue.')
            return
        end

        local identifier = getIdentifier(src)
        if not identifier then return end

        -- Source de vérité = BDD
        exports.oxmysql:single(
            'SELECT progress, claimed FROM peche_quests WHERE identifier = ? AND quest_key = ?',
            { identifier, key },
            function(row)
                local progressDb = row and (tonumber(row.progress) or 0) or 0
                local claimedDb  = row and (tonumber(row.claimed) or 0) or 0

                if claimedDb == 1 then
                    cache.quests[key].claimed = true
                    cache.quests[key].progress = progressDb
                    notify(src, '~y~Récompense déjà récupérée.')
                    pushQuestToClient(src, key, cache.quests[key])
                    return
                end

                if progressDb < def.target then
                    cache.quests[key].claimed = false
                    cache.quests[key].progress = progressDb
                    notify(src, '~r~Quête pas terminée.')
                    pushQuestToClient(src, key, cache.quests[key])
                    return
                end

                -- verrouille en BDD puis récompense
                exports.oxmysql:execute(
                    'UPDATE peche_quests SET claimed = 1 WHERE identifier = ? AND quest_key = ? AND claimed = 0',
                    { identifier, key },
                    function()
                        cache.quests[key].claimed = true
                        cache.quests[key].progress = progressDb
                        giveRewards(src, def.rewards)
                        notify(src, '~g~Récompense récupérée !')
                        pushQuestToClient(src, key, cache.quests[key])
                    end
                )
            end
        )
    end)
end)

-- =====================================================
-- CLAIM RECOMPENSE DAILY (UI -> serveur)
-- =====================================================
RegisterNetEvent('peche:claimDaily', function()
    local src = source
    if not isNearQuestPed(src) then
        notify(src, "~r~Vous devez être au pêcher pour récupérer les récompenses.")
        return
    end

    ensureQuestCache(src, function(cache)
        if not cache or not cache.daily then return end

        local identifier = getIdentifier(src)
        if not identifier then return end

        local daily = cache.daily
        local def = DailyDefs[daily.quest_id]
        if not def then return end

        exports.oxmysql:single(
            'SELECT progress, claimed FROM peche_daily WHERE identifier = ? AND date_key = ?',
            { identifier, daily.date_key },
            function(row)
                local progressDb = row and (tonumber(row.progress) or 0) or 0
                local claimedDb  = row and (tonumber(row.claimed) or 0) or 0

                if claimedDb == 1 then
                    daily.claimed = true
                    daily.progress = progressDb
                    notify(src, '~y~Récompense déjà récupérée.')
                    pushDailyToClient(src, daily)
                    return
                end

                if progressDb < def.target then
                    daily.claimed = false
                    daily.progress = progressDb
                    notify(src, '~r~Quête quotidienne pas terminée.')
                    pushDailyToClient(src, daily)
                    return
                end

                exports.oxmysql:execute(
                    'UPDATE peche_daily SET claimed = 1 WHERE identifier = ? AND date_key = ? AND claimed = 0',
                    { identifier, daily.date_key },
                    function()
                        daily.claimed = true
                        daily.progress = progressDb
                        giveRewards(src, def.rewards)
                        notify(src, '~g~Récompense quotidienne récupérée !')
                        pushDailyToClient(src, daily)
                    end
                )
            end
        )
    end)
end)

-- =====================================================
-- FLUSH AU STOP DE LA RESSOURCE (sécurité)
-- =====================================================
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end

    -- Flush quêtes + daily
    if QuestCache then
        for identifier, cache in pairs(QuestCache) do
            if cache.quests then
                for key, st in pairs(cache.quests) do
                    saveQuestRow(identifier, key, st)
                end
            end

            if cache.daily then
                saveDailyRow(identifier, cache.daily)
            end
        end
    end

    -- Flush points (si tu utilises PointsCache)
    if PointsCache then
        for identifier, pts in pairs(PointsCache) do
            exports.oxmysql:execute(
                'INSERT INTO peche_points (identifier, points) VALUES (?, ?) ON DUPLICATE KEY UPDATE points = VALUES(points)',
                { identifier, pts or 0 }
            )
        end
    end
end)