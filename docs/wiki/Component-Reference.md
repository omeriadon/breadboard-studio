# Component Reference

All 140 built-in parts, generated from the app's catalog on `main`. The `typeID` is what the MCP server and board files use. Search parts in the app with ⇧⌘P or A.

| Category | Parts |
| --- | ---: |
| [Power & Sources](#power--sources) | 22 |
| [Passives](#passives) | 14 |
| [Diodes & LEDs](#diodes--leds) | 18 |
| [Switches & Input](#switches--input) | 13 |
| [Transistors & ICs](#transistors--ics) | 50 |
| [Boards & MCUs](#boards--mcus) | 9 |
| [Outputs & Probes](#outputs--probes) | 14 |

## Power & Sources

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 9V Battery | `battery_9v` | + − | `voltage` 9 (1–12 V)<br>`internalResistance` 1.5 (0.01–50 Ω) | Standard 9V alkaline rectangular battery. |
| AA Battery Pack | `battery_pack_aa` | + − | `cellCount` 4 (1–6 cells)<br>`voltage` 6 (1.5–9 V)<br>`internalResistance` 0.4 (0.01–20 Ω) | Configurable 1x–6x AA cell holder (1.5V per cell). |
| AMS1117-3.3 (3.3V LDO) | `regulator_ams1117_33` | IN GND OUT | — | Low-dropout regulator: 3.3 V out from 4.3 V or more in. |
| CR2032 Coin Cell (3V) | `coin_cell_3v` | + − | `voltage` 3 (1.5–3.6 V)<br>`internalResistance` 10 (0.1–100 Ω) | Compact 3V lithium coin cell battery. |
| Clock Generator | `clock_generator` | OUT GND | `frequencyHz` 1 (0.1–1000 Hz)<br>`dutyCycle` 50% (5–95%)<br>`voltage` 5V (3.3V/5V) | 3.3 V or 5 V square wave with adjustable frequency and duty cycle. |
| DC Barrel Jack (5V–12V) | `barrel_jack` | + − | `voltage` 9 (5–12 V)<br>`internalResistance` 0.2 (0.01–10 Ω) | Wall adapter input through a DC barrel socket. |
| DC Current Source | `current_source` | + − | `current` 0.01 (0–5 A)<br>`compliance` 30 (1–1000 V) | Drives a set current out of + up to its compliance voltage. |
| DC Power Supply | `dc_voltage_source` | + − | `voltage` 5 (0–30 V)<br>`internalResistance` 0.01 (0.001–100 Ω) | Adjustable regulated DC voltage source (0–30 V). |
| Function Generator | `function_generator` | OUT GND | `waveform` Sine (Sine/Square/Triangle)<br>`amplitude` 5 (0.1–24 V)<br>`frequency` 2 (0.1–10000 Hz)<br>`dcOffset` 0 (-12–12 V) | Time-varying Sine, Square, or Triangle AC/DC signal generator. |
| Ground (0V) | `ground` | GND | — | Reference 0V electrical ground node. |
| LM2596 Buck Module | `buck_lm2596` | IN EN OUT GND | `outputVoltage` 5 (1.2–37 V)<br>`efficiency` 0.85 (0.5–0.99) | Steps a higher voltage down efficiently, up to 3 A. |
| LM2596-ADJ Buck Regulator IC | `buck_lm2596_regulator` | VIN EN GND FB OUT | `reference` 1.23 (0.3–3 V)<br>`efficiency` 0.85 (0.5–0.99) | Adjustable 3 A step down: FB is held at 1.23 V. |
| LM317 Adjustable Regulator | `regulator_lm317` | IN OUT ADJ | — | Holds OUT 1.25 V above ADJ. Set the output with two resistors. |
| LM7805 (5V Regulator) | `regulator_lm7805` | IN GND OUT | — | Linear regulator: 5.0 V out from 7 V or more in, with dissipation readout. |
| LiPo Battery Pack (3.7V) | `battery_lipo` | + − | `cells` 1S (1S/2S/3S) | Rechargeable lithium polymer pack, 1S to 3S at 3.7 V per cell. |
| MT3608 Boost Module | `boost_mt3608` | IN EN OUT GND | `outputVoltage` 12 (2–28 V)<br>`efficiency` 0.9 (0.5–0.99) | Steps a lower voltage up, up to 28 V. |
| MT3608 Boost Regulator IC | `boost_mt3608_ic` | VIN EN GND FB OUT | `reference` 0.6 (0.3–3 V)<br>`efficiency` 0.85 (0.5–0.99) | Step up converter: FB is held at 0.6 V. |
| Solar Panel Cell | `solar_cell` | + − | `sunlight` 80% (0–100%)<br>`internalResistance` 20 (0.01–500 Ω) | Photovoltaic panel: up to 6 V open circuit, weaker and more resistive in dim light. |
| TL431 Shunt Reference | `reference_tl431` | K A REF | — | Sinks current to hold REF at 2.495 V above the anode. |
| TP4056 LiPo Charger | `lipo_charger_tp4056` | VCC PROG GND BAT STDBY CHRG | — | Constant current then constant voltage charging to 4.2 V, set by the PROG resistor. |
| TPS22919 Load Switch | `load_switch_tps22919` | IN GND ON QOD OUT | — | Connects IN to OUT while ON is high; QOD discharges the output. |
| USB 5V Rail | `usb_5v` | 5V GND | `voltage` 5 (3.3–20 V) | Regulated 5V USB power breakout. |

## Passives

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 16 MHz Crystal | `crystal_16mhz` | 1 2 | — | Quartz crystal in a two-pin metal can. |
| Ceramic Capacitor | `capacitor_ceramic` | 1 2 | `capacitance` 1e-06 (1e-12–0.01 F) | Non-polarized ceramic disc capacitor for filtering & decoupling. |
| Electrolytic Capacitor | `capacitor_electrolytic` | + − | `capacitance` 0.0001 (1e-09–1 F)<br>`maxVoltage` 25 (3.3–100 V) | Polarized capacitor with transient charge/discharge dynamics. |
| Fuse | `fuse` | 1 2 | `maxCurrent` 0.5 (0.01–20 A)<br>`blown` off<br>`meltingI2t` 0 (0–1000 A²s) | Overcurrent protection fuse that opens when current exceeds rating. |
| Inductor | `inductor` | 1 2 | `inductance` 0.01 (1e-06–10 H)<br>`seriesResistance` 1 (0.01–100 Ω) | Magnetic coil storing energy in a magnetic field. |
| Metal Oxide Varistor | `varistor_mov` | 1 2 | `breakdownVoltage` 18 (5–1000 V)<br>`dynamicResistance` 1 (0.01–100 Ω)<br>`bidirectional` on | Conducts hard once either polarity passes its clamping voltage. |
| NTC Thermistor (10 kΩ) | `thermistor_ntc` | 1 2 | `temperature` 25 (-40–125 °C)<br>`nominalResistance` 10000 (100–1000000 Ω)<br>`beta` 3950 (2000–5000 K) | Temperature sensor whose resistance falls as it warms (10 kΩ at 25 °C). |
| PTC Polyfuse | `fuse_ptc` | 1 2 | `holdCurrent` 0.5 (0.05–20 A)<br>`tripCurrent` 1 (0.1–40 A)<br>`resistance` 0.3 (0.01–10 Ω)<br>`thermalTime` 1 (0.001–30 s) | Heats and trips on overcurrent, then recovers as it cools. |
| Photoresistor (LDR) | `photoresistor` | 1 2 | `lightLevel` 50% (0–100%)<br>`darkResistance` 100000 (1000–10000000 Ω)<br>`brightResistance` 500 (10–100000 Ω) | Light-dependent resistor: 100 kΩ in the dark, 500 Ω in bright light. |
| Potentiometer | `potentiometer` | 1 W 3 | `resistance` 10000 (10–1000000 Ω)<br>`wiper` 50% (1–99%) | 3-terminal variable resistor / voltage divider knob. |
| Resettable PTC Fuse | `polyfuse_ptc` | 1 2 | `tripCurrent` 1 (0.05–20 A)<br>`resistance` 0.2 (0.01–10 Ω)<br>`thermalTime` 0.5 (0.001–30 s) | Heats and goes high-resistance on overcurrent, then resets once power is removed. |
| Resistor | `resistor` | 1 2 | `resistance` 330 (0.1–10000000 Ω)<br>`powerRating` 0.25 (0.125–10 W) | Fixed axial resistor with live 4-band color code. |
| Slide Potentiometer | `potentiometer_slide` | 1 W 3 | `wiper` 50% (0–100%)<br>`resistance` 10000 (100–1000000 Ω) | Linear fader: a 10 kΩ track with an adjustable wiper. |
| Step-Down Transformer | `transformer_ac` | P1 P2 S1 S2 | `primaryTurns` 1000 (1–10000 turns)<br>`secondaryTurns` 100 (1–10000 turns)<br>`primaryInductance` 10 (0.001–100 H)<br>`coupling` 0.999 (0–0.999999)<br>`windingResistance` 0.5 (0.01–100 Ω) | Coupled windings set by their turns ratio. Passes AC and blocks DC. |

## Diodes & LEDs

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 10-Segment LED Bar Graph | `led_bar_graph` | 20 pins | `color` Green (Red/Green/Blue/Yellow) | Ten independent LEDs with their own anode and cathode pins. |
| 7-Segment Display | `seven_segment` | A B F G E D C GND | `color` Red (Red/Green/Blue/Yellow) | Common-cathode 7-segment numeric LED display. |
| Bidirectional TVS (P6KE6.8CA) | `tvs_diode_bidirectional` | 1 2 | `breakdownVoltage` 6.8 (3–400 V)<br>`dynamicResistance` 0.5 (0.01–50 Ω)<br>`bidirectional` on | Clamps surges of either polarity. |
| Blue LED | `led_blue` | + − | `color` Blue (Red/Green/Blue/Yellow/White)<br>`forwardVoltage` 3.1 (1.5–4 V)<br>`maxCurrent` 0.03 (0.005–0.2 A) | Blue light-emitting diode (Vf ≈ 3.1V, max 30mA). |
| Bridge Rectifier (DB107) | `bridge_rectifier_db107` | AC AC + − | `forwardVoltage` 0.8 (0.3–1.2 V) | Four-pin full-wave rectifier package. |
| Diode (1N4148) | `diode` | A K | `forwardVoltage` 0.7 (0.2–1.5 V) | Silicon rectifier / switching diode (~0.7V forward drop). |
| Green LED | `led_green` | + − | `color` Green (Red/Green/Blue/Yellow/White)<br>`forwardVoltage` 2.2 (1.5–4 V)<br>`maxCurrent` 0.03 (0.005–0.2 A) | Green light-emitting diode (Vf ≈ 2.2V, max 30mA). |
| IR Photodiode Receiver | `photodiode_ir` | A K | `peakCurrent` 0.0005 (1e-05–0.005 A)<br>`ambient` 0% (0–100%) | Reverse bias it: received infrared drives current from K to A. |
| Infrared LED | `led_ir` | A K | `range` 10 (1–100 holes) | 940 nm emitter. Light reaches any IR photodiode within range. |
| RGB LED (Common Cathode) | `rgb_led` | R K G B | `maxCurrent` 0.03 (0.01–0.1 A) | 4-pin Red/Green/Blue LED with shared cathode pin. |
| Red LED | `led_red` | + − | `color` Red (Red/Green/Blue/Yellow/White)<br>`forwardVoltage` 2 (1.5–4 V)<br>`maxCurrent` 0.03 (0.005–0.2 A) | Red light-emitting diode (Vf ≈ 2.0V, max 30mA). |
| Schottky Diode (1N5819) | `diode_1n5819` | A K | `forwardVoltage` 0.3 (0.15–0.6 V) | Fast rectifier with a low forward drop of about 0.3 V. |
| TVS Diode (P6KE6.8) | `tvs_diode` | A K | `breakdownVoltage` 6.8 (3–400 V)<br>`dynamicResistance` 0.5 (0.01–50 Ω)<br>`bidirectional` off | Clamps voltage spikes above its breakdown voltage. |
| Varactor Diode (BB112) | `varactor_diode` | A K | `capacitance` 5e-10 (1e-12–1e-08 F)<br>`junctionPotential` 0.7 (0.3–2 V)<br>`grading` 0.5 (0.2–2) | Tuning diode: junction capacitance falls as reverse voltage rises. |
| WS2812B NeoPixel Strip (8) | `neopixel_strip_8` | 5V DIN GND DOUT | `pattern` Rainbow (Rainbow/Chase/Red/Green/Blue/White)<br>`brightness` 50% (0–100%) | Eight addressable RGB LEDs powered from 5 V, with data in and data out. |
| White LED | `led_white` | + − | `color` White (Red/Green/Blue/Yellow/White)<br>`forwardVoltage` 3.2 (1.5–4 V)<br>`maxCurrent` 0.03 (0.005–0.2 A) | White light-emitting diode (Vf ≈ 3.2V, max 30mA). |
| Yellow LED | `led_yellow` | + − | `color` Yellow (Red/Green/Blue/Yellow/White)<br>`forwardVoltage` 2.1 (1.5–4 V)<br>`maxCurrent` 0.03 (0.005–0.2 A) | Yellow light-emitting diode (Vf ≈ 2.1V, max 30mA). |
| Zener Diode (5.1V) | `zener_diode` | A K | `forwardVoltage` 0.7 (0.2–1.2 V)<br>`zenerVoltage` 5.1 (1.8–24 V) | Voltage-regulating Zener diode with reverse breakdown. |

## Switches & Input

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 2-Axis Analog Joystick | `joystick_2axis` | VRX VRY SW +5V GND | `xAxis` 50% (0–100%)<br>`yAxis` 50% (0–100%)<br>`pressed` off | Two 10 kΩ dividers driving VRX and VRY, plus a push switch to ground. |
| 4-Way DIP Switch | `dip_switch_4` | 1A 2A 3A 4A 1B 2B 3B 4B | `sw1` on<br>`sw2` off<br>`sw3` off<br>`sw4` off | Bank of 4 independent breadboard-friendly SPST switches. |
| EC11 Rotary Encoder | `rotary_encoder_ec11` | A C B S1 S2 | `position` 0 (-1000–1000)<br>`speed` 0 (-100–100 cycles/s)<br>`pressed` off | Bare encoder: A and B close to C in quadrature, plus a push switch. |
| Electret Microphone | `microphone_electret` | VCC OUT GND | `soundLevel` 50% (0–100%)<br>`frequencyHz` 5 (0.5–20000 Hz) | Microphone module: a tone of adjustable level and frequency around half the supply. |
| Hall Effect Sensor | `sensor_hall` | VCC OUT GND | `magnetPresent` off | Magnetic switch: OUT is pulled up to VCC and goes low while a magnet is present. |
| PIR Motion Sensor | `sensor_pir` | VCC OUT GND | `motionDetected` off | Passive infrared detector: OUT goes to 3.3 V while motion is detected. |
| Pushbutton (Tactile) | `pushbutton` | 1 2 | `closed` off | Momentary normally-open tactile button. Click/hold to close. |
| Relay (SPDT) | `relay_spdt` | A1 A2 COM NO NC | `pullInVoltage` 3 (1–24 V)<br>`coilResistance` 70 (10–2000 Ω) | Electromagnetic relay: the coil moves COM from NC to NO above 3 V. |
| Rotary Encoder | `rotary_encoder` | CLK DT SW + GND | `position` 0 (-1000–1000)<br>`pressed` off | Incremental encoder module: each step advances the CLK/DT quadrature, with a push switch. |
| Slide Switch (SPDT) | `switch_spdt` | COM A B | `position` A (A/B) | Single-pole double-throw selector switch (A or B). |
| Solid-State Relay | `relay_ssr` | IN+ IN− L1 L2 | `inputResistance` 330 (0–10000 Ω)<br>`onCurrent` 0.005 (0.001–0.02 A) | Optically isolated switch for AC or DC loads. |
| Toggle Switch (SPST) | `switch_spst` | 1 2 | `closed` on | Single-pole single-throw latching switch. Click to toggle. |
| Ultrasonic Sensor (HC-SR04) | `sensor_hcsr04` | VCC TRIG ECHO GND | `distanceCm` 50 (2–400 cm) | Range finder: ECHO answers while TRIG is high; the pulse width follows the distance. |

## Transistors & ICs

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 24LC256 I²C EEPROM | `ic_24lc256` | A0 A1 A2 VSS SDA SCL WP VCC | — | 32 KB serial memory at address 0x50 plus A2–A0. SDA and SCL need pull-up resistors. |
| 555 Timer IC | `timer_555` | GND TRIG OUT RST VCC DIS THR CTRL | — | Classic 8-pin DIP 555 timer IC (astable/monostable oscillator). |
| 74HC00 Quad NAND | `ic_74hc00` | 14 pins | — | Four 2-input NAND gates in a 14-pin DIP. |
| 74HC02 Quad NOR | `ic_74hc02` | 14 pins | — | Four 2-input NOR gates in a 14-pin DIP. |
| 74HC04 Hex Inverter | `ic_74hc04` | 14 pins | — | Six inverters in a 14-pin DIP. |
| 74HC08 Quad AND | `ic_74hc08` | 14 pins | — | Four 2-input AND gates in a 14-pin DIP. |
| 74HC138 3-to-8 Decoder | `ic_74hc138` | 16 pins | — | Drives one of eight active-low outputs from a 3-bit address. |
| 74HC14 Hex Schmitt Inverter | `ic_74hc14` | 14 pins | `vtPlus` 55% (40–80%)<br>`vtMinus` 33% (15–40%) | Six inverters with hysteresis, for cleaning slow signals and building oscillators. |
| 74HC161 4-Bit Counter | `ic_74hc161` | 16 pins | — | Synchronous binary counter with asynchronous clear, parallel load and carry out. |
| 74HC165 Shift Register | `ic_74hc165` | 16 pins | — | 8-bit parallel-in, serial-out: SH/LD low loads A–H, then each clock shifts towards QH. |
| 74HC32 Quad OR | `ic_74hc32` | 14 pins | — | Four 2-input OR gates in a 14-pin DIP. |
| 74HC4051 8-Channel Analog Mux | `ic_74hc4051` | 16 pins | — | Connects Z to the one of Y0–Y7 picked by S0–S2 while EN is low. |
| 74HC595 Shift Register | `ic_74hc595` | 16 pins | — | 8-bit serial-in, parallel-out shift register with an output latch. |
| 74HC73 Dual JK Flip-Flop | `ic_74hc73` | 14 pins | — | Two JK flip-flops that act on the falling clock edge, with active-low clear. |
| 74HC74 Dual D Flip-Flop | `ic_74hc74` | 14 pins | — | Two rising-edge D flip-flops with active-low SET and RST. |
| 74HC86 Quad XOR | `ic_74hc86` | 14 pins | — | Four 2-input XOR gates in a 14-pin DIP. |
| 8-Bit R-2R DAC | `ic_dac8` | 12 pins | — | OUT is VREF × code / 256, with D0 the least significant bit. |
| A4988 Stepper Driver | `stepper_driver_a4988` | 13 pins | — | Each rising STEP edge advances the coils in the DIR direction. |
| ACS712 Current Sensor | `sensor_acs712` | IP+ IP− VCC OUT GND | — | Isolated Hall sensor: OUT is 2.5 V plus 185 mV per amp from IP+ to IP−. |
| ADS1115 16-Bit I²C ADC | `adc_ads1115` | ADDR ALRT GND A0 A1 A2 A3 VDD SDA SCL | `channel` A0 (A0/A1/A2/A3/A0-A1/A2-A3)<br>`fullScale` 4.096 (0.256–6.144 V)<br>`threshold` 3 (-6.144–6.144 V) | Reads one input or a difference. ALERT pulls low above the threshold. The I²C bus is not simulated. |
| CD4017 Decade Counter | `ic_cd4017` | 16 pins | — | 1-of-10 counter and divider with carry out, ideal for LED chasers. |
| CD4051 8-Channel Analog Mux | `ic_cd4051` | 16 pins | — | Connects Z to the one of Y0–Y7 picked by S0–S2 while EN is low. |
| CD4051 Analog Mux / Demux | `analog_mux_cd4051` | 16 pins | — | Connects Z to the one of Y0–Y7 picked by the address pins while EN is low. |
| CD4511 BCD to 7-Segment | `ic_cd4511` | 16 pins | — | BCD latch, decoder and driver for a common-cathode 7-segment display. |
| DRV8833 Dual H-Bridge | `hbridge_drv8833` | 11 pins | — | Two bridges: each IN pair sets direction, brake or coast. |
| DS3231 Real-Time Clock | `ic_ds3231` | 32K SQW SCL SDA VCC GND | `date` (text)<br>`time` (text)<br>`squareWave` Off (Off/1 Hz)<br>`temperatureC` 25 (-40–85 °C) | Temperature-compensated clock module at I²C address 0x68. |
| Darlington NPN (TIP120) | `darlington_npn` | C B E | `beta` 1000 (100–20000) | Two transistors in one: very high gain, about 1.4 V from base to emitter. |
| INA128 Instrumentation Amp | `ic_ina128` | RG IN− IN+ V− REF OUT V+ RG | — | Gain is 1 + 50 kΩ / RG, set by a resistor between the two RG pins. |
| L293D Dual H-Bridge | `ic_l293d` | 16 pins | — | Motor driver in a 16-pin DIP: two bidirectional channels. |
| LM13700 Dual Transconductance Amp | `ota_lm13700` | 16 pins | — | Output current is the input difference times a gain set by the bias current. |
| LM339 Quad Comparator | `ic_lm339` | 14 pins | — | Four voltage comparators with open-collector outputs that need pull-up resistors. |
| LM358 Dual Op-Amp | `ic_lm358` | 1OUT 1IN− 1IN+ GND 2IN+ 2IN− 2OUT VCC | — | Two single-supply operational amplifiers in an 8-pin DIP. |
| LM386 Audio Amplifier | `ic_lm386` | GAIN IN− IN+ GND OUT VS BYP GAIN | `gain` 20 (20–200 ×) | Low-voltage audio power amplifier with a gain from 20× to 200×. |
| Logic Level Shifter (4-Ch) | `level_shifter_4ch` | 12 pins | — | Bidirectional 3.3 V ↔ 5 V translation on four channels. |
| MAX485 RS-485 Transceiver | `rs485_max485` | RO RE DE DI GND A B VCC | — | Half duplex differential driver and receiver. |
| MCP2551 CAN Transceiver | `can_transceiver_mcp2551` | TXD VSS VDD RXD VREF CANL CANH RS | — | TXD low drives the bus dominant; RXD follows the bus. |
| MCP4725 12-Bit I²C DAC | `dac_mcp4725` | VOUT VSS VDD SDA SCL A0 | `code` 2048 (0–4095) | OUT is VCC × code / 4096. The I²C bus itself is not simulated. |
| N-Channel JFET (2N5457) | `jfet_n` | D G S | — | Vp\| [pinchOff] default 3 (0.3–10 V); Idss [idss] default 0.003 (0.0001–0.1 A); Lambda [lambda] default 0.01 (0–0.2 1/V)\|Depletion-mode JFET: on at zero gate voltage, pinched off by reverse gate bias. |
| N-Channel MOSFET | `n_mosfet` | D G S | `vThreshold` 2 (0.5–5 V)<br>`rdsOn` 0.2 (0.01–10 Ω)<br>`kp` 0 (0–100 A/V²)<br>`lambda` 0.01 (0–0.2 1/V) | Enhancement-mode N-MOSFET switching transistor. |
| NE5532 Dual Audio Op-Amp | `opamp_ne5532` | 1OUT 1IN− 1IN+ V− 2IN+ 2IN− 2OUT V+ | — | Low noise bipolar audio op-amp pair. |
| NPN Transistor (2N2222) | `npn_bjt` | C B E | `beta` 100 (10–500)<br>`betaReverse` 2 (0.1–20) | General-purpose NPN bipolar junction transistor (β ≈ 100). |
| Op-Amp (LM741) | `op_amp` | + − OUT V+ V− | `openLoopGain` 10000 (100–1000000) | Operational amplifier with differential inputs and rail-clamped output. |
| P-Channel JFET (2N5460) | `jfet_p` | S G D | — | Vp\| [pinchOff] default 3 (0.3–10 V); Idss [idss] default 0.003 (0.0001–0.1 A); Lambda [lambda] default 0.01 (0–0.2 1/V)\|Depletion-mode JFET: on at zero gate voltage, pinched off by reverse gate bias. |
| P-Channel MOSFET | `p_mosfet` | S G D | — | Vth\| [vThreshold] default 2 (0.5–5 V); Rds(on) [rdsOn] default 0.2 (0.01–10 Ω); Kp (0 = from Rds) [kp] default 0 (0–100 A/V²); Lambda [lambda] default 0.01 (0–0.2 1/V)\|Enhancement-mode P-MOSFET. Pull the gate below the source to switch it on. |
| PC817 Optocoupler | `optocoupler_pc817` | A K E C | `ctr` 1 (0.5–6 ×) | An LED drives an electrically isolated phototransistor. |
| PNP Transistor (2N3906) | `pnp_bjt` | E B C | `beta` 100 (10–500)<br>`betaReverse` 2 (0.1–20) | General-purpose PNP bipolar junction transistor (β ≈ 100). |
| SCR Thyristor (C106) | `scr_thyristor` | A G K | `gateTrigger` 0.0002 (1e-05–0.1 A)<br>`holdingCurrent` 0.005 (0.0005–0.1 A) | A gate pulse latches conduction from anode to cathode until the current drops away. |
| TL072 Dual JFET Op-Amp | `opamp_tl072` | 1OUT 1IN− 1IN+ V− 2IN+ 2IN− 2OUT V+ | — | Low noise JFET input pair; needs a few volts of headroom. |
| TMP36 Temperature Sensor | `sensor_tmp36` | VCC VOUT GND | `temperatureC` 25 (-40–125 °C) | Analog temperature sensor: VOUT = 0.5 V + 10 mV per °C. |
| TRIAC (BT136) | `triac_bt136` | MT2 G MT1 | `gateTrigger` 0.01 (0.001–0.1 A)<br>`holdingCurrent` 0.01 (0.001–0.1 A) | Bidirectional switch: a gate pulse latches it on until the current drops away. |

## Boards & MCUs

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| Arduino Uno R3 | `arduino_uno_r3` | 26 pins | `powered` on<br>`scriptPreset` None (None/Blink/Knight Rider Chase/Traffic Light/Binary Counter/Button Controlled LED)<br>`script` (script)<br>`mode_<pin>` for 20 GPIO pins: LOW, HIGH, BLINK or INPUT | ATmega328P board with 5V, 3.3V, GND, digital D0–D13 and analog A0–A5 (HIGH/LOW/BLINK/INPUT). |
| BME280 Environment Sensor | `env_sensor_bme280` | VCC GND SCL SDA CSB SDO | `temperatureC` 25 (-40–85 °C)<br>`humidity` 50 (0–100 %)<br>`pressure` 1013.25 (300–1100 hPa) | Temperature, humidity and pressure over I²C (bus not simulated). |
| ESP32 DevKit | `esp32_devkit` | 30 pins | `powered` on<br>`scriptPreset` None (None/Blink/Knight Rider Chase/Traffic Light/Binary Counter/Button Controlled LED)<br>`script` (script)<br>`mode_<pin>` for 21 GPIO pins: LOW, HIGH, BLINK or INPUT | ESP32 board with 3.3V, 5V, GND and interactive GPIO (HIGH/LOW/BLINK/INPUT). |
| Hall Effect Switch (A3144) | `hall_effect_sensor` | VCC GND OUT | `magnetPresent` off | Open drain output that pulls low near a magnet. |
| INA219 Current Monitor | `current_sensor_ina219` | VCC GND SCL SDA VIN+ VIN− | `shunt` 0.1 (0.001–10 Ω) | High side 0.1 Ω shunt with current and power readings. |
| MPU6050 6-Axis IMU | `imu_mpu6050` | VCC GND SCL SDA INT AD0 | `accelX` 0 (-16–16 g)<br>`accelY` 0 (-16–16 g)<br>`accelZ` 1 (-16–16 g)<br>`motionThreshold` 0.5 (0.05–8 g) | INT goes high when the acceleration leaves 1 g by the threshold. |
| Raspberry Pi 4 (40-Pin GPIO) | `raspberry_pi_4` | 40 pins | `powered` on<br>`scriptPreset` None (None/Blink/Knight Rider Chase/Traffic Light/Binary Counter/Button Controlled LED)<br>`script` (script)<br>`mode_<pin>` for 17 GPIO pins: LOW, HIGH, BLINK or INPUT | Raspberry Pi with full 40-pin header: 3.3V, 5V, GND, and interactive GPIO (HIGH/LOW/BLINK/INPUT). |
| Raspberry Pi Pico | `raspberry_pi_pico` | 20 pins | `powered` on<br>`scriptPreset` None (None/Blink/Knight Rider Chase/Traffic Light/Binary Counter/Button Controlled LED)<br>`script` (script)<br>`mode_<pin>` for 13 GPIO pins: LOW, HIGH, BLINK or INPUT | Breadboard-friendly RP2040 microcontroller with 3.3V, 5V VBUS, GND, and interactive GPIO pins. |
| TMP36 Temperature Sensor | `temp_sensor_tmp36` | VS VOUT GND | `temperatureC` 25 (-40–125 °C) | 10 mV per °C, 0.75 V at 25 °C. |

## Outputs & Probes

| Part | typeID | Pins | Properties (default, range) | Description |
| --- | --- | --- | --- | --- |
| 16×2 Character LCD (HD44780) | `lcd_1602` | VSS VDD VO RS RW E D4 D5 D6 D7 | `line1` (text)<br>`line2` (text)<br>`backlight` Green (Green/Blue) | Backlit 2×16 dot-matrix display showing your own two lines of text when powered. |
| 28BYJ-48 Stepper Motor | `stepper_28byj48` | COM IN1 IN2 IN3 IN4 | — | Unipolar stepper: four 50 Ω coil phases sharing COM. |
| 4-Digit 7-Segment Display | `seven_segment_4digit` | 14 pins | `source` Auto (Auto/Voltage/Value/Segments)<br>`value` 0 (-999–9999) | Shows the voltage on IN, a fixed value, or multiplexed common-cathode segments. |
| Ammeter | `ammeter` | + − | — | Low-impedance (0.001 Ω) inline current meter. |
| DC Motor | `dc_motor` | + − | `resistance` 12 (1–200 Ω)<br>`ratedVoltage` 6 (1.5–24 V) | Brushed DC motor that spins proportionally to applied voltage. |
| Logic Probe | `logic_probe` | IN | — | One-pin probe showing HIGH, LOW, FLOAT or PULSE while simulating. |
| NEMA17 Bipolar Stepper | `stepper_motor_nema17` | A+ A− B+ B− | `coilResistance` 2.3 (0.1–100 Ω)<br>`coilInductance` 0.0032 (0.0001–0.1 H) | 200 step motor: the rotor follows the field of its two coils. |
| OLED 128×64 (I2C) | `oled_128x64` | VCC GND SCL SDA | `line1` (text)<br>`line2` (text)<br>`line3` (text)<br>`line4` (text) | I2C display module showing four lines of custom text when powered. |
| Oscilloscope Probe | `oscilloscope_probe` | IN | `channelColor` Blue (Blue/Green/Yellow/Red/Cyan) | Plots live node voltage over time in the bottom Oscilloscope drawer. |
| Piezo Buzzer | `buzzer` | + − | `resistance` 150 (16–2000 Ω) | Active piezo sounder that activates above 2.0V. |
| Servo Motor | `servo_motor` | SIG VCC GND | `maxAngle` 180 (90–270 °) | Hobby servo with VCC, GND and signal leads and a shaft angle readout. |
| Solenoid | `solenoid` | + − | `seriesResistance` 24 (0.5–1000 Ω)<br>`inductance` 0.05 (0.001–5 H)<br>`pullInCurrent` 0.25 (0.01–10 A) | Inductive actuator: switching it off kicks back a high voltage. |
| Speaker (8 Ω) | `speaker_8ohm` | + − | `resistance` 8 (0.01–64 Ω)<br>`powerRating` 1 (0.1–20 W) | 8 Ω loudspeaker that shows sound waves when the signal changes. |
| Voltmeter | `voltmeter` | + − | — | High-impedance (10 MΩ) live voltage readout between + and − probes. |
