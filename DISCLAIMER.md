# Hardware & Thermal Control Risk Disclaimer

ThermalCtl operates with root privileges (`LaunchDaemon`) and communicates directly with Apple System Management Controller (AppleSMC) fan and temperature keys on macOS.

## 1. Hardware & Thermal Risk

Overriding OEM fan curves, minimum RPM floors, or automatic thermal control policies can cause elevated CPU, GPU, VRM, or battery temperatures, thermal throttling, unexpected shutdowns, accelerated component wear, or permanent hardware damage.

## 2. User Responsibility & Assumption of Risk

- Monitor real hardware temperatures whenever creating or modifying custom fan curves.
- Do not rely on ThermalCtl as a certified industrial or life-safety thermal controller.
- You assume full responsibility and all risk for hardware behavior, thermal wear, data loss, or equipment damage resulting from installing or configuring ThermalCtl.

## 3. Non-Affiliation & Trademarks

Apple, macOS, Mac, and AppleSMC are trademarks of Apple Inc. ThermalCtl is an independent software project and is not affiliated with, endorsed by, or supported by Apple Inc.

## 4. No Warranty

ThermalCtl is provided "as is" under [LICENSE](LICENSE) (CPAL-1.0) or an executed Commercial License, without warranty of any kind.
