--[[
@title SX280 Video Pro & Schutzwaechter
@chdk_version 1.4
@param a Tv-Sperre (0=Auto,60=1/60,120=1/120)
@default a 60
@param b ISO-Sperre (0=Auto,80-800)
@default b 100
@param c Min Akku-Spannung (mV)
@default c 3450
--]]

-- Strategie G: Sichere manuelle Videobelichtung + Echtzeit Akku-/Thermik-Waechter
-- Respektiert Anti-Brick-Policy: kein Schreibzugriff auf PROPCASE_IS_MODE (145),
-- keine Hardware-Register-Hacks, sauberer Abbruch vor Unterspannung/Ueberhitzung.

local target_tv_denom = a
local target_iso = b
local min_vbatt = math.max(3250, c)

local rec, vid, mode = get_mode()
if not rec then
    print("FEHLER: Bitte in Aufnahmemodus wechseln!")
    return
end

local vbatt0 = get_vbatt() or 4000
local t_cmos0 = get_temperature(1) or 25
if vbatt0 > 0 and vbatt0 < min_vbatt then
    print(string.format("STOPP: Akku zu schwach (%d mV < %d mV)", vbatt0, min_vbatt))
    return
end
if t_cmos0 >= 58 then
    print(string.format("STOPP: CMOS Temp hoch (%d C >= 58 C)", t_cmos0))
    return
end

local function denom_to_tv96(d)
    if d <= 0 then return nil end
    if d == 30 then return 480 end
    if d == 50 then return 544 end
    if d == 60 then return 576 end
    if d == 100 then return 640 end
    if d == 120 then return 672 end
    if d == 250 then return 768 end
    return seconds_to_tv96(1, d)
end

local tv96_lock = denom_to_tv96(target_tv_denom)
local sv96_market_lock = (target_iso > 0) and iso_to_sv96(target_iso) or nil
local sv96_lock = sv96_market_lock and sv96_market_to_real(sv96_market_lock) or nil

print("=== SX280 VIDEO PRO WAECHTER ===")
print(string.format("Tv=%s | ISO=%s | MinV=%dmV",
    tv96_lock and ("1/"..tostring(target_tv_denom)) or "Auto",
    sv96_lock and tostring(target_iso) or "Auto",
    min_vbatt))
print("Hinweis: Beim Zoomen nicht abrupt die Richtung wechseln.")
print("MENU druecken zum Beenden.")

local is_rec = (get_movie_status() == 4)
if not is_rec then
    click("video")
    sleep(800)
end

local warned_low_v = false
while true do
    if is_pressed("menu") then
        print("Abbruch durch Benutzer (MENU).")
        break
    end

    local v = get_vbatt() or 4000
    local tc = get_temperature(1) or 25
    if v > 0 and v < min_vbatt then
        print(string.format("SCHUTZ-STOPP: Akku %d mV < %d mV!", v, min_vbatt))
        break
    end
    if not warned_low_v and v > 0 and v < (min_vbatt + 80) then
        print(string.format("WARNUNG: Akku-Spannung sinkt (%d mV)!", v))
        warned_low_v = true
    end
    if tc >= 58 then
        print(string.format("SCHUTZ-STOPP: CMOS %d C >= 58 C!", tc))
        break
    end

    if get_movie_status() == 4 then
        if tv96_lock then
            set_prop(264, tv96_lock) -- PROPCASE_TV2
            set_prop(265, tv96_lock) -- PROPCASE_TV
        end
        if sv96_lock then
            set_prop(249, sv96_market_lock) -- PROPCASE_SV_MARKET
            set_prop(346, sv96_lock)        -- PROPCASE_SV
            set_prop(79, 0)                 -- PROPCASE_DELTA_SV
        end
    end

    sleep(100)
end

if get_movie_status() == 4 then
    click("video")
    sleep(600)
end
print("=== VIDEO PRO BEENDET ===")
