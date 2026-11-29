--[[
@title SX280 MFNR Burst (RAW Stack)
@chdk_version 1.4
@param a Anzahl Bilder (2-16)
@default a 4
@param b Ziel-ISO (0=Auto,80-800)
@default b 80
@param c Wide f/4.0 erzwingen (1/0)
@default c 1
@param d Freihand-Schutz (1=1/15s,0=Aus)
@default d 1
--]]

-- Strategie G: In-Camera Multi-Frame Noise Reduction Burst Capture
-- Nimmt N identisch belichtete 12-Bit DNGs auf und schreibt ein Batch-Manifest
-- fuer die automatische Ausrichtung + Rauschreduktion am PC (sx280_pro_pipeline.py).

local n_shots = math.max(2, math.min(16, a))
local target_iso = b
local use_f4 = (c == 1)
local handheld_guard = (d ~= 0)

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

print("=== SX280 MFNR BURST (DNG) ===")

-- Sicherstellen, dass 12-Bit DNG 1.3 aktiv ist
set_config_value(1020, 1) -- save_raw = 1
set_config_value(1036, 1) -- dng_raw = 1
set_config_value(1037, 0) -- dng_version = 0 (DNG 1.3)
set_prop(298, 0)          -- Servo-AF aus

local function wait_shoot_idle(timeout_ms)
    local w0 = get_tick_count()
    while get_shooting() and (get_tick_count() - w0) < timeout_ms do
        sleep(25)
    end
    return not get_shooting()
end

-- Belichtung und Fokus einmalig sauber einmessen
press("shoot_half")
local t0 = get_tick_count()
while get_shooting() ~= true and (get_tick_count() - t0) < 3000 do
    sleep(20)
end

local tv96_m = get_tv96()
local av96_m = get_av96()
local sv96_m = get_sv96()
local zoom = get_zoom()
local focus_mm = get_focus()

local av96 = av96_m
if use_f4 and zoom <= 20 then
    -- f/4.0 = 384 Av96 (Sweet Spot im Weitwinkel)
    av96 = 384
end

local sv96 = sv96_m
if target_iso > 0 then
    sv96 = sv96_market_to_real(iso_to_sv96(target_iso))
end

-- APEX-Belichtungskompensation: Tv96 anpassen wenn SV96/AV96 geaendert wurden
local tv96 = tv96_m + (sv96 - sv96_m) - (av96 - av96_m)
if handheld_guard and target_iso > 0 and tv96 < 384 then
    -- Freihand-Schutz: Zeit nicht langsamer als 1/15s (384) solange ISO <= 800 reicht
    local sv96_max = sv96_market_to_real(iso_to_sv96(800))
    local shift = math.min(384 - tv96, math.max(0, sv96_max - sv96))
    sv96 = sv96 + shift
    tv96 = tv96 + shift
end
tv96 = math.max(-192, math.min(1056, tv96))
local eff_iso = sv96_to_iso(sv96_real_to_market(sv96))
print(string.format("Bilder:%d | ISO:%d | Tv96:%d | %dmV", n_shots, eff_iso, tv96, vbatt))

set_aflock(1)
set_aelock(1)
release("shoot_half")
wait_shoot_idle(2000)
sleep(200)

local function safe_shoot(sv_val, av_val, tv_val)
    for attempt = 1, 2 do
        wait_shoot_idle(4000)
        if sv_val then set_sv96(sv_val) end
        if av_val then set_av96_direct(av_val) end
        if tv_val then set_tv96_direct(tv_val) end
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

local captured = {}
for i = 1, n_shots do
    local v_now = get_vbatt() or 4000
    if v_now > 0 and v_now < 3350 then
        print(string.format("SCHUTZ-STOPP: Akku %d mV < 3350 mV!", v_now))
        break
    end
    local shot_cnt = safe_shoot(
        (target_iso > 0) and sv96 or nil,
        (use_f4 and zoom <= 20) and av96 or nil,
        tv96
    )
    if shot_cnt then
        table.insert(captured, shot_cnt)
        print(string.format("  [%d/%d] CRW_%04d.DNG (exp=%d)", i, n_shots, shot_cnt, shot_cnt))
    else
        print(string.format("  [%d/%d] FEHLER: Aufnahme uebersprungen!", i, n_shots))
    end
end

set_aelock(0)
set_aflock(0)

if #captured >= 2 then
    os.mkdir("A/CHDK")
    os.mkdir("A/CHDK/LOGS")
    local logf = io.open("A/CHDK/LOGS/mfnr_batches.jsonl", "a")
    if logf then
        local nums = table.concat(captured, ",")
        logf:write(string.format(
            '{"type":"mfnr","shots":[%s],"tv96":%d,"av96":%d,"sv96":%d,"zoom":%d,"focus_mm":%d,"vbatt":%d,"t_cmos":%d}\n',
            nums, tv96, av96, sv96, zoom, focus_mm, get_vbatt() or 0, get_temperature(1) or 0
        ))
        logf:close()
    end
    print("=== MFNR BURST FERTIG ===")
    print("Manifest -> CHDK/LOGS/mfnr_batches.jsonl")
else
    print("ABBRUCH: Zu wenige gultige Aufnahmen fuer MFNR!")
end
