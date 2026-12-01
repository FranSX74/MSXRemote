;==============================================================================
; MSXSEND.COM - send files from the MSX to the PC (msxdrop) over UNAPI TCP/IP
;
; MSX-DOS 2 / Nextor. The reverse of MSXDROP: the MSX finds the PC, sends
; each file in chunks checked with CRC-16 and says OK only when the PC has
; the whole file on its disk.
;
; Usage: MSXSEND file [file...] [ip[:port]] [/B:n]
;        file can have a drive, a path and wildcards; n = chunk KB (1, 2, 4)
;==============================================================================

        include "net.inc"

DATA:           equ     0A600h          ; chunk read from disk, up to 4 KB
MAX_SPECS:      equ     16
T_START:        equ     120             ; pause between retries of a start/end

        org     100h

START:
        ld      de,S_TITLE
        call    PRINT
        call    RULE

        ld      c,_DOSVER
        call    BDOS
        ld      a,b
        cp      2
        ld      de,S_NODOS2
        jp      c,FATAL

        ld      a,(7)                   ; TPA top: DATA needs up to B600h
        cp      0B7h
        ld      de,S_NOMEM
        jp      c,FATAL

        ld      de,ABORT_H
        ld      c,_DEFAB
        call    BDOS

        call    BUILD_CRC
        call    PARSE_ARGS
        ld      de,S_USAGE
        jp      c,FATAL
        ld      a,(NSPECS)
        or      a
        jp      z,FATAL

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

;--- Every file of every spec
        ld      hl,SPECS
        ld      (SPECP),hl
.spec:  ld      hl,(SPECP)
        ld      e,(hl)
        inc     hl
        ld      d,(hl)
        inc     hl
        ld      (SPECP),hl
        ld      (SPEC),de
        ld      b,0                     ; plain files only
        ld      ix,FIB
        ld      c,_FFIRST
        call    BDOS
        or      a
        jr      z,.file
        ld      de,S_NOFILE
        call    PRINT
        ld      hl,(SPEC)
        call    PRINTZ
        call    CRLF
        ld      hl,(NFAIL)
        inc     hl
        ld      (NFAIL),hl
        jr      .nexts
.file:  call    SEND_FILE
        ld      ix,FIB
        ld      c,_FNEXT
        call    BDOS
        or      a
        jr      z,.file
.nexts: ld      hl,NSPECS
        dec     (hl)
        jr      nz,.spec

;--- Summary
        call    RULE
        ld      hl,(NOK)
        ld      de,0
        call    PRINT_DEC32
        ld      de,S_SENT
        call    PRINT
        ld      hl,(NFAIL)
        ld      a,h
        or      l
        jr      z,.bye
        ld      de,S_COMMA
        call    PRINT
        ld      hl,(NFAIL)
        ld      de,0
        call    PRINT_DEC32
        ld      de,S_FAILED
        call    PRINT
.bye:   call    CRLF
        ld      b,0
        ld      c,_TERM
        jp      BDOS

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
; Send the file in FIB
;==============================================================================

SEND_FILE:
        ld      hl,FIB+1
        ld      de,FNAME
        ld      bc,13
        ldir
        ld      hl,FIB+21
        ld      de,FSIZE
        ld      bc,4
        ldir
        ld      hl,0
        ld      (OFF),hl
        ld      (OFF+2),hl
        ld      (RETRIES),hl
        ld      (FID),hl
        xor     a
        ld      (FH),a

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

;--- Ask the PC for an upload id: "/u?n=NAME&s=SIZE"
        ld      de,PATHB
        ld      hl,P_UP
        call    APPEND
        ld      hl,FNAME
        call    APPEND
        ld      hl,P_SIZE
        call    APPEND
        ld      a,(FSIZE+3)
        call    PUTHEX
        ld      a,(FSIZE+2)
        call    PUTHEX
        ld      a,(FSIZE+1)
        call    PUTHEX
        ld      a,(FSIZE)
        call    PUTHEX
        xor     a
        ld      (de),a
        call    GET_RETRY
        jp      c,.neterr
        ld      hl,(HTTP_STATUS)
        ld      de,200
        or      a
        sbc     hl,de
        jp      nz,.refused
        ld      hl,(BODY_PTR)
        call    HEX4
        jp      c,.refused
        ld      (FID),de

        ld      de,FIB
        ld      a,1                     ; read only
        ld      c,_OPEN
        call    BDOS
        or      a
        jp      nz,.diskerr
        ld      a,b
        ld      (FH),a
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
        jr      .read
.full:  ld      hl,(CHUNK)
        ld      (CLEN),hl
.read:  ld      a,(FH)
        ld      b,a
        ld      de,DATA
        ld      hl,(CLEN)
        ld      c,_READ
        call    BDOS
        or      a
        jp      nz,.diskerr
        ld      de,(CLEN)
        or      a
        sbc     hl,de
        jp      nz,.diskerr
        ld      hl,DATA
        ld      bc,(CLEN)
        call    CRC16
        ld      (SB_CRC),de
        xor     a
        ld      (TRIES),a

.try:   call    MAKE_UPATH
        ld      hl,DATA
        ld      (SB_PTR),hl
        ld      hl,(CLEN)
        ld      (SB_LEN),hl
        ld      hl,PATHB
        call    HTTP_POST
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

.bad:   ld      hl,(RETRIES)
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

;--- All sent: the PC checks the size, saves the file and says its name
.complete:
        call    CLOSE_FILE
        ld      de,PATHB
        ld      hl,P_END
        call    MAKE_IDPATH
        call    GET_RETRY
        jr      c,.neterr
        ld      hl,(HTTP_STATUS)
        ld      de,200
        or      a
        sbc     hl,de
        jr      nz,.pcerr
        ld      de,S_OK
        call    PRINT
        ld      hl,(BODY_PTR)           ; the name the PC gave it
        ld      bc,(BODY_LEN)
.name:  ld      a,b
        or      c
        jr      z,.named
        ld      a,(hl)
        cp      ' '
        jr      c,.named
        push    bc
        push    hl
        ld      e,a
        call    PUTCH
        pop     hl
        pop     bc
        inc     hl
        dec     bc
        jr      .name
.named: call    CRLF
        ld      hl,0
        ld      (FID),hl
        ld      hl,(NOK)
        inc     hl
        ld      (NOK),hl
        ret

.refused:
        ld      de,S_REFUSED
        jr      .fail
.pcerr: ld      de,S_PCERR
        jr      .fail
.cancelled:
        ld      de,S_CANCEL
        jr      .fail
.neterr:
        ld      de,S_NETERR
        jr      .fail
.diskerr:
        ld      de,S_DISKERR
.fail:  push    de
        call    CLOSE_FILE
        call    CANCEL_UP
        pop     de
        call    PRINT
        ld      hl,(NFAIL)
        inc     hl
        ld      (NFAIL),hl
        ret

.user:  call    CLOSE_FILE
        call    CANCEL_UP
        jp      EXIT

;--- Close the file if it is open
CLOSE_FILE:
        ld      a,(FH)
        or      a
        ret     z
        ld      b,a
        xor     a
        ld      (FH),a
        ld      c,_CLOSE
        jp      BDOS

;--- Tell the PC to drop the upload FID (one try: it drops stale ones anyway)
CANCEL_UP:
        ld      hl,(FID)
        ld      a,h
        or      l
        ret     z
        ld      de,PATHB
        ld      hl,P_CANCEL
        call    MAKE_IDPATH
        ld      hl,0
        ld      (FID),hl
        ld      hl,PATHB
        jp      HTTP_GET

;--- GET PATHB, trying again for ~10 s on network errors. CY if it never went.
GET_RETRY:
        ld      b,5
.l:     push    bc
        ld      hl,PATHB
        call    HTTP_GET
        pop     bc
        ret     nc
        push    bc
        ld      hl,T_START
        call    PAUSE
        pop     bc
        jp      z,EXIT
        djnz    .l
        scf
        ret

;--- DE = PATHB: path prefix at HL + FID in hex, ASCIIZ
MAKE_IDPATH:
        call    APPEND
        ld      a,(FID+1)
        call    PUTHEX
        ld      a,(FID)
        call    PUTHEX
        xor     a
        ld      (de),a
        ret

;--- PATHB = "/u/<id>/<offset>" (hex)
MAKE_UPATH:
        ld      de,PATHB
        ld      hl,P_CHUNK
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
        xor     a
        ld      (de),a
        ret

;--- CR + "  sent / total  retries: n"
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

;--- Command line: file specs, an optional "a.b.c.d[:port]" and "/B:n".
;    A word is the IP when it has only digits, dots and ':' and three dots
;    (a file can be called 1.BAS). CY on error.
PARSE_ARGS:
        ld      hl,80h
        ld      c,(hl)
        ld      b,0
        inc     hl
        ld      de,ARGBUF
        ld      a,c
        or      a
        jr      z,.copied
        ldir
.copied:
        xor     a
        ld      (de),a
        ld      hl,ARGBUF
.next:  call    SKIPSP
        ld      a,(hl)
        or      a
        ret     z
        cp      '/'
        jr      z,.opt
        ; one word: HL = start; end it with 0
        push    hl
        ld      c,0                     ; dots
        ld      b,1                     ; 1 while it may be an IP
.w:     ld      a,(hl)
        or      a
        jr      z,.wend
        cp      ' '
        jr      z,.wcut
        cp      '.'
        jr      nz,.wd
        inc     c
        jr      .wn
.wd:    cp      ':'
        jr      z,.wn
        cp      '0'
        jr      c,.notip
        cp      '9'+1
        jr      c,.wn
.notip: ld      b,0
.wn:    inc     hl
        jr      .w
.wcut:  ld      (hl),0
        inc     hl
        jr      .wend2
.wend:  ; HL at the final 0: stay there
.wend2: ex      (sp),hl                 ; HL = start, stack = where to go on
        ld      a,b
        or      a
        jr      z,.spec
        ld      a,c
        cp      3
        jr      nz,.spec
        call    PARSE_IP
        pop     hl
        ret     c
        jr      .next
.spec:  ld      a,(NSPECS)
        cp      MAX_SPECS
        jr      nc,.toomany
        push    hl
        ld      e,a
        ld      d,0
        ld      hl,SPECS
        add     hl,de
        add     hl,de
        pop     de
        ld      (hl),e
        inc     hl
        ld      (hl),d
        ld      hl,NSPECS
        inc     (hl)
.toomany:
        pop     hl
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
        scf
        ret     nz
.chk:   add     a,a
        add     a,a
        ld      d,a                     ; n KB = n * 4 * 256
        ld      e,0
        ld      (CHUNK),de
        jp      .next

;--- "a.b.c.d[:port]" at HL into SRV_IP, SRV_PORT. CY on error.
PARSE_IP:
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
        jr      nz,.ok
        inc     hl
        call    DEC16
        ld      (SRV_PORT),de
.ok:    or      a
        ret

        include "net.asm"

;==============================================================================
; Data
;==============================================================================

NSPECS:         db      0
SPECS:          ds      MAX_SPECS*2
SPECP:          dw      0
SPEC:           dw      0
NOK:            dw      0
NFAIL:          dw      0
FID:            dw      0
FSIZE:          dw      0,0
FNAME:          ds      13
FH:             db      0
OFF:            dw      0,0
CLEN:           dw      0
TRIES:          db      0
RETRIES:        dw      0
ARGBUF:         ds      130

P_UP:           db      "/u?n=",0
P_SIZE:         db      "&s=",0
P_CHUNK:        db      "/u/",0
P_END:          db      "/e/",0
P_CANCEL:       db      "/x/",0

S_TITLE:        db      "MSXSEND 0.1 - manda archivos al PC",13,10,"$"
S_USAGE:        db      "Uso: MSXSEND archivo [archivo...] [ip[:puerto]] [/B:1|2|4]",13,10
                db      "     (admite unidad, ruta y comodines: MSXSEND A:\\FOTOS\\*.SC8)",13,10,"$"
S_NOSRV:        db      "No encuentro el PC. Usa: MSXSEND archivo <ip>",13,10,"$"
S_SERVER:       db      "Servidor: $"
S_NOFILE:       db      "No hay archivos: $"
S_OPENP:        db      " ($"
S_BYTES:        db      " bytes)",13,10,"$"
S_OF:           db      " / $"
S_RETRIES:      db      "  reintentos: $"
S_OK:           db      13,10,"  OK en el PC: $"
S_REFUSED:      db      13,10,"  El PC no lo acepta (sin sitio o nombre malo).",13,10,"$"
S_PCERR:        db      13,10,"  El PC no pudo guardarlo.",13,10,"$"
S_CANCEL:       db      13,10,"  Cancelado en el PC.",13,10,"$"
S_NETERR:       db      13,10,"  Fallo de red: no se ha enviado.",13,10,"$"
S_DISKERR:      db      13,10,"  Error de disco al leerlo.",13,10,"$"
S_SENT:         db      " enviados$"
S_COMMA:        db      ", $"
S_FAILED:       db      " con error$"
S_NOMEM:        db      "No hay memoria libre bastante.",13,10,"$"
S_BYE:          db      13,10,"Cancelado.",13,10,"$"
