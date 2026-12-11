set config "amiga"
set board "tang_nano20k_aga"
set xml_enable [list "KICKSWITCH" "FASTMEM_5_5MB" "IDE" "TG68K" "AGA" "CACHE" "TURBO" "TG68K_MENU_NO_010" "AT_MODEM" "HDMI" "DRIVE_SOUNDS" "DB9A" "DB9B" "MIDI" "TURBO_DATA"]
cd ..
source ./scripts/update_xml.tcl
