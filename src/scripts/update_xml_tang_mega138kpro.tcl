set config "amiga"
set board "tang_mega138kpro"
set xml_enable [list "FX68K" "KICKSWITCH" "JTAGSELN" "IDE" "RTC" "HDMI" "LCD" "PA" "TG68K" "AGA" "CACHE" "TURBO" "RAM32" "TG68K_MENU_ALL" "AT_MODEM" "TURBO_DATA"]
cd ..
source ./scripts/update_xml.tcl
