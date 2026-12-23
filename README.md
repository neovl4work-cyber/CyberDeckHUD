# CyberDeck HUD — custom (v3.0)

Кастомная сборка **CyberDeck HUD v3.0** для Rainmeter: компактная тёмная панель 320×462 с 16 квадратными плитками, спарклайнами истории, дисками и подсказками топ-процессов.

Основа: [Re-username/CyberDeckHUD](https://github.com/Re-username/CyberDeckHUD) v3.0 (MIT). Здесь — доработки под Intel Arc и реальное железо.

## Отличия от оригинала

- **Intel Arc A380 (IGCL).** `@Resources/arcgpu.exe` (исходник `arcgpu.cs`) читает телеметрию через `ControlLib.dll`:
  `GPU TEMP`, `GPU CLK`, `GPU PWR`, `GPU FAN` (RPM). Для NVIDIA по-прежнему работает `nvidia-smi`.
  В подвале отображается `GPU IGCL OK`. Шкала вентилятора настраивается `FanMaxRPM` в `@Resources/Variables.inc`.
- **6 ядер.** Плитка `CORES` показывает 6 полос (`mCPU0..mCPU5`), в `Variables.inc` стоит `Cores=6` — меняется под свой CPU.
- **Стабильный `GPU LOAD`.** `gpuwin.ps1` делает до 3 попыток опроса счётчиков GPU Engine и не отдаёт `NA` при кратковременном сбросе (пустой результат = `0.0`; `NA` только если сами счётчики недоступны). Lua сохраняет последнее значение при одиночном `NA` и сбрасывает его только после 3 неудач подряд.
- **Прогресс-бары плиток подняты на 4 px** от нижней границы.
- **Быстрый и честный топ-процесс.** `topproc.exe` (исходник `topproc.cs`; `topproc.ps1` оставлен как резервный вариант) опрашивает только нужную группу: `cpu` (CPU/RAM/IO), `gpu` (GPU/VRAM) или `net` (TCP-соединения). После загрузки данные всех трёх групп подгружаются в фоне, кэш живёт 10 секунд, а при наведении сразу показывается кэш и при необходимости идёт тихое обновление — ожидания `scanning...` на первом же наведении больше нет. Исключаются служебные псевдопроцессы (`Memory Compression`, `System`, `Registry`, `Secure System`, `vmmem` и т. п.) и сам опросчик — при наведении на RAM показывается реальное приложение, а не Memory Compression.

## Установка

1. Скопируй папку `CyberDeckHUD` в `Документы\Rainmeter\Skins\` (должно получиться `Skins\CyberDeckHUD\CyberDeck.ini`).
2. В трее Rainmeter: **Refresh all** → **Manage** → загрузить `CyberDeckHUD\CyberDeck.ini`.
3. Панель перетаскивается мышью, позиция запоминается.

Если нужно, чтобы панель была поверх окон — в Rainmeter Manager включи **Always on top**.

## Требования

- Windows 10/11 x64, Rainmeter 4.5+ (проверено на 5.0.0.5385).
- Для Intel Arc: установленный драйвер Intel Graphics (в системе есть `C:\Windows\System32\ControlLib.dll`).
- Для NVIDIA: `nvidia-smi.exe` в `PATH`.
- Сторонние плагины Rainmeter и HWiNFO не нужны.

## Настройка (`@Resources/Variables.inc`)

- `Cores` — число ядер/полос `CORES` (сейчас 6).
- `CpuBaseMHz`, `CpuMaxMHz` — для расчёта частоты CPU.
- `FanMaxRPM` — верх шкалы вентилятора GPU в RPM (сейчас 3000).
- `GpuClkMax`, `GpuMemTotalGB`, `PwrMax`, `GpuTempMax` — запасные лимиты.
- `NetMaxMbit`, `PingHost`, `NvidiaSmi`, `ZonePulse` — как в оригинале.

Комментарии в `Variables.inc` — только отдельными строками, начиная с `;`.

## Сборка `arcgpu.exe`

Исходник `@Resources/arcgpu.cs` собирается компилятором .NET Framework x64:

```powershell
& 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe' /nologo /platform:x64 /optimize+ /out:arcgpu.exe arcgpu.cs
```

Готовый `arcgpu.exe` уже лежит в `@Resources`.

## Проверено на

- Windows 11 Pro 26H2
- Rainmeter 5.0.0.5385
- AMD Ryzen 5 5600GT (6 ядер / 12 потоков)
- Intel Arc A380, драйвер 32.0.101.9261

## Лицензия

MIT — см. `LICENSE`. Оригинальный проект: [Re-username/CyberDeckHUD](https://github.com/Re-username/CyberDeckHUD).
