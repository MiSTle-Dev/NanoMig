// fpu_config.v
//
// Has to be the first source file of the project: it enables the MC68881
// for all following files. Only used by nanomig_xl_fpu.ldf (LFE5U-45F).

`define ENABLE_FPU
