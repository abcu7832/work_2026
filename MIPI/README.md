# MIPI D-PHY CSI-2 RX SWEEP TEST & WORKAROUND FIRMWARE

## Overview

This project focuses on investigating and mitigating intermittent image streaming failures in the MIPI D-PHY CSI-2 RX subsystem.

An unexpected issue caused the streaming image to turn magenta under certain operating conditions. The objective was to identify the conditions associated with the failure, analyze the behavior of affected devices, and implement a firmware-level workaround based on the test results.

The work was organized into three stages:

1. **SWEEP TEST Environment Development** – Building an automated test environment for systematic parameter testing and result visualization.
2. **Failure Analysis** – Investigating failure patterns across different temperature, aging, and PHY configuration conditions.
3. **WORKAROUND FIRMWARE Development** – Implementing firmware-controlled power management and diagnostic logging based on the analysis results.

---

## Project Workflow

```text
       MIPI CSI-2 RX Image Failure
             (Magenta Image)
                    |
                    v
       SWEEP TEST Environment
                    |
          Automated Parameter
             Configuration
                    |
                    v
          Test Result Collection
                    |
          CSV / Shmoo / HTML
                    |
                    v
             Failure Analysis
                    |
        Temperature / Aging Time
             / PHY CSR
                    |
                    v
          PHY Voltage Dependency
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

Since the failure conditions were not clearly identified, a systematic test environment was required to evaluate the MIPI D-PHY CSI-2 RX behavior under various configurations.

The goal was to make the test process accessible even to users unfamiliar with the internal test procedure, while enabling consistent result collection and analysis.

### 1.2 Test Environment Architecture

An automated test environment was developed using Python and UART communication.

The Python application was designed with AI-assisted development using Claude, providing a user-friendly interface for controlling test execution and collecting results.

**Test Control Flow**

```text
+--------------------------+
|      Python Test App     |
|                          |
|  - Test Configuration    |
|  - UART Communication    |
|  - Result Collection     |
|  - CSV Export            |
|  - Shmoo Visualization   |
+------------+-------------+
             |
             | UART
             v
+--------------------------+
|     BSP / Videocore      |
|                          |
|  - Test Start Flag       |
|  - Parameter Control     |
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

The firmware reported the error information during test execution, allowing the Python application to collect and organize the results.

### 1.4 Result Collection and Visualization

Test results were automatically collected and saved in CSV format.

The collected data was used to generate Shmoo plots, making it easier to identify operating conditions associated with normal and abnormal image streaming behavior.

**Key Features**

- CSV-based test result management
- Shmoo plot generation based on configurable test axes
- Visualization of error occurrence patterns across parameter combinations
- HTML report generation for consolidated test results and analysis

The generated HTML reports provided a convenient way to review and compare a large number of test results.

---

## 2. Failure Analysis

### 2.1 Analysis Objective

The next task was to analyze defective samples identified among devices delivered to the customer.

The objective was to determine how the failure behavior changed under different environmental and PHY configuration conditions.

### 2.2 Test Variables

The affected samples were evaluated by varying the following conditions:

| Category | Test Variable | Purpose |
|---|---|---|
| Temperature | Chamber temperature | Evaluate temperature-dependent behavior |
| Aging | Aging test duration | Observe changes over operating time |
| PHY Configuration | PHY-related CSR settings | Investigate PHY operating conditions |

The SWEEP TEST environment was used to systematically collect and compare the resulting behavior.

### 2.3 Key Observation

The analysis revealed a dependency between the voltage level supplied to the PHY and the image streaming behavior.

Depending on the PHY supply voltage level, the same device could exhibit either normal image output or failure behavior.

This observation provided an important direction for the workaround: improving the robustness of the PHY power supply under conditions associated with the failure.

---

## 3. WORKAROUND FIRMWARE Development

### 3.1 Approach

Based on the SWEEP TEST results and failure analysis, a power control mechanism was introduced to improve the robustness of the PHY operating condition.

An internal LDO was controlled through GPIO, allowing firmware to manage the PHY-related power supply.

The workaround was designed to automatically control the power condition when predefined error-related conditions were detected.

### 3.2 GPIO-Controlled LDO

**Main Functions**

- Used an internal LDO for PHY-related power management.
- Utilized GPIO control to enable firmware-level LDO control.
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
|    Error Condition      |
|       Detection         |
+------------+-------------+
             |
             v
+--------------------------+
|   GPIO Control Logic     |
+------------+-------------+
             |
             v
+--------------------------+
|      Internal LDO        |
|    Power Management      |
+--------------------------+
             |
             v
+--------------------------+
|    MIPI RX Operation     |
+--------------------------+
```

### 3.3 DDR Ring Buffer Logging

To improve debugging capabilities, a logging mechanism based on DDR memory was implemented using a Ring Buffer structure.

The purpose was to preserve diagnostic information during operation and make it possible to investigate when and under what conditions an error occurred.

**Logging Features**

- Stored diagnostic logs in DDR memory.
- Used a Ring Buffer structure for continuous log storage.
- Recorded error-related events and runtime information.
- Enabled retrospective investigation of failure timing and system behavior.

This mechanism provided a way to inspect the sequence of events surrounding an issue, rather than relying only on real-time UART output.

---

## 4. Technical Contributions

| Area | Contributions |
|---|---|
| Test Automation | Python-based automated test application |
| Communication | UART-based test control |
| BSP / Firmware | Test-start flag and MIPI RX status monitoring |
| Data Analysis | CSV result collection and Shmoo visualization |
| Reporting | Automated HTML report generation |
| Failure Analysis | Temperature, aging, and PHY CSR condition analysis |
| Power Management | GPIO-controlled internal LDO |
| Error Handling | Automatic power control under predefined error conditions |
| Debugging | DDR-based Ring Buffer logging |

---

## 5. Skills & Technologies

**Software & Firmware**
- C Programming
- Python
- BSP / Videocore
- UART Communication
- Firmware Debugging

**MIPI / Hardware**
- MIPI D-PHY CSI-2 RX
- PHY Configuration and CSR Control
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

This project covered the full problem-solving process, from automated test environment development to failure analysis and firmware-level mitigation.

By correlating image streaming failures with PHY supply voltage conditions, the investigation provided the basis for a GPIO-controlled LDO power management mechanism.

The resulting workaround firmware incorporated automatic power control and DDR Ring Buffer logging to improve operational robustness and debugging capabilities.

**Key Focus: Test Automation → Failure Analysis → Firmware-level Workaround**
