--[[
@title SX280 Adaptive ETTR-HDR (DNG)
@chdk_version 1.4
@param a EV-Schrittweite (1=1EV,2=2EV)
@default a 2
@param b Ziel-ISO (80-400)
@default b 80
@param c Wide f/4.0 erzwingen (1/0)
@default c 1
--]]

-- Strategie G: Sauberes 3er-12-Bit-DNG HDR Bracketing mit festem Av & ISO
-- Variiert ausschliesslich die Belichtungszeit (Tv96), damit Schaerfentiefe
-- und Rauschcharakteristik fuer die PC Mertens-Exposure-Fusion identisch bleiben.

local ev_step = math.max(1, math.min(3, a)) * 96
local target_iso = math.max(80, b)
local use_f4 = (c == 1)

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

print("=== SX280 ETTR-HDR BRACKET ===")

set_config_value(1020, 1) -- save_raw = 1
set_config_value(1036, 1) -- dng_raw = 1
set_config_value(1037, 0) -- DNG 1.3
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
local sv96 = sv96_market_to_real(iso_to_sv96(target_iso))
local base_av = av96_m
if use_f4 and zoom <= 20 then
    base_av = 384 -- f/4.0
end
-- APEX-Belichtungskompensation: Basis-Tv96 an Ziel-ISO/Blende anpassen
local base_tv = math.max(-192, math.min(1056, tv96_m + (sv96 - sv96_m) - (base_av - av96_m)))
print(string.format("Basis: Tv96=%d | Av96=%d | ISO=%d", base_tv, base_av, target_iso))

set_aflock(1)
set_aelock(1)
release("shoot_half")
wait_shoot_idle(2000)
sleep(200)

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

-- Reihenfolge: Unterbelichtet (Lichter retten), Normal, Ueberbelichtet (Schatten retten)
local offsets = { ev_step, 0, -ev_step }
local labels = { string.format("-%dEV", a), "0EV", string.format("+%dEV", a) }
local captured = {}

for i = 1, 3 do
    local v_now = get_vbatt() or 4000
    if v_now > 0 and v_now < 3350 then
        print(string.format("SCHUTZ-STOPP: Akku %d mV < 3350 mV!", v_now))
        break
    end
    local tv = math.max(-192, math.min(1056, base_tv + offsets[i]))
    local exp = safe_shoot(sv96, base_av, tv)
    if exp then
        table.insert(captured, exp)
        print(string.format("  [%s] CRW_%04d.DNG (Tv96=%d)", labels[i], exp, tv))
    else
        print(string.format("  [%s] FEHLER: Aufnahme uebersprungen!", labels[i]))
    end
end

set_aelock(0)
set_aflock(0)

if #captured >= 2 then
    os.mkdir("A/CHDK")
    os.mkdir("A/CHDK/LOGS")
    local logf = io.open("A/CHDK/LOGS/hdr_batches.jsonl", "a")
    if logf then
        local nums = table.concat(captured, ",")
        logf:write(string.format(
            '{"type":"hdr","shots":[%s],"ev_step":%d,"base_tv96":%d,"av96":%d,"sv96":%d,"zoom":%d}\n',
            nums, a, base_tv, base_av, sv96, zoom
        ))
        logf:close()
    end
    print("=== HDR BRACKET FERTIG ===")
    print("Manifest -> CHDK/LOGS/hdr_batches.jsonl")
else
    print("ABBRUCH: Zu wenige gultige Aufnahmen fuer HDR!")
end
