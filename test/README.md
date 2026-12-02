# Pruebas en openMSX

`emu-test.sh RUNDIR SEGUNDOS "ARGUMENTOS DE MSXDROP" [argumentos del servidor]`

Hace estos pasos:
1. Copia `local/base.dsk` (disco duro Nextor FAT16).
2. Mete en el disco `MSXDROP.COM` y un `AUTOEXEC.BAT` (`RAMHELPR I`, `UNAPINET`, `MSXDROP ...`).
3. Arranca un servidor propio en `RUNDIR/rt` y pone en cola `RUNDIR/files/*`. Lo de `RUNDIR/files-o/*` lo pone con sobrescribir.
4. Ejecuta openMSX (Philips NMS 8250 + Nextor + UnapiNet) los segundos indicados.
5. Vuelca la pantalla y compara cada archivo recibido con su original.

Ejemplos:

    ./emu-test.sh local/run1 90 127.0.0.1
    ./emu-test.sh local/run2 110 127.0.0.1 --fault 0.1     # fallos inyectados
    ./emu-test.sh local/run3 45 ""                         # descubrimiento por UDP

`TCL=otro.tcl` cambia el script de openMSX (por ejemplo, para pulsar ESC o perfilar).

`local/` no va al repositorio. Contiene:
- `base.dsk`: imagen IDE de 100 MB con Nextor, `RAMHELPR.COM` y `UNAPINET.COM`. Este último es el driver v2 de la rama `unapinet-wire-ua-refactor` de antxiko/openMSXnet, sin licencia, así que no se distribuye.
- `home/.openMSX/share`: ROMs del sistema y `extensions/NextorEmu.xml`, que apunta a `Nextor-2.1.0.SunriseIDE.emulators.ROM`.

Hace falta la build de openMSX con UnapiNet (`~/.local/openMSX-integracion/bin/openmsx`, o `OPENMSX=...`). Los scripts ponen `OPENMSX_HOME=local/home/.openMSX`, así que no tocan la configuración de openMSX del usuario.

Funcionan también en macOS (bash 3.2) y en Windows con Git Bash. `lib.sh` reúne lo que cambia de un sistema a otro.
- macOS: `OPENMSX=…/openMSX.app/Contents/MacOS/openmsx`.
- Windows: `OPENMSX=…/install/bin/openmsx.exe` y `OPENMSX_SYSTEM_DATA` con la carpeta `share` en formato Windows (`cygpath -w`). openMSX necesita el escritorio: por SSH hay que lanzar las pruebas con una tarea programada interactiva, no directamente. `tools/fat.py` lee y escribe la FAT16 de la imagen (ls, get, put, del).

`console-test.sh RUNDIR SEGUNDOS` arranca openMSX con MSXR cargado en BASIC y el servicio, y espera a que MSXR conecte (`RUNDIR/READY`). La consola necesita un terminal, así que se abre aparte:

    XDG_RUNTIME_DIR=$(cat RUNDIR/rt.txt) ../pc/dist/msxdrop remote console

Probada así en Linux, macOS y Windows (por `ssh -tt`): `PRINT "HOLA";2+3`, una línea con ñ, F4 (LIST) y Ctrl+Q.

`remote-test.sh RUNDIR SEGUNDOS` prueba MSXR. `MACHINE=` y `RAMEXT=` cambian la máquina y la ampliación de memoria (por defecto `Philips_NMS_8250` y `ram1mb`). openMSX no trae una de 256 KB: para probarla, copia `ram512k.xml` a `local/home/.openMSX/share/extensions/ram256k.xml` y cambia 512 por 256.
