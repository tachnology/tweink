# How Windows Drives Dasung Paperlike Touch vs. macOS

## 1. Windows Architecture Summary

Dasung does **not** ship a proprietary touch driver for the Paperlike 103 (`PL103FT`) or Paperlike 13K.

- Dasung's official `Paperlike Client` software (Windows and Mac) only handles **display settings** (refresh mode M1–M5, contrast 1–9, frontlight, ghost cleanup) over a QinHeng CH340 USB-serial port (`1a86:7523`, 24-byte ASCII packets framed `5FF5...A0FA`).
- Capacitive touch on Windows (and Android reverse-touch) runs **plug-and-play over the full-featured USB-C cable** (the monitor's upper USB-C port) using the standard **USB HID Multi-Touch Digitizer** class (`hidclass.sys` + `hid-multitouch`), commonly powered by QinHeng WCH `USB2IIC_CTP_CONTROL` (`1a86:e5e3` / `1a86:e2e3`) or compatible Windows-spec touch controllers.

## 2. The Five Gaps Between Windows and macOS

| Step | What Windows (`hidclass.sys`) Does | What macOS Does By Default | How `DasungTouch` Bridges It |
| --- | --- | --- | --- |
| 1. Windows Touch Handshake | Reads Feature `0x0D/0x55` (Contact Count Max), reads Feature `0xFF00/0xC5` or `0x0D/0xC5` (256-byte THQA Windows Certification blob, retrying if controller times out right after attach), and writes Feature `0x0D/0x52 = 2` (Multi-Touch Input Mode), `0x0D/0x57 = 1` (Surface Switch), `0x0D/0x58 = 1` (Button Switch). | Never performs any of these reads/writes. Controllers designed for Windows stay silent in single-touch mouse emulation. | `WindowsHIDHandshake` parses the HID descriptor (`HIDDescriptorParser`), locates `0x0D/0x55`, `0xFF00/0xC5`, `0x0D/0xC5`, `0x52`, `0x57`, `0x58`, retries timeouts, and executes the sequence asynchronously on connect. |
| 2. Display Association | Maps digitizer coordinates directly onto the external monitor's framebuffer (`1872×1404`). | Ignores external digitizer coordinates or routes absolute mouse reports onto whichever screen holds the cursor. | `CoordinateMapper` scores displays (matching Paperlike 103's name and `1872×1404` / 4:3 geometry), maps across negative Quartz origins and `0°/90°/180°/270°` rotations, and supports tap-to-pair + 4-corner affine calibration. |
| 3. Mouse-Emulation Suppression | Binds multi-touch collection exclusively and suppresses legacy mouse emulation. | Lets legacy absolute mouse collections move the main cursor onto the wrong screen. | `HIDTouchBackend` seizes paired touchscreens (`kIOHIDOptionsTypeSeizeDevice`) and falls back to a `CGEventTap` scoped to active touches while skipping synthetic events tagged with `userData = 0x44535443`. |
| 4. macOS 26/27 Quirks | Standard HID driver handles packed axes and driver matching. | TCC Input Monitoring causes `IOHIDQueueCreate` to return `NULL` if `IOHIDDeviceOpen` isn't checked; `Report Count 2` on 16-bit X/Y coalesces into `0xXXXX_XXXX`; some WCH firmware stops firing value callbacks. | Explicitly checks `IOHIDCheckAccess` and `IOHIDDeviceOpen` return codes; decodes raw input reports bit-by-bit, unpacks duplicated 16-bit values, and falls back to 125 Hz element polling when `DebugState.InputReportCount` advances. |
| 5. Driverless Fallback | Falls back or relies on custom descriptors. | Stalls `GET_DESCRIPTOR(HID Report)` and drops the device entirely. | `RawUSBBackend` (`IOUSBHostDevice` + `IOUSBHostInterface`) seizes and reads raw interrupt-IN endpoints directly, backed by `--capture=VID:PID[:IFACE]`. |
