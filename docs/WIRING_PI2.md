# Raspberry Pi 2 — 4-Relay Module & Future Sensors Wiring Guide

> [!CAUTION]
> Always disconnect power from both the Raspberry Pi 2 and any AC/DC load before wiring. If controlling mains AC voltage (110V/220V) through the relay terminals (`COM` / `NO` / `NC`), enclose the relay module in an insulated box and keep low-voltage GPIO wires physically separated from mains wiring.

## 1. 4-Channel Relay Module Pinout (40-Pin Header)

Most 4-channel optocoupler relay boards for Raspberry Pi are **Active-LOW** (`LOW = Relay ON`, `HIGH = Relay OFF`). The server initializes all 4 pins as Active-LOW OFF on boot so relays **never click ON during reboot**.

| Channel | Function (Default) | BCM GPIO | Physical Pin | Relay Board Pin |
| :--- | :--- | :--- | :--- | :--- |
| **Relay 1** | Living Room Light | `GPIO 17` | **Pin 11** | `IN1` |
| **Relay 2** | Entrance Light | `GPIO 27` | **Pin 13** | `IN2` |
| **Relay 3** | Auxiliary Relay | `GPIO 22` | **Pin 15** | `IN3` |
| **Relay 4** | **Alarm Siren / Buzzer** | `GPIO 23` | **Pin 16** | `IN4` |
| Power | 5V Supply | — | **Pin 2 or 4** | `VCC` |
| Ground | Common Ground | — | **Pin 6** | `GND` |

> [!TIP]
> **5V 4-Channel Relay Module Wiring (Recommended for Pi 2 3.3V GPIOs):**
> Most 5V 4-channel optocoupler relay boards have a small 2-pin **`JD-VCC` / `VCC`** jumper:
> 1. **Remove the `JD-VCC / VCC` jumper.**
> 2. Connect **`JD-VCC`** → **5V** (Pi **Pin 2 or 4**, or a separate 5V 1A supply) to power the 5V relay coils (~300 mA all 4 ON).
> 3. Connect **`VCC`** (next to `IN1–IN4`) → **3.3V** (Pi **Pin 1**) so the control optocouplers run safely at 3.3V logic and never back-feed 5V into the Pi's GPIO pins.
> 4. Connect **`GND`** → **Pi GND (Pin 6)**.
> 5. Connect **`IN1–IN4`** → **Pins 11, 13, 15, 16** (`BCM 17, 27, 22, 23`).
>
> If your 5V board is **Active-HIGH** instead of Active-LOW, simply set `RELAY_ACTIVE_LOW=false` in `pi-server/.env`.

---

## 2. Alarm Siren / Buzzer Connection (Relay 4)

Wire your 12V/24V/5V siren or buzzer through Relay 4's **Normally Open (`NO`)** contact:
- Siren Power Supply `+` → Relay 4 `COM`
- Relay 4 `NO` → Siren `+`
- Siren `-` → Siren Power Supply `-`

Using `NO` guarantees the siren stays **OFF** if the Raspberry Pi loses power.

---

## 2b. 3.5mm AUX Audio Output Alarm (Built-In Pi 2 Headphone Jack)

You can also connect a powered speaker or amplifier directly to the Raspberry Pi 2's **3.5mm AUX audio jack**.
- When an alarm triggers, the backend automatically loops an urgent siren WAV file (`data/alarm_siren.wav`, auto-generated on first boot, or your own `.wav`/`.mp3` via `AUX_ALARM_SOUND_PATH` in `.env`) through the 3.5mm AUX output **alongside Relay 4**.
- When you **Snooze** or **Close / Dismiss** the alarm from the Flutter app (or notification shade), AUX playback stops immediately.
- On Raspberry Pi OS, make sure analog output is selected if HDMI is also plugged in:
  ```bash
  sudo raspi-config nonint do_audio 1   # Force 3.5mm headphone/AUX jack
  aplay -l                              # Verify audio device (usually card 0, device 0 -> plughw:0,0)
  ```
- You can enable/disable the AUX alarm, adjust volume, and tap **Test AUX** directly from the Flutter dashboard.

---

## 3. Ready-to-Wire Digital Sensor Inputs (Future Expansion)

All 4 sensor inputs are already implemented in `pi-server/app/hardware/sensors.py` and controllable (Arm/Disarm) from the Flutter app's **Sensors** tab.

| Sensor ID | Default Role | BCM GPIO | Physical Pin | Pull Resistor | Active Logic | Typical Wiring |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `sensor_door_main` | Front Door Reed Switch | `GPIO 5` | **Pin 29** | Internal Pull-Up | `HIGH` = Alert | Connect NC magnetic reed switch between **Pin 29** and **GND (Pin 30)** |
| `sensor_pir_hall` | Hallway Motion (HC-SR501) | `GPIO 6` | **Pin 31** | Pull-Down | `HIGH` = Alert | `VCC`→5V, `GND`→GND, `OUT`→**Pin 31** (3.3V logic safe on HC-SR501) |
| `sensor_gas_kitchen` | Gas / Smoke (`DO` pin) | `GPIO 13` | **Pin 33** | Internal Pull-Up | `LOW` = Alert | Use a 3.3V-safe module or voltage divider on `DO` to **Pin 33** |
| `sensor_aux` | Water Leak / Aux Button | `GPIO 19` | **Pin 35** | Internal Pull-Up | `LOW` = Alert | Dry contact between **Pin 35** and **GND (Pin 34)** |

> [!WARNING]
> **Raspberry Pi GPIO pins are strictly 3.3V tolerant!** Never feed a 5V sensor output directly into a Pi GPIO pin—use a simple resistive voltage divider (e.g., 10kΩ + 20kΩ) for 5V digital outputs.

I2C (`GPIO 2 / SDA`, `GPIO 3 / SCL`) and 1-Wire (`GPIO 4`) remain completely free if you later add analog/environmental sensors (ADS1115, BME280, DHT22).
