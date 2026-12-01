;==============================================================================
; net.asm - shared by MSXDROP.COM and MSXSEND.COM: HTTP over UNAPI TCP/IP,
; server discovery, CRC-16 and DOS text output. Include it after the program.
;==============================================================================

;==============================================================================
; HTTP over UNAPI
;==============================================================================

;--- GET the path at HL (ASCIIZ). CY on network failure.
;    Out: HTTP_STATUS, BODY_PTR, BODY_LEN, HAS_CRC, HDR_CRC
HTTP_GET:
        push    hl
        ld      de,REQ
        ld      hl,P_GET
        call    APPEND
        pop     hl
        call    APPEND
        ld      hl,P_HTTP
        call    APPEND
        ld      hl,0
        ld      (SB_LEN),hl
        jr      HTTP_SEND

;--- POST to the path at HL the SB_LEN bytes at SB_PTR, with X-CRC: SB_CRC.
;    Same results as HTTP_GET.
HTTP_POST:
        push    hl
        ld      de,REQ
        ld      hl,P_POST
        call    APPEND
        pop     hl
        call    APPEND
        ld      hl,P_HTTPCL
        call    APPEND
        ld      hl,(SB_LEN)
        call    PUTDEC
        ld      hl,P_XCRC
        call    APPEND
        ld      a,(SB_CRC+1)
        call    PUTHEX
        ld      a,(SB_CRC)
        call    PUTHEX
        ld      hl,P_EOH
        call    APPEND

;--- Send the request REQ..DE and the body SB_PTR/SB_LEN, read the answer
HTTP_SEND:
        ex      de,hl
        ld      de,REQ
        or      a
        sbc     hl,de
        ld      (REQLEN),hl

        call    TCP_CONNECT
        ret     c

        ld      hl,T_CONNECT
        call    TIMER_START
.send:  ld      a,(CONN)
        ld      b,a
        ld      de,REQ
        ld      hl,(REQLEN)
        ld      c,1                     ; push
        ld      a,TCPIP_TCP_SEND
        call    UNAPI
        or      a
        jr      z,.sent
        cp      ERR_BUFFER
        jp      nz,FAIL_CONN
        call    TCP_WAIT
        call    TIMER_OUT
        jp      c,FAIL_CONN
        jr      .send

        ; the body, in pieces the small TCP stacks (ESP, ObsoNET) can take
.sent:  ld      hl,(SB_PTR)
        ld      (SB_POS),hl
        ld      hl,(SB_LEN)
        ld      (SB_LEFT),hl
.body:  ld      hl,(SB_LEFT)
        ld      a,h
        or      l
        jr      z,.head
        ld      de,SB_PIECE
        or      a
        sbc     hl,de
        ld      hl,SB_PIECE
        jr      nc,.big
        ld      hl,(SB_LEFT)
.big:   ld      (SB_N),hl
        ld      hl,T_CONNECT
        call    TIMER_START
.bsend: ld      a,(CONN)
        ld      b,a
        ld      de,(SB_POS)
        ld      hl,(SB_N)
        ld      c,1                     ; push
        ld      a,TCPIP_TCP_SEND
        call    UNAPI
        or      a
        jr      z,.bok
        cp      ERR_BUFFER
        jp      nz,FAIL_CONN
        call    TCP_WAIT
        call    TIMER_OUT
        jp      c,FAIL_CONN
        jr      .bsend
.bok:   ld      hl,(SB_POS)
        ld      de,(SB_N)
        add     hl,de
        ld      (SB_POS),hl
        ld      hl,(SB_LEFT)
        or      a
        sbc     hl,de
        ld      (SB_LEFT),hl
        jr      .body

.head:  ld      hl,RAW
        ld      (RXPOS),hl
        ld      hl,0
        ld      (RXCNT),hl
        ld      (HDR_LEN),hl
        ld      (CONT_LEN),hl
        xor     a
        ld      (HAS_CRC),a
        ld      (HAS_CL),a
        ld      hl,T_IDLE
        call    TIMER_START

.recv:  ld      hl,RAWMAX
        ld      de,(RXCNT)
        or      a
        sbc     hl,de
        jp      z,FAIL_CONN             ; response too large
        ld      a,(CONN)
        ld      b,a
        ld      de,(RXPOS)
        ld      a,TCPIP_TCP_RCV
        call    UNAPI
        or      a
        jr      z,.rok
        cp      ERR_NO_CONN
        jr      z,.end
        jp      FAIL_CONN
.rok:   ld      a,b
        or      c
        jr      z,.nodata
        ld      hl,(RXPOS)
        add     hl,bc
        ld      (RXPOS),hl
        ld      hl,(RXCNT)
        add     hl,bc
        ld      (RXCNT),hl
        ld      hl,T_IDLE
        call    TIMER_START
        ld      hl,(HDR_LEN)
        ld      a,h
        or      l
        call    z,FIND_HEADER
        ld      hl,(HDR_LEN)
        ld      a,h
        or      l
        jr      z,.recv
        ld      a,(HAS_CL)
        or      a
        jr      z,.recv
        ld      de,(CONT_LEN)           ; complete when RXCNT >= HDR_LEN+CL
        add     hl,de
        ex      de,hl
        ld      hl,(RXCNT)
        or      a
        sbc     hl,de
        jr      nc,.end
        jr      .recv

.nodata:
        ld      a,(CONN)
        ld      b,a
        ld      hl,0
        ld      a,TCPIP_TCP_STATE
        call    UNAPI
        or      a
        jr      nz,.end
        ld      a,b
        cp      TCP_ESTABLISHED
        jr      z,.wait
        ld      a,h
        or      l
        jr      z,.end                  ; peer closed and nothing left
        jr      .recv
.wait:  call    TCP_WAIT
        call    TIMER_OUT
        jp      c,FAIL_CONN
        jp      .recv

.end:   call    ABORT_CONN
        ld      hl,(HDR_LEN)
        ld      a,h
        or      l
        scf
        ret     z
        ex      de,hl
        ld      hl,RAW
        add     hl,de
        ld      (BODY_PTR),hl
        ld      hl,(RXCNT)
        or      a
        sbc     hl,de
        ld      (BODY_LEN),hl
        ld      a,(HAS_CL)
        or      a
        ret     z
        ld      de,(CONT_LEN)
        or      a
        sbc     hl,de
        ret     z
        scf                             ; short or long body
        ret

FAIL_CONN:
        call    ABORT_CONN
        scf
        ret

;--- Look for CR LF CR LF in RAW[0..RXCNT). Sets HDR_LEN and parses headers.
FIND_HEADER:
        ld      hl,(RXCNT)
        ld      de,4
        or      a
        sbc     hl,de
        ret     c
        inc     hl
        ld      c,l
        ld      b,h                     ; BC = positions to test
        ld      hl,RAW
.l:     ld      a,(hl)
        cp      13
        jr      nz,.n
        inc     hl
        ld      a,(hl)
        dec     hl
        cp      10
        jr      nz,.n
        inc     hl
        inc     hl
        ld      a,(hl)
        dec     hl
        dec     hl
        cp      13
        jr      nz,.n
        inc     hl
        inc     hl
        inc     hl
        ld      a,(hl)
        dec     hl
        dec     hl
        dec     hl
        cp      10
        jr      z,.found
.n:     inc     hl
        dec     bc
        ld      a,b
        or      c
        jr      nz,.l
        ret
.found: ld      de,RAW-4
        or      a
        sbc     hl,de
        ld      (HDR_LEN),hl

        ; status line "HTTP/1.x nnn"
        ld      hl,RAW
.sp:    ld      a,(hl)
        inc     hl
        cp      ' '
        jr      z,.code
        cp      13
        jr      nz,.sp
        ld      hl,0
        ld      (HTTP_STATUS),hl
        ret
.code:  call    DEC16
        ld      (HTTP_STATUS),de

        ; header lines
.line:  ld      a,(hl)
        inc     hl
        cp      10
        jr      nz,.line
        ld      a,(hl)
        cp      13
        ret     z                       ; empty line: end of headers
        push    hl
        ld      de,H_CL
        call    MATCH
        jr      nz,.notcl
        call    DEC16
        ld      (CONT_LEN),de
        ld      a,1
        ld      (HAS_CL),a
.notcl: pop     hl
        push    hl
        ld      de,H_CRC
        call    MATCH
        jr      nz,.notcrc
        call    SKIPSP
        call    HEX4
        jr      c,.notcrc
        ld      (HDR_CRC),de
        ld      a,1
        ld      (HAS_CRC),a
.notcrc:
        pop     hl
        jr      .line

;--- Open a TCP connection to the server. CY on failure.
TCP_CONNECT:
        ld      hl,SRV_IP
        ld      de,PBLK
        ld      bc,6
        ldir
        ld      hl,0FFFFh
        ld      (PBLK+6),hl
        ld      hl,0
        ld      (PBLK+8),hl
        xor     a
        ld      (PBLK+10),a
        ld      hl,PBLK
        ld      a,TCPIP_TCP_OPEN
        call    UNAPI
        or      a
        jr      z,.ok
        cp      ERR_NO_FREE_CONN
        scf
        ret     nz
        ld      b,0                     ; free stale connections, try again
        ld      a,TCPIP_TCP_ABORT
        call    UNAPI
        ld      hl,PBLK
        ld      a,TCPIP_TCP_OPEN
        call    UNAPI
        or      a
        scf
        ret     nz
.ok:    ld      a,b
        ld      (CONN),a
        ld      hl,T_CONNECT
        call    TIMER_START
.w:     ld      a,(CONN)
        ld      b,a
        ld      hl,0
        ld      a,TCPIP_TCP_STATE
        call    UNAPI
        or      a
        jp      nz,FAIL_CONN
        ld      a,b
        cp      TCP_ESTABLISHED
        ret     z
        or      a
        jp      z,FAIL_CONN             ; closed: refused
        call    TCP_WAIT
        call    TIMER_OUT
        jp      c,FAIL_CONN
        jr      .w

ABORT_CONN:
        ld      a,(CONN)
        or      a
        ret     z
        ld      b,a
        xor     a
        ld      (CONN),a
        ld      a,TCPIP_TCP_ABORT
        jp      UNAPI

TCP_WAIT:
        ld      a,TCPIP_WAIT
        jp      UNAPI

;==============================================================================
; Server discovery
;==============================================================================

;--- Listen for the PC announce (UDP 8091). Fall back to the default gateway.
;    CY if no server answers.
DISCOVER:
        ld      de,S_SEARCH
        call    PRINT
        ld      hl,ANN_PORT
        ld      b,0
        ld      a,TCPIP_UDP_OPEN
        call    UNAPI
        or      a
        jr      nz,.gw
        ld      a,b
        ld      (UDPH),a
        ld      hl,T_DISCOVER
        call    TIMER_START
.l:     ld      a,(UDPH)
        ld      b,a
        ld      hl,UDPBUF               ; UDP_RCV: HL = buffer, DE = size
        ld      de,64
        ld      a,TCPIP_UDP_RCV
        call    UNAPI
        or      a
        jr      nz,.none
        ld      (UDP_IP),hl
        ld      (UDP_IP+2),de
        ld      a,b
        or      a
        jr      nz,.chk
        ld      a,c
        cp      7
        jr      c,.none
.chk:   ld      hl,UDPBUF
        ld      de,ANN_MAGIC
        ld      b,5
.cmp:   ld      a,(de)
        cp      (hl)
        jr      nz,.none
        inc     hl
        inc     de
        djnz    .cmp
        ld      e,(hl)
        inc     hl
        ld      d,(hl)
        ld      (SRV_PORT),de
        ld      hl,(UDP_IP)
        ld      (SRV_IP),hl
        ld      hl,(UDP_IP+2)
        ld      (SRV_IP+2),hl
        call    .close
        call    CRLF
        or      a
        ret
.none:  call    TCP_WAIT
        call    CHECK_ESC
        jp      z,EXIT
        call    TIMER_OUT
        jr      nc,.l
        call    .close

.gw:    call    CRLF
        ld      b,4                     ; default gateway = the PC in AP mode
        ld      a,TCPIP_GET_IPINFO
        call    UNAPI
        or      a
        scf
        ret     nz
        ld      (SRV_IP),hl
        ld      (SRV_IP+2),de
        ld      a,h
        or      l
        or      d
        or      e
        scf
        ret     z
        ld      hl,P_HELLO
        jp      HTTP_GET

.close: ld      a,(UDPH)
        ld      b,a
        ld      a,TCPIP_UDP_CLOSE
        jp      UNAPI

;==============================================================================
; UNAPI
;==============================================================================

;--- Find the first TCP/IP implementation. CY + DE=message on failure.
FIND_UNAPI:
        ld      hl,S_TCPIP
        ld      de,ARG
        ld      bc,7
        ldir
        ld      de,2222h
        xor     a
        ld      b,0
        call    EXTBIO
        ld      a,b
        or      a
        ld      de,S_NOUNAPI
        scf
        ret     z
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
        jr      nc,.set                 ; entry in page 3: call it directly
        ld      a,(USEG)
        cp      0FFh
        ld      a,1
        jr      z,.set                  ; ROM: CALSLT
        ld      de,2222h                ; mapped RAM: RAM helper
        ld      hl,0
        ld      a,0FFh
        call    EXTBIO
        ld      a,h
        or      l
        ld      de,S_NOHELPER
        scf
        ret     z
        ld      (UHELPER+1),hl
        ld      a,2
.set:   ld      (UMODE),a
        or      a
        ret

;--- Print "UNAPI: name vD.E (ROM|RAM|pag. 3)"
PRINT_UNAPI:
        ld      de,S_UNAPI
        call    PRINT
        xor     a                       ; UNAPI_GET_INFO
        call    UNAPI
        push    de                      ; D.E = implementation version
        ld      b,40                    ; at most 40 characters
.l:     push    bc
        push    hl
        call    UREAD
        pop     hl
        pop     bc
        or      a
        jr      z,.ver
        cp      ' '
        jr      c,.ver
        push    bc
        push    hl
        ld      e,a
        call    PUTCH
        pop     hl
        pop     bc
        inc     hl
        djnz    .l
.ver:   ld      de,S_VER
        call    PRINT
        pop     hl                      ; H.L = version
        push    hl
        ld      l,h
        ld      h,0
        ld      de,0
        call    PRINT_DEC32
        ld      e,'.'
        call    PUTCH
        pop     hl
        ld      h,0
        ld      de,0
        call    PRINT_DEC32
        ld      a,(UMODE)
        ld      de,S_UROM
        cp      1
        jr      z,.m
        ld      de,S_URAM
        cp      2
        jr      z,.m
        ld      de,S_UP3
.m:     jp      PRINT

;--- Read the byte at HL where the UNAPI implementation lives
UREAD:
        ld      a,(UMODE)
        cp      1
        jr      z,.rom
        cp      2
        jr      z,.ram
        ld      a,(hl)
        ret
.rom:   ld      a,(USLOT)
        call    RDSLT
        ei
        ret
.ram:   ld      a,(USEG)
        ld      b,a                     ; RD_MAP: A = slot, B = segment
        ld      a,(USLOT)
        ld      ix,(UHELPER+1)
        inc     ix
        inc     ix
        inc     ix                      ; helper + 3: read byte from segment
        jp      (ix)

;--- Call UNAPI function A with BC, DE, HL as parameters
UNAPI:
        push    af
        ld      a,(UMODE)
        cp      2
        jr      z,UNAPI_RAM
        cp      1
        jr      z,UNAPI_ROM
        pop     af
UDIRECT:
        jp      0
UNAPI_ROM:
        pop     af
        ld      iy,(USEG)               ; IYh = slot
        ld      ix,(UENTRY)
        jp      CALSLT
UNAPI_RAM:
        pop     af
        ld      iy,(USEG)               ; IYh = slot, IYl = segment
        ld      ix,(UENTRY)
UHELPER:
        jp      0

;==============================================================================
; Utilities
;==============================================================================

;--- TIMER_START: HL = limit in jiffies. TIMER_OUT: CY when it has passed.
TIMER_START:
        ld      (TLIM),hl
        ld      hl,(JIFFY)
        ld      (T0),hl
        ret

TIMER_OUT:
        ld      hl,(JIFFY)
        ld      de,(T0)
        or      a
        sbc     hl,de
        ld      de,(TLIM)
        or      a
        sbc     hl,de
        ccf
        ret

;--- Wait HL jiffies while the network runs. Z if ESC was pressed.
PAUSE:
        call    TIMER_START
.l:     call    TCP_WAIT
        call    CHECK_ESC
        ret     z
        call    TIMER_OUT
        jr      nc,.l
        or      1
        ret


;--- Z if ESC is pressed
CHECK_ESC:
        ld      c,_CONST
        call    BDOS
        or      a
        jr      z,.no
        ld      c,_INNOE
        call    BDOS
        cp      27
        ret
.no:    inc     a
        ret

;--- Build the CRC-16/CCITT tables (poly 1021h)
BUILD_CRC:
        ld      c,0
.o:     ld      h,c
        ld      l,0
        ld      b,8
.i:     add     hl,hl
        jr      nc,.n
        ld      a,h
        xor     10h
        ld      h,a
        ld      a,l
        xor     21h
        ld      l,a
.n:     djnz    .i
        ld      d,CRC_HI/256
        ld      e,c
        ld      a,h
        ld      (de),a
        inc     d
        ld      a,l
        ld      (de),a
        inc     c
        jr      nz,.o
        ret

;--- DE = CRC-16 of BC bytes at HL (init FFFFh). Uses IX as the counter.
CRC16:
        ld      de,0FFFFh
        ld      a,b
        or      c
        ret     z
        ld      a,c                     ; IXL = low count (0 = 256)
        ld      ixl,a
        ld      a,b                     ; IXH = passes of the inner loop
        or      a
        ld      a,c
        jr      z,.one
        or      a
        jr      z,.even
        inc     b
.even:  ld      a,b
        jr      .set
.one:   ld      a,1
.set:   ld      ixh,a
        ld      b,CRC_HI/256
.l:     ld      a,(hl)
        inc     hl
        xor     d
        ld      c,a
        ld      a,(bc)
        xor     e
        ld      d,a
        inc     b
        ld      a,(bc)
        ld      e,a
        dec     b
        dec     ixl
        jr      nz,.l
        dec     ixh
        jr      nz,.l
        ret

;--- Case-insensitive match of the lowercase ASCIIZ at DE against HL.
;    Z if it matches; HL points after the match.
MATCH:
        ld      a,(de)
        or      a
        ret     z
        ld      a,(hl)
        cp      'A'
        jr      c,.c
        cp      'Z'+1
        jr      nc,.c
        or      20h
.c:     ex      de,hl
        cp      (hl)
        ex      de,hl
        ret     nz
        inc     hl
        inc     de
        jr      MATCH

SKIPSP: ld      a,(hl)
        cp      ' '
        ret     nz
        inc     hl
        jr      SKIPSP

;--- DE = decimal number at HL (spaces skipped)
DEC16:
        call    SKIPSP
        ld      de,0
.l:     ld      a,(hl)
        sub     '0'
        ret     c
        cp      10
        ret     nc
        inc     hl
        push    hl
        ld      l,e
        ld      h,d
        add     hl,hl
        add     hl,hl
        add     hl,de
        add     hl,hl
        ld      e,a
        ld      d,0
        add     hl,de
        ex      de,hl
        pop     hl
        jr      .l

;--- DE = 4 hex digits at HL. CY on a bad digit.
HEX4:
        ld      b,4
        ld      de,0
.l:     ld      a,(hl)
        sub     '0'
        jr      c,.bad
        cp      10
        jr      c,.d
        and     0DFh                    ; 'a'-'0' -> 'A'-'0'
        sub     'A'-'0'
        jr      c,.bad
        cp      6
        jr      nc,.bad
        add     a,10
.d:     ex      de,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        or      l
        ld      l,a
        ex      de,hl
        inc     hl
        djnz    .l
        or      a
        ret
.bad:   scf
        ret

;--- Write A as 2 hex digits at DE
PUTHEX:
        push    af
        rrca
        rrca
        rrca
        rrca
        call    .n
        pop     af
.n:     and     0Fh
        add     a,'0'
        cp      '9'+1
        jr      c,.s
        add     a,'A'-'9'-1
.s:     ld      (de),a
        inc     de
        ret

;--- Write HL in decimal at DE; DE ends after the digits
PUTDEC:
        push    de
        ld      de,0
        ld      c,0
.d:     push    bc
        call    DIV10
        pop     bc
        push    af
        inc     c
        ld      a,h
        or      l
        jr      nz,.d
        ld      b,c
        ld      hl,0
        add     hl,sp
        ld      e,c                     ; the digits are on the stack, under DE
        ld      d,0
        add     hl,de
        add     hl,de
        ld      e,(hl)
        inc     hl
        ld      d,(hl)
.p:     pop     af
        add     a,'0'
        ld      (de),a
        inc     de
        djnz    .p
        pop     hl                      ; the saved DE
        ret

;--- Copy ASCIIZ at HL to DE (no terminator); DE ends after the copy
APPEND:
        ld      a,(hl)
        or      a
        ret     z
        ld      (de),a
        inc     hl
        inc     de
        jr      APPEND

;--- DEHL = DEHL / 10, A = remainder
DIV10:
        ld      b,32
        xor     a
.l:     add     hl,hl
        rl      e
        rl      d
        rla
        cp      10
        jr      c,.n
        sub     10
        inc     l
.n:     djnz    .l
        ret

;--- Print DEHL in decimal
PRINT_DEC32:
        ld      c,0
.d:     push    bc
        call    DIV10
        pop     bc
        push    af
        inc     c
        ld      a,h
        or      l
        or      d
        or      e
        jr      nz,.d
.p:     pop     af
        add     a,'0'
        ld      e,a
        push    bc
        call    PUTCH
        pop     bc
        dec     c
        jr      nz,.p
        ret

PRINT_SERVER:
        ld      hl,SRV_IP
        ld      b,4
.l:     push    bc
        push    hl
        ld      l,(hl)
        ld      h,0
        ld      de,0
        call    PRINT_DEC32
        pop     hl
        pop     bc
        inc     hl
        ld      a,b
        cp      1
        jr      z,.port
        ld      e,'.'
        push    bc
        push    hl
        call    PUTCH
        pop     hl
        pop     bc
        djnz    .l
.port:  ld      e,':'
        call    PUTCH
        ld      hl,(SRV_PORT)
        ld      de,0
        jp      PRINT_DEC32

;--- Horizontal line across the screen (MSX graphic character 17h).
;    Exactly LINLEN characters: the cursor wraps to the next line by itself.
RULE:
        ld      a,(LINLEN)
        ld      b,a
.l:     push    bc
        ld      e,1                     ; graphic character prefix
        call    PUTCH
        ld      e,17h+40h
        call    PUTCH
        pop     bc
        djnz    .l
        ret

PRINT:  ld      c,_STROUT
        jp      BDOS

CRLF:   ld      de,S_CRLF
        jr      PRINT

PUTCH:  ld      c,_CONOUT
        jp      BDOS

PRINTZ: ld      a,(hl)
        or      a
        ret     z
        ld      e,a
        push    hl
        call    PUTCH
        pop     hl
        inc     hl
        jr      PRINTZ

;==============================================================================
; Shared data
;==============================================================================

UMODE:          db      0               ; 0 none, 1 ROM, 2 RAM helper, 3 page 3
USEG:           db      0               ; USEG/USLOT read together into IY
USLOT:          db      0
UENTRY:         dw      0
CONN:           db      0
UDPH:           db      0
UDP_IP:         ds      4
HAVE_IP:        db      0
SRV_IP:         db      0,0,0,0
SRV_PORT:       dw      DEF_PORT        ; must follow SRV_IP (TCP_CONNECT)
CHUNK:          dw      DEF_CHUNK
T0:             dw      0
TLIM:           dw      0
REQLEN:         dw      0
RXPOS:          dw      0
RXCNT:          dw      0
HDR_LEN:        dw      0
CONT_LEN:       dw      0
HAS_CL:         db      0
HAS_CRC:        db      0
HDR_CRC:        dw      0
SB_PTR:         dw      0               ; POST body
SB_LEN:         dw      0
SB_CRC:         dw      0
SB_POS:         dw      0
SB_LEFT:        dw      0
SB_N:           dw      0
HTTP_STATUS:    dw      0
BODY_PTR:       dw      0
BODY_LEN:       dw      0
S_TCPIP:        db      "TCP/IP",0
ANN_MAGIC:      db      "MSXD!"
H_CL:           db      "content-length:",0
H_CRC:          db      "x-crc:",0
P_GET:          db      "GET ",0
P_POST:         db      "POST ",0
P_HTTPCL:       db      " HTTP/1.0",13,10,"Content-Length: ",0
P_XCRC:         db      13,10,"X-CRC: ",0
P_EOH:          db      13,10,13,10,0
P_HTTP:         db      " HTTP/1.0",13,10,13,10,0
P_HELLO:        db      "/h?n=MSX",0
S_UNAPI:        db      "UNAPI: $"
S_VER:          db      " v$"
S_UROM:         db      " (ROM)",13,10,"$"
S_URAM:         db      " (RAM)",13,10,"$"
S_UP3:          db      " (pag. 3)",13,10,"$"
S_NODOS2:       db      "Necesita MSX-DOS 2 o Nextor.",13,10,"$"
S_NOUNAPI:      db      "No hay ninguna implementacion UNAPI TCP/IP.",13,10,"$"
S_NOHELPER:     db      "Falta el RAM helper (RAMHELPR).",13,10,"$"
S_SEARCH:       db      "Buscando el PC...$"
S_CRLF:         db      13,10,"$"
