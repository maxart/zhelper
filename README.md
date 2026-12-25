# ZHelper

Control your **2025 ASUS ROG Flow Z13 (GZ302)** from the [Omarchy](https://omarchy.org/) bar. Switch between six power modes, edit fan curves, adjust the display, reserve GPU memory, set a charge limit and tune the built-in speakers.

<picture>
  <source media="(max-width: 700px)" srcset="media/zhelper-mobile.png">
  <source media="(prefers-reduced-motion: reduce)" srcset="media/zhelper.png">
  <img src="media/zhelper.gif" alt="ZHelper with Eco+ selected among six power modes. The Display tab shows 60 Hz selected, with auto-rotate and panel overdrive off.">
</picture>

[Performance](media/zhelper-performance.png) · [Display](media/zhelper-display.png) · [Memory](media/zhelper-memory.png) · [Battery](media/zhelper-battery.png) · [Audio](media/zhelper-audio.png)

## Install

Run as your regular user in an Omarchy terminal. ZHelper uses `power-profiles-daemon`. Avoid running `asusd` alongside it, as both can change the same settings.

```bash
git clone --single-branch --branch main https://github.com/maxart/zhelper.git
cd zhelper
./install.sh
```

The installer uses `sudo` to install the system helper, services and dependencies. It applies the current power profile and lets the active local session adjust power, fans, charging, panel overdrive and boot sound without a password.

Click the power mode icon in the bar to open ZHelper. It remembers separate modes for AC and battery. Available VRAM sizes depend on the driver and firmware. Changing the reservation requires authorization and a reboot.

## Uninstall

From the same directory, run `./uninstall.sh`. Installed packages, saved preferences and firmware settings remain.

## License

[MIT](LICENSE) © 2026 MAXART
