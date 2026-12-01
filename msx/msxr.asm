;==============================================================================
; MSXR - MSXDrop remote: a resident agent for MSX-BASIC.
;
; BLOAD"MSXR.BIN",R in direct mode. The installer types
;   CLEAR200,<newhimem>:DEFUSR=<install2>:Q=USR(0)
; into the keyboard buffer, so BASIC itself makes room for a small stub
; under HIMEM. The real code lives in a mapper segment of its own (needs
; the DOS 2 / Nextor mapper support routines), so BASIC keeps its memory.
;
; The stub hooks H.CHGE. Whenever BASIC waits for a key, the agent talks to
; the PC (port 8092, a persistent TCP connection opened by the MSX) until a
; key is in the keyboard buffer: the PC can type keys and read the screen.
;
; Frames both ways: type (1 byte), length (2 bytes, LE), payload.
;   PC -> MSX  K text    keys to type (the MSX answers k when it typed them)
;              S         read the text screen
;              P         ping
;   MSX -> PC  H name    hello / heartbeat
;              S hdr+txt screen: mode, width, rows, csrx, csry, stride, text
;              k         keys typed
;              P         pong
;==============================================================================

; --- BIOS / system
RDSLT:          equ     000Ch
CALSLT:         equ     001Ch
CHPUT:          equ     00A2h
EXTBIO:         equ     0FFCAh
BDOS_B:         equ     0F37Dh
_OPEN:          equ     43h
_FFIRST:        equ     40h
_CREATE:        equ     44h
_CLOSE:         equ     45h
_READ:          equ     48h
_WRITE:         equ     49h
_DELETE:        equ     4Dh
_RENAME:        equ     4Eh
_FLUSH:         equ     5Fh
H_CHGE:         equ     0FDC2h
H_ERRO:         equ     0FFB1h
HIMSAV:         equ     0F349h
PROCNM:         equ     0FD89h
SAVTXT:         equ     0F6AFh
SAVSTK:         equ     0F6B1h
NEWSTT:         equ     4601h
HIMEM:          equ     0FC4Ah
ARG:            equ     0F847h
JIFFY:          equ     0FC9Eh
EXPTBL:         equ     0FCC1h
SLTTBL:         equ     0FCC5h
LINLEN:         equ     0F3B0h
CRTCNT:         equ     0F3B1h
TXTNAM:         equ     0F3B3h
TXTCGP:         equ     0F3B7h
T32CGP:         equ     0F3C1h
T32COL:         equ     0F3BFh
RG4SAV:         equ     0F3E3h          ; VDP R4: pattern table / 800h
RG3SAV:         equ     0F3E2h          ; VDP R3: blink table (TEXT2), low
RG10SAV:        equ     0FFE9h          ; VDP R10: blink table, high
RG12SAV:        equ     0FFEBh          ; VDP R12: blink colours
RG13SAV:        equ     0FFECh          ; VDP R13: blink period
BAKCLR:         equ     0F3EAh
CUR_COLOR:      equ     13              ; cursor colour while MSXR waits
T32NAM:         equ     0F3BDh
SCRMOD:         equ     0FCAFh
CSRY:           equ     0F3DCh
CSRX:           equ     0F3DDh
PUTPNT:         equ     0F3F8h
GETPNT:         equ     0F3FAh
KEYBUF:         equ     0FBF0h
KEYEND:         equ     0FC18h

; --- TCP/IP UNAPI
TCPIP_GET_IPINFO: equ   2
TCPIP_UDP_OPEN: equ     8
TCPIP_UDP_CLOSE: equ    9
TCPIP_UDP_RCV:  equ     12
TCPIP_TCP_OPEN: equ     13
TCPIP_TCP_ABORT: equ    15
TCPIP_TCP_STATE: equ    16
TCPIP_TCP_SEND: equ     17
TCPIP_TCP_RCV:  equ     18
TCPIP_WAIT:     equ     29
ERR_BUFFER:     equ     13
TCP_ESTABLISHED: equ    4

ANN_PORT:       equ     8091
REMOTE_OFFSET:  equ     2               ; remote port = announced HTTP port + 2
DEF_REMOTE:     equ     8092
T_DISC:         equ     300             ; announcement wait before the gateway

; --- Timing, in jiffies
ERR_NO_FREE_CONN: equ   9
T_RETRY:        equ     120             ; between connection attempts
T_ESTAB:        equ     300             ; to reach ESTABLISHED
T_BEAT:         equ     120             ; heartbeat to the PC
T_DEAD:         equ     600             ; silence from the PC before reconnecting
T_SEND:         equ     180             ; to push one frame out

;==============================================================================
; BLOAD header and installer (runs at B000h in BASIC's own memory)
;==============================================================================

        org     0B000h-7
        db      0FEh
        dw      INSTALL, BIN_END-1, INSTALL

INSTALL:
        jp      INSTALL1
INSTALL2_ENT:
        jp      INSTALL2

;--- Step 1, from BLOAD ,R: check the system and type the CLEAR line.
INSTALL1:
        ld      hl,S_TITLE
        call    PUTS
        ; already there?
        ld      a,(H_CHGE)
        cp      0C3h
        jr      nz,.new
        ld      hl,(H_CHGE+1)
        ld      de,STUB_SIG-STUB_HOOK
        add     hl,de
        ld      de,SIG
        ld      b,4
.cmp:   ld      a,(de)
        cp      (hl)
        jr      nz,.new
        inc     hl
        inc     de
        djnz    .cmp
        ld      hl,S_ALREADY
        jp      PUTS
.new:
        call    GET_MAPPER
        ld      hl,S_NOMAPPER
        jp      c,PUTS
        ; any TCP/IP UNAPI implementation?
        ld      hl,S_TCPIP
        ld      de,ARG
        ld      bc,7
        ldir
        xor     a
        ld      b,0
        ld      de,2222h
        call    EXTBIO
        ld      a,b
        or      a
        ld      hl,S_NOUNAPI
        jp      z,PUTS

        ; new HIMEM, even, with room for the stub
        ld      hl,(HIMEM)
        ld      de,STUB_LEN
        or      a
        sbc     hl,de
        res     0,l
        ld      (NEWHIM),hl

        ; "CLEAR200,<newhim>:DEFUSR=<install2>:Q=USR(0)" + CR into KEYBUF
        ld      de,LINE
        ld      hl,S_CLEAR
        call    STRCPY
        ld      hl,(NEWHIM)
        call    DEC16
        ld      hl,S_DEFUSR
        call    STRCPY
        ld      hl,INSTALL2_ENT
        call    DEC16
        ld      hl,S_USR
        call    STRCPY                  ; DE = end of line
        ld      hl,LINE
.type:  ld      a,(hl)
        or      a
        ret     z
        push    hl
        call    PUTKEY
        pop     hl
        inc     hl
        jr      .type

;--- Step 2, from USR after CLEAR: segment, stub and hook.
INSTALL2:
        call    GET_MAPPER
        ret     c
        ld      a,1                     ; system segment, survives NEW/RUN
        ld      b,0                     ; primary mapper
        call    MAP_ALL
        ld      hl,S_NOSEG
        jp      c,PUTS
        ld      (SEGNUM),a

        ; copy the segment image with WR_SEG (it maps through page 2)
        ld      hl,SEG_IMAGE
        ld      de,8000h
        ld      bc,SEG_LEN
.copy:  push    bc
        push    hl
        push    de
        ex      de,hl                   ; HL = target, DE = source
        ld      a,(de)
        ld      e,a
        ld      a,(SEGNUM)
        call    MAP_WR                  ; A = segment, HL = address, E = byte
        pop     de
        pop     hl
        pop     bc
        inc     hl
        inc     de
        dec     bc
        ld      a,b
        or      c
        jr      nz,.copy
        ei

        ; stub under HIMEM, patched with our segment and the mapper routines
        ld      hl,STUB_IMAGE
        ld      de,(HIMEM)
        ld      (STUB_BASE),de
        ld      bc,STUB_LEN
        ldir
        ; relocate
        ld      ix,RELOCS
        ld      b,NRELOCS
.rel:   ld      l,(ix+0)
        ld      h,(ix+1)
        ld      de,(STUB_BASE)
        add     hl,de                   ; HL = address of the word
        ld      a,(hl)
        add     a,e
        ld      (hl),a
        inc     hl
        ld      a,(hl)
        adc     a,d
        ld      (hl),a
        inc     ix
        inc     ix
        djnz    .rel
        ; segment and mapper routines
        ld      ix,(STUB_BASE)
        ld      de,VSEG
        add     ix,de
        ld      a,(SEGNUM)
        ld      (ix+0),a
        ld      ix,(STUB_BASE)
        ld      de,J_GET
        add     ix,de
        ld      hl,(MAPJT)
        ld      de,27h                  ; GET_P2
        add     hl,de
        ld      (ix+1),l
        ld      (ix+2),h
        ld      de,0FFFDh               ; PUT_P2 = GET_P2 - 3
        add     hl,de
        ld      (ix+4),l
        ld      (ix+5),h
        ; DOS 2 puts the top of the TPA at HIMSAV when it starts (CALL SYSTEM),
        ; and Disk BASIC builds its work area under it. Move it below the stub
        ; so neither of them overwrites it.
        ld      hl,(STUB_BASE)
        ld      de,(HIMSAV)
        or      a
        sbc     hl,de
        jr      nc,.himok
        ld      hl,(STUB_BASE)
        ld      (HIMSAV),hl
.himok:
        ; chain the hooks
        di
        ld      hl,H_CHGE
        ld      de,STUB_OLD
        ld      bc,STUB_HOOK
        call    CHAIN
        ld      hl,H_ERRO
        ld      de,STUB_OLDE
        ld      bc,STUB_ERRO
        call    CHAIN
        ei
        ld      hl,S_ACTIVE
        jp      PUTS

;--- Hook HL: its 5 bytes go to stub offset DE, then it jumps to offset BC
CHAIN:
        push    hl
        push    bc
        ld      hl,(STUB_BASE)
        add     hl,de
        ex      de,hl                   ; DE = stub copy
        pop     bc
        pop     hl
        push    hl
        push    bc
        ld      bc,5
        ldir
        pop     bc
        pop     hl
        ld      (hl),0C3h
        inc     hl
        push    hl
        ld      hl,(STUB_BASE)
        add     hl,bc
        ex      de,hl
        pop     hl
        ld      (hl),e
        inc     hl
        ld      (hl),d
        ret

;--- Mapper support routines: CY if missing. MAPJT = jump table.
GET_MAPPER:
        xor     a
        ld      de,0402h
        call    EXTBIO
        or      a
        scf
        ret     z
        ld      (MAPJT),hl
        or      a
        ret

MAP_ALL:
        push    hl
        ld      hl,(MAPJT)
        ex      (sp),hl
        ret                             ; ALL_SEG = +0

MAP_WR:
        push    hl
        push    de
        ld      hl,(MAPJT)
        ld      de,9                    ; WR_SEG
        add     hl,de
        pop     de
        ex      (sp),hl
        ret

;--- Put A in the keyboard buffer
PUTKEY:
        di
        ld      hl,(PUTPNT)
        ld      (hl),a
        inc     hl
        ld      a,l
        cp      KEYEND and 0FFh
        jr      nz,.ok
        ld      hl,KEYBUF
.ok:    ld      (PUTPNT),hl
        ei
        ret

;--- Copy the zero-terminated string at HL to DE (DE ends on the zero)
STRCPY:
        ld      a,(hl)
        ld      (de),a
        or      a
        ret     z
        inc     hl
        inc     de
        jr      STRCPY

;--- Write HL in decimal at DE, zero terminated (DE ends on the zero)
DEC16:
        ld      bc,-10000
        call    .dig
        ld      bc,-1000
        call    .dig
        ld      bc,-100
        call    .dig
        ld      bc,-10
        call    .dig
        ld      a,l
        add     a,'0'
        ld      (de),a
        inc     de
        xor     a
        ld      (de),a
        ret
.dig:   ld      a,'0'-1
.l:     inc     a
        add     hl,bc
        jr      c,.l
        sbc     hl,bc
        ld      (de),a
        inc     de
        ret

PUTS:   ld      a,(hl)
        or      a
        ret     z
        call    CHPUT
        inc     hl
        jr      PUTS

SIG:            db      "MSXR"
S_TCPIP:        db      "TCP/IP",0
S_TITLE:        db      "MSXR 0.1 - MSXDrop remoto",13,10,0
S_ALREADY:      db      "Ya esta activo.",13,10,0
S_NOMAPPER:     db      "Necesita Nextor o MSX-DOS 2 (mapper).",13,10,0
S_NOUNAPI:      db      "No hay TCP/IP UNAPI.",13,10,0
S_NOSEG:        db      "No hay segmentos libres.",13,10,0
S_ACTIVE:       db      "MSXR activo: el PC ya puede conectar.",13,10,0
S_CLEAR:        db      "CLEAR200,",0
S_DEFUSR:       db      ":DEFUSR=",0
S_USR:          db      ":Q=USR(0)",13,0
MAPJT:          dw      0
NEWHIM:         dw      0
STUB_BASE:      dw      0
SEGNUM:         db      0
LINE:           ds      48

;==============================================================================
; Stub: copied under HIMEM. Maps our segment into page 2 and calls it.
;==============================================================================

STUB_IMAGE:
        .phase  0
STUB_START:
STUB_SIG:       db      "MSXR"
STUB_HOOK:                              ; H.CHGE: BASIC waits for a key
        push    af
        push    bc
        push    de
        push    hl
        push    ix
        push    iy
R1:     call    MAPIN
        call    8000h                   ; agent: serve the PC
R2:     call    MAPOUT
        pop     iy
        pop     ix
        pop     hl
        pop     de
        pop     bc
        pop     af
STUB_OLD:       ds      5,0C9h          ; previous H.CHGE

STUB_ERRO:                              ; H.ERRO: maybe our CALL
        push    de
        push    hl
        ld      a,e
        cp      2                       ; Syntax error, as after an unknown CALL
        jr      nz,ERRO_NO
        ld      hl,PROCNM
        ld      a,(hl)
        cp      'M'
        jr      nz,ERRO_NO
        inc     hl
        ld      a,(hl)
        cp      'S'
        jr      nz,ERRO_NO
        inc     hl
        ld      a,(hl)
        cp      'X'
        jr      nz,ERRO_NO
        inc     hl
        ld      a,(hl)
        cp      'R'
        jr      nz,ERRO_NO
        inc     hl
        ld      a,(hl)
        or      a
        jr      nz,ERRO_NO
        ; the statement text may live in page 2: copy it to page 3 first
        ld      hl,(SAVTXT)
R3:     ld      de,STUB_TXT
        ld      bc,64
        ldir
R4:     call    MAPIN
R5:     ld      hl,STUB_TXT
        call    8003h                   ; A = 0 not ours, else BC = length
        push    af
        push    bc
R6:     call    MAPOUT
        pop     bc
        pop     af
        or      a
        jr      z,ERRO_NO
        ; continue with the next statement
        pop     hl
        pop     de
        ld      hl,(SAVTXT)
        add     hl,bc
        ld      sp,(SAVSTK)
        jp      NEWSTT
ERRO_NO: pop     hl
        pop     de
STUB_OLDE:      ds      5,0C9h          ; previous H.ERRO

MAPIN:
R7:     call    J_GET
R8:     ld      (VSAVE),a
R9:     ld      a,(VSEG)
R10:    jp      J_PUT
MAPOUT:
R11:    ld      a,(VSAVE)
R12:    jp      J_PUT
J_GET:  jp      0                       ; GET_P2
J_PUT:  jp      0                       ; PUT_P2
VSEG:           db      0
VSAVE:          db      0
STUB_TXT:       ds      64
STUB_END:
        .dephase
RELOCS:         dw      R1+1, R2+1, R3+1, R4+1, R5+1, R6+1, R7+1, R8+1, R9+1, R10+1, R11+1, R12+1
NRELOCS:        equ     12
STUB_LEN:       equ     STUB_END-STUB_START

;==============================================================================
; Agent: runs in its own segment, mapped in page 2
;==============================================================================

SEG_IMAGE:
        .phase  8000h
SEG_START:
        jp      POLL                    ; 8000h: from H.CHGE
        jp      CALL_CMD                ; 8003h: from H.ERRO

; --- state
BUSY:           db      0
INITED:         db      0
DISABLED:       db      0
UMODE:          db      0               ; 1 ROM, 2 RAM helper, 3 page 3
USEG:           db      0               ; USEG/USLOT read together into IY
USLOT:          db      0
UENTRY:         dw      0
NSTATE:         db      0               ; 0 discover, 1 open, 2 wait, 3 run
UDPCONN:        db      0FFh
CONN:           db      0
SRV_IP:         ds      4
SRV_PORT:       dw      0
T_NEXT:         dw      0               ; jiffy for the next attempt
T_START:        dw      0
T_RX:           dw      0
T_TX:           dw      0
RXLEN:          dw      0
PENDLEN:        dw      0
PENDPOS:        dw      0
KDUE:           db      0
FRAME:          ds      3               ; header of the frame being sent

; --- buffers after the image (uninitialised)
RXBUF:          equ     0A000h          ; 4 KB: a 2 KB data frame fits twice
RXMAX:          equ     4096
PEND:           equ     0B000h          ; 1 KB of keys to type
PENDMAX:        equ     1024
UDPBUF:         equ     0B400h          ; 64
PBLK:           equ     0B440h          ; TCP_OPEN parameters
FIB:            equ     0B480h          ; 64
SCRBUF:         equ     0B500h          ; 6 + 80*27; also the upload buffer
UPCHUNK:        equ     2048
BLKSAVE:        equ     0BD80h          ; TEXT2 blink table, saved
BLKWORK:        equ     0BE90h          ; and the one with only the cursor
BLKLEN:         equ     270             ; 80 x 27 bits

;--- Entry from the stub: serve the PC until a key is waiting
POLL:
        ld      a,(BUSY)
        or      a
        ret     nz
        inc     a
        ld      (BUSY),a
        ld      a,(INITED)
        or      a
        call    z,INIT
        ld      a,(DISABLED)
        or      a
        jr      nz,.out
        call    FEED_KEYS
        call    KEY_WAITING
        jr      nz,.out
        call    CUR_SHOW                ; CHGET draws it only after this hook
.loop:  call    FEED_KEYS
        ld      a,(XFER)
        or      a
        jr      nz,.xfer                ; a key must not cut a file in half
        call    KEY_WAITING
        jr      nz,.done
.net:   ei
        halt                            ; one network call per interrupt: INL
                                        ; skips its own work (and the keyboard)
                                        ; when the interrupt finds it busy
        call    NET_STEP
        jr      .loop
.xfer:  ld      hl,(T_XFER)
        ld      de,T_DEAD
        add     hl,de
        call    PASSED
        call    c,XFER_ABORT
        ld      a,(NSTATE)
        cp      3
        call    nz,XFER_ABORT           ; connection lost
        jr      .net
.done:  call    CUR_HIDE
.out:   xor     a
        ld      (BUSY),a
        ret

;--- Cursor in text modes, as the BIOS draws it: the character under the
;    cursor goes to pattern 255, inverted, and 255 goes on the screen.
CUR_SHOW:
        xor     a
        ld      (CURON),a
        call    TEXT_GEOM
        ret     c
        ; HL = name table + (CSRY-1)*stride + left + CSRX-1
        ld      a,(CSRY)
        dec     a
        ld      b,a
        ld      a,(STRIDE)
        ld      e,a
        ld      d,0
        ld      hl,(NAMBASE)
        inc     b
        jr      .m1
.m:     add     hl,de
.m1:    djnz    .m
        ld      a,(LEFT)
        ld      e,a
        add     hl,de
        ld      a,(CSRX)
        dec     a
        ld      e,a
        add     hl,de
        ld      (CURADR),hl
        ld      bc,1
        ld      de,CURCHR
        call    VRAM_READ
        ; pattern of that character, inverted, into pattern 255
        ld      a,(CURCHR)
        ld      l,a
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        ld      de,(PATBASE)
        add     hl,de
        ld      bc,8
        ld      de,CURPAT
        call    VRAM_READ
        ld      hl,CURPAT
        ld      b,8
.inv:   ld      a,(hl)
        cpl
        ld      (hl),a
        inc     hl
        djnz    .inv
        ld      hl,(PATBASE)
        ld      de,255*8
        add     hl,de
        ld      de,CURPAT
        ld      bc,8
        call    VRAM_WRITE
        ld      hl,(CURADR)
        ld      de,FF_BYTE
        ld      bc,1
        call    VRAM_WRITE
        call    BLINK_ON
        ld      a,1
        ld      (CURON),a
        ret

CUR_HIDE:
        ld      a,(CURON)
        or      a
        ret     z
        xor     a
        ld      (CURON),a
        ld      hl,(CURADR)
        ld      de,CURCHR
        ld      bc,1
        call    VRAM_WRITE
        jp      BLINK_OFF

;--- In 80 columns (TEXT2) the cursor gets colour CUR_COLOR: it shows that
;    the PC can drive this MSX. The cell gets the blink attribute, R12 the
;    colours and R13 = F0h (on time, no off time: the R12 colours stay).
;    In SCREEN 1 the cursor is character 255: its colour group (248-255)
;    gets CUR_COLOR. TEXT1 has one colour for all the text: no change there.
BLINK_ON:
        ld      a,(STRIDE)
        cp      32
        jp      z,.g1
        cp      80
        ret     nz
        ; The blink table may hold garbage (nobody clears it, and R13 = 0
        ; hides it): save it, clear it but for the cursor, restore later.
        ld      hl,(CURADR)
        ld      de,(NAMBASE)
        or      a
        sbc     hl,de                   ; cell number
        ld      a,l
        and     7
        ld      b,a
        srl     h
        rr      l
        srl     h
        rr      l
        srl     h
        rr      l                       ; byte in the blink table
        push    hl
        ld      a,80h                   ; bit 7 is the leftmost cell
        inc     b
        jr      .s1
.s:     rrca
.s1:    djnz    .s
        ld      (BLKMASK),a
        ld      a,(RG3SAV)              ; base = (R3 & F8h) << 6 + R10 << 14
        and     0F8h
        rrca
        rrca
        ld      c,a
        ld      a,(RG10SAV)
        and     3
        rrca
        rrca
        or      c
        ld      h,a
        ld      l,0
        ld      (BLKADR),hl
        ld      de,BLKSAVE
        ld      bc,BLKLEN
        call    VRAM_READ
        ld      hl,BLKWORK
        ld      de,BLKWORK+1
        ld      bc,BLKLEN-1
        ld      (hl),0
        ldir
        pop     de
        ld      hl,BLKWORK
        add     hl,de
        ld      a,(BLKMASK)
        ld      (hl),a
        ld      hl,(BLKADR)
        ld      de,BLKWORK
        ld      bc,BLKLEN
        call    VRAM_WRITE
        ld      a,(BAKCLR)
        and     0Fh
        or      CUR_COLOR*16
        ld      c,12
        call    SETREG
        ld      a,0F0h
        ld      c,13
        call    SETREG
        ld      a,1
        ld      (BLKON),a
        ret
.g1:    ld      hl,(T32COL)
        ld      de,31                   ; group of characters 248-255
        add     hl,de
        ld      (BLKADR),hl
        ld      de,BLKOLD
        ld      bc,1
        call    VRAM_READ
        ld      a,(BLKOLD)
        and     0Fh                     ; keep the background
        or      CUR_COLOR*16
        ld      (BLKNEW),a
        ld      hl,(BLKADR)
        ld      de,BLKNEW
        ld      bc,1
        call    VRAM_WRITE
        ld      a,2
        ld      (BLKON),a
        ret

BLINK_OFF:
        ld      a,(BLKON)
        or      a
        ret     z
        ld      b,a
        xor     a
        ld      (BLKON),a
        ld      hl,(BLKADR)
        dec     b
        jr      nz,.g1
        ld      de,BLKSAVE
        ld      bc,BLKLEN
        call    VRAM_WRITE
        ld      a,(RG12SAV)
        ld      c,12
        call    SETREG
        ld      a,(RG13SAV)
        ld      c,13
        jr      SETREG
.g1:    ld      de,BLKOLD
        ld      bc,1
        jp      VRAM_WRITE

;--- VDP register C = A
SETREG:
        di
        out     (99h),a
        ld      a,c
        or      80h
        out     (99h),a
        ei
        ret

;--- Text mode geometry: NAMBASE, PATBASE, STRIDE, LEFT. CY if not text.
TEXT_GEOM:
        ld      a,(SCRMOD)
        or      a
        jr      z,.t40
        dec     a
        scf
        ret     nz
        ld      hl,(T32NAM)
        ld      de,(T32CGP)
        ld      a,32
        jr      .set
.t40:   ld      hl,(TXTNAM)
        ld      de,(TXTCGP)
        ld      a,(LINLEN)
        cp      41
        ld      a,40
        jr      c,.set
        ld      a,80
.set:   ld      (NAMBASE),hl
        ld      (PATBASE),de
        ; The VDP is the truth: in 80 columns TXTCGP still says 0800h,
        ; but the font is at 1000h (R4 = 2).
        ex      af,af'
        ld      a,(RG4SAV)
        and     1Fh
        add     a,a
        add     a,a
        add     a,a
        ld      h,a
        ld      l,0
        ld      (PATBASE),hl
        ex      af,af'
        ld      (STRIDE),a
        ld      b,a
        ld      a,(LINLEN)
        ld      c,a
        ld      a,b
        sub     c                       ; stride - width
        jr      nc,.pos
        xor     a
.pos:   inc     a
        srl     a                       ; (stride - width + 1) / 2
        ld      (LEFT),a
        or      a
        ret

CURON:          db      0
CURCHR:         db      0
CURADR:         dw      0
CURPAT:         ds      8
FF_BYTE:        db      0FFh
BLKON:          db      0
BLKOLD:         db      0
BLKNEW:         db      0
BLKMASK:        db      0
BLKADR:         dw      0
NAMBASE:        dw      0
PATBASE:        dw      0
STRIDE:         db      0
LEFT:           db      0

;==============================================================================
; CALL MSXR            status
; CALL MSXR("OFF")     stop serving the PC (and drop the connection)
; CALL MSXR("ON")      serve again
; CALL MSXR("a.b.c.d[:port]")   use this PC instead of the UDP announcement
; HL = copy of the statement text. Returns A=0 if it is not ours,
; else A=1 and BC = length of the statement.
;==============================================================================

CALL_CMD:
        ld      (TXT0),hl
        ; SAVTXT points at the separator before the statement: ':' or the
        ; zero that ends the previous line (then link and line number follow)
        ld      a,(hl)
        cp      ':'
        jr      z,.sep1
        or      a
        jr      nz,.sep
        ld      de,4
        add     hl,de
.sep1:  inc     hl
.sep:   call    SKIPSP
        cp      0CAh                    ; CALL token
        jr      z,.c1
        cp      '_'
        jr      nz,.not
.c1:    inc     hl
        call    SKIPSP
.name:  ld      a,(hl)                  ; the name (BASIC already checked it)
        call    ISALNUM
        jr      nc,.args
        inc     hl
        jr      .name
.args:  call    SKIPSP
        xor     a
        ld      (ARGBUF),a
        ld      a,(hl)
        cp      '('
        jr      nz,.end
        inc     hl
        call    SKIPSP
        cp      '"'
        jr      nz,.not
        inc     hl
        ld      de,ARGBUF
        ld      b,24
.str:   ld      a,(hl)
        cp      '"'
        jr      z,.strend
        or      a
        jr      z,.not
        and     0DFh                    ; upper case (digits and . : stay put)
        bit     6,(hl)
        jr      nz,.up
        ld      a,(hl)
.up:    ld      (de),a
        inc     de
        inc     hl
        djnz    .str
        jr      .not
.strend:
        xor     a
        ld      (de),a
        inc     hl
        call    SKIPSP
        cp      ')'
        jr      nz,.not
        inc     hl
.end:   call    SKIPSP
        or      a
        jr      z,.ok
        cp      ':'
        jr      nz,.not
.ok:    ld      de,(TXT0)
        or      a
        sbc     hl,de
        push    hl
        call    RUN_CMD
        pop     bc
        ld      a,1
        ret
.not:   xor     a
        ret

SKIPSP: ld      a,(hl)
        cp      ' '
        ret     nz
        inc     hl
        jr      SKIPSP

;--- CY if A is a letter or a digit
ISALNUM:
        cp      '0'
        ccf
        ret     nc
        cp      '9'+1
        ret     c
        and     0DFh
        cp      'A'
        ccf
        ret     nc
        cp      'Z'+1
        ret

RUN_CMD:
        ld      a,(INITED)
        or      a
        call    z,INIT
        ld      hl,ARGBUF
        ld      a,(hl)
        or      a
        jr      z,STATUS
        ld      de,S_OFF
        call    STREQ
        jr      z,.off
        ld      de,S_ON
        call    STREQ
        jr      z,.on
        call    PARSE_IP
        ld      hl,S_BADARG
        jp      c,PUTS2
        ld      a,(NSTATE)
        cp      2
        call    nc,DROP_CONN            ; reconnect to the new address
        ld      a,(UDPCONN)
        inc     a
        jr      z,.noudp
        dec     a
        ld      b,a
        ld      a,TCPIP_UDP_CLOSE
        call    UNAPI
        ld      a,0FFh
        ld      (UDPCONN),a
.noudp: ld      a,1
        ld      (NSTATE),a
        ld      hl,(JIFFY)
        ld      (T_NEXT),hl
        jr      STATUS
.off:   ld      a,(NSTATE)
        cp      2
        call    nc,DROP_CONN
        ld      a,2
        ld      (DISABLED),a            ; 2 = off by the user
        jr      STATUS
.on:    ld      a,(DISABLED)
        cp      2
        jr      nz,STATUS
        xor     a
        ld      (DISABLED),a

STATUS:
        ld      hl,S_ST
        call    PUTS2
        ld      a,(DISABLED)
        or      a
        jr      z,.act
        ld      hl,S_STOFF
        dec     a
        jp      nz,PUTS2
        ld      hl,S_STNONET
        jp      PUTS2
.act:   ld      a,(NSTATE)
        or      a
        ld      hl,S_STSEEK
        jp      z,PUTS2
        cp      3
        ld      hl,S_STCONN
        jr      z,.ip
        ld      hl,S_STWAIT
.ip:    call    PUTS2
        ld      hl,SRV_IP
        ld      b,4
.l:     push    bc
        push    hl
        ld      l,(hl)
        ld      h,0
        call    PUTDEC
        pop     hl
        pop     bc
        inc     hl
        dec     b
        jr      z,.port
        ld      a,'.'
        call    CHPUT
        jr      .l
.port:  ld      a,':'
        call    CHPUT
        ld      hl,(SRV_PORT)
        call    PUTDEC
        ld      hl,S_CRLF
        jr      PUTS2

;--- Z if the zero-terminated strings at HL and DE are equal
STREQ:  push    hl
.l:     ld      a,(de)
        cp      (hl)
        jr      nz,.x
        or      a
        jr      z,.x
        inc     hl
        inc     de
        jr      .l
.x:     pop     hl
        ret

;--- "a.b.c.d[:port]" at HL into SRV_IP/SRV_PORT. CY on error.
PARSE_IP:
        ld      de,SRV_IP
        ld      b,4
.oct:   push    bc
        push    de
        call    GETNUM
        pop     de
        pop     bc
        ret     c
        ld      a,d
        or      a
        scf
        ret     nz
        ld      a,e
        ld      (SRV_IP_T),a
        push    hl
        ld      hl,SRV_IP_T
        ldi
        inc     bc
        pop     hl
        dec     b
        jr      z,.port
        ld      a,(hl)
        cp      '.'
        scf
        ret     nz
        inc     hl
        jr      .oct
.port:  ld      de,8090+REMOTE_OFFSET
        ld      a,(hl)
        cp      ':'
        jr      nz,.set
        inc     hl
        call    GETNUM
        ret     c
.set:   ld      (SRV_PORT),de
        ld      a,(hl)
        or      a
        ret     z
        scf
        ret
SRV_IP_T:       db      0

;--- Decimal number at HL into DE. CY if there is none.
GETNUM: ld      de,0
        ld      a,(hl)
        sub     '0'
        cp      10
        ccf
        ret     c
.l:     ld      a,(hl)
        sub     '0'
        cp      10
        ccf
        ccf
        ret     nc                      ; NC: done
        push    hl
        ld      h,d
        ld      l,e
        add     hl,hl
        add     hl,hl
        add     hl,de
        add     hl,hl                   ; *10
        ld      e,a
        ld      d,0
        add     hl,de
        ex      de,hl
        pop     hl
        inc     hl
        jr      .l

PUTS2:  ld      a,(hl)
        or      a
        ret     z
        call    CHPUT
        inc     hl
        jr      PUTS2

;--- HL in decimal, no leading zeros
PUTDEC: ld      de,-10000
        ld      b,0
        call    .d
        ld      de,-1000
        call    .d
        ld      de,-100
        call    .d
        ld      de,-10
        call    .d
        ld      a,l
        add     a,'0'
        jp      CHPUT
.d:     ld      a,'0'-1
.l:     inc     a
        add     hl,de
        jr      c,.l
        sbc     hl,de
        cp      '0'
        jr      nz,.p
        inc     b
        dec     b
        ret     z                       ; leading zero
.p:     ld      b,1
        jp      CHPUT

TXT0:           dw      0
ARGBUF:         ds      26
S_OFF:          db      "OFF",0
S_ON:           db      "ON",0
S_ST:           db      "MSXR: ",0
S_STOFF:        db      "apagado (CALL MSXR(",34,"ON",34,"))",13,10,0
S_STNONET:      db      "sin TCP/IP UNAPI",13,10,0
S_STSEEK:       db      "buscando el PC",13,10,0
S_STWAIT:       db      "conectando a ",0
S_STCONN:       db      "conectado a ",0
S_BADARG:       db      "Uso: CALL MSXR(",34,"ON|OFF|a.b.c.d[:puerto]",34,")",13,10,0
S_CRLF:         db      13,10,0

;--- NZ if the keyboard buffer has a key
KEY_WAITING:
        ld      hl,(GETPNT)
        ld      de,(PUTPNT)
        or      a
        sbc     hl,de
        ret

INIT:
        ld      a,1
        ld      (INITED),a
        ld      hl,(JIFFY)
        ld      (T_NEXT),hl
        ld      (T_TX),hl
        call    FIND_UNAPI
        ret     nc
        ld      a,1
        ld      (DISABLED),a
        ret

;==============================================================================
; Network state machine: each call does a short step
;==============================================================================

NET_STEP:
        ld      a,TCPIP_WAIT
        call    UNAPI
        ld      a,(NSTATE)
        or      a
        jp      z,ST_DISCOVER
        dec     a
        jp      z,ST_OPEN
        dec     a
        jp      z,ST_WAIT
        jp      ST_RUN

;--- 0: listen for the PC's UDP announcement; after T_DISC, try the gateway
ST_DISCOVER:
        ld      a,(UDPCONN)
        inc     a
        jr      nz,.rcv
        ld      hl,(JIFFY)
        ld      (T_START),hl
        ld      hl,ANN_PORT
        ld      b,0
        ld      a,TCPIP_UDP_OPEN
        call    UNAPI
        or      a
        ret     nz
        ld      a,b
        ld      (UDPCONN),a
.rcv:   ld      a,(UDPCONN)
        ld      b,a
        ld      hl,UDPBUF
        ld      de,64
        ld      a,TCPIP_UDP_RCV
        call    UNAPI
        or      a
        jr      z,.got
        ld      hl,(T_START)
        ld      de,T_DISC
        add     hl,de
        call    PASSED
        ret     nc
        ld      b,4                     ; gateway: the PC when it is the access point
        ld      a,TCPIP_GET_IPINFO
        call    UNAPI
        or      a
        ret     nz
        ld      a,l
        or      h
        or      e
        or      d
        ret     z
        push    hl
        push    de
        xor     a
        ld      (UDPBUF),a              ; marks "no announcement": default port
        jr      .ip
.got:   ; "MSXD!" + port
        push    hl
        push    de
        ld      hl,UDPBUF
        ld      de,S_MAGIC
        ld      b,5
.cmp:   ld      a,(de)
        cp      (hl)
        jr      nz,.bad
        inc     hl
        inc     de
        djnz    .cmp
.ip:    pop     de
        pop     hl
        ld      a,l
        ld      (SRV_IP),a
        ld      a,h
        ld      (SRV_IP+1),a
        ld      a,e
        ld      (SRV_IP+2),a
        ld      a,d
        ld      (SRV_IP+3),a
        ld      hl,(UDPBUF+5)
        ld      de,REMOTE_OFFSET
        add     hl,de
        ld      a,(UDPBUF)
        cp      'M'
        jr      z,.port
        ld      hl,DEF_REMOTE           ; from the gateway path
.port:  ld      (SRV_PORT),hl
        ld      a,(UDPCONN)
        ld      b,a
        ld      a,TCPIP_UDP_CLOSE
        call    UNAPI
        ld      a,0FFh
        ld      (UDPCONN),a
        ld      a,1
        ld      (NSTATE),a
        ret
.bad:   pop     de
        pop     hl
        ret

;--- 1: open the TCP connection
ST_OPEN:
        ld      hl,(T_NEXT)
        call    PASSED
        ret     nc
        ld      hl,SRV_IP
        ld      de,PBLK
        ld      bc,4
        ldir
        ld      hl,(SRV_PORT)
        ld      (PBLK+4),hl
        ld      hl,0FFFFh
        ld      (PBLK+6),hl             ; any local port
        ld      hl,0
        ld      (PBLK+8),hl             ; default timeout
        xor     a
        ld      (PBLK+10),a             ; active, transient
        ld      hl,PBLK
        ld      a,TCPIP_TCP_OPEN
        call    UNAPI
        or      a
        jr      z,.opened
        cp      ERR_NO_FREE_CONN
        jr      nz,RETRY_LATER
        ld      b,0                     ; stale connections fill the stack
        ld      a,TCPIP_TCP_ABORT       ; (the ESP after many failed tries):
        call    UNAPI                   ; free them all, try again later
        jr      RETRY_LATER
.opened:
        ld      a,b
        ld      (CONN),a
        ld      hl,(JIFFY)
        ld      (T_START),hl
        ld      a,2
        ld      (NSTATE),a
        ret

;--- 2: wait for ESTABLISHED
ST_WAIT:
        call    CONN_STATE
        cp      TCP_ESTABLISHED
        jr      z,.up
        ld      hl,(T_START)
        ld      de,T_ESTAB
        add     hl,de
        call    PASSED
        ret     nc
        jr      DROP_CONN
.up:    ld      hl,(JIFFY)
        ld      (T_RX),hl
        ld      hl,0
        ld      (RXLEN),hl
        ld      a,3
        ld      (NSTATE),a
        jp      SEND_HELLO

;--- Abort the connection and try again in a while
DROP_CONN:
        ld      a,(CONN)
        ld      b,a
        ld      a,TCPIP_TCP_ABORT
        call    UNAPI
        ld      hl,0
        ld      (PENDLEN),hl
        xor     a
        ld      (KDUE),a
RETRY_LATER:
        ld      hl,(JIFFY)
        ld      de,T_RETRY
        add     hl,de
        ld      (T_NEXT),hl
        ld      a,1
        ld      (NSTATE),a
        ret

;--- A = TCP state of our connection (0 if it is gone)
CONN_STATE:
        ld      a,(CONN)
        ld      b,a
        ld      hl,0
        ld      a,TCPIP_TCP_STATE
        call    UNAPI
        or      a
        ld      a,0
        ret     nz
        ld      a,b
        ld      (AVAIL),hl
        ret
AVAIL:          dw      0

;--- 3: connected
ST_RUN:
        call    CONN_STATE
        cp      TCP_ESTABLISHED
        jr      nz,DROP_CONN
        ld      hl,(AVAIL)
        ld      a,h
        or      l
        jr      z,.noin
        ; receive what fits: DE = RXBUF + RXLEN, HL = RXMAX - RXLEN
        ld      de,(RXLEN)
        ld      hl,RXMAX
        or      a
        sbc     hl,de
        jr      z,.noin
        push    hl
        ld      hl,RXBUF
        add     hl,de
        ex      de,hl
        pop     hl
        ld      a,(CONN)
        ld      b,a
        ld      a,TCPIP_TCP_RCV
        call    UNAPI
        or      a
        jr      nz,.noin
        ld      hl,(RXLEN)
        add     hl,bc
        ld      (RXLEN),hl
        ld      hl,(JIFFY)
        ld      (T_RX),hl
        call    PARSE
.noin:
        ; dead PC?
        ld      hl,(T_RX)
        ld      de,T_DEAD
        add     hl,de
        call    PASSED
        jp      c,DROP_CONN
        ; heartbeat
        ld      hl,(T_TX)
        ld      de,T_BEAT
        add     hl,de
        call    PASSED
        ret     nc
        jp      SEND_HELLO

;--- Handle every complete frame in RXBUF
PARSE:
        ld      hl,(RXLEN)
        ld      de,3
        or      a
        sbc     hl,de
        ret     c                       ; no header yet
        ld      de,(RXBUF+1)            ; payload length
        or      a
        sbc     hl,de
        ret     c                       ; not complete
        push    de
        ld      a,(RXBUF)
        ld      hl,RXBUF+3
        call    HANDLE
        pop     de
        ; drop the frame: move the rest down
        ld      hl,3
        add     hl,de                   ; HL = frame size
        push    hl
        ex      de,hl
        ld      hl,(RXLEN)
        or      a
        sbc     hl,de
        ld      (RXLEN),hl
        ld      b,h
        ld      c,l                     ; BC = bytes left
        pop     de
        ld      hl,RXBUF
        add     hl,de                   ; HL = next frame
        ld      de,RXBUF
        ld      a,b
        or      c
        jr      z,PARSE
        ldir
        jr      PARSE

;--- A = type, HL = payload, DE = length
HANDLE:
        cp      'K'
        jr      z,H_KEYS
        cp      'F'
        jp      z,H_FILE
        cp      'D'
        jp      z,H_DATA
        cp      'E'
        jp      z,H_END
        cp      'C'
        jp      z,H_CANCEL
        cp      'U'
        jp      z,H_UPLOAD
        cp      'S'
        jp      z,SEND_SCREEN
        cp      'P'
        ret     nz
        ld      a,'P'
        ld      hl,0
        ld      bc,0
        jp      SEND_FRAME

H_KEYS:
        ; append to PEND (the PC never sends more than PENDMAX at once)
        push    hl
        ld      hl,(PENDLEN)
        push    hl
        add     hl,de
        ld      bc,PENDMAX+1
        or      a
        sbc     hl,bc
        pop     hl
        pop     bc                      ; BC = payload
        ret     nc                      ; would overflow: ignore
        push    de
        ld      de,PEND
        add     hl,de
        ex      de,hl                   ; DE = PEND + PENDLEN
        ld      h,b
        ld      l,c
        pop     bc                      ; BC = length
        push    bc
        ld      a,b
        or      c
        jr      z,.nil
        ldir
.nil:   pop     bc
        ld      hl,(PENDLEN)
        add     hl,bc
        ld      (PENDLEN),hl
        ld      a,1
        ld      (KDUE),a
        ret

;==============================================================================
; Files. PC -> MSX: F flag+name, D data..., E. MSX answers f, d, e with a
; status byte: 0 ok, 1 exists, 2 disk error, 3 no transfer.
; MSX -> PC: U name; the MSX answers u status+size(4), D data..., Z status.
; DOS 2 / Nextor functions are called from BASIC through F37Dh.
;==============================================================================

H_FILE:
        push    hl
        call    IN_DOS                  ; the DOS kernel is busy reading the line
        pop     hl
        ld      a,4
        jr      nz,REPLY_F
        push    hl
        call    XFER_ABORT              ; a previous one, if any
        pop     hl
        ld      a,(hl)                  ; 'O' = overwrite
        ld      (OVERW),a
        inc     hl
        ld      de,FNAME
        ld      bc,13
        ldir
        xor     a
        ld      (FNAME+12),a
        ld      a,(OVERW)
        cp      'O'
        jr      z,.create
        ld      de,FNAME
        ld      b,0
        ld      ix,FIB
        ld      c,_FFIRST
        call    DOS
        or      a
        ld      a,1
        jr      z,REPLY_F               ; exists
.create:
        ld      de,TMPNAME
        ld      c,_DELETE
        call    DOS
        ld      de,TMPNAME
        xor     a
        ld      b,0
        ld      c,_CREATE
        call    DOS
        or      a
        ld      a,2
        jr      nz,REPLY_F
        ld      a,b
        ld      (FH),a
        ld      a,1
        ld      (XFER),a
        ld      hl,(JIFFY)
        ld      (T_XFER),hl
        xor     a
REPLY_F:
        ld      b,'f'
REPLY:
        ld      (REPLYB),a
        ld      a,b
        ld      hl,REPLYB
        ld      bc,1
        jp      SEND_FRAME

H_DATA:
        ld      a,(XFER)
        or      a
        ld      a,3
        ld      b,'d'
        jr      z,REPLY
        push    hl
        push    de
        ld      hl,(JIFFY)
        ld      (T_XFER),hl
        pop     hl                      ; HL = length
        pop     de                      ; DE = data
        ld      a,h
        or      l
        jr      z,.ok
        ld      a,(FH)
        ld      b,a
        ld      c,_WRITE
        call    DOS
        or      a
        jr      z,.ok
        call    XFER_ABORT
        ld      a,2
        ld      b,'d'
        jr      REPLY
.ok:    xor     a
        ld      b,'d'
        jr      REPLY

H_END:
        ld      a,(XFER)
        or      a
        ld      a,3
        ld      b,'e'
        jr      z,REPLY
        xor     a
        ld      (XFER),a
        ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        call    DOS
        or      a
        jr      nz,.err
        ld      a,(OVERW)
        cp      'O'
        jr      nz,.ren
        ld      de,FNAME
        ld      c,_DELETE
        call    DOS
.ren:   ld      de,TMPNAME
        ld      hl,FNAME
        ld      c,_RENAME
        call    DOS
        or      a
        jr      nz,.err
        ld      b,0FFh
        ld      d,0
        ld      c,_FLUSH
        call    DOS
        xor     a
        ld      b,'e'
        jp      REPLY
.err:   ld      de,TMPNAME
        ld      c,_DELETE
        call    DOS
        ld      a,2
        ld      b,'e'
        jp      REPLY

H_CANCEL:
        call    XFER_ABORT
        xor     a
        ld      b,'e'
        jp      REPLY

;--- Close and delete the temporary file, if a transfer is open
XFER_ABORT:
        ld      a,(XFER)
        or      a
        ret     z
        xor     a
        ld      (XFER),a
        ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        call    DOS
        ld      de,TMPNAME
        ld      c,_DELETE
        jp      DOS

;--- Send a whole file to the PC, right now
H_UPLOAD:
        push    hl
        call    IN_DOS
        pop     hl
        ld      a,4
        jp      nz,UP_FAIL
        push    hl
        call    XFER_ABORT
        pop     hl
        ld      de,FNAME
        ld      bc,13
        ldir
        xor     a
        ld      (FNAME+12),a
        ld      de,FNAME
        ld      b,0
        ld      ix,FIB
        ld      c,_FFIRST
        call    DOS
        or      a
        jr      nz,.nofile
        ld      de,FNAME
        ld      a,1                     ; read only
        ld      c,_OPEN
        call    DOS
        or      a
        jr      nz,.nofile
        ld      a,b
        ld      (FH),a
        ; u: status 0 + size (FIB+21, 4 bytes)
        xor     a
        ld      (REPLYB),a
        ld      hl,FIB+21
        ld      de,REPLYB+1
        ld      bc,4
        ldir
        ld      a,'u'
        ld      hl,REPLYB
        ld      bc,5
        call    SEND_FRAME
        jr      c,.close
.rd:    ld      a,(FH)
        ld      b,a
        ld      de,SCRBUF
        ld      hl,UPCHUNK
        ld      c,_READ
        call    DOS
        or      a
        jr      nz,.eof                 ; .EOF or error: stop
        ld      b,h
        ld      c,l
        ld      a,'D'
        ld      hl,SCRBUF
        call    SEND_FRAME
        jr      c,.close
        jr      .rd
.eof:   cp      0C7h                    ; .EOF
        ld      a,0
        jr      z,.end
        ld      a,2
.end:   push    af
        ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        call    DOS
        pop     af
        ld      b,'Z'
        jp      REPLY
.close: ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        jp      DOS
.nofile:
        ld      a,2
UP_FAIL:
        ld      (REPLYB),a
        ld      hl,0
        ld      (REPLYB+1),hl
        ld      (REPLYB+3),hl
        ld      a,'u'
        ld      hl,REPLYB
        ld      bc,5
        jp      SEND_FRAME

;--- NZ if MSX-DOS is running: CHGET was called with RAM in page 1, not
;    the BASIC ROM. Then the DOS kernel is inside a call and must not be
;    called again, so files only go while BASIC waits.
IN_DOS:
        in      a,(0A8h)
        ld      b,a
        and     3                       ; page 0: the BIOS
        ld      c,a
        ld      a,b
        rrca
        rrca
        and     3                       ; page 1
        cp      c
        ret     nz
        ld      e,c
        ld      d,0
        ld      hl,EXPTBL
        add     hl,de
        bit     7,(hl)
        ret     z                       ; same slot, not expanded
        ld      hl,SLTTBL
        add     hl,de
        ld      a,(hl)                  ; its secondary register
        ld      b,a
        and     3
        ld      c,a
        ld      a,b
        rrca
        rrca
        and     3
        cp      c
        ret

;--- DOS function C through the Disk BASIC entry
DOS:    jp      BDOS_B

XFER:           db      0
FH:             db      0
OVERW:          db      0
T_XFER:         dw      0
REPLYB:         ds      5
FNAME:          ds      13
TMPNAME:        db      "MSXR.$$$",0

;--- Move pending keys into the keyboard buffer while there is room
FEED_KEYS:
        ld      hl,(PENDLEN)
        ld      a,h
        or      l
        jr      z,.empty
        ld      de,(PENDPOS)
        or      a
        sbc     hl,de
        jr      z,.done
        ; room in KEYBUF? next(PUTPNT) != GETPNT
        di
        ld      hl,(PUTPNT)
        push    hl
        inc     hl
        ld      a,l
        cp      KEYEND and 0FFh
        jr      nz,.n
        ld      hl,KEYBUF
.n:     ld      de,(GETPNT)
        or      a
        sbc     hl,de
        add     hl,de
        pop     de                      ; DE = PUTPNT
        jr      z,.full
        ld      (PUTPNT),hl
        ld      hl,(PENDPOS)
        push    hl
        ld      bc,PEND
        add     hl,bc
        ld      a,(hl)
        ld      (de),a
        pop     hl
        inc     hl
        ld      (PENDPOS),hl
        ei
        jr      FEED_KEYS
.full:  ei
        ret
.done:  ld      hl,0
        ld      (PENDLEN),hl
        ld      (PENDPOS),hl
.empty: ld      a,(KDUE)
        or      a
        ret     z
        ld      a,(NSTATE)
        cp      3
        ret     nz
        xor     a
        ld      (KDUE),a
        ld      a,'k'
        ld      hl,0
        ld      bc,0
        jp      SEND_FRAME

SEND_HELLO:
        ld      a,'H'
        ld      hl,S_HELLO
        ld      bc,S_HELLO_LEN
        jp      SEND_FRAME

;--- Screen: mode, width, rows, csrx, csry, stride, then rows*stride bytes
SEND_SCREEN:
        ld      ix,SCRBUF
        ld      a,(SCRMOD)
        ld      (ix+0),a
        ld      a,(LINLEN)
        ld      (ix+1),a
        ld      a,(CRTCNT)
        ld      (ix+2),a
        ld      a,(CSRX)
        ld      (ix+3),a
        ld      a,(CSRY)
        ld      (ix+4),a
        ld      (ix+5),0
        ld      a,(SCRMOD)
        or      a
        jr      z,.txt1
        dec     a
        jr      z,.txt32
        ld      bc,6                    ; graphics mode: header only
        jr      .send
.txt32: ld      hl,(T32NAM)
        ld      a,32
        jr      .rd
.txt1:  ld      hl,(TXTNAM)
        ld      a,(LINLEN)
        cp      41
        ld      a,40
        jr      c,.rd
        ld      a,80
.rd:    ld      (ix+5),a
        ; BC = stride * rows
        ld      e,a
        ld      d,0
        push    hl
        ld      hl,0
        ld      a,(CRTCNT)
        ld      b,a
.mul:   add     hl,de
        djnz    .mul
        ld      b,h
        ld      c,l
        pop     hl
        push    bc
        ld      de,SCRBUF+6
        call    VRAM_READ
        pop     bc
        ld      hl,6
        add     hl,bc
        ld      b,h
        ld      c,l
.send:  ld      a,'S'
        ld      hl,SCRBUF
        jp      SEND_FRAME

;--- Read BC bytes of VRAM from HL (below 16K) into DE
VRAM_READ:
        push    bc
        push    de
        push    hl
        ld      a,(EXPTBL)
        ld      hl,002Dh                ; MSX version
        call    RDSLT
        pop     hl
        pop     de
        pop     bc
        di
        or      a
        jr      z,.msx1
        xor     a                       ; R#14 = 0 (VRAM bank)
        out     (99h),a
        ld      a,80h+14
        out     (99h),a
.msx1:  ld      a,l
        out     (99h),a
        ld      a,h
        and     3Fh
        out     (99h),a
        ex      de,hl
        ex      (sp),hl                 ; give the VDP time to fetch the
        ex      (sp),hl                 ; first byte (TEXT2 has few slots)
.l:     in      a,(98h)
        ld      (hl),a
        inc     hl
        dec     bc
        ld      a,b
        or      c
        jr      nz,.l
        ei
        ret

;--- Write BC bytes from DE to VRAM at HL (below 16K)
VRAM_WRITE:
        push    bc
        push    de
        push    hl
        ld      a,(EXPTBL)
        ld      hl,002Dh
        call    RDSLT
        pop     hl
        pop     de
        pop     bc
        di
        or      a
        jr      z,.msx1
        xor     a
        out     (99h),a
        ld      a,80h+14
        out     (99h),a
.msx1:  ld      a,l
        out     (99h),a
        ld      a,h
        and     3Fh
        or      40h                     ; write
        out     (99h),a
        ex      de,hl
.l:     ld      a,(hl)
        out     (98h),a
        inc     hl
        dec     bc
        ld      a,b
        or      c
        jr      nz,.l
        ei
        ret

;--- Send frame type A with BC bytes at HL. Drops the connection on failure.
SEND_FRAME:
        ld      (FRAME),a
        ld      (FRAME+1),bc
        push    hl
        push    bc
        ld      hl,FRAME
        ld      bc,3
        call    TCP_PUT
        pop     bc
        pop     hl
        ret     c
        call    TCP_PUT
        ret     c
        ld      hl,(JIFFY)
        ld      (T_TX),hl
        ret

;--- Send BC bytes at HL, in pieces, retrying while the buffer is full
TCP_PUT:
        ld      de,(JIFFY)
        ld      (T_START),de
.next:  ld      a,b
        or      c
        ret     z
        push    hl
        push    bc
        ; piece = min(BC, 512)
        ld      a,b
        cp      2
        jr      c,.small
        ld      bc,512
.small: push    bc
        ex      de,hl                   ; DE = data
        ld      h,b
        ld      l,c                     ; HL = length
        ld      a,(CONN)
        ld      b,a
        ld      c,1                     ; push
        ld      a,TCPIP_TCP_SEND
        call    UNAPI
        pop     de                      ; DE = piece length
        pop     bc
        pop     hl
        or      a
        jr      z,.sent
        cp      ERR_BUFFER
        jr      nz,.fail
        push    hl
        push    bc
        ld      a,TCPIP_WAIT
        call    UNAPI
        ld      hl,(T_START)
        ld      de,T_SEND
        add     hl,de
        call    PASSED
        pop     bc
        pop     hl
        jr      nc,.next
.fail:  call    DROP_CONN
        scf
        ret
.sent:  add     hl,de
        push    hl
        ld      h,b
        ld      l,c
        or      a
        sbc     hl,de
        ld      b,h
        ld      c,l
        pop     hl
        jr      .next

;--- CY if JIFFY has reached HL
PASSED:
        ex      de,hl
        ld      hl,(JIFFY)
        or      a
        sbc     hl,de                   ; JIFFY - target
        ld      a,h
        cpl
        rla                             ; CY = (JIFFY - target) >= 0
        ret

;==============================================================================
; UNAPI
;==============================================================================

FIND_UNAPI:
        ld      hl,S_TCPIP2
        ld      de,ARG
        ld      bc,7
        ldir
        ld      de,2222h
        ld      a,1
        call    EXTBIO
        ld      (USLOT),a
        ld      a,b
        ld      (USEG),a
        ld      (UENTRY),hl
        ld      (UDIRECT+1),hl
        ld      a,h
        cp      0C0h
        ld      a,3
        jr      nc,.set
        ld      a,(USEG)
        cp      0FFh
        ld      a,1
        jr      z,.set
        ld      de,2222h
        ld      hl,0
        ld      a,0FFh
        call    EXTBIO
        ld      a,h
        or      l
        scf
        ret     z
        ld      (UHELPER+1),hl
        ld      a,2
.set:   ld      (UMODE),a
        or      a
        ret

UNAPI:
        push    af
        ld      a,(UMODE)
        cp      2
        jr      z,URAM
        cp      1
        jr      z,UROM
        pop     af
UDIRECT:
        jp      0
UROM:   pop     af
        ld      iy,(USEG)
        ld      ix,(UENTRY)
        jp      CALSLT
URAM:   pop     af
        ld      iy,(USEG)
        ld      ix,(UENTRY)
UHELPER:
        jp      0

S_TCPIP2:       db      "TCP/IP",0
S_MAGIC:        db      "MSXD!"
S_HELLO:        db      "MSXR 0.1"
S_HELLO_LEN:    equ     $-S_HELLO

SEG_END:
        .dephase
SEG_LEN:        equ     SEG_END-SEG_START

BIN_END:
