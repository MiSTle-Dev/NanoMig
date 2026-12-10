set config "amiga"
set board "mistle_gw5a_25_aga"
set xml_enable [list "KICKSWITCH" "MIDI" "FASTMEM_8MB" "DB9A" "DB9B" "IDE" "RTC" "HDMI" "TG68K" "AGA" "CACHE" "TURBO" "RAM32" "TG68K_MENU_ALL" "AT_MODEM" "TURBO_DATA"]
cd ..
source ./scripts/update_xml.tcl
