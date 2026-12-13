# SlashCat

SlashCat is a one-button Feral Druid Cat Form rotation for World of Warcraft 1.12.1 / OctoWoW.

Put `/slashcat` in a macro and press it for the next rotation action. Use `/slashcat menu` for settings or `/slashcat help` for all commands.

## Default setup

The **Default** button in `/slashcat menu` applies the addon's defaults (including automation and output settings); `/slashcat reset` does the same. Existing saved settings are not changed until you apply it.

The rotation defaults to Normal power shifting, Shred on Clearcasting when behind, automatic Open Wounds detection and bleed lifetime checks, and finishers at five combo points. Bite is used at its minimum cost when selected, not deliberately pooled to a higher threshold. These are starting choices for mixed encounters, not a proven optimal raid or trash build.

For example, OctoWoW's [rank 5 Ferocious Bite](https://octowow.st/db/?spell=31018) lists 2.7 additional damage per extra energy: waiting for 20 additional energy yields 54 extra listed damage before mitigation, but also delays spending combo points and uses energy that could fund other attacks. This alone cannot establish which strategy has higher DPS; buffs, armor, regeneration, timing, talents, and fight length matter.

## Power shifting

Power shifting is optional and requires Reshift. It is considered only when higher-priority rotation actions cannot be used.

- **Normal:** shift at 20 energy or less. Waiting for lower energy generally means fewer shifts and more energy gained per shift, conserving mana. When hidden mana data is available, it requires enough mana for two shifts before casting.
- **Aggressive:** shift at 39 energy or less. It can shift sooner, potentially gaining less energy per shift and spending mana faster. When hidden mana data is available, it requires enough mana for one shift before casting.

An unbroken helm enchanted with Gift of Ferocity grants the Wolfsheart effect. SlashCat detects it and raises the thresholds by 20, to 40 for Normal and 59 for Aggressive; the power-shifting status shows when Wolfsheart is detected. Shifting remains blocked while prowling, clearcasting, or out of combat.

## Configurable, position-aware Shred

SlashCat can use two optional DLL mods:

| Dependency | What SlashCat gains | Without it |
| --- | --- | --- |
| `UnitXP_SP3.dll` | Authoritative real-time `UnitXP("behind", "player", "target")` checks and accurate distance data | Shred mode still works, but positional state falls back to the client's `You must be behind your target` messages |
| `SuperWoWhook.dll` (the SuperWoW DLL) | `UnitPosition` / `UnitFacing` data for the HUD's strafe direction hint | The green/red HUD still works with UnitXP, but has no geometric direction hint |

With **Use Shred / Ravage from behind** enabled, **Require Clearcasting for Shred** controls the builder choice:

- Checked (default): use Shred while Clearcasting and behind the target; otherwise use Claw.
- Unchecked: use Shred whenever behind the target, waiting for its energy cost instead of using Claw.

This only changes the behind-target builder. From front or side, SlashCat still uses Claw.

For player targets, SuperWoW's current position/facing geometry is authoritative when available because UnitXP's player-target facing result can lag a turn. Front/side is applied immediately, while a behind result is confirmed briefly to reject single-frame angle flips when players overlap closely. Without SuperWoW geometry, SlashCat falls back to UnitXP.

If the server rejects a Shred that a client-stale UnitXP value still calls "behind", SlashCat briefly trusts the server failure instead of repeatedly casting Shred. The latch clears as soon as UnitXP observes front/side then behind, or player/target position or facing changes.

When UnitXP is unavailable, a `You must be behind your target` error temporarily selects Claw as the non-positional fallback. This fallback is never a permanent Shred blacklist.

## Facing HUD (FrontBack)

FrontBack is the single owner of SlashCat's positioning HUD. Install the sibling addon in `Interface\AddOns\FrontBack`; SlashCat consumes `FrontBackAPI` for its live position state and does not create a second HUD.

- green: `BACK`
- red: `FRONT`
- yellow: `POSITION UNKNOWN`

Use `/frontback` directly, or `/slashcat hud [on|off|reset]` to forward the command to FrontBack. Dragging and HUD position are saved only by FrontBack. If FrontBack is not installed, SlashCat reports that the HUD is unavailable while continuing to run the rotation's internal positioning fallback.

All future HUD UI changes belong in the FrontBack repository. SuperWoW's position/facing functions add the relative text arrow and angle offset when available.

## Installing the DLLs

The normal OctoWoW setup is:

1. Enable the `vanillaFixes` mod in OctoLauncher. VanillaFixes is the loader that reads the game's `dlls.txt`; merely installing a DLL does not load it.
2. Place SlashCat in `<WoW_Dir>\Interface\AddOns\SlashCat`.
3. Close the game.
4. Double-click `install_dependencies.bat`.

The one-click installer:

- detects the WoW root from `..\..\..` and verifies `WoW.exe`;
- asks for the WoW folder only when auto-detection fails;
- uses bundled `UnitXP_SP3.dll` / `SuperWoWhook.dll` files when present, otherwise downloads current releases from their official GitHub projects;
- verifies that downloaded/copied files look like Windows DLLs;
- backs up an existing `dlls.txt` before changing it;
- creates `dlls.txt` if needed and registers both DLL filenames once, without duplicate entries.

The installer does not install or replace VanillaFixes. Keep the OctoLauncher's `vanillaFixes` mod enabled, or launch the client through a separately installed VanillaFixes setup.

### Windows Defender / antivirus

Windows Defender and other antivirus products may quarantine SuperWoW or another injected DLL. If the installer reports that a DLL disappeared after copying, check Windows Security Protection History or your antivirus quarantine. Restore or allow the file only if you trust the official release, then rerun the installer.

Do not disable antivirus protection globally. Add a game-folder exception only if you understand and accept the risk.

DLL release sources:

- [UnitXP_SP3](https://github.com/brues-code/UnitXP_SP3/releases/latest)
- [SuperWoW](https://github.com/balakethelock/SuperWoW/releases/latest)

DLL injection modifies the running game client. Only install it if permitted by your server's rules and after reviewing the source project's security guidance.
