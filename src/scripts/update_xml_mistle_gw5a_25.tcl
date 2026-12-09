set config "amiga"
set board "mistle_gw5a_25"
set xml_enable [list "FX68K" "KICKSWITCH" "MIDI" "FASTMEM_8MB" "DB9A" "DB9B" "IDE" "RTC" "HDMI"]
cd ..
source ./scripts/update_xml.tcl
