--[[
@title SX280 DoF Focus Stacker (DNG)
@chdk_version 1.4
@param a Start-Distanz (mm)
@default a 150
@param b End-Distanz (mm)
@default b 1500
@param c Max Bilder (3-25)
@default c 12
@param d Ueberlappung (%)
@default d 30
--]]

-- Strategie G: DoF-berechnetes Praezisions-Focus-Bracketing fuer Makro & Landschaft
-- Nutzt get_dofinfo() dynamisch an jeder Fokusposition mit 30% DoF-Ueberlappung.

local start_mm = math.max(50, a)
local end_mm = math.max(start_mm + 20, b)
local max_shots = math.max(3, math.min(25, c))
local overlap = math.max(10, math.min(60, d))

local rec, vid, mode = get_mode()
if not rec then
    print("FEHLER: Bitte in Aufnahmemodus wechseln!")
    return
end

if vid or not get_raw_support() then
    print("Hinweis: Modus ohne DNG-Support -> wechsle zu P-Modus")
    set_capture_mode(2) -- MODE_P
    sleep(700)
    rec, vid, mode = get_mode()
end

if not rec or vid or not get_raw_support() then
    print("FEHLER: 12-Bit DNG im aktuellen Modus nicht aktiv!")
    print("Bitte Moduswahlrad auf P, Av, Tv oder M drehen.")
    return
end

local vbatt = get_vbatt() or 0
local t_cmos = get_temperature(1) or 25
if vbatt > 0 and vbatt < 3400 then
    print(string.format("STOPP: Akku schwach (%d mV)", vbatt))
    return
end
if vbatt > 0 and vbatt < 3500 then
    print(string.format("WARNUNG: Akku niedrig (%d mV)", vbatt))
end
if t_cmos > 58 then
    print(string.format("STOPP: CMOS Temp hoch (%d C)", t_cmos))
    return
end

print("=== SX280 DOF FOCUS STACK ===")

set_config_value(1020, 1) -- save_raw = 1
set_config_value(1036, 1) -- dng_raw = 1
set_config_value(1037, 0) -- DNG 1.3
set_prop(12, 0)           -- Continuous-AF aus (wichtig fuer shooting_can_focus)
set_prop(298, 0)          -- Servo-AF aus

local function wait_shoot_idle(timeout_ms)
    local w0 = get_tick_count()
    while get_shooting() and (get_tick_count() - w0) < timeout_ms do
        sleep(25)
    end
    return not get_shooting()
end

press("shoot_half")
local t0 = get_tick_count()
while get_shooting() ~= true and (get_tick_count() - t0) < 3000 do
    sleep(20)
end

local tv96_m = get_tv96()
local av96_m = get_av96()
local sv96_m = get_sv96()
local zoom = get_zoom()
local sv96 = sv96_market_to_real(iso_to_sv96(80))
local av96 = av96_m
if zoom <= 20 then
    av96 = 384 -- f/4.0 Sweet Spot (vermeidet Beugung ab f/5.6)
end
-- APEX-Belichtungskompensation: Tv96 an ISO 80 / f/4.0 anpassen
local tv96 = math.max(-192, math.min(1056, tv96_m + (sv96 - sv96_m) - (av96 - av96_m)))
print(string.format("Basis: Tv96=%d | Av96=%d | ISO=80", tv96, av96))

set_aelock(1)
release("shoot_half")
wait_shoot_idle(2000)
sleep(200)

-- WICHTIG auf SX280HS: CAM_SD_OVER_IN_AFL fehlt, daher blockiert set_aflock(1) set_focus()!
-- Stattdessen set_mf(1) (CAM_SD_OVER_IN_MF=1) nutzen, mit Bypass-Fallback falls MF verweigert.
local mf_active = (set_mf(1) ~= 0)
local used_bypass = false
if not mf_active then
    set_focus_interlock_bypass(1)
    used_bypass = true
end

local function safe_shoot(sv_val, av_val, tv_val)
    for attempt = 1, 2 do
        wait_shoot_idle(4000)
        set_sv96(sv_val)
        set_av96_direct(av_val)
        set_tv96_direct(tv_val)
        local before_cnt = get_exp_count()
        shoot()
        wait_shoot_idle(5000)
        local w1 = get_tick_count()
        while get_exp_count() == before_cnt and (get_tick_count() - w1) < 1500 do
            sleep(50)
        end
        local after_cnt = get_exp_count()
        if after_cnt > before_cnt then
            sleep(250)
            return after_cnt
        end
        print(string.format("  WARNUNG: Versuch %d ohne Ausloesung (exp=%d), wiederhole...", attempt, after_cnt))
        sleep(300)
    end
    return nil
end

local dist = start_mm
local captured = {}
for i = 1, max_shots do
    if dist > end_mm then break end
    local v_now = get_vbatt() or 4000
    if v_now > 0 and v_now < 3350 then
        print(string.format("SCHUTZ-STOPP: Akku %d mV < 3350 mV!", v_now))
        break
    end
    local foc_ok = set_focus(dist)
    sleep(300)
    if not foc_ok then
        print(string.format("  WARNUNG: set_focus(%dmm) abgelehnt!", dist))
    end
    local dof = get_dofinfo()
    local exp = safe_shoot(sv96, av96, tv96)
    local dof_mm = (dof and dof.dof and dof.dof > 0) and dof.dof or math.max(15, (dist * 12) / 100)
    if exp then
        table.insert(captured, exp)
        print(string.format("  [%d] CRW_%04d @ %dmm (DoF=%dmm)", i, exp, dist, dof_mm))
    else
        print(string.format("  [%d] FEHLER: Aufnahme @ %dmm uebersprungen!", i, dist))
    end

    local step = math.max(8, (dof_mm * (100 - overlap)) / 100)
    dist = dist + step
end

if used_bypass then set_focus_interlock_bypass(0) end
if mf_active then set_mf(0) end
set_aelock(0)

if #captured >= 2 then
    os.mkdir("A/CHDK")
    os.mkdir("A/CHDK/LOGS")
    local logf = io.open("A/CHDK/LOGS/stack_batches.jsonl", "a")
    if logf then
        local nums = table.concat(captured, ",")
        logf:write(string.format(
            '{"type":"focus_stack","shots":[%s],"start_mm":%d,"end_mm":%d,"zoom":%d}\n',
            nums, start_mm, end_mm, zoom
        ))
        logf:close()
    end
    print("=== FOCUS STACK FERTIG ===")
    print("Manifest -> CHDK/LOGS/stack_batches.jsonl")
else
    print("ABBRUCH: Zu wenige gultige Aufnahmen fuer Focus Stack!")
end
