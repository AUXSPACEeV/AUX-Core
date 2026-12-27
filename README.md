# `AUX-Core`

> Core/Sensor PCB of the Auxspace Avionics stack, built around an ESP32-S3-WROOM-1.

![pcb_cover,png](/2_Designunterlagen/front_cover.drawio.png)

AUX-Core is our first stackable flight computer.
It operates on a powerful ESP32S3 MCU with sensors for attitude tracking,
9V USB Power Delivery or an external Power source and can interface
with other Auxspace Avionics stack components, such as
[AUX-Pwr](https://github.com/AUXSPACEeV/AUX-Pwr) or
[AUX-Tel](https://github.com/AUXSPACEeV/AUX-Tel).

## Features

* **Barometer** TE MS5607-02BA for altitude computation
* **IMU** STM LSM6DSO32x for acceleration and rotation data
* **High-G accelerometer** STM LSM6DSV320XTR (±320 g) when things get tough
* **Magnetometer** STM LIS3MDL for attitude reference
* **Buzzer** for easier commissioning and recovery
* **CAN bus** (TCAN334) for communication with the other stack PCBs
* **µSD card** for logging
* **USB-C with 9 V Power Delivery** (CH224A sink) for programming, debugging and supply
* **Stack connector** Samtec FW-10-03-L-D-215-170-A / FLE-110-01-G-DV for the avionics stack (11 mm spacing, Würth standoff 971110154)
* **Status LEDs** for power, SD activity and board state

## Stack connector

The board carries a mating Samtec pin/socket pair (2x10, 1.27 mm), so Core boards and
expansion PCBs stack directly on top of each other. The connector routes the switched and
unswitched VBus rails, CAN, I²C, UART and the ARM signal through the stack.

## Power supply

The board is supplied over USB-C. The CH224A PD sink negotiates 9 V from the charger; the
on-board TPS7B8601 regulator derives the 3V3 rail from it. VBus is distributed to the stack
both directly and through the switched rails.

## Programming

The ESP32-S3 is programmed via USB-C or the UART connection.
To enter download mode, press and hold BOOTSEL at startup.

## Repository layout

| Folder                                                     | Content                                          |
| ---------------------------------------------------------- | ------------------------------------------------ |
| [`1_Blockschaltbild`](./1_Blockschaltbild)                 | Block diagrams                                    |
| [`2_Designunterlagen`](./2_Designunterlagen)               | Pin maps, calculations and design documents       |
| [`3_Elektronik`](./3_Elektronik)                           | KiCad project, symbols, footprints and 3D models  |
| [`4_Simulationen`](./4_Simulationen)                       | LTspice simulations                               |
| [`5_Tests`](./5_Tests)                                     | Test results and oscillograms                     |
| [`6_Export-Fertigungsdaten`](./6_Export-Fertigungsdaten)   | Manufacturing data, BOMs, schematics and STEP files |

## Manufacturing data export

[`export.sh`](./export.sh) runs ERC/DRC and writes Gerbers, drill files, the fab zip,
schematic and layer PDFs, BOM, pick & place, a STEP model and 3D renders for one board
revision to `6_Export-Fertigungsdaten/<revision>/`:

```bash
./export.sh rev-01           # needs kicad-cli, ImageMagick 7, zip, rsync, python3
./export-docker.sh rev-01    # same, but only needs docker or podman
./export.sh --help           # options (--fast renders, --force, --ignore-errors)
```

The scripts are the generic ones from the
[Avionic-Stack-Template](https://github.com/AUXSPACEeV/Avionic-Stack-Template); this board's
settings (KiCad 10.0.9 for the container, BOM columns, STEP file name) are in
[`export.conf`](./export.conf).

The container only sees this repository, so every 3D model must be in
[`3_Elektronik/KiCad/3D-Models`](./3_Elektronik/KiCad/3D-Models), embedded in the board, or from
KiCad's own library (`${KICAD10_3DMODEL_DIR}`).

## License

Hardware is released under the CERN Open Hardware Licence Version 2 - Permissive,
see [`LICENSE`](./LICENSE).

**Files from manufacturers are not covered by this license.** This applies to 3D models,
symbols and footprints that were taken from manufacturers or their libraries, including the 3D
models in [`3_Elektronik/KiCad/3D-Models`](./3_Elektronik/KiCad/3D-Models) and the copies of them in the exported STEP files. They stay under the
terms of their owners:

* Würth Elektronik: license terms of their
  [KiCad library](https://github.com/WurthElektronik/KiCad-Library)
* Samtec `SFM-110-02-L-D-A` and `TFM-110-02-S-D-A`: CC BY-ND 4.0
* All others: terms of the respective manufacturer

These 3D models are our own and are covered by the license above: `FLE-110-01-G-DV`,
`FW-10-03-L-D-215-170-A` and `WE_971110154_standoff_11mm`.
