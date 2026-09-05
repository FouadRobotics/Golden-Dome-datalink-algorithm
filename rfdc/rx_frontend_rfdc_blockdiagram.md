# `rx_frontend_rfdc.slx` — RFSoC platform block diagram

Target structure for the receiver, mapped onto the **SoC Blockset RFSoC template**
(Top / FPGA / Processor three-model reference). The diagrams below are the block
diagram to build toward: what goes in the **PL** (FPGA model, HDL Coder), the
**PS** (Processor model, Embedded Coder), and which **AXI4** interface carries
each cut.

- **Hardened silicon (configure, don't synthesize):** RF Data Converter, SD-FEC.
- **PL = HDL** — MF bank + demod = the DUT. Fixed-point, one rate per clock domain.
- **PS = C** — control plane + low-rate back-end. Floating-point OK.

Current state of the file = **Stage A only**: a single 8×8 RF Data Converter with
DDC I/Q logged to workspace. The diagrams add the FPGA/Processor models and the
AXI fabric around it.

---

## 1. Top model (`rx_frontend_rfdc` = SoC top / testbench)

```mermaid
flowchart LR
  subgraph STIM["ADC stimulus (CE model taps)"]
    RC0["RF_Chain0<br/>BFSK+CPFSK"]
    RC1["RF_Chain1<br/>DQPSK+DPSK"]
    RC2["RF_Chain2<br/>GMSK"]
    RC3["RF_Chain3<br/>16QAM"]
  end
  RFDC["RF Data Converter (8x8, Behavioral)<br/>4 ADC tiles - per-band Fine NCO + decimate<br/>I/Q out, 80% / 89 dB (hardened IP)"]
  FPGA["FPGA model-ref (PL)<br/>rx_pl_algo"]
  MC["Memory Channel<br/>AXI4-Stream to SW via DMA -> DDR"]
  PROC["Processor model-ref (PS)<br/>rx_ps_backend"]
  REG["Register Channel<br/>(AXI4-Lite)"]

  RC0 --> RFDC
  RC1 --> RFDC
  RC2 --> RFDC
  RC3 --> RFDC
  RFDC -- "AXI4-Stream I/Q per band" --> FPGA
  FPGA -- "packed results frame" --> MC --> PROC
  PROC -- "config: NCO, coeffs, thresholds" --> REG --> FPGA
  PROC -. "NCO retune (optional, cooperative)" .-> RFDC
```

**What changes vs today:** the six DDC I/Q streams that currently hit `To Workspace`
sinks are instead wired into the **FPGA model-ref** inports. Two new SoC Blockset
blocks appear — **Memory Channel** (PL→PS results) and **Register Channel** (PS→PL
control) — and a **Processor model-ref** replaces the workspace logging.

---

## 2. FPGA model (PL) — `rx_pl_algo` internals

Six band pipelines, one common demod clock domain (per-tile CDC FIFOs at the input).
Each pipeline = **matched-filter bank → argmax hop-detect → 1-of-N select → family
demod → pack**.

```mermaid
flowchart LR
  subgraph IN["I/Q stream inports (from RFDC)"]
    S0["BFSK"] & S1["CPFSK"] & S2["DQPSK"] & S3["DPSK"] & S4["GMSK"] & S5["16QAM"]
  end
  subgraph CDC["per-tile CDC FIFOs -> common 480 MHz"]
    F["FIFO x tiles"]
  end
  subgraph BANDS["per-band pipelines"]
    P0["BFSK: MF bank (4 br) -> argmax -> F1 demod"]
    P1["CPFSK: MF bank (6 br) -> argmax -> F1 demod"]
    P2["DQPSK: MF bank (4 br) -> argmax -> F2 demod"]
    P3["DPSK: MF bank (4 br) -> argmax -> F2 demod"]
    P4["GMSK: MF bank (6 br) -> argmax -> F1 demod"]
    P5["16QAM: MF bank (8 br) -> argmax -> F3 demod"]
  end
  PACK["Pack: bits + symbols + metadata<br/>(active-ch idx, RSSI, lock) -> uint64 frame"]
  OUT["outport -> Memory Channel"]
  REGIN["Register inports:<br/>NCO offsets, MF coeffs, thresholds, AGC"]

  S0 --> F --> BANDS
  S1 --> F
  S2 --> F
  S3 --> F
  S4 --> F
  S5 --> F
  P0 --> PACK
  P1 --> PACK
  P2 --> PACK
  P3 --> PACK
  P4 --> PACK
  P5 --> PACK
  PACK --> OUT
  REGIN --> BANDS
```

Family engines (shared per your DSE §2): **F1** = FM/CPM (discriminator `arg(x·x*₋₁)`
+ pulse/tone MF) for BFSK/CPFSK/GMSK; **F2** = differential PSK (RRC + Gardner +
diff-detect) for DQPSK/DPSK; **F3** = coherent QAM (RRC + Gardner + PLL + slicer,
FEC offloaded) for 16-QAM.

### 2a. One MF-bank branch (instantiated N× per band)

```mermaid
flowchart LR
  IQ["I/Q in"] --> MIXP["Complex Multiply"]
  NCO["NCO (HDL Optimized)<br/>= channel offset"] --> MIXP
  MIXP --> DEC["FIR Decimator (HDL Optimized)<br/>-> few samp/symbol"]
  DEC --> MF["Discrete FIR Filter (HDL Optimized)<br/>= matched filter (RRC / Gaussian / tone)"]
  MF --> MAG["Complex to Mag-Angle (HDL, CORDIC)"]
  MF --> SEL["complex out -> select MUX"]
  MAG --> AM["|branch| -> argmax across N"]
```

`argmax` = **MinMax + MATLAB Function (HDL)** for the index → **Multiport Switch**
routes the winning branch. Only the 1-of-N winner drives the demod.

### 2b. Family demod (built from shared primitives — all HDL)

| Function | PL blocks |
|---|---|
| CFO / differential / discriminator `arg(x·x*₋₁)` | Complex Multiply + Unit Delay + Complex→Mag-Angle (CORDIC) |
| Carrier NCO / PLL (16-QAM) | NCO (HDL) + CORDIC phase det + loop filter (Gain/Add/Delay) |
| Symbol timing (Farrow) | FIR + NCO + MATLAB Function control (hand-built) |
| AGC | Complex→Mag-Angle (CORDIC) + loop filter + Product |
| Slicer / demapper | Lookup Table / Relational Operator / MATLAB Function (HDL) |
| Correlator (preamble / UW) | folded Discrete FIR Filter (HDL) or MATLAB Function |
| Control (dwell gate, hop supervise, framing) | Stateflow Chart (HDL) / MATLAB Function (HDL) |

---

## 3. Processor model (PS) — `rx_ps_backend` internals

```mermaid
flowchart LR
  TM["Task Manager<br/>(fires on DMA buffer-ready IRQ)"]
  INIT["Initialize Function<br/>-> default register writes"]
  SR["Stream Read<br/>(Memory Channel SW side, from DDR)"]
  UNP["Unpack uint64 frame<br/>(Data Type Conversion / MATLAB Function)"]
  BE["Back-end: deframe, CRC, descramble<br/>(MATLAB Function / comm.* System objects)"]
  FEC["SD-FEC drive (16QAM)<br/>or software decoder"]
  OUTb["bit sink / UART / UDP<br/>(or To Workspace, Time Scope in sim)"]
  REGW["Register writes<br/>(thresholds, NCO retune)"]

  TM --> SR --> UNP --> BE --> FEC --> OUTb
  INIT --> REGW
  BE --> REGW
```

All PS blocks are C-codegen (no HDL constraint) — much more freedom than the PL.

---

## 4. Band / tile / NCO reference (from `rx_build_rfdc_full.m`)

| Band | Tile | Ch | Fine NCO (GHz) | Branches | Branch MF | Family |
|---|---|---|---|---|---|---|
| BFSK  | 0 | 0 | -0.87  | 4 | tone (mark/space) | F1 |
| CPFSK | 0 | 1 | -0.18  | 6 | pulse / tone | F1 |
| DQPSK | 1 | 0 | -0.575 | 4 | RRC | F2 |
| DPSK  | 1 | 1 | -0.27  | 4 | RRC | F2 |
| GMSK  | 2 | 0 | -0.975 | 6 | Gaussian | F1 |
| 16QAM | 3 | 0 | -1.16  | 8 | RRC | F3 |

*(NCO/rate values follow the current 2.4/3.84 GSPS frequency plan in `rx_plan_c.m`,
matching the ⚑ Architecture-revision section of `Rx_SigProc_DSE.md`.)*

---

## 5. AXI4 interface summary

| Plane | Block | Direction | Carries |
|---|---|---|---|
| **AXI4-Stream** | RF Data Converter → FPGA | RFDC → PL | DDC-decimated I/Q, width `16 × spc` per component; `tvalid` = whole-frame valid |
| **AXI4-Stream → SW via DMA** | Memory Channel | PL → PS (via DDR) | packed results frame; `_rdEvent` IRQ fires Task Manager |
| **AXI4-Lite** | Register Channel | PS → PL | NCO offsets, MF coeff select, thresholds, AGC targets; status read-back |
| **AXI4 Master** *(optional)* | to PL-DDR4 | PL ↔ DDR | raw / baseband capture for golden compare (record-playback pattern) |

---

## 6. Build stages (folds onto DSE P1–P5)

| Stage | Add | HDL yet? |
|---|---|---|
| **A (now)** | behavioral RF Data Converter, I/Q to workspace | no |
| **B** | FPGA model = MF bank + demod; Memory Channel + Register Channel + Task Manager → platform-accurate **simulation** of the PS/PL split | no (Simulink only) |
| **C (deploy)** | SoC Builder → IP Core Generation workflow, IQ ADC/DAC reference design (ZCU208/XCZU48DR); HDL Coder (PL) + Embedded Coder (PS) | yes |

**Partition rule:** line-rate, every-sample work → PL (HDL). Event-driven / per-frame
/ per-packet work → PS (C). Reference design = **"IQ ADC/DAC Interface"** for ZCU208.
Toolboxes to deploy: HDL Coder + Embedded Coder + SoC Blockset + AMD FPGA/SoC support package.
