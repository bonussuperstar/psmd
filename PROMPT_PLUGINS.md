# PSMD — Guia i Plantilla per a Visualitzadors Musicals Externs (Named Pipe)

Aquest document defineix el protocol binari de telemetria d'àudio de **PSMD** (Sega Mega Drive / Genesis: **YM2612** + **SN76489 PSG**) i inclou una plantilla llesta per enganxar a qualsevol IA per generar nous visualitzadors musicals externs compatibles amb el menú **Eines Dev → Visualitzadors musicals**.

---

## 1. Connexió Named Pipe

| Paràmetre | Valor |
|-----------|-------|
| Nom del pipe | `Psmd_MusicVis` (`\\.\pipe\Psmd_MusicVis`) |
| Direcció | Servidor → Client (`PipeDirection.Out`, client `PipeDirection.In`) |
| Mode | `PipeTransmissionMode.Byte`, asíncron, **multiclient** (fins a 8 instàncies simultànies) |
| Mida del paquet | **256 bytes fixos** (`0x100`), **Little-Endian** |
| Freqüència | 1 paquet per fotograma emulat (~60 Hz NTSC / ~50 Hz PAL) |
| Magic | `"PSMD"` (`0x50 0x53 0x4D 0x44`) |
| Versió | `1` (`uint32` @ `0x04`) |

> Si no hi ha cap client connectat, el servidor no construeix paquets. Si un client llegeix lentament, el servidor descarta la trama per no bloquejar mai l'emulador.

---

## 2. Protocol binari fix (256 bytes, Little-Endian)

### 2.1 Capçalera global (`0x00..0x1F`, 32 bytes)

| Offset | Mida | Tipus | Camp | Descripció |
|--------|------|-------|------|------------|
| `0x00` | 4 | ASCII | `Magic` | `"PSMD"` (`0x50 0x53 0x4D 0x44`) |
| `0x04` | 4 | `uint32` | `Version` | Versió del protocol (`1`) |
| `0x08` | 4 | `uint32` | `FrameCounter` | Comptador incremental de trames publicades |
| `0x0C` | 1 | `byte` | `Flags` | Bit 0: `IsPal` (1=50 Hz, 0=60 Hz), Bit 1: `DacEnabled` (YM CH6 en mode PCM), Bit 2: `Ch3SpecialMode`, Bit 3: `LfoEnabled`, Bit 4: `MasterMuted`, Bit 5: `RomLoaded`, Bit 6: `Paused`, Bit 7: `Shutdown` (1=tancament ordenat de l'emulador; el plugin ha de tancar-se i alliberar D3D) |
| `0x0D` | 1 | `byte` | `MasterVolume` | Volum màster `0..255` (`0` si silenciat) |
| `0x0E` | 2 | `uint16` | `ActiveMask` | Màscara de canals actius: bits `0..5` = YM2612 CH1..CH6, bits `6..9` = PSG Tone 1..3 i Noise |
| `0x10` | 1 | `byte` | `YmLfoFreq` | Registre YM2612 `$22` bits `2..0` (`0..7`) |
| `0x11` | 1 | `byte` | `YmDacSample` | Última mostra DAC 8-bit sense signe (`0x00..0xFF`, `0x80` = silenci) |
| `0x12` | 1 | `byte` | `PsgNoiseCtrl` | Registre de soroll PSG (`0..7`: bit 2 = blanc/periòdic, bits `1..0` = velocitat) |
| `0x13` | 1 | `byte` | `Reserved0` | `0` |
| `0x14` | 1 | `byte` | `YmPeakL` | Pic global màxim YM2612 canal esquerre (`0..255`) |
| `0x15` | 1 | `byte` | `YmPeakR` | Pic global màxim YM2612 canal dret (`0..255`) |
| `0x16` | 1 | `byte` | `PsgPeak` | Pic global màxim PSG (`0..255`) |
| `0x17` | 1 | `byte` | `Reserved1` | `0` |
| `0x18` | 2 | `uint16` | `TriggerMask` | Màscara de dispars d'aquest fotograma (bits `0..5` YM, bits `6..9` PSG) |
| `0x1A` | 2 | `uint16` | `MuteMask` | Màscara de canals silenciats a la finestra Dev Audio |
| `0x1C` | 4 | `byte[4]` | `ReservedHeader` | Reservat (`0`) |

### 2.2 Canals YM2612 FM + DAC (`0x20..0x7F`, 6 × 16 = 96 bytes)

Per cada canal `i` (`0..5`), offset base `base = 0x20 + (i * 16)`:

| Rel | Mida | Tipus | Camp | Descripció |
|-----|------|-------|------|------------|
| `+0x00` | 4 | `float` | `FreqHz` | Freqüència real en Hz (`0` si és DAC o `FNum == 0`) |
| `+0x04` | 2 | `uint16` | `Period` | Registre brut `((Block & 7) << 11) | (FNum & 0x7FF)` |
| `+0x06` | 1 | `byte` | `Volume` | Amplitud instantània `max(VolL, VolR)` (`0..255`) |
| `+0x07` | 1 | `byte` | `Active` | `1` si sona, `0` si mut/apagat |
| `+0x08` | 1 | `byte` | `Trigger` | `1` només el fotograma de dispar (Key-On o transitori DAC); es neteja automàticament després de publicar |
| `+0x09` | 1 | `byte` | `VolL` | Nivell real esquerre (`0..255`) |
| `+0x0A` | 1 | `byte` | `VolR` | Nivell real dret (`0..255`) |
| `+0x0B` | 1 | `byte` | `Pan` | Bit 0: `PanL`, Bit 1: `PanR` |
| `+0x0C` | 1 | `byte` | `Algorithm` | Algorisme FM (`0..7`) |
| `+0x0D` | 1 | `byte` | `Feedback` | Feedback FM (`0..7`) |
| `+0x0E` | 1 | `byte` | `ChannelFlags` | Bit 0: `IsDac`, Bit 1: `KeyOn`, Bit 2: `Muted`, Bit 3: `Solo` |
| `+0x0F` | 1 | `byte` | `Reserved` | `0` |

### 2.3 Canals SN76489 PSG (`0x80..0xBF`, 4 × 16 = 64 bytes)

Per cada canal `j` (`0..3`: `0..2` = Tone 1..3, `3` = Noise), offset base `base = 0x80 + (j * 16)`:

| Rel | Mida | Tipus | Camp | Descripció |
|-----|------|-------|------|------------|
| `+0x00` | 4 | `float` | `FreqHz` | Freqüència real en Hz (to o taxa de desplaçament del soroll) |
| `+0x04` | 2 | `uint16` | `Period` | Registre brut 10-bit de to (`0..1023`) o control de soroll (`0..7`) |
| `+0x06` | 1 | `byte` | `Volume` | Amplitud instantània normalitzada (`0..255`) |
| `+0x07` | 1 | `byte` | `Active` | `1` si sona, `0` si mut/silenci |
| `+0x08` | 1 | `byte` | `Trigger` | `1` només el fotograma de dispar (nota nova o re-dispar de soroll) |
| `+0x09` | 1 | `byte` | `VolumeReg` | Atenuació bruta 4-bit (`0` = màxim, `15` = silenci) |
| `+0x0A` | 1 | `byte` | `NoiseMode` | Només CH3: bit 2 = blanc/periòdic, bits `1..0` = divisor (`0..3`). `0` als tons |
| `+0x0B` | 1 | `byte` | `ChannelFlags` | Bit 0: `IsNoise`, Bit 1: `IsWhiteNoise`, Bit 2: `Muted`, Bit 3: `Solo` |
| `+0x0C` | 4 | `byte[4]` | `Reserved` | `0` |

### 2.4 Zona reservada (`0xC0..0xFF`, 64 bytes)

Tot a `0x00`, reservat per a futures ampliacions compatibles cap enrere.

---

## 3. Plantilla de prompt per generar nous visualitzadors amb IA

Copia i enganxa el bloc següent substituint la descripció visual:

```text
Crea un visualitzador musical extern autocontingut en un únic fitxer PowerShell (.ps1, UTF-8 sense BOM) per a l'emulador de Mega Drive PSMD.

Concepte visual desitjat:
[DESCRIU AQUÍ L'ESTIL VISUAL, COLORS, FORMES, PRESETS I COMPORTAMENT]

Requisits tècnics obligatoris:
1. Un sol fitxer .ps1 dins la carpeta visualizers\ (PowerShell 5.1 + C# 5.0 compilat via Add-Type, compatible amb .NET Framework 4.8).
   - No utilitzis sintaxi C# 6+ (ni $"...", ni nameof, ni ?., ni out var, ni expression-bodied members).
   - Desa'l en UTF-8 sense BOM.
2. Connexió Named Pipe:
   - Pipe: "Psmd_MusicVis" (PipeDirection.In, PipeOptions.Asynchronous o síncron dins fil secundari).
   - Lector en fil de fons (IsBackground = true) que llegeixi sempre els 256 bytes complets (bucle fins acumular 256 B).
   - Valida Magic ASCII "PSMD" a 0x00..0x03 i Version == 1 a 0x04..0x07.
   - Reconneix automàticament cada ~250 ms si es perd la connexió o l'emulador no està obert.
   - Protegeix l'estat compartit amb lock (SyncRoot).
3. Protocol binari Little-Endian de 256 bytes:
   - Capçalera 0x00..0x1F: Magic(4), Version(u32), FrameCounter(u32), Flags(u8 @ 0x0C: b0 PAL, b1 DAC, b2 Ch3Spec, b3 LFO, b4 MasterMuted, b5 RomLoaded, b6 Paused, b7 Shutdown), MasterVolume(u8 @ 0x0D), ActiveMask(u16 @ 0x0E), YmLfoFreq(u8 @ 0x10), YmDacSample(u8 @ 0x11), PsgNoiseCtrl(u8 @ 0x12), YmPeakL(u8 @ 0x14), YmPeakR(u8 @ 0x15), PsgPeak(u8 @ 0x16), TriggerMask(u16 @ 0x18), MuteMask(u16 @ 0x1A).
   - Quan arribi `Flags & 0x80` (`Shutdown`), atura el lector i tanca la finestra al fil UI (`BeginInvoke`) alliberant D3D9 netament abans de sortir.
   - YM2612 CH0..CH5 a base = 0x20 + i*16: FreqHz(float +0), Period(u16 +4), Volume(u8 +6), Active(u8 +7), Trigger(u8 +8), VolL(u8 +9), VolR(u8 +10), Pan(u8 +11: b0 L, b1 R), Algorithm(u8 +12), Feedback(u8 +13), ChannelFlags(u8 +14: b0 IsDac, b1 KeyOn, b2 Muted, b3 Solo).
   - SN76489 PSG CH0..CH3 a base = 0x80 + j*16: FreqHz(float +0), Period(u16 +4), Volume(u8 +6), Active(u8 +7), Trigger(u8 +8), VolumeReg(u8 +9), NoiseMode(u8 +10), ChannelFlags(u8 +11: b0 IsNoise, b1 IsWhiteNoise, b2 Muted, b3 Solo).
4. Mode DEMO automàtic:
   - Si el pipe no està connectat o no hi ha energia sonora durant uns segons, genera animació sintètica coherent (FM estèreo + PSG + dispars rítmics).
5. Motor gràfic Direct3D 9 (d3d9.dll via delegats COM de taula virtual):
   - Fallback automàtic de Hardware Vertex Processing a Software Vertex Processing.
   - Blending additiu (SRCALPHA + ONE) i vel fosc semitransparent d'esteles (D3DSWAPEFFECT_COPY per preservar el backbuffer).
   - Buffers de vèrtexs preassignats fora del bucle de dibuix (zero allocacions per frame).
   - Reacció diferenciada per canal YM2612 (estèreo real L/R + DAC + algorisme) i PSG (3 tons + soroll).
6. Controls de teclat obligatoris:
   - Espai / M: canvi de preset (mínim 2-3 presets).
   - F / F11: pantalla completa sense vores (toggle).
   - H: mostrar/amagar HUD amb estat PIPE OK / DEMO, preset i nivells YM L/R + PSG.
   - Esc: tancar netament amb Dispose() de D3D9 i del lector del pipe.
7. Assegura't que la sintaxi de PowerShell 5.1 sigui 100% vàlida i que el script sigui executable directament des de "Eines Dev -> Visualitzadors musicals".
```
