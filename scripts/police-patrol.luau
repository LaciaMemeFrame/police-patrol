-- Police Patrol (прототип v0.6) для VISE / larp-more-better / GTA VI 1.0.2.1
-- Клавиатура: F3 — смена, E — задержать, Q — штраф.
-- Геймпад: LB/L1 + D-Pad вниз — смена, LB/L1 + D-Pad влево — задержать, LB/L1 + D-Pad вверх — штраф.
-- NPC после выполнения не исчезают: играют анимацию, говорят реплику и отпускаются в мир.

local WorldNav = require("world_nav")
local NpcDirector = require("npc_director")

local KEY_SHIFT = "F3"   -- F7 занят видом от 1-го лица
local KEY_ARREST = "E"
local KEY_FINE = "Q"

local GPS_SLOT = 3
local CALL_MIN_DIST = 110.0
local CALL_MAX_DIST = 230.0
local ONSITE_RADIUS = 45.0
local FLEE_TRIGGER_DIST = 14.0
local ARREST_RADIUS = 4.0
local ARREST_RADIUS_RUNNER = 5.5
local CALL_TIMEOUT_S = 300.0
local COOLDOWN_S = 6.0
local RELEASE_DELAY_S = 5.0
local WALLET_PATHSET = 0x96F2DE61 -- PATHSET_PLAYER_CURRENCY
local SUBTITLE_MS = 2600

local SUSPECT_MODELS = {
    "a_m_o_aa_tourist_mixed_mixed_high_00",
    "a_m_o_aa_retireebeachlocal_casual_mixed_mid_00",
    "a_f_o_aa_tourist_mixed_mixed_high_00",
    "a_f_o_aa_retireebeachlocal_casual_mixed_mid_00",
}

local RANKS = {
    { xp = 0, name = "Кадет" },
    { xp = 300, name = "Офицер" },
    { xp = 800, name = "Сержант" },
    { xp = 1500, name = "Лейтенант" },
    { xp = 2500, name = "Капитан" },
}

local CALLS = {
    {
        kind = "suspicious",
        title = "Подозрительный гражданин",
        desc = "Проверьте подозрительного человека.",
        reward_arrest = 300,
        reward_fine = 150,
        xp_arrest = 55,
        xp_fine = 25,
        flee = false,
    },
    {
        kind = "fight",
        title = "Драка на улице",
        desc = "Задержите зачинщика или выпишите штраф.",
        reward_arrest = 450,
        reward_fine = 200,
        xp_arrest = 70,
        xp_fine = 30,
        flee = false,
        victim = true,
    },
    {
        kind = "runner",
        title = "Подозреваемый скрывается",
        desc = "Подойдите ближе — он может побежать. Догоните и задержите.",
        reward_arrest = 500,
        reward_fine = 200,
        xp_arrest = 85,
        xp_fine = 25,
        flee = true,
    },
    {
        kind = "theft",
        title = "Кража на улице",
        desc = "Подозреваемый украл сумку. Задержите его или выпишите штраф.",
        reward_arrest = 400,
        reward_fine = 180,
        xp_arrest = 65,
        xp_fine = 28,
        flee = false,
        victim = true,
    },
}

local ARREST_LINES = {
    { text = "Ладно, офицер, я сдаюсь!", voice = "arrest_1" },
    { text = "Я всё объясню, только не надевайте наручники!", voice = "arrest_2" },
    { text = "Это недоразумение, отпустите меня!", voice = "arrest_3" },
    { text = "Не трогайте меня! У меня есть права!", voice = "arrest_4" },
}
local FINE_LINES = {
    { text = "Ладно, вот штраф. Отпустите уже.", voice = "fine_1" },
    { text = "Я больше не буду, честное слово.", voice = "fine_2" },
    { text = "Ладно, ладно, держите штраф.", voice = "fine_3" },
}
local FLEE_LINES = {
    { text = "Попробуй догони!", voice = "flee_1" },
}
local FIGHT_LINES = {
    { text = "Он сам начал, офицер!", voice = "fight_1" },
    { text = "Он первый начал, я защищался!", voice = "suspect_fight_2" },
}
local THEFT_LINES = {
    { text = "Я ничего не брал, это ошибка!", voice = "suspect_steal_1" },
    { text = "Ладно, забирайте, только не стреляйте!", voice = "suspect_steal_2" },
}
local APPROACH_LINES = {
    { text = "Что вам нужно, офицер?", voice = "approach_1" },
    { text = "Я ничего не нарушал!", voice = "approach_2" },
    { text = "У меня всё в порядке с документами.", voice = "approach_3" },
}
local VICTIM_FIGHT_LINES = {
    { text = "Офицер, помогите! Он на меня напал!", voice = "victim_f1" },
}
local VICTIM_THEFT_LINES = {
    { text = "Офицер, он украл у меня сумку!", voice = "victim_m1" },
}
local VICTIM_THANKS_F = { text = "Спасибо, офицер! Вы вовремя.", voice = "victim_f2" }
local VICTIM_THANKS_M = { text = "Спасибо, офицер, вы его поймали.", voice = "victim_m2" }
local DISPATCH_BY_KIND = {
    suspicious = { text = "Внимание, патрульный экипаж. Подозрительный гражданин. Следуйте к метке.", voice = "dispatch_suspicious" },
    fight = { text = "Внимание, патрульный экипаж. Драка на улице. Следуйте к метке.", voice = "dispatch_fight" },
    runner = { text = "Внимание, патрульный экипаж. Подозреваемый скрывается. Следуйте к метке.", voice = "dispatch_runner" },
    theft = { text = "Внимание, патрульный экипаж. Кража на улице. Следуйте к метке.", voice = "dispatch_theft" },
}
local ONSITE_LINE = { text = "Вы на месте. Осмотритесь и проверьте подозреваемого.", voice = "dispatch_onscene" }
local CANCEL_LINE = { text = "Вызов отменён. Продолжайте патрулирование.", voice = "dispatch_cancel" }
local SHIFT_START_LINE = { text = "Смена принята. Удачного патрулирования, офицер.", voice = "shift_start" }
local SHIFT_END_LINE = { text = "Смена окончена. Конец связи.", voice = "shift_end" }

local function rnd_range(a, b)
    return a + math.random() * (b - a)
end

local DIRECTIONS = {
    "к северу",
    "к северо-востоку",
    "к востоку",
    "к юго-востоку",
    "к югу",
    "к юго-западу",
    "к западу",
    "к северо-западу",
}

local function dir_phrase(dx, dy)
    local ang = math.deg(math.atan2(dx, dy))
    if ang < 0 then ang += 360.0 end
    local idx = math.floor((ang + 22.5) / 45.0) % 8 + 1
    return DIRECTIONS[idx]
end

local clock_ms = 0.0
local function now_ms()
    return clock_ms
end

local stats = { calls = 0, arrested = 0, fined = 0, earned = 0, xp = 0 }
do
    local ok, saved = pcall(function()
        return vise.storage.get("stats")
    end)
    if ok and type(saved) == "table" then
        for k in pairs(stats) do
            if type(saved[k]) == "number" then
                stats[k] = saved[k]
            end
        end
    end
end

local function save_stats()
    pcall(function()
        vise.storage.set("stats", stats)
    end)
end

local function rank_for(xp)
    local name = RANKS[1].name
    local next_xp = nil
    for i = 1, #RANKS do
        if xp >= RANKS[i].xp then
            name = RANKS[i].name
            next_xp = RANKS[i + 1] and RANKS[i + 1].xp or nil
        end
    end
    return name, next_xp
end

local function notice(kind, text)
    if vise.gameui and vise.gameui.notice then
        pcall(vise.gameui.notice, kind or "tip", "Полицейский патруль", text, nil, 2)
    end
end

local function say_line(line)
    if type(line) ~= "table" then
        return
    end
    if type(vise.subtitle) == "table" and vise.subtitle.show then
        pcall(vise.subtitle.show, line.text, SUBTITLE_MS)
    else
        notice("tip", line.text)
    end
    if line.voice then
        pcall(function()
            vise.audio.play("police_voice/" .. line.voice .. ".opus")
        end)
    end
end

local function say(lines)
    if type(lines) ~= "table" or #lines == 0 then
        return
    end
    say_line(lines[math.random(1, #lines)])
end

local blips = WorldNav.BlipTracker.new()
local cast = NpcDirector.Director.new({ default_cleanup_mode = "release" })

local shift_active = false
local call = nil
local cooldown_until = 0
local cleanup_due = nil
local cleanup_handles = nil
local toast_text = nil
local toast_until = 0
local shift_stats = { calls = 0, arrested = 0, fined = 0, earned = 0 }
local pending_line = nil
local pending_at = 0

local hud_dist = nil
local hud_time_left = nil
local hud_near = false
local hud_suspect_dist = nil
local hud_in_vehicle = false

-- геймпад
local pad_connected = false
local pad_kind = "none"
local pad_lb = "LB"

local nodeBuf = buffer.create(16)
local angleBuf = buffer.create(16)
local safeBuf = buffer.create(16)

local function key_just(key)
    if type(vise) ~= "table" or type(vise.input) ~= "table" then
        return false
    end
    local ok, v = pcall(vise.input.just_pressed, key)
    return ok and v == true
end

local function pad_just(btn)
    if not pad_connected then return false end
    local ok, v = pcall(vise.input.pad_just_pressed, btn)
    return ok and v == true
end

local function pad_down(btn)
    if not pad_connected then return false end
    local ok, v = pcall(vise.input.pad_is_down, btn)
    return ok and v == true
end

local function refresh_pad()
    local ok, conn = pcall(function() return vise.input.pad_connected() end)
    if ok and conn == true then
        pad_connected = true
        local ok_t, t = pcall(function() return vise.input.pad_type() end)
        if ok_t and type(t) == "string" then
            pad_kind = t
        else
            pad_kind = "generic"
        end
        if pad_kind == "dualsense" or pad_kind == "dualshock" then
            pad_lb = "L1"
        else
            pad_lb = "LB"
        end
    else
        pad_connected = false
        pad_kind = "none"
        pad_lb = "LB"
    end
end

local function pad_shift_pressed()
    return pad_down("LB") and pad_just("DPAD_DOWN")
end
local function pad_arrest_pressed()
    return pad_down("LB") and pad_just("DPAD_LEFT")
end
local function pad_fine_pressed()
    return pad_down("LB") and pad_just("DPAD_UP")
end

local function show_toast(text, seconds)
    toast_text = text
    toast_until = now_ms() + seconds * 1000.0
end

local function native_call(name, sig, ...)
    return pcall(vise.native.call, name, sig, ...)
end

local function read_vec(buf)
    local x, y, z = buffer.readf32(buf, 0), buffer.readf32(buf, 4), buffer.readf32(buf, 8)
    if math.abs(x) < 32768 and math.abs(y) < 32768 and math.abs(z) < 2700 then
        return { x = x, y = y, z = z }
    end
    return nil
end

-- Найти точку у дороги/тротуара на расстоянии от игрока.
local function find_call_spot(px, py, pz)
    if not vise.native.available() then
        return nil
    end
    for _ = 1, 14 do
        local a = math.random() * math.pi * 2.0
        local radius = rnd_range(CALL_MIN_DIST, CALL_MAX_DIST)
        local tx, ty = px + math.cos(a) * radius, py + math.sin(a) * radius
        local ok_node, ok = native_call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,i32->b", tx, ty, pz, nodeBuf, angleBuf, 0)
        if ok_node and ok then
            local node = read_vec(nodeBuf)
            if node and math.abs(node.z - pz) < 45.0 then
                local ok_safe, found = native_call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", node.x, node.y, node.z, true, safeBuf, 0)
                if ok_safe and found then
                    local safe = read_vec(safeBuf)
                    if safe then
                        return safe
                    end
                end
                return node
            end
        end
    end
    return nil
end

-- Отпустить подозреваемых в мир (не удалять! на 1.0.2.1 удалённые хендлы могут фаултить).
local function release_suspects(handles)
    if not handles then return end
    for _, h in ipairs(handles) do
        pcall(cast.release, cast, h)
    end
end

local function finish_call(release_now, delay_s)
    pending_line = nil
    if call then
        local handles = {}
        for _, h in ipairs(call.suspects) do
            handles[#handles + 1] = h
        end
        if call.victims then
            for _, h in ipairs(call.victims) do
                handles[#handles + 1] = h
            end
        end
        if release_now then
            release_suspects(handles)
        else
            cleanup_handles = handles
            cleanup_due = now_ms() + (delay_s or RELEASE_DELAY_S) * 1000.0
        end
    end
    if blips then
        pcall(blips.cleanup, blips)
    end
    call = nil
    hud_dist = nil
    hud_time_left = nil
    hud_near = false
    hud_suspect_dist = nil
    hud_in_vehicle = false
end

local function play_hands_up(ped, ms)
    if ped == nil then return end
    pcall(NpcDirector.clear_tasks, ped, true)
    local ok_p, player = native_call("PLAYER::PLAYER_PED_ID", "->h")
    local facing = if ok_p then player else ped
    native_call("TASK::TASK_HANDS_UP", "h,i32,h,i32,i32->", ped, ms, facing, 0, 0)
end

local function pay_and_reward(arrested, near_handle)
    if not call then return end
    local def = call.def
    local cash = if arrested then def.reward_arrest else def.reward_fine
    local xp = if arrested then def.xp_arrest else def.xp_fine
    stats.calls += 1
    stats.earned += cash
    stats.xp += xp
    shift_stats.calls += 1
    shift_stats.earned += cash
    if arrested then
        stats.arrested += 1
        shift_stats.arrested += 1
    else
        stats.fined += 1
        shift_stats.fined += 1
    end

    -- Анимация и реплика
    if arrested then
        for _, h in ipairs(call.suspects) do
            play_hands_up(h, 9000)
        end
        say(ARREST_LINES)
    else
        play_hands_up(near_handle, 3500)
        say(FINE_LINES)
    end
    if def.victim and call.victims and #call.victims > 0 then
        pending_line = if def.kind == "theft" then VICTIM_THANKS_M else VICTIM_THANKS_F
        pending_at = now_ms() + 2800.0
    end

    local paid = false
    if vise.native.available() and vise.native.resolve("VISE::_ADD_CASH") ~= nil then
        local ok, balance = native_call("VISE::_ADD_CASH", "u32,i64->i64", WALLET_PATHSET, cash)
        if ok and type(balance) == "number" and balance >= 0 then
            paid = true
        end
    end

    save_stats()
    local msg
    if arrested then
        msg = string.format("Задержан! +$%d, +%d XP", cash, xp)
    else
        msg = string.format("Штраф выписан: +$%d, +%d XP", cash, xp)
    end
    if not paid then
        msg = msg .. " (кошелёк не ответил)"
    end
    notice("tip", def.title .. ": " .. msg)
    show_toast(msg, 6.0)
    vise.log(string.format("[police] resolved kind=%s arrest=%s cash=%d xp=%d total_calls=%d", def.kind, tostring(arrested), cash, xp, stats.calls))
    finish_call(false, RELEASE_DELAY_S)
    cooldown_until = now_ms() + COOLDOWN_S * 1000.0
end

local function attach_suspect_blip(ped, def)
    if not call then return end
    pcall(blips.cleanup, blips)
    local color = if def.flee then WorldNav.COLORS.RED else WorldNav.COLORS.YELLOW
    local ok = blips:add_entity_blip(ped, {
        color = color,
        scale = 1.15,
        gps_slot = GPS_SLOT,
        gps_color = WorldNav.COLORS.OBJECTIVE,
    })
    if ok == nil then
        blips:add_coord_blip(call.x, call.y, call.z, {
            color = color,
            scale = 1.15,
            gps_slot = GPS_SLOT,
            gps_color = WorldNav.COLORS.OBJECTIVE,
        })
    end
end

local function player_wanted()
    local ok_p, ped = native_call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok_p or not vise.native.handle_valid(ped) then
        return 0
    end
    local ok, lvl = native_call("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
    if ok and type(lvl) == "number" then
        return lvl
    end
    return 0
end

local function player_in_vehicle()
    local ok_p, ped = native_call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok_p or not vise.native.handle_valid(ped) then
        return false
    end
    local ok, veh = native_call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not ok then
        return false
    end
    if type(veh) ~= "string" or not vise.native.handle_valid(veh) then
        return false
    end
    local ok_e, exists = native_call("ENTITY::DOES_ENTITY_EXIST", "h->b", veh)
    return ok_e and exists == true
end

local function stop_and_face(ped, player_ped)
    pcall(NpcDirector.clear_tasks, ped, true)
    native_call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", ped, player_ped, 3000, 0.0, 0.0, 0.0)
end

local function dispatch_call()
    if not shift_active or call ~= nil then
        return
    end
    local ok_pos, px, py, pz = WorldNav.player_coords()
    if not ok_pos then
        return
    end
    local spot = find_call_spot(px, py, pz)
    if not spot then
        show_toast("Диспетчер: нет места вызова рядом, пробуем ещё раз…", 3.0)
        cooldown_until = now_ms() + 4000.0
        return
    end
    local def = CALLS[math.random(1, #CALLS)]
    local model = SUSPECT_MODELS[math.random(1, #SUSPECT_MODELS)]
    local heading = WorldNav.heading_between(spot.x, spot.y, px, py)
    local suspect_count = if def.kind == "fight" then 2 else 1
    local c = {
        def = def,
        x = spot.x,
        y = spot.y,
        z = spot.z,
        state = "enroute",
        started_ms = now_ms(),
        suspects = {},
        victims = {},
        pending = suspect_count,
        fleeing = false,
        line_played = false,
        approached = false,
    }
    call = c
    blips:add_coord_blip(spot.x, spot.y, spot.z, {
        color = if def.flee then WorldNav.COLORS.RED else WorldNav.COLORS.YELLOW,
        scale = 1.15,
        gps_slot = GPS_SLOT,
        gps_color = WorldNav.COLORS.OBJECTIVE,
    })
    for i = 1, suspect_count do
        local ox = rnd_range(-2.5, 2.5)
        local oy = rnd_range(-2.5, 2.5)
        local m = model
        if i > 1 then
            m = SUSPECT_MODELS[(i % #SUSPECT_MODELS) + 1]
        end
        cast:spawn_async({
            model = m,
            x = spot.x + ox,
            y = spot.y + oy,
            z = spot.z,
            heading = heading,
            snap_ground = true,
            block_non_temp_events = false,
            behavior = "wander",
            wander_radius = 3.0,
            tag = "suspect",
        }, function(ped, err)
            if ped ~= nil then
                c.pending = math.max(0, c.pending - 1)
                c.suspects[#c.suspects + 1] = ped
                pcall(function()
                    vise.native.call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
                end)
                if call == c and #c.suspects == 1 then
                    attach_suspect_blip(ped, def)
                end
                if call == c and c.fleeing then
                    NpcDirector.set_flee_from_player(ped)
                end
                vise.log(string.format("[police] suspect spawned kind=%s", def.kind))
            else
                c.pending = math.max(0, c.pending - 1)
                vise.log("[police] suspect spawn failed: " .. tostring(err))
            end
        end)
    end
    if def.victim then
        local vmodel = SUSPECT_MODELS[math.random(1, #SUSPECT_MODELS)]
        local vx = spot.x + rnd_range(2.0, 4.0)
        local vy = spot.y + rnd_range(1.0, 3.0)
        cast:spawn_async({
            model = vmodel,
            x = vx,
            y = vy,
            z = spot.z,
            heading = WorldNav.heading_between(vx, vy, spot.x, spot.y),
            snap_ground = true,
            block_non_temp_events = false,
            behavior = "wander",
            wander_radius = 2.0,
            tag = "victim",
        }, function(ped, err)
            if ped ~= nil then
                c.victims[#c.victims + 1] = ped
                vise.log(string.format("[police] victim spawned kind=%s", def.kind))
            else
                vise.log("[police] victim spawn failed: " .. tostring(err))
            end
        end)
    end
    local dist = WorldNav.dist2d(px, py, spot.x, spot.y)
    local dp = dir_phrase(spot.x - px, spot.y - py)
    show_toast(string.format("Диспетчер: %s — %.0f м %s", def.title, dist, dp), 6.0)
    notice("tip", "Новый вызов: " .. def.title)
    say_line(DISPATCH_BY_KIND[def.kind] or DISPATCH_BY_KIND.suspicious)
    vise.log(string.format("[police] dispatched kind=%s at %.0f, %.0f, %.0f", def.kind, spot.x, spot.y, spot.z))
end

local function start_shift()
    if shift_active then
        return
    end
    if player_wanted() > 0 then
        show_toast("Сначала скройтесь от полиции — вы в розыске", 3.0)
        return
    end
    shift_active = true
    shift_stats = { calls = 0, arrested = 0, fined = 0, earned = 0 }
    cooldown_until = now_ms() + 1500.0
    notice("tip", "Смена начата. Диспетчер на связи.")
    show_toast("Смена начата — ожидайте вызов", 4.0)
    say_line(SHIFT_START_LINE)
    vise.log("[police] shift started")
    dispatch_call()
end

local function end_shift()
    if not shift_active then
        return
    end
    shift_active = false
    finish_call(true)
    cleanup_handles = nil
    cleanup_due = nil
    local summary = string.format("Итог смены: вызовов %d • задержано %d • штрафов %d • заработано $%d", shift_stats.calls, shift_stats.arrested, shift_stats.fined, shift_stats.earned)
    notice("tip", summary)
    show_toast(summary, 8.0)
    say_line(SHIFT_END_LINE)
    vise.log(string.format("[police] shift ended calls=%d arrested=%d fined=%d earned=%d", shift_stats.calls, shift_stats.arrested, shift_stats.fined, shift_stats.earned))
end

local function suspect_distances(px, py, pz)
    if call == nil then return nil, false, false, nil end
    local alive_any = false
    local near_any = false
    local nearest = nil
    local nearest_handle = nil
    local lim = if call.def.flee then ARREST_RADIUS_RUNNER else ARREST_RADIUS
    for _, h in ipairs(call.suspects) do
        local exists = false
        local ok_e, e = native_call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
        if ok_e then exists = e == true end
        if exists then
            local ok_d, dead = native_call("ENTITY::IS_ENTITY_DEAD", "h->b", h)
            if ok_d and dead then
                exists = false
            end
        end
        if exists then
            alive_any = true
            local ok_c, sx, sy, sz = native_call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
            if ok_c and type(sx) == "number" then
                local d = math.sqrt((px - sx) ^ 2 + (py - sy) ^ 2 + (pz - sz) ^ 2)
                if nearest == nil or d < nearest then
                    nearest = d
                    nearest_handle = h
                end
                if d <= lim then
                    near_any = true
                end
            end
        end
    end
    return nearest, near_any, alive_any, nearest_handle
end

local function tick_shift(dt)
    local t = now_ms()

    if pending_line ~= nil and t >= pending_at then
        local line = pending_line
        pending_line = nil
        say_line(line)
    end

    if cleanup_due ~= nil and t >= cleanup_due then
        cleanup_due = nil
        if cleanup_handles then
            release_suspects(cleanup_handles)
            cleanup_handles = nil
        end
    end

    if not shift_active then
        hud_dist = nil
        hud_time_left = nil
        hud_near = false
        hud_suspect_dist = nil
        hud_in_vehicle = false
        if key_just(KEY_SHIFT) or pad_shift_pressed() then
            start_shift()
        end
        return
    end

    if key_just(KEY_SHIFT) or pad_shift_pressed() then
        end_shift()
        return
    end

    if call == nil then
        hud_dist = nil
        hud_time_left = nil
        hud_near = false
        hud_suspect_dist = nil
        hud_in_vehicle = false
        if t >= cooldown_until then
            dispatch_call()
        end
        return
    end

    local c = call
    local def = c.def
    local ok_pos, px, py, pz = WorldNav.player_coords()
    if ok_pos then
        hud_dist = WorldNav.dist2d(px, py, c.x, c.y)
        if c.state == "enroute" and hud_dist <= ONSITE_RADIUS then
            c.state = "onscene"
            show_toast("Вы на месте! Подойдите к подозреваемому", 5.0)
            if def.kind == "fight" then
                say(VICTIM_FIGHT_LINES)
            elseif def.kind == "theft" then
                say(VICTIM_THEFT_LINES)
            else
                say_line(ONSITE_LINE)
            end
            vise.log(string.format("[police] onscene kind=%s dist=%.0f", def.kind, hud_dist))
        elseif c.state == "onscene" and hud_dist > ONSITE_RADIUS * 1.8 then
            c.state = "enroute"
        end
    end

    local elapsed_s = math.max(0.0, (t - c.started_ms) / 1000.0)
    hud_time_left = math.max(0, math.floor(CALL_TIMEOUT_S - elapsed_s + 0.5))
    if elapsed_s > CALL_TIMEOUT_S then
        notice("tip", "Диспетчер: вызов отменён (время вышло).")
        say_line(CANCEL_LINE)
        finish_call(true)
        cooldown_until = t + 5000.0
        return
    end

    if c.pending == 0 and #c.suspects == 0 and t - c.started_ms > 8000.0 then
        show_toast("Диспетчер: подозреваемый не появился. Новый вызов…", 3.0)
        finish_call(true)
        cooldown_until = t + 4000.0
        return
    end

    -- Проверка близких подозреваемых и обработка E/Q (или геймпада)
    hud_near = false
    hud_suspect_dist = nil
    if ok_pos and #c.suspects > 0 then
        local nearest, near_any, alive_any, nearest_handle = suspect_distances(px, py, pz)
        hud_suspect_dist = nearest
        hud_near = near_any
        -- Беглец срывается с места, только когда игрок подошёл близко
        if def.flee and c.state == "onscene" and not c.fleeing and nearest ~= nil and nearest <= FLEE_TRIGGER_DIST then
            c.fleeing = true
            for _, h in ipairs(c.suspects) do
                NpcDirector.set_flee_from_player(h)
            end
            show_toast("Подозреваемый побежал! Догоните его (E — задержать)", 5.0)
            notice("tip", "Подозреваемый пытается скрыться!")
            say(FLEE_LINES)
            vise.log(string.format("[police] suspect flees kind=%s dist=%.1f", def.kind, nearest))
        end
        local in_vehicle = player_in_vehicle()
        hud_in_vehicle = in_vehicle
        if near_any and alive_any then
            if not in_vehicle and not c.approached and nearest ~= nil and nearest <= 7.0 then
                c.approached = true
                if def.kind == "fight" and not c.line_played then
                    c.line_played = true
                    say(FIGHT_LINES)
                elseif def.kind == "theft" and not c.line_played then
                    c.line_played = true
                    say(THEFT_LINES)
                elseif not def.flee or not c.fleeing then
                    say(APPROACH_LINES)
                end
                local ok_p, player_ped = native_call("PLAYER::PLAYER_PED_ID", "->h")
                if ok_p and vise.native.handle_valid(player_ped) then
                    for _, h in ipairs(c.suspects) do
                        stop_and_face(h, player_ped)
                    end
                end
            end
            if not in_vehicle then
                if key_just(KEY_ARREST) or pad_arrest_pressed() then
                    pay_and_reward(true, nearest_handle)
                    return
                elseif key_just(KEY_FINE) or pad_fine_pressed() then
                    pay_and_reward(false, nearest_handle)
                    return
                end
            end
        end
    end
end

local function tick_visuals()
    WorldNav.tick()
end

vise.log(string.format("[police-patrol] loaded: %s start/end shift, %s arrest, %s fine", KEY_SHIFT, KEY_ARREST, KEY_FINE))

vise.on_tick(function(dt)
    if type(dt) ~= "number" or dt < 0 then dt = 0 end
    if dt > 0.25 then dt = 0.25 end
    clock_ms += dt * 1000.0
    refresh_pad()
    tick_visuals()
    cast:tick(dt)
    if not vise.native.available() then
        return
    end
    tick_shift(dt)
end)

-- ===================== HUD =====================

local function hud_text(x, y, text, r, g, b, a)
    local alpha = a or 1.0
    vise.ui.draw_text(x + 1.0, y + 1.0, text, 0.0, 0.0, 0.0, 0.82 * alpha)
    vise.ui.draw_text(x, y, text, r, g, b, alpha)
end

local function hud_bold(x, y, text, r, g, b, a)
    local alpha = a or 1.0
    vise.ui.draw_text(x + 1.5, y + 1.5, text, 0.0, 0.0, 0.0, 0.86 * alpha)
    vise.ui.draw_text(x + 0.5, y, text, r, g, b, 0.65 * alpha)
    vise.ui.draw_text(x, y, text, r, g, b, alpha)
end

local function keycap(x, y, label, r, g, b)
    local tw, th = vise.ui.measure_text(label)
    local w = tw + 14.0
    local h = 24.0
    vise.ui.draw_rect(x + 1.0, y + 1.5, w, h, 0.0, 0.0, 0.0, 0.55, 6.0)
    vise.ui.draw_rect(x, y, w, h, 0.12, 0.15, 0.22, 0.98, 6.0)
    vise.ui.draw_rect_outline(x, y, w, h, r, g, b, 0.95, 6.0, 1.5)
    vise.ui.draw_text(x + 7.0, y + (h - th) * 0.5, label, 0.98, 0.99, 1.0, 1.0)
    return w
end

local function pill(x, y, label, r, g, b)
    local tw, th = vise.ui.measure_text(label)
    local w = tw + 16.0
    local h = 22.0
    vise.ui.draw_rect(x, y, w, h, r * 0.22, g * 0.22, b * 0.22, 0.95, 11.0)
    vise.ui.draw_rect_outline(x, y, w, h, r, g, b, 0.85, 11.0, 1.2)
    vise.ui.draw_text(x + 8.0, y + (h - th) * 0.5, label, r, g, b, 1.0)
    return w
end

local function pad_line_text()
    if not pad_connected then
        return nil
    end
    local brand = "геймпад"
    if pad_kind == "xbox" then
        brand = "Xbox"
    elseif pad_kind == "dualsense" or pad_kind == "dualshock" then
        brand = "PlayStation"
    elseif pad_kind == "nintendo" then
        brand = "Nintendo"
    end
    return string.format("%s: %s + D-Pad влево — задержать • %s + вверх — штраф • %s + вниз — смена", brand, pad_lb, pad_lb, pad_lb)
end

local function draw_centered_parts(cx, y, parts)
    local total = 0.0
    local widths = {}
    for i = 1, #parts do
        local tw = vise.ui.measure_text(parts[i].text)
        widths[i] = tw
        total += tw
    end
    local x = cx - total * 0.5
    for i = 1, #parts do
        local p = parts[i]
        hud_text(x, y, p.text, p.r, p.g, p.b, p.a or 1.0)
        x += widths[i]
    end
    return total
end

local function P(text, r, g, b, a)
    return { text = text, r = r, g = g, b = b, a = a or 1.0 }
end

vise.ui.on_hud(function()
    local vw, vh = vise.ui.viewport_size()
    if type(vw) ~= "number" or vw <= 0 then vw = 1920.0 end
    if type(vh) ~= "number" or vh <= 0 then vh = 1080.0 end
    local cx = vw * 0.5
    local base_y = vh - 66.0
    local sub_y = base_y - 22.0
    local pad_y = base_y - 44.0
    local active_call = shift_active and call ~= nil

    if active_call then
        local c = call
        local def = c.def
        local st_text = "● В ПУТИ"
        local st_r, st_g, st_b = 0.35, 0.85, 1.0
        local dist_label = "До метки"
        local dist_val = hud_dist
        if c.state == "onscene" then
            st_text = "● НА МЕСТЕ"
            st_r, st_g, st_b = 1.0, 0.72, 0.25
            if hud_suspect_dist ~= nil then
                dist_label = "До подозреваемого"
                dist_val = hud_suspect_dist
            end
        end
        local dist_str = if dist_val ~= nil then string.format("%.0f м", dist_val) else "-- м"
        local time_str = if hud_time_left ~= nil then string.format("%d с", hud_time_left) else "-- с"
        draw_centered_parts(cx, base_y, {
            P(st_text, st_r, st_g, st_b, 1.0),
            P("   •   ", 0.55, 0.62, 0.75, 0.9),
            P(def.title, 1.0, 0.84, 0.38, 1.0),
            P("   •   ", 0.55, 0.62, 0.75, 0.9),
            P(dist_label .. ": " .. dist_str, 0.92, 0.95, 1.0, 1.0),
            P("   •   ", 0.55, 0.62, 0.75, 0.9),
            P("Осталось: " .. time_str, 0.92, 0.95, 1.0, 1.0),
        })

        if hud_near and hud_in_vehicle then
            draw_centered_parts(cx, sub_y, {
                P("Выйдите из машины, чтобы задержать или выписать штраф", 1.0, 0.86, 0.50, 1.0),
            })
        elseif hud_near then
            draw_centered_parts(cx, sub_y, {
                P("[E]", 0.55, 1.0, 0.62, 1.0),
                P(string.format(" ЗАДЕРЖАТЬ (+$%d)", def.reward_arrest), 0.62, 1.0, 0.68, 1.0),
                P("      ", 1.0, 1.0, 1.0, 1.0),
                P("[Q]", 1.0, 0.82, 0.38, 1.0),
                P(string.format(" ШТРАФ (+$%d)", def.reward_fine), 1.0, 0.88, 0.52, 1.0),
            })
        elseif c.state == "onscene" then
            if def.flee and c.fleeing then
                draw_centered_parts(cx, sub_y, {
                    P("Подозреваемый убегает — догоните его (E рядом ≤ 5 м)", 1.0, 0.62, 0.42, 1.0),
                })
            else
                draw_centered_parts(cx, sub_y, {
                    P("Выйдите из машины и подойдите к подозреваемому (≤ 4 м)", 1.0, 0.86, 0.50, 1.0),
                })
            end
        else
            draw_centered_parts(cx, sub_y, {
                P("Следуйте по GPS к метке на карте", 0.78, 0.90, 1.0, 1.0),
            })
        end
    elseif shift_active then
        draw_centered_parts(cx, base_y, {
            P("● ПАТРУЛИРОВАНИЕ", 0.35, 0.85, 1.0, 1.0),
            P("   •   ", 0.55, 0.62, 0.75, 0.9),
            P("Ожидание вызова…", 0.92, 0.95, 1.0, 1.0),
            P("   •   ", 0.55, 0.62, 0.75, 0.9),
            P("[" .. KEY_SHIFT .. "] завершить смену", 0.72, 0.80, 0.94, 0.95),
        })
    else
        draw_centered_parts(cx, base_y, {
            P("[" .. KEY_SHIFT .. "]", 0.55, 0.82, 1.0, 1.0),
            P("  Начать смену полицейского патруля", 0.95, 0.97, 1.0, 1.0),
        })
        draw_centered_parts(cx, sub_y, {
            P("Диспетчер выдаст вызов • задержание, штрафы, звания", 0.66, 0.74, 0.88, 0.92),
        })
    end

    if pad_connected then
        local pl = pad_line_text()
        draw_centered_parts(cx, pad_y, { P(pl, 0.74, 0.84, 1.0, 0.92) })
    end

    if toast_text ~= nil and now_ms() <= toast_until then
        local toast_y = if pad_connected then pad_y - 26.0 else sub_y - 26.0
        local tw = vise.ui.measure_text(toast_text)
        local x2 = cx - tw * 0.5
        vise.ui.draw_text(x2 + 1.0, toast_y + 1.0, toast_text, 0.0, 0.0, 0.0, 0.85)
        vise.ui.draw_text(x2, toast_y, toast_text, 1.0, 0.86, 0.45, 1.0)
    end
end)

vise.on_unload(function(reason)
    if reason ~= "shutdown" then
        shift_active = false
        call = nil
        pcall(blips.cleanup, blips)
    end
end)
