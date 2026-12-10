set config "amiga"
set board "tang_primer25k_aga"
set xml_enable [list "KICKSWITCH" "JTAGSELN" "IDE" "RTC" "HDMI" "TG68K" "AGA" "CACHE" "TURBO" "RAM32" "TG68K_MENU_ALL" "AT_MODEM" "TURBO_DATA"]
cd ..
source ./scripts/update_xml.tcl
