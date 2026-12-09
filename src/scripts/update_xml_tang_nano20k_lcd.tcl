set config "amiga"
set board "tang_nano20k_lcd"
set xml_enable [list "FX68K" "KICKSWITCH" "FASTMEM_5_5MB" "IDE" "LCD" "PA"]
cd ..
source ./scripts/update_xml.tcl
