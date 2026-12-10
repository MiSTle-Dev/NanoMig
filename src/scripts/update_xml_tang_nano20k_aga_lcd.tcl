set config "amiga"
set board "tang_nano20k_aga_lcd"
set xml_enable [list "KICKSWITCH" "FASTMEM_5_5MB" "IDE" "TG68K" "AGA" "CACHE" "TURBO" "TG68K_MENU_NO_010" "LCD" "PA" "AT_MODEM" "TURBO_DATA"]
cd ..
source ./scripts/update_xml.tcl
