# MIPI D-PHY CSI-2 RX RTL DESIGN

## Overview

This project focuses on the RTL design and functional verification of a MIPI D-PHY CSI-2 RX subsystem.

The design converts incoming CSI-2 lane data into a pixel stream format suitable for downstream ISP processing.

The development process followed these stages:

1. **SPEC Study** – Understanding the MIPI D-PHY and CSI-2 specifications.
2. **Python Golden Model** – Developing a reference model to define and validate expected behavior.
3. **RTL Design** – Implementing the Lane Management Layer, Pixel Stream logic, and a Debug Monitor.
4. **Functional Verification** – Comparing RTL behavior against the golden model and validating image data through an ISP testbench.
5. **FPGA Validation** – System-level validation on an FPGA platform.

Specification study materials are available in the `../DOCUMENT` directory.

---

## 1. Development Flow

```text
+--------------------------+
|       SPEC STUDY         |
|                          |
|  MIPI D-PHY / CSI-2      |
|  Specification Analysis  |
+------------+-------------+
             |
             v
+--------------------------+
|    Python Golden Model   |
|                          |
|  Reference Behavior     |
|  Implementation          |
+------------+-------------+
             |
             v
+--------------------------+
|       RTL DESIGN         |
|                          |
|  - Lane Management       |
|  - Pixel Stream          |
|  - Debug Monitor         |
+------------+-------------+
             |
             v
+--------------------------+
|   FUNCTION VERIFICATION  |
|                          |
|  - Golden Model Compare  |
|  - ISP Pipeline TB       |
|  - Error Recovery        |
+------------+-------------+
             |
             v
+--------------------------+
|     FPGA VALIDATION      |
|                          |
|  System-level Image      |
|  Output Validation       |
+--------------------------+
```

---

## 2. RX Architecture

The CSI-2 RX architecture is divided into two major layers:

1. **Lane Management Layer**
2. **Protocol Layer**

My RTL design responsibilities covered:

- Lane Management Layer
- Protocol Layer – Pixel Stream
- Debug Monitor (per-frame link / packet error observation)

### 2.1 Architecture Overview

```text
+--------------------------------------+
|             MIPI D-PHY RX            |
+-------------------+------------------+
                    |
                    v
+--------------------------------------+
|         Lane Management Layer        |
|                                      |
|  - Byte Clock Domain Processing      |
|  - Lane Deskew                       |
|  - Descrambling                      |
|  - Lane Merge (1B -> 8B)             |
+-------------------+------------------+
                    |
                    v
+--------------------------------------+
|             Protocol Layer           |
|                                      |
|  - CSI-2 Protocol Processing         |
|  - Pixel Stream                      |
+-------------------+------------------+
                    |
                    v
+--------------------------------------+
|             ISP Interface            |
|                                      |
|  - VSYNC                             |
|  - HSYNC                             |
|  - DE                                |
|  - Pixel Data                        |
+--------------------------------------+
```

---

## 3. Lane Management Layer

### 3.1 Overview

The Lane Management Layer processes incoming data from multiple D-PHY lanes and combines the data into a unified data stream for the Protocol Layer.

The main processing operations are:

- **Deskew:** Aligning data from multiple lanes at the byte clock level.
- **Descrambling:** Restoring the original data by reversing the scrambling operation.
- **Lane Merge:** Combining lane data into an 8-byte-wide data path.

### 3.2 Lane Merge Architecture

The Lane Merge stage combines incoming lane data into an 8-byte-wide data path.

```text
Lane 0 ----+
Lane 1 ----+
Lane 2 ----+----> Lane Merge ----> 8-Byte Data Path
Lane 3 ----+
```

**Design Motivation: Throughput-Driven Architecture**

The Pixel Stream block uses a 1-pixel-per-clock output interface. Therefore, the internal data processing architecture must provide sufficient throughput to sustain the required pixel output rate.

With the conventional 4-byte-wide data path, achieving the target pixel throughput required a higher operating clock frequency. However, increasing the clock frequency presented timing challenges.

To address this limitation, an 8-byte-wide data path was selected.

The wider data path allows more data to be processed per clock cycle, increasing internal processing throughput and reducing the dependence on aggressively increasing the operating clock frequency.

**Key Design Considerations**

- Pixel Stream output requirement: 1 pixel per clock cycle.
- Conventional architecture: 4-byte-wide data path.
- Selected architecture: 8-byte-wide data path.
- Main objective: Achieve the required pixel throughput while addressing clock frequency and timing constraints.

---

## 4. Pixel Stream

### 4.1 Overview

The Pixel Stream block converts byte-oriented CSI-2 payload data into pixel-oriented data and organizes it into a format suitable for ISP processing.

Its main responsibilities are:

1. Unpacking incoming byte data into pixel data.
2. Buffering pixel data using line buffers.
3. Organizing output data and synchronization signals for the ISP interface.
4. Providing pixel data at a rate of 1 pixel per clock cycle.

### 4.2 Data Processing Flow

```text
+--------------------------+
|     CSI-2 RX Payload     |
|       Byte Data          |
+------------+-------------+
             |
             v
+--------------------------+
|         Unpack           |
|                          |
|  Byte Data -> Pixel Data |
+------------+-------------+
             |
             v
+--------------------------+
|       Line Buffer        |
|                          |
|  Pixel Data Buffering    |
+------------+-------------+
             |
             v
+--------------------------+
|      Pixel Stream        |
|                          |
|  - VSYNC                 |
|  - HSYNC                 |
|  - DE                    |
|  - Pixel Data            |
|  - 1 Pixel / Clock       |
+------------+-------------+
             |
             v
+--------------------------+
|       ISP Pipeline       |
+--------------------------+
```

### 4.3 Line Buffer Architecture Optimization

The line buffer architecture was optimized by changing the memory organization.

| Item | Previous Architecture | Optimized Architecture |
|---|---|---|
| Memory Type | Dual-Port SRAM | Single-Port SRAM |
| Buffer Structure | Dual-Port Memory | Ping-Pong Buffer |
| Main Objective | Conventional buffering | Area and power optimization |

**Reason for Optimization**

The original implementation used Dual-Port SRAM.

To reduce memory area and power consumption, the architecture was changed to use Single-Port SRAM with a Ping-Pong buffering structure.

The Ping-Pong structure alternates between two memory banks, allowing one bank to be used for one operation while the other is used for the opposite operation.

This approach was adopted to reduce the area and power overhead associated with the original Dual-Port SRAM implementation.

---

## 5. Debug Monitor

### 5.1 Overview

The Debug Monitor (`csi2_rx_monitor`) observes link quality and packet-level errors per virtual channel and reports them frame by frame through APB registers, without affecting the data path.

```text
Lane Management (BCLK) -- lane error counter --CDC--+
CSI-2 Packet Decoder / Controller (PCLK) -----------+--> per-VC counters / packet capture
                                                              | frame end (FE)
                                                              v
                                                    per-VC snapshot --> APB registers
```

### 5.2 Registers (per VC, updated at every frame end)

| Register | Content |
|---|---|
| ERR_CNT | {truncation events, bit / lane error events (ECC, CRC, lane sync)} |
| WC_F2F | Received bytes per frame (BER upper bound ≈ ERR_CNT[15:0] / (WC_F2F × 8)) |
| LINE_CNT / PKT_INFO | Received image lines and packets per frame, captured packet index |
| ERR_IDX / ERR_TYPE | First / last error packet index, first error type |
| SP / LP_H / LP_F / LP_WC | Latest short packet; header, CRC (calculated vs. received) and payload size of the captured packet (ECC-corrected and raw) |
| PKT_IDX_CHECK (RW) | Packet index to capture (`0xFFFE`: auto-capture the first error packet) |

### 5.3 Key Design Decisions

- **Frame boundary:** Packet-domain frame end (FE) instead of the ISP VLOCK, so errors on the first line and the last frame are attributed to the correct frame.
- **Lane error CDC:** A free-running BCLK counter is transferred as a value and differenced per frame, so no error pulse is lost across clock domains.
- **Low-cost readout:** Snapshot registers change once per frame and are read without a wide CDC bus.
- **Verification:** RX TOP error-injection scenarios (ECC 1/2-bit, CRC, truncation, missing SoT sync) confirmed counts, error indices, and auto-captured packets per frame.

---

## 6. Functional Verification

Functional verification was performed at multiple levels to validate both individual block behavior and the integrated RX data path.

### 6.1 Lane Management Verification

The Lane Management RTL was verified by comparing its output against the Python Golden Model.

**Verification Flow**

```text
+--------------------------+
|   Python Golden Model    |
+------------+-------------+
             |
             | Expected Output
             v
+--------------------------+
|      RTL Simulation      |
|                          |
|    Lane Management       |
+------------+-------------+
             |
             | Actual Output
             v
+--------------------------+
|     Result Comparison    |
|                          |
|   RTL vs Golden Model    |
+--------------------------+
```

The purpose was to confirm that the RTL implementation produced the expected output defined by the reference model.

### 6.2 Pixel Stream Verification

The Pixel Stream block was verified using an image-based testbench connected to an ISP pipeline model.

**Verification Flow**

```text
+--------------------------+
|       Input Image        |
+------------+-------------+
             |
             v
+--------------------------+
|      Pixel Stream RTL    |
+------------+-------------+
             |
             v
+--------------------------+
|   VSYNC / HSYNC / DE     |
|       Pixel Data         |
+------------+-------------+
             |
             v
+--------------------------+
|       ISP Pipeline       |
|       (Testbench)        |
+------------+-------------+
             |
             v
+--------------------------+
|       Output Image       |
+--------------------------+
```

The verification checked whether the output synchronization signals and pixel data could be correctly processed by the downstream ISP pipeline.

### 6.3 RX TOP Integration Verification

The integrated RX TOP was also verified through an image-based testbench.

**Verification Flow**

```text
+--------------------------+
|       Input Image        |
+------------+-------------+
             |
             v
+--------------------------+
|        RX TOP RTL        |
+------------+-------------+
             |
             v
+--------------------------+
|   VSYNC / HSYNC / DE     |
|       Pixel Data         |
+------------+-------------+
             |
             v
+--------------------------+
|       ISP Pipeline       |
|       (Testbench)        |
+------------+-------------+
             |
             v
+--------------------------+
|       Output Image       |
+--------------------------+
```

This verification evaluated the integrated data path from the RX TOP input to the ISP pipeline output.

### 6.4 Error Injection and Recovery Verification

An important verification objective was to evaluate the RX subsystem's recovery behavior after error injection.

**Main Verification Question:**

Can the RX subsystem recover correctly from an injected error and process the subsequent data burst normally?

The verification focused on:

- Injecting errors into the input data stream.
- Observing the RX subsystem response.
- Checking whether the subsequent burst was processed correctly.
- Confirming recovery of the pixel stream and downstream ISP output.

This approach was used to evaluate not only normal operation but also the robustness of the RX data path under abnormal conditions.

---

## 7. FPGA Validation

FPGA validation was conducted as a system-level validation stage using an FPGA platform with the actual BSP environment.

The validation process involved downloading the FPGA bitstream and checking whether the image output was correctly displayed through the integrated system.

**Validation Flow**

```text
+--------------------------+
|       FPGA Platform      |
+------------+-------------+
             |
             v
+--------------------------+
|    Bitstream Download    |
+------------+-------------+
             |
             v
+--------------------------+
|       BSP Environment    |
+------------+-------------+
             |
             v
+--------------------------+
|    MIPI CSI-2 RX System  |
+------------+-------------+
             |
             v
+--------------------------+
|     Image Display Check  |
+--------------------------+
```

*Note: FPGA validation was performed as part of the overall project. My direct responsibilities focused on RTL design and functional verification.*

---

## 8. Technical Contributions

| Area | Contributions |
|---|---|
| Specification Study | MIPI D-PHY / CSI-2 specification analysis |
| Reference Model | Python-based Golden Model |
| Lane Management | Byte-clock-level deskew, descrambling, and lane merge |
| Architecture Design | 8-byte-wide data path selection for pixel throughput |
| Pixel Stream | Byte-to-pixel unpacking and line buffer implementation |
| Memory Optimization | Dual-Port SRAM to Single-Port SRAM Ping-Pong architecture |
| Debug Monitor | Per-frame BER counters, error packet index, and auto packet capture via APB |
| Functional Verification | RTL-to-Golden Model comparison |
| Image Verification | Pixel Stream and RX TOP image-based verification |
| Robustness Verification | Error injection and subsequent burst recovery testing |

---

## 9. Skills & Technologies

**RTL Design**
- Verilog / SystemVerilog
- RTL Architecture
- Lane Management
- Deskew and Descrambling
- Data Width Conversion
- Pixel Stream Processing
- SRAM-Based Buffer Architecture
- Debug / Observability Logic (CDC, APB Registers)

**Verification**
- Python Golden Model
- RTL Simulation
- Functional Verification
- Image-Based Verification
- ISP Pipeline Testbench
- Error Injection and Recovery Testing

**Interface & System**
- MIPI D-PHY
- MIPI CSI-2 RX
- ISP Interface
- FPGA-Based System Validation

---

## Summary

This project involved the RTL design and functional verification of key components in a MIPI D-PHY CSI-2 RX subsystem.

The main design responsibilities covered the Lane Management Layer and the Pixel Stream block.

The Lane Management Layer implemented byte-clock-level deskew, descrambling, and lane merging. An 8-byte-wide data path was selected to provide sufficient internal throughput for the Pixel Stream's 1-pixel-per-clock output requirement while addressing clock frequency constraints.

The Pixel Stream block converted byte-oriented payload data into pixel-oriented data, buffered it through a Single-Port SRAM Ping-Pong architecture, and generated the output format required by the ISP.

A Debug Monitor was added to report per-frame link quality and packet errors through APB registers for silicon / FPGA debugging.

The verification process included Python Golden Model comparison, image-based functional verification, RX TOP integration testing, and error injection to evaluate recovery behavior.

**Key Focus: Specification Study → Golden Model → RTL Design → Functional Verification → FPGA System Validation**

## Detailed Design Documentation

Detailed design specifications, architecture descriptions, implementation details, and verification results are documented in the following Notion page.

**[MIPI D-PHY CSI-2 RX – Detailed Design Documentation](https://app.notion.com/p/DPHY-CSI-Rx-42da8b2400b08057bd42fdabc2bf7279?source=copy_link)**
