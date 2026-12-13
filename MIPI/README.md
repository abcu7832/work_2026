# MIPI D-PHY CSI-2 RX SWEEP TEST & WORKAROUND FIRMWARE

## Overview

This project focuses on investigating and mitigating image streaming issues in the MIPI D-PHY CSI-2 RX subsystem.

An unexpected issue caused streaming images to turn magenta under certain operating conditions. The investigation covered both the image processing pipeline and PHY operating characteristics to identify the underlying causes and develop appropriate countermeasures.

The project consisted of four major stages:

1. **SWEEP TEST Environment Development** – Building an automated test environment for systematic parameter testing and result visualization.
2. **Root Cause Analysis** – Identifying the cause of magenta image output through investigation of CSI-2 RX line management and Bayer pattern alignment.
![Magenta Image Failure](work_2026/MIPI/IMG/MAGENTA2.png)
3. **PHY Failure Analysis** – Investigating defective samples under different temperature, aging, and PHY configuration conditions.
4. **WORKAROUND FIRMWARE Development** – Implementing GPIO-controlled LDO power management and DDR-based diagnostic logging.

---

## Project Workflow

```text
       MIPI CSI-2 RX Image Failure
                    |
          +---------+---------+
          |                   |
          v                   v
    Image Analysis       PHY Failure Analysis
          |                   |
          v                   v
    Line Dropping       SWEEP TEST
          |                   |
          v             Temperature / Aging
    Bayer Pattern       / PHY CSR Conditions
    Corruption                |
          |                   v
          v             PHY Voltage
    Magenta Image       Dependency
          |                   |
          +---------+---------+
                    |
                    v
          WORKAROUND FIRMWARE
                    |
          GPIO-Controlled LDO
                    |
          Automatic Power Control
                    |
                    v
          DDR Ring Buffer Logging
```

---

## 1. SWEEP TEST Environment Development

### 1.1 Background

The initial task was to investigate an unexplained image streaming failure in which the output image turned magenta.

Since the failure conditions were not clearly identified, a systematic test environment was required to evaluate MIPI D-PHY CSI-2 RX behavior under various configurations.

The goal was to make the test process accessible even to users unfamiliar with the internal test procedure, while enabling consistent result collection and analysis.

### 1.2 Test Environment Architecture

An automated test environment was developed using Python and UART communication.

The Python application was developed with AI-assisted coding using Claude, providing a user-friendly interface for controlling test execution and collecting results.

**Test Environment Architecture**

```text
+--------------------------+
|      Python Test App     |
|                          |
|  - Test Configuration    |
|  - UART Communication    |
|  - Result Collection     |
|  - CSV Export            |
|  - Shmoo Visualization   |
|  - HTML Report           |
+------------+-------------+
             |
             | UART
             v
+--------------------------+
|     BSP / Videocore      |
|                          |
|  - Test Start Flag       |
|  - Test Control          |
|  - printf Debug Output   |
+------------+-------------+
             |
             v
+--------------------------+
|       MIPI CSI-2 RX      |
|                          |
|  - Frame Status Check    |
|  - Error Monitoring      |
+--------------------------+
```

### 1.3 Test Automation

The test execution process was integrated into the BSP Videocore firmware.

- Added a dedicated test-start flag within the BSP Videocore environment.
- Implemented UART-based communication between the Python application and the target device.
- Enabled the Python application to control the test-start flag.
- Monitored MIPI RX status on a frame-by-frame basis.
- Used `printf` debug messages to report error conditions and occurrence counts.

During test execution, the firmware reported the error type and the number of occurrences under each test condition.

### 1.4 Result Collection and Visualization

Test results were automatically collected and saved in CSV format.

The collected data was used to generate Shmoo plots, making it easier to identify operating conditions associated with normal and abnormal image streaming behavior.

**Key Features**

- CSV-based test result management
- Shmoo plot generation based on configurable test axes
- Visualization of error occurrence patterns across parameter combinations
- Automated HTML report generation
- Consolidated test result review and comparison

The generated HTML reports provided a convenient way to review and analyze a large volume of test results.

---

## 2. Root Cause Analysis – Magenta Image Failure

### 2.1 Image Processing Pipeline

The image streaming issue was initially observed as a magenta-colored output image.

To identify the root cause, the data flow from the MIPI CSI-2 RX subsystem to the ISP pipeline was investigated.

The image processing pipeline consisted of:

```text
MIPI CSI-2 RX
      |
      v
   RAW Bayer
      |
      v
   Demosaic
      |
      v
Auto White Balance
      |
      v
  RGB Output
```

### 2.2 Root Cause: Bayer Pattern Corruption

The root cause was traced to the line-dropping policy implemented in the CSI-2 RX processing path.

The ISP received RAW Bayer image data and processed it through Demosaic and Auto White Balance stages.

However, the CSI-2 RX line-dropping behavior disrupted the original Bayer pattern arrangement.

Since Bayer reconstruction relies on the spatial arrangement of color-filter samples, dropping lines without preserving the original Bayer pattern caused the input pixel arrangement to become inconsistent with the expected pattern.

As a result, the ISP performed Demosaic and subsequent image processing on corrupted Bayer-pattern data, producing an abnormal magenta-colored image.

### 2.3 Key Finding

The magenta image issue was not simply an ISP processing malfunction.

It originated from the interaction between CSI-2 RX line management and the Bayer-pattern-dependent ISP processing pipeline.

**Key Insight:** Maintaining Bayer pattern alignment is essential when applying line-dropping policies to RAW Bayer image streams.

---

## 3. PHY Failure Analysis

### 3.1 Analysis Objective

In addition to investigating the magenta image issue, another task was to analyze defective samples identified among devices delivered to the customer.

The objective was to determine how the failure behavior changed under different environmental and PHY configuration conditions.

### 3.2 Test Variables

The affected samples were evaluated by varying the following conditions:

| Category | Test Variable | Purpose |
|---|---|---|
| Temperature | Chamber temperature | Evaluate temperature-dependent behavior |
| Aging | Aging test duration | Observe changes over operating time |
| PHY Configuration | PHY-related CSR settings | Investigate PHY operating conditions |

The SWEEP TEST environment was used to systematically collect and compare the resulting behavior.

### 3.3 Key Observation

The analysis revealed a dependency between the voltage level supplied to the PHY and the image streaming behavior.

Depending on the PHY supply voltage level, the same device could exhibit either normal image output or failure behavior.

This observation provided an important direction for the workaround: improving the robustness of the PHY power supply under conditions associated with the failure.

---

## 4. WORKAROUND FIRMWARE Development

### 4.1 Approach

Based on the SWEEP TEST results and PHY failure analysis, a power control mechanism was introduced to improve the robustness of the PHY operating condition.

An internal LDO was controlled through GPIO, allowing firmware-level management of the PHY-related power supply.

The workaround was designed to automatically control the power condition when predefined error-related conditions were detected.

### 4.2 GPIO-Controlled LDO

**Main Functions**

- Utilized an internal LDO for PHY-related power management.
- Implemented GPIO-based LDO control.
- Enabled firmware-level power management.
- Implemented automatic power control based on predefined error conditions.
- Applied the power control mechanism to improve robustness under failure-prone operating conditions.

**Control Flow**

```text
+--------------------------+
|    MIPI RX Monitoring    |
+------------+-------------+
             |
             v
+--------------------------+
|    Error Condition       |
|       Detection          |
+------------+-------------+
             |
             v
+--------------------------+
|    GPIO Control Logic    |
+------------+-------------+
             |
             v
+--------------------------+
|      Internal LDO        |
|    Power Management      |
+------------+-------------+
             |
             v
+--------------------------+
|     MIPI RX Operation    |
+--------------------------+
```

### 4.3 DDR Ring Buffer Logging

To improve debugging capabilities, a logging mechanism based on DDR memory was implemented using a Ring Buffer structure.

The purpose was to preserve diagnostic information during operation and make it possible to investigate when and under what conditions an error occurred.

**Logging Features**

- Stored diagnostic logs in DDR memory.
- Used a Ring Buffer structure for continuous log storage.
- Recorded error-related events and runtime information.
- Enabled retrospective investigation of failure timing and system behavior.

This mechanism provided a way to inspect the sequence of events surrounding an issue, rather than relying only on real-time UART output.

---

## 5. Technical Contributions

| Area | Contributions |
|---|---|
| Test Automation | Python-based automated test application |
| Communication | UART-based test control |
| BSP / Firmware | Test-start flag and MIPI RX status monitoring |
| Data Analysis | CSV result collection and Shmoo visualization |
| Reporting | Automated HTML report generation |
| Root Cause Analysis | CSI-2 RX line-dropping and Bayer pattern corruption analysis |
| ISP Pipeline | Demosaic and Auto White Balance data-flow analysis |
| Failure Analysis | Temperature, aging, and PHY CSR condition analysis |
| Power Management | GPIO-controlled internal LDO |
| Error Handling | Automatic power control under predefined error conditions |
| Debugging | DDR-based Ring Buffer logging |

---

## 6. Skills & Technologies

**Software & Firmware**
- C Programming
- Python
- BSP / Videocore
- UART Communication
- Firmware Debugging

**MIPI / Image Processing**
- MIPI D-PHY CSI-2 RX
- PHY Configuration and CSR Control
- RAW Bayer Data Processing
- Bayer Pattern Alignment
- Demosaic / Auto White Balance Pipeline

**Hardware Control**
- GPIO-based Power Control
- LDO Power Management

**Test & Analysis**
- Automated Parameter Sweep
- CSV Data Processing
- Shmoo Plot Visualization
- HTML Report Generation
- Failure Pattern Analysis
- DDR Ring Buffer Logging

---

## Summary

This project covered the complete problem-solving process, from automated test environment development to root cause investigation, PHY failure analysis, and firmware-level mitigation.

The investigation identified two important findings:

1. **Magenta Image Failure:** The CSI-2 RX line-dropping policy disrupted the original Bayer pattern, resulting in incorrect ISP Demosaic and Auto White Balance processing.
2. **PHY Operating Instability:** The image streaming behavior of defective samples was dependent on the PHY supply voltage level.

Based on these findings, a firmware-level workaround was developed using GPIO-controlled internal LDO power management and DDR Ring Buffer logging.

**Key Focus: Test Automation → Root Cause Analysis → PHY Failure Analysis → Firmware-level Workaround**
