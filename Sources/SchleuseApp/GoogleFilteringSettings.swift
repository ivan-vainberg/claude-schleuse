import AppKit
import SchleuseCore

extension GuardModel {
    func setGoogleFiltering(_ mode: GoogleFilteringMode) {
        guard !busy, state?.googleFilteringMode != nil, mode != state?.googleFilteringMode else { return }
        if mode == .resolvedAddresses {
            let alert = NSAlert()
            alert.messageText = L("Перейти к точечной фильтрации Google?")
            alert.informativeText = L("Поиск Google сможет работать напрямую, если его IP не совпадает с ИИ. Защита Google будет охватывать только известные адреса выбранных ИИ-сервисов: новый адрес до обновления DNS может пройти напрямую. Остальные профили сохранят строгие диапазоны.")
            alert.addButton(withTitle: L("Отмена"))
            alert.addButton(withTitle: L("Переключить"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        command(.configureGoogleFiltering(mode: mode))
    }
}
