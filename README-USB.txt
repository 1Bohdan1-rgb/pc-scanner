PC Scanner - запуск із флешки / running from a USB stick
=========================================================

УКРАЇНСЬКОЮ

  1. Вставте флешку.
  2. Відкрийте папку PC Scanner на флешці.
  3. Запустіть «Запустити PC Scanner.bat» (подвійний клік).
  4. На запит Windows про права адміністратора натисніть «Так».

  Якщо натиснути «Ні», PC Scanner усе одно відкриється, але в режимі
  «Лише перегляд»: він перевіряє ПК, але нічого на ньому не змінює
  (виправлення недоступні).

  Що варто знати:
  - Нічого не встановлюється. Програма працює зі скриптів PowerShell у цій
    папці (без .exe) і пише лише сюди: logs\, reports\, settings.json.
    Зміни на ПК робить тільки виправлення, яке ви підтвердили.
  - Запущений з диска цього ПК (не з флешки), PC Scanner при першому запуску
    один раз кладе на робочий стіл ярлик «PC Scanner». З флешки чи мережевого
    диска - ні. Видалений ярлик більше не з'являється.
  - Копіюйте на флешку всю папку (разом із src\), а не лише .bat-файл.
    Літера диска значення не має.
  - Якщо папку завантажено з інтернету архівом: перед розпакуванням
    клацніть архів правою кнопкою -> Властивості -> «Розблокувати».
  - Не запускайте з мережевого диска: вікно з правами адміністратора
    може його не бачити. Флешка або локальний диск - гаразд.
  - Звичний Start.bat теж працює, як і раніше.


IN ENGLISH

  1. Insert the USB stick.
  2. Open the PC Scanner folder on it.
  3. Run "Запустити PC Scanner.bat" (double-click).
  4. When Windows asks for Administrator rights, click "Yes".

  If you click "No", PC Scanner still opens, in "View only" mode: it checks
  the PC but changes nothing on it (fixes are not available).

  Good to know:
  - Nothing is installed. It runs from the PowerShell scripts in this folder
    (no .exe) and writes only here: logs\, reports\, settings.json.
    The PC is changed only by a fix you confirm.
  - Run from this PC's own disk (not a USB stick), PC Scanner puts a
    "PC Scanner" shortcut on the desktop once, at its first start. From a USB
    stick or a network drive it does not. A deleted shortcut does not come back.
  - Copy the whole folder (with src\) to the stick, not only the .bat file.
    Any drive letter works.
  - If the folder was downloaded as a .zip: before extracting, right-click
    the .zip -> Properties -> "Unblock".
  - Do not run it from a mapped network drive: the Administrator window may
    not see it. A USB stick or a local drive is fine.
  - The usual Start.bat keeps working as before.
