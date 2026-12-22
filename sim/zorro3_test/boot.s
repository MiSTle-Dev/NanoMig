| Zorro III test rom. Result block at $7f00, board list at $7000
 .globl _start
 .equ RES,0x7f04
_start: .word 0x1111,0x4ef9
 .long 0xf80030,0xf80008
 .org 0x30
 move.l #40000,%d0
1: subq.l #1,%d0
 bne 1b
 lea 0x6000,%a7
 move.b #3,0xbfe201
 move.b #2,0xbfe001
 move.w #0x7fff,0xdff09a
 move.w #0x7fff,0xdff096
 move.l CACHE(%pc),%d0
 beq 1f                 | 0 also runs on the 68000
 movec %d0,%cacr
1: lea vec(%pc),%a0
 lea 8.w,%a1
 move.w #253,%d0
2: move.l %a0,(%a1)+
 dbra %d0,2b
 lea 0x7000,%a0
 move.w #0x3bf,%d0
3: clr.l (%a0)+
 dbra %d0,3b
 move.l #0xffffffff,RES
| ---- autoconfig -----------------------------------------------------------
 move.l #1,RES+4
 lea 0xe80000,%a2
 lea 0x7000,%a3
 moveq #0,%d7           | board count
 move.w #0x4000,%d6     | next zorro 3 base
cfg: moveq #0,%d2
 bsr rdreg              | er_Type (not inverted)
 move.l %d0,%d3
 cmp.b #0xff,%d3
 beq cfgend
 tst.b %d3            | nothing answers any more
 beq cfgend
 move.l %d3,(%a3)
 moveq #4,%d2
 bsr rdinv
 move.l %d0,4(%a3)      | product
 moveq #8,%d2
 bsr rdinv
 move.l %d0,8(%a3)      | flags
 moveq #0x10,%d2
 bsr rdinv
 move.l %d0,12(%a3)     | manufacturer hi
 moveq #0x14,%d2
 bsr rdinv
 move.l %d0,16(%a3)     | manufacturer lo
 moveq #0x24,%d2
 bsr rdinv
 move.l %d0,20(%a3)     | serial lsb
 addq.l #1,%d7
 move.b %d3,%d0
 and.b #0xc0,%d0
 cmp.b #0x80,%d0
 beq z3
 move.l #0x00200000,24(%a3)
 move.b #0x00,0x4a(%a2)
 move.b #0x20,0x48(%a2)
 bra next
z3: move.w %d6,24(%a3)
 move.b #0x00,0x48(%a2)
 move.w %d6,0x44(%a2)
 add.w #0x100,%d6
next: lea 32(%a3),%a3
 cmp.l #6,%d7
 bne cfg
cfgend: move.l %d7,0x7f18
| ---- undecoded space ------------------------------------------------------
 cmp.w #0x4000,%d6
 beq nound
 move.l #2,RES+4
 move.l #0x11223344,0x100000
 move.l #0x55667788,0x42100000
 move.l #0x55667788,0x3f100000
 move.l #0x55667788,0xff100000
 move.l #0x55667788,0x41500000
 lea 0x100000,%a0
 move.l (%a0),%d0
 move.l #0x11223344,%d1
 bsr check
 lea 0x42100000,%a0
 move.l (%a0),%d0
 moveq #-1,%d1
 bsr check
 lea 0x41500000,%a0
 move.l (%a0),%d0
 bsr check
nound:
| ---- address uniqueness over all ram --------------------------------------
 move.l #3,RES+4
 bsr romsum
 move.l %d0,0x7f20
 moveq #0,%d5           | pass 0: write, pass 1: verify
pass: lea regions(%pc),%a4
rgn: move.l (%a4)+,%a0
 move.l (%a4)+,%d4      | end
 beq passend
 move.l (%a4)+,%d3      | stride
 cmp.l #0x40000000,%a0
 bcs 1f
 cmp.w #0x4000,%d6      | no zorro 3
 beq rgn
1: cmp.l #0x00200004,%a0
 bne 1f
 cmp.l #0xc0,0x7000     | only with zorro 2 board (type $e0)
 bcs rgn
1: move.l %a0,%d1
 not.l %d1
 ror.l #7,%d1
 tst.l %d5
 bne 2f
 move.l %d1,(%a0)
 bra 3f
2: move.l (%a0),%d0
 bsr check
3: add.l %d3,%a0
 cmp.l %d4,%a0
 bcs 1b
 bra rgn
passend: addq.l #1,%d5
 cmp.l #3,%d5
 bne pass
 bsr romsum
 move.l 0x7f20,%d1
 bsr check
 cmp.w #0x4000,%d6
 beq alldone
| ---- sizes, misaligned, across the boards ---------------------------------
 move.l #4,RES+4
 lea 0x40fffffd,%a0
 move.l #0xa1b2c3d4,0x40fffffc
 move.l #0x01020304,0x41000000
 move.l #0xdeadbeef,(%a0)
 move.l (%a0),%d0
 move.l #0xdeadbeef,%d1
 bsr check
 move.l 0x40fffffc,%d0
 move.l #0xa1deadbe,%d1
 bsr check
 move.l 0x41000000,%d0
 move.l #0xef020304,%d1
 bsr check
 move.w #0x5a5a,0x41000002
 move.b #0x77,0x41000001
 move.l 0x41000000,%d0
 move.l #0xef775a5a,%d1
 bsr check
| ---- code in both boards ----------------------------------------------------
 move.l #5,RES+4
 move.l #0x40876540,%a1
 bsr runit
 move.l #0x413f0000,%a1
 bsr runit
 move.l #0x40000002,%a1
 bsr runit
| ---- fpu operands and stack in zorro 3 ram --------------------------------
.ifdef FPU
 move.l #6,RES+4
 move.l #0x40c00000,%a5
 move.l #0x400921fb,(%a5)
 move.l #0x54442d18,4(%a5)
 fmove.d (%a5),%fp0
 fadd.d (%a5)+,%fp0
 fmove.x %fp0,(%a5)
 fmove.x (%a5)+,%fp1
 fmovem.x %fp0-%fp1,-(%a5)
 fmovem.x (%a5)+,%fp2-%fp3
 fmove.d %fp3,-(%a5)
 move.l %a5,%a0
 move.l (%a5),%d0
 move.l #0x401921fb,%d1
 bsr check
 move.l 4(%a5),%d0
 move.l #0x54442d18,%d1
 bsr check
.endif
alldone: clr.l RES
stop: move.w #0x1234,0x7f00
4: bra 4b
| move a longword from here to the board, run code there
runit: lea code(%pc),%a0
 move.l %a1,%a4
 moveq #(codeend-code)/2-1,%d0
1: move.w (%a0)+,(%a1)+
 dbra %d0,1b
 move.l CACHE(%pc),%d0
 beq 2f
 moveq #9,%d0
 movec %d0,%cacr
2: move.l %a4,%a0
 jsr (%a4)
 move.l #5050,%d1
 bra check
code: move.l %a7,%a6
 lea 0x40400000,%a7     | stack in zorro 3 ram as well
 moveq #100,%d2
 moveq #0,%d0
1: move.l %d2,-(%a7)
 add.l (%a7)+,%d0
 subq.l #1,%d2
 bne 1b
 move.l %a6,%a7
 rts
codeend:
| compare d0 with d1, a0 = address
check: cmp.l %d0,%d1
 bne 1f
 rts
1: move.l %a0,RES+8
 move.l %d0,RES+12
 move.l %d1,RES+16
 move.l #1,RES
 bra stop
vec: move.w 6(%a7),RES+2
 move.w #0xeeee,RES
 move.l 2(%a7),RES+8
 bra stop
romsum: lea 0xf80000,%a0
 moveq #0,%d0
 move.w #511,%d1
1: add.l (%a0)+,%d0
 rol.l #1,%d0
 dbra %d1,1b
 rts
| register d2 -> d0, two nibbles
rdreg: move.b (%a2,%d2.w),%d0
 and.l #0xf0,%d0
 move.b 2(%a2,%d2.w),%d1
 lsr.b #4,%d1
 or.b %d1,%d0
 rts
rdinv: bsr rdreg
 not.b %d0
 rts
 .balign 4
| the same offset in every 32k block: any two addresses that share a
| memory cell because of a missing or swapped address bit collide
regions: .long 0x00080004,0x00200000,0x8000
 .long 0x00200004,0x00a00000,0x8000
 .long 0x00c00004,0x00d80000,0x8000
 .long 0x40000004,0x41000000,0x8000
 .long 0x41000004,0x41400000,0x8000
| the lower address bits
 .long 0x40308000,0x40310000,4
 .long 0x413f8000,0x41400000,0x14
 .long 0,0
 .org 0x1000
CDUMMY: .long 0
CACHE: .long 1
