set config "amiga"
set board "tang_primer25k"
set xml_enable [list "FX68K" "KICKSWITCH" "JTAGSELN" "IDE" "RTC" "HDMI"]
cd ..
source ./scripts/update_xml.tcl
