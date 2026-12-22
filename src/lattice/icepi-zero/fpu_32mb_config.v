// fpu_32mb_config.v
//
// Has to be the first source file of the project: it enables the features
// below for all following files. Only used by nanomig_xl_fpu_32mb.ldf
// (LFE5U-45F).

`define ENABLE_FPU       // MC68881
`define ENABLE_Z3        // 32 bit 68020 mode with 4MB Zorro III fast ram
`define ENABLE_Z3_32MB   // another 16MB Zorro III fast ram, uses all 32MB sdram

// OSD menu with the additional "68020 32bit" cpu
`define AMIGA_XML_HEX "amiga_xl_32mb_xml.hex"
