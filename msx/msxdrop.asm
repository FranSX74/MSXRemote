;==============================================================================
; MSXDROP.COM - receive files sent from the PC (msxdrop) over UNAPI TCP/IP
;
; MSX-DOS 2 / Nextor. The MSX always opens the connection: it polls the PC
; for queued files and downloads them in chunks checked with CRC-16.
;
; Build: N80 msxdrop.asm msxdrop.com --direct-output-write
; Usage: MSXDROP [ip[:port]] [/B:n]     n = chunk size in KB (1, 2, 4 or 8)
;==============================================================================

;--- System
BDOS:           equ     0005h
CALSLT:         equ     001Ch
RDSLT:          equ     000Ch
EXTBIO:         equ     0FFCAh
ARG:            equ     0F847h
JIFFY:          equ     0FC9Eh
LINLEN:         equ     0F3B0h

;--- MSX-DOS 2 functions
_CONOUT:        equ     02h
_INNOE:         equ     08h
_STROUT:        equ     09h
_CONST:         equ     0Bh
_FFIRST:        equ     40h
_CREATE:        equ     44h
_CLOSE:         equ     45h
_WRITE:         equ     49h
_DELETE:        equ     4Dh
_RENAME:        equ     4Eh
_FLUSH:         equ     5Fh
_TERM:          equ     62h
_DEFAB:         equ     63h
_DOSVER:        equ     6Fh

;--- UNAPI TCP/IP functions and errors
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

ERR_NO_FREE_CONN: equ   9
ERR_NO_CONN:    equ     11
ERR_BUFFER:     equ     13

TCP_ESTABLISHED: equ    4

;--- Settings
DEF_PORT:       equ     8090
ANN_PORT:       equ     8091
DEF_CHUNK:      equ     4096
MAX_TRIES:      equ     12
T_CONNECT:      equ     300             ; jiffies (5 s at 60 Hz, 6 s at 50 Hz)
T_IDLE:         equ     300             ; max silence while receiving
T_ASK:          equ     900             ; overwrite question (under SEEN_TIMEOUT)
T_DISCOVER:     equ     180
T_POLL:         equ     50

;--- RAM work areas in page 2 (UNAPI must never get buffers in page 1)
CRC_HI:         equ     8000h           ; 256 bytes, page aligned
CRC_LO:         equ     8100h           ; 256 bytes, CRC_HI + 100h
FIB:            equ     8200h           ; 64 bytes
PBLK:           equ     8240h           ; 11 bytes TCP_OPEN parameters
REQ:            equ     8260h           ; request text, 96 bytes
UDPBUF:         equ     82C0h           ; 64 bytes
PATHB:          equ     8300h           ; request path, 64 bytes
RAW:            equ     8400h           ; response, RAWMAX bytes
RAWMAX:         equ     8192+512

        org     100h

;==============================================================================
; Main program
;==============================================================================

START:
        ld      e,12                    ; clear the screen
        call    PUTCH
        ld      de,S_TITLE
        call    PRINT
        call    RULE

        ld      c,_DOSVER
        call    BDOS
        ld      a,b
        cp      2
        ld      de,S_NODOS2
        jp      c,FATAL

        ld      de,ABORT_H
        ld      c,_DEFAB
        call    BDOS

        call    BUILD_CRC
        call    PARSE_ARGS
        ld      de,S_BADARG
        jp      c,FATAL

        call    FIND_UNAPI
        jp      c,FATAL
        call    PRINT_UNAPI

        ld      a,(HAVE_IP)
        or      a
        jr      nz,.have
        call    DISCOVER
        ld      de,S_NOSRV
        jp      c,FATAL
.have:
        ld      de,S_SERVER
        call    PRINT
        call    PRINT_SERVER
        call    CRLF
        call    RULE

        ld      hl,P_HELLO
        call    HTTP_GET

;--- Poll the queue forever
MAIN:
        call    CHECK_ESC
        jp      z,EXIT

        ld      hl,P_QUEUE
        call    HTTP_GET
        jr      c,.offline
        ld      hl,(HTTP_STATUS)
        ld      de,200
        or      a
        sbc     hl,de
        jr      nz,.offline

        ld      a,1
        call    SET_STATUS
        ld      hl,(BODY_LEN)
        ld      a,h
        or      l
        jr      z,.idle
        call    PARSE_QLINE
        jr      c,.idle
        call    RECV_FILE
        ld      a,0
        ld      (STATUS),a              ; print "waiting" again after a file
        jr      MAIN

.offline:
        ld      a,2
        call    SET_STATUS
.idle:
        ld      hl,T_POLL
        call    PAUSE
        jp      z,EXIT
        jr      MAIN

;--- A = new status (1 waiting, 2 offline); print it when it changes
SET_STATUS:
        ld      hl,STATUS
        cp      (hl)
        ret     z
        ld      (hl),a
        ld      de,S_WAITING
        cp      1
        jr      z,.p
        ld      de,S_OFFLINE
.p:     jp      PRINT

EXIT:
        ld      de,S_BYE
        call    PRINT
        ld      b,0
        ld      c,_TERM
        jp      BDOS

;--- DE = $-terminated message
FATAL:
        call    PRINT
        ld      b,0
        ld      c,_TERM
        jp      BDOS

;--- Abort routine: called by DOS on CTRL-C/STOP, errors and _TERM
ABORT_H:
        push    af
        push    bc
        call    CLEANUP_TMP
        ld      a,(UMODE)
        or      a
        jr      z,.nou
        ld      b,0                     ; all transient connections
        ld      a,TCPIP_TCP_ABORT
        call    UNAPI
.nou:   pop     bc
        pop     af
        ret

;==============================================================================
; Receive one file. FID, FSIZE, FFLAG and FNAME come from PARSE_QLINE.
;==============================================================================

RECV_FILE:
        call    CRLF
        ld      hl,FNAME
        call    PRINTZ
        ld      de,S_OPENP
        call    PRINT
        ld      hl,(FSIZE)
        ld      de,(FSIZE+2)
        call    PRINT_DEC32
        ld      de,S_BYTES
        call    PRINT

        ld      a,(FFLAG)
        cp      'O'
        jr      z,.new
        ld      de,FNAME
        ld      b,0
        ld      ix,FIB
        ld      c,_FFIRST
        call    BDOS
        or      a
        jr      nz,.new
        call    ASK_OVERWRITE
        jr      nc,.yes
        ld      de,S_KEEP
        call    PRINT
        ld      hl,R_EXIST
        jp      REPORT
.yes:   ld      a,'O'                   ; the rename deletes the old file
        ld      (FFLAG),a

.new:
        ld      de,TMPNAME
        ld      c,_DELETE
        call    BDOS
        ld      de,TMPNAME
        xor     a
        ld      b,0
        ld      c,_CREATE
        call    BDOS
        or      a
        jp      nz,.diskerr
        ld      a,b
        ld      (FH),a
        ld      a,1
        ld      (TMPOPEN),a

        ld      hl,0
        ld      (OFF),hl
        ld      (OFF+2),hl
        ld      (RETRIES),hl
        call    PROGRESS

;--- Next chunk: CLEN = min(CHUNK, FSIZE - OFF)
.chunk:
        ld      hl,(FSIZE)
        ld      de,(OFF)
        or      a
        sbc     hl,de
        ld      c,l
        ld      b,h                     ; BC = low word of remainder
        ld      hl,(FSIZE+2)
        ld      de,(OFF+2)
        sbc     hl,de                   ; HL = high word of remainder
        ld      a,h
        or      l
        jr      nz,.full
        ld      a,b
        or      c
        jp      z,.complete
        ld      hl,(CHUNK)
        or      a
        sbc     hl,bc
        jr      c,.full                 ; remainder > CHUNK
        ld      (CLEN),bc
        jr      .go
.full:  ld      hl,(CHUNK)
        ld      (CLEN),hl
.go:    xor     a
        ld      (TRIES),a

.try:
        call    MAKE_FPATH
        ld      hl,PATHB
        call    HTTP_GET
        jr      c,.bad
        ld      hl,(HTTP_STATUS)
        ld      de,410
        or      a
        sbc     hl,de
        jp      z,.cancelled
        ld      hl,(HTTP_STATUS)
        ld      de,200
        or      a
        sbc     hl,de
        jr      nz,.bad
        ld      hl,(BODY_LEN)
        ld      de,(CLEN)
        or      a
        sbc     hl,de
        jr      nz,.bad
        ld      a,(HAS_CRC)
        or      a
        jr      z,.bad
        ld      hl,(BODY_PTR)
        ld      bc,(CLEN)
        call    CRC16
        ld      hl,(HDR_CRC)
        or      a
        sbc     hl,de
        jr      nz,.bad

        ld      a,(FH)
        ld      b,a
        ld      de,(BODY_PTR)
        ld      hl,(CLEN)
        ld      c,_WRITE
        call    BDOS
        or      a
        jp      nz,.diskerr
        ld      de,(CLEN)
        or      a
        sbc     hl,de
        jp      nz,.diskerr

        ld      hl,(OFF)
        ld      de,(CLEN)
        add     hl,de
        ld      (OFF),hl
        jr      nc,.nc
        ld      hl,(OFF+2)
        inc     hl
        ld      (OFF+2),hl
.nc:    call    PROGRESS
        call    CHECK_ESC
        jp      z,.user
        jp      .chunk

.bad:
        ld      hl,(RETRIES)
        inc     hl
        ld      (RETRIES),hl
        call    PROGRESS
        ld      a,(TRIES)
        inc     a
        ld      (TRIES),a
        cp      MAX_TRIES
        jr      nc,.neterr
        ld      l,a                     ; wait TRIES * 15 jiffies
        ld      h,0
        add     hl,hl
        ld      e,l
        ld      d,h
        add     hl,hl
        add     hl,hl
        add     hl,hl
        or      a
        sbc     hl,de
        call    PAUSE
        jr      z,.user
        jp      .try

.complete:
        ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        call    BDOS
        xor     a
        ld      (TMPOPEN),a
        ld      a,(FFLAG)
        cp      'O'
        jr      nz,.ren
        ld      de,FNAME
        ld      c,_DELETE
        call    BDOS
.ren:   ld      de,TMPNAME
        ld      hl,FNAME
        ld      c,_RENAME
        call    BDOS
        or      a
        jr      nz,.diskerr
        call    FLUSH
        ld      de,S_OK
        call    PRINT
        ld      hl,R_OK
        jr      REPORT

.cancelled:
        call    CLEANUP_TMP
        ld      de,S_CANCEL
        jp      PRINT

.neterr:
        call    CLEANUP_TMP
        ld      de,S_NETERR
        call    PRINT
        ld      hl,R_ERR
        jr      REPORT

.diskerr:
        call    CLEANUP_TMP
        ld      de,S_DISKERR
        call    PRINT
        ld      hl,R_DISK
        jr      REPORT

.user:
        call    CLEANUP_TMP
        ld      hl,R_USER
        call    REPORT
        jp      EXIT

;--- Tell the PC how the file ended. HL = result string. Retries for ~10 s.
REPORT:
        ld      (RESULT),hl
        ld      de,PATHB
        ld      hl,P_DONE
        call    APPEND
        ld      a,(FID+1)
        call    PUTHEX
        ld      a,(FID)
        call    PUTHEX
        ld      hl,P_RESULT
        call    APPEND
        ld      hl,(RESULT)
        call    APPEND
        xor     a
        ld      (de),a
        ld      b,10
.again: push    bc
        ld      hl,PATHB
        call    HTTP_GET
        pop     bc
        ret     nc
        push    bc
        ld      hl,60
        call    PAUSE
        pop     bc
        djnz    .again
        ret

;--- Write the DOS buffers to disk (the user may power off right away)
FLUSH:
        ld      b,0FFh
        ld      d,0
        ld      c,_FLUSH
        jp      BDOS

;--- Close and delete the temporary file if it is open
CLEANUP_TMP:
        ld      a,(TMPOPEN)
        or      a
        ret     z
        xor     a
        ld      (TMPOPEN),a
        ld      a,(FH)
        ld      b,a
        ld      c,_CLOSE
        call    BDOS
        ld      de,TMPNAME
        ld      c,_DELETE
        jp      BDOS

;--- PATHB = "/f/<id>/<offset>/<len>" (hex)
MAKE_FPATH:
        ld      de,PATHB
        ld      hl,P_FILE
        call    APPEND
        ld      a,(FID+1)
        call    PUTHEX
        ld      a,(FID)
        call    PUTHEX
        ld      a,'/'
        ld      (de),a
        inc     de
        ld      a,(OFF+3)
        call    PUTHEX
        ld      a,(OFF+2)
        call    PUTHEX
        ld      a,(OFF+1)
        call    PUTHEX
        ld      a,(OFF)
        call    PUTHEX
        ld      a,'/'
        ld      (de),a
        inc     de
        ld      a,(CLEN+1)
        call    PUTHEX
        ld      a,(CLEN)
        call    PUTHEX
        xor     a
        ld      (de),a
        ret

;--- CR + "  received / total  retries: n"
PROGRESS:
        ld      e,13
        call    PUTCH
        ld      e,' '
        call    PUTCH
        ld      e,' '
        call    PUTCH
        ld      hl,(OFF)
        ld      de,(OFF+2)
        call    PRINT_DEC32
        ld      de,S_OF
        call    PRINT
        ld      hl,(FSIZE)
        ld      de,(FSIZE+2)
        call    PRINT_DEC32
        ld      hl,(RETRIES)
        ld      a,h
        or      l
        ret     z
        ld      de,S_RETRIES
        call    PRINT
        ld      hl,(RETRIES)
        ld      de,0
        jp      PRINT_DEC32

;--- Parse "IIII SSSSSSSS F NAME.EXT" at BODY_PTR. CY on error.
PARSE_QLINE:
        ld      hl,(BODY_PTR)
        call    HEX4
        ret     c
        ld      (FID),de
        inc     hl
        call    HEX4
        ret     c
        ld      (FSIZE+2),de
        call    HEX4
        ret     c
        ld      (FSIZE),de
        inc     hl
        ld      a,(hl)
        ld      (FFLAG),a
        inc     hl
        inc     hl
        ld      de,FNAME
        ld      b,12
.n:     ld      a,(hl)
        cp      '!'
        jr      c,.e
        ld      (de),a
        inc     hl
        inc     de
        djnz    .n
.e:     xor     a
        ld      (de),a
        ld      a,(FNAME)
        or      a
        ret     nz
        scf
        ret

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

.sent:  ld      hl,RAW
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

;--- Ask whether to overwrite an existing file. The network keeps running.
;    NC = yes (S), C = no (N, ESC or no answer in T_ASK jiffies).
ASK_OVERWRITE:
        ld      de,S_EXISTS
        call    PRINT
        ld      hl,T_ASK
        call    TIMER_START
.l:     call    TCP_WAIT
        ld      c,_CONST
        call    BDOS
        or      a
        jr      z,.t
        ld      c,_INNOE
        call    BDOS
        and     0DFh                    ; upper case (ESC stays 1Bh)
        cp      'S'
        jr      z,.yes
        cp      'N'
        jr      z,.no
        cp      27
        jr      z,.no
.t:     call    TIMER_OUT
        jr      nc,.l
        ld      a,'N'
.no:    ld      a,'N'
        call    .echo
        scf
        ret
.yes:   call    .echo
        or      a
        ret
.echo:  ld      e,a
        call    PUTCH
        jp      CRLF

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

;--- Parse "[a.b.c.d[:port]] [/B:n]" from the command line. CY on error.
PARSE_ARGS:
        ld      hl,80h
        ld      a,(hl)
        inc     hl
        ld      e,a
        ld      d,0
        push    hl
        add     hl,de
        ld      (hl),0
        pop     hl
.next:  call    SKIPSP
        ld      a,(hl)
        or      a
        ret     z
        cp      '/'
        jr      z,.opt
        ld      de,SRV_IP
        ld      b,4
.oct:   push    de
        push    bc
        call    DEC16
        pop     bc
        ld      a,d
        or      a
        ld      a,e
        pop     de
        scf
        ret     nz
        ld      (de),a
        ld      a,b
        cp      1
        jr      z,.last
        ld      a,(hl)
        cp      '.'
        scf
        ret     nz
        inc     hl
.last:  inc     de
        djnz    .oct
        ld      a,1
        ld      (HAVE_IP),a
        ld      a,(hl)
        cp      ':'
        jr      nz,.next
        inc     hl
        call    DEC16
        ld      (SRV_PORT),de
        jr      .next
.opt:   inc     hl
        ld      a,(hl)
        and     0DFh
        cp      'B'
        scf
        ret     nz
        inc     hl
        ld      a,(hl)
        cp      ':'
        scf
        ret     nz
        inc     hl
        call    DEC16
        ld      a,e
        cp      1
        jr      z,.chk
        cp      2
        jr      z,.chk
        cp      4
        jr      z,.chk
        cp      8
        scf
        ret     nz
.chk:   add     a,a
        add     a,a
        ld      d,a                     ; n KB = n * 4 * 256
        ld      e,0
        ld      (CHUNK),de
        jr      .next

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
; Data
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
STATUS:         db      0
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
HTTP_STATUS:    dw      0
BODY_PTR:       dw      0
BODY_LEN:       dw      0
FID:            dw      0
FSIZE:          dw      0,0
FFLAG:          db      0
FNAME:          ds      13
FH:             db      0
TMPOPEN:        db      0
OFF:            dw      0,0
CLEN:           dw      0
TRIES:          db      0
RETRIES:        dw      0
RESULT:         dw      0

TMPNAME:        db      "MSXDROP.$$$",0
S_TCPIP:        db      "TCP/IP",0
ANN_MAGIC:      db      "MSXD!"
H_CL:           db      "content-length:",0
H_CRC:          db      "x-crc:",0
P_GET:          db      "GET ",0
P_HTTP:         db      " HTTP/1.0",13,10,13,10,0
P_HELLO:        db      "/h?n=MSX",0
P_QUEUE:        db      "/q",0
P_FILE:         db      "/f/",0
P_DONE:         db      "/d/",0
P_RESULT:       db      "?r=",0
R_OK:           db      "ok",0
R_ERR:          db      "err",0
R_DISK:         db      "disk",0
R_USER:         db      "user",0
R_EXIST:        db      "exist",0

S_UNAPI:        db      "UNAPI: $"
S_VER:          db      " v$"
S_UROM:         db      " (ROM)",13,10,"$"
S_URAM:         db      " (RAM)",13,10,"$"
S_UP3:          db      " (pag. 3)",13,10,"$"
S_TITLE:        db      "MSXDROP 0.1 - recibe archivos del PC",13,10,"$"
S_NODOS2:       db      "Necesita MSX-DOS 2 o Nextor.",13,10,"$"
S_BADARG:       db      "Uso: MSXDROP [ip[:puerto]] [/B:1|2|4|8]",13,10,"$"
S_NOUNAPI:      db      "No hay ninguna implementacion UNAPI TCP/IP.",13,10,"$"
S_NOHELPER:     db      "Falta el RAM helper (RAMHELPR).",13,10,"$"
S_NOSRV:        db      "No encuentro el PC. Usa: MSXDROP <ip>",13,10,"$"
S_SEARCH:       db      "Buscando el PC...$"
S_SERVER:       db      "Servidor: $"
S_WAITING:      db      "Esperando archivos (ESC sale)",13,10,"$"
S_OFFLINE:      db      "El PC no responde; sigo intentandolo...",13,10,"$"
S_OPENP:        db      " ($"
S_BYTES:        db      " bytes)",13,10,"$"
S_OF:           db      " / $"
S_RETRIES:      db      "  reintentos: $"
S_OK:           db      "  OK",13,10,"$"
S_EXISTS:       db      "  Ya existe. Sobrescribir? (S/N) $"
S_KEEP:         db      "  No se sobrescribe.",13,10,"$"
S_CANCEL:       db      13,10,"  Cancelado en el PC.",13,10,"$"
S_NETERR:       db      13,10,"  Fallo de red: archivo descartado.",13,10,"$"
S_DISKERR:      db      13,10,"  Error de disco: archivo descartado.",13,10,"$"
S_BYE:          db      13,10,"Adios.",13,10,"$"
S_CRLF:         db      13,10,"$"
