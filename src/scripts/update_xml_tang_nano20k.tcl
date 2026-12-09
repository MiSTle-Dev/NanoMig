set config "amiga"
set board "tang_nano20k"
set xml_enable [list "FX68K" "KICKSWITCH" "FASTMEM_5_5MB" "IDE" "HDMI" "DRIVE_SOUNDS" "DB9A" "DB9B" "MIDI"]
cd ..
source ./scripts/update_xml.tcl
