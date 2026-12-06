PC Scanner - запуск із флешки / running from a USB stick
=========================================================

УКРАЇНСЬКОЮ

  1. Вставте флешку.
  2. Відкрийте папку PC Scanner на флешці.
  3. Запустіть «PC Scanner.exe» (подвійний клік).
  4. На запит Windows про права адміністратора натисніть «Так».

  Якщо натиснути «Ні», PC Scanner усе одно відкриється, але в режимі
  «Лише перегляд»: він перевіряє ПК, але нічого на ньому не змінює
  (виправлення недоступні).

  Що варто знати:
  - Нічого не встановлюється. Програма працює зі скриптів PowerShell у цій
    папці (PC Scanner.exe лише запускає їх) і пише лише сюди: logs\,
    reports\, settings.json.
    Зміни на ПК робить тільки виправлення, яке ви підтвердили.
  - Запущений з диска цього ПК (не з флешки), PC Scanner при першому запуску
    один раз кладе на робочий стіл ярлик «PC Scanner». З флешки чи мережевого
    диска - ні. Видалений ярлик більше не з'являється.
  - Копіюйте на флешку всю папку (разом із src\), а не лише .exe-файл.
    Літера диска значення не має.
  - Якщо папку завантажено з інтернету архівом: розблоковувати файли вручну
    не потрібно - при першому запуску PC Scanner сам знімає мітку
    «завантажено з інтернету» зі своїх файлів. Лише якщо він однаково
    не запускається: клацніть архів правою кнопкою -> Властивості ->
    «Розблокувати» і розпакуйте його знову.
  - Не запускайте з мережевого диска: вікно з правами адміністратора
    може його не бачити. Флешка або локальний диск - гаразд.
  - Якщо «PC Scanner.exe» не запускається (наприклад, його заблокував
    антивірус або політика компанії): запустіть Start.bat у цій самій
    папці - він відкриває той самий PC Scanner без .exe-файлу.


IN ENGLISH

  1. Insert the USB stick.
  2. Open the PC Scanner folder on it.
  3. Run "PC Scanner.exe" (double-click).
  4. When Windows asks for Administrator rights, click "Yes".

  If you click "No", PC Scanner still opens, in "View only" mode: it checks
  the PC but changes nothing on it (fixes are not available).

  Good to know:
  - Nothing is installed. It runs from the PowerShell scripts in this folder
    (PC Scanner.exe only starts them) and writes only here: logs\, reports\,
    settings.json.
    The PC is changed only by a fix you confirm.
  - Run from this PC's own disk (not a USB stick), PC Scanner puts a
    "PC Scanner" shortcut on the desktop once, at its first start. From a USB
    stick or a network drive it does not. A deleted shortcut does not come back.
  - Copy the whole folder (with src\) to the stick, not only the .exe file.
    Any drive letter works.
  - If the folder was downloaded as a .zip: there is no need to unblock the
    files by hand - at its first start PC Scanner takes Windows' "downloaded
    from the internet" mark off its own files. Only if it still does not
    start: right-click the .zip -> Properties -> "Unblock", and extract it
    again.
  - Do not run it from a mapped network drive: the Administrator window may
    not see it. A USB stick or a local drive is fine.
  - If "PC Scanner.exe" does not start (for example an antivirus or a company
    policy blocked it): run Start.bat in this same folder - it opens the same
    PC Scanner without the .exe file.
