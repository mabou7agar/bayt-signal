# Bayt Signal

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

The HDMI kiosk is used both up close and across the room. Its primary job is to show sensor states and recent activity at a glance, with alarm and device controls available on the same interface.

## Product Purpose

Bayt Signal brings GPIO sensors, relay controls, alarm actions, AUX audio, and DVR alert configuration to the Raspberry Pi 2 HDMI display.

## Operating Context

The Pi boots Raspberry Pi OS Lite into a local Cog and WPE WebKit kiosk. The interface uses the existing FastAPI endpoints and WebSocket updates. The same web interface can be opened in a browser at smaller viewport sizes.

## Capabilities and Constraints

- Sensor states, arming controls, DVR channel alerts, and recent activity are live data.
- Four relays, alarm snooze and dismissal, and AUX audio are existing controls.
- The setup wizard records completion when the operator selects Finish Setup.
- The kiosk runs on a Raspberry Pi 2 and uses the project's existing local HTML, CSS, and JavaScript bundle.

## Brand Commitments

The mobile app and HDMI dashboard use Bayt Signal, localized as إشارة البيت. Both use the cyan house-and-signal mark on a dark interface with established green, amber, and red status colors. Arabic is the default.
