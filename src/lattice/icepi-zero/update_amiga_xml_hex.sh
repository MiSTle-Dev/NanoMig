#!/bin/sh
xmlstarlet ed -d '//comment()' amiga.xml | xmllint --noblanks - | gzip | xxd -c1 -p > amiga_xml.hex
