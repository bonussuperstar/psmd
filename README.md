# PSMD - Emulador de Sega Mega Drive / Genesis

Emulador modular de **Sega Mega Drive / Genesis** escrit en **C#** (nucli d'emulació compilat automàticament amb .NET Framework 4.8) i **PowerShell / WinForms** (interfície gràfica, opcions i eines de desenvolupament).

Inclou suport per a **YM2612 + SN76489 PSG**, **VDP**, **SVP** (*Virtua Racing*), càrrega de ROMs comprimides en `.zip`, eines integrades d'inspecció i un sistema desacoplat de **visualitzadors musicals externs via Named Pipe** en Direct3D 9.

---

## Requisits

- **Windows 10 / 11**
- **Windows PowerShell 5.1** (inclòs per defecte a Windows)
- **.NET Framework 4.8** (inclòs a Windows 10/11; utilitzat per compilar `core\*.cs` a `bin\Psmd.Core.dll`)
- **Direct3D 9** (`d3d9.dll`) per als visualitzadors musicals externs

---

## Com executar-lo

### Opció recomanada (doble clic)
Executa directament **`Start-MegaDrive.bat`**.

Aquest llançador ja invoca PowerShell amb `-ExecutionPolicy Bypass` i `-STA`, de manera que funciona encara que Windows tingui restringida l'execució de scripts `.ps1`:

```bat
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Start-MegaDrive.ps1" %*
```

### Des de consola
També pots obrir una ROM directament o forçar la recompilació del nucli C#:

```powershell
.\Start-MegaDrive.bat "C:\ruta\joc.md"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\Start-MegaDrive.ps1 -Recompile
```

---

## Característiques principals

- **Nucli modular C# (`core\`):**
  - CPU principal **Motorola 68000** (`Cpu68k.cs`) i coprocessador **Z80** (`CpuZ80.cs`).
  - **VDP** (`Vdp.cs`) amb renderització per scanline, modes H32/H40, Shadow/Highlight, màscara de columna esquerra i DMA (incloent la latència de 1 paraula per a cartutxos SVP).
  - **SVP / SSP1601** (`Svp.cs`) per a *Virtua Racing*.
  - Àudio en temps real amb **YM2612** (FM 6 canals + DAC) i **SN76489** (PSG 3 tons + soroll) via `WaveOutAudio.cs`.
  - Suport de formats `.bin`, `.md`, `.gen`, `.smd` i `.zip` (si el `.zip` conté més d'una ROM, carrega la primera).
  - **Auto-regió** (`Auto`, `NTSC-U 60 Hz`, `NTSC-J 60 Hz`, `PAL 50 Hz`) i selector de comandament de 3/6 botons.
  - Configuració persistent a `config.json` (ROMs recents, volum mestre, escala, scanlines, teclat).
- **Arrossegar i deixar anar (Drag & Drop):** pots arrossegar una ROM directament sobre la finestra principal.

---

## Eines Dev integrades (`Eines Dev`)

| Eina | Drecera | Descripció |
|------|---------|------------|
| **Visualitzador d'Àudio i Oscil·loscopis Stereo R/L** | `F9` | Oscil·loscopis per canal YM2612 (L/R) i PSG, pics, mute/solo i volum mestre |
| **Inspector de Vídeo** | `F10` | Sprites (SAT), tiles, tileset i tilemaps |
| **Debugger 68K** | `F11` | Desensamblador 68000, registres, breakpoints i visor de memòria Hex |
| **Visualitzadors musicals** | Menú | Escaneja dinàmicament `visualizers\*.ps1` i els llança sense consola |

### Altres dreceres principals
- `Ctrl+O`: Obrir ROM
- `F5`: Pausa / Continuar
- `F6`: Avançar 1 frame
- `Ctrl+R`: Reiniciar consola

---

## Visualitzadors musicals externs (Named Pipe + Direct3D 9)

PSMD exposa un servidor Named Pipe asíncron i multiclient (`\\.\pipe\Psmd_MusicVis`, protocol binari `"PSMD"` de **256 bytes** Little-Endian, fins a 8 visualitzadors simultanis).

Els plugins inclosos a `visualizers\` s'executen com a processos independents **sense finestra de consola** i es tanquen automàticament (alliberant els recursos D3D9) quan es tanca l'emulador:

- **`StereoNeon_D3D9.ps1`**: pilars FM estèreo L/R, diamants PSG i 3 presets (`STEREO NEON`, `WARP TUNNEL`, `SCOPE RINGS`).
- **`PianoRoll_D3D9.ps1`**: teclat de piano de 6 octaves (`C1`–`C7`) amb cinta de notes en temps real, carril DAC/Noise i 3 presets (`PIANO ROLL`, `STEREO SPLIT`, `LANE TRACKER`).
- **`VaporWinamp_D3D9.ps1`**: estètica Vaporwave i plugins clàssics de Winamp amb 3 presets (`VAPORWAVE SUN`, `MILKDROP PLASMA`, `WINAMP AVS`).

### Controls dels visualitzadors
- `Espai` / `M`: canviar de preset
- `F` / `F11`: pantalla completa sense vores
- `H`: mostrar / amagar HUD (`PIPE OK` / `PIPE OK IDLE` / `DEMO`)
- `D`: activar / desactivar manualment el mode `DEMO`
- `Esc`: tancar

També es poden obrir directament en **mode `DEMO` autònom** (sense emulador):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\visualizers\VaporWinamp_D3D9.ps1
```

Per crear nous visualitzadors compatibles, consulta l'especificació completa del protocol i la plantilla de prompt a [PROMPT_PLUGINS.md](PROMPT_PLUGINS.md).

---

## Estructura del projecte

```text
psmd/
├── Start-MegaDrive.bat      # Llançador Windows (amb ExecutionPolicy Bypass)
├── Start-MegaDrive.ps1      # Punt d'entrada PowerShell
├── PROMPT_PLUGINS.md        # Protocol binari Psmd_MusicVis i plantilla de plugins
├── core/                    # Motor d'emulació en C# (compilat a bin\Psmd.Core.dll)
├── ui/                      # Interfície WinForms i eines Dev en PowerShell
└── visualizers/             # Visualitzadors musicals externs (Direct3D 9)
```

---

## Nota legal

Aquest repositori no inclou ni distribueix ROMs comercials. Els directoris `roms/`, `bin/`, `dist/` i fitxers com `config.json`, `rom.md` o `*.bin/*.gen/*.smd/*.zip` estan exclosos al `.gitignore`.
