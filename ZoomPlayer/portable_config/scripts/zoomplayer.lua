-- ZoomPlayer: smooth zoom toward the cursor, drag to pan, seek steps, frame by frame with a
-- clickable frame strip, picture adjustments with presets, a Thai settings panel and a file picker.

local mp = require 'mp'
local utils = require 'mp.utils'
local assdraw = require 'mp.assdraw'

local IS_WIN = package.config:sub(1, 1) == '\\'

-- this version; new ones are published as releases of this GitHub repository (see "updates" below)
local VERSION = '1.6.0'
local REPO = 'bookba/ZoomPlayer'

local function esc(s) return (tostring(s):gsub('\\', '\\\\'):gsub('{', '\\{'):gsub('}', '\\}')) end

---------------------------------------------------------------- adjustments
local S = { sharp = 0, deblur = 0, radius = 2, noise = 0.01, deblock = 0, shadows = 0, highlights = 0,
            area = 0, rx0 = 0, ry0 = 0, rx1 = 1, ry1 = 1, adapt = 0, viz = 0 }
local STEPS = { 1, 2, 5, 10, 30 }
local step = 5
-- auto: a light scaler while zooming or dragging, the sharpest one as soon as the picture is still
local SCALERS = { { 'auto', 'อัตโนมัติ' }, { 'ewa_lanczossharp', 'คมที่สุด' }, { 'lanczos', 'เร็ว' }, { 'nearest', 'พิกเซล' } }
local scalerIdx = 1
local panelOn = false
local saved = nil -- picture settings kept aside while showing the original
local ST = { on = true } -- frame strip state (filled in below)
local UPD = { busy = false, last = 0, installed = nil } -- update check state
local BR -- folder browser state (filled in below)
-- touchpad: 'auto' tells a touchpad from a mouse wheel by its fine-grained steps; 'off' treats it as a wheel
local TP = { mode = 'auto' }

local ADJ = {
    { key = 'brightness', label = 'ความสว่าง', eq = true, st = 2, mn = -100, mx = 100, keys = 'Z  X' },
    { key = 'contrast', label = 'คอนทราสต์', eq = true, st = 2, mn = -100, mx = 100, keys = 'C  V' },
    { key = 'shadows', label = 'เปิดเงามืด', st = 0.05, mn = 0, mx = 1, keys = 'B  N', pct = true },
    { key = 'highlights', label = 'กดแสงจ้า', st = 0.05, mn = 0, mx = 1, keys = '5  6', pct = true },
    { key = 'gamma', label = 'แกมมา', eq = true, st = 4, mn = -100, mx = 100, keys = '1  2' },
    { key = 'saturation', label = 'ความอิ่มสี', eq = true, st = 4, mn = -100, mx = 100, keys = 'K  L' },
    { key = 'sharp', label = 'ความคม', st = 0.1, mn = 0, mx = 4, keys = 'A  S', fmt = '%.1f' },
    { key = 'deblur', label = 'แก้เบลอ', st = 0.1, mn = 0, mx = 4, keys = 'Q  W', fmt = '%.1f' },
    { key = 'radius', label = 'ระดับเบลอของคลิป', st = 0.2, mn = 1, mx = 6, keys = 'E  R', fmt = '%.1f px' },
    { key = 'noise', label = 'กันนอยส์', st = 0.005, mn = 0, mx = 0.1, keys = 'T  Y', fmt = '%.3f' },
    { key = 'deblock', label = 'ลดภาพแตก', st = 0.05, mn = 0, mx = 1, keys = '7  8', pct = true },
}
local BYKEY = {}
for _, a in ipairs(ADJ) do BYKEY[a.key] = a end

local DEFAULTS = { brightness = 0, contrast = 0, gamma = 0, saturation = 0, sharp = 0, deblur = 0, radius = 2,
                   noise = 0.01, deblock = 0, shadows = 0, highlights = 0 }
local PRESETS = {
    normal = { name = 'ปกติ', v = {} },
    clear = { name = 'คมชัด', v = { sharp = 1, deblur = 0.6, radius = 2, contrast = 8, saturation = 4, deblock = 0.15 } },
    dark = { name = 'คลิปมืด', v = { shadows = 0.45, gamma = 8, contrast = 6, sharp = 0.5, noise = 0.02, deblock = 0.35 } },
    deblur = { name = 'แก้เบลอหนัก', v = { sharp = 1.6, deblur = 1.6, radius = 2.6, noise = 0.015, contrast = 6, deblock = 0.15 } },
    shadow = { name = 'เปิดเงามืด (ดูรายละเอียดในที่มืด)',
               v = { shadows = 0.75, highlights = 0.15, contrast = 4, saturation = 6, sharp = 0.6, deblur = 0.3, noise = 0.02, deblock = 0.5 } },
    night = { name = 'กลางคืน / กล้องวงจรปิด',
              v = { shadows = 1, gamma = 12, brightness = 2, saturation = -6, sharp = 0.5, noise = 0.03, deblock = 0.8 } },
    backlit = { name = 'ย้อนแสง (คนมืด ฉากหลังสว่าง)',
                v = { shadows = 0.65, highlights = 0.7, contrast = 6, saturation = 4, sharp = 0.5, noise = 0.02, deblock = 0.3 } },
}

local drawPanel -- forward declarations
local stripHide, stripUpdate, stripHit, stripAdjusted
local endCompareHook = function() end -- replaced once the compare feature is defined

local function getv(k)
    if BYKEY[k].eq then return mp.get_property_number(k, 0) end
    return S[k]
end

-- zoomed in past x2, compression blotches get big: a light artifact reduction then switches on by itself
local ZOOM_CLEAN = 0.35
local zoomedIn = false
local function effDeblock()
    if zoomedIn and not saved then return math.max(S.deblock, ZOOM_CLEAN) end
    return S.deblock
end

local debandOn, debandTh
local function applyShader()
    local deblock = effDeblock()
    mp.set_property('glsl-shader-opts', string.format(
        'sharp=%.3f,deblur=%.3f,radius=%.2f,noise=%.4f,deblock=%.3f,shadows=%.3f,highlights=%.3f,' ..
        'area=%d,rx0=%.4f,ry0=%.4f,rx1=%.4f,ry1=%.4f,adapt=%d,viz=%d',
        S.sharp, S.deblur, S.radius, S.noise, deblock, S.shadows, S.highlights,
        S.area, S.rx0, S.ry0, S.rx1, S.ry1, S.adapt, S.viz))
    -- artifact reduction also smooths banding and blotches in flat areas on the GPU
    local on = deblock > 0.04
    if on ~= debandOn then
        debandOn = on
        mp.set_property('deband', on and 'yes' or 'no')
    end
    if on then
        local th = math.floor(24 + 64 * deblock)
        if th ~= debandTh then
            debandTh = th
            mp.set_property_number('deband-threshold', th)
        end
    end
end

local function setv(k, v, noShader)
    local a = BYKEY[k]
    v = math.floor(v / a.st + 0.5) * a.st
    v = math.max(a.mn, math.min(a.mx, v))
    if a.eq then
        mp.set_property_number(k, v)
    else
        S[k] = v
        if not noShader then applyShader() end
    end
    return v
end

local function fmtv(a, v)
    if a.eq then return (v > 0 and '+' or '') .. string.format('%d', v) end
    if a.pct then return string.format('%d%%', math.floor(v * 100 + 0.5)) end
    return string.format(a.fmt, v)
end

local function setAll(t)
    for k, v in pairs(t) do setv(k, v, true) end
    applyShader()
end

---------------------------------------------------------------- saved state
local STATE = mp.command_native({ 'expand-path', '~~/zoomplayer-state.json' })

local function saveState()
    local t = { step = step, scaler = SCALERS[scalerIdx][1], panel = panelOn, adapt = S.adapt, strip = ST.on,
                updateCheck = UPD.last, browseDir = BR and (BR.dir or BR.last), browseSort = BR and BR.sort, touchpad = TP.mode, v = {} }
    for _, a in ipairs(ADJ) do
        t.v[a.key] = saved and saved[a.key] or getv(a.key)
    end
    local json, err = utils.format_json(t)
    if not json then mp.msg.warn('state not saved: ' .. tostring(err) .. ' ' .. utils.to_string(t)); return end
    local f = io.open(STATE, 'w')
    if f then f:write(json); f:close() end
end

local applyScaler -- defined with zoom

local function loadState()
    local f = io.open(STATE, 'r')
    if not f then return end
    local t = utils.parse_json(f:read('*a') or '')
    f:close()
    if type(t) ~= 'table' then return end
    if type(t.v) == 'table' then
        local v = {}
        for k, x in pairs(t.v) do if BYKEY[k] and type(x) == 'number' then v[k] = x end end
        setAll(v)
    end
    for _, s in ipairs(STEPS) do if s == t.step then step = s end end
    for i, s in ipairs(SCALERS) do if s[1] == t.scaler then scalerIdx = i end end
    panelOn = t.panel == true
    if t.strip == false then ST.on = false end
    if type(t.updateCheck) == 'number' then UPD.last = t.updateCheck end
    if BR and type(t.browseDir) == 'string' then BR.last = t.browseDir end
    if BR and (t.browseSort == 'name' or t.browseSort == 'date') then BR.sort = t.browseSort end
    if t.adapt == 1 then S.adapt = 1; applyShader() end
    if t.touchpad == 'auto' or t.touchpad == 'off' then TP.mode = t.touchpad end
end

---------------------------------------------------------------- zoom and pan
local Z = { z = 0, px = 0, py = 0, zt = 0, anchor = nil, home = false }
local animTimer

-- window size and the size of the video when it fits the window (zoom 0)
local function geom()
    local d = mp.get_property_native('osd-dimensions')
    local p = mp.get_property_native('video-out-params')
    if not d or not p or not p.dw or p.dw == 0 or not d.w or d.w == 0 then return nil end
    local dw, dh = p.dw, p.dh
    local rot = p.rotate or 0
    if rot == 90 or rot == 270 then dw, dh = dh, dw end
    local fit = math.min(d.w / dw, d.h / dh)
    return d.w, d.h, dw * fit, dh * fit
end

local sent = {} -- the zoom and pan values the player already has
local function readView()
    Z.z = mp.get_property_number('video-zoom', 0)
    Z.px = mp.get_property_number('video-pan-x', 0)
    Z.py = mp.get_property_number('video-pan-y', 0)
    sent.z, sent.px, sent.py = Z.z, Z.px, Z.py
end

-- keep the picture covering the window: no empty gap appears while panning
local function clampPan(W, H, Dw, Dh)
    local function c(p, win, D)
        if D <= win + 0.5 then return 0 end
        local m = (D - win) / (2 * D)
        return math.max(-m, math.min(m, p))
    end
    Z.px = c(Z.px, W, Dw)
    Z.py = c(Z.py, H, Dh)
end

-- scaler: while the view moves, a light one keeps it smooth; once still, the sharpest one
local Q = { fast = false, cur = nil }
applyScaler = function()
    local s = SCALERS[scalerIdx][1]
    if s == 'auto' then s = Q.fast and 'lanczos' or 'ewa_lanczossharp' end
    if Q.cur ~= s then
        Q.cur = s
        mp.set_property('scale', s)
    end
end
local stillTimer = mp.add_timeout(0.3, function()
    Q.fast = false
    applyScaler()
end)
stillTimer:kill()
local function interact()
    if SCALERS[scalerIdx][1] ~= 'auto' then return end
    if not Q.fast then
        Q.fast = true
        applyScaler()
    end
    stillTimer:kill()
    stillTimer:resume()
end

local drawRegion -- forward declaration
-- one command for all three values, only for what changed: one redraw per step instead of three
local function push()
    local c = {}
    if sent.z ~= Z.z then c[#c + 1] = string.format('no-osd set video-zoom %.6f', Z.z) end
    if sent.px ~= Z.px then c[#c + 1] = string.format('no-osd set video-pan-x %.6f', Z.px) end
    if sent.py ~= Z.py then c[#c + 1] = string.format('no-osd set video-pan-y %.6f', Z.py) end
    if #c == 0 then return end
    sent.z, sent.px, sent.py = Z.z, Z.px, Z.py
    mp.command(table.concat(c, '; '))
    if S.area > 0.5 then drawRegion() end
end

-- dragging: the mouse can report far more often than the screen refreshes, so moves are
-- collected and sent at most about 60 times a second
local pushTimer = mp.add_timeout(1 / 60, push)
pushTimer:kill()
local function pushSoon()
    interact()
    if not pushTimer:is_enabled() then pushTimer:resume() end
end

local lastPanelDraw = 0
local function tick()
    local W, H, fw, fh = geom()
    if not W then animTimer:kill(); return end
    local dz = Z.zt - Z.z
    if math.abs(dz) < 0.003 then Z.z = Z.zt else Z.z = Z.z + dz * 0.3 end
    local s = 2 ^ Z.z
    local Dw, Dh = fw * s, fh * s
    if Z.anchor then
        -- the video point that was under the cursor stays under the cursor
        Z.px = (Z.anchor.mx - W / 2) / Dw + 0.5 - Z.anchor.u
        Z.py = (Z.anchor.my - H / 2) / Dh + 0.5 - Z.anchor.v
    elseif Z.home then
        Z.px, Z.py = Z.px * 0.7, Z.py * 0.7
    end
    clampPan(W, H, Dw, Dh)
    local finished = Z.z == Z.zt and (not Z.home or (math.abs(Z.px) < 1e-4 and math.abs(Z.py) < 1e-4))
    if finished and Z.home then Z.px, Z.py = 0, 0 end
    interact()
    push()
    if finished then
        Z.home, Z.anchor = false, nil
        animTimer:kill()
    end
    local now = mp.get_time()
    if panelOn and (finished or now - lastPanelDraw > 0.25) then lastPanelDraw = now; drawPanel() end
end
animTimer = mp.add_periodic_timer(1 / 60, tick)
animTimer:kill()

local function startAnim()
    if not animTimer:is_enabled() then animTimer:resume() end
end

local function zoomAt(mx, my, delta)
    local W, H, fw, fh = geom()
    if not W then return end
    if not animTimer:is_enabled() then readView(); Z.zt = Z.z end
    local s = 2 ^ Z.z
    local Dw, Dh = fw * s, fh * s
    Z.anchor = { mx = mx, my = my, u = (mx - W / 2) / Dw + 0.5 - Z.px, v = (my - H / 2) / Dh + 0.5 - Z.py }
    Z.home = false
    Z.zt = math.max(0, math.min(6, Z.zt + delta))
    if (Z.zt >= 1) ~= zoomedIn then zoomedIn = Z.zt >= 1; applyShader() end
    startAnim()
    mp.osd_message(string.format('ซูม ×%.1f', 2 ^ Z.zt), 0.7)
end

local function resetView()
    if not animTimer:is_enabled() then readView() end
    Z.zt, Z.anchor, Z.home = 0, nil, true
    if zoomedIn then zoomedIn = false; applyShader() end
    startAnim()
    mp.osd_message('พอดีจอ', 0.7)
end

local frameStep -- defined with frame by frame
local drag = nil -- mouse drag in progress (see "drag" below)
mp.register_script_message('zp-wheel', function(d)
    local mx, my = mp.get_mouse_pos()
    d = tonumber(d)
    -- over the frame strip the wheel steps frames instead of zooming
    if stripHit(mx, my) then frameStep(d > 0 and -1 or 1); return end
    zoomAt(mx, my, 0.25 * d)
end)

-- Wheel and touchpad.
-- A mouse wheel sends whole steps (scale 1 per notch); a touchpad sends many small fractional
-- steps, and also sideways ones. mpv's own wheel smoothing is switched off in mpv.conf
-- (input-preprocess-wheel=no) so a two-finger move can go diagonally; whole steps are counted here.
--   mouse wheel                 zoom toward the cursor
--   touchpad two-finger move    move the zoomed picture (zooms instead while the picture fits the window)
--   touchpad pinch / Ctrl+wheel zoom toward the cursor (Windows sends a pinch as Ctrl + wheel)
--   Shift + wheel / over strip  one frame per step
local WH = { last = 0, touch = false, mode = nil, acc = {} }
local GESTURE_GAP = 0.35 -- seconds without scrolling that end one gesture

-- whole steps from fractional ones; the remainder carries over within one gesture
local function wheelUnits(key, amount)
    local a = (WH.acc[key] or 0) + amount
    local n = a >= 0 and math.floor(a + 1e-6) or -math.floor(-a + 1e-6)
    WH.acc[key] = a - n
    return n
end

local function wheelPan(dx, dy)
    local W, H, fw, fh = geom()
    if not W then return end
    if animTimer:is_enabled() then
        -- a zoom is still easing in: finish it where it is so the pan does not fight it
        animTimer:kill()
        Z.zt, Z.anchor, Z.home = Z.z, nil, false
    elseif not drag and not pushTimer:is_enabled() then
        readView()
    end
    local s = 2 ^ Z.z
    local Dw, Dh = fw * s, fh * s
    Z.px = Z.px - dx / Dw
    Z.py = Z.py - dy / Dh
    clampPan(W, H, Dw, Dh)
    pushSoon()
end

local function onWheel(e)
    if e.event ~= 'press' and e.event ~= 'down' then return end
    local name = e.key_name or ''
    local scale = tonumber(e.scale) or 1
    if scale <= 0 then return end
    local base = name:match('WHEEL_%u+$')
    if not base then return end
    local ctrl, shift = name:find('Ctrl+', 1, true) ~= nil, name:find('Shift+', 1, true) ~= nil
    local vertical = base == 'WHEEL_UP' or base == 'WHEEL_DOWN'
    -- +1 up / right, -1 down / left
    local dir = (base == 'WHEEL_UP' or base == 'WHEEL_RIGHT') and 1 or -1

    local now = mp.get_time()
    if now - WH.last > GESTURE_GAP then
        WH.touch, WH.mode, WH.acc = false, nil, {}
    end
    WH.last = now
    -- fractional steps or a sideways scroll: this gesture comes from a touchpad
    if TP.mode == 'auto' and (not vertical or math.abs(scale - math.floor(scale + 0.5)) > 0.02) then
        WH.touch = true
    end

    local mx, my = mp.get_mouse_pos()
    if shift or stripHit(mx, my) then
        if not vertical then return end
        local n = wheelUnits('frame', -dir * scale)
        while n ~= 0 do
            local st = n > 0 and 1 or -1
            frameStep(st)
            n = n - st
        end
        return
    end

    if ctrl then
        if vertical then zoomAt(mx, my, 0.5 * dir * scale) end
        return
    end

    if not WH.touch then
        if vertical then zoomAt(mx, my, 0.25 * dir * scale) end
        return
    end

    -- touchpad two-finger move. Decided once per gesture: while the picture is bigger than the
    -- window it moves the picture, otherwise it zooms (so zooming works without a pinch too).
    if not WH.mode then
        local W, H, fw, fh = geom()
        if not W then return end
        local zt = animTimer:is_enabled() and Z.zt or mp.get_property_number('video-zoom', 0)
        local s = 2 ^ zt
        WH.mode = (fw * s > W + 1 or fh * s > H + 1) and 'pan' or 'zoom'
    end
    if WH.mode == 'zoom' then
        if vertical then zoomAt(mx, my, 0.25 * dir * scale) end
        return
    end
    local _, H = geom()
    if not H then return end
    -- one wheel step moves about a twelfth of the window, like scrolling a page
    local px = scale * H / 12
    -- scrolls the way Windows scrolls a document: scrolling down shows the lower part of the picture
    if vertical then wheelPan(0, -dir * px) else wheelPan(dir * px, 0) end
end
mp.add_key_binding(nil, 'wheel', onWheel, { complex = true })

mp.register_script_message('zp-touchpad', function()
    TP.mode = TP.mode == 'auto' and 'off' or 'auto'
    mp.osd_message(TP.mode == 'auto'
        and 'ทัชแพด: ใช้สองนิ้วเลื่อนภาพ  จีบนิ้วเพื่อซูม'
        or 'ทัชแพด: ปิด (ใช้สองนิ้ว = ซูม เหมือนล้อเมาส์)', 2.5)
    saveState()
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-zoom', function(d)
    local W, H = geom()
    if W then zoomAt(W / 2, H / 2, tonumber(d)) end
end)

mp.register_script_message('zp-reset-view', resetView)

---------------------------------------------------------------- deblur only part of the picture
-- Ctrl + drag draws a box; sharpening and deblur then work only inside it (soft edge).
-- The box is stored in video coordinates, so it stays on the same spot while zooming.
local sel = nil
local finishRegion
local regionOv = mp.create_osd_overlay('ass-events')
regionOv.z = -1
local regionShowUntil = 0

local function toVideo(x, y)
    local W, H, fw, fh = geom()
    if not W then return nil end
    local s = 2 ^ Z.z
    return (x - W / 2) / (fw * s) + 0.5 - Z.px, (y - H / 2) / (fh * s) + 0.5 - Z.py
end

local function toScreen(u, v)
    local W, H, fw, fh = geom()
    if not W then return nil end
    local s = 2 ^ Z.z
    return W / 2 + (u - 0.5 + Z.px) * fw * s, H / 2 + (v - 0.5 + Z.py) * fh * s
end

drawRegion = function()
    local x0, y0, x1, y1, label
    if sel then
        x0, y0 = math.min(sel.x0, sel.x1), math.min(sel.y0, sel.y1)
        x1, y1 = math.max(sel.x0, sel.x1), math.max(sel.y0, sel.y1)
        label = 'ปล่อยเมาส์เพื่อแก้เบลอเฉพาะส่วนนี้'
    elseif S.area > 0.5 and (panelOn or mp.get_time() < regionShowUntil) then
        x0, y0 = toScreen(S.rx0, S.ry0)
        x1, y1 = toScreen(S.rx1, S.ry1)
        label = 'แก้เบลอเฉพาะส่วนนี้'
    end
    local d = mp.get_property_native('osd-dimensions')
    if not x0 or not d or not d.w or d.w == 0 then regionOv:remove(); return end
    regionOv.res_x, regionOv.res_y = d.w, d.h
    local fsz = math.max(14, math.floor(d.h / 38))
    local ass = assdraw.ass_new()
    ass:new_event()
    ass:append('{\\an7\\pos(0,0)\\bord2\\shad0\\1a&HFF&\\3c&H8AD62F&}')
    ass:draw_start()
    ass:rect_cw(x0, y0, x1, y1)
    ass:draw_stop()
    ass:new_event()
    ass:append(string.format('{\\an1\\pos(%d,%d)\\fs%d\\bord2\\shad0\\1c&HFFFFFF&\\3c&H000000&}%s',
        math.floor(x0 + 2), math.floor(math.max(fsz + 4, y0 - 4)), fsz, label))
    regionOv.data = ass.text
    regionOv:update()
end

local function flashRegion()
    regionShowUntil = mp.get_time() + 2
    drawRegion()
    mp.add_timeout(2.1, drawRegion)
end

local function ensureStrength()
    if S.sharp <= 0 and S.deblur <= 0 then
        S.sharp, S.deblur = 0.8, 1.2
    end
end

finishRegion = function()
    if not sel then return end
    local s = sel
    sel = nil
    if math.abs(s.x1 - s.x0) < 8 or math.abs(s.y1 - s.y0) < 8 then drawRegion(); return end
    local u0, v0 = toVideo(math.min(s.x0, s.x1), math.min(s.y0, s.y1))
    local u1, v1 = toVideo(math.max(s.x0, s.x1), math.max(s.y0, s.y1))
    if not u0 then drawRegion(); return end
    local function c(x) return math.max(0, math.min(1, x)) end
    u0, v0, u1, v1 = c(u0), c(v0), c(u1), c(v1)
    if u1 - u0 < 0.005 or v1 - v0 < 0.005 then drawRegion(); return end
    endCompareHook()
    S.area, S.rx0, S.ry0, S.rx1, S.ry1 = 1, u0, v0, u1, v1
    ensureStrength()
    applyShader()
    flashRegion()
    mp.osd_message('แก้เบลอเฉพาะส่วนที่เลือก   (กด I เพื่อกลับเป็นทั้งจอ)', 2.5)
    saveState()
    if panelOn then drawPanel() end
end

mp.add_key_binding(nil, 'region', function(e)
    if e.event == 'down' then
        local mx, my = mp.get_mouse_pos()
        sel = { x0 = mx, y0 = my, x1 = mx, y1 = my }
        drawRegion()
    elseif e.event == 'up' or e.event == 'press' then
        finishRegion()
    end
end, { complex = true })

mp.register_script_message('zp-region-clear', function()
    sel = nil
    S.area = 0
    applyShader()
    regionOv:remove()
    mp.osd_message('แก้เบลอทั้งจอ', 1)
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-adapt', function()
    endCompareHook()
    S.adapt = S.adapt > 0.5 and 0 or 1
    if S.adapt == 1 then ensureStrength() end
    applyShader()
    mp.osd_message(S.adapt == 1 and 'หาจุดเบลออัตโนมัติ: เปิด  (แก้เฉพาะจุดที่เบลอ ส่วนที่ชัดอยู่แล้วไม่ถูกแตะ)'
        or 'หาจุดเบลออัตโนมัติ: ปิด', 2)
    saveState()
    if panelOn then drawPanel() end
end)

-- dim everything the restoration does not touch, to see what auto mode picked
mp.register_script_message('zp-viz', function()
    S.viz = S.viz > 0.5 and 0 or 1
    if S.viz == 1 then ensureStrength() end
    applyShader()
    mp.osd_message(S.viz == 1 and 'แสดงจุดที่กำลังแก้เบลอ (ส่วนที่มืดลงคือส่วนที่ไม่ถูกแก้)   กด Ctrl+U เพื่อปิด' or 'ปิดการแสดงจุดที่แก้', 2.5)
end)

local stripClick -- defined with the frame strip
local dragOnStrip = false
mp.add_key_binding(nil, 'drag', function(e)
    if e.event == 'down' or e.event == 'press' then
        local mx, my = mp.get_mouse_pos()
        local hit = stripHit(mx, my)
        if hit then
            dragOnStrip = e.event == 'down'
            stripClick(hit)
            return
        end
    end
    if e.event == 'down' then
        animTimer:kill()
        readView()
        Z.zt, Z.anchor, Z.home = Z.z, nil, false
        local mx, my = mp.get_mouse_pos()
        drag = { mx = mx, my = my, px = Z.px, py = Z.py }
    elseif e.event == 'up' or e.event == 'press' then
        drag = nil
        dragOnStrip = false
        if finishRegion then finishRegion() end
    end
end, { complex = true })

-- a double click on the frame strip is two clicks on pictures, not a switch to full screen
mp.register_script_message('zp-dbl', function()
    local mx, my = mp.get_mouse_pos()
    if stripHit(mx, my) then return end
    mp.commandv('cycle', 'fullscreen')
end)

mp.observe_property('mouse-pos', 'native', function(_, m)
    if sel and m then
        sel.x1, sel.y1 = m.x, m.y
        drawRegion()
        return
    end
    if not drag or not m then return end
    local W, H, fw, fh = geom()
    if not W then return end
    local s = 2 ^ Z.z
    local Dw, Dh = fw * s, fh * s
    Z.px = drag.px + (m.x - drag.mx) / Dw
    Z.py = drag.py + (m.y - drag.my) / Dh
    clampPan(W, H, Dw, Dh)
    pushSoon()
end)

-- keep the picture inside the window when the window is resized
mp.observe_property('osd-dimensions', 'native', function()
    if stripUpdate then stripUpdate('layout') end
    -- (this also fires when the picture moves; skip it while a move is still waiting to be sent)
    if animTimer:is_enabled() or drag or pushTimer:is_enabled() then return end
    local W, H, fw, fh = geom()
    if not W then return end
    readView()
    local s = 2 ^ Z.z
    clampPan(W, H, fw * s, fh * s)
    push()
    if panelOn then drawPanel() end
end)

mp.register_event('file-loaded', function()
    animTimer:kill()
    Z = { z = 0, px = 0, py = 0, zt = 0, anchor = nil, home = false }
    sent = {}
    push()
    if zoomedIn then zoomedIn = false; applyShader() end
end)

---------------------------------------------------------------- playback
local function fmtTime(t)
    t = math.max(0, math.floor(t or 0))
    local h, m, s = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
    if h > 0 then return string.format('%d:%02d:%02d', h, m, s) end
    return string.format('%d:%02d', m, s)
end

---------------------------------------------------------------- frame by frame
-- Stepping back one frame normally re-decodes from the previous keyframe every time,
-- which is slow on HEVC. In backward playback mode mpv decodes that stretch once and then
-- steps back instantly, so the player switches direction while stepping backward and
-- switches back for forward steps, playing or seeking.
local F = { busy = false, pending = 0, back = false, switching = false, noBack = false, savedHw = nil, lastPos = nil }
local busyTimer

local function showFrame()
    local pos = mp.get_property_number('time-pos')
    if not pos then return end
    local fr = mp.get_property_number('estimated-frame-number')
    local total = mp.get_property_number('estimated-frame-count')
    local ms = math.floor((pos - math.floor(pos)) * 1000)
    local label = fr and string.format('เฟรม %d%s    ', fr + 1, total and (' / ' .. math.floor(total)) or '') or ''
    mp.osd_message(string.format('%s%s.%03d', label, fmtTime(pos), ms), 2)
end

local function setDirection(back, after)
    if F.back == back then
        if after then after() end
        return
    end
    F.switching = true
    F.back = back
    if back then
        local cur = mp.get_property('hwdec-current', 'no')
        if cur ~= 'no' and cur ~= '' and not cur:find('copy') then
            F.savedHw = mp.get_property('hwdec')
            mp.set_property('hwdec', 'auto-copy-safe')
        end
        mp.osd_message('กำลังเตรียมถอยทีละเฟรม...', 5)
    end
    local done = false
    local function fin()
        if done then return end
        done = true
        mp.unregister_event(fin)
        F.switching = false
        if after then after() end
    end
    mp.register_event('playback-restart', fin)
    mp.set_property('play-direction', back and 'backward' or 'forward')
    if not back and F.savedHw then
        mp.set_property('hwdec', F.savedHw)
        F.savedHw = nil
    end
    mp.add_timeout(8, fin)
end

local function backOk()
    if F.noBack then return false end
    local p = mp.get_property_native('video-params')
    -- 4K frames would overflow the reversal buffer, so very large videos use plain back-steps
    return p ~= nil and p.w ~= nil and p.h ~= nil and p.w * p.h <= 4200000
end

local stepNow
stepNow = function(dir)
    F.busy = true
    if not mp.get_property_bool('pause') then mp.set_property_bool('pause', true) end
    local function issue(retry)
        F.lastPos = mp.get_property_number('time-pos')
        F.moved = false
        if dir > 0 or F.back then mp.commandv('no-osd', 'frame-step') else mp.commandv('no-osd', 'frame-back-step') end
        if busyTimer then busyTimer:kill() end
        busyTimer = mp.add_timeout(retry and 10 or 6, function()
            if not F.busy then return end
            if not retry then issue(true); return end
            F.pending = 0
            if F.back then
                -- backward mode does not work for this file: fall back to plain back-steps
                F.noBack = true
                setDirection(false, function() F.busy = false end)
            else
                F.busy = false
            end
        end)
    end
    setDirection(dir < 0 and backOk(), function() issue(false) end)
end

frameStep = function(dir)
    if not mp.get_property_number('time-pos') then return end
    -- while a step is running mpv is briefly unpaused: never touch pause then, or the step is cancelled
    if F.busy or F.switching then
        if F.pending * dir < 0 then F.pending = 0 end
        F.pending = math.max(-2, math.min(2, F.pending + dir))
        return
    end
    stepNow(dir)
end
mp.register_script_message('zp-frame', function(d) frameStep(tonumber(d)) end)

mp.observe_property('time-pos', 'number', function(_, pos)
    if not F.busy or F.switching or F.moved or not pos or not F.lastPos or math.abs(pos - F.lastPos) < 0.004 then return end
    -- the frame is on screen; mpv pauses again right after, and a step sent before that is lost
    F.moved = true
    local tries = 0
    local function finish()
        tries = tries + 1
        if not mp.get_property_bool('pause') and tries < 50 then mp.add_timeout(0.01, finish); return end
        F.busy, F.moved = false, false
        if busyTimer then busyTimer:kill() end
        showFrame()
        if F.pending ~= 0 then
            local d = F.pending > 0 and 1 or -1
            F.pending = F.pending - d
            stepNow(d)
        end
    end
    finish()
end)

-- jump to an exact frame time and stay paused there
local function seekExact(t)
    F.pending, F.busy, F.moved = 0, false, false
    if busyTimer then busyTimer:kill() end
    if F.back then setDirection(false, function() seekExact(t) end); return end
    if not mp.get_property_bool('pause') then mp.set_property_bool('pause', true) end
    local function shown()
        mp.unregister_event(shown)
        showFrame()
    end
    mp.register_event('playback-restart', shown)
    mp.commandv('no-osd', 'seek', string.format('%.6f', t), 'absolute+exact')
end

-- never play backward: play switches direction first
local function play(want)
    if want == nil then want = mp.get_property_bool('pause', true) end
    if want then
        F.pending, F.busy, F.moved = 0, false, false
        if busyTimer then busyTimer:kill() end
        stripHide()
    end
    if want and F.back then
        F.pending = 0
        setDirection(false, function() mp.set_property_bool('pause', false) end)
        return
    end
    mp.set_property_bool('pause', not want)
end
mp.register_script_message('zp-play', function(v) if v == '1' then play(true) else play(nil) end end)

-- the seek bar's play button unpauses directly; frame-step also unpauses for one frame,
-- so only react when playback is still running a moment later
mp.observe_property('pause', 'bool', function(_, paused)
    if paused ~= false or not F.back then return end
    mp.add_timeout(0.4, function()
        if F.back and not F.switching and not F.busy and mp.get_property_bool('pause') == false then
            mp.set_property_bool('pause', true)
            play(true)
        end
    end)
end)

mp.register_event('start-file', function()
    if F.back then mp.set_property('play-direction', 'forward') end
    if F.savedHw then mp.set_property('hwdec', F.savedHw) end
    F = { busy = false, pending = 0, back = false, switching = false, noBack = false, savedHw = nil, lastPos = nil }
end)

local SLOW = { 1, 0.5, 0.25, 0.1 }
mp.register_script_message('zp-slowmo', function()
    local sp = mp.get_property_number('speed', 1)
    local nxt = SLOW[2]
    for i, v in ipairs(SLOW) do
        if math.abs(v - sp) < 1e-3 then nxt = SLOW[i % #SLOW + 1] end
    end
    mp.set_property_number('speed', nxt)
    if nxt < 1 then
        play(true)
        mp.osd_message(string.format('สโลว์โมชัน ×%g   (กด G เพื่อเปลี่ยน)', nxt), 1.5)
    else
        mp.osd_message('ความเร็วปกติ', 1)
    end
    if panelOn then drawPanel() end
end)

local function seekBy(d)
    if F.back then setDirection(false, function() seekBy(d) end); return end
    local pos = mp.get_property_number('time-pos')
    if not pos then return end
    local dur = mp.get_property_number('duration', pos + d)
    mp.commandv('no-osd', 'seek', tostring(d), 'exact')
    local target = math.max(0, math.min(dur, pos + d))
    mp.osd_message(string.format('%s%d วินาที    %s / %s', d > 0 and '+' or '−', math.abs(d), fmtTime(target), fmtTime(dur)), 0.9)
end

mp.register_script_message('zp-seek', function(dir) seekBy(step * tonumber(dir)) end)
mp.register_script_message('zp-seek-by', function(sec) seekBy(tonumber(sec)) end)

mp.register_script_message('zp-step', function(dir)
    local i = 3
    for j, s in ipairs(STEPS) do if s == step then i = j end end
    i = math.max(1, math.min(#STEPS, i + tonumber(dir)))
    step = STEPS[i]
    mp.osd_message(string.format('ข้ามทีละ %d วินาที (กด ← →)', step), 1.2)
    saveState()
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-volume', function(d)
    local v = math.max(0, math.min(130, mp.get_property_number('volume', 100) + tonumber(d)))
    mp.set_property_number('volume', v)
    mp.osd_message(string.format('เสียง %d%%', v), 0.8)
end)

mp.register_script_message('zp-speed', function(f)
    f = tonumber(f)
    local sp = f == 0 and 1 or math.max(0.1, math.min(8, mp.get_property_number('speed', 1) * f))
    mp.set_property_number('speed', sp)
    mp.osd_message(string.format('ความเร็ว ×%.2g', sp), 0.8)
end)

---------------------------------------------------------------- frame strip
-- While paused, a row of small pictures of the frames around the current one sits above the
-- seek bar. Click a picture to jump to that exact frame; the arrows show earlier or later frames;
-- the mouse wheel over the row steps one frame. The pictures are made by a second, hidden copy
-- of the player that decodes only those few frames, so the main picture is never slowed down,
-- and nothing runs while the video plays.
ST.row, ST.L, ST.visible, ST.busy, ST.job, ST.want = nil, nil, false, false, nil, nil
ST.nShown, ST.shownId, ST.seq, ST.slot, ST.noEq = 0, nil, 0, 1, false
local stripOv = mp.create_osd_overlay('ass-events')
stripOv.z = 5
local OV0 = 20 -- first overlay id used for the pictures
local ACCENT = '8AD62F'

local STRIP_FILE = (function()
    local t = IS_WIN and (os.getenv('TEMP') or os.getenv('TMP')) or (os.getenv('TMPDIR') or '/tmp')
    -- a folder name with non-English letters can come through garbled here; use the program folder then
    if not t or t == '' or t:find('[\128-\255]') then t = mp.command_native({ 'expand-path', '~~home/' }) end
    local ok, pid = pcall(utils.getpid)
    return utils.join_path(t, 'zoomplayer-strip-' .. tostring(ok and pid or math.random(1, 999999)))
end)()

local function helperExe()
    if not IS_WIN then return 'mpv' end
    local home = (mp.command_native({ 'expand-path', '~~home/' }) or ''):gsub('[/\\]+$', '')
    local dir = utils.split_path(home)
    local exe = utils.join_path(dir, 'ZoomPlayer.exe')
    if utils.file_info(exe) then return exe end
    return 'ZoomPlayer'
end

local function fpsOf()
    local f = mp.get_property_number('container-fps') or mp.get_property_number('estimated-vf-fps')
    if not f or f < 1 or f > 1000 then f = 30 end
    return f
end

local function stripLayout()
    local d = mp.get_property_native('osd-dimensions')
    local p = mp.get_property_native('video-out-params')
    if not d or not d.w or d.w < 320 or d.h < 200 or not p or not p.dw or p.dw == 0 then return nil end
    local W, H = d.w, d.h
    local dw, dh = p.dw, p.dh
    local rot = p.rotate or 0
    if rot == 90 or rot == 270 then dw, dh = dh, dw end
    local ar = dw / dh
    local n = W >= 1500 and 11 or (W >= 950 and 9 or 7)
    local fs = math.max(12, math.min(22, math.floor(H / 46)))
    local gap = math.max(4, math.floor(W / 300))
    local right = panelOn and math.floor(W * 826 / 1280) or W
    local aw = math.max(24, math.floor(fs * 1.7))
    local tw = math.floor((right - 40 - 2 * (2 * aw + 4 * gap) - (n - 1) * gap) / n)
    local th = math.floor(tw / ar)
    local maxh = math.floor(H * 0.15)
    if th > maxh then th = maxh; tw = math.floor(th * ar) end
    tw, th = tw - tw % 2, th - th % 2
    if tw < 40 or th < 24 then return nil end
    local total = n * tw + (n - 1) * gap
    local x0 = math.floor((right - total) / 2)
    local labelH = fs + 6
    local oscH = math.floor(math.max(H * 64 / 720, 50))
    local y0 = H - oscH - 10 - labelH - th
    return { W = W, H = H, n = n, tw = tw, th = th, gap = gap, x0 = x0, y0 = y0, fs = fs, aw = aw,
             labelH = labelH, total = total }
end

local function xOf(L, i) return L.x0 + (i - 1) * (L.tw + L.gap) end

local function box(L)
    return L.x0 - 2 * L.aw - 4 * L.gap, L.y0 - L.fs - 14, L.x0 + L.total + 2 * L.aw + 4 * L.gap, L.y0 + L.th + L.labelH + 4
end

local function rowIndex(pos)
    local r = ST.row
    if not r or not pos then return nil end
    local tol = math.min(0.3 / r.fps, 0.012)
    for i = 1, r.count do
        if math.abs(r.pts[i] - pos) < tol then return i end
    end
    return nil
end

local function removePictures()
    for i = 1, ST.nShown do mp.command_native({ 'overlay-remove', OV0 + i - 1 }) end
    ST.nShown, ST.shownId = 0, nil
end

local function stripDraw()
    local L = ST.L
    if not ST.visible or not L then return end
    local r = ST.row
    if r and r.L ~= L then r = nil end
    if r and ST.shownId ~= r.id then
        for i = 1, r.count do
            mp.command_native({ 'overlay-add', OV0 + i - 1, xOf(L, i), L.y0, r.file,
                (i - 1) * L.tw * L.th * 4, 'bgra', L.tw, L.th, L.tw * 4 })
        end
        for i = r.count + 1, ST.nShown do mp.command_native({ 'overlay-remove', OV0 + i - 1 }) end
        ST.nShown, ST.shownId = r.count, r.id
    elseif not r and ST.nShown > 0 then
        removePictures()
    end

    local cur = r and rowIndex(mp.get_property_number('time-pos'))
    local ass = assdraw.ass_new()
    local bx0, by0, bx1, by1 = box(L)
    ass:new_event()
    ass:append('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&H48&}')
    ass:draw_start()
    ass:round_rect_cw(bx0, by0, bx1, by1, 8)
    ass:draw_stop()
    local hs = math.max(11, L.fs - 2)
    ass:new_event()
    ass:append(string.format('{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&HC8C8C8&}%s', bx0 + 12, by0 + 5, hs,
        esc('คลิกภาพเพื่อไปที่เฟรมนั้น     ล้อเมาส์บนแถบ = ทีละเฟรม     ‹ ›  ทีละเฟรม     « »  ดูเฟรมชุดก่อน / ถัดไป     J  ซ่อนแถบ')))
    if ST.busy then
        ass:new_event()
        ass:append(string.format('{\\an9\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&H%s&}%s', bx1 - 12, by0 + 5, hs, ACCENT,
            esc('กำลังโหลดภาพ...')))
    end
    for i = 1, L.n do
        local x = xOf(L, i)
        local on = i == cur
        local m = on and 3 or 1
        ass:new_event()
        ass:append(string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&}', on and ACCENT or (r and i <= r.count) and '505050' or '303030'))
        ass:draw_start()
        ass:rect_cw(x - m, L.y0 - m, x + L.tw + m, L.y0 + L.th + m)
        ass:draw_stop()
        if r and i <= r.count then
            local fr = math.floor(r.pts[i] * r.fps + 0.5) + 1
            ass:new_event()
            ass:append(string.format('{\\an8\\pos(%d,%d)\\fs%d\\b%d\\bord0\\shad0\\1c&H%s&}%d', math.floor(x + L.tw / 2), L.y0 + L.th + 4,
                L.fs - 2, on and 1 or 0, on and ACCENT or 'BDBDBD', fr))
        end
    end
    -- buttons: next to the pictures one frame back / forward, outside them the previous / next set
    local cy = L.y0 + L.th / 2
    local s = math.max(6, math.floor(L.aw * 0.26))
    for _, side in ipairs({ -1, 1 }) do
        for k = 1, 2 do -- 1: one frame, 2: whole set
            local ax0 = side < 0 and (L.x0 - (k + 1) * L.gap - k * L.aw) or (L.x0 + L.total + (k + 1) * L.gap + (k - 1) * L.aw)
            ass:new_event()
            ass:append(string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&}', k == 1 and '4A4A4A' or '333333'))
            ass:draw_start()
            ass:round_rect_cw(ax0, L.y0, ax0 + L.aw, L.y0 + L.th, 6)
            ass:draw_stop()
            local cx = ax0 + L.aw / 2
            ass:new_event()
            ass:append('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&}')
            ass:draw_start()
            for _, dx in ipairs(k == 1 and { 0 } or { -s * 0.55, s * 0.55 }) do
                ass:move_to(cx + dx - side * s * 0.55, cy - s)
                ass:line_to(cx + dx + side * s * 0.55, cy)
                ass:line_to(cx + dx - side * s * 0.55, cy + s)
            end
            ass:draw_stop()
            ass:new_event()
            ass:append(string.format('{\\an8\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&HBDBDBD&}%s', math.floor(cx), L.y0 + L.th + 4,
                math.max(10, L.fs - 4), k == 1 and 'เฟรม' or 'ชุด'))
        end
    end
    stripOv.res_x, stripOv.res_y = L.W, L.H
    stripOv.data = ass.text
    stripOv:update()
end

local function thumbEq()
    if ST.noEq then return nil end
    local b, c = mp.get_property_number('brightness', 0), mp.get_property_number('contrast', 0)
    local g, s = mp.get_property_number('gamma', 0), mp.get_property_number('saturation', 0)
    local gam = math.min(10, (8 ^ (g / 100)) * (1 + 1.4 * S.shadows))
    if b == 0 and c == 0 and s == 0 and math.abs(gam - 1) < 0.01 then return nil end
    return string.format('eq=brightness=%.3f:contrast=%.3f:saturation=%.3f:gamma=%.3f',
        b / 100, (c + 100) / 100, (s + 100) / 100, gam)
end

local function parsePts(text, start, count, fps)
    local tn, td = text:match('time_base: (%d+)/(%d+)')
    local tb = (tn and tonumber(td) > 0) and tonumber(tn) / tonumber(td) or 1e-6
    local pts = {}
    for v in text:gmatch('%spts:%s*(%-?%d+)') do
        local t = tonumber(v) * tb
        if t >= start - 0.006 then
            pts[#pts + 1] = t
            if #pts >= count then break end
        end
    end
    if #pts < count then
        local first = pts[1] or start
        pts = {}
        for i = 1, count do pts[i] = first + (i - 1) / fps end
    end
    return pts
end

local function stripRequest(start)
    local L = ST.L
    if not L then return end
    start = math.max(0, start)
    if ST.busy then ST.want = start; return end
    local path = mp.get_property('path')
    if not path or path == '' then return end
    local full = path
    if not path:find('^%a[%w+.-]*://') and not path:find('^/') and not path:find('^%a:[/\\]') and not path:find('^[/\\][/\\]') then
        full = utils.join_path(mp.get_property('working-directory', ''), path)
    end
    local fps = fpsOf()
    local p = mp.get_property_native('video-params') or {}
    local chain = {}
    local rot = p.rotate or 0
    if rot == 90 then chain[#chain + 1] = 'transpose=clock'
    elseif rot == 270 then chain[#chain + 1] = 'transpose=cclock'
    elseif rot == 180 then chain[#chain + 1] = 'hflip,vflip' end
    chain[#chain + 1] = string.format('scale=%d:%d:flags=area', L.tw, L.th)
    local eq = thumbEq()
    if eq then chain[#chain + 1] = eq end
    chain[#chain + 1] = 'showinfo'
    chain[#chain + 1] = 'format=bgra'
    local hw = 'no'
    if (p.w or 0) * (p.h or 0) > 2500000 then
        local cur = mp.get_property('hwdec-current', 'no')
        if cur ~= 'no' and cur ~= '' then hw = 'auto-copy-safe' end
    end
    ST.slot = 3 - ST.slot -- two files in turn, so the pictures on screen never get overwritten half way
    local file = STRIP_FILE .. '-' .. ST.slot .. '.bgra'
    local args = { helperExe(), '--no-config', '--load-scripts=no', '--osc=no', '--ytdl=no',
        '--msg-level=all=no,ffmpeg=v', '--hwdec=' .. hw, '--audio=no', '--sub=no', '--video-rotate=no',
        '--hr-seek=yes', '--start=' .. string.format('%.6f', start), '--frames=' .. L.n,
        '--vf=lavfi=[' .. table.concat(chain, ',') .. ']', '--ovc=rawvideo', '--of=rawvideo', '--o=' .. file }
    local vid = mp.get_property('vid', '')
    if vid:match('^%d+$') then args[#args + 1] = '--vid=' .. vid end
    args[#args + 1] = '--'
    args[#args + 1] = full
    ST.busy = true
    ST.seq = ST.seq + 1
    local id = ST.seq
    stripDraw()
    ST.job = mp.command_native_async({ name = 'subprocess', args = args, playback_only = false,
        capture_stdout = true, capture_stderr = true }, function(ok, res)
        ST.busy, ST.job = false, nil
        local nxt = ST.want
        ST.want = nil
        if path ~= mp.get_property('path') or not ST.visible then return end
        if ok and res and res.status == 0 and not res.killed_by_us then
            local info = utils.file_info(file)
            local count = info and math.floor(info.size / (L.tw * L.th * 4)) or 0
            if count > 0 then
                count = math.min(count, L.n)
                local text = (res.stdout or '') .. '\n' .. (res.stderr or '')
                ST.row = { id = id, file = file, pts = parsePts(text, start, count, fps), count = count,
                           L = L, fps = fps, start = start, path = path }
            end
        elseif eq and not (res and res.killed_by_us) then
            -- this copy of the program has no colour filter: make plain pictures instead
            ST.noEq = true
            nxt = nxt or start
        elseif not (res and res.killed_by_us) then
            mp.msg.warn('frame strip: ' .. tostring(res and (res.error_string or res.status)) .. ' ' .. tostring(res and res.stderr or ''):sub(-300))
        end
        -- the window or panel changed while this ran: make the pictures again at the new size
        if not nxt and L ~= ST.L and ST.row then nxt = ST.row.start end
        if nxt then stripRequest(nxt) else stripDraw() end
    end)
end

local function stripCenter(pos)
    if not ST.L then return end
    stripRequest(pos - math.floor(ST.L.n / 2) / fpsOf())
end

local function stripWanted()
    if not ST.on or mp.get_property_bool('idle-active') then return false end
    if not mp.get_property_native('video-out-params') then return false end
    return (mp.get_property_number('duration', 0) or 0) > 0.3
end

stripHide = function()
    ST.visible = false
    removePictures()
    stripOv:remove()
    ST.want = nil
    if ST.job then mp.abort_async_command(ST.job) end
end

local layoutTimer = mp.add_timeout(0.3, function() stripUpdate() end)
layoutTimer:kill()
local moveTimer = mp.add_timeout(0.25, function()
    if not ST.visible then return end
    local pos = mp.get_property_number('time-pos')
    if pos and not rowIndex(pos) then stripCenter(pos) end
end)
moveTimer:kill()

-- show, re-place or refresh the strip. 'layout': the window changed (waits until it settles)
stripUpdate = function(why)
    if why == 'layout' then
        if ST.visible then layoutTimer:kill(); layoutTimer:resume() end
        return
    end
    if not stripWanted() then
        if ST.visible then stripHide() end
        return
    end
    local L = stripLayout()
    if not L then
        if ST.visible then stripHide() end
        return
    end
    local old = ST.L
    ST.visible = true
    if not old or old.tw ~= L.tw or old.th ~= L.th or old.n ~= L.n or not ST.row or ST.row.path ~= mp.get_property('path') then
        -- the pictures do not fit the new size: make new ones
        ST.L = L
        removePictures()
        local pos = mp.get_property_number('time-pos')
        if pos then
            if ST.row and ST.row.path == mp.get_property('path') then stripRequest(ST.row.start) else stripCenter(pos) end
        end
    else
        if old.x0 ~= L.x0 or old.y0 ~= L.y0 then
            removePictures()
            ST.row.L = L
        end
        ST.L = L
        local pos = mp.get_property_number('time-pos')
        if pos and not rowIndex(pos) and why == 'show' then stripCenter(pos) end
    end
    stripDraw()
end

stripHit = function(mx, my)
    if not ST.visible or not ST.L or not mx then return nil end
    local L = ST.L
    local bx0, by0, bx1, by1 = box(L)
    if mx < bx0 or mx > bx1 or my < by0 or my > by1 then return nil end
    if mx < L.x0 - 2.5 * L.gap - L.aw then return { kind = 'prev' } end
    if mx < L.x0 - L.gap then return { kind = 'fprev' } end
    if mx > L.x0 + L.total + 2.5 * L.gap + L.aw then return { kind = 'next' } end
    if mx > L.x0 + L.total + L.gap then return { kind = 'fnext' } end
    local i = math.floor((mx - L.x0 + L.gap / 2) / (L.tw + L.gap)) + 1
    return { kind = 'thumb', i = math.max(1, math.min(L.n, i)) }
end

stripClick = function(hit)
    if hit.kind == 'fprev' then frameStep(-1); return end
    if hit.kind == 'fnext' then frameStep(1); return end
    local r = ST.row
    if not r or r.L ~= ST.L then return end
    if hit.kind == 'thumb' then
        if r.pts[hit.i] then seekExact(r.pts[hit.i]) end
    elseif hit.kind == 'prev' then
        if r.pts[1] > 0.001 then stripRequest(r.pts[1] - (ST.L.n - 1) / r.fps) end
    elseif hit.kind == 'next' then
        if r.count >= ST.L.n then stripRequest(r.pts[r.count]) end
    end
end

-- picture settings changed: refresh the pictures in a moment so they match
local adjTimer = mp.add_timeout(0.7, function()
    if ST.visible and ST.row and not saved then stripRequest(ST.row.start) end
end)
adjTimer:kill()
stripAdjusted = function()
    if ST.visible and ST.row then adjTimer:kill(); adjTimer:resume() end
end

local playTimer = mp.add_timeout(0.35, function()
    if mp.get_property_bool('pause') == false and not F.busy and not F.switching then stripHide() end
end)
playTimer:kill()
mp.observe_property('pause', 'bool', function(_, paused)
    if paused then
        playTimer:kill()
        if not ST.visible then stripUpdate('show') end
    elseif ST.visible then
        -- frame steps unpause for a moment: hide only when playback really runs
        playTimer:kill()
        playTimer:resume()
    end
end)

mp.observe_property('time-pos', 'number', function(_, pos)
    if not ST.visible or not pos then return end
    if not rowIndex(pos) then
        moveTimer:kill()
        moveTimer:resume()
    end
    stripDraw()
end)

mp.register_event('file-loaded', function()
    stripHide()
    ST.row, ST.L = nil, nil
end)

-- the picture size is known only once the first frame is out: a file opened paused shows the strip then
mp.observe_property('video-out-params', 'native', function(_, p)
    if not p then return end
    if ST.visible then stripUpdate('layout')
    elseif mp.get_property_bool('pause') then stripUpdate('show') end
end)

mp.register_script_message('zp-strip', function()
    ST.on = not ST.on
    if ST.on then
        stripUpdate('show')
        mp.osd_message(mp.get_property_bool('pause') and 'แถบภาพเฟรม: เปิด' or 'แถบภาพเฟรม: เปิด (จะขึ้นเมื่อหยุดภาพ กด Space)', 1.5)
    else
        stripHide()
        mp.osd_message('แถบภาพเฟรม: ปิด   (กด J เพื่อเปิด)', 1.5)
    end
    saveState()
    if panelOn then drawPanel() end
end)

mp.register_event('shutdown', function()
    os.remove(STRIP_FILE .. '-1.bgra')
    os.remove(STRIP_FILE .. '-2.bgra')
end)

mp.register_script_message('zp-shot', function()
    -- the strip and the panel are not part of the picture
    local hadStrip, hadPanel = ST.visible, panelOn
    if hadStrip then removePictures(); stripOv:remove() end
    if hadPanel then panelOn = false; drawPanel() end
    mp.commandv('no-osd', 'screenshot', 'window')
    if hadPanel then panelOn = true; drawPanel() end
    if hadStrip then stripDraw() end
    mp.osd_message('บันทึกภาพที่เห็นอยู่ไว้บน Desktop แล้ว', 1.5)
end)

---------------------------------------------------------------- picture
local cmpLabel = mp.create_osd_overlay('ass-events')

local function endCompare(quiet)
    if not saved then return end
    setAll(saved)
    saved = nil
    applyShader()
    cmpLabel:remove()
    if not quiet then mp.osd_message('ภาพที่ปรับแล้ว', 0.8) end
end

endCompareHook = function() endCompare(true) end

mp.register_script_message('zp-compare', function()
    if saved then endCompare() else
        saved = {}
        for _, a in ipairs(ADJ) do saved[a.key] = getv(a.key) end
        setAll(DEFAULTS)
        cmpLabel.res_x, cmpLabel.res_y = 1280, 720
        cmpLabel.data = '{\\an7\\pos(24,60)\\fs30\\bord2\\1c&HFFFFFF&\\3c&H000000&}ต้นฉบับ  (กด D อีกครั้งเพื่อกลับ)'
        cmpLabel:update()
    end
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-adj', function(k, dir)
    local a = BYKEY[k]
    if not a then return end
    endCompare(true)
    local v = setv(k, getv(k) + a.st * tonumber(dir))
    mp.osd_message(a.label .. '  ' .. fmtv(a, v), 0.9)
    saveState()
    stripAdjusted()
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-preset', function(name)
    local p = PRESETS[name]
    if not p then return end
    endCompare(true)
    setAll(DEFAULTS)
    setAll(p.v)
    mp.osd_message('สูตร: ' .. p.name, 1.2)
    saveState()
    stripAdjusted()
    if panelOn then drawPanel() end
end)

mp.register_script_message('zp-scaler', function()
    scalerIdx = scalerIdx % #SCALERS + 1
    Q.fast = false
    applyScaler()
    local tips = { auto = '  (ลื่นตอนซูม/ลาก คมที่สุดเมื่อหยุด)', lanczos = '  (สำหรับเครื่องช้า)' }
    mp.osd_message('วิธีขยายภาพ: ' .. SCALERS[scalerIdx][2] .. (tips[SCALERS[scalerIdx][1]] or ''), 1.5)
    saveState()
    if panelOn then drawPanel() end
end)

---------------------------------------------------------------- panel
local panel = mp.create_osd_overlay('ass-events')
panel.z = 10

drawPanel = function()
    if not panelOn then panel:remove(); return end
    local RW, RH = 1280, 720
    panel.res_x, panel.res_y = RW, RH
    local w = 430
    local x0, y0 = RW - w - 16, 12
    local lh, fs = 18, 16
    local rows = {}
    local function head(t) rows[#rows + 1] = { head = t } end
    local function row(l, v, k) rows[#rows + 1] = { l = l, v = v, k = k } end
    local zoom = 2 ^ mp.get_property_number('video-zoom', 0)
    head('ภาพและการเล่น')
    row('ซูม', string.format('×%.1f', zoom), 'ล้อเมาส์  + −  0')
    row('ทัชแพด', TP.mode == 'auto' and 'อัตโนมัติ' or 'ปิด', 'Ctrl+T')
    row('ข้ามทีละ', step .. ' วินาที', '← →   [ ] เปลี่ยน')
    row('วิธีขยายภาพ', SCALERS[scalerIdx][2], 'P')
    head(saved and 'ปรับภาพ (กำลังแสดงต้นฉบับ)' or 'ปรับภาพ')
    for _, a in ipairs(ADJ) do
        local v = saved and saved[a.key] or getv(a.key)
        local shown = fmtv(a, v)
        if a.key == 'deblock' and effDeblock() > v + 1e-3 then shown = fmtv(a, effDeblock()) .. ' ซูม' end
        row(a.label, shown, a.keys)
    end
    row('แก้เฉพาะส่วน', S.area > 0.5 and 'ในกรอบ' or 'ทั้งจอ', 'Ctrl+ลาก   I')
    row('หาจุดเบลออัตโนมัติ', S.adapt > 0.5 and 'เปิด' or 'ปิด', 'U   Ctrl+U ดูจุด')
    head('สูตรสำเร็จ')
    row('F1 ปกติ', '', 'F2 คมชัด   F3 คลิปมืด')
    row('F4 แก้เบลอหนัก', '', 'F5 เปิดเงามืด')
    row('F6 กลางคืน/กล้องวงจรปิด', '', 'F7 ย้อนแสง')
    head('ปุ่มลัด')
    row('เทียบต้นฉบับ', '', 'D')
    row('ลากเลื่อนภาพ', '', 'คลิกซ้ายค้างแล้วลาก')
    row('ทีละเฟรม', '', ',  .   Shift + ล้อเมาส์')
    row('ทัชแพด: ซูม / เลื่อนภาพ', '', 'จีบนิ้ว   ใช้สองนิ้วลาก')
    row('แถบภาพเฟรม', ST.on and 'เปิด' or 'ปิด', 'J  (ขึ้นเมื่อหยุดภาพ)')
    local sp = mp.get_property_number('speed', 1)
    row('สโลว์โมชัน', sp < 0.999 and string.format('×%g', sp) or 'ปิด', 'G')
    row('เลือกวีดีโอจากโฟลเดอร์', '', 'H')
    row('คลิปก่อนหน้า / ถัดไป', '', 'PgUp  PgDn')
    row('เปิดไฟล์', '', 'O')
    row('จับภาพที่เห็น', '', 'Ctrl+S')
    row('เต็มจอ', '', 'F  ดับเบิลคลิก')
    row('ซ่อนแผงนี้', '', 'Tab  คลิกขวา')
    row('รุ่นโปรแกรม', UPD.installed and (VERSION .. ' → ' .. UPD.installed:gsub('^v', '')) or VERSION, 'F12 เช็กรุ่นใหม่')
    local h = 0
    for _, r in ipairs(rows) do h = h + (r.head and lh + 6 or lh) end
    h = h + 20
    local ass = assdraw.ass_new()
    ass:new_event()
    ass:append('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H1B1714&\\1a&H14&}')
    ass:draw_start()
    ass:round_rect_cw(x0, y0, x0 + w, y0 + h, 10)
    ass:draw_stop()
    local y = y0 + 10
    local function text(x, al, color, size, bold, t)
        ass:new_event()
        ass:append(string.format('{\\an%d\\pos(%d,%d)\\fs%d\\b%d\\bord0\\shad0\\1c&H%s&}%s', al, x, y, size, bold, color, esc(t)))
    end
    for _, r in ipairs(rows) do
        if r.head then
            y = y + 6
            text(x0 + 16, 7, ACCENT, fs, 1, r.head)
            y = y + lh
        else
            text(x0 + 16, 7, 'C8C2BC', fs, 0, r.l)
            if r.v ~= '' then text(x0 + 235, 9, 'FFFFFF', fs, 1, r.v) end
            text(x0 + w - 16, 9, 'A9A29A', fs - 1, 0, r.k)
            y = y + lh
        end
    end
    panel.data = ass.text
    panel:update()
end

mp.register_script_message('zp-panel', function()
    panelOn = not panelOn
    drawPanel()
    drawRegion()
    saveState()
    if ST.visible then stripUpdate() end
end)

---------------------------------------------------------------- opening files
local hint = mp.create_osd_overlay('ass-events')
mp.observe_property('idle-active', 'bool', function(_, idle)
    if idle then
        hint.res_x, hint.res_y = 1280, 720
        hint.data = '{\\an5\\pos(640,330)\\fs44\\b1\\bord0\\shad0\\1c&HFFFFFF&}ZoomPlayer\\N' ..
            '{\\fs24\\b0\\1c&HB0B0B0&}กด H เพื่อเลือกวีดีโอจากโฟลเดอร์ หรือลากไฟล์มาวางที่นี่\\N' ..
            'คลิกขวาหรือกด Tab เพื่อดูการตั้งค่าและปุ่มลัด'
        hint:update()
        stripHide()
    else
        hint:remove()
    end
end)

local PS = [[
Add-Type -AssemblyName System.Windows.Forms;
$o = New-Object System.Windows.Forms.Form -Property @{TopMost=$true; ShowInTaskbar=$false};
$d = New-Object System.Windows.Forms.OpenFileDialog;
$d.Title = 'ZoomPlayer - Open video';
$d.Filter = 'Video files|*.mp4;*.mkv;*.mov;*.avi;*.wmv;*.flv;*.webm;*.ts;*.m2ts;*.mts;*.m4v;*.3gp;*.mpg;*.mpeg;*.vob;*.dav;*.h264;*.h265;*.hevc;*.crdownload;*.octet-stream;*.part|All files|*.*';
if ($d.ShowDialog($o) -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false;
  [Console]::Write($d.FileName)
}
]]

local dialogOpen = false
local function openDialog()
    if not IS_WIN then mp.osd_message('ลากไฟล์วีดีโอมาวางที่หน้าต่างนี้', 3); return end
    if dialogOpen then return end
    dialogOpen = true
    mp.command_native_async({
        name = 'subprocess', playback_only = false, capture_stdout = true,
        args = { 'powershell', '-NoProfile', '-NonInteractive', '-STA', '-Command', PS },
    }, function(ok, res)
        dialogOpen = false
        if not ok or not res or res.status ~= 0 then
            mp.osd_message('เปิดหน้าต่างเลือกไฟล์ไม่ได้ ลากไฟล์มาวางที่หน้าต่างนี้แทนได้', 4)
            return
        end
        local path = (res.stdout or ''):gsub('^\239\187\191', ''):gsub('^%s+', ''):gsub('%s+$', '')
        if path ~= '' then mp.commandv('loadfile', path, 'replace') end
    end)
end
mp.register_script_message('zp-open', openDialog)

---------------------------------------------------------------- folder browser
-- H opens a full-window list of the videos and folders in a folder (Downloads to begin with).
-- One click on a video plays it, with the other videos of that folder queued around it
-- (PgUp / PgDn go to the previous / next one); one click on a folder opens it.
-- crdownload / part: downloads Chrome / Firefox have not finished (or saved under that name);
-- octet-stream: files saved from a site that sent no video type. mpv reads the content, not the name.
local VIDEO_EXT = {}
for e in ('mp4 mkv mov avi wmv flv webm ts m2ts mts m4v 3gp 3g2 mpg mpeg vob dav h264 h265 hevc 264 265 ogv rmvb rm asf divx f4v mxf crdownload octet-stream part'):gmatch('%S+') do
    VIDEO_EXT[e] = true
end
BR = { open = false, dir = nil, items = {}, top = 1, sel = 1, sort = 'date', buttons = {}, L = nil, err = nil }
local browserOv = mp.create_osd_overlay('ass-events')
browserOv.z = 20

local function slashDir(p)
    p = p:gsub('\\', '/')
    if not p:find('/$') then p = p .. '/' end
    return p
end

local function isDir(p) local i = p and utils.file_info(p); return i and i.is_dir end

local function homeDir()
    local h = os.getenv(IS_WIN and 'USERPROFILE' or 'HOME')
    if h and h ~= '' and not h:find('[\128-\255]') and isDir(h) then return slashDir(h) end
    -- a user name in Thai can come through garbled above; the desktop path from mpv is always right
    local desk = (mp.command_native({ 'expand-path', '~~desktop/' }) or ''):gsub('[/\\]+$', '')
    local up = utils.split_path(desk)
    return up and slashDir(up) or nil
end

local function places()
    local out, home = {}, homeDir()
    local function add(label, p) if p and isDir(p) then out[#out + 1] = { label = label, path = slashDir(p) } end end
    if home then add('ดาวน์โหลด', home .. 'Downloads') end
    add('เดสก์ท็อป', mp.command_native({ 'expand-path', '~~desktop/' }))
    if home then add('วีดีโอ', home .. 'Videos'); add('เอกสาร', home .. 'Documents') end
    if IS_WIN then
        for c in ('CDEFGHIJKLMNOPQRSTUVWXYZ'):gmatch('.') do
            if isDir(c .. ':/') then out[#out + 1] = { label = c .. ':', path = c .. ':/' } end
        end
    else
        add('/', '/')
    end
    return out
end

local function parentDir(d)
    if not d then return nil end
    local s = d:gsub('/+$', '')
    if s == '' or s:find('^%a:$') then return nil end
    local up = utils.split_path(s)
    return up and up ~= '' and slashDir(up) or nil
end

local function natKey(s)
    return s:lower():gsub('%d+', function(n) return string.format('%012d', tonumber(n) or 0) end)
end

local function scan()
    BR.items, BR.err = {}, nil
    if not BR.dir then return end
    local dirs = utils.readdir(BR.dir, 'dirs')
    local files = utils.readdir(BR.dir, 'files')
    if not dirs and not files then BR.err = 'เปิดโฟลเดอร์นี้ไม่ได้'; return end
    local ds, fs = {}, {}
    for _, n in ipairs(dirs or {}) do
        if not n:find('^[%.%$]') and n ~= 'System Volume Information' then
            local info = utils.file_info(BR.dir .. n)
            ds[#ds + 1] = { name = n, dir = true, path = BR.dir .. n .. '/', mtime = info and info.mtime or 0, key = natKey(n) }
        end
    end
    for _, n in ipairs(files or {}) do
        local ext = n:match('%.([%w%-]+)$')
        if ext and VIDEO_EXT[ext:lower()] then
            local info = utils.file_info(BR.dir .. n)
            fs[#fs + 1] = { name = n, path = BR.dir .. n, size = info and info.size or 0, mtime = info and info.mtime or 0, key = natKey(n) }
        end
    end
    local byDate = BR.sort == 'date'
    local function cmp(a, b)
        if byDate and a.mtime ~= b.mtime then return a.mtime > b.mtime end
        return a.key < b.key
    end
    table.sort(ds, function(a, b) return a.key < b.key end)
    table.sort(fs, cmp)
    for _, x in ipairs(ds) do BR.items[#BR.items + 1] = x end
    BR.nVideos = #fs
    for _, x in ipairs(fs) do BR.items[#BR.items + 1] = x end
end

local function fmtSize(b)
    if b >= 1e9 then return string.format('%.1f GB', b / 1e9) end
    if b >= 1e6 then return string.format('%.0f MB', b / 1e6) end
    return string.format('%.0f KB', b / 1e3)
end

local function browserLayout()
    local d = mp.get_property_native('osd-dimensions')
    if not d or not d.w or d.w < 200 then return nil end
    local W, H = d.w, d.h
    local fs = math.max(14, math.min(30, math.floor(H / 34)))
    local L = { W = W, H = H, fs = fs, x0 = math.floor(W * 0.05), x1 = math.floor(W * 0.95), y0 = math.floor(H * 0.05), y1 = math.floor(H * 0.95) }
    L.rh = math.floor(fs * 1.6)
    L.by = L.y0 + math.floor(fs * 2.6)            -- buttons row
    L.ly0 = L.by + math.floor(fs * 2.3)           -- list top
    L.ly1 = L.y1 - math.floor(fs * 2.0)           -- list bottom
    L.rows = math.max(1, math.floor((L.ly1 - L.ly0) / L.rh))
    return L
end

local function clampTop()
    local L = BR.L
    if not L then return end
    BR.sel = math.max(1, math.min(#BR.items, BR.sel))
    if BR.sel < BR.top then BR.top = BR.sel end
    if BR.sel >= BR.top + L.rows then BR.top = BR.sel - L.rows + 1 end
    BR.top = math.max(1, math.min(BR.top, math.max(1, #BR.items - L.rows + 1)))
end

local function textW(t, fs)
    local n = 0
    for _ in t:gmatch('[%z\1-\127\194-\244][\128-\191]*') do n = n + 1 end
    return math.floor(n * fs * 0.52)
end

local function browserDraw()
    if not BR.open then browserOv:remove(); return end
    local L = browserLayout()
    if not L then return end
    BR.L = L
    clampTop()
    local fs = L.fs
    local ass = assdraw.ass_new()
    local function rect(color, alpha, x0, y0, x1, y1, r)
        ass:new_event()
        ass:append(string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%s&}', color, alpha))
        ass:draw_start()
        if r then ass:round_rect_cw(x0, y0, x1, y1, r) else ass:rect_cw(x0, y0, x1, y1) end
        ass:draw_stop()
    end
    local function text(x, y, al, size, color, t, bold, clip)
        ass:new_event()
        ass:append(string.format('{\\an%d\\pos(%d,%d)\\fs%d\\b%d\\bord0\\shad0\\1c&H%s&%s}%s', al, x, y, size, bold and 1 or 0, color,
            clip and string.format('\\clip(%d,%d,%d,%d)', clip[1], clip[2], clip[3], clip[4]) or '', esc(t)))
    end
    rect('000000', '30', 0, 0, L.W, L.H)
    rect('1B1714', '08', L.x0, L.y0, L.x1, L.y1, 12)
    -- title and folder
    text(L.x0 + fs, L.y0 + math.floor(fs * 0.5), 7, math.floor(fs * 1.1), ACCENT, 'เลือกวีดีโอ', true)
    local where = BR.dir and BR.dir:gsub('/$', '') or 'เลือกไดรฟ์'
    text(L.x0 + fs * 7, L.y0 + math.floor(fs * 0.6), 7, fs, 'E0E0E0', where, false, { L.x0 + fs * 7, L.y0, L.x1 - fs, L.by - 4 })
    -- buttons
    BR.buttons = {}
    local bx = L.x0 + fs
    local bh = math.floor(fs * 1.7)
    local function button(label, act, on)
        local w = textW(label, fs) + fs
        if bx + w > L.x1 - fs then return end
        rect(on and '3A6B2A' or '3A3A3A', '00', bx, L.by, bx + w, L.by + bh, 6)
        text(bx + w / 2, L.by + bh / 2, 5, fs, 'FFFFFF', label)
        BR.buttons[#BR.buttons + 1] = { x0 = bx, x1 = bx + w, y0 = L.by, y1 = L.by + bh, act = act }
        bx = bx + w + math.floor(fs * 0.4)
    end
    button('↑ ขึ้นไป', 'up')
    button(BR.sort == 'date' and 'เรียง: ใหม่สุดก่อน' or 'เรียง: ชื่อ', 'sort')
    local curPath = mp.get_property('path')
    if curPath and not curPath:find('://') then
        local cd = utils.split_path(curPath)
        if cd and cd ~= '' then button('โฟลเดอร์คลิปนี้', { go = slashDir(cd) }) end
    end
    for _, p in ipairs(places()) do button(p.label, { go = p.path }, p.path == BR.dir) end
    -- list
    local cur = curPath and curPath:gsub('\\', '/')
    if BR.err or #BR.items == 0 then
        text(math.floor((L.x0 + L.x1) / 2), math.floor((L.ly0 + L.ly1) / 2), 5, fs, 'A0A0A0',
            BR.err or (BR.dir and 'ไม่มีวีดีโอในโฟลเดอร์นี้' or 'เลือกไดรฟ์ด้านบน'))
    end
    local nameX = L.x0 + fs * 2.6
    local infoX = L.x1 - fs
    for k = 0, L.rows - 1 do
        local i = BR.top + k
        local it = BR.items[i]
        if not it then break end
        local y = L.ly0 + k * L.rh
        if i == BR.sel then rect('3D3833', '00', L.x0 + fs * 0.5, y, L.x1 - fs * 0.5, y + L.rh - 2, 6) end
        local cy = y + L.rh / 2
        if it.dir then
            rect('3FB6E6', '00', L.x0 + fs * 1.1, cy - fs * 0.35, L.x0 + fs * 2, cy + fs * 0.4, 2)
            rect('3FB6E6', '00', L.x0 + fs * 1.1, cy - fs * 0.5, L.x0 + fs * 1.5, cy - fs * 0.3, 1)
        else
            ass:new_event()
            ass:append(string.format('{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&}', ACCENT))
            ass:draw_start()
            ass:move_to(L.x0 + fs * 1.2, cy - fs * 0.4)
            ass:line_to(L.x0 + fs * 1.9, cy)
            ass:line_to(L.x0 + fs * 1.2, cy + fs * 0.4)
            ass:draw_stop()
        end
        local playing = cur and it.path == cur
        local info = it.dir and '' or (fmtSize(it.size) .. '    ' .. os.date('%d/%m/%Y %H:%M', it.mtime))
        local infoW = it.dir and 0 or textW(info, fs - 2) + fs
        text(nameX, cy, 4, fs, playing and ACCENT or 'F0F0F0', it.name, playing, { nameX, y, infoX - infoW, y + L.rh })
        if not it.dir then text(infoX, cy, 6, fs - 2, 'A0A0A0', info) end
    end
    -- scroll bar
    if #BR.items > L.rows then
        local h = L.ly1 - L.ly0
        local th = math.max(fs, h * L.rows / #BR.items)
        local ty = L.ly0 + (h - th) * (BR.top - 1) / (#BR.items - L.rows)
        rect('5A5A5A', '00', L.x1 - fs * 0.45, ty, L.x1 - fs * 0.2, ty + th, 3)
    end
    text(L.x0 + fs, L.y1 - math.floor(fs * 0.6), 1, fs - 3, 'A9A29A',
        string.format('วีดีโอ %d ไฟล์     คลิกเพื่อเล่น / เปิดโฟลเดอร์     ล้อเมาส์ หรือ ↑ ↓ เลื่อน     Enter เล่น     Backspace ขึ้นไป     Esc หรือ H ปิด', BR.nVideos or 0))
    browserOv.res_x, browserOv.res_y = L.W, L.H
    browserOv.data = ass.text
    browserOv:update()
end

local function browseTo(dir, selectPath)
    BR.dir = dir and slashDir(dir) or nil
    BR.top, BR.sel = 1, 1
    scan()
    if selectPath then
        selectPath = selectPath:gsub('\\', '/')
        for i, it in ipairs(BR.items) do if it.path == selectPath then BR.sel = i end end
    end
    if BR.L then BR.top = math.max(1, BR.sel - math.floor(BR.L.rows / 2)) end
    browserDraw()
end

local closeBrowser
local function playFrom(i)
    local vids, at = {}, nil
    for _, it in ipairs(BR.items) do
        if not it.dir then
            vids[#vids + 1] = it.path
            if it == BR.items[i] then at = #vids end
        end
    end
    if not at then return end
    closeBrowser()
    -- the chosen video plays now; the others of the folder are queued in folder order around it
    mp.commandv('loadfile', vids[at], 'replace')
    for j = at + 1, #vids do mp.commandv('loadfile', vids[j], 'append') end
    local n = #vids - at + 1
    for j = 1, at - 1 do
        mp.commandv('loadfile', vids[j], 'append')
        mp.commandv('playlist-move', tostring(n + j - 1), tostring(j - 1))
    end
    mp.set_property_bool('pause', false)
    if #vids > 1 then mp.osd_message(string.format('คลิป %d / %d   (PgUp / PgDn คลิปก่อนหน้า / ถัดไป)', at, #vids), 2.5) end
end

local function activate(i)
    local it = BR.items[i]
    if not it then return end
    if it.dir then browseTo(it.path) else playFrom(i) end
end

local function goUp()
    local cur = BR.dir
    if not cur then return end
    browseTo(parentDir(cur), cur:gsub('/$', '') .. '/')
end

local function rowAt(mx, my)
    local L = BR.L
    if not L or mx < L.x0 or mx > L.x1 or my < L.ly0 or my >= L.ly0 + L.rows * L.rh then return nil end
    local i = BR.top + math.floor((my - L.ly0) / L.rh)
    return BR.items[i] and i or nil
end

local function browserClick()
    local mx, my = mp.get_mouse_pos()
    for _, b in ipairs(BR.buttons) do
        if mx >= b.x0 and mx <= b.x1 and my >= b.y0 and my <= b.y1 then
            if b.act == 'up' then goUp()
            elseif b.act == 'sort' then
                BR.sort = BR.sort == 'date' and 'name' or 'date'
                local keep = BR.items[BR.sel] and BR.items[BR.sel].path
                browseTo(BR.dir, keep)
                saveState()
            else browseTo(b.act.go) end
            return
        end
    end
    local i = rowAt(mx, my)
    if i then activate(i) end
end

-- a mouse notch scrolls 3 rows; a touchpad sends small fractional steps that add up to rows
local brAcc, brLast = 0, 0
local function browserWheel(e, dir)
    if e.event ~= 'press' and e.event ~= 'down' then return end
    local now = mp.get_time()
    if now - brLast > 0.35 or (brAcc > 0) ~= (dir > 0) then brAcc = 0 end
    brLast = now
    brAcc = brAcc + dir * 3 * (tonumber(e.scale) or 1)
    local n = brAcc >= 0 and math.floor(brAcc + 1e-6) or -math.floor(-brAcc + 1e-6)
    if n == 0 then return end
    brAcc = brAcc - n
    BR.top = BR.top + n
    BR.sel = math.max(1, BR.sel + n)
    browserDraw()
end

local BR_KEYS = {
    { 'MBTN_LEFT', browserClick }, { 'MBTN_LEFT_DBL', function() end },
    { 'WHEEL_UP', function(e) browserWheel(e, -1) end, 'complex' },
    { 'WHEEL_DOWN', function(e) browserWheel(e, 1) end, 'complex' },
    { 'UP', function() BR.sel = BR.sel - 1; browserDraw() end, true },
    { 'DOWN', function() BR.sel = BR.sel + 1; browserDraw() end, true },
    { 'PGUP', function() BR.sel = BR.sel - (BR.L and BR.L.rows or 10); browserDraw() end, true },
    { 'PGDWN', function() BR.sel = BR.sel + (BR.L and BR.L.rows or 10); browserDraw() end, true },
    { 'HOME', function() BR.sel = 1; browserDraw() end }, { 'END', function() BR.sel = #BR.items; browserDraw() end },
    { 'ENTER', function() activate(BR.sel) end }, { 'KP_ENTER', function() activate(BR.sel) end },
    { 'BS', goUp }, { 'LEFT', goUp }, { 'RIGHT', function() if BR.items[BR.sel] and BR.items[BR.sel].dir then activate(BR.sel) end end },
    { 'ESC', function() closeBrowser() end }, { 'h', function() closeBrowser() end }, { 'H', function() closeBrowser() end },
    { '้', function() closeBrowser() end }, { 'MBTN_RIGHT', function() closeBrowser() end },
}

closeBrowser = function()
    if not BR.open then return end
    BR.open = false
    for k, b in ipairs(BR_KEYS) do mp.remove_key_binding('zp-browser-' .. k) end
    browserOv:remove()
    if BR.dir then saveState() end
    if mp.get_property_bool('pause') then stripUpdate('show') end
end

local function openBrowser()
    if BR.open then closeBrowser(); return end
    BR.open = true
    stripHide()
    for k, b in ipairs(BR_KEYS) do
        mp.add_forced_key_binding(b[1], 'zp-browser-' .. k, b[2], { repeatable = b[3] == true, complex = b[3] == 'complex' })
    end
    local cur = mp.get_property('path')
    local start, sel = nil, nil
    if cur and not cur:find('://') then
        local cd = utils.split_path(cur)
        if cd and cd ~= '' and isDir(cd) then start, sel = cd, cur end
    end
    if not start and BR.last and isDir(BR.last) then start = BR.last end
    if not start then
        local p = places()
        start = p[1] and p[1].path
    end
    BR.L = browserLayout()
    browseTo(start, sel)
end
mp.register_script_message('zp-browse', openBrowser)

mp.observe_property('mouse-pos', 'native', function(_, m)
    if not BR.open or not m then return end
    local i = rowAt(m.x, m.y)
    if i and i ~= BR.sel then BR.sel = i; browserDraw() end
end)
mp.observe_property('osd-dimensions', 'native', function() if BR.open then browserDraw() end end)

---------------------------------------------------------------- updates
-- Every few hours (and when F12 is pressed) the player asks GitHub for the latest release.
-- When it is newer, the small update package (settings, scripts and filters, plus the program
-- itself only when that changed) is downloaded and unpacked over this folder in the background.
-- Files the player has already loaded are not touched in memory, so the new version starts the
-- next time the program is opened. Personal settings (zoomplayer-state.json) are never replaced.
local UPDATE_EVERY = 6 * 3600
local UPDATE_OK = IS_WIN or os.getenv('ZP_UPDATE_TEST') ~= nil

local function verNum(v)
    local a, b, c = tostring(v or ''):match('^v?(%d+)%.(%d+)%.?(%d*)')
    if not a then return nil end
    return tonumber(a) * 1000000 + tonumber(b) * 1000 + (tonumber(c) or 0)
end

local PS_HEAD = "$ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue'; " ..
    "[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false; " ..
    "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; " ..
    "$ua = 'ZoomPlayer-updater'; "

local function myPid()
    local ok, pid = pcall(utils.getpid)
    return ok and tonumber(pid) or nil
end

local function powershell(script, cb)
    mp.command_native_async({
        name = 'subprocess', playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { 'powershell', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script },
    }, cb)
end

local function patEsc(s) return (s:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0')) end

local function installUpdate(tag, url, name, manual)
    local pid = myPid()
    if not pid then return end
    if manual then mp.osd_message('กำลังดาวน์โหลดรุ่น ' .. tag:gsub('^v', '') .. ' ...', 30) end
    -- the folder of the running ZoomPlayer.exe is found from its process id, so folder names
    -- in any language work; a running program file can be renamed but not overwritten
    local script = PS_HEAD ..
        "$d = Split-Path (Get-Process -Id " .. pid .. ").Path; " ..
        "$t = Join-Path $env:TEMP 'zoomplayer-update-" .. pid .. "'; " ..
        "if (Test-Path $t) { Remove-Item -Recurse -Force $t }; New-Item -ItemType Directory -Force $t | Out-Null; " ..
        "$z = Join-Path $t 'u.zip'; " ..
        "Invoke-WebRequest -UseBasicParsing -TimeoutSec 300 -UserAgent $ua -Uri '" .. url .. "' -OutFile $z; " ..
        "Expand-Archive -Force -Path $z -DestinationPath (Join-Path $t 'x'); " ..
        "$s = Join-Path $t 'x\\ZoomPlayer'; " ..
        "if (-not (Test-Path (Join-Path $s 'portable_config\\scripts\\zoomplayer.lua'))) { throw 'bad package' }; " ..
        "$null = robocopy $s $d /E /XF ZoomPlayer.exe zoomplayer-state.json /R:2 /W:1 /NP /NFL /NDL /NJH /NJS; " ..
        "if ($LASTEXITCODE -ge 8) { throw ('copy failed ' + $LASTEXITCODE) }; " ..
        "$e = Join-Path $s 'ZoomPlayer.exe'; " ..
        "if (Test-Path $e) { $o = Join-Path $d 'ZoomPlayer.exe.old'; if (Test-Path $o) { Remove-Item -Force $o }; " ..
        "Move-Item -Force (Join-Path $d 'ZoomPlayer.exe') $o; Copy-Item -Force $e (Join-Path $d 'ZoomPlayer.exe') }; " ..
        "Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $t; [Console]::Write('ZP-UPDATED')"
    powershell(script, function(ok, res)
        UPD.busy = false
        if ok and res and res.status == 0 and (res.stdout or ''):find('ZP-UPDATED', 1, true) then
            UPD.installed = tag
            mp.msg.info('updated to ' .. tag)
            mp.osd_message(string.format('อัปเดต ZoomPlayer เป็นรุ่น %s แล้ว%s\nปิดแล้วเปิดโปรแกรมใหม่เพื่อใช้รุ่นใหม่',
                tag:gsub('^v', ''), name ~= '' and ('  (' .. name .. ')') or ''), 8)
            if panelOn then drawPanel() end
        else
            mp.msg.warn('update failed: ' .. tostring(res and (res.stderr or res.error_string)))
            if manual then mp.osd_message('อัปเดตไม่สำเร็จ ลองใหม่ภายหลัง หรือดาวน์โหลดเองที่ github.com/' .. REPO .. '/releases', 6) end
        end
    end)
end

local function checkUpdate(manual)
    if not UPDATE_OK then
        if manual then mp.osd_message('อัปเดตอัตโนมัติใช้ได้บน Windows', 2) end
        return
    end
    if UPD.busy then return end
    if UPD.installed then
        if manual then mp.osd_message('ติดตั้งรุ่น ' .. UPD.installed:gsub('^v', '') .. ' แล้ว ปิดแล้วเปิดโปรแกรมใหม่เพื่อใช้', 4) end
        return
    end
    UPD.busy = true
    if manual then mp.osd_message('กำลังเช็กรุ่นใหม่...', 10) end
    local pid = myPid()
    local script = PS_HEAD ..
        (pid and ("try { $o = Join-Path (Split-Path (Get-Process -Id " .. pid .. ").Path) 'ZoomPlayer.exe.old'; " ..
                  "if (Test-Path $o) { Remove-Item -Force $o } } catch {}; ") or '') ..
        "$r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 20 -UserAgent $ua -Uri 'https://api.github.com/repos/" .. REPO .. "/releases/latest'; " ..
        "$a = @($r.assets | Where-Object { $_.name -eq 'ZoomPlayer-update.zip' })[0]; " ..
        "$n = [string][char]10; [Console]::Write('TAG=' + $r.tag_name + $n + 'URL=' + $a.browser_download_url + $n + 'NAME=' + $r.name + $n)"
    powershell(script, function(ok, res)
        UPD.last = os.time()
        saveState()
        local out = (ok and res and res.status == 0 and res.stdout) or ''
        local tag = out:match('TAG=(v?%d+%.%d+%.?%d*)%s')
        local url = out:match('URL=(https://github%.com/' .. patEsc(REPO) .. '/releases/download/[%w%._%-/]+%.zip)%s')
        local name = (out:match('NAME=([^\r\n]*)') or ''):gsub('[\'{}\\]', '')
        if not tag then
            UPD.busy = false
            mp.msg.verbose('update check: no answer ' .. tostring(res and res.stderr))
            if manual then mp.osd_message('เช็กรุ่นใหม่ไม่ได้ (ไม่ได้ต่ออินเทอร์เน็ต?)', 3) end
            return
        end
        if not url or verNum(tag) <= verNum(VERSION) then
            UPD.busy = false
            if manual then mp.osd_message('ใช้รุ่นล่าสุดอยู่แล้ว (' .. VERSION .. ')', 3) end
            return
        end
        installUpdate(tag, url, name, manual)
    end)
end
mp.register_script_message('zp-update', function() checkUpdate(true) end)

---------------------------------------------------------------- start
loadState()
applyShader()
applyScaler()
if panelOn then mp.add_timeout(0.2, drawPanel) end
mp.register_event('shutdown', saveState)
-- a quiet check a few seconds after start, at most every few hours
mp.add_timeout(5, function()
    local now = os.time()
    if UPD.last > now or now - UPD.last >= UPDATE_EVERY then checkUpdate(false) end
end)
-- opened by double-clicking the program itself: show the file picker right away
mp.add_timeout(0.5, function()
    if mp.get_property_number('playlist-count', 0) == 0 then openBrowser() end
end)
