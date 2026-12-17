-- Police Patrol (прототип v0.3) для VISE / larp-more-better / GTA VI 1.0.2.1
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
}

local ARREST_LINES = {
    { text = "Ладно, офицер, я сдаюсь!", voice = "arrest_1" },
    { text = "Я всё объясню, только не надевайте наручники!", voice = "arrest_2" },
    { text = "Это недоразумение, отпустите меня!", voice = "arrest_3" },
}
local FINE_LINES = {
    { text = "Ладно, вот штраф. Отпустите уже.", voice = "fine_1" },
    { text = "Я больше не буду, честное слово.", voice = "fine_2" },
}
local FLEE_LINES = {
    { text = "Попробуй догони!", voice = "flee_1" },
}
local FIGHT_LINES = {
    { text = "Он сам начал, офицер!", voice = "fight_1" },
}
local DISPATCH_LINES = {
    { text = "Внимание, патрульный экипаж, поступил новый вызов.", voice = "dispatch_1" },
}

local function rnd_range(a, b)
    return a + math.random() * (b - a)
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

local function say(lines)
    if type(lines) ~= "table" or #lines == 0 then
        return
    end
    local line = lines[math.random(1, #lines)]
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

local blips = WorldNav.BlipTracker.new()
local cast = NpcDirector.Director.new({ default_cleanup_mode = "release" })

local shift_active = false
local call = nil
local cooldown_until = 0
local cleanup_due = nil
local cleanup_handles = nil
local toast_text = nil
local toast_until = 0

local hud_dist = nil
local hud_time_left = nil
local hud_near = false
local hud_suspect_dist = nil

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
    if call then
        local handles = {}
        for _, h in ipairs(call.suspects) do
            handles[#handles + 1] = h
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
    if arrested then
        stats.arrested += 1
    else
        stats.fined += 1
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
        pending = suspect_count,
        fleeing = false,
        line_played = false,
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
    show_toast(string.format("Диспетчер: %s  •  %.0f м", def.title, WorldNav.dist2d(px, py, spot.x, spot.y)), 5.0)
    notice("tip", "Новый вызов: " .. def.title)
    say(DISPATCH_LINES)
    vise.log(string.format("[police] dispatched kind=%s at %.0f, %.0f, %.0f", def.kind, spot.x, spot.y, spot.z))
end

local function start_shift()
    if shift_active then
        return
    end
    shift_active = true
    cooldown_until = now_ms() + 1500.0
    notice("tip", "Смена начата. Диспетчер на связи.")
    show_toast("Смена начата — ожидайте вызов", 4.0)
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
    notice("tip", "Смена окончена.")
    show_toast("Смена окончена", 4.0)
    vise.log("[police] shift ended")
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
            notice("tip", "Вы на месте: " .. def.desc)
            vise.log(string.format("[police] onscene kind=%s dist=%.0f", def.kind, hud_dist))
            if def.kind == "fight" and not c.line_played then
                c.line_played = true
                say(FIGHT_LINES)
            end
        elseif c.state == "onscene" and hud_dist > ONSITE_RADIUS * 1.8 then
            c.state = "enroute"
        end
    end

    local elapsed_s = math.max(0.0, (t - c.started_ms) / 1000.0)
    hud_time_left = math.max(0, math.floor(CALL_TIMEOUT_S - elapsed_s + 0.5))
    if elapsed_s > CALL_TIMEOUT_S then
        notice("tip", "Диспетчер: вызов отменён (время вышло).")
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
        if near_any and alive_any then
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

vise.ui.on_hud(function()
    local vw, vh = vise.ui.viewport_size()
    if type(vw) ~= "number" or vw <= 0 then vw = 1920.0 end
    local w = 600.0
    local x = math.floor((vw - w) * 0.5)
    local y = 22.0
    local active_call = shift_active and call ~= nil
    local ph = if pad_connected then 20.0 else 0.0
    local h = 96.0 + ph
    if active_call then
        h = 168.0 + ph
    end

    -- тень + панель
    vise.ui.draw_rect(x - 4.0, y - 3.0, w + 8.0, h + 9.0, 0.0, 0.0, 0.0, 0.35, 18.0)
    vise.ui.draw_rect(x, y, w, h, 0.048, 0.068, 0.115, 0.94, 14.0)
    vise.ui.draw_rect_outline(x, y, w, h, 0.24, 0.44, 0.86, 0.70, 14.0, 1.5)
    local strip_r, strip_g, strip_b = 0.25, 0.55, 1.0
    if active_call then
        strip_r, strip_g, strip_b = 0.30, 0.62, 1.0
        if call.state == "onscene" then
            strip_r, strip_g, strip_b = 1.0, 0.66, 0.20
        end
    end
    vise.ui.draw_rect(x + 16.0, y, w - 32.0, 2.0, strip_r, strip_g, strip_b, 0.95, 1.0)

    if active_call then
        local c = call
        local def = c.def
        local st_text = if c.state == "onscene" then "НА МЕСТЕ" else "В ПУТИ"
        local st_r, st_g, st_b = 0.35, 0.85, 1.0
        if c.state == "onscene" then
            st_r, st_g, st_b = 1.0, 0.72, 0.25
        end
        pill(x + 16.0, y + 12.0, st_text, st_r, st_g, st_b)
        local rk = rank_for(stats.xp)
        local right = string.format("$%d  •  %d выз.", stats.earned, stats.calls)
        local rw = vise.ui.measure_text(right)
        hud_text(x + w - 16.0 - rw, y + 15.0, right, 0.62, 0.70, 0.84, 0.95)

        hud_bold(x + 16.0, y + 42.0, def.title, 1.0, 0.82, 0.32, 1.0)

        local dist_label = "До метки"
        local dist_val = hud_dist
        if c.state == "onscene" and hud_suspect_dist ~= nil then
            dist_label = "До подозреваемого"
            dist_val = hud_suspect_dist
        end
        local dist_str = if dist_val ~= nil then string.format("%.0f м", dist_val) else "-- м"
        local time_str = if hud_time_left ~= nil then string.format("%d с", hud_time_left) else "-- с"
        local info = string.format("%s: %s      Осталось: %s", dist_label, dist_str, time_str)
        hud_text(x + 16.0, y + 66.0, info, 0.86, 0.91, 0.99, 0.98)

        -- блок подсказки
        local bx, by, bw, bh = x + 16.0, y + 92.0, w - 32.0, 42.0
        vise.ui.draw_rect(bx, by, bw, bh, 0.02, 0.03, 0.06, 0.65, 9.0)
        if hud_near then
            local kw1 = keycap(bx + 10.0, by + 9.0, KEY_ARREST, 0.35, 0.95, 0.50)
            hud_text(bx + 10.0 + kw1 + 8.0, by + 13.0, "ЗАДЕРЖАТЬ", 0.55, 1.0, 0.65, 1.0)
            local x2 = bx + 10.0 + kw1 + 8.0 + vise.ui.measure_text("ЗАДЕРЖАТЬ") + 22.0
            local kw2 = keycap(x2, by + 9.0, KEY_FINE, 1.0, 0.78, 0.30)
            hud_text(x2 + kw2 + 8.0, by + 13.0, "ШТРАФ", 1.0, 0.86, 0.45, 1.0)
            local reward = string.format("E: +$%d   Q: +$%d", def.reward_arrest, def.reward_fine)
            local rw2 = vise.ui.measure_text(reward)
            hud_text(bx + bw - 10.0 - rw2, by + 13.0, reward, 0.70, 0.78, 0.92, 0.95)
        elseif c.state == "onscene" then
            if def.flee and c.fleeing then
                hud_text(bx + 12.0, by + 13.0, "Подозреваемый убегает — догоните его (E рядом ≤ 5 м)", 1.0, 0.62, 0.42, 1.0)
            else
                hud_text(bx + 12.0, by + 13.0, "Выйдите из машины и подойдите к подозреваемому (≤ 4 м)", 1.0, 0.86, 0.45, 1.0)
            end
        else
            hud_text(bx + 12.0, by + 13.0, "Следуйте по GPS к метке на карте", 0.72, 0.88, 1.0, 1.0)
        end

        local foot = string.format("%s  •  %d XP", rk, stats.xp)
        hud_text(x + 16.0, y + 143.0, foot, 0.62, 0.70, 0.84, 0.95)
        local fw = vise.ui.measure_text(foot)
        local kw3 = keycap(x + 16.0 + fw + 18.0, y + 139.0, KEY_SHIFT, 0.60, 0.70, 0.95)
        hud_text(x + 16.0 + fw + 18.0 + kw3 + 7.0, y + 143.0, "завершить смену", 0.62, 0.70, 0.84, 0.95)
    elseif shift_active then
        pill(x + 16.0, y + 12.0, "ПАТРУЛИРОВАНИЕ", 0.35, 0.85, 1.0)
        local rk = rank_for(stats.xp)
        local right = string.format("$%d  •  %d выз.", stats.earned, stats.calls)
        local rw = vise.ui.measure_text(right)
        hud_text(x + w - 16.0 - rw, y + 15.0, right, 0.62, 0.70, 0.84, 0.95)
        hud_bold(x + 16.0, y + 42.0, "Ожидание вызова…", 0.90, 0.94, 1.0, 1.0)
        local kw = keycap(x + 16.0, y + 64.0, KEY_SHIFT, 1.0, 0.72, 0.30)
        hud_text(x + 16.0 + kw + 8.0, y + 68.0, "завершить смену   •   " .. rk .. "  •  " .. stats.xp .. " XP", 0.66, 0.74, 0.88, 0.95)
    else
        pill(x + 16.0, y + 12.0, "СВОБОДНО", 0.60, 0.68, 0.82)
        local rk = rank_for(stats.xp)
        local right = string.format("$%d  •  %d выз.", stats.earned, stats.calls)
        local rw = vise.ui.measure_text(right)
        hud_text(x + w - 16.0 - rw, y + 15.0, right, 0.62, 0.70, 0.84, 0.95)
        local kw = keycap(x + 16.0, y + 42.0, KEY_SHIFT, 0.40, 0.75, 1.0)
        hud_text(x + 16.0 + kw + 10.0, y + 46.0, "Начать смену полицейского патруля", 0.95, 0.97, 1.0, 1.0)
        hud_text(x + 16.0, y + 72.0, rk .. "  •  " .. stats.xp .. " XP  •  Дальше: нажмите " .. KEY_SHIFT .. ", езжайте к метке, E — задержать, Q — штраф", 0.60, 0.68, 0.82, 0.95)
    end

    -- строка подсказок геймпада внизу панели
    if pad_connected then
        local pl = pad_line_text()
        local py = if active_call then y + 162.0 else y + 78.0
        hud_text(x + 16.0, py, pl, 0.74, 0.84, 1.0, 0.95)
    end

    if toast_text ~= nil and now_ms() <= toast_until then
        local tw = vise.ui.measure_text(toast_text)
        local w2 = math.max(280.0, math.min(760.0, tw + 30.0))
        local x2 = math.floor((vw - w2) * 0.5)
        local y2 = y + h + 10.0
        vise.ui.draw_rect(x2 - 3.0, y2 - 2.0, w2 + 6.0, 36.0, 0.0, 0.0, 0.0, 0.35, 12.0)
        vise.ui.draw_rect(x2, y2, w2, 32.0, 0.06, 0.08, 0.13, 0.95, 10.0)
        vise.ui.draw_rect_outline(x2, y2, w2, 32.0, 1.0, 0.76, 0.30, 0.85, 10.0, 1.3)
        vise.ui.draw_text(x2 + 15.0, y2 + 8.0, toast_text, 0.98, 0.98, 1.0, 1.0)
    end
end)

vise.on_unload(function(reason)
    if reason ~= "shutdown" then
        shift_active = false
        call = nil
        pcall(blips.cleanup, blips)
    end
end)
