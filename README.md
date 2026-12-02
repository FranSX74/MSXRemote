# MSXRemote

Conecta un MSX con el PC por wifi o por red: archivos en los dos sentidos y control del MSX desde el PC. Necesita MSX-DOS 2 o Nextor y cualquier implementación UNAPI TCP/IP: el ESP del MSXBook o del SM-X, GR8NET, Obsonet o UnapiNet en openMSX.

| En el MSX | Qué hace |
| --- | --- |
| `MSXDROP.COM` | Recibe los archivos que mandas desde el PC, al estilo de LocalSend. |
| `MSXSEND.COM` | Manda archivos del MSX al PC. |
| `MSXR.BIN` | Residente para BASIC: desde el PC tecleas en el MSX, lees su pantalla, pegas listados, pasas archivos y usas una consola. |

- **PC:** un servicio pequeño (`msxdrop`, un solo ejecutable sin dependencias, escrito en Go) con una página web para manejarlo. En Windows, macOS, Linux y FreeBSD, MSXRemote pone un icono en la bandeja o la barra de menús, sin ventana de terminal. En el escritorio Linux Omarchy hay además un plugin para la barra.
- **MSX:** los tres programas, en ensamblador Z80, de 3 a 4 KB cada uno. Están ya compilados en [Releases](../../releases).

No hay seguridad en el protocolo: está pensado para una red local y para un Z80. La seguridad de la wifi la pone WPA2, y el cifrado lo hace el ESP.

## Cómo funciona

1. Enciendes el servidor en el PC: abres MSXRemote, clic derecho en el icono de Omarchy o `msxdrop on`.
2. En el MSX ejecutas `MSXDROP`. El MSX busca el PC solo: escucha el anuncio UDP del puerto 8091 y, si no lo oye, prueba con la puerta de enlace, que es el PC cuando el MSX está en la red wifi del propio PC.
3. Desde el panel eliges archivos ("Enviar archivos…") o usas `msxdrop send ARCHIVO...`.
4. El MSX los baja uno a uno y los guarda en el directorio actual.

Para que sea fiable aunque el ESP vaya justo:

- **El MSX siempre abre la conexión.** No hace falta que el ESP acepte conexiones entrantes.
- **Trozos con CRC.** El archivo llega por trozos (4 KB por defecto). Cada trozo lleva un CRC-16 y, si llega mal o incompleto, se pide otra vez (hasta 12 veces, con esperas crecientes).
- **Nada a medias en el disco.** El MSX escribe en `MSXDROP.$$$` y solo al terminar lo renombra. Si algo falla, borra el temporal. Después vacía los búferes de DOS para que puedas apagar en cuanto vea `OK`.
- **No pisa lo que ya tienes sin preguntar.** Si el archivo ya existe, el MSX pregunta `Sobrescribir? (S/N)`. Si nadie responde en 15 segundos, no lo sobrescribe, y el panel ofrece "Reenviar y sobrescribir".
- **Nombres 8.3 desde el PC.** El PC convierte los nombres a 8.3 (sin acentos, `~1` si hay choque) y los pide por número, nunca por nombre.

## MSXRemote: el icono en la bandeja (Windows, macOS, Linux y FreeBSD)

MSXRemote lleva el servicio dentro y pone un icono en la bandeja de Windows, en la barra de menús de macOS o en el área de notificación de KDE, XFCE y otros escritorios. No abre ninguna terminal. Un clic en el icono abre un menú:

- el estado del MSX y la orden que hay que escribir en él (`MSXDROP` o `MSXDROP <ip>`);
- **Enviar archivos…** con el selector del sistema;
- **Abrir panel**: la página web completa en el navegador;
- **Pegar en el MSX** (con MSXR conectado): teclea el texto del portapapeles;
- **Lo recibido del MSX**: abrir la carpeta o cambiarla;
- **Cancelar envíos** (si hay cola);
- **Arrancar al iniciar sesión** (apagada por defecto);
- **Salir**.

El icono cambia con el estado: un punto verde (o relleno en macOS) con el MSX conectado y magenta (o hueco) mientras se envía; el porcentaje sale al pasar el ratón (en macOS, junto al icono). Las notificaciones avisan de lo que llega y de lo que se envía. El menú sale en español o en inglés según el idioma del sistema.

Descargas, en [Releases](../../releases):

| Sistema | Archivo | Qué lleva |
| --- | --- | --- |
| Windows | `MSXRemote-0.4.0-windows-amd64.zip` (o `-arm64`) | `MSXRemote.exe` (el icono), `msxdrop.exe` (consola) y `LEEME.txt` |
| macOS 11 o posterior | `MSXRemote-0.4.0-macos.zip` | `MSXRemote.app` (Intel y Apple Silicon) y `msxdrop` (terminal) |
| Linux | `msxdrop-linux-amd64` (o `-arm64`) | `msxdrop tray` pone el icono |
| FreeBSD | `msxdrop-freebsd-amd64` | `msxdrop tray` pone el icono |

Si MSXRemote ya está abierto, abrirlo otra vez muestra el panel. `msxdrop` en la terminal (`send`, `status`, `remote console`…) habla con el servicio de MSXRemote.

Los programas no van firmados, así que la primera vez el sistema avisa:
- **Windows:** SmartScreen dice "Windows protegió su PC": pulsa "Más información" y "Ejecutar de todas formas". El cortafuegos pregunta si dejas que use la red: acepta en redes privadas, o el MSX no llegará al PC.
- **macOS:** descomprime el zip y mueve `MSXRemote.app` a Aplicaciones. La primera vez, clic derecho y "Abrir"; si macOS no ofrece abrirla, Ajustes del Sistema > Privacidad y seguridad > "Abrir igualmente". También vale `xattr -dr com.apple.quarantine MSXRemote.app` en la terminal.
- **Linux y FreeBSD:** `chmod +x msxdrop-*`.

En Linux y FreeBSD el icono usa StatusNotifierItem (D-Bus):
- **KDE Plasma:** funciona tal cual.
- **XFCE:** con el complemento de bandeja del panel ("Status Tray"; probado en GhostBSD).
- **GNOME:** necesita la extensión AppIndicator (Ubuntu y Fedora la traen). Sin ella, MSXRemote avisa y abre el panel en el navegador; el servicio sigue en marcha y `msxdrop off` lo para.

"Arrancar al iniciar sesión" escribe una entrada en el registro del usuario (Windows), un LaunchAgent en `~/Library/LaunchAgents` (macOS) o `~/.config/autostart/msxremote.desktop` (Linux y FreeBSD).

## La página web

El servicio sirve una página en **http://localhost:8090/** desde la que puedes:
- arrastrar archivos para mandarlos al MSX, con la cola, el progreso, cancelar y reenviar;
- ver lo que llega con MSXSEND, descargarlo, y abrir o cambiar la carpeta;
- con MSXR: la pantalla del MSX en vivo (haz clic y escribe), teclear un texto o listado, y pedir o dejar un archivo en el disco del MSX. La pantalla mide lo mismo en 80, 40 o 32 columnas: como en el MSX, en 40 y 32 los caracteres se ensanchan.

Sale en español o en inglés según el idioma del navegador, en modo claro u oscuro según el sistema.

Solo responde desde el propio PC. El puerto 8090 está abierto a la red para el MSX, pero desde otro equipo la página y su API devuelven 403.

Sin icono, desde una terminal, en cualquier sistema:

```sh
msxdrop ui        # arranca el servicio y abre el navegador (Ctrl+C lo para)
```

La página va dentro del ejecutable. Las órdenes de terminal (`msxdrop send`, `remote …`) funcionan en todos los sistemas, también en Windows 10 y 11.

## Instalación en el PC

```sh
./install.sh
```

El instalador (Linux y FreeBSD, sin root) hace tres cosas:
- Copia `msxdrop` en `~/.local/bin`. Si tienes Go, lo compila antes (`pc/build.sh`); si no, usa `pc/dist/msxdrop` (pon ahí el ejecutable de Releases).
- Crea la unidad de usuario `msxdrop.service` (solo con systemd).
- En Omarchy, añade el plugin `msxdrop` a la barra. En otros escritorios (KDE, GNOME, XFCE…), añade MSXRemote al menú de aplicaciones, con su icono: abre `msxdrop tray`.

`pc/build.sh all` compila para todos los sistemas y hace los zip de Windows. `MSXRemote.app` necesita cgo, así que se hace en un Mac con `pc/macos/build-app.sh` (Go y las herramientas de línea de órdenes de Xcode). `pc/icons/make.sh` genera los iconos y `pc/icons/winres.sh` el icono y la versión de los `.exe` (con `llvm-windres`).

En el plugin de Omarchy:

| Clic | Acción |
| --- | --- |
| Izquierdo | Abre el panel: estado del MSX, cola con progreso, cancelar, recientes y reenviar |
| Derecho | Enciende o apaga el servidor |
| Central | Abre el selector de archivos |

Órdenes:

```
msxdrop on | off | toggle          servidor (servicio de usuario de systemd)
msxdrop status [--json]            estado
msxdrop ui                         abrir la página web
msxdrop send [-o] ARCHIVO...       poner en cola (-o: sobrescribir en el MSX)
msxdrop pick [-o]                  elegir con el selector de archivos
msxdrop cancel [ID]                cancelar uno o todos
msxdrop resend ID [-o]             reenviar desde los recientes
msxdrop setup-ap --ifname wlanX [--ssid S] [--psk CLAVE] [--channel 1|6|11]
msxdrop remove-ap
```

## Cortafuegos

Si usas ufw (Omarchy lo trae activo), abre el puerto del servidor a la red local y a la red del punto de acceso:

```sh
sudo ufw allow from 192.168.1.0/24 to any port 8090 proto tcp comment msxdrop
sudo ufw allow from 10.42.0.0/24 to any port 8090 proto tcp comment msxdrop
sudo ufw allow from 10.42.0.0/24 to any port 53 comment msxdrop-ap
sudo ufw allow in to any port 67 proto udp comment msxdrop-ap-dhcp
```

Cambia 192.168.1.0/24 por tu red. Las dos últimas reglas solo hacen falta con el punto de acceso propio.

## Red wifi propia (adaptador USB)

El adaptador tiene que admitir el modo AP: mira que `iw phy` muestre `* AP` en "Supported interface modes". El MT7601U **no** lo admite en Linux. Sí lo admiten, por ejemplo, el RT5370 o el RT5572 (Ralink), el MT7610U o el MT7612U (MediaTek) y el AR9271 (Atheros).

El MSXBook y las demás soluciones wifi para MSX solo usan **2,4 GHz**. MSXDrop crea una red de 2,4 GHz con WPA2 (AES) en un adaptador USB dedicado:

```sh
sudo pacman -S dnsmasq           # NetworkManager lo usa para dar IP al MSX
nmcli device                     # mira el nombre del adaptador USB, p. ej. wlp0s20f0u2
msxdrop setup-ap --ifname wlp0s20f0u2 --psk unaclave123 --channel 6
```

Desde entonces, `msxdrop on` levanta la red `MSXDROP` y `msxdrop off` la apaga. El PC queda en 10.42.0.1 y el MSX recibe una IP por DHCP. En el MSXBook configura el ESP una sola vez con esa red y esa clave.

**Por qué hace falta un adaptador aparte.** La tarjeta interna (Intel AX200) solo puede ser cliente y punto de acceso a la vez si las dos redes comparten canal. Tu wifi de casa va por 5 GHz, y el MSX necesita 2,4 GHz.

**Si el adaptador USB no emite bien la red** (le pasa al RTL88x2BU con el controlador rtw88): intercambia los papeles. Conecta el USB a la wifi de casa (`nmcli --ask dev wifi connect TU_RED ifname <usb>`) y crea la red del MSX en la tarjeta interna: `msxdrop setup-ap --ifname wlp4s0 --channel 6`. Mientras el servidor está encendido, el PC sale a internet por el USB.

**Sin adaptador.** Conecta el MSXBook a la wifi de casa. El MSX encuentra el PC por el anuncio UDP o con `MSXDROP <ip del PC>`; el panel muestra esa IP.

## En el MSX

Copia `MSXDROP.COM` a la SD. Con la pila UNAPI cargada:

```
MSXDROP                    busca el PC solo
MSXDROP 192.168.1.20       IP fija (y :puerto si no es 8090)
MSXDROP /B:8               trozos de 8 KB (1, 2, 4 u 8; por defecto 4)
```

Los archivos se guardan en el directorio actual: haz `CD` antes si los quieres en otra carpeta. ESC sale.

Compilar (necesita [Nestor80](https://github.com/Konamiman/Nestor80)):

```sh
msx/build.sh               # deja MSXDROP.COM, MSXSEND.COM y MSXR.BIN en msx/build/
```

MSXDROP y MSXSEND comparten `msx/net.inc` y `msx/net.asm`: HTTP sobre UNAPI, búsqueda del PC, CRC-16 y salida de texto.

## MSXSEND: del MSX al PC

`MSXSEND.COM` hace lo contrario que MSXDROP: manda archivos del MSX al PC. Busca el PC igual que MSXDROP (anuncio UDP o puerta de enlace). Envía cada archivo por trozos con CRC, y solo dice `OK` cuando el PC tiene el archivo entero en su disco.

```
MSXSEND JUEGO.ROM                       uno
MSXSEND *.BAS A:\FOTOS\*.SC8            varios, con unidad, ruta y comodines
MSXSEND *.BAS 192.168.1.20              IP fija (y :puerto si no es 8090)
MSXSEND *.BAS /B:1                      trozos de 1 KB (1, 2 o 4; por defecto 4)
```

ESC cancela. Al final dice cuántos archivos llegaron y cuántos fallaron.

En el PC, lo recibido va a la carpeta `MSX` de tu carpeta de descargas (por ejemplo `~/Downloads/MSX`).
- MSXSEND nunca pisa un archivo: si `JUEGO.ROM` ya existe, el nuevo se guarda como `JUEGO(1).ROM`.
- Mientras llega, el archivo se guarda con un nombre temporal oculto (`.msxsend-*.part`).
- Al terminar, una notificación avisa.
- El panel muestra lo recibido y tiene dos botones: abrir la carpeta y cambiarla.

```
msxdrop inbox                      la carpeta actual
msxdrop inbox ~/MSX/recibidos      cambiarla (se guarda en ~/.config/msxdrop/config.json)
msxdrop inbox --pick | --open      elegirla con el selector o abrirla
```

## MSXR: el MSX en BASIC, manejado desde el PC

`MSXR.BIN` es un residente para MSX-BASIC. Mientras BASIC espera una tecla, atiende al PC:
- el PC puede teclear en el MSX y leer su pantalla;
- puede mandar y pedir archivos;
- la cola normal del panel también llega por él.

Así puedes cargar un programa BASIC desde el PC, ejecutarlo y ver el resultado sin tocar el MSX.

Requisitos:
- **Nextor o MSX-DOS 2**, y entrar en BASIC desde ellos: MSXR pide su segmento a las rutinas del mapper que instalan.
- **Más de 128 KB de memoria mapeada.** MSXR ocupa 3 KB, pero en un segmento propio de 16 KB. Con 128 KB, MSX-DOS 2, RAMHELPR y UNAPINET ya los usan todos y MSXR dice `No hay segmentos libres`.
- Vale un MSX1: probado en openMSX con un Philips VG-8020 y un cartucho de 256 KB o de 512 KB.

```
BLOAD"MSXR.BIN",R          en BASIC (o en la última línea de un programa)
CALL MSXR                  estado
CALL MSXR("OFF")           dejar de atender al PC; "ON" para volver
CALL MSXR("192.168.1.20")  usar ese PC si no llega el anuncio UDP
```

Mientras MSXR espera al PC, el cursor sale en magenta (color 13) en 80 columnas y en SCREEN 1. En 40 columnas todo el texto comparte color y el cursor no cambia.

Al cargarlo, MSXR teclea solo una línea `CLEAR200,...:DEFUSR=...:Q=USR(0)`. Con ella BASIC le hace sitio, 212 bytes bajo HIMEM. El resto vive en un segmento propio del mapper, así que BASIC casi no pierde memoria.

En el PC:

```
msxdrop remote info               ¿está conectado?
msxdrop remote screen             la pantalla de texto del MSX
msxdrop remote type 'LIST\n'      teclear (\n = Enter)
msxdrop remote put ARCHIVO [NOMBRE.EXT] [-o]
msxdrop remote get NOMBRE.EXT [DESTINO]
msxdrop remote run PROG.BAS       enviarlo, LOAD, RUN y mostrar la pantalla al volver a Ok
msxdrop remote paste [TEXTO|-]    teclear el portapapeles (o el texto, o la entrada estándar)
msxdrop remote console            la pantalla del MSX en el terminal; lo que escribes va al MSX
```

En el panel, con MSXR conectado, salen dos botones: "Pegar en el MSX" y "Consola".

- **Pegar** convierte los saltos de línea en Enter y los acentos al juego de caracteres del MSX. Avisa si una línea pasa de 255 caracteres.
- **La consola** pide la pantalla poco, porque el ESP es lento: cada 0,5 s durante 3 s después de una tecla, y cada 2 s en reposo (`--interval` lo cambia). Las flechas, HOME, INS, DEL, BS, ESC y F1 a F5 funcionan. Ctrl+Q o F10 salen.
- CTRL+STOP no se puede mandar desde el PC: el MSX lo lee del teclado, no del búfer de teclas.

MSXR sigue vivo tras `CALL SYSTEM`: en el `A>` de MSX-DOS 2 el PC puede teclear y leer la pantalla, pero no pasar archivos (el núcleo de DOS está ocupado leyendo la línea). Para eso, `BASIC` y otra vez en el `Ok`. MSXR baja el techo de la memoria de DOS (HIMSAV, F349h) hasta su propio código para que ni DOS ni BASIC lo pisen.

En el MSXBook (ESP con UNAPI en ROM) leer la pantalla tarda unos 0,3 s, teclear una línea otros 0,3 s, y 100 KB de ida y vuelta, unos 12 s.

`test/demo.sh boot` y `test/demo.sh run` hacen una demostración completa en QblueMSX (`--slow` en `remote type` teclea como una persona).

MSXR solo atiende cuando el MSX espera una tecla: en el `Ok` o en un `INPUT`. `INKEY$` no espera, así que un programa en un bucle de `INKEY$` no deja paso al PC. Mientras un programa calcula, el PC espera su turno. El MSX abre una conexión TCP al puerto 8092 del PC (el de MSXDrop + 2) y la mantiene abierta. Con ufw hay que abrirlo:

```sh
sudo ufw allow from 192.168.1.0/24 to any port 8092 proto tcp comment msxdrop-remote
```

## Protocolo

HTTP/1.0, una petición por conexión. Los números van en hexadecimal.

| Petición | Respuesta |
| --- | --- |
| `GET /h?n=NOMBRE` | `OK` (latido) |
| `GET /q` | `IIII SSSSSSSS F NOMBRE.EXT` o vacío. `F` = `O` para sobrescribir, `-` si no |
| `GET /f/<id>/<offset>/<len>` | los bytes, con la cabecera `X-CRC: hhhh` (CRC-16/CCITT-FALSE). `410` si se canceló |
| `GET /d/<id>?r=ok\|err\|disk\|user\|exist` | fin del archivo |
| `GET /u?n=NOMBRE.EXT&s=SSSSSSSS` | MSXSEND empieza un archivo: `IIII`. `507` sin sitio, `413` demasiado grande |
| `POST /u/<id>/<offset>` con `X-CRC: hhhh` | un trozo: `OK`, `400` si el CRC no cuadra (se repite), `409` si el offset no es el esperado, `410` si se canceló |
| `GET /e/<id>` | fin: el PC comprueba el tamaño, guarda el archivo y responde con el nombre final |
| `GET /x/<id>` | MSXSEND cancela |

Anuncio: datagrama UDP al puerto 8091 con `MSXD!` + puerto (2 bytes, little endian) + nombre del PC, cada segundo.

## Pruebas

`test/send-test.sh` prueba MSXSEND igual: archivos de 0 B, 1 B, 4 KB, 4 KB + 1 y 100 KB, uno que ya existe en el PC, una ruta con unidad y uno que no existe. Con `--fault 0.2` (trozos rechazados y respuestas perdidas) también llegan idénticos.

`test/emu-test.sh` prueba todo en openMSX con UnapiNet y Nextor. Más detalles en `test/README.md`. Casos probados:

- Archivos de 0 B, 1 B, 2 KB exactos, 2 KB + 1, 64 KB y 200 KB, y nombres largos con acentos: todos llegan idénticos.
- Con `--fault 0.1` (10 % de trozos corrompidos, cortados o con la conexión tirada) también llegan idénticos.
- Descubrimiento sin IP, "ya existe", sobrescribir, cancelar desde el PC a mitad de envío y salir con ESC.

En openMSX va a unos 13 KB/s con trozos de 8 KB y a unos 8,5 KB/s con 4 KB. En el MSXBook real la velocidad dependerá del ESP.

`test/fakemsx` prueba el servicio en cualquier sistema sin emulador: hace de MSXDROP, MSXSEND y MSXR y usa la CLI (`cd test/fakemsx && go run . ../../pc/dist/msxdrop`). Con `go run . msxr 8090 [ANCHO]` hace de MSXR con una pantalla de 40×24 (o de 32 a 80 columnas) que recoge lo tecleado, para probar `msxdrop remote console` sin MSX. Pasa en Linux, macOS 26 (Apple Silicon) y Windows 11. Los scripts de openMSX de abajo también pasan en los tres (ver `test/README.md`).

`test/remote-test.sh` prueba MSXR; con `MACHINE=` y `RAMEXT=` cambia la máquina y la memoria (por ejemplo `MACHINE=Philips_VG_8020 RAMEXT=ram512k`).

MSXRemote se ha probado con openMSX en Windows 11, macOS 26 y GhostBSD (FreeBSD 15.1 con XFCE): envío y recepción en los dos sentidos.

Las pruebas usan `pc/dist/msxdrop`; `MSXDROP=ruta` usa otro ejecutable. `cd pc && go test` comprueba los nombres 8.3, el CRC y la conversión de teclas.

La versión anterior, en Python, está en la release v0.2.

## Agradecimientos

Inspirado en [msx-net-transfer](https://github.com/antxiko/msx-net-transfer) de Antxiko: anuncio por UDP, HTTP/1.0 simple y archivo temporal con renombrado final. No incluye su código.

El icono de la barra usa el logo MSX (versión vectorial de dominio público de Wikimedia Commons, `MSX-Logo.svg`) con una flecha sobre la S. MSX es una marca de MSX Licensing Corporation.
