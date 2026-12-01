;==============================================================================
; net.inc - constants shared by MSXDROP.COM and MSXSEND.COM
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
_FNEXT:         equ     41h
_OPEN:          equ     43h
_CREATE:        equ     44h
_CLOSE:         equ     45h
_READ:          equ     48h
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
SB_PIECE:       equ     512             ; POST body piece for one TCP_SEND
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

