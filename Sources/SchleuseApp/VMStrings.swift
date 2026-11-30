import Foundation
func VML(_ key: String) -> String { L(key) }
enum VMEnglish {
    static let values = [
        "Выберите папку среды, чтобы восстановить доступ.": "Choose the workspace folder to restore access.",
        "Не удалось открыть папку среды. Выберите её ещё раз.": "Could not open the workspace folder. Select it again.",
        "Выберите папку для виртуальной среды.": "Choose the folder for the virtual workspace.",
        "Открыть папку": "Open folder",
        "Откройте папку среды через окно выбора macOS.": "Open the workspace folder using the macOS file picker.",
        "Открыть папку среды…": "Open workspace folder…",

        "Образ скачивается": "Restore image downloading",
        "Виртуальная среда": "Virtual workspace", "Для гостевой macOS нужен Mac с Apple silicon.": "A macOS guest requires an Apple silicon Mac.",
        "Виртуальная среда ещё работает": "The virtual workspace is still active",
        "Сначала завершите гостевую macOS или дождитесь окончания операции.": "Shut down guest macOS or wait for the operation to finish.",
        "ОК": "OK", "Без сети": "Offline", "Интернет · NAT": "Internet · NAT", "Продолжить": "Resume", "Пауза": "Pause",
        "Завершить macOS": "Shut down macOS", "Ещё": "More", "Принудительно выключить": "Force power off",
        "Открыть среду…": "Open workspace…", "Новая среда": "New workspace", "Виртуализация недоступна на этом Mac.": "Virtualization is unavailable on this Mac.",
        "Хранилище": "Storage", "Папка для новых сред": "New workspace folder", "Выбрать…": "Choose…", "Текущая среда": "Current workspace",
        "Параметры среды": "Workspace settings", "Память": "Memory", "Виртуальный диск": "Virtual disk", "Язык гостевой macOS": "Guest macOS language",
        "Сеть гостя": "Guest networking", "NAT даёт доступ в Интернет и локальную сеть. VPN и защиту ИИ-сервисов настройте внутри гостевой macOS.": "NAT provides Internet and local network access. Set up your VPN and AI service protection inside guest macOS.",
        "Установка macOS": "Install macOS", "Образ": "Restore image", "Не выбран": "Not selected", "Выбрать IPSW…": "Choose IPSW…",
        "Скачать с Apple": "Download from Apple", "Создать и установить": "Create and install", "Запустить среду": "Start workspace",
        "Установка не завершена. Файлы сохранены; можно создать новую среду.": "Installation is incomplete. Files have been kept; you can create a new workspace.",
        "Отменить скачивание": "Cancel download", "Общие папки, буфер обмена, камера, микрофон и физические диски не передаются в среду.": "Shared folders, clipboard, camera, microphone and physical disks are not passed through to the guest.",
        "Вайнберг": "Vainberg", "Образ готов": "Restore image ready", "Получаем образ Apple…": "Getting the Apple restore image…",
        "Создаём виртуальный диск…": "Creating the virtual disk…", "Устанавливаем macOS…": "Installing macOS…", "macOS установлена": "macOS installed",
        "Среда работает": "Workspace running", "Среда приостановлена": "Workspace paused", "Ожидаем завершение macOS…": "Waiting for macOS to shut down…",
        "Принудительно выключить среду?": "Force power off the workspace?", "Несохранённые данные гостевой системы могут быть потеряны.": "Unsaved guest data may be lost.",
        "Отмена": "Cancel", "Выключить": "Power off", "Среда выключена": "Workspace stopped"
    ]
}
